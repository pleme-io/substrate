---
kind: explanation
checked: 2026-12-09
---

# The Go module engine (`substrate.lib.goModule.project`)

```mermaid
flowchart LR
  spec["module.yaml<br/>(authored)"] -->|evaluator| lock["module.lock.json<br/>(schema 1)"]
  lock -->|module-lock.nix<br/>closed keys| engine["module-project.nix"]
  engine --> pk["packages.*"]
  engine --> ck["checks.* + checks.project"]
  engine --> pm["postMerge.* / release.*"]
  engine --> ds["devShells.default"]
```

A Go module repo builds and gates from one evaluated lock file. Its whole
flake body is:

```nix
outputs = { substrate, ... }: substrate.lib.goModule.project { src = ./.; };
```

| | |
|---|---|
| Engine | [`lib/build/go/module-project.nix`](../../lib/build/go/module-project.nix) |
| Lock contract | [`lib/build/go/module-lock.nix`](../../lib/build/go/module-lock.nix) |
| Vulnerability DB pin | [`lib/build/go/go-vulndb-pin.json`](../../lib/build/go/go-vulndb-pin.json), laid out by [`vulndb.nix`](../../lib/build/go/vulndb.nix) |
| Proof | `checks.<system>.go-module-project`, `checks.x86_64-linux.eval-suite-build-go-module-lock`, `checks.x86_64-linux.go-module-integration-stores` |
| Model | blue's `blue.lib.project` (a Bluefile.lock lowered to outputs) |

## Arguments

| Arg | Default | Meaning |
|---|---|---|
| `src` | required | the module root (a path) |
| `lockFile` | `"module.lock.json"` | the lock, relative to `src` |
| `spec` | `"module.yaml"` | the authored spec `spec_b3` hashes |
| `vulnDb` | the pinned snapshot | an offline vuln.go.dev layout |
| `goToolchain` | `substrate.goToolchains.<system>.stable` | the compiler every gate uses |
| `systems` | the four fleet systems | |
| `extraDevPackages` | `[ ]` | added to `devShells.default` |
| `privateModules` | `{ }` | private-module settings (`docs/go/private-modules.md`) for the vendor tree, every binary, the library check and the image; `apps.go-private-lock` writes the lock |
| (app) | | `apps.go-vendor-hash` vendors a copy of the module and writes the spec's `vendor_hash` (`-check` exits 1 when stale, writes nothing); then re-run the lock evaluator |
| `binaryArgs` | `{ }` | extra `mkGoTool` arguments for every binary (`versionLdflags`, `extraAttrs`, `description`); name, source, version and vendor hash stay the lock's |
| `imageArgs` | `{ }` | extra `mkHardenedGoImage` arguments (`labels`, `versionPath`, `ports`, `env`); name and source stay the lock's |
| `gateLowerings` | `{ }` | path gates the caller lowers: `{ <gate> = "<command>"; }` or a function of the system; each runs as `checks.gate-<gate>` in the module's work tree; a lowered `coverage_ratchet` replaces the engine's floor check; only path gates take a lowering |
| `integration` | `null` | an integration suite: `{ tags ? [ "integration" ]; dir ? "."; pkgs ? p: [ ]; env ? { }; unfree ? [ ]; }` becomes `checks.integration`, `go test -tags <tags> -count=1 -v <dir>/...` in the module's work tree with `pkgs` on `PATH`; `p` is nixpkgs plus `substrate.overlays.packages` (`p.rustfs`); `unfree` names the unfree packages allowed (`surrealdb`); tests start their own servers on ephemeral ports under `$TMPDIR`; a suite with no test file under its tags fails; the log is `go-test.log` in the check's output |

`substrate.lib.goModule.projectFor { system; src; ... }` returns one system's
outputs plus `lock` and `report`, for tests and composition.

## The lock contract (schema 1)

Every key is required. An unknown key, at the top level or inside `gates`,
`image` or any row, stops evaluation with a message naming the key and the
keys the schema allows. All problems are listed at once.

| Key | Type | Lowers to / checked by |
|---|---|---|
| `schema` | `1` | another value is refused |
| `spec_b3`, `gosum_b3` | 64 hex (blake3) | `checks.lock-fresh` (absent `go.sum` hashes as empty) |
| `name` | `[a-z0-9][a-z0-9._-]*` | derivation names |
| `module`, `go` | path, `1.N.P` | `checks.lock-fresh` against `go.mod` |
| `version` | semver, no `v` | package versions, image tag |
| `kind` | `library` \| `package` \| `tool` \| `cli` \| `action` \| `service` | `packages.default`: the build check with tests for `library` and `package` (no binaries allowed), or all binaries for the rest (at least one required) |
| `vendor_hash` | SRI or `null` | the vendor FOD; `null` exactly when `needs` is empty |
| `needs[]` | `{module, version}` | `checks.lock-fresh` against `go.mod`'s direct requires; `// indirect` rows are not needs |
| `binaries[]` | `{name, path: ./...}` | `packages.<name>`; `tool`/`service` need one |
| `generate[]` | `{name, out, program, inputs}` | `packages.generated-<name>`, `checks.generated-<name>-fresh` |
| `checks[]` | `{name, program, stage}` | `push`/`ci`: `checks.<name>`; `post_merge`: `postMerge.<name>`; `release`: `release.<name>` |
| `gates` | the 8 keys below | the gate checks |
| `image` | `null` \| `{name, binary}` | Linux: `packages.image-<name>` (hardened), `checks.image-<name>` |
| `skips[]` | `{gate, why}` | the gate is removed and reported `skipped` |

A `program` is a `./` package path (`go run`) or a nixpkgs attribute path. A
generate program runs in a copy of the module that holds `go.mod`, `go.sum`,
every `.go` file and its `inputs`, and writes `$GEN_OUT` (the `out` path).

## Gates

| Gate | Lock value | Check |
|---|---|---|
| `lock-fresh` | always | blake3 of spec and `go.sum`; `go.mod` module, go and requires |
| `form` | always | `gofumpt -l`, `goimports -l` print nothing |
| `vet` | always | `go vet ./...` |
| `test` | bool | `go test ./... -shuffle=on -count=1`; fails on a module with no `_test.go` |
| `race` | bool | adds `-race` to `test` |
| `coverage_ratchet` | path or null | total coverage of `test` must be at least the number in the file |
| `vuln` | bool | `govulncheck` against `vulnDb`, strict |
| `lint` | path or null | `golangci-lint run --config <path>` (built with the pinned Go) |
| `mutation`, `reuse_ratchet`, `catalog` | path or null | no lowering yet: a non-null value is refused unless skipped |

Every gate runs inside a nix build with `GOPROXY=off` and the vendor
directory. `checks.project` links every pre-merge check, so CI builds one
name. `packages.project-report` is JSON listing every gate with its state
(`on`, `off`, `skipped` and the reason), its check and its lock value.

## What the evaluator guarantees

- Writes every key; `go`, `module` and `needs` equal `go.mod`; `gosum_b3` is
  the blake3 of `go.sum` (of empty input when there is none); `spec_b3` is the
  blake3 of the spec file.
- `vendor_hash` is the `buildGoModule` vendor hash of the module, `null` iff
  `needs` is empty.
- Paths are relative to the module root, without `..`.
- Row names avoid the engine's names (`default`, `project-report`,
  `lock-fresh`, `form`, `vet`, `test`, `lint`, `vuln`, `project`, `image-*`,
  `generated-*`).
