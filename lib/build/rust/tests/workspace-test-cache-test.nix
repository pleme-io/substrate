let
  lib = (import <nixpkgs> { }).lib;
  cache = import ../workspace-test-cache.nix { inherit lib; };
  root = ./fixtures/workspace-tests;
  files = cache.skeletonFiles root;
  paths = map (f: f.path) files;
  stub = p: lib.findFirst (f: f.path == p) null files;

  assertions = [
    { label = "a member's closure reaches the member it names only as a dev-dependency";
      pred = cache.closureOf root "wt-core" == [ "wt-core" "wt-devonly" ]; }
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
  ];

  failures = builtins.filter (a: !a.pred) assertions;
in
if failures == [ ]
then { total = builtins.length assertions; passed = builtins.length assertions; }
else throw ''
  workspace-test-cache-test: ${toString (builtins.length failures)} of ${toString (builtins.length assertions)} assertions failed:
  ${builtins.concatStringsSep "\n" (map (a: "  - " + a.label) failures)}
''
