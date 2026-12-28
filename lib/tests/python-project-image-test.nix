{ pkgs, substrateLib }:
let
  service = substrateLib.mkPythonProject {
    src = ./fixtures/python-service;
    kind = "service";
    image = {
      port = 9090;
      env = [ "GREETER_PORT=9090" ];
      labels."com.pleme.image.minimal" = "true";
    };
  };
  inherit (service.packages) image;
  conformance = (import ../build/go/minimal-image-check.nix { }).mkMinimalImageCheck pkgs {
    name = "greeter";
    inherit image;
    expectStatic = false;
    maxStorePaths = 60;
    forbidden = [ "busybox" "bin/sh" "sh" "bash" "dash" "coreutils" "apk" "apt" "dnf" "yum" "pip" "uv" "pytest" ];
  };
in
{
  check = pkgs.runCommand "python-project-image-test"
    {
      nativeBuildInputs = [ pkgs.jq ];
      maxMiB = 64;
    }
    ''
      cat ${conformance}/result ${conformance}/scanned
      tar xzf ${image} && config=$(jq -r '.[0].Config' manifest.json)
      jq -e '.config | .User == "65532:65532" and (.ExposedPorts | has("9090/tcp")) and (.Entrypoint[0] | endswith("/bin/greeter"))' $config
      test $(( $(stat -Lc %s ${image}) / 1048576 )) -lt $maxMiB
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
