{ pkgs, engine, system }:
let
  inherit (pkgs) lib;
  project = engine.projectFor {
    inherit system;
    vulnDb = ../security/tests/go-reachability/vulndb;
    src = ../build/go/tests/go-module-project/integration;
    integration = {
      tags = [ "stores" ];
      dir = "./itest";
      pkgs = p: [ p.valkey p.qdrant p.surrealdb p.rustfs p.s5cmd ];
      unfree = [ "surrealdb" ];
      env.SSL_CERT_FILE = "${pkgs.cacert}/etc/ssl/certs/ca-bundle.crt";
    };
  };
  suite = project.checks.integration;
in
pkgs.runCommand "go-module-integration-stores" { } ''
  fail() { echo "go-module-integration-stores: $1"; exit 1; }
  for t in TestValkey TestQdrant TestSurrealdb TestRustfs; do
    grep -q -- "--- PASS: $t" ${suite}/go-test.log || fail "$t did not pass"
  done
  ! grep -q -- 'TestPostgres' ${suite}/go-test.log || fail "the stores tag ran an integration-tag test"
  mkdir -p $out
  cp ${suite}/go-test.log $out/go-test.log
  echo "go-module-integration-stores: valkey, qdrant, surrealdb and rustfs served their tests from PATH" > $out/result
''
