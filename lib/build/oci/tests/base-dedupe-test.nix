{ pkgs, mkDistrolessGlibcBase, mkPackageImage }:
let
  base = mkDistrolessGlibcBase { };
  package = pkgs.runCommand "base-dedupe-fixture" { } ''
    mkdir -p $out/share
    echo ${pkgs.glibc} > $out/share/libc-path
  '';
  image = dedupeBase: mkPackageImage {
    service = "base-dedupe";
    inherit base package dedupeBase;
    publishName = "base-dedupe-${if dedupeBase then "on" else "off"}";
    publishTag = "test";
    entrypoint = [ "${package}/share/libc-path" ];
  };
  unpack = img: pkgs.runCommand "${img.name}-unpack" { nativeBuildInputs = [ pkgs.jq pkgs.gnutar pkgs.gzip ]; } ''
    mkdir img root
    : > seen
    tar -xzf ${img} -C img
    for l in $(jq -r '.[0].Layers[]' img/manifest.json); do
      tar -tf img/$l | sed -n 's|^/\{0,1\}\(nix/store/[^/][^/]*\)/\{0,1\}$|\1|p' | sort -u > list
      if [ -s seen ] && comm -12 seen list | grep -q .; then
        echo "store path in two layers: $(comm -12 seen list | head -n1)"
        exit 1
      fi
      sort -u -o seen seen list
      tar -xf img/$l -C root
    done
    test -s seen
    wc -l < seen > $out
  '';
  withoutDedupe = pkgs.testers.testBuildFailure (unpack (image false));
in
pkgs.runCommand "base-dedupe" { } ''
  grep -Eq "store path in two layers: nix/store/[0-9a-z]{32}-" ${withoutDedupe}/testBuildFailure.log
  echo "$(cat ${unpack (image true)}) store paths, each in one layer" > $out
''
