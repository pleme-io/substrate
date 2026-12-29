# Python Project Builder
#
# One entry for a Python repository: its source and its kind in, its packages,
# checks, apps and dev shell out. Every dependency comes from the repository's
# own `uv.lock` through uv2nix; none is listed again in Nix.
#
# Usage (via substrate lib):
#   project = substrateLib.mkPythonProject { src = ./.; kind = "service"; };
#
# Usage (standalone):
#   (import "${substrate}/lib/build/python/project.nix" {
#     inherit pkgs;
#     inherit (substrate.inputs) uv2nix pyproject-nix pyproject-build-systems;
#   }).mkPythonProject { src = ./.; kind = "library"; };
#
# Required attrs:
#   src   — repository root, holding pyproject.toml and uv.lock
#   kind  — "library", "tool" or "service"
#
# Optional attrs:
#   python           — nixpkgs attribute of the interpreter (default: "python3")
#   sourcePreference — "wheel" or "sdist" (default: "wheel")
#   extras           — optional-dependencies the built project ships (default: [])
#   groups           — dependency-groups of the test environment (default: null, all)
#   script           — entry of [project.scripts] to run (default: the project's
#                      name, or the only script)
#   checks           — { ruff, format, pyright, pytest, lock, scan } booleans
#                      (default: true); scan is the CVE gate of the image, so
#                      only a service on Linux has it. It accepts a finding
#                      only when the interpreter in the image carries its patch
#                      and a probe shows it fixed (lib/security/patch-proof.nix)
#   pyrightMode      — "off", "basic", "standard" or "strict" (default: "strict")
#   pytestArgs       — extra pytest arguments (default: [])
#   checkInputs      — packages the tests need on PATH (default: [])
#   shellPackages    — extra packages of the dev shell (default: [])
#   overrides        — final: prev: { } over the Python set, for a package whose
#                      sdist does not declare its build system
#   image            — service only:
#     name           — repository name of the image (default: the project's name)
#     tag            — default: the project's version
#     port           — exposed TCP port (default: 8080)
#     env            — list of "NAME=value" (default: [])
#     labels         — OCI labels (default: {})
#     sourceRepo     — "<owner>/<name>" the image is built from (default: null)
#     writablePaths  — directories the image's user may write (default: [])
#     interpreter    — "shell-free" builds the fixed CPython of the CVE catalog
#                      without its shell, tests and Tk; "project" ships the
#                      interpreter of the checks (default: "shell-free")
#     modules        — modules of the standard library the shell-free interpreter
#                      keeps: "curses", "gdbm", "readline", "sqlite" (default: [])
#
# Returns { packages, checks, apps, devShells, pythonSet }, and imagePythonSet
# for a service on Linux.
{
  pkgs,
  uv2nix,
  pyproject-nix,
  pyproject-build-systems,
  hardened ? import ../oci/hardened-base.nix { inherit pkgs; },
  cveGate ? import ../../security/cve-gate.nix { inherit pkgs; },
  runtimePkgs ? import ../../security/mk-hardened-pkgs.nix { inherit (pkgs) lib; } {
    inherit pkgs;
    mitigations = (import ../../security/cve-profiles.nix).python313;
  },
  tataraScript ? null,
}:
let
  inherit (pkgs) lib;
  check = import ../../types/assertions.nix;

  withDefaults = field: defaults: given:
    let
      unknown = lib.attrNames (removeAttrs (check.attrs field given) (lib.attrNames defaults));
    in
    if unknown != [ ] then
      throw "${field}: unknown ${lib.concatStringsSep ", " unknown}; it takes ${lib.concatStringsSep ", " (lib.attrNames defaults)}"
    else
      defaults // given;

  fixed = interpreter:
    runtimePkgs."python${lib.replaceStrings [ "." ] [ "" ] interpreter.pythonVersion}_runtime" or interpreter;

  optionalModules = [ "curses" "gdbm" "readline" "sqlite" ];
  shellFree = modules: interpreter:
    let
      keeps = module: lib.elem module modules;
      python = ((fixed interpreter).override {
        self = python;
        bashNonInteractive = pkgs.emptyDirectory;
        ncurses = if keeps "curses" || keeps "readline" then pkgs.ncurses else null;
        withGdbm = keeps "gdbm";
        withReadline = keeps "readline";
        withSqlite = keeps "sqlite";
        stripConfig = true;
        stripIdlelib = true;
        stripTests = true;
        stripTkinter = true;
      }).overrideAttrs (old: {
        postFixup = old.postFixup + "rm $out/lib/python*/ctypes/macholib/fetch_macholib";
        passthru = old.passthru // { pythonOnBuildForHost = python; };
      });
    in
    python;
in
{
  mkPythonProject = {
    src,
    kind,
    python ? "python3",
    sourcePreference ? "wheel",
    extras ? [ ],
    groups ? null,
    script ? null,
    checks ? { },
    pyrightMode ? "strict",
    pytestArgs ? [ ],
    checkInputs ? [ ],
    shellPackages ? [ ],
    overrides ? _: _: { },
    image ? { },
  }:
  let
    enabled = withDefaults "checks" {
      ruff = true;
      format = true;
      pyright = true;
      pytest = true;
      lock = true;
      scan = true;
    } checks;

    pyproject = lib.importTOML "${src}/pyproject.toml";
    project = pyproject.project or (throw "${toString src}/pyproject.toml: has no [project] table; mkPythonProject builds one project, not a virtual workspace root");
    name = pyproject-nix.lib.pypa.normalizePackageName (check.nonEmptyStr "project.name" project.name);
    scripts = lib.attrNames (project.scripts or { });

    command =
      if script != null then
        check.enum "script" scripts script
      else if lib.elem project.name scripts then
        project.name
      else if lib.length scripts == 1 then
        lib.head scripts
      else
        throw "${name}: a ${kind} needs an entry in [project.scripts]; found [${lib.concatStringsSep ", " scripts}], name one with `script`";

    oci = withDefaults "image" {
      name = name;
      tag = project.version or (throw "${name}: the version is dynamic; give image.tag");
      port = 8080;
      env = [ ];
      labels = { };
      sourceRepo = null;
      writablePaths = [ ];
      interpreter = "shell-free";
      modules = [ ];
    } image;

    interpreter = pkgs.${python} or (throw "python: nixpkgs has no ${python}");

    workspace = uv2nix.lib.workspace.loadWorkspace { workspaceRoot = src; };
    devSpec.${name} =
      if groups == null then
        workspace.deps.all.${name}
      else
        lib.unique (extras ++ groups);

    setFor = interpreter:
      (pkgs.callPackage pyproject-nix.build.packages { python = interpreter; }).overrideScope (
        lib.composeManyExtensions [
          pyproject-build-systems.overlays.wheel
          (workspace.mkPyprojectOverlay {
            inherit sourcePreference;
            dependencies = devSpec;
          })
          overrides
        ]
      );

    pythonSet = setFor interpreter;
    envOf = set: set.mkVirtualEnv "${name}-env" { ${name} = extras; };
    devEnv = pythonSet.mkVirtualEnv "${name}-dev-env" devSpec;

    applicationOf = set:
      (pkgs.callPackages pyproject-nix.build.util { }).mkApplication {
        venv = envOf set;
        package = set.${name};
      };
    application = applicationOf pythonSet;

    testEnv =
      if pythonSet ? pytest then
        devEnv
      else
        throw "${name}: uv.lock holds no pytest; run `uv add --dev pytest`, or set checks.pytest = false";

    pyrightConfig = pkgs.writeText "pyrightconfig.json" (builtins.toJSON (
      if builtins.pathExists "${src}/pyrightconfig.json" then
        throw "${name}: move pyrightconfig.json into [tool.pyright] of pyproject.toml, where pyrightMode can be laid over it"
      else
        removeAttrs (pyproject.tool.pyright or { }) [ "venv" "venvPath" ] // { typeCheckingMode = pyrightMode; }
    ));

    uvEnv = {
      UV_PYTHON = interpreter.interpreter;
      UV_PYTHON_DOWNLOADS = "never";
    };

    mkCheck = id: nativeBuildInputs: run:
      pkgs.runCommand "${name}-${id}" { inherit nativeBuildInputs; env = uvEnv // { source = "${src}"; }; } ''
        cp -r $source source && chmod -R u+w source && cd source
        export HOME=$TMPDIR
        ${run}
        touch $out
      '';

    allChecks = {
      ruff = mkCheck "ruff" [ pkgs.ruff ] "ruff check --no-cache .";
      format = mkCheck "format" [ pkgs.ruff ] "ruff format --no-cache --check --diff .";
      pyright = mkCheck "pyright" [ pkgs.pyright ] ''
        cp ${pyrightConfig} pyrightconfig.json
        pyright --stats --pythonpath ${devEnv}/bin/python | tee report
        grep -q 'Found [1-9][0-9]* source file' report || { echo "pyright read no source file"; exit 1; }
      '';
      pytest = mkCheck "pytest" ([ testEnv ] ++ checkInputs) "pytest -p no:cacheprovider ${lib.escapeShellArgs pytestArgs}";
      lock = mkCheck "lock" [ pkgs.uv ] ''
        uv lock --check --offline || { echo "uv.lock does not agree with pyproject.toml; run: uv lock"; exit 1; }
      '';
    } // lib.optionalAttrs hasImage {
      scan = cveGate.mkCveGateCheck (gateArgs // { inherit name; });
    };

    hasImage = kind == "service" && pkgs.stdenv.isLinux;
    gateArgs = {
      imagePath = ociImage;
      scanner = "grype";
      failOn = [ "negligible" ];
      failOnAny = true;
      patchedInterpreter = imageSet.python;
      inherit tataraScript;
    };

    imageSet = {
      "project" = pythonSet;
      "shell-free" = setFor (shellFree oci.modules interpreter);
    }.${oci.interpreter};
    imageApplication = (applicationOf imageSet).overrideAttrs (
      lib.optionalAttrs (oci.interpreter == "shell-free") {
        disallowedRequisites = [ interpreter pkgs.bash pkgs.bashNonInteractive pkgs.busybox pkgs.coreutils pkgs.dash ];
      }
    );

    ociImage = hardened.mkPackageImage {
      service = name;
      base = hardened.bases.distroless-glibc;
      dedupeBase = true;
      package = imageApplication;
      publishName = oci.name;
      publishTag = oci.tag;
      entrypoint = [ "${imageApplication}/bin/${command}" ];
      exposedPorts."${toString oci.port}/tcp" = { };
      env = [
        "PYTHONDONTWRITEBYTECODE=1"
        "PYTHONUNBUFFERED=1"
        "SSL_CERT_FILE=/etc/ssl/certs/ca-bundle.crt"
      ] ++ oci.env;
      inherit (oci) labels sourceRepo writablePaths;
    };

    runs = kind != "library";
    app = program: description: { type = "app"; inherit program; meta = { inherit description; }; };

    editableWorkspace = uv2nix.lib.workspace.loadWorkspace {
      workspaceRoot = if lib.isPath src then src else /. + builtins.unsafeDiscardStringContext "${src}";
    };
    editableSet = pythonSet.overrideScope (lib.composeExtensions
      (editableWorkspace.mkEditablePyprojectOverlay { root = "$REPO_ROOT"; })
      (final: prev: {
        ${name} = prev.${name}.overrideAttrs (old: {
          nativeBuildInputs = old.nativeBuildInputs ++ final.resolveBuildSystem { editables = [ ]; };
        });
      }));
  in
  assert check.all ([
    (check.enum "kind" [ "library" "tool" "service" ] kind)
    (check.nonEmptyStr "python" python)
    (check.enum "sourcePreference" [ "wheel" "sdist" ] sourcePreference)
    (check.listOfStr "extras" extras)
    (check.listOfStr "groups" (if groups == null then [ ] else groups))
    (check.enum "pyrightMode" [ "off" "basic" "standard" "strict" ] pyrightMode)
    (check.listOfStr "pytestArgs" pytestArgs)
    (check.list "checkInputs" checkInputs)
    (check.list "shellPackages" shellPackages)
  ] ++ lib.mapAttrsToList (id: check.bool "checks.${id}") enabled);
  assert kind == "service" || image == { } || throw "image: only a service has one, and kind is ${kind}";
  assert kind != "service" || check.all [
    (check.nonEmptyStr "image.name" oci.name)
    (check.nonEmptyStr "image.tag" oci.tag)
    (check.port "image.port" oci.port)
    (check.listOfStr "image.env" oci.env)
    (check.attrs "image.labels" oci.labels)
    (check.listOfStr "image.writablePaths" oci.writablePaths)
    (check.enum "image.interpreter" [ "shell-free" "project" ] oci.interpreter)
    (check.all (map (check.enum "image.modules" optionalModules) (check.listOfStr "image.modules" oci.modules)))
  ];
  {
    packages = {
      default = if runs then application else pythonSet.${name};
      env = envOf pythonSet;
    } // lib.optionalAttrs hasImage { image = ociImage; };

    checks = lib.filterAttrs (id: _: enabled.${id}) allChecks;

    apps = lib.optionalAttrs runs {
      default = app "${application}/bin/${command}" "Run ${name}";
      run = app "${application}/bin/${command}" "Run ${name}";
    } // lib.optionalAttrs enabled.pytest {
      test = app "${testEnv}/bin/pytest" "Test ${name}";
    } // lib.optionalAttrs hasImage {
      scan = app "${cveGate.mkCveGateApp gateArgs}" "Scan the image of ${name} against today's CVE database";
    };

    devShells.default = pkgs.mkShellNoCC {
      packages = [ pkgs.uv pkgs.ruff pkgs.pyright (editableSet.mkVirtualEnv "${name}-shell-env" devSpec) ]
        ++ checkInputs ++ shellPackages;
      env = uvEnv // { UV_NO_SYNC = "1"; };
      shellHook = ''
        unset PYTHONPATH
        export REPO_ROOT=$(${pkgs.gitMinimal}/bin/git rev-parse --show-toplevel)
      '';
    };

    inherit pythonSet;
  } // lib.optionalAttrs hasImage { imagePythonSet = imageSet; };
}
