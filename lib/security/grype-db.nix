{ pkgs
, grype ? pkgs.grype
, corrections ? import ./vuln-data-corrections { inherit (pkgs) lib; }
}:
let
  pin = builtins.fromJSON (builtins.readFile ./grype-db-pin.json);
  archive = pkgs.fetchurl { inherit (pin) url sha256; };

  envFor = db: {
    GRYPE_DB_CACHE_DIR = "${db}";
    GRYPE_DB_AUTO_UPDATE = "false";
    GRYPE_DB_VALIDATE_AGE = "false";
    GRYPE_CHECK_FOR_APP_UPDATE = "false";
  };

  raw = pkgs.runCommand "grype-db-${pin.schema}-${builtins.substring 0 10 pin.built}"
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

  rewrite = { name, base, sql }:
    pkgs.runCommand name
      {
        nativeBuildInputs = [ grype pkgs.sqlite pkgs.xxhash pkgs.jq ];
        passthru = { inherit base; };
      }
      ''
        export HOME=$TMPDIR GRYPE_DB_CACHE_DIR=$out GRYPE_DB_AUTO_UPDATE=false GRYPE_DB_VALIDATE_AGE=false
        mkdir -p $out/6
        cp ${base}/6/vulnerability.db $out/6/vulnerability.db
        chmod u+w $out/6/vulnerability.db
        sqlite3 -bail $out/6/vulnerability.db < ${pkgs.writeText "${name}.sql" sql} > $out/receipt.json
        digest=$(xxhsum -H1 $out/6/vulnerability.db | cut -d' ' -f1)
        jq --arg d "xxh64:$digest" '.digest = $d' ${base}/6/import.json > $out/6/import.json
        grype db status
      '';

  corrected = rewrite {
    name = "${raw.name}-corrected";
    base = raw;
    sql = corrections.applySql corrections.records;
  };
in
corrected // {
  env = envFor corrected;
  raw = raw // { env = envFor raw; };
  corrections = corrections.records;
  inherit pin archive rewrite envFor;
}
