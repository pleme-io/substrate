{ lib, rustTool, system }:

let
  testHelpers = import ../../../util/test-helpers.nix { inherit lib; };
  outputs = rustTool { src = ./fixtures/workspace-root-crate; };

  tests = [
    (testHelpers.mkTest "a-root-crate-may-inherit-its-version-and-repository"
      (outputs.packages.${system} ? workspace-root-fixture)
      "a [package] at the workspace root takes version and repository from [workspace.package]")
  ];

  result = testHelpers.runTests tests;

in {
  inherit (result) total passCount failCount allPassed failures summary;
  inherit tests result;

  asCheck = testHelpers.mkAsCheck { name = "workspace-root-crate-test"; label = "workspace-root-crate"; } result;
}
