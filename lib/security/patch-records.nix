{ lib }:
let
  record = import ./cve-record.nix { inherit lib; } { scope = "patch-records"; noun = "patch"; };
  inherit (record) fail keysOnly str url;

  validate = file: raw:
    let
      top = keysOnly file "the record" [ "cve" "package" "reason" "patch" "proof" "evidence" "upstream" ] [ "cve" "package" "reason" "patch" "proof" "evidence" "upstream" ] raw;
      patch = keysOnly file "[patch]" [ "repository" "branch" "commit" "hash" ] [ "repository" "branch" "commit" "hash" ] top.patch;
      proof = keysOnly file "[proof]" [ "kind" "under" "why" ] [ "kind" ] top.proof;
      evidence = record.evidence file top.evidence;
      upstream = record.upstream file top.upstream;
    in
    record.checked file { inherit (top) cve; inherit evidence upstream; } (
      if builtins.match "[0-9a-f]{40}" (str file "[patch].commit" patch.commit) == null then fail file "[patch].commit must be a full commit hash"
      else if !(lib.elem proof.kind [ "behaviour" "source" ]) then fail file "[proof].kind must be behaviour or source"
      else if proof.kind == "source" && !(proof ? why) then fail file "[proof].why is required for a source proof: say why the behaviour cannot be shown"
      else {
        inherit (top) cve;
        package = str file "package" top.package;
        reason = str file "reason" top.reason;
        patch = {
          branch = str file "[patch].branch" patch.branch;
          url = "${url file "[patch].repository" patch.repository}/commit/${patch.commit}.patch";
          hash = str file "[patch].hash" patch.hash;
        };
        proof = lib.mapAttrs (k: str file "[proof].${k}") proof;
        evidence = record.evidenceUrls file evidence;
        upstream = record.upstreamUrl file upstream;
      }
    );

  load = dir:
    let
      records = record.loadWith validate dir;
      probes = map (lib.removeSuffix ".py") (lib.filter (lib.hasSuffix ".py") (lib.attrNames (builtins.readDir dir)));
      bare = lib.subtractLists probes (lib.attrNames records);
      orphans = lib.subtractLists (lib.attrNames records) probes;
    in
    if bare != [ ] then fail (lib.head bare) "a patch needs its probe, ${lib.head bare}.py"
    else if orphans != [ ] then fail (lib.head orphans) "a probe needs its patch, ${lib.head orphans}.toml"
    else lib.mapAttrs (cve: r: r // { probe = dir + "/${cve}.py"; }) records;

  loadSet = dir:
    let
      records = load dir;
      n = record.ratchet { inherit records; ceiling = (lib.importJSON (dir + "/ceiling.json")).patches; };
    in
    builtins.seq n (map (cve: records.${cve}) (lib.naturalSort (lib.attrNames records)));

  patchOf = fetchpatch: r: fetchpatch {
    name = "${r.cve}.patch";
    inherit (r.patch) url hash;
    excludes = [ "Doc/*" "Lib/test/*" "Misc/*" ];
  };
in
{
  inherit validate load loadSet patchOf;
  inherit (record) ratchet;
  cpython-3-13 = loadSet ./cve-mitigations/patches/cpython-3.13;
}
