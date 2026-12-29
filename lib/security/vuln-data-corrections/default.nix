{ lib }:
let
  record = import ../cve-record.nix { inherit lib; } { scope = "vuln-data-corrections"; noun = "correction"; };
  inherit (record) fail keysOnly str ratchet;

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

  validate = file: raw:
    let
      top = keysOnly file "the record" [ "cve" "reason" "wrong" "corrected" "evidence" "upstream" "proof" ] [ "cve" "reason" "wrong" "corrected" "evidence" "upstream" "proof" ] raw;
      wrong = keysOnly file "[wrong]" [ "provider" "cpe" ] [ "provider" "cpe" ] top.wrong;
      corrected = keysOnly file "[corrected]" [ "cpe" "affected" "fixed" ] [ "cpe" "affected" ] top.corrected;
      evidence = record.evidence file top.evidence;
      upstream = record.upstream file top.upstream;
      proof = keysOnly file "[proof]" [ "affected" "unaffected" "nixpkgs" ] [ "affected" "unaffected" "nixpkgs" ] top.proof;
      correctedCpe = parseCpe file "[corrected].cpe" corrected.cpe;
    in
    record.checked file { inherit (top) cve; inherit evidence upstream; } (
    if correctedCpe.version != "*" then fail file "[corrected].cpe version must be *; the range is [corrected].affected"
    else {
      inherit (top) cve;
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
      evidence = record.evidenceUrls file evidence;
      upstream = record.upstreamUrl file upstream;
      proof = {
        affected = str file "[proof].affected" proof.affected;
        unaffected = str file "[proof].unaffected" proof.unaffected;
        nixpkgs = str file "[proof].nixpkgs" proof.nixpkgs;
      };
    });

  load = record.loadWith validate;

  ceiling = (builtins.fromJSON (builtins.readFile ./ceiling.json)).corrections;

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
