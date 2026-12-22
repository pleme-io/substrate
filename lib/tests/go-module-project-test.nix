{ pkgs, engine, system }:
let
  inherit (pkgs) lib;
  fixtures = ../build/go/tests/go-module-project;
  vulnDb = ../security/tests/go-reachability/vulndb;
  projectOf = name: engine.projectFor { inherit system vulnDb; src = fixtures + "/${name}"; };

  library = projectOf "library";
  tool = projectOf "tool";
  failing = projectOf "failing-test";
  stale = projectOf "stale-generated";

  toolSrc = fixtures + "/tool";
  newImport = projectOf "new-import";
  vendorOf = p: lib.head (lib.head (lib.filter lib.isList (builtins.split "cp -r ([^ ]*-go-modules) ./vendor" p.checks.lock-fresh.drvAttrs.buildCommand)));
  toolWith = extra: engine.projectFor ({ inherit system vulnDb; src = toolSrc; } // extra);
  privateOff = toolWith { privateModules = { enable = false; }; };
  versioned = toolWith { binaryArgs = { versionLdflags = { "main.version" = "fixture"; }; }; };
  labelled = toolWith { imageArgs = { labels = { "org.example.fixture" = "yes"; }; }; };
  badPrivate = builtins.tryEval (toolWith { privateModules = { lockfile = "x"; }; }).packages.default.drvPath;
  baseLock = builtins.fromJSON (builtins.readFile (toolSrc + "/module.lock.json"));
  lockProblems = over: engine.moduleLock.problems (baseLock // over);
  binaryRow = [ { name = "x"; path = "./cmd/x"; } ];

  withMutation = baseLock // { gates = baseLock.gates // { mutation = "mutations"; coverage_ratchet = "ledger/coverage.baseline"; }; };
  loweredProblems = lowered: l: engine.moduleLock.problemsWith lowered l;
  loweredStates = engine.moduleLock.gateStatesWith [ "mutation" ] withMutation;
  stateOf = g: lib.findFirst (st: st.gate == g) null loweredStates;
  loweredOf = gateLowerings: engine.projectFor { inherit system vulnDb gateLowerings; src = fixtures + "/lowered"; };
  loweredTool = loweredOf (sys: { catalog = "echo LOWERED-CATALOG-${sys}"; });
  unloweredCatalog = builtins.tryEval (loweredOf { }).checks.project.drvPath;

  refused = builtins.tryEval (projectOf "unknown-key").packages.default.drvPath;
  stripped = engine.withoutVendor (fixtures + "/vendored");
  strippedTop = builtins.readDir stripped;

  itestSrc = fixtures + "/integration";
  itestWith = integration: engine.projectFor { inherit system vulnDb integration; src = itestSrc; };
  itestBase = { dir = "./itest"; pkgs = p: [ p.postgresql p.nats-server ]; env = { FIXTURE_MARK = "env-reached"; }; };
  itest = itestWith itestBase;
  itestBare = itestWith (itestBase // { pkgs = _: [ ]; });
  itestNone = itestWith null;
  itestRefused = i: !(builtins.tryEval (itestWith i).checks.integration.drvPath).success;
  itestScript = itest.checks.integration.drvAttrs.buildCommand;
  isLinux = lib.hasSuffix "linux" system;

  failingTest = pkgs.testers.testBuildFailure failing.checks.test;
  itestBareFailure = pkgs.testers.testBuildFailure itestBare.checks.integration;
  failingBuild = pkgs.testers.testBuildFailure failing.packages.default;
  staleFresh = pkgs.testers.testBuildFailure stale.checks.generated-version-fresh;

  evalFacts = [
    { what = "the unknown-key lock is refused at evaluation"; ok = !refused.success; }
    { what = "a committed top-level vendor dir is left out of the module source"; ok = !(strippedTop ? vendor) && strippedTop ? "go.mod"; }
    { what = "a nested vendor dir stays in the module source"; ok = (builtins.readDir (stripped + "/pkg")) ? vendor; }
    { what = "a source with no vendor dir is passed through unchanged"; ok = engine.withoutVendor toolSrc == toolSrc; }
    { what = "the library's post_merge row is out of checks"; ok = !(library.checks ? smoke-after-merge) && library.postMerge ? smoke-after-merge; }
    { what = "the library's ci row is a check"; ok = library.checks ? smoke; }
    { what = "the library lowers every gate it turns on"; ok = lib.all (c: library.checks ? ${c}) [ "lock-fresh" "form" "vet" "test" "lint" "vuln" "generated-words-fresh" "project" ]; }
    { what = "the tool's skipped lint gate has no check"; ok = !(tool.checks ? lint); }
    { what = "the project offers apps.go-vendor-hash"; ok = tool.apps ? go-vendor-hash && tool.apps.go-vendor-hash.type == "app"; }
    { what = "the tool has one package per binary"; ok = tool.packages ? hello && tool.packages ? bye; }
    { what = "the tool's image is a Linux package only"; ok = (tool.packages ? image-hello-image) == isLinux; }
    { what = "the stale fixture's test gate is off"; ok = !(stale.checks ? test); }
    { what = "every kind is a schema kind"; ok = engine.moduleLock.kinds == [ "library" "package" "tool" "cli" "action" "service" ]; }
    { what = "a cli with no binaries is refused"; ok = lib.any (lib.hasInfix "declares no `binaries`") (lockProblems { kind = "cli"; binaries = [ ]; image = null; }); }
    { what = "an action with no binaries is refused"; ok = lib.any (lib.hasInfix "declares no `binaries`") (lockProblems { kind = "action"; binaries = [ ]; image = null; }); }
    { what = "a package with binaries is refused"; ok = lib.any (lib.hasInfix "is importable code") (lockProblems { kind = "package"; binaries = binaryRow; image = null; }); }
    { what = "a library with binaries is refused"; ok = lib.any (lib.hasInfix "is importable code") (lockProblems { kind = "library"; binaries = binaryRow; image = null; }); }
    { what = "a cli with binaries is accepted"; ok = lockProblems { kind = "cli"; binaries = binaryRow; image = null; } == [ ]; }
    { what = "privateModules off renders the same tool"; ok = privateOff.packages.default.drvPath == tool.packages.default.drvPath; }
    { what = "an unknown privateModules key is refused"; ok = !badPrivate.success; }
    { what = "binaryArgs reach the binary's ldflags"; ok = lib.elem "-X main.version=fixture" versioned.packages.hello.drvAttrs.ldflags; }
    { what = "binaryArgs never rename the binary"; ok = versioned.packages.hello.drvAttrs.pname == "hello"; }
    { what = "imageArgs reach the image"; ok = !isLinux || labelled.packages.image-hello-image.drvPath != tool.packages.image-hello-image.drvPath; }
    { what = "the private lock app is an app"; ok = tool.apps.go-private-lock.type == "app"; }
    { what = "an unlowered path gate is refused"; ok = lib.any (lib.hasInfix "gates.mutation is set") (loweredProblems [ ] withMutation); }
    { what = "a caller lowering accepts the path gate"; ok = loweredProblems [ "mutation" ] withMutation == [ ]; }
    { what = "a bool gate cannot be lowered by the caller"; ok = lib.any (lib.hasInfix "test is lowered by the caller") (loweredProblems [ "test" "mutation" ] withMutation); }
    { what = "a lowered gate is on with its own check"; ok = (stateOf "mutation").state == "on" && (stateOf "mutation").check == "gate-mutation"; }
    { what = "a lowered gate reaches checks and the system argument"; ok = loweredTool.checks ? gate-catalog && lib.hasInfix "LOWERED-CATALOG-${system}" loweredTool.checks.gate-catalog.drvAttrs.buildCommand; }
    { what = "a gate the lock leaves null is not lowered"; ok = !((toolWith { gateLowerings = { mutation = "true"; }; }).checks ? gate-mutation); }
    { what = "a set catalog gate without a lowering is refused"; ok = !unloweredCatalog.success; }
    { what = "the vuln gate runs with the binaries' CGO_ENABLED and their C compiler"; ok = lib.hasInfix "export CGO_ENABLED=${toString tool.packages.default.CGO_ENABLED}" tool.checks.vuln.drvAttrs.buildCommand && (toString tool.packages.default.CGO_ENABLED != "1" || lib.any (i: i.isGNU or false || i.isClang or false) tool.checks.vuln.nativeBuildInputs); }
    { what = "a new import of a required module changes the vendor identity"; ok = vendorOf tool != vendorOf newImport && lib.hasInfix "-imports-" (vendorOf tool); }
    { what = "no integration, no integration check"; ok = !(itestNone.checks ? integration) && !(tool.checks ? integration); }
    { what = "an integration suite is a check"; ok = itest.checks ? integration && itest.checks.integration.name == "itest-integration"; }
    { what = "the integration tags and dir reach go test"; ok = lib.hasInfix "go test -tags integration -count=1 -v  ./itest/..." itestScript; }
    { what = "several tags join with a comma"; ok = lib.hasInfix "-tags integration,stores " (itestWith (itestBase // { tags = [ "integration" "stores" ]; })).checks.integration.drvAttrs.buildCommand; }
    { what = "the integration env is exported"; ok = lib.hasInfix "export FIXTURE_MARK=env-reached" itestScript; }
    { what = "the integration pkgs are on PATH"; ok = lib.any (d: lib.getName d == "postgresql") itest.checks.integration.nativeBuildInputs && lib.any (d: lib.getName d == "nats-server") itest.checks.integration.nativeBuildInputs; }
    { what = "the integration pkgs set carries substrate's packages"; ok = (builtins.length (itestWith (itestBase // { pkgs = p: [ p.rustfs ]; })).checks.integration.nativeBuildInputs) == 2; }
    { what = "an unknown integration key is refused"; ok = itestRefused (itestBase // { bogus = 1; }); }
    { what = "an integration dir outside the module is refused"; ok = itestRefused (itestBase // { dir = "./absent"; }) && itestRefused (itestBase // { dir = "../x"; }); }
    { what = "an empty tag list is refused"; ok = itestRefused (itestBase // { tags = [ ]; }); }
    { what = "a bad env name is refused"; ok = itestRefused (itestBase // { env = { "1BAD" = "x"; }; }); }
    { what = "an unfree package is refused unless named in unfree"; ok = itestRefused (itestBase // { pkgs = p: [ p.surrealdb ]; }) && !(itestRefused (itestBase // { pkgs = p: [ p.surrealdb ]; unfree = [ "surrealdb" ]; })); }
  ];
  badFacts = builtins.filter (f: !f.ok) evalFacts;
in
assert lib.assertMsg (badFacts == [ ]) "go-module-project: ${lib.concatMapStringsSep "; " (f: f.what) badFacts}";
pkgs.runCommand "go-module-project-test"
  {
    nativeBuildInputs = [ pkgs.jq ];
    built = [
      library.checks.project
      library.packages.default
      library.postMerge.smoke-after-merge
      tool.checks.project
      tool.packages.default
      tool.packages.hello
      tool.packages.bye
      loweredTool.checks.gate-catalog
    ] ++ lib.optionals isLinux [ tool.packages.image-hello-image tool.checks.image-hello-image itest.checks.integration itest.checks.project tool.checks.vuln ];
  }
  ''
    fail() { echo "go-module-project: $1"; exit 1; }

    test -x ${tool.packages.default}/bin/hello || fail "the tool's default package lacks bin/hello"
    test -x ${tool.packages.default}/bin/bye || fail "the tool's default package lacks bin/bye"
    test -x ${tool.packages.bye}/bin/bye || fail "packages.bye lacks bin/bye"
    test ! -e ${tool.packages.bye}/bin/hello || fail "packages.bye carries bin/hello"
    ${tool.packages.hello}/bin/hello | grep -q hello || fail "packages.hello does not run"

    report=${tool.packages.project-report}
    jq -e '.gates[] | select(.gate == "lint") | .state == "skipped" and .why == "fixture proving a skipped gate reaches the report"' $report >/dev/null \
      || fail "the tool's lint skip is not in its project-report"
    test "$(jq '.gates | length' $report)" = 11 || fail "the project-report does not list every gate"
    jq -e '.gates[] | select(.gate == "race") | .state == "on"' ${library.packages.project-report} >/dev/null \
      || fail "the library's race gate is not on in its report"

    echo '{"Require":[{"Path":"b.example/x","Version":"v1.0.0"},{"Path":"a.example/y","Version":"v0.2.0","Indirect":true}]}' > gomod.json
    test "$(jq -c ${lib.escapeShellArg engine.moduleLock.requiresFilter} gomod.json)" = '[{"module":"b.example/x","version":"v1.0.0"}]' \
      || fail "lock-fresh compares needs with indirect requires; needs lists direct requires only"

    test "$(cat ${failingTest}/testBuildFailure.exit)" != 0 || fail "a failing test did not fail checks.test"
    grep -q 'SUM-FIXTURE-RED' ${failingTest}/testBuildFailure.log || fail "checks.test failed, but not on the failing test"
    grep -q 'SUM-FIXTURE-RED' ${failingBuild}/testBuildFailure.log || fail "the library's packages.default did not run its tests"
    grep -q 'is stale against generate row version' ${staleFresh}/testBuildFailure.log || fail "a stale generated file did not fail its freshness check"
    grep -q '^+version 2' ${staleFresh}/testBuildFailure.log || fail "the freshness failure does not show the diff"

    ${lib.optionalString isLinux ''
      grep -q -- '--- PASS: TestPostgres' ${itest.checks.integration}/go-test.log || fail "the integration suite did not pass TestPostgres"
      grep -q -- '--- PASS: TestNats' ${itest.checks.integration}/go-test.log || fail "the integration suite did not pass TestNats"
      ! grep -q -- 'TestValkey' ${itest.checks.integration}/go-test.log || fail "the integration tag ran a stores test"
      grep -q 'is not on PATH' ${itestBareFailure}/testBuildFailure.log || fail "an integration suite without its pkgs did not fail on the missing binary"
    ''}
    mkdir -p $out
    cp $report $out/tool-report.json
    echo "go-module-project: library and tool build and pass; unknown key, failing test and stale generated file are refused; the skip is reported" > $out/result
  ''
