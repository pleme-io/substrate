{
  lib,
  makeRustPlatform,
  fetchFromGitHub,
  cmake,
  perl,
  pkg-config,
  protobuf,
  rustToolchain,
  pin ? lib.importJSON ./rustfs-pin.json,
  source ? null,
  features ? null,
  releaseProfile ? {
    lto = "off";
    codegen-units = "16";
    debug = "0";
  },
  consoleAssets ? null,
}:
let
  rustPlatform = makeRustPlatform {
    cargo = rustToolchain;
    rustc = rustToolchain;
  };
in
rustPlatform.buildRustPackage {
  pname = "rustfs";
  inherit (pin) version;

  src = if source != null then source else fetchFromGitHub { inherit (pin) owner repo rev hash; };
  inherit (pin) cargoHash;

  nativeBuildInputs = [ cmake perl pkg-config protobuf ];

  dontUseCmakeConfigure = true;

  cargoBuildFlags = [ "--package" "rustfs" "--bin" "rustfs" ];

  buildNoDefaultFeatures = features != null;
  buildFeatures = if features == null then [ ] else features;

  env = {
    RUSTFS_BUILD_VERSION = pin.version;
  } // lib.mapAttrs' (k: v: lib.nameValuePair "CARGO_PROFILE_RELEASE_${lib.toUpper (builtins.replaceStrings [ "-" ] [ "_" ] k)}" (toString v)) releaseProfile;

  postPatch = lib.optionalString (consoleAssets != null) ''
    cp -r ${consoleAssets}/. rustfs/static/
  '';

  stripAllList = [ "bin" ];
  stripAllFlags = [ "--strip-all" "--keep-section=.dep-v0" ];

  doCheck = false;

  passthru = { inherit pin; };

  meta = {
    description = "S3-compatible object store";
    homepage = "https://github.com/rustfs/rustfs";
    changelog = "https://github.com/rustfs/rustfs/releases/tag/${pin.version}";
    license = lib.licenses.${pin.license};
    mainProgram = "rustfs";
    platforms = lib.platforms.unix;
  };
}
