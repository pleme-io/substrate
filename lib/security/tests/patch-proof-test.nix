{ pkgs, tataraScript, grypeDb, interpreter, unpatched }:
let
  inherit (pkgs) lib;
  vocabulary = import ../patch-records.nix { inherit lib; };
  patchProof = import ../patch-proof.nix { inherit pkgs; };
  inherit (patchProof) records;
  inherit (pkgs.testers) testBuildFailure;

  dir = ../cve-mitigations/patches/cpython-3.13;
  file = "CVE-2026-16052.toml";
  record = lib.importTOML (dir + "/${file}");
  without = name: builtins.path { path = dir; name = "patches"; filter = path: _: baseNameOf path != name; };

  refused = v: !(builtins.tryEval (builtins.deepSeq v true)).success;
  validate = raw: vocabulary.validate file raw;
  refusals = {
    "a patch without its probe" = vocabulary.load (without "CVE-2026-16052.py");
    "a probe without its patch" = vocabulary.load (without file);
    "a patch gone without lowering the ceiling" = vocabulary.ratchet { records = { }; ceiling = 1; };
    "a patch over the ceiling" = vocabulary.ratchet { records = { a = 1; b = 2; }; ceiling = 1; };
    "a record with no evidence" = validate (record // { evidence = { }; });
    "an unknown key" = validate (record // { accept = true; });
    "a source proof that does not say why" = validate (record // { proof.kind = "source"; });
    "an unknown kind of proof" = validate (record // { proof.kind = "trust"; });
    "an abbreviated commit" = validate (record // { patch = record.patch // { commit = "b502bf0"; }; });
    "a file name that is not the CVE" = vocabulary.validate "CVE-2026-1.toml" record;
  };
  accepted = lib.attrNames (lib.filterAttrs (_: v: !(refused v)) refusals);

  first = lib.head records;
  heldSrc = pkgs.runCommand "python-holding-a-patch.tar" { } ''
    mkdir python && tar xf ${interpreter.src} -C python --strip-components 1
    patch -d python -p1 < ${vocabulary.patchOf pkgs.fetchpatch first}
    tar cf $out python
  '';
in
assert lib.assertMsg (accepted == [ ]) "patch-proof: accepted ${lib.concatStringsSep "; " accepted}";
assert lib.assertMsg (!(refused (validate (record // { proof = { kind = "source"; why = "it needs Windows"; }; })))) "patch-proof: refused a source proof that says why";
assert lib.assertMsg (patchProof.carriedBy unpatched == [ ]) "patch-proof: an interpreter without the patches is said to carry them";
pkgs.runCommand "patch-proof-test"
  {
    nativeBuildInputs = [ pkgs.jq tataraScript ];
    proof = patchProof.proofOf interpreter;
    old = patchProof.probe { interpreter = unpatched; inherit records; };
    reported = patchProof.unreported { inherit (interpreter) version; inherit grypeDb; };
    unreported = testBuildFailure (patchProof.unreported { version = "3.99.0"; inherit grypeDb; });
    open = patchProof.heldUpstream { inherit (interpreter) version src; };
    held = testBuildFailure (patchProof.heldUpstream { inherit (interpreter) version; src = heldSrc; });
    count = lib.length records;
  }
  ''
    fail() { echo "patch-proof: $1"; exit 1; }
    results() { jq -r --arg r $2 '[.[] | select(.result == $r)] | length' $1/proof.json; }
    [ $(results $proof passed) -eq $count ] || fail "a probe does not pass on the patched interpreter: $(cat $proof/proof.json)"
    [ $(results $old failed) -eq $count ] || fail "a probe passes on the unpatched interpreter: $(cat $old/proof.json)"
    grep -q 'the scanner no longer reports it' $unreported/testBuildFailure.log || fail "a CVE that is no longer reported stays unnoticed"
    grep -q '${first.cve}: python ${interpreter.version} already holds this patch' $held/testBuildFailure.log || fail "a patch that upstream holds stays unnoticed"

    jq '{ignoredMatches: [], matches: [.[] | {
      vulnerability: {id: .cve, severity: "Medium"},
      artifact: {name: .package, version: .version, locations: [{path: (.interpreter + "/bin/python3.13")}]}
    }]}' $proof/proof.json > reported.json

    judge() {
      jq "$2" reported.json > report.json
      jq "$3" $proof/proof.json > proof.json
      tatara-script ${patchProof.script} report.json proof.json > log 2>&1 || { cat log; fail "$1: the script failed"; }
      left=$(jq '.matches | length' report.json) dropped=$(jq '.patchProofDropped | length' report.json)
      [ $left -eq $4 ] || { cat log; fail "$1: $left findings stay open, expected $4"; }
      [ $((left + dropped)) -eq $(jq "$2 | .matches | length" reported.json) ] || fail "$1: a finding vanished"
      echo "$1: $left open, $dropped accepted"
    }
    judge "every patch proven" . . 0
    judge "a new CVE" '.matches[0].vulnerability.id = "CVE-2099-0001"' . 1
    judge "the CVE in another package" '.matches[0].artifact.name = "pypy"' . 1
    judge "the CVE in another version" '.matches[0].artifact.version = "3.13.19"' . 1
    judge "the CVE in another interpreter" '.matches[0].artifact.locations[0].path = "/usr/bin/python3.13"' . 1
    judge "the CVE in a second interpreter too" '.matches[0].artifact.locations += [{path: "/usr/bin/python3.13"}]' . 1
    judge "a finding without a place" '.matches[0].artifact.locations = []' . 1
    judge "a failed probe" . '.[0].result = "failed"' 1
    grep -q 'open: ${first.cve} .* its probe did not pass' log || fail "the failed probe is not named"
    judge "a missing probe" . 'del(.[0])' 1
    judge "a proof without a patch" . '.[0].patch = ""' 1
    judge "no proof at all" . '[]' $count
    judge "a CVE the scanner does not report" 'del(.matches[0])' . 0
    grep -q 'unreported: ${first.cve}' log || fail "the unreported CVE is not named"
    judge "a source proof" . '.[0].proof = {kind: "source", why: "it needs Windows"}' 0
    grep -q 'fixed: ${first.cve} .* proof=source because it needs Windows' log || fail "a source proof is not told from a behaviour proof"
    cat $reported $open
    touch $out
  ''
