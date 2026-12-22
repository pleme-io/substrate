{ lib }:

let
  testHelpers = import ../util/test-helpers.nix { inherit lib; };
  systems = import ../systems.nix;
  helpers = [
    ../util/monorepo-flake.nix
    ../typescript-tool-flake.nix
    ../workspace/managed-flake.nix
    ../infra/constellation-platform-infra-flake.nix
    ../infra/pangea-infra-flake.nix
    ../service/image-release.nix
    ../iroha/component-flake.nix
    ../build/ruby/gem-flake.nix
    ../build/estante/flake.nix
    ../build/tatara/program-flake.nix
    ../../templates/fleet/flake.nix
  ];
  off = lib.filter (p: !(lib.elem p systems.linux)) [ "aarch64-linux" ];
  listed = p: line:
    let t = lib.trim line; in
    !(lib.hasPrefix "#" t) && lib.hasInfix ''"${p}"'' t && !(lib.hasPrefix ''"${p}" ='' t);
  quoted = p: f: lib.any (listed p) (lib.splitString "\n" (builtins.readFile f));
  offenders = lib.concatMap (p: map (f: "${baseNameOf (dirOf f)}/${baseNameOf f}: ${p}") (lib.filter (quoted p) helpers)) off;

  tests = [
    (testHelpers.mkTest "linux-is-declared-once-and-all-is-darwin-then-linux"
      (systems.all == systems.darwin ++ systems.linux && systems.linux != [ ])
      "lib/systems.nix declares linux, darwin and all = darwin ++ linux")
    (testHelpers.mkTest "no-helper-default-names-a-linux-platform-that-is-off"
      (offenders == [ ])
      "a substrate helper names a Linux platform lib/systems.nix has off: ${lib.concatStringsSep ", " offenders}")
    (testHelpers.mkTest "every-helper-reads-the-declaration"
      (lib.all (f: lib.hasInfix "systems.nix" (builtins.readFile f) || lib.hasInfix "lib.systems" (builtins.readFile f)) helpers)
      "each helper's default Linux platforms come from lib/systems.nix")
  ];

  result = testHelpers.runTests tests;
in
{
  inherit (result) total passCount failCount allPassed failures summary;
  inherit tests result;
  asCheck = testHelpers.mkAsCheck { name = "linux-platforms-test"; label = "linux-platforms"; } result;
}
