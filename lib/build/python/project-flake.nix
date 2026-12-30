# Complete multi-system flake outputs for a Python project.
# Wraps project.nix + eachSystem for zero-boilerplate consumer flakes.
#
# Usage in a flake (substrate's own nixpkgs):
#   {
#     inputs.substrate.url = "github:pleme-io/substrate";
#     outputs = { self, substrate, ... }: substrate.python.service { src = self; };
#   }
#
# Usage with another nixpkgs:
#   (import "${substrate}/lib/build/python/project-flake.nix" {
#     inherit nixpkgs substrate;
#   }) { src = self; kind = "library"; }
#
# A repository of several projects, named in its neat.toml:
#   outputs = { self, substrate, ... }: substrate.python.workspace { src = self; };
#
# Takes every parameter of mkPythonProject (of mkPythonWorkspace for the workspace), plus:
#   systems     — default: x86_64-linux, aarch64-linux, aarch64-darwin
#   perSystem   — pkgs: { } of parameters that hold packages (checkInputs,
#                 shellPackages, overrides); for the workspace under perMember
{
  nixpkgs,
  substrate,
  builder ? "mkPythonProject",
}:
{
  src,
  systems ? [ "x86_64-linux" "aarch64-linux" "aarch64-darwin" ],
  perSystem ? _: { },
  ...
} @ args:
let
  inherit (nixpkgs) lib;
  flakeWrapper = import ../../util/flake-wrapper.nix { inherit nixpkgs; };

  mkPerSystem = lib.genAttrs systems (system:
    let
      pkgs = import nixpkgs { inherit system; };
    in
    (substrate.libFor { inherit pkgs system; fenix = substrate.inputs.fenix.packages.${system}; }).${builder}
      (removeAttrs args [ "systems" "perSystem" ] // perSystem pkgs));
in
flakeWrapper.mkFlakeOutputs {
  inherit systems src;
  mkPerSystem = system: mkPerSystem.${system};
}
