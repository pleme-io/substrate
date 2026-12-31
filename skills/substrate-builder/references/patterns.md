# Common patterns

### Rust tool (standalone CLI binary)

```nix
# flake.nix
outputs = (import "${substrate}/lib/build/rust/tool-release-flake.nix" {
  inherit nixpkgs crate2nix flake-utils;
}) {
  toolName = "kindling";
  src = self;
  repo = "pleme-io/kindling";
};
```

### Rust service (binary + Docker + deploy apps)

```nix
let rustService = import "${substrate}/lib/build/rust/service.nix" {
  inherit system nixpkgs;
  nixLib = substrate;
  crate2nix = inputs.crate2nix;
  forge = inputs.forge.packages.${system}.forge;
};
in rustService {
  serviceName = "hanabi";
  src = ./.;
  productName = "nexus";
  registryBase = "ghcr.io/pleme-io";
}
# Returns: { packages, devShells, apps }
```

### Ruby gem

```nix
outputs = (import "${substrate}/lib/build/ruby/gem-flake.nix" {
  inherit nixpkgs ruby-nix flake-utils substrate forge;
}) { inherit self; name = "pangea-core"; };
```

### Pangea infrastructure

```nix
outputs = (import "${substrate}/lib/infra/pangea-infra-flake.nix" {
  inherit nixpkgs ruby-nix flake-utils substrate forge;
}) { inherit self; name = "my-infra"; };
# Produces: test, validate, plan, apply, destroy, verify, drift, regen apps
```

### TypeScript library

```nix
outputs = (import "${substrate}/lib/build/typescript/library-flake.nix" {
  inherit nixpkgs flake-utils substrate;
}) { inherit self; name = "@pleme/my-lib"; };
```

### Overlay application

```nix
pkgs = import nixpkgs {
  inherit system;
  overlays = [
    (substrateLib.mkRustOverlay { inherit fenix system; })
    (substrateLib.mkGoOverlay {})
    (substrateLib.mkZigOverlay {})
    (substrateLib.mkSwiftOverlay {})
  ];
};
```

### home-manager service

```nix
hmHelpers = import "${substrate}/lib/hm/service-helpers.nix" { lib = nixpkgs.lib; };
# Use hmHelpers.mkServiceConfig for launchd (macOS) + systemd (Linux)
```
