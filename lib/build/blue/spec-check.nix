{ pinFile ? ./spec-pin.json }:

let
  pins = builtins.fromJSON (builtins.readFile pinFile);
  pinned = import ../../util/pinned-flake.nix { };

  readable = src:
    builtins.isPath src
    || (builtins.isAttrs src && !(src ? drvPath))
    || (builtins.isString src
      && builtins.all (c: !(c ? outputs)) (builtins.attrValues (builtins.getContext src)));
  at = src: path: src != null && readable src && builtins.pathExists (src + path);
in
rec {
  roads = src:
    if at src "/roadmap"
    then
      builtins.concatMap (f: if builtins.match ".+\\.b" f == null then [ ] else [ (builtins.substring 0 (builtins.stringLength f - 2) f) ])
        (builtins.attrNames (builtins.readDir (src + "/roadmap")))
    else [ ];

  roadmapFindings = src:
    let index = if at src "/roadmap/README.md" then builtins.readFile (src + "/roadmap/README.md") else "";
    in builtins.concatMap
      (road:
        (if at src "/roadmap/${road}.md" then [ ] else [ "roadmap/${road}.b has no page; write it: shinchoku road render roadmap/${road}.b" ])
        ++ (if builtins.length (builtins.split "\\(${road}\\.md\\)" index) > 1 then [ ] else [ "roadmap/README.md does not link ${road}.md" ]))
      (roads src);

  applies = src: at src "/spec/check.b" && at src "/spec/shiyou/shiyou.b";

  tools = system: {
    blue = (pinned.atRev { repo = "blue"; rev = pins.blue.rev; }).packages.${system}.default;
    words = "${pinned.atRev { repo = "bidama-tsukiawase"; rev = pins.words.rev; }}/bidamas";
    road = "${pinned.atRev { repo = "bidama-shinchoku"; rev = pins.road.rev; }}/bidamas";
  };

  mkRoadmapCheck = { pkgs, src, blue, road, ... }:
    pkgs.runCommand "roadmap-holds"
      {
        BLUE_PATH = road;
        findings = pkgs.lib.concatLines (roadmapFindings src);
      } ''
      ${blue}/bin/blue run ${road}/shinchoku/shinchoku.b -- road check ${src}/roadmap/*.b | tee $out
      if [ -n "$findings" ]; then printf '%s' "$findings"; exit 1; fi
    '';

  mkSpecCheck = { pkgs, src, blue, words, ... }:
    pkgs.runCommand "spec-agrees"
      {
        BLUE_PATH = "${words}:${src}/spec";
        GEN_ROOT = "${src}";
        SPEC_ROOT = "${src}";
      } ''
      cd ${src}
      find spec -name '*.b' -print0 | xargs -0 -n1 ${blue}/bin/blue test
      ${blue}/bin/blue run spec/check.b | tee $out
    '';

  checksFor = { pkgs, system, src }:
    let given = { inherit pkgs src; } // tools system; in
    (if applies src then { spec = mkSpecCheck given; } else { })
    // (if roads src == [ ] then { } else { roadmap = mkRoadmapCheck given; });

  withSpec = { pkgs, system, src }: outputs:
    outputs // { checks = checksFor { inherit pkgs system src; } // (outputs.checks or { }); };
}
