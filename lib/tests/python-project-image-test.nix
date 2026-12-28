{ pkgs, substrateLib }:
let
  inherit (pkgs) lib;
  serviceWith = image: substrateLib.mkPythonProject {
    src = ./fixtures/python-service;
    kind = "service";
    image = {
      port = 9090;
      env = [ "GREETER_PORT=9090" ];
      labels."com.pleme.image.minimal" = "true";
    } // image;
  };
  service = serviceWith { };
  inherit (service.packages) image;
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

  bare = substrateLib.mkCveGateApp {
    imagePath = substrateLib.hardenedBases.distroless-glibc;
    scanner = "grype";
    failOn = [ "negligible" ];
    failOnAny = true;
  };
  scanned = check: pkgs.testers.testBuildFailure check;

  patched = map (p: p.cve) (import ../security/cve-mitigations { inherit lib; }).cpython-3-13-runtime.meta.patches;
in
{
  check = pkgs.runCommand "python-project-image-test"
    {
      nativeBuildInputs = [ pkgs.jq ];
      maxMiB = 48;
      now = scanned service.checks.scan;
      before = scanned (serviceWith { interpreter = "project"; }).checks.scan;
      patched = lib.concatLines (lib.naturalSort patched);
      passAsFile = [ "patched" ];
      env = substrateLib.grypeDb.env;
    }
    ''
      cat ${conformance}/result ${conformance}/scanned
      tar xzf ${image} && config=$(jq -r '.[0].Config' manifest.json)
      jq -e '.config | .User == "65532:65532" and (.ExposedPorts | has("9090/tcp")) and (.Entrypoint[0] | endswith("/bin/greeter"))' $config
      test $(( $(stat -Lc %s ${image}) / 1048576 )) -lt $maxMiB

      ${service.imagePythonSet.python.interpreter} ${./fixtures/python-fixed-cves.py} ${toString patched}
      ${service.pythonSet.python.interpreter} ${./fixtures/python-fixed-cves.py} ${toString patched} > open || true
      test $(grep -c '^open: ' open) -eq ${toString (lib.length patched)} || { echo "a probe does not tell the fixed interpreter from the old one"; cat open; exit 1; }

      export HOME=$TMPDIR
      ${bare}
      found() { grep -oE '^  CVE-[0-9]+-[0-9]+  .*' $1/testBuildFailure.log | awk '{print $1}' | sort -u; }
      echo "findings before: $(found $before | wc -l), now: $(found $now | wc -l)"
      grep -q 'openssl@3.6.2' $before/testBuildFailure.log
      comm -13 <(sort -u $patchedPath) <(found $now) > unpatched
      if [ -s unpatched ]; then echo "findings with no fix in the image:"; cat unpatched; exit 1; fi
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
