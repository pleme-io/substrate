{ lib }:
let
  stable = import ../stable-build-dir.nix { inherit lib; };
  builderSrc = builtins.readFile ../lockfile-builder.nix;
  gates = [
    (stable.appliesTo { isDarwin = true; name = "derive-deftly-macros"; })
    (stable.appliesTo { isDarwin = true; name = "blue-lang-pkg"; })
    (!stable.appliesTo { isDarwin = false; name = "derive-deftly-macros"; })
    (!stable.appliesTo { isDarwin = true; name = "serde"; })
    (!stable.appliesTo { isDarwin = true; name = "derive-deftly-macros"; enabledFor = [ ]; })
    (lib.hasInfix "stableBuildDirCrates ? stableBuildDir.crates," builderSrc)
    (lib.hasInfix "enabledFor = stableBuildDirCrates;" builderSrc)
    (lib.hasInfix "+ stableBuildDir.preConfigure;" builderSrc)
  ];
in
{
  asCheck = pkgs:
    assert lib.all lib.id gates;
    pkgs.runCommand "rust-stable-build-dir" { } ''
      root=$PWD/root
      mkdir -p "$root" a b
      for d in a b; do
        (
          out=/nix/store/00000000000000000000000000000000-rust_fixture-0.1.0
          cd "$d"
          ${stable.preConfigureAt "$root"}
          printf '%s\n' "$(pwd)/target/build/fixture.out" > ../"$d".outdir
          mkdir -p target/build/fixture.out
          echo "$d" > target/build/fixture.out/marker
        )
      done
      cmp a.outdir b.outdir
      [ "$(cat a.outdir)" = "$root/substrate-rust-build/00000000000000000000000000000000-rust_fixture-0.1.0/target/build/fixture.out" ]
      [ -n "$(find "$root" -maxdepth 1 -name substrate-rust-build -type d -perm 0777)" ]
      [ "$(cat a/target/build/fixture.out/marker)" = a ]
      [ "$(cat b/target/build/fixture.out/marker)" = b ]
      touch $out
    '';
}
