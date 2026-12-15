{ lib }:

let
  cache = import ./workspace-test-cache.nix { inherit lib; };

  table = {
    "openssl-sys" = { native = [ "pkg-config" ]; build = [ "openssl" ]; };
    "libsqlite3-sys" = { native = [ "pkg-config" ]; build = [ "sqlite" ]; };
    "libz-sys" = { native = [ "pkg-config" ]; build = [ "zlib" ]; };
    "libgit2-sys" = { native = [ "pkg-config" ]; };
    "libssh2-sys" = { native = [ "pkg-config" ]; build = [ "openssl" ]; };
    "curl-sys" = { native = [ "pkg-config" ]; build = [ "curl" "openssl" ]; };
    "pq-sys" = { build = [ "libpq" ]; };
    "prost-build" = { native = [ "protobuf" ]; };
    "protobuf-codegen" = { native = [ "protobuf" ]; };
    "cmake" = { native = [ "cmake" ]; };
    "aws-lc-sys" = { native = [ "cmake" "perl" ]; };
    "rdkafka-sys" = { native = [ "cmake" "pkg-config" ]; build = [ "zlib" ]; };
    "bindgen" = { native = [ "rustPlatform.bindgenHook" ]; };
    "libdbus-sys" = { native = [ "pkg-config" ]; build = [ "dbus" ]; };
    "alsa-sys" = { native = [ "pkg-config" ]; build = [ "alsa-lib" ]; };
    "libudev-sys" = { native = [ "pkg-config" ]; build = [ "systemd" ]; };
    "yeslogic-fontconfig-sys" = { native = [ "pkg-config" ]; build = [ "fontconfig" ]; };
    "servo-fontconfig-sys" = { native = [ "pkg-config" ]; build = [ "fontconfig" "freetype" ]; };
    "freetype-sys" = { native = [ "pkg-config" ]; build = [ "freetype" ]; };
    "wayland-sys" = { native = [ "pkg-config" ]; build = [ "wayland" ]; };
    "xkbcommon-sys" = { native = [ "pkg-config" ]; build = [ "libxkbcommon" ]; };
    "x11-dl" = { native = [ "pkg-config" ]; };
    "zstd-sys" = { native = [ "pkg-config" ]; };
    "lzma-sys" = { native = [ "pkg-config" ]; build = [ "xz" ]; };
    "bzip2-sys" = { native = [ "pkg-config" ]; build = [ "bzip2" ]; };
    "onig_sys" = { native = [ "pkg-config" ]; build = [ "oniguruma" ]; };
    "hidapi" = { native = [ "pkg-config" ]; build = [ "systemd" ]; };
    "gpgme-sys" = { native = [ "pkg-config" ]; build = [ "gpgme" ]; };
  };

  defaultNative = [ "git" ];

  knownFields = [ "native-build-inputs" "build-inputs" "skip" "env" "off" "reads" "seed-mode" "test-mode" "test-graph" ];

  asPath = root:
    if builtins.isPath root then root
    else /. + builtins.unsafeDiscardStringContext (toString root);

  manifest = root: lib.importTOML (root + "/Cargo.toml");

  declOf = root:
    let
      m = manifest root;
      decl = m.workspace.metadata.substrate.tests or m.package.metadata.substrate.tests or { };
      unknown = lib.filter (f: !(lib.elem f knownFields)) (lib.attrNames decl);
    in
    if unknown != [ ]
    then throw "substrate/rust-tests: ${toString root}/Cargo.toml metadata.substrate.tests has unknown field(s) ${lib.concatStringsSep ", " unknown}; known: ${lib.concatStringsSep ", " knownFields}"
    else decl;

  lockNames = root:
    if builtins.pathExists (root + "/Cargo.lock")
    then lib.unique (map (p: p.name) ((lib.importTOML (root + "/Cargo.lock")).package or [ ]))
    else [ ];

  gitPin = root: name:
    let
      lock = root + "/Cargo.lock";
      hit =
        if builtins.pathExists lock
        then lib.findFirst (p: p.name == name && lib.hasPrefix "git+" (p.source or "")) null ((lib.importTOML lock).package or [ ])
        else null;
      parts = lib.splitString "#" (lib.removePrefix "git+" hit.source);
    in
    if hit == null then null
    else { url = lib.head (lib.splitString "?" (lib.head parts)); rev = lib.last parts; };

  blueProject = pin: "${builtins.fetchGit { inherit (pin) url rev; allRefs = true; }}/nix/project.nix";

  lockEnv = root:
    let pin = gitPin root "blue-lang-pkg";
    in
    if pin == null then { }
    else
      let project = blueProject pin;
      in lib.optionalAttrs (builtins.pathExists project) (projectEnv project);

  projectEnv = project:
    let p = import project { inherit lib; };
    in lib.optionalAttrs (p ? embedSources) { BLUE_EMBED_SOURCES = p.embedSources; };

  resolve = pkgs: who: name:
    let path = lib.splitString "." name;
    in
    if lib.hasAttrByPath path pkgs then lib.getAttrFromPath path pkgs
    else throw "substrate/rust-tests: ${who} names `${name}`, which this nixpkgs does not have";

  available = pkgs: drv: !(drv ? meta) || lib.meta.availableOn pkgs.stdenv.hostPlatform drv;

  inputsIn = nativePkgs: hostPkgs: root: decl:
    let
      who = toString root;
      hits = lib.filter (n: table ? ${n}) (lockNames root);
      names = field: extra: lib.unique (lib.concatMap (n: table.${n}.${field} or [ ]) hits ++ extra);
      pick = set: list: lib.filter (available set) (map (resolve set who) list);
    in
    {
      nativeBuildInputs = pick nativePkgs (names "native" (defaultNative ++ decl."native-build-inputs" or [ ]));
      buildInputs = pick hostPkgs (names "build" (decl."build-inputs" or [ ]));
    };

  inputsFor = pkgs: inputsIn pkgs pkgs;

  offOf = root: decl:
    map
      (o:
        if !(builtins.isAttrs o) || !(o ? member) || (o.reason or "") == ""
        then throw "substrate/rust-tests: ${toString root} metadata.substrate.tests.off entries are { member = \"<dir>\", reason = \"<why its tests cannot run in a nix sandbox>\" }; a member turned off without a reason is refused"
        else o.member)
      (decl.off or [ ]);

  readsOf = root: decl:
    lib.mapAttrs
      (crate: paths:
        if !(builtins.isList paths) || !(lib.all builtins.isString paths)
        then throw "substrate/rust-tests: ${toString root} metadata.substrate.tests.reads.${crate} is a list of workspace paths its tests read beyond the crates they depend on (\".\" is the whole tree)"
        else map
          (p:
            if p == "." || builtins.pathExists (root + "/${p}") then p
            else throw "substrate/rust-tests: ${toString root} metadata.substrate.tests.reads.${crate} names `${p}`, which the workspace does not have")
          paths)
      (decl.reads or { });

  membersFor = root: decl:
    let off = offOf root decl;
    in lib.filter (m: !(lib.elem m off)) (cache.membersOf root);

  mkRustTestChecks = pkgs: {
    root,
    name ? null,
    nativeBuildInputs ? [ ],
    buildInputs ? [ ],
    skip ? { },
    env ? { },
    seedMode ? null,
    testMode ? null,
    graph ? null,
  }:
    let
      r = asPath root;
      decl = declOf r;
      found = inputsFor pkgs r decl;
      m = manifest r;
    in
    if !(builtins.pathExists (r + "/Cargo.lock")) then { seed = null; checks = { }; }
    else cache.mkMemberChecks pkgs {
      root = r;
      name = lib.strings.sanitizeDerivationName (if name != null then name else m.package.name or (baseNameOf (toString r)));
      members = membersFor r decl;
      skip = (decl.skip or { }) // skip;
      reads = readsOf r decl;
      seedMode = if seedMode != null then seedMode else decl."seed-mode" or null;
      testMode = if testMode != null then testMode else decl."test-mode" or null;
      graph = if graph != null then graph else decl."test-graph" or null;
      env = lockEnv r // (decl.env or { }) // env;
      nativeBuildInputs = lib.unique (found.nativeBuildInputs ++ nativeBuildInputs);
      buildInputs = lib.unique (found.buildInputs ++ buildInputs);
    };

  mkRustTestGate = pkgs: { minPassed ? 1, ... }@args:
    let
      noLock = "substrate/rust-tests: ${toString args.root} has no Cargo.lock; its tests cannot be pinned and run as nix checks until one is committed";
    in
    if !(builtins.pathExists (asPath args.root + "/Cargo.lock"))
    then
      (if minPassed > 0 then throw noLock
      else builtins.trace "warning: ${noLock}" (pkgs.runCommand "rust-tests-gate-no-lock" { } ''
        echo ${lib.escapeShellArg noLock} >&2
        mkdir -p "$out"
        echo 0 > "$out/total"
      ''))
    else let built = mkRustTestChecks pkgs (builtins.removeAttrs args [ "minPassed" ]);
    in gateOver pkgs { inherit minPassed; inherit (built) checks seed; };

  gateOver = pkgs: { checks, minPassed ? 1, seed ? null }:
    let
      receipts = lib.mapAttrsToList (n: c: "${n}=${c}/receipt.json") checks;
    in
    pkgs.runCommand "rust-tests-gate" {
      nativeBuildInputs = [ pkgs.jq ];
      passthru = { inherit checks seed; };
    } ''
      mkdir -p "$out"
      total=0
      unknown=0
      for row in ${lib.escapeShellArgs receipts}; do
        n=$(jq -r ".passed // -1" "''${row#*=}")
        echo "''${row%%=*}: $n passed"
        echo "''${row%%=*} $n" >> "$out/passed.tsv"
        if [ "$n" -lt 0 ]; then unknown=1; else total=$((total + n)); fi
      done
      touch "$out/passed.tsv"
      echo "$total" > "$out/total"
      echo "rust tests: $total passed across ${toString (lib.length receipts)} crate(s)"
      if [ "$unknown" = 0 ] && [ "$total" -lt ${toString minPassed} ]; then
        echo "rust tests: $total passed, fewer than the ${toString minPassed} this gate requires" >&2
        exit 1
      fi
    '';
in
{
  inherit table knownFields asPath declOf inputsIn inputsFor readsOf membersFor gitPin lockEnv projectEnv mkRustTestChecks mkRustTestGate gateOver;
}
