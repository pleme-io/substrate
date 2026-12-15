let
  pkgs = import <nixpkgs> { system = "x86_64-linux"; };
  lib = pkgs.lib;
  cache = import ../workspace-test-cache.nix { inherit lib; };
  rt = import ../rust-test-checks.nix { inherit lib; };
  tc = import ../test-check.nix { inherit lib; };
  single = ./fixtures/rust-test-roots/single;
  glob = ./fixtures/rust-test-roots/glob;
  singleInputs = rt.inputsFor pkgs single (rt.declOf single);
  singleChecks = (rt.mkRustTestChecks pkgs { root = single; }).checks;
  globChecks = (rt.mkRustTestChecks pkgs { root = glob; }).checks;
  surfaceOf = decl: tc.surface {
    who = "fixture";
    inherit decl;
    mode = "lockfile";
    buildDrv = pkgs.hello;
    mkTests = _: throw "unavailable";
    mkPerCrate = _: { rust-test-x = pkgs.hello; };
  };
  refused = v: !(builtins.tryEval (builtins.deepSeq v v)).success;

  assertions = [
    { label = "a lock that pins blue-lang-pkg from git names the blue url and rev";
      pred = rt.gitPin ./fixtures/rust-test-roots/blue-pin "blue-lang-pkg" == {
        url = "https://github.com/pleme-io/blue";
        rev = "360315a7e9c4fa892d52ef346b7aaeab2aa21776";
      }; }
    { label = "a branch query in a git source is not part of the url";
      pred = (rt.gitPin ./fixtures/rust-test-roots/blue-pin "blue-lang-host").url == "https://github.com/pleme-io/blue"; }
    { label = "a lock with no blue pin adds no environment";
      pred = rt.lockEnv single == { } && rt.gitPin single "blue-lang-pkg" == null; }
    { label = "a pinned blue whose project names embedSources sets BLUE_EMBED_SOURCES";
      pred = rt.projectEnv ./fixtures/blue-projects/with-embed.nix == { BLUE_EMBED_SOURCES = "/embedded"; }; }
    { label = "a pinned blue whose project predates embedSources adds no environment";
      pred = rt.projectEnv ./fixtures/blue-projects/without-embed.nix == { }; }
    { label = "a crate's checks link the seed unless the workspace selects the full copy";
      pred = lib.all (c: c.seedMode == "link") (lib.attrValues singleChecks)
        && lib.all (c: c.seedMode == "copy") (lib.attrValues (rt.mkRustTestChecks pkgs { root = single; seedMode = "copy"; }).checks); }
    { label = "a workspace that commits Cargo.test.nix gets per-crate checks and no seed, unless it declares a seed mode";
      pred = let
        ct = ./fixtures/crate-tests;
        perCrate = rt.mkRustTestChecks pkgs { root = ct; };
        seeded = rt.mkRustTestChecks pkgs { root = ct; seedMode = "link"; };
      in perCrate.seed == null && lib.all (c: c.testMode == "per-crate") (lib.attrValues perCrate.checks)
        && seeded.seed != null && lib.all (c: c.seedMode == "link") (lib.attrValues seeded.checks); }
    { label = "test-mode and test-graph are declarable in metadata.substrate.tests";
      pred = lib.elem "test-mode" rt.knownFields && lib.elem "test-graph" rt.knownFields; }
    { label = "a single package is the member \".\"";
      pred = cache.membersOf single == [ "." ]; }
    { label = "a root package's check is named for its package";
      pred = lib.attrNames singleChecks == [ "rust-test-rt-single" ]; }
    { label = "a members glob expands, and exclude removes a match";
      pred = cache.membersOf glob == [ "." "crates/a" "crates/b" ]; }
    { label = "a member turned off with a reason has no check";
      pred = lib.attrNames globChecks == [ "rust-test-a" "rust-test-rt-root" ]; }
    { label = "a root package's closure reaches its path dependency";
      pred = cache.closureOf glob "." == [ "." "crates/a" ]; }
    { label = "openssl-sys in the lock brings pkg-config and openssl";
      pred = lib.elem pkgs.pkg-config singleInputs.nativeBuildInputs && lib.elem pkgs.openssl singleInputs.buildInputs; }
    { label = "metadata.substrate.tests native-build-inputs are added";
      pred = lib.elem pkgs.protobuf singleInputs.nativeBuildInputs; }
    { label = "git is a default native input";
      pred = lib.elem pkgs.git singleInputs.nativeBuildInputs; }
    { label = "a crate's declared reads join its test source beside its closure";
      pred = lib.elem "crates/b" globChecks.rust-test-a.sources && !(lib.elem "crates/b" globChecks.rust-test-a.closure); }
    { label = "a read the workspace does not have is refused";
      pred = refused (rt.readsOf glob { reads = { a = [ "crates/nope" ]; }; }); }
    { label = "reads that are not a list of paths are refused";
      pred = refused (rt.readsOf glob { reads = { a = "crates/b"; }; }); }
    { label = "a member off without a reason is refused";
      pred = refused (rt.membersFor glob { off = [ { member = "crates/b"; } ]; }); }
    { label = "the lockfile path emits the per-crate checks by default";
      pred = lib.attrNames (surfaceOf { }) == [ "build" "rust-test-x" ]; }
    { label = "perCrate off with a reason drops them";
      pred = lib.attrNames (surfaceOf { perCrate = { enable = false; reason = "fixture"; }; }) == [ "build" ]; }
    { label = "perCrate off without a reason is refused";
      pred = refused (builtins.attrNames (surfaceOf { perCrate = { enable = false; }; })); }
    { label = "the cargo-vendored runner does not add per-crate checks beside it";
      pred = !((tc.surface { who = "f"; decl = { cargo = { }; }; mode = "lockfile"; buildDrv = pkgs.hello; mkTests = _: null; mkCargoTests = _: pkgs.hello; mkPerCrate = _: { rust-test-x = pkgs.hello; }; }) ? rust-test-x); }
    { label = "a root with no Cargo.lock gets no per-crate checks from the builder";
      pred = (rt.mkRustTestChecks pkgs { root = glob + "/crates/a"; }).checks == { }; }
    { label = "the gate refuses a root with no Cargo.lock when it requires a passed test";
      pred = refused (rt.mkRustTestGate pkgs { root = glob + "/crates/a"; }).drvPath; }
    { label = "with min-passed 0 a root with no Cargo.lock passes, named in a warning, and builds no test";
      pred = (rt.mkRustTestGate pkgs { root = glob + "/crates/a"; minPassed = 0; }).name == "rust-tests-gate-no-lock"; }
  ];

  failures = builtins.filter (a: !a.pred) assertions;
in
if failures == [ ]
then { total = builtins.length assertions; passed = builtins.length assertions; }
else throw ''
  rust-test-checks-test: ${toString (builtins.length failures)} of ${toString (builtins.length assertions)} assertions failed:
  ${builtins.concatStringsSep "\n" (map (a: "  - " + a.label) failures)}
''
