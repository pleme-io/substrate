pkgs: { modRoot ? null, privateModules ? { } }:
{
  type = "app";
  program = "${((import ./private-modules.nix { inherit (pkgs) lib; }).build pkgs).lockApp {
    modRoot = if modRoot == null then "." else modRoot;
    inherit privateModules;
  }}/bin/go-private-lock";
}
