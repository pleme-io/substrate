{ pkgs, substrateLib, pythonFlake, workspaceFlake }:
let
  inherit (pkgs) lib;
  inherit (substrateLib) mkPythonProject mkPythonWorkspace;

  library = mkPythonProject { src.outPath = "${./fixtures/python-library}"; kind = "library"; };
  service = mkPythonProject { src = ./fixtures/python-service; kind = "service"; };
  relaxed = mkPythonProject {
    src = ./fixtures/python-library;
    kind = "library";
    pyrightMode = "basic";
    checks = { ruff = false; pytest = false; };
  };
  tests = mkPythonProject { src = ./fixtures/python-library; kind = "library"; checks.cover = false; };
  started = lib.genAttrs [ "shapes" "draw" "tide" ] (name: mkPythonWorkspace { src = ./fixtures/python-new + "/${name}"; });
  workspace = mkPythonWorkspace { src = ./fixtures/python-workspace; };
  suite = mkPythonProject {
    src = ../build/python/neat;
    kind = "tool";
    checkInputs = [ pkgs.gitMinimal pkgs.gnumake pkgs.uv ];
  };
  flake = pythonFlake { src = ./fixtures/python-service; };

  edited = name: edit: pkgs.runCommand "python-library-${name}" { } ''
    cp -r ${./fixtures/python-library} $out && chmod -R u+w $out && cd $out
    ${edit}
  '';
  vulnerable = edited "vulnerable" ''
    printf '[[package]]\nname = "jinja2"\nversion = "2.4.1"\nsource = { registry = "https://pypi.org/simple" }\n' >> uv.lock
  '';
  over = source: check: check.overrideAttrs (old: { env = old.env // { inherit source; }; });
  fails = source: check: pkgs.testers.testBuildFailure (over source check);

  untyped = edited "untyped" "echo 'def first(xs): return xs[0]' >> src/measure/__init__.py";
  red = {
    ruff = fails (edited "unused-import" "echo 'import os' > src/measure/unused.py") library.checks.lint;
    format = fails (edited "unformatted" "echo 'x = {  }' > src/measure/ugly.py") library.checks.fmt;
    typeError = fails (edited "type-error" "echo 'width: int = \"wide\"' >> src/measure/__init__.py") library.checks.types;
    strictOnly = fails untyped library.checks.types;
    nothingTyped = fails (edited "no-sources" "find . -name '*.py' -delete") library.checks.types;
    pytest = fails (edited "failing-test" "echo 'def test_red() -> None: assert 1 == 2' > tests/test_red.py") library.checks.cover;
    test = fails (edited "failing-test-alone" "echo 'def test_red() -> None: assert 1 == 2' > tests/test_red.py") tests.checks.test;
    warning = fails (edited "warning" "printf 'import warnings\n\n\ndef test_w() -> None:\n    warnings.warn(\"old\", stacklevel=1)\n' > tests/test_w.py") library.checks.cover;
    floor = fails (edited "uncovered" "echo 'def test_nothing() -> None: assert True' > tests/test_measure.py") library.checks.cover;
    unused = fails (edited "undeclared" "echo 'import requests' > src/measure/net.py") library.checks.unused;
    audit = fails vulnerable library.checks.audit;
    wire = pkgs.testers.testBuildFailure library.checks.wire;
    noTests = fails (edited "no-tests" "rm tests/*.py") library.checks.cover;
    newDependency = fails (edited "new-dependency" "sed -i 's/\"pydantic>=2.12\"/\"pydantic>=2.12\", \"httpx\"/' pyproject.toml") library.checks.lock;
    raisedFloor = fails (edited "raised-floor" "sed -i 's/pydantic>=2.12/pydantic>=99/' pyproject.toml") library.checks.lock;
  };

  verbs = lib.attrNames (lib.importTOML ../build/python/neat/table.toml).verbs;

  locked = lib.listToAttrs (map (p: lib.nameValuePair p.name p.version)
    (lib.importTOML ./fixtures/python-service/uv.lock).package);

  refuses = value: !(builtins.tryEval (builtins.deepSeq (lib.attrNames value.checks) true)).success;
  base = { src = ./fixtures/python-library; kind = "library"; };
  assertions = {
    everyCheckIsOn = lib.attrNames library.checks == [ "audit" "cover" "fmt" "lint" "lock" "types" "unused" "wire" ];
    aServiceOnLinuxIsScanned = service.checks ? scan == pkgs.stdenv.isLinux;
    theScanIsSwitchedOff = !((mkPythonProject { src = ./fixtures/python-service; kind = "service"; checks.scan = false; }).checks ? scan);
    aCheckIsSwitchedOff = lib.attrNames relaxed.checks == [ "audit" "fmt" "lock" "types" "unused" "wire" ];
    theTestsRunWithoutCoverage = tests.checks ? test && !(tests.checks ? cover);
    anUnknownTestRootIsRefused = refuses (mkPythonProject (base // { testRoot = "mine"; }));
    everyVerbIsAnApp = lib.attrNames library.apps == lib.sort lib.lessThan ([ "default" ] ++ verbs);
    aVerbOfTheRepositoryIsAnApp = lib.attrNames workspace.apps == lib.sort lib.lessThan ([ "beat" "default" ] ++ verbs);
    aServiceRuns = service.apps.default == service.apps.run && service.apps ? scan == pkgs.stdenv.isLinux;
    aLibraryShowsTheVerbs = library.apps.default == library.apps.help;
    theMembersHaveTheirNames = lib.attrNames workspace.checks == lib.sort lib.lessThan (
      lib.concatMap (m: map (verb: "${m}-${verb}") [ "audit" "cover" "fmt" "lint" "lock" "types" "unused" ]) [ "apps-ruler" "packages-lengths" ]
        ++ map (verb: "packages-marks-${verb}") [ "cover" "fmt" "lint" "types" "unused" ]
        ++ map (verb: "jobs-tick-${verb}") [ "audit" "cover" "fmt" "lint" "lock" ] ++ [ "wire" ]);
    theMembersHaveTheirShells = lib.attrNames workspace.devShells == [ "apps-ruler" "default" "jobs-tick" "packages-lengths" "packages-marks" ];
    theInterpreterIsTheOneTheMemberNames = lib.hasPrefix "3.14" workspace.members."jobs/tick".pythonSet.python.pythonVersion;
    anUnknownMemberIsRefused = refuses (mkPythonWorkspace { src = ./fixtures/python-workspace; perMember."apps/x" = { }; });
    aWorkspaceIsNotOneProject = refuses (mkPythonProject { src = ./fixtures/python-workspace; kind = "tool"; });
    theWorkspaceIsAFlake = (workspaceFlake { src = ./fixtures/python-workspace; }).checks.x86_64-linux ? apps-ruler-lint;
    onlyLinuxHasTheImage = service.packages ? image == pkgs.stdenv.isLinux;
    anUnknownKindIsRefused = refuses (mkPythonProject (base // { kind = "job"; }));
    anUnknownCheckIsRefused = refuses (mkPythonProject (base // { checks.mypy = true; }));
    aCheckIsABoolean = refuses (mkPythonProject (base // { checks.ruff = "yes"; }));
    anUnknownModeIsRefused = refuses (mkPythonProject (base // { pyrightMode = "loose"; }));
    aLibraryHasNoImage = refuses (mkPythonProject (base // { image.port = 1; }));
    anUnknownImageKeyIsRefused = refuses (mkPythonProject (base // { src = ./fixtures/python-service; kind = "service"; image.ports = 1; }));
    anUnknownModuleIsRefused = refuses (mkPythonProject (base // { src = ./fixtures/python-service; kind = "service"; image.modules = [ "tkinter" ]; }));
    theFlakeServesEverySystem = lib.attrNames flake.packages == [ "aarch64-darwin" "aarch64-linux" "x86_64-linux" ];
    theFlakeIsTheProject = flake.checks.x86_64-linux ? types && flake.devShells.x86_64-linux ? default && flake.packages.x86_64-linux ? image;
    theLockDiffersFromNixpkgs = locked.fastapi != pkgs.python3Packages.fastapi.version;
  };
  wrong = lib.attrNames (lib.filterAttrs (_: ok: !ok) assertions);
in
assert wrong == [ ] || throw "python-project: ${lib.concatStringsSep ", " wrong}";
pkgs.runCommand "python-project-test"
  {
    nativeBuildInputs = [ pkgs.curl pkgs.gitMinimal ];
    __darwinAllowLocalNetworking = true;
    green = lib.concatMap (p: lib.attrValues (removeAttrs p.checks [ "scan" "wire" "audit" ])) ([ library service workspace suite ] ++ lib.attrValues started) ++ [
      library.packages.default
      library.checks.audit
      tests.checks.test
      (over untyped relaxed.checks.types)
    ];
    shells = map (p: p.devShells.default) [ library service workspace ];
    wanted = builtins.toJSON locked;
  }
  ''
    test "$(${workspace.apps.beat.program} | tail -1)" = "says: tock"
    says() { grep -q -- "$2" "$1/testBuildFailure.log" || { echo "$1 failed for another reason:"; cat "$1/testBuildFailure.log"; exit 1; }; }
    says ${red.ruff} F401
    says ${red.format} "would be reformatted"
    says ${red.typeError} reportAssignmentType
    says ${red.strictOnly} reportMissingParameterType
    says ${red.nothingTyped} "read no source file"
    says ${red.pytest} "assert 1 == 2"
    says ${red.test} "assert 1 == 2"
    says ${red.warning} "UserWarning: old"
    says ${red.floor} "fail-under=80"
    says ${red.unused} "'requests' imported but missing"
    says ${red.audit} "jinja2 2.4.1"
    says ${red.wire} "tools/neat/neat.py: missing"
    says ${red.noTests} "no tests ran"
    says ${red.newDependency} "uv.lock does not agree"
    says ${red.raisedFloor} "uv.lock does not agree"

    export HOME=$TMPDIR
    mkdir path new && ln -s ${pkgs.writeShellScript "uv" "cat $LOCK > uv.lock"} path/uv
    ${lib.concatStrings (lib.mapAttrsToList (name: kind: ''
      (cd new && LOCK=${./fixtures/python-new + "/${name}/uv.lock"} NEAT_NIX=${pkgs.writeText "nix.json" (builtins.toJSON { substrate = "github:pleme-io/substrate"; entry = "python"; })} \
        PATH=$PWD/../path:$PATH ${pkgs.python3.interpreter} ${../build/python/neat}/neat.py new ${kind} ${name})
      grep -q 'substrate.python.workspace' new/${name}/flake.nix
      diff -r -x tools -x .git -x flake.nix new/${name} ${./fixtures/python-new + "/${name}"}
      (cd new/${name} && ${started.${name}.apps.wire.program} --check)
      echo >> new/${name}/.envrc
      if (cd new/${name} && ${started.${name}.apps.wire.program} --check); then echo "a drifted .envrc passed"; exit 1; fi
    '') { shapes = "library"; draw = "tool"; tide = "service"; })}

    test "$(${workspace.apps.run.program} apps/ruler 5.08)" = "2.00 ||"
    test "$(${workspace.packages.jobs-tick}/bin/tick)" = "says: tick"
    test "$(${workspace.apps.run.program} jobs/tick tock | tail -1)" = "says: tock"
    ${lib.concatMapStrings (verb: ''
      ${library.apps.help.program} | grep -q '^  ${verb} '
    '') verbs}

    ${service.packages.env}/bin/python ${./fixtures/python-locked-versions.py}

    GREETER_HOST=127.0.0.1 GREETER_PORT=18417 ${service.apps.run.program} & pid=$!
    curl -sSf --retry 40 --retry-delay 1 --retry-connrefused http://127.0.0.1:18417/greetings/ana | grep -q '"hello ana"'
    kill $pid
    touch $out
  ''
