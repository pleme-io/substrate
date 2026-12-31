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
  offenders = map (o: lib.last (lib.splitString "/lib/" o)) ((import ../systems-lock.nix { inherit lib; }).offenders helpers);

  lock = import ../systems-lock.nix { inherit lib; };
  offDarwin = lib.filter (p: systems.platforms.${p}.kernel == "darwin") systems.off;
  namesAnyPlatform = [
    "systems.nix"
    "infra/terraform-provider.nix"
    "types/foundation.nix"
    "build/rust/tool-release.nix"
    "build/rust/toolchain-systems-gate.nix"
    "build/rust/variant-abi.nix"
    "build/swift/bootstrap.nix"
    "build/zig/bootstrap.nix"
    "build/zig/zls.nix"
  ];
  relative = f: lib.removePrefix "${toString ../.}/" (toString f);
  scanned = lib.filter
    (f: lib.hasSuffix ".nix" (toString f)
      && !(lib.hasInfix "/tests/" "/${relative f}")
      && !(lib.elem (relative f) namesAnyPlatform))
    (lib.filesystem.listFilesRecursive ../.);
  darwinOffenders = map relative (lock.offendersOf offDarwin (scanned ++ [ ../../flake.nix ]));

  releaseWorkflows = [
    ../../.github/workflows/rust-binary-release.yml
    ../../.github/workflows/rust-release.yml
    ../../.github/workflows/steampipe-plugin-publish.yml
  ];
  buildsIntelMac = line: lib.hasInfix "\"x86_64-apple-darwin\"" line || lib.hasInfix "rust_target: x86_64-apple-darwin" line || (lib.hasInfix "darwin" line && lib.hasInfix "amd64" line && lib.hasInfix "suffix" line);
  behindTheInput = line: lib.hasInfix "inputs.intel-mac && " line || lib.hasInfix "inputs.intelMac && " line;
  intelLines = f: lib.filter buildsIntelMac (lib.splitString "\n" (builtins.readFile f));

  tests = [
    (testHelpers.mkTest "a-release-builds-the-intel-mac-only-when-asked"
      (lib.all (f: intelLines f != [ ] && lib.all behindTheInput (intelLines f)) releaseWorkflows)
      "a release workflow keeps its Intel Mac leg behind the intel-mac input")
    (testHelpers.mkTest "every-platform-stays-declared"
      (systems.declared == [ "aarch64-darwin" "aarch64-linux" "x86_64-darwin" "x86_64-linux" ])
      "a platform is switched off by enable = false in lib/systems.nix, never removed")
    (testHelpers.mkTest "a-platform-is-on-or-off-and-never-both"
      (lib.sort (a: b: a < b) (systems.all ++ systems.off) == systems.declared)
      "all and off split the declared platforms")
    (testHelpers.mkTest "no-builder-lists-a-mac-that-is-off"
      (lib.length scanned > 100 && darwinOffenders == [ ])
      "read lib/systems.nix in place of a Mac platform it has off: ${lib.concatStringsSep ", " darwinOffenders}")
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
