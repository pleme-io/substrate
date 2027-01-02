# Home-Manager Module Tests
#
# Pure Nix evaluation tests for all hm/ helpers.
# No builds, no pkgs, instant feedback.
#
# Usage:
#   nix eval --impure --raw --file lib/hm/tests.nix --apply 'r: r.summary'
#   nix eval --impure --raw --file lib/hm/tests.nix --apply 'r: builtins.toJSON r.allPassed'
let
  lib = (import <nixpkgs> { system = "x86_64-linux"; }).lib;
  testHelpers = import ../util/test-helpers.nix { inherit lib; };
  serviceHelpers = import ./service-helpers.nix { inherit lib; };
  typedConfig = import ./typed-config-helpers.nix { inherit lib; };
  secretHelpers = import ./secret-helpers.nix { inherit lib; };
  workspaceHelpers = import ./workspace-helpers.nix { inherit lib; };
  claudeMdHelpers = import ./claude-md-helpers.nix { inherit lib; };
  fragmentHelpers = import ./flake-fragment-helpers.nix { inherit lib; };
  nixosHelpers = import ./nixos-service-helpers.nix { inherit lib; };
  mcpHelpers = import ./mcp-helpers.nix { inherit lib; };
  skillMap = import ./skill-map.nix { inherit lib; };
  userDefaultsHelpers = import ./user-defaults-helpers.nix { inherit lib; };

  inherit (testHelpers) mkTest runTests;
in runTests [

  # ════════════════════════════════════════════════════════════════════
  # service-helpers.nix — mkMcpServerEntry
  # ════════════════════════════════════════════════════════════════════

  (mkTest "mcp-entry-minimal"
    (let e = serviceHelpers.mkMcpServerEntry { command = "/bin/zoekt-mcp"; };
    in e.command == "/bin/zoekt-mcp" && !(e ? args) && !(e ? env) && !(e ? type))
    "minimal MCP entry is contract data: command only, no wire `type` key, empty args/env omitted")

  (mkTest "mcp-entry-with-args"
    (let e = serviceHelpers.mkMcpServerEntry { command = "/bin/tool"; args = ["--port" "8080"]; };
    in e.args == ["--port" "8080"])
    "MCP entry with args should include them")

  (mkTest "mcp-entry-with-env"
    (let e = serviceHelpers.mkMcpServerEntry { command = "/bin/tool"; env = { FOO = "bar"; }; };
    in e.env.FOO == "bar")
    "MCP entry with env should include it")

  (mkTest "mcp-entry-empty-args-omitted"
    (let e = serviceHelpers.mkMcpServerEntry { command = "/bin/tool"; args = []; env = {}; };
    in !(e ? args) && !(e ? env))
    "empty args and env should be omitted, preventing silent config bloat")

  # ════════════════════════════════════════════════════════════════════
  # service-helpers.nix — mkAnvilRegistration
  # ════════════════════════════════════════════════════════════════════

  (mkTest "anvil-reg-basic"
    (let r = serviceHelpers.mkAnvilRegistration { name = "zoekt"; command = "zoekt-mcp"; };
    in r.blackmatter.components.anvil.mcp.servers.zoekt.command == "zoekt-mcp"
      && r.blackmatter.components.anvil.mcp.servers.zoekt.enable)
    "basic anvil registration should set command and default enable=true")

  (mkTest "anvil-reg-with-package-null"
    (let r = serviceHelpers.mkAnvilRegistration { name = "t"; command = "cmd"; };
    in !(r.blackmatter.components.anvil.mcp.servers.t ? package))
    "anvil registration with null package should omit package attr")

  (mkTest "anvil-reg-with-scopes"
    (let r = serviceHelpers.mkAnvilRegistration { name = "t"; command = "cmd"; scopes = ["pleme" "akeyless"]; };
    in r.blackmatter.components.anvil.mcp.servers.t.scopes == ["pleme" "akeyless"])
    "anvil registration should pass through scopes")

  (mkTest "anvil-reg-disabled"
    (let r = serviceHelpers.mkAnvilRegistration { name = "t"; command = "cmd"; enable = false; };
    in !r.blackmatter.components.anvil.mcp.servers.t.enable)
    "anvil registration with enable=false should propagate")

  (mkTest "anvil-reg-env-files"
    (let r = serviceHelpers.mkAnvilRegistration {
      name = "gh"; command = "mcp-server-github";
      envFiles = { GITHUB_TOKEN = "/run/secrets/gh-token"; };
    };
    in r.blackmatter.components.anvil.mcp.servers.gh.envFiles.GITHUB_TOKEN == "/run/secrets/gh-token")
    "anvil registration should preserve envFiles for runtime credential resolution")

  # ════════════════════════════════════════════════════════════════════
  # service-helpers.nix — mkLaunchdService
  # ════════════════════════════════════════════════════════════════════

  (let svc = serviceHelpers.mkLaunchdService {
    name = "zoekt-webserver";
    label = "io.pleme.zoekt-webserver";
    command = "/nix/store/xxx/bin/zoekt-webserver";
    args = ["-index" "/idx" "-listen" ":6070"];
    logDir = "/Users/me/Library/Logs";
  };
  in mkTest "launchd-basic"
    (svc.launchd.agents.zoekt-webserver.enable
      && svc.launchd.agents.zoekt-webserver.config.Label == "io.pleme.zoekt-webserver"
      && svc.launchd.agents.zoekt-webserver.config.RunAtLoad
      && svc.launchd.agents.zoekt-webserver.config.KeepAlive
      && svc.launchd.agents.zoekt-webserver.config.ProcessType == "Adaptive"
      && svc.launchd.agents.zoekt-webserver.config.StandardOutPath == "/Users/me/Library/Logs/zoekt-webserver.log"
      && svc.launchd.agents.zoekt-webserver.config.StandardErrorPath == "/Users/me/Library/Logs/zoekt-webserver.err"
      && builtins.length svc.launchd.agents.zoekt-webserver.config.ProgramArguments == 5)
    "launchd service should include label, keepalive, log paths, and all program arguments")

  (let svc = serviceHelpers.mkLaunchdService {
    name = "test"; label = "l"; command = "/bin/t"; logDir = "/l";
    env = { FOO = "bar"; };
  };
  in mkTest "launchd-with-env"
    (svc.launchd.agents.test.config.EnvironmentVariables.FOO == "bar")
    "launchd service with env should set EnvironmentVariables")

  (let svc = serviceHelpers.mkLaunchdService {
    name = "test"; label = "l"; command = "/bin/t"; logDir = "/l";
  };
  in mkTest "launchd-no-env"
    (!(svc.launchd.agents.test.config ? EnvironmentVariables))
    "launchd service without env should omit EnvironmentVariables")

  # ════════════════════════════════════════════════════════════════════
  # service-helpers.nix — mkLaunchdPeriodicTask
  # ════════════════════════════════════════════════════════════════════

  (let svc = serviceHelpers.mkLaunchdPeriodicTask {
    name = "index-repos";
    label = "io.pleme.index-repos";
    command = "/bin/indexer";
    interval = 3600;
    logDir = "/tmp";
  };
  in mkTest "launchd-periodic-basic"
    (svc.launchd.agents.index-repos.config.StartInterval == 3600
      && svc.launchd.agents.index-repos.config.ProcessType == "Background"
      && svc.launchd.agents.index-repos.config.LowPriorityIO
      && svc.launchd.agents.index-repos.config.Nice == 10)
    "periodic task should set interval, Background process type, and IO priority")

  # ════════════════════════════════════════════════════════════════════
  # service-helpers.nix — mkSystemdService
  # ════════════════════════════════════════════════════════════════════

  (let svc = serviceHelpers.mkSystemdService {
    name = "zoekt-webserver";
    description = "Zoekt Web UI";
    command = "/bin/zoekt-webserver";
    args = ["-listen" ":6070"];
  };
  in mkTest "systemd-basic"
    (svc.systemd.user.services.zoekt-webserver.Unit.Description == "Zoekt Web UI"
      && svc.systemd.user.services.zoekt-webserver.Service.Type == "simple"
      && svc.systemd.user.services.zoekt-webserver.Service.Restart == "on-failure"
      && svc.systemd.user.services.zoekt-webserver.Service.RestartSec == 5
      && svc.systemd.user.services.zoekt-webserver.Install.WantedBy == ["default.target"])
    "systemd service should have description, type, restart policy, and wantedBy")

  # A named restart policy reaches Service.Restart (module-trio passes a
  # daemon's `restartPolicy` straight through).
  (let svc = serviceHelpers.mkSystemdService {
    name = "always"; description = "d"; command = "/bin/t"; restartPolicy = "always";
  };
  in mkTest "systemd-restart-policy"
    (svc.systemd.user.services.always.Service.Restart == "always")
    "restartPolicy must reach Service.Restart")

  # ── ★ THE START LIMIT MUST BE REACHABLE — regression, rio 2026-08-05 ─────
  # systemd's default limit is 5 starts / 10s. With RestartSec=5 only ~2 starts
  # land in a 10s window, so the default is UNREACHABLE and a permanently
  # failing unit restarts forever in `activating` — a state `systemctl
  # --failed` does not list. `wadachi-daemon`, generated by THIS helper,
  # reached 531 restarts on rio before anyone saw it.
  #
  # The property under test is not "the numbers are 300 and 3" — it is that
  # `burst` attempts fit INSIDE the window with room to spare. Asserting the
  # relation rather than the literals means retuning restartSec cannot silently
  # re-open the hole.
  (let svc = serviceHelpers.mkSystemdService {
    name = "limited"; description = "d"; command = "/bin/t";
  };
  u = svc.systemd.user.services.limited;
  in mkTest "systemd-start-limit-is-reachable"
    (u.Unit ? StartLimitIntervalSec
      && u.Unit ? StartLimitBurst
      && u.Unit.StartLimitIntervalSec > u.Service.RestartSec * u.Unit.StartLimitBurst
      && u.Unit.StartLimitIntervalSec != 0
      && u.Unit.StartLimitBurst != 0)
    "burst attempts must fit inside the window, so a permanent failure reaches `failed`")

  # The keys belong to [Unit]. Rendered into [Service], systemd logs "Unknown
  # key name" and IGNORES them — the limit would read as set and enforce
  # nothing, which is the same invisible-failure class. Pinned so a future
  # refactor cannot quietly relocate them.
  (let svc = serviceHelpers.mkSystemdService {
    name = "placed"; description = "d"; command = "/bin/t";
  };
  u = svc.systemd.user.services.placed;
  in mkTest "systemd-start-limit-lives-in-the-unit-section"
    (!(u.Service ? StartLimitIntervalSec) && !(u.Service ? StartLimitBurst))
    "StartLimit* in [Service] is silently ignored by systemd")

  # Overridable, because a unit whose permanent death is worse than its looping
  # (sshd, k3s) legitimately wants unbounded retry — and on rio the guard found
  # exactly those upstream units at IntervalSec=0 deliberately.
  (let svc = serviceHelpers.mkSystemdService {
    name = "override"; description = "d"; command = "/bin/t";
    startLimitIntervalSec = 600; startLimitBurst = 9;
  };
  u = svc.systemd.user.services.override;
  in mkTest "systemd-start-limit-is-overridable"
    ((u.Unit.StartLimitIntervalSec or null) == 600 && (u.Unit.StartLimitBurst or null) == 9)
    "a caller must be able to widen or disable the bound deliberately")

  (let svc = serviceHelpers.mkSystemdService {
    name = "t"; description = "d"; command = "/bin/t";
    env = { PORT = "8080"; };
  };
  in mkTest "systemd-with-env"
    (builtins.length svc.systemd.user.services.t.Service.Environment == 1)
    "systemd service with env should produce Environment list entries")

  (let svc = serviceHelpers.mkSystemdService {
    name = "t"; description = "d"; command = "/bin/t";
  };
  in mkTest "systemd-no-env"
    (!(svc.systemd.user.services.t.Service ? Environment))
    "systemd service without env should omit Environment attr")

  (let svc = serviceHelpers.mkSystemdService {
    name = "t"; description = "d"; command = "/bin/t";
    preStart = "/bin/setup";
  };
  in mkTest "systemd-prestart"
    (svc.systemd.user.services.t.Service.ExecStartPre == "/bin/setup")
    "systemd service with preStart should set ExecStartPre")

  # ════════════════════════════════════════════════════════════════════
  # service-helpers.nix — mkSystemdPeriodicTask
  # ════════════════════════════════════════════════════════════════════

  (let svc = serviceHelpers.mkSystemdPeriodicTask {
    name = "reindex";
    description = "Periodic reindex";
    command = "/bin/indexer";
    interval = 3600;
  };
  in mkTest "systemd-periodic-basic"
    (svc.systemd.user.services.reindex.Service.Type == "oneshot"
      && svc.systemd.user.timers.reindex.Timer.OnUnitActiveSec == "3600s"
      && svc.systemd.user.timers.reindex.Timer.OnBootSec == "30s"
      && svc.systemd.user.timers.reindex.Install.WantedBy == ["timers.target"])
    "periodic task should create oneshot service and timer with correct interval")

  (let svc = serviceHelpers.mkSystemdPeriodicTask {
    name = "t"; description = "d"; command = "/bin/t";
    interval = 60; after = ["network.target"];
  };
  in mkTest "systemd-periodic-after"
    (svc.systemd.user.services.t.Unit.After == ["network.target"])
    "periodic task should propagate after dependencies")

  # ════════════════════════════════════════════════════════════════════
  # typed-config-helpers.nix — optAttr
  # ════════════════════════════════════════════════════════════════════

  (mkTest "opt-attr-non-null"
    (typedConfig.optAttr "model" "opus" == { model = "opus"; })
    "optAttr with non-null value should produce singleton attrset")

  (mkTest "opt-attr-null"
    (typedConfig.optAttr "model" null == {})
    "optAttr with null value should produce empty set, preventing null keys in JSON")

  # ════════════════════════════════════════════════════════════════════
  # typed-config-helpers.nix — optList
  # ════════════════════════════════════════════════════════════════════

  (mkTest "opt-list-non-empty"
    (typedConfig.optList "tags" ["a" "b"] == { tags = ["a" "b"]; })
    "optList with non-empty list should produce attrset")

  (mkTest "opt-list-empty"
    (typedConfig.optList "tags" [] == {})
    "optList with empty list should produce empty set, preventing empty arrays in config")

  # ════════════════════════════════════════════════════════════════════
  # typed-config-helpers.nix — optNested
  # ════════════════════════════════════════════════════════════════════

  (mkTest "opt-nested-non-empty"
    (typedConfig.optNested "env" { FOO = "bar"; } == { env = { FOO = "bar"; }; })
    "optNested with non-empty attrset should produce attrset")

  (mkTest "opt-nested-empty"
    (typedConfig.optNested "env" {} == {})
    "optNested with empty attrset should produce empty set")

  # ════════════════════════════════════════════════════════════════════
  # typed-config-helpers.nix — mkJsonConfig
  # ════════════════════════════════════════════════════════════════════

  (mkTest "json-config-basic"
    (let c = typedConfig.mkJsonConfig { path = ".config/app.json"; config = { theme = "nord"; }; };
    in c ? ".config/app.json" && c.".config/app.json" ? text)
    "mkJsonConfig should create a home.file entry with text attribute")

  (mkTest "json-config-merged"
    (let
      c = typedConfig.mkJsonConfig {
        path = "cfg.json";
        config = { a = 1; };
        extraConfig = { b = 2; };
      };
      parsed = builtins.fromJSON c."cfg.json".text;
    in parsed.a == 1 && parsed.b == 2)
    "mkJsonConfig should merge config with extraConfig for escape-hatch extensibility")

  (mkTest "json-config-extra-overrides"
    (let
      c = typedConfig.mkJsonConfig {
        path = "cfg.json";
        config = { a = 1; };
        extraConfig = { a = 99; };
      };
      parsed = builtins.fromJSON c."cfg.json".text;
    in parsed.a == 99)
    "extraConfig should override config keys (right-hand side of // wins)")

  # ════════════════════════════════════════════════════════════════════
  # typed-config-helpers.nix — mkVersionedConfig
  # ════════════════════════════════════════════════════════════════════

  (mkTest "versioned-config-basic"
    (let c = typedConfig.mkVersionedConfig { version = 2; config = { theme = "dark"; }; };
    in c.version == 2 && c.theme == "dark")
    "mkVersionedConfig should merge version with config")

  (mkTest "versioned-config-default"
    (let c = typedConfig.mkVersionedConfig { config = { x = 1; }; };
    in c.version == 1)
    "mkVersionedConfig should default to version 1")

  (mkTest "versioned-config-override"
    (let c = typedConfig.mkVersionedConfig { version = 1; config = { version = 99; }; };
    in c.version == 99)
    "config with version key should override the provided version (// semantics)")

  # ════════════════════════════════════════════════════════════════════
  # typed-config-helpers.nix — mkTypedJsonFile
  # ════════════════════════════════════════════════════════════════════

  (mkTest "typed-json-file-basic"
    (let
      c = typedConfig.mkTypedJsonFile {
        path = "settings.json";
        typedSettings = { theme = "dark"; };
      };
      parsed = builtins.fromJSON c."settings.json".text;
    in parsed.theme == "dark")
    "mkTypedJsonFile should serialize typedSettings to JSON")

  (mkTest "typed-json-file-extra"
    (let
      c = typedConfig.mkTypedJsonFile {
        path = "s.json";
        typedSettings = { a = 1; };
        extraSettings = { b = 2; };
      };
      parsed = builtins.fromJSON c."s.json".text;
    in parsed.a == 1 && parsed.b == 2)
    "mkTypedJsonFile should merge typedSettings with extraSettings")

  # ════════════════════════════════════════════════════════════════════
  # secret-helpers.nix — mkPlaceholders
  # ════════════════════════════════════════════════════════════════════

  (mkTest "placeholder-format"
    (let p = secretHelpers.mkPlaceholders "BMSECRET" { db-password = {}; };
    in builtins.match "<BMSECRET:[a-f0-9]+:PLACEHOLDER>" p.db-password != null)
    "placeholder should match <PREFIX:sha256:PLACEHOLDER> format")

  (mkTest "placeholder-unique-per-name"
    (let p = secretHelpers.mkPlaceholders "X" { a = {}; b = {}; };
    in p.a != p.b)
    "different secret names should produce different placeholders to prevent collisions")

  (mkTest "placeholder-deterministic"
    (let
      p1 = secretHelpers.mkPlaceholders "X" { a = {}; };
      p2 = secretHelpers.mkPlaceholders "X" { a = {}; };
    in p1.a == p2.a)
    "same name should produce same placeholder (deterministic hashing)")

  # ════════════════════════════════════════════════════════════════════
  # secret-helpers.nix — effectiveContent
  # ════════════════════════════════════════════════════════════════════

  (mkTest "effective-content-inline"
    (secretHelpers.effectiveContent { file = null; content = "hello"; } == "hello")
    "effectiveContent should return content when file is null")

  # ════════════════════════════════════════════════════════════════════
  # secret-helpers.nix — substitutePlaceholders
  # ════════════════════════════════════════════════════════════════════

  (let
    secrets = { db = {}; };
    unified = { db = "<UNI:abc:PLACEHOLDER>"; };
    backend = { db = "%%SOPS_db%%"; };
    result = secretHelpers.substitutePlaceholders {
      content = "pass=<UNI:abc:PLACEHOLDER>";
      inherit secrets;
      unifiedPlaceholders = unified;
      backendPlaceholders = backend;
    };
  in mkTest "substitute-placeholders"
    (result == "pass=%%SOPS_db%%")
    "substitutePlaceholders should replace unified placeholders with backend-specific ones")

  (let
    secrets = { a = {}; b = {}; };
    unified = { a = "<U:a>"; b = "<U:b>"; };
    backend = { a = "%%A%%"; b = "%%B%%"; };
    result = secretHelpers.substitutePlaceholders {
      content = "<U:a> and <U:b>";
      inherit secrets;
      unifiedPlaceholders = unified;
      backendPlaceholders = backend;
    };
  in mkTest "substitute-multiple-placeholders"
    (result == "%%A%% and %%B%%")
    "substitutePlaceholders should handle multiple secrets in one content string")

  # ════════════════════════════════════════════════════════════════════
  # workspace-helpers.nix — mkGhosttyConfig
  # ════════════════════════════════════════════════════════════════════

  (let cfg = workspaceHelpers.mkGhosttyConfig {
    baseConfigPath = "~/.config/ghostty/config";
    workspace = {
      displayName = "pleme";
      theme = { accent = "#88C0D0"; cursorColor = null; selectionBackground = null; };
      ghostty = { extraConfig = ""; };
    };
  };
  in mkTest "ghostty-config-basic"
    (builtins.match ".*config-file = ~/.config/ghostty/config.*" cfg != null
      && builtins.match ".*title = pleme.*" cfg != null
      && builtins.match ".*cursor-color = #88C0D0.*" cfg != null)
    "ghostty config should include config-file, title, and cursor-color defaulting to accent")

  (let cfg = workspaceHelpers.mkGhosttyConfig {
    baseConfigPath = "/x";
    workspace = {
      displayName = "test";
      theme = { accent = "#FF0000"; cursorColor = "#00FF00"; selectionBackground = "#0000FF"; };
      ghostty = { extraConfig = "font-size = 14"; };
    };
  };
  in mkTest "ghostty-config-overrides"
    (builtins.match ".*cursor-color = #00FF00.*" cfg != null
      && builtins.match ".*selection-background = #0000FF.*" cfg != null
      && builtins.match ".*font-size = 14.*" cfg != null)
    "ghostty config should use cursorColor override and include selection-background and extra config")

  (let cfg = workspaceHelpers.mkGhosttyConfig {
    baseConfigPath = "/x";
    workspace = {
      displayName = "t";
      theme = { accent = "#FFF"; cursorColor = null; selectionBackground = null; };
      ghostty = { extraConfig = ""; };
    };
  };
  in mkTest "ghostty-config-no-selection"
    (builtins.match ".*selection-background.*" cfg == null)
    "ghostty config should omit selection-background when null")

  # ════════════════════════════════════════════════════════════════════
  # claude-md-helpers.nix — mkStaticDoc / mkInlineDoc
  # ════════════════════════════════════════════════════════════════════

  (let d = claudeMdHelpers.mkStaticDoc { id = "test-doc"; source = ./tests.nix; };
  in mkTest "static-doc-fields"
    (d.id == "test-doc" && d.priority == 50 && d.source != null && d.text == null && d.dynamicSections == {})
    "mkStaticDoc should set correct fields with default priority 50")

  (let d = claudeMdHelpers.mkInlineDoc { id = "inline"; text = "hello world"; priority = 100; };
  in mkTest "inline-doc-fields"
    (d.id == "inline" && d.priority == 100 && d.text == "hello world" && d.source == null)
    "mkInlineDoc should set text and custom priority")

  # ════════════════════════════════════════════════════════════════════
  # flake-fragment-helpers.nix — mkTendStatusApp
  # ════════════════════════════════════════════════════════════════════

  (let app = fragmentHelpers.mkTendStatusApp "pleme-io";
  in mkTest "tend-status-app-workspace"
    (builtins.match ".*--workspace pleme-io.*" app.script != null
      && builtins.match ".*tend status.*" app.script != null)
    "mkTendStatusApp with workspace should include --workspace flag")

  (let app = fragmentHelpers.mkTendStatusApp null;
  in mkTest "tend-status-app-null"
    (builtins.match ".*--workspace.*" app.script == null
      && builtins.match ".*tend status.*" app.script != null)
    "mkTendStatusApp with null should omit --workspace flag")

  # ════════════════════════════════════════════════════════════════════
  # flake-fragment-helpers.nix — mkFragment
  # ════════════════════════════════════════════════════════════════════

  (let f = fragmentHelpers.mkFragment { id = "my-frag"; };
  in mkTest "mk-fragment-defaults"
    (f.id == "my-frag"
      && f.priority == 50
      && f.apps == {}
      && f.flows == {}
      && f.systems == []
      && f.inputs ? nixpkgs
      && f.inputs ? flake-utils)
    "mkFragment should set defaults including nixpkgs+flake-utils inputs")

  (let f = fragmentHelpers.mkFragment {
    id = "f"; priority = 100;
    apps = { test = { script = "echo hi"; description = null; }; };
  };
  in mkTest "mk-fragment-custom"
    (f.priority == 100 && f.apps ? test)
    "mkFragment should accept custom priority and apps")

  # ════════════════════════════════════════════════════════════════════
  # flake-fragment-helpers.nix — mkOrgFragment
  # ════════════════════════════════════════════════════════════════════

  (let f = fragmentHelpers.mkOrgFragment { org = "pleme-io"; };
  in mkTest "mk-org-fragment-defaults"
    (f.id == "pleme-io"
      && f.priority == 50
      && f.apps ? tend-status
      && builtins.match ".*pleme-io.*" f.apps.tend-status.script != null)
    "mkOrgFragment should use org as id and add tend-status app")

  (let f = fragmentHelpers.mkOrgFragment {
    org = "myorg"; id = "custom-id";
    extraApps = { deploy = { script = "echo deploy"; description = null; }; };
  };
  in mkTest "mk-org-fragment-extra-apps"
    (f.id == "custom-id" && f.apps ? deploy && f.apps ? tend-status)
    "mkOrgFragment should merge extraApps with tend-status")

  (let
    pkgs = {
      git = "/store/git";
      nix = "/store/cppnix";
      nix-place = "/store/nix-place";
      writeText = name: _: "/store/${name}";
    };
    hmLib = lib // { hm.dag.entryAfter = _: data: { inherit data; }; };
    module = fragmentHelpers.mkFlakeFragmentModule { } {
      inherit pkgs;
      lib = hmLib;
      config = {
        home.homeDirectory = "/h";
        blackmatter.flakeFragments."code" = [ (fragmentHelpers.mkFragment { id = "f"; }) ];
      };
    };
    script = module.config.home.activation.content.syncWorkspaceFlakes.data;
  in mkTest "fragment-sync-activation-puts-no-nix-on-path"
    (lib.hasInfix "/store/git/bin" script
      && !(lib.hasInfix "/store/cppnix" script)
      && lib.hasInfix "/store/nix-place/bin/nix-place sync" script)
    "the fragment sync activation runs nix-place, which runs only git, so no nix engine belongs on its PATH")

  # ════════════════════════════════════════════════════════════════════
  # nixos-service-helpers.nix — mkNixOSService
  # ════════════════════════════════════════════════════════════════════

  (let svc = nixosHelpers.mkNixOSService {
    name = "k3s";
    description = "Lightweight Kubernetes";
    command = "/bin/k3s";
    args = ["server"];
    type = "notify";
    delegate = true;
    killMode = "process";
  };
  in mkTest "nixos-service-basic"
    (svc.systemd.services.k3s.description == "Lightweight Kubernetes"
      && svc.systemd.services.k3s.serviceConfig.Type == "notify"
      && svc.systemd.services.k3s.serviceConfig.KillMode == "process"
      && svc.systemd.services.k3s.serviceConfig.Delegate == "yes"
      && svc.systemd.services.k3s.serviceConfig.Restart == "always"
      && svc.systemd.services.k3s.wantedBy == ["multi-user.target"])
    "nixos service should set Type, KillMode, Delegate, and wantedBy correctly")

  (let svc = nixosHelpers.mkNixOSService {
    name = "t"; description = "d"; command = "/bin/t";
  };
  in mkTest "nixos-service-no-delegate"
    (!(svc.systemd.services.t.serviceConfig ? Delegate))
    "nixos service without delegate should omit Delegate attr")

  (let svc = nixosHelpers.mkNixOSService {
    name = "t"; description = "d"; command = "/bin/t";
    limitNOFILE = 65536; limitNPROC = 4096;
  };
  in mkTest "nixos-service-resource-limits"
    (svc.systemd.services.t.serviceConfig.LimitNOFILE == 65536
      && svc.systemd.services.t.serviceConfig.LimitNPROC == 4096
      && !(svc.systemd.services.t.serviceConfig ? LimitCORE))
    "nixos service should set only specified resource limits, omit null ones")

  (let svc = nixosHelpers.mkNixOSService {
    name = "t"; description = "d"; command = "/bin/t";
    environmentFile = "/etc/env";
  };
  in mkTest "nixos-service-envfile"
    (svc.systemd.services.t.serviceConfig.EnvironmentFile == "/etc/env")
    "nixos service with environmentFile should set EnvironmentFile")

  (let svc = nixosHelpers.mkNixOSService {
    name = "t"; description = "d"; command = "/bin/t";
    execStartPre = "/bin/pre"; execStartPost = "/bin/post";
  };
  in mkTest "nixos-service-pre-post"
    (svc.systemd.services.t.serviceConfig.ExecStartPre == "/bin/pre"
      && svc.systemd.services.t.serviceConfig.ExecStartPost == "/bin/post")
    "nixos service should set ExecStartPre and ExecStartPost when provided")

  # ════════════════════════════════════════════════════════════════════
  # nixos-service-helpers.nix — mkFirewallConfig
  # ════════════════════════════════════════════════════════════════════

  (let fw = nixosHelpers.mkFirewallConfig {
    tcpPorts = [6443 10250];
    udpPorts = [8472];
    trustedInterfaces = ["cni0"];
  };
  in mkTest "firewall-full"
    (fw.networking.firewall.allowedTCPPorts == [6443 10250]
      && fw.networking.firewall.allowedUDPPorts == [8472]
      && fw.networking.firewall.trustedInterfaces == ["cni0"])
    "firewall config should set all port and interface lists")

  (let fw = nixosHelpers.mkFirewallConfig {};
  in mkTest "firewall-empty"
    (fw.networking.firewall == {})
    "firewall config with all empty should produce empty firewall attrset")

  (let fw = nixosHelpers.mkFirewallConfig { tcpPorts = [80]; };
  in mkTest "firewall-tcp-only"
    (fw.networking.firewall ? allowedTCPPorts
      && !(fw.networking.firewall ? allowedUDPPorts)
      && !(fw.networking.firewall ? trustedInterfaces))
    "firewall with only tcp should omit udp and interfaces")

  # ════════════════════════════════════════════════════════════════════
  # nixos-service-helpers.nix — mkKernelConfig
  # ════════════════════════════════════════════════════════════════════

  (let kc = nixosHelpers.mkKernelConfig {
    sysctl = { "net.ipv4.ip_forward" = 1; };
  };
  in mkTest "kernel-config-sysctl-only"
    (kc.boot.kernel.sysctl."net.ipv4.ip_forward" == 1)
    "kernel config with only sysctl should set sysctl")

  (let kc = nixosHelpers.mkKernelConfig {};
  in mkTest "kernel-config-empty"
    (!(kc ? boot))
    "kernel config with no modules or sysctl should produce empty set")

  (let kc = nixosHelpers.mkKernelConfig { modules = ["overlay"]; };
  in mkTest "kernel-config-modules-only"
    (kc.boot.kernelModules == ["overlay"])
    "kernel config with only modules should set kernelModules")

  # ════════════════════════════════════════════════════════════════════
  # mcp-helpers.nix — mkFilterForAgent / mkFilterForScope
  # ════════════════════════════════════════════════════════════════════

  (let
    serverDefs = {
      github = { agents = []; scopes = []; };
      zoekt = { agents = ["claude"]; scopes = []; };
      cursor-only = { agents = ["cursor"]; scopes = []; };
    };
    resolved = { github = { type = "stdio"; }; zoekt = { type = "stdio"; }; cursor-only = { type = "stdio"; }; };
    filtered = mcpHelpers.mkFilterForAgent serverDefs resolved "claude";
  in mkTest "filter-for-agent-basic"
    (filtered ? github && filtered ? zoekt && !(filtered ? cursor-only))
    "mkFilterForAgent should include global servers and agent-specific ones, exclude others")

  (let
    serverDefs = {
      s1 = { agents = []; scopes = ["pleme"]; };
      s2 = { agents = []; scopes = ["akeyless"]; };
      s3 = { agents = []; scopes = []; };
    };
    resolved = { s1 = {}; s2 = {}; s3 = {}; };
    filtered = mcpHelpers.mkFilterForScope serverDefs resolved "pleme";
  in mkTest "filter-for-scope-basic"
    (filtered ? s1 && !(filtered ? s2) && filtered ? s3)
    "mkFilterForScope should include matching scope and global servers, exclude non-matching")

  (let
    serverDefs = {
      s1 = { agents = ["claude"]; scopes = ["pleme"]; };
      s2 = { agents = ["cursor"]; scopes = ["pleme"]; };
      s3 = { agents = []; scopes = []; };
    };
    resolved = { s1 = {}; s2 = {}; s3 = {}; };
    filtered = mcpHelpers.mkFilterForAgentAndScope serverDefs resolved "claude" "pleme";
  in mkTest "filter-agent-and-scope"
    (filtered ? s1 && !(filtered ? s2) && filtered ? s3)
    "mkFilterForAgentAndScope should intersect both agent and scope filters")

  (let
    serverDefs = {
      s1 = { agents = ["claude"]; scopes = ["akeyless"]; };
      s2 = { agents = []; scopes = []; };
      s3 = { agents = []; scopes = ["pleme"]; };
    };
    resolved = { s1 = {}; s2 = {}; s3 = {}; };
    filtered = mcpHelpers.mkFilterForAgentAndScopeWith { exclusive = true; } serverDefs resolved "claude" "akeyless";
  in mkTest "filter-agent-and-scope-exclusive"
    (filtered ? s1 && !(filtered ? s2) && !(filtered ? s3))
    "exclusive scope filtering should drop unscoped (global) servers")

  (let
    serverDefs = {
      s1 = { agents = []; scopes = []; };
    };
    resolved = { s1 = { type = "stdio"; command = "/bin/test"; }; };
    json = mcpHelpers.mkMcpJson {
      inherit serverDefs;
      resolvedServers = resolved;
      agentName = "cursor";
      extraServers = { extra = { type = "stdio"; command = "/bin/extra"; }; };
    };
    parsed = builtins.fromJSON json;
  in mkTest "mcp-json-with-extra"
    (parsed.mcpServers ? s1 && parsed.mcpServers ? extra)
    "mkMcpJson should merge filtered servers with extraServers")

  # ════════════════════════════════════════════════════════════════════
  # mcp-helpers.nix — mcpKinds.splunk (holofote-mcp)
  # ════════════════════════════════════════════════════════════════════
  # mcpKinds is lazy per kind: only splunk.mkServer is forced here, so a
  # stub pkgs carrying just holofote-mcp is enough (grafana's pkgs.mcp-grafana
  # etc. are never touched). The flag NAMES below are the holofote-mcp CLI
  # contract — a test failing on them means the Nix side drifted from the
  # binary, not that the test is stale.

  (let
    splunk = (mcpHelpers.mcpKinds { holofote-mcp = "/nix/store/stub-holofote-mcp"; }).splunk;
    s = splunk.mkServer {
      url = "https://splunk-a.example.com:8089"; label = "tenant-a";
      userFile = "/run/secrets/splunk-a/user"; passwordFile = "/run/secrets/splunk-a/password";
    };
  in mkTest "mcp-kind-splunk-password-form-args"
    (s.command == "holofote-mcp"
      && s.args == [
        "--host" "https://splunk-a.example.com:8089" "--label" "tenant-a" "--tls" "system"
        "--user-file" "/run/secrets/splunk-a/user" "--password-file" "/run/secrets/splunk-a/password"
      ])
    "splunk password form should render exactly --host --label --tls --user-file --password-file, tls defaulting to system")

  (let
    splunk = (mcpHelpers.mcpKinds { holofote-mcp = "/nix/store/stub-holofote-mcp"; }).splunk;
    s = splunk.mkServer {
      url = "https://splunk-b.example.com:8089"; label = "tenant-b";
      tokenFile = "/run/secrets/splunk-b/token";
    };
  in mkTest "mcp-kind-splunk-token-form-args"
    (s.args == [
        "--host" "https://splunk-b.example.com:8089" "--label" "tenant-b" "--tls" "system"
        "--token-file" "/run/secrets/splunk-b/token"
      ]
      && !(builtins.elem "--user-file" s.args) && !(builtins.elem "--password-file" s.args))
    "splunk token form should render --token-file only, never the session-key pair")

  (let
    splunk = (mcpHelpers.mcpKinds { holofote-mcp = "/nix/store/stub-holofote-mcp"; }).splunk;
    s = splunk.mkServer {
      url = "https://splunk-c.example.com:8089"; tokenFile = "/t";
      tls = "ca:/etc/ssl/splunk-c-ca.pem";
    };
  in mkTest "mcp-kind-splunk-tls-posture-and-label-default"
    (builtins.elem "ca:/etc/ssl/splunk-c-ca.pem" s.args
      && lib.sublist 2 2 s.args == [ "--label" "https://splunk-c.example.com:8089" ]
      && s.description == "Splunk (holofote, observe-only) — https://splunk-c.example.com:8089 https://splunk-c.example.com:8089")
    "splunk tls should pass a ca:<PEM> posture through verbatim and label should default to the url")

  (let
    splunk = (mcpHelpers.mcpKinds { holofote-mcp = "/nix/store/stub-holofote-mcp"; }).splunk;
    s = splunk.mkServer { url = "https://s:8089"; tokenFile = "/t"; };
    pinned = splunk.mkServer { url = "https://s:8089"; tokenFile = "/t"; package = "/nix/store/pinned-holofote"; };
  in mkTest "mcp-kind-splunk-no-env-and-consumer-package"
    (splunk.credEnvs == [ ]
      && !(s ? env) && !(s ? envFiles)
      && s.package == "/nix/store/stub-holofote-mcp"
      && pinned.package == "/nix/store/pinned-holofote")
    "splunk kind must declare no credEnvs and emit no env/envFiles (secret stays a path on argv); package defaults to the consumer's pkgs.holofote-mcp and stays overridable")

  # The kind DECLARES the consumer attr it defaults from, and the declaration
  # is the same string the default reads — a consumer gate (pleme-io/nix's
  # `mcp-kind-consumer-packages-are-supplied`) keys on it without forcing a
  # package.
  (let
    splunk = (mcpHelpers.mcpKinds { }).splunk;
  in mkTest "mcp-kind-splunk-declares-package-attr"
    (splunk.packageAttr == "holofote-mcp"
      && (builtins.functionArgs splunk.mkServer) ? package)
    "splunk kind must declare packageAttr = \"holofote-mcp\" and take `package` as an overridable formal")

  # RED-RUN of the consumer-package default: over a pkgs that lacks
  # holofote-mcp, forcing the default `package` fails (a named throw — the
  # message names the overlay and the one-commit rule; tryEval cannot read the
  # text, only that it refused), while an explicit `package` on the same empty
  # pkgs succeeds — proving the default is the ONLY place the kind touches the
  # consumer's package set, so the failure can never come from anywhere else.
  (let
    splunk = (mcpHelpers.mcpKinds { }).splunk;
    absent = builtins.tryEval (splunk.mkServer { url = "https://s:8089"; tokenFile = "/t"; }).package;
    pinned = builtins.tryEval (splunk.mkServer { url = "https://s:8089"; tokenFile = "/t"; package = "/nix/store/pinned-holofote"; }).package;
  in mkTest "mcp-kind-splunk-absent-consumer-package-is-refused-by-the-default-only"
    (!absent.success && pinned.success && pinned.value == "/nix/store/pinned-holofote")
    "splunk mkServer over a pkgs without holofote-mcp must refuse at eval when `package` is defaulted, and must not touch pkgs at all when `package` is given")

  # `--config` is holofote's shikumi bounds overlay (HolofoteConfig). Emitted
  # only when the entry names a file; the argv is otherwise byte-identical to
  # the password-form row above.
  (let
    splunk = (mcpHelpers.mcpKinds { holofote-mcp = "/nix/store/stub-holofote-mcp"; }).splunk;
    with' = splunk.mkServer {
      url = "https://splunk-a.example.com:8089"; label = "tenant-a";
      userFile = "/run/secrets/splunk-a/user"; passwordFile = "/run/secrets/splunk-a/password";
      configFile = "/etc/holofote/bounds.yaml";
    };
    without = splunk.mkServer {
      url = "https://splunk-a.example.com:8089"; label = "tenant-a";
      userFile = "/run/secrets/splunk-a/user"; passwordFile = "/run/secrets/splunk-a/password";
    };
  in mkTest "mcp-kind-splunk-config-file-flag"
    (with'.args == [
        "--host" "https://splunk-a.example.com:8089" "--label" "tenant-a" "--tls" "system"
        "--user-file" "/run/secrets/splunk-a/user" "--password-file" "/run/secrets/splunk-a/password"
        "--config" "/etc/holofote/bounds.yaml"
      ]
      && !(builtins.elem "--config" without.args)
      && (builtins.functionArgs splunk.mkServer) ? configFile)
    "splunk configFile should render `--config <PATH>` last and only when given; null emits no flag at all")

  (let
    splunk = (mcpHelpers.mcpKinds { holofote-mcp = "/nix/store/stub-holofote-mcp"; }).splunk;
    r = builtins.tryEval (splunk.mkServer { url = "https://s:8089"; });
  in mkTest "mcp-kind-splunk-rejects-no-credentials"
    (!r.success)
    "splunk mkServer with neither userFile+passwordFile nor tokenFile must fail at eval, not start a server that answers blind")

  (let
    splunk = (mcpHelpers.mcpKinds { holofote-mcp = "/nix/store/stub-holofote-mcp"; }).splunk;
    userOnly = builtins.tryEval (splunk.mkServer { url = "https://s:8089"; userFile = "/u"; });
    passOnly = builtins.tryEval (splunk.mkServer { url = "https://s:8089"; passwordFile = "/p"; tokenFile = "/t"; });
  in mkTest "mcp-kind-splunk-rejects-half-pair"
    (!userOnly.success && !passOnly.success)
    "splunk mkServer must reject userFile without passwordFile and vice versa, even when a tokenFile is also present")

  (let
    splunk = (mcpHelpers.mcpKinds { holofote-mcp = "/nix/store/stub-holofote-mcp"; }).splunk;
    both = builtins.tryEval (splunk.mkServer { url = "https://s:8089"; userFile = "/u"; passwordFile = "/p"; tokenFile = "/t"; });
    badTls = builtins.tryEval (splunk.mkServer { url = "https://s:8089"; tokenFile = "/t"; tls = "insecure"; });
  in mkTest "mcp-kind-splunk-rejects-both-forms-and-bad-tls"
    (!both.success && !badTls.success)
    "splunk mkServer must reject both credential forms together (clap conflict) and a tls posture outside system|accept-any|ca:<PEM>")

  (let
    fleet = mcpHelpers.mkMcpFleet { holofote-mcp = "/nix/store/stub-holofote-mcp"; } {
      scope = "akeyless"; homeDir = "/home/op";
      entries = [{
        kind = "splunk"; name = "tenant-a"; enable = true; creds = [ ];
        args = {
          url = "https://splunk-a.example.com:8089"; label = "tenant-a";
          userFile = "/run/secrets/splunk-a/user"; passwordFile = "/run/secrets/splunk-a/password";
        };
      }];
    };
    srv = fleet.servers."splunk-tenant-a";
  in mkTest "mcp-fleet-splunk-entry-no-side-effects"
    (fleet.servers ? "splunk-tenant-a"
      && srv.enable && srv.scopes == [ "akeyless" ]
      && srv.envFiles == { } && fleet.homeFiles == { } && fleet.sopsSecrets == { }
      && srv.command == "holofote-mcp" && builtins.elem "--password-file" srv.args)
    "mkMcpFleet with one splunk entry (creds = []) should name it splunk-<name>, follow enable, and produce zero envFiles/homeFiles/sopsSecrets")

  (let
    fleet = mcpHelpers.mkMcpFleet { holofote-mcp = "/nix/store/stub-holofote-mcp"; } {
      scope = "akeyless"; homeDir = "/home/op";
      entries = [{
        kind = "splunk"; name = "tenant-b";
        args = { url = "https://splunk-b.example.com:8089"; tokenFile = "/run/secrets/splunk-b/token"; };
      }];
    };
    srv = fleet.servers."splunk-tenant-b";
  in mkTest "mcp-fleet-splunk-auto-creds-are-empty"
    (!srv.enable
      && srv.envFiles == { } && fleet.homeFiles == { } && fleet.sopsSecrets == { })
    "mkMcpFleet splunk entry with creds omitted must still emit no dummy cred (credEnvs = [] → autoCreds = []) and default enable=false")

  # ════════════════════════════════════════════════════════════════════
  # user-defaults-helpers.nix — mkUserDefaultsActivation
  #
  # All four tests below resolve through a REAL `lib.evalModules`, not a
  # bare call to the function. Until 2026-09-22 these tests called
  # `mkUserDefaultsActivation` directly and all passed while the function
  # carried a real infinite-recursion bug (fixed same day) that only bites
  # inside an actual module merge — see the fix's own comment in
  # user-defaults-helpers.nix and the regression test at the end of this
  # block. A pure function-call test cannot catch a module-system-shaped
  # bug; resolving through evalModules is what makes these load-bearing.
  # ════════════════════════════════════════════════════════════════════

  (let
    evaled = lib.evalModules {
      modules = [
        {
          options.home.homeDirectory = lib.mkOption { type = lib.types.str; };
          options.home.activation = lib.mkOption {
            type = lib.types.attrsOf lib.types.attrs;
            default = { };
          };
          config.home.homeDirectory = "/Users/op";
          config.home.activation = (userDefaultsHelpers.mkUserDefaultsActivation {
            name = "gemini-desktop";
            domain = "com.google.GeminiMacOS";
            homeDirectory = "/Users/op";
            settings = { };
          }).home.activation or { };
        }
      ];
    };
  in mkTest "user-defaults-empty-settings-is-no-activation"
    (evaled.config.home.activation == { })
    "empty settings must produce no activation entry for a component with nothing to write — resolved through evalModules, not a bare function-return check (an mkIf-false leaf and a bare {} are different shapes that must both resolve the same way)")

  (let
    evaled = lib.evalModules {
      modules = [
        {
          options.home.homeDirectory = lib.mkOption { type = lib.types.str; };
          options.home.activation = lib.mkOption {
            type = lib.types.attrsOf lib.types.attrs;
            default = { };
          };
          config.home.homeDirectory = "/Users/op";
          config.home.activation = (userDefaultsHelpers.mkUserDefaultsActivation {
            name = "gemini-desktop";
            domain = "com.google.GeminiMacOS";
            homeDirectory = "/Users/op";
            settings = { AutoUpdateEnabled = false; };
          }).home.activation or { };
        }
      ];
    };
    text = builtins.toString evaled.config.home.activation.gemini-desktop.data;
  in mkTest "user-defaults-targets-the-right-plist-and-merges-not-imports"
    (evaled.config.home.activation ? gemini-desktop
      && lib.hasInfix "/Users/op/Library/Preferences/com.google.GeminiMacOS.plist" text
      && lib.hasInfix "PlistBuddy" text
      && lib.hasInfix "Merge" text
      && !(lib.hasInfix "defaults import" text))
    "non-empty settings must activate against the domain's real plist path via PlistBuddy Merge, never a destructive `defaults import`")

  (let
    evaled = lib.evalModules {
      modules = [
        {
          options.home.homeDirectory = lib.mkOption { type = lib.types.str; };
          options.home.activation = lib.mkOption {
            type = lib.types.attrsOf lib.types.attrs;
            default = { };
          };
          config.home.homeDirectory = "/Users/op";
          config.home.activation = (userDefaultsHelpers.mkUserDefaultsActivation {
            name = "x";
            domain = "com.example.App";
            homeDirectory = "/Users/op";
            settings = { ContainsQuote = "it's fine"; };
          }).home.activation or { };
        }
      ];
    };
    text = builtins.toString evaled.config.home.activation.x.data;
  in mkTest "user-defaults-shell-escapes-embedded-quotes"
    (lib.hasInfix "it'\\''s fine" text)
    "a settings value containing a literal single-quote must be shell-escaped (escapeShellArg), not interpolated raw into a single-quoted printf")

  # ── ★ REGRESSION: settings sourced from the SAME module's own option ──
  # This is the documented usage shape (this file's own header comment) and
  # blackmatter-gemini's real home.nix: `settings = cfg.preferences`, where
  # `cfg.preferences` is an option DECLARED BY THE SAME MODULE that this
  # function's return value becomes `config` for. Before the 2026-09-22 fix,
  # this threw "infinite recursion encountered" — `optionalAttrs (settings
  # != {}) {...}` made the OUTER SHAPE of the returned attrset conditional
  # on `settings`, and determining that shape during module merge
  # (pushDownProperties) forced `cfg.preferences`'s own merged value from
  # inside the very pass computing it. The three tests above call the
  # function with a LITERAL settings value and could never have caught
  # this; only a self-referencing option does.
  (let
    evaled = lib.evalModules {
      modules = [
        (
          { lib, config, ... }:
          let
            cfg = config.blackmatter.components.example.desktop;
          in
          {
            options.blackmatter.components.example.desktop = {
              enable = lib.mkEnableOption "example";
              domain = lib.mkOption { type = lib.types.str; default = "com.example.App"; };
              preferences = lib.mkOption { type = lib.types.attrs; default = { }; };
            };
            options.home.homeDirectory = lib.mkOption { type = lib.types.str; };
            options.home.activation = lib.mkOption {
              type = lib.types.attrsOf lib.types.attrs;
              default = { };
            };
            config = lib.mkIf cfg.enable (
              userDefaultsHelpers.mkUserDefaultsActivation {
                name = "example-desktop";
                inherit (cfg) domain;
                homeDirectory = config.home.homeDirectory;
                settings = cfg.preferences;
              }
            );
          }
        )
        {
          config.home.homeDirectory = "/Users/op";
          config.blackmatter.components.example.desktop.enable = true;
        }
      ];
    };
  in mkTest "user-defaults-self-referencing-settings-does-not-recurse"
    (evaled.config.home.activation == { })
    "settings sourced from the declaring module's own option (the documented usage) must resolve through evalModules without infinite recursion, and empty preferences must still produce no activation entry")

  (let
    fleet = mcpHelpers.mkMcpFleet { } {
      scope = "akeyless"; homeDir = "/home/op";
      entries = [{ kind = "clickhouse-cloud"; name = "cloud"; enable = true; }];
    };
    srv = fleet.servers."clickhouse-cloud";
  in mkTest "mcp-fleet-clickhouse-cloud-is-http-without-creds"
    (srv.transport == "http" && srv.url == "https://mcp.clickhouse.cloud/mcp"
      && srv.envFiles == { } && fleet.homeFiles == { } && fleet.sopsSecrets == { })
    "the clickhouse-cloud kind should be one http server named clickhouse-<name> with no credential side-effects: the agent owns OAuth")

  (let
    servers = {
      remote = { enable = true; transport = "http"; url = "https://mcp.example.com/mcp"; headers = { }; };
      off = { enable = false; transport = "http"; url = "https://x"; headers = { }; };
    };
    resolved = mcpHelpers.mkResolvedServers { } servers;
  in mkTest "mcp-resolve-http-server"
    (resolved == { remote = { type = "http"; url = "https://mcp.example.com/mcp"; }; })
    "an http server should resolve to { type = http; url } with no wrapper and no command, and a disabled one should be dropped")

  (let
    resolved = mcpHelpers.mkResolvedServers { } {
      r = { enable = true; transport = "http"; url = "https://g/mcp"; headers = { }; headersHelper = "/bin/helper bearer /run/token"; };
    };
  in mkTest "mcp-resolve-http-carries-headers-helper"
    (resolved == { r = { type = "http"; url = "https://g/mcp"; headersHelper = "/bin/helper bearer /run/token"; }; })
    "an http server's headersHelper should reach the resolved entry, so its secret header comes from a file at connect time")

  (let
    fleet = mcpHelpers.mkMcpFleet { } {
      scope = "org"; homeDir = "/home/op";
      entries = [{ kind = "grafana-remote"; name = "ops"; enable = true;
                   args = { url = "https://g/mcp"; headersHelper = "/bin/helper bearer /run/token"; }; }];
    };
    srv = fleet.servers."grafana-ops";
  in mkTest "mcp-fleet-grafana-remote-is-claude-only-http-with-helper"
    (srv.transport == "http" && srv.url == "https://g/mcp"
      && srv.headersHelper == "/bin/helper bearer /run/token" && srv.agents == [ "claude" ]
      && srv.envFiles == { } && fleet.homeFiles == { } && fleet.sopsSecrets == { })
    "the grafana-remote kind should be one http server for claude only, its bearer from the helper, with no credential side-effects")

  (mkTest "mcp-resolve-http-without-url-throws"
    (!(builtins.tryEval (builtins.deepSeq
      (mcpHelpers.mkResolvedServers { } { r = { enable = true; transport = "http"; url = null; headers = { }; }; })
      true)).success)
    "an http server with no url should be eval-rejected rather than written as an entry the agent cannot connect")

  # ════════════════════════════════════════════════════════════════════
  # mcp-helpers.nix — the wrapper starts from a clean environment
  # ════════════════════════════════════════════════════════════════════
  # 2026-10-27: a grafana server started with basic_auth_set=true because it
  # inherited the shell's GRAFANA_PASSWORD, a secret for another app.

  (let
    text = mcpHelpers.mkMcpWrapperText { envBin = "/stub/env"; } "grafana" {
      package = null; command = "mcp-grafana"; args = [ ];
      env = { GRAFANA_URL = "https://g"; };
      envFiles = { GRAFANA_SERVICE_ACCOUNT_TOKEN = "/t"; };
    };
  in mkTest "mcp-wrapper-clean-environment-by-default"
    (lib.hasInfix "exec /stub/env -i " text
      && lib.hasInfix ''''${GRAFANA_URL+"GRAFANA_URL=$GRAFANA_URL"}'' text
      && lib.hasInfix ''''${GRAFANA_SERVICE_ACCOUNT_TOKEN+"GRAFANA_SERVICE_ACCOUNT_TOKEN=$GRAFANA_SERVICE_ACCOUNT_TOKEN"}'' text
      && lib.hasInfix ''''${PATH+"PATH=$PATH"}'' text
      && !(lib.hasInfix "GRAFANA_PASSWORD" text))
    "the wrapper must exec the server under env -i with only the allowlist and its own env/envFiles; GRAFANA_PASSWORD must not cross")

  (let
    defs = { remote = { agents = [ ]; }; local = { agents = [ ]; }; };
    resolved = {
      remote = { type = "http"; url = "https://r/mcp"; };
      local = { type = "stdio"; command = "/bin/l"; args = [ ]; };
    };
    json = key: builtins.fromJSON (mcpHelpers.mkMcpJson {
      serverDefs = defs; resolvedServers = resolved; agentName = "a"; remoteUrlKey = key;
    });
    renamed = json "serverUrl";
    plain = json "url";
  in mkTest "mcp-json-remote-url-key"
    (renamed.mcpServers.remote.serverUrl == "https://r/mcp"
      && !(renamed.mcpServers.remote ? url)
      && renamed.mcpServers.local.command == "/bin/l"
      && plain.mcpServers.remote.url == "https://r/mcp")
    "an agent's remoteUrlKey must name the remote URL field (Antigravity CLI reads serverUrl); the default keeps url")

  (let
    clean = mcpHelpers.mkMcpWrapperText { envBin = "/stub/env"; caBundle = "/stub/ca.crt"; } "datadog" {
      package = null; command = "mcp-datadog"; args = [ ]; env = { }; envFiles = { };
    };
    inheriting = mcpHelpers.mkMcpWrapperText { envBin = "/stub/env"; caBundle = "/stub/ca.crt"; } "datadog" {
      package = null; command = "mcp-datadog"; args = [ ]; env = { }; envFiles = { };
      inheritEnvironment = true;
    };
  in mkTest "mcp-wrapper-clean-environment-carries-ca-bundle"
    (lib.hasInfix ''export NIX_SSL_CERT_FILE="''${NIX_SSL_CERT_FILE:-/stub/ca.crt}"'' clean
      && lib.hasInfix ''export SSL_CERT_FILE="''${SSL_CERT_FILE:-/stub/ca.crt}"'' clean
      && !(lib.hasInfix "/stub/ca.crt" inheriting))
    "a clean-environment server must get a CA bundle when the parent sets none; nix node then failed TLS with UNABLE_TO_GET_ISSUER_CERT_LOCALLY")

  (let
    text = mcpHelpers.mkMcpWrapperText { envBin = "/stub/env"; } "aws" {
      package = null; command = "aws-mcp"; args = [ ];
      env = { }; envFiles = { }; passEnvironment = [ "AWS_PROFILE" ];
    };
  in mkTest "mcp-wrapper-pass-environment"
    (lib.hasInfix ''''${AWS_PROFILE+"AWS_PROFILE=$AWS_PROFILE"}'' text)
    "passEnvironment must add its names to the clean environment")

  (let
    text = mcpHelpers.mkMcpWrapperText { envBin = "/stub/env"; } "grafana" {
      package = null; command = "mcp-grafana"; args = [ ];
      env = { GRAFANA_URL = "https://g"; }; envFiles = { };
      inheritEnvironment = true;
    };
  in mkTest "mcp-wrapper-inherit-environment-off-switch"
    (!(lib.hasInfix "/stub/env" text) && lib.hasInfix "exec mcp-grafana" text)
    "inheritEnvironment = true must restore the inheriting exec")

  (let
    text = mcpHelpers.mkMcpWrapperText { envBin = "/stub/env"; } "fluxcd" {
      package = "/nix/store/x-fluxcd-operator-mcp"; command = "/nix/store/y-kube-run-ryn/bin/kube-run-ryn";
      args = [ ]; env = { }; envFiles = { };
    };
  in mkTest "mcp-wrapper-absolute-command-is-not-joined-to-package"
    (lib.hasInfix "/nix/store/y-kube-run-ryn/bin/kube-run-ryn" text
      && !(lib.hasInfix "x-fluxcd-operator-mcp/bin/" text))
    "an absolute command runs as written; the package bin is joined only to a bare name")

  (let
    stubPkgs = {
      writeShellScript = n: t: "/nix/store/stub-${n}";
      coreutils = "/stub/coreutils";
    };
    servers = {
      bare = { enable = true; transport = "stdio"; command = "/bin/bare"; args = [ "--x" ];
               package = null; env = { }; envFiles = { }; };
      inheriting = { enable = true; transport = "stdio"; command = "/bin/inh"; args = [ ];
                     package = null; env = { }; envFiles = { }; inheritEnvironment = true; };
    };
    resolved = mcpHelpers.mkResolvedServers stubPkgs servers;
  in mkTest "mcp-wrapper-for-every-clean-server"
    (resolved.bare.command == "/nix/store/stub-mcp-bare" && resolved.bare.args == [ ]
      && resolved.inheriting.command == "/bin/inh")
    "a server with no env still gets a wrapper so it starts clean; an inheriting one keeps the direct exec")

  (let
    stubPkgs = {
      writeShellScript = n: t: "/nix/store/stub-${n}";
      coreutils = "/stub/coreutils";
    };
    resolved = mcpHelpers.mkResolvedServers stubPkgs {
      data = { command = "/bin/entry"; args = [ "mcp" ]; };
      off = { command = "/bin/entry"; enable = false; };
    };
    # FORCE the wrapper text: the stub writeShellScript ignores its text
    # argument, so a laziness bug in mkMcpWrapperText (a bare attr access
    # on contract data) passes this suite and dies only in a real
    # derivationStrict — exactly how envFiles-missing reached the fleet
    # build while 100/100 stayed green.
    text = (mcpHelpers.mkMcpWrapperText { envBin = "/stub/env"; }) "data" {
      command = "/bin/entry";
      args = [ "mcp" ];
    };
    # args-less contract data: the exec line must still compute (the
    # bare `server.args` here is what killed the fleet build while the
    # suite stayed green — the first forced-text entry carried args).
    textBare = (mcpHelpers.mkMcpWrapperText { envBin = "/stub/env"; }) "bare" {
      command = "/bin/entry";
    };
  in mkTest "mcp-resolve-accepts-contract-data"
    (resolved ? data && !(resolved ? off) && resolved.data.command == "/nix/store/stub-mcp-data"
      && builtins.isString text && builtins.match ".*/bin/entry mcp.*" text != null
      && builtins.isString textBare && builtins.match ".*/bin/entry.*" textBare != null)
    "the one projector accepts CONTRACT DATA — an mcpServerOpts-shaped attrset missing every option default (enable absent = enabled, env/envFiles absent = empty) — so every registration surface resolves identically; the wrapper text itself is forced, not just its path")

  (let
    entries = skillMap.parseText { source = "r"; file = "f.yaml"; } ''
      open:
        description: d
        repo: r
      team-only:
        repo: r
        scopes: [team]
      both:
        scopes: [team, factory]
        repo: other
    '';
    names = reader: skillMap.membersOf reader entries;
  in mkTest "skill-map-scopes-pick-the-parts-of-a-reader"
    (names { scopes = [ "team" ]; } == [ "open" "team-only" "both" ]
      && names { scopes = [ "team" ]; only = true; } == [ "team-only" "both" ]
      && names { scopes = [ "factory" "x" ]; only = true; } == [ "both" ]
      && names { scopes = [ ]; only = true; } == [ ]
      && skillMap.scopesIn entries == [ "team" "factory" ]
      && map (e: e.repo) entries == [ "r" "r" "other" ])
    "an entry without a scope is for every reader but one that takes only what names it")

  (mkTest "skill-map-refuses-a-scope-list-it-cannot-read"
    (!(builtins.tryEval (builtins.deepSeq
      (skillMap.parseText { source = "r"; file = "f.yaml"; } "a:\n  scopes:\n    - team\n") true)).success)
    "a list over several lines would read as no scope, which is for everyone")

]
