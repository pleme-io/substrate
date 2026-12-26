{ pinFile ? ./spec-pin.json }:

let
  pins = builtins.fromJSON (builtins.readFile pinFile);
  pinned = import ../../util/pinned-flake.nix { };

  readable = src:
    builtins.isPath src
    || (builtins.isAttrs src && !(src ? drvPath))
    || (builtins.isString src
      && builtins.all (c: !(c ? outputs)) (builtins.attrValues (builtins.getContext src)));
in
rec {
  applies = src:
    src != null
    && readable src
    && builtins.pathExists (src + "/spec/check.b")
    && builtins.pathExists (src + "/spec/shiyou/shiyou.b");

  tools = system: {
    blue = (pinned.atRev { repo = "blue"; rev = pins.blue.rev; }).packages.${system}.default;
    words = "${pinned.atRev { repo = "bidama-tsukiawase"; rev = pins.words.rev; }}/bidamas";
  };

  mkSpecCheck = { pkgs, src, blue, words }:
    pkgs.runCommand "spec-agrees"
      {
        BLUE_PATH = "${words}:${src}/spec";
        GEN_ROOT = "${src}";
        SPEC_ROOT = "${src}";
      } ''
      cd ${src}
      find spec/shiyou spec/check.b -name '*.b' -print0 | xargs -0 -n1 ${blue}/bin/blue test
      ${blue}/bin/blue run spec/check.b | tee $out
    '';

  checksFor = { pkgs, system, src }:
    if applies src
    then { spec = mkSpecCheck ({ inherit pkgs src; } // tools system); }
    else { };

  withSpec = { pkgs, system, src }: outputs:
    if applies src
    then outputs // { checks = checksFor { inherit pkgs system src; } // (outputs.checks or { }); }
    else outputs;
}
