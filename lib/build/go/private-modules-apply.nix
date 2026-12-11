pkgs: context: ((import ./private-modules.nix { inherit (pkgs) lib; }).build pkgs).apply context
