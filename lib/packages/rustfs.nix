{
  lib,
  pinnedRustPackage,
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
pinnedRustPackage {
  pname = "rustfs";
  inherit pin rustToolchain source releaseProfile;

  nativeBuildInputs = [ cmake perl pkg-config protobuf ];

  dontUseCmakeConfigure = true;

  cargoBuildFlags = [ "--package" "rustfs" "--bin" "rustfs" ];

  buildNoDefaultFeatures = features != null;
  buildFeatures = if features == null then [ ] else features;

  env = {
    RUSTFS_BUILD_VERSION = pin.version;
  };

  postPatch = lib.optionalString (consoleAssets != null) ''
    cp -r ${consoleAssets}/. rustfs/static/
  '';

  meta = {
    description = "S3-compatible object store";
    homepage = "https://github.com/rustfs/rustfs";
    changelog = "https://github.com/rustfs/rustfs/releases/tag/${pin.version}";
    license = lib.licenses.${pin.license};
    mainProgram = "rustfs";
    platforms = lib.platforms.unix;
  };
}
