{ lib, stdenvNoCC, curl, cacert }:
{
  repo,
  revision,
  hash,
  files ? [
    "config.json"
    "tokenizer.json"
    "tokenizer_config.json"
    "special_tokens_map.json"
    "model.safetensors"
    "modules.json"
    "sentence_bert_config.json"
    "config_sentence_transformers.json"
    "1_Pooling/config.json"
  ],
  dims ? null,
  task ? "embed",
  endpoint ? "https://huggingface.co",
}:
assert lib.assertMsg (builtins.match "[0-9a-f]{40}" revision != null)
  "embeddingModel ${repo}: revision '${revision}' is not a commit sha; a branch or tag moves under the hash";
assert lib.assertMsg (builtins.match "[A-Za-z0-9._-]+/[A-Za-z0-9._-]+" repo != null)
  "embeddingModel: repo '${repo}' is not owner/name";
assert lib.assertMsg (files != [ ]) "embeddingModel ${repo}: files is empty";
assert lib.assertMsg (builtins.elem task [ "embed" "rerank" ]) "embeddingModel ${repo}: task '${task}' is not embed or rerank";
assert lib.assertMsg (task != "embed" || builtins.isInt dims) "embeddingModel ${repo}: an embed model declares its dims";
let
  dir = "share/embedding-models/${repo}";
in
stdenvNoCC.mkDerivation (self: {
  name = "embedding-model-${builtins.replaceStrings [ "/" ] [ "--" ] repo}-${builtins.substring 0 12 revision}";
  nativeBuildInputs = [ curl ];
  SSL_CERT_FILE = "${cacert}/etc/ssl/certs/ca-bundle.crt";
  outputHashMode = "recursive";
  outputHashAlgo = "sha256";
  outputHash = hash;
  preferLocalBuild = true;
  dontUnpack = true;
  buildCommand = lib.concatMapStrings (f: ''
    curl -fsSL --retry 3 --create-dirs -o "$out/${dir}/${f}" "${endpoint}/${repo}/resolve/${revision}/${f}"
  '') files;
  passthru = {
    inherit repo revision files dims task;
    modelDir = "/${dir}";
    path = "${self.finalPackage}/${dir}";
  };
})
