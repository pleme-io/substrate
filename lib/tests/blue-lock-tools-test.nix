{ pkgs }:
let
  inherit (pkgs) lib;
  lt = (import ../build/blue { }).lockTools { inherit pkgs; what = "fixture"; };
  other = if lt.platform == "darwin" then "linux" else "darwin";
  fails = v: !(builtins.tryEval (builtins.deepSeq v v)).success;
  names = ps: map lib.getName ps;
  results = {
    aDottedNameResolves = map (p: p.pname) (lt.resolve [ "python3Packages.six" ]) == [ "six" ];
    anUnknownNameIsRefused = fails (lt.resolve [ "no-such-tool-anywhere" ]);
    anUndeclaredPlatformKeepsTheTool = names (lt.ofManifest { tools = [ "hello" ]; }) == [ "hello" ];
    anotherPlatformDropsTheTool = lt.ofManifest { tools = [ "hello" ]; tool_platforms.hello = [ other ]; } == [ ];
    thisPlatformKeepsTheTool = names (lt.ofManifest { tools = [ "hello" ]; tool_platforms.hello = [ lt.platform ]; }) == [ "hello" ];
    noToolsIsEmpty = lt.ofManifest { } == [ ];
    aLockFileIsRead = names (lt.ofLock (builtins.toFile "Bluefile.lock" (builtins.toJSON { manifest.tools = [ "hello" ]; }))) == [ "hello" ];
  };
in
pkgs.runCommand "blue-lock-tools-test" { } ''
  ${lib.concatStringsSep "\n" (
    lib.mapAttrsToList (n: ok: if ok then "echo ok ${n}" else "echo FAIL ${n}; exit 1") results
  )}
  touch $out
''
