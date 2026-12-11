# Go Service Docker Image Builder
#
# Builds minimal, secure Docker images for Go services. Equivalent of
# mkCrate2nixDockerImage for Rust, but for Go binaries.
#
# Features:
# - Alpine-based minimal images
# - Non-root user (65534:65534)
# - Multi-architecture (amd64/arm64)
# - Health check port configuration
# - SSL certificate bundle included
# - Layered for cache efficiency
#
# Usage:
#   mkGoDockerImage = (import "${substrate}/lib/go-docker.nix").mkGoDockerImage;
#   image = mkGoDockerImage pkgs {
#     name = "my-service";
#     binary = myGoBinary;        # result of buildGoModule
#     architecture = "amd64";     # or "arm64"
#     ports = { http = 8080; health = 8081; metrics = 9090; };
#     env = [ "LOG_LEVEL=info" ];
#   };
#
# `rec` (not a plain attrset): `mkGoServiceImage` below calls its sibling
# `mkGoDockerImage` directly. Confirmed live 2026-07-21: this file used to
# be a plain `{ ... }` and `mkGoServiceImage` reached for
# `(pkgs.callPackage ./go-docker.nix {}).mkGoDockerImage` instead — a
# relative import to a file that has never existed at that path
# (`lib/build/go/go-docker.nix`; the only `go-docker.nix` in the repo is
# an unrelated 2-line back-compat shim two directories up, at
# `lib/go-docker.nix`, unreachable via that relative path). Every call to
# `mkGoServiceImage` threw a Nix eval "file not found" error -- the
# function was entirely unusable. `rec` is the direct, minimal fix: the
# two functions are defined in the same file and should just see each
# other by name.
rec {
  # Build a layered Docker image from a Go binary.
  #
  # MINIMAL-PRODUCTION-IMAGE knob (default-on for production; see
  # docs/MINIMAL-PRODUCTION-IMAGE.md):
  #   minimal       — the strict production posture. Forces the `scratch`
  #                   base (cacert ONLY): no shell, no coreutils, no
  #                   package-manager, NO init (tini), and hence no glibc
  #                   subtree pulled by tini. A statically-linked
  #                   (CGO_ENABLED=0) Go binary is self-contained; its own
  #                   runtime closure supplies whatever it truly needs, so
  #                   the shipped non-binary closure collapses to the cert
  #                   bundle (~0.65 MB) and the OS-CVE surface to 1 data
  #                   package. When true it OVERRIDES `distroless`/`tini`.
  #                   Self-declares via the `com.pleme.image.minimal` label.
  #
  # FedRAMP-High knobs (Phase 2 hardening, 2026-05):
  #   distroless    — drop busybox; use cacert (+ tini) only. Smaller
  #                   attack surface, no shell, no coreutils.
  #   labels        — operator-supplied labels merged with the
  #                   default OCI annotation set from mkStandardLabels.
  #   created       — ISO timestamp for OCI `created` annotation.
  #                   Default 1970-01-01T00:00:01Z (reproducibility).
  #   tini          — when distroless=true (and NOT minimal), include tini
  #                   as PID 1. Go programs handle their own signals, so
  #                   tini is rarely needed — and it is NOT free: tini is
  #                   dynamically linked and drags the whole glibc subtree
  #                   (~32.6 MB / 4 OS pkgs incl. glibc). `minimal: true`
  #                   drops it. Keep only for genuinely multi-process
  #                   containers that must reap zombies.
  #   withCacert    — include the CA-cert bundle (default true). A service
  #                   that makes outbound TLS NEEDS it, so it is kept by
  #                   default (and cacert is a 0-code-CVE, itself-only data
  #                   package — dropping it wins nothing on the CVE axis,
  #                   only ~0.65 MB). A pure-compute service with NO outbound
  #                   TLS may set `withCacert = false` for a true-scratch,
  #                   binary-only image (ZERO non-binary closure). Assess
  #                   per-service; the strip target is tini+glibc, NOT cacert.
  mkGoDockerImage = pkgs: let
    # nonrootUid/nonrootGid only -- NOT importing hardened-base.nix's own
    # base-image builders (mkPackageImage/hardenedBases). Those assume a
    # dynamically-linked binary + a passwd/group file; a static
    # (CGO_ENABLED=0) Go binary's scratch base has neither, so this file's
    # own distrolessHelper.mkDistrolessBase stays the right builder for this
    # path -- only the uid *convention* is shared, not the base-selection
    # logic itself (a real, evidence-checked refactor-audit finding, not
    # unexamined duplication). Computed here (not in the inner let-block
    # below) so it's in scope for the `user ?` default value, which Nix
    # evaluates against the function-argument pattern's own enclosing
    # scope, not the inner body's `let`.
    hardenedBase = import ../oci/hardened-base.nix { inherit pkgs; };
  in {
    name,
    binary,
    tag ? "latest",
    architecture ? "amd64",
    ports ? { http = 8080; health = 8081; },
    env ? [],
    # Matches substrate/lib/build/oci/hardened-base.nix's `nonrootUid`/
    # `nonrootGid` (both 65532, the distroless/Chainguard "nonroot"
    # convention that file explicitly models itself on) -- NOT 65534 (the
    # older "nobody" uid this default silently diverged to). No fleet
    # consumer relies on the old default (grepped every consuming org;
    # the one real consumer already overrides this
    # explicitly to 10001:10001), so this is a safe convention fix, not a
    # breaking change in practice.
    user ? "${toString hardenedBase.nonrootUid}:${toString hardenedBase.nonrootGid}",
    workDir ? "/app",
    entrypoint ? null,
    extraContents ? [],
    # ─── MINIMAL-PRODUCTION-IMAGE (default-on for production) ───────
    minimal ? false,
    # ─── Phase 2 hardening knobs ───────────────────────────────────
    distroless ? false,
    tini ? true,
    # Keep the CA-cert bundle (default true; needed for outbound TLS).
    # Set false ONLY for a service with no outbound TLS → true-scratch.
    withCacert ? true,
    labels ? {},
    description ? null,
    fleetSourceUrl ? null,
    created ? "1970-01-01T00:00:01Z",
  }: let
    inherit (pkgs) lib dockerTools cacert busybox;
    check = import ../../types/assertions.nix;
    helpers = import ../../util/docker-helpers.nix;
    distrolessHelper = import ./distroless.nix;
    _ = check.all [
      (check.nonEmptyStr "name" name)
      (check.str "tag" tag)
      (check.architecture "architecture" architecture)
      (check.namedPorts "ports" ports)
      (check.list "env" env)
      (check.str "user" user)
      (check.str "workDir" workDir)
      (check.list "extraContents" extraContents)
      (check.bool "minimal" minimal)
      (check.bool "distroless" distroless)
      (check.bool "tini" tini)
      (check.bool "withCacert" withCacert)
    ];

    mainPort = ports.http or ports.api or (lib.head (lib.attrValues ports));
    healthPort = ports.health or mainPort;

    sslEnv = "SSL_CERT_FILE=${cacert}/etc/ssl/certs/ca-bundle.crt";

    exposedPorts = lib.mapAttrs' (_: port:
      lib.nameValuePair "${toString port}/tcp" {}
    ) ports;

    defaultEntrypoint = [ "${binary}/bin/${name}" ];

    # Base contents — the MINIMAL-PRODUCTION-IMAGE base-selection ladder.
    #   minimal    → scratch (cacert iff withCacert; no tini ⇒ no glibc, no shell).
    #                Overrides distroless/tini — the strict production stack.
    #   distroless → cacert (+ tini iff `tini`); no busybox.
    #   (neither)  → cacert + busybox (the fat/debug base).
    # `withCacert` threads through every branch: a no-outbound-TLS service can
    # ship a true-scratch (binary-only) image. The binary's OWN runtime closure
    # is added by buildLayeredImage on top of this base, so a dynamic (CGO)
    # binary still gets its libc via its closure while a static one ships
    # nothing but the cert bundle (or nothing at all when withCacert = false).
    baseContents =
      if minimal
      then distrolessHelper.mkDistrolessBase pkgs { withTini = false; inherit withCacert; }
      else if distroless
      then distrolessHelper.mkDistrolessBase pkgs { withTini = tini; inherit withCacert; }
      else (lib.optionals withCacert [ cacert ]) ++ [ busybox ];

    # OCI annotations auto-injected for every image. Operators can
    # override + extend via `labels`.
    standardLabels = helpers.mkStandardLabels {
      serviceName = name;
      inherit tag;
      description = if description != null then description
                    else "${name} — pleme-io substrate-built service";
    } // (if fleetSourceUrl != null
          then { "org.opencontainers.image.source" = fleetSourceUrl;
                 "org.opencontainers.image.url" = fleetSourceUrl;
                 "org.opencontainers.image.documentation" = "${fleetSourceUrl}#readme"; }
          else {})
      // { "org.opencontainers.image.created" = created; }
      # Self-declare the posture so the shipped artifact answers "is this a
      # MINIMAL-PRODUCTION-IMAGE?" without unpacking it — the CVE-gate /
      # admission surface can key off it.
      // { "com.pleme.image.minimal" = if minimal then "true" else "false"; }
      // labels;
    imageContents = [ binary ] ++ baseContents ++ extraContents;
  in
  (dockerTools.buildLayeredImage {
    inherit name tag architecture created;
    contents = imageContents;
    config = {
      Entrypoint = if entrypoint != null then entrypoint else defaultEntrypoint;
      ExposedPorts = exposedPorts;
      # SSL_CERT_FILE is set only when the cert bundle actually ships — a
      # dangling pointer at an absent store path would be a lie.
      Env = (lib.optional withCacert sslEnv) ++ [
        "GIT_SHA=nix-build"
        # USER/HOME defaults for distroless+numeric-uid images. Go's
        # `os/user.Current()` (and several libraries that chain through
        # it) falls back to `$USER` when /etc/passwd has no entry for
        # the running uid. Without these, any binary touching that
        # codepath panics at startup. Consumer-supplied `env` (below)
        # can override.
        "USER=app"
        "HOME=${workDir}"
      ] ++ env;
      WorkingDir = workDir;
      User = user;
      Labels = standardLabels;
    };
  }) // {
    # SBOM-correctness passthru, matching hardened-base.nix's mkPackageImage/
    # mkVendorRewrap: a gzip-compressed buildLayeredImage tarball's own
    # Nix-registered references are near-empty (the reference scanner needs
    # plain store-path hash substrings in an output's bytes; compression
    # destroys them), so a real SBOM/attestation step needs this
    # uncompressed closure list computed separately, not derived from the
    # image tarball itself.
    closureInfo = pkgs.closureInfo { rootPaths = imageContents; };
  };

  # Build a multi-stage Go binary + Docker image in one call.
  #
  # MINIMAL-PRODUCTION-IMAGE: `minimal` defaults ON. The binary is built
  # CGO_ENABLED=0 (static) with the static-friendly Go build tags, and the
  # image ships the scratch base. Set `minimal = false` for a fat/debug
  # image with a shell.
  mkGoServiceImage = pkgs: {
    name,
    src,
    version ? "0.1.0",
    subPackages ? [ "cmd/${name}" ],
    vendorHash ? null,
    tag ? "latest",
    architecture ? "amd64",
    ports ? { http = 8080; health = 8081; },
    env ? [],
    buildInputs ? [],
    ldflags ? [],
    minimal ? true,
    # Keep the CA-cert bundle (default true; needed for outbound TLS). Set
    # false only for a no-outbound-TLS service → true-scratch (binary only).
    withCacert ? true,
    # Static-friendly Go build tags: embed zoneinfo (timetzdata), use the
    # pure-Go net + os/user resolvers (netgo/osusergo) so the binary drops
    # its /etc/{protocols,services,mime.types,passwd} references. Only
    # applied when `minimal`; set [] to opt out.
    goTags ? [ "timetzdata" "netgo" "osusergo" ],
    privateModules ? {},
  }: let
    # This builder takes the CONSUMER's pkgs, so nothing here constrains WHICH
    # compiler runs. Floor it: a below-CVE-floor stdlib becomes an eval error
    # naming the fix, never a silently vulnerable artifact.
    goFloorBuild = args: (import ./overlay.nix).assertGoFloor {
      what = "substrate.mkGoDocker"; drv = pkgs.buildGoModule (import ./private-modules-apply.nix pkgs { inherit src privateModules; } args); };
    tags = if minimal then goTags else [];
    binary = goFloorBuild {
      pname = name;
      inherit version src vendorHash subPackages ldflags tags;
      inherit buildInputs;
      env = { CGO_ENABLED = "0"; };
      meta.mainProgram = name;
    };
  in
  mkGoDockerImage pkgs {
    inherit name binary tag architecture ports env minimal withCacert;
  };
}
