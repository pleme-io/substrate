{ lib }:
let
  file = ./workspace-release.nix;
  inner = (import file) { nixpkgs = null; system = "x86_64-linux"; crate2nix = null; };
  forwarded = lib.any (l: lib.hasInfix "inherit " l && lib.hasInfix " variants;" l) (lib.splitString "\n" (builtins.readFile file));
  results = [
    ((builtins.functionArgs inner) ? variants)
    forwarded
  ];
in {
  total = builtins.length results;
  passed = builtins.length (builtins.filter (r: r) results);
}
