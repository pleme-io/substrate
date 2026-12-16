# blue builders: the family evaluates with a stub toolchain and refuses the
# arguments it cannot work without. Eval-only: nothing here builds blue.
{ pkgs }:
let
  inherit (pkgs) lib;
  stubJoin = args: args;
  stubRun = _name: _attrs: _script: "built";
  builders = (import ../build/blue { }).bidamas {
    inherit lib;
    runCommand = stubRun;
    symlinkJoin = stubJoin;
    makeBinaryWrapper = "wrapper";
  };
  joined = builders.mkBluePath {
    bidamas = {
      a = "pa";
      b = "pb";
    };
  };
  noJoin = (import ../build/blue { }).bidamas {
    inherit lib;
    runCommand = stubRun;
  };
  refused = builtins.tryEval (noJoin.mkBluePath { bidamas = { }; }).paths;
  real = (import ../build/blue { }).bidamas {
    inherit lib;
    inherit (pkgs) runCommand symlinkJoin makeBinaryWrapper;
    blue = pkgs.hello;
  };
  builtSource = builtins.tryEval (builtins.deepSeq
    (real.mkBidama { name = "built"; blue = pkgs.hello; src = pkgs.runCommand "built-src" { } "mkdir $out"; }).drvPath true);
  committed = builtins.tryEval (builtins.deepSeq
    (real.mkBidama { name = "refusal_dep"; blue = pkgs.hello; src = ../build/blue/bidama-refusal-fixture/refusal_dep; }).drvPath true);
  appOf = check: real.mkBlueApp ({ blue = pkgs.hello; bidamas = { }; name = "a"; source = "def main()\n  1\nend\n"; } // lib.optionalAttrs (check != null) { inherit check; });
  ownedGate = (real.mkCollisionCheck { blue = pkgs.hello; bidamas = { }; owned = [ "a" ]; scope = "namespace"; }).buildCommand;
  results = {
    joinsEveryBidamaIntoOnePath = joined.paths == [
      "pa"
      "pb"
    ];
    namesThePathBlueDash = joined.name == "blue-path";
    refusesWithoutSymlinkJoin = !refused.success;
    aDerivationOutputSourceIsRefusedWhileEvaluating = !builtSource.success;
    aCommittedSourceWithItsLockEvaluates = committed.success && committed.value;
    anAppRunsBlueCheckByDefault = lib.hasInfix "bin/blue check" (appOf null).buildCommand;
    anAppWithCheckOffBuildsWithNoBlueStep = !(lib.hasInfix "bin/blue check" (appOf false).buildCommand);
    theOwnedCollisionGateReadsARecordsPackageWithRetsuFirst = lib.hasInfix ":contains, :first" ownedGate && lib.hasInfix "first(r)" ownedGate && !(lib.hasInfix "pkg_name" ownedGate);
    theAppCheckIsItsOwnDerivation = lib.hasInfix "bin/blue check" (real.mkAppCheck { blue = pkgs.hello; bidamas = { }; name = "c"; program = ./blue-project-app-fixture/hello.b; }).buildCommand;
  };
in
pkgs.runCommand "blue-builders-test" { } ''
  ${lib.concatStringsSep "\n" (
    lib.mapAttrsToList (n: ok: if ok then "echo ok ${n}" else "echo FAIL ${n}; exit 1") results
  )}
  touch $out
''
