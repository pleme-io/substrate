{ lib }:
let
  crates = [
    "blue-lang-pkg"
    "derive-deftly-macros"
  ];

  preConfigureAt = root: ''
    mkdir -p -m 0777 "${root}/substrate-rust-build"
    substrateStableBuildDir="${root}/substrate-rust-build/$(basename "$out")"
    rm -f "$substrateStableBuildDir"
    ln -s "$PWD" "$substrateStableBuildDir"
    cd "$substrateStableBuildDir"
  '';
in
{
  inherit crates preConfigureAt;

  preConfigure = preConfigureAt "/private/tmp";

  appliesTo = { isDarwin, name, enabledFor ? crates }: isDarwin && lib.elem name enabledFor;
}
