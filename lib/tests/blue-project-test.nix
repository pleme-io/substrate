{ pkgs }:
let
  inherit (pkgs) lib;
  blue = import ../build/blue { };
  stubBidamas =
    { pkgs, blue }:
    {
      mkDistribution = { root, pkgs }: "dist:${baseNameOf root}";
      mkBlueApp = args: args;
      mkBlueWithBidamas = args: args;
    };
  rows = {
    souji = {
      level = "kakehashi/souji";
      entry = "main";
      tools = _: [ ];
    };
    heni = {
      entry = "main";
      tools = p: [ p.hello ];
    };
  };
  cmds = (blue.commands { inherit lib; }) {
    root = ./blue-project-fixture;
    commands = rows;
    blueFor = _: "the-blue";
    bidamasFor = stubBidamas;
  };
  set = cmds.setFor {
    inherit pkgs;
    blue = "the-blue";
  };
  packages = cmds.packagesFor {
    inherit pkgs;
    blue = "the-blue";
  };
  over = cmds.overlay (pkgs // { blue = "overridden"; }) pkgs;
  engine = blue.project {
    inherit lib;
    tree = ./blue-project-fixture;
  };
  overlap = builtins.tryEval (builtins.deepSeq (engine.disjoint "x" { a = 1; } { a = 2; }) true);
  apart = engine.disjoint "x" { a = 1; } { b = 2; };
  stringSrc = builtins.tryEval (
    (engine.projectFor {
      inherit pkgs;
      blue = "b";
      src = "/not/a/path";
    }).name
  );
  results = {
    everyCommandRowIsOnePackage = lib.attrNames packages == [
      "heni"
      "souji"
    ];
    aLevelIsTheUseTarget = set.souji.source == "use(\"kakehashi/souji\", [:main])\nmain\n";
    noLevelUsesTheRowName = set.heni.source == "use(\"heni\", [:main])\nmain\n";
    toolsResolveInThePackageSet = set.heni.tools == [ pkgs.hello ];
    appsComposeOverTheRootDistribution = set.heni.bidamas == "dist:blue-project-fixture";
    theOverlayReadsTheSetsBlue = over.heni.blue == "overridden";
    theEngineRefusesOverlappingOutputs = !overlap.success;
    theEngineJoinsDisjointOutputs = apart == {
      a = 1;
      b = 2;
    };
    theEngineRefusesAStringSrc = !stringSrc.success;
  };
in
pkgs.runCommand "blue-project-test" { } ''
  ${lib.concatStringsSep "\n" (
    lib.mapAttrsToList (n: ok: if ok then "echo ok ${n}" else "echo FAIL ${n}; exit 1") results
  )}
  touch $out
''
