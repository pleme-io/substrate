let
  nixpkgs = <nixpkgs>;
  lib = (import nixpkgs { }).lib;
  build = args: import ../../../util/rust-binary.nix ({
    inherit nixpkgs;
    system = "x86_64-linux";
    root = ./fixtures/rust-test-roots/single;
  } // args);
  x86 = build { };
  arm = build { target = "aarch64-unknown-linux-gnu"; };
  gui = build { gui = true; };
  inherited = build { root = ./fixtures/workspace-root-crate; };
  named = build { binary = "other"; package = "rt-single"; features = "a b"; noDefaultFeatures = true; };

  assertions = [
    { label = "a headless crate builds static musl for the system's architecture";
      pred = x86.passthru.triple == "x86_64-unknown-linux-musl" && x86.passthru.abi == "musl"; }
    { label = "the target's architecture picks the cross triple, and the crate, not the requested libc, picks musl";
      pred = arm.passthru.triple == "aarch64-unknown-linux-musl"; }
    { label = "the binary defaults to the root package's name";
      pred = x86.passthru.bin == "rt-single" && x86.cargoBuildFlags == [ "--bin" "rt-single" ]; }
    { label = "a named binary in a named package builds with --bin and -p";
      pred = named.cargoBuildFlags == [ "--bin" "other" "-p" "rt-single" ]; }
    { label = "space-separated features become the feature list, and no-default-features carries";
      pred = named.buildFeatures == [ "a" "b" ] && named.buildNoDefaultFeatures; }
    { label = "a root crate may inherit its version from [workspace.package]";
      pred = inherited.version == (lib.importTOML ./fixtures/workspace-root-crate/Cargo.toml).workspace.package.version; }
    { label = "a GUI crate builds against glibc";
      pred = gui.passthru.abi == "gnu" && gui.passthru.triple == "x86_64-unknown-linux-gnu"; }
    { label = "a GUI binary is re-pointed at the system loader and carries no store rpath";
      pred = lib.hasInfix "patchelf --set-interpreter /lib64/ld-linux-x86-64.so.2 --remove-rpath" gui.postFixup; }
    { label = "a static binary is not patched";
      pred = x86.postFixup == ""; }
    { label = "the openssl-sys in the lock reaches the build as openssl";
      pred = lib.any (d: lib.hasInfix "openssl" (d.name or "")) x86.passthru.found.buildInputs; }
  ];

  failures = builtins.filter (a: !a.pred) assertions;
in
if failures == [ ]
then { total = builtins.length assertions; passed = builtins.length assertions; }
else throw ''
  rust-binary-test: ${toString (builtins.length failures)} of ${toString (builtins.length assertions)} assertions failed:
  ${builtins.concatStringsSep "\n" (map (a: "  - " + a.label) failures)}
''
