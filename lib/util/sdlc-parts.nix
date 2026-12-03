{ lib }:

let
  checkVerbs = [ "test" "lint" "fmt" "build" ];

  appVerbs = [ "release" "regen" "publish" "deploy" "bump" ];

  aliasesOf = {
    regen = [ "regenerate" "regenerate-cargo-nix" ];
  };

  aliasNames = lib.concatLists (lib.attrValues aliasesOf);

  mkVerbs = {
    checks ? { },
    packages ? { },
    apps ? { },
    extraApps ? { },
    aliases ? true,
    who ? "sdlc",
  }:
    let
      unknown = lib.filter (n: !(lib.elem n appVerbs)) (lib.attrNames apps);
      taken = lib.filter (n: lib.elem n aliasNames) (lib.attrNames apps ++ lib.attrNames extraApps);
      doubled = lib.filter (n: apps ? ${n}) (lib.attrNames extraApps);
      aliasApps = lib.concatMapAttrs
        (verb: names: lib.optionalAttrs (apps ? ${verb}) (lib.genAttrs names (_: apps.${verb})))
        aliasesOf;
    in
    if !(builtins.isBool aliases)
    then throw "substrate/sdlc: ${who} — `aliases` is a bool (true keeps ${lib.concatStringsSep ", " aliasNames} as names of their verb)"
    else if unknown != [ ]
    then throw "substrate/sdlc: ${who} — ${lib.concatStringsSep ", " unknown} is not an SDLC verb; the verbs are ${lib.concatStringsSep ", " appVerbs}. Declare another app under `extraApps`."
    else if taken != [ ]
    then throw "substrate/sdlc: ${who} — ${lib.concatStringsSep ", " taken} is an alias of a verb (${lib.concatStringsSep "; " (lib.mapAttrsToList (v: ns: "${v}: ${lib.concatStringsSep ", " ns}") aliasesOf)}); declare the verb instead."
    else if doubled != [ ]
    then throw "substrate/sdlc: ${who} — ${lib.concatStringsSep ", " doubled} is declared both as a verb and under `extraApps`."
    else {
      inherit checks packages;
      apps = extraApps // apps // lib.optionalAttrs aliases aliasApps;
    };

  flakeModule = { lib, flake-parts-lib, ... }: {
    options.perSystem = flake-parts-lib.mkPerSystemOption ({ config, ... }: {
      options.sdlc = {
        enable = lib.mkOption {
          type = lib.types.bool;
          default = true;
          description = "Emit the SDLC verbs as this system's checks, packages and apps.";
        };
        checks = lib.mkOption {
          type = lib.types.lazyAttrsOf lib.types.package;
          default = { };
          description = "Checks, by name: ${lib.concatStringsSep ", " checkVerbs}, and rust-test-<crate> from substrate's Rust builders.";
        };
        packages = lib.mkOption {
          type = lib.types.lazyAttrsOf lib.types.package;
          default = { };
          description = "Packages the build verb builds.";
        };
        apps = lib.mkOption {
          type = lib.types.lazyAttrsOf lib.types.raw;
          default = { };
          description = "Apps by verb: ${lib.concatStringsSep ", " appVerbs}.";
        };
        extraApps = lib.mkOption {
          type = lib.types.lazyAttrsOf lib.types.raw;
          default = { };
          description = "Apps that are no SDLC verb.";
        };
        aliases = lib.mkOption {
          type = lib.types.bool;
          default = true;
          description = "Also expose each verb under its older names (regen as regenerate and regenerate-cargo-nix).";
        };
      };
      config =
        let
          s = config.sdlc;
          v = mkVerbs { inherit (s) checks packages apps extraApps aliases; who = "flakeModules.sdlc"; };
        in
        lib.mkIf s.enable {
          checks = v.checks;
          packages = v.packages;
          apps = v.apps;
        };
    });
  };
in
{
  inherit checkVerbs appVerbs aliasesOf aliasNames mkVerbs flakeModule;
}
