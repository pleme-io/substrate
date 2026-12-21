# Home-manager module helpers for daemon + MCP tool services
#
# Reusable patterns shared by zoekt-mcp, codesearch, and any future tool
# that follows the daemon + MCP server entry pattern.
#
# Usage (in flake.nix):
#   homeManagerModules.default = import ./module {
#     hmHelpers = import "${substrate}/lib/hm-service-helpers.nix" { lib = nixpkgs.lib; };
#   };
#
# Usage (in module/default.nix):
#   { hmHelpers }: { lib, config, pkgs, ... }:
#   let inherit (hmHelpers) mkMcpOptions mkMcpServerEntry mkLaunchdService ...; in { ... }
{ lib }:
with lib;
let
  policies = import ./restart-policy.nix { inherit lib; };
  classes = import ./workload-class.nix { inherit lib; };
in
{
  # ─── MCP server entry options ─────────────────────────────────────────
  # Standard option set for services.<name>.mcp: { enable, package, serverEntry }
  #
  # serverEntry is internal — set by the module config, consumed by claude module.
  #
  # Example:
  #   options.services.myTool.mcp = hmHelpers.mkMcpOptions {
  #     defaultPackage = daemonCfg.package;
  #     defaultPackageText = "config.services.myTool.daemon.package";
  #   };
  mkMcpOptions = {
    defaultPackage,
    defaultPackageText ? null,
  }: {
    enable = mkOption {
      type = types.bool;
      default = false;
      description = "Generate MCP server entry (consumed by claude modules)";
    };

    package = mkOption {
      type = types.package;
      default = defaultPackage;
      description = "Package providing the MCP server binary";
    } // optionalAttrs (defaultPackageText != null) {
      defaultText = literalExpression defaultPackageText;
    };

    serverEntry = mkOption {
      type = types.attrs;
      default = {};
      internal = true;
      description = "DEPRECATED: use mkAnvilRegistration. Generated MCP server attrset.";
    };

    scopes = mkOption {
      type = types.listOf types.str;
      default = [];
      description = "Anvil scopes — controls which agent profiles receive this server. Empty = all profiles.";
    };
  };

  # ─── MCP server entry value (DEPRECATED — use mkAnvilRegistration) ───
  # Builds an mcpServerOpts-CONTRACT entry: plain data (command/args/env),
  # no wire keys. Normalized 2026-12-21 — it used to emit the wire shape
  # (`type = "stdio"`), the last producer of the pre-contract spelling;
  # claude's extraServers and anvil's registry share mcpServerOpts, and
  # mkResolvedServers (mcp-helpers.nix) now accepts contract data directly
  # (missing keys read as the option defaults). Kept as the deprecated
  # alias so every service module migrated by existing.
  #
  # Example:
  #   hmHelpers.mkMcpServerEntry {
  #     command = "${mcpCfg.package}/bin/zoekt-mcp";
  #     env.ZOEKT_URL = "http://localhost:${toString port}";
  #   }
  mkMcpServerEntry = {
    command,
    args ? [],
    env ? {},
  }: {
    command = toString command;
  } // optionalAttrs (args != []) {
      inherit args;
    }
    // optionalAttrs (env != {}) {
      inherit env;
    };

  # ─── Anvil self-registration ────────────────────────────────────────
  # Generates config that writes an MCP server definition to anvil.
  # Used by service modules to register with blackmatter-anvil when
  # mcp.enable = true, eliminating the need for manual bridge code.
  #
  # Returns a config attrset: { blackmatter.components.anvil.mcp.servers.<name> = { ... }; }
  #
  # Requires blackmatter-anvil module to be loaded (standard for all
  # pleme-io deployments via darwinConfigurations sharedModules).
  #
  # Example:
  #   config = mkIf mcpCfg.enable (mkAnvilRegistration {
  #     name = "zoekt";
  #     command = "zoekt-mcp";
  #     package = mcpCfg.package;
  #     env.ZOEKT_URL = "http://localhost:6070";
  #     scopes = mcpCfg.scopes;
  #   });
  mkAnvilRegistration = {
    name,
    command,
    args ? [],
    env ? {},
    envFiles ? {},
    enable ? true,
    package ? null,
    description ? "",
    scopes ? [],
    agents ? [],
  }: {
    blackmatter.components.anvil.mcp.servers.${name} = {
      inherit command args env envFiles description scopes agents enable;
    } // optionalAttrs (package != null) { inherit package; };
  };

  # ─── Darwin launchd service (persistent, KeepAlive) ───────────────────
  # Returns a config block: { launchd.agents.<name> = { ... }; }
  #
  # Example:
  #   hmHelpers.mkLaunchdService {
  #     name = "zoekt-webserver";
  #     label = "io.pleme.zoekt-webserver";
  #     command = "${pkg}/bin/zoekt-webserver";
  #     args = ["-index" indexDir "-listen" ":${port}"];
  #     logDir = "${homeDir}/Library/Logs";
  #   }
  # `nice` / `lowPriorityIO` / `maxOpenFiles` are opt-in caps (all default to
  # unset/off, so every existing consumer is unaffected) — the generalized
  # "keeps a low profile, capped consumption at any given time" primitive.
  # `maxOpenFiles` sets both Soft and Hard NumberOfFiles: an OS-enforced
  # ceiling on how many file descriptors THIS process can hold, so a single
  # background indexing daemon can never contend the whole system's fd table
  # (the class of failure that stopped a `nix run .#rebuild` and correlated
  # with unrelated app crashes on 2026-07-10 — traced to launchd agents with
  # no resource ceiling at all, not a bug in any one daemon's own logic).
  mkLaunchdService = {
    name,
    label,
    command,
    args ? [],
    env ? {},
    logDir,
    keepAlive ? true,
    # "always" | "on-failure" | null (./restart-policy.nix); when set it
    # decides KeepAlive, and null leaves `keepAlive` in charge.
    restartPolicy ? null,
    runAtLoad ? true,
    processType ? "Adaptive",
    nice ? null,
    lowPriorityIO ? false,
    workloadClass ? null,
    maxOpenFiles ? null,
  }: {
    launchd.agents.${name} = {
      enable = true;
      config = {
        Label = label;
        ProgramArguments = [command] ++ args;
        RunAtLoad = runAtLoad;
        KeepAlive = policies.keepAliveOr keepAlive restartPolicy;
        StandardOutPath = "${logDir}/${name}.log";
        StandardErrorPath = "${logDir}/${name}.err";
      } // classes.launchdOr ({
        ProcessType = processType;
      } // optionalAttrs (nice != null) {
        Nice = nice;
      } // optionalAttrs lowPriorityIO {
        LowPriorityIO = true;
      }) workloadClass // optionalAttrs (env != {}) {
        EnvironmentVariables = env;
      } // optionalAttrs (maxOpenFiles != null) {
        SoftResourceLimits.NumberOfFiles = maxOpenFiles;
        HardResourceLimits.NumberOfFiles = maxOpenFiles;
      };
    };
  };

  # ─── Darwin launchd periodic task ─────────────────────────────────────
  # Returns a config block for a periodic (StartInterval) launchd agent.
  # Runs as low-priority background work with IO throttling.
  mkLaunchdPeriodicTask = {
    name,
    label,
    command,
    args ? [],
    interval,
    logDir,
    runAtLoad ? true,
  }: {
    launchd.agents.${name} = {
      enable = true;
      config = {
        Label = label;
        ProgramArguments = [command] ++ args;
        StartInterval = interval;
        RunAtLoad = runAtLoad;
        ProcessType = "Background";
        LowPriorityIO = true;
        Nice = 10;
        StandardOutPath = "${logDir}/${name}.log";
        StandardErrorPath = "${logDir}/${name}.err";
      };
    };
  };

  # ─── Linux systemd user service (persistent) ─────────────────────────
  # Returns a config block: { systemd.user.services.<name> = { ... }; }
  mkSystemdService = {
    name,
    description,
    command,
    args ? [],
    env ? {},
    after ? ["default.target"],
    wantedBy ? ["default.target"],
    preStart ? null,
    # "always" | "on-failure" | null (./restart-policy.nix); null keeps
    # Restart=on-failure.
    restartPolicy ? null,
    restartSec ? 5,
    workloadClass ? null,
    # ── ★ A START LIMIT THAT CAN ACTUALLY BE REACHED ────────────────────
    # systemd's start limit is `StartLimitBurst` starts within
    # `StartLimitIntervalSec`; its DEFAULT is 5 starts / 10s. With
    # `RestartSec = 5` only ~2 starts land inside a 10s window, so the default
    # limit is UNREACHABLE: a unit whose failure is PERMANENT restarts forever,
    # in `activating`, which `systemctl --failed` does not list. Nothing
    # surfaces it.
    #
    # MEASURED 2026-08-05 on rio, on a unit generated by THIS helper:
    # `wadachi-daemon` reached 531 restarts and climbing (~1374 journal lines
    # per ten minutes) because one unreadable directory under its watch root
    # made the failure permanent. A systemd USER unit, so invisible to the
    # system manager's failed list as well. Three siblings the same night
    # (`sui-cache-serve`, `pleme-gitops`, `seed-grafana-*` at NRestarts=10854
    # over ~15h) were the same miscalibration in hand-written units.
    #
    # 3 starts / 300s against RestartSec=5: three attempts span ~10-15s, well
    # inside the window, so a permanent fault reaches `failed` in under a
    # minute. A transient fault (one crash then a clean start) never approaches
    # it, so ordinary resilience is unchanged — this bounds only the
    # pathological case.
    #
    # OVERRIDABLE on purpose: a unit whose permanent death is worse than its
    # looping legitimately wants unbounded retry. On rio the fleet guard found
    # exactly that shape in upstream nixpkgs units — `sshd` and `k3s` ship
    # `StartLimitIntervalSec=0` deliberately, because a permanently-dead sshd
    # locks you out of the box. Note `0` DISABLES rate limiting rather than
    # tightening it.
    #
    # These are [Unit] keys. In [Service] systemd logs "Unknown key name" and
    # IGNORES them — the limit would read as set and enforce nothing, which is
    # the same invisible-failure class this closes.
    startLimitIntervalSec ? 300,
    startLimitBurst ? 3,
  }: {
    systemd.user.services.${name} = {
      Unit = {
        Description = description;
        After = after;
        StartLimitIntervalSec = startLimitIntervalSec;
        StartLimitBurst = startLimitBurst;
      };
      Service = {
        Type = "simple";
        ExecStart = concatStringsSep " " ([command] ++ args);
        Restart = policies.restartOr "on-failure" restartPolicy;
        RestartSec = restartSec;
      } // classes.systemdOr {} workloadClass // optionalAttrs (env != {}) {
        Environment = mapAttrsToList (k: v: "${k}=${v}") env;
      } // optionalAttrs (preStart != null) {
        ExecStartPre = preStart;
      };
      Install.WantedBy = wantedBy;
    };
  };

  # ─── Linux systemd periodic task (oneshot + timer) ───────────────────
  # Returns a config block with both the oneshot service and its timer.
  mkSystemdPeriodicTask = {
    name,
    description,
    command,
    args ? [],
    interval,
    after ? [],
    bootDelay ? "30s",
  }: {
    systemd.user.services.${name} = {
      Unit = {
        Description = description;
      } // optionalAttrs (after != []) {
        After = after;
      };
      Service = {
        Type = "oneshot";
        ExecStart = concatStringsSep " " ([command] ++ args);
      };
    };

    systemd.user.timers.${name} = {
      Unit.Description = "${description} timer";
      Timer = {
        OnBootSec = bootDelay;
        OnUnitActiveSec = "${toString interval}s";
        Unit = "${name}.service";
      };
      Install.WantedBy = ["timers.target"];
    };
  };
}
