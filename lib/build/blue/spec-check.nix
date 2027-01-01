{
  pinFile ? ./spec-pin.json,
}:

let
  pins = builtins.fromJSON (builtins.readFile pinFile);
  pinned = import ../../util/pinned-flake.nix { };

  readable =
    src:
    builtins.isPath src
    || (builtins.isAttrs src && !(src ? drvPath))
    || (
      builtins.isString src
      && builtins.all (c: !(c ? outputs)) (builtins.attrValues (builtins.getContext src))
    );
  at = src: path: src != null && readable src && builtins.pathExists (src + path);
in
rec {
  recordsIn =
    folder: src:
    if at src "/${folder}" then
      builtins.concatMap (
        f:
        if builtins.match ".+\\.b" f == null then
          [ ]
        else
          [ (builtins.substring 0 (builtins.stringLength f - 2) f) ]
      ) (builtins.attrNames (builtins.readDir (src + "/${folder}")))
    else
      [ ];

  findingsIn =
    { folder, level }:
    src:
    let
      index =
        if at src "/${folder}/README.md" then builtins.readFile (src + "/${folder}/README.md") else "";
    in
    builtins.concatMap (
      name:
      (
        if at src "/${folder}/${name}.md" then
          [ ]
        else
          [ "${folder}/${name}.b has no page; write it: shinchoku ${level} render ${folder}/${name}.b" ]
      )
      ++ (
        if builtins.length (builtins.split "\\(${name}\\.md\\)" index) > 1 then
          [ ]
        else
          [ "${folder}/README.md does not link ${name}.md" ]
      )
    ) (recordsIn folder src);

  roads = recordsIn "roadmap";
  philosophies = recordsIn "philosophy";
  caseSets = recordsIn "cases";

  roadmapFindings = findingsIn {
    folder = "roadmap";
    level = "road";
  };
  philosophyFindings = findingsIn {
    folder = "philosophy";
    level = "why";
  };
  casesFindings = findingsIn {
    folder = "cases";
    level = "cases";
  };

  applies = src: at src "/spec/check.b" && at src "/spec/shiyou/shiyou.b";

  tools = system: {
    blue =
      (pinned.atRev {
        repo = "blue";
        rev = pins.blue.rev;
      }).packages.${system}.default;
    words = "${
      pinned.atRev {
        repo = "bidama-tsukiawase";
        rev = pins.words.rev;
      }
    }/bidamas";
    road = "${
      pinned.atRev {
        repo = "bidama-shinchoku";
        rev = pins.road.rev;
      }
    }/bidamas";
  };

  mkRecordsCheck =
    {
      folder,
      level,
      findings,
    }:
    {
      pkgs,
      src,
      blue,
      road,
      ...
    }:
    pkgs.runCommand "${folder}-holds"
      {
        BLUE_PATH = road;
        findings = pkgs.lib.concatLines (findings src);
      }
      ''
        ${blue}/bin/blue run ${road}/shinchoku/shinchoku.b -- ${level} check ${src}/${folder}/*.b | tee $out
        if [ -n "$findings" ]; then printf '%s' "$findings"; exit 1; fi
      '';

  mkRoadmapCheck = mkRecordsCheck {
    folder = "roadmap";
    level = "road";
    findings = roadmapFindings;
  };
  mkPhilosophyCheck = mkRecordsCheck {
    folder = "philosophy";
    level = "why";
    findings = philosophyFindings;
  };
  mkCasesCheck = mkRecordsCheck {
    folder = "cases";
    level = "cases";
    findings = casesFindings;
  };

  paged = src: at src "/docs/pages.baseline" || at src "/pages.baseline";

  dayOf =
    src:
    let
      stamp = if builtins.isAttrs src then src.lastModifiedDate or "" else "";
      part = from: size: builtins.substring from size stamp;
    in
    if stamp == "" then "none" else "${part 0 4}-${part 4 2}-${part 6 2}";

  mkPagesCheck =
    {
      pkgs,
      src,
      blue,
      road,
      today ? dayOf src,
      ...
    }:
    pkgs.runCommand "pages-hold" { BLUE_PATH = road; } ''
      ${blue}/bin/blue run ${road}/shinchoku/shinchoku.b -- pages check --dir ${src} --today ${today} | tee $out
    '';

  mkSpecCheck =
    {
      pkgs,
      src,
      blue,
      words,
      ...
    }:
    pkgs.runCommand "spec-agrees"
      {
        BLUE_PATH = "${words}:${src}/spec";
        GEN_ROOT = "${src}";
        SPEC_ROOT = "${src}";
      }
      ''
        cd ${src}
        find spec -name '*.b' -print0 | xargs -0 -n1 ${blue}/bin/blue test
        ${blue}/bin/blue run spec/check.b | tee $out
      '';

  checksFor =
    {
      pkgs,
      system,
      src,
    }:
    let
      given = {
        inherit pkgs src;
      }
      // tools system;
    in
    (if applies src then { spec = mkSpecCheck given; } else { })
    // (if roads src == [ ] then { } else { roadmap = mkRoadmapCheck given; })
    // (if philosophies src == [ ] then { } else { philosophy = mkPhilosophyCheck given; })
    // (if caseSets src == [ ] then { } else { cases = mkCasesCheck given; })
    // (if paged src then { pages = mkPagesCheck given; } else { });

  withSpec =
    {
      pkgs,
      system,
      src,
    }:
    outputs: outputs // { checks = checksFor { inherit pkgs system src; } // (outputs.checks or { }); };
}
