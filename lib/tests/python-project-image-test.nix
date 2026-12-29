{ pkgs, substrateLib, pythonInputs, tataraScript }:
let
  inherit (pkgs) lib;
  security = ../security;
  inherit (substrateLib) cveCanary;

  serviceWith = builder: image: builder {
    src = ./fixtures/python-service;
    kind = "service";
    image = {
      port = 9090;
      env = [ "GREETER_PORT=9090" ];
      labels."com.pleme.image.minimal" = "true";
    } // image;
  };
  builderWith = given: (import ../build/python/project.nix ({
    inherit pkgs tataraScript;
    inherit (pythonInputs) uv2nix pyproject-nix pyproject-build-systems;
    hardened = { bases = substrateLib.hardenedBases; inherit (substrateLib) mkPackageImage; };
  } // given)).mkPythonProject;

  service = serviceWith substrateLib.mkPythonProject { };
  inherit (service.packages) image;
  interpreter = service.imagePythonSet.python;
  conformance = (import ../build/go/minimal-image-check.nix { }).mkMinimalImageCheck pkgs {
    name = "greeter";
    inherit image;
    expectStatic = false;
    maxStorePaths = 40;
    forbidden = [
      "busybox" "bin/sh" "sh" "bash" "dash" "coreutils" "apk" "apt" "dnf" "yum" "pip" "uv" "pytest"
      "sqlite" "readline" "ncurses" "gdbm"
    ];
  };

  inherit (import (security + "/patch-records.nix") { inherit lib; }) cpython-3-13;
  target = "CVE-2026-16052";
  runtimePkgs = import (security + "/mk-hardened-pkgs.nix") { inherit lib; } {
    inherit pkgs;
    mitigations = (import (security + "/cve-profiles.nix")).python313;
  };
  onePatchLess = runtimePkgs.extend (_: prev: {
    python313_runtime = prev.python313_runtime.overrideAttrs (old: {
      patches = lib.filter (p: (p.name or "") != "${target}.patch") old.patches;
    });
  });
  brokenProbe = import (security + "/patch-proof.nix") {
    inherit pkgs;
    records = map (r: if r.cve == target then r // { probe = pkgs.writeText "broken.py" "raise SystemExit(1)"; } else r) cpython-3-13;
  };
  gateWith = patchProof: import (security + "/cve-gate.nix") { inherit pkgs patchProof; };
  gate = gateWith (import (security + "/patch-proof.nix") { inherit pkgs; });
  planted = pkgs.dockerTools.buildLayeredImage {
    name = "planted";
    tag = "0";
    fromImage = image;
    contents = [ (pkgs.runCommand "planted" { } "install -D ${cveCanary.jar} $out/app/log4j-core-2.14.1.jar") ];
  };

  red = lib.mapAttrs (_: pkgs.testers.testBuildFailure) {
    oldInterpreter = (serviceWith substrateLib.mkPythonProject { interpreter = "project"; }).checks.scan;
    oneProbeBroken = (serviceWith (builderWith { cveGate = gateWith brokenProbe; }) { }).checks.scan;
    onePatchLessAndSqlite = (serviceWith (builderWith { runtimePkgs = onePatchLess; }) { modules = [ "sqlite" ]; }).checks.scan;
    unknownPlanted = gate.mkCveGateCheck {
      name = "planted";
      imagePath = planted;
      scanner = "grype";
      failOn = [ "negligible" ];
      failOnAny = true;
      patchedInterpreter = interpreter;
      inherit tataraScript;
    };
  };
in
{
  inherit interpreter;

  check = pkgs.runCommand "python-project-image-test"
    {
      nativeBuildInputs = [ pkgs.jq ];
      maxMiB = 48;
      green = service.checks.scan;
      patched = lib.length cpython-3-13;
    }
    ''
      cat ${conformance}/result ${conformance}/scanned
      tar xzf ${image} && config=$(jq -r '.[0].Config' manifest.json)
      jq -e '.config | .User == "65532:65532" and (.ExposedPorts | has("9090/tcp")) and (.Entrypoint[0] | endswith("/bin/greeter"))' $config
      test $(( $(stat -Lc %s ${image}) / 1048576 )) -lt $maxMiB

      fail() { echo "python-project-image: $1"; exit 1; }
      open() { grep -oE '  (CVE|GHSA)-[0-9a-z-]+  [^ ]+@[^ ]+' $1/testBuildFailure.log | sort -u; }
      accepted=$(grep -c 'patch-proof: fixed: ' $green || true)
      echo "green: $(grep 'patch-proof: [0-9]' $green)"
      grep 'patch-proof: fixed: ' $green
      [ $accepted -gt 0 ] && [ $accepted -le $patched ] || fail "the green scan accepted $accepted findings with $patched patches"
      grep -q 'unclaimed=0 claimed-and-ignored=0' $green || fail "the green scan ignored something"

      echo "the old interpreter: $(open ${red.oldInterpreter} | wc -l) open"
      grep -q 'patch-proof: 0 of' ${red.oldInterpreter}/testBuildFailure.log || fail "a finding of the old interpreter was accepted"
      echo "one probe broken:"; open ${red.oneProbeBroken} | tee broken
      [ "$(cat broken)" = "  ${target}  python@${interpreter.version}" ] || fail "a broken probe did not leave exactly its own finding open"
      echo "one patch less, and sqlite on:"; open ${red.onePatchLessAndSqlite} | tee less
      [ "$(grep python@ less)" = "  ${target}  python@${interpreter.version}" ] || fail "a missing patch did not leave exactly its own finding open"
      [ $(grep -c sqlite@ less) -gt 0 ] || fail "the findings of sqlite did not stay open"
      [ $(grep -vcE 'python@|sqlite@' less) -eq 0 ] || fail "something else is open"
      echo "an unknown finding planted:"; open ${red.unknownPlanted} | tee unknown
      [ $(grep -c log4j-core@2.14.1 unknown) -gt 0 ] && [ $(grep -vc log4j-core@ unknown) -eq 0 ] || fail "the planted package is not what stays open"
      touch $out
    '';

  vm = pkgs.testers.runNixOSTest {
    name = "python-project-image-vm";
    nodes.machine = {
      virtualisation.podman.enable = true;
      virtualisation.diskSize = 4096;
    };
    testScript = ''
      machine.wait_for_unit("multi-user.target")
      machine.succeed("podman load -i ${image}")
      machine.succeed("podman run -d --name greeter --read-only --read-only-tmpfs=false --cap-drop=all --security-opt=no-new-privileges -p 9090:9090 localhost/greeter:0.2.0")
      machine.wait_until_succeeds("curl -sf http://127.0.0.1:9090/greetings/ana | grep -q 'hello ana'", timeout=60)
      assert "65532" in machine.succeed("podman top greeter huser user pid")
      machine.fail("podman exec greeter sh -c true")
      machine.fail("podman exec greeter /bin/sh -c true")
      print(machine.succeed("podman images"))
    '';
  };
}
