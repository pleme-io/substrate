{ lib }:
let
  abi = import ./variant-abi.nix { inherit lib; };
  resolve = variant: toolAbi: abi.resolve { toolName = "t"; variantName = "v"; inherit variant toolAbi; };
  refused = variant: !(builtins.tryEval (resolve variant "musl")).success;
  results = [
    (resolve { specFile = "s"; } "musl" == "musl")
    (resolve { specFile = "s"; } "gnu" == "gnu")
    (resolve { specFile = "s"; linuxAbi = "gnu"; } "musl" == "gnu")
    (resolve { specFile = "s"; linuxAbi = "musl"; } "gnu" == "musl")
    (refused { specFile = "s"; linuxAbi = "glibc"; })
    (refused { specFile = "s"; linuxAbi = true; })
    (abi.nativeTriple "x86_64-linux" "gnu" == "x86_64-unknown-linux-gnu")
    (abi.nativeTriple "aarch64-linux" "musl" == "aarch64-unknown-linux-musl")
    (abi.nativeTriple "aarch64-darwin" "gnu" == "aarch64-apple-darwin")
  ];
in {
  total = builtins.length results;
  passed = builtins.length (builtins.filter (r: r) results);
}
