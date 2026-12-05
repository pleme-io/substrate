# workspace-test-cache.nix — a workspace's Rust tests as one check per member,
# every check reusing one compiled dependency graph from the nix store.
#
# `{ lib }` → { membersOf, skeletonFiles, closureOf, mkTestSeed, mkMemberTests,
#              checkName, checkNameIn, crateKey, defaultOthers, mkMemberChecks }.
#
# The seed compiles every member's test profile once over a skeleton of the
# workspace: each member's manifest with stub targets, so the registry graph
# is compiled for exactly the feature sets each `cargo test -p <member>`
# resolves, and nothing else. A member's check copies the seed's target
# directory and runs `cargo test -p <member>` over the real sources of the
# members it reaches (normal, build and dev path dependencies) with every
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
      fold = acc: p: if p == ".." then lib.init acc else acc ++ [ p ];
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

  common = pkgs: { lockFile, nativeBuildInputs ? [ ], buildInputs ? [ ] }:
    let
      cargoDeps = pkgs.rustPlatform.importCargoLock {
        inherit lockFile;
        allowBuiltinFetchGit = true;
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
      '';
    };

  memberName = root: member: (manifestOf root member).package.name;

  allMemberNames = root: map (memberName root) (membersOf root);

  ignoredTops = [ "target" ".git" "result" ".direnv" ".devenv" ];

  rootEntries = root:
    lib.attrNames (lib.filterAttrs (n: _: !(lib.elem n ignoredTops)) (builtins.readDir root));

  sourcePaths = root: rels:
    lib.unique (lib.concatMap (p: if p == "." then rootEntries root else [ p ]) rels);

  mkTestSeed = pkgs: { root, name, members, lockFile ? root + "/Cargo.lock", nativeBuildInputs ? [ ], buildInputs ? [ ] }:
    pkgs.stdenv.mkDerivation ((common pkgs { inherit lockFile nativeBuildInputs buildInputs; }) // {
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

  mkMemberTests = pkgs: {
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
  }:
    let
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
    pkgs.stdenv.mkDerivation ((common pkgs { inherit lockFile nativeBuildInputs buildInputs; }) // env // {
      pname = "${lib.strings.sanitizeDerivationName pkg}-rust-test";
      version = "0";
      inherit src;
      configurePhase = ''
        runHook preConfigure
        mkdir -p "$CARGO_TARGET_DIR"
        cp -a ${seed}/target/. "$CARGO_TARGET_DIR"/
        chmod -R u+w "$CARGO_TARGET_DIR"
        stamp="$TMPDIR/seed-stamp"
        touch "$stamp"
        find "$CARGO_TARGET_DIR" -exec touch -h -r "$stamp" {} +
        ${lib.concatMapStringsSep "\n" (n: "rm -rf \"$CARGO_TARGET_DIR\"/debug/.fingerprint/${n}-*") (allMemberNames root)}
        export HOME="$TMPDIR/home"
        mkdir -p "$HOME"
        runHook postConfigure
      '';
      buildPhase = ''
        runHook preBuild
        ${preCheck}
        set -o pipefail
        cargo test --frozen --no-fail-fast -p ${pkg} -- ${lib.escapeShellArgs skipArgs} 2>&1 | tee "$TMPDIR/test.log"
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
      passthru = { inherit closure skip sources; };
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
  }:
    let
      seed = mkTestSeed pkgs {
        inherit root name members buildInputs;
        nativeBuildInputs = seedNativeBuildInputs;
      };
      checkOf = member: lib.nameValuePair (checkNameIn root member) (mkMemberTests pkgs {
        inherit root name member seed env nativeBuildInputs buildInputs;
        others = others ++ reads.${crateKey root member} or [ ];
        skip = skip.${crateKey root member} or [ ];
      });
    in
    {
      inherit seed;
      checks = lib.listToAttrs (map checkOf members);
    };
in
{
  inherit common membersOf skeletonFiles closureOf mkTestSeed mkMemberTests checkName checkNameIn crateKey defaultOthers mkMemberChecks;
}
