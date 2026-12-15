{ pkgs }:
let
  lib = pkgs.lib;
  minimalCheck = (import ../minimal-image-check.nix { }).mkMinimalImageCheck;

  rootWith = name: files: pkgs.runCommand "rootfs-${name}" { } (lib.concatMapStrings (f: ''
    mkdir -p "$out/$(dirname ${f})"
    echo fixture > "$out/${f}"
  '') files);

  storeBash = pkgs.runCommand "bash-5.2" { } ''
    mkdir -p $out
    echo fixture > $out/marker
  '';

  imageOf = name: contents: pkgs.dockerTools.buildLayeredImage {
    inherit name contents;
    tag = "fixture";
    config.Labels."com.pleme.image.minimal" = "true";
  };

  checkOf = name: contents: args: minimalCheck pkgs ({
    inherit name;
    image = imageOf name contents;
    maxStorePaths = 10;
  } // args);

  near = checkOf "near" [ (rootWith "near" [ "bin/shelf" "bin/bashful" "share/bash-completion/x" "lib/libcrypto.so.3" "etc/aptly/x" ]) ] { };
  shell = checkOf "shell" [ (rootWith "shell" [ "bin/sh" ]) ] { };
  libc = checkOf "libc" [ (rootWith "libc" [ "lib/libc.so.6" ]) ] { };
  store = checkOf "store" [ storeBash ] { };
  glob = checkOf "glob" [ (rootWith "glob" [ "lib/ld-linux-x86-64.so.2" ]) ] { };
  narrowed = checkOf "narrowed" [ (rootWith "narrowed" [ "bin/sh" ]) ] { forbidden = [ "bash" ]; };

  refused = forbidden: !(builtins.tryEval (checkOf "refused" [ ] { inherit forbidden; }).drvPath).success;
  evalFacts = [
    { what = "a substring fragment is refused"; ok = refused [ "-bash-" ] && refused [ "tini-" ]; }
    { what = "an entry with no component is refused"; ok = refused [ "/" ] && refused [ "" ]; }
  ];
  badFacts = builtins.filter (f: !f.ok) evalFacts;

  failing = c: pkgs.testers.testBuildFailure c;
in
assert lib.assertMsg (badFacts == [ ]) "minimal-image-forbidden: ${lib.concatMapStringsSep "; " (f: f.what) badFacts}";
pkgs.runCommand "minimal-image-forbidden"
  {
    inherit near narrowed;
    shellFail = failing shell;
    libcFail = failing libc;
    storeFail = failing store;
    globFail = failing glob;
  }
  ''
    fail() { echo "minimal-image-forbidden: $1"; exit 1; }
    grep -q 'PASS' $near/result || fail "names that only share a prefix with a forbidden component failed the check"
    grep -q 'PASS' $narrowed/result || fail "a narrowed list still refused bin/sh"
    grep -q 'bin/sh' $shellFail/testBuildFailure.log || fail "bin/sh was not named as forbidden"
    grep -q 'libc.so.6' $libcFail/testBuildFailure.log || fail "libc.so.6 was not named as forbidden"
    grep -q 'bash-5.2' $storeFail/testBuildFailure.log || fail "the store name <hash>-bash-5.2 was not named as forbidden"
    grep -q 'ld-linux-x86-64.so.2' $globFail/testBuildFailure.log || fail "ld-linux* did not match ld-linux-x86-64.so.2"
    mkdir -p $out
    echo "minimal-image-check: forbidden entries match whole path components; near names pass, bin/sh, libc.so.6, ld-linux-x86-64.so.2 and <hash>-bash-5.2 fail, fragments are refused" > $out/result
  ''
