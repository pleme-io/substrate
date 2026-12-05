{ pkgs, lib ? pkgs.lib, root ? ./fixtures/workspace-tests }:

let
  cache = import ../workspace-test-cache.nix { inherit lib; };
  members = cache.membersOf root;
  seed = cache.mkTestSeed pkgs { inherit root members; name = "wt-seed-e2e"; };

  measured = { seedMode, env ? { } }:
    (cache.mkMemberTests pkgs {
      inherit root seed seedMode env;
      name = "wt-seed-e2e";
      member = "wt-core";
      others = cache.defaultOthers root;
    }).overrideAttrs (o: {
      postConfigure = ''
        copied=$(find "$CARGO_TARGET_DIR"/debug/deps "$CARGO_TARGET_DIR"/debug/build -type f | wc -l)
        linked=$(find "$CARGO_TARGET_DIR"/debug/deps -type l | wc -l)
        echo "seed target $(du -sb ${seed}/target | cut -f1) bytes; member target before cargo: $copied files copied, $linked linked"
        if [ "$copied" -ne 0 ] || [ "$linked" -eq 0 ]; then
          echo "seed copied: $copied of the seed's compiled files are copies in the member's target" >&2
          exit 1
        fi
      '';
      postBuild = ''
        if grep -E '^ *Compiling ' "$TMPDIR/test.log" | grep -vE 'Compiling (wt-core|wt-devonly) '; then
          echo "a crate outside the member's closure recompiled: the seed was not fresh" >&2
          exit 1
        fi
      '';
    });
  gitRoot = ./fixtures/seed-git-build;
  gitRev = "1111111111111111111111111111111111111111";
  gitVendor = pkgs.runCommand "wb-cargo-vendor-dir" { } ''
    mkdir -p "$out/.cargo"
    cp -r ${./fixtures/seed-git-build-dep} "$out/wb-build-0.1.0"
    chmod -R u+w "$out/wb-build-0.1.0"
    printf '{"files":{},"package":null}' > "$out/wb-build-0.1.0/.cargo-checksum.json"
    cat > "$out/.cargo/config.toml" <<EOF
    [source.crates-io]
    replace-with = "vendored-sources"

    [source.vendored-sources]
    directory = "cargo-vendor-dir"

    [source."git+https://example.invalid/wb-build?rev=${gitRev}"]
    git = "https://example.invalid/wb-build"
    rev = "${gitRev}"
    replace-with = "vendored-sources"
    EOF
  '';
  gitSeed = cache.mkTestSeed pkgs {
    root = gitRoot;
    members = cache.membersOf gitRoot;
    name = "wb-seed-e2e";
    vendorDir = gitVendor;
  };
  gitBuildScript = seedMode: cache.mkMemberTests pkgs {
    inherit seedMode;
    root = gitRoot;
    name = "wb-seed-e2e";
    member = "wb-core";
    seed = gitSeed;
    vendorDir = gitVendor;
    env.WB_FLAVOUR = "check";
  };
in
{
  link = measured { seedMode = "link"; };

  linkBuildScript = gitBuildScript "link";

  copyRefused = pkgs.testers.testBuildFailure' {
    drv = measured { seedMode = "copy"; };
    name = "rust-test-seed-copy-refused";
    expectedBuilderExitCode = 1;
    expectedBuilderLogEntries = [ "seed copied: " ];
  };

  failingTestFails = pkgs.testers.testBuildFailure' {
    drv = measured { seedMode = "link"; env.WT_FIXTURE_MUST_FAIL = "1"; };
    name = "rust-test-seed-link-red";
    expectedBuilderExitCode = 101;
    expectedBuilderLogEntries = [
      "test tests::negative_control_lever_is_unset ... FAILED"
      "test dev_dependencies_resolve ... ok"
    ];
  };
}
