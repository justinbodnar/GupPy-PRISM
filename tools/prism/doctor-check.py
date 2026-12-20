"""The dev-host prerequisite check, `make doctor` (ADR-0017).

Names each missing or wrong-version tool a dev host needs and the exact command
that fixes it. INSTALL.md is the bootstrap; this says where a host stands.

The Makefile runs it from the repository root, under an emptied environment, with
the SYSTEM interpreter in isolated mode (-I: no cwd, PYTHONPATH or user site on
sys.path; -B: no bytecode), because .venv may not exist yet:

    env -i ... python3 -I -B tools/prism/doctor-check.py HOME TMPDIR BROWSERS
        TIMEOUT NAME=PIN ...

HOME is the caller's, for tool lookups and two git reads; the environment itself
has HOME=/dev/null, so nothing a child tries to create under it can exist. TMPDIR
is the caller's, for the writability check. BROWSERS is the e2e stage's browser
directory. TIMEOUT limits each child, in seconds. The pins come from the Makefile,
so this file holds no version literal, and the set of names must be exact.

It is on demand and read-only: it installs nothing, writes nothing and reaches no
network. It is not a `make verify` stage and nothing trusts its verdict, because
each stage still fails closed on its own tool. What it repeats from the stages is
each tool's lookup order and version-line pattern, since those recipes are inline.
tools/prism/doctor-gate-test.sh fails if the two disagree. It never starts the
graph tool, whose telemetry is on by default (ADR-0015): it reads the installed
package.json instead.

The three fixes that carry a checksum are read from INSTALL.md, each from the
fenced block after a `<!-- doctor-fix: NAME -->` marker, and printed on one line. A
block that is missing, or does not name its pin, fails, so a pin bump that forgets
INSTALL.md shows up here.

Stdlib only. Exit status: 0 every item is OK; 1 an item needs a fix; 2 a usage
error. Self-test: tools/prism/doctor-gate-test.sh
"""

import importlib.util
import json
import operator
import os
import platform
import re
import shutil
import subprocess
import sys
import tomllib
import types
from collections.abc import Callable, Mapping, Sequence
from dataclasses import dataclass
from importlib import metadata
from pathlib import Path
from typing import Any

ROOT = Path(__file__).resolve().parents[2]
INSTALL_GUIDE = ROOT / "INSTALL.md"

OK = "OK"
MISSING = "MISSING"
WRONG_VERSION = "WRONG VERSION"
WRONG_VALUE = "WRONG VALUE"
STALE = "STALE"

PIN_NAMES = frozenset(
    {
        "git-min",
        "node-min",
        "uv",
        "gitleaks",
        "markdownlint-cli2",
        "ruff",
        "import-linter",
        "mypy",
        "pytest",
        "coverage",
        "pip-audit",
        "bandit",
        "semgrep",
        "playwright",
    }
)
USAGE = (
    "usage: doctor-check.py HOME TMPDIR BROWSERS TIMEOUT NAME=PIN ... "
    f"(one each of: {' '.join(sorted(PIN_NAMES))})"
)

MAKE_DEV = "make dev"
MOVED_FIX = "rm -rf .venv .codegraph && make dev"
CA_BUNDLE = "/etc/ssl/certs/ca-certificates.crt"
# The only places the graph targets look for git (graph-query.py SAFE_PATH).
GRAPH_PATH = "/usr/bin:/bin"
PLATFORM = "x86_64"
EXPECTED_EXTRA = "dev"
NOT_CHECKED = "network, graph-index freshness, repo state (make structure)"

# Tools a stage or self-test runs that any base image has, by the apt package that
# ships each one on Ubuntu 26.04.
BASE_PACKAGES: tuple[tuple[str, tuple[str, ...]], ...] = (
    (
        "coreutils",
        (
            "base64",
            "basename",
            "cat",
            "chmod",
            "cp",
            "cut",
            "dirname",
            "env",
            "head",
            "install",
            "ln",
            "ls",
            "mkdir",
            "mktemp",
            "mv",
            "od",
            "readlink",
            "rm",
            "seq",
            "sha256sum",
            "sha512sum",
            "sleep",
            "sort",
            "tail",
            "tee",
            "timeout",
            "touch",
            "tr",
            "uname",
            "wc",
        ),
    ),
    ("util-linux", ("setsid",)),
    ("findutils", ("find", "xargs")),
    ("diffutils", ("cmp",)),
    ("procps", ("ps",)),
    ("tar", ("tar",)),
    ("gzip", ("gzip",)),
    ("sed", ("sed",)),
    ("grep", ("grep",)),
    ("mawk", ("awk",)),
    ("bash", ("bash",)),
    ("dash", ("sh",)),
)

# (command, apt package, what needs it). Presence only: no pin exists for these.
PRESENT_TOOLS: tuple[tuple[str, str, str], ...] = (
    ("make", "make", "every target"),
    ("npm", "npm", "make graph-install"),
    ("curl", "curl", "the install blocks"),
    ("rg", "ripgrep", "agents"),
    ("strace", "strace", "self-tests"),
    ("bwrap", "bubblewrap", "self-tests"),
    ("ssh", "openssh-client", "cloning and pushing"),
)


@dataclass(frozen=True)
class Item:
    """One line of the report."""

    status: str
    text: str
    fix: str = ""

    def line(self) -> str:
        tail = f" - fix: {self.fix}" if self.fix else ""
        return f"{self.status:<14} {self.text}{tail}"


@dataclass(frozen=True)
class Args:
    home: str
    tmpdir: str
    browsers: str
    timeout: int
    pins: Mapping[str, str]


@dataclass(frozen=True)
class Probe:
    """What a child printed, or why it never ran."""

    stdout: str
    problem: str = ""
    bad_interpreter: bool = False


@dataclass(frozen=True)
class Pinned:
    """A tool with an exact pin, read the way its stage reads it."""

    name: str
    exe: str
    args: tuple[str, ...]
    # Matched against the first line of stdout; group 1 is the version. None
    # compares all of stdout, as the secrets stage does.
    pattern: str | None
    needs: str


VENV_TOOLS: tuple[Pinned, ...] = (
    Pinned("ruff", "ruff", ("--version",), r"ruff ([^ ]*).*", "cs"),
    Pinned(
        "import-linter",
        "lint-imports",
        ("--version",),
        r"import-linter ([^ ]*).*",
        "imports",
    ),
    Pinned("mypy", "mypy", ("--version",), r"mypy ([^ ]*).*", "types"),
    Pinned("pytest", "pytest", ("--version",), r"pytest ([^ ]*).*", "test"),
    Pinned(
        "coverage",
        "coverage",
        ("--version",),
        r"Coverage\.py, version ([^ ]*) .*",
        "test",
    ),
    Pinned("pip-audit", "pip-audit", ("--version",), r"pip-audit ([^ ]*).*", "audit"),
    Pinned("bandit", "bandit", ("--version",), r"bandit ([^ ]*).*", "security-gate"),
    Pinned(
        "semgrep",
        "semgrep",
        ("--version", "--experimental"),
        r"(.*)",
        "security-gate",
    ),
    Pinned("playwright", "playwright", ("--version",), r"Version ([^ ]*)", "e2e"),
)
GITLEAKS = Pinned(
    "gitleaks", "gitleaks", ("version",), None, "secrets, secrets-history"
)
UV = Pinned("uv", "uv", ("--version",), r"uv ([^ ]*).*", "make dev, audit")
MARKDOWNLINT = Pinned(
    "markdownlint-cli2",
    "markdownlint-cli2",
    ("--help",),
    r"markdownlint-cli2 v([^ ]*) .*",
    "markdown",
)


class Usage(Exception):
    """A bad command line; exit 2."""


class LockProblem(Exception):
    """uv.lock cannot be read or evaluated; never a silent pass."""


def apt(package: str) -> str:
    return f"sudo apt-get install -y {package}"


def probe(
    argv: Sequence[str], timeout: int, env: Mapping[str, str] | None = None
) -> Probe:
    """Run a child read-only: stderr dropped, as the stages do; exit status unused,
    because `markdownlint-cli2 --help` exits 2 and the stages read its output."""
    try:
        done = subprocess.run(
            list(argv),
            cwd=ROOT,
            env=dict(os.environ if env is None else env),
            stdin=subprocess.DEVNULL,
            stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL,
            timeout=timeout,
            check=False,
        )
    except subprocess.TimeoutExpired:
        return Probe("", f"did not finish within {timeout} s")
    except FileNotFoundError:
        return Probe("", "cannot start: bad interpreter", bad_interpreter=True)
    except OSError as exc:
        return Probe("", f"cannot start: {exc.strerror}")
    return Probe(done.stdout.decode("utf-8", "replace"))


def first_line(text: str) -> str:
    return text.split("\n", 1)[0]


def numbers(version: str) -> tuple[int, ...]:
    return tuple(int(part) for part in re.findall(r"[0-9]+", version))


def at_least(version: str, floor: str) -> bool:
    have, need = numbers(version), numbers(floor)
    return bool(have) and have[: len(need)] >= need


def pin_matches(found: str, pin: str) -> bool:
    return found == pin


def reported_version(tool: Pinned, stdout: str) -> str:
    """The version as the tool's stage reads it, or "" if the output has another
    shape, which fails that stage's check too."""
    if tool.pattern is None:
        return stdout.rstrip("\n")
    match = re.fullmatch(tool.pattern, first_line(stdout))
    return match.group(1) if match else ""


def setup_block(name: str) -> str:
    """The command INSTALL.md gives for a tool, on one line, or ""."""
    try:
        lines = INSTALL_GUIDE.read_text(encoding="utf-8").splitlines()
        start = lines.index(f"<!-- doctor-fix: {name} -->")
    except (OSError, ValueError):
        return ""
    body: list[str] = []
    in_fence = False
    for line in lines[start + 1 :]:
        if in_fence:
            if line == "```":
                return "; ".join(part.strip() for part in body if part.strip())
            body.append(line)
        elif line == "```sh":
            in_fence = True
        elif line.strip():
            return ""
    return ""


def check_block(tool: Pinned, pin: str) -> list[Item]:
    block = setup_block(tool.name)
    if not block:
        return [
            Item(
                STALE,
                f"INSTALL.md has no <!-- doctor-fix: {tool.name} --> block",
                "git restore INSTALL.md",
            )
        ]
    if pin not in block:
        return [
            Item(
                STALE,
                f"INSTALL.md's {tool.name} block does not name the pin {pin}",
                f"update that block to {pin} and its checksum (ADR-0017)",
            )
        ]
    return []


def host_tool_fix(tool: Pinned, path: str | None, install_path: Path) -> str:
    block = setup_block(tool.name) or "see INSTALL.md"
    # A wrong copy found first would still be found first after the install.
    if path is not None and Path(path) != install_path and tool is not GITLEAKS:
        return f"remove {path}, which shadows {install_path}; then: {block}"
    return block


def check_host_tool(tool: Pinned, path: str | None, args: Args) -> list[Item]:
    """gitleaks, uv or markdownlint-cli2, already looked up the stage's way."""
    pin = args.pins[tool.name]
    prefix = ".npm-global" if tool is MARKDOWNLINT else ".local"
    install_path = Path(args.home) / prefix / "bin" / tool.exe
    items = check_block(tool, pin)
    if path is None:
        fix = host_tool_fix(tool, None, install_path)
        return [Item(MISSING, f"{tool.name} ({tool.needs})", fix), *items]
    seen = probe([path, *tool.args], args.timeout)
    found = reported_version(tool, seen.stdout)
    if not pin_matches(found, pin):
        said = seen.problem or f"reports {found!r}"
        text = f"{tool.name} {said}, pin {pin} ({tool.needs}) at {path}"
        fix = host_tool_fix(tool, path, install_path)
        return [Item(WRONG_VERSION, text, fix), *items]
    return [Item(OK, f"{tool.name} {found} - {path}"), *items]


def home_tool(home: str, directory: str, exe: str) -> str | None:
    path = Path(home) / directory / "bin" / exe
    return str(path) if os.access(path, os.X_OK) and path.is_file() else None


def check_gitleaks(args: Args) -> list[Item]:
    # The secrets stage looks in HOME first, then on PATH.
    path = home_tool(args.home, ".local", "gitleaks") or shutil.which("gitleaks")
    return check_host_tool(GITLEAKS, path, args)


def check_uv(args: Args) -> list[Item]:
    # make dev and the audit stage look on PATH first, then in HOME.
    path = shutil.which("uv") or home_tool(args.home, ".local", "uv")
    return check_host_tool(UV, path, args)


def check_markdownlint(args: Args) -> list[Item]:
    # The markdown stage looks on PATH first, then in HOME.
    name = MARKDOWNLINT.exe
    path = shutil.which(name) or home_tool(args.home, ".npm-global", name)
    return check_host_tool(MARKDOWNLINT, path, args)


def check_user(_args: Args) -> list[Item]:
    # Root installs every per-user tool under /root, is not held by the sandbox's read-only
    # binds, and voids the guard's root layer (ADR-0058). Installing system packages is
    # an administrator's step; project setup uses the ordinary user's account.
    uid = os.geteuid()
    if uid != 0:
        return [Item(OK, f"user uid {uid}, not root")]
    return [
        Item(
            WRONG_VALUE,
            "running as root: system packages need administrator access, but project "
            "setup runs as a regular user",
            "run make doctor again from your regular user account (INSTALL.md)",
        )
    ]


def check_platform(args: Args) -> list[Item]:
    path = shutil.which("uname")
    machine = first_line(probe([path, "-m"], args.timeout).stdout) if path else ""
    if machine == PLATFORM:
        return [Item(OK, f"platform {machine}")]
    return [
        Item(
            WRONG_VALUE,
            f"platform {machine or 'unknown'}: INSTALL.md's install blocks and "
            f"the graph bundle are linux-{PLATFORM} only (ADR-0015); no fix command "
            "exists, see INSTALL.md",
        )
    ]


def floor_item(
    name: str, needs: str, version_args: tuple[str, ...], floor: str, fix: str, t: int
) -> tuple[Item, str | None]:
    """A tool the OS ships, at or above a floor; also returns its path."""
    path = shutil.which(name)
    if path is None:
        return Item(MISSING, f"{name} ({needs})", fix), None
    seen = probe([path, *version_args], t)
    found = "".join(re.findall(r"[0-9][0-9.]*", first_line(seen.stdout))[:1])
    if not at_least(found, floor):
        said = seen.problem or f"reports {found!r}"
        text = f"{name} {said}, needs {floor} or later ({needs})"
        return Item(WRONG_VERSION, text, fix), path
    return Item(OK, f"{name} {found} - {path}"), path


def check_git(args: Args) -> list[Item]:
    fix = apt("git")
    item, path = floor_item(
        "git",
        "every stage's tree checks",
        ("--version",),
        args.pins["git-min"],
        fix,
        args.timeout,
    )
    if path is not None and shutil.which("git", path=GRAPH_PATH) is None:
        return [
            item,
            Item(
                MISSING,
                f"git in {GRAPH_PATH}, the only place the graph targets look",
                fix,
            ),
        ]
    return [item]


def check_node(args: Args) -> list[Item]:
    item, _ = floor_item(
        "node",
        "markdownlint-cli2, npm",
        ("--version",),
        args.pins["node-min"],
        apt("nodejs npm"),
        args.timeout,
    )
    return [item]


def python_floor() -> str:
    """The floor from requires-python, or "" if it cannot be read."""
    try:
        with (ROOT / "pyproject.toml").open("rb") as handle:
            value = tomllib.load(handle)["project"]["requires-python"]
    except (OSError, KeyError, TypeError, tomllib.TOMLDecodeError):
        return ""
    match = re.fullmatch(r">=\s*([0-9.]+)", str(value))
    return match.group(1) if match else ""


def floor_problem() -> Item:
    return Item(
        WRONG_VALUE,
        'pyproject.toml has no requires-python of the form ">=X.Y"',
        "git restore pyproject.toml",
    )


def check_python3(args: Args) -> list[Item]:
    floor = python_floor()
    if not floor:
        return [floor_problem()]
    item, _ = floor_item(
        "python3",
        "make dev, this check",
        ("--version",),
        floor,
        apt("python3"),
        args.timeout,
    )
    return [item]


def check_present(_args: Args) -> list[Item]:
    items = []
    for name, package, needs in PRESENT_TOOLS:
        path = shutil.which(name)
        if path is None:
            items.append(Item(MISSING, f"{name} ({needs})", apt(package)))
        else:
            items.append(Item(OK, f"{name} - {path}"))
    return items


def check_base(_args: Args) -> list[Item]:
    items = []
    for package, tools in BASE_PACKAGES:
        absent = [tool for tool in tools if shutil.which(tool) is None]
        if absent:
            text = f"{package}: {', '.join(absent)}"
            items.append(Item(MISSING, text, apt(package)))
        else:
            items.append(Item(OK, f"{package} ({', '.join(tools)})"))
    return items


def check_ca(_args: Args) -> list[Item]:
    if os.path.isfile(CA_BUNDLE):
        return [Item(OK, f"CA store {CA_BUNDLE}")]
    return [
        Item(
            MISSING,
            f"CA store {CA_BUNDLE} (curl, the audit stage)",
            apt("ca-certificates"),
        )
    ]


def check_tmpdir(args: Args) -> list[Item]:
    # os.access writes nothing. Six recipes need mktemp in this directory.
    if os.path.isdir(args.tmpdir) and os.access(args.tmpdir, os.W_OK | os.X_OK):
        return [Item(OK, f"temp dir {args.tmpdir}")]
    return [
        Item(
            WRONG_VALUE,
            f"temp dir {args.tmpdir} is not a writable directory (mktemp in the stages)",
            "unset TMPDIR, or point it at a writable directory",
        )
    ]


def git_env(args: Args) -> dict[str, str]:
    """The real HOME, for the two reads that must see the caller's git config."""
    return {**os.environ, "HOME": args.home}


def check_identity(args: Args) -> list[Item]:
    git = shutil.which("git")
    fix = (
        'git config --global user.name "<your name>" && '
        'git config --global user.email "<your email>"'
    )
    absent = []
    for key in ("user.name", "user.email"):
        seen = (
            probe([git, "config", "--get", key], args.timeout, git_env(args))
            if git
            else Probe("")
        )
        if not seen.stdout.strip():
            absent.append(key)
    if absent:
        return [Item(MISSING, f"git {' and '.join(absent)} (git commit)", fix)]
    return [Item(OK, "git identity")]


def check_hooks(args: Args) -> list[Item]:
    git = shutil.which("git")
    seen = (
        probe([git, "rev-parse", "--git-path", "hooks"], args.timeout, git_env(args))
        if git
        else Probe("")
    )
    value = first_line(seen.stdout).strip()
    wanted = ROOT / ".githooks"
    resolved = (ROOT / value).resolve() if value else None
    if resolved != wanted:
        if resolved is None or resolved == ROOT / ".git" / "hooks":
            return [Item(MISSING, "core.hooksPath (the pre-commit gate)", "make hooks")]
        return [
            Item(
                WRONG_VALUE,
                f"git runs hooks from {value}, not .githooks (the pre-commit gate)",
                "make hooks",
            )
        ]
    hook = wanted / "pre-commit"
    if not hook.is_file():
        fix = "git restore .githooks/pre-commit"
        return [Item(MISSING, ".githooks/pre-commit", fix)]
    if not os.access(hook, os.X_OK):
        return [
            Item(
                WRONG_VALUE,
                ".githooks/pre-commit is not executable, so git skips it",
                "chmod 755 .githooks/pre-commit",
            )
        ]
    # Git skips a missing or non-executable pre-merge-commit too, and then a merge with
    # no conflicts commits itself, past the gate (ADR-0047).
    merge = wanted / "pre-merge-commit"
    if not merge.is_file():
        fix = "git restore .githooks/pre-merge-commit"
        return [Item(MISSING, ".githooks/pre-merge-commit", fix)]
    if not os.access(merge, os.X_OK):
        return [
            Item(
                WRONG_VALUE,
                ".githooks/pre-merge-commit is not executable, so git skips it and a"
                " merge commits itself",
                "chmod 755 .githooks/pre-merge-commit",
            )
        ]
    # Git skips a missing or non-executable pre-push too, and then a push leaves the
    # machine unchecked (ADR-0061).
    push = wanted / "pre-push"
    if not push.is_file():
        fix = "git restore .githooks/pre-push"
        return [Item(MISSING, ".githooks/pre-push", fix)]
    if not os.access(push, os.X_OK):
        return [
            Item(
                WRONG_VALUE,
                ".githooks/pre-push is not executable, so git skips it and a push"
                " leaves the machine unchecked",
                "chmod 755 .githooks/pre-push",
            )
        ]
    return [Item(OK, "hooks: .githooks/pre-commit, pre-merge-commit and pre-push run")]


def check_push_guard(args: Args) -> list[Item]:
    script = ROOT / "tools" / "prism" / "push-check.py"
    if not script.is_file():
        return [
            Item(
                MISSING,
                "tools/prism/push-check.py",
                "git restore tools/prism/push-check.py",
            )
        ]
    seen = probe(
        [sys.executable, "-I", "-B", str(script), args.home, "--status"],
        args.timeout,
    )
    line = first_line(seen.stdout).strip()
    for status in (WRONG_VALUE, MISSING, OK):
        if line.startswith(f"{status} "):
            rest = line[len(status) :].strip()
            text, sep, fix = rest.partition(" - fix: ")
            return [Item(status, text, fix if sep else "")]
    detail = seen.problem or "unexpected status output"
    return [
        Item(
            WRONG_VALUE,
            f"push guard: {detail}",
            "git restore tools/prism/push-check.py",
        )
    ]


def check_venv_python(args: Args) -> list[Item]:
    path = ROOT / ".venv" / "bin" / "python"
    if not os.access(path, os.X_OK):
        return [Item(MISSING, ".venv/bin/python (every stage)", MAKE_DEV)]
    floor = python_floor()
    if not floor:
        return [floor_problem()]
    seen = probe([str(path), "--version"], args.timeout)
    found = "".join(re.findall(r"[0-9][0-9.]*", first_line(seen.stdout))[:1])
    if not at_least(found, floor):
        fix = MOVED_FIX if seen.bad_interpreter else MAKE_DEV
        said = seen.problem or f"reports {found!r}"
        text = f".venv/bin/python {said}, needs {floor} or later"
        return [Item(WRONG_VERSION, text, fix)]
    return [Item(OK, f".venv/bin/python {found}")]


def normalize(name: str) -> str:
    return re.sub(r"[-_.]+", "-", name).lower()


def venv_config() -> dict[str, str]:
    lines = (ROOT / ".venv" / "pyvenv.cfg").read_text(encoding="utf-8").splitlines()
    pairs = (line.partition("=") for line in lines)
    return {key.strip(): value.strip() for key, _, value in pairs}


def marker_clause(clause: str, variables: Mapping[str, str]) -> bool:
    match = re.fullmatch(r"(\w+) (==|!=|<=|>=|<|>) '([^']*)'", clause.strip())
    if match is None or match.group(1) not in variables:
        raise LockProblem(f"cannot evaluate the marker clause {clause.strip()!r}")
    name, op, value = match.groups()
    compare: dict[str, Callable[[Any, Any], bool]] = {
        "==": operator.eq,
        "!=": operator.ne,
        "<=": operator.le,
        ">=": operator.ge,
        "<": operator.lt,
        ">": operator.gt,
    }
    if name.endswith("_version"):
        have, want = numbers(variables[name]), numbers(value)
        size = max(len(have), len(want))
        pad = (0,) * size
        return compare[op]((have + pad)[:size], (want + pad)[:size])
    if op not in ("==", "!="):
        raise LockProblem(f"cannot evaluate the marker clause {clause.strip()!r}")
    return compare[op](variables[name], value)


def marker_holds(marker: str, variables: Mapping[str, str]) -> bool:
    """A marker as uv.lock writes it. What cannot be evaluated fails: it never
    counts as true or false."""
    if "(" in marker or ")" in marker:
        raise LockProblem(f"cannot evaluate the marker {marker!r}")
    return any(
        all(marker_clause(clause, variables) for clause in branch.split(" and "))
        for branch in marker.split(" or ")
    )


def expected_packages(
    lock: Mapping[str, Any], variables: Mapping[str, str]
) -> dict[str, str]:
    """What `uv sync --extra dev --no-install-project` installs here: name to
    version, walking from the root package through extras and true markers."""
    by_name: dict[str, list[dict[str, Any]]] = {}
    root: dict[str, Any] | None = None
    for package in lock["package"]:
        by_name.setdefault(package["name"], []).append(package)
        if package.get("source", {}).get("editable") == ".":
            root = package
    if root is None:
        raise LockProblem("uv.lock has no editable root package")
    todo = [
        *root.get("dependencies", []),
        *root["optional-dependencies"][EXPECTED_EXTRA],
    ]
    expected: dict[str, str] = {}
    extras_done: set[tuple[str, str]] = set()
    while todo:
        dependency = todo.pop()
        marker = dependency.get("marker")
        if marker is not None and not marker_holds(marker, variables):
            continue
        name = dependency["name"]
        wanted = dependency.get("version")
        candidates = [
            package
            for package in by_name[name]
            if wanted is None or package["version"] == wanted
        ]
        if len(candidates) != 1:
            raise LockProblem(f"uv.lock does not say which {name} applies")
        package = candidates[0]
        for extra in dependency.get("extra", []):
            if (name, extra) not in extras_done:
                extras_done.add((name, extra))
                todo += package.get("optional-dependencies", {}).get(extra, [])
        if name not in expected:
            expected[name] = package["version"]
            todo += package.get("dependencies", [])
    return expected


def installed_packages(site: Path) -> dict[str, str]:
    found: dict[str, str] = {}
    for dist in metadata.distributions(path=[str(site)]):
        try:
            found[normalize(dist.metadata["Name"])] = dist.version
        except (KeyError, TypeError, AttributeError):
            found[f"<unreadable {dist}>"] = ""
    return found


def check_venv_sync(_args: Args) -> list[Item]:
    """.venv against uv.lock. `uv sync --check` answers this too, but it needs a
    writable TMPDIR for its temp cache, so this reads the same two sources."""
    try:
        config = venv_config()
    except OSError:
        return [Item(MISSING, ".venv/pyvenv.cfg (every stage)", MAKE_DEV)]
    version = config.get("version_info") or config.get("version") or ""
    parts = numbers(version)
    if len(parts) < 2:
        return [Item(STALE, ".venv/pyvenv.cfg names no Python version", MAKE_DEV)]
    variables = {
        "os_name": os.name,
        "sys_platform": sys.platform,
        "platform_machine": platform.machine(),
        "platform_python_implementation": platform.python_implementation(),
        "implementation_name": sys.implementation.name,
        "python_full_version": version,
        "python_version": f"{parts[0]}.{parts[1]}",
    }
    site = ROOT / ".venv" / "lib" / f"python{parts[0]}.{parts[1]}" / "site-packages"
    try:
        with (ROOT / "uv.lock").open("rb") as handle:
            lock = tomllib.load(handle)
    except OSError:
        return [Item(MISSING, "uv.lock", "git restore uv.lock")]
    except tomllib.TOMLDecodeError:
        return [Item(WRONG_VALUE, "uv.lock is not valid TOML", "git restore uv.lock")]
    try:
        expected = expected_packages(lock, variables)
    except (KeyError, TypeError, AttributeError) as exc:
        fix = "git restore uv.lock"
        return [Item(WRONG_VALUE, f"uv.lock has an unknown shape ({exc!r})", fix)]
    except LockProblem as exc:
        fix = "extend tools/prism/doctor-check.py (ADR-0017)"
        return [Item(WRONG_VALUE, str(exc), fix)]
    installed = installed_packages(site)
    extra = sorted(set(installed) - set(expected))
    absent = sorted(set(expected) - set(installed))
    differs = sorted(
        name
        for name in set(expected) & set(installed)
        if expected[name] != installed[name]
    )
    if not (extra or absent or differs):
        return [Item(OK, f".venv matches uv.lock ({len(expected)} packages)")]
    problems = [
        f"{word} {', '.join(names)}"
        for word, names in (
            ("extra", extra),
            ("missing", absent),
            ("another version of", differs),
        )
        if names
    ]
    text = f".venv differs from uv.lock: {'; '.join(problems)}"
    return [Item(STALE, text, MAKE_DEV)]


def check_venv_tools(args: Args) -> list[Item]:
    items = []
    for tool in VENV_TOOLS:
        path = ROOT / ".venv" / "bin" / tool.exe
        pin = args.pins[tool.name]
        label = f"{tool.name} ({tool.needs})"
        if not path.exists():
            items.append(Item(MISSING, label, MAKE_DEV))
            continue
        if not os.access(path, os.X_OK):
            text = f"{tool.name} at .venv/bin/{tool.exe} is not executable, pin {pin}"
            items.append(Item(WRONG_VERSION, text, MAKE_DEV))
            continue
        seen = probe([str(path), *tool.args], args.timeout)
        found = reported_version(tool, seen.stdout)
        if pin_matches(found, pin):
            items.append(Item(OK, f"{tool.name} {found}"))
            continue
        fix = MOVED_FIX if seen.bad_interpreter else MAKE_DEV
        said = seen.problem or f"reports {found!r}"
        text = f"{tool.name} {said}, pin {pin} ({tool.needs})"
        items.append(Item(WRONG_VERSION, text, fix))
    return items


def load_sibling(filename: str) -> types.ModuleType:
    """A checker beside this file. Its name holds a hyphen, so no import statement
    reaches it. Only its functions run; its main() does not."""
    name = filename.removesuffix(".py").replace("-", "_")
    spec = importlib.util.spec_from_file_location(name, ROOT / "tools/prism" / filename)
    if spec is None or spec.loader is None:
        raise ImportError(filename)
    module = importlib.util.module_from_spec(spec)
    sys.modules[name] = module
    spec.loader.exec_module(module)
    return module


def installed_tool_version(package_json: Path) -> str:
    try:
        manifest = json.loads(package_json.read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return ""
    version = manifest.get("version") if isinstance(manifest, dict) else None
    return version if isinstance(version, str) else ""


def check_graph_tool(_args: Args) -> list[Item]:
    filename = "graph-query.py"
    try:
        graph = load_sibling(filename)
    except (OSError, ImportError, SyntaxError):
        fix = f"git restore tools/prism/{filename}"
        return [Item(MISSING, f"tools/prism/{filename}", fix)]
    try:
        pin = str(graph.pinned_version(ROOT))
    except graph.Stop as exc:
        fix = f"git restore {graph.TOOL_DIR}/package.json"
        return [Item(WRONG_VALUE, f"graph tool pin: {exc}", fix)]
    install = "make graph-install"
    items = []
    try:
        graph.launcher(ROOT)
    except graph.Stop:
        items.append(Item(MISSING, "graph tool (graph queries)", install))
    else:
        package = ROOT / graph.TOOL_DIR / "node_modules" / graph.PACKAGE
        found = installed_tool_version(package / "package.json")
        if pin_matches(found, pin):
            items.append(Item(OK, f"graph tool {found}"))
        else:
            text = f"graph tool reports {found!r}, pin {pin} (graph queries)"
            items.append(Item(WRONG_VERSION, text, install))
    try:
        graph.read_stamp(ROOT, pin)
    except graph.Stop as exc:
        status = MISSING if not (ROOT / graph.INDEX_DIR).exists() else STALE
        reason = str(exc).split(";", 1)[0]
        items.append(Item(status, f"graph index: {reason}", "make graph-refresh"))
    else:
        items.append(Item(OK, "graph index stamp"))
    return items


def check_browser(args: Args) -> list[Item]:
    filename = "e2e-check.py"
    try:
        e2e = load_sibling(filename)
    except (OSError, ImportError, SyntaxError):
        fix = f"git restore tools/prism/{filename}"
        return [Item(MISSING, f"tools/prism/{filename}", fix)]
    try:
        declaration = e2e.load_declaration()
    except e2e.Failure as exc:
        reason = first_line(str(exc))
        return [Item(WRONG_VALUE, f"browser build: {reason}", "see ADR-0013")]
    if not declaration.ui:
        return [Item(OK, f"browser build not needed ({e2e.DECLARATION}: ui = false)")]
    install = str(e2e.INSTALL_COMMAND)
    playwright = str(ROOT / ".venv" / "bin" / "playwright")
    try:
        _, revision, location, measured = e2e.installed_build(
            playwright, args.browsers, dict(os.environ)
        )
    except e2e.Failure as exc:
        reason = first_line(str(exc))
        return [Item(MISSING, f"browser build (e2e stage): {reason}", install)]
    arch = os.uname().machine
    recorded = dict(declaration.browser_sha256).get(arch)
    if recorded is None:
        digest = (
            ".venv/bin/python -I -B tools/prism/e2e-check.py digest "
            ".venv/bin/playwright .venv/ms-playwright"
        )
        text = f"browser build: {e2e.DECLARATION} records no sha256 for {arch}"
        return [Item(WRONG_VALUE, text, digest)]
    if measured != recorded:
        text = f"browser build at {location} measures {measured}, not {recorded}"
        return [Item(WRONG_VERSION, text, install)]
    return [Item(OK, f"browser build {revision}, digest matches")]


def parse_args(argv: Sequence[str]) -> Args:
    if len(argv) < 6:
        raise Usage(USAGE)
    home, tmpdir, browsers, timeout = argv[1:5]
    pins: dict[str, str] = {}
    for pair in argv[5:]:
        name, sep, value = pair.partition("=")
        if not sep or not value or name in pins:
            raise Usage(f"bad pin {pair!r}; {USAGE}")
        pins[name] = value
    if set(pins) != PIN_NAMES:
        raise Usage(f"the pins must be exactly the set below; {USAGE}")
    if not timeout.isdecimal() or int(timeout) < 1:
        raise Usage(f"bad timeout {timeout!r}; {USAGE}")
    return Args(home, tmpdir, browsers, int(timeout), pins)


def run_checks(args: Args) -> list[Item]:
    """In the order INSTALL.md installs things, so the fixes run top to bottom."""
    return [
        *check_user(args),
        *check_platform(args),
        *check_git(args),
        *check_node(args),
        *check_python3(args),
        *check_present(args),
        *check_base(args),
        *check_ca(args),
        *check_tmpdir(args),
        *check_identity(args),
        *check_gitleaks(args),
        *check_uv(args),
        *check_markdownlint(args),
        *check_hooks(args),
        *check_push_guard(args),
        *check_venv_python(args),
        *check_venv_sync(args),
        *check_venv_tools(args),
        *check_graph_tool(args),
        *check_browser(args),
    ]


def main(argv: Sequence[str]) -> int:
    try:
        args = parse_args(argv)
    except Usage as exc:
        print(f"doctor: FAIL - {exc}", file=sys.stderr)
        return 2
    os.chdir(ROOT)
    items = run_checks(args)
    for item in items:
        print(item.line(), flush=True)
    bad = [item for item in items if item.status != OK]
    if bad:
        print(
            f"doctor: FAIL - {len(bad)} of {len(items)} items need a fix; run each "
            "fix above, then make doctor again",
            file=sys.stderr,
        )
        return 1
    print(f"doctor: OK - {len(items)} items; not checked: {NOT_CHECKED}")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
