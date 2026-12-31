{ pkgs }:

let
  audit = import ../cargo-audit-data.nix { };
  lockFile = pkgs.writeText "Cargo.lock" ''
    version = 4

    [[package]]
    name = "hello"
    version = "1.0.0"
    dependencies = ["serde"]

    [[package]]
    name = "serde"
    version = "1.0.200"
    source = "registry+https://github.com/rust-lang/crates.io-index"
    checksum = "ddc6f9cc94d67c0e21aaf7eda3a010fd3af78ebf6e096aa6e2e13c79749cce4f"
  '';
  sealed = pkgs.runCommand "sealed-hello" { } ''
    mkdir -p $out/bin
    { cat ${pkgs.hello}/bin/hello; printf '{"a":1}'; head -c 32 /dev/zero; printf '\007\0\0\0\0\0\0\0blueapp1'; } > $out/bin/hello
    chmod +x $out/bin/hello
  '';
  of = package: seal: audit.mkScannable pkgs { inherit package lockFile; program = "hello"; rootCrate = "hello"; sealed = seal; };
in
pkgs.runCommand "scannable-check" { nativeBuildInputs = [ pkgs.binutils pkgs.qpdf ]; } ''
  for p in ${of pkgs.hello false} ${of sealed true}; do
    $p/bin/hello > /dev/null
    objcopy --dump-section .dep-v0=section $p/bin/hello /dev/null 2>/dev/null || { echo "$p carries no list of crates" >&2; exit 1; }
    zlib-flate -uncompress < section | grep -q '"name":"serde"' || { echo "$p: the list does not name serde" >&2; exit 1; }
  done
  cmp <(tail -c 55 ${sealed}/bin/hello) <(tail -c 55 ${of sealed true}/bin/hello) || { echo "the seal was not carried over" >&2; exit 1; }
  touch $out
''
