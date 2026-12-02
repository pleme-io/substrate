{ lib }:
{
  root ? null,
  distributionOf ? null,
  commands,
  blueFor,
  bidamasFor ? null,
}:
let
  libFor =
    { pkgs, blue }:
    if bidamasFor != null then
      bidamasFor { inherit pkgs blue; }
    else
      import ./bidamas.nix {
        inherit (pkgs)
          lib
          runCommand
          symlinkJoin
          makeWrapper
          makeBinaryWrapper
          ;
        inherit blue;
      };
  setFor =
    { pkgs, blue }:
    let
      bl = libFor { inherit pkgs blue; };
      distribution =
        if distributionOf != null then
          distributionOf { inherit bl pkgs; }
        else
          bl.mkDistribution { inherit root pkgs; };
      blueApp = args: bl.mkBlueApp ({ inherit blue; bidamas = distribution; } // args);
    in
    {
      blueLib = bl // { inherit distribution; };
      blue-with-bidamas = bl.mkBlueWithBidamas {
        inherit blue;
        bidamas = distribution;
      };
      inherit blueApp;
    }
    // lib.mapAttrs (
      name: c:
      blueApp {
        inherit name;
        source = "use(\"${c.level or name}\", [:${c.entry}])\n${c.entry}\n";
        tools = c.tools pkgs;
      }
    ) commands;
in
{
  inherit setFor;
  libFor = pkgs: libFor {
    inherit pkgs;
    blue = blueFor pkgs.stdenv.hostPlatform.system;
  };
  overlay =
    final: _prev:
    setFor {
      pkgs = final;
      blue = final.blue or (blueFor final.stdenv.hostPlatform.system);
    };
  packagesFor = args: lib.getAttrs (lib.attrNames commands) (setFor args);
}
