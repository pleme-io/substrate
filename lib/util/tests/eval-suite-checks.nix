{ pkgs, nixpkgs, root, system ? pkgs.stdenv.hostPlatform.system }:
let
  lib = pkgs.lib;
  rootStr = toString root;

  nixpkgsShim = builtins.toFile "nixpkgs-for-eval-suites.nix"
    "args: import ${nixpkgs} (if args ? localSystem then args else { system = \"${system}\"; } // args)";

  scope = {
    __nixPath = [ ];
    __currentSystem = system;
    builtins = builtins // { currentSystem = system; };
    __findFile = _: name:
      if name == "nixpkgs" then nixpkgsShim
      else if lib.hasPrefix "nixpkgs/" name then "${nixpkgs}/${lib.removePrefix "nixpkgs/" name}"
      else throw "eval-suite-checks: <${name}> has no pinned value; only nixpkgs is provided";
    import = p:
      if lib.hasPrefix rootStr (toString p)
      then builtins.scopedImport scope p
      else builtins.import p;
  };

  load = rel: builtins.scopedImport scope (root + "/${rel}");

  suites = load "lib/util/eval-suites.nix";

  catalog = suites { inherit lib; };

  files = [
    "lib/build/estante/tests/lockfile-loader-test.nix"
    "lib/build/estante/tests/receipt-loader-test.nix"
    "lib/build/estante/tests/mk-receipt-verifier-test.nix"
    "lib/build/rust/crate-override-compose-test.nix"
    "lib/build/rust/quirk-apply-test.nix"
    "lib/util/darwin-test.nix"
    "lib/build/go/tests/package-graph-test.nix"
  ];

  suiteName = name: "eval-suite-" + lib.replaceStrings [ "/" ] [ "-" ] name;

  fileName = rel: "eval-file-" + lib.removeSuffix ".nix" (baseNameOf rel);

  checkOf = name: verdict: pkgs.runCommand name { inherit verdict; } ''
    echo "$verdict" | tee "$out"
  '';

  suiteChecks = map (n: lib.nameValuePair (suiteName n) (checkOf (suiteName n) (suites { inherit lib; only = n; }))) catalog.names;

  fileChecks = map
    (rel: let v = load rel; in lib.nameValuePair (fileName rel)
      (checkOf (fileName rel) (builtins.deepSeq v "${rel}: evaluated strictly")))
    files;
in
{
  inherit suiteName fileName files;
  inherit (catalog) names;
  checks = lib.listToAttrs (suiteChecks ++ fileChecks) // {
    eval-suites-coverage = checkOf "eval-suites-coverage" (suites { inherit lib; only = "coverage"; });
  };
}
