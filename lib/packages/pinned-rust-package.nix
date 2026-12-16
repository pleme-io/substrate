{ lib, makeRustPlatform, fetchFromGitHub }:
{
  pin,
  rustToolchain,
  source ? null,
  releaseProfile,
  env ? { },
  passthru ? { },
  systemLinker ? false,
  ...
}@args:
let
  rustPlatform = makeRustPlatform {
    cargo = rustToolchain;
    rustc = rustToolchain;
  };
  profileEnv = lib.mapAttrs' (k: v: lib.nameValuePair "CARGO_PROFILE_RELEASE_${lib.toUpper (builtins.replaceStrings [ "-" ] [ "_" ] k)}" (toString v)) releaseProfile;
in
rustPlatform.buildRustPackage (
  builtins.removeAttrs args [ "pin" "rustToolchain" "source" "releaseProfile" "env" "passthru" "systemLinker" ]
  // {
    inherit (pin) version cargoHash;
    src = if source != null then source else fetchFromGitHub { inherit (pin) owner repo rev hash; };
    env = env // profileEnv // lib.optionalAttrs systemLinker {
      RUSTFLAGS = "-Clinker-features=-lld -Clink-self-contained=-linker";
    };
    stripAllList = [ "bin" ];
    stripAllFlags = [ "--strip-all" "--keep-section=.dep-v0" ];
    doCheck = false;
    passthru = { inherit pin; } // passthru;
  }
)
