import json
import os
import re
import subprocess
import sys
from collections.abc import Callable
from pathlib import Path

import pytest

import neat

BIN = str(Path(sys.executable).parent)
CLEAN = "def half(x: float) -> float:\n    return x / 2\n"
TESTED = "from half import half\n\n\ndef test_half() -> None:\n    assert half(4) == 2\n"
PYPROJECT = """[project]
name = "half"
version = "0.1.0"
requires-python = ">=3.13"
dependencies = []

[tool.pytest.ini_options]
pythonpath = ["src"]
testpaths = ["tests"]
"""
TOOLS = ("ruff", "pyright", "pytest", "pytest-cov", "deptry")
LONG = "names = ['one', 'two', 'three', 'four', 'five', 'six', 'seven']\n".replace("'", '"')
type Project = Callable[..., neat.Repo]


def git(root: Path, *args: str) -> str:
    done = subprocess.run(
        ["git", "-c", "user.name=t", "-c", "user.email=t@example.org", *args],
        cwd=root,
        check=True,
        capture_output=True,
        encoding="utf-8",
    )
    return done.stdout


@pytest.fixture(autouse=True)
def alone(monkeypatch: pytest.MonkeyPatch, tmp_path: Path) -> None:
    for name in ("CI", "NEAT_NIX", "NEAT_ROOT", "GIT_INDEX_FILE", "GIT_DIR"):
        monkeypatch.delenv(name, raising=False)
    (tmp_path / "gitconfig").write_text("[init]\ndefaultBranch = main\n", encoding="utf-8")
    monkeypatch.setenv("GIT_CONFIG_GLOBAL", str(tmp_path / "gitconfig"))
    monkeypatch.setenv("GIT_CONFIG_SYSTEM", os.devnull)


@pytest.fixture
def project(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> Project:
    def make(config: str = '[members."."]\n', pyproject: str = "", **files: str) -> neat.Repo:
        root = (tmp_path / "repo").resolve()
        held = {
            "neat.toml": config,
            "pyproject.toml": PYPROJECT + pyproject,
            "src/half/__init__.py": CLEAN,
            "tests/test_half.py": TESTED,
            "uv.lock": "version = 1\n"
            + "".join(f'[[package]]\nname = "{t}"\nversion = "1"\n' for t in TOOLS),
            **{name.replace("__", "/") + ".py": text for name, text in files.items()},
        }
        for name, text in held.items():
            (root / name).parent.mkdir(parents=True, exist_ok=True)
            (root / name).write_text(text, encoding="utf-8")
        monkeypatch.chdir(root)
        told = tmp_path / "nix.json"
        members = {
            name: {"bins": [BIN]}
            for name in neat.table(neat.read_toml(root / "neat.toml"), "members")
        }
        told.write_text(json.dumps({"members": members}), encoding="utf-8")
        monkeypatch.setenv("NEAT_NIX", str(told))
        return neat.load()

    return make


def said_no(repo: neat.Repo, gate: str) -> str:
    done = neat.step(repo, repo.members["."], gate)
    assert done.state == "RED", done.log
    return done.log


@pytest.mark.parametrize("gate", ["fmt", "lint", "types", "test", "cover", "unused"])
def test_a_clean_project_passes(project: Project, gate: str) -> None:
    repo = project()
    done = neat.step(repo, repo.members["."], gate)
    assert done.state == "ok", done.log


@pytest.mark.parametrize(
    ("gate", "files", "reason"),
    [
        ("fmt", {"src__half__ugly": "x = {  }\n"}, "would be reformatted"),
        ("lint", {"src__half__more": "import os\n"}, "F401"),
        ("lint", {"src__half__more": "print(1)\n"}, "T201"),
        ("types", {"src__half__more": 'width: int = "wide"\n'}, "reportAssignmentType"),
        (
            "types",
            {"src__half__more": "def first(xs): return xs[0]\n"},
            "reportMissingParameterType",
        ),
        (
            "test",
            {"tests__test_half": "def test_red() -> None:\n    assert 1 == 2\n"},
            "assert 1 == 2",
        ),
        (
            "test",
            {
                "tests__test_half": "import warnings\n\n\ndef test_w() -> None:\n    warnings.warn('w')\n"
            },
            "UserWarning",
        ),
        (
            "cover",
            {"src__half__more": "def unseen() -> int:\n" + "    print()\n" * 9 + "    return 1\n"},
            "80",
        ),
        ("unused", {"src__half__more": "import requests\n\nrequests.get('x')\n"}, "requests"),
    ],
)
def test_each_gate_says_no(project: Project, gate: str, files: dict[str, str], reason: str) -> None:
    assert reason in said_no(project(**files), gate)


def test_a_tool_that_is_not_locked_is_named(project: Project) -> None:
    repo = project()
    (repo.root / "uv.lock").write_text("version = 1\n", encoding="utf-8")
    assert "uv add --dev ruff" in said_no(neat.load(), "lint")


def test_a_lock_that_disagrees_is_red(project: Project) -> None:
    repo = project()
    assert "run: uv lock" in said_no(repo, "lock")


def test_a_program_the_tests_miss_is_named(project: Project) -> None:
    repo = project('[members."."]\ntools = { no-such-program = "hello", git = "git" }\n')
    done = neat.step(repo, repo.members["."], "cover")
    assert ".: the tests start no-such-program, not found on PATH" in done.log


def test_the_projects_own_rules_win(project: Project) -> None:
    own = '[tool.ruff.lint]\nselect = ["F"]\n[tool.pyright]\ntypeCheckingMode = "basic"\n'
    repo = project(pyproject=own, src__half__more="def first(xs): return xs[0]\n")
    member = repo.members["."]
    assert neat.step(repo, member, "types").state == "ok"
    assert neat.step(repo, member, "lint").state == "ok"
    assert {"ruff lint.select", "pyright typeCheckingMode"} <= set(neat.replaced(member))


def test_the_defaults_are_switched_off_by_tool(project: Project) -> None:
    repo = project('[members."."]\ndefaults = []\n')
    assert neat.ruff_defaults(repo.members["."])[0] == []
    assert neat.pytest_defaults(repo.members["."])[0] == []


def test_a_gate_is_switched_off_by_name(project: Project) -> None:
    assert "test" not in project().members["."].gates
    gates = project('[members."."]\noff = ["cover", "types"]\n').members["."].gates
    assert "test" in gates
    assert "types" not in gates


def test_an_unknown_name_is_refused(project: Project) -> None:
    with pytest.raises(neat.Refusal, match="unknown mypy"):
        project('[members."."]\noff = ["mypy"]\n')


def test_check_reports_every_failure(project: Project, capsys: pytest.CaptureFixture[str]) -> None:
    repo = project(
        '[members."."]\noff = ["lock", "audit"]\n', src__half__more="import os\nx = {  }\n"
    )
    receipt = repo.root / "receipt.json"
    assert neat.main(["check", "--json", str(receipt)]) == 1
    states = {row["verb"]: row["state"] for row in json.loads(receipt.read_text(encoding="utf-8"))}
    assert states["fmt"] == states["lint"] == states["wire"] == "RED"
    assert states["lock"] == "off"
    assert states["unused"] == "ok"
    assert "RED: 5 of 8" in capsys.readouterr().out


def test_wire_writes_what_its_check_wants(project: Project) -> None:
    repo = project()
    assert neat.wire(repo, ["--check"]) == 1
    neat.wire(repo, [])
    assert neat.wire(repo, ["--check"]) == 0
    (repo.root / ".envrc").write_text("use flake\n", encoding="utf-8")
    assert dict(neat.drift(repo)) == {".envrc": "differs from what the suite writes"}


def test_wire_adds_to_files_a_person_wrote(project: Project) -> None:
    repo = project()
    (repo.root / "Makefile").write_text("mine:\n\ttrue", encoding="utf-8")
    neat.wire(repo, [])
    held = (repo.root / "Makefile").read_text(encoding="utf-8")
    assert held == "mine:\n\ttrue\ninclude tools/neat/neat.mk\n"


def test_the_makefile_the_help_and_the_table_agree(
    project: Project, capsys: pytest.CaptureFixture[str]
) -> None:
    made = neat.rendered(project())["tools/neat/neat.mk"]
    neat.main(["help"])
    listed = re.findall(r"^  (\w+) ", capsys.readouterr().out, re.MULTILINE)
    first, *rules = re.findall(r"^(\w+):$", made, re.MULTILINE)
    assert first == "new" and listed == rules == list(neat.VERBS)
    assert set(neat.GATE) | {"wire"} == set(neat.GATES)


def test_fix_diff_changes_nothing(project: Project, capsys: pytest.CaptureFixture[str]) -> None:
    repo = project(src__half__more="import os\nx = {  }\n")
    assert neat.main(["fix", "--diff"]) == 0
    out = capsys.readouterr().out
    assert "-import os" in out
    assert "+x = {}" in out
    assert (repo.root / "src/half/more.py").read_text(encoding="utf-8") == "import os\nx = {  }\n"
    assert neat.main(["fix"]) == 0
    assert (repo.root / "src/half/more.py").read_text(encoding="utf-8") == "x = {}\n"


NO_LOCK = '[members."."]\noff = ["lock"]\n'


def test_a_commit_is_fixed_where_it_is_staged(project: Project) -> None:
    repo = project(NO_LOCK)
    git(repo.root, "init", "--quiet")
    more, half = repo.root / "src/half/more.py", repo.root / "src/half/__init__.py"
    more.write_text("import os\nx = {  }\n", encoding="utf-8")
    half.write_text(CLEAN + "y = {  }\n", encoding="utf-8")
    git(repo.root, "add", ".")
    half.write_text(CLEAN + "y = {  }\nz = {  }\n", encoding="utf-8")
    assert neat.main(["hook", "pre-commit"]) == 0
    assert (
        git(repo.root, "show", ":src/half/more.py")
        == more.read_text(encoding="utf-8")
        == "x = {}\n"
    )
    assert git(repo.root, "show", ":src/half/__init__.py").endswith("\n\ny = {}\n")
    assert half.read_text(encoding="utf-8").endswith("y = {  }\nz = {  }\n")


def test_a_commit_with_a_finding_is_refused(project: Project) -> None:
    repo = project(NO_LOCK, src__half__more="x = undefined\n")
    git(repo.root, "init", "--quiet")
    git(repo.root, "add", ".")
    assert neat.main(["hook", "pre-commit"]) == 1


def test_a_push_runs_types_and_quick_tests(project: Project) -> None:
    repo = project(src__half__more='width: int = "wide"\n')
    git(repo.root, "init", "--quiet")
    assert neat.main(["hook", "pre-push"]) == 1
    (repo.root / "src/half/more.py").unlink()
    assert neat.main(["hook", "pre-push"]) == 0


@pytest.mark.parametrize("scope", ["global", "local", "none"])
def test_the_hooks_of_a_person_run_first(project: Project, tmp_path: Path, scope: str) -> None:
    repo = project()
    git(repo.root, "init", "--quiet")
    held = repo.root / ".git/hooks" if scope == "none" else tmp_path / "mine"
    held.mkdir(exist_ok=True)
    (held / "commit-msg").write_text(f"#!/bin/sh\necho ran >> {tmp_path}/ran\n", encoding="utf-8")
    (held / "commit-msg").chmod(0o755)
    if scope != "none":
        git(repo.root, "config", f"--{scope}", "core.hooksPath", str(held))
    assert neat.hooks(repo, []) == 0
    assert neat.hooks(repo, ["--quiet"]) == 0
    git(repo.root, "commit", "--quiet", "--allow-empty", "-m", "one")
    assert (tmp_path / "ran").read_text(encoding="utf-8") == "ran\n"
    neat.hooks(repo, ["--remove"])
    left = neat.setting(repo.root, "--local", "--get", "core.hooksPath")
    assert left == (str(held) if scope == "local" else "")


def with_two(project: Project, config: str) -> neat.Repo:
    root = project().root
    for name in ("one", "two"):
        (root / name).mkdir()
        (root / name / "pyproject.toml").write_text(PYPROJECT, encoding="utf-8")
        (root / name / "uv.lock").write_text("version = 1\n", encoding="utf-8")
    return project(config)


def test_members_are_chosen_by_name_and_by_place(
    project: Project, monkeypatch: pytest.MonkeyPatch
) -> None:
    repo = with_two(project, "[members.one]\n[members.two]\n")
    root = repo.root
    assert [m.name for m in neat.chosen(repo, ["-k", "x"])[0]] == ["one", "two"]
    assert neat.chosen(repo, ["two", "-k", "x"]) == ([repo.members["two"]], ["-k", "x"])
    monkeypatch.chdir(root / "one")
    assert [m.name for m in neat.chosen(repo, [])[0]] == ["one"]
    assert {"one/.envrc", "two/.envrc", ".envrc"} <= neat.rendered(repo).keys()


def fake_uv(tmp_path: Path, monkeypatch: pytest.MonkeyPatch, body: str) -> None:
    (tmp_path / "bin").mkdir()
    (tmp_path / "bin/uv").write_text(f"#!/bin/sh\n{body}\n", encoding="utf-8")
    (tmp_path / "bin/uv").chmod(0o755)
    monkeypatch.setenv("PATH", f"{tmp_path}/bin{os.pathsep}{os.environ['PATH']}")


def test_update_prints_what_moved(
    project: Project,
    tmp_path: Path,
    monkeypatch: pytest.MonkeyPatch,
    capsys: pytest.CaptureFixture[str],
) -> None:
    repo = project()
    newer = '[[package]]\nname = "ruff"\nversion = "2"\n'
    fake_uv(tmp_path, monkeypatch, f"cat > uv.lock <<'EOF'\nversion = 1\n{newer}EOF")
    assert neat.update(repo, [*repo.members.values()], ["ruff"]) == 0
    assert ".: ruff 1 -> 2\n" in capsys.readouterr().out


def test_entering_through_uv_syncs_once(
    project: Project,
    tmp_path: Path,
    monkeypatch: pytest.MonkeyPatch,
    capsys: pytest.CaptureFixture[str],
) -> None:
    project()
    fake_uv(tmp_path, monkeypatch, f"mkdir -p .venv/bin; echo synced >> {tmp_path}/synced")
    for _ in range(2):
        assert neat.main(["enter", "."]) == 0
    assert (tmp_path / "synced").read_text(encoding="utf-8") == "synced\n"
    assert "this shell comes from uv" in capsys.readouterr().out


def test_a_failed_sync_leaves_no_half_environment(
    project: Project,
    tmp_path: Path,
    monkeypatch: pytest.MonkeyPatch,
    capsys: pytest.CaptureFixture[str],
) -> None:
    project()
    fake_uv(tmp_path, monkeypatch, "echo no route to host >&2; exit 1")
    neat.main(["enter", "."])
    out = capsys.readouterr().out
    assert "no route to host" in out
    assert "export" not in out


@pytest.mark.parametrize("kind", neat.KINDS)
def test_new_starts_a_project_that_is_wired(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch, kind: str
) -> None:
    fake_uv(tmp_path, monkeypatch, "echo 'version = 1' > uv.lock")
    monkeypatch.chdir(tmp_path)
    assert neat.main(["new", kind, "sea-shell"]) == 0
    monkeypatch.chdir(tmp_path / "sea-shell")
    repo = neat.load()
    assert repo.members["."].kind == kind
    assert neat.drift(repo) == []
    assert repo.members["."].scripts == ([] if kind == "library" else ["sea-shell"])


def test_new_adds_a_member(
    project: Project, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    root = project().root
    (root / "one").mkdir()
    (root / "one/pyproject.toml").write_text(PYPROJECT, encoding="utf-8")
    project("[members.one]\n")
    monkeypatch.delenv("NEAT_NIX")
    fake_uv(tmp_path, monkeypatch, "echo 'version = 1' > uv.lock")
    assert neat.main(["new", "library", "packages/two"]) == 0
    monkeypatch.chdir(root)
    assert neat.load().members["packages/two"].title == "two"
    assert (root / "packages/two/.envrc").exists()


def test_the_environment_of_nix_imports_the_working_tree(project: Project, tmp_path: Path) -> None:
    repo = project()
    row: neat.Toml = {
        "environment": sys.prefix,
        "python": sys.base_prefix + "/bin/python3",
        "locals": ["."],
    }
    repo.nix = {"members": {".": row}}
    member = repo.members["."]
    place = neat.live_environment(repo, member, row)
    assert neat.live_environment(repo, member, row) == place
    told = subprocess.run(
        [place / "bin/python", "-c", "import half, pytest; print(half.__file__)"],
        cwd=tmp_path,
        env={},
        check=True,
        capture_output=True,
        encoding="utf-8",
    )
    assert told.stdout.strip() == str(repo.root / "src/half/__init__.py")
    assert neat.step(repo, member, "cover").state == "ok"
    for name in ("python", "python3"):
        (place / "bin" / name).unlink()
    assert neat.live_environment(repo, member, row) == place
    assert (place / "bin/python").exists()
    row["locals"] = []
    assert neat.live_environment(repo, member, row) != place
    assert not place.exists()


def test_a_built_command_starts_from_anywhere(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    built = tmp_path / "bin"
    built.mkdir()
    for name in ("tick", "tock"):
        (built / name).touch()
    rows = {"jobs/tick": {"run": str(built), "start": "tick"}, "lib": {}}
    started: list[list[str]] = []

    def execute(_file: str, argv: list[str], _env: dict[str, str]) -> None:
        started.append(argv)
        raise SystemExit(0)

    monkeypatch.setattr("os.execvpe", execute)
    for args in ([], ["jobs/tick", "tock", "--", "1"]):
        with pytest.raises(SystemExit):
            neat.run_built({"members": rows}, args)
    assert started == [[f"{built}/tick"], [f"{built}/tock", "--", "1"]]
    with pytest.raises(neat.Refusal, match="say which: tick, tock"):
        neat.run_built({"members": {"a": {"run": str(built)}}}, ["nothing"])


def test_the_rules_of_the_directory_above_count(project: Project) -> None:
    repo = project(pyproject='[tool.ruff.lint]\nselect = ["F"]\n')
    (repo.root / "inner").mkdir()
    (repo.root / "inner/pyproject.toml").write_text(PYPROJECT, encoding="utf-8")
    inner = neat.member_of(repo.root, "inner", {})
    assert neat.ruff_settings(inner) == {"lint": {"select": ["F"]}}


def test_fix_diff_reads_the_rules_above(
    project: Project, capsys: pytest.CaptureFixture[str]
) -> None:
    narrow = "[tool.ruff]\nline-length = 60\n"
    root = project(pyproject=narrow, inner__a=LONG).root
    (root / "inner/pyproject.toml").write_text(PYPROJECT, encoding="utf-8")
    lock = (root / "uv.lock").read_text(encoding="utf-8")
    (root / "inner/uv.lock").write_text(lock, encoding="utf-8")
    project("[members.inner]\n", pyproject=narrow, inner__a=LONG)
    assert neat.main(["fix", "--diff"]) == 0
    assert "fix would change 1 files" in capsys.readouterr().out


def test_run_starts_the_command(project: Project, monkeypatch: pytest.MonkeyPatch) -> None:
    repo = project('[members."."]\nkind = "tool"\nrun = { start = "half" }\n')
    started: list[list[str]] = []

    def execute(_file: str, argv: list[str], _env: dict[str, str]) -> None:
        started.append(argv)
        raise SystemExit(0)

    monkeypatch.setattr("os.execvpe", execute)
    for args in ([], ["start", "--port", "1"]):
        with pytest.raises(SystemExit):
            neat.run_command(repo, repo.members["."], list(args))
    assert started == [
        [f"{BIN}/python", "-m", "half"],
        [f"{BIN}/python", "-m", "half", "--port", "1"],
    ]


PARTS = """[members."."]
kind = "tool"
run = { state = "half" }

[verbs.alive]
help = "how each part is"
member = "."
command = "state"

[new.parts.loop]
help = "a background loop"
from = "parts/loop"
"""


def with_parts(project: Project, config: str = PARTS) -> neat.Repo:
    repo = project(config)
    held = repo.root / "parts/loop"
    (held / "src/loops").mkdir(parents=True)
    (held / "src/loops/@module@.py").write_text('NAME = "@name@"\nclass @Name@: ...\n')
    (held / "tests").mkdir()
    (held / "tests/test_@module@.py").write_text("from loops import @module@\n")
    return repo


def test_a_part_of_the_repository_is_written_with_its_test(
    project: Project, capsys: pytest.CaptureFixture[str]
) -> None:
    repo = with_parts(project)
    assert neat.main(["new", "loop", "Catch_up"]) == 0
    made = repo.root / "src/loops/catch_up.py"
    assert made.read_text() == 'NAME = "catch-up"\nclass CatchUp: ...\n'
    assert (repo.root / "tests/test_catch_up.py").read_text() == "from loops import catch_up\n"
    assert "wrote src/loops/catch_up.py" in capsys.readouterr().out
    (repo.root / "tests/test_catch_up.py").unlink()
    made.write_text("mine\n")
    with pytest.raises(neat.Refusal, match="nothing was written"):
        neat.main(["new", "loop", "catch-up"])
    assert made.read_text() == "mine\n" and not (repo.root / "tests/test_catch_up.py").exists()
    for args in (["loop"], ["lop", "x"], []):
        with pytest.raises(neat.Refusal, match=r"loop .*a background loop"):
            neat.main(["new", *args])
    with pytest.raises(neat.Refusal, match="letters, digits"):
        neat.main(["new", "loop", "../out"])


def test_make_takes_the_words_after_new(project: Project, tmp_path: Path) -> None:
    repo = with_parts(project)
    neat.wire(repo, [])
    say = f"NEAT=echo {tmp_path.name}"
    for words, told in (
        (["new", "loop", "check"], "new loop check"),
        (["new", "ARGS=loop x"], "new loop x"),
        (["alive", "ARGS=--json"], "alive --json"),
        (["check"], "check"),
    ):
        done = subprocess.run(
            ["make", "--no-print-directory", *words, say],
            cwd=repo.root,
            capture_output=True,
            encoding="utf-8",
            check=True,
        )
        assert done.stdout.split() == [tmp_path.name, *told.split()], done.stderr


def test_a_verb_of_the_repository_runs_its_command(
    project: Project, monkeypatch: pytest.MonkeyPatch, capsys: pytest.CaptureFixture[str]
) -> None:
    with_parts(project)
    started: list[list[str]] = []

    def execute(_file: str, argv: list[str], _env: dict[str, str]) -> None:
        started.append(argv)
        raise SystemExit(0)

    monkeypatch.setattr("os.execvpe", execute)
    with pytest.raises(SystemExit):
        neat.main(["alive", "--json"])
    assert started == [[f"{BIN}/python", "-m", "half", "--json"]]
    assert neat.main(["help"]) == 0
    told = capsys.readouterr().out
    assert "how each part is" in told and "new loop <name>: a background loop" in told


@pytest.mark.parametrize(
    "change, says",
    [
        (("[verbs.alive]", "[verbs.check]"), "neat has this verb itself"),
        (('member = "."', 'member = "x"'), "unknown x"),
        (('command = "state"', 'command = "stat"'), "unknown stat; it takes state"),
        (('command = "state"', ""), "lacks command"),
        (("[new.parts.loop]", "[new.parts.tool]"), "neat has this kind itself"),
        (('from = "parts/loop"', ""), "needs help and from"),
        (("[new.parts.loop]", "[new.part.loop]"), "unknown part"),
    ],
)
def test_a_wrong_row_of_the_repository_is_refused(
    project: Project, change: tuple[str, str], says: str
) -> None:
    with pytest.raises(neat.Refusal, match=says):
        with_parts(project, PARTS.replace(*change))


def test_a_gate_that_cannot_start_is_red_and_the_others_run(
    project: Project, capsys: pytest.CaptureFixture[str], monkeypatch: pytest.MonkeyPatch
) -> None:
    repo = project()

    def broken(run: neat.Run, member: neat.Member, args: object) -> tuple[int, str]:
        raise subprocess.CalledProcessError(2, ["uv", "run"], stderr="error: no space left\n")

    monkeypatch.setitem(neat.GATE, "types", broken)
    assert "no space left" in said_no(repo, "types")
    assert neat.check(repo, [repo.members["."]], ["--only", "types,test"]) == 1
    assert "1 of 2 say no" in capsys.readouterr().out

    def absent(run: neat.Run, member: neat.Member, args: object) -> tuple[int, str]:
        raise FileNotFoundError(2, "No such file or directory", "pyright")

    monkeypatch.setitem(neat.GATE, "types", absent)
    assert "pyright" in said_no(repo, "types")


def test_fix_diff_shows_only_the_files_that_are_named(
    project: Project, capsys: pytest.CaptureFixture[str]
) -> None:
    repo = project(src__half__one="x = {  }\n", src__half__two="y = {  }\n")
    member = repo.members["."]
    neat.fix(neat.Run(repo), member, ["src/half/one.py", "--diff"])
    shown = capsys.readouterr().out
    assert "one.py" in shown and "two.py" not in shown and "would change 1 files" in shown
    neat.fix(neat.Run(repo), member, ["--diff"])
    assert "would change 2 files" in capsys.readouterr().out


@pytest.mark.parametrize("installed", [True, False])
def test_taking_the_hooks_out_leaves_a_path_that_is_not_ours(
    project: Project, installed: bool
) -> None:
    repo = project()
    git(repo.root, "init", "--quiet")
    if installed:
        git(repo.root, "config", "core.hooksPath", "before")
        neat.hooks(repo, [])
    git(repo.root, "config", "core.hooksPath", "mine")
    neat.hooks(repo, ["--remove"])
    assert git(repo.root, "config", "--get", "core.hooksPath").strip() == "mine"
    assert not (repo.root / ".git" / "neat-hooks").exists()


def test_a_borrowed_environment_is_watched_where_it_is(
    project: Project,
    tmp_path: Path,
    monkeypatch: pytest.MonkeyPatch,
    capsys: pytest.CaptureFixture[str],
) -> None:
    rows = '[members.app]\n[members."lib/one"]\nkind = "library"\nenv = "app"\n'
    root = project().root
    for name in ("app", "lib/one"):
        (root / name).mkdir(parents=True, exist_ok=True)
        (root / name / "pyproject.toml").write_text(PYPROJECT, encoding="utf-8")
    (root / "app/uv.lock").write_text("version = 1\n", encoding="utf-8")
    repo = project(rows)
    monkeypatch.chdir(repo.root / "lib/one")
    fake_uv(tmp_path, monkeypatch, "exit $NEAT_TEST_SAYS")
    for code in ("1", "0"):
        monkeypatch.setenv("NEAT_TEST_SAYS", code)
        neat.enter(repo, ["lib/one"])
        told = [x for x in capsys.readouterr().out.splitlines() if x.startswith("watch_file")]
        assert told == [f"watch_file {repo.root}/app/pyproject.toml {repo.root}/app/uv.lock"]


def test_two_shells_that_load_at_once_do_not_share_a_file() -> None:
    text = str(neat.table(neat.TEMPLATES, "wired")["tools/neat/envrc"])
    assert "$ready.new" not in text and 'mktemp "$ready.XXXXXX"' in text


def test_the_program_says_the_python_that_it_needs() -> None:
    head = (neat.HERE / "neat.py").read_text(encoding="utf-8").splitlines()[:5]
    assert '# requires-python = ">=3.12"' in head


def test_the_readme_of_a_new_project_names_nix_only_with_a_flake(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    fake_uv(tmp_path, monkeypatch, "exit 0")
    monkeypatch.chdir(tmp_path)
    neat.main(["new", "library", "alone"])
    text = (tmp_path / "alone/README.md").read_text(encoding="utf-8")
    assert "make check" in text and not (tmp_path / "alone/flake.nix").exists()
    assert "nix" not in text.lower() and "|---|---|\n" in text


@pytest.mark.parametrize("word", ["import", "Class", "async", "not"])
def test_a_word_that_python_keeps_is_no_name(
    project: Project, tmp_path: Path, monkeypatch: pytest.MonkeyPatch, word: str
) -> None:
    repo = with_parts(project)
    before = sorted(repo.root.rglob("*"))
    with pytest.raises(neat.Refusal, match="Python keeps this word"):
        neat.main(["new", "loop", word])
    assert sorted(repo.root.rglob("*")) == before
    monkeypatch.chdir(tmp_path)
    with pytest.raises(neat.Refusal, match="Python keeps this word"):
        neat.main(["new", "library", word])
    assert not (tmp_path / word).exists()


def test_a_name_with_a_word_that_python_keeps_in_it_is_one(project: Project) -> None:
    repo = with_parts(project)
    assert neat.main(["new", "loop", "import-alerts"]) == 0
    assert (repo.root / "src/loops/import_alerts.py").exists()


def test_a_fault_in_the_parts_is_said_and_not_hidden(project: Project) -> None:
    repo = with_parts(project)
    (repo.root / "neat.toml").write_text('[new.parts.loop]\nhelp = "a background loop"\n')
    before = sorted(repo.root.rglob("*"))
    for args in (["loop", "say-hello"], ["library", "say-hello"]):
        with pytest.raises(neat.Refusal, match=r"new\.parts\.loop.*from"):
            neat.main(["new", *args])
    assert sorted(repo.root.rglob("*")) == before


def test_a_verb_passes_over_a_member_that_switched_it_off(
    project: Project, monkeypatch: pytest.MonkeyPatch, capsys: pytest.CaptureFixture[str]
) -> None:
    """`two` has no pyright at all, so without this the verb is red whatever anybody does."""
    with_two(project, '[members.one]\n[members.two]\noff = ["types"]\n')
    asked: list[str] = []

    def types(run: neat.Run, member: neat.Member, args: object) -> tuple[int, str]:
        asked.append(member.name)
        return (0, "") if member.name == "one" else (1, "")

    monkeypatch.setitem(neat.GATE, "types", types)
    assert neat.main(["types"]) == 0 and asked == ["one"]
    assert capsys.readouterr().out == "off  two types: switched off in neat.toml\n"
    assert neat.main(["types", "two"]) == 1 and asked == ["one", "two"]
    assert capsys.readouterr().out == ""


def test_a_verb_that_every_member_switched_off_is_no_failure(
    project: Project, capsys: pytest.CaptureFixture[str]
) -> None:
    off = 'off = ["types"]\n'
    with_two(project, f"[members.one]\n{off}[members.two]\n{off}")
    assert neat.main(["types"]) == 0
    assert capsys.readouterr().out.count("switched off in neat.toml") == 2
