{ pkgs, substrateLib }:
let
  inherit (pkgs) lib;
  neat = ../build/python/neat;
  python = pkgs.python3.interpreter;

  draw = substrateLib.mkPythonWorkspace { src = ./fixtures/python-new/draw; };
  set = draw.members.".".pythonSet;
  wheels = pkgs.linkFarm "wheels" (map (p: { inherit (p.src) name; path = p.src; })
    (map (p: set.${p.name}) (lib.filter (p: p.source ? registry && set ? ${p.name}) (lib.importTOML ./fixtures/python-new/draw/uv.lock).package)));

  shell = pkgs.runCommand "python-neat-shell"
    {
      nativeBuildInputs = [ pkgs.direnv pkgs.gitMinimal pkgs.jq pkgs.python3 ];
      script = {
        uv = pkgs.writeShellScript "uv" ''
          case "$1" in
            run) shift 3; exec ${python} "$@" ;;
            sync) echo synced >> $SYNCED; mkdir -p .venv/bin; ln -sf ${python} .venv/bin/python ;;
          esac
        '';
        refused = pkgs.writeShellScript "nix" "for i in 1 2 3; do echo 'error: Permission denied (publickey)' >&2; done; exit 1";
        nix = pkgs.writeShellScript "nix" "echo asked >> $SYNCED.nix; echo 'export FROM_NIX=1'";
      };
      __structuredAttrs = true;
    } ''
    export HOME=$PWD SYNCED=$PWD/synced DIRENV_LOG_FORMAT="direnv: %s"
    cp -r ${./fixtures/python-new/draw} repo && chmod -R u+w repo && cd repo
    git init -q && ${python} ${neat}/neat.py wire && echo '{ }' > flake.nix && direnv allow .
    mkdir ../uv ../refused ../nix && ln -s ''${script[uv]} ../uv/uv && ln -s ''${script[refused]} ../refused/nix && ln -s ''${script[nix]} ../nix/nix
    base=$PATH root=$PWD/..

    enter() { PATH=$1$base direnv export json > out 2> err || { cat err; exit 1; }; }
    says() { grep -q -- "$1" err || { echo "expected: $1"; cat err; exit 1; }; }
    gives() { jq -e "$1" out > /dev/null || { echo "expected: $1"; cat out err; exit 1; }; }

    enter ""
    says "install uv .* or nix"
    gives '.VIRTUAL_ENV == null'

    enter "$root/uv:"; enter "$root/uv:"
    says "this shell comes from uv"
    gives '.VIRTUAL_ENV | endswith("/repo/.venv")'
    gives '.PATH | test("neat/bin.*[.]venv/bin")'
    test "$(cat $SYNCED)" = synced || { echo "uv synced again with nothing changed"; exit 1; }
    git config core.hooksPath | grep -q neat-hooks
    echo >> uv.lock; enter "$root/uv:"
    test "$(grep -c synced $SYNCED)" = 2 || { echo "a changed lock did not sync"; exit 1; }

    enter "$root/uv:$root/refused:"
    says "nix gives no shell here"; says "this shell comes from uv"
    if grep -q "Permission denied" err; then echo "the errors of nix are shown"; exit 1; fi
    test $(wc -l < err) -le 6 || { echo "a wall of lines"; cat err; exit 1; }
    enter "$root/uv:$root/refused:"
    if grep -q "asking nix" err; then echo "a refused nix is asked again at once"; exit 1; fi
    rm -r .direnv

    enter "$root/uv:$root/nix:"
    says "this shell comes from nix"
    gives '.FROM_NIX == "1"'
    enter "$root/uv:$root/nix:"
    gives '.FROM_NIX == "1"'
    test "$(grep -c asked $SYNCED.nix)" = 1 || { echo "nix was asked again with nothing changed"; exit 1; }
    echo >> uv.lock; enter "$root/uv:$root/nix:"
    test "$(grep -c asked $SYNCED.nix)" = 2 || { echo "a changed lock did not reload"; exit 1; }
    gives '.VIRTUAL_ENV == null'

    NEAT_SHELL=uv enter "$root/uv:$root/nix:"
    says "this shell comes from uv"
    echo "NEAT_SHELL=nix" > .envrc.local; rm -r .direnv
    enter "$root/uv:$root/refused:"
    says "NEAT_SHELL=nix, and nix gives no shell"
    gives '.VIRTUAL_ENV == null'
    touch $out
  '';

  plain = pkgs.runCommand "python-neat-both-ways"
    {
      nativeBuildInputs = [ pkgs.jq ];
      inside = pkgs.writeShellScript "inside" ''
        set -eu
        cd "$NIX_BUILD_TOP/repo"
        ${python} -m http.server 8417 --bind 127.0.0.1 --directory ${wheels} > /dev/null 2>&1 & server=$!
        gates=fmt,lint,types,cover,lock,unused,wire
        both() {
          set +e
          make check ARGS="--only $gates --json ../$1-uv.json" > ../$1-uv.log 2>&1; uv=$?
          NEAT_ROOT=$PWD ${draw.apps.check.program} --only $gates --json ../$1-nix.json > ../$1-nix.log 2>&1; nix=$?
          set -e
          test "$((uv != 0))" = "$((nix != 0))" || { echo "$1: make says $uv, nix says $nix"; cat ../$1-*.log; exit 1; }
          for way in uv nix; do sed -E 's/ in [0-9.]+s//' ../$1-$way.json > ../$1-$way.txt; done
          diff ../$1-uv.txt ../$1-nix.txt || { cat ../$1-*.log; exit 1; }
        }
        both clean
        test $uv = 0 || { cat ../clean-uv.log; exit 1; }
        echo 'import os' > src/draw/unused.py
        echo 'width: int = "wide"' > src/draw/wrong.py
        printf 'def test_red() -> None:\n    assert 1 == 2\n' > tests/test_red.py
        both planted
        kill $server
      '';
    } ''
    cp -r ${./fixtures/python-new/draw} repo && chmod -R u+w repo && cd repo
    ${python} ${neat}/neat.py wire
    sed -i -E 's|https://files.pythonhosted.org/[^"]*/|http://127.0.0.1:8417/|' uv.lock
    cd ..
    env -i NIX_BUILD_TOP="$NIX_BUILD_TOP" HOME="$NIX_BUILD_TOP" PATH=/bin UV_PYTHON=${python} UV_PYTHON_DOWNLOADS=never \
      LD_LIBRARY_PATH=${lib.makeLibraryPath [ pkgs.stdenv.cc.cc ]} \
      ${pkgs.bubblewrap}/bin/bwrap --bind /nix /nix --bind /proc /proc --dev-bind /dev /dev --ro-bind /etc /etc --perms 1777 --tmpfs /tmp \
        --symlink ${pkgs.stdenv.cc.bintools.dynamicLinker} /lib64/${baseNameOf pkgs.stdenv.cc.bintools.dynamicLinker} \
        --symlink ${pkgs.symlinkJoin { name = "git-make-uv"; paths = with pkgs; [ bashNonInteractive coreutils diffutils gnused gitMinimal gnumake uv ]; }}/bin /bin \
        --symlink /bin /usr/bin --bind "$NIX_BUILD_TOP" "$NIX_BUILD_TOP" "$inside"
    jq -r '.[] | "\(.state) \(.verb) \(.detail)"' clean-uv.json planted-uv.json
    test "$(jq -r '[.[] | select(.state == "RED") | .verb] | join(" ")' planted-uv.json)" = "lint types cover"
    touch $out
  '';
in
{ inherit shell; } // lib.optionalAttrs pkgs.stdenv.isLinux { inherit plain; }
