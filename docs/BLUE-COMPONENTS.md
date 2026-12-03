# Blue components: one engine, one archetype per kind, one flow per kind

Operator goal, 2026-12-02. Recon and design, measured 2026-12-02 against
`origin/main` of each repository named here. This document is the plan.
Phase 2 is built (§8); the other phases are open.

## 1. The goal

Every blue build, check and release in pleme-io goes through reusable
components in substrate. repo-forge renders each bidama repository from them.
The fleet then mass-produces bidamas of three kinds:

| Kind | What it ships | Bluefile marker |
|---|---|---|
| `library` | blue packages under `bidamas/` | no `app(` and no `service(` row |
| `binary` | a blue program or CLI as a nix package and app | one or more `app(` rows |
| `service` | a blue service, its distroless image and its chart | a `service(` row |

The house rules hold for every component:

- Blue first. Nix is the only delivery path. The nix store is the one cache.
  No `cargo` and no `blue test` outside a derivation in a pipeline.
- Pipelines run on plo (`pleme-public-build`, `pleme-private`), queued, never
  on a GitHub-hosted runner.
- `main` is light (the `ship` tier). A version tag carries the heavy suite
  (the `assurance` tier). A scheduled job cuts a tag only when `main` moved.
  A version publishes only after its tag run is green
  (`blackmatter-pleme/docs/pleme-io-docs/ci-tiers.md`).
- Behaviour is configured off, never deleted. A duplicate is contracted to
  one owner. The owner keeps the behaviour.

## 2. What exists

### 2.1 blue (pleme-io/blue, `7d03519d`)

| Path | What it does |
|---|---|
| `nix/project.nix` (862 lines) | The project engine. It lowers `Bluefile` + `Bluefile.lock` to `packages`, `apps`, `checks` (with `checks.project` as the aggregate), images, services, VM checks and the ship/assurance split. `mkProjectOutputs` maps it over blue's systems. |
| `bidamas/mk-bidama.nix` (721 lines) | The bidama builders: `mkBidama`, `mkBluePath`, `mkBlueWithBidamas`, `mkBlueApp`, the gates. |
| `nix/image.nix`, `nix/service.nix`, `nix/bundle.nix`, `nix/vm-check.nix` | Image, service (chart render), appliance bundle and VM-check lowerings that the engine calls. |
| `nix/image-gate.b`, `nix/service-render.b`, `nix/test-beside.b`, `nix/chart-gate.b` | The blue programs the engine runs inside derivations. |
| `nix/check-tiers.nix`, `nix/ship-tier.json` | The ship/assurance tiers and the ship pool (`pleme-public-build`, suite on tag). Blue's own CI only. |
| `flake.nix` line 620 | `lib.project = engine.mkProjectOutputs { … }`: the door every bidama flake calls (`blue.lib.project { src = ./.; }`). |
| `gen/ci.b`, `gen/land.b` | Blue's own workflows, rendered from the tiers. Not reusable by other repos. |
| `gen/split.b` | The split tool: `consumers`, `declare`, `extract` (filter-repo, then render the `bidama-repo` archetype with repo-forge), `retire`. |

### 2.2 substrate (pleme-io/substrate, `9cfde5f`)

| Path | What it does |
|---|---|
| `lib/build/blue/default.nix` | `blueBuilders`: `bidamas`, `toolchain`, `project`, `vmCheck`, `commands`. The toolchain is a parameter. substrate has no input on blue. |
| `lib/build/blue/bidamas.nix` | A copy of blue's `bidamas/mk-bidama.nix`. Byte-identical today. |
| `lib/build/blue/project/{project,image,service,bundle,vm-check}.nix` | A copy of blue's engine, with blue's tree made a parameter (`tree`, `cargoLock`) and two additions: `extraChecks` and `gate`. |
| `lib/build/blue/toolchain.nix` + `toolchain/` | The blue toolchain module trio. Used by blue's flake and by the nix repo. |
| `lib/build/blue/commands.nix` | Command rows over a root or a lock's distribution. |
| `lib/build/scripting/blue-program-package.nix` | `mkBlueProgramPackage`: a name over blue's `mkBlueApp`, read from the consumer's `pkgs.blueLib`. |
| `lib/blue-service-helpers.nix` | A blue program as a launchd or systemd service on an interval. |
| `lib/tests/blue-{builders,project,toolchain}-test.nix` | The locks for the builders. |
| `.github/workflows/blue-*.yml` | The address of the flows below (see 2.4). |

### 2.3 repo-forge (pleme-io/repo-forge, `6c0fa24`)

| Path | What it does |
|---|---|
| `archetypes.lisp` `bidama-repo` | The archetype. It matches a `Bluefile` with `package("bidama-…")` and `packages("bidamas")`. |
| `archetypes.lisp` `blue-project` | A second archetype for a blue project. Eight bidama repos are catalogued under it. |
| `repo-forge-render/src/bidama_repo.rs` | Renders `ci.yml`, `.gitignore`, `.envrc`, `LICENSE`, `gen/heni-gate.b`, `gen/test-beside.b` (boilerplate) and `flake.nix`, `Bluefile`, `README.md` (hybrid). |
| `repo-forge-render/src/blue_project.rs` | Renders the same one-call `flake.nix` for `blue-project`. |
| `repo-forge-core/src/bidama.rs` | `BidamaSpec`: kanji, gloss, sources, recorded debt, tools, heni on or off. It has no kind field. |
| `repos.lisp` | 84 `bidama-*` rows: 76 `:bidama-repo`, 8 `:blue-project`. |
| `repo-forge check --catalog repos.lisp --kind bidama-repo` | The drift command. `migrate --kind bidama-repo --apply [--include-hybrid]` re-renders. |

### 2.4 flows (pleme-io/flows) and its substrate address

flows is the home of the reusable workflows. substrate holds a byte-identical
copy, held by `substrate-parity`, because every caller still names
`pleme-io/substrate/.github/workflows/…@main` (flows `README.md`, "Status").
This is a gated mirror, not drift.

| Workflow | What it does | Callers among bidamas |
|---|---|---|
| `blue-bidama.yml` | `runner-resolve`, then `nix-fleet` builds `checks.<system>.project`. | 75 |
| `blue-project.yml` | `blue-setup`, `blue-check`, `blue-reuse`, `blue-test`, `blue-shift`, `blue-build-plan`, then `nix-build` and `sui-cache-push`. | 0 |
| `blue-service-release.yml` | Bump, regen, chart publish, then dispatch the consumer's `flake-update`. | 0 |
| `blue-reuse.yml` | The reuse ratchet alone. | 0 |
| `auto-release.yml` | The polymorphic release. It has no blue repo type. | 0 |

### 2.5 actions (pleme-io/actions)

`blue-setup` (toolchain on PATH), `blue-check`, `blue-test`, `blue-shift`,
`blue-reuse`, `blue-build-plan`, `blue-service-release`. Each is an
`action.yml` over a `run.b`. Only `blue-project.yml` and
`blue-service-release.yml` call them.

### 2.6 forge-gen

forge-gen has no bidama or blue surface. It is not part of this design.

## 3. Duplication and divergence

| # | The same responsibility in two places | State |
|---|---|---|
| D1 | The project engine: blue `nix/project.nix` (+ image, service, bundle, vm-check) and substrate `lib/build/blue/project/` | Two live copies. They differ in tree parameterization and in `extraChecks` + `gate`, which only substrate has. Every bidama uses blue's copy through `blue.lib.project`. No flake uses substrate's `blueBuilders.project` (searched with `rg --no-ignore`). The D0 step "blue switches to this copy and deletes its own" did not happen. |
| D2 | The bidama builders: blue `bidamas/mk-bidama.nix` and substrate `lib/build/blue/bidamas.nix` | Byte-identical. Nothing ties them, so the next edit forks them. |
| D3 | Bidama CI: `blue-bidama.yml` (nix checks) and `blue-project.yml` (the `blue-*` actions plus nix) | Two CI shapes for one kind of repo. `blue-project.yml` runs `blue test` and `blue check` outside a derivation, which is a second cache. |
| D4 | The archetype: `bidama-repo` and `blue-project` both render the one-call flake (`bidama_repo.rs::flake`, `blue_project.rs::flake`) | Eight bidama repos sit under `blue-project`. Two of them (`bidama-chokkan`, `bidama-fuuin`) carry a `repo-forge.lisp` that says `:bidama-repo` while `repos.lisp` says `:blue-project`. |
| D5 | Extra checks: three bidama flakes write `checks = mapAttrs (… // { x = … })` by hand (`bidama-houshi`, `bidama-kurasuta`, `bidama-shiryou`) | substrate's engine has `extraChecks` for this. blue's engine does not, so they cannot use it. |
| D6 | Tiers: blue's own `nix/check-tiers.nix` + `ship-tier.json` + `gen/ci.b`, and the flows `nix-fleet.yml` inputs | Blue's own CI runs on plo with the suite on tags. Bidama CI does not get the same posture. |
| D7 | Workflows in flows and substrate | Gated mirror (`substrate-parity`). Not a defect. It ends at the flows cutover. |

## 4. The destination

### 4.1 One engine, owned by substrate

- `substrate.blueBuilders.project` is the only project engine. It takes the
  toolchain (`blue`) and blue's tree (`tree`) as parameters.
- blue's `flake.nix` builds `lib.project` from substrate's engine. blue's
  `nix/project.nix` and `bidamas/mk-bidama.nix` leave blue. The blue programs
  the engine runs (`image-gate.b`, `service-render.b`, `test-beside.b`) stay in
  blue and reach the engine through `tree`.
- `blue.lib.project { src = ./.; }` stays the door. A bidama keeps a one-call
  flake, and its blue pin chooses the toolchain. The engine behind the door is
  substrate's.
- The kind is not a flake argument. The engine reads the kind from the
  Bluefile rows (`app(`, `service(`). A new kind is a new row, not a new
  function.
- A repo adds its own checks through `extraChecks`, never by hand.

### 4.2 Per-platform outputs

- The engine emits `packages`, `apps` and `checks` for `x86_64-linux`,
  `aarch64-linux`, `x86_64-darwin` and `aarch64-darwin`. Measured:
  `nix flake show` on `bidama-angou` lists all four.
- CI builds the Linux systems on plo. `x86_64-linux` is the gate.
  `aarch64-linux` is an assurance-tier leg on the tag.
- Darwin is configured off in CI by the org variable `PLEME_DARWIN_CI` (unset
  is off). Darwin builds come from a Mac: `nix build .#checks.aarch64-darwin.project`
  in the repo, or the nix repo's `darwin-rebuild`, which builds every bidama
  it consumes through the blue overlay. The Mac's store holds the result. No
  Linux-to-Darwin cross build exists, and this plan adds none. `PLEME_DARWIN_CI=on`
  restores the darwin legs with no code change.

### 4.3 One archetype per kind in repo-forge

- `bidama-repo` gains a `:bidama-kind` field (`library`, `binary`,
  `service`), default `library`. It is one archetype with three variants, not
  three archetypes. The shared part stays shared.
- `:release` turns the cadence on or off for one row. The default is off for a
  `library` (so every row renders as before until phase 3 turns it on) and on
  for `binary` and `service`.
- Each variant renders the same one-call `flake.nix`, the `Bluefile` with its
  rows, `ci.yml` and `release.yml` for its kind, and the gates.
- `service` also renders `deploy/<name>/` (the chart that blue renders) and
  the service release caller.
- The eight `blue-project` bidama rows move to `bidama-repo`. `blue-project`
  stays for blue projects that are not bidamas.

### 4.4 One flow per kind in flows

| Flow | Trigger | What it runs |
|---|---|---|
| `blue-bidama.yml` (all kinds) | push to `main`, pull request | `checks.x86_64-linux.project` ship subset on `pleme-public-build` (public) or `pleme-private`. Never `ubuntu-latest`. |
| `blue-bidama.yml` (tag) | `v*` tag | The assurance tier: every check, both Linux systems, then the publish step for the kind. |
| `blue-bidama-release.yml` (new) | schedule (6 h) | Cut `v<next>` only when `main` moved since the last tag. Push it with the fleet App token, so the tag run starts. |
| `blue-service-release.yml` | the green tag run of a `service` | Chart publish and the consumer `flake-update` dispatch. It exists now with no caller. |

The publish is in `blue-bidama-release.yml`, not in the tag run: the caller
(`release.yml`) also triggers on `workflow_run` of `ci`, and the flow publishes
only when that run was a push of a tag (a push whose `head_branch` is not the
default branch) and concluded `success`. Every job runs on plo: its host mints
the fleet App token that makes the tag start a run, and sui is reachable there.

Publish per kind, after a green tag run only:

- `library`: the tag is the version. Push the closure to sui.
- `binary`: push the closure to sui. The tag is the version consumers pin.
- `service`: push the image through `mkHardenedImageSet` (0 CVEs), then
  `blue-service-release.yml`.

### 4.5 Actions

The flows call nix checks. They do not call `blue-test` or `blue-check` in
a bidama pipeline, because each check is already a flake check. The
`blue-*` actions stay for repos that are not blue projects (`blue-reuse` on
any repo) and for local adoption. `blue-project.yml` is configured off for
bidamas: its steps become flake checks of the engine, and the workflow stays
for non-bidama callers.

## 5. The per-bidama standard

A gate can evaluate each row. A repo conforms when every row is ✅.

| # | Row | How a gate reads it |
|---|---|---|
| S1 | The catalog row is `:kind :bidama-repo` with a `:bidama-kind`, and the repo's `repo-forge.lisp` agrees | parse both, compare |
| S2 | Zero drift, boilerplate and hybrid | `repo-forge check --catalog repos.lisp --only <repo>` exits 0 |
| S3 | `flake.nix` is the one-call shape; extra checks go through `extraChecks` | string equality with the render |
| S4 | `flake.lock` and `Bluefile.lock` are committed and fresh | `blue bluefile --confirm` offline; `nix flake metadata` |
| S5 | The blue pin is no older than the last blue tag before the bidama's last tag | flake.lock `nodes.blue.locked` against blue's tags |
| S6 | `ci.yml` calls `blue-bidama.yml@main` and nothing else | the render (S2) |
| S7 | Every job of the last run ran on a plo label | `actions/runs/<id>/jobs` `.labels` |
| S8 | A tag exists for the last release cadence when `main` moved | `git tag` against `main` |
| S9 | The last run on `main` HEAD is green | `actions/runs?branch=main` head_sha = HEAD, conclusion success |
| S10 | `nix flake show` lists the four systems | the flake |
| S11 | `service` only: chart, hardened image, service release caller | the render plus the image gate |
| S12 | heni and test-beside are on, or configured off in the spec (`:heni #f`), never deleted | the spec plus the Bluefile `check(` rows |

## 6. Fleet state against the standard

84 `pleme-io/bidama-*` repositories, all public. One is archived
(`bidama-todokede`). Measured 2026-12-02. GitHub quota was over 3,600 at the
end of the run.

| Measure | Count |
|---|---|
| Kind: library | 82 |
| Kind: binary (`app(` rows) | 2 (`bidama-houshi`, `bidama-sendan`) |
| Kind: service | 0 |
| S1 catalog `bidama-repo` | 76 ✅, 8 under `blue-project` ❌ |
| S2 render clean (of 76) | 2 ✅, 68 hybrid drift only ⚠️, 6 boilerplate drift ❌ |
| S3 one-call flake | 81 ✅, 3 hand-written ❌ |
| S4 flake.lock committed | 81 ✅, 3 none ❌ (`rigaku`, `sendan`, `todokede`) |
| Blue pin | 79 on 2026-12-01 or later, 2 on 2026-11-11 (`houshi`, `hyouji`), 3 none. None on blue main `7d03519d` |
| S6 calls `blue-bidama.yml` | 75 ✅, 7 call `nix-fleet` directly ❌, 2 have no workflow ❌ |
| S7 jobs on plo | 0 ❌. `blue-bidama.yml` passes no runner, and `runner-resolve` gives a public caller `ubuntu-latest`. Every job of `bidama-angou`'s last run ran on `ubuntu-latest` |
| S8 tags | 0 of 84 have any tag ❌. No bidama has a release flow |
| S9 main green | 80 ✅, 2 red ❌ (`yomi`: test-beside; `shiryou`: catalog freshness), 2 no run (`rigaku`, `todokede`) |
| S10 four systems | ✅ on the sample (`bidama-angou`) |

The 68 hybrid drifts are cosmetic. The current render adds a "Regenerate"
section to `README.md` and drops one trailing blank line from `Bluefile`.
The six boilerplate drifts are `gen/test-beside.b` (`eigyou`, `settei`,
`ukai`), `gen/heni-gate.b` missing (`koubou`, `zenbu`), and `bidama-kurasuta`,
which drifts on `ci.yml`, `flake.nix`, `Bluefile` and `README.md`. The repo-forge
in the profile and a build of repo-forge `6c0fa24` give the same result.

## 7. Phased plan

Each phase ends green. Each phase is configured, never deleted.

1. **Contract the duplicates.**
   - D1, D2: move `extraChecks` and `gate` into the substrate engine's lock, then
     make blue's `lib.project` call `substrate.blueBuilders.project` with
     `tree = ./.`. Hold every `checks.project` drvPath of blue and of three
     sample bidamas identical before and after. Then remove blue's copies.
   - D5: the three hand-written flakes use `extraChecks`.
   - D4: move the eight `blue-project` bidama rows to `bidama-repo`. Fix the
     two disagreeing specs.
   - D3: `blue-project.yml` stays for non-bidama callers. Its blue steps
     become engine checks.
2. **Build the components.**
   - repo-forge: `:bidama-kind` on `BidamaSpec`, the variant renders, and the
     release caller. Lock: an all-variants matrix test that fails when a kind
     has no render.
   - flows: `blue-bidama.yml` gains the tag trigger, the plo runner default
     (`pleme-public-build` for a public caller), and the per-kind publish.
     `blue-bidama-release.yml` is the cadence tagger. Each gets its
     `.cases.tsv` lock. substrate's mirror follows through `substrate-parity`.
3. **Re-render and land the fleet in batches.** `repo-forge migrate
   --catalog repos.lisp --kind bidama-repo --apply --merge-hybrid` (never
   `--include-hybrid`, which overwrites a Hybrid file whole), then
   `nix flake update blue`, then land. Batches of about ten, leaves first, in
   `gen/split.b`'s batch order. A batch is done when S1 to S12 hold for each
   repo and its tag run is green. Fix `yomi` and `shiryou` in the first batch.
   Two rules hold for every re-render (operator, 2026-12-02):
   - **A render never stomps hand-written code.** It rewrites only the files
     repo-forge classifies as Boilerplate. A Hybrid file merges and keeps every
     hand-written section (`--merge-hybrid`: whitespace drift takes the
     render; a `Bluefile` or `*.md` keeps every line the render lacks; any
     other Hybrid that differs, and a `Bluefile` row that redefines a rendered
     row, is kept and named). Source (`bidamas/**/*.b`, tests, fixtures, the
     repo's own docs) is Authored and never written. Lock: repo-forge
     `merge_hybrid_rewrites_boilerplate_and_never_drops_hand_written_content`.
   - **Classify every difference before it is touched.** (a) Cosmetic drift:
     the render wins. (b) The repo carries something the template lacks (an
     extra check, a flake output, a README section, a workflow input): that is
     a template gap. Lift it into the archetype or the engine as a typed
     option (for example `extraChecks`) so the render reproduces it. Never
     drop it. Each batch report lists every file the render changes with its
     class and shows that no (b) content is lost.
4. **Seal.** A fleet gate (repo-forge `check --kind bidama-repo` plus the S7 to
   S9 reads) runs on a schedule and fails on any non-conforming bidama.

## 8. Phase 2, built (2026-12-02)

| Piece | Where | Lock |
|---|---|---|
| `:bidama-kind`, `:apps`, `:services`, `:release` on `BidamaSpec`; the per-kind render (binary: `app(` rows and Run; service: `service(` rows and Deploy; a releasing row: `ci.yml` with the `v*` trigger and `release.yml`) | repo-forge `c4c34b4` | `every_kind_has_its_render_case` over `BidamaKind::ALL`; the kind matches have no wildcard, so a kind without its case does not compile. A library row renders byte-identical: `check --kind bidama-repo` NDJSON equal to `6c0fa24` |
| `migrate --merge-hybrid` | repo-forge `4b906e4` | the fixture test in §7 phase 3 |
| `bidama-houshi`, `bidama-sendan` carry `:bidama-kind binary` and their `app(` rows. Their `:kind` stays `:blue-project` until phase 1 (D4) | repo-forge `repos.lisp` | parse tests |
| `blue-bidama.yml`: `placement`, `plo-runner`, ship tier on branches, heavy tier (`tag-checks`, sui push, `tag-aarch64-linux` off) on a `v*` tag | flows + substrate mirror | `blue-bidama.cases.tsv` |
| `blue-bidama-release.yml`: the cadence tagger (`next-tag` with `source-paths: .`, `git-commit-tag` tag-only, `git-push-with-token` with the host App token) and the per-kind publish on a green tag `workflow_run` | flows + substrate mirror | `blue-bidama-release.cases.tsv` |

`placement` defaults to `overflow`: runner-resolve's trusted path with a
threshold of 0, so a trusted run lands on `pleme-public-build` whenever a
runner registered to that repository is idle, and on a hosted runner
otherwise. A pull request never moves. No bidama repository can reach a plo
runner today, so behaviour is unchanged until §9 lands; then the org variable
`BLUE_BIDAMA_PLACEMENT=pinned` puts every trusted run on plo, queued, with no
workflow change. The service publish has no image push yet: the image goes
through `mkHardenedImageSet` when the first service bidama exists.

## 9. The plo pool a bidama repository can use (the next nix change)

**Per-repository registration, just in time.** Not an organization pool.

- The world fact: `pleme.nixos.githubRunners` records that on the Free plan a
  public repository reaches only a runner registered to that repository
  (`pressure.repos`: idle is keyed by repository). `pleme-public-build` today
  is two repository-scoped pools, `pleme-io/blue` and
  `pleme-io/pangea-operator`. An organization pool is out of reach for public
  callers, and where it is in reach it would also take a fork's pull request
  of any public repository.
- 84 bidama repositories with standing runners is 84 or more idle units. So
  the pool is just in time: a dispatcher on plo watches queued jobs with
  label `pleme-public-build` in the bidama repositories (the catalog's
  public `:bidama-repo` rows, read from repo-forge `repos.lisp`), mints a
  runner registered to that one repository through the fleet App
  (`POST /repos/{repo}/actions/runners/generate-jitconfig`), runs one job and
  exits. The shape exists: `ryn-private` is a just-in-time pool of one job per
  pod registered to one repository.
- Trust stays in the workflow: `blue-bidama.yml` never places a pull request
  on plo, and each repository's fork pull request policy stays
  `all_external_contributors`.
- With no idle runners the overflow tier never fires, so the change sets
  `BLUE_BIDAMA_PLACEMENT=pinned` when the dispatcher lands.
