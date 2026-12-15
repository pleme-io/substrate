{ pkgs, kindRun, imagePkgs, values ? { } }:
let
  image = imagePkgs.dockerTools.buildLayeredImage {
    name = "kind-run-fixture";
    tag = "0.0.1";
    contents = [ imagePkgs.pkgsStatic.busybox ];
  };
in
kindRun.mkKindRun {
  name = "kind-run-fixture";
  images = [ image ];
  timeout = "180s";
  releases = [
    {
      name = "web";
      namespace = "fixture";
      chart = ./chart;
      values = [ values ];
    }
  ];
}
