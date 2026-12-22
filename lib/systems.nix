rec {
  linux = [ "x86_64-linux" ];
  darwin = [ "aarch64-darwin" "x86_64-darwin" ];
  all = darwin ++ linux;
}
