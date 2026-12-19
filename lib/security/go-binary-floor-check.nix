{ pkgs }:
let
  pin = builtins.fromJSON (builtins.readFile ../build/go/go-toolchain-pin.json);
in
{
  floor = pin.cveFloor;

  mkGoBinaryFloorCheck =
    {
      name,
      tree,
      expectBinaries,
      floor ? pin.cveFloor,
      moduleFloors ? { },
    }:
    pkgs.runCommand "go-binary-floor-${name}"
      {
        nativeBuildInputs = [ pkgs.go pkgs.jq pkgs.findutils ];
      }
      (
        ''
          find -L ${tree} -type f -exec go version {} + > versions
          jq -Rrn --arg floor ${floor} '[inputs | capture("^(?<f>.+): go(?<v>[0-9.]+)") | select((.v | split(".") | map(tonumber)) < ($floor | split(".") | map(tonumber)))] | .[] | "BELOW FLOOR go\(.v) < ${floor}: \(.f)"' versions > offenders
          cat offenders
          test ! -s offenders
          test "$(jq -Rn '[inputs] | length' versions)" -ge ${toString expectBinaries}
        ''
        + pkgs.lib.optionalString (moduleFloors != { }) ''
          jq -Rr 'capture("^(?<f>.+): go[0-9.]+").f' versions > binaries
          while IFS= read -r bin; do
            go version -m -json "$bin" | jq -c --arg f "$bin" '{f: $f, deps: [.Deps[]? | (.Replace // .) | {p: .Path, v: .Version}]}'
          done < binaries > modules
          test "$(jq -n '[inputs] | length' modules)" -eq "$(jq -Rn '[inputs] | length' binaries)"
          jq -rn --argjson floors ${pkgs.lib.escapeShellArg (builtins.toJSON moduleFloors)} '
            def nums: ltrimstr("v") | split("-")[0] | split(".") | map(tonumber);
            inputs | .f as $f | .deps[] | select($floors[.p] != null) | select((.v | nums) < ($floors[.p] | nums))
            | "BELOW MODULE FLOOR \(.p) \(.v) < \($floors[.p]): \($f)"' modules > module-offenders
          cat module-offenders
          test ! -s module-offenders
        ''
        + ''
          cp versions $out
        ''
      );
}
