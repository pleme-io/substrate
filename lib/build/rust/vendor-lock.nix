{ lib }:

let
  keyOf = p: "${p.name}-${p.version}";

  sourced = lockFile: lib.filter (p: p ? source) ((lib.importTOML lockFile).package or [ ]);

  layersOf = packages:
    let
      bySource = lib.groupBy (p: p.source) packages;
      isGit = s: lib.hasPrefix "git+" s;
      names = lib.attrNames bySource;
      ordered = lib.filter (s: !(isGit s)) names ++ lib.filter isGit names;
      clashes = layer: ps: lib.any (p: lib.elem (keyOf p) (map keyOf layer)) ps;
      place = layers: ps:
        let free = lib.findFirst (i: !(clashes (lib.elemAt layers i) ps)) null (lib.range 0 (lib.length layers - 1));
        in
        if free == null then layers ++ [ ps ]
        else lib.imap0 (i: l: if i == free then l ++ ps else l) layers;
    in
    if packages == [ ] then [ [ ] ]
    else lib.foldl' (acc: s: if acc == [ ] then [ bySource.${s} ] else place acc bySource.${s}) [ ] ordered;

  lockText = version: packages: ''
    version = ${toString version}
  '' + lib.concatMapStrings (p: ''

    [[package]]
    name = ${builtins.toJSON p.name}
    version = ${builtins.toJSON p.version}
    source = ${builtins.toJSON p.source}
  '' + lib.optionalString (p ? checksum) ''
    checksum = ${builtins.toJSON p.checksum}
  '') packages;

  vendor = pkgs: lockFile:
    let
      import' = f: pkgs.rustPlatform.importCargoLock { lockFile = f; allowBuiltinFetchGit = true; };
      layers = layersOf (sourced lockFile);
      version = (lib.importTOML lockFile).version or 3;
      dirs = map (l: import' (builtins.toFile "Cargo.lock" (lockText version l))) layers;
      sourceName = i: "vendored-sources-${toString i}";
      extra = i: layer:
        let
          dir = lib.elemAt dirs i;
          onePerSource = map lib.head (lib.attrValues (lib.groupBy (p: p.source) layer));
        in
        ''
          printf '\n[source.%s]\ndirectory = "%s"\n' ${sourceName i} ${dir} >> "$out/.cargo/config.toml"
        '' + lib.concatMapStrings (p: ''
          printf '\n' >> "$out/.cargo/config.toml"
          sed 's/replace-with = "vendored-sources"/replace-with = "${sourceName i}"/' ${dir}/${keyOf p}/.cargo-config >> "$out/.cargo/config.toml"
        '') onePerSource;
    in
    if lib.length layers == 1 then import' lockFile
    else pkgs.runCommand "cargo-vendor-dir" { passthru = { inherit lockFile layers; }; } ''
      cp -a ${lib.head dirs} "$out"
      chmod u+w "$out" "$out/.cargo" "$out/.cargo/config.toml"
      rm "$out/Cargo.lock"
      ln -s ${lockFile} "$out/Cargo.lock"
      ${lib.concatStrings (lib.imap1 extra (lib.tail layers))}
    '';
in
{ inherit layersOf lockText vendor; }
