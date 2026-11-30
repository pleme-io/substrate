{ lib, nixpkgs, system }:

let
  testHelpers = import ../../../util/test-helpers.nix { inherit lib; };
  fixture = ./fixtures/library-virtual-workspace;
  rustLibrary = import ../library.nix {
    inherit nixpkgs system;
    crate2nix = null;
    nixLib.rustOverlays.${system}.rust = _: _: { };
  };
  outputs = args: rustLibrary ({ src = fixture; } // args);
  throws = v: !(builtins.tryEval (builtins.deepSeq v v)).success;

  tests = [
    (testHelpers.mkTest "a-virtual-workspace-member-is-built-by-name"
      ((outputs { name = "vlib"; }).packages.default == "vlib-member-build")
      "a Cargo.nix with no rootCrate must build the workspace member the library names")
    (testHelpers.mkTest "the-root-crate-wins-when-present"
      ((outputs { name = "vlib"; cargoNix = fixture + "/Cargo-root.nix"; }).packages.default == "vlib-root-build")
      "a package at the workspace root stays the built crate")
    (testHelpers.mkTest "an-unknown-member-throws"
      (throws (outputs { name = "absent"; }).packages.default)
      "a name that is neither the root crate nor a member must throw, never build something else")
  ];

  result = testHelpers.runTests tests;

in {
  inherit (result) total passCount failCount allPassed failures summary;
  inherit tests result;

  asCheck = testHelpers.mkAsCheck { name = "library-virtual-workspace-test"; label = "library-virtual-workspace"; } result;
}
