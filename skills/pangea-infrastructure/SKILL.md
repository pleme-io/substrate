---
name: pangea-infrastructure
description: Security-first infrastructure patterns -- typed Pangea resources, architecture composition, test pyramid, gated workspaces
metadata:
  version: "2.0.1"
  last_verified: "2026-07-27"
domain: infrastructure
triggers:
  - pangea
  - infrastructure
  - state backend
  - infra workspace
  - terraform
  - inspec
  - rspec
  - architecture synthesis
  - prevent_destroy
  - kms
  - iam
  - gated workspace
---

# Pangea Infrastructure Skill

Security-first infrastructure patterns using substrate's `lib/infra/` module.
Infrastructure is typed Ruby that synthesizes Terraform JSON, tested at three
layers.

> **Read this first — how you actually ship infra today.** Per the org-level
> ★★ PLATFORM-MEDIATED INFRASTRUCTURE directive, the human's only two verbs
> are **declare** and **observe**. You commit an `InfrastructureTemplate` /
> `ArchitectureGem` CR and `pangea-operator` reconciles it (magma in-process,
> Postgres state). Running `nix run .#plan` / `.#apply` by hand against a
> workspace the operator manages is a **named anti-pattern** — it creates
> drift the reconciler cannot observe.
>
> The nix apps documented below are still real and still correct for
> **unmanaged / bootstrap / local-development** workspaces. Do not reach for
> them against a managed workspace. For the declare-and-observe path use the
> `pangea-operator-author` skill; for authoring new typed compositions use
> `pangea-architecture`.

## Security-First Principles

These are the **policy** every new architecture is expected to meet. Read them
as requirements to uphold, **not** as a description of what every existing
architecture already does — the fleet is not uniformly compliant (see the
honesty notes inline).

### Absolute Least-Privilege

- Every service gets its own IAM role (no shared roles)
- Trust policies explicitly list allowed principals
- No wildcards in resource ARNs or actions
- Cross-account access requires explicit `sts:AssumeRole` with `ExternalId`

### KMS Encryption on All Storage

Production storage should use a dedicated KMS key rather than the AWS-managed
default.

> **Honesty note.** This is policy, not observed reality. The real
> `StateBackend` architecture ships a `:dev` profile that deliberately uses
> `AES256` with **no** versioning as a cost optimization, and its
> `:production` profile uses `alias/aws/s3` — the AWS-managed key, not a
> dedicated one. See `pangea-architectures/lib/pangea/architectures/state_backend.rb`
> lines 16-29. When you write a new architecture, prefer a dedicated key;
> when you read an existing one, check its `PROFILES` rather than assuming.

### prevent_destroy on Stateful Resources

`prevent_destroy` is a Terraform **lifecycle meta-argument**, passed in the
same attributes hash as everything else. `ResourceBuilder` splits the six
meta keys (`lifecycle`, `depends_on`, `count`, `for_each`, `provider`,
`provisioner`) out of the attribute hash before validation
(`pangea-core/lib/pangea/resources/resource_builder.rb:34`):

```ruby
synth.aws_iam_role(:k3s_cluster, {
  name: role_name,
  assume_role_policy: trust_policy,
  lifecycle: { prevent_destroy: true },   # meta-argument, not an attribute
})
```

> **Do not confuse this with `lifecycle_rule`.** That is a real but unrelated
> `aws_s3_bucket` *attribute* (S3 object expiration/transition), declared at
> `pangea-aws/lib/pangea/resources/aws_s3_bucket/types.rb:20`. It has nothing
> to do with destroy protection.
>
> **Honesty note.** `prevent_destroy` appears in exactly **one** of the 124
> architectures (`k3s_cluster_iam.rb:71`). `StateBackend` instead uses
> DynamoDB's `deletion_protection_enabled`. Treat "prevent_destroy on all
> stateful resources" as the bar for new work, not an invariant you can rely
> on when reading.

### Required Tags

| Tag | Purpose | Example |
|-----|---------|---------|
| `ManagedBy` | Tool managing the resource | `pangea`, `terraform`, `flux` |
| `Purpose` | What the resource is for | `state-backend`, `app-database` |
| `Environment` | Deployment environment | `production`, `staging`, `test` |
| `Team` | Owning team | `platform`, `product` |

### Secrets Management

- Never in Nix store (`/nix/store` is world-readable)
- Never in Terraform/Pangea state
- Reference by path, not value
- Use Akeyless dynamic producers with automatic rotation
- tameshi hashes secret VALUES (BLAKE3) into the deployment chain without storing them

## The Authoring Surface — `synth.<tf_type>(:name, { attrs })`

Call `synth.<tf_type>(:name, { attrs })`: the method has the Terraform type's name, takes a
Hash, and returns a `ResourceReference` with `.id` and `.arn`. There is no block form: a block is
dropped without an error. One Terraform resource per concern.

## Architecture Composition

An architecture is a `module` with `def self.build(synth, config = {})`: a frozen `PROFILES`
hash, a `Dry::Struct` config type, resources declared on `synth`, and a returned Hash of references
by role. The example is in [references/authoring.md](references/authoring.md).

## RSpec Test Pyramid

Layers 1 and 2 assert on the rendered Terraform JSON with `Pangea::Testing::SynthesisTestHelpers`,
at no cloud cost. Layer 3 is an InSpec profile in its own repository with a top-level `controls/`.
There is no `include_resource_of_type` matcher.

## Gated vs Ungated Workspaces — two different builders

This is the distinction most easily gotten wrong, because the two builders
look similar and only one of them gates.

| Builder | Apps produced | Gates on tests? |
|---|---|---|
| `infra/pangea-infra.nix` (+ `-flake.nix`) | `validate` `plan` `apply` `destroy` `init` `drift` `test` `regen` | **NO** |
| `infra/gated-pangea-workspace.nix` | `test` `plan` `apply` `verify` `plan-ungated` `apply-ungated` `destroy` | **YES** |
| `infra/pangea-arch-workspace.nix` (canonical subdirectory workspace) | `plan` `deploy` `destroy` `synth` `test` `import` + `extraApps` | NO |

**`pangea-infra.nix` does not enforce test ordering.** Its `mkPangeaApp`
helper (line 68) expands to nothing but a `pangea bulk <subcommand>` call —
no rspec invocation, no marker file, no ordering check. `nix run .#apply`
will run with failing tests. Its `test` app is an independent app that shells
`bundle exec rspec`. Its `validate` app is literally `subcommand = "plan"`.

**`verify` (InSpec Layer 3) comes only from `gated-pangea-workspace.nix`**,
which builds it from an `inspecProfile` argument. If you want the gate and
the InSpec verify step, that is the builder to import:

```nix
mkGatedPangeaWorkspace = import "${substrate}/lib/infra/gated-pangea-workspace.nix" {
  inherit pkgs;
};
```

The ungated builder, for a local or bootstrap workspace:

```nix
outputs = (import "${substrate}/lib/infra/pangea-infra-flake.nix" {
  inherit nixpkgs ruby-nix flake-utils substrate forge;
}) { inherit self; name = "my-infra"; };
```

### Workspace configuration (shikumi pattern)

`pangea-workspace.nix` renders the typed config and gives `plan` `apply` `destroy` `show` `status`
`migrate` `list`, not the gated set.

## InSpec Verification (Layer 3)

Copy only matchers a fleet profile uses: [references/tests.md](references/tests.md).

## Creating a New Architecture -- Checklist

1. Define the architecture **module** in `pangea-architectures/lib/pangea/architectures/`
   with `def self.build(synth, config = {})`
2. Add a frozen `PROFILES` constant + a `Types::<Name>Config` Dry::Struct
3. Declare resources as `synth.aws_<tf_type>(:name, { attrs })`; wire across
   resources with `.id` / `.arn` outputs
4. Return a Hash of `ResourceReference`s keyed by role
5. Write synthesis specs with `SynthesisTestHelpers` (Layers 1 + 2)
6. Create the consumer flake — `gated-pangea-workspace.nix` if you want the
   test gate + `verify`, `pangea-infra-flake.nix` if you do not
7. Generate workspace config via `pangea-workspace.nix` (shikumi pattern)
8. Write InSpec controls in a `controls/` dir (Layer 3), if the architecture
   warrants live verification
9. Verify required tags, and `lifecycle: { prevent_destroy: true }` on
   genuinely stateful resources
10. For anything the operator manages, declare it as a CR — do not hand-run
    `plan`/`apply` (see the banner at the top)

`substrate/docs/adding-an-architecture.md` is stale; prefer this skill
([references/workspaces.md](references/workspaces.md)).

## Related Repos

Counts verified 2026-07-27.

| Repo | Purpose | Scale |
|------|---------|-------|
| `pangea-architectures` | Reusable infra compositions with RSpec synthesis tests | 124 architectures; 2,254 examples in `spec/` |
| `inspec-akeyless` | InSpec resource pack for Akeyless verification | 62 minitest units; 7 custom resources |
| `iac-test-runner` | K8s bringup/verify/teardown orchestrator | 237 Rust tests |
| `pangea-core` | Foundation DSL -- ResourceBuilder, types, validation, testing helpers | -- |
| `pangea-aws` | AWS provider (auto-generated) | 1,638 resource types |
| `pangea-akeyless` | Akeyless provider (auto-generated) | 118 resource types |

## References

- [`references/authoring.md`](references/authoring.md) — declaring a resource or wiring one to another, with the real code of `StateBackend`
- [`references/tests.md`](references/tests.md) — writing a synthesis spec or an InSpec control
- [`references/workspaces.md`](references/workspaces.md) — configuring a workspace, or the example docs disagree with this skill
