{
  lib,
  pinnedRustPackage,
  pkg-config,
  openssl,
  rustToolchain,
  pin ? lib.importJSON ./text-embeddings-inference-pin.json,
  source ? null,
  features ? [ "candle" "http" ],
  releaseProfile ? {
    lto = "off";
    codegen-units = "16";
    debug = "0";
  },
}:
let
  cpuFeatures = [ "candle" "http" "grpc" ];
  refused = lib.subtractLists cpuFeatures features;
in
assert lib.assertMsg (refused == [ ])
  "text-embeddings-inference: features ${builtins.toJSON refused} are refused; the CPU build accepts ${builtins.toJSON cpuFeatures}";
assert lib.assertMsg (builtins.elem "candle" features)
  "text-embeddings-inference: the candle backend is required; it is the only CPU backend built from source";
pinnedRustPackage {
  pname = "text-embeddings-inference";
  inherit pin rustToolchain source releaseProfile;
  systemLinker = true;

  nativeBuildInputs = [ pkg-config ];
  buildInputs = [ openssl ];

  cargoBuildFlags = [ "--package" "text-embeddings-router" "--bin" "text-embeddings-router" ];

  buildNoDefaultFeatures = true;
  buildFeatures = features;

  env = {
    GIT_SHA = pin.rev;
  };

  passthru = { inherit features; };

  meta = {
    description = "Text embeddings inference server, CPU build on the candle backend";
    homepage = "https://github.com/huggingface/text-embeddings-inference";
    changelog = "https://github.com/huggingface/text-embeddings-inference/releases/tag/v${pin.version}";
    license = lib.licenses.${pin.license};
    mainProgram = "text-embeddings-router";
    platforms = lib.platforms.unix;
  };
}
