# Substrate - Reusable Nix Build Patterns
# Provides parameterized functions for building, testing, and deploying services
#
# Module Organization:
#   build/       — Language-specific build patterns
#     rust/      — overlay, library, service-flake, tool-release, tool-image, devenv, crate2nix
#     go/        — overlay, tool, monorepo, monorepo-binary, library-check
#     zig/       — overlay, tool-release, tool-release-flake
#     swift/     — overlay
#     typescript/ — tool, library, library-flake
#     ruby/      — build, gem, gem-flake
#     python/    — project, project-flake, package, uv
#     dotnet/    — build
#     java/      — maven
#     wasm/      — build, wasi-overlay, wasi-service, wasi-service-flake, wasi-component
#     web/       — build, docker, github-action
#   service/     — Service lifecycle (helpers, environment-apps, product-sdlc, image-release, helm-build, health-supervisor)
#   hm/          — home-manager integration (service-helpers, skill-helpers, mcp-helpers, typed-config-helpers, nixos-service-helpers)
#   infra/       — IaC patterns (pangea-infra, terraform-module, pulumi-provider, ansible-collection,
#                  argocd-appset, helm-values-composition, external-secrets, multi-tenant-naming,
#                  terraform-multi-tenant, environment-config)
#   codegen/     — Code generation (source-registry)
#   util/        — Shared utilities (config, darwin, test-helpers, versioned-overlay, repo-flake, monorepo-parts)
#   devenv/      — Devenv modules (rust, web, nix, android, gitops, infrastructure)
{
  pkgs,
  forge ? null,
  system ? null,
  crate2nix ? null,
  fenix ? null,
  # THE fleet Go compiler, already built — `substrate.goToolchains.${system}
  # .stable`. The exact Go sibling of `fenix` above, and threaded for the same
  # reason: a consumer's own nixpkgs pin must not decide which compiler its
  # artifacts are built by. It decided anyway until 2026-07-30, and a hardened
  # distroless image shipped 48 CVEs (1 CRITICAL) from a single 152-line Go shim
  # compiled by nixos-24.05's go 1.22.8 — see lib/build/go/toolchain.nix.
  #
  # Must be built from SUBSTRATE's nixpkgs, never the consumer's: building it
  # from a 24.05 pkgs does not degrade, it ABORTS uncatchably on the missing
  # `replaceVars` (measured — see build/go/overlay.nix). flake.nix's own `lib`
  # passes it, so every consumer of `substrate.lib.${system}` inherits a current
  # compiler with no call-site change; a `libFor` consumer threads it the same
  # way it already threads fenix.
  #
  # null keeps the pre-2026-07-30 behaviour (the consumer's own `go`). That is
  # not silently safe, and deliberately so: mkHardenedGoBinary's CVE floor
  # rejects such a build at eval time unless the consumer's `go` already clears
  # the floor.
  goToolchain ? null,
  tataraScript ? null,
  docaPkg ? null,
  # { uv2nix, pyproject-nix, pyproject-build-systems }: what mkPythonProject
  # reads a uv.lock with. Forced by nothing else.
  pythonInputs ? null,
}: let
  # Import Rust overlay module (always available, doesn't need fenix at import time)
  rustOverlayModule = import ./build/rust/overlay.nix;

  # Import Go overlay module (builds Go from upstream source)
  goOverlayModule = import ./build/go/overlay.nix;

  # Import Zig overlay module (prebuilt compiler + from-source zls)
  zigOverlayModule = import ./build/zig/overlay.nix;

  # Import Swift overlay module (prebuilt Swift 6 from swift.org, Darwin-only)
  swiftOverlayModule = import ./build/swift/overlay.nix;

  # Helper to get forge command
  forgeCmd = if forge != null
    then "${forge}/bin/forge"
    else (import ./util/versions.nix).forge.run;

  # Import modular components
  configModule = import ./util/config.nix { inherit pkgs; };
  healthSupervisorModule = import ./service/health-supervisor.nix { inherit pkgs; };
  typescriptToolModule = import ./build/typescript/tool.nix { inherit pkgs forgeCmd; };

  # Web build helpers
  webBuildModule = import ./build/web/build.nix { inherit pkgs; };

  # WASM build helpers (Yew/Rust WASM applications)
  wasmBuildModule = if fenix != null && crate2nix != null
    then import ./build/wasm/build.nix { inherit pkgs fenix crate2nix; }
    else {};

  # Leptos build helpers (SSR + CSR dual-target applications)
  leptosBuildModule = if fenix != null && crate2nix != null
    then import ./build/rust/leptos-build.nix { inherit pkgs fenix crate2nix; }
    else {};

  # WASI build helpers (wasm32-wasip2 services and components)
  wasiOverlayModule = import ./build/wasm/wasi-overlay.nix;

  # Web docker and deployment (needs config for tokens)
  webDockerModule = import ./build/web/docker.nix {
    inherit pkgs forgeCmd;
    inherit (configModule) defaultAtticToken defaultGhcrToken;
    ociPush = ociPushPkg;
  };

  # Crate2nix builders
  crate2nixBuildersModule = import ./build/rust/crate2nix-builders.nix {
    inherit pkgs crate2nix;
  };

  # Crate2nix service apps
  crate2nixAppsModule = import ./build/rust/crate2nix-apps.nix {
    inherit pkgs forgeCmd;
    inherit (configModule) defaultAtticToken defaultGhcrToken mkRuntimeToolsEnv deploymentTools kubernetesTools;
    ociPush = ociPushPkg;
  };

  # Service helpers (docker compose, test runners, etc.)
  serviceHelpersModule = import ./service/helpers.nix {
    inherit pkgs forgeCmd;
    inherit (configModule) defaultAtticToken defaultGhcrToken;
    ociPush = ociPushPkg;
  };

  # Environment-aware deployment apps
  environmentAppsModule = import ./service/environment-apps.nix {
    inherit pkgs forgeCmd;
    inherit (configModule) defaultAtticToken defaultGhcrToken;
    inherit (webDockerModule) mkWebDeploymentApps;
    inherit (serviceHelpersModule) mkServiceApps;
  };

  # Generic multi-arch image release (uses forge CLI for push orchestration)
  # oci-push (doca) is threaded in so the release app can export DOCA_BIN.
  # Built only when fenix is available (it is a Rust derivation); a consumer
  # without fenix gets null and forge fails loudly naming DOCA_BIN rather than
  # silently looking for a binary nobody supplied.
  ociPushPkg =
    if fenix == null || system == null then null
    else import ./build/oci-push.nix { inherit pkgs fenix system; };

  imageReleaseModule = import ./service/image-release.nix {
    inherit pkgs forgeCmd;
    ociPush = ociPushPkg;
  };

  # Generic Crossplane-package release (Function / Configuration xpkg + push,
  # over the typed `forge crossplane` verbs)
  crossplaneReleaseModule = import ./service/crossplane-release.nix { inherit pkgs forgeCmd; };

  # Ruby gem/service builders (Docker image, regen, push, release)
  rubyBuildModule = import ./build/ruby/build.nix {
    inherit pkgs forgeCmd;
    inherit (configModule) defaultGhcrToken;
    ociPush = ociPushPkg;
  };

  # Helm chart build helpers (lint, package, push, release, bump — bump delegates to forge)
  helmBuildModule = import ./service/helm-build.nix {
    inherit pkgs forgeCmd;
    ociPush = ociPushPkg;
  };

  kindRunModule = import ./build/helm/kind-run.nix { inherit pkgs goToolchain; };

  # Shared cross-cutting middleware (typed, language-agnostic)
  sharedDockerModule = import ./build/shared/docker-image.nix { inherit pkgs; };
  sharedReleaseModule = import ./build/shared/release-app.nix {
    inherit pkgs forgeCmd;
    ociPush = ociPushPkg;
  };
  sharedDevShellModule = import ./build/shared/devshell.nix { inherit pkgs; };

  # Hardened OCI bases + vendor rewrap (Path 2 — pleme-io owns Akeyless
  # image substrate; see arch-synthesizer::akeyless_image).
  # `fenix`/`system` threaded through 2026-07-22 -- oci-push (doca), a
  # Rust build wired in below this module, needs a modern rustc/cargo
  # (its Cargo.lock genuinely requires edition2024-capable dependencies,
  # e.g. rand_pcg 0.10.2) that a consumer's own pinned primary nixpkgs
  # cannot always provide (a live incident on pleme-io/hardened-images,
  # still pinned nixos-24.05/cargo 1.77.2 at the time, confirmed this:
  # every hardened image failed identically building doca, first on a
  # lockfile-v4 parse error, then -- even after a valid v3 lockfile
  # regenerated with the OLD cargo -- on cargo 1.77.2 structurally
  # refusing to compile ANY edition2024 crate at all, confirmed via a
  # direct local `cargo build --locked` against the exact pinned
  # nixos-24.05 cargo). `mkRustOverlay`'s own doc comment already names
  # this exact problem ("Configures buildRustCrate to use fenix's rustc
  # (critical for edition 2024)") -- oci-push.nix just never received the
  # fenix input to use it. See oci-push.nix's own header for the applied
  # fix; falls back to `pkgs.rustPlatform` (the old behavior) when fenix
  # is null, so this is additive, not a forced dependency.
  ociHardenedModule = import ./build/oci/hardened-base.nix { inherit pkgs fenix system; };

  # Static distroless discovery helper (./build/oci/entrypoint-enumerate.nix)
  # — a pure Nix function that lists the external commands an entrypoint
  # script bare-invokes, so `mkDistrolessImage`'s `entrypointTools` can be
  # SEEDED from a script deterministically (then confirmed by the
  # boot-check). Needs only `lib`.
  entrypointEnumerate = import ./build/oci/entrypoint-enumerate.nix { inherit (pkgs) lib; };

  # CVE mitigation catalog + composition (lib/security/). Takes `lib`, not
  # `pkgs`, at import time -- unlike ociHardenedModule above, the `pkgs`
  # a mitigation composes onto is a per-call argument to the returned
  # function, not fixed at import time, so a consumer can harden a
  # secondary nixpkgs input (e.g. a package-specific unstable pin) the
  # same way it hardens the primary one.
  mkHardenedPkgsModule = import ./security/mk-hardened-pkgs.nix { inherit (pkgs) lib; };

  # Build-time CVE gate (trivy|grype) + SBOM emission/attestation + cosign
  # keyless signing (lib/security/{cve-gate,sbom-emit,cosign-sign}.nix).
  # Landed alongside mkHardenedPkgs (a75d7b5) but never exposed here --
  # confirmed via a direct grep of this file returning zero hits for any
  # of the three, despite the files themselves existing, being complete,
  # and carrying FedRAMP-High control-mapping comments (RA-5/SI-7/SR-3/
  # CM-8/SR-11). Every consumer of `pkgs` gets the same `pkgs`-bound
  # closure the other `pkgs`-taking modules above do.
  cveGateModule = import ./security/cve-gate.nix { inherit pkgs; };
  sbomEmitModule = import ./security/sbom-emit.nix { inherit pkgs; };
  cosignSignModule = import ./security/cosign-sign.nix { inherit pkgs; };

  # K8s manifest primitives (metadata, syncPolicy, helm source — shared by appset + es)
  k8sManifestModule = import ./infra/k8s-manifest.nix;

  # ArgoCD ApplicationSet builder (cluster-generator, git-generator, matrix-generator)
  argocdAppSetModule = import ./infra/argocd-appset.nix;

  # Helm values composition hierarchy builder
  helmValuesCompositionModule = import ./infra/helm-values-composition.nix;

  # ExternalSecrets builder (vault-agnostic secret injection)
  externalSecretsModule = import ./infra/external-secrets.nix;

  # Multi-tenant resource naming conventions (pure — no pkgs)
  multiTenantNamingModule = import ./infra/multi-tenant-naming.nix;

  # Multi-tenant Terraform module patterns (KMS, IAM, failover, scaffolding)
  terraformMultiTenantModule = import ./infra/terraform-multi-tenant.nix;

  # Standalone Rust dev environment builder
  rustDevenvModule = import ./build/rust/devenv.nix { inherit pkgs; };

  # Devenv module paths for consumer repos
  devenvModulePaths = {
    rust = ./devenv/rust.nix;
    rust-service = ./devenv/rust-service.nix;
    rust-tool = ./devenv/rust-tool.nix;
    rust-library = ./devenv/rust-library.nix;
    web = ./devenv/web.nix;
    nix = ./devenv/nix.nix;
    android = ./devenv/android.nix;
    gitops = ./devenv/gitops.nix;
    infrastructure = ./devenv/infrastructure.nix;
  };

  # mkProductSdlcApps: configurable SDLC app factory.
  # Accepts { backendDir, infraServices } — all optional with sensible defaults.
  mkProductSdlcApps = import ./service/product-sdlc.nix {
    inherit pkgs forgeCmd;
  };

  # productSdlcApps: zero-config SDLC apps — backward-compat alias.
  productSdlcApps = mkProductSdlcApps {};

in rec {
  # Re-export forgeCmd for use in consumers
  inherit forgeCmd;

  # ============================================================================
  # TOKENS, SECRETS & RUNTIME TOOLS (from config.nix)
  # ============================================================================
  inherit (configModule)
    defaultAtticToken
    defaultGhcrToken
    runtimeTools
    mkRuntimeToolsEnv
    deploymentTools
    kubernetesTools
    allRuntimeTools;

  # ============================================================================
  # DARWIN BUILD HELPERS (from darwin.nix)
  # ============================================================================
  # Standard macOS SDK dependencies for Rust crates using TLS/networking.
  # Returns empty list on non-Darwin. Handles both old and new nixpkgs.
  #
  # Usage (instantiated):
  #   buildInputs = substrateLib.mkDarwinBuildInputs pkgs;
  #
  # Usage (standalone):
  #   darwinHelpers = import "${substrate}/lib/darwin.nix";
  #   buildInputs = darwinHelpers.mkDarwinBuildInputs pkgs;
  inherit ((import ./util/darwin.nix)) mkDarwinBuildInputs;
  darwinHelpers = ./util/darwin.nix;

  # ============================================================================
  # DARWIN APP BUNDLE BUILDER (from build/darwin/app-bundle.nix)
  # ============================================================================
  # Turn any built binary + an SVG icon into a real, double-clickable,
  # Spotlight-/Launchpad-/Dock-discoverable macOS `.app` bundle. Generates a
  # valid multi-resolution `.icns` from the SVG entirely in-sandbox
  # (resvg → PNGs → png2icns; no system `iconutil` reach). The Info.plist is a
  # typed attrset rendered by `lib.generators.toPlist` (TYPED EMISSION).
  #
  # COMPOUNDING: every fleet GUI app (mado, namimado, escriba, hibiki, …) wraps
  # its binary with one `mkDarwinAppBundle { … }` call — never a per-app
  # hand-rolled bundle.
  #
  # Usage:
  #   madoApp = substrateLib.mkDarwinAppBundle {
  #     inherit pkgs;
  #     name = "Mado";
  #     exe = self.packages.${system}.default;   # bin/mado
  #     exeName = "mado";
  #     iconSvg = ./assets/mado-icon.svg;
  #     bundleId = "io.pleme.mado";
  #     version = "0.1.0";
  #   };
  #   # → Mado.app/Contents/{MacOS/mado, Info.plist, Resources/Mado.icns, PkgInfo}
  inherit ((import ./build/darwin/app-bundle.nix)) mkDarwinAppBundle;
  darwinAppBundleBuilder = ./build/darwin/app-bundle.nix;

  inherit ((import ./build/darwin/signature-check.nix)) mkDarwinSignatureCheck mkDarwinSignatureNegativeControl;
  darwinSignatureCheck = ./build/darwin/signature-check.nix;

  # ============================================================================
  # HEALTH SUPERVISOR BUILDER (from health-supervisor.nix)
  # ============================================================================
  inherit (healthSupervisorModule) mkHealthSupervisor;

  # ============================================================================
  # WEB BUILD HELPERS (from web-build.nix)
  # ============================================================================
  inherit (webBuildModule)
    mkViteBuild
    mkDream2nixBuild
    mkWebDevShell
    mkWebPackages
    mkWebLocalApps;

  # ============================================================================
  # WASM BUILD HELPERS (from wasm-build.nix)
  # ============================================================================
  mkWasmBuild = wasmBuildModule.mkWasmBuild or null;
  mkWasmDockerImage = wasmBuildModule.mkWasmDockerImage or null;
  mkWasmDockerImageWithHanabi = wasmBuildModule.mkWasmDockerImageWithHanabi or null;
  mkWasmDevShell = wasmBuildModule.mkWasmDevShell or null;
  wasmToolchain = wasmBuildModule.wasmToolchain or null;

  # ============================================================================
  # LEPTOS BUILD HELPERS (from leptos-build.nix)
  # ============================================================================
  # Dual-target Leptos application builders (SSR native + CSR WASM).
  #
  # mkLeptosBuild: Build SSR binary + CSR WASM bundle + combined deployment
  # mkLeptosDockerImage: Docker image with SSR binary serving CSR bundle
  # mkLeptosDockerImageWithHanabi: CSR-only served via Hanabi BFF
  #
  # Usage:
  #   result = mkLeptosBuild { name = "my-app"; src = ./.; };
  #   result.combined  -- SSR binary + CSR bundle
  #   result.packages  -- { default, ssrBinary, csrBundle }
  mkLeptosBuild = leptosBuildModule.mkLeptosBuild or null;
  mkLeptosDockerImage = leptosBuildModule.mkLeptosDockerImage or null;
  mkLeptosDockerImageWithHanabi = leptosBuildModule.mkLeptosDockerImageWithHanabi or null;
  mkLeptosDevShell = leptosBuildModule.mkLeptosDevShell or null;
  leptosWasmToolchain = leptosBuildModule.wasmToolchain or null;
  leptosNativeToolchain = leptosBuildModule.nativeToolchain or null;

  # ============================================================================
  # WASI BUILD HELPERS (from wasi-*.nix)
  # ============================================================================
  # WASI/Wasm infrastructure builders for wasm32-wasip2 services and components.
  #
  # mkWasiOverlay: Nix overlay providing wasiRustToolchain + wasiTools
  # mkWasiService: Rust source -> wasm32-wasip2 -> Docker image with wasmtime
  # mkWasiComponent: Rust source -> WASI Component Model artifact + WIT extraction
  #
  # Usage (overlay):
  #   pkgs = import nixpkgs { overlays = [ (substrateLib.mkWasiOverlay { inherit fenix; }) ]; };
  #
  # Usage (service):
  #   wasiSvc = import "${substrate}/lib/wasi-service.nix" { inherit pkgs; fenix = fenixPkgs; };
  #   result = wasiSvc { name = "my-svc"; src = ./.; };
  #   # result.wasmModule, result.dockerImage, result.devShell
  #
  # Usage (component):
  #   wasiComp = import "${substrate}/lib/wasi-component.nix" { inherit pkgs; fenix = fenixPkgs; };
  #   result = wasiComp { name = "my-comp"; src = ./.; };
  #   # result.component, result.wit, result.wasmModule
  mkWasiOverlay = wasiOverlayModule;
  mkWasiService = ./build/wasm/wasi-service.nix;
  mkWasiComponent = ./build/wasm/wasi-component.nix;

  # ============================================================================
  # WASI SERVICE FLAKE BUILDER (standalone import path)
  # ============================================================================
  # Complete multi-system flake outputs for a WASI service.
  # Wraps wasi-service.nix + eachSystem + overlays + flake-hygiene for
  # zero-boilerplate consumer flakes.
  #
  # Usage:
  #   outputs = (import "${substrate}/lib/wasi-service-flake.nix" {
  #     inherit nixpkgs substrate fenix;
  #   }) { inherit self; serviceName = "my-wasi-svc"; };
  wasiServiceFlakeBuilder = ./build/wasm/wasi-service-flake.nix;

  # ============================================================================
  # WASM APP FLAKE BUILDER (standalone import path)
  # ============================================================================
  # Complete multi-system flake outputs for a Yew/WASM web application.
  # Wraps mkWasmBuild + mkWasmDockerImage{,WithHanabi} + mkWasmDevShell +
  # eachSystem + overlays + flake-hygiene for zero-boilerplate consumer flakes.
  # Missing dual to leptosBuildFlakeBuilder — Leptos has it, Yew didn't.
  #
  # Usage:
  #   outputs = (import "${substrate}/lib/build/wasm/app-flake.nix" {
  #     inherit nixpkgs substrate fenix crate2nix;
  #   }) { inherit self; name = "my-yew-app"; };
  #
  # See lib/build/wasm/app-flake.nix for the full parameter list.
  wasmAppFlakeBuilder = ./build/wasm/app-flake.nix;

  # ============================================================================
  # WEB DOCKER & DEPLOYMENT (from web-docker.nix)
  # ============================================================================
  inherit (webDockerModule)
    mkNodeDockerImage
    mkWebDeploymentApps;

  # ============================================================================
  # CRATE2NIX BUILDERS (from crate2nix-builders.nix)
  # ============================================================================
  inherit (crate2nixBuildersModule)
    mkCrate2nixProject
    mkCrate2nixTool
    mkCrate2nixDockerImage
    mkCrate2nixTestImage
    mkRustTestImage;

  # ============================================================================
  # GEN LOCKFILE-BUILDER (the modern Rust path — no Cargo.nix)
  # ============================================================================
  # Single-binary tool wrapper. Consumer says "I have a Rust tool" +
  # gets back a derivation with bin/<name>. No knowledge of
  # Cargo.build-spec.json or lockfile-builder ceremony required.
  mkRustTool = args: (import ./build/rust/mk-rust-tool.nix args) { inherit pkgs; };
  # Workspace wrapper — returns { workspaceMembers, allWorkspaceMembers,
  # binaryOf, ... } so consumers can pick specific members by name.
  mkRustWorkspace = args: (import ./build/rust/mk-rust-workspace.nix args) { inherit pkgs; };
  # Overlay factory — produces a `(final: prev: { ${name} = ...; })`
  # snippet for consumer flakes that expose a Rust binary at
  # pkgs.<name>. Compound over mkRustTool. Distinct from `mkRustOverlay`
  # below (fenix toolchain overlay).
  mkRustToolOverlay = import ./build/rust/mk-rust-overlay.nix;
  # Zero-argument flake factory. Consumer flake collapses to:
  #   outputs = i: i.substrate.lib.mkRustToolFlake { src = i.self; inputs = i; };
  # Derives toolName + repo + (optionally) packageName from Cargo.toml.
  mkRustToolFlake = import ./build/rust/mk-rust-tool-flake.nix;
  # Direct access to the lockfile-builder primitive for advanced uses.
  lockfileBuilder = import ./build/rust/lockfile-builder.nix { inherit pkgs; };
  # Nix-side invariant check — mirrors gen-cargo's invariants module.
  # Pass it a parsed spec; returns the violation list (empty on success).
  rustSpecInvariants = import ./build/rust/spec-invariants.nix;

  # ============================================================================
  # EFRAME / EGUI GUI-APP BUILD KIT (from build/rust/eframe.nix)
  # ============================================================================
  # The reusable native-dependency surface for a Rust GUI app on eframe/egui
  # (winit + wgpu/glow): X11 + wayland + vulkan + GL + fontconfig on Linux,
  # apple-sdk (via util/darwin.nix) on macOS. Substrate carried ZERO egui/wgpu
  # handling before this — every GUI Rust app now shares one helper instead of
  # hand-listing the window-system libs (and getting the nixpkgs attr names
  # wrong; e.g. `xcbutil` is only a deprecated alias for `libxcb-util`).
  #
  #   eframe = substrate.lib.${system}.eframe;   # pkgs-bound
  #   packages.default  = eframe.mkPackage  { pname = "myapp"; src = ./.; };
  #   devShells.default = eframe.mkDevShell { extraPackages = [ pkgs.just ]; };
  #
  # Standalone path (external repos):
  #   import "${substrate}/lib/build/rust/eframe.nix" { inherit pkgs; }
  eframe = import ./build/rust/eframe.nix { inherit pkgs; };
  eframeBuilder = ./build/rust/eframe.nix;

  # ============================================================================
  # CRATE2NIX SERVICE APPS (from crate2nix-apps.nix)
  # ============================================================================
  inherit (crate2nixAppsModule) mkCrate2nixServiceApps mkImagePushApp;

  # ============================================================================
  # SERVICE HELPERS (from service-helpers.nix)
  # ============================================================================
  inherit (serviceHelpersModule)
    mkDockerComposeConfig
    mkTestRunners
    mkDevShell
    mkChecks
    mkPackages
    mkMigrationJob
    mkMigrationJobApp
    mkComprehensiveReleaseApp
    mkServiceApps;

  # ============================================================================
  # ENVIRONMENT-AWARE DEPLOYMENT APPS (from environment-apps.nix)
  # ============================================================================
  inherit (environmentAppsModule)
    mkEnvironmentWebDeploymentApps
    mkEnvironmentServiceApps;

  # ============================================================================
  # PRODUCT SDLC APPS (from product-sdlc.nix)
  # ============================================================================
  # Ready-to-use app set for any product using the Rust + GraphQL + React stack.
  # Assign directly to `apps` in perSystem to get all standard SDLC commands
  # without the :<product> suffix.
  #
  # Example:
  #   apps = substrateLib.productSdlcApps;
  #   # Adds: release, build, rollback, prerelease, codegen, schema, sync,
  #   #       drift-check, validate-rebac, sync-dashboards, seed, unseed,
  #   #       test, test:unit, test:integration, test:e2e, test:ci, test:coverage,
  #   #       bench, infra:up, infra:down, infra:clean, migrate, migration-new
  inherit mkProductSdlcApps productSdlcApps;

  # ============================================================================
  # GENERIC IMAGE RELEASE (from image-release.nix)
  # ============================================================================
  # Multi-arch OCI image push to GHCR with standard tag convention.
  # Use mkImageReleaseApp for a single image, mkImageReleaseApps for multiple.
  #
  # Example (single):
  #   release = substrateLib.mkImageReleaseApp {
  #     name = "my-service";
  #     registry = "ghcr.io/myorg/my-service";
  #     mkImage = system: mkMyImage system;
  #   };
  #
  # Example (multiple):
  #   apps = substrateLib.mkImageReleaseApps {
  #     debug = { registry = "..."; mkImage = ...; };
  #     k8s   = { registry = "..."; mkImage = ...; };
  #   };
  inherit (imageReleaseModule) mkImageReleaseApp mkImageReleaseApps;
  inherit (crossplaneReleaseModule)
    mkCrossplaneFunctionReleaseApp mkCrossplaneConfigurationReleaseApp;

  # ============================================================================
  # TYPESCRIPT TOOL BUILDERS (from typescript-tool.nix)
  # ============================================================================
  inherit (typescriptToolModule)
    mkPlemeLinker
    fetchTypescriptDeps
    mkTypescriptManifestJson
    mkTypescriptPackage
    mkTypescriptTool
    mkTypescriptToolWithWorkspace
    mkTypescriptToolAuto
    mkTypescriptRegenApp;

  # ============================================================================
  # RUST OVERLAY (from rust-overlay.nix)
  # ============================================================================
  # Creates a Rust overlay using latest stable from fenix (1.90+)
  # Usage: pkgs = import nixpkgs { overlays = [ (substrateLib.mkRustOverlay { inherit fenix system; }) ]; };
  inherit (rustOverlayModule) mkRustOverlay getRustToolchain;

  # ============================================================================
  # GO OVERLAY (from go-overlay.nix)
  # ============================================================================
  # Builds Go from upstream source (go.dev) with NixOS-compatibility patches.
  # Full independence from nixpkgs Go version — single source of truth.
  # Usage: pkgs = import nixpkgs { overlays = [ (substrateLib.mkGoOverlay {}) ]; };
  #
  # THREE ALTITUDES, and the per-derivation one is the default — see
  # build/go/overlay.nix's header. `mkGoOverlay` replaces `go`/`buildGoModule`
  # package-set-wide, which is what build/rust/overlay.nix explicitly refuses to
  # do for rustc/cargo; prefer handing `goToolchain` to a single builder.
  #
  # `getGoToolchain { pkgs = <a pre-25.05 pkgs>; }` ABORTS (uncatchably) on the
  # missing `replaceVars`. `mkGoToolchain` is the shape to use, called with a
  # pkgs new enough to build a toolchain — normally substrate's own, via
  # `substrate.goToolchains.${system}.stable`.
  inherit (goOverlayModule) mkGoOverlay getGoToolchain mkGoToolchain;

  # The Go compiler this lib instance builds Go artifacts with, re-exported so a
  # consumer can read what it actually got rather than infer it. null means "the
  # consumer's own pkgs.go", in which case mkHardenedGoBinary's floor decides
  # whether that is acceptable.
  inherit goToolchain;

  # ============================================================================
  # ZIG OVERLAY (from zig-overlay.nix)
  # ============================================================================
  # Prebuilt Zig compiler from ziglang.org + zls built from source.
  # Usage: pkgs = import nixpkgs { overlays = [ (substrateLib.mkZigOverlay {}) ]; };
  inherit (zigOverlayModule) mkZigOverlay;

  # ============================================================================
  # SWIFT OVERLAY (from swift-overlay.nix)
  # ============================================================================
  # Prebuilt Swift 6 toolchain from swift.org (Darwin-only).
  # Usage: pkgs = import nixpkgs { overlays = [ (substrateLib.mkSwiftOverlay {}) ]; };
  inherit (swiftOverlayModule) mkSwiftOverlay;

  # ============================================================================
  # SWIFT OVERLAY MODULE (standalone import path)
  # ============================================================================
  # For consumers that need the Swift overlay as a standalone flake overlay.
  # Usage: overlays = [ (import "${substrate}/lib/swift-overlay.nix").mkSwiftOverlay {} ];
  swiftOverlay = ./build/swift/overlay.nix;

  # ============================================================================
  # ZIG OVERLAY MODULE (standalone import path)
  # ============================================================================
  # For consumers that need the Zig overlay as a standalone flake overlay.
  # Usage: overlays = [ (import "${substrate}/lib/zig-overlay.nix").mkZigOverlay {} ];
  zigOverlay = ./build/zig/overlay.nix;

  # ============================================================================
  # ZIG TOOL RELEASE BUILDER (standalone import path)
  # ============================================================================
  # Cross-platform Zig CLI tool builds + GitHub releases.
  # Uses Zig's built-in cross-compilation — all targets built on host.
  #
  # Usage:
  #   outputs = (import "${substrate}/lib/zig-tool-release-flake.nix" {
  #     inherit nixpkgs;
  #   }) { toolName = "z9s"; src = self; repo = "drzln/z9s"; };
  zigToolReleaseBuilder = ./build/zig/tool-release.nix;
  zigToolReleaseFlakeBuilder = ./build/zig/tool-release-flake.nix;

  # ============================================================================
  # GO OVERLAY MODULE (standalone import path)
  # ============================================================================
  # For consumers that need the Go overlay as a standalone flake overlay.
  # Usage: overlays = [ (import "${substrate}/lib/go-overlay.nix").mkGoOverlay {} ];
  goOverlay = ./build/go/overlay.nix;

  # ============================================================================
  # GO TOOL BUILDER (standalone import path)
  # ============================================================================
  # Reusable pattern for building Go CLI tools from upstream source.
  # Wraps buildGoModule with version ldflags injection, shell completions, and
  # standard meta attributes.
  #
  # Usage:
  #   goToolBuilder = import "${substrate}/lib/go-tool.nix";
  #   myTool = goToolBuilder.mkGoTool pkgs { pname = "my-tool"; ... };
  goToolBuilder = ./build/go/tool.nix;

  # ============================================================================
  # TERRAFORM PROVIDER BUILDER (standalone import path)
  # ============================================================================
  # One provider from its source: hardened package set, every module floor raised,
  # symbols kept for the scanner. A row of data for each provider, no recipe.
  terraformProviderBuilder = ./build/go/terraform-provider.nix;

  # ============================================================================
  # NPM TOOL BUILDER (standalone import path)
  # ============================================================================
  # The npm sibling of goToolBuilder above — reusable pattern for building
  # npm-packaged CLI tools from EXTERNAL upstream source (e.g. a third-party
  # npm package fetched via pkgs.fetchFromGitHub), not pleme-io's own
  # TypeScript (see typescriptLibraryBuilder / mkTypescriptToolAuto for that).
  # Wraps buildNpmPackage with an eval-time engines.node assertion and typed
  # NpmQuirk dispatch (npm-install-flag / skip-postinstall / pin-nodejs /
  # override-registry / substitute-source — see build/npm/quirk-apply.nix).
  #
  # Usage:
  #   npmToolBuilder = import "${substrate}/lib/build/npm/tool.nix";
  #   myTool = npmToolBuilder.mkNpmTool pkgs {
  #     pname = "my-tool"; version = "1.0.0";
  #     src = pkgs.fetchFromGitHub { owner = "..."; repo = "..."; rev = "..."; hash = "sha256-..."; };
  #     npmDepsHash = "sha256-...";
  #   };
  npmToolBuilder = ./build/npm/tool.nix;

  # ============================================================================
  # PNPM TOOL BUILDER (standalone import path)
  # ============================================================================
  # The pnpm sibling of npmToolBuilder above — for upstream CLIs locked
  # with pnpm-lock.yaml (buildNpmPackage only understands
  # package-lock.json). Wraps nixpkgs' native pnpm.fetchDeps +
  # pnpm.configHook (the pnpm-native "fetch once, install --offline"
  # hermetic shape) — no reimplemented fetcher, no npm/pnpm CLI needed
  # at final-derivation build time.
  #
  # Usage:
  #   pnpmToolBuilder = import "${substrate}/lib/build/npm/pnpm-tool.nix";
  #   myTool = pnpmToolBuilder.mkPnpmTool pkgs {
  #     pname = "my-tool"; version = "1.0.0";
  #     src = pkgs.fetchFromGitHub { owner = "..."; repo = "..."; rev = "..."; hash = "sha256-..."; };
  #     pnpmDepsHash = "sha256-...";
  #     binEntry = "dist/cli.js";
  #   };
  pnpmToolBuilder = ./build/npm/pnpm-tool.nix;

  # ============================================================================
  # GO PRIVATE-MODULE BUILDER (standalone import path) — registry §4f highest
  # ============================================================================
  # Hermetic buildGoModule for repos that import PRIVATE org Go deps. Closes
  # the no-`--impure`, cartorio-attestable private-OCI gap via a deploy-token
  # FOD vendor-fetch OR an Athens GOPROXY route. Provides:
  #   mkGoPrivateModule        — build one private-dep Go binary
  #   mkGoPrivateModuleOverlay — overlay form for several
  #
  # Usage:
  #   goPrivateModuleBuilder = import "${substrate}/lib/build/go/private-module.nix";
  #   bin = goPrivateModuleBuilder.mkGoPrivateModule pkgs {
  #     pname = "tundra-foo"; version = "0.1.0"; src = ./.;
  #     vendorHash = "sha256-…";
  #     privateFetch = { kind = "deploy-token";
  #       privatePrefixes = [ "github.com/pleme-io" ];
  #       host = "github.com"; credentialFile = "/nix/store/…"; };
  #   };
  goPrivateModuleBuilder = ./build/go/private-module.nix;
  goPrivateModules = ./build/go/private-modules.nix;
  inherit ((import ./build/go/private-module.nix)) mkGoPrivateModule mkGoPrivateModuleOverlay replaceWithFlakeInputs;

  # ============================================================================
  # GO SERVICE DOCKER IMAGE BUILDER (standalone import path)
  # ============================================================================
  # Minimal, secure OCI images for Go services (Alpine/distroless, non-root,
  # multi-arch, OCI v1.1 labels). Peer of mkNodeDockerImageL2 below.
  #
  # Usage:
  #   goDockerImageBuilder = import "${substrate}/lib/build/go/docker.nix";
  #   img = goDockerImageBuilder.mkGoDockerImage pkgs { name = "svc"; binary = bin; };
  goDockerImageBuilder = ./build/go/docker.nix;

  # ============================================================================
  # HARDENED GO IMAGE BUILDER — the compile-side half of MINIMAL-PRODUCTION-IMAGE
  # ============================================================================
  # mkGoDockerImage takes an already-built binary on faith. This one builds it
  # under enforced compile-time hardening — CGO off by default so there is no
  # libc at all, netgo/osusergo, -trimpath, -s -w — and, since 2026-07-30, under
  # an enforced COMPILER: `goToolchain` plus an eval-time CVE floor, because
  # every other flag here constrains how the source compiles and none of them
  # constrained what compiles it. See build/go/toolchain.nix's header for the
  # incident (48 findings, 1 CRITICAL, from one 152-line shim) and
  # docs/go/go-toolchain.md for the operator face. musl is the CGO escape hatch;
  # glibc is rejected at eval time.
  #
  # NOT claimed, deliberately, because the previous wording rounded both up:
  # PIE is default-OFF on the pure-Go lane (`pie ? (libc == "musl")` — PIE with
  # CGO off yields a binary wanting ld.so, which a scratch base has none of), and
  # "empty build id" is asserted by a conformance predicate whose input `-s`
  # already erased, so it cannot fail. Both are stated as they are, not as they
  # read best.
  #
  # Usage:
  #   hardenedGo = import "${substrate}/lib/build/go/hardened-image.nix" {
  #     goToolchain = substrate.goToolchains.${system}.stable;
  #   };
  #   img = hardenedGo.mkHardenedGoImage pkgs {
  #     name = "svc"; src = ./.; vendorHash = "sha256-..."; version = "1.0.0";
  #   };
  goHardenedImageBuilder = ./build/go/hardened-image.nix;

  # ============================================================================
  # STATIC SPA IMAGE — a distroless OCI image serving a prebuilt SPA, no Dockerfile
  # ============================================================================
  # For the lane where the artifact must be auditable end to end: a Dockerfile's
  # FROM is an opaque blob you inherit, a nix-assembled image's closure is the
  # enumeration. Composes the consuming service's own static musl binary (e.g.
  # hanabi's hanabi-x86_64-unknown-linux-musl) with hardened-base.nix's
  # distroless-static base and mkHardenedGoImageCheck's language-agnostic
  # conformance assertions. Nothing new is compiled and no second check is
  # written.
  #
  # staticRoot defaults to /usr/share/nginx/html with no nginx in the image
  # because a chart mounts a ConfigMap subPath there; see the file header.
  staticSpaImageBuilder = ./build/web/static-spa-image.nix;
  # pkgs pre-applied so the call site matches its sibling mkPackageImage
  # (`lib.mkStaticSpaImage { ... }`), rather than being the one builder in this
  # surface that needs pkgs threaded by hand.
  # fenix/system threaded for the same reason ociHardenedModule above gets them:
  # this builder re-imports hardened-base itself, so without them it instantiates
  # a SECOND, fenix-less copy and oci-push falls back to a cargo that cannot
  # build its edition-2024 tree. The omission surfaced as an edition2024 error in
  # pleme-io-distroless-static-customisation-layer, not here.
  #
  # `goToolchain` rides along for the Go side: mkStaticSpaImage compiles a
  # compat-sh through mkHardenedGoBinary, and that Go shim was the ENTIRE CVE
  # surface of the 2026-07-30 incident image (48 findings, 1 CRITICAL, all Go
  # stdlib). Threading it here makes the pinned compiler the DEFAULT for anything
  # reached through `substrate.lib.${system}` -- no call-site change anywhere.
  mkStaticSpaImage =
    (import ./build/web/static-spa-image.nix { inherit fenix system goToolchain; }).mkStaticSpaImage pkgs;
  inherit ((import ./build/web/static-spa-image.nix { inherit fenix system goToolchain; })) normalizeListenPort;
  inherit ((import ./build/go/hardened-image.nix { inherit goToolchain; }))
    mkHardenedGoBinary mkGoVulnCheck mkHardenedGoImage mkHardenedGoImageCheck;

  # ============================================================================
  # NODE SERVICE DOCKER IMAGE BUILDER (L2, standalone import path) — registry §4f
  # ============================================================================
  # JS-service OCI wrapper mirroring mkGoDockerImage (node interpreter + built
  # app dir, distroless/tini knobs, OCI v1.1 labels). Completes the L2 language
  # coverage (Rust ✓ Go ✓ Node ✓). Distinct from the web `mkNodeDockerImage`
  # (static-SPA-over-hanabi); this one runs a long-running Node service.
  #
  # Usage:
  #   nodeImageBuilder = import "${substrate}/lib/build/docker/node-image.nix";
  #   img = nodeImageBuilder.mkNodeDockerImage pkgs {
  #     name = "svc"; builtApp = npmPkg; entry = "dist/server.js";
  #   };
  nodeDockerImageBuilder = ./build/docker/node-image.nix;

  # ============================================================================
  # GO MONOREPO SOURCE FACTORY (standalone import path)
  # ============================================================================
  # Shared source + ldflags for Go projects that produce multiple binaries
  # from a single repository (e.g., kubernetes/kubernetes → kubelet, kubeadm,
  # kube-apiserver, kube-controller-manager, kube-scheduler, kube-proxy).
  #
  # Extends the Go toolchain story: mkGoTool builds one tool from one repo,
  # mkGoMonorepoSource provides the shared source for multiple binaries.
  #
  # Usage:
  #   mkGoMonorepoSource = (import "${substrate}/lib/go-monorepo.nix").mkGoMonorepoSource;
  #   k8sSrc = mkGoMonorepoSource pkgs {
  #     owner = "kubernetes"; repo = "kubernetes";
  #     version = "1.34.3"; srcHash = "sha256-...";
  #     versionPackage = "k8s.io/component-base/version";
  #   };
  goMonorepoBuilder = ./build/go/monorepo.nix;

  # ============================================================================
  # GO MONOREPO BINARY BUILDER (standalone import path)
  # ============================================================================
  # Builds a single binary from a Go monorepo source (extends mkGoMonorepoSource).
  # Wraps buildGoModule with per-binary metadata: pname, description, homepage,
  # optional shell completions.
  #
  # Usage:
  #   mkGoMonorepoBinary = (import "${substrate}/lib/go-monorepo-binary.nix").mkGoMonorepoBinary;
  #   kubelet = mkGoMonorepoBinary pkgs k8sSrc {
  #     pname = "kubelet";
  #     description = "Kubernetes node agent";
  #   };
  goMonorepoBinaryBuilder = ./build/go/monorepo-binary.nix;

  # ============================================================================
  # GO RELEASE-FLAKE BUILDERS (standalone import paths)
  # ============================================================================
  # The Go peers of the rust*ReleaseFlakeBuilder family — one function →
  # complete flake outputs per Go software kind. Surfaced per-system as
  # substrate.lib.${system}.<name> (this attrset IS substrate.lib.${system}),
  # so generated consumer flakes reference e.g.
  #   substrate.lib.${system}.goToolReleaseFlakeBuilder
  # exactly like the rust equivalents. Release is wired through the
  # language-generic util/release-helpers.nix with language = "go"
  # (pull-model tag-only for libraries; goreleaser/forge for binaries+images).
  #
  # Kind → builder:
  #   CLI tool        → goToolReleaseFlakeBuilder
  #   library         → goLibraryFlakeBuilder        (pull-model, tag-only)
  #   multi-binary    → goWorkspaceReleaseFlakeBuilder
  #   service/daemon  → goServiceFlakeBuilder (+ goServiceModule / goServiceTypedBuilder)
  #   CLI-as-image    → goToolImageFlakeBuilder
  #   GitHub action   → goActionReleaseFlakeBuilder
  goToolReleaseFlakeBuilder = ./build/go/tool-release-flake.nix;
  goLibraryFlakeBuilder = ./build/go/library-flake.nix;
  goWorkspaceReleaseFlakeBuilder = ./build/go/workspace-release-flake.nix;
  goServiceFlakeBuilder = ./build/go/service-flake.nix;
  goServiceModule = ./build/go/service-module.nix;
  goServiceTypedBuilder = ./build/go/service-typed.nix;
  goToolImageFlakeBuilder = ./build/go/tool-image-flake.nix;
  goActionReleaseFlakeBuilder = ./build/go/action-release-flake.nix;

  # Single-source Go devShell (mkGoDevShell — previously inlined ≥3 times).
  goDevenv = ./build/go/devenv.nix;

  # ============================================================================
  # VERSIONED OVERLAY GENERATOR (standalone import path)
  # ============================================================================
  # Generates versioned overlay entries for N tracks × M components, plus
  # default and latest aliases. Eliminates cartesian-product boilerplate.
  #
  # Usage:
  #   mkVersionedOverlay = (import "${substrate}/lib/versioned-overlay.nix").mkVersionedOverlay;
  #   entries = mkVersionedOverlay {
  #     lib = nixpkgs.lib;
  #     tracks = [ "1.30" "1.34" "1.35" ];
  #     defaultTrack = "1.34"; latestTrack = "1.35";
  #     components = { kubelet = { src = k8sPkgs; }; };
  #   };
  versionedOverlay = ./util/versioned-overlay.nix;

  # ============================================================================
  # RUST SERVICE FLAKE BUILDER (standalone import path)
  # ============================================================================
  # Complete multi-system flake outputs for a Rust service.
  # Wraps rust-service.nix + eachSystem + homeManagerModules + nixosModules + overlays.
  #
  # Usage:
  #   outputs = (import "${substrate}/lib/rust-service-flake.nix" {
  #     inherit nixpkgs substrate forge crate2nix;
  #   }) { inherit self; serviceName = "hanabi"; registry = "ghcr.io/pleme-io/hanabi"; };
  rustServiceFlakeBuilder = ./build/rust/service-flake.nix;

  # ============================================================================
  # LEPTOS BUILD FLAKE BUILDER (standalone import path)
  # ============================================================================
  # Complete multi-system flake outputs for a Leptos web application.
  # Wraps leptos-build.nix + eachSystem + overlays for zero-boilerplate consumer
  # flakes. Produces SSR binary, CSR WASM bundle, Docker images, and dev shell.
  #
  # Usage:
  #   outputs = (import "${substrate}/lib/leptos-build-flake.nix" {
  #     inherit nixpkgs substrate;
  #   }) { inherit self; name = "lilitu-web"; };
  leptosBuildFlakeBuilder = ./build/rust/leptos-build-flake.nix;

  # ============================================================================
  # CLOUDFLARE WORKER FLAKE BUILDER (standalone import path)
  # ============================================================================
  # Complete multi-system flake outputs for a worker-rs Cloudflare Worker.
  # Wraps a `crate-type = ["cdylib"]` Rust crate into a flake that produces
  # a deployable Worker artifact (WASM + JS shim) via worker-build, plus
  # build / deploy / dev / secret-put apps and a fenix-based dev shell.
  # Companion: cloudflareHeadlessBlogTemplate (in infra/) for the matching
  # Pangea infra body.
  #
  # Usage:
  #   outputs = (import "${substrate}/lib/build/rust/cloudflare-worker-flake.nix" {
  #     inherit nixpkgs substrate fenix;
  #   }) { inherit self; name = "my-webhook"; cratePath = "crates/my-webhook"; };
  cloudflareWorkerFlakeBuilder = ./build/rust/cloudflare-worker-flake.nix;

  # ============================================================================
  # RUST STATIC SITE FLAKE BUILDER (standalone import path)
  # ============================================================================
  # Generic Rust → static HTML site generator pattern. Wraps a Rust binary
  # that, when run, fetches from a CMS and emits a `dist/` directory of
  # static HTML + assets suitable for Cloudflare Pages / Netlify / S3.
  # Pairs with cloudflarePagesDeployHelpers below for the deploy half.
  #
  # Usage:
  #   outputs = (import "${substrate}/lib/build/rust/rust-static-site-flake.nix" {
  #     inherit nixpkgs substrate fenix;
  #   }) { inherit self; name = "my-blog"; sitegenBin = "my-blog-sitegen";
  #        sitegenCrate = "my-blog-app"; };
  rustStaticSiteFlakeBuilder = ./build/rust/rust-static-site-flake.nix;

  # ============================================================================
  # CLOUDFLARE PAGES DEPLOY HELPERS (standalone import path)
  # ============================================================================
  # Pure wrapper over `wrangler pages deploy` exposed as Nix apps. No build
  # logic of its own — composes with rustStaticSiteFlakeBuilder which
  # produces `dist/`. Provides mkDeployApp, mkDeployAppFromDrv, and
  # mkDeployHookApp for the three common deploy shapes.
  #
  # Usage (inside consumer's mkPerSystem):
  #   pagesDeploy = import "${substrate}/lib/build/web/cloudflare-pages-deploy.nix" {
  #     inherit pkgs;
  #   };
  #   apps.pages-deploy = pagesDeploy.mkDeployApp {
  #     projectName = "zuihitsu"; distDir = "dist"; branch = "main";
  #   };
  cloudflarePagesDeployHelpers = ./build/web/cloudflare-pages-deploy.nix;

  # ============================================================================
  # LEPTOS APP SCAFFOLD (standalone import path)
  # ============================================================================
  # Generate a complete Leptos PWA project structure from a declaration.
  # Implements convergence computing: declare -> scaffold -> build -> deploy.
  #
  # Usage:
  #   scaffold = import "${substrate}/lib/leptos-app-scaffold.nix" { inherit lib; };
  #   files = scaffold.generate {
  #     name = "my-app";
  #     displayName = "My App";
  #     features = [ "auth" "pwa" "i18n" ];
  #   };
  #
  # Templates: scaffold.templates.{minimal,standard,product,internal}
  leptosAppScaffold = ./build/rust/leptos-app-scaffold.nix;

  # ============================================================================
  # RUST SERVICE SCAFFOLD (Axum backend)
  # ============================================================================
  # Generate a complete Axum backend service with GraphQL/REST, DB, auth, health.
  # Usage: scaffold = import "${substrate}/lib/rust-service-scaffold.nix" { inherit lib; };
  #        app = scaffold.generate ({ name = "my-svc"; } // scaffold.templates.graphql);
  # Templates: scaffold.templates.{minimal,api,graphql,full}
  rustServiceScaffold = ./build/rust/rust-service-scaffold.nix;

  # ============================================================================
  # RUST TOOL SCAFFOLD (Clap CLI)
  # ============================================================================
  # Generate a complete Clap CLI tool with config, completions, MCP.
  # Usage: scaffold = import "${substrate}/lib/rust-tool-scaffold.nix" { inherit lib; };
  #        app = scaffold.generate ({ name = "my-tool"; } // scaffold.templates.standard);
  # Templates: scaffold.templates.{minimal,standard,mcp}
  rustToolScaffold = ./build/rust/rust-tool-scaffold.nix;

  # ============================================================================
  # DIOXUS APP SCAFFOLD (Desktop/Mobile)
  # ============================================================================
  # Generate a complete Dioxus desktop/mobile app with routing and theme.
  # Usage: scaffold = import "${substrate}/lib/dioxus-app-scaffold.nix" { inherit lib; };
  #        app = scaffold.generate ({ name = "my-app"; } // scaffold.templates.desktop);
  # Templates: scaffold.templates.{desktop,mobile,full}
  dioxusAppScaffold = ./build/rust/dioxus-app-scaffold.nix;

  # ============================================================================
  # GPU APP SCAFFOLD (garasu+egaku+madori)
  # ============================================================================
  # Generate a complete GPU-rendered application using the pleme GPU stack.
  # Usage: scaffold = import "${substrate}/lib/gpu-app-scaffold.nix" { inherit lib; };
  #        app = scaffold.generate ({ name = "my-gpu"; } // scaffold.templates.minimal);
  # Templates: scaffold.templates.{minimal,editor,media,full}
  gpuAppScaffold = ./build/rust/gpu-app-scaffold.nix;

  # ============================================================================
  # RUBY GEM SCAFFOLD (Library/Pangea provider)
  # ============================================================================
  # Generate a complete Ruby gem or Pangea IaC provider with RSpec.
  # Usage: scaffold = import "${substrate}/lib/ruby-gem-scaffold.nix" { inherit lib; };
  #        app = scaffold.generate ({ name = "my-gem"; } // scaffold.templates.library);
  # Templates: scaffold.templates.{library,pangea}
  rubyGemScaffold = ./build/ruby/ruby-gem-scaffold.nix;

  # ============================================================================
  # RUST LIBRARY BUILDER (from rust-library.nix)
  # ============================================================================
  # Standalone module for crates.io Rust library SDLC (build, check, publish).
  # Usage: import "${substrate}/lib/rust-library.nix" { inherit system nixpkgs; nixLib = substrate; crate2nix = inputs.crate2nix; };
  rustLibraryBuilder = ./build/rust/library.nix;

  # ============================================================================
  # RUST LIBRARY FLAKE BUILDER (multi-system, zero-boilerplate)
  # ============================================================================
  # Companion to rustToolReleaseFlakeBuilder — emits packages/devShells/apps
  # across all 4 systems plus overlays.default in one call. Replaces the
  # ~30-line eachSystem boilerplate every Rust library flake currently carries
  # (and the single-system bug those flakes accidentally encoded).
  #
  # Usage:
  #   outputs = (import "${substrate}/lib/rust-library-flake.nix" {
  #     inherit nixpkgs crate2nix fenix;
  #   }) { libraryName = "shikumi"; src = self; };
  rustLibraryFlakeBuilder = ./build/rust/library-flake.nix;

  # ============================================================================
  # ENGATE CONSUMER FLAKE BUILDER (typed producer↔consumer attach primitive)
  # ============================================================================
  # Wraps rustLibraryFlakeBuilder with engate-specific CI gates: enforces
  # presence of attestation fixtures per declared (defengate ...) spec, adds
  # a `nix run .#engate-verify` app that re-runs the attestation chain, and
  # surfaces the engate spec list as a flake attr so the fleet-wide audit job
  # can enumerate every declared engate point across the org.
  #
  # See `pleme-io/engate` for the runtime crates + `pleme-io/CLAUDE.md`
  # ★★ engate section (engate M5 — pending promotion to canonical fleet-wide
  # primitive once M6 fleet migration completes).
  #
  # Usage:
  #   outputs = (import "${substrate}/lib/build/rust/engate-flake.nix" {
  #     inherit nixpkgs crate2nix fenix substrate;
  #   }) {
  #     libraryName = "my-engate-consumer";
  #     src = self;
  #     engateSpecs = [
  #       { name = "..."; attestationFixture = "fixtures/...engate.json"; }
  #     ];
  #   };
  engateFlakeBuilder = ./build/rust/engate-flake.nix;

  # ============================================================================
  # MAESTRO STACK CONSUMER FLAKE BUILDER (typed whole-stack composition)
  # ============================================================================
  # Wraps rustLibraryFlakeBuilder with maestro-specific outputs: per-stack
  # `nix run .#stack-<name>` launchers + `stack-<name>-verify` attestation
  # checks, plus a `passthru.stackSpecs` flake attr the fleet-wide
  # `maestro fleet-audit` job enumerates.
  #
  # See `pleme-io/maestro` for the runtime crates + the canonical fleet
  # default stacks at `pleme-io/maestro/stacks/`. The companion
  # `engateFlakeBuilder` covers individual producer↔consumer attaches;
  # `maestroFlakeBuilder` covers the whole-stack composition that contains
  # many engate attaches plus orchestration.
  #
  # Usage:
  #   outputs = (import "${substrate}/lib/build/rust/maestro-flake.nix" {
  #     inherit nixpkgs crate2nix fenix substrate;
  #   }) {
  #     libraryName = "my-consumer";
  #     src = self;
  #     stackSpecs = [
  #       { name = "mado-default"; path = "stacks/mado-default.yaml"; }
  #     ];
  #   };
  maestroFlakeBuilder = ./build/rust/maestro-flake.nix;

  # ============================================================================
  # FLEET APP MODULE TRIO (NixOS + Darwin + HM, single factory call)
  # ============================================================================
  # Every operator-facing pleme-io fleet app (mado, tear, frost, frostmourne,
  # escriba, ayatsuri, namimado, …) ships its module trio via this factory.
  # Codifies the uniform operator surface:
  #
  #   programs.<name>.enable
  #   programs.<name>.tier         — bare | discovered | default
  #   programs.<name>.extraSettings — typed YAML overlay
  #   programs.<name>.manageConfig — write the rendered YAML?
  #   programs.<name>.package      — override the installed derivation
  #
  # Tier semantics match shikumi::TieredConfig — every fleet app's
  # Rust config struct implements the trait + every fleet app's nix
  # module passes the tier through via `<NAME>_TIER` env var.
  #
  # Theme uniformity: every app's default tier reads from
  # ishou_tokens::FleetDefaults::prescribed() so the fleet shares one
  # canonical look + behavior baseline.
  #
  # Usage in a fleet app's flake:
  #
  #   let trio = (import "${inputs.substrate}/lib/build/nix/fleet-app-module.nix" {
  #     inherit (inputs.nixpkgs) lib;
  #   }) {
  #     name = "escriba";
  #     package = self.packages.${system}.default;
  #     configRelPath = "escriba/escriba.yaml";
  #   };
  #   in { homeManagerModules.default = trio.homeManager;
  #         nixosModules.default = trio.nixos;
  #         darwinModules.default = trio.darwin; }
  fleetAppModule = ./build/nix/fleet-app-module.nix;

  # ============================================================================
  # RUST LIBRARY WORKSPACE BUILDER (multi-crate, no binary)
  # ============================================================================
  # The dual of rustWorkspaceReleaseBuilder on the library side: a Cargo
  # workspace where every member is a library (umbrella + types + domain
  # crates), no binary. Exposes per-member packages plus workspace-wide
  # check-all/regenerate apps.
  #
  # Usage:
  #   outputs = (import "${substrate}/lib/rust-library-workspace-flake.nix" {
  #     inherit nixpkgs crate2nix fenix;
  #   }) {
  #     workspaceName = "shigoto";
  #     members = [ "shigoto" "shigoto-types" "shigoto-dag" ... ];
  #     defaultMember = "shigoto";
  #     src = self;
  #   };
  rustLibraryWorkspaceBuilder = ./build/rust/library-workspace.nix;
  rustLibraryWorkspaceFlakeBuilder = ./build/rust/library-workspace-flake.nix;

  # ============================================================================
  # RUST TOOL RELEASE BUILDER (standalone import path)
  # ============================================================================
  # Cross-platform CLI tool builds + GitHub releases.
  # Builds for aarch64-apple-darwin, x86_64-apple-darwin (only while the
  # consumer's nixpkgs instantiates x86_64-darwin; 26.11 does not),
  # x86_64-unknown-linux-musl and aarch64-unknown-linux-musl.
  #
  # Usage:
  #   outputs = (import "${substrate}/lib/rust-tool-release-flake.nix" {
  #     inherit nixpkgs crate2nix flake-utils;
  #   }) { toolName = "kindling"; src = self; repo = "pleme-io/kindling"; };
  rustToolReleaseBuilder = ./build/rust/tool-release.nix;
  rustToolReleaseFlakeBuilder = ./build/rust/tool-release-flake.nix;

  # ============================================================================
  # MCP SERVER FLAKE BUILDER (standalone import path)
  # ============================================================================
  # Thin specialization of rustToolReleaseFlakeBuilder that bakes in
  # kaname-based MCP-server-flavored defaults (withMcp=true, mcpSubcommand="mcp",
  # description prefix). Pre-fills the trio's HM module so consumers get the
  # `<toolName>-mcp` shim wired automatically via
  # `programs.<toolName>.enableMcpBin = true;`.
  #
  # Usage:
  #   outputs = (import "${substrate}/lib/mcp-server-flake.nix" {
  #     inherit nixpkgs crate2nix flake-utils;
  #   }) { toolName = "narsil-mcp"; src = self; repo = "pleme-io/narsil-mcp"; };
  mcpServerFlakeBuilder = ./build/rust/mcp-server-flake.nix;

  # ============================================================================
  # RUST LAMBDA BUILDER (from build/rust/lambda.nix)
  # ============================================================================
  # Package a cross-compiled `bootstrap` binary into an AWS Lambda zip.
  # Pairs with tool-release-flake.nix (which produces the musl binary) and
  # with service/lambda-deploy.nix (which runs the deploy flow).
  # Usage (from a flake):
  #   lambda = import "${substrate}/lib/build/rust/lambda.nix" { inherit nixpkgs; };
  #   zip = lambda.mkLambdaZip { inherit pkgs name binary architecture; };
  # The resulting zip is content-addressed; hand it to the typescape as
  # LambdaZipSource::LocalBuild { nix_ref = "github:repo#lambda-zip"; }.
  rustLambdaBuilder = ./build/rust/lambda.nix;

  # ============================================================================
  # LAMBDA DEPLOY APP (from service/lambda-deploy.nix)
  # ============================================================================
  # `nix run .#deploy` app that: nix-builds the zip, stages it at a stable
  # path inside the workspace, computes base64-sha256 content hash,
  # and runs `tofu apply` with ZIP_LOCAL_PATH + ZIP_SOURCE_HASH env vars.
  # Pairs with `Pangea::Architectures::LambdaDeployment.build`, which
  # reads those env vars and threads them into `aws_s3_object.etag` +
  # `aws_lambda_function.source_code_hash` for content-addressed
  # upload + redeploy. One command; zero operator shell dance.
  # Usage:
  #   lambdaDeploy = import "${substrate}/lib/service/lambda-deploy.nix" { inherit pkgs; };
  #   apps.<sys>.deploy = lambdaDeploy.mkLambdaDeployApp { name; workspacePath; zipSource; };
  lambdaDeployBuilder = ./service/lambda-deploy.nix;

  # ============================================================================
  # TYPESCRIPT LIBRARY BUILDER (from typescript-library.nix)
  # ============================================================================
  # Standalone module for TypeScript library SDLC (build, check-all, devShell).
  # Usage: import "${substrate}/lib/typescript-library.nix" { inherit system nixpkgs dream2nix; };
  typescriptLibraryBuilder = ./build/typescript/library.nix;

  # ============================================================================
  # TYPESCRIPT LIBRARY FLAKE BUILDER (standalone import path)
  # ============================================================================
  # Complete multi-system flake outputs for a TypeScript library.
  # Wraps typescript-library.nix + eachSystem for zero-boilerplate consumer flakes.
  #
  # Usage:
  #   outputs = (import "${substrate}/lib/typescript-library-flake.nix" {
  #     inherit nixpkgs dream2nix substrate;
  #   }) { inherit self; name = "pleme-ui-components"; };
  typescriptLibraryFlakeBuilder = ./build/typescript/library-flake.nix;

  # ============================================================================
  # HOME-MANAGER SERVICE HELPERS (standalone import — no pkgs/system needed)
  # ============================================================================
  # Reusable patterns for daemon + MCP tool services (zoekt-mcp, codesearch, etc.).
  # Unlike other substrate exports, this is a standalone file path — consumers
  # import it directly with `{ lib }` since it only needs nixpkgs lib functions.
  #
  # Usage:
  #   hmHelpers = import "${substrate}/lib/hm-service-helpers.nix" { lib = nixpkgs.lib; };
  hmServiceHelpers = ./hm/service-helpers.nix;

  # ============================================================================
  # HOME-MANAGER FLAKE FRAGMENT HELPERS (standalone import — no pkgs/system needed)
  # ============================================================================
  # Option types and activation script generator for nix-place flake fragment
  # composition. Any blackmatter module can contribute fragments to any directory.
  #
  # Usage:
  #   fragmentHelpers = import "${substrate}/lib/hm/flake-fragment-helpers.nix" { lib = nixpkgs.lib; };
  #   imports = [ (fragmentHelpers.mkFlakeFragmentModule {}) ];  # uses pkgs.nix-place from overlay
  hmFlakeFragmentHelpers = ./hm/flake-fragment-helpers.nix;

  # ============================================================================
  # HOME-MANAGER CLAUDE.MD HELPERS (standalone import — no pkgs/system needed)
  # ============================================================================
  # Composable CLAUDE.md deployment at every directory level.
  # Any blackmatter module can contribute content to any directory path.
  #
  # Usage:
  #   claudeMdHelpers = import "${substrate}/lib/hm/claude-md-helpers.nix" { lib = nixpkgs.lib; };
  #   imports = [ (claudeMdHelpers.mkClaudeMdModule {}) ];
  hmClaudeMdHelpers = ./hm/claude-md-helpers.nix;

  # ============================================================================
  # NIXOS SERVICE HELPERS (standalone import — no pkgs/system needed)
  # ============================================================================
  # Reusable patterns for NixOS modules: systemd services, firewall rules,
  # kernel configuration, kubeconfig setup, and VM tests.
  #
  # Usage:
  #   nixosHelpers = import "${substrate}/lib/nixos-service-helpers.nix" { lib = nixpkgs.lib; };
  nixosServiceHelpers = ./hm/nixos-service-helpers.nix;

  # ============================================================================
  # TEST HELPERS (standalone import — no pkgs/system needed)
  # ============================================================================
  # Pure Nix evaluation test infrastructure for NixOS and home-manager modules.
  # Tests run as pure Nix evaluation — no VMs, no builds, instant results.
  #
  # Provides: mkTest, runTests, mkNixOSModuleStubs, evalNixOSModule,
  #           mkProfileEvalCheck
  #
  # Usage:
  #   testHelpers = import "${substrate}/lib/test-helpers.nix" { lib = nixpkgs.lib; };
  #   tests.unit = testHelpers.runTests [
  #     (testHelpers.mkTest "my-test" (1 + 1 == 2) "math works")
  #   ];
  testHelpers = ./util/test-helpers.nix;

  # ============================================================================
  # RUBY GEM BUILDER (standalone import path)
  # ============================================================================
  # Per-system Ruby gem builder (follows rust-library.nix pattern).
  # Takes system-level deps, returns a function that produces { devShells, apps }.
  #
  # Usage:
  #   rubyGem = import "${substrate}/lib/ruby-gem.nix" {
  #     inherit nixpkgs system ruby-nix substrate forge;
  #   };
  #   outputs = rubyGem { inherit self; name = "pangea-core"; };
  rubyGemBuilder = ./build/ruby/gem.nix;

  # ============================================================================
  # RUBY GEM FLAKE BUILDER (standalone import path)
  # ============================================================================
  # Complete multi-system flake outputs for a Ruby gem library.
  # Wraps ruby-gem.nix + eachSystem for zero-boilerplate consumer flakes.
  #
  # Usage:
  #   outputs = (import "${substrate}/lib/ruby-gem-flake.nix" {
  #     inherit nixpkgs ruby-nix flake-utils substrate forge;
  #   }) { inherit self; name = "pangea-core"; };
  rubyGemFlakeBuilder = ./build/ruby/gem-flake.nix;

  # ============================================================================
  # PANGEA INFRASTRUCTURE BUILDER (standalone import path)
  # ============================================================================
  # Per-system Pangea infrastructure project builder (follows ruby-gem.nix pattern).
  # Takes system-level deps, returns a function that produces { devShells, apps }.
  # Apps: validate, plan, apply, destroy, init, test, drift, regen.
  #
  # Usage:
  #   pangeaInfra = import "${substrate}/lib/pangea-infra.nix" {
  #     inherit nixpkgs system ruby-nix substrate forge;
  #   };
  #   outputs = pangeaInfra { inherit self; name = "my-infra"; };
  pangeaInfraBuilder = ./infra/pangea-infra.nix;

  # ============================================================================
  # PANGEA INFRASTRUCTURE FLAKE BUILDER (standalone import path)
  # ============================================================================
  # Complete multi-system flake outputs for a Pangea infrastructure project.
  # Wraps pangea-infra.nix + eachSystem for zero-boilerplate consumer flakes.
  #
  # Usage:
  #   outputs = (import "${substrate}/lib/pangea-infra-flake.nix" {
  #     inherit nixpkgs ruby-nix flake-utils substrate forge;
  #   }) { inherit self; name = "my-infra"; };
  pangeaInfraFlakeBuilder = ./infra/pangea-infra-flake.nix;

  # ============================================================================
  # FLEET + PANGEA INFRASTRUCTURE BUILDER (standalone import path)
  # ============================================================================
  # Per-system Fleet + Pangea infrastructure project builder. Extends
  # pangea-infra.nix with Fleet DAG orchestration. Generates fleet.yaml
  # from Nix attrsets (shikumi pattern), wraps fleet+pangea+tofu into apps.
  #
  # Apps: flow-{name} (per-flow), flow-list, plan, apply, destroy, validate,
  #       test, drift, regen.
  #
  # Usage:
  #   fleetPangeaInfra = import "${substrate}/lib/infra/fleet-pangea-infra.nix" {
  #     inherit nixpkgs system ruby-nix substrate forge;
  #     fleet = inputs.fleet;
  #   };
  #   outputs = fleetPangeaInfra {
  #     inherit self;
  #     name = "my-infra";
  #     flows = { deploy = { ... }; };
  #   };
  fleetPangeaInfraBuilder = ./infra/fleet-pangea-infra.nix;

  # ============================================================================
  # FLEET + PANGEA INFRASTRUCTURE FLAKE BUILDER (standalone import path)
  # ============================================================================
  # Complete multi-system flake outputs for a Fleet + Pangea infrastructure
  # project. Wraps fleet-pangea-infra.nix + eachSystem for zero-boilerplate.
  #
  # Usage:
  #   outputs = (import "${substrate}/lib/fleet-pangea-infra-flake.nix" {
  #     inherit nixpkgs ruby-nix flake-utils substrate forge fleet;
  #   }) { inherit self; name = "my-infra"; flows = { ... }; };
  fleetPangeaInfraFlakeBuilder = ./infra/fleet-pangea-infra-flake.nix;

  # ============================================================================
  # GATED PANGEA WORKSPACE BUILDER (standalone import path)
  # ============================================================================
  # Wraps pangea-workspace.nix with RSpec test gates. Infrastructure is NEVER
  # instantiated without passing the full test suite.
  #
  # Usage:
  #   mkGatedPangeaWorkspace = import "${substrate}/lib/infra/gated-pangea-workspace.nix" {
  #     inherit pkgs; pangea = ...; ruby = pkgs.ruby_3_3;
  #   };
  #   workspace = mkGatedPangeaWorkspace {
  #     name = "k3s-dev"; architecture = "k3s_cluster_iam";
  #     architecturesSrc = inputs.pangea-architectures;
  #   };
  gatedPangeaWorkspaceBuilder = ./infra/gated-pangea-workspace.nix;

  # ============================================================================
  # MUTATING-VERB RETIREMENT (standalone import path)
  # ============================================================================
  # ★★ MODULARIZE, DON'T DELETE + ★★ PLATFORM-MEDIATED INFRASTRUCTURE.
  #
  # The ONE typed surface every Pangea builder here uses to retire a hand-run
  # mutating verb (`apply` / `destroy` / `init` / a mutating fleet flow). A
  # retired verb's app still exists and still resolves; its program becomes a
  # refusal derived from the declaration's own fields, naming the
  # declare-and-observe replacement path. Resolves at EVAL time — no runtime
  # flag, env var or argument can satisfy it.
  #
  # Honoured by: pangea-infra.nix, pangea-infra-flake.nix,
  # fleet-pangea-infra.nix, fleet-pangea-infra-flake.nix,
  # constellation-platform-infra.nix, gated-pangea-workspace.nix (and thus
  # infra-sdlc.nix). Default is `enable = true` for every verb, so an existing
  # consumer that never mentions `mutatingVerbs` is byte-for-byte unchanged.
  #
  # Usage (consumer side, on any of the builders above):
  #   mutatingVerbs.apply = {
  #     enable    = false;
  #     retiredOn = "2026-07-27";
  #     executes  = "pangea bulk apply -> OpenTofu apply against S3 state";
  #     reason    = "optional extra WHY prose";   # optional
  #   };
  #
  # Usage (builder side):
  #   mv = import "${substrate}/lib/infra/mutating-verbs.nix" { inherit lib; };
  #   apps = mv.retireApps {
  #     inherit pkgs name mutatingVerbs;
  #     verbs = [ "plan" "apply" "destroy" ];
  #   } rawApps;
  mutatingVerbsBuilder = ./infra/mutating-verbs.nix;

  # Pure eval tests for the above (identity-when-enabled + validator
  # negatives). `(import mutatingVerbsTests { inherit lib; }).asCheck pkgs`.
  mutatingVerbsTests = ./infra/tests/mutating-verbs-test.nix;

  # ============================================================================
  # INFRASTRUCTURE SDLC (standalone import path)
  # ============================================================================
  # Complete lifecycle apps for gated Pangea workspaces. Encapsulates the full
  # cycle: rspec → plan → apply → inspec → destroy as reusable nix apps.
  #
  # Usage:
  #   mkInfraSdlc = import "${substrate}/lib/infra/infra-sdlc.nix" {
  #     inherit pkgs; pangea = ...; ruby = pkgs.ruby_3_3;
  #   };
  #   apps = mkInfraSdlc {
  #     name = "k3s-dev"; architecture = "k3s_cluster_iam";
  #     architecturesSrc = inputs.pangea-architectures;
  #   };
  #   # Gets: cycle, cycle-destroy, drift, validate, test, plan, apply, verify,
  #   #        deploy, plan-ungated, apply-ungated, destroy, show, status, ...
  infraSdlcBuilder = ./infra/infra-sdlc.nix;

  # ============================================================================
  # AMI BUILD PIPELINE (from infra/ami-build.nix)
  # ============================================================================
  # Reusable AMI build + test pipeline apps using ami-forge + Packer.
  # Generates 7 nix run apps: build, build-tested, build-vpn-tested,
  # build-full, boot-test, vpn-test, status.
  #
  # Usage:
  #   amiBuild = import "${substrate}/lib/infra/ami-build.nix" { inherit pkgs; };
  #   apps = amiBuild.mkAmiBuildApps {
  #     forgePackage = inputs.ami-forge.packages.${system}.default;
  #     packerTemplate = self.packages.${system}.packer-template;
  #     ssmParameter = "/my/ssm/param";
  #   };
  #   packages.packer-template = amiBuild.mkPackerTemplate {
  #     amiName = "my-ami";
  #     flakeRef = "github:my-org/my-profiles#builder";
  #     provisionerScript = [ "nixos-rebuild switch --flake $FLAKE_REF" ];
  #   };
  amiBuildBuilder = ./infra/ami-build.nix;

  # ============================================================================
  # NIXOS AWS AMI BUILDER (from build/nixos/aws-ami.nix)
  # ============================================================================
  # `mkNixosAwsAmi` — reusable "NixOS-system-closure → AWS AMI" primitive.
  # Wraps the nixos-rebuild → Packer → snapshot flow so any pleme-io NixOS
  # configuration can turn into an AMI with one call. Integrates directly
  # with arch-synthesizer's `AmiConventionDecl` (`.name()`, `.all_tags()`).
  #
  # Two modes:
  #   - "packer" (default) — emits a Packer JSON template identical in shape
  #                          to what platform-packer renders today. Zero-cost
  #                          adoption for kindling-profiles.
  #   - "direct"           — interface for future nixos-generators + `aws ec2`
  #                          registration path. Stubbed with documented TODO.
  #
  # Standalone import:
  #   nixosAwsAmiBuilder = import "${substrate}/lib/build/nixos/aws-ami.nix" { inherit pkgs; };
  #   ami = nixosAwsAmiBuilder {
  #     nixosSystem  = "github:pleme-io/kindling-profiles#ami-builder";
  #     amiName      = "quero-platform-builder-2026-04-19-154530";
  #     amiTags      = { ManagedBy = "pangea"; Platform = "quero"; Role = "builder"; };
  #     architecture = "arm64";
  #     region       = "us-east-1";
  #     mode         = "packer";
  #   };
  #   # ami.packerTemplate is a /nix/store/....pkr.json — feed to `packer build`.
  mkNixosAwsAmi = import ./build/nixos/aws-ami.nix { inherit pkgs; };
  nixosAwsAmiBuilder = ./build/nixos/aws-ami.nix;

  # ============================================================================
  # CLOUDWATCH METRIC PUBLISHER (from infra/cloudwatch-metric-publisher.nix)
  # ============================================================================
  # Reusable NixOS module that publishes custom CloudWatch metrics on a
  # systemd timer cadence. Feeds custom alarms (e.g. arch-synthesizer
  # `AtticQuiescentTriggerDecl` / `BuilderQuiescentTriggerDecl`) so the
  # alarm fires as soon as the metric goes to zero.
  #
  # Usage (in a NixOS config for an AMI):
  #   imports = [ (import "${substrate}/lib/infra/cloudwatch-metric-publisher.nix") ];
  #   pleme.metrics = {
  #     enable = true;
  #     publishers.atticWriteCount = {
  #       namespace = "Pleme/Attic";
  #       metricName = "WriteCount";
  #       intervalSecs = 10;
  #       command = "ss -tHn state established '( sport = :8080 or sport = :443 )' | wc -l | tr -d ' '";
  #     };
  #   };
  cloudwatchMetricPublisherModule = ./infra/cloudwatch-metric-publisher.nix;

  # ============================================================================
  # RUBY BUILD HELPERS (from ruby-build.nix)
  # ============================================================================
  # Build Docker images, regenerate gemset.nix, push/release Ruby services.
  #
  # Example (full service with Docker image):
  #   apps = substrateLib.mkRubyServiceApps {
  #     srcDir = self;
  #     imageOutput = "dockerImage";
  #     registry = "ghcr.io/myorg/my-ruby-app";
  #     name = "my-ruby-app";
  #   };
  #   # Adds: regen:my-ruby-app, push:my-ruby-app, release:my-ruby-app
  #
  # Example (gem library — regen only):
  #   apps.regen = substrateLib.mkRubyRegenApp {
  #     srcDir = self;
  #     name = "my-gem";
  #   };
  inherit (rubyBuildModule)
    mkRubyDockerImage
    mkRubyRegenApp
    mkRubyPushApp
    mkRubyServiceApps
    mkRubyGemBumpApp
    mkRubyGemBuildApp
    mkRubyGemPushApp
    mkRubyGemApps;

  # ============================================================================
  # HELM CHART BUILD HELPERS (from helm-build.nix)
  # ============================================================================
  # Lint, package, push, and release Helm charts to OCI registries.
  # Use mkHelmSdlcApps for a single chart, mkHelmAllApps for multiple.
  #
  # Example (single chart):
  #   apps = substrateLib.mkHelmSdlcApps {
  #     name = "pleme-microservice";
  #     chartDir = ./charts/pleme-microservice;
  #     libChartDir = ./charts/pleme-lib;
  #   };
  #
  # Example (all charts):
  #   apps = substrateLib.mkHelmAllApps {
  #     libChartDir = ./charts/pleme-lib;
  #     charts = [
  #       { name = "pleme-microservice"; chartDir = ./charts/pleme-microservice; }
  #       { name = "pleme-worker"; chartDir = ./charts/pleme-worker; }
  #     ];
  #   };
  #
  # Example (render tests — wraps a typed render-test binary, zero shell logic):
  #   charttest = pkgs.buildGoModule { … src = ./tools/charttest; … };
  #   apps = substrateLib.mkHelmRenderTestApps {
  #     cmd = "${charttest}/bin/charttest";
  #     configArg = "--config charttest.yaml";
  #   };
  #   # nix run .#unittest        (binary runs helm-unittest over the configured charts)
  #   # nix run .#render-check    (binary runs the non-zero-manifest gate)
  #   # nix run .#render-test-ci  (both, with a JSON receipt + exit 0/1/2)
  #
  # Internal chart DISTRIBUTION (ghcr is only the public export):
  #   charts = substrateLib.mkHelmChartPackages { charts = chartDefs; libChartDir = ./charts/pleme-lib; };
  #   repo   = substrateLib.mkHelmRepo { charts = charts; };   # repository ? "pleme-io/charts"
  #   # $out/layout = ONE OCI image layout, ref.name "<chart>:<tag>"; porto mounts
  #   # { repository = "pleme-io/charts"; layout = "${repo}/layout"; } and serves
  #   # oci://charts.pleme.internal/pleme-io/charts/<chart>; $out/charts.json lists digests.
  #   # Public export: oci-push push --layout ${repo}/layout --registry ghcr.io --image pleme-io/charts
  inherit (helmBuildModule)
    mkHelmBumpApp
    mkHelmSdlcApps
    mkHelmAllApps
    mkHelmChartPackages
    mkHelmChart
    mkHelmRepo
    mkHelmRender
    mkHelmRelease
    mkHelmRenderTestApps;
  inherit (kindRunModule) mkKindRun mkKindRunApp;
  kindRun = kindRunModule.runner;
  # Note: mkHelmLintApp/PackageApp/PushApp/ReleaseApp/TemplateApp were
  # listed historically but never defined in helm-build.nix; the typed
  # SDLC entry points are mkHelmSdlcApps + mkHelmAllApps.

  # ============================================================================
  # RUST DEV ENVIRONMENT (from rust-devenv.nix)
  # ============================================================================
  # Standalone Rust devShell builder with optional tool sets.
  # Use when you need a dev environment without the full rust-service.nix pipeline.
  #
  # Requires substrate rust overlay applied to pkgs (for fenixRustToolchain).
  #
  # Example:
  #   devShells.default = substrateLib.mkRustDevShell {
  #     withSqlite = true;
  #     withHelm = true;
  #     extraPackages = [ pkgs.protobuf ];
  #   };
  inherit (rustDevenvModule) mkRustDevShell;

  # The native libs a cargo-built test binary can link in a dev shell, plus
  # the loader path that lets it RUN (lib/build/rust/test-runtime-libs.nix).
  # `testRuntimeLibs pkgs` answers { libs, path, prependHook }.
  testRuntimeLibs = import ./build/rust/test-runtime-libs.nix;

  # ============================================================================
  # GO LIBRARY CHECK BUILDER (standalone import path)
  # ============================================================================
  # Verifies a Go library compiles without producing a binary.
  # For external SDK repos where you want build verification as a Nix derivation.
  #
  # Usage:
  #   goLibCheckBuilder = import "${substrate}/lib/go-library-check.nix";
  #   sdk-check = goLibCheckBuilder.mkGoLibraryCheck pkgs {
  #     pname = "my-sdk"; version = "1.0"; src = ...; vendorHash = "sha256-...";
  #   };
  goLibraryCheckBuilder = ./build/go/library-check.nix;

  # Instantiated version (requires pkgs from substrate)
  inherit ((import ./build/go/library-check.nix)) mkGoLibraryCheck mkGoLibraryCheckOverlay;

  # ============================================================================
  # PYTHON PROJECT BUILDER (from build/python/project.nix)
  # ============================================================================
  # The entry for a Python repository: packages, checks, apps, dev shell and,
  # for a service, a hardened image, from its own uv.lock.
  #
  # Usage:
  #   project = substrateLib.mkPythonProject { src = ./.; kind = "service"; };
  # or as a whole flake:
  #   outputs = { self, substrate, ... }: substrate.python.service { src = self; };
  # mkPythonWorkspace takes a repository of several projects, named in its neat.toml:
  #   outputs = { self, substrate, ... }: substrate.python.workspace { src = self; };
  pythonProjectBuilder = ./build/python/project.nix;
  pythonProjectFlakeBuilder = ./build/python/project-flake.nix;

  inherit (
    if pythonInputs == null then
      throw "mkPythonProject, mkPythonWorkspace: pass `pythonInputs` ({ uv2nix, pyproject-nix, pyproject-build-systems }), or take it from substrate.lib.<system> or substrate.libFor"
    else
      (import ./build/python/project.nix {
        inherit pkgs;
        inherit (pythonInputs) uv2nix pyproject-nix pyproject-build-systems;
        hardened = ociHardenedModule;
        cveGate = cveGateModule;
        inherit tataraScript;
      })
  ) mkPythonProject mkPythonWorkspace;

  # ============================================================================
  # PYTHON PACKAGE BUILDER (standalone import path)
  # ============================================================================
  # Reusable pattern for building Python packages from external source.
  # Wraps buildPythonPackage with common conventions for external SDKs.
  #
  # Usage:
  #   pythonPkgBuilder = import "${substrate}/lib/python-package.nix";
  #   sdk = pythonPkgBuilder.mkPythonPackage pkgs {
  #     pname = "my-sdk"; version = "1.0"; src = ...;
  #     propagatedBuildInputs = with pkgs.python3Packages; [ requests ];
  #   };
  pythonPackageBuilder = ./build/python/package.nix;

  inherit ((import ./build/python/package.nix)) mkPythonPackage mkPythonPackageOverlay;

  # ============================================================================
  # PYTHON UV BUILDER (standalone import path)
  # ============================================================================
  # Modern Python package builder using UV and pyproject.toml.
  # Default builder for Python projects. Uses pyproject.toml format with
  # configurable build backend (setuptools, hatchling, flit-core, etc.).
  # Also provides mkUvDevShell for Python + UV development environments.
  #
  # Usage (package):
  #   uvPythonBuilder = import "${substrate}/lib/python-uv.nix";
  #   pkg = uvPythonBuilder.mkUvPythonPackage pkgs {
  #     pname = "my-pkg"; version = "1.0"; src = ...;
  #     propagatedBuildInputs = with pkgs.python3Packages; [ requests ];
  #   };
  #
  # Usage (dev shell):
  #   devShells.default = uvPythonBuilder.mkUvDevShell pkgs {
  #     extraPackages = [ pkgs.postgresql ];
  #   };
  uvPythonBuilder = ./build/python/uv.nix;

  inherit ((import ./build/python/uv.nix)) mkUvPythonPackage mkUvPythonPackageOverlay mkUvDevShell;

  # Reusable shell prelude for any flake app whose body wants to invoke
  # uv-locked Python tools (pytest / ansible / etc.) without re-resolving
  # deps every run. Materializes the venv from `uv.lock` into a per-host
  # cache (keyed by lockhash, so re-runs are no-ops), exports `.venv/bin`
  # to PATH, and hands off to whatever the app does next. The "what the
  # app does next" should be `exec ${mkTataraScript "name" (builtins.
  # readFile ./run.tlisp)}` -- this snippet is the ONE shell line CSE
  # permits in a tlisp-driven app.
  #
  # See lib/build/python/uv-test-runner.nix for full attr docs.
  inherit ((import ./build/python/uv-test-runner.nix)) mkUvSyncSnippet;

  # ============================================================================
  # ESTANTE BUILDERS (shell-package manager)
  # ============================================================================
  # estante is the pleme-io cargo-for-shell — Nix-native, git-as-registry,
  # Rust + Tatara-Lisp shell-package manager. The substrate side exposes
  # three builders + a HM helper:
  #
  #   - mkShellPackage      → build one (defshellpkg …) as a Nix derivation
  #   - mkShellEnv          → materialize a whole shellpkg.lock.nix into one
  #                            symlinkJoin tree consumable by frost-lisp::defload
  #   - mkScriptBinary      → wrap a tatara-lisp script with its declared
  #                            deps as an installable binary (the
  #                            `uv tool install` equivalent)
  #   - loadLockfile        → parse shellpkg.lock.nix into a typed attrset
  #   - hmShellpkgHelpers   → declarative HM-component shape for consuming
  #                            an estante lockfile (profile + per-pkg toggles
  #                            + extra-scripts)
  #
  # Usage (package author flake):
  #   outputs = (import "${substrate}/lib/build/estante/flake.nix" {
  #     inherit nixpkgs flake-utils;
  #   }) { name = "you-should-use"; version = "1.7.4"; src = self; };
  #
  # Usage (consumer flake):
  #   estante = import "${substrate}/lib/build/estante" { inherit pkgs; };
  #   packages.default = estante.mkShellEnv { lockfile = ./shellpkg.lock.nix; };
  #
  # Companion repo: github.com/pleme-io/estante
  estanteBuilder = ./build/estante;

  inherit ((import ./build/estante { inherit pkgs; })) mkShellPackage mkShellEnv mkScriptBinary loadLockfile;

  # Standalone HM helper — no pkgs needed, just lib.
  hmShellpkgHelpers = ./hm/shellpkg-helpers.nix;

  # ============================================================================
  # GITHUB ACTION BUILDER (standalone import path)
  # ============================================================================
  # Builds GitHub Actions that use @vercel/ncc to bundle into dist/.
  # Handles npm install → ncc build → copy dist/ + action.yml.
  #
  # Usage:
  #   actionBuilder = import "${substrate}/lib/github-action.nix";
  #   action = actionBuilder.mkGitHubAction pkgs {
  #     pname = "my-action"; src = ./.; npmDepsHash = "sha256-...";
  #   };
  githubActionBuilder = ./build/web/github-action.nix;

  inherit ((import ./build/web/github-action.nix)) mkGitHubAction mkGitHubActionOverlay;

  # ============================================================================
  # JAVA MAVEN PACKAGE BUILDER (standalone import path)
  # ============================================================================
  # Reusable pattern for building Java packages from Maven-based source.
  # Wraps maven.buildMavenPackage with common conventions for external SDKs.
  #
  # Usage:
  #   javaMavenBuilder = import "${substrate}/lib/java-maven.nix";
  #   sdk = javaMavenBuilder.mkJavaMavenPackage pkgs {
  #     pname = "akeyless-java"; version = "4.3.0"; src = ...;
  #     mvnHash = "sha256-...";
  #   };
  javaMavenBuilder = ./build/java/maven.nix;

  inherit ((import ./build/java/maven.nix)) mkJavaMavenPackage mkJavaMavenPackageOverlay;

  # ============================================================================
  # .NET PACKAGE BUILDER (standalone import path)
  # ============================================================================
  # Reusable pattern for building .NET/C# packages from source.
  # Wraps buildDotnetModule with common conventions for external SDKs.
  #
  # Usage:
  #   dotnetBuilder = import "${substrate}/lib/dotnet-build.nix";
  #   sdk = dotnetBuilder.mkDotnetPackage pkgs {
  #     pname = "akeyless-csharp"; version = "4.3.0"; src = ...;
  #     nugetDeps = ./deps.json;
  #   };
  dotnetBuilder = ./build/dotnet/build.nix;

  inherit ((import ./build/dotnet/build.nix)) mkDotnetPackage mkDotnetPackageOverlay;

  # ============================================================================
  # TERRAFORM MODULE BUILDER (standalone import path)
  # ============================================================================
  # Validates Terraform modules (init + validate + fmt check + tflint).
  # Produces a derivation that succeeds only if the module is valid.
  #
  # Usage:
  #   tfBuilder = import "${substrate}/lib/terraform-module.nix";
  #   check = tfBuilder.mkTerraformModuleCheck pkgs {
  #     pname = "my-tf-module"; version = "1.0"; src = ./.;
  #   };
  terraformModuleBuilder = ./infra/terraform-module.nix;

  inherit ((import ./infra/terraform-module.nix)) mkTerraformModuleCheck mkTerraformDevShell mkTerraformModuleCheckOverlay;

  # ============================================================================
  # SOURCE REGISTRY (standalone import path)
  # ============================================================================
  # Centralized, pinned source registry from GitHub repos.
  # Single place to track versions, revisions, and hashes for external repos.
  #
  # Usage:
  #   mkSourceRegistry = import "${substrate}/lib/source-registry.nix";
  #   sources = mkSourceRegistry {
  #     inherit (pkgs) fetchFromGitHub;
  #     repos = { cli = { owner = "org"; repo = "cli"; rev = "abc"; hash = "sha256-..."; }; };
  #   };
  sourceRegistryBuilder = ./codegen/source-registry.nix;

  # ============================================================================
  # UNIVERSAL REPO FLAKE BUILDER (standalone import path)
  # ============================================================================
  # Single abstraction for all repo types. Eliminates flake.nix boilerplate.
  # Maps (language, builder) to the correct substrate pattern and devShell.
  #
  # Usage:
  #   outputs = inputs: (import "${inputs.substrate}/lib/repo-flake.nix" {
  #     inherit (inputs) nixpkgs flake-utils;
  #   }) {
  #     self = inputs.self;
  #     language = "go";
  #     builder = "tool";
  #     pname = "my-tool";
  #     vendorHash = "sha256-...";
  #     description = "My Go tool";
  #   };
  repoFlakeBuilder = ./util/repo-flake.nix;

  # ============================================================================
  # MONOREPO FLAKE AGGREGATOR (standalone import path)
  # ============================================================================
  # Aggregate N sub-flakes (each with their own flake.nix) into a single root
  # flake. Generalises the `mkSubTool` pattern that originated in
  # pleme-io/dev-tools. One entry in `subTools` adds a sub-tool everywhere.
  #
  # Usage:
  #   outputs = { self, nixpkgs, flake-utils, crate2nix, substrate, ... }@inputs:
  #     (import "${inputs.substrate}/lib/util/monorepo-flake.nix" {
  #       inherit (inputs) nixpkgs flake-utils;
  #     }) {
  #       inherit self;
  #       sharedInputs = { inherit nixpkgs flake-utils crate2nix substrate; };
  #       subTools = {
  #         nix-post-build-hook = "nix-hooks";
  #         nix-codesign        = "nix-codesign";
  #       };
  #     };
  monorepoFlakeBuilder = ./util/monorepo-flake.nix;

  # ============================================================================
  # SKILL DEPLOYMENT HELPERS (standalone import path)
  # ============================================================================
  # Auto-discovery and deployment of Claude Code skills from a skills/ directory.
  # Any repo with a skills/ dir can use this to deploy SKILL.md files to
  # ~/.claude/skills/{name}/SKILL.md via home-manager.
  #
  # Usage:
  #   skillHelpers = import "${substrate}/lib/hm-skill-helpers.nix" { lib = nixpkgs.lib; };
  #   options.myModule.skills = skillHelpers.mkSkillOptions;
  #   config = mkIf cfg.skills.enable (skillHelpers.mkSkillConfig {
  #     skillsDir = ../skills;
  #   });
  hmSkillHelpers = ./hm/skill-helpers.nix;

  # ============================================================================
  # MCP SERVER DEPLOYMENT HELPERS (standalone import path)
  # ============================================================================
  # Reusable patterns for AI coding agent MCP server management.
  # Provides option types (mcpServerOpts, agentOpts), wrapper script generation,
  # server resolution, per-agent filtering, and config deployment.
  #
  # Usage:
  #   mcpHelpers = import "${substrate}/lib/hm-mcp-helpers.nix" { lib = nixpkgs.lib; };
  #   options.mcp.servers = mkOption {
  #     type = types.attrsOf (types.submodule mcpHelpers.mcpServerOpts);
  #   };
  hmMcpHelpers = ./hm/mcp-helpers.nix;

  # ============================================================================
  # TYPED CONFIGURATION HELPERS (standalone import path)
  # ============================================================================
  # Reusable patterns for generating config files (JSON/YAML) from typed
  # Nix options. Provides conditional attribute builders (optAttr, optList,
  # optNested) and config file deployment helpers.
  #
  # Usage:
  #   configHelpers = import "${substrate}/lib/hm-typed-config-helpers.nix" { lib = nixpkgs.lib; };
  #   home.file = configHelpers.mkJsonConfig {
  #     path = ".config/app/config.json";
  #     config = { theme = "nord"; };
  #   };
  hmTypedConfigHelpers = ./hm/typed-config-helpers.nix;

  # ============================================================================
  # PULUMI PROVIDER BUILDER (standalone import path)
  # ============================================================================
  # Generate multi-language SDKs from a Pulumi schema.json.
  # Produces TypeScript, Python, Go, C#, and Java packages using
  # `pulumi package gen-sdk`.
  #
  # Usage:
  #   pulumiBuilder = import "${substrate}/lib/pulumi-provider.nix";
  #   outputs = pulumiBuilder.mkPulumiProvider pkgs {
  #     name = "akeyless"; version = "0.1.0"; schema = ./schema.json;
  #   };
  pulumiProviderBuilder = ./infra/pulumi-provider.nix;

  inherit ((import ./infra/pulumi-provider.nix)) mkPulumiProvider;

  # ============================================================================
  # ANSIBLE COLLECTION BUILDER (standalone import path)
  # ============================================================================
  # Package generated Ansible modules into a Galaxy collection with build,
  # install, publish, lint, check-all, and bump apps.
  #
  # Usage:
  #   ansibleBuilder = import "${substrate}/lib/ansible-collection.nix";
  #   outputs = ansibleBuilder.mkAnsibleCollection pkgs {
  #     namespace = "pleme"; name = "akeyless"; version = "0.1.0"; src = ./.;
  #   };
  ansibleCollectionBuilder = ./infra/ansible-collection.nix;

  inherit ((import ./infra/ansible-collection.nix)) mkAnsibleCollection;

  # ============================================================================
  # K8S MANIFEST PRIMITIVES (from k8s-manifest.nix)
  # ============================================================================
  # Shared pure functions for building K8s manifest attrsets. Used internally
  # by argocd-appset.nix and external-secrets.nix. Also available for custom
  # manifest construction.
  #
  # Example:
  #   meta = substrateLib.mkK8sMetadata { name = "my-app"; namespace = "prod"; };
  #   sync = substrateLib.mkSyncPolicy { autoSync = true; prune = true; };
  inherit (k8sManifestModule)
    mkMetadata
    mkSyncPolicy
    mkHelmSource
    mkApplicationSet
    mkAppTemplate
    mkClusterSelector
    mkManifestGeneratePaths;
  # Rename to avoid collision with other mkMetadata functions
  mkK8sMetadata = k8sManifestModule.mkMetadata;
  k8sManifestBuilder = ./infra/k8s-manifest.nix;

  # ============================================================================
  # ARGOCD APPLICATIONSET BUILDER (from argocd-appset.nix)
  # ============================================================================
  # Generate ArgoCD ApplicationSet manifests from Nix attrsets.
  # Supports cluster-generator, git-generator, and matrix-generator strategies.
  # Includes common ignoreDifferences presets (HPA, webhooks, configmaps).
  #
  # Example (cluster-generator):
  #   appSet = substrateLib.mkClusterAppSet {
  #     name = "api-gateway";
  #     repoURL = "git@github.com:myorg/envs.git";
  #     chartPath = "helm/api-gateway";
  #     clusterLabel = "api-gateway";
  #     excludeTenants = [ "old-customer" ];
  #     valuesHierarchy = [
  #       "envs/global/{{.metadata.labels.environment}}/values.yaml"
  #       "envs/{{tenant}}/{{.metadata.labels.environment}}/{{.metadata.labels.cloudProvider}}/{{.metadata.labels.region}}/values.yaml"
  #     ];
  #   };
  #
  # Example (git-generator):
  #   appSet = substrateLib.mkGitAppSet {
  #     name = "ingress-nginx";
  #     repoURL = "git@github.com:myorg/envs.git";
  #     chartPath = "helm/ingress-nginx";
  #     filePaths = [ "envs/**/config.json" ];
  #   };
  #
  # Example (batch generation):
  #   yamls = substrateLib.mkAppSetSuite {
  #     services = {
  #       api-gateway = { repoURL = "..."; chartPath = "..."; clusterLabel = "api-gateway"; ... };
  #       monitoring  = { repoURL = "..."; chartPath = "..."; clusterLabel = "datadog"; ... };
  #     };
  #   };
  inherit (argocdAppSetModule)
    mkClusterAppSet
    mkClusterAppSetYaml
    mkAppSetYaml
    mkGitAppSet
    mkMatrixAppSet
    mkAppSetSuite
    resolveValuePaths
    resolveHelmParams
    ignoreDifferencesPresets;
  argocdAppSetBuilder = ./infra/argocd-appset.nix;

  # ============================================================================
  # HELM VALUES COMPOSITION HIERARCHY (from helm-values-composition.nix)
  # ============================================================================
  # Multi-tenant, multi-environment Helm value file management.
  # Generates ArgoCD valueFile paths, validates directory layout,
  # scaffolds missing files, and diffs between environments.
  #
  # Example:
  #   values = substrateLib.mkValuesHierarchy {
  #     name = "my-platform";
  #     tenants = [ "global" "customer-a" "customer-b" ];
  #     environments = [ "staging" "production" ];
  #     cloudProviders = [ "AWS" "AZR" ];
  #     regions = { AWS = [ "us-east-1" "eu-west-1" ]; AZR = [ "eastus2" ]; };
  #     services = [ "api-gateway" "config" ];
  #   };
  #   # values.argocdValuePaths → list of GoTemplate paths for ApplicationSets
  #   # values.validate → nix app to validate directory structure
  #   # values.scaffold → nix app to create missing files
  #   # values.diff → nix app to diff between environments
  inherit (helmValuesCompositionModule) mkValuesHierarchy;
  helmValuesCompositionBuilder = ./infra/helm-values-composition.nix;

  # ============================================================================
  # EXTERNAL SECRETS BUILDER (from external-secrets.nix)
  # ============================================================================
  # Generate Kubernetes ExternalSecret manifests for any secret store backend.
  # Supports Akeyless, AWS Secrets Manager, HashiCorp Vault, Azure Key Vault, GCP.
  #
  # Example (Nix manifest):
  #   es = substrateLib.mkExternalSecret {
  #     name = "db-credentials";
  #     secretStoreName = "cluster-secret-store";
  #     secrets = [
  #       { secretKey = "password"; remotePath = "/platform/staging/db-password"; }
  #     ];
  #   };
  #
  # Example (Helm template):
  #   template = substrateLib.mkExternalSecretHelmTemplate {
  #     name = "db-credentials";
  #     secretStoreName = "cluster-secret-store";
  #     secrets = [
  #       { secretKey = "password"; remotePath = "/platform/{{ $.Values.environment }}/db-password"; }
  #     ];
  #     condition = ".Values.externalSecrets.enabled";
  #   };
  #
  # Example (ClusterSecretStore):
  #   store = substrateLib.mkClusterSecretStore {
  #     name = "akeyless-store";
  #     provider = "akeyless";
  #     providerConfig = { gatewayUrl = "https://gw.example.com"; };
  #   };
  inherit (externalSecretsModule)
    mkExternalSecret
    mkExternalSecretHelmTemplate
    mkClusterSecretStore
    mkSecretPaths;
  externalSecretsBuilder = ./infra/external-secrets.nix;

  # ============================================================================
  # MULTI-TENANT NAMING CONVENTIONS (from multi-tenant-naming.nix)
  # ============================================================================
  # Tenant-aware resource naming for infrastructure and Kubernetes resources.
  # Default tenants get short names; named tenants get prefixed names.
  #
  # Example (Nix):
  #   name = substrateLib.mkResourceName {
  #     tenant = "customer-a"; environment = "production";
  #     region = "us-east-2"; resource = "eks";
  #   };
  #   # → "customer-a-production-us-east-2-eks"
  #
  # Example (Terraform locals):
  #   hcl = substrateLib.mkTerraformNamingLocals {
  #     defaultTenants = [ "default" "" ];
  #   };
  #
  # Example (full naming scheme):
  #   scheme = substrateLib.mkNamingScheme {
  #     tenant = "customer-a"; environment = "production"; region = "us-east-2";
  #   };
  #   scheme.eksCluster    # → "customer-a-production-us-east-2-eks"
  #   scheme.resource "rds" # → "customer-a-production-us-east-2-rds"
  inherit (multiTenantNamingModule)
    isDefaultTenant
    mkResourceName
    mkNamingScheme
    mkTenantExpr
    mkTenantPathExpr
    mkTerraformNamingLocals;
  multiTenantNamingBuilder = ./infra/multi-tenant-naming.nix;

  # ============================================================================
  # MULTI-TENANT TERRAFORM PATTERNS (from terraform-multi-tenant.nix)
  # ============================================================================
  # Enhanced Terraform module patterns for multi-tenant infrastructure.
  # Validates multi-cloud module layouts, scaffolds new modules with
  # tenant-aware naming, and provides multi-tenant dev shells.
  #
  # Example (validate all modules):
  #   check = substrateLib.mkMultiTenantModuleCheck {
  #     pname = "my-platform"; version = "1.0"; src = ./.;
  #     modules = [ "kms_key" "rds" "eks_cluster" ];
  #     cloudProviders = [ "AWS" "AZR" ];
  #   };
  #
  # Example (scaffold a new module):
  #   apps.scaffold = substrateLib.mkModuleScaffold {
  #     name = "s3_bucket"; cloudProvider = "AWS";
  #   };
  #
  # Example (dev shell):
  #   devShells.default = substrateLib.mkMultiTenantTerraformDevShell {
  #     awsCli = true; azureCli = true;
  #   };
  inherit (terraformMultiTenantModule)
    mkMultiTenantModuleCheck
    mkModuleScaffold
    mkMultiTenantTerraformDevShell;
  terraformMultiTenantBuilder = ./infra/terraform-multi-tenant.nix;

  # ============================================================================
  # ENVIRONMENT CONFIGURATION (from environment-config.nix)
  # ============================================================================
  # Build K8s ConfigMaps from multi-tenant environment config directories.
  # See environment-config.nix for full documentation.
  inherit ((import ./infra/environment-config.nix)) mkEnvironmentConfig;
  environmentConfigBuilder = ./infra/environment-config.nix;

  # ============================================================================
  # DEVENV MODULE PATHS (from lib/devenv/)
  # ============================================================================
  # Import paths for devenv modules. Use with devenv.lib.mkShell or
  # devenv.shells.default.imports in flake-parts consumers.
  #
  # Example:
  #   devenv.lib.mkShell {
  #     modules = [ (import substrateLib.devenvModulePaths.rust-service) ];
  #   };
  #
  # Available modules:
  #   rust, rust-service, rust-tool, rust-library — Rust development
  #   web — Web/frontend development (Vite, React)
  #   nix — Nix development
  #   android — Android development
  #   gitops — ArgoCD, Helm, kubectl, kustomize, YAML validation
  #   infrastructure — Terraform, cloud CLIs, Python automation
  inherit devenvModulePaths;

  # ============================================================================
  # INFRASTRUCTURE TESTS (from infra/tests.nix)
  # ============================================================================
  # 105 pure Nix evaluation tests covering all infra builders.
  # Run: nix eval --impure --raw --file lib/infra/tests.nix --apply 'r: r.summary'
  infraTests = ./infra/tests.nix;

  # ============================================================================
  # HOME-MANAGER TESTS (from hm/tests.nix)
  # ============================================================================
  # 65 pure Nix evaluation tests covering all hm/ helpers:
  # service-helpers, typed-config-helpers, mcp-helpers, nixos-service-helpers,
  # secret-helpers, workspace-helpers, claude-md-helpers, flake-fragment-helpers.
  # Run: nix eval --impure --raw --file lib/hm/tests.nix --apply 'r: r.summary'
  hmTests = ./hm/tests.nix;

  # ============================================================================
  # UTILITY TESTS (from util/tests.nix)
  # ============================================================================
  # 22 pure Nix evaluation tests covering util/ helpers:
  # test-helpers self-tests, versioned-overlay, docker-helpers.
  # Run: nix eval --impure --raw --file lib/util/tests.nix --apply 'r: r.summary'
  utilTests = ./util/tests.nix;

  # ============================================================================
  # TYPE SYSTEM (from types/)
  # ============================================================================
  # Complete type lattice for builder inputs, outputs, and domain specs.
  # Standalone import (no pkgs needed):
  #   types = import "${substrate}/lib/types" { lib = nixpkgs.lib; };
  #
  # Sub-modules:
  #   types.foundation  — NixSystem, Architecture, Language, ArtifactKind, etc.
  #   types.ports       — Unified port representation with coercion bridges
  #   types.buildResult — Universal output contract (packages, devShells, apps)
  #   types.buildSpec   — Per-language typed input specs
  #   types.serviceSpec — Health checks, scaling, resources, monitoring
  #   types.deploySpec  — Docker images, registries, release automation
  #   types.infraSpec   — Workload archetypes, policies, compositions
  #   types.kubeSpec    — K8s metadata, security, probes, RBAC
  #   types.validate    — Builder wrapping and validation middleware
  #
  # Tests: nix eval --impure --expr '(import ./lib/types/tests.nix { lib = (import <nixpkgs> {}).lib; }).summary'
  # ============================================================================
  # TYPED BUILDER WRAPPERS (from build/*/...-typed.nix)
  # ============================================================================
  # Module-system validated versions of complex builders. These validate
  # all inputs through lib.evalModules before delegating to the original
  # builders. Drop-in replacements with type checking at the boundary.
  #
  # Standalone import paths:
  #   rustServiceTyped = import "${substrate}/lib/build/rust/service-typed.nix" { ... };
  #   rustToolReleaseTyped = import "${substrate}/lib/build/rust/tool-release-typed.nix" { ... };
  #   rustWorkspaceReleaseTyped = import "${substrate}/lib/build/rust/workspace-release-typed.nix" { ... };
  #   goGrpcServiceTyped = (import "${substrate}/lib/build/go/grpc-service-typed.nix").mkGoGrpcService;
  rustServiceTypedBuilder = ./build/rust/service-typed.nix;
  rustToolReleaseTypedBuilder = ./build/rust/tool-release-typed.nix;
  rustWorkspaceReleaseTypedBuilder = ./build/rust/workspace-release-typed.nix;
  goGrpcServiceTypedBuilder = ./build/go/grpc-service-typed.nix;

  # Module definitions (for custom evalModules compositions)
  rustServiceModule = ./build/rust/service-module.nix;
  rustToolReleaseModule = ./build/rust/tool-release-module.nix;
  rustWorkspaceReleaseModule = ./build/rust/workspace-release-module.nix;
  goGrpcServiceModule = ./build/go/grpc-service-module.nix;

  substrateTypes = import ./types { lib = pkgs.lib; };
  substrateTypesPath = ./types;
  typeTests = ./types/tests.nix;
  assertionTests = ./types/assertion-tests.nix;
  convergenceTests = ./types/property-tests.nix;
  convergenceTypestate = ./types/convergence.nix;

  # ============================================================================
  # AUTO-RELEASE RECIPE CATALOG
  # ============================================================================
  # Queryable index of every recipe substrate's auto-release.yml
  # dispatcher routes to. Per the ★★ AUTO-RELEASE prime directive
  # (pleme-io/CLAUDE.md). Human-readable mirror: docs/RECIPES.md.
  release = {
    catalog = import ./release/catalog.nix;
    patterns = import ./release/patterns.nix;
  };

  # ============================================================================
  # SHARED CROSS-CUTTING MIDDLEWARE (from build/shared/)
  # ============================================================================
  # Language-agnostic typed builders for Docker images, release apps, and devShells.
  # These replace the per-language duplications with a single implementation.
  #
  # Docker: mkTypedDockerImage, mkWebDockerImage, mkServiceDockerImage
  # Release: mkReleaseApps, mkReleaseApp, mkBumpApp, mkCheckAllApp, mkLockPlatformApp, mkImagePushApp
  # DevShell: mkTypedDevShell, mkRustServiceDevShell, mkGoGrpcDevShell, language tool presets
  inherit (sharedDockerModule) mkTypedDockerImage mkWebDockerImage mkServiceDockerImage;
  inherit (sharedReleaseModule) mkReleaseApps;
  sharedReleaseApps = sharedReleaseModule;

  # ──────────────────────────────────────────────────────────────────
  # OCI HARDENED BASES (from build/oci/hardened-base.nix)
  # ──────────────────────────────────────────────────────────────────
  # Path 2: `hardenedBases.{distroless-static,distroless-glibc,wolfi}`
  # are ready-to-use base images; `mkVendorRewrap` pulls an upstream
  # image, extracts a binary, and repackages on a hardened base for
  # publication to ghcr.io/pleme-io/*. `mkPackageImage` is the sibling
  # for a full nixpkgs derivation (not a single extracted binary) — the
  # right shape for a runtime like RabbitMQ's Erlang/OTP, not a static Go
  # tool.
  hardenedBases = ociHardenedModule.bases;
  inherit (ociHardenedModule)
    mkDistrolessStaticBase
    mkDistrolessGlibcBase
    mkWolfiBase
    mkVendorRewrap
    mkPackageImage
    mkDistrolessImage
    distrolessToolset
    shDashShim
    nonrootUid
    nonrootGid;

  # Distroless toolset-gathering surface:
  #   distrolessToolset.bundles.<name>      — the named concern-bundles
  #   distrolessToolset.resolveTools sel    — expand bundle-names + raw pkgs
  #   enumerateDistrolessTools ./script     — static: bare-invoked commands
  #   suggestDistrolessBundles [ "mkdir" ]  — commands → { bundles; shell; unmapped }
  enumerateDistrolessTools = entrypointEnumerate.bareCommands;
  suggestDistrolessBundles = entrypointEnumerate.suggestBundles;
  inherit entrypointEnumerate;

  # CVE mitigation catalog + composition primitive (lib/security/). See
  # that directory's own default.nix/mk-hardened-pkgs.nix headers for the
  # full design rationale. `mkHardenedPkgs { pkgs, mitigations = [...]; }`
  # composes named, catalogued CVE fixes onto a pkgs set via nixpkgs' own
  # overlay fixed-point mechanism -- an image names which mitigations
  # apply to it; every catalog entry it doesn't name costs it nothing
  # (ordinary Nix laziness, not machinery this primitive builds).
  mkHardenedPkgs = mkHardenedPkgsModule;
  cveProfiles = import ./security/cve-profiles.nix;

  inherit (import ./security/go-module-floor.nix { inherit (pkgs) lib; })
    withGoModuleFloor
    withGoSymbolTable
    ;

  # Build-time CVE gate (mkCveGateApp: trivy|grype against a docker-archive
  # tarball or Nix store path) + SBOM emission/attestation (mkSbomApp,
  # mkSbomAttestApp: syft + cosign attest) + cosign keyless signing/
  # verification (mkCosignSignApp, mkCosignVerifyApp). Each returns a
  # `pkgs.writeShellScript` derivation (a store path) -- consumers wrap it
  # as `{ type = "app"; program = toString (...); }` the same way this
  # repo's own hardened-images sibling wraps `mkVulnixScanApp`. See each
  # module's own header comment for the full argument shape and FedRAMP
  # control mapping.
  # mkScanFloorApp is the same shape as mkCveGateApp with the vacuity removed:
  # it reads trivy's REPORT instead of trusting `--exit-code 1`, so a scan that
  # analysed ZERO targets fails instead of passing. mkCveGateApp cannot do this
  # -- trivy exits 1 only when it FINDS something, so a distroless image it
  # cannot analyse at all exits 0 and reads as clean. Requires `tataraScript`
  # (the verdict body is scan-floor.tlisp) and takes a DECLARED expectTargets
  # list, so losing a target class is red too. No ignore surface by design.
  inherit (cveGateModule) mkCveGateApp mkScanFloorApp cveCanary grypeDb grypeDbRaw;
  inherit (sbomEmitModule) mkSbomApp mkSbomAttestApp;
  inherit (cosignSignModule) mkCosignSignApp mkCosignVerifyApp;

  hardenedImageModule = import ./build/oci/hardened-image-set/module.nix { inherit (pkgs) lib; };
  mkHardenedImageSet = args: import ./build/oci/hardened-image-set ({
    inherit (pkgs) lib;
    inherit pkgs system;
    substrateLib = {
      inherit mkPackageImage mkDistrolessImage mkVendorRewrap hardenedBases
        mkCveGateApp mkSbomAttestApp mkCosignSignApp;
    };
    vulnixPkg = pkgs.vulnix;
    grypePkg = pkgs.grype;
    tataraScript =
      if tataraScript != null then tataraScript
      else throw "mkHardenedImageSet: pass `tataraScript` (a CVE claim file reached the reconcile gate)";
    docaPkg =
      if docaPkg != null then docaPkg
      else throw "mkHardenedImageSet: pass `docaPkg` (substrate.packages.<system>.oci-push)";
  } // args);

  inherit (sharedDevShellModule) mkTypedDevShell mkRustServiceDevShell mkGoGrpcDevShell;
  sharedDevShell = sharedDevShellModule;

  # ──────────────────────────────────────────────────────────────────
  # IROHA (いろは) — the pleme-io Nix primitive alphabet (from ./iroha/)
  # ──────────────────────────────────────────────────────────────────
  # Pure-lib primitive set: mkOptionSurface, mkPackageModule, mkDaemonUnit,
  # overlay algebra, mkManifest, mkProfile, mkDeprecationShim, eval-check
  # harness, catalog reflection. Also exported flake-level as
  # `substrate.iroha` (system-independent; this per-system binding is a
  # convenience for pkgs-bound consumers of substrate.lib.${system}).
  iroha = import ./iroha { inherit (pkgs) lib; };

  embeddingModel = pkgs.callPackage ./packages/embedding-model.nix { };
}
