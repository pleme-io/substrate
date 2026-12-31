let
  platforms = {
    aarch64-darwin = {
      kernel = "darwin";
      enable = true;
    };
    x86_64-darwin = {
      kernel = "darwin";
      enable = false;
    };
    x86_64-linux = {
      kernel = "linux";
      enable = true;
    };
    aarch64-linux = {
      kernel = "linux";
      enable = false;
    };
  };
  declared = builtins.attrNames platforms;
  on = kernel: builtins.filter (p: platforms.${p}.enable && platforms.${p}.kernel == kernel) declared;
in
rec {
  inherit platforms declared;
  linux = on "linux";
  darwin = on "darwin";
  all = darwin ++ linux;
  off = builtins.filter (p: !platforms.${p}.enable) declared;
}
