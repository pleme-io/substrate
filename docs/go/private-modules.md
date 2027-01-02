---
kind: howto
watches: lib/build/go/private-modules.nix
checked: 2027-01-02
seal: aabbf7da0dd8
---

# Private Go modules

A Go repo that imports a private module builds like any other. The builder
reads `go.sum`, fetches each private module at its pinned commit, checks it
against the `h1:` hash in `go.sum`, and serves it to `go` from a local proxy.
No `vendor/`, no `replace`, no token in a derivation.

```mermaid
flowchart LR
  sum[go.sum<br/>module, version, h1] --> plan
  lock[go.private.lock.json<br/>full rev, narHash] --> plan
  plan[private-modules.nix<br/>plan] --> fetch[builtins.fetchTree github<br/>nix access-tokens]
  fetch --> mod[gomod-&lt;module&gt;-&lt;version&gt;<br/>zip + .mod + .info<br/>h1 checked]
  mod --> proxy[go-private-modules-proxy<br/>file:// GOPROXY]
  proxy --> fod[goModules FOD<br/>vendorHash]
  public[proxy.golang.org] --> fod
  fod --> bin[binary, offline build]
```

| | |
|---|---|
| Consumer writes | nothing new in `flake.nix`; one generated lock file |
| Lock command | `nix run .#go-private-lock` (or `nix run github:pleme-io/substrate#go-private-lock`) |
| Credential | the evaluating nix's `access-tokens` (sops-rendered on every node) |
| Integrity | `go.sum` `h1:` per module, checked in its own derivation, then again by `go` |
| Public-only repo | unchanged derivation (locked by `checks.go-private-modules`) |

## One case: tundra-authconfig-operator

`go.mod` requires `github.com/pleme-io/tundra-auth-provider
v0.0.0-20260720015034-7b16c0246fb5`. The repo is private and untagged, so
`proxy.golang.org` cannot serve it, and a sandboxed `go mod vendor` has no
credential.

| | before | after |
|---|---|---|
| `go.mod` | `replace … => ../tundra-auth-provider` | pseudo-versions only |
| `vendor/` | needed, or the build fails | none |
| `nix build .#packages.x86_64-linux.default` | ❌ `could not read Username for 'https://github.com'` | ✅ 11 private modules, each h1-checked |
| token in any `.drv` or private store path | — | ✅ 0 hits across 1038 derivations |

## Why a lock file

Nix fetches in pure evaluation only by a full 40-hex commit. A pseudo-version
carries 12 hex digits and a tag carries a name, so neither is enough. The lock
holds the one fact `go.sum` cannot: the full `rev` (plus `narHash`). It is
written by its own command and never by hand.

```json
{
  "schema": 1,
  "modules": {
    "github.com/pleme-io/tundra-auth-provider@v0.0.0-20260720015034-7b16c0246fb5": {
      "dir": "",
      "lastModified": 1784512234,
      "source": { "type": "github", "owner": "pleme-io", "repo": "tundra-auth-provider",
                  "rev": "7b16c0246fb515d94129a992cf61743f4e88cbe2", "narHash": "sha256-…" }
    }
  }
}
```

A `go.sum` module that matches the patterns and is missing from the lock stops
evaluation with the command to run. A repo with no lock file takes the public
path unchanged.

## Configuration

Every Go builder takes `privateModules` (mkGoTool, the tool/library flake
wrappers, `mkGoLibraryCheck`, `mkGoGrpcService`, `mkGoServiceImage`,
`mkGoServiceFlake`):

| key | default | effect |
|---|---|---|
| `enable` | `true` | `false` renders the public path |
| `patterns` | `[ "github.com/pleme-io/*" ]` | GOPRIVATE-style globs, matched by path-element prefix |
| `lockFile` | `"go.private.lock.json"` | relative to the module root |
| `fetchSource` | `null` | a function `{ module, version, entry, … } -> path` that replaces `fetchTree` |
| `transport` | `"github"` | `"github"` locks a GitHub tarball (needs a token that reads the repo); `"ssh"` locks a git checkout over `ssh://git@github.com/<owner>/<repo>` by tag, for hosts whose token cannot read the owner; a pseudo-version is refused under `ssh` |

<details><summary>Rules the module zip follows</summary>

The per-module derivation builds the zip with the toolchain's own
`golang.org/x/mod/zip` (from `cmd/vendor`), the code `go` uses:

- the module directory is the repo subdirectory named by the module path; a
  `/vN` suffix is a subdirectory only when `vN/go.mod` exists;
- nested modules, `vendor/` packages and non-regular files are left out;
- a module in a subdirectory with no `LICENSE` gets the repo root `LICENSE`;
- the `go.mod` hash covers the file named `go.mod`, the zip hash covers
  `module@version/…`.

GitHub tarballs apply `.gitattributes` `export-ignore`; `go` does not. A repo
that uses it fails the h1 check loudly rather than building wrong bytes.

</details>

## Limits

- ⚠️ Only `github.com` hosts are fetched. Another host is refused at lock time.
- ⚠️ `vendorHash` still pins the whole closure; a module bump moves it.
- ➖ A `src` that is a derivation (`fetchFromGitHub`) is not probed, so the
  public path applies.

Related: [go-toolchain.md](go-toolchain.md) ·
[go-software-delivery-standard.md](go-software-delivery-standard.md) (BUILD-PRIV-01) ·
`lib/build/go/private-modules.nix` · `lib/build/go/tests/private-modules-test.nix`
