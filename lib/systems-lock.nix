{ lib }:
let
  systems = import ./systems.nix;
  off = lib.filter (p: !(lib.elem p systems.linux)) [ "aarch64-linux" ];
  listed = p: line:
    let t = lib.trim line; in
    !(lib.hasPrefix "#" t) && lib.hasInfix ''"${p}"'' t && !(lib.hasPrefix ''"${p}" ='' t);
  names = p: f: lib.any (listed p) (lib.splitString "\n" (builtins.readFile f));
in
rec {
  offendersOf = platforms: files: lib.concatMap (p: map (f: "${toString f}: ${p}") (lib.filter (names p) files)) platforms;
  offenders = offendersOf off;
  check = { pkgs, name ? "linux-platforms", files }:
    let o = offenders files; in
    if o == [ ] then
      pkgs.runCommand name { } "echo 'no Linux platform that substrate.lib.systems has off is listed' > $out"
    else
      throw "${name}: a Linux platform substrate.lib.systems has off is listed; read substrate.lib.systems instead: ${lib.concatStringsSep ", " o}";
}
