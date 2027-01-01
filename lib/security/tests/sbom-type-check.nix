{ pkgs }:
let
  inherit (pkgs) lib;
  emit = import ../sbom-emit.nix { inherit pkgs; };
  app = format: emit.mkSbomAttestApp { imageRef = "example.test/app:1"; imagePath = "/none"; inherit format; };
  reads = { spdx-json = "object"; cyclonedx-json = "object"; spdx-tag-value = "string"; };
in
pkgs.runCommand "sbom-type" { nativeBuildInputs = [ pkgs.cosign pkgs.jq ]; } ''
  export HOME=$TMPDIR COSIGN_PASSWORD=
  cosign generate-key-pair --output-key-prefix k
  echo app > app
  echo '{"spdxVersion":"SPDX-2.3","bomFormat":"CycloneDX","specVersion":"1.5","packages":[]}' > list
  signed() { cosign attest-blob --yes --key k.key --type "$1" --predicate list --tlog-upload=false \
    --use-signing-config=false --new-bundle-format=false --output-attestation "$1.att" app; }
  ${lib.concatStrings (lib.mapAttrsToList (format: kind: ''
    type=$(sed -n 's/.*--type "\([a-z]*\)".*/\1/p' ${app format})
    signed "$type"
    got=$(jq -r '.predicate | type' "$type.att")
    [ "$got" = ${kind} ] || { echo "${format} is signed as $type, and its list is a $got, not ${kind}"; exit 1; }
  '') reads)}
  touch $out
''
