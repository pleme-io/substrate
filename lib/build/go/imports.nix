{ lib }:
let
  captures = re: s: lib.filter lib.isList (builtins.split re s);
  skipped = rel: lib.any (seg: seg == "vendor" || seg == "testdata" || lib.hasPrefix "_" seg || lib.hasPrefix "." seg)
    (lib.init (lib.splitString "/" rel));
  importsOf = text:
    lib.concatMap (b: map lib.head (captures "\"([^\"]+)\"" (lib.head b))) (captures "import[[:space:]]*\\(([^)]*)\\)" text)
    ++ map (c: lib.elemAt c 1) (captures "import[[:space:]]+([A-Za-z_.][A-Za-z0-9_]*[[:space:]]+)?\"([^\"]+)\"" text);
  external = module: p:
    p != "C"
    && lib.hasInfix "." (lib.head (lib.splitString "/" p))
    && p != module && !(lib.hasPrefix "${module}/" p);
in
{
  read = { src, module }:
    let
      root = toString src;
      files = lib.filter (f:
        let rel = lib.removePrefix "${root}/" (toString f);
        in lib.hasSuffix ".go" rel && !(skipped rel))
        (lib.filesystem.listFilesRecursive src);
    in
    lib.unique (lib.sort lib.lessThan (lib.filter (external module) (lib.concatMap (f: importsOf (builtins.readFile f)) files)));

  identity = imports: builtins.substring 0 12 (builtins.hashString "sha256" (lib.concatStringsSep "\n" imports));
}
