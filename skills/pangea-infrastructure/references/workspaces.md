# Workspace configuration (shikumi pattern)

Configuration flows through Nix evaluation, not shell scripts:

```nix
pangeaWorkspace = import "${substrate}/lib/infra/pangea-workspace.nix" {
  inherit pkgs;
};

workspaceConfig = pangeaWorkspace {
  name = "state-backend";
  architecture = "state_backend";
  awsProfile = "my-aws-profile";
  namespace = "production";
  stateBackend = { type = "local"; };
  providers.aws = { region = "us-east-1"; version = "~> 5.0"; };
  # also accepted: config = {}; remoteBackend = null;
};
```

This writes `<name>-pangea.yml` (JSON content, valid YAML by subset) and
copies it to `$HOME/.pangea/workspace-configs/<name>/pangea.yml` at app
runtime. It produces `{ plan, apply, destroy, show, status, migrate, list,
pangeaYml }` — **not** the gated app set.

## The older architecture guide is stale

> `substrate/docs/adding-an-architecture.md` covers the same ground but is
> **itself stale** as of 2026-07-27: it shows `class StateBackend` (real is
> `module`), the nonexistent `include_resource_of_type` matcher, four
> nonexistent mixins (`Synthesizable`, `Composable`, `SecurityEnforced`,
> `InSpecMirrorable`), a nonexistent `to_inspec_profile`, a nonexistent
> `Pangea::Aws::S3Bucket` class, and a `pangeaWorkspace.mkWorkspaceConfig`
> attribute that does not exist. Prefer this skill over that doc until it is
> corrected.
