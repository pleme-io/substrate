# module-lock-test.nix — the schema discipline of module.lock.json: every
# fixture lock is valid, and each mutation below is refused by a problem that
# names the key at fault.
let
  lib = import <nixpkgs/lib>;
  ml = import ../module-lock.nix { inherit lib; };
  fixture = name: builtins.fromJSON (builtins.readFile (./go-module-project + "/${name}/module.lock.json"));
  library = fixture "library";
  tool = fixture "tool";

  says = l: needle: lib.any (p: lib.hasInfix needle p) (ml.problems l);
  setGates = g: library // { gates = library.gates // g; };
  stateOf = l: gate: lib.findFirst (s: s.gate == gate) null (ml.gateStates l);

  cases = [
    { name = "the library fixture lock is valid"; expr = ml.problems library == [ ]; }
    { name = "the tool fixture lock is valid"; expr = ml.problems tool == [ ]; }
    { name = "the failing-test fixture lock is valid"; expr = ml.problems (fixture "failing-test") == [ ]; }
    { name = "the stale-generated fixture lock is valid"; expr = ml.problems (fixture "stale-generated") == [ ]; }
    { name = "the unknown-key fixture names the top-level key"; expr = says (fixture "unknown-key") "unknown key `toolchain` in the top level"; }
    { name = "the unknown-key fixture names the nested gates key"; expr = says (fixture "unknown-key") "unknown key `fuzz` in gates"; }
    { name = "read throws on the unknown-key fixture"; expr = !(builtins.tryEval (ml.read { src = ./go-module-project/unknown-key; })).success; }
    { name = "read returns the library lock"; expr = (ml.read { src = ./go-module-project/library; }).name == "greet"; }
    { name = "a missing lock file is refused"; expr = !(builtins.tryEval (ml.read { src = ./go-module-project; })).success; }
    { name = "a missing top-level key is named"; expr = says (removeAttrs library [ "gates" ]) "the top level is missing key `gates`"; }
    { name = "an unknown key in an image is named"; expr = says (tool // { image = tool.image // { tag = "x"; }; }) "unknown key `tag` in image"; }
    { name = "an unknown key in a needs row is named"; expr = says (tool // { needs = [ ((builtins.head tool.needs) // { sum = "h1"; }) ]; }) "unknown key `sum` in needs[0]"; }
    { name = "an unknown key in a binaries row is named"; expr = says (tool // { binaries = tool.binaries ++ [ { name = "x"; path = "./cmd/x"; ldflags = [ ]; } ]; }) "unknown key `ldflags` in binaries[2]"; }
    { name = "an unknown key in a generate row is named"; expr = says (library // { generate = [ ((builtins.head library.generate) // { mode = "0644"; }) ]; }) "unknown key `mode` in generate[0]"; }
    { name = "an unknown key in a checks row is named"; expr = says (library // { checks = [ ((builtins.head library.checks) // { timeout = 5; }) ]; }) "unknown key `timeout` in checks[0]"; }
    { name = "an unknown key in a skips row is named"; expr = says (tool // { skips = [ ((builtins.head tool.skips) // { until = "2027"; }) ]; }) "unknown key `until` in skips[0]"; }
    { name = "a missing row key is named"; expr = says (library // { checks = [ (removeAttrs (builtins.head library.checks) [ "stage" ]) ]; }) "checks[0] is missing key `stage`"; }
    { name = "schema 2 is refused"; expr = says (library // { schema = 2; }) "this engine reads schema 1"; }
    { name = "an unknown kind is refused"; expr = says (library // { kind = "plugin"; }) "`kind` must be one of"; }
    { name = "a bare-minor go is refused"; expr = says (library // { go = "1.26"; }) "`go` must be patch-pinned"; }
    { name = "a short spec hash is refused"; expr = says (library // { spec_b3 = "abc"; }) "`spec_b3` must be 64"; }
    { name = "a v-prefixed version is refused"; expr = says (library // { version = "v0.1.0"; }) "`version` must be semver"; }
    { name = "an unknown stage is refused"; expr = says (library // { checks = [ ((builtins.head library.checks) // { stage = "nightly"; }) ]; }) "checks[0].stage must be one of"; }
    { name = "needs without a vendor hash is refused"; expr = says (tool // { vendor_hash = null; }) "a module with requirements needs a vendor hash"; }
    { name = "a vendor hash without needs is refused"; expr = says (library // { vendor_hash = tool.vendor_hash; }) "a module with no requirements has vendor_hash null"; }
    { name = "a tool with no binaries is refused"; expr = says (tool // { binaries = [ ]; image = null; }) "declares no `binaries`"; }
    { name = "an image binary outside binaries is refused"; expr = says (tool // { image = tool.image // { binary = "ghost"; }; }) "image.binary \"ghost\" is not a name in `binaries`"; }
    { name = "a check row named like an engine check is refused"; expr = says (library // { checks = [ ((builtins.head library.checks) // { name = "vet"; }) ]; }) "is an engine check name"; }
    { name = "a binary named like an engine package is refused"; expr = says (tool // { binaries = [ { name = "project-report"; path = "./cmd/hello"; } ]; image = null; }) "is an engine output name"; }
    { name = "a doubled check name is refused"; expr = says (library // { checks = library.checks ++ [ (builtins.head library.checks) ]; }) "declares name \"smoke\" more than once"; }
    { name = "an absolute generate out is refused"; expr = says (library // { generate = [ ((builtins.head library.generate) // { out = "/etc/passwd"; }) ]; }) "generate[0].out must be a relative path"; }
    { name = "a non-bool race gate is refused"; expr = says (setGates { race = "yes"; }) "gates.race must be true or false"; }
    { name = "a set mutation gate with no lowering is refused"; expr = says (setGates { mutation = "mutations"; }) "gates.mutation is set to \"mutations\", and this engine has no lowering"; }
    { name = "a set mutation gate that is skipped is accepted"; expr = ml.problems (setGates { mutation = "mutations"; } // { skips = [ { gate = "mutation"; why = "pending"; } ]; }) == [ ]; }
    { name = "a skip of an unknown gate is refused"; expr = says (library // { skips = [ { gate = "fuzz"; why = "x"; } ]; }) "skips[0].gate \"fuzz\" is not a gate"; }
    { name = "a skip with no reason is refused"; expr = says (library // { skips = [ { gate = "vet"; why = ""; } ]; }) "skips[0].why must give the reason"; }
    { name = "a doubled skip is refused"; expr = says (library // { skips = [ { gate = "vet"; why = "a"; } { gate = "vet"; why = "b"; } ]; }) "declares gate \"vet\" more than once"; }
    { name = "the tool's lint skip is reported skipped with its reason"; expr = (stateOf tool "lint") == { gate = "lint"; state = "skipped"; why = "fixture proving a skipped gate reaches the report"; check = null; config = ".golangci.yml"; }; }
    { name = "the library's race gate is on and runs in test"; expr = (stateOf library "race").state == "on" && (stateOf library "race").check == "test"; }
    { name = "race is off when test is off"; expr = (stateOf (setGates { test = false; }) "race").state == "off"; }
    { name = "a null lint gate is off"; expr = (stateOf (setGates { lint = null; }) "lint").state == "off"; }
    { name = "every gate appears in the report"; expr = map (s: s.gate) (ml.report tool).gates == ml.gateOrder; }
    { name = "the report names each generate row's check"; expr = (builtins.head (ml.report library).generate).check == "generated-words-fresh"; }
  ];

  failures = builtins.filter (c: !c.expr) cases;
  total = builtins.length cases;
in
if failures != [ ] then
  throw ''
    module-lock-test: ${toString (builtins.length failures)} of ${toString total} FAILED
    ${builtins.concatStringsSep "\n" (map (f: "  - ${f.name}") failures)}
  ''
else { inherit total; passed = total; }
