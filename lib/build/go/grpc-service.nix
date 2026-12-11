# Go gRPC Service Builder
#
# Builds a Go gRPC service with standardized patterns:
# - Health check server (HTTP)
# - Graceful shutdown with signal handling
# - Prometheus metrics endpoint
# - Unix socket or TCP listener
# - Multi-architecture Docker image
#
# Extracts the common pattern from CSI providers, KMS plugins, and
# microservices that expose gRPC interfaces.
#
# Usage:
#   mkGoGrpcService = (import "${substrate}/lib/go-grpc-service.nix").mkGoGrpcService;
#   service = mkGoGrpcService pkgs {
#     name = "my-grpc-service";
#     src = ./.;
#     version = "1.0.0";
#     vendorHash = "sha256-...";
#     ports = {
#       grpc = 50051;
#       health = 8080;
#       metrics = 9090;
#     };
#   };
#
# Returns: { package, dockerImage, devShell }
{
  mkGoGrpcService = pkgs: {
    name,
    src,
    version ? "0.1.0",
    vendorHash ? null,
    subPackages ? [ "cmd/${name}" ],
    ports ? { grpc = 50051; health = 8080; },
    ldflags ? [],
    buildInputs ? [],
    nativeBuildInputs ? [],
    architecture ? "amd64",
    env ? [],
    protobufDeps ? [],
    privateModules ? {},
  }: let
    # This builder takes the CONSUMER's pkgs, so nothing here constrains WHICH
    # compiler runs. Floor it: a below-CVE-floor stdlib becomes an eval error
    # naming the fix, never a silently vulnerable artifact.
    goFloorBuild = args: (import ./overlay.nix).assertGoFloor {
      what = "substrate.mkGrpcService"; drv = pkgs.buildGoModule (import ./private-modules-apply.nix pkgs { inherit src privateModules; } args); };
    # Contract probed ONCE against the real functor, not the assertGoFloor
    # wrapper above. See service-flake.nix for the full argument: `env` vs
    # top-level is a property of the resolved nixpkgs and has already inverted
    # once, so spelling the winner per call site is a hand-list.
    cgoLib = import ./cgo-contract.nix { lib = pkgs.lib; };
    placeCgo = cgoLib.placeCgo (cgoLib.probe pkgs.buildGoModule);

    goDocker = import ./docker.nix;

    binary = goFloorBuild {
      pname = name;
      inherit version src vendorHash subPackages ldflags;
      inherit buildInputs nativeBuildInputs;
      # Contract spent through placeCgo (probed above), never spelled here.
      # Value stays a STRING — derivation env values must be.
      env = (placeCgo "0").env;
      meta = {
        description = "${name} gRPC service";
        mainProgram = name;
      };
    };

    dockerImage = goDocker.mkGoDockerImage pkgs {
      inherit name binary architecture ports env;
    };

    devShell = pkgs.mkShell {
      buildInputs = with pkgs; [
        go
        gopls
        protobuf
        protoc-gen-go
        protoc-gen-go-grpc
        grpcurl
        buf
      ] ++ buildInputs;

      shellHook = ''
        echo "gRPC service dev shell: ${name}"
        echo "  go build: go build ./cmd/${name}"
        echo "  proto:    buf generate"
        echo "  test:     grpcurl -plaintext localhost:${toString (ports.grpc or 50051)} list"
      '';
    };
  in {
    # Standard BuildResult contract
    packages = {
      default = binary;
      ${name} = binary;
      dockerImage = dockerImage;
    };
    devShells.default = devShell;
    apps.default = {
      type = "app";
      program = "${binary}/bin/${name}";
    };

    # Backward compatibility (existing consumers destructure these)
    inherit binary dockerImage devShell;
    package = binary;
  };
}
