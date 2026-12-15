# module.lock.json, schema 1: the closed contract between a Go module's
# evaluated spec and module-project.nix. Pure ({ lib } only): `problems`
# returns every violation as a sentence naming the key, `read` throws them,
# `gateStates` and `report` describe which gates a valid lock turns on.
{ lib }:
let
  inherit (builtins) attrNames isAttrs isBool isList isString length match elem filter;

  schema = 1;
  where = "substrate.lib.goModule.project: module.lock.json";

  topKeys = [ "schema" "spec_b3" "gosum_b3" "name" "module" "version" "kind" "go" "vendor_hash" "needs" "binaries" "generate" "checks" "gates" "image" "skips" ];
  rowKeys = {
    needs = [ "module" "version" ];
    binaries = [ "name" "path" ];
    generate = [ "name" "out" "program" "inputs" ];
    checks = [ "name" "program" "stage" ];
    skips = [ "gate" "why" ];
  };
  imageKeys = [ "name" "binary" ];
  gateKeys = [ "test" "race" "coverage_ratchet" "mutation" "reuse_ratchet" "vuln" "lint" "catalog" ];
  boolGates = [ "test" "race" "vuln" ];
  pathGates = [ "coverage_ratchet" "mutation" "reuse_ratchet" "lint" "catalog" ];
  unlowered = [ "mutation" "reuse_ratchet" "catalog" ];
  engineGates = [ "lock-fresh" "form" "vet" ];
  gateOrder = engineGates ++ gateKeys;
  kinds = [ "library" "package" "tool" "cli" "action" "service" ];
  requiresFilter = "[.Require[]? | select(.Indirect != true) | {module: .Path, version: .Version}] | sort";
  libraryKinds = [ "library" "package" ];
  stages = [ "push" "ci" "post_merge" "release" ];
  reservedChecks = [ "lock-fresh" "form" "vet" "test" "lint" "vuln" "project" ];
  reservedPackages = [ "default" "project-report" ];
  gateCheck = {
    "lock-fresh" = "lock-fresh";
    form = "form";
    vet = "vet";
    test = "test";
    race = "test";
    coverage_ratchet = "test";
    vuln = "vuln";
    lint = "lint";
  };

  str = v: isString v && v != "";
  b3 = v: isString v && match "[0-9a-f]{64}" v != null;
  ident = v: isString v && match "[a-z0-9][a-z0-9._-]*" v != null;
  semver = v: isString v && match "(0|[1-9][0-9]*)\\.(0|[1-9][0-9]*)\\.(0|[1-9][0-9]*)(-[0-9A-Za-z.-]+)?(\\+[0-9A-Za-z.-]+)?" v != null;
  goPatch = v: isString v && match "[0-9]+\\.[0-9]+\\.[0-9]+" v != null;
  sri = v: isString v && match "sha256-[A-Za-z0-9+/]{43}=" v != null;
  relPath = v: str v && !lib.hasPrefix "/" v && !(elem ".." (lib.splitString "/" v));
  prefixed = ps: v: isString v && lib.any (p: lib.hasPrefix p v) ps;
  show = v: if isString v then "\"${v}\"" else builtins.toJSON v;

  keyProblems = at: known: v:
    if !isAttrs v then [ "${at} must be an object, got ${show v}" ]
    else
      map (k: "unknown key `${k}` in ${at}; schema ${toString schema} allows only: ${lib.concatStringsSep ", " known}") (attrNames (removeAttrs v known))
      ++ map (k: "${at} is missing key `${k}`") (filter (k: !(v ? ${k})) known);

  dupes = at: field: rows:
    let names = map (r: r.${field} or null) rows;
    in map (n: "${at} declares ${field} ${show n} more than once") (lib.unique (filter (n: lib.count (x: x == n) names > 1) names));

  rowsProblems = key: check: v:
    if !isList v then [ "`${key}` must be a list, got ${show v}" ]
    else lib.concatLists (lib.imap0
      (i: r:
        let
          at = "${key}[${toString i}]";
          ks = keyProblems at rowKeys.${key} r;
        in
        if ks != [ ] then ks else check at r)
      v);

  fieldProblems = lowered: l:
    let
      binaryNames = if isList l.binaries then map (b: b.name or null) l.binaries else [ ];
      skipped = if isList l.skips then map (s: s.gate or null) l.skips else [ ];
      g = l.gates;
    in
    lib.optional (l.schema != schema) "`schema` is ${show l.schema}; this engine reads schema ${toString schema}"
    ++ lib.optional (!b3 l.spec_b3) "`spec_b3` must be 64 lowercase hex digits (blake3), got ${show l.spec_b3}"
    ++ lib.optional (!b3 l.gosum_b3) "`gosum_b3` must be 64 lowercase hex digits (blake3), got ${show l.gosum_b3}"
    ++ lib.optional (!ident l.name) "`name` must match [a-z0-9][a-z0-9._-]*, got ${show l.name}"
    ++ lib.optional (!str l.module) "`module` must be a non-empty Go module path, got ${show l.module}"
    ++ lib.optional (!semver l.version) "`version` must be semver without a leading v, got ${show l.version}"
    ++ lib.optional (!elem l.kind kinds) "`kind` must be one of ${lib.concatStringsSep ", " kinds}, got ${show l.kind}"
    ++ lib.optional (!goPatch l.go) "`go` must be patch-pinned (1.N.P), got ${show l.go}"
    ++ lib.optional (!(l.vendor_hash == null || sri l.vendor_hash)) "`vendor_hash` must be null or an SRI sha256, got ${show l.vendor_hash}"
    ++ lib.optional (isList l.needs && l.needs != [ ] && l.vendor_hash == null) "`needs` lists ${toString (length l.needs)} module(s) and `vendor_hash` is null; a module with requirements needs a vendor hash"
    ++ lib.optional (isList l.needs && l.needs == [ ] && l.vendor_hash != null) "`vendor_hash` is set and `needs` is empty; a module with no requirements has vendor_hash null"
    ++ rowsProblems "needs" (at: r:
      lib.optional (!str r.module) "${at}.module must be a non-empty string"
      ++ lib.optional (!(isString r.version && match "v.+" r.version != null)) "${at}.version must be a Go module version (v...), got ${show r.version}") l.needs
    ++ rowsProblems "binaries" (at: r:
      lib.optional (!ident r.name) "${at}.name must match [a-z0-9][a-z0-9._-]*, got ${show r.name}"
      ++ lib.optional (!(isString r.path && lib.hasPrefix "./" r.path && relPath (lib.removePrefix "./" r.path))) "${at}.path must be a ./-relative package path, got ${show r.path}"
      ++ lib.optional (elem r.name reservedPackages || prefixed [ "image-" "generated-" ] r.name) "${at}.name ${show r.name} is an engine output name") l.binaries
    ++ lib.optionals (isList l.binaries) (dupes "binaries" "name" l.binaries)
    ++ lib.optional (elem l.kind kinds && !(elem l.kind libraryKinds) && l.binaries == [ ]) "`kind` ${show l.kind} declares no `binaries`"
    ++ lib.optional (elem l.kind libraryKinds && isList l.binaries && l.binaries != [ ]) "`kind` ${show l.kind} is importable code and declares no `binaries`, got ${toString (length l.binaries)}"
    ++ rowsProblems "generate" (at: r:
      lib.optional (!ident r.name) "${at}.name must match [a-z0-9][a-z0-9._-]*, got ${show r.name}"
      ++ lib.optional (!relPath r.out) "${at}.out must be a relative path inside the module, got ${show r.out}"
      ++ lib.optional (!str r.program) "${at}.program must be a nix attribute or a ./ package path"
      ++ lib.optional (!(isList r.inputs && lib.all relPath r.inputs)) "${at}.inputs must be a list of relative paths, got ${show r.inputs}") l.generate
    ++ lib.optionals (isList l.generate) (dupes "generate" "name" l.generate)
    ++ rowsProblems "checks" (at: r:
      lib.optional (!ident r.name) "${at}.name must match [a-z0-9][a-z0-9._-]*, got ${show r.name}"
      ++ lib.optional (!str r.program) "${at}.program must be a nix attribute or a ./ package path"
      ++ lib.optional (!elem r.stage stages) "${at}.stage must be one of ${lib.concatStringsSep ", " stages}, got ${show r.stage}"
      ++ lib.optional (elem r.name reservedChecks || prefixed [ "generated-" "image-" ] r.name) "${at}.name ${show r.name} is an engine check name") l.checks
    ++ lib.optionals (isList l.checks) (dupes "checks" "name" l.checks)
    ++ (let ks = keyProblems "gates" gateKeys g; in
      if ks != [ ] then ks
      else
        map (k: "gates.${k} must be true or false, got ${show g.${k}}") (filter (k: !isBool g.${k}) boolGates)
        ++ map (k: "gates.${k} must be null or a relative path, got ${show g.${k}}") (filter (k: !(g.${k} == null || relPath g.${k})) pathGates)
        ++ map (k: "gates.${k} is set to ${show g.${k}}, and this engine has no lowering for it yet; set it null, or skip it with a reason") (filter (k: g.${k} != null && !(elem k skipped) && !(elem k lowered)) unlowered))
    ++ (if l.image == null then [ ]
      else
        let ks = keyProblems "image" imageKeys l.image; in
        if ks != [ ] then ks
        else
          lib.optional (!ident l.image.name) "image.name must match [a-z0-9][a-z0-9._-]*, got ${show l.image.name}"
          ++ lib.optional (!elem l.image.binary binaryNames) "image.binary ${show l.image.binary} is not a name in `binaries`")
    ++ rowsProblems "skips" (at: r:
      lib.optional (!elem r.gate gateOrder) "${at}.gate ${show r.gate} is not a gate; gates are: ${lib.concatStringsSep ", " gateOrder}"
      ++ lib.optional (!str r.why) "${at}.why must give the reason the gate is skipped") l.skips
    ++ lib.optionals (isList l.skips) (dupes "skips" "gate" l.skips);

  problemsWith = lowered: l:
    let
      ks = keyProblems "the top level" topKeys l;
      bad = lib.filter (k: !(elem k pathGates)) lowered;
    in
    map (k: "${k} is lowered by the caller, and only the path gates ${lib.concatStringsSep ", " pathGates} take a lowering") bad
    ++ (if !isAttrs l || lib.any (k: !(l ? ${k})) topKeys then ks else ks ++ fieldProblems lowered l);

  problems = problemsWith [ ];

  check = l: checkWith [ ] l;

  checkWith = lowered: l:
    let ps = problemsWith lowered l; in
    if ps == [ ] then l
    else throw "${where}: ${toString (length ps)} problem(s):\n${lib.concatMapStringsSep "\n" (p: "  - ${p}") ps}";

  read = { src, lockFile ? "module.lock.json", lowered ? [ ] }:
    let path = src + "/${lockFile}"; in
    if !builtins.pathExists path then
      throw "${where}: ${toString src} has no ${lockFile}; evaluate the module spec to write it, and commit it"
    else checkWith lowered (builtins.fromJSON (builtins.readFile path));

  gateStates = gateStatesWith [ ];

  gateStatesWith = lowered: l:
    let
      skip = lib.listToAttrs (map (s: lib.nameValuePair s.gate s.why) l.skips);
      g = l.gates;
      testOn = g.test && !(skip ? test);
      wanted = {
        "lock-fresh" = true;
        form = true;
        vet = true;
        test = g.test;
        race = g.race && testOn;
        coverage_ratchet = g.coverage_ratchet != null && testOn;
        mutation = false;
        reuse_ratchet = false;
        vuln = g.vuln;
        lint = g.lint != null;
        catalog = false;
      } // lib.genAttrs lowered (k: g.${k} != null && (k != "coverage_ratchet" || testOn));
      checkOf = k: if elem k lowered then "gate-${k}" else gateCheck.${k};
      config = k: if elem k engineGates then null else g.${k};
    in
    map
      (k:
        if skip ? ${k} then { gate = k; state = "skipped"; why = skip.${k}; check = null; config = config k; }
        else if wanted.${k} then { gate = k; state = "on"; why = null; check = checkOf k; config = config k; }
        else { gate = k; state = "off"; why = null; check = null; config = config k; })
      gateOrder;

  on = onWith [ ];
  onWith = lowered: l: lib.listToAttrs (map (s: lib.nameValuePair s.gate (s.state == "on")) (gateStatesWith lowered l));

  report = reportWith [ ];
  reportWith = lowered: l: {
    inherit schema;
    inherit (l) name module version kind go;
    gates = gateStatesWith lowered l;
    binaries = map (b: b.name) l.binaries;
    generate = map (r: { inherit (r) name out; check = "generated-${r.name}-fresh"; }) l.generate;
    checks = map (r: { inherit (r) name stage; }) l.checks;
    image = if l.image == null then null else l.image // { package = "image-${l.image.name}"; };
  };
in
{
  inherit schema topKeys rowKeys gateKeys gateOrder unlowered stages kinds libraryKinds requiresFilter pathGates problems problemsWith check checkWith read gateStates gateStatesWith on onWith report reportWith;
}
