{ pkgs, tataraScript ? null, goToolchain ? null }:
let
  lib = pkgs.lib;
  hardened = import ../hardened-image.nix { inherit goToolchain; };
  vulnDb = import ../vulndb.nix { inherit pkgs; };
  src = ./fixtures/smoke;

  vulnOf = args: hardened.mkGoVulnCheck pkgs ({ name = "smoke"; inherit src vulnDb; strict = true; } // args);
  pure = vulnOf { };
  withCgo = vulnOf { name = "smoke-cgo"; cgo = true; };

  image = hardened.mkHardenedGoImage pkgs {
    name = "smoke";
    inherit src tataraScript;
    vendorHash = null;
    version = "0.0.0";
    ports = { http = 8080; };
    vulnStrict = true;
  };
  imageVuln = image.checks.vuln;
  imageScript = imageVuln.drvAttrs.buildCommand;
  hasCc = d: lib.any (i: (i.isGNU or false || i.isClang or false)) d.nativeBuildInputs;

  evalFacts = [
    { what = "a pure-Go gate runs with CGO_ENABLED=0"; ok = lib.hasInfix "export CGO_ENABLED=0" pure.drvAttrs.buildCommand; }
    { what = "a pure-Go gate carries no C compiler"; ok = !(hasCc pure); }
    { what = "a cgo gate runs with CGO_ENABLED=1 and a C compiler"; ok = lib.hasInfix "export CGO_ENABLED=1" withCgo.drvAttrs.buildCommand && hasCc withCgo; }
    { what = "the image gate takes the binary's CGO_ENABLED"; ok = lib.hasInfix "export CGO_ENABLED=0" imageScript; }
    { what = "the image gate analyses with the binary's build tags"; ok = lib.hasInfix "-tags netgo,osusergo" imageScript; }
    { what = "the image gate defaults to the pinned offline database"; ok = imageVuln.dbFlag == "-db file://${vulnDb}"; }
  ];
  badFacts = builtins.filter (f: !f.ok) evalFacts;
in
assert lib.assertMsg (badFacts == [ ]) "go-vuln-check-cgo: ${lib.concatMapStringsSep "; " (f: f.what) badFacts}";
pkgs.runCommand "go-vuln-check-cgo"
  { inherit pure withCgo imageVuln; }
  ''
    fail() { echo "go-vuln-check-cgo: $1"; exit 1; }
    for r in $pure $withCgo $imageVuln; do
      grep -q 'govulncheck PASS' $r/result || fail "$r did not pass"
    done
    mkdir -p $out
    echo "mkGoVulnCheck analyses net/http with the binaries' CGO_ENABLED (0 without a compiler, 1 with one) and, through mkHardenedGoImage, with its tags and the pinned offline database" > $out/result
  ''
