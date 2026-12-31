# /// script
# requires-python = ">=3.12"
# dependencies = []
# ///
import difflib
import hashlib
import json
import keyword
import os
import re
import shlex
import shutil
import subprocess
import sys
import tempfile
import time
import tomllib
from collections.abc import Callable, Generator, Iterable, Iterator, Sequence
from contextlib import contextmanager
from dataclasses import dataclass, field
from pathlib import Path
from typing import NoReturn, cast

HERE = Path(__file__).resolve().parent
VENDORED = Path("tools/neat")
PROGRAM = ("neat.py", "table.toml", "templates.toml")
KINDS = ("library", "tool", "service")
SKIPPED = (".git", ".venv", ".direnv", "node_modules", "__pycache__", ".*_cache", "result*")
CLIENT_HOOKS = (
    *("applypatch-msg", "pre-applypatch", "post-applypatch", "pre-commit", "pre-merge-commit"),
    *("prepare-commit-msg", "commit-msg", "post-commit", "pre-rebase", "post-checkout"),
    *("post-merge", "pre-push", "post-rewrite", "pre-auto-gc"),
)

type Toml = dict[str, object]

NAME = r"[a-z][a-z0-9-]*[a-z0-9]"


class Refusal(Exception):
    pass


class NoRepository(Refusal):
    """There is none here. A repository with a fault in its settings is another refusal."""


def table(value: object, *path: str) -> Toml:
    for key in path:
        value = cast("Toml", value).get(key) if isinstance(value, dict) else None
    return cast("Toml", value) if isinstance(value, dict) else {}


def words(value: object) -> list[str]:
    return [str(v) for v in cast("list[object]", value)] if isinstance(value, list) else []


def read_toml(path: Path) -> Toml:
    try:
        return tomllib.loads(path.read_text(encoding="utf-8"))
    except FileNotFoundError:
        return {}
    except tomllib.TOMLDecodeError as wrong:
        raise Refusal(f"{path}: {wrong}") from wrong


def toml(value: object) -> str:
    if isinstance(value, dict):
        inside = (f"{json.dumps(k)} = {toml(v)}" for k, v in cast("Toml", value).items())
        return f"{{{', '.join(inside)}}}"
    return json.dumps(value)


def said(settings: Toml, path: Sequence[str]) -> bool:
    return path[-1] in table(settings, *path[:-1])


def leaves(tree: Toml, *path: str) -> Iterator[tuple[tuple[str, ...], object]]:
    for key, value in tree.items():
        if isinstance(value, dict) and key != "per-file-ignores":
            yield from leaves(cast("Toml", value), *path, key)
        else:
            yield (*path, key), value


TABLE = read_toml(HERE / "table.toml")
TEMPLATES = read_toml(HERE / "templates.toml")


@dataclass(frozen=True)
class Verb:
    name: str
    help: str
    gate: bool
    whole: bool
    of_the_lock: bool
    tool: str | None
    instead_of: str | None


def read_verbs() -> dict[str, Verb]:
    found: dict[str, Verb] = {}
    for name in table(TABLE, "verbs"):
        row = table(TABLE, "verbs", name)
        tool, instead = row.get("tool"), row.get("instead_of")
        found[name] = Verb(
            name,
            str(row["help"]),
            gate=bool(row.get("gate")),
            whole=bool(row.get("whole")),
            of_the_lock=bool(row.get("of_the_lock")),
            tool=str(tool) if tool else None,
            instead_of=str(instead) if instead else None,
        )
    return found


VERBS = read_verbs()
GATES = [verb.name for verb in VERBS.values() if verb.gate]


@dataclass(frozen=True)
class OwnVerb:
    name: str
    help: str
    member: str
    command: str


@dataclass(frozen=True)
class Part:
    name: str
    help: str
    source: Path


def own_verbs(config: Toml) -> dict[str, OwnVerb]:
    found: dict[str, OwnVerb] = {}
    rows = table(config, "verbs")
    for name in rows:
        where = f"neat.toml, verbs.{name}"
        row = table(rows, name)
        choice(where, row, ("help", "member", "command"))
        if name in {*VERBS, *INNER}:
            raise Refusal(f"{where}: neat has this verb itself; give yours another name")
        if not re.fullmatch(NAME, name):
            raise Refusal(f"{where}: a name is letters, digits and dashes")
        missing = [key for key in ("help", "member", "command") if not row.get(key)]
        if missing:
            raise Refusal(f"{where}: lacks {', '.join(missing)}")
        member = str(row["member"])
        choice(f"{where}, member", [member], table(config, "members"))
        choice(f"{where}, command", [str(row["command"])], table(config, "members", member, "run"))
        found[name] = OwnVerb(name, str(row["help"]), member, str(row["command"]))
    return found


def own_parts(config: Toml) -> dict[str, Part]:
    found: dict[str, Part] = {}
    rows = table(config, "new", "parts")
    for name in rows:
        where = f"neat.toml, new.parts.{name}"
        row = table(rows, name)
        choice(where, row, ("help", "from"))
        if name in KINDS:
            raise Refusal(f"{where}: neat has this kind itself; give yours another name")
        if not row.get("help") or not row.get("from"):
            raise Refusal(f"{where}: needs help and from, the directory of its files")
        found[name] = Part(name, str(row["help"]), Path(str(row["from"])))
    return found


def python_packages(member: Path) -> list[str]:
    src = member / "src"
    if (src / "__init__.py").exists() or not src.is_dir():
        return []
    return sorted(p.name for p in src.iterdir() if p.is_dir() and any(p.glob("*.py")))


@dataclass(frozen=True)
class Member:
    name: str
    path: Path
    home: Path
    kind: str
    floor: float
    off: frozenset[str]
    ours: frozenset[str]
    commands: dict[str, str]
    quick: list[str]
    programs: list[str]
    pyproject: Toml
    locked: dict[str, str]

    @property
    def title(self) -> str:
        return str(table(self.pyproject, "project").get("name", self.name))

    @property
    def scripts(self) -> list[str]:
        return list(table(self.pyproject, "project", "scripts"))

    @property
    def borrows(self) -> bool:
        return self.home != self.path

    @property
    def gates(self) -> list[str]:
        on = [g for g in GATES if g not in self.off and not (self.borrows and VERBS[g].of_the_lock)]
        replaced = {VERBS[g].instead_of for g in on}
        return [g for g in on if g not in replaced]


def lock_of(path: Path, root: Path) -> Path:
    return next(
        (
            p / "uv.lock"
            for p in (path, *path.parents)
            if p.is_relative_to(root) and (p / "uv.lock").exists()
        ),
        path / "uv.lock",
    )


def locked_versions(lock: Path) -> dict[str, str]:
    packages = cast("list[Toml]", read_toml(lock).get("package", []))
    return {str(p["name"]): str(p.get("version", "")) for p in packages}


def choice(where: str, given: Iterable[str], known: Iterable[str]) -> frozenset[str]:
    wrong = sorted(set(given) - set(known))
    if wrong:
        raise Refusal(f"{where}: unknown {', '.join(wrong)}; it takes {', '.join(known)}")
    return frozenset(given)


def member_of(root: Path, name: str, row: Toml) -> Member:
    path = (root / name).resolve()
    home = (root / str(row.get("env", name))).resolve()
    where = f"neat.toml, members.{name}"
    choice(
        where,
        row,
        ("kind", "floor", "off", "defaults", "run", "quick", "reads", "python", "tools", "env"),
    )
    pyproject = read_toml(path / "pyproject.toml")
    if "project" not in pyproject:
        raise Refusal(f"{path}/pyproject.toml has no [project] table")
    tools = ("ruff", "pyright", "pytest")
    kind = str(row.get("kind") or ("tool" if table(pyproject, "project", "scripts") else "library"))
    choice(where, [kind], KINDS)
    floor = row.get("floor") or table(pyproject, "tool", "coverage", "report").get("fail_under")
    return Member(
        name=name,
        path=path,
        home=home,
        kind=kind,
        floor=float(str(floor or TABLE["floor"])),
        off=choice(where, words(row.get("off")), GATES),
        ours=choice(where, words(row.get("defaults", list(tools))), tools),
        commands={k: str(v) for k, v in table(row, "run").items()},
        quick=words(row.get("quick", table(TABLE, "quick")["pytest"])),
        programs=list(table(row, "tools")),
        pyproject=pyproject,
        locked=locked_versions(lock_of(home, root)),
    )


@dataclass
class Repo:
    root: Path
    config: Toml
    nix: Toml
    members: dict[str, Member] = field(default_factory=dict[str, Member])

    def program(self, name: str) -> str:
        return str(self.nix.get(name) or name)

    @property
    def keeps(self) -> list[str]:
        return words(table(self.config, "wire").get("keep"))


def find_root(start: Path) -> Path:
    above = (start, *start.parents)
    marked = [p for p in above if (p / "neat.toml").exists()]
    projects = [p for p in above if (p / "pyproject.toml").exists()]
    if marked or projects:
        return (marked or projects)[0]
    raise NoRepository(f"{start}: no neat.toml and no pyproject.toml here or above")


def load() -> Repo:
    told = os.environ.get("NEAT_NIX")
    nix = cast("Toml", json.loads(Path(told).read_text(encoding="utf-8"))) if told else {}
    here = Path.cwd().resolve()
    root = Path(os.environ["NEAT_ROOT"]).resolve() if "NEAT_ROOT" in os.environ else find_root(here)
    config = table(nix, "config") or read_toml(root / "neat.toml")
    choice("neat.toml", config, ("members", "wire", "new", "hooks", "verbs"))
    choice("neat.toml, new", table(config, "new"), ("substrate", "entry", "parts"))
    own_verbs(config)
    own_parts(config)
    repo = Repo(root, config, nix)
    rows = table(config, "members") or {".": {}}
    repo.members = {name: member_of(root, name, table(rows, name)) for name in rows}
    return repo


@dataclass(frozen=True)
class Step:
    member: str
    verb: str
    state: str
    detail: str
    seconds: float
    log: str


@dataclass
class Run:
    repo: Repo
    captured: bool = False
    log: list[str] = field(default_factory=list[str])

    def environment(self, member: Member) -> dict[str, str]:
        env = {
            k: v
            for k, v in os.environ.items()
            if k not in ("VIRTUAL_ENV", "PYTHONPATH", "PYTHONHOME")
        }
        env["PYRIGHT_PYTHON_IGNORE_WARNINGS"] = "1"
        if self.captured:
            env["NO_COLOR"] = "1"
        if self.repo.nix:
            row = table(self.repo.nix, "members", member.name)
            env["REPO_ROOT"] = str(self.repo.root)
            env["PATH"] = os.pathsep.join([*self.bins(member), env.get("PATH", "")])
            if "python" in row:
                env |= {"UV_PYTHON": str(row["python"]), "UV_PYTHON_DOWNLOADS": "never"}
        return env

    def bins(self, member: Member) -> list[str]:
        row = table(self.repo.nix, "members", member.name)
        built = (
            [str(live_environment(self.repo, member, row) / "bin")] if "environment" in row else []
        )
        return [*built, *words(row.get("bins"))]

    def pytest_flags(self, member: Member) -> list[str]:
        told = table(self.repo.nix, "members", member.name).get("pytestArgs")
        return [*pytest_defaults(member)[0], *words(told)]

    def tell_missing(self, member: Member) -> None:
        path = self.environment(member).get("PATH")
        missing = [p for p in member.programs if not shutil.which(p, path=path)]
        if missing:
            self.say(f"{member.name}: the tests start {', '.join(missing)}, not found on PATH")

    def say(self, words: str) -> None:
        if self.captured:
            self.log.append(words)
        else:
            print(words, flush=True)

    def call(self, member: Member, argv: Sequence[str], cwd: Path | None = None) -> tuple[int, str]:
        env = self.environment(member)
        if not self.captured:
            return subprocess.run(argv, cwd=cwd or member.path, env=env, check=False).returncode, ""
        done = subprocess.run(
            argv,
            cwd=cwd or member.path,
            env=env,
            check=False,
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT,
            encoding="utf-8",
            errors="replace",
        )
        plain = re.sub(r"\x1b\[[0-9;]*m", "", done.stdout)
        self.log.append(plain)
        return done.returncode, plain

    def inside(self, member: Member, tool: str) -> list[str]:
        if not self.repo.nix:
            return ["uv", "run", "--quiet", "--frozen", "--project", str(member.home), tool]
        bins = self.bins(member)
        if not bins:
            raise Refusal(
                f"this shell holds no environment of {member.name}; use its own: nix develop .#{shell_name(member.name)}"
            )
        return [f"{bins[0]}/{tool}"]

    def tool(self, member: Member, verb: str) -> list[str]:
        needed = VERBS[verb].tool
        if needed and needed not in member.locked:
            raise Refusal(
                f"{member.name}: uv.lock holds no {needed}. Run `uv add --dev {needed}` there, "
                f"or say off = [{json.dumps(verb)}] under [members.{json.dumps(member.name)}] of neat.toml"
            )
        return self.inside(member, "pytest" if needed == "pytest-cov" else needed or verb)


def live_environment(repo: Repo, member: Member, row: Toml) -> Path:
    base = str(row["environment"])
    sources = [(repo.root / local).resolve() for local in words(row.get("locals"))]
    roots = [s / "src" if (s / "src").is_dir() else s for s in sources]
    known = hashlib.sha256("\n".join([base, *map(str, roots)]).encode()).hexdigest()[:16]
    label = f"nix-{shell_name(member.name)}-"
    place = repo.root / ".direnv" / "neat" / f"{label}{known}"
    if (place / "bin/python").exists():
        return place
    shutil.rmtree(place, ignore_errors=True)
    place.parent.mkdir(parents=True, exist_ok=True)
    stale = [p for p in place.parent.iterdir() if re.fullmatch(f"{label}[0-9a-f]{{16}}", p.name)]
    fresh = Path(tempfile.mkdtemp(prefix=f".{label}", dir=place.parent))
    subprocess.run([str(row["python"]), "-m", "venv", "--without-pip", str(fresh)], check=True)
    packages = next(fresh.glob("lib/python3*/site-packages"))
    held = next(Path(base).glob("lib/python3*/site-packages"))
    lines = [*map(str, roots), f"import site; site.addsitedir({str(held)!r})"]
    (packages / "neat.pth").write_text("\n".join(lines) + "\n", encoding="utf-8")
    for script in (Path(base) / "bin").iterdir():
        mine = fresh / "bin" / script.name
        if mine.exists() or script.name.startswith(("python", "activate")):
            continue
        body = script.read_bytes()
        first, _, rest = body.partition(b"\n")
        if first.startswith(b"#!") and b"/python" in first:
            mine.write_bytes(f"#!{place}/bin/python\n".encode() + rest)
            mine.chmod(0o755)
        else:
            mine.symlink_to(script)
    try:
        fresh.rename(place)
    except OSError:
        shutil.rmtree(fresh)
    for old in stale:
        shutil.rmtree(old, ignore_errors=True)
    return place


def shell_name(member: str) -> str:
    return "default" if member == "." else member.replace("/", "-")


def without_us(member: Member) -> list[str]:
    return ["--extend-exclude", str(VENDORED)] if (member.path / VENDORED).is_dir() else []


def ruff_settings(member: Member) -> Toml:
    for above in (member.path, *member.path.parents):
        for name in (".ruff.toml", "ruff.toml"):
            if (above / name).exists():
                return read_toml(above / name)
        held = table(read_toml(above / "pyproject.toml"), "tool")
        if "ruff" in held:
            return table(held, "ruff")
    return {}


def ruff_defaults(member: Member) -> tuple[list[str], list[str]]:
    if "ruff" not in member.ours:
        return [], ["ruff settings, none of ours"]
    own = ruff_settings(member)
    wanted = dict(leaves(table(TABLE, "defaults", "ruff")))
    if member.kind == "library":
        more = words(table(TABLE, "defaults", "library")["select"])
        wanted["lint", "select"] = [*words(wanted["lint", "select"]), *more]
    kept = [
        path for path in wanted if said(own, path) or (path[0] == "lint" and said(own, path[1:]))
    ]
    rules = {
        path[-1]: value for path, value in wanted.items() if path[0] == "lint" and path not in kept
    }
    flags = [
        part
        for path, value in wanted.items()
        if path[0] != "lint" and path not in kept
        for part in ("--config", f"{path[0]} = {toml(value)}")
    ]
    flags += ["--config", f"lint = {toml(rules)}"] if rules else []
    return flags, [f"ruff {'.'.join(path)}" for path in kept]


def pytest_defaults(member: Member) -> tuple[list[str], list[str]]:
    if "pytest" not in member.ours:
        return [], ["pytest settings, none of ours"]
    own = table(member.pyproject, "tool", "pytest", "ini_options") | table(
        member.pyproject, "tool", "pytest"
    )
    wanted = table(TABLE, "defaults", "pytest")
    kept: list[str] = []
    flags: list[str] = []
    for key, speaks in (("strict", "strict_markers"), ("filterwarnings", "filterwarnings")):
        if speaks in own:
            kept.append(f"pytest {speaks}")
        else:
            flags += words(wanted[key])
    return flags, kept


def pyright_defaults(member: Member, told: Toml | None = None) -> tuple[Toml, list[str]]:
    own = {
        k: v
        for k, v in table(member.pyproject, "tool", "pyright").items()
        if k not in ("venv", "venvPath")
    }
    wanted = table(TABLE, "defaults", "pyright") if "pyright" in member.ours else {}
    mode = {"typeCheckingMode": told["pyrightMode"]} if told and "pyrightMode" in told else {}
    kept = [f"pyright {k}" for k in wanted if k in own and own[k] != wanted[k]]
    if "pyright" not in member.ours:
        kept = ["pyright settings, none of ours"]
    merged = {**wanted, **own, **mode}
    if without_us(member):
        usual = ["**/node_modules", "**/__pycache__", "**/.*"]
        merged["exclude"] = [*(words(own.get("exclude")) or usual), str(VENDORED)]
    return merged, kept


def replaced(member: Member) -> list[str]:
    kept = ruff_defaults(member)[1]
    if "types" not in member.off:
        kept += pyright_defaults(member)[1]
    return kept + pytest_defaults(member)[1]


def fmt(run: Run, member: Member, args: Sequence[str]) -> tuple[int, str]:
    rest = [a for a in args if a != "--check"]
    asked = ["--check", "--diff"] if len(rest) != len(args) else []
    flags = [f for f in pairs(ruff_defaults(member)[0]) if not f[1].startswith("lint = ")]
    code, out = run.call(
        member,
        [
            *run.tool(member, "fmt"),
            "format",
            *flat(flags),
            *without_us(member),
            *asked,
            *(rest or ["."]),
        ],
    )
    return code, last(out, r"\d+ files? .*formatted")


def pairs(flags: Sequence[str]) -> list[tuple[str, str]]:
    return list(zip(flags[::2], flags[1::2], strict=True))


def flat(flags: Iterable[tuple[str, str]]) -> list[str]:
    return [part for pair in flags for part in pair]


def last(out: str, pattern: str) -> str:
    found = [line.strip(" =") for line in out.splitlines() if re.search(pattern, line)]
    return found[-1] if found else ""


def lint(run: Run, member: Member, args: Sequence[str]) -> tuple[int, str]:
    code, out = run.call(
        member,
        [
            *run.tool(member, "lint"),
            "check",
            *ruff_defaults(member)[0],
            *without_us(member),
            *(args or ["."]),
        ],
    )
    return code, last(out, r"All checks passed|Found \d+ error")


@contextmanager
def pyright_config(member: Member, told: Toml) -> Generator[Path]:
    if (member.path / "pyrightconfig.json").exists():
        raise Refusal(
            f"{member.name}: move pyrightconfig.json into [tool.pyright] of pyproject.toml"
        )
    handle, name = tempfile.mkstemp(prefix=".neat-pyright-", suffix=".json", dir=member.path)
    try:
        with os.fdopen(handle, "w", encoding="utf-8") as config:
            json.dump(pyright_defaults(member, told)[0], config)
        yield Path(name)
    finally:
        Path(name).unlink()


def types(run: Run, member: Member, args: Sequence[str]) -> tuple[int, str]:
    asked = run.tool(member, "types")
    where = subprocess.run(
        [*run.inside(member, "python"), "-c", "import sys; print(sys.executable)"],
        cwd=member.path,
        env=run.environment(member),
        check=True,
        capture_output=True,
        encoding="utf-8",
    ).stdout.strip()
    with pyright_config(member, table(run.repo.nix, "members", member.name)) as config:
        code, out = run.call(
            member, [*asked, "--stats", "--project", config.name, "--pythonpath", where, *args]
        )
    files = re.search(r"Found (\d+) source files?", out)
    if run.captured and not (files and int(files[1])):
        run.say("pyright read no source file")
        return 1, "read no source file"
    return code, f"{last(out, r'^\d+ errors?')}, {files[1] if files else '?'} files"


def test(run: Run, member: Member, args: Sequence[str]) -> tuple[int, str]:
    run.tell_missing(member)
    code, out = run.call(member, [*run.tool(member, "test"), *run.pytest_flags(member), *args])
    return code, last(out, r"\d+ (passed|failed|error)|no tests ran")


def cover(run: Run, member: Member, args: Sequence[str]) -> tuple[int, str]:
    run.tell_missing(member)
    own = table(member.pyproject, "tool", "coverage", "run")
    measured = ["--cov"]
    if not {"source", "source_pkgs", "source_dirs"} & set(own):
        measured = [f"--cov={name}" for name in python_packages(member.path)] or ["--cov=."]
    code, out = run.call(
        member,
        [
            *run.tool(member, "cover"),
            *run.pytest_flags(member),
            *measured,
            "--cov-report=term",
            f"--cov-fail-under={member.floor:g}",
            *args,
        ],
    )
    total = re.findall(r"^TOTAL.*?([\d.]+)%", out, re.MULTILINE)
    share = f", {total[-1]}% covered, floor {member.floor:g}" if total else ""
    return code, last(out, r"\d+ (passed|failed|error)|no tests ran") + share


def lock(run: Run, member: Member, args: Sequence[str]) -> tuple[int, str]:
    code, _ = run.call(member, [run.repo.program("uv"), "lock", "--check", "--offline", *args])
    if code:
        run.say(f"{member.name}: uv.lock does not agree with pyproject.toml; run: uv lock")
    return code, f"{len(member.locked)} packages"


def unused(run: Run, member: Member, args: Sequence[str]) -> tuple[int, str]:
    first_party = [
        part
        for name in python_packages(member.path)
        if not said(member.pyproject, ("tool", "deptry", "known_first_party"))
        for part in ("--known-first-party", name)
    ]
    code, out = run.call(
        member, [*run.tool(member, "unused"), *without_us(member), *first_party, *(args or ["."])]
    )
    return code, last(out, r"No dependency issues|Found \d+ dependency")


CANARY = """version = 1
[[package]]
name = "jinja2"
version = "2.4.1"
source = { registry = "https://pypi.org/simple" }
"""


def pinned_audit(run: Run, member: Member) -> tuple[int, str]:
    with tempfile.TemporaryDirectory() as scratch:
        for name, text in (("project", None), ("canary", CANARY)):
            (Path(scratch) / name).mkdir()
            held = (
                lock_of(member.path, run.repo.root).read_text(encoding="utf-8")
                if text is None
                else text
            )
            (Path(scratch) / name / "uv.lock").write_text(held, encoding="utf-8")
        found: dict[str, list[Toml]] = {}
        for name in ("canary", "project"):
            done = subprocess.run(
                [run.repo.program("grype"), f"dir:{scratch}/{name}", "-o", "json", "-q"],
                env=os.environ | {k: str(v) for k, v in table(run.repo.nix, "database").items()},
                check=False,
                capture_output=True,
                encoding="utf-8",
            )
            if done.returncode:
                raise Refusal(f"grype did not run: {done.stderr.strip()[-600:]}")
            found[name] = cast("list[Toml]", json.loads(done.stdout)["matches"])
    if not found["canary"]:
        raise Refusal("grype finds nothing in a lock with a known hole, so it proves nothing here")
    rows = {
        f"{table(m, 'artifact')['name']} {table(m, 'artifact')['version']}: "
        f"{table(m, 'vulnerability')['id']} {table(m, 'vulnerability')['severity']}, "
        f"fixed in {', '.join(words(table(m, 'vulnerability', 'fix').get('versions'))) or 'nothing yet'}"
        for m in found["project"]
    }
    for row in sorted(rows):
        run.say(row)
    return int(bool(rows)), f"{len(rows)} known holes, database of {run.repo.nix.get('built', '?')}"


def audit(run: Run, member: Member, args: Sequence[str]) -> tuple[int, str]:
    pinned = (0, "")
    if run.repo.nix.get("grype"):
        pinned = pinned_audit(run, member)
        run.say(f"{member.name}: {pinned[1]}")
    if run.captured:
        return pinned
    code, _ = run.call(member, [run.repo.program("uv"), "audit", "--frozen", *args])
    return max(pinned[0], code), ""


GATE: dict[str, Callable[[Run, Member, Sequence[str]], tuple[int, str]]] = {
    "fmt": fmt,
    "lint": lint,
    "types": types,
    "test": test,
    "cover": cover,
    "lock": lock,
    "unused": unused,
    "audit": audit,
}


def step(repo: Repo, member: Member, gate: str) -> Step:
    began = time.monotonic()
    if gate == "audit" and not repo.nix.get("grype"):
        why = (
            "not asked here: the pinned database comes with `nix run .#check`; `audit` asks today's"
        )
        return Step(member.name, gate, "skip", why, 0.0, "")
    run = Run(repo, captured=True)
    try:
        code, detail = GATE[gate](run, member, ["--check"] if gate == "fmt" else [])
    except Refusal as refusal:
        code, detail = 1, "refused"
        run.say(str(refusal))
    except (subprocess.CalledProcessError, OSError) as broken:
        code, detail = 1, "could not start"
        run.say(f"{broken}\n{getattr(broken, 'stderr', None) or ''}".strip())
    tool = VERBS[gate].tool
    version = f"{tool} {member.locked.get(tool, '?')}" if tool else ""
    state = "RED" if code else "ok"
    told = "; ".join(part for part in (version, detail) if part)
    return Step(member.name, gate, state, told, time.monotonic() - began, "\n".join(run.log))


def wire_step(repo: Repo) -> Step:
    began = time.monotonic()
    wrong = [f"{path}: {why}" for path, why in drift(repo)]
    said_so = "\n".join([*wrong, "run the verb `wire` to write them again"]) if wrong else ""
    state = "RED" if wrong else "ok"
    detail = f"{len(wrong)} files drifted" if wrong else "every generated file is true"
    return Step("", "wire", state, detail, time.monotonic() - began, said_so)


def option(args: list[str], name: str) -> str | None:
    if name not in args:
        return None
    at = args.index(name)
    if at + 1 >= len(args):
        raise Refusal(f"{name} needs a value")
    value = args[at + 1]
    del args[at : at + 2]
    return value


def check(repo: Repo, members: list[Member], args: list[str]) -> int:
    only = option(args, "--only")
    receipt = option(args, "--json")
    if args:
        raise Refusal(f"check takes a member, --only and --json, not {' '.join(args)}")
    asked = choice("--only", only.split(",") if only else GATES, GATES)
    steps: list[Step] = []
    for member in members:
        for line in replaced(member) if not only else []:
            print(f"{member.name}: keeps its own {line}")
        for gate in GATES:
            if VERBS[gate].whole or gate not in asked:
                continue
            if member.borrows and VERBS[gate].of_the_lock:
                continue
            if gate in member.off:
                steps.append(Step(member.name, gate, "off", "switched off in neat.toml", 0.0, ""))
            elif gate in member.gates or only:
                steps.append(report(step(repo, member, gate)))
    if "wire" in asked and all("wire" not in m.off for m in repo.members.values()):
        steps.append(report(wire_step(repo)))
    width = max((len(s.member) for s in steps), default=0)
    print()
    for s in steps:
        print(f"{s.state:4} {s.member:{width}} {s.verb:6} {s.seconds:6.1f}s  {s.detail}")
    red = [s for s in steps if s.state == "RED"]
    print(f"\n{'RED' if red else 'ok'}: {len(red)} of {len(steps)} say no")
    if receipt:
        rows = [
            {"member": s.member, "verb": s.verb, "state": s.state, "detail": s.detail}
            for s in steps
        ]
        Path(receipt).write_text(json.dumps(rows, indent=1) + "\n", encoding="utf-8")
    return int(bool(red))


def report(done: Step) -> Step:
    if done.state == "RED":
        print(f"\n--- {done.member} {done.verb}\n{done.log.strip()}", flush=True)
    else:
        print(f"{done.state} {done.member} {done.verb}", flush=True)
    return done


def python_files(root: Path) -> dict[str, str]:
    return {
        str(p.relative_to(root)): p.read_text(encoding="utf-8") for p in sorted(root.rglob("*.py"))
    }


def ruff_fix(run: Run, member: Member, cwd: Path, files: Sequence[str], told: str) -> int:
    ruff = run.tool(member, "lint")
    flags = ruff_defaults(member)[0]
    kept = ["--force-exclude", *without_us(member), *files]
    first, _ = run.call(member, [*ruff, "check", *flags, "--fix", "--exit-zero", told, *kept], cwd)
    layout = flat(f for f in pairs(flags) if not f[1].startswith("lint = "))
    second, _ = run.call(member, [*ruff, "format", *layout, "--quiet", *kept], cwd)
    return max(first, second)


def fix(run: Run, member: Member, args: Sequence[str]) -> tuple[int, str]:
    files = [arg for arg in args if arg != "--diff"] or ["."]
    if "--diff" not in args:
        return ruff_fix(run, member, member.path, files, "--quiet"), ""
    with tempfile.TemporaryDirectory() as scratch:
        root = run.repo.root
        copy = Path(scratch).resolve() / member.path.relative_to(root)
        shutil.copytree(
            member.path,
            copy,
            ignore=shutil.ignore_patterns(*SKIPPED),
            symlinks=True,
            dirs_exist_ok=True,
        )
        for above in (p for p in member.path.parents if p.is_relative_to(root)):
            for name in ("pyproject.toml", "ruff.toml", ".ruff.toml"):
                if (above / name).exists():
                    shutil.copy(above / name, Path(scratch) / above.relative_to(root) / name)
        before = python_files(copy)
        code = ruff_fix(run, member, copy, files, "--silent")
        after = python_files(copy)
    changed = [name for name in before if before[name] != after[name]]
    for name in changed:
        shown = f"{member.name}/{name}" if member.name != "." else name
        old, new = (text[name].splitlines(keepends=True) for text in (before, after))
        sys.stdout.writelines(difflib.unified_diff(old, new, f"a/{shown}", f"b/{shown}"))
    print(f"{member.name}: fix would change {len(changed)} files")
    return code, ""


def update(repo: Repo, members: list[Member], args: list[str]) -> int:
    asked = [f"--upgrade-package={name}" for name in args] or ["--upgrade"]
    worst = 0
    for member in (m for m in members if not m.borrows):
        code, _ = Run(repo).call(member, [repo.program("uv"), "lock", "--quiet", *asked])
        worst = max(worst, code)
        now = locked_versions(lock_of(member.path, repo.root))
        moved = 0
        for name in sorted(member.locked.keys() | now.keys()):
            old, new = member.locked.get(name, "-"), now.get(name, "-")
            if old != new:
                moved += 1
                print(f"{member.name}: {name} {old} -> {new}")
        print(f"{member.name}: {moved} packages moved")
    return max(worst, wire(repo, []))


def run_command(repo: Repo, member: Member, args: list[str]) -> NoReturn:
    known = {**dict.fromkeys(member.scripts, ""), **member.commands}
    if not known:
        raise Refusal(f"{member.name} has no [project.scripts], and neat.toml names no run")
    if args and args[0] in known:
        name, args = args[0], args[1:]
    elif member.title in known or len(known) == 1:
        name = member.title if member.title in known else next(iter(known))
    else:
        raise Refusal(f"{member.name}: say which: {', '.join(known)}")
    module = known[name]
    begin = Run(repo).inside(member, "python" if module else name)
    if module:
        os.chdir(member.path)
    argv = [*begin, *(["-m", module] if module else []), *args]
    become(argv, Run(repo).environment(member))


def become(argv: list[str], env: dict[str, str]) -> NoReturn:
    if os.name == "posix":
        os.execvpe(argv[0], argv, env)
    raise SystemExit(subprocess.run(argv, env=env, check=False).returncode)


def run_built(nix: Toml, args: list[str]) -> NoReturn:
    rows = table(nix, "members")
    built = {name: str(table(rows, name)["run"]) for name in rows if "run" in table(rows, name)}
    if args and args[0].rstrip("/") in built:
        member, args = args[0].rstrip("/"), args[1:]
    elif len(built) == 1:
        member = next(iter(built))
    else:
        raise Refusal(f"run: say which member: {', '.join(built)}")
    commands = {path.name: str(path) for path in sorted(Path(built[member]).iterdir())}
    if args and args[0] in commands:
        name, args = args[0], args[1:]
    else:
        name = str(table(rows, member).get("start") or "")
    if name not in commands:
        raise Refusal(f"{member}: say which: {', '.join(commands)}")
    become([commands[name], *args], dict(os.environ))


def rendered(repo: Repo) -> dict[str, str]:
    names = [*VERBS, *own_verbs(repo.config)]
    rules = "".join(f"\n{name}:\n\t@$(NEAT) {name} $(ARGS)\n" for name in names)
    wired = table(TEMPLATES, "wired")
    mk = (
        str(wired["tools/neat/neat.mk"])
        .replace("@verbs@", " ".join(names))
        .replace("@rules@", rules.lstrip("\n"))
    )
    files = {str(VENDORED / name): (HERE / name).read_text(encoding="utf-8") for name in PROGRAM}
    files["tools/neat/neat.mk"] = mk
    files["tools/neat/envrc"] = str(wired["tools/neat/envrc"])
    for name in dict.fromkeys([".", *repo.members]):
        up = "." if name == "." else "/".join(".." for _ in Path(name).parts)
        text = str(wired[".envrc"]).replace("@up@", up).replace("@member@", name)
        files[str(Path(name) / ".envrc")] = text
    return {path: text for path, text in files.items() if path not in repo.keeps}


def missing_lines(repo: Repo, path: str) -> list[str]:
    held = repo.root / path
    there = held.read_text(encoding="utf-8").splitlines() if held.exists() else []
    return [line for line in words(table(TEMPLATES, "lines")[path]) if line not in there]


def drift(repo: Repo) -> list[tuple[str, str]]:
    wrong: list[tuple[str, str]] = []
    for path, text in rendered(repo).items():
        held = repo.root / path
        if not held.exists():
            wrong.append((path, "missing"))
        elif held.read_text(encoding="utf-8") != text:
            wrong.append((path, "differs from what the suite writes"))
    for path in table(TEMPLATES, "own"):
        if path not in repo.keeps and not (repo.root / path).exists():
            wrong.append((path, "missing"))
    for path in table(TEMPLATES, "lines"):
        if path not in repo.keeps:
            wrong += [(path, f"lacks the line {line}") for line in missing_lines(repo, path)]
    return wrong


def wire(repo: Repo, args: list[str]) -> int:
    wrong = drift(repo)
    if "--check" in args:
        for path, why in wrong:
            print(f"{path}: {why}")
        return int(bool(wrong))
    own = table(TEMPLATES, "own")
    texts = rendered(repo)
    for path in dict.fromkeys(path for path, _ in wrong):
        held = repo.root / path
        held.parent.mkdir(parents=True, exist_ok=True)
        if path in texts:
            held.write_text(texts[path], encoding="utf-8")
        elif path in own and not held.exists():
            held.write_text(str(own[path]), encoding="utf-8")
        else:
            before = held.read_text(encoding="utf-8") if held.exists() else ""
            gap = "\n" if before and not before.endswith("\n") else ""
            lines = "".join(f"{line}\n" for line in missing_lines(repo, path))
            held.write_text(f"{before}{gap}{lines}", encoding="utf-8")
        print(f"wrote {path}")
    return 0


def name_of(given: str) -> str:
    """The name in one form. It becomes the name of a module, so Python has to take it as one."""
    name = re.sub(r"[-_.]+", "-", given).lower()
    if not re.fullmatch(NAME, name):
        raise Refusal(f"{given}: a name is letters, digits and dashes")
    if keyword.iskeyword(name):
        raise Refusal(f"{given}: Python keeps this word for itself; take another name")
    return name


def new_part(repo: Repo, part: Part, given: str) -> int:
    name = name_of(given)
    source = repo.root / part.source
    held = sorted(path for path in source.rglob("*") if path.is_file())
    if not held:
        raise Refusal(f"neat.toml, new.parts.{part.name}: {part.source} holds no file")
    module = name.replace("-", "_")
    camel = "".join(word.title() for word in name.split("-"))
    fill = {"@name@": name, "@module@": module, "@Name@": camel}

    def filled(text: str) -> str:
        for token, value in fill.items():
            text = text.replace(token, value)
        return text

    files = {
        filled(str(path.relative_to(source))): filled(path.read_text(encoding="utf-8"))
        for path in held
    }
    there = [path for path in files if (repo.root / path).exists()]
    if there:
        raise Refusal(
            f"{', '.join(there)}: there already, so nothing was written; take another name"
        )
    for path, text in files.items():
        (repo.root / path).parent.mkdir(parents=True, exist_ok=True)
        (repo.root / path).write_text(text, encoding="utf-8")
        print(f"wrote {path}")
    print("fill them in, then: make check")
    return 0


def new(args: list[str]) -> int:
    try:
        repo: Repo | None = load()
    except NoRepository:
        repo = None
    parts = own_parts(repo.config) if repo else {}
    if repo and len(args) == 2 and args[0] in parts:
        return new_part(repo, parts[args[0]], args[1])
    if len(args) != 2 or args[0] not in KINDS:
        own = "".join(f"\n  {part.name:10} {part.help}" for part in parts.values())
        raise Refusal(f"new <{'|'.join([*parts, *KINDS])}> <name>{own}")
    kind, where = args[0], Path(args[1])
    name = name_of(where.name)
    target = Path.cwd() / where
    if target.exists():
        raise Refusal(f"{target} exists")
    if repo and "." in repo.members:
        raise Refusal(
            f"{repo.root} is one project; members need a neat.toml that names directories"
        )
    nix = repo.nix if repo else nix_told()
    module = name.replace("-", "_")
    every, own = table(TEMPLATES, "needs", "every"), table(TEMPLATES, "needs", kind)

    def listed(values: list[str]) -> str:
        return "".join(f"\n    {json.dumps(v)}," for v in sorted(values)) + ("\n" if values else "")

    scripts = f'\n[project.scripts]\n{name} = "{module}.main:main"\n' if kind != "library" else ""
    source = table(repo.config, "new") if repo else {}
    fill = {
        "@name@": name,
        "@module@": module,
        "@PREFIX@": module.upper(),
        "@scripts@": scripts,
        "@dependencies@": listed(words(own["dependencies"])),
        "@dev@": listed([*words(every["dev"]), *words(own["dev"])]),
        "@substrate@": str(source.get("substrate") or nix.get("substrate") or ""),
        "@entry@": str(source.get("entry") or nix.get("entry") or ""),
    }
    files = {**table(TEMPLATES, "new", "common"), **table(TEMPLATES, "new", kind)}
    if not repo:
        files |= table(TEMPLATES, "new", "repository")
    if not fill["@substrate@"] and files.pop("flake.nix", None):
        rows = str(files["README.md"]).splitlines()
        files["README.md"] = "".join(
            f"{'|'.join([*row.split('|')[:3], '']) if row.startswith('|') else row}\n"
            for row in rows
        )
    for path, text in files.items():
        filled_path, filled = path, str(text)
        for token, value in fill.items():
            filled_path, filled = filled_path.replace(token, value), filled.replace(token, value)
        (target / filled_path).parent.mkdir(parents=True, exist_ok=True)
        (target / filled_path).write_text(filled, encoding="utf-8")
    if repo:
        row = os.path.relpath(target, repo.root)
        with (repo.root / "neat.toml").open("a", encoding="utf-8") as config:
            config.write(f'\n[members.{json.dumps(row)}]\nkind = "{kind}"\n')
    else:
        (target / "neat.toml").write_text(f'[members."."]\nkind = "{kind}"\n', encoding="utf-8")
        subprocess.run(["git", "init", "--quiet", str(target)], check=False)
    subprocess.run([str(nix.get("uv") or "uv"), "lock", "--quiet"], cwd=target, check=True)
    os.chdir(target)
    print(f"{kind} {name} in {target}")
    fresh = Repo(find_root(target), {}, {})
    fresh.config = read_toml(fresh.root / "neat.toml")
    rows = table(fresh.config, "members")
    fresh.members = {n: member_of(fresh.root, n, table(rows, n)) for n in rows}
    return wire(fresh, [])


def nix_told() -> Toml:
    told = os.environ.get("NEAT_NIX")
    return cast("Toml", json.loads(Path(told).read_text(encoding="utf-8"))) if told else {}


def git(root: Path, *args: str, given: bytes | None = None) -> bytes:
    return subprocess.run(
        ["git", *args], cwd=root, input=given, check=True, stdout=subprocess.PIPE
    ).stdout


def setting(root: Path, *args: str) -> str:
    done = subprocess.run(
        ["git", "config", *args], cwd=root, check=False, capture_output=True, encoding="utf-8"
    )
    return done.stdout.strip()


def hooks(repo: Repo, args: list[str]) -> int:
    quiet = "--quiet" in args
    unwanted = quiet and table(repo.config, "hooks").get("install") is False
    if unwanted or os.environ.get("CI") or not shutil.which("git"):
        return 0
    try:
        common = Path(
            os.fsdecode(
                git(repo.root, "rev-parse", "--path-format=absolute", "--git-common-dir")
            ).strip()
        )
    except subprocess.CalledProcessError:
        return 0
    ours = common / "neat-hooks"
    before = common / "neat-hooks-before"
    if "--remove" in args:
        if setting(repo.root, "--local", "--get", "core.hooksPath") == str(ours):
            git(repo.root, "config", "--local", "--unset", "core.hooksPath")
            if old := before.read_text(encoding="utf-8").strip() if before.exists() else "":
                git(repo.root, "config", "--local", "core.hooksPath", old)
        shutil.rmtree(ours, ignore_errors=True)
        before.unlink(missing_ok=True)
        print("the hooks are out; yours are as before")
        return 0
    local = setting(repo.root, "--local", "--get", "core.hooksPath")
    if local != str(ours):
        before.write_text(local, encoding="utf-8")
    yours = before.read_text(encoding="utf-8").strip()
    outer = setting(repo.root, "--global", "--type=path", "--get", "core.hooksPath") or setting(
        repo.root, "--system", "--type=path", "--get", "core.hooksPath"
    )
    chained = yours or outer or str(common / "hooks")
    ours.mkdir(exist_ok=True)
    changed = local != str(ours)
    for name in CLIENT_HOOKS:
        text = shim(name, chained)
        path = ours / name
        if not path.exists() or path.read_text(encoding="utf-8") != text:
            path.write_text(text, encoding="utf-8")
            path.chmod(0o755)
            changed = True
    if local != str(ours):
        git(repo.root, "config", "--local", "core.hooksPath", str(ours))
    if changed or not quiet:
        print(
            f"neat: hooks before a commit and a push are in; yours in {chained} run first",
            file=sys.stderr,
        )
    return 0


def shim(name: str, chained: str) -> str:
    yours = f"yours={shlex.quote(chained)}/{name}\n"
    if name not in ("pre-commit", "pre-push"):
        return f'#!/bin/sh\n{yours}[ -x "$yours" ] || exit 0\nexec "$yours" "$@"\n'
    return (
        f"#!/bin/sh\n{yours}"
        'if [ -x "$yours" ]; then "$yours" "$@" || exit $?; fi\n'
        "[ -f tools/neat/neat.py ] || exit 0\n"
        f"if command -v neat >/dev/null; then exec neat hook {name} </dev/null; fi\n"
        "if command -v uv >/dev/null; then "
        f"exec uv run --quiet --script tools/neat/neat.py hook {name} </dev/null; fi\n"
        'echo "neat: no uv here, so the hook looked at nothing" >&2\n'
    )


def grouped(repo: Repo, paths: Iterable[str]) -> dict[str, list[str]]:
    deepest = sorted(repo.members, key=lambda name: -len(Path(name).parts))
    found: dict[str, list[str]] = {}
    for path in paths:
        home = next((n for n in deepest if n == "." or Path(path).is_relative_to(n)), None)
        if home is not None:
            inner = path if home == "." else str(Path(path).relative_to(home))
            found.setdefault(home, []).append(inner)
    return found


def before_commit(repo: Repo) -> int:
    names = os.fsdecode(
        git(repo.root, "diff", "--cached", "--name-only", "-z", "--diff-filter=ACMR")
    )
    staged = [n for n in names.split("\0") if n]
    partial = Path(os.environ.get("GIT_INDEX_FILE", "index")).name.startswith("next-index")
    run = Run(repo)
    worst = 0
    with tempfile.TemporaryDirectory() as scratch:
        copy = Path(scratch).resolve()
        git(repo.root, "checkout-index", "--all", f"--prefix={copy}/")
        for name, files in grouped(repo, staged).items():
            member = repo.members[name]
            sources = [f for f in files if f.endswith(".py") and not (copy / name / f).is_symlink()]
            if sources and "lint" not in member.off:
                worst = max(worst, tidy_staged(run, member, copy / name, sources, partial=partial))
            if {"pyproject.toml", "uv.lock"} & set(files) and "lock" in member.gates:
                code, _ = run.call(
                    member,
                    [repo.program("uv"), "lock", "--check", "--offline", "--quiet"],
                    copy / name,
                )
                if code:
                    print(
                        f"{name}: the staged uv.lock does not agree with pyproject.toml; run: uv lock"
                    )
                worst = max(worst, code)
    return worst


def tidy_staged(run: Run, member: Member, copy: Path, files: list[str], *, partial: bool) -> int:
    before = {f: (copy / f).read_bytes() for f in files}
    if ruff_fix(run, member, copy, files, "--silent"):
        return 1
    changed = [f for f in files if (copy / f).read_bytes() != before[f]]
    if changed and partial:
        print(f"{member.name}: run fix first, this commit names its files: {' '.join(changed)}")
        return 1
    root = run.repo.root
    for f in changed:
        path = str(Path(member.name) / f)
        fixed = (copy / f).read_bytes()
        mode = os.fsdecode(git(root, "ls-files", "--stage", "--", path)).split()[0]
        blob = os.fsdecode(
            git(root, "hash-object", "-w", f"--path={path}", "--stdin", given=fixed)
        ).strip()
        git(root, "update-index", "--cacheinfo", f"{mode},{blob},{path}")
        held = root / path
        if held.exists() and held.read_bytes() == before[f]:
            held.write_bytes(fixed)
            print(f"fixed {path}")
        else:
            print(f"fixed what is staged of {path}; your unstaged lines are as they were")
    flags = ruff_defaults(member)[0]
    code, _ = run.call(
        member,
        [*run.tool(member, "lint"), "check", *flags, "--quiet", "--force-exclude", *files],
        copy,
    )
    return code


def before_push(repo: Repo) -> int:
    done = subprocess.run(
        ["git", "diff", "--name-only", "-z", "@{push}...HEAD"],
        cwd=repo.root,
        check=False,
        capture_output=True,
        encoding="utf-8",
    )
    touched = (
        grouped(repo, [n for n in done.stdout.split("\0") if n])
        if not done.returncode
        else repo.members
    )
    worst = 0
    for name in touched:
        member, run = repo.members[name], Run(repo)
        if "types" not in member.off:
            worst = max(worst, types(run, member, [])[0])
        if member.quick and not {"test", "cover"} <= member.off:
            worst = max(worst, test(run, member, member.quick)[0])
    return worst


def hook(repo: Repo, args: list[str]) -> int:
    points = {"pre-commit": before_commit, "pre-push": before_push}
    if len(args) != 1 or args[0] not in points:
        raise Refusal(f"hook <{'|'.join(points)}>")
    code = int(bool(points[args[0]](repo)))
    if code:
        print(f"neat: {args[0]} says no", file=sys.stderr)
    return code


def show_environment(repo: Repo, args: list[str]) -> int:
    print(Run(repo).bins(repo.members[args[0]])[0])
    return 0


def enter(repo: Repo, args: list[str]) -> int:
    member = repo.members.get(args[0]) if args else None
    layout = Path.cwd() / ".direnv" / "neat"
    layout.mkdir(parents=True, exist_ok=True)
    lines: list[str] = []
    if member:
        lock_file = lock_of(member.home, repo.root)
        read = [member.home / "pyproject.toml", lock_file]
        print("watch_file", *(shlex.quote(str(path)) for path in read))
        told = hashlib.sha256(b"".join(path.read_bytes() for path in read)).hexdigest()
        stamp, venv = layout / "synced", lock_file.parent / ".venv"
        if not stamp.exists() or stamp.read_text(encoding="utf-8") != told or not venv.exists():
            synced = subprocess.run(
                ["uv", "sync", "--quiet", "--frozen"],
                cwd=member.home,
                check=False,
                capture_output=True,
                encoding="utf-8",
            )
            if synced.returncode:
                why = (synced.stderr.strip().splitlines() or ["no reason given"])[0]
                print(
                    f"log_error {shlex.quote(f'neat: uv sync failed, no environment here: {why}')}"
                )
                return 0
            stamp.write_text(told, encoding="utf-8")
        binaries = venv / ("Scripts" if os.name == "nt" else "bin")
        lines += [
            f"export VIRTUAL_ENV={shlex.quote(str(venv))}",
            f"PATH_add {shlex.quote(str(binaries))}",
        ]
    program = layout / "bin" / "neat"
    program.parent.mkdir(exist_ok=True)
    script = shlex.quote(str(repo.root / VENDORED / "neat.py"))
    program.write_text(f'#!/bin/sh\nexec uv run --quiet --script {script} "$@"\n', encoding="utf-8")
    program.chmod(0o755)
    hooks(repo, ["--quiet"])
    print(
        "\n".join(
            [
                *lines,
                f"PATH_add {shlex.quote(str(program.parent))}",
                "log_status 'neat: this shell comes from uv'",
            ]
        )
    )
    return 0


INNER = {"hook": hook, "enter": enter, "bin": show_environment}


def show_help() -> int:
    print("neat <verb> [member] [arguments]\n")
    for verb in VERBS.values():
        print(f"  {verb.name:7} {verb.help}")
    try:
        config = load().config
    except Refusal:
        config = {}
    for own in own_verbs(config).values():
        print(f"  {own.name:7} {own.help}")
    for part in own_parts(config).values():
        print(f"  new {part.name} <name>: {part.help}")
    print("\nwithout nix: make <verb> ARGS='...'     with nix: nix run .#<verb> -- ...")
    return 0


def chosen(repo: Repo, args: list[str]) -> tuple[list[Member], list[str]]:
    if args and args[0].rstrip("/") in repo.members:
        return [repo.members[args[0].rstrip("/")]], args[1:]
    here = Path.cwd().resolve()
    around = [m for m in repo.members.values() if m.name != "." and here.is_relative_to(m.path)]
    return around[-1:] or list(repo.members.values()), args


def main(argv: list[str]) -> int:
    verb, args = (argv[0], argv[1:]) if argv else ("help", [])
    if "--" in args:
        args.remove("--")
    if verb in ("help", "-h", "--help"):
        return show_help()
    if verb == "new":
        return new(args)
    if (
        verb not in VERBS
        and verb not in INNER
        and (own := own_verbs(table(nix_told(), "config") or load().config).get(verb))
    ):
        verb, args = "run", [own.member, own.command, *args]
    if verb == "run" and any(
        "run" in table(nix_told(), "members", m) for m in table(nix_told(), "members")
    ):
        run_built(nix_told(), args)
    repo = load()
    whole = {"wire": wire, "hooks": hooks, **INNER}
    if verb in whole:
        return whole[verb](repo, args)
    members, rest = chosen(repo, args)
    if verb == "check":
        return check(repo, members, rest)
    if verb == "update":
        return update(repo, members, rest)
    if verb == "run":
        if len(members) != 1:
            raise Refusal(f"run: say which member: {', '.join(repo.members)}")
        run_command(repo, members[0], rest)
    single = {**GATE, "fix": fix}.get(verb)
    if not single:
        raise Refusal(f"{verb}: no such verb; the verb `help` lists them")
    # With no member named, one that switched the verb off is passed over, as `check` does. Named, it
    # is asked.
    passed = [m for m in members if verb in m.off] if len(members) > 1 else []
    for member in passed:
        print(f"off  {member.name} {verb}: switched off in neat.toml")
    return max((single(Run(repo), m, rest)[0] for m in members if m not in passed), default=0)


if __name__ == "__main__":
    try:
        sys.exit(main(sys.argv[1:]))
    except Refusal as refusal:
        print(f"neat: {refusal}", file=sys.stderr)
        sys.exit(2)
    except KeyboardInterrupt:
        sys.exit(130)
