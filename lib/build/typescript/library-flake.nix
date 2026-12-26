# Complete multi-system flake outputs for a TypeScript library.
# Wraps typescript-library.nix + eachSystem for zero-boilerplate consumer flakes.
#
# Usage in a flake:
#   outputs = { self, nixpkgs, dream2nix, substrate, ... }:
#     (import "${substrate}/lib/typescript-library-flake.nix" {
#       inherit nixpkgs dream2nix substrate;
#     }) {
#       inherit self;
#       name = "pleme-ui-components";
#     };
{
  nixpkgs,
  dream2nix,
  substrate,
  devenv ? null,
}:
{
  name,
  self,
  systems ? ["x86_64-linux" "aarch64-linux" "aarch64-darwin"],
  ...
} @ args:
let
  libArgs = builtins.removeAttrs args ["self" "systems"];
  flakeWrapper = import ../../util/flake-wrapper.nix { inherit nixpkgs; };
  hygiene = import ../../util/flake-hygiene.nix {
    lib = (import nixpkgs { system = "x86_64-linux"; }).lib;
  };
  # Enforce flake hygiene at evaluation time — fails fast on misconfiguration.
  _hygieneCheck = if self ? inputs then hygiene.enforceAll self.inputs else true;

  mkPerSystem = system:
    (import ./library.nix {
      inherit system nixpkgs dream2nix devenv;
    }) (libArgs // { src = self; });
in
  flakeWrapper.mkFlakeOutputs {
    inherit systems mkPerSystem;
    src = self;
  }
