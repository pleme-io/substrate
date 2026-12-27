{ lib }:
let
  under = fenix: import ./toolchain-systems.nix { inherit fenix; };
  all = [ "aarch64-darwin" "x86_64-darwin" "x86_64-linux" ];
  noIntelMac = { packages = { aarch64-darwin = throw "forced"; x86_64-linux = throw "forced"; }; };
  results = [
    ((under noIntelMac).among all == [ "aarch64-darwin" "x86_64-linux" ])
    (!((under noIntelMac).serves "x86_64-darwin"))
    ((under { packages = lib.genAttrs all (_: { }); }).among all == all)
    ((under null).among all == all)
    ((under { }).among all == all)
  ];
in {
  total = builtins.length results;
  passed = builtins.length (builtins.filter (r: r) results);
}
