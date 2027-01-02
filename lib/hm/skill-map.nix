{ lib }:
let
  inherit (lib)
    any
    attrNames
    concatMap
    elem
    filter
    foldl'
    hasSuffix
    optional
    splitString
    unique
    ;

  domainFiles =
    dir: filter (n: hasSuffix ".yaml" n && n != "config.yaml") (attrNames (builtins.readDir dir));

  wordsOf = text: filter (w: w != "") (splitString " " (builtins.replaceStrings [ "," "\t" ] [ " " " " ] text));

  parseText =
    { source, file }:
    text:
    let
      step =
        acc: line:
        let
          key = builtins.match "([a-z0-9][a-z0-9-]*):[ \t]*" line;
          repo = builtins.match "[ \t]+repo:[ \t]*([^ \t#]+)[ \t]*" line;
          scopes = builtins.match "[ \t]+scopes:(.*)" line;
          listed = builtins.match "[ \t]*\\[([a-z0-9, \t-]*)][ \t]*" (builtins.head scopes);
        in
        if key != null then
          {
            done = acc.done ++ optional (acc.cur != null) acc.cur;
            cur = {
              name = builtins.head key;
              repo = null;
              scopes = [ ];
              inherit source file;
            };
          }
        else if acc.cur == null then
          acc
        else if repo != null then
          acc // { cur = acc.cur // { repo = builtins.head repo; }; }
        else if scopes == null then
          acc
        else if listed == null then
          throw "skill-map: ${acc.cur.name} in ${source}/skill-map.d/${file}: write `scopes: [word, word]` on one line"
        else
          acc // { cur = acc.cur // { scopes = wordsOf (builtins.head listed); }; };
      final = foldl' step {
        done = [ ];
        cur = null;
      } (splitString "\n" text);
    in
    final.done ++ optional (final.cur != null) final.cur;

  entriesOf =
    { repo, mapDir }:
    concatMap (
      file:
      parseText {
        source = repo;
        inherit file;
      } (builtins.readFile (mapDir + "/${file}"))
    ) (domainFiles mapDir);

  takes =
    {
      scopes,
      only ? false,
    }:
    partScopes: if partScopes == [ ] then !only else any (s: elem s scopes) partScopes;
in
{
  inherit
    domainFiles
    parseText
    entriesOf
    takes
    ;

  membersOf = reader: entries: map (e: e.name) (filter (e: takes reader e.scopes) entries);

  scopesIn = entries: unique (concatMap (e: e.scopes) entries);
}
