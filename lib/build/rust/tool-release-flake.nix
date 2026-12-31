# Complete multi-system flake outputs for a Rust CLI tool.
# Wraps rust-tool-release.nix + eachSystem + overlays for zero-boilerplate
# consumer flakes.
#
# Usage in a flake:
#   outputs = { self, nixpkgs, crate2nix, flake-utils, substrate, ... }:
#     (import "${substrate}/lib/rust-tool-release-flake.nix" {
#       inherit nixpkgs crate2nix flake-utils;
#     }) {
#       toolName = "kindling";
#       src = self;
#       repo = "pleme-io/kindling";
#     };
#
# Module trio (NixOS + nix-darwin + home-manager): pass `module = { ... }` to
# auto-emit nixosModules.default / darwinModules.default / homeManagerModules.default.
# See substrate/lib/module-trio.nix for the spec shape. Example:
#
#   {
#     toolName = "namimado";
#     src = self;
#     module = {
#       description = "Namimado desktop browser";
#       withMcp = true; withHttp = true; withSystemDaemon = false;
#     };
#   };
{
  nixpkgs,
  crate2nix,
  flake-utils,
  fenix ? null,
  fenixFromSubstrate ? true,
  devenv ? null,
  forge ? null,
  # Substrate-bound gen flake input. When supplied, the consumer's
  # outputs include `apps.{lock,build-spec,plan,confirm,diff,sbom}`
  # — every Adapter verb wired as a flake app for free.
  gen ? null,
}:
{
  toolName,
  systems ? (import ../../systems.nix).darwin ++ ["x86_64-linux" "aarch64-linux"],
  module ? null,
  ...
} @ args:
let
  toolArgs = builtins.removeAttrs args [ "systems" "module" ];
  flakeWrapper = import ../../util/flake-wrapper.nix { inherit nixpkgs; };
  hygiene = import ../../util/flake-hygiene.nix {
    lib = (import nixpkgs { system = "x86_64-linux"; }).lib;
  };
  pkgsLib = (import nixpkgs { system = "x86_64-linux"; }).lib;
  # Enforce flake hygiene at evaluation time — fails fast on misconfiguration.
  # In tool flakes, src = self, so src.inputs holds the flake inputs.
  _hygieneCheck =
    if args ? src && args.src ? inputs then hygiene.enforceAll args.src.inputs
    else true;

  # Auto-fetch gen from substrate's source-pin when consumer didn't
  # pass one — closes the substrate-doesn't-know-about-gen class for
  # tool-shape flakes. Same pattern as workspace-release-flake.nix.
  # The rev resolves from `gen-pin.json` (NOT from flake.lock — gen is
  # no longer a flake input, which broke the substrate↔gen lock cycle).
  # `gen-pin.json` is the single source of truth for the gen pin; the
  # IFD-time `getFlake` against the locked rev does NOT grow any lock.
  genPin = builtins.fromJSON (builtins.readFile ../gen-pin.json);
  genRev = genPin.rev;
  effectiveGen =
    if gen != null then gen
    else (import ../../util/pinned-flake.nix { }).atRev { repo = "gen"; rev = genRev; };

  mkPerSystem = system: let
    rustTool = import ./tool-release.nix {
      inherit system nixpkgs devenv;
      crate2nix = crate2nix.packages.${system}.default;
      fenix = import ./fenix-resolve.nix {
        inherit fenix fenixFromSubstrate;
        src = args.src or null;
      };
      forge = if forge != null then forge.packages.${system}.default else null;
      # gen is wired in AS A BUILD TOOL for the IFD auto-regen path.
      # Prefer the `host-tool` output (native dynamic, no pkgsStatic)
      # over `default` (which may be a static-musl cross-build for
      # linux systems and fail under crate-compat walls like
      # notify/mio). Fall back to `default` for gen versions that
      # haven't published host-tool yet.
      gen = effectiveGen.packages.${system}.host-tool or effectiveGen.packages.${system}.default;
    };
  in rustTool toolArgs;

  # Module trio is built by mk-rust-tool-flake.nix (one layer up)
  # which has the spec's pickedMember context and can look up
  # `spec.flake_metadata.${pickedMember}.module_trio` correctly even
  # when the package name and the tool/binary name differ (e.g.
  # hibikine package shipping the `hibiki` binary). When that layer
  # finds a spec-driven trio, it passes it as `module` to this file.
  # Direct callers of tool-release-flake.nix supply `module = { ... }`
  # explicitly. Either way, the `module` arg is the only source of
  # trio config this file needs to consult.
  trio =
    if module == null then null
    else (import ../../module-trio.nix { lib = pkgsLib; }).mkModuleTrio (
      {
        name = module.name or toolName;
        description = module.description or "${toolName} CLI tool";
        packageAttr = module.packageAttr or toolName;
      } // (builtins.removeAttrs module [ "name" "description" "packageAttr" ])
    );

  moduleOutputs = if trio == null then {} else {
    homeManagerModules.default = trio.homeManagerModule;
    nixosModules.default = trio.nixosModule;
    darwinModules.default = trio.darwinModule;
  };
in
  flakeWrapper.mkFlakeOutputs {
    inherit mkPerSystem;
    systems = (import ./toolchain-systems.nix { fenix = (import ./fenix-resolve.nix { inherit fenix fenixFromSubstrate; src = args.src or null; }); }).among systems;
    # The spec names prose too, so its check reads the tree the tests read.
    src = if (args.testSrc or null) != null then args.testSrc else args.src or null;
    extraOutputs = {
      overlays.default = final: prev: {
        ${toolArgs.toolName} = (mkPerSystem final.stdenv.hostPlatform.system).packages.default;
      };
    } // moduleOutputs;
  }
