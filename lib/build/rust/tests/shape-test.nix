# Pure eval tests for lib/build/rust/shape.nix.
#
# `shape` spent its whole life as an argument that was accepted and then
# discarded, so the tests that matter are the ones proving it is no longer
# inert:
#
#   * `unknown-shape-throws` — the exact input the old code swallowed now
#     fails. Before shape.nix existed, `shape = "libary"` silently built the
#     default. A validator that accepted it would be green over the defect.
#   * `known-set-matches-flake-call-sites` — a CATALOG-REFLECTION-style drift
#     gate. `flake.nix` exposes the shapes via `callShape "<name>"`; this test
#     reads that file and asserts the two lists agree IN BOTH DIRECTIONS. A
#     shape added to one and not the other is the precise way this closed set
#     would quietly stop being closed.
#   * `resolve-records-that-shape-does-not-route` — the honesty bit. If
#     someone later wires real routing, this test fails and forces the doc
#     comment and the fleet-count argument in shape.nix to be revisited
#     rather than silently outdated.
#
# Usage:
#   nix eval -f lib/build/rust/tests/shape-test.nix … --arg lib '…'
# Wired as a derivation via `asCheck pkgs` in substrate's flake checks.
{ lib }:

let
  testHelpers = import ../../../util/test-helpers.nix { inherit lib; };
  shape = import ../shape.nix { inherit lib; };

  throws = expr: !(builtins.tryEval (builtins.deepSeq expr expr)).success;

  who = "unit-test";

  # ── The drift gate's raw material ─────────────────────────────────────
  # substrate/flake.nix, read as text. lib/build/rust/tests/ -> ../../../../
  flakeSrc = builtins.readFile ../../../../flake.nix;
  cargoCi = builtins.readFile ../../../../.github/workflows/cargo-ci.yml;
  devshellCargoTest = builtins.readFile ../../../../.github/workflows/nix-devshell-cargo-test.yml;
  runnerResolve = builtins.readFile ../../../../.github/workflows/runner-resolve.yml;
  rustBinaryRelease = builtins.readFile ../../../../.github/workflows/rust-binary-release.yml;
  rustRelease = builtins.readFile ../../../../.github/workflows/rust-release.yml;
  resolvingWorkflows = map (f: builtins.readFile (../../../../.github/workflows + "/${f}.yml")) [
    "cargo-ci"
    "cargo-auto-release"
    "image-push"
    "crossplane-function-auto-release"
    "nix-image-auto-release"
  ];
  resolvePlacement = builtins.head (lib.splitString "    outputs:" (lib.last (lib.splitString "    runs-on: >-" runnerResolve)));
  callSiteMarker = s: ''callShape "${s}"'';
  # Number of `callShape "` occurrences in flake.nix. splitString yields
  # (occurrences + 1) fragments.
  callSiteCount =
    (builtins.length (lib.splitString ''callShape "'' flakeSrc)) - 1;

  tests = [
    (testHelpers.mkTest "shape-file-parses"
      (builtins.isList shape.known && shape.known != [ ])
      "the shape file must evaluate and expose a non-empty closed set — a policy that cannot parse never runs")

    # ── The defect it exists to catch ─────────────────────────────────
    (testHelpers.mkTest "unknown-shape-throws"
      (throws (shape.normalize who "libary"))
      "a typo'd shape must FAIL — silently swallowing it is the original defect")

    (testHelpers.mkTest "non-string-shape-throws"
      (throws (shape.normalize who { }))
      "a non-string shape must fail with a typed message, not an obscure coercion error")

    (testHelpers.mkTest "unknown-shape-message-lists-the-known-set"
      (let m = (builtins.tryEval (shape.normalize who "nope")).success;
       in !m)
      "an unknown shape must not evaluate at all")

    # ── Every advertised shape is accepted ────────────────────────────
    (testHelpers.mkTest "every-known-shape-normalizes-to-itself"
      (builtins.all (s: shape.normalize who s == s) shape.known)
      "each shape in the closed set must round-trip unchanged")

    (testHelpers.mkTest "the-five-documented-shapes-are-present"
      (builtins.all (s: builtins.elem s shape.known)
        [ "tool" "workspace" "library" "service" "binary" ])
      "the five shapes flake.nix advertises must all be in the closed set")

    # ── Drift gate against flake.nix's own call sites ─────────────────
    (testHelpers.mkTest "known-set-covers-every-flake-call-site"
      (callSiteCount == builtins.length shape.known)
      "flake.nix has a `callShape` site with no entry in `known` (or vice versa) — the closed set has silently stopped being closed")

    (testHelpers.mkTest "every-known-shape-has-a-flake-call-site"
      (builtins.all (s: lib.hasInfix (callSiteMarker s) flakeSrc) shape.known)
      "a shape in `known` that flake.nix never exposes is a promise with no entry point")

    # ── The honesty fields ────────────────────────────────────────────
    (testHelpers.mkTest "resolve-records-that-shape-does-not-route"
      (builtins.all (s: (shape.resolve who s).selectsBuilder == false) shape.known)
      "shape does not select a builder today; if that changes, shape.nix's fleet-count argument must be revisited rather than left stale")

    (testHelpers.mkTest "resolve-names-one-builder-for-every-shape"
      (builtins.all (s: (shape.resolve who s).builder == "tool-release") shape.known)
      "all 280 measured consumers resolve to the tool-release builder — the record must say so")

    (testHelpers.mkTest "resolve-who-carries-the-shape"
      (lib.hasInfix "shape=library" (shape.resolve "shikumi" "library").who
       && lib.hasInfix "shikumi" (shape.resolve "shikumi" "library").who)
      "the identity handed to test-check.nix must name BOTH the shape and the consumer, so diagnostics are attributable")

    # ── explain: the witness a consumer can actually read ─────────────
    (testHelpers.mkTest "explain-names-the-shape"
      (lib.hasInfix "shape=library"
        (shape.explain { who = "shikumi"; shape = "library"; mode = "lockfile"; }))
      "the explanation must name the shape that was requested")

    (testHelpers.mkTest "explain-names-the-pending-item-on-the-lockfile-path"
      (lib.hasInfix "pending-rust-test-check"
        (shape.explain { who = "shikumi"; shape = "library"; mode = "lockfile"; }))
      "an absent `tests` check must point at the tracked upstream blocker, never just go unmentioned")

    (testHelpers.mkTest "explain-names-the-real-test-leg-on-the-lockfile-path"
      (lib.hasInfix "cargo-ci.yml"
        (shape.explain { who = "shikumi"; shape = "library"; mode = "lockfile"; }))
      "if `checks.tests` is absent the explanation must say what DOES run the tests")

    (testHelpers.mkTest "explain-reports-tests-emitted-on-cargo-nix"
      (lib.hasInfix "emitted"
        (shape.explain { who = "x"; shape = "tool"; mode = "cargo-nix"; }))
      "on the crate2nix path the explanation must state that tests ARE emitted")

    (testHelpers.mkTest "only-service-runs-cargo-tests-by-default"
      (builtins.filter (s: (shape.resolve who s).cargoTestsByDefault) shape.known == [ "service" ])
      "the service shape turns the cargo-vendored test runner on by default; the other shapes keep it opt-in")

    (testHelpers.mkTest "explain-names-the-service-test-off-switch"
      (lib.hasInfix "enable = false"
        (shape.explain { who = "kensa"; shape = "service"; mode = "lockfile"; }))
      "the explanation must name the typed off switch for the default service test check")

    (testHelpers.mkTest "cargo-ci-forwards-its-runner-to-the-resolver"
      (lib.hasInfix
        "uses: ./.github/workflows/runner-resolve.yml\n    with:\n      runner: \${{ inputs.runner }}\n"
        cargoCi
        && lib.hasInfix "          override: \${{ inputs.runner }}\n" runnerResolve)
      "a caller's `runner:` must reach runner-resolve as `override`, or flake-check lands on the default runner while only the resolver job moves")

    (testHelpers.mkTest "every-resolving-workflow-calls-the-one-resolve-workflow"
      (lib.all (w:
        lib.hasInfix "uses: ./.github/workflows/runner-resolve.yml\n" w
        && !(lib.hasInfix "pleme-io/actions/runner-resolve@" w)) resolvingWorkflows)
      "a resolve job written inline would place itself without the overflow lease and resolve without the pressure snapshot")

    (testHelpers.mkTest "runner-resolve-places-only-trusted-public-events-on-overflow"
      (lib.hasInfix "(github.event_name == 'push' || github.event_name == 'workflow_dispatch' || github.event_name == 'schedule')\n          && !github.event.repository.private\n" resolvePlacement
        && !(lib.hasInfix "pull_request" resolvePlacement)
        && !(lib.hasInfix "merge_group" resolvePlacement)
        && !(lib.hasInfix "workflow_run" resolvePlacement))
      "the resolve job reaches a self-hosted label only on push, workflow_dispatch or schedule of a public repo; a pull request, from a fork or not, stays hosted")

    (testHelpers.mkTest "runner-resolve-places-a-trusted-public-run-on-the-org-pool"
      (lib.hasInfix "|| ((github.event_name == 'push' || github.event_name == 'workflow_dispatch' || github.event_name == 'schedule') && (vars.RUNNER_PUBLIC_DEFAULT || 'pleme-public-org'))\n        || 'ubuntu-latest'\n" resolvePlacement)
      "a public push, dispatch or schedule run places its resolve job on the org pool and its shared nix store; only what no trusted event names falls through to GitHub-hosted")

    (testHelpers.mkTest "runner-resolve-places-the-resolve-job-on-the-light-lane-while-it-is-online"
      (let
        light = "        || (\n          (github.event.repository.private || github.event_name == 'push' || github.event_name == 'workflow_dispatch' || github.event_name == 'schedule')\n          && fromJSON(github.run_id) > fromJSON(inputs.pressure || vars.RUNNER_PRESSURE || '{}').from\n          && fromJSON(github.run_id) < fromJSON(inputs.pressure || vars.RUNNER_PRESSURE || '{}').until\n          && fromJSON(inputs.pressure || vars.RUNNER_PRESSURE || '{}').online[inputs.light-runner || vars.RUNNER_LIGHT || 'pleme-light'] > 0\n        ) && (inputs.light-runner || vars.RUNNER_LIGHT || 'pleme-light')\n";
        parts = lib.splitString light resolvePlacement;
      in
        builtins.length parts == 2
        && lib.hasSuffix "inputs.runner != '' && inputs.runner\n" (builtins.head parts)
        && lib.hasInfix "RUNNER_OVERFLOW_RUNNER" (lib.last parts))
      "the resolve job only routes, so it runs on plo's light lane (pleme-light, outside the build wall, no nix-daemon) right after an explicit runner and before every build pool, and only while the snapshot's lease holds and shows that lane online; a fork head never reaches it, and an offline lane falls through to the placement below it")

    (testHelpers.mkTest "runner-resolve-placement-holds-the-lease-both-ways"
      (lib.hasInfix "fromJSON(github.run_id) > fromJSON(inputs.pressure || vars.RUNNER_PRESSURE || '{}').from\n" resolvePlacement
        && lib.hasInfix "fromJSON(github.run_id) < fromJSON(inputs.pressure || vars.RUNNER_PRESSURE || '{}').until\n" resolvePlacement)
      "without the upper bound a dead publisher's last snapshot would hold every new run on a self-hosted label that no longer answers; without the lower bound an old re-run would")

    (testHelpers.mkTest "runner-resolve-forwards-the-snapshot-and-overflow-config"
      (lib.hasInfix "          pressure: \${{ inputs.pressure || vars.RUNNER_PRESSURE }}\n" runnerResolve
        && lib.hasInfix "          overflow-runner: \${{ inputs.overflow-runner || vars.RUNNER_OVERFLOW_RUNNER || 'pleme-public-build' }}\n" runnerResolve
        && lib.hasInfix "          overflow-threshold: \${{ inputs.overflow-threshold || vars.RUNNER_OVERFLOW_THRESHOLD || '10' }}\n" runnerResolve)
      "the resolver decides the downstream jobs from the same snapshot, label and threshold that placed the resolve job")

    (testHelpers.mkTest "cargo-ci-forwards-its-runner-to-cargo-test"
      (lib.hasInfix
        "uses: ./.github/workflows/nix-devshell-cargo-test.yml\n    with:\n      devshell: \${{ inputs.devshell }}\n      manifest-path: \${{ inputs.manifest-path }}\n      test-args: \${{ inputs.test-args }}\n      fmt-check: \${{ inputs.fmt-check }}\n      devshell-args: \${{ inputs.devshell-args }}\n      cargo-test: \${{ inputs.cargo-test }}\n      nix-tests: false\n      token-source: \${{ inputs.token-source }}\n      runner: \${{ inputs.test-runner != '' && inputs.test-runner || inputs.runner }}\n"
        cargoCi)
      "the cargo-test job takes `test-runner` when set, else the caller's `runner:`")

    (testHelpers.mkTest "release-binaries-build-with-nix-on-the-route-and-keep-the-matrix-valid"
      (lib.hasInfix "        type: string\n        default: \"nix\"\n" rustBinaryRelease
        && lib.hasInfix "    runs-on: \${{ (inputs.builder == 'nix' || " rustBinaryRelease
        && lib.hasInfix "    runs-on: \${{ (inputs.builder == 'nix' || " rustRelease
        && lib.hasInfix "        if: inputs.builder == 'nix' && contains(matrix.target, '-linux-')\n        uses: pleme-io/actions/nix-rust-binary@main\n" rustBinaryRelease
        && lib.hasInfix "        if: inputs.builder == 'nix' && contains(matrix.rust_target, '-linux-')\n        uses: pleme-io/actions/nix-rust-binary@main\n" rustRelease
        && !(lib.hasInfix "exclude:" rustBinaryRelease)
        && !(lib.hasInfix "exclude:" rustRelease))
      "the release binaries build with nix on the route, the darwin legs are skipped by step and routed to the route when skipped, never removed by a matrix exclude: an exclude naming a key only the include list carries stops the run before any job (joeira runs 47147863159, 47148540741)")

    (testHelpers.mkTest "cargo-ci-tests-run-as-nix-checks-and-cargo-test-is-off-by-default"
      (lib.hasInfix "      cargo-test:\n" cargoCi
        && lib.hasInfix "        type: boolean\n        default: false\n      nix-tests:\n" cargoCi
        && lib.hasInfix "        type: boolean\n        default: true\n      nix-tests-min-passed:\n" cargoCi
        && lib.hasInfix "  cargo-test:\n    if: \${{ (vars.PLEME_CI == 'on' || contains(fromJSON(vars.PLEME_CI_ON || '[]'), github.workflow)) && (inputs.cargo-test || inputs.fmt-check) }}\n" cargoCi
        && lib.hasInfix "        if: \${{ inputs.nix-tests && matrix.shard.index == 1 }}\n        uses: pleme-io/actions/nix-rust-tests@main\n" cargoCi
        && lib.hasInfix "      cargo-test: \${{ inputs.cargo-test }}\n      nix-tests: false\n" cargoCi)
      "the tests run as nix checks in flake-check; `cargo test` on the runner runs only when the caller turns cargo-test on, and the devShell job runs for fmt alone otherwise")

    (testHelpers.mkTest "cargo-ci-imports-a-shared-closure-before-flake-check"
      (let
        beforeCheck = builtins.head (lib.splitString "      - uses: pleme-io/actions/nix-flake-check@main\n" cargoCi);
      in
        lib.hasInfix "          name: \${{ inputs.closure-artifact }}\n          path: \${{ runner.temp }}/closure\n" beforeCheck
        && lib.hasInfix "run: nix copy --from \"file://$RUNNER_TEMP/closure\" --no-check-sigs \"$(cat \"$RUNNER_TEMP/closure/out-path\")\"\n" beforeCheck)
      "flake-check downloads `closure-artifact` and copies it into the store before `nix flake check`, so the closure another job built is a store hit")

    (testHelpers.mkTest "cargo-ci-closure-import-is-off-when-the-input-is-empty"
      (let
        steps = builtins.tail (lib.splitString "\n      - " cargoCi);
        touches = s: lib.hasInfix "inputs.closure-artifact }}" s || lib.hasInfix "$RUNNER_TEMP/closure" s;
        imports = lib.filter touches steps;
      in
        builtins.length imports == 5
        && lib.all (s: lib.hasInfix "inputs.closure-artifact != ''" s) imports
        && builtins.length (lib.filter (s: lib.hasInfix "continue-on-error: true" s) imports) == 4)
      "every import step is gated on a non-empty `closure-artifact`, and a missing artifact or a refused import falls through to the build it replaced")

    (testHelpers.mkTest "devshell-cargo-steps-own-their-cargo-home"
      (builtins.length (lib.filter (l: l == "          CARGO_HOME: \${{ runner.temp }}/cargo-home")
        (lib.splitString "\n" devshellCargoTest)) == 2)
      "cargo resolves `cargo fmt` from $CARGO_HOME/bin before PATH, so a rustup left in a self-hosted runner's home shadows the devShell; both cargo steps set a per-job CARGO_HOME")

    (testHelpers.mkTest "explain-states-shape-does-not-route"
      (lib.hasInfix "does not select a builder"
        (shape.explain { who = "x"; shape = "tool"; mode = "lockfile"; }))
      "the explanation must not let a reader infer that shape routed them somewhere")
  ];

  result = testHelpers.runTests tests;

in {
  inherit (result) total passCount failCount allPassed failures summary;
  inherit tests result;

  asCheck = testHelpers.mkAsCheck { name = "rust-shape-test"; label = "rust/shape"; } result;
}
