{ pkgs, go ? pkgs.go }:
let
  tool = (pkgs.buildGoModule.override { inherit go; }) {
    pname = "go-vendor-hash";
    version = "0.1.0";
    src = ./vendor-hash;
    vendorHash = null;
    doCheck = true;
    meta.mainProgram = "go-vendor-hash";
  };
  wrapped = pkgs.writeShellApplication {
    name = "go-vendor-hash";
    runtimeInputs = [ go ];
    text = ''exec ${tool}/bin/go-vendor-hash "$@"'';
  };
in
{
  inherit tool;
  app = { type = "app"; program = "${wrapped}/bin/go-vendor-hash"; };
}
