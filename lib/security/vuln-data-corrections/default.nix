{ lib }:
let
  fail = file: msg: throw "vuln-data-corrections/${file}: ${msg}";

  keysOnly = file: where: allowed: required: set:
    let
      unknown = lib.subtractLists allowed (builtins.attrNames set);
      missing = lib.subtractLists (builtins.attrNames set) required;
    in
    if !(builtins.isAttrs set) then fail file "${where} must be a table"
    else if unknown != [ ] then fail file "${where} has unknown keys: ${lib.concatStringsSep ", " unknown}"
    else if missing != [ ] then fail file "${where} is missing: ${lib.concatStringsSep ", " missing}"
    else set;

  str = file: where: v:
    if builtins.isString v && v != "" then v else fail file "${where} must be a non-empty string";

  url = file: where: v:
    if builtins.isString v && builtins.match "https?://[^ ]+" v != null then v
    else fail file "${where} must be an http(s) URL";

  cpeFields = [ "part" "vendor" "product" "version" "update" "edition" "language" "software_edition" "target_software" "target_hardware" "other" ];

  parseCpe = file: where: s:
    let
      parts = lib.splitString ":" (str file where s);
      fields = lib.drop 2 parts;
      named = builtins.listToAttrs (lib.zipListsWith lib.nameValuePair cpeFields fields);
    in
    if lib.hasInfix "\\" s then fail file "${where} carries an escape, which this parser refuses"
    else if lib.length parts != 13 || lib.elemAt parts 0 != "cpe" || lib.elemAt parts 1 != "2.3" then fail file "${where} is not a CPE 2.3 formatted string"
    else if !(lib.elem named.part [ "a" "o" "h" ]) then fail file "${where} part must be a, o or h"
    else if named.vendor == "*" || named.product == "*" then fail file "${where} must name a vendor and a product"
    else if named.update != "*" then fail file "${where} update must be *"
    else named // { string = s; };

  evidenceKinds = [ "tracker" "fix-commit" "changelog" "advisory" ];
  upstreamStates = [ "not-reported" "reported" "fixed-upstream" ];

  validate = file: raw:
    let
      cve = lib.removeSuffix ".toml" file;
      top = keysOnly file "the record" [ "cve" "reason" "wrong" "corrected" "evidence" "upstream" "proof" ] [ "cve" "reason" "wrong" "corrected" "evidence" "upstream" "proof" ] raw;
      wrong = keysOnly file "[wrong]" [ "provider" "cpe" ] [ "provider" "cpe" ] top.wrong;
      corrected = keysOnly file "[corrected]" [ "cpe" "affected" "fixed" ] [ "cpe" "affected" ] top.corrected;
      evidence = keysOnly file "[evidence]" (evidenceKinds ++ [ "cve-record" ]) [ ] top.evidence;
      upstream = keysOnly file "[upstream]" [ "state" "checked" "ref" ] [ "state" "checked" ] top.upstream;
      proof = keysOnly file "[proof]" [ "affected" "unaffected" "nixpkgs" ] [ "affected" "unaffected" "nixpkgs" ] top.proof;
      correctedCpe = parseCpe file "[corrected].cpe" corrected.cpe;
    in
    if top.cve != cve || builtins.match "CVE-[0-9]{4}-[0-9]{4,}" cve == null then fail file "cve must be the file name, CVE-YYYY-N"
    else if lib.intersectLists evidenceKinds (builtins.attrNames evidence) == [ ] then fail file "[evidence] needs one of ${lib.concatStringsSep ", " evidenceKinds}; a record with no evidence is refused"
    else if !(lib.elem upstream.state upstreamStates) then fail file "[upstream].state must be one of ${lib.concatStringsSep ", " upstreamStates}"
    else if upstream.state != "not-reported" && !(upstream ? ref) then fail file "[upstream].ref is required once the state is ${upstream.state}"
    else if builtins.match "[0-9]{4}-[0-9]{2}-[0-9]{2}" upstream.checked == null then fail file "[upstream].checked must be YYYY-MM-DD"
    else if correctedCpe.version != "*" then fail file "[corrected].cpe version must be *; the range is [corrected].affected"
    else {
      inherit cve;
      reason = str file "reason" top.reason;
      wrong = {
        provider = str file "[wrong].provider" wrong.provider;
        cpe = parseCpe file "[wrong].cpe" wrong.cpe;
      };
      corrected = {
        cpe = correctedCpe;
        affected = str file "[corrected].affected" corrected.affected;
        fixed = if corrected ? fixed then str file "[corrected].fixed" corrected.fixed else null;
      };
      evidence = lib.mapAttrs (k: url file "[evidence].${k}") evidence;
      upstream = upstream // lib.optionalAttrs (upstream ? ref) { ref = url file "[upstream].ref" upstream.ref; };
      proof = {
        affected = str file "[proof].affected" proof.affected;
        unaffected = str file "[proof].unaffected" proof.unaffected;
        nixpkgs = str file "[proof].nixpkgs" proof.nixpkgs;
      };
    };

  load = dir:
    let
      files = lib.attrNames (lib.filterAttrs (n: t: t == "regular" && lib.hasSuffix ".toml" n) (builtins.readDir dir));
    in
    builtins.listToAttrs (map (f: lib.nameValuePair (lib.removeSuffix ".toml" f) (validate f (builtins.fromTOML (builtins.readFile (dir + "/${f}"))))) files);

  ceiling = (builtins.fromJSON (builtins.readFile ./ceiling.json)).corrections;

  ratchet = { records, ceiling }:
    let n = lib.length (lib.attrNames records);
    in
    if n > ceiling then throw "vuln-data-corrections: ${toString n} corrections over the ceiling of ${toString ceiling}; a new correction raises ceiling.json in the same commit as its evidence-carrying record"
    else if n < ceiling then throw "vuln-data-corrections: ${toString n} corrections under the ceiling of ${toString ceiling}; lower ceiling.json to ${toString n}, the ratchet only falls"
    else n;

  sq = s: "'" + lib.replaceStrings [ "'" ] [ "''" ] s + "'";

  cpeColumns = [ "part" "vendor" "product" "edition" "language" "software_edition" "target_hardware" "target_software" "other" ];

  column = c: k: if c.${k} == "*" then "" else c.${k};

  cpeWhere = alias: c: lib.concatMapStringsSep " and " (k: "${alias}.${k}=${sq (column c k)}") cpeColumns;

  wrongRows = r: "select a.id from affected_cpe_handles a join vulnerability_handles v on v.id=a.vulnerability_id join cpes c on c.id=a.cpe_id where v.name=${sq r.cve} and v.provider_id=${sq r.wrong.provider} and ${cpeWhere "c" r.wrong.cpe}";

  ranges = r: builtins.toJSON [ ({ version.constraint = r.corrected.affected; } // lib.optionalAttrs (r.corrected.fixed != null) { fix = { version = r.corrected.fixed; state = "fixed"; }; }) ];

  applyOne = i: r:
    let
      t = "m${toString i}";
      rs = sq (ranges r);
    in
    ''
      create temp table ${t} as ${wrongRows r};
      insert or ignore into cpes(${lib.concatStringsSep "," cpeColumns}) values (${lib.concatMapStringsSep "," (k: sq (column r.corrected.cpe k)) cpeColumns});
      insert into blobs(value) select distinct json_set(b.value,'$.ranges',json(${rs})) from affected_cpe_handles a join blobs b on b.id=a.blob_id where a.id in (select id from ${t});
      update affected_cpe_handles set cpe_id=(select c.id from cpes c where ${cpeWhere "c" r.corrected.cpe}), blob_id=(select max(bn.id) from blobs bn join blobs bo on bo.id=affected_cpe_handles.blob_id where bn.value=json_set(bo.value,'$.ranges',json(${rs}))) where id in (select id from ${t});
      insert into receipt values (${sq r.cve}, (select count(*) from ${t}));
    '';

  applySql = records: ''
    create temp table receipt(cve text, rows integer);
  '' + lib.concatStrings (lib.imap0 applyOne (lib.attrValues records)) + ''
    select json_group_object(cve, rows) from receipt;
  '';

  suppressSql = records: lib.concatMapStrings (r: "delete from affected_cpe_handles where id in (${wrongRows r});\n") (lib.attrValues records);

  countSql = records: "select json_object(${lib.concatMapStringsSep "," (r: "${sq r.cve}, (select count(*) from (${wrongRows r}))") (lib.attrValues records)});\n";

  records = load ./.;
in
{
  inherit records ceiling ratchet validate load applySql suppressSql countSql;
}
