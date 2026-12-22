# substrate/lib/nix-builders/tehai.nix
#
# `services.tehai`: nix's remote builders chosen by who is up, not by who is
# declared. The node's system config still declares every builder (nix-darwin
# and NixOS render them to /etc/nix/machines); tehai, blue's `tehai` bidama,
# checks each one on an interval over ssh and writes only the live ones to a
# second machines file, and nix is pointed at that file. A builder that is down
# costs nothing; one that comes back is used again within one interval; no one
# flips `enable` by hand for liveness again. The ssh Host blocks that carry each
# builder's address and key stay where they are declared.
#
# `substituters` does the same for binary caches: the declared URLs go to
# /etc/tehai/substituters, and only those whose nix-cache-info answers reach
# nix, through an `!include`d `extra-substituters` fragment.
#
# Returns { darwinModule, nixosModule }. Both need a `blue` that resolves the
# `tehai` bidama (the fleet's `pkgs.blue-with-bidamas`, blue's mkBlueWithBidamas).
#
#   imports = [ (import "${substrate}/lib/nix-builders/tehai.nix").darwinModule ];
#   services.tehai.enable = true;
let
  common = { platform }: { config, lib, pkgs, ... }:
    let
      cfg = config.services.tehai;
      helpers = import ../blue-service-helpers.nix { inherit lib; };
      mkBlueProgramPackage = import ../build/scripting/blue-program-package.nix { inherit pkgs; };
      live = "${cfg.stateDir}/machines";
      liveSubstituters = "${cfg.stateDir}/substituters.conf";
      checksSubstituters = cfg.substituters != [ ];
      requirementOf = url: cfg.substituterRequirements.${url} or null;
      declaredLine =
        url:
        let
          r = requirementOf url;
        in
        if r == null then
          url
        else
          lib.concatStringsSep " " (
            [
              url
              "locality=${r.locality}"
            ]
            ++ lib.optional (r.lanPrefixes != [ ]) "lan=${lib.concatStringsSep "," r.lanPrefixes}"
            ++ lib.optional (r.maxRttMs != null) "max_rtt_ms=${toString r.maxRttMs}"
            ++ lib.optional (r.maxFetchMs != null) "max_fetch_ms=${toString r.maxFetchMs}"
          );
      lanWithoutPrefix = lib.attrNames (
        lib.filterAttrs (_: r: r.locality == "lan" && r.lanPrefixes == [ ]) cfg.substituterRequirements
      );
      unlisted = lib.filter (u: !(lib.elem u cfg.substituters)) (lib.attrNames cfg.substituterRequirements);
      reloadCommand =
        if platform == "nixos" then
          "${pkgs.systemd}/bin/systemctl restart nix-daemon.service"
        else
          "/bin/launchctl kickstart -k system/org.nixos.nix-daemon";
      environment = {
        TEHAI_DECLARED = cfg.declaredPath;
        TEHAI_LIVE = live;
        TEHAI_STATE = "${cfg.stateDir}/state.json";
        TEHAI_TIMEOUT_S = toString cfg.timeoutSeconds;
        TEHAI_MAX_HANDSHAKE_MS = toString cfg.maxHandshakeMs;
        # By absolute path, so tehai runs the ssh nix itself uses and its state
        # names which one (`ssh` in state.json). macOS: /usr/bin/ssh, which
        # reads /etc/ssh/ssh_config like nix does.
        TEHAI_SSH = if platform == "nixos" then "${pkgs.openssh}/bin/ssh" else "/usr/bin/ssh";
      } // lib.optionalAttrs checksSubstituters {
        TEHAI_SUBSTITUTERS_DECLARED = "/etc/tehai/substituters";
        TEHAI_SUBSTITUTERS_LIVE = liveSubstituters;
        TEHAI_SUBSTITUTERS_STATE = "${cfg.stateDir}/substituters.json";
        TEHAI_CURL = if platform == "nixos" then "${pkgs.curl}/bin/curl" else "/usr/bin/curl";
        TEHAI_DEFAULT_LOCALITY = "any";
        TEHAI_ROUTE = if platform == "nixos" then "${pkgs.iproute2}/bin/ip" else "/sbin/route";
        TEHAI_PS = if platform == "nixos" then "${pkgs.procps}/bin/ps" else "/bin/ps";
        TEHAI_TUNNEL_INTERFACES = lib.concatStringsSep "," cfg.tunnelInterfaces;
        TEHAI_MAX_RTT_MS = toString cfg.maxRttMs;
        TEHAI_MAX_FETCH_MS = toString cfg.maxFetchMs;
      } // lib.optionalAttrs (checksSubstituters && cfg.steerNix && cfg.reloadDaemon) {
        TEHAI_RELOAD = reloadCommand;
      };
      package = mkBlueProgramPackage {
        name = "tehai";
        blue = cfg.blue;
        # The same entry as blue's own `tehai` package (blue flake.nix
        # `commands`); this one bakes in the module's environment. The wrapper
        # runs `blue run --quiet`, so the log holds only what tehai writes.
        source = ''
          use("tehai", [:main])
          main
        '';
        # macOS: /usr/bin/ssh, which reads /etc/ssh/ssh_config like nix does.
        extraPath = lib.optionals (platform == "nixos") [ pkgs.openssh pkgs.curl pkgs.iproute2 pkgs.procps ];
        env = environment;
      };
    in
    {
      options.services.tehai = {
        enable = lib.mkEnableOption "tehai: point nix at the remote builders that answer, checked every interval";
        blue = lib.mkOption {
          type = lib.types.package;
          default = pkgs.blue-with-bidamas or (throw "services.tehai.blue: no pkgs.blue-with-bidamas; pass a blue that resolves the tehai bidama");
          defaultText = lib.literalExpression "pkgs.blue-with-bidamas";
          description = "A blue binary that resolves the `tehai` bidama.";
        };
        intervalSeconds = lib.mkOption {
          type = lib.types.ints.positive;
          default = 15;
          description = "Seconds between checks: how long a builder that just died or came back can go unnoticed.";
        };
        timeoutSeconds = lib.mkOption {
          type = lib.types.ints.positive;
          default = 2;
          description = "ssh connect and keep-alive timeout for each check.";
        };
        maxHandshakeMs = lib.mkOption {
          type = lib.types.ints.unsigned;
          default = 0;
          description = "A builder whose protocol handshake takes longer than this many milliseconds is written down, as a dead one is; 0 is no bound.";
        };
        declaredPath = lib.mkOption {
          type = lib.types.str;
          default = "/etc/nix/machines";
          description = "The declared machines file (what the system config renders).";
        };
        stateDir = lib.mkOption {
          type = lib.types.str;
          default = if platform == "darwin" then "/var/run/tehai" else "/run/tehai";
          description = "Where the live machines file and state.json are written.";
        };
        steerNix = lib.mkOption {
          type = lib.types.bool;
          default = true;
          description = "Point nix's `builders` at the live file, and include the live substituters fragment. Off: tehai only observes.";
        };
        substituters = lib.mkOption {
          type = lib.types.listOf lib.types.str;
          default = [ ];
          description = ''
            Substituter URLs nix lists only while they answer. Each interval
            tehai reads every one's `nix-cache-info` and writes the live ones
            as an `extra-substituters` line to `<stateDir>/substituters.conf`,
            which nix.conf includes. A peer cache that is down then costs no
            narinfo lookup a connect timeout. Leave these out of the static
            substituter list. Empty: no substituter is checked.
          '';
        };
        substituterRequirements = lib.mkOption {
          type = lib.types.attrsOf (
            lib.types.submodule {
              options = {
                locality = lib.mkOption {
                  type = lib.types.enum [
                    "lan"
                    "any"
                  ];
                  default = "lan";
                  description = "lan: listed only while reached through a non-tunnel interface inside lanPrefixes and inside the round-trip and narinfo bounds. any: listed while its nix-cache-info answers.";
                };
                lanPrefixes = lib.mkOption {
                  type = lib.types.listOf lib.types.str;
                  default = [ ];
                  description = "IPv4 prefixes (a.b.c.d/n) the substituter's address must sit in; required for locality lan.";
                };
                maxRttMs = lib.mkOption {
                  type = lib.types.nullOr lib.types.ints.unsigned;
                  default = null;
                  description = "This substituter's TCP round-trip bound in milliseconds; null takes maxRttMs.";
                };
                maxFetchMs = lib.mkOption {
                  type = lib.types.nullOr lib.types.ints.unsigned;
                  default = null;
                  description = "This substituter's narinfo request bound in milliseconds; null takes maxFetchMs.";
                };
              };
            }
          );
          default = { };
          description = ''
            The locality each substituter URL must meet, keyed by the URL as
            listed in `substituters`. A URL with no entry is written bare and
            checked as locality any (up or down only), as before locality
            existed.
          '';
        };
        maxRttMs = lib.mkOption {
          type = lib.types.ints.unsigned;
          default = 5;
          description = "A locality lan substituter whose TCP round trip is longer than this many milliseconds is left out.";
        };
        maxFetchMs = lib.mkOption {
          type = lib.types.ints.unsigned;
          default = 50;
          description = "A locality lan substituter whose narinfo request takes longer than this many milliseconds is left out.";
        };
        tunnelInterfaces = lib.mkOption {
          type = lib.types.listOf lib.types.str;
          default = [
            "utun"
            "tailscale"
            "tun"
            "ppp"
            "wg"
            "ipsec"
            "gif"
            "stf"
            "zt"
          ];
          description = "Interface name prefixes that are tunnels: a locality lan substituter routed through one is left out.";
        };
        reloadDaemon = lib.mkOption {
          type = lib.types.bool;
          default = platform == "darwin";
          defaultText = lib.literalExpression ''platform == "darwin"'';
          description = ''
            Restart nix-daemon when the live substituter set changed since it
            started and no client is connected. The daemon reads nix.conf and
            the included fragment only at start, and a client does not
            forward settings read from a file, so without a restart a changed
            set reaches substitution only at the next daemon start.
          '';
        };
        watchNetwork = lib.mkOption {
          type = lib.types.bool;
          default = true;
          description = "On darwin, also run on a network change (launchd WatchPaths on /var/run/resolv.conf, which configd rewrites), not only every interval.";
        };
        package = lib.mkOption {
          type = lib.types.package;
          readOnly = true;
          default = package;
          description = "The tehai program as built (bin/tehai); also on PATH for a manual run.";
        };
      };

      config = lib.mkIf cfg.enable (lib.mkMerge [
        (if platform == "darwin"
          then helpers.mkBlueIntervalDarwin {
            name = "tehai";
            inherit package environment;
            intervalSeconds = cfg.intervalSeconds;
            watchPaths = lib.optionals (cfg.watchNetwork && checksSubstituters) [ "/var/run/resolv.conf" ];
          }
          else helpers.mkBlueIntervalNixos { name = "tehai"; inherit package environment; intervalSeconds = cfg.intervalSeconds; })
        { environment.systemPackages = [ package ]; }
        {
          assertions = [
            {
              assertion = lanWithoutPrefix == [ ];
              message = "services.tehai.substituterRequirements: locality lan needs lanPrefixes: ${toString lanWithoutPrefix}";
            }
            {
              assertion = unlisted == [ ];
              message = "services.tehai.substituterRequirements names URLs that services.tehai.substituters does not list: ${toString unlisted}";
            }
          ];
        }
        (lib.mkIf cfg.steerNix { nix.settings.builders = lib.mkForce "@${live}"; })
        (lib.mkIf checksSubstituters {
          environment.etc."tehai/substituters".text = lib.concatLines (map declaredLine cfg.substituters);
        })
        (lib.mkIf (cfg.steerNix && checksSubstituters) {
          nix.extraOptions = ''
            !include ${liveSubstituters}
          '';
        })
      ]);
    };
in
{
  darwinModule = common { platform = "darwin"; };
  nixosModule = common { platform = "nixos"; };
}
