{
  pkgs,
  nixpkgs,
  system,
  rustTool,
}:

let
  inherit (pkgs) lib;
  specCheck = import ../build/blue/spec-check.nix { };
  fixture = ../build/blue/tests/spec-fixture;
  roadFixture = ../build/blue/tests/roadmap-fixture;
  whyFixture = ../build/blue/tests/philosophy-fixture;
  casesFixture = ../build/blue/tests/cases-fixture;
  pagesFixture = ../build/blue/tests/pages-fixture;
  outputs =
    args:
    (import ../util/flake-wrapper.nix { inherit nixpkgs; }).mkFlakeOutputs (
      {
        systems = [ system ];
        mkPerSystem = _: {
          packages = { };
          devShells = { };
          apps = { };
          checks.build = "built";
        };
      }
      // args
    );
  names = args: builtins.attrNames (outputs args).checks.${system};

  rustSpec = args: (rustTool ({ src = fixture; } // args)).checks.${system}.spec.drvPath;

  facts = {
    "a build that leaves prose out still checks the spec against all of it" =
      rustSpec { prose = "excluded"; } == rustSpec { };
    "a repository with a spec gains the check beside its own" =
      names { src = fixture; } == [
        "build"
        "spec"
      ];
    "a repository without one gains nothing" = names { src = ./.; } == [ "build" ];
    "a builder that knows no source gains nothing" = names { } == [ "build" ];
    "outputs made without the wrapper gain it the same way" =
      builtins.attrNames
        (specCheck.withSpec {
          inherit pkgs system;
          src = fixture;
        } { checks.lint = 1; }).checks == [
        "lint"
        "spec"
      ];
    "and gain no check without a spec" =
      specCheck.withSpec {
        inherit pkgs system;
        src = ./.;
      } { apps = 1; } == {
        apps = 1;
        checks = { };
      };
    "a flake that passes itself as the source does not loop" =
      let
        self =
          specCheck.withSpec {
            inherit pkgs system;
            src = self;
          } { apps = 1; }
          // {
            outPath = fixture;
          };
      in
      builtins.attrNames self.checks == [ "spec" ];
    "a source that has to be built first is never read" =
      !(specCheck.applies (pkgs.runCommand "unbuilt" { } "exit 1"));
    "a repository with a road gains the check that its roadmap holds" =
      names { src = roadFixture; } == [
        "build"
        "roadmap"
      ];
    "a folder of plans without a road gains nothing" =
      specCheck.roads ../build == [ ] && specCheck.roads ./. == [ ];
    "a road with its page and its line in the index is whole" =
      specCheck.roadmapFindings roadFixture == [ ];
    "a repository with a philosophy gains the check that it holds, beside the one of its road" =
      names { src = whyFixture; } == [
        "build"
        "philosophy"
        "roadmap"
      ];
    "a philosophy with its page and its line in the index is whole" =
      specCheck.philosophyFindings whyFixture == [ ];
    "a philosophy without its page, or without its line in the index, is told so" =
      specCheck.philosophyFindings (without "philosophy/weather.md") == [
        "philosophy/weather.b has no page; write it: shinchoku why render philosophy/weather.b"
      ]
      &&
        specCheck.philosophyFindings (without "philosophy/README.md") == [
          "philosophy/README.md does not link weather.md"
        ];
    "a repository with cases gains the check that they hold" =
      names { src = casesFixture; } == [
        "build"
        "cases"
      ];
    "a set of cases without its page, or without its line in the index, is told so" =
      specCheck.casesFindings casesFixture == [ ]
      &&
        specCheck.casesFindings (
          builtins.path {
            name = "cases-pageless";
            path = casesFixture;
            filter = path: _: !(lib.hasSuffix ".md" path);
          }
        ) == [
          "cases/weather.b has no page; write it: shinchoku cases render cases/weather.b"
          "cases/README.md does not link weather.md"
        ];
    "a repository with a ledger of its pages gains the check that they hold" =
      names { src = pagesFixture; } == [
        "build"
        "pages"
      ];
    "a repository without the ledger is not asked for its pages" =
      !(specCheck.paged casesFixture) && !(specCheck.paged ./.);
    "the day a page is judged by is the day of the commit" =
      specCheck.dayOf {
        outPath = pagesFixture;
        lastModifiedDate = "20270315093000";
      } == "2027-03-15"
      && specCheck.dayOf pagesFixture == "none";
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
  staleRed = pkgs.testers.testBuildFailure (
    specCheck.mkSpecCheck (
      {
        inherit pkgs;
        src = stale;
      }
      // specCheck.tools system
    )
  );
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
  philosophy = src: specCheck.mkPhilosophyCheck ({ inherit pkgs src; } // specCheck.tools system);
  changedIn =
    name: file: from: to:
    pkgs.runCommand name { } ''
      cp -r ${whyFixture} $out
      chmod -R u+w $out
      substituteInPlace $out/${file} --replace-fail '${from}' '${to}'
    '';
  rewrittenRed = pkgs.testers.testBuildFailure (
    philosophy (
      changedIn "why-rewritten" "philosophy/weather.b" "the sky tells the rain" "the cows tell the rain"
    )
  );
  strayRed = pkgs.testers.testBuildFailure (
    philosophy (changedIn "why-stray" "roadmap/weather.b" "weather:sky" "weather:moon")
  );
  without =
    file:
    "${pkgs.lib.fileset.toSource {
      root = whyFixture;
      fileset = pkgs.lib.fileset.difference whyFixture (whyFixture + "/${file}");
    }}";
  unlinkedRed = pkgs.testers.testBuildFailure (philosophy (without "philosophy/README.md"));
  cases = src: specCheck.mkCasesCheck ({ inherit pkgs src; } // specCheck.tools system);
  deafRed = pkgs.testers.testBuildFailure (
    cases (
      pkgs.runCommand "cases-deaf" { } ''
        cp -r ${casesFixture} $out
        chmod -R u+w $out
        substituteInPlace $out/cases/weather.b --replace-fail 'wrong: "no, the sky is blue"' 'wrong: "no rain today"'
      ''
    )
  );
  pages = given: specCheck.mkPagesCheck ({ inherit pkgs; } // specCheck.tools system // given);
  rainMoved = pkgs.runCommand "pages-moved" { } ''
    cp -r ${pagesFixture} $out
    chmod -R u+w $out
    echo 7 >> $out/src/rain.txt
  '';
  movedRed = pkgs.testers.testBuildFailure (pages {
    src = rainMoved;
  });
  lateRed = pkgs.testers.testBuildFailure (pages {
    src = pagesFixture;
    today = "2028-03-01";
  });
  red = pkgs.testers.testBuildFailure (
    specCheck.mkSpecCheck (
      {
        inherit pkgs;
        src = parted;
      }
      // specCheck.tools system
    )
  );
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
  grep -q "1 beliefs and 1 words hold the laws" ${
    (outputs { src = whyFixture; }).checks.${system}.philosophy
  }
  grep -q "weather:sky version 1: its text changed and its history does not say so" ${rewrittenRed}/testBuildFailure.log
  grep -q "roadmap/weather.b rain serves weather:moon, which no file here has" ${strayRed}/testBuildFailure.log
  grep -q "philosophy/README.md does not link weather.md" ${unlinkedRed}/testBuildFailure.log
  grep -q "1 cases hold the laws" ${(outputs { src = casesFixture; }).checks.${system}.cases}
  grep -q "weather:cows: its judge passes the answer that was wrong" ${deafRed}/testBuildFailure.log
  grep -q "2 pages, 0 owed on 0" ${(outputs { src = pagesFixture; }).checks.${system}.pages}
  grep -q "docs/RAIN.md what it watches changed after 2027-01-01: src/rain.txt" ${movedRed}/testBuildFailure.log
  grep -q "1 are owed and 0 are allowed on 2028-03-01" ${lateRed}/testBuildFailure.log
  touch $out
''
