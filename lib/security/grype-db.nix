{ pkgs, grype ? pkgs.grype }:
let
  pin = builtins.fromJSON (builtins.readFile ./grype-db-pin.json);
  archive = pkgs.fetchurl { inherit (pin) url sha256; };
  db = pkgs.runCommand "grype-db-${pin.schema}-${builtins.substring 0 10 pin.built}"
    {
      nativeBuildInputs = [ grype ];
      passthru = { inherit pin archive; };
    }
    ''
      export HOME=$TMPDIR GRYPE_DB_CACHE_DIR=$out GRYPE_DB_AUTO_UPDATE=false GRYPE_DB_VALIDATE_AGE=false
      mkdir -p $out
      grype db import -v ${archive}
      grype db status
    '';
in
db // {
  env = {
    GRYPE_DB_CACHE_DIR = "${db}";
    GRYPE_DB_AUTO_UPDATE = "false";
    GRYPE_DB_VALIDATE_AGE = "false";
    GRYPE_CHECK_FOR_APP_UPDATE = "false";
  };
}
