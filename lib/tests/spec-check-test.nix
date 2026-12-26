{ pkgs, nixpkgs, system }:

let
  inherit (pkgs) lib;
  specCheck = import ../build/blue/spec-check.nix { };
  fixture = ../build/blue/tests/spec-fixture;
  outputs = args: (import ../util/flake-wrapper.nix { inherit nixpkgs; }).mkFlakeOutputs ({
    systems = [ system ];
    mkPerSystem = _: { packages = { }; devShells = { }; apps = { }; checks.build = "built"; };
  } // args);
  names = args: builtins.attrNames (outputs args).checks.${system};

  facts = {
    "a repository with a spec gains the check beside its own" = names { src = fixture; } == [ "build" "spec" ];
    "a repository without one gains nothing" = names { src = ./.; } == [ "build" ];
    "a builder that knows no source gains nothing" = names { } == [ "build" ];
    "outputs made without the wrapper gain it the same way" =
      builtins.attrNames (specCheck.withSpec { inherit pkgs system; src = fixture; } { checks.lint = 1; }).checks == [ "lint" "spec" ];
    "and are left as they were without a spec" =
      specCheck.withSpec { inherit pkgs system; src = ./.; } { apps = 1; } == { apps = 1; };
    "a source that has to be built first is never read" = !(specCheck.applies (pkgs.runCommand "unbuilt" { } "exit 1"));
    "nor is one spelled as text" = !(specCheck.applies "${pkgs.runCommand "unbuilt" { } "exit 1"}");
  };
  broken = builtins.attrNames (lib.filterAttrs (_: held: !held) facts);

  parted = pkgs.runCommand "spec-parted" { } ''
    cp -r ${fixture} $out
    chmod -R u+w $out
    substituteInPlace $out/src/lib.rs --replace-fail it_rains it_pours
  '';
  red = pkgs.testers.testBuildFailure (specCheck.mkSpecCheck ({ inherit pkgs; src = parted; } // specCheck.tools system));
in
assert lib.assertMsg (broken == [ ]) "spec-check: ${lib.concatStringsSep "; " broken}";
pkgs.runCommand "spec-check-test" { } ''
  grep -q "the spec and the code agree; 0 owed" ${(outputs { src = fixture; }).checks.${system}.spec}
  grep -q "no test holds the promise: rain falls (wanted: it rains)" ${red}/testBuildFailure.log
  touch $out
''
