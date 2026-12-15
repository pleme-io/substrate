{ fenix }:
final: prev:
let
  system = final.stdenv.hostPlatform.system;
  rustfsPin = final.lib.importJSON ./rustfs-pin.json;
  pinnedRust = pin:
    (fenix.packages.${system}.fromManifestFile (builtins.fetchurl {
      url = "https://static.rust-lang.org/dist/channel-rust-${pin.channel}.toml";
      inherit (pin) sha256;
    })).withComponents [ "rustc" "cargo" "rust-std" ];
in
{
  rustfs = final.callPackage ./rustfs.nix {
    pin = rustfsPin;
    rustToolchain = pinnedRust rustfsPin.rust;
  };
}
