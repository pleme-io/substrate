# The Go module engine: a module's `module.lock.json` (module-lock.nix,
# schema 1) lowered to flake outputs. A module repo's whole flake body is
#
#     outputs = { substrate, ... }: substrate.lib.goModule.project { src = ./.; };
#
# `projectFor { system; src; ... }` returns one system's
# { packages, checks, postMerge, release, devShells, lock, report };
# `project` maps it over `systems`. Every gate runs inside a nix build
# against the pinned fleet toolchain; docs/go/go-module-project.md has the
# lowering table and the lock contract.
{
  nixpkgs,
  goToolchainFor ? null,
  tataraScriptFor ? (_: null),
  packageOverlays ? [ ],
  systems ? (import ../../systems.nix).darwin ++ [ "x86_64-linux" "aarch64-linux" ],
}:
let
  lib = nixpkgs.lib;
  moduleLock = import ./module-lock.nix { inherit lib; };
  goOverlay = import ./overlay.nix;
  goTool = import ./tool.nix;
  goLibraryCheck = import ./library-check.nix;
  goDevenv = import ./devenv.nix;
  goImports = import ./imports.nix { inherit lib; };
  integrationSuite = import ./integration-suite.nix { inherit nixpkgs packageOverlays; };
  where = "substrate.lib.goModule.project";

  disjoint = what: a: b:
    let both = builtins.attrNames (builtins.intersectAttrs a b); in
    if both == [ ] then a // b
    else throw "${where}: ${what} ${lib.concatStringsSep ", " both} is declared twice (a lock row and an engine output share the name)";

  withoutVendor = src:
    if !(builtins.pathExists (src + "/vendor")) then src
    else builtins.path {
      path = src;
      name = "source";
      filter = path: type: !(type == "directory" && baseNameOf path == "vendor" && dirOf path == toString src);
    };

  projectFor = args: projectForSource (args // { src = withoutVendor args.src; });

  projectForSource =
    {
      system,
      src,
      lockFile ? "module.lock.json",
      spec ? "module.yaml",
      vulnDb ? null,
      goToolchain ? null,
      tataraScript ? tataraScriptFor system,
      extraDevPackages ? [ ],
      privateModules ? { },
      binaryArgs ? { },
      imageArgs ? { },
      gateLowerings ? { },
      integration ? null,
    }:
    let
      lowerings = if lib.isFunction gateLowerings then gateLowerings system else gateLowerings;
      lowered = builtins.attrNames lowerings;
      lock = moduleLock.read { inherit src lockFile lowered; };
      on = moduleLock.onWith lowered lock;
      tools = import nixpkgs { inherit system; };
      go =
        if goToolchain != null then goToolchain
        else if goToolchainFor != null then goToolchainFor system
        else goOverlay.getGoToolchain { pkgs = tools; };
      pkgs = goOverlay.mkGoPkgs { inherit nixpkgs system; goToolchain = go; };
      isLinux = lib.hasSuffix "linux" system;
      vendorHash = lock.vendor_hash;
      pkgPath = p: lib.removePrefix "./" p;

      privateApply = import ./private-modules-apply.nix pkgs { inherit src privateModules; };
      privateAttrs = removeAttrs (privateApply { inherit vendorHash; }) [ "vendorHash" "passthru" ];

      vendor =
        if vendorHash == null then null
        else (pkgs.buildGoModule (privateApply {
          pname = "${lock.name}-imports-${goImports.identity (goImports.read { inherit src; inherit (lock) module; })}";
          inherit (lock) version;
          inherit src vendorHash;
        })).goModules;

      golangci-lint = tools.golangci-lint.override {
        buildGo126Module = tools.buildGo126Module.override { inherit go; };
      };

      effectiveVulnDb = if vulnDb != null then vulnDb else import ./vulndb.nix { pkgs = tools; };

      goEnv = cgo: ''
        export HOME=$TMPDIR GOPATH=$TMPDIR/go GOCACHE=$TMPDIR/go-cache GOTOOLCHAIN=local GOPROXY=off GOFLAGS=${if vendor == null then "-mod=mod" else "-mod=vendor"} CGO_ENABLED=${if cgo then "1" else "0"}
      '';

      workTree = from: ''
        cp -r ${from} ./source
        chmod -R u+w ./source
        cd ./source
      '' + lib.optionalString (vendor != null) ''
        cp -r ${vendor} ./vendor
        chmod -R u+w ./vendor
      '';

      step = name: { from ? src, inputs ? [ ], cgo ? false, script }:
        pkgs.runCommandCC "${lock.name}-${name}" { nativeBuildInputs = [ go ] ++ inputs; } (
          goEnv cgo + workTree from + script + ''
            mkdir -p $out
            echo "${lock.name}: ${name} PASS" > $out/result
          ''
        );

      runProgram = program:
        if lib.hasPrefix "./" program then "go run ${program}"
        else lib.getExe (lib.attrByPath (lib.splitString "." program)
          (throw "${where}: program `${program}` is neither a ./ package path nor an attribute of nixpkgs")
          tools);

      binPackage = pname: paths: goTool.mkGoTool pkgs ({
        description = "${lock.module} ${pname}";
      } // binaryArgs // {
        inherit pname src vendorHash privateModules;
        inherit (lock) version;
        subPackages = map pkgPath paths;
      });

      defaultPackage =
        if lib.elem lock.kind moduleLock.libraryKinds then
          goLibraryCheck.mkGoLibraryCheck pkgs {
            pname = lock.name;
            inherit (lock) version;
            inherit src vendorHash privateModules;
            doCheck = on.test;
            description = "${lock.module} build check";
          }
        else binPackage lock.name (map (b: b.path) lock.binaries);

      binaryPackages = lib.listToAttrs (map (b: lib.nameValuePair b.name (binPackage b.name [ b.path ])) lock.binaries);

      genSrc = r:
        if builtins.isPath src then
          lib.fileset.toSource {
            root = src;
            fileset = lib.fileset.unions (
              [ (src + "/go.mod") (lib.fileset.fileFilter (f: f.hasExt "go") src) ]
              ++ lib.optional (builtins.pathExists (src + "/go.sum")) (src + "/go.sum")
              ++ map (p:
                if builtins.pathExists (src + "/${p}") then src + "/${p}"
                else throw "${where}: generate row `${r.name}` reads `${p}`, which the module does not have")
                r.inputs);
          }
        else src;

      generated = lib.listToAttrs (map
        (r: lib.nameValuePair "generated-${r.name}" (pkgs.runCommandCC "${lock.name}-generated-${r.name}"
          { nativeBuildInputs = [ go ]; } (
            goEnv false + workTree (genSrc r) + ''
              mkdir -p "$(dirname ${lib.escapeShellArg r.out})"
              rm -f ${lib.escapeShellArg r.out}
              export GEN_OUT="$PWD/${r.out}"
              ${runProgram r.program}
              if [ ! -e ${lib.escapeShellArg r.out} ]; then
                echo "${lock.name}: generate row ${r.name}: ${r.program} wrote nothing to ${r.out}"
                exit 1
              fi
              cp ${lib.escapeShellArg r.out} $out
            '')))
        lock.generate);

      generatedFresh = lib.listToAttrs (map
        (r: lib.nameValuePair "generated-${r.name}-fresh" (tools.runCommand "${lock.name}-generated-${r.name}-fresh"
          { nativeBuildInputs = [ tools.diffutils ]; } ''
            committed=${src}/${r.out}
            if [ ! -e "$committed" ]; then
              echo "${lock.name}: ${r.out} is not committed; run the generate row ${r.name} and commit its output"
              exit 1
            fi
            if ! diff -u "$committed" ${generated."generated-${r.name}"}; then
              echo "${lock.name}: ${r.out} is stale against generate row ${r.name}; regenerate it and commit"
              exit 1
            fi
            echo "${lock.name}: ${r.out} fresh" > $out
          ''))
        lock.generate);

      rowCheck = r: step r.name {
        script = ''
          ${runProgram r.program}
        '';
      };
      rowsAt = stages: lib.listToAttrs (map (r: lib.nameValuePair r.name (rowCheck r)) (lib.filter (r: lib.elem r.stage stages) lock.checks));

      suite = integrationSuite.read { inherit system src; } integration;
      integrationCheck = step "integration" {
        cgo = on.race;
        inputs = suite.inputs;
        script = lib.concatStrings (lib.mapAttrsToList (k: v: "export ${k}=${lib.escapeShellArg v}\n") suite.env) + ''
          tests=$(go list -tags ${suite.tagList} -f '{{range .TestGoFiles}}{{.}} {{end}}{{range .XTestGoFiles}}{{.}} {{end}}' ${suite.pattern})
          if [ -z "$(echo "$tests" | tr -d '[:space:]')" ]; then
            echo "${lock.name}: integration has no test file under ${suite.dir} with tags ${suite.tagList}; a suite over no tests decides nothing"
            exit 1
          fi
          set -o pipefail
          mkdir -p $out
          go test -tags ${suite.tagList} -count=1 -v ${lib.optionalString on.race "-race"} ${suite.pattern} 2>&1 | tee $out/go-test.log
        '';
      };

      lockFresh = step "lock-fresh" {
        inputs = [ tools.b3sum tools.jq ];
        script = ''
          fail=0
          b3() { b3sum --no-names "$1"; }
          if [ -e go.sum ]; then gosum=$(b3 go.sum); else gosum=$(printf "" | b3sum --no-names); fi
          if [ "$gosum" != "${lock.gosum_b3}" ]; then echo "gosum_b3 is ${lock.gosum_b3}; go.sum hashes to $gosum"; fail=1; fi
          if [ ! -e ${lib.escapeShellArg spec} ]; then echo "the spec ${spec} is not in the module"; fail=1
          elif [ "$(b3 ${lib.escapeShellArg spec})" != "${lock.spec_b3}" ]; then echo "spec_b3 is ${lock.spec_b3}; ${spec} hashes to $(b3 ${lib.escapeShellArg spec})"; fail=1; fi
          go mod edit -json > $TMPDIR/gomod.json
          if [ "$(jq -r .Module.Path $TMPDIR/gomod.json)" != ${lib.escapeShellArg lock.module} ]; then echo "go.mod declares module $(jq -r .Module.Path $TMPDIR/gomod.json); the lock says ${lock.module}"; fail=1; fi
          if [ "$(jq -r .Go $TMPDIR/gomod.json)" != ${lib.escapeShellArg lock.go} ]; then echo "go.mod declares go $(jq -r .Go $TMPDIR/gomod.json); the lock says ${lock.go}"; fail=1; fi
          jq -c ${lib.escapeShellArg moduleLock.requiresFilter} $TMPDIR/gomod.json > $TMPDIR/requires.json
          echo ${lib.escapeShellArg (builtins.toJSON lock.needs)} | jq -c 'sort' > $TMPDIR/needs.json
          if ! cmp -s $TMPDIR/requires.json $TMPDIR/needs.json; then echo "needs differs from go.mod's direct requires: $(cat $TMPDIR/needs.json) vs $(cat $TMPDIR/requires.json)"; fail=1; fi
          if [ "$fail" != 0 ]; then echo "${lock.name}: module.lock.json is stale; re-evaluate the spec"; exit 1; fi
        '';
      };

      form = step "form" {
        inputs = [ tools.gofumpt tools.gotools ];
        script = ''
          rm -rf vendor
          bad=$(gofumpt -l . ; goimports -l .)
          if [ -n "$bad" ]; then echo "not gofumpt/goimports clean:"; echo "$bad" | sort -u; exit 1; fi
        '';
      };

      vet = step "vet" { script = "go vet ./...\n"; };

      coverage = lock.gates.coverage_ratchet;
      ownCoverage = on.coverage_ratchet && !(lib.elem "coverage_ratchet" lowered);
      loweredChecks = lib.listToAttrs (map (k: lib.nameValuePair "gate-${k}" (step "gate-${k}" {
        cgo = on.race;
        script = "${lowerings.${k}}\n";
      })) (lib.filter (k: on.${k}) lowered));

      test = step "test" {
        cgo = on.race;
        script = ''
          if [ -z "$(find . -name '*_test.go' -not -path './vendor/*' | head -n 1)" ]; then
            echo "${lock.name}: gates.test is on and the module has no _test.go file; a test gate over no tests decides nothing"
            exit 1
          fi
          go test ./... -shuffle=on -count=1 ${lib.optionalString on.race "-race"} ${lib.optionalString ownCoverage "-covermode=atomic -coverprofile=$TMPDIR/cover.out"}
        '' + lib.optionalString ownCoverage ''
          total=$(go tool cover -func=$TMPDIR/cover.out | sed -n 's/^total:.*[[:space:]]\([0-9.]*\)%$/\1/p')
          floor=$(tr -d '[:space:]%' < ${lib.escapeShellArg coverage})
          echo "coverage $total% against the ratchet ${coverage} ($floor%)"
          if ! awk -v t="$total" -v f="$floor" 'BEGIN { exit !(t != "" && t + 0 >= f + 0) }'; then
            echo "${lock.name}: coverage $total% is below the ratchet $floor% in ${coverage}"
            exit 1
          fi
        '';
      };

      lint = step "lint" {
        inputs = [ golangci-lint ];
        script = ''
          export GOLANGCI_LINT_CACHE=$TMPDIR/lint-cache
          golangci-lint run --config ${lib.escapeShellArg lock.gates.lint} ./...
        '';
      };

      vuln = (import ./hardened-image.nix { goToolchain = go; }).mkGoVulnCheck tools {
        name = lock.name;
        inherit src vendor;
        vulnDb = effectiveVulnDb;
        strict = true;
        cgo = toString (defaultPackage.CGO_ENABLED or 0) == "1";
      };

      image =
        if lock.image == null || !isLinux then { }
        else
          let
            bin = lib.findFirst (b: b.name == lock.image.binary) null lock.binaries;
            img = (import ./hardened-image.nix { goToolchain = go; }).mkHardenedGoImage pkgs ({
              tag = lock.version;
              doCheck = false;
              vulnGate = false;
            } // imageArgs // {
              inherit (lock.image) name;
              extraAttrs = (imageArgs.extraAttrs or { }) // privateAttrs;
              binName = bin.name;
              inherit src vendorHash tataraScript;
              inherit (lock) version;
              subPackages = [ (pkgPath bin.path) ];
            });
          in
          { inherit img; };

      imagePackages = lib.optionalAttrs (image ? img) { "image-${lock.image.name}" = image.img; };
      imageChecks = lib.optionalAttrs (image ? img && tataraScript != null) { "image-${lock.image.name}" = image.img.checks.conformance; };

      gateChecks =
        lib.optionalAttrs on.lock-fresh { lock-fresh = lockFresh; }
        // lib.optionalAttrs on.form { inherit form; }
        // lib.optionalAttrs on.vet { inherit vet; }
        // lib.optionalAttrs on.test { inherit test; }
        // lib.optionalAttrs on.lint { inherit lint; }
        // lib.optionalAttrs on.vuln { inherit vuln; }
        // loweredChecks
        // lib.optionalAttrs (suite != null) { integration = integrationCheck; };
      specChecks = (import ../blue/spec-check.nix { }).checksFor { inherit system src; pkgs = tools; };

      premerge = disjoint "check" (gateChecks // generatedFresh // imageChecks // specChecks) (rowsAt [ "push" "ci" ]);

      report = moduleLock.reportWith lowered lock;
      reportFile = tools.writeText "${lock.name}-project-report.json" (builtins.toJSON report);

      packages = disjoint "package"
        ({ default = defaultPackage; project-report = reportFile; } // generated // imagePackages)
        binaryPackages;

      checks = premerge // {
        project = tools.linkFarm "${lock.name}-project" (lib.mapAttrsToList (name: path: { inherit name path; }) premerge);
      };
    in
    {
      inherit lock report packages checks;
      apps.go-private-lock = import ./private-modules-lock-app.nix tools { inherit privateModules; };
      apps.go-vendor-hash = (import ./vendor-hash.nix { inherit pkgs go; }).app;
      postMerge = rowsAt [ "post_merge" ];
      release = rowsAt [ "release" ];
      devShells.default = goDevenv.mkGoDevShell pkgs {
        extraPackages = [ golangci-lint tools.govulncheck tools.b3sum tools.jq ] ++ extraDevPackages;
      };
    };

  project = args:
    let
      per = lib.genAttrs (args.systems or systems) (system: projectFor ((removeAttrs args [ "systems" ]) // { inherit system; }));
      pick = attr: lib.mapAttrs (_: p: p.${attr}) per;
    in
    {
      packages = pick "packages";
      checks = pick "checks";
      devShells = pick "devShells";
      apps = pick "apps";
      postMerge = pick "postMerge";
      release = pick "release";
    };
in
{
  inherit projectFor project moduleLock withoutVendor;
}
