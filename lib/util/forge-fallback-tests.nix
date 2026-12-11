{ lib }:

let
  testHelpers = import ./test-helpers.nix { inherit lib; };
  versions = import ./versions.nix;

  collect = dir:
    let
      go = name: type:
        if type == "directory" then collect (dir + "/${name}")
        else if lib.hasSuffix ".nix" name && name != "forge-fallback-tests.nix"
        then [ { path = dir + "/${name}"; label = "${toString dir}/${name}"; } ]
        else [ ];
    in lib.concatLists (lib.mapAttrsToList go (builtins.readDir dir));

  files = collect ../.;

  codeLines = text:
    builtins.filter (l: !(lib.hasPrefix "#" (lib.trim l))) (lib.splitString "\n" text);

  bareForge = l: lib.hasInfix ''else "forge"'' l || lib.hasInfix ''forgeCmd ? "forge"'' l;

  resolvers = builtins.filter
    (f: lib.any (l: lib.hasInfix "forge.run" l) (codeLines (builtins.readFile f.path)))
    files;

  perFile = map
    (f: testHelpers.mkTest
      "forge-fallback-is-fetched-by-nix:${baseNameOf f.label}"
      (!(lib.any bareForge (codeLines (builtins.readFile f.path))))
      "${f.label} falls back to a bare `forge` on PATH, which nothing installs; fall back to (import util/versions.nix).forge.run")
    files;

  fetched = testHelpers.mkTest
    "the-forge-fallback-is-a-nix-run"
    (lib.hasPrefix "nix run github:pleme-io/forge" versions.forge.run)
    "versions.forge.run must let nix fetch forge, not name a binary on PATH";

  floor = testHelpers.mkTest
    "at-least-10-forge-resolvers-were-examined"
    (builtins.length resolvers >= 10)
    "only ${toString (builtins.length resolvers)} file(s) resolve forge through versions.forge.run; 13 did on 2026-12-11, so the matcher stopped matching";
in
testHelpers.runTests (perFile ++ [ fetched floor ])
