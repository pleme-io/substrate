---
kind: howto
lists: lib/build/*/
watches: lib/types/assertions.nix, lib/build/blue/spec-check.nix
checked: 2027-01-02
seal: ea12826f9246
---

# Adding a New Builder

Step-by-step guide for adding a new language or build pattern to substrate.

---

## 1. Create the Builder File

Place the new builder in the appropriate language directory under `lib/build/`:

```
lib/build/{lang}/{pattern}.nix
```

If the language directory does not exist yet, create it:

```bash
mkdir -p lib/build/{lang}
```

### Builder file structure

Every builder follows the same pattern -- a function that accepts dependencies
and returns a function or attribute set:

```nix
# lib/build/{lang}/{pattern}.nix
#
# {Lang} {Pattern} Builder
# Description of what this builder does.
#
# Usage:
#   result = mk{Lang}{Pattern} pkgs { pname = "..."; ... };
{
  pkgs,
  ...
}:
{
  # Public API
  mk{Lang}{Pattern} = {
    pname,
    version ? "0.0.0",
    src,
    ...
  }: pkgs.stdenv.mkDerivation {
    inherit pname version src;
    # ...
  };

  # Optional overlay factory
  mk{Lang}{Pattern}Overlay = mk{Lang}{Pattern}: final: prev: {
    ${pname} = mk{Lang}{Pattern} final { inherit pname version src; };
  };
}
```

### The spec check

A repository with `spec/check.b` and `spec/shiyou` gets `checks.<system>.spec` from its builder, with nothing to declare.

| The builder makes its outputs with | Do |
|---|---|
| `lib/util/flake-wrapper.nix` | pass `src` to `mkFlakeOutputs` |
| anything else | wrap one system's outputs in `withSpec { pkgs; system; src; }` of `lib/build/blue/spec-check.nix`, or add `checksFor` to its `checks` |

A repository without `spec/` is left as it was. The proof is `checks.x86_64-linux.spec-check`.

The same words add `checks.<system>.roadmap` to a repository with a road, `roadmap/NAME.b`. It asks `shinchoku road check` for the laws of a road, and that each road has its page `NAME.md` and a link in `roadmap/README.md`. What a proof says now is read from live sources, so the check does not judge it.

Three more come the same way, each from what the repository holds:

| It holds | Check | Asks |
|---|---|---|
| `philosophy/NAME.b` | `philosophy` | the laws of a belief, and that the spec and the road serve one |
| `cases/NAME.b` | `cases` | that the judge of a case passes the right answer and refuses the wrong one |
| `docs/pages.baseline` or `pages.baseline` | `pages` | that no page watches code that moved, and that no more is owed than the ledger allows on the day of the commit |

The day is `self.lastModifiedDate`. A builder that gets a path instead of `self` has no day, and then only what depends on the day is not judged; the line of the check says so.

### Naming conventions

| Pattern type | File name | Export name |
|-------------|-----------|-------------|
| Overlay | `overlay.nix` | `mk{Lang}Overlay` |
| CLI tool | `tool.nix` | `mk{Lang}Tool` |
| Library | `library.nix` | `mk{Lang}Library` |
| Service | `service.nix` | `mk{Lang}Service` |
| Flake wrapper | `{pattern}-flake.nix` | `{lang}{Pattern}FlakeBuilder` |
| Docker image | `docker.nix` | `mk{Lang}DockerImage` |
| Dev shell | `devenv.nix` | `mk{Lang}DevShell` |

---

## 2. Add to Root `default.nix`

Export the new builder from `lib/default.nix`. Follow the existing section
pattern with a header comment block:

```nix
# ============================================================================
# {LANG} {PATTERN} BUILDER (from {lang}-{pattern}.nix)
# ============================================================================
# Description of what the builder does.
#
# Usage:
#   result = substrateLib.mk{Lang}{Pattern} { ... };
inherit ((import ./{lang}-{pattern}.nix)) mk{Lang}{Pattern};
```

If the builder needs `pkgs` or other module-level dependencies, import it
in the `let` block at the top of `default.nix` and inherit from the module:

```nix
# In the let block:
{lang}{Pattern}Module = import ./{lang}-{pattern}.nix { inherit pkgs; };

# In the rec block:
inherit ({lang}{Pattern}Module) mk{Lang}{Pattern};
```

For standalone import paths (builders that consumers import directly),
also expose the file path:

```nix
{lang}{Pattern}Builder = ./{lang}-{pattern}.nix;
```

---

## 3. Create Backward-Compat Shim (if applicable)

If the builder replaces an existing file at the old flat path, create a
two-line shim at the old location:

```nix
# lib/{lang}-{pattern}.nix
# Shim -- moved to build/{lang}/{pattern}.nix
import ./build/{lang}/{pattern}.nix
```

**Rules:**
- The shim is exactly two lines: comment + import
- The comment format is: `# Shim -- moved to {new-path}`
- Never remove a shim -- external consumers depend on the old paths
- The shim forwards all arguments transparently (Nix import is lazy)

If this is a brand-new builder with no predecessor, no shim is needed.

---

## 4. Add Devenv Module (optional)

If the language needs a development environment module, create it in
`lib/devenv/`:

```nix
# lib/devenv/{lang}.nix
{ pkgs, lib, config, ... }:
{
  # devenv module options and config
  packages = with pkgs; [ ... ];
  languages.{lang}.enable = true;
}
```

And register it in the `devenvModulePaths` attrset in `default.nix`:

```nix
devenvModulePaths = {
  # ... existing entries ...
  {lang} = ./devenv/{lang}.nix;
};
```

Also add it to the `devenvModules` in `flake.nix`:

```nix
devenvModules = {
  # ... existing entries ...
  {lang} = ./lib/devenv/{lang}.nix;
};
```

---

## 5. Add Overlay (if applicable)

If the language needs a custom toolchain overlay, create `lib/build/{lang}/overlay.nix`:

```nix
# lib/build/{lang}/overlay.nix
{
  mk{Lang}Overlay = { version ? "X.Y.Z", ... }: final: prev: {
    {lang}Toolchain = ...;
  };
}
```

Export it from `default.nix`:

```nix
{lang}OverlayModule = import ./{lang}-overlay.nix;
inherit ({lang}OverlayModule) mk{Lang}Overlay;
{lang}Overlay = ./{lang}-overlay.nix;
```

---

## 6. Add Flake Wrapper (optional)

For patterns used by many repos, create a zero-boilerplate flake wrapper:

```nix
# lib/build/{lang}/{pattern}-flake.nix
{
  nixpkgs,
  substrate ? null,
  ...
}:
{
  self,
  name,
  ...
}: let
  systems = (import ../../systems.nix).all;
  eachSystem = f: nixpkgs.lib.genAttrs systems f;
in {
  packages = eachSystem (system: let
    pkgs = import nixpkgs { inherit system; };
    builder = import ./{pattern}.nix { inherit pkgs; };
  in {
    default = builder.mk{Lang}{Pattern} { inherit name; src = self; };
  });

  devShells = eachSystem (system: let
    pkgs = import nixpkgs { inherit system; };
  in {
    default = pkgs.mkShellNoCC { ... };
  });
}
```

Expose from `default.nix` and `flake.nix`:

```nix
# default.nix:
{lang}{Pattern}FlakeBuilder = ./{lang}-{pattern}-flake.nix;

# flake.nix:
{lang}{Pattern}FlakeBuilder = ./lib/{lang}-{pattern}-flake.nix;
```

---

## 7. Update Documentation

1. Add a new directory to [module-hierarchy](module-hierarchy.md) and to the list below; the
   check `pages` is red until it is named
2. Add it to the dependency graph in [architecture](architecture.md)
3. Add a row to the right table of [exports](exports.md)
4. If it is an infra pattern, update `docs/security.md` with required constraints

---

## 8. Test

Verify the builder works by creating a minimal consumer flake:

```nix
{
  inputs = {
    nixpkgs.url = "github:nixos/nixpkgs?ref=nixos-unstable";
    substrate.url = "path:/path/to/substrate";
  };

  outputs = { nixpkgs, substrate, ... }: let
    system = "aarch64-darwin";
    substrateLib = substrate.lib.${system};
  in {
    packages.${system}.default = substrateLib.mk{Lang}{Pattern} {
      pname = "test-builder";
      src = ./.;
    };
  };
}
```

Run `nix build` to verify it evaluates and builds correctly.

---

## Checklist

- [ ] Created `lib/build/{lang}/{pattern}.nix`
- [ ] Exported from `lib/default.nix` (with header comment and usage example)
- [ ] Created backward-compat shim (if replacing old path)
- [ ] Added standalone import path as `*Builder` attribute (if applicable)
- [ ] Added devenv module (if applicable)
- [ ] Added overlay (if applicable)
- [ ] Added flake wrapper (if applicable)
- [ ] Updated `docs/exports.md`, `docs/architecture.md` and, for a new directory, `docs/module-hierarchy.md`
- [ ] Tested with a minimal consumer flake
- [ ] Cross-reference rules respected (no cycles in import DAG)
- [ ] **Type assertions added** — import `../../types/assertions.nix` and add `check.all [...]` validating all parameters (nonEmptyStr for names, architecture for arch, namedPorts for ports, etc.)
- [ ] **BuildResult contract** — return shape includes `{ packages, devShells, apps }` (even if some are `{}`)
- [ ] For complex builders: create `{pattern}-module.nix` (typed options) + `{pattern}-typed.nix` (module-validated wrapper)

---

## Existing Languages

`lib/build/` holds one directory for each language or package kind. Read the nearest one
before you write; the builders of each are in [exports](exports.md).

- [`ansible`](../lib/build/ansible)
- [`blue`](../lib/build/blue)
- [`bundler`](../lib/build/bundler)
- [`darwin`](../lib/build/darwin)
- [`docker`](../lib/build/docker)
- [`dotnet`](../lib/build/dotnet)
- [`estante`](../lib/build/estante)
- [`go`](../lib/build/go)
- [`gomod`](../lib/build/gomod)
- [`helm`](../lib/build/helm)
- [`java`](../lib/build/java)
- [`nix`](../lib/build/nix)
- [`nixos`](../lib/build/nixos)
- [`npm`](../lib/build/npm)
- [`oci`](../lib/build/oci)
- [`pip`](../lib/build/pip)
- [`poetry`](../lib/build/poetry)
- [`python`](../lib/build/python)
- [`ruby`](../lib/build/ruby)
- [`rust`](../lib/build/rust)
- [`scripting`](../lib/build/scripting)
- [`shared`](../lib/build/shared)
- [`swift`](../lib/build/swift)
- [`tatara`](../lib/build/tatara)
- [`tests`](../lib/build/tests)
- [`typescript`](../lib/build/typescript)
- [`wasm`](../lib/build/wasm)
- [`web`](../lib/build/web)
- [`zig`](../lib/build/zig)
