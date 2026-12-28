{ pkgs, substrateLib, pythonFlake }:
let
  inherit (pkgs) lib;
  inherit (substrateLib) mkPythonProject;

  library = mkPythonProject { src.outPath = "${./fixtures/python-library}"; kind = "library"; };
  service = mkPythonProject { src = ./fixtures/python-service; kind = "service"; };
  relaxed = mkPythonProject {
    src = ./fixtures/python-library;
    kind = "library";
    pyrightMode = "basic";
    checks.ruff = false;
  };
  flake = pythonFlake { src = ./fixtures/python-service; };

  edited = name: edit: pkgs.runCommand "python-library-${name}" { } ''
    cp -r ${./fixtures/python-library} $out && chmod -R u+w $out && cd $out
    ${edit}
  '';
  over = source: check: check.overrideAttrs (old: { env = old.env // { inherit source; }; });
  fails = source: check: pkgs.testers.testBuildFailure (over source check);

  untyped = edited "untyped" "echo 'def first(xs): return xs[0]' >> src/measure/__init__.py";
  red = {
    ruff = fails (edited "unused-import" "echo 'import os' > src/measure/unused.py") library.checks.ruff;
    format = fails (edited "unformatted" "echo 'x = {  }' > src/measure/ugly.py") library.checks.format;
    typeError = fails (edited "type-error" "echo 'width: int = \"wide\"' >> src/measure/__init__.py") library.checks.pyright;
    strictOnly = fails untyped library.checks.pyright;
    nothingTyped = fails (edited "no-sources" "find . -name '*.py' -delete") library.checks.pyright;
    pytest = fails (edited "failing-test" "echo 'def test_red() -> None: assert 1 == 2' > tests/test_red.py") library.checks.pytest;
    noTests = fails (edited "no-tests" "rm tests/*.py") library.checks.pytest;
    newDependency = fails (edited "new-dependency" "sed -i 's/\"pydantic>=2.12\"/\"pydantic>=2.12\", \"httpx\"/' pyproject.toml") library.checks.lock;
    raisedFloor = fails (edited "raised-floor" "sed -i 's/pydantic>=2.12/pydantic>=99/' pyproject.toml") library.checks.lock;
  };

  locked = lib.listToAttrs (map (p: lib.nameValuePair p.name p.version)
    (lib.importTOML ./fixtures/python-service/uv.lock).package);

  refuses = value: !(builtins.tryEval (builtins.deepSeq (lib.attrNames value.checks) true)).success;
  base = { src = ./fixtures/python-library; kind = "library"; };
  assertions = {
    everyCheckIsOn = lib.attrNames library.checks == [ "format" "lock" "pyright" "pytest" "ruff" ];
    aServiceOnLinuxIsScanned = service.checks ? scan == pkgs.stdenv.isLinux;
    theScanIsSwitchedOff = !((mkPythonProject { src = ./fixtures/python-service; kind = "service"; checks.scan = false; }).checks ? scan);
    aCheckIsSwitchedOff = lib.attrNames relaxed.checks == [ "format" "lock" "pyright" "pytest" ];
    aLibraryRunsNothing = lib.attrNames library.apps == [ "test" ];
    aServiceRuns = lib.attrNames service.apps == [ "default" "run" ] ++ lib.optional pkgs.stdenv.isLinux "scan" ++ [ "test" ];
    onlyLinuxHasTheImage = service.packages ? image == pkgs.stdenv.isLinux;
    anUnknownKindIsRefused = refuses (mkPythonProject (base // { kind = "job"; }));
    anUnknownCheckIsRefused = refuses (mkPythonProject (base // { checks.mypy = true; }));
    aCheckIsABoolean = refuses (mkPythonProject (base // { checks.ruff = "yes"; }));
    anUnknownModeIsRefused = refuses (mkPythonProject (base // { pyrightMode = "loose"; }));
    aLibraryHasNoImage = refuses (mkPythonProject (base // { image.port = 1; }));
    anUnknownImageKeyIsRefused = refuses (mkPythonProject (base // { src = ./fixtures/python-service; kind = "service"; image.ports = 1; }));
    anUnknownModuleIsRefused = refuses (mkPythonProject (base // { src = ./fixtures/python-service; kind = "service"; image.modules = [ "tkinter" ]; }));
    theFlakeServesEverySystem = lib.attrNames flake.packages == [ "aarch64-darwin" "aarch64-linux" "x86_64-linux" ];
    theFlakeIsTheProject = flake.checks.x86_64-linux ? pyright && flake.devShells.x86_64-linux ? default && flake.packages.x86_64-linux ? image;
    theLockDiffersFromNixpkgs = locked.fastapi != pkgs.python3Packages.fastapi.version;
  };
  wrong = lib.attrNames (lib.filterAttrs (_: ok: !ok) assertions);
in
assert wrong == [ ] || throw "python-project: ${lib.concatStringsSep ", " wrong}";
pkgs.runCommand "python-project-test"
  {
    nativeBuildInputs = [ pkgs.curl ];
    __darwinAllowLocalNetworking = true;
    green = lib.attrValues library.checks ++ lib.attrValues (removeAttrs service.checks [ "scan" ]) ++ [
      library.packages.default
      (over untyped relaxed.checks.pyright)
    ];
    shells = map (p: p.devShells.default) [ library service ];
    wanted = builtins.toJSON locked;
  }
  ''
    says() { grep -q -- "$2" "$1/testBuildFailure.log" || { echo "$1 failed for another reason:"; cat "$1/testBuildFailure.log"; exit 1; }; }
    says ${red.ruff} F401
    says ${red.format} "would be reformatted"
    says ${red.typeError} reportAssignmentType
    says ${red.strictOnly} reportMissingParameterType
    says ${red.nothingTyped} "read no source file"
    says ${red.pytest} "assert 1 == 2"
    says ${red.noTests} "no tests ran"
    says ${red.newDependency} "uv.lock does not agree"
    says ${red.raisedFloor} "uv.lock does not agree"

    ${service.packages.env}/bin/python ${./fixtures/python-locked-versions.py}

    GREETER_HOST=127.0.0.1 GREETER_PORT=18417 ${service.apps.run.program} & pid=$!
    curl -sSf --retry 40 --retry-delay 1 --retry-connrefused http://127.0.0.1:18417/greetings/ana | grep -q '"hello ana"'
    kill $pid
    touch $out
  ''
