# terraform-provider.nix — one Terraform provider from its source, hardened.
#
# A released provider binary carries the Go and the golang.org/x modules of the day it was
# made. An image that ships it fails a zero-CVE scan on those and not on the provider. So a
# provider is built here, with the package set the caller hardened (its Go toolchain) and
# every module in the floor raised, and its symbol table is kept for the scanner to read.
#
#   tfProvider = import "${substrate}/lib/build/go/terraform-provider.nix" { inherit lib; };
#   google = tfProvider.mkTerraformProvider pkgs {
#     name = "google"; owner = "hashicorp"; version = "8.12.0";
#     hash = "sha256-..."; vendorHash = "sha256-...";
#   };
#
# Required: name, owner, version, hash, vendorHash.
# Optional: repo (terraform-provider-<name>), rev (v<version>), patches, binary (the name
#   `go build` gives it, when that is another one), moreRequires (floors of this provider
#   alone), raiseModules (off for a source that pins its modules by a patch).
{ lib }:
let
  floor = import ../../security/go-module-floor.nix { inherit lib; };
  inherit
    (import ../../security/cve-mitigations/terraform-providers-go-module-floor.nix { inherit lib; })
    meta
    ;
in
rec {
  requires = meta.requires;

  # What `buildGoModule` is given. Pure, so a test reads it without a build.
  providerArgs =
    {
      name,
      owner,
      version,
      hash ? null,
      vendorHash,
      repo ? "terraform-provider-${name}",
      rev ? "v${version}",
      patches ? [ ],
      binary ? "terraform-provider-${name}",
      moreRequires ? { },
      raiseModules ? true,
    }:
    {
      source = {
        inherit owner repo rev hash;
      };
      floors = if raiseModules then requires // moreRequires else { };
      build = {
        pname = "terraform-provider-${name}";
        inherit version vendorHash patches;
        subPackages = [ "." ];
        doCheck = false;
        ldflags = [ "-w" ];
        # A source with a vendor tree of its own would hide the raised modules.
        postPatch = "rm -rf vendor";
        postInstall = lib.optionalString (binary != "terraform-provider-${name}") ''
          mv $out/bin/${binary} $out/bin/terraform-provider-${name}
        '';
        meta.mainProgram = "terraform-provider-${name}";
      };
    };

  mkTerraformProvider =
    pkgs: spec:
    let
      args = providerArgs spec;
      raise =
        if args.floors == { } then
          drv: drv
        else
          floor.withGoModuleFloor {
            requires = args.floors;
            inherit (args.build) vendorHash;
          };
    in
    floor.withGoSymbolTable (
      raise (pkgs.buildGoModule (args.build // { src = pkgs.fetchFromGitHub args.source; }))
    );

  # Rows in, providers out: `{ google = { owner = …; … }; }`.
  mkTerraformProviders = pkgs: lib.mapAttrs (name: row: mkTerraformProvider pkgs (row // { inherit name; }));
}
