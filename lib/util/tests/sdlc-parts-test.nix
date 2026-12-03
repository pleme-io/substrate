let
  lib = (import <nixpkgs> { }).lib;
  sdlc = import ../sdlc-parts.nix { inherit lib; };
  app = name: { type = "app"; program = "/bin/${name}"; };
  refused = v: !(builtins.tryEval (builtins.deepSeq v v)).success;
  full = sdlc.mkVerbs {
    apps = { regen = app "regen"; release = app "release"; };
    extraApps = { check-all = app "check-all"; };
    checks = { test = "t"; };
  };
  bare = sdlc.mkVerbs { apps = { regen = app "regen"; }; aliases = false; };

  assertions = [
    { label = "the verbs are release, regen, publish, deploy and bump, named once";
      pred = sdlc.appVerbs == [ "release" "regen" "publish" "deploy" "bump" ]; }
    { label = "regen is also reachable as regenerate and regenerate-cargo-nix, the same app";
      pred = full.apps.regenerate == full.apps.regen && full.apps.regenerate-cargo-nix == full.apps.regen; }
    { label = "the aliases are configured off, not deleted";
      pred = lib.attrNames bare.apps == [ "regen" ]; }
    { label = "an app that is no verb is refused unless declared extra";
      pred = refused (sdlc.mkVerbs { apps.check-all = app "x"; }).apps; }
    { label = "an extra app keeps its name beside the verbs";
      pred = full.apps.check-all.program == "/bin/check-all" && full.apps.release.program == "/bin/release"; }
    { label = "an old name declared directly is refused, so one verb has one source";
      pred = refused (sdlc.mkVerbs { extraApps.regenerate = app "r"; }).apps; }
    { label = "a name declared both as a verb and as extra is refused";
      pred = refused (sdlc.mkVerbs { apps.release = app "a"; extraApps.release = app "b"; }).apps; }
    { label = "checks and packages pass through untouched";
      pred = full.checks == { test = "t"; } && full.packages == { }; }
  ];

  failures = builtins.filter (a: !a.pred) assertions;
in
if failures == [ ]
then { total = builtins.length assertions; passed = builtins.length assertions; }
else throw ''
  sdlc-parts-test: ${toString (builtins.length failures)} of ${toString (builtins.length assertions)} assertions failed:
  ${builtins.concatStringsSep "\n" (map (a: "  - " + a.label) failures)}
''
