{ pkgs, nixpkgs, system, rustTool }:

let
  inherit (pkgs) lib;
  specCheck = import ../build/blue/spec-check.nix { };
  fixture = ../build/blue/tests/spec-fixture;
  roadFixture = ../build/blue/tests/roadmap-fixture;
  outputs = args: (import ../util/flake-wrapper.nix { inherit nixpkgs; }).mkFlakeOutputs ({
    systems = [ system ];
    mkPerSystem = _: { packages = { }; devShells = { }; apps = { }; checks.build = "built"; };
  } // args);
  names = args: builtins.attrNames (outputs args).checks.${system};

  rustSpec = args: (rustTool ({ src = fixture; } // args)).checks.${system}.spec.drvPath;

  facts = {
    "a build that leaves prose out still checks the spec against all of it" =
      rustSpec { prose = "excluded"; } == rustSpec { };
    "a repository with a spec gains the check beside its own" = names { src = fixture; } == [ "build" "spec" ];
    "a repository without one gains nothing" = names { src = ./.; } == [ "build" ];
    "a builder that knows no source gains nothing" = names { } == [ "build" ];
    "outputs made without the wrapper gain it the same way" =
      builtins.attrNames (specCheck.withSpec { inherit pkgs system; src = fixture; } { checks.lint = 1; }).checks == [ "lint" "spec" ];
    "and gain no check without a spec" =
      specCheck.withSpec { inherit pkgs system; src = ./.; } { apps = 1; } == { apps = 1; checks = { }; };
    "a flake that passes itself as the source does not loop" =
      let self = specCheck.withSpec { inherit pkgs system; src = self; } { apps = 1; } // { outPath = fixture; };
      in builtins.attrNames self.checks == [ "spec" ];
    "a source that has to be built first is never read" = !(specCheck.applies (pkgs.runCommand "unbuilt" { } "exit 1"));
    "a repository with a road gains the check that its roadmap holds" = names { src = roadFixture; } == [ "build" "roadmap" ];
    "a folder of plans without a road gains nothing" = specCheck.roads ../build == [ ] && specCheck.roads ./. == [ ];
    "a road with its page and its line in the index is whole" = specCheck.roadmapFindings roadFixture == [ ];
    "nor is one spelled as text" = !(specCheck.applies "${pkgs.runCommand "unbuilt" { } "exit 1"}");
  };
  broken = builtins.attrNames (lib.filterAttrs (_: held: !held) facts);

  parted = pkgs.runCommand "spec-parted" { } ''
    cp -r ${fixture} $out
    chmod -R u+w $out
    substituteInPlace $out/src/lib.rs --replace-fail it_rains it_pours
  '';
  stale = pkgs.runCommand "spec-page-stale" { } ''
    cp -r ${fixture} $out
    chmod -R u+w $out
    cp ${pkgs.writeText "page.b" "test \"the page is the spec\"\n  assert 1 == 2\nend\n"} $out/spec/page.b
  '';
  staleRed = pkgs.testers.testBuildFailure (specCheck.mkSpecCheck ({ inherit pkgs; src = stale; } // specCheck.tools system));
  roadmap = src: specCheck.mkRoadmapCheck ({ inherit pkgs src; } // specCheck.tools system);
  typed = pkgs.runCommand "road-typed" { } ''
    cp -r ${roadFixture} $out
    chmod -R u+w $out
    substituteInPlace $out/roadmap/weather.b --replace-fail 'price: "S"' 'price: "S", done: true'
  '';
  typedRed = pkgs.testers.testBuildFailure (roadmap typed);
  pageless = builtins.path {
    name = "road-pageless";
    path = roadFixture;
    filter = path: _: !(lib.hasSuffix ".md" path);
  };
  pagelessRed = pkgs.testers.testBuildFailure (roadmap pageless);
  red = pkgs.testers.testBuildFailure (specCheck.mkSpecCheck ({ inherit pkgs; src = parted; } // specCheck.tools system));
in
assert lib.assertMsg (broken == [ ]) "spec-check: ${lib.concatStringsSep "; " broken}";
pkgs.runCommand "spec-check-test" { } ''
  grep -q "the spec and the code agree; 0 owed" ${(outputs { src = fixture; }).checks.${system}.spec}
  grep -q "no test holds the promise: rain falls (wanted: it rains)" ${red}/testBuildFailure.log
  grep -q "1 failed" ${staleRed}/testBuildFailure.log
  grep -q "1 steps hold the laws" ${(outputs { src = roadFixture; }).checks.${system}.roadmap}
  grep -q "a state is only read from the proof" ${typedRed}/testBuildFailure.log
  grep -q "roadmap/weather.b has no page" ${pagelessRed}/testBuildFailure.log
  grep -q "roadmap/README.md does not link weather.md" ${pagelessRed}/testBuildFailure.log
  touch $out
''
