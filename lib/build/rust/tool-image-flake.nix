# Complete multi-system flake outputs for a Rust CLI tool packaged as a Docker image.
# Wraps rust-tool-image.nix + eachSystem + overlays for zero-boilerplate
# consumer flakes.
#
# Usage in a flake:
#   outputs = { self, nixpkgs, crate2nix, flake-utils, substrate, forge, ... }:
#     (import "${substrate}/lib/build/rust/tool-image-flake.nix" {
#       inherit nixpkgs crate2nix flake-utils forge;
#     }) {
#       toolName = "image-sync";
#       src = self;
#       repo = "pleme-io/image-sync";
#       tag = "0.1.0";
#       extraContents = pkgs: [ pkgs.crane ];
#       architectures = ["amd64"];
#     };
#
# Apps:
#   nix run .#release  — push all arch images to ghcr.io/${repo} via forge
{
  nixpkgs,
  # Optional: only the crate2nix build path needs it. Consumers passing
  # `genBuild = true` (gen/lockfile-builder path) omit it.
  crate2nix ? null,
  flake-utils,
  fenix ? null,
  devenv ? null,
  forge ? null,
}:
{
  toolName,
  systems ? ["aarch64-darwin" "x86_64-linux" "aarch64-linux"],
  ...
} @ args:
let
  toolArgs = builtins.removeAttrs args [ "systems" ];
  flakeWrapper = import ../../util/flake-wrapper.nix { inherit nixpkgs; };
  hygiene = import ../../util/flake-hygiene.nix {
    lib = (import nixpkgs { system = "x86_64-linux"; }).lib;
  };
  # Enforce flake hygiene at evaluation time — fails fast on misconfiguration.
  # In tool flakes, src = self, so src.inputs holds the flake inputs.
  _hygieneCheck =
    if args ? src && args.src ? inputs then hygiene.enforceAll args.src.inputs
    else true;

  mkPerSystem = system: let
    rustToolImage = import ./tool-image.nix {
      inherit system nixpkgs devenv;
      crate2nix = if crate2nix != null then crate2nix.packages.${system}.default else null;
      fenix = if fenix != null then fenix else null;
      forge = if forge != null then forge.packages.${system}.default else null;
    };
  in rustToolImage toolArgs;
in
  flakeWrapper.mkFlakeOutputs {
    inherit systems mkPerSystem;
    src = args.src or null;
    extraOutputs = {
      overlays.default = final: prev: {
        ${toolArgs.toolName} = (mkPerSystem final.stdenv.hostPlatform.system).packages.default;
      };
    };
  }
