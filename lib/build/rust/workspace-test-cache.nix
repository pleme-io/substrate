# workspace-test-cache.nix — a workspace's Rust tests as one check per member,
# every check reusing one compiled dependency graph from the nix store.
#
# `{ lib }` → { membersOf, skeletonFiles, closureOf, mkTestSeed, mkMemberTests,
#              checkName, checkNameIn, crateKey, defaultOthers, mkMemberChecks }.
#
# The seed compiles every member's test profile once over a skeleton of the
# workspace: each member's manifest with stub targets, so the registry graph
# is compiled for exactly the feature sets each `cargo test -p <member>`
# resolves, and nothing else. A member's check links the seed's target
# directory (seedMode "copy" copies it whole) and runs `cargo test -p
# <member>` over the real sources of the members it reaches (normal, build and dev path dependencies) with every
# other member left a stub, so its derivation hash moves only when its
# closure, the lock or the non-member files change. An unchanged member's
# check is already in the store: no pipeline compiles or runs it again.
{ lib }:

let
  manifestOf = root: member: lib.importTOML (root + "/${member}/Cargo.toml");

  rootManifest = root: lib.importTOML (root + "/Cargo.toml");

  stripDot = p:
    let q = lib.removeSuffix "/" (lib.removePrefix "./" p);
    in if q == "" then "." else q;

  joinDir = dir: n: if dir == "." then n else "${dir}/${n}";

  expandMember = root: pattern:
    let p = stripDot pattern;
    in
    if baseNameOf p == "*"
    then
      let dir = stripDot (dirOf p);
      in map (joinDir dir) (lib.attrNames (lib.filterAttrs
        (n: t: t == "directory" && builtins.pathExists (root + "/${joinDir dir n}/Cargo.toml"))
        (builtins.readDir (if dir == "." then root else root + "/${dir}"))))
    else [ p ];

  membersOf = root:
    let
      m = rootManifest root;
      ws = m.workspace or { };
      excluded = map stripDot (ws.exclude or [ ]);
      listed = lib.concatMap (expandMember root) (ws.members or [ ]);
    in
    lib.unique (lib.optional (m ? package) "."
      ++ lib.filter (p: p != "." && !(lib.elem p excluded)) listed);

  normalize = rel:
    let
      parts = lib.filter (p: p != "" && p != ".") (lib.splitString "/" rel);
      fold = acc: p:
        if p != ".." then acc ++ [ p ]
        else if acc == [ ] || lib.last acc == ".." then acc ++ [ ".." ]
        else lib.init acc;
      joined = lib.concatStringsSep "/" (lib.foldl' fold [ ] parts);
    in
    if joined == "" then "." else joined;

  depTables = m:
    let
      plain = [ (m.dependencies or { }) (m.build-dependencies or { }) (m.dev-dependencies or { }) ];
      targeted = lib.concatMap
        (t: [ (t.dependencies or { }) (t.build-dependencies or { }) (t.dev-dependencies or { }) ])
        (lib.attrValues (m.target or { }));
    in
    plain ++ targeted;

  pathDepsOf = root: workspace: members: member:
    let
      m = manifestOf root member;
      wsDeps = workspace.workspace.dependencies or { };
      pathOf = name: spec:
        if !(builtins.isAttrs spec) then null
        else if spec ? path then normalize "${member}/${spec.path}"
        else if (spec.workspace or false) && (wsDeps.${name} or null) != null && builtins.isAttrs wsDeps.${name} && wsDeps.${name} ? path
        then stripDot wsDeps.${name}.path
        else null;
      found = lib.concatMap
        (table: lib.mapAttrsToList (name: spec: pathOf name spec) table)
        (depTables m);
    in
    lib.filter (p: p != null && lib.elem p members) found;

  closureOf = root: member:
    let
      workspace = rootManifest root;
      members = membersOf root;
      step = seen: frontier:
        if frontier == [ ] then seen
        else
          let
            next = lib.unique (lib.concatMap (pathDepsOf root workspace members) frontier);
            fresh = lib.filter (p: !(lib.elem p seen)) next;
          in
          step (seen ++ fresh) fresh;
    in
    step [ member ] [ member ];

  stubFor = kind: if kind == "lib" then "" else "fn main() {}\n";

  targetFiles = root: member:
    let
      m = manifestOf root member;
      exists = rel: builtins.pathExists (root + "/${member}/${rel}");
      binDir = root + "/${member}/src/bin";
      autoBins =
        if builtins.pathExists binDir
        then lib.mapAttrsToList (n: _: { path = "src/bin/${n}"; kind = "bin"; })
          (lib.filterAttrs (n: t: t == "regular" && lib.hasSuffix ".rs" n) (builtins.readDir binDir))
        else [ ];
      declared = kind: dir: lib.concatMap
        (t: [{ path = t.path or "${dir}/${t.name}.rs"; kind = if kind == "lib" then "lib" else "bin"; }])
        (m.${kind} or [ ]);
      libPath = (m.lib or { }).path or (if exists "src/lib.rs" then "src/lib.rs" else null);
      build = (m.package or { }).build or (if exists "build.rs" then "build.rs" else false);
    in
    lib.unique (
      lib.optional (libPath != null) { path = libPath; kind = "lib"; }
      ++ lib.optional (exists "src/main.rs") { path = "src/main.rs"; kind = "bin"; }
      ++ lib.optional (builtins.isString build) { path = build; kind = "bin"; }
      ++ autoBins
      ++ declared "bin" "src/bin"
      ++ declared "test" "tests"
      ++ declared "bench" "benches"
      ++ declared "example" "examples"
    );

  skeletonFiles = root:
    lib.concatMap
      (member: lib.optional (member != ".") { path = "${member}/Cargo.toml"; from = root + "/${member}/Cargo.toml"; }
        ++ map (t: { path = joinDir member t.path; text = stubFor t.kind; }) (targetFiles root member))
      (membersOf root);

  writeSkeleton = pkgs: root: name:
    let
      files = skeletonFiles root;
      line = f:
        if f ? from
        then "install -D -m 0644 ${f.from} \"$out/${f.path}\""
        else "install -D -m 0644 ${pkgs.writeText "stub.rs" f.text} \"$out/${f.path}\"";
    in
    pkgs.runCommand "${name}-test-skeleton" { } ''
      install -D -m 0644 ${root + "/Cargo.toml"} "$out/Cargo.toml"
      install -D -m 0644 ${root + "/Cargo.lock"} "$out/Cargo.lock"
      ${lib.concatMapStringsSep "\n" line files}
    '';

  vendorOf = pkgs: lockFile: pkgs.rustPlatform.importCargoLock {
    inherit lockFile;
    allowBuiltinFetchGit = true;
  };

  lockPackages = lockFile: (builtins.fromTOML (builtins.readFile lockFile)).package or [ ];

  keyOf = p: "${p.name}@${p.version}";

  registryKeys = lockFile: map keyOf (lib.filter (p: p ? checksum) (lockPackages lockFile));

  lockClosure = lockFile: roots:
    let
      packages = lockPackages lockFile;
      resolve = dep:
        let
          parts = lib.splitString " " dep;
          version = if lib.length parts > 1 then lib.elemAt parts 1 else null;
        in
        lib.filter (p: p.name == lib.head parts && (version == null || p.version == version)) packages;
      item = p: { key = keyOf p; package = p; };
    in
    map (i: i.package) (builtins.genericClosure {
      startSet = map item (lib.filter (p: lib.elem p.name roots && !(p ? source)) packages);
      operator = i: map item (lib.concatMap resolve (i.package.dependencies or [ ]));
    });

  missingCrates = lockFile: extraLocks:
    let have = registryKeys lockFile;
    in lib.sort (a: b: keyOf a < keyOf b) (lib.attrValues (lib.listToAttrs (map (p: lib.nameValuePair (keyOf p) p)
      (lib.filter (p: p ? checksum && !(lib.elem (keyOf p) have))
        (lib.concatMap (e: lockClosure e.lockFile e.roots) extraLocks)))));

  lockOf = packages: builtins.toFile "Cargo.lock" (''
    version = 4
  '' + lib.concatMapStrings (p: ''

    [[package]]
    name = "${p.name}"
    version = "${p.version}"
    source = "${p.source}"
    checksum = "${p.checksum}"
  '') packages);

  patchLocks = patches: lib.optional (patches != null) {
    lockFile = patches.lockFile or "${patches.root}/Cargo.lock";
    roots = lib.attrNames patches.crates;
  };

  patchSetup = pkgs: patches:
    let
      patchNames = lib.attrNames patches.crates;
      patchToml = pkgs.writeText "cargo-patch.toml" (''
        [patch.crates-io]
      '' + lib.concatStrings (lib.mapAttrsToList (n: d: ''
        ${n} = { path = "${patches.root}/${d}" }
      '') patches.crates));
      patchGuard = n: ''
        id=$(cargo pkgid --frozen ${n})
        case "$id" in path+file://*) ;; *) echo "${n} resolved to $id, not to the patch ${patches.root}/${patches.crates.${n}}: its version does not meet the workspace's requirement" >&2; exit 1 ;; esac
      '';
    in
    lib.optionalString (patches != null) ''
      cat ${patchToml} >> .cargo/config.toml
      cargo update --offline ${lib.concatMapStringsSep " " (n: "-p ${n}") patchNames}
      ${lib.concatMapStrings patchGuard patchNames}
    '';

  common = pkgs: { lockFile, extraLocks ? [ ], nativeBuildInputs ? [ ], buildInputs ? [ ], vendorDir ? null }:
    let
      missing = missingCrates lockFile extraLocks;
      cargoDeps =
        if vendorDir != null then vendorDir
        else if missing == [ ]
        then vendorOf pkgs lockFile
        else pkgs.symlinkJoin {
          name = "cargo-vendor-dir-joined";
          paths = [ (vendorOf pkgs lockFile) (vendorOf pkgs (lockOf missing)) ];
        };
    in
    {
      inherit cargoDeps;
      nativeBuildInputs = (if pkgs ? fenixRustToolchain then [ pkgs.fenixRustToolchain ] else [ pkgs.cargo pkgs.rustc ]) ++ [ pkgs.jq ] ++ nativeBuildInputs;
      buildInputs = lib.optionals pkgs.stdenv.hostPlatform.isDarwin [ pkgs.libiconv ] ++ buildInputs;
      CARGO_TARGET_DIR = "target";
      CARGO_INCREMENTAL = "0";
      dontUseCmakeConfigure = true;
      postPatch = ''
        mkdir -p .cargo
        substitute ${cargoDeps}/.cargo/config.toml .cargo/config.toml \
          --replace-fail 'directory = "cargo-vendor-dir"' 'directory = "${cargoDeps}"'
        export CARGO_HOME="$TMPDIR/cargo-home"
        mkdir -p "$CARGO_HOME"
        export CARGO_BUILD_JOBS="''${CARGO_BUILD_JOBS:-$NIX_BUILD_CORES}"
      '';
    };

  loaderPath = pkgs: buildInputs:
    lib.optionalAttrs (pkgs.stdenv.hostPlatform.isLinux && buildInputs != [ ]) {
      LD_LIBRARY_PATH = lib.makeLibraryPath buildInputs;
    };

  memberName = root: member: (manifestOf root member).package.name;

  allMemberNames = root: map (memberName root) (membersOf root);

  nonRegistryNames = lockFile: root:
    lib.subtractLists (allMemberNames root)
      (lib.unique (map (p: p.name) (lib.filter (p: !(p ? checksum)) (lockPackages lockFile))));

  fingerprintGlobs = names: lib.concatMapStringsSep " " (n: "\"$CARGO_TARGET_DIR\"/debug/.fingerprint/${n}-*") names;

  ignoredTops = [ "target" ".git" "result" ".direnv" ".devenv" ];

  rootEntries = root:
    lib.attrNames (lib.filterAttrs (n: _: !(lib.elem n ignoredTops)) (builtins.readDir root));

  sourcePaths = root: rels:
    lib.unique (lib.concatMap (p: if p == "." then rootEntries root else [ p ]) rels);

  mkTestSeed = pkgs: { root, name, members, lockFile ? root + "/Cargo.lock", nativeBuildInputs ? [ ], buildInputs ? [ ], patches ? null, vendorDir ? null }:
    pkgs.stdenv.mkDerivation ((common pkgs { inherit lockFile nativeBuildInputs buildInputs vendorDir; extraLocks = patchLocks patches; }) // {
      pname = "${name}-test-seed";
      version = "0";
      src = writeSkeleton pkgs root name;
      buildPhase = ''
        runHook preBuild
        ${lib.concatMapStringsSep "\n" (m: "cargo test --frozen --no-run -p ${memberName root m}") members}
        runHook postBuild
      '';
      installPhase = ''
        runHook preInstall
        mkdir -p "$out"
        cp -a "$CARGO_TARGET_DIR" "$out/target"
        runHook postInstall
      '';
    });

  perCrate = import ./crate-tests.nix {
    inherit lib;
    base = { inherit writeSkeleton common loaderPath memberName membersOf allMemberNames closureOf sourcePaths patchSetup patchLocks lockPackages rootManifest manifestOf normalize; };
  };

  testModeOf = { root, testMode ? null, seedMode ? null, graph ? null }:
    if testMode != null then
      (if lib.elem testMode [ "per-crate" "seed" ] then testMode
      else throw "substrate/rust-tests: testMode is \"per-crate\" (one derivation per crate, from the workspace's test graph) or \"seed\" (cargo over a shared seed target); got \"${toString testMode}\"")
    else if seedMode != null then "seed"
    else if graph != null || perCrate.hasCommittedGraph root then "per-crate"
    else "seed";

  mkMemberTests = pkgs: args@{ root, testMode ? null, seedMode ? null, graph ? null, seed ? null, ... }:
    let
      mode = testModeOf { inherit root testMode seedMode graph; };
      shared = builtins.removeAttrs args [ "testMode" "seedMode" "graph" "seed" ];
    in
    if mode == "per-crate"
    then perCrate.mkCrateTests pkgs (shared // lib.optionalAttrs (graph != null) { inherit graph; })
    else if seed == null then throw "substrate/rust-tests: a seed check needs the seed mkTestSeed builds"
    else mkSeedTests pkgs (shared // { inherit seed; seedMode = if seedMode != null then seedMode else "link"; });

  mkSeedTests = pkgs: {
    root,
    name,
    member,
    seed,
    others ? [ ],
    skip ? [ ],
    env ? { },
    lockFile ? root + "/Cargo.lock",
    nativeBuildInputs ? [ ],
    buildInputs ? [ ],
    preCheck ? "",
    testArgs ? [ ],
    patches ? null,
    seedMode ? "link",
    vendorDir ? null,
  }:
    let
      seedPhase = {
        copy = ''
          cp -a ${seed}/target/. "$CARGO_TARGET_DIR"/
          chmod -R u+w "$CARGO_TARGET_DIR"
          stamp="$TMPDIR/seed-stamp"
          touch "$stamp"
          find "$CARGO_TARGET_DIR" -exec touch -h -r "$stamp" {} +
        '';
        link = ''
          cp -as ${seed}/target/. "$CARGO_TARGET_DIR"/
          find "$CARGO_TARGET_DIR" -type d -exec chmod u+w {} +
          dest="$PWD/$CARGO_TARGET_DIR"
          (cd ${seed}/target && find . ./debug -maxdepth 1 -type f -exec cp --parents --remove-destination --preserve=timestamps --no-preserve=mode -t "$dest" {} +)
          unitPaths() {
            for unit in "$@"; do
              [ -e "$unit" ] || continue
              h=''${unit##*-}
              for p in "$dest"/debug/.fingerprint/*-"$h" "$dest"/debug/deps/*-"$h" "$dest"/debug/deps/*-"$h".* "$dest"/debug/build/*-"$h" "$dest"/debug/examples/*-"$h" "$dest"/debug/examples/*-"$h".*; do
                if [ -L "$p" ] || [ -e "$p" ]; then units+=("$p"); fi
              done
            done
          }
          units=()
          unitPaths ${fingerprintGlobs (allMemberNames root)}
          [ ''${#units[@]} -eq 0 ] || rm -rf "''${units[@]}"
          units=()
          unitPaths ${fingerprintGlobs (nonRegistryNames lockFile root)}
          for p in "''${units[@]}"; do
            rm -rf "$p"
            cp -r --preserve=mode,timestamps "${seed}/target/''${p#"$dest"/}" "$p"
            chmod -R u+w "$p"
          done
        '';
      };
      seedSetup = seedPhase.${seedMode} or (throw "substrate/rust-tests: seedMode is \"link\" (the seed's target linked, member units rebuilt) or \"copy\" (the whole seed target copied); got \"${toString seedMode}\"");
      patchNames = if patches == null then [ ] else lib.attrNames patches.crates;
      patchPhase = patchSetup pkgs patches;
      closure = closureOf root member;
      skeleton = writeSkeleton pkgs root name;
      sources = sourcePaths root (closure ++ others);
      real = lib.fileset.toSource {
        inherit root;
        fileset = lib.fileset.unions (map (p: root + "/${p}") sources);
      };
      pkg = memberName root member;
      skipArgs = lib.concatMap (s: [ "--skip" s ]) skip;
      src = pkgs.runCommand "${lib.strings.sanitizeDerivationName pkg}-test-source" { } ''
        mkdir -p "$out"
        cp -a ${skeleton}/. "$out"/
        chmod -R u+w "$out"
        cp -a ${real}/. "$out"/
      '';
    in
    pkgs.stdenv.mkDerivation ((common pkgs { inherit lockFile nativeBuildInputs buildInputs vendorDir; extraLocks = patchLocks patches; }) // loaderPath pkgs buildInputs // env // {
      pname = "${lib.strings.sanitizeDerivationName pkg}-rust-test${lib.optionalString (patches != null) "-patched"}";
      version = "0";
      inherit src;
      configurePhase = ''
        runHook preConfigure
        mkdir -p "$CARGO_TARGET_DIR"
        ${seedSetup}
        ${lib.concatMapStringsSep "\n" (n: "rm -rf \"$CARGO_TARGET_DIR\"/debug/.fingerprint/${n}-*\nrm -rf \"$CARGO_TARGET_DIR\"/debug/build/${n}") (allMemberNames root)}
        export HOME="$TMPDIR/home"
        mkdir -p "$HOME"
        runHook postConfigure
      '';
      buildPhase = ''
        runHook preBuild
        ${patchPhase}${preCheck}
        set -o pipefail
        cargo test --frozen --no-fail-fast -p ${lib.escapeShellArgs ([ pkg ] ++ testArgs)} -- ${lib.escapeShellArgs skipArgs} 2>&1 | tee "$TMPDIR/test.log"
        passed=0
        for n in $(sed -n 's/^test result: ok\. \([0-9][0-9]*\) passed.*/\1/p' "$TMPDIR/test.log"); do passed=$((passed + n)); done
        runHook postBuild
      '';
      installPhase = ''
        runHook preInstall
        mkdir -p "$out"
        jq -n --argjson passed "$passed" --argjson receipt ${lib.escapeShellArg (builtins.toJSON { inherit member closure skip; })} '$receipt + { passed: $passed }' > "$out/receipt.json"
        runHook postInstall
      '';
      passthru = { inherit closure skip sources testArgs seedMode; testMode = "seed"; patched = patchNames; };
    });

  checkName = member: "rust-test-${baseNameOf member}";

  checkNameIn = root: member:
    if member == "." then "rust-test-${memberName root member}" else checkName member;

  crateKey = root: member: if member == "." then memberName root member else baseNameOf member;

  defaultOthers = root:
    let
      tops = lib.unique (map (m: lib.head (lib.splitString "/" m)) (membersOf root));
    in
    lib.filter (n: !(lib.elem n tops)) (rootEntries root);

  mkMemberChecks = pkgs: {
    root,
    name,
    members ? membersOf root,
    others ? defaultOthers root,
    skip ? { },
    reads ? { },
    env ? { },
    nativeBuildInputs ? [ ],
    buildInputs ? [ ],
    seedNativeBuildInputs ? nativeBuildInputs,
    seedMode ? null,
    testMode ? null,
    graph ? null,
  }:
    let
      mode = testModeOf { inherit root testMode seedMode graph; };
      seed = if mode == "seed" then mkTestSeed pkgs {
        inherit root name members buildInputs;
        nativeBuildInputs = seedNativeBuildInputs;
      } else null;
      checkOf = member: lib.nameValuePair (checkNameIn root member) (mkMemberTests pkgs {
        inherit root name member seed env nativeBuildInputs buildInputs seedMode graph;
        testMode = mode;
        others = others ++ reads.${crateKey root member} or [ ];
        skip = skip.${crateKey root member} or [ ];
      });
    in
    {
      inherit seed;
      graphWriter = perCrate.graphWriter pkgs { inherit root name; };
      checks = lib.listToAttrs (map checkOf members);
      graphChecks = lib.optionalAttrs (mode == "per-crate" && (graph == null || graph == "committed")) {
        ${perCrate.graphCheck} = perCrate.graphFresh pkgs { inherit root name; };
      };
    };
in
{
  inherit common lockClosure missingCrates nonRegistryNames membersOf skeletonFiles closureOf normalize mkTestSeed mkMemberTests mkSeedTests checkName checkNameIn crateKey defaultOthers mkMemberChecks testModeOf;
  inherit (perCrate) declaredSourcesOf graphFile graphApp graphCheck hasCommittedGraph testProfile rustcFlagsFor generatedGraph mkCrateTests graphFresh graphWriter;
}
