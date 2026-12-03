{ nixpkgs, system, root, minPassed ? 1, checks ? { } }:
let
  pkgs = import nixpkgs { inherit system; };
  lib = pkgs.lib;
  rt = import ../build/rust/rust-test-checks.nix { inherit lib; };
  own = lib.filterAttrs (n: _: lib.hasPrefix "rust-test-" n) checks;
in
if own != { }
then rt.gateOver pkgs { checks = own; inherit minPassed; }
else rt.mkRustTestGate pkgs { inherit root minPassed; }
