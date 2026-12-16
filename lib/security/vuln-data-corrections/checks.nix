{ pkgs, grypeDb, corrections ? import ./. { inherit (pkgs) lib; } }:
let
  lib = pkgs.lib;
  records = corrections.records;

  cpeAt = c: version:
    let parts = lib.splitString ":" c.string;
    in lib.concatStringsSep ":" (lib.take 5 parts ++ [ version ] ++ lib.drop 6 parts);

  fixture = r: version:
    let c = r.corrected.cpe;
    in pkgs.writeText "${r.cve}-${c.product}-${version}.spdx.json" (builtins.toJSON {
      spdxVersion = "SPDX-2.3";
      dataLicense = "CC0-1.0";
      SPDXID = "SPDXRef-DOCUMENT";
      name = "${r.cve}-${c.product}-${version}";
      documentNamespace = "https://pleme.io/spdx/vuln-data-corrections/${r.cve}/${version}";
      creationInfo = { created = "2026-12-16T00:00:00Z"; creators = [ "Tool: pleme-io-substrate-vuln-data-corrections" ]; };
      packages = [{
        SPDXID = "SPDXRef-Package-${c.product}";
        name = c.product;
        versionInfo = version;
        downloadLocation = "NOASSERTION";
        filesAnalyzed = false;
        licenseConcluded = "NOASSERTION";
        licenseDeclared = "NOASSERTION";
        copyrightText = "NOASSERTION";
        externalRefs = [
          { referenceCategory = "SECURITY"; referenceType = "cpe23Type"; referenceLocator = cpeAt c version; }
          { referenceCategory = "PACKAGE-MANAGER"; referenceType = "purl"; referenceLocator = "pkg:generic/${c.product}@${version}"; }
        ];
      }];
    });

  nixSbom = r:
    let p = lib.getAttrFromPath (lib.splitString "." r.proof.nixpkgs) pkgs;
    in pkgs.runCommand "${r.cve}-${r.proof.nixpkgs}.spdx.json" { nativeBuildInputs = [ pkgs.syft ]; } ''
      export HOME=$TMPDIR SYFT_CHECK_FOR_APP_UPDATE=false
      syft dir:${p} --quiet --output spdx-json=$out
    '';

  fixtures = r: {
    affected = fixture r r.proof.affected;
    unaffected = fixture r r.proof.unaffected;
    nix = nixSbom r;
  };

  scan = name: db:
    pkgs.runCommand "vuln-data-corrections-scan-${name}" { nativeBuildInputs = [ pkgs.grype pkgs.jq ]; } (''
      export HOME=$TMPDIR GRYPE_DB_AUTO_UPDATE=false GRYPE_DB_VALIDATE_AGE=false GRYPE_CHECK_FOR_APP_UPDATE=false
      cp -r ${db} $TMPDIR/grype-db
      chmod -R u+w $TMPDIR/grype-db
      export GRYPE_DB_CACHE_DIR=$TMPDIR/grype-db
      mkdir -p $out
    '' + lib.concatStrings (lib.mapAttrsToList (cve: r: lib.concatStrings (lib.mapAttrsToList (kind: sbom: ''
      mkdir -p $out/${cve}
      grype "sbom:${sbom}" --output "json=$out/${cve}/${kind}.json" --quiet
      jq --arg c ${cve} '[.matches[] | select(.vulnerability.id == $c or any(.relatedVulnerabilities[]?; .id == $c))] | length' $out/${cve}/${kind}.json > $out/${cve}/${kind}
    '') (fixtures r))) records));

  rule = name: test: scanned:
    pkgs.runCommand "vuln-data-corrections-${name}" { } (''
      mkdir -p $out
    '' + lib.concatStrings (lib.mapAttrsToList (cve: r: test cve r scanned) records));

  stillMatchesCorrected = rule "still-matches-corrected" (cve: r: s: ''
    a=$(cat ${s}/${cve}/affected)
    u=$(cat ${s}/${cve}/unaffected)
    if [ "$a" -eq 0 ] || [ "$u" -ne 0 ]; then
      echo "still-matches-corrected: ${cve} on ${r.corrected.cpe.vendor}:${r.corrected.cpe.product} ${r.proof.affected} matched $a times (want > 0), ${r.proof.unaffected} matched $u times (want 0)"
      exit 1
    fi
    echo "${cve}: ${r.proof.affected} $a, ${r.proof.unaffected} $u" >> $out/result
  '');

  wrongMatchGone = rule "wrong-match-gone" (cve: r: s: ''
    n=$(cat ${s}/${cve}/nix)
    if [ "$n" -ne 0 ]; then
      echo "wrong-match-gone: ${cve} matched the nixpkgs ${r.proof.nixpkgs} SBOM $n times (want 0)"
      exit 1
    fi
    echo "${cve}: nixpkgs ${r.proof.nixpkgs} 0" >> $out/result
  '');

  stale = name: db:
    pkgs.runCommand "vuln-data-corrections-staleness-${name}" { nativeBuildInputs = [ pkgs.sqlite pkgs.jq ]; } ''
      mkdir -p $out
      sqlite3 -bail "file:${db}/6/vulnerability.db?immutable=1" < ${pkgs.writeText "staleness.sql" (corrections.countSql records)} > $out/counts.json
      gone=$(jq -r 'to_entries[] | select(.value == 0) | .key' $out/counts.json)
      if [ -n "$gone" ]; then
        echo "staleness: the base database no longer carries the wrong match for: $gone; the upstream data is fixed, remove the correction and lower ceiling.json"
        exit 1
      fi
    '';
in
{
  inherit fixtures scan stillMatchesCorrected wrongMatchGone stale;
}
