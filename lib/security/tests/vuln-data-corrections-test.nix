{ pkgs, grypeDb }:
let
  lib = pkgs.lib;
  vdc = import ../vuln-data-corrections { inherit lib; };
  checks = import ../vuln-data-corrections/checks.nix { inherit pkgs grypeDb; corrections = vdc; };
  record = builtins.fromTOML (builtins.readFile ../vuln-data-corrections/CVE-2017-8806.toml);

  refused = v: !(builtins.tryEval (builtins.deepSeq v true)).success;
  validate = raw: vdc.validate "CVE-2017-8806.toml" raw;

  refusals = {
    "a record with no evidence" = validate (record // { evidence = { }; });
    "a record whose only evidence is the CVE record" = validate (record // { evidence = { cve-record = record.evidence.cve-record; }; });
    "an unknown top-level key" = validate (record // { ignore = true; });
    "an unknown key in [corrected]" = validate (record // { corrected = record.corrected // { severity = "none"; }; });
    "an evidence value that is not a URL" = validate (record // { evidence = record.evidence // { tracker = "see Debian"; }; });
    "a reported state without a ref" = validate (record // { upstream = { state = "reported"; checked = "2026-12-16"; }; });
    "a file name that is not the CVE" = vdc.validate "CVE-2017-8807.toml" record;
    "a correction over the ceiling" = vdc.ratchet { records = vdc.records // { extra = vdc.records."CVE-2017-8806"; }; ceiling = vdc.ceiling; };
    "a correction removed without lowering the ceiling" = vdc.ratchet { records = { }; ceiling = vdc.ceiling; };
  };
  accepted = lib.attrNames (lib.filterAttrs (_: v: !(refused v)) refusals);

  ratchetHolds = vdc.ratchet { inherit (vdc) records ceiling; };

  raw = grypeDb.raw;
  suppressed = grypeDb.rewrite { name = "grype-db-suppressed"; base = raw; sql = vdc.suppressSql vdc.records; };

  onCorrected = checks.scan "corrected" grypeDb;
  onRaw = checks.scan "raw" raw;
  onSuppressed = checks.scan "suppressed" suppressed;

  canary = (import ../cve-canary.nix { inherit pkgs; }).check { dbEnv = grypeDb.env; };
in
assert lib.assertMsg (accepted == [ ]) "vuln-data-corrections: accepted ${lib.concatStringsSep "; " accepted}";
pkgs.runCommand "vuln-data-corrections-test"
  {
    inherit canary;
    stillMatches = checks.stillMatchesCorrected onCorrected;
    stillMatchesRaw = pkgs.testers.testBuildFailure (checks.stillMatchesCorrected onRaw);
    stillMatchesSuppressed = pkgs.testers.testBuildFailure (checks.stillMatchesCorrected onSuppressed);
    wrongGone = checks.wrongMatchGone onCorrected;
    wrongGoneRaw = pkgs.testers.testBuildFailure (checks.wrongMatchGone onRaw);
    staleRaw = checks.stale "raw" raw;
    staleCorrected = pkgs.testers.testBuildFailure (checks.stale "corrected" grypeDb);
    receipt = "${grypeDb}/receipt.json";
  }
  ''
    grep -q 'still-matches-corrected: CVE-2017-8806' $stillMatchesRaw/testBuildFailure.log || { echo "invariant 1 did not fail on the raw database"; exit 1; }
    grep -q 'still-matches-corrected: CVE-2017-8806' $stillMatchesSuppressed/testBuildFailure.log || { echo "invariant 1 did not fail on a suppressed database"; exit 1; }
    grep -q 'wrong-match-gone: CVE-2017-8806' $wrongGoneRaw/testBuildFailure.log || { echo "invariant 2 did not fail on the raw database"; exit 1; }
    grep -q 'staleness: .*CVE-2017-8806' $staleCorrected/testBuildFailure.log || { echo "invariant 3 did not fail on a database without the wrong match"; exit 1; }
    mkdir -p $out
    {
      echo "corrections: ${toString ratchetHolds} (ceiling ${toString vdc.ceiling}), refusals: ${toString (lib.length (lib.attrNames refusals))}"
      echo "receipt: $(cat $receipt)"
      echo "invariant 1 corrected: $(cat $stillMatches/result)"
      echo "invariant 2 corrected: $(cat $wrongGone/result)"
      echo "invariant 3 raw: $(cat $staleRaw/counts.json)"
      echo "canary: $(cat $canary/matches) matches"
    } | tee $out/result
  ''
