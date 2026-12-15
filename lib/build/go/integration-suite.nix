{ nixpkgs, packageOverlays ? [ ] }:
let
  lib = nixpkgs.lib;
  where = "substrate.lib.goModule.project: integration";
  keys = [ "tags" "pkgs" "dir" "env" "unfree" ];
  tagRe = "[A-Za-z0-9_.]+";
  envRe = "[A-Za-z_][A-Za-z0-9_]*";

  problems = { src, i }:
    let
      unknown = lib.subtractLists keys (builtins.attrNames i);
      tags = i.tags or [ "integration" ];
      dir = i.dir or ".";
      env = i.env or { };
      unfree = i.unfree or [ ];
      p = i.pkgs or [ ];
    in
    lib.optional (unknown != [ ]) "unknown key(s) ${lib.concatStringsSep ", " unknown}; the keys are ${lib.concatStringsSep ", " keys}"
    ++ lib.optional (!(builtins.isList tags) || tags == [ ] || !(lib.all (t: builtins.isString t && builtins.match tagRe t != null) tags))
      "tags must be a non-empty list of build tags matching ${tagRe}"
    ++ lib.optional (!(builtins.isString dir) || !(dir == "." || lib.hasPrefix "./" dir) || lib.hasInfix ".." dir)
      "dir must be \".\" or a ./ path inside the module, without .."
    ++ lib.optional (builtins.isString dir && builtins.isPath src && !(builtins.pathExists (src + "/${dir}")))
      "dir ${toString dir} is not in the module"
    ++ lib.optional (!(builtins.isAttrs env) || !(lib.all (k: builtins.match envRe k != null && builtins.isString env.${k}) (builtins.attrNames env)))
      "env must map names matching ${envRe} to strings"
    ++ lib.optional (!(builtins.isList unfree) || !(lib.all builtins.isString unfree))
      "unfree must be a list of package names"
    ++ lib.optional (!(builtins.isList p || lib.isFunction p))
      "pkgs must be a list or a function of the package set";

  read = { system, src }: integration:
    if integration == null then null
    else if !(builtins.isAttrs integration) then throw "${where} must be an attribute set or null"
    else
      let
        bad = problems { inherit src; i = integration; };
        unfree = integration.unfree or [ ];
        pkgsSet = import nixpkgs {
          inherit system;
          overlays = packageOverlays;
          config.allowUnfreePredicate = drv: lib.elem (lib.getName drv) unfree;
        };
        p = integration.pkgs or [ ];
        dir = lib.removeSuffix "/" (integration.dir or ".");
        tags = integration.tags or [ "integration" ];
      in
      if bad != [ ] then throw "${where}: ${lib.concatStringsSep "; " bad}"
      else {
        inherit dir tags;
        tagList = lib.concatStringsSep "," tags;
        pattern = "${dir}/...";
        env = integration.env or { };
        inputs = if lib.isFunction p then p pkgsSet else p;
      };
in
{
  inherit keys problems read;
}
