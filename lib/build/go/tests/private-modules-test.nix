{ pkgs, goPkgs }:
let
  inherit (pkgs) lib;
  pm = import ../private-modules.nix { inherit lib; };
  built = pm.build goPkgs;
  tool = import ../tool.nix;

  fixtures = ./fixtures/private-modules;
  secretSrc = fixtures + "/secret";
  consumerSrc = fixtures + "/consumer";
  unlockedSrc = lib.cleanSourceWith {
    src = consumerSrc;
    filter = p: _: baseNameOf p != "go.private.lock.json";
  };

  patterns = [ "example.invalid/acme/*" ];
  fetchSource = _: secretSrc;
  version = "v0.0.0-20260720015034-7b16c0246fb5";
  vendorHash = "sha256-8R0Sb91IA2lpjiFjtTGbYqQ7tqsJBjtEBIVLbwYHQ44=";

  consumer = src: privateModules: tool.mkGoTool goPkgs {
    pname = "private-consumer";
    version = "0.1.0";
    inherit src vendorHash privateModules;
    description = "private-modules fixture";
  };

  enabled = consumer consumerSrc { inherit patterns fetchSource; };
  disabled = consumer consumerSrc { inherit patterns fetchSource; enable = false; };
  unlocked = consumer unlockedSrc { inherit patterns fetchSource; };
  unlockedDefault = consumer unlockedSrc { };
  unmatched = consumer consumerSrc { patterns = [ "example.invalid/other/*" ]; inherit fetchSource; };
  plainArgs = { pname = "x"; version = "1"; vendorHash = lib.fakeHash; preBuild = "true"; };

  plan = pm.plan { src = consumerSrc; privateModules = { inherit patterns fetchSource; }; };
  secret = lib.head plan.modules;

  tamperedZip = built.moduleDrv (secret // { zipH1 = "h1:AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA="; });
  tamperedMod = built.moduleDrv (secret // { modH1 = "h1:AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA="; });
  zipRefused = pkgs.testers.testBuildFailure tamperedZip;
  modRefused = pkgs.testers.testBuildFailure tamperedMod;

  throws = v: !(builtins.tryEval (builtins.deepSeq v v)).success;
  noLock = pm.plan { src = consumerSrc; privateModules = { patterns = [ "example.invalid/other/*" ]; inherit fetchSource; }; };
  staleSrc = fixtures + "/consumer-stale-lock";
  derivationSrc = pkgs.runCommand "private-modules-derivation-src" { } "cp -r ${consumerSrc} $out";
  drvText = d: builtins.unsafeDiscardStringContext (builtins.toJSON d.drvAttrs);

  facts = [
    { what = "a GOPRIVATE glob matches by path-element prefix"; ok = pm.matches [ "github.com/pleme-io/*" ] "github.com/pleme-io/tundra-auth-provider/sub"; }
    { what = "a glob does not match a sibling owner"; ok = !(pm.matches [ "github.com/pleme-io/*" ] "github.com/pleme-iox/repo"); }
    { what = "a glob longer than the path does not match"; ok = !(pm.matches [ "github.com/pleme-io/*/x" ] "github.com/pleme-io"); }
    { what = "go.sum parses into zip and go.mod rows"; ok = map (e: e.gomod) (pm.goSum (builtins.readFile (consumerSrc + "/go.sum"))) == [ false true ]; }
    { what = "a pseudo-version resolves to its 12-hex commit"; ok = pm.ref "github.com/pleme-io/x" "v0.0.0-20260720015034-7b16c0246fb5" == "7b16c0246fb5"; }
    { what = "a post-release pseudo-version resolves to its commit"; ok = pm.ref "github.com/pleme-io/x" "v0.1.1-0.20260720015034-7b16c0246fb5" == "7b16c0246fb5"; }
    { what = "a nested module's tag carries its directory prefix"; ok = pm.ref "github.com/pleme-io/logging-go/redact" "v0.1.0" == "redact/v0.1.0"; }
    { what = "a major-suffix module's tag has no directory prefix"; ok = pm.ref "github.com/pleme-io/x/v2" "v2.3.0" == "v2.3.0"; }
    { what = "a +incompatible tag drops the suffix"; ok = pm.ref "github.com/pleme-io/x" "v3.0.0+incompatible" == "v3.0.0"; }
    { what = "a non-github module is refused"; ok = throws (pm.coordinates "gitlab.com/a/b"); }
    { what = "an unknown privateModules key is refused"; ok = throws (pm.settings { lockfile = "x"; }); }
    { what = "the default transport is github"; ok = (pm.settings { }).transport == "github"; }
    { what = "the ssh transport is accepted"; ok = (pm.settings { transport = "ssh"; }).transport == "ssh"; }
    { what = "an unknown transport is refused"; ok = throws (pm.settings { transport = "ftp"; }); }
    { what = "the github transport locks a github source"; ok = pm.lockSource "github" "github.com/acme/x" "v1.2.0" == { type = "github"; owner = "acme"; repo = "x"; ref = "v1.2.0"; }; }
    { what = "the ssh transport locks a git source on the tag"; ok = pm.lockSource "ssh" "github.com/acme/x" "v1.2.0" == { type = "git"; url = "ssh://git@github.com/acme/x"; ref = "refs/tags/v1.2.0"; }; }
    { what = "the ssh transport keeps a nested module's tag prefix"; ok = (pm.lockSource "ssh" "github.com/acme/x/sub" "v0.1.0").ref == "refs/tags/sub/v0.1.0"; }
    { what = "the ssh transport refuses a pseudo-version"; ok = throws (pm.lockSource "ssh" "github.com/acme/x" version); }
    { what = "the ssh transport pins the fetched rev and hash"; ok = pm.lockedSource "ssh" (pm.coordinates "github.com/acme/x") { rev = "r"; narHash = "h"; } == { type = "git"; url = "ssh://git@github.com/acme/x"; rev = "r"; narHash = "h"; }; }
    { what = "an empty pattern list is refused"; ok = throws (pm.settings { patterns = [ ]; }); }
    { what = "the plan pins the fixture module with both go.sum hashes"; ok = secret.module == "example.invalid/acme/secret" && secret.version == version && secret.zipH1 != null && secret.modH1 != null; }
    { what = "go.sum rows outside the patterns are not planned"; ok = noLock.modules == [ ]; }
    { what = "a lock that misses a go.sum module is refused"; ok = throws (pm.plan { src = staleSrc; privateModules = { inherit patterns fetchSource; }; }); }
    { what = "a lock outside the patterns is not required"; ok = pm.plan { src = staleSrc; privateModules = { patterns = [ "example.invalid/other/*" ]; }; } != null; }
    { what = "no lock file means no plan"; ok = pm.plan { src = unlockedSrc; privateModules = { inherit patterns; }; } == null; }
    { what = "a derivation src is never probed"; ok = pm.plan { src = derivationSrc; privateModules = { inherit patterns fetchSource; }; } == null; }
    { what = "enabled routes goModules through the private proxy"; ok = lib.hasInfix "file://" enabled.goModules.drvAttrs.preBuild && enabled ? goPrivateModules; }
    { what = "disabled renders the same derivation as a lock that matches nothing"; ok = disabled.drvPath == unmatched.drvPath; }
    { what = "the inactive path returns the builder arguments untouched"; ok = built.apply { src = consumerSrc; privateModules = { enable = false; }; } plainArgs == plainArgs && built.apply { src = unlockedSrc; } plainArgs == plainArgs; }
    { what = "no lock file renders the same derivation under the default patterns"; ok = unlocked.drvPath == unlockedDefault.drvPath; }
    { what = "the inactive path adds nothing to goModules"; ok = !(lib.hasInfix "file://" (unlocked.goModules.drvAttrs.preBuild or "")) && !(unlocked ? goPrivateModules); }
    { what = "the private path changes the derivation"; ok = enabled.drvPath != disabled.drvPath; }
    { what = "no credential variable reaches goModules"; ok = !(lib.any (v: lib.hasInfix "TOKEN" v || lib.hasInfix "PASSWORD" v || lib.hasInfix "NIX_GITHUB" v) (enabled.goModules.drvAttrs.impureEnvVars or [ ])); }
    { what = "no token text reaches any derivation of the private path"; ok = lib.all (d: !(lib.hasInfix "ghp_" (drvText d)) && !(lib.hasInfix "x-access-token" (drvText d))) [ enabled enabled.goModules enabled.goPrivateModules built.helper (built.moduleDrv secret) ]; }
  ];
  bad = builtins.filter (f: !f.ok) facts;
in
assert lib.assertMsg (bad == [ ]) "private-modules: ${lib.concatMapStringsSep "; " (f: f.what) bad}";
{
  inherit enabled disabled consumer;
  check = pkgs.runCommand "go-private-modules-test" { } ''
    fail() { echo "go-private-modules: $1"; exit 1; }
    test "$(${enabled}/bin/consumer)" = transparent || fail "the consumer of a private module does not run"
    test -f ${enabled.goPrivateModules}/example.invalid/acme/secret/@v/${version}.zip || fail "the proxy has no zip"
    test -f ${enabled.goPrivateModules}/example.invalid/acme/secret/@v/${version}.mod || fail "the proxy has no go.mod"
    test "$(cat ${zipRefused}/testBuildFailure.exit)" = 1 || fail "a wrong zip h1 did not fail"
    grep -q 'checksum mismatch for example.invalid/acme/secret@${version}$' ${zipRefused}/testBuildFailure.log || fail "a wrong zip h1 failed without naming the mismatch"
    test "$(cat ${modRefused}/testBuildFailure.exit)" = 1 || fail "a wrong go.mod h1 did not fail"
    grep -q 'checksum mismatch for example.invalid/acme/secret@${version}/go.mod' ${modRefused}/testBuildFailure.log || fail "a wrong go.mod h1 failed without naming the mismatch"
    mkdir -p $out
    echo "go-private-modules: ${toString (builtins.length facts)} facts hold; the private consumer builds and runs; wrong h1 fails loudly" > $out/result
  '';
}
