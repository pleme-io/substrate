let
  lib = (import <nixpkgs> { }).lib;
  cache = import ../workspace-test-cache.nix { inherit lib; };
  root = ./fixtures/workspace-tests;
  files = cache.skeletonFiles root;
  paths = map (f: f.path) files;
  stub = p: lib.findFirst (f: f.path == p) null files;
  pkgs = import <nixpkgs> { };
  memberWith = extra: cache.mkMemberTests pkgs ({
    inherit root;
    name = "wt";
    member = "wt-core";
    seed = pkgs.emptyDirectory;
  } // extra);
  plain = memberWith { };
  linuxPkgs = import <nixpkgs> { system = "x86_64-linux"; };
  darwinPkgs = import <nixpkgs> { system = "aarch64-darwin"; };
  nativeOn = p: extra: cache.mkMemberTests p ({
    inherit root;
    name = "wt";
    member = "wt-core";
    seed = p.emptyDirectory;
    buildInputs = [ p.xz ];
  } // extra);
  linuxNative = nativeOn linuxPkgs { };
  copied = memberWith { seedMode = "copy"; };
  seedDir = builtins.unsafeDiscardStringContext "${pkgs.emptyDirectory}";
  fullCopy = "cp -a ${seedDir}/target/. ";
  has = needle: hay: lib.hasInfix needle (builtins.unsafeDiscardStringContext hay);
  patched = memberWith {
    testArgs = [ "--test" "dev_deps" ];
    patches = { inherit root; crates = { wt-devonly = "wt-devonly"; }; };
  };
  widerLock = builtins.toFile "Cargo.lock" ''
    version = 4

    [[package]]
    name = "wt-devonly"
    version = "0.1.0"
    dependencies = ["itoa"]

    [[package]]
    name = "itoa"
    version = "1.0.11"
    source = "registry+https://github.com/rust-lang/crates.io-index"
    checksum = "49f1f14873335454500d59611f1cf4a4b0f786f9ac11f4312a78e4cf2566695b"

    [[package]]
    name = "unrelated"
    version = "0.1.0"
    dependencies = ["ryu"]

    [[package]]
    name = "ryu"
    version = "1.0.18"
    source = "registry+https://github.com/rust-lang/crates.io-index"
    checksum = "f3cb5ba0dc43242ce17de99c180e96db90b235b8a9fdc9543c96d2209116bd9f"
  '';
  widening = memberWith {
    patches = { inherit root; lockFile = widerLock; crates = { wt-devonly = "wt-devonly"; }; };
  };
  unrelatedOnly = memberWith {
    patches = { inherit root; lockFile = widerLock; crates = { unrelated-missing = "x"; }; };
  };
  ctRoot = ./fixtures/crate-tests;
  ctPatchRoot = ./fixtures/crate-tests-patch;
  ctMember = extra: cache.mkMemberTests pkgs ({
    root = ctRoot;
    name = "ct";
    member = "ct-core";
    env.CT_FLAVOUR = "check";
  } // extra);
  ctPlain = ctMember { };
  ctPatches = { root = ctPatchRoot; lockFile = ctPatchRoot + "/cfg-if/Cargo.lock"; crates.cfg-if = "cfg-if"; };
  ctPatched = ctMember { graph = ctPatchRoot + "/Cargo.test.nix"; patches = ctPatches; };
  depNamed = n: c: lib.findFirst (d: d.crateName == n) null c.harness.dependencies;
  vendorLock = import ../vendor-lock.nix { inherit lib; };
  buildDepTools = import ../build-dep-tools.nix { inherit lib; };
  regX = { name = "x"; version = "1.0.0"; source = "registry+r"; checksum = "0"; };
  regY = regX // { name = "y"; };
  gitX = { name = "x"; version = "1.0.0"; source = "git+a"; };
  refused = v: !(builtins.tryEval (builtins.deepSeq v v)).success;


  assertions = [
    { label = "a member's closure reaches the member it names only as a dev-dependency";
      pred = cache.closureOf root "wt-core" == [ "wt-core" "wt-devonly" ]; }
    { label = "a path dependency outside the workspace root keeps its leading .., so it is no member";
      pred = let r = builtins.tryEval (cache.normalize "./../iac-forge"); in r.success && r.value == "../iac-forge"; }
    { label = "a path that climbs past the root twice keeps both ..";
      pred = let r = builtins.tryEval (cache.normalize "crates/a/../../../x"); in r.success && r.value == "../x"; }
    { label = "a path that climbs inside the root folds as before";
      pred = cache.normalize "crates/a/../b" == "crates/b" && cache.normalize "./." == "."; }
    { label = "a member with no path dependency closes over itself alone";
      pred = cache.closureOf root "wt-devonly" == [ "wt-devonly" ]; }
    { label = "the skeleton keeps every member's manifest";
      pred = lib.elem "wt-core/Cargo.toml" paths && lib.elem "wt-devonly/Cargo.toml" paths; }
    { label = "the skeleton stubs each member's library with an empty source";
      pred = (stub "wt-core/src/lib.rs").text or null == ""; }
    { label = "the skeleton carries no test target, so the seed compiles no member test";
      pred = !(lib.elem "wt-core/tests/dev_deps.rs" paths); }
    { label = "a member's check is named rust-test-<directory>";
      pred = cache.checkName "crates/wt-core" == "rust-test-wt-core"; }
    { label = "the default others are the root entries no member lives under";
      pred = cache.defaultOthers root == [ "Cargo.lock" "Cargo.toml" ]; }
    { label = "a seed whose inputs carry cmake builds with cargo, never cmake's configure hook";
      pred = (cache.common (import <nixpkgs> { }) {
        lockFile = root + "/Cargo.lock";
        nativeBuildInputs = [ (import <nixpkgs> { }).cmake ];
      }).dontUseCmakeConfigure or false; }
    { label = "a seed over pkgs carrying the fenix toolchain builds with it, never nixpkgs' rustc";
      pred = let
        p = import <nixpkgs> { };
        inputs = (cache.common (p // { fenixRustToolchain = p.hello; }) { lockFile = root + "/Cargo.lock"; }).nativeBuildInputs;
      in lib.elem p.hello inputs && !(lib.elem p.rustc inputs) && !(lib.elem p.cargo inputs); }
    { label = "a seed over plain nixpkgs builds with nixpkgs' cargo and rustc";
      pred = let p = import <nixpkgs> { }; inputs = (cache.common p { lockFile = root + "/Cargo.lock"; }).nativeBuildInputs;
      in lib.elem p.rustc inputs && lib.elem p.cargo inputs; }
    { label = "a member's check runs every test binary, so one red run names every failing one";
      pred = lib.all (c: lib.hasInfix "cargo test --frozen --no-fail-fast -p " c.buildPhase)
        (lib.attrValues (cache.mkMemberChecks (import <nixpkgs> { }) { inherit root; name = "fixture"; }).checks); }
    { label = "a member check with no patches runs cargo test on the member alone, with no lock update";
      pred = lib.hasInfix "cargo test --frozen --no-fail-fast -p wt-core -- " plain.buildPhase
        && !(lib.hasInfix "cargo update" plain.buildPhase)
        && !(lib.hasInfix "-patched" plain.name); }
    { label = "a patched member check moves the lock onto each patched crate before its tests run";
      pred = lib.hasInfix "cargo update --offline -p wt-devonly\n" patched.buildPhase
        && lib.hasInfix "id=$(cargo pkgid --frozen wt-devonly)" patched.buildPhase
        && lib.hasInfix "-rust-test-patched-" patched.name; }
    { label = "a patched member check refuses a patch cargo did not take, rather than testing the registry crate";
      pred = lib.hasInfix "path+file://*) ;; *)" patched.buildPhase && lib.hasInfix "exit 1" patched.buildPhase; }
    { label = "a patch whose crates need nothing the member's lock lacks keeps the member's vendor dir, so the seed's compiled registry crates stay fresh";
      pred = patched.cargoDeps.drvPath == plain.cargoDeps.drvPath; }
    { label = "a patch whose crates reach a registry crate the member's lock lacks vendors the patch workspace's lock beside it";
      pred = lib.hasPrefix "cargo-vendor-dir-joined" widening.cargoDeps.name
        && lib.length widening.cargoDeps.paths == 2; }
    { label = "a registry crate only another member of the patch workspace reaches does not widen the vendor dir";
      pred = unrelatedOnly.cargoDeps.drvPath == plain.cargoDeps.drvPath; }
    { label = "the widened vendor dir adds only the registry crates the patched closure lacks, so other lock churn in the patch workspace leaves it in place";
      pred = map (p: p.name) (cache.missingCrates (root + "/Cargo.lock") [ { lockFile = widerLock; roots = [ "wt-devonly" ]; } ]) == [ "itoa" ]; }
    { label = "one crate version locked from two sources is vendored in two layers, the registry's first";
      pred = map (map (p: p.source)) (vendorLock.layersOf [ gitX regX regY ]) == [ [ "registry+r" "registry+r" ] [ "git+a" ] ]; }
    { label = "git sources that share no crate version stay in one layer";
      pred = lib.length (vendorLock.layersOf [ regY gitX ]) == 1 && lib.length (vendorLock.layersOf [ ]) == 1; }
    { label = "a lock with no clash keeps nixpkgs' own vendor dir, so no other seed moves";
      pred = (vendorLock.vendor pkgs (root + "/Cargo.lock")).drvPath
        == (pkgs.rustPlatform.importCargoLock { lockFile = root + "/Cargo.lock"; allowBuiltinFetchGit = true; }).drvPath; }
    { label = "a crate whose build script uses tonic-build or prost-build gets protoc, once";
      pred = buildDepTools.toolsFor [ "tonic-build" "cc" "prost-build" ] == [ "protobuf" ] && buildDepTools.toolsFor [ "cc" ] == [ ]; }
    { label = "a seed for a patch that widens nothing is the plain seed";
      pred = (cache.mkTestSeed pkgs { inherit root; name = "wt"; members = [ "wt-core" ]; patches = { inherit root; crates = { wt-devonly = "wt-devonly"; }; }; }).drvPath
        == (cache.mkTestSeed pkgs { inherit root; name = "wt"; members = [ "wt-core" ]; }).drvPath; }
    { label = "the closure of a patched crate walks its lock entries, and only them";
      pred = map (p: p.name) (cache.lockClosure widerLock [ "wt-devonly" ]) == [ "wt-devonly" "itoa" ]; }
    { label = "a member check links the seed's target by default, never copying the whole seed";
      pred = plain.seedMode == "link"
        && has "cp -as ${seedDir}/target/. " plain.configurePhase
        && !(has fullCopy plain.configurePhase); }
    { label = "every check mkMemberChecks makes links the seed by default";
      pred = lib.all (c: c.seedMode == "link" && !(has "cp -a /nix/store/" c.configurePhase))
        (lib.attrValues (cache.mkMemberChecks pkgs { inherit root; name = "fixture"; }).checks); }
    { label = "a linked seed drops each member's units and makes the non-registry crates' units writable";
      pred = has "rm -rf \"\${units[@]}\"" plain.configurePhase
        && has "cp -r --preserve=mode,timestamps" plain.configurePhase
        && has "chmod -R u+w \"$p\"" plain.configurePhase; }
    { label = "a copied non-registry unit keeps its mode, so its build script stays executable";
      pred = !(has "cp -r --preserve=timestamps --no-preserve=mode" plain.configurePhase); }
    { label = "the full seed copy stays selectable as seedMode = \"copy\"";
      pred = copied.seedMode == "copy" && has fullCopy copied.configurePhase; }
    { label = "a seed mode that is neither link nor copy is refused";
      pred = !(builtins.tryEval (memberWith { seedMode = "overlay"; }).configurePhase).success; }
    { label = "the non-registry crates are the lock's packages with no checksum, members excepted";
      pred = cache.nonRegistryNames widerLock root == [ "unrelated" ]; }
    { label = "a linux member check puts its build inputs' libraries on the loader path, since rust-lld links them with no RUNPATH";
      pred = (linuxNative.LD_LIBRARY_PATH or "") == "${linuxPkgs.xz.out}/lib"; }
    { label = "a member check with no build inputs, or on darwin, sets no loader path";
      pred = !((nativeOn linuxPkgs { buildInputs = [ ]; }) ? LD_LIBRARY_PATH)
        && !((nativeOn darwinPkgs { }) ? LD_LIBRARY_PATH); }
    { label = "a declared LD_LIBRARY_PATH wins over the loader path";
      pred = (nativeOn linuxPkgs { env.LD_LIBRARY_PATH = "/declared"; }).LD_LIBRARY_PATH == "/declared"; }
    { label = "a root with no committed test graph keeps the seed checks";
      pred = cache.testModeOf { inherit root; } == "seed" && plain.testMode == "seed"; }
    { label = "a root that commits Cargo.test.nix gets one derivation per crate by default";
      pred = cache.testModeOf { root = ctRoot; } == "per-crate" && ctPlain.testMode == "per-crate"; }
    { label = "a declared seed mode keeps the seed checks on a root with a committed test graph";
      pred = cache.testModeOf { root = ctRoot; seedMode = "copy"; } == "seed"; }
    { label = "a declared test mode wins over the committed test graph";
      pred = cache.testModeOf { root = ctRoot; testMode = "seed"; } == "seed"
        && cache.testModeOf { inherit root; testMode = "per-crate"; } == "per-crate"; }
    { label = "a test mode that is neither per-crate nor seed is refused";
      pred = refused (cache.testModeOf { inherit root; testMode = "shared"; }); }
    { label = "mkMemberChecks over a root with a committed test graph builds no seed";
      pred = let r = cache.mkMemberChecks pkgs { root = ctRoot; name = "ct"; };
      in r.seed == null && lib.all (c: c.testMode == "per-crate") (lib.attrValues r.checks)
        && lib.attrNames r.checks == [ "rust-test-ct-core" "rust-test-ct-devonly" "rust-test-ct-probe" "rust-test-ct-wasm" ]
        && lib.attrNames r.graphChecks == [ "rust-test-graph-fresh" ]
        && (cache.mkMemberChecks pkgs { inherit root; name = "fixture"; }).graphChecks == { }; }
    { label = "a per-crate check on a root with no committed test graph is refused, naming the app that writes it";
      pred = refused (memberWith { testMode = "per-crate"; }).drvPath; }
    { label = "a patched per-crate check over the committed graph is refused, since the patch moves the graph";
      pred = refused (ctMember { patches = ctPatches; }).drvPath; }
    { label = "a test graph that is neither committed, generated nor a file is refused";
      pred = refused (ctMember { graph = "cached"; }).drvPath; }
    { label = "a per-crate check selects targets with --test only";
      pred = refused (ctMember { testArgs = [ "--lib" ]; }).buildPhase
        && lib.hasInfix "/tests/dev_deps" (builtins.unsafeDiscardStringContext (ctMember { testArgs = [ "--test" "dev_deps" ]; }).buildPhase); }
    { label = "a per-crate check links its dependencies' store outputs, and shares no target directory";
      pred = depNamed "ct-wasm" ctPlain != null && depNamed "cfg-if" ctPlain != null
        && !(has "target" ctPlain.buildPhase); }
    { label = "the check env reaches members and non-registry crates, never a registry crate, so the registry graph compiles once per lock";
      pred = (depNamed "ct-wasm" ctPlain).CT_FLAVOUR or null == "check"
        && ctPlain.harness.CT_FLAVOUR or null == "check"
        && !((depNamed "cfg-if" ctPlain) ? CT_FLAVOUR); }
    { label = "a member compiles from its own directory, so an edit to another member leaves its derivation alone";
      pred = toString (depNamed "ct-wasm" ctPlain).src
        == toString (lib.fileset.toSource { root = ctRoot; fileset = ctRoot + "/ct-wasm"; })
        && (depNamed "ct-wasm" ctPlain).workspace_member or null == "ct-wasm"; }
    { label = "a member compiles beside the sources its manifest declares, so a build script reading them finds them";
      pred = let src = toString ctPlain.harness.src; in
        cache.declaredSourcesOf ctRoot "ct-core" == [ "shared" ]
        && builtins.pathExists "${src}/shared/seed.txt"
        && builtins.pathExists "${src}/ct-core/build.rs"
        && !(builtins.pathExists "${src}/ct-wasm"); }
    { label = "a dev-dependency that depends back on the member links the member's own library, not the harness";
      pred = (builtins.tryEval ctPlain.harness.drvPath).success
        && depNamed "ct-probe" ctPlain != null
        && lib.elem (lib.getLib ctPlain.harness.library).outPath (map (d: d.outPath) (depNamed "ct-probe" ctPlain).dependencies)
        && has "--extern $CRATE_NAME=" ctPlain.harness.preBuild; }
    { label = "a patched per-crate check compiles the patch, never the registry crate";
      pred = toString (depNamed "cfg-if" ctPatched).src == "${ctPatchRoot}/cfg-if"
        && lib.hasInfix "-rust-test-patched-" ctPatched.name; }
    { label = "the workspace's test profile reaches every crate, a package override only its crate";
      pred = cache.rustcFlagsFor ctRoot "ct-core" == [ "-C debug-assertions=off" ]
        && cache.rustcFlagsFor ctRoot "ct-wasm" == [ "-C debug-assertions=off" "-C opt-level=1" ]
        && cache.rustcFlagsFor ctRoot "cfg-if" == [ "-C debug-assertions=off" ]; }
    { label = "the per-crate harness compiles with the crate's directory in the checked tree as CARGO_MANIFEST_DIR";
      pred = has "export CARGO_MANIFEST_DIR=/nix/store/" ctPlain.harness.preBuild && lib.hasInfix "/ct-core\n" (builtins.unsafeDiscardStringContext ctPlain.harness.preBuild); }
    { label = "a member's units are invalidated in cargo's build-dir layout too, so its tests never link the seed's stub library";
      pred = has "rm -rf \"$CARGO_TARGET_DIR\"/debug/build/wt-core\n" plain.configurePhase
        && has "rm -rf \"$CARGO_TARGET_DIR\"/debug/build/wt-core\n" copied.configurePhase; }
    { label = "test arguments select the targets of the member's run";
      pred = lib.hasInfix "cargo test --frozen --no-fail-fast -p wt-core --test dev_deps -- " patched.buildPhase; }
  ];

  failures = builtins.filter (a: !a.pred) assertions;
in
if failures == [ ]
then { total = builtins.length assertions; passed = builtins.length assertions; }
else throw ''
  workspace-test-cache-test: ${toString (builtins.length failures)} of ${toString (builtins.length assertions)} assertions failed:
  ${builtins.concatStringsSep "\n" (map (a: "  - " + a.label) failures)}
''
