# Python Project Builder
#
# One entry for a Python repository, of one project or of several: its source in, its
# packages, checks, apps and dev shells out. Every dependency comes from the repository's
# own `uv.lock` through uv2nix; none is listed again in Nix. The checks and apps are the
# verbs of `neat/table.toml`, and all of them run `neat/neat.py`, the same program a person
# without Nix runs through `make`.
#
# Usage (via substrate lib):
#   project = substrateLib.mkPythonProject { src = ./.; kind = "service"; };
#   workspace = substrateLib.mkPythonWorkspace { src = ./.; };
#
# Usage (standalone):
#   (import "${substrate}/lib/build/python/project.nix" {
#     inherit pkgs;
#     inherit (substrate.inputs) uv2nix pyproject-nix pyproject-build-systems;
#   }).mkPythonProject { src = ./.; kind = "library"; };
#
# neat.toml, at the root of src, is read by both ways:
#   [members."<directory>"]   one per project; "." when the root is the project
#   kind      — "library", "tool" or "service" (default: "tool" with [project.scripts])
#   floor     — coverage floor (default: [tool.coverage.report] fail_under, then table.toml)
#   off       — verbs that are not checked here
#   defaults  — which of "ruff", "pyright", "pytest" take our defaults (default: all)
#   run       — { command = "python.module" } for a project without [project.scripts]
#   quick     — pytest arguments before a push
#   env       — the member whose environment and uv.lock this one uses, for a package
#               without a lock of its own (default: itself)
#   tools     — { program = "nixpkgs attribute"; } the tests start; without Nix the suite
#               names the ones that are not on PATH
#   reads     — other directories of src the tests read
#   python    — nixpkgs attribute of the interpreter (default: .python-version, then
#               the oldest that requires-python accepts, not older than "python3")
#   [wire] keep = [ files the suite leaves alone ]   [hooks] install = false
#   [new] substrate, entry — the flake input a new project names
#   [new.parts.<name>] help, from — a part this repository is made of: `new <name> x` copies
#               the files of `from`, with @name@, @module@ and @Name@ filled in names and texts
#   [verbs.<name>] help, member, command — a verb of this repository: a command under `run`
#
# mkPythonWorkspace takes `src` and `perMember."<directory>"`, attrs of the list below.
# mkPythonProject takes `src`, `kind` and the list:
#   python           — nixpkgs attribute of the interpreter
#   sourcePreference — "wheel" or "sdist" (default: "wheel")
#   extras           — optional-dependencies the built project ships (default: [])
#   groups           — dependency-groups of the test environment (default: null, all)
#   script           — the command to run (default: the project's name, or the only one)
#   checks           — { <verb> = false; } switches one off; also `scan`, the CVE gate of
#                      the image, which only a service on Linux has. It accepts a finding
#                      only when the interpreter in the image carries its patch and a probe
#                      shows it fixed (lib/security/patch-proof.nix). The names ruff, format,
#                      pyright and pytest mean lint, fmt, types, and test with cover
#   pyrightMode      — "off", "basic", "standard" or "strict" (default: null, what
#                      [tool.pyright] says, else "strict")
#   pytestArgs       — extra pytest arguments (default: [])
#   checkInputs      — packages the tests need on PATH (default: [])
#   testRoot         — "own" runs the tests on Linux under a root directory of their own,
#                      and as user 0 of a namespace, with /bin, /usr/bin and /tmp as on a
#                      host; the root of the Nix sandbox belongs to a user nobody knows,
#                      and a program that checks who may write above a file refuses it.
#                      "builder" runs them as the builder is (default: "own")
#   shellPackages    — extra packages of the dev shell (default: [])
#   newProject       — { substrate, entry }: the flake input the verb `new` writes, and the
#                      path of these functions in it (both functions take it)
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
# Returns { packages, checks, apps, devShells, members }. A project at the root has the plain
# names (packages.default, checks.lint, devShells.default); a member's carry its directory
# (packages.<member>, checks.<member>-lint, devShells.<member>). mkPythonProject adds
# pythonSet, and imagePythonSet for a service on Linux.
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
  grypeDb ? import ../../security/grype-db.nix { inherit pkgs; },
}:
let
  inherit (pkgs) lib;
  suite = lib.fileset.toSource {
    root = ./neat;
    fileset = lib.fileset.unions [ ./neat/neat.py ./neat/table.toml ./neat/templates.toml ];
  };
  inherit (lib.importTOML ./neat/table.toml) verbs;
  gates = lib.filter (verb: verbs.${verb}.gate or false) (lib.attrNames verbs);
  whole = verb: verbs.${verb}.whole or false;
  olderNames = { ruff = [ "lint" ]; format = [ "fmt" ]; pyright = [ "types" ]; pytest = [ "test" "cover" ]; };

  under = base: dir: if dir == "." then "${base}" else "${base}/${dir}";
  joined = dir: path:
    let
      step = done: part:
        if part == "." || part == "" then done
        else if part == ".." && done != [ ] then lib.init done
        else if part == ".." then throw "${path}, seen from ${dir}, is outside the repository"
        else done ++ [ part ];
      parts = lib.foldl' step [ ] (lib.splitString "/" "${dir}/${path}");
    in
    if parts == [ ] then "." else lib.concatStringsSep "/" parts;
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

  memberOf = {
    src,
    dir,
    row ? { },
    kind ? row.kind or null,
    python ? row.python or null,
    sourcePreference ? "wheel",
    extras ? [ ],
    groups ? null,
    script ? null,
    checks ? { },
    pyrightMode ? null,
    pytestArgs ? [ ],
    checkInputs ? [ ],
    shellPackages ? [ ],
    overrides ? _: _: { },
    testRoot ? "own",
    image ? { },
  } @ args:
  let
    checkInputs = args.checkInputs or [ ] ++ lib.mapAttrsToList
      (program: attr: pkgs.${attr} or (throw "${dir}: nixpkgs has no ${attr}, which tools names for ${program}"))
      (row.tools or { });
    enabled = withDefaults "checks" (lib.genAttrs (gates ++ lib.attrNames olderNames ++ [ "scan" ]) (_: true)) checks;
    off = lib.unique ((row.off or [ ]) ++ lib.concatMap (id: lib.optionals (!enabled.${id}) (olderNames.${id} or [ id ]))
      (lib.remove "scan" (lib.attrNames enabled)));
    config = removeAttrs row [ "off" "kind" ] // { kind = actualKind; } // lib.optionalAttrs (off != [ ]) { inherit off; };
    on = lib.subtractLists off gates;
    envDir = row.env or dir;
    asked = lib.filter (verb: !(whole verb) && !(envDir != dir && verbs.${verb}.of_the_lock or false) && !(lib.any (other: verbs.${other}.instead_of or null == verb) on)) on;

    pyproject = lib.importTOML "${src}/${dir}/pyproject.toml";
    project = pyproject.project or (throw "${toString src}/${dir}/pyproject.toml: has no [project] table; name the directories of the projects in neat.toml");
    actualKind =
      if kind == null then (if scripts != [ ] then "tool" else "library")
      else if row ? kind && row.kind != kind then throw "${dir}: neat.toml says ${row.kind}, the flake says ${kind}"
      else kind;

    lockDir =
      if builtins.pathExists "${src}/${envDir}/uv.lock" then envDir
      else if builtins.pathExists "${src}/uv.lock" then "."
      else throw "${envDir}: no uv.lock there and none at the root; run `uv lock`";
    locals = lib.concatMap
      (p: let at = p.source.editable or p.source.directory or null; in lib.optional (at != null) { inherit (p) name; at = joined lockDir at; })
      (lib.importTOML "${src}/${lockDir}/uv.lock").package;
    localDirs = map (p: p.at) locals;
    above = lib.concatMap (n: map (joined (lib.concatStringsSep "/" (lib.take n (lib.splitString "/" dir)))) [ "pyproject.toml" "ruff.toml" ".ruff.toml" ])
      (lib.range 1 (lib.length (lib.splitString "/" dir) - 1));
    held = lib.unique ([ dir envDir ] ++ above ++ localDirs ++ map (joined ".") (row.reads or [ ])
      ++ lib.optionals (lockDir != envDir) (map (joined lockDir) [ "uv.lock" "pyproject.toml" ]));
    source =
      if lib.elem "." held then "${src}"
      else
        "${builtins.path {
          name = "${name}-source";
          path = "${src}";
          filter = path: _:
            let at = lib.removePrefix "${src}/" path; in
            lib.any (kept: at == kept || lib.hasPrefix "${kept}/" at || lib.hasPrefix "${at}/" kept) held;
        }}";
    name = pyproject-nix.lib.pypa.normalizePackageName (check.nonEmptyStr "project.name" project.name);
    modules = row.run or { };
    scripts = lib.attrNames (project.scripts or { } // modules);

    command =
      if script != null then
        check.enum "script" scripts script
      else if lib.elem project.name scripts then
        project.name
      else if lib.length scripts == 1 then
        lib.head scripts
      else
        throw "${name}: a ${actualKind} needs an entry in [project.scripts], or a module under run in neat.toml; found [${lib.concatStringsSep ", " scripts}], name one with `script`";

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

    minorOf = version: let found = builtins.match "[^0-9]*3\\.([0-9]+).*" version; in if found == null then null else lib.toInt (lib.head found);
    usual = minorOf pkgs.python3.pythonVersion;
    pinned = if builtins.pathExists "${src}/${dir}/.python-version" then minorOf (builtins.readFile "${src}/${dir}/.python-version") else null;
    oldest = minorOf (project.requires-python or "");
    wanted =
      if python != null then python
      else if pinned != null then "python3${toString pinned}"
      else if oldest != null && oldest > usual then "python3${toString oldest}"
      else "python3";
    interpreter = pkgs.${wanted} or (throw "python: nixpkgs has no ${wanted}");

    workspace = uv2nix.lib.workspace.loadWorkspace { workspaceRoot = under source lockDir; };
    envProject = pyproject-nix.lib.pypa.normalizePackageName (lib.importTOML "${src}/${envDir}/pyproject.toml").project.name;
    devSpec.${envProject} =
      if groups == null then
        workspace.deps.all.${envProject}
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
    needsNode = pythonSet ? pyright && !(pythonSet ? nodejs-wheel-binaries);
    envOf = set: set.mkVirtualEnv "${name}-env" { ${name} = extras; };

    applicationOf = set:
      if modules == { } then
        (pkgs.callPackages pyproject-nix.build.util { }).mkApplication {
          venv = envOf set;
          package = set.${name};
        }
      else
        pkgs.runCommand "${name}-${project.version or "0"}" { nativeBuildInputs = [ pkgs.makeBinaryWrapper ]; meta.mainProgram = if script != null then script else lib.head scripts; } ''
          mkdir -p $out/share
          cp -r ${under source dir} $out/share/${name}
          ${lib.concatStrings (lib.mapAttrsToList (id: module: ''
            makeBinaryWrapper ${envOf set}/bin/python $out/bin/${id} --add-flags "-P -m ${module}" --set PYTHONPATH $out/share/${name}
          '') modules)}
        '';
    application = applicationOf pythonSet;

    hasImage = actualKind == "service" && pkgs.stdenv.isLinux;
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

    runs = actualKind != "library";

    editableWorkspace = uv2nix.lib.workspace.loadWorkspace {
      workspaceRoot = /. + builtins.unsafeDiscardStringContext (under source lockDir);
    };
    editableSet = pythonSet.overrideScope (lib.composeExtensions
      (editableWorkspace.mkEditablePyprojectOverlay { root = "$REPO_ROOT${lib.optionalString (lockDir != ".") "/${lockDir}"}"; })
      (final: prev: lib.genAttrs (map (p: p.name) locals) (id: prev.${id}.overrideAttrs (old: {
        nativeBuildInputs = old.nativeBuildInputs ++ final.resolveBuildSystem { editables = [ ]; };
      }))));
  in
  assert check.all ([
    (check.enum "kind" [ "library" "tool" "service" ] actualKind)
    (check.nonEmptyStr "python" wanted)
    (check.enum "sourcePreference" [ "wheel" "sdist" ] sourcePreference)
    (check.listOfStr "extras" extras)
    (check.listOfStr "groups" (if groups == null then [ ] else groups))
    (check.enum "pyrightMode" [ "off" "basic" "standard" "strict" ] (if pyrightMode == null then "strict" else pyrightMode))
    (check.enum "testRoot" [ "own" "builder" ] testRoot)
    (check.listOfStr "pytestArgs" pytestArgs)
    (check.list "checkInputs" checkInputs)
    (check.list "shellPackages" shellPackages)
  ] ++ lib.mapAttrsToList (id: check.bool "checks.${id}") enabled);
  assert actualKind == "service" || image == { } || throw "image: only a service has one, and kind is ${actualKind}";
  assert actualKind != "service" || check.all [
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
    inherit name dir config asked runs testRoot pythonSet needsNode checkInputs shellPackages source;
    packages = {
      default = if runs then application else pythonSet.${name};
      env = envOf pythonSet;
    } // lib.optionalAttrs hasImage { image = ociImage; };

    told = {
      python = interpreter.interpreter;
      inherit pytestArgs;
    } // lib.optionalAttrs (pyrightMode != null) { inherit pyrightMode; };
    tools = lib.optional needsNode "${pkgs.nodejs-slim}/bin" ++ map (p: "${lib.getBin p}/bin") checkInputs;
    locals = localDirs;
    environment = editableSet.mkVirtualEnv "${name}-dev-env" devSpec;
    runtime = application;
    start = if lib.elem project.name scripts then project.name else if lib.length scripts == 1 then lib.head scripts else script;

    scans = lib.optionalAttrs (hasImage && enabled.scan) {
      check = cveGate.mkCveGateCheck (gateArgs // { inherit name; });
    } // lib.optionalAttrs hasImage {
      program = "${cveGate.mkCveGateApp gateArgs}";
    };
  } // lib.optionalAttrs hasImage { imagePythonSet = imageSet; };

  suiteOf = { src, config, members, newProject ? { substrate = "github:pleme-io/substrate"; entry = "python"; } }:
  let
    byDir = lib.listToAttrs (map (m: lib.nameValuePair m.dir m) members);
    alone = lib.attrNames byDir == [ "." ];
    labelOf = m: lib.replaceStrings [ "/" ] [ "-" ] m.dir;
    named = m: id: if m.dir == "." then id else if id == "default" then labelOf m else "${labelOf m}-${id}";

    neatWith = { among ? members, needs ? [ ], before ? "" }:
      let
        needed = need: lib.elem need needs;
        manifest = pkgs.writeText "neat.json" (builtins.toJSON ({
          config = removeAttrs config [ "members" ] // {
            members = lib.listToAttrs (map (m: lib.nameValuePair m.dir m.config) among);
          } // lib.optionalAttrs (config ? verbs) {
            verbs = lib.filterAttrs (_: row: !(byDir ? ${row.member or ""}) || lib.any (m: m.dir == row.member) among) config.verbs;
          };
          members = lib.listToAttrs (map (m: lib.nameValuePair m.dir (m.told
            // lib.optionalAttrs (needed "env") { environment = "${m.environment}"; inherit (m) locals; bins = m.tools; }
            // lib.optionalAttrs (needed "run" && m.runs) { run = "${m.runtime}/bin"; inherit (m) start; })) among);
          uv = lib.getExe pkgs.uv;
        } // newProject // lib.optionalAttrs (needed "audit") {
          grype = lib.getExe pkgs.grype;
          database = grypeDb.env;
          inherit (grypeDb.pin) built;
        }));
      in
      pkgs.runCommand "neat" { nativeBuildInputs = [ pkgs.makeBinaryWrapper ]; } ''
        makeBinaryWrapper ${pkgs.python3.interpreter} $out/bin/neat --add-flags "-I ${suite}/neat.py ${before}" \
          --set NEAT_NIX ${manifest} --prefix PATH : ${lib.makeBinPath [ pkgs.uv pkgs.gitMinimal ]}
      '';

    hostTools = m: pkgs.symlinkJoin {
      name = "host-tools";
      paths = m.checkInputs ++ (with pkgs; [ bashNonInteractive coreutils diffutils findutils gawk gnugrep gnused gnutar gzip ]);
    };
    ownRoot = m: verb: lib.optionalString (pkgs.stdenv.isLinux && m.testRoot == "own" && lib.elem verb [ "test" "cover" ])
      (lib.escapeShellArgs [
        "${pkgs.bubblewrap}/bin/bwrap" "--bind" "/nix" "/nix" "--uid" "0" "--gid" "0" "--dir" "/etc" "--file" "3" "/etc/passwd" "--file" "4" "/etc/group" "--file" "5" "/etc/hosts" "--bind" "/proc" "/proc" "--dev-bind" "/dev" "/dev"
        "--symlink" "${hostTools m}/bin" "/bin" "--symlink" "${hostTools m}/bin" "/usr/bin"
        "--perms" "1777" "--tmpfs" "/tmp"
      ] + " --bind \"$NIX_BUILD_TOP\" \"$NIX_BUILD_TOP\" --chdir \"$PWD\" 3</etc/passwd 4</etc/group 5</etc/hosts ");

    gate = m: verb:
      pkgs.runCommand "${m.name}-${verb}"
        {
          nativeBuildInputs = [ (neatWith { among = [ m ]; inherit (verbs.${verb}) needs; }) ] ++ m.checkInputs;
          env.source = m.source;
        } ''
        cp -r $source source && chmod -R u+w source && cd source
        export HOME=$TMPDIR NEAT_ROOT=$PWD
        ${ownRoot m verb}neat check ${lib.escapeShellArg m.dir} --only ${verb}
        touch $out
      '';

    app = program: description: { type = "app"; inherit program; meta = { inherit description; }; };
    verbApps = lib.mapAttrs
      (verb: row: app "${neatWith { inherit (row) needs; before = verb; }}/bin/neat" row.help)
      verbs
      // lib.mapAttrs (verb: row: app "${neatWith { needs = [ "run" ]; before = verb; }}/bin/neat" row.help) (config.verbs or { });

    shellOf = among: pkgs.mkShellNoCC {
      packages = [ (neatWith { inherit among; needs = [ "env" ]; }) pkgs.uv ]
        ++ lib.concatMap (m: lib.optional m.needsNode pkgs.nodejs-slim
          ++ m.checkInputs ++ m.shellPackages) (lib.optionals (lib.length among == 1) among);
      env = {
        UV_NO_SYNC = "1";
        UV_PYTHON_DOWNLOADS = "never";
      } // lib.optionalAttrs (lib.length among == 1) { UV_PYTHON = (lib.head among).told.python; };
      shellHook = ''
        unset PYTHONPATH
        export REPO_ROOT=$(${pkgs.gitMinimal}/bin/git rev-parse --show-toplevel)
        ${lib.concatMapStrings (m: ''
          export PATH="$(neat bin ${lib.escapeShellArg m.dir}):$PATH"
        '') (lib.optionals (lib.length among == 1) among)}neat hooks --quiet
      '';
    };
  in
  {
    packages = lib.concatMapAttrs (_: m: lib.mapAttrs' (id: lib.nameValuePair (named m id)) m.packages) byDir;

    checks = lib.concatMapAttrs
      (_: m: lib.listToAttrs (map (verb: lib.nameValuePair (named m verb) (gate m verb)) m.asked)
        // lib.optionalAttrs (m.scans ? check) { ${named m "scan"} = m.scans.check; })
      byDir // lib.optionalAttrs (lib.all (m: !(lib.elem "wire" (m.config.off or [ ]))) members) {
      wire = pkgs.runCommand "wire" { nativeBuildInputs = [ (neatWith { }) ]; env.source = "${src}"; } ''
        cd $source
        neat check --only wire
        touch $out
      '';
    };

    apps = verbApps // { default = if alone && byDir.".".runs then verbApps.run else verbApps.help; }
      // lib.concatMapAttrs
      (_: m: lib.optionalAttrs (m.scans ? program) {
        ${named m "scan"} = app m.scans.program "Scan the image of ${m.name} against today's CVE database";
      })
      byDir;

    devShells = lib.optionalAttrs (!alone) (lib.mapAttrs' (_: m: lib.nameValuePair (labelOf m) (shellOf [ m ])) byDir)
      // { default = shellOf members; };
  };

  configOf = src: if builtins.pathExists "${src}/neat.toml" then lib.importTOML "${src}/neat.toml" else { };
in
{
  mkPythonProject = { src, kind, ... } @ args:
  let
    config = configOf src;
    member = memberOf ({ dir = "."; row = config.members."." or { }; } // removeAttrs args [ "newProject" ]);
  in
  assert lib.attrNames (config.members or { "." = { }; }) == [ "." ] || throw "neat.toml names members; this repository is a workspace: use mkPythonWorkspace";
  suiteOf ({ inherit src config; members = [ member ]; } // lib.optionalAttrs (args ? newProject) { inherit (args) newProject; })
  // { inherit (member) pythonSet; }
  // lib.optionalAttrs (member ? imagePythonSet) { inherit (member) imagePythonSet; };

  mkPythonWorkspace = { src, perMember ? { }, ... } @ args:
  let
    config = configOf src;
    rows = config.members or { "." = { }; };
    unknown = lib.attrNames (removeAttrs perMember (lib.attrNames rows));
    members = lib.mapAttrs (dir: row: memberOf ({ inherit src dir row; } // perMember.${dir} or { })) rows;
  in
  assert unknown == [ ] || throw "perMember: neat.toml has no member ${lib.concatStringsSep ", " unknown}";
  suiteOf ({ inherit src config; members = lib.attrValues members; } // lib.optionalAttrs (args ? newProject) { inherit (args) newProject; })
  // { inherit members; };
}
