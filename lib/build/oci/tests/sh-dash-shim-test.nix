{ pkgs, shDashShim }:
let
  run = { shim, shell }: pkgs.runCommand "sh-dash-shim-${shell.pname or shell.name}" { } ''
    target=$(readlink -f ${shim}/bin/sh)
    expected=$(readlink -f ${shell}/bin/${shell.meta.mainProgram or "dash"})
    if [ "$target" != "$expected" ]; then
      echo "/bin/sh resolves to $target, expected $expected"
      exit 1
    fi
    [ "$(${shim}/bin/sh -c 'echo ok')" = ok ]
    echo "$target" > $out
  '';
  bashShim = pkgs.runCommand "sh-bash-shim" { } ''
    mkdir -p $out/bin
    ln -s ${pkgs.bash}/bin/bash $out/bin/sh
  '';
  wrongShell = pkgs.testers.testBuildFailure (run { shim = bashShim; shell = pkgs.dash; });
in
pkgs.runCommand "sh-dash-shim" { } ''
  grep -q "/bin/sh resolves to .*bash.*, expected .*dash" ${wrongShell}/testBuildFailure.log
  cat ${run { shim = shDashShim; shell = pkgs.dash; }} > $out
''
