{ lib }:
let
  inherit (builtins) match elemAt length head filter listToAttrs attrNames fromJSON readFile pathExists isAttrs isList isString isBool isFunction toJSON;

  where = "substrate go private modules";
  schema = 1;

  defaults = {
    enable = true;
    patterns = [ "github.com/pleme-io/*" ];
    lockFile = "go.private.lock.json";
    fetchSource = null;
    transport = "github";
  };

  transports = [ "github" "ssh" ];

  settings = cfg:
    let
      s = defaults // cfg;
      unknown = attrNames (removeAttrs cfg (attrNames defaults));
      problems =
        lib.optional (!isAttrs cfg) "privateModules must be an attrset"
        ++ map (k: "privateModules has unknown key `${k}`; it takes ${lib.concatStringsSep ", " (attrNames defaults)}") unknown
        ++ lib.optional (!isBool s.enable) "privateModules.enable must be true or false"
        ++ lib.optional (!(isList s.patterns && s.patterns != [ ] && lib.all (p: isString p && p != "") s.patterns)) "privateModules.patterns must be a non-empty list of GOPRIVATE-style globs"
        ++ lib.optional (!(isString s.lockFile && s.lockFile != "")) "privateModules.lockFile must be a non-empty relative path"
        ++ lib.optional (!(s.fetchSource == null || isFunction s.fetchSource)) "privateModules.fetchSource must be null or a function"
        ++ lib.optional (!(lib.elem s.transport transports)) "privateModules.transport must be one of ${lib.concatStringsSep ", " transports}, got ${toJSON s.transport}";
    in
    if problems == [ ] then s
    else throw "${where}: ${lib.concatStringsSep "; " problems}";

  elementRegex = e: lib.concatMapStrings
    (c: if c == "*" then "[^/]*" else if c == "?" then "[^/]" else lib.escapeRegex c)
    (lib.stringToCharacters e);

  matches = patterns: path:
    let elems = lib.splitString "/" path;
    in lib.any
      (p:
        let pe = lib.splitString "/" p;
        in length pe <= length elems
          && lib.all (i: match (elementRegex (elemAt pe i)) (elemAt elems i) != null) (lib.range 0 (length pe - 1)))
      patterns;

  goSum = text:
    lib.concatMap
      (l:
        let m = match "([^[:space:]]+)[[:space:]]+([^[:space:]]+)[[:space:]]+(h1:[^[:space:]]+)[[:space:]]*" l;
        in if m == null then [ ] else
          let v = elemAt m 1; gomod = lib.hasSuffix "/go.mod" v;
          in [{ module = head m; version = lib.removeSuffix "/go.mod" v; inherit gomod; h1 = elemAt m 2; }])
      (lib.splitString "\n" text);

  moduleRoot = { src, modRoot ? null }:
    "${src}" + lib.optionalString (modRoot != null && modRoot != "" && modRoot != ".") "/${modRoot}";

  required = { src, modRoot ? null, patterns }:
    let
      root = moduleRoot { inherit src modRoot; };
      sumPath = root + "/go.sum";
      lines = if pathExists sumPath then filter (e: matches patterns e.module) (goSum (readFile sumPath)) else [ ];
      key = e: "${e.module}@${e.version}";
      grouped = lib.groupBy key lines;
      pick = es: gomod: let hit = filter (e: e.gomod == gomod) es; in if hit == [ ] then null else (head hit).h1;
    in
    lib.mapAttrs
      (_: es: { inherit (head es) module version; zipH1 = pick es false; modH1 = pick es true; })
      grouped;

  pseudoRev = v:
    let m = match ".*[-.][0-9]{14}-([0-9a-f]{12})([+]incompatible)?" v;
    in if m == null then null else head m;

  majorSuffix = e: match "v([2-9]|[1-9][0-9]+)" e != null;

  coordinates = module:
    let
      elems = lib.splitString "/" module;
      rest = lib.drop 3 elems;
      major = rest != [ ] && majorSuffix (lib.last rest);
      base = if major then lib.init rest else rest;
    in
    if length elems < 3 || head elems != "github.com"
    then throw "${where}: ${module} is not a github.com module; only github.com hosts are fetched today"
    else {
      owner = elemAt elems 1;
      repo = elemAt elems 2;
      sub = lib.concatStringsSep "/" rest;
      tagPrefix = lib.concatMapStrings (e: e + "/") base;
      majorBase = lib.concatStringsSep "/" base;
    };

  ref = module: version:
    let c = coordinates module; rev = pseudoRev version;
    in if rev != null then rev else c.tagPrefix + lib.removeSuffix "+incompatible" version;

  lockPath = { src, modRoot ? null, lockFile }: moduleRoot { inherit src modRoot; } + "/${lockFile}";

  readLock = path:
    let l = fromJSON (readFile path);
    in if !(isAttrs l) || (l.schema or null) != schema || !(isAttrs (l.modules or null))
      then throw "${where}: ${path} is not a schema ${toString schema} lock; regenerate it with `nix run .#go-private-lock`"
      else l;

  lockSource = transport: module: version:
    let c = coordinates module; r = ref module version;
    in
    if transport == "github" then { type = "github"; inherit (c) owner repo; ref = r; }
    else if pseudoRev version != null then
      throw "${where}: ${module}@${version} is a pseudo-version; the ssh transport fetches by tag only, so tag the commit and require the tag"
    else { type = "git"; url = "ssh://git@github.com/${c.owner}/${c.repo}"; ref = "refs/tags/${r}"; };

  lockedSource = transport: c: tree:
    if transport == "github" then { type = "github"; inherit (c) owner repo; inherit (tree) rev narHash; }
    else { type = "git"; url = "ssh://git@github.com/${c.owner}/${c.repo}"; inherit (tree) rev narHash; };

  lock = { root, modRoot ? ".", patterns, transport ? "github" }:
    {
      inherit schema;
      modules = lib.mapAttrs
        (_: r:
          let
            c = coordinates r.module;
            tree = builtins.fetchTree (lockSource transport r.module r.version);
            dir =
              if c.sub == "" then ""
              else if c.sub != c.majorBase && !(pathExists "${tree}/${c.sub}/go.mod") then c.majorBase
              else c.sub;
          in
          {
            source = lockedSource transport c tree;
            inherit dir;
            inherit (tree) lastModified;
          })
        (required { src = root; inherit modRoot patterns; });
    };

  plan = { src, modRoot ? null, privateModules ? { } }:
    let
      s = settings privateModules;
      path = lockPath { inherit src modRoot; inherit (s) lockFile; };
      active = s.enable && !(lib.isDerivation src) && pathExists path;
      locked = readLock path;
      needed = required { inherit src modRoot; inherit (s) patterns; };
      missing = filter (k: !(locked.modules ? ${k})) (attrNames needed);
      fetch = r: e:
        if s.fetchSource != null then s.fetchSource (r // { entry = e; })
        else builtins.fetchTree e.source;
    in
    if !active then null
    else if missing != [ ] then
      throw ("${where}: ${s.lockFile} does not pin ${lib.concatStringsSep ", " missing}; "
        + "go.sum moved since the lock was written. Run `nix run .#go-private-lock` and commit ${s.lockFile}.")
    else {
      inherit (s) patterns;
      modules = lib.mapAttrsToList
        (k: r: let e = locked.modules.${k}; in r // {
          root = fetch r e;
          dir = e.dir or "";
          lastModified = e.lastModified or 0;
        })
        needed;
    };

  toExtension = f:
    if isFunction f
    then final: prev: let r = f prev; in if isFunction r then f final prev else r
    else _: _: f;

  build = pkgs:
    let
      helper = pkgs.stdenv.mkDerivation {
        pname = "go-private-modules";
        version = "1";
        src = ./private-modules;
        nativeBuildInputs = [ pkgs.go ];
        buildPhase = ''
          cp -r --no-preserve=mode ${pkgs.go}/share/go/src/cmd/vendor/golang.org/x/mod x-mod
          printf 'module golang.org/x/mod\n\ngo ${pkgs.go.version}\n' > x-mod/go.mod
          printf 'module substrate/go-private-modules\n\ngo ${pkgs.go.version}\n\nrequire golang.org/x/mod v0.0.0\n\nreplace golang.org/x/mod => ./x-mod\n' > go.mod
          HOME=$TMPDIR GOCACHE=$TMPDIR/cache GOFLAGS=-mod=mod GOPROXY=off GOSUMDB=off CGO_ENABLED=0 go build -trimpath -o go-private-modules .
        '';
        installPhase = ''
          install -Dm755 go-private-modules $out/bin/go-private-modules
        '';
        meta.mainProgram = "go-private-modules";
      };

      moduleDrv = m:
        pkgs.runCommand "gomod-${lib.strings.sanitizeDerivationName "${m.module}-${m.version}"}"
          { nativeBuildInputs = [ helper ]; }
          ''
            go-private-modules --out "$out" --module ${lib.escapeShellArg m.module} --version ${lib.escapeShellArg m.version} \
              --root ${m.root} --dir ${lib.escapeShellArg m.dir} --time ${toString m.lastModified} \
              --zip-h1 ${lib.escapeShellArg (if m.zipH1 == null then "" else m.zipH1)} --mod-h1 ${lib.escapeShellArg (if m.modH1 == null then "" else m.modH1)}
          '';

      proxy = p: pkgs.symlinkJoin { name = "go-private-modules-proxy"; paths = map moduleDrv p.modules; };

      apply = { src, modRoot ? null, privateModules ? { } }: args:
        let p = plan { inherit src modRoot privateModules; };
        in
        if p == null || p.modules == [ ] || (args.vendorHash or null) == null then args
        else
          let goproxy = proxy p;
          in args // {
            overrideModAttrs = lib.composeExtensions
              (toExtension (args.overrideModAttrs or { }))
              (_: prev: {
                preBuild = (prev.preBuild or "") + ''
                  export GOPROXY="file://${goproxy},''${GOPROXY:-https://proxy.golang.org,direct}"
                  export GONOSUMDB=${lib.escapeShellArg (lib.concatStringsSep "," p.patterns)} GOPRIVATE= GONOPROXY=
                '';
              });
            passthru = (args.passthru or { }) // { goPrivateModules = goproxy; };
          };

      lockApp = { modRoot ? ".", privateModules ? { } }:
        let
          s = settings privateModules;
          expr = pkgs.writeText "go-private-lock.nix" ''
            { root }:
            (import ${./private-modules.nix} { lib = import ${pkgs.path}/lib; }).lock {
              inherit root;
              modRoot = builtins.fromJSON '''${toJSON modRoot}''';
              patterns = builtins.fromJSON '''${toJSON s.patterns}''';
              transport = builtins.fromJSON '''${toJSON s.transport}''';
            }
          '';
          out = lib.optionalString (modRoot != "." && modRoot != "") "${modRoot}/" + s.lockFile;
        in
        pkgs.writeShellApplication {
          name = "go-private-lock";
          runtimeInputs = [ pkgs.jq ];
          text = ''
            json=$(nix-instantiate --eval --strict --json ${expr} --argstr root "$PWD")
            printf '%s\n' "$json" | jq -S . > ${lib.escapeShellArg out}
          '';
        };
    in
    { inherit helper moduleDrv proxy apply lockApp; };
in
{
  inherit defaults transports lockSource lockedSource settings matches goSum required coordinates ref pseudoRev lock plan readLock build toExtension schema;
}
