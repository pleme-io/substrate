# Home-manager MCP server deployment helpers
#
# Reusable patterns for AI coding agent MCP server management.
# Provides option types, wrapper script generation, server resolution,
# per-agent/scope filtering, and context wrapper generation.
#
# Used by: blackmatter-anvil, blackmatter-claude (via generatedServers)
#
# Agent Categories:
#   1. mcpjson  — anvil writes config file (Cursor, VS Code, Gemini, Rovo Dev)
#   2. claude   — agent reads anvil.generatedServers, deep-merges own config (Claude Code)
#   3. opencode — agent reads anvil.generatedServers in own module (OpenCode)
#   4. context  — anvil.contexts generates wrapper binaries (claude-pleme, claude-akeyless)
#
# Usage (in flake.nix):
#   homeManagerModules.default = import ./module {
#     mcpHelpers = import "${substrate}/lib/hm-mcp-helpers.nix" { lib = nixpkgs.lib; };
#   };
#
# Usage (in module/default.nix):
#   { mcpHelpers }: { lib, config, pkgs, ... }:
#   let inherit (mcpHelpers) mcpServerOpts agentOpts mkMcpWrapper mkResolvedServers; in { ... }
{ lib }:
with lib;
let
  # ─── The one defaults table ─────────────────────────────────────────
  # Every default an mcpServerOpts entry carries, declared ONCE. The
  # option declarations below read their defaults from this table, and the
  # resolver reads the same table through `or` when it is handed CONTRACT
  # DATA (an entry written by hand or a helper, missing the module
  # system's merge). One table, two readers — a default changed here is
  # changed everywhere, and a divergence between option default and
  # resolver fallback is unrepresentable.
  serverDefaults = {
    enable = true;
    transport = "stdio";
    url = null;
    headers = { };
    headersHelper = null;
    command = "";
    args = [ ];
    env = { };
    envFiles = { };
    inheritEnvironment = false;
    passEnvironment = [ ];
    package = null;
    description = "";
    agents = [ ];
    scopes = [ ];
    hosts = [ ];
  };

  # ─── Internal: resolve command path from server definition ──────────
  # `or` fallbacks read serverDefaults: the resolver accepts CONTRACT
  # DATA as well as merged option values. One projector, both inputs —
  # the normalization that lets every registration surface (anvil
  # registry, claude extraServers, services.*.mcp.serverEntry) resolve
  # identically.
  _mkCommandPath = server:
    if (server.package or serverDefaults.package) != null && !(lib.hasPrefix "/" server.command)
    then "${server.package}/bin/${server.command}"
    else server.command;
# rec needed: mkResolvedServers→mkMcpWrapper, mkMcpJson→mkFilterForAgent,
# mkMcpAgentConfigs→mkMcpJson
in rec {
  # ─── MCP Server Option Type ────────────────────────────────────────
  # Submodule for defining an MCP server: command, args, credentials, etc.
  #
  # Example:
  #   options.mcp.servers = mkOption {
  #     type = types.attrsOf (types.submodule mcpHelpers.mcpServerOpts);
  #   };
  mcpServerOpts = { ... }: {
    options = {
      # Defaults read from `serverDefaults` — the one table — so a default
      # here and the resolver's `or` fallback can never diverge.
      enable = mkOption {
        type = types.bool;
        default = serverDefaults.enable;
        description = "Whether this MCP server is active.";
      };

      transport = mkOption {
        type = types.enum [ "stdio" "http" ];
        default = serverDefaults.transport;
        description = ''
          stdio: anvil launches `command` locally. http: a remote MCP server at
          `url` (streamable HTTP); the agent owns the connection and its auth
          (OAuth or static `headers`), so `command`, `args`, `env`, `envFiles`
          and `package` are not used.
        '';
      };

      url = mkOption {
        type = types.nullOr types.str;
        default = serverDefaults.url;
        description = "Remote MCP endpoint. Required when transport = \"http\".";
      };

      headers = mkOption {
        type = types.attrsOf types.str;
        default = serverDefaults.headers;
        description = "Static HTTP headers for an http server. Never put a secret here: it lands in the Nix store.";
      };

      headersHelper = mkOption {
        type = types.nullOr types.str;
        default = serverDefaults.headersHelper;
        description = ''
          Command the agent runs at connect time; it prints the request headers
          as one JSON object. This is how an http server gets a secret header:
          the secret stays in a file the command reads, never in the store,
          argv or the config. Claude Code reads it; other agents do not, so
          restrict such a server with `agents`.
        '';
      };

      command = mkOption {
        type = types.str;
        default = serverDefaults.command;
        description = "Executable command (binary name or path). Required when transport = \"stdio\".";
      };

      args = mkOption {
        type = types.listOf types.str;
        default = serverDefaults.args;
        description = "Arguments to pass to the command.";
      };

      env = mkOption {
        type = types.attrsOf types.str;
        default = serverDefaults.env;
        description = "Static environment variables baked into the wrapper script.";
      };

      envFiles = mkOption {
        type = types.attrsOf types.str;
        default = serverDefaults.envFiles;
        description = "Env vars resolved from files at runtime. Key = var name, value = file path.";
      };

      inheritEnvironment = mkOption {
        type = types.bool;
        default = serverDefaults.inheritEnvironment;
        description = ''
          false: the wrapper starts the server from an empty environment plus
          `baseEnvironment`, `passEnvironment`, and the server's own `env` and
          `envFiles`. true: the server inherits the launching agent's whole
          environment (the behaviour before 2026-10-27, when a grafana server
          started with basic auth from a GRAFANA_PASSWORD meant for another app).
        '';
      };

      passEnvironment = mkOption {
        type = types.listOf types.str;
        default = serverDefaults.passEnvironment;
        description = "Extra variable names passed through from the launching environment when inheritEnvironment = false.";
      };

      package = mkOption {
        type = types.nullOr types.package;
        default = serverDefaults.package;
        description = "Nix package providing the binary. Command is resolved relative to this.";
      };

      description = mkOption {
        type = types.str;
        default = serverDefaults.description;
        description = "Human-readable description of what this server provides.";
      };

      agents = mkOption {
        type = types.listOf types.str;
        default = [];
        description = "Restrict to these agents. Empty list = deploy to all agents.";
      };

      scopes = mkOption {
        type = types.listOf types.str;
        default = [];
        description = "Restrict to these profile scopes. Empty list = all scopes.";
      };

      hosts = mkOption {
        type = types.listOf types.str;
        default = [];
        description = "Restrict to these hosts (networking.hostName). Empty list = all hosts.";
      };
    };
  };

  # ─── Agent Option Type ─────────────────────────────────────────────
  # Submodule for registering an AI coding agent that consumes MCP servers.
  #
  # Example:
  #   options.agents = mkOption {
  #     type = types.attrsOf (types.submodule mcpHelpers.agentOpts);
  #   };
  agentOpts = { ... }: {
    options = {
      enable = mkOption {
        type = types.bool;
        default = false;
        description = "Whether this agent is active.";
      };

      configPath = mkOption {
        type = types.str;
        description = "Relative path under home dir for MCP config file.";
        example = ".cursor/mcp.json";
      };

      remoteUrlKey = mkOption {
        type = types.str;
        default = "url";
        description = "Key an mcpjson agent reads a remote server's URL from (Antigravity CLI: serverUrl).";
      };

      configFormat = mkOption {
        type = types.enum [ "mcpjson" "claude" "opencode" ];
        default = "mcpjson";
        description = ''
          Config format:
          - mcpjson: standard { "mcpServers": { ... } } JSON (Cursor, VS Code, Gemini)
          - claude: skip deployment — module manages its own config via deep merge
          - opencode: skip deployment — module reads anvil.generatedServers directly (like claude)
        '';
      };

      extraServers = mkOption {
        type = types.attrs;
        default = {};
        description = "Agent-specific MCP servers merged with shared servers.";
      };
    };
  };

  # ─── Wrapper Script Generator ──────────────────────────────────────
  # Generates a shell wrapper for an MCP server. With inheritEnvironment =
  # false (the default) every stdio server gets one, so it starts from a
  # clean environment. Returns null only for an inheriting server with no env
  # and no envFiles (direct binary reference used instead).
  #
  # Requires pkgs for writeShellScript (passed as first arg, curried).
  #
  # Example:
  #   wrapper = mcpHelpers.mkMcpWrapper pkgs "github" serverCfg;
  # The variables every server keeps when inheritEnvironment = false: the
  # process basics, locale, TLS trust and XDG directories.
  baseEnvironment = [
    "PATH" "HOME" "USER" "LOGNAME" "SHELL" "TMPDIR" "TERM" "TZ"
    "LANG" "LC_ALL" "LC_CTYPE"
    "SSL_CERT_FILE" "SSL_CERT_DIR" "NIX_SSL_CERT_FILE" "CURL_CA_BUNDLE"
    "REQUESTS_CA_BUNDLE" "NODE_EXTRA_CA_CERTS"
    "XDG_CONFIG_HOME" "XDG_CACHE_HOME" "XDG_DATA_HOME" "XDG_STATE_HOME" "XDG_RUNTIME_DIR"
  ];

  # The names a clean-environment wrapper passes to the server.
  mcpAllowedEnvironment = server:
    unique (baseEnvironment ++ (server.passEnvironment or serverDefaults.passEnvironment)
      ++ attrNames (server.env or serverDefaults.env) ++ attrNames (server.envFiles or serverDefaults.envFiles));

  # The wrapper body, pure so it can be tested without pkgs. `envBin` is the
  # absolute path of a coreutils `env`.
  mkMcpWrapperText = { envBin, caBundle ? null }: name: server: let
    cmd = _mkCommandPath server;

    clean = !(server.inheritEnvironment or serverDefaults.inheritEnvironment);

    trustDefaults = optionalString (clean && caBundle != null) ''
      export NIX_SSL_CERT_FILE="''${NIX_SSL_CERT_FILE:-${caBundle}}"
      export SSL_CERT_FILE="''${SSL_CERT_FILE:-${caBundle}}"
    '';

    envFileExports = concatStringsSep "\n" (mapAttrsToList (var: path: ''
      if [ -f ${escapeShellArg path} ]; then
        export ${var}="$(cat ${escapeShellArg path})"
      fi
    '') (server.envFiles or serverDefaults.envFiles));

    staticExports = concatStringsSep "\n" (mapAttrsToList (var: val: ''
      export ${var}=${escapeShellArg val}
    '') (server.env or serverDefaults.env));

    cleanEnv = concatStringsSep " " (map (var: ''''${${var}+"${var}=''$${var}"}'')
      (mcpAllowedEnvironment server));

    launcher =
      if clean then "${escapeShellArg envBin} -i ${cleanEnv} "
      else "";
  in ''
    ${envFileExports}
    ${staticExports}
    ${trustDefaults}
    exec ${launcher}${escapeShellArg cmd} ${concatStringsSep " " (map escapeShellArg (server.args or serverDefaults.args))}
  '';

  mkMcpWrapper = pkgs: name: server: let
    cmd = _mkCommandPath server;

    needsWrapper = (server.envFiles or serverDefaults.envFiles) != {} || (server.env or serverDefaults.env) != {}
      || !(server.inheritEnvironment or serverDefaults.inheritEnvironment);

    script = pkgs.writeShellScript "mcp-${name}"
      (mkMcpWrapperText {
        envBin = "${pkgs.coreutils}/bin/env";
        caBundle = "${pkgs.cacert}/etc/ssl/certs/ca-bundle.crt";
      } name server);
  in
    if !needsWrapper then null
    # A wrapper whose inner exec does not exist still BUILDS, still deploys,
    # and still registers: the agent then reports "Connection closed" with no
    # other evidence, and the server can stay dead for weeks. Measured
    # 2026-10-07: `aws` named `aws-api-mcp-server` while its package ships
    # `bin/awslabs.aws-api-mcp-server` (a namespace-package entry point), so
    # `${package}/bin/${command}` was a path that nothing wrote.
    #
    # Checked here, where the derivation already forces the package, that
    # becomes a rebuild failure naming the server. Only when `package` is set:
    # a bare `command` is resolved from the consumer's PATH at RUN time, which
    # is a different promise and not ours to check.
    else if (server.package or serverDefaults.package) == null then script
    else
      pkgs.runCommand "mcp-${name}" { } ''
        if [ ! -x ${escapeShellArg cmd} ]; then
          echo "mcp server ${escapeShellArg name}: ${cmd} is not an executable file; the package installs:" >&2
          ls ${escapeShellArg "${server.package}"}/bin >&2 || true
          exit 1
        fi
        ln -s ${script} $out
      '';

  # ─── Resolve Servers ───────────────────────────────────────────────
  # Transforms server option definitions into resolved MCP entry format.
  # Only includes enabled servers. Generates wrappers as needed.
  # Accepts BOTH merged option values and CONTRACT DATA (attrsets missing
  # the option defaults — a hand-written or helper-produced entry): every
  # key is read with its option default, so `enable` absent means enabled.
  #
  # Returns: { name = { type = "stdio"; command = "..."; args = [...]; }; }
  #
  # Example:
  #   resolved = mcpHelpers.mkResolvedServers pkgs cfg.mcp.servers;
  mkResolvedServers = pkgs: servers: let
    enabled = filterAttrs (_: s: s.enable or serverDefaults.enable) servers;
  in mapAttrs (name: server:
    if (server.transport or serverDefaults.transport) == "http" then
      assert (server.url or serverDefaults.url) != null
        || throw "mcp server ${name}: transport = \"http\" needs `url`";
      { type = "http"; inherit (server) url; }
      // optionalAttrs ((server.headers or serverDefaults.headers) != {}) { inherit (server) headers; }
      // optionalAttrs ((server.headersHelper or serverDefaults.headersHelper) != null) { inherit (server) headersHelper; }
    else
      assert (server.command or serverDefaults.command) != ""
        || throw "mcp server ${name}: transport = \"stdio\" needs `command`";
      let
        wrapper = mkMcpWrapper pkgs name server;
        directCmd = _mkCommandPath server;
      in {
        type = "stdio";
        command = if wrapper != null then "${wrapper}" else directCmd;
        args = if wrapper != null then [] else (server.args or serverDefaults.args);
      }) enabled;

  # ─── Per-Agent Filtering ───────────────────────────────────────────
  # Filters resolved servers for a specific agent. Servers with empty
  # agents list are included for all agents. Uses the original serverDefs
  # to check each server's agents list (not the resolved values).
  #
  # Example:
  #   cursorServers = mcpHelpers.mkFilterForAgent cfg.mcp.servers resolved "cursor";
  mkFilterForAgent = serverDefs: resolvedServers: agentName:
    filterAttrs (sname: _:
      let srv = serverDefs.${sname}; in
      srv.agents == [] || elem agentName srv.agents
    ) resolvedServers;

  # ─── Per-Scope Filtering ──────────────────────────────────────
  # Filters resolved servers for a specific scope/profile. Servers with
  # empty scopes list are included in all scopes.
  #
  # Example:
  #   plemeServers = mcpHelpers.mkFilterForScope cfg.mcp.servers resolved "pleme";
  mkFilterForScope = serverDefs: resolvedServers: scopeName:
    filterAttrs (sname: _:
      let srv = serverDefs.${sname}; in
      srv.scopes == [] || elem scopeName srv.scopes
    ) resolvedServers;

  # ─── Per-Host Filtering ───────────────────────────────────────────
  # Filters resolved servers for a specific host (networking.hostName).
  # Servers with empty hosts list are included on all hosts. An empty
  # hostName ("") disables host filtering (all servers pass) — the safe
  # default for standalone HM that doesn't wire a host name.
  mkFilterForHost = serverDefs: resolvedServers: hostName:
    filterAttrs (sname: _:
      let h = serverDefs.${sname}.hosts or []; in
      h == [] || hostName == "" || elem hostName h
    ) resolvedServers;

  # ─── Combined Agent + Scope Filtering ────────────────────────────
  # Applies both agent and scope filters (intersection). Use this when
  # you need servers matching a specific agent AND scope simultaneously.
  #
  # Example:
  #   servers = mcpHelpers.mkFilterForAgentAndScope cfg.mcp.servers resolved "claude" "pleme";
  mkFilterForAgentAndScopeWith = { exclusive ? false }: serverDefs: resolvedServers: agentName: scopeName:
    filterAttrs (sname: _:
      let srv = serverDefs.${sname}; in
      (srv.agents == [] || elem agentName srv.agents) &&
      ((!exclusive && srv.scopes == []) || elem scopeName srv.scopes)
    ) resolvedServers;

  mkFilterForAgentAndScope = mkFilterForAgentAndScopeWith { };

  # ─── Context Wrapper Generator ──────────────────────────────────
  # Generates a shell wrapper binary for an org context + agent pair.
  # The wrapper sets WORKSPACE, filters MCP by scope, handles auth,
  # and execs the target binary with settings + MCP config flags.
  #
  # Used by blackmatter-anvil's contexts option to generate binaries
  # like claude-pleme, claude-akeyless.
  #
  # Example:
  #   pkg = mcpHelpers.mkContextWrapper pkgs {
  #     ctxName = "pleme"; scope = "pleme"; ctxEnv = {};
  #     agentName = "claude"; agent = { targetBin = "claude"; settings = { ... }; ... };
  #     serverDefs = cfg.mcp.servers; resolvedServers = resolved;
  #   };
  mkContextWrapper = pkgs: {
    ctxName, scope, ctxEnv ? {},
    agentName, agent,
    serverDefs, resolvedServers,
    mcpExclusive ? false, mcpStrict ? false,
  }: let
    scopedServers = mkFilterForAgentAndScopeWith { exclusive = mcpExclusive; } serverDefs resolvedServers agentName scope;

    settingsJson = pkgs.writeText "${agentName}-${ctxName}-settings.json"
      (builtins.toJSON agent.settings);

    mcpJson = pkgs.writeText "${agentName}-${ctxName}-mcp.json"
      (builtins.toJSON { mcpServers = scopedServers; });

    authExports = concatStringsSep "\n" (
      (optional (agent.auth.apiKeyFile or null != null) ''
        key_file=${escapeShellArg agent.auth.apiKeyFile}
        if [ -f "$key_file" ]; then
          export ANTHROPIC_API_KEY="$(cat "$key_file")"
        fi
      '')
      ++ (mapAttrsToList (k: v: ''export ${k}=${escapeShellArg v}'') (agent.auth.env or {}))
    );

    envExports = concatStringsSep "\n"
      (mapAttrsToList (k: v: ''export ${k}=${escapeShellArg v}'') ctxEnv);

    unsetExports = concatStringsSep "\n"
      (map (v: "unset ${v}") (agent.unsetEnv or []));

    configDirSetup = optionalString ((agent.configDir or null) != null) ''
      export CLAUDE_CONFIG_DIR=${escapeShellArg agent.configDir}
      mkdir -p "$CLAUDE_CONFIG_DIR"
    '';

    extraArgsStr = concatStringsSep " " (map escapeShellArg
      ((optional mcpStrict "--strict-mcp-config") ++ (agent.extraArgs or [])));

    # Optional shell snippet executed after env setup but before exec.
    # Used by context consumers (e.g. anvil's claude.ai-connector
    # reconciliation) to reconcile drift in CLAUDE_CONFIG_DIR-managed
    # files on every launch. Keep the snippet idempotent — it runs
    # every invocation.
    preExecSnippet = agent.preExec or "";
  in
    pkgs.writeShellScriptBin "${agentName}-${ctxName}" ''
      export WORKSPACE=${escapeShellArg ctxName}
      ${envExports}
      ${configDirSetup}
      ${authExports}
      ${unsetExports}
      ${preExecSnippet}
      exec ${agent.targetBin} \
        --settings ${settingsJson} \
        --mcp-config ${mcpJson} \
        ${extraArgsStr} \
        "$@"
    '';

  # ─── MCP JSON Config ───────────────────────────────────────────────
  # Generates a standard MCP JSON config string for an agent.
  #
  # Example:
  #   json = mcpHelpers.mkMcpJson {
  #     serverDefs = cfg.mcp.servers;
  #     resolvedServers = resolved;
  #     agentName = "cursor";
  #     extraServers = agent.extraServers;
  #   };
  mkMcpJson = { serverDefs, resolvedServers, agentName, extraServers ? {}, remoteUrlKey ? "url" }:
    let
      filtered = mkFilterForAgent serverDefs resolvedServers agentName;
      rekey = srv:
        if remoteUrlKey != "url" && srv ? url
        then removeAttrs srv [ "url" ] // { ${remoteUrlKey} = srv.url; }
        else srv;
    in builtins.toJSON {
      mcpServers = mapAttrs (_: rekey) (filtered // extraServers);
    };

  # ─── Agent Config Deployment ───────────────────────────────────────
  # Generates home.file entries for all mcpjson-format agents.
  # Returns an attrset suitable for merging into home.file.
  #
  # Example:
  #   home.file = mkMerge [
  #     (mcpHelpers.mkMcpAgentConfigs {
  #       serverDefs = cfg.mcp.servers;
  #       resolvedServers = resolved;
  #       agents = cfg.agents;
  #     })
  #   ];
  mkMcpAgentConfigs = { serverDefs, resolvedServers, agents }:
    mkMerge (mapAttrsToList (agentName: agent:
      optionalAttrs (agent.enable && agent.configFormat == "mcpjson") {
        "${agent.configPath}".text = mkMcpJson {
          inherit serverDefs resolvedServers agentName;
          extraServers = agent.extraServers;
          remoteUrlKey = agent.remoteUrlKey or "url";
        };
      }
    ) agents);

  # ─── MCP Kind Registry ─────────────────────────────────────────────
  # kind → { serverPrefix?; mkServer = args: <partial server opts>; credEnvs?; }
  #   mkServer returns the kind's command/args/package/env/description. The
  #   fleet wires enable/scopes/envFiles. credEnvs lists the env vars that
  #   are file-backed credentials (dummy-managed by default; a fleet entry's
  #   `creds` overrides) — EMPTY for a kind that takes its credential as a
  #   file PATH on argv and reads it itself (splunk/holofote), so the secret
  #   never crosses the wrapper's env. Org modules extend via
  #   `(mcpKinds pkgs) // {...}`.
  # Generic kinds only — org-specific kinds (e.g. akeyless-jit) live in the
  # org module per the "generic in substrate, org kinds extend" decision.
  mcpKinds = pkgs: let
    grafanaReadOnly = [
      "-disable-write" "-enabled-tools"
      "search,datasource,prometheus,loki,incident,alerting,oncall,sift,asserts,pyroscope,dashboard,annotations,navigation"
    ];
    # The one attr the splunk kind reads from the CONSUMER's package set. Named
    # once, here, so the kind's `packageAttr` declaration and its `package`
    # default cannot disagree.
    splunkPackageAttr = "holofote-mcp";
  in {
    grafana = {
      mkServer = { url }: {
        package = pkgs.mcp-grafana; command = "mcp-grafana";
        args = grafanaReadOnly; env.GRAFANA_URL = url;
        description = "Grafana (read-only) — ${url}";
      };
      credEnvs = [ "GRAFANA_SERVICE_ACCOUNT_TOKEN" ];
    };
    datadog = {
      mkServer = { site ? "datadoghq.com" }: {
        package = pkgs.callPackage ./pkgs/mcp-server-datadog.nix { };
        command = "mcp-server-datadog";
        env.DATADOG_SITE = site; description = "Datadog — metrics/APM/logs (${site})";
      };
      credEnvs = [ "DATADOG_API_KEY" "DATADOG_APP_KEY" ];
    };
    # splunk — holofote-mcp, the pleme-io-native observe-only Splunk MCP
    # (rmcp, stdio). Replaces `npx -y @splunk/mcp-server`, which was never
    # verified and 404s on npm (measured 2026-09-09) — that kind was dead on
    # every host that enabled it, and nix could not tell.
    #
    # credEnvs is deliberately EMPTY, and that is the whole point of the
    # shape. The wrapper `cat`s every envFiles entry into an env var; holofote
    # instead takes the credential FILES on argv (--user-file/--password-file
    # or --token-file), reads them itself AT CALL TIME (rotation-safe) and
    # holds the bytes only in zeroize::Zeroizing — never argv, env, logs or
    # answers. Same precedent as KUBECONFIG above: the secret is a PATH the
    # server opens, not a value the wrapper exports. A fleet entry therefore
    # needs no `creds` — with credEnvs = [] mkMcpFleet emits no envFiles,
    # no dummy homeFile and no sopsSecret for it.
    #
    # `pkgs.holofote-mcp` is supplied by the CONSUMER's overlay (the holofote
    # flake input applied fleet-wide, exactly as blackmatter-akeyless's
    # breathe/ensaio kinds take pkgs.breathe-mcp / pkgs.ensaio-mcp) — no
    # ./pkgs/ derivation here because the binary is ours, not vendored.
    # `package` stays overridable for a pinned or locally-built holofote.
    #
    # That attr is DECLARED as `packageAttr`, so a consumer can read which
    # package this kind needs without forcing it (★★ CATALOG REFLECTION —
    # pleme-io/nix's `mcp-kind-consumer-packages-are-supplied` fleet gate
    # reads every kind's declaration off its pinned substrate and asks its
    # overlaid pkgs, per system, whether the attr is there). And when the
    # attr is absent, the default THROWS BY NAME with the remedy, instead of
    # Nix's bare `attribute 'holofote-mcp' missing` from inside the wrapper —
    # which is what a routine input bump produced on 2026-09-09, when this
    # kind (260e6de) was on origin/main before any consumer carried the
    # overlay. The throw is still only a name for a wedge; the consumer-side
    # gate is what refuses to ship it.
    #
    # `configFile` is holofote's `--config`: the shikumi YAML overlay for the
    # BOUNDS (`HolofoteConfig` — max_results, default_indexes_limit, poll
    # interval, max_search_seconds, job ttl / auto_cancel, connect + request
    # timeouts). Nothing in it identifies a host or a credential; those are
    # argv, per host. null → the binary's prescribed tier, no flag emitted.
    #
    # `tls` is a typed per-host POSTURE, not a global toggle: Splunk's stock
    # management cert on :8089 is self-signed, so one tenant wants `system`,
    # a lab wants `accept-any`, a hardened tenant wants `ca:<PEM_PATH>`.
    # holofote names the posture in every `blind` TLS answer, so a wrong one
    # is diagnosable from the agent side.
    #
    # Both credential forms are eval-rejected here rather than left to the
    # binary: clap would refuse a half pair or both forms together at server
    # START, which the agent only ever sees as a dead MCP server.
    splunk = {
      packageAttr = splunkPackageAttr;
      mkServer =
        { url, label ? url, userFile ? null, passwordFile ? null, tokenFile ? null
        , tls ? "system", configFile ? null
        , package ? pkgs.${splunkPackageAttr} or (throw "mcpKinds.splunk (${url}): pkgs.${splunkPackageAttr} is absent — this kind's binary is supplied by the CONSUMER's package set, never by substrate. Apply the holofote flake input's overlay fleet-wide (in pleme-io/nix: overlays/holofote.nix registered in parts/overlays.nix `baseOverlays`, the breathe/ensaio precedent) or pass `package` on the entry. The substrate bump that brought this kind and that overlay land in ONE commit, never in sequence.") }:
        assert (userFile == null) == (passwordFile == null)
          || throw "mcpKinds.splunk (${url}): --user-file and --password-file must appear together (got userFile=${toString userFile}, passwordFile=${toString passwordFile}); session-key auth needs both";
        assert (userFile != null) || tokenFile != null
          || throw "mcpKinds.splunk (${url}): a splunk entry needs userFile+passwordFile (session-key auth) or tokenFile (Bearer auth); holofote-mcp would start but every tool would answer `blind`";
        assert !(userFile != null && tokenFile != null)
          || throw "mcpKinds.splunk (${url}): userFile+passwordFile and tokenFile are exclusive — --token-file conflicts with --user-file/--password-file; pick one credential form";
        assert tls == "system" || tls == "accept-any" || hasPrefix "ca:" tls
          || throw "mcpKinds.splunk (${url}): tls must be one of system | accept-any | ca:<PEM_PATH>, got `${tls}`";
        {
          inherit package; command = "holofote-mcp";
          args = [ "--host" url "--label" label "--tls" tls ]
            ++ optionals (userFile != null) [ "--user-file" userFile "--password-file" passwordFile ]
            ++ optionals (tokenFile != null) [ "--token-file" tokenFile ]
            ++ optionals (configFile != null) [ "--config" configFile ];
          description = "Splunk (holofote, observe-only) — ${label} ${url}";
        };
      credEnvs = [ ];
    };
    clickhouse-cloud = {
      serverPrefix = "clickhouse";
      mkServer = { url ? "https://mcp.clickhouse.cloud/mcp" }: {
        transport = "http"; inherit url;
        description = "ClickHouse Cloud (remote MCP, read-only) — ${url}";
      };
      credEnvs = [ ];
    };
    grafana-remote = {
      serverPrefix = "grafana";
      mkServer = { url, headersHelper }: {
        transport = "http"; inherit url headersHelper;
        agents = [ "claude" ];
        description = "Grafana (remote MCP, bearer from a file) — ${url}";
      };
      credEnvs = [ ];
    };
    kubernetes = {
      serverPrefix = "k8s";
      mkServer = { }: {
        package = pkgs.mcp-k8s-go; command = "mcp-k8s-go";
        description = "Kubernetes (read-only viewer kubeconfig)";
      };
      credEnvs = [ "KUBECONFIG" ];
    };
    # The npx-based kinds below resolve their server from a mutable per-user
    # npm cache at startup — non-hermetic, and a corrupted cache kills the
    # server at runtime (this broke datadog-akeyless before it was pinned).
    # All are disabled by default; before enabling one, either pin it like
    # datadog (a derivation in ./pkgs/ + `package`/`command` instead of npx)
    # or replace it with a pleme-io-native binary like splunk → holofote.
    argocd = {
      mkServer = { server }: {                       # UNVERIFIED package
        command = "npx"; args = [ "-y" "argocd-mcp" ];
        env.ARGOCD_SERVER = server; description = "ArgoCD — ${server}";
      };
      credEnvs = [ "ARGOCD_AUTH_TOKEN" ];
    };
    gcp = {
      mkServer = { }: { command = "npx"; args = [ "-y" "gcp-mcp" ]; description = "GCP (read-only SA)"; };
      credEnvs = [ "GOOGLE_APPLICATION_CREDENTIALS" ];
    };
    azure = {
      mkServer = { }: { command = "npx"; args = [ "-y" "@azure/mcp" ]; description = "Azure (read-only)"; };
      credEnvs = [ "AZURE_TOKEN" ];
    };
    sentry = {
      mkServer = { }: { command = "npx"; args = [ "-y" "@sentry/mcp-server" ]; description = "Sentry error tracking"; };
      credEnvs = [ "SENTRY_AUTH_TOKEN" ];
    };
  };

  # ─── Credential Strategy ───────────────────────────────────────────
  # mkCred { scope; homeDir; } { env; secret; strategy ? "dummy"; externalPath ? null; label ? ""; }
  #   → { envFile = {ENV=path;}; homeFile = {...}; sopsSecret = {...}; }
  # strategy:
  #   external — value lives at externalPath, managed elsewhere (no side-effect)
  #   dummy    — write a non-secret placeholder via home.file ("ready to turn on")
  #   sops     — declare sops.secrets (KEY MUST pre-exist in secrets.yaml)
  # Canonical fleet path: ~/.config/mcp-fleet/<scope>/<secret>.
  mkCred = { scope, homeDir }: { env, secret, strategy ? "dummy", externalPath ? null, label ? "" }:
    let
      rel = ".config/mcp-fleet/${scope}/${secret}";
      path = if strategy == "external" then externalPath else "${homeDir}/${rel}";
    in {
      envFile = { ${env} = path; };
      homeFile = optionalAttrs (strategy == "dummy") {
        ${rel}.text = "REPLACE-ME — dummy ${secret}${optionalString (label != "") " for ${label}"}; supply via SOPS and set strategy=\"sops\"\n";
      };
      sopsSecret = optionalAttrs (strategy == "sops") {
        "mcp-fleet/${scope}/${secret}" = { inherit path; mode = "0600"; };
      };
    };

  # ─── MCP Fleet ─────────────────────────────────────────────────────
  # Expand a catalog of same/mixed-kind endpoints into anvil servers plus
  # their credential side-effects, deduplicating the per-org generators.
  #
  # mkMcpFleet pkgs { scope; homeDir; entries; kinds ? mcpKinds pkgs; }
  #   entries :: [ { kind; name; args ? {}; enable ? false; scopes ? [scope];
  #                  creds ? null; } ]
  #     creds == null            → auto dummy creds from the kind's credEnvs
  #                                (a kind with credEnvs = [] — splunk — gets
  #                                none: no envFiles, homeFile or sopsSecret;
  #                                its credential paths ride in `args`)
  #     creds == [ {env; strategy?; secret?; externalPath?;} ] → explicit
  #   → { servers = {...}; homeFiles = {...}; sopsSecrets = {...}; }
  #   namePrefix : optional infix to keep server names unique across fleets
  #     sharing the flat registry (e.g. "pleme" → grafana-pleme-lilitu).
  mkMcpFleet = pkgs: { scope, homeDir, entries, kinds ? mcpKinds pkgs, namePrefix ? null }:
    let
      mkc = mkCred { inherit scope homeDir; };
      credSlug = e: lib.toLower (concatStringsSep "-" (drop 1 (splitString "_" e)));
      resolveEntry = e: let
        kindDef = kinds.${e.kind};
        prefix = kindDef.serverPrefix or e.kind;
        serverName =
          if namePrefix == null then "${prefix}-${e.name}"
          else "${prefix}-${namePrefix}-${e.name}";
        envs = kindDef.credEnvs or [];
        autoCreds =
          if length envs <= 1
          then map (env: { inherit env; secret = "${e.kind}-${e.name}.token"; strategy = "dummy"; }) envs
          else map (env: { inherit env; secret = "${e.kind}-${e.name}.${credSlug env}"; strategy = "dummy"; }) envs;
        credSpecs = if (e.creds or null) != null then e.creds else autoCreds;
        creds = map (c: mkc {
          inherit (c) env;
          secret = c.secret or "${e.kind}-${e.name}.token";
          strategy = c.strategy or "dummy";
          externalPath = c.externalPath or null;
          label = serverName;
        }) credSpecs;
        partial = kindDef.mkServer (e.args or {});
      in {
        server = nameValuePair serverName (partial // {
          enable = e.enable or false;
          scopes = e.scopes or [ scope ];
          hosts = e.hosts or [];
          envFiles = (partial.envFiles or {}) // foldl' (a: c: a // c.envFile) {} creds;
        });
        homeFiles = foldl' (a: c: a // c.homeFile) {} creds;
        sopsSecrets = foldl' (a: c: a // c.sopsSecret) {} creds;
      };
      resolved = map resolveEntry entries;
    in {
      servers = listToAttrs (map (r: r.server) resolved);
      homeFiles = foldl' (a: r: a // r.homeFiles) {} resolved;
      sopsSecrets = foldl' (a: r: a // r.sopsSecrets) {} resolved;
    };
}
