{ lib }:
let
  abis = [ "musl" "gnu" ];
  nativeTriple = system: abi:
    if system == "aarch64-darwin" then "aarch64-apple-darwin"
    else if system == "x86_64-darwin" then "x86_64-apple-darwin"
    else if system == "x86_64-linux" then "x86_64-unknown-linux-${abi}"
    else if system == "aarch64-linux" then "aarch64-unknown-linux-${abi}"
    else throw "Unsupported system: ${system}";
  resolve = { toolName, variantName, variant, toolAbi }:
    let abi = variant.linuxAbi or toolAbi;
    in if builtins.elem abi abis then abi
    else throw "substrate/rust-release (${toolName}): variant `${variantName}` sets linuxAbi = ${builtins.toJSON abi}; it is one of ${lib.concatStringsSep ", " abis} (gnu for a binary that must dlopen at runtime).";
in {
  inherit abis nativeTriple resolve;
}
