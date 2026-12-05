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
in
{
  link = measured { seedMode = "link"; };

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
