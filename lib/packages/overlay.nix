{ fenix }:
final: prev:
let
  system = final.stdenv.hostPlatform.system;
  pinnedRust = pin:
    (fenix.packages.${system}.fromManifestFile (builtins.fetchurl {
      url = "https://static.rust-lang.org/dist/channel-rust-${pin.channel}.toml";
      inherit (pin) sha256;
    })).withComponents [ "rustc" "cargo" "rust-std" ];
  pinnedRustPackage = final.callPackage ./pinned-rust-package.nix { };
  pinned = path: file:
    let pin = final.lib.importJSON file;
    in final.callPackage path {
      inherit pin pinnedRustPackage;
      rustToolchain = pinnedRust pin.rust;
    };
in
{
  rustfs = pinned ./rustfs.nix ./rustfs-pin.json;
  text-embeddings-inference = pinned ./text-embeddings-inference.nix ./text-embeddings-inference-pin.json;
  embeddingModel = final.callPackage ./embedding-model.nix { };
  embeddingModels = builtins.mapAttrs
    (_: m: final.embeddingModel ({ inherit (m) repo revision hash task; dims = m.dims or null; } // final.lib.optionalAttrs (m ? files) { inherit (m) files; }))
    (final.lib.importJSON ./embedding-models.json);
}
