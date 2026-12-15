{ lib, base }:

let
  inherit (base) writeSkeleton common loaderPath memberName membersOf allMemberNames closureOf sourcePaths patchSetup lockPackages rootManifest manifestOf normalize;

  compose = (import ./crate-override-compose.nix { inherit lib; }).composeOverrideMaps;
  plemeOverrides = import ./pleme-crate-overrides.nix;

  graphFile = "Cargo.test.nix";

  graphApp = "rust-test-graph";

  graphCheck = "rust-test-graph-fresh";

  committedGraph = root: root + "/${graphFile}";

  hasCommittedGraph = root: builtins.pathExists (committedGraph root);

  debugLevel = v:
    if builtins.isBool v then (if v then "2" else "0")
    else if builtins.isInt v then toString v
    else { none = "0"; line-directives-only = "line-directives-only"; line-tables-only = "line-tables-only"; limited = "1"; full = "2"; }.${v}
      or (throw "substrate/rust-tests: profile debug = \"${v}\" is not a debug level rustc takes");

  onOff = v: if v then "on" else "off";

  profileFlags = p:
    lib.optional (p ? opt-level) "-C opt-level=${toString p.opt-level}"
    ++ lib.optional (p ? debug) "-C debuginfo=${debugLevel p.debug}"
    ++ lib.optional (p ? debug-assertions) "-C debug-assertions=${onOff p.debug-assertions}"
    ++ lib.optional (p ? overflow-checks) "-C overflow-checks=${onOff p.overflow-checks}";

  testProfile = root:
    let
      profiles = (rootManifest root).profile or { };
      dev = profiles.dev or { };
      test = profiles.test or { };
      packages = lib.recursiveUpdate (dev.package or { }) (test.package or { });
      top = builtins.removeAttrs (dev // test) [ "package" "build-override" ];
    in
    { inherit top packages; };

  rustcFlagsFor = root:
    let
      p = testProfile root;
      members = allMemberNames root;
    in
    name:
    profileFlags p.top
    ++ lib.optionals (!(lib.elem name members)) (profileFlags (p.packages."*" or { }))
    ++ profileFlags (p.packages.${name} or { });

  gitOf = source:
    let
      bare = lib.removePrefix "git+" source;
      parts = lib.splitString "#" bare;
    in
    { url = lib.head (lib.splitString "?" (lib.head parts)); rev = lib.last parts; };

  nonRegistry = lockFile: root:
    lib.filter (p: !(p ? checksum) && !(lib.elem p.name (allMemberNames root))) (lockPackages lockFile);

  sourceOf = vendorDir: p:
    if vendorDir != null then "${vendorDir}/${p.name}-${p.version}"
    else if lib.hasPrefix "git+" (p.source or "") then builtins.fetchGit ((gitOf p.source) // { allRefs = true; })
    else null;

  memberSource = root: member:
    if member == "."
    then
      let tops = lib.unique (map (m: lib.head (lib.splitString "/" m)) (lib.remove "." (membersOf root)));
      in lib.fileset.toSource {
        inherit root;
        fileset = lib.fileset.unions (map (p: root + "/${p}") (lib.filter (p: !(lib.elem p tops)) (sourcePaths root [ "." ])));
      }
    else lib.fileset.toSource {
      inherit root;
      fileset = lib.fileset.unions (map (p: root + "/${p}") ([ member ] ++ declaredSources root member));
    };

  declaredSources = root: member:
    map (p: normalize "${member}/${p}") ((manifestOf root member).package.metadata.substrate.sources or [ ]);

  generatedGraph = pkgs: { root, name, lockFile ? root + "/Cargo.lock", patches ? null, vendorDir ? null }:
    let
      c = common pkgs { inherit lockFile vendorDir; extraLocks = base.patchLocks patches; };
    in
    pkgs.stdenv.mkDerivation (c // {
      pname = "${name}-test-graph";
      version = "0";
      src = writeSkeleton pkgs root name;
      nativeBuildInputs = c.nativeBuildInputs ++ [ pkgs.crate2nix ];
      buildPhase = ''
        runHook preBuild
        ${patchSetup pkgs patches}
        cargo metadata --frozen --format-version 1 \
          | jq '[.packages[] | select((.source // "") | startswith("git+")) | { key: .id, value: "${lib.fakeSha256}" }] | from_entries' > crate-hashes.json
        crate2nix generate -f ./Cargo.toml -o ${graphFile} -h crate-hashes.json
        runHook postBuild
      '';
      installPhase = ''
        runHook preInstall
        install -D -m 0644 ${graphFile} "$out/${graphFile}"
        runHook postInstall
      '';
    });

  graphFor = pkgs: { root, name, graph, lockFile, patches, vendorDir }:
    if builtins.isPath graph then graph
    else if graph == "generated" then "${generatedGraph pkgs { inherit root name lockFile patches vendorDir; }}/${graphFile}"
    else if graph != "committed" then throw "substrate/rust-tests: test graph is \"committed\" (${graphFile} in the workspace, written by `nix run .#${graphApp}`) or \"generated\" (built during evaluation, an import-from-derivation); got \"${toString graph}\""
    else if patches != null then throw "substrate/rust-tests: a patched per-crate check resolves a different graph than ${graphFile} records; select graph = \"generated\" for it"
    else if !(hasCommittedGraph root) then throw "substrate/rust-tests: ${toString root} has no ${graphFile}; write it with `nix run .#${graphApp}` and commit it, or select testMode = \"seed\""
    else committedGraph root;

  overridesFor = pkgs: { root, lockFile, env, nativeBuildInputs, buildInputs, vendorDir, patches, crateNames }:
    let
      composed = compose {
        base = pkgs.defaultCrateOverrides;
        winner = plemeOverrides pkgs.stdenv.hostPlatform.rust.rustcTarget;
      };
      members = lib.genAttrs (allMemberNames root) (n: true);
      memberDirs = lib.listToAttrs (map (m: lib.nameValuePair (memberName root m) m) (membersOf root));
      foreign = lib.listToAttrs (map (p: lib.nameValuePair p.name p) (nonRegistry lockFile root));
      flags = rustcFlagsFor root;
      patched = if patches == null then { } else patches.crates;
      layer = n: attrs:
        lib.optionalAttrs (memberDirs ? ${n}) {
          src = memberSource root memberDirs.${n};
          workspace_member = memberDirs.${n};
        }
        // lib.optionalAttrs (foreign ? ${n} && (sourceOf vendorDir foreign.${n}) != null) {
          src = sourceOf vendorDir foreign.${n};
          workspace_member = null;
        }
        // lib.optionalAttrs (patched ? ${n}) {
          src = "${patches.root}/${patched.${n}}";
          workspace_member = null;
        }
        // lib.optionalAttrs (members ? ${n} || foreign ? ${n} || patched ? ${n}) env
        // {
          dependencies = lib.filter (d: d.crateName or null != n) (attrs.dependencies or [ ]);
          nativeBuildInputs = (attrs.nativeBuildInputs or [ ]) ++ nativeBuildInputs;
          buildInputs = (attrs.buildInputs or [ ]) ++ buildInputs;
          extraRustcOpts = (attrs.extraRustcOpts or [ ]) ++ flags n;
        };
    in
    lib.genAttrs crateNames (n: attrs:
      let first = composed n attrs;
      in first // layer n (attrs // first));

  toolchainFor = pkgs: crate:
    if pkgs ? fenixRustToolchain
    then crate.override { rustc = pkgs.fenixRustToolchain; cargo = pkgs.fenixRustToolchain; }
    else crate;

  cargoOf = pkgs: if pkgs ? fenixRustToolchain then pkgs.fenixRustToolchain else pkgs.cargo;

  targetTmp = ".cargo-tmp";

  selection = testArgs:
    let
      step = acc: a:
        if acc.pending then acc // { pending = false; names = acc.names ++ [ a ]; }
        else if a == "--test" then acc // { pending = true; }
        else throw "substrate/rust-tests: a per-crate check selects test targets with `--test <name>` only; got `${a}`";
      r = lib.foldl' step { pending = false; names = [ ]; } testArgs;
    in
    if r.pending then throw "substrate/rust-tests: `--test` needs a target name" else r.names;

  mkCrateTests = pkgs: {
    root,
    name,
    member,
    others ? [ ],
    skip ? [ ],
    env ? { },
    lockFile ? root + "/Cargo.lock",
    nativeBuildInputs ? [ ],
    buildInputs ? [ ],
    preCheck ? "",
    testArgs ? [ ],
    patches ? null,
    vendorDir ? null,
    graph ? "committed",
  }:
    let
      pkg = memberName root member;
      closure = closureOf root member;
      sources = sourcePaths root (closure ++ others);
      real = lib.fileset.toSource {
        inherit root;
        fileset = lib.fileset.unions (map (p: root + "/${p}") sources);
      };
      cargoNix = import (graphFor pkgs { inherit root name graph lockFile patches vendorDir; }) {
        inherit pkgs;
        release = false;
      };
      overrides = overridesFor pkgs {
        inherit root lockFile env nativeBuildInputs buildInputs vendorDir patches;
        crateNames = lib.unique (map (c: c.crateName) (lib.attrValues cargoNix.internal.crates));
      };
      packageId = cargoNix.workspaceMembers.${pkg}.packageId;
      testId = "${packageId} (test harness)";
      own = cargoNix.internal.crates.${packageId};
      built = cargoNix.internal.builtRustCratesWithFeatures {
        packageId = testId;
        crateConfigs = cargoNix.internal.crates // {
          ${testId} = own // { dependencies = (own.dependencies or [ ]) ++ [ { name = own.crateName; inherit packageId; } ]; };
        };
        features = [ "default" ];
        runTests = true;
        buildRustCrateForPkgsFunc = p: toolchainFor p (p.buildRustCrate.override { defaultCrateOverrides = overrides; });
      };
      harness = (built.crates.${testId}.override { buildTests = true; }).overrideAttrs (o: {
        preBuild = (o.preBuild or "") + ''
          export CARGO_MANIFEST_DIR=${real}/${member}
          export CARGO=${cargoOf pkgs}/bin/cargo
          export CARGO_TARGET_TMPDIR=${targetTmp}
          eval "substrate_build_bin() $(declare -f build_bin | tail -n +2)"
          build_bin() {
            local own=(${lib.getLib built.crates.${packageId}}/lib/lib"$CRATE_NAME"-*.rlib)
            if [ -e "''${own[0]}" ]; then EXTRA_LIB="--extern $CRATE_NAME=''${own[0]}" substrate_build_bin "$@"; else substrate_build_bin "$@"; fi
          }
        '';
        passthru = (o.passthru or { }) // { library = built.crates.${packageId}; };
      });
      targets = selection testArgs;
      binaries = if targets == [ ] then [ "${harness}/tests/*" ] else map (t: "${harness}/tests/${t}") targets;
      skipArgs = lib.concatMap (s: [ "--skip" s ]) skip;
      patchNames = if patches == null then [ ] else lib.attrNames patches.crates;
    in
    pkgs.stdenv.mkDerivation (loaderPath pkgs buildInputs // env // {
      pname = "${lib.strings.sanitizeDerivationName pkg}-rust-test${lib.optionalString (patches != null) "-patched"}";
      version = "0";
      src = real;
      nativeBuildInputs = [ pkgs.jq (cargoOf pkgs) ] ++ nativeBuildInputs;
      inherit buildInputs;
      dontConfigure = true;
      buildPhase = ''
        runHook preBuild
        export HOME="$TMPDIR/home"
        mkdir -p "$HOME"
        cd ${lib.escapeShellArg member}
        export CARGO_MANIFEST_DIR="$PWD"
        mkdir -p ${targetTmp}
        ${preCheck}
        set -o pipefail
        failed=0
        : > "$TMPDIR/test.log"
        for t in ${lib.concatStringsSep " " binaries}; do
          [ -e "$t" ] || continue
          "$t" ${lib.escapeShellArgs skipArgs} 2>&1 | tee -a "$TMPDIR/test.log" || failed=1
        done
        passed=0
        for n in $(sed -n 's/^test result: ok\. \([0-9][0-9]*\) passed.*/\1/p' "$TMPDIR/test.log"); do passed=$((passed + n)); done
        [ "$failed" = 0 ] || exit 101
        runHook postBuild
      '';
      installPhase = ''
        runHook preInstall
        mkdir -p "$out"
        jq -n --argjson passed "$passed" --argjson receipt ${lib.escapeShellArg (builtins.toJSON { inherit member closure skip; mode = "per-crate"; })} '$receipt + { passed: $passed }' > "$out/receipt.json"
        runHook postInstall
      '';
      passthru = {
        inherit closure skip sources testArgs graph harness;
        testMode = "per-crate";
        seedMode = null;
        patched = patchNames;
      };
    });

  graphFresh = pkgs: { root, name, lockFile ? root + "/Cargo.lock", vendorDir ? null, graph ? committedGraph root }:
    let
      generated = generatedGraph pkgs { inherit root name lockFile vendorDir; };
      committed = graph;
    in
    pkgs.runCommand "${name}-${graphCheck}" { } ''
      if ! cmp -s ${generated}/${graphFile} ${committed}; then
        echo "${graphFile} does not match the workspace's Cargo.lock and manifests; run \`nix run .#${graphApp}\` and commit ${graphFile}" >&2
        diff -u ${committed} ${generated}/${graphFile} | head -40 >&2 || true
        exit 1
      fi
      touch "$out"
    '';

  graphWriter = pkgs: { root, name, lockFile ? root + "/Cargo.lock", vendorDir ? null }:
    let generated = generatedGraph pkgs { inherit root name lockFile vendorDir; };
    in {
      type = "app";
      program = toString (pkgs.writeShellScript "${name}-${graphApp}" ''
        test -f Cargo.lock || { echo "run ${graphApp} from the workspace root" >&2; exit 1; }
        install -m 0644 ${generated}/${graphFile} ${graphFile}
      '');
    };
in
{
  declaredSourcesOf = declaredSources;
  inherit graphFile graphApp graphCheck hasCommittedGraph testProfile rustcFlagsFor generatedGraph mkCrateTests graphFresh graphWriter;
}
