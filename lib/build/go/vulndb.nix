# Go vulnerability database, pinned: the OSV entries of golang/vulndb at the
# commit go-vulndb-pin.json names, laid out the way vuln.go.dev serves them
# (index/db.json, index/modules.json, index/vulns.json, ID/<id>.json), so
# `govulncheck -db file://<this>` analyses offline inside a sandboxed build.
#
# Moving the snapshot is an edit to go-vulndb-pin.json (rev, hash, modified).
{ pkgs }:
let
  pin = builtins.fromJSON (builtins.readFile ./go-vulndb-pin.json);
  data = pkgs.fetchFromGitHub {
    owner = "golang";
    repo = "vulndb";
    inherit (pin) rev hash;
    sparseCheckout = [ "data/osv" ];
  };
in
pkgs.runCommand "go-vulndb-${builtins.substring 0 12 pin.rev}"
  {
    nativeBuildInputs = [ pkgs.jq ];
    passthru = { inherit pin data; };
  }
  ''
    mkdir -p $out/index $out/ID
    cp ${data}/data/osv/*.json $out/ID/
    echo '{"modified":"${pin.modified}"}' > $out/index/db.json
    jq -s -c '[.[] | {id, modified, aliases: (.aliases // [])}] | sort_by(.id)' $out/ID/*.json > $out/index/vulns.json
    jq -s -c '[.[] | . as $v | (.affected // [])[] | {path: .package.name, id: $v.id, modified: $v.modified}]
      | group_by(.path) | map({path: .[0].path, vulns: (map({id, modified}) | unique_by(.id))})' \
      $out/ID/*.json > $out/index/modules.json
    test -s $out/index/modules.json
  ''
