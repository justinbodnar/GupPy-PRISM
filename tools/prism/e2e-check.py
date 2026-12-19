"""Browser end-to-end checker for `make e2e` (ADR-0013).

The Makefile runs it from the repository root, under an emptied environment,
with the locked interpreter in isolated mode (-I: no cwd, PYTHONPATH or user
site on sys.path; -B: no bytecode):

    .venv/bin/python -I -B tools/prism/e2e-check.py gate \
        TMP GIT PLAYWRIGHT PLAYWRIGHT_VERSION PYTEST PYTEST_VERSION BROWSERS

TMP is the stage's temp dir (home/ and tmp/ inside it), which an EXIT trap
removes. GIT, PLAYWRIGHT and PYTEST are the executables the Makefile checked;
BROWSERS is the fixed, absolute browser directory ($(CURDIR)/.venv/ms-playwright).

1. The declaration, tools/prism/e2e.toml, must parse and hold exactly the keys
   ADR-0013 allows. It says whether the project serves a browser UI.
2. git lists the worktree: tracked and untracked files, minus ignored ones,
   with the GIT_INDEX_FILE a commit hook passes.
3. The UI tripwire. The tree shows a UI when it has any path under tests/e2e/
   (U1), a file under src/ that a browser renders or runs (U2), or a Python
   file under src/ that imports a web-serving module (U3). A Python file under
   src/ that cannot be read or parsed fails.
4. ui = false: any U1-U3 finding fails. Otherwise the check passes, says that
   no spec ran and no browser was launched, and nothing else runs.
5. ui = true, the activated path:
   - the specs: tests/e2e/ holds only tests/e2e/e2e_<name>.py files, among them
     e2e_golden_path.py and e2e_error_path.py, and each defines a test. No spec
     may load a pytest plugin or choose another or a remote browser (channel=,
     executable_path=, connect, connect_over_cdp, launch_server,
     launch_persistent_context, **kwargs into launch);
   - pytest must report the pinned version, and tools/prism/e2e-pytest.ini must
     exist;
   - the browser: the pinned Playwright names where its chromium-headless-shell
     build must be (install --dry-run, which downloads nothing). That must be
     under BROWSERS, complete (INSTALLATION_COMPLETE), and match the sha256
     the declaration records for this machine (the download is unhashed);
   - the server: the declared argv starts on a free 127.0.0.1 port and must
     answer GET ready_path with a 2xx or 3xx within ready_timeout seconds;
   - pytest runs exactly the spec files with tools/prism/e2e-pytest.ini, no
     conftest.py, no cache and a JUnit report, within run_timeout seconds;
   - the verdict: pytest exits 0, the report lists no failure, error or skip
     (xfail included), and every test the specs define ran and passed, with
     nothing else in the report.
   The server's and pytest's process groups are always stopped.

Every child gets an environment built from nothing (PATH starting with the
venv's bin directory, HOME, XDG_CACHE_HOME and TMPDIR inside TMP, C.UTF-8, no
bytecode) plus the few variables ADR-0013 names for it, so no PWDEBUG,
PLAYWRIGHT_*, npm_config_*, SELENIUM_*, NODE_OPTIONS, PYTEST_*, proxy or
display variable reaches it.

    .venv/bin/python -I -B tools/prism/e2e-check.py digest PLAYWRIGHT BROWSERS

prints the sha256 of the installed build, the value an activated declaration
records for this machine (ADR-0013).

    .venv/bin/python -I -B tools/prism/e2e-check.py launch PLAYWRIGHT BROWSERS

launches that build once, headless and offline, and has it render a page: a
build that is present but cannot start, as on a host missing the browser's
system libraries, fails here instead of in a spec (ADR-0058). It writes only
its own temp dir, never under BROWSERS.

Stdlib only. Exit status: 0 pass, 1 fail, 2 usage error.
"""

import ast
import contextlib
import hashlib
import html.parser
import http.client
import os
import posixpath
import re
import signal
import socket
import subprocess
import sys
import tempfile
import time
import tomllib
import types
from collections.abc import Sequence
from dataclasses import dataclass, field

NAME = "e2e-check"
DECLARATION = "tools/prism/e2e.toml"
PYTEST_INI = "tools/prism/e2e-pytest.ini"
SPEC_DIR = "tests/e2e/"
SPEC_FILE = re.compile(r"^tests/e2e/(e2e_[a-z0-9_]+)\.py$")
SPEC_MODULE = re.compile(r"^e2e_[a-z0-9_]+$")
GOLDEN = "tests/e2e/e2e_golden_path.py"
ERROR = "tests/e2e/e2e_error_path.py"
# U2: files a browser renders or runs.
UI_SUFFIXES = frozenset(
    {
        ".html",
        ".htm",
        ".xhtml",
        ".css",
        ".js",
        ".mjs",
        ".cjs",
        ".jsx",
        ".ts",
        ".tsx",
        ".vue",
        ".svelte",
    }
)
# U3: modules that serve HTTP to a browser. A dotted import matches a module
# when it is the module or one of its submodules. Template engines and HTTP
# clients are not here: each has common uses without a UI.
UI_MODULES = (
    "aiohttp.web",
    "bottle",
    "cherrypy",
    "dash",
    "django",
    "falcon",
    "fastapi",
    "flask",
    "gradio",
    "gunicorn",
    "http.server",
    "hypercorn",
    "litestar",
    "nicegui",
    "panel",
    "pyramid",
    "quart",
    "reflex",
    "sanic",
    "shiny",
    "solara",
    "starlette",
    "streamlit",
    "tornado.httpserver",
    "tornado.web",
    "twisted.web",
    "uvicorn",
    "waitress",
    "werkzeug",
    "wsgiref.simple_server",
)
ACTIVATED_KEYS = frozenset(
    {"ui", "server", "ready_path", "ready_timeout", "run_timeout", "browser_sha256"}
)
ARCHES = frozenset({"x86_64", "aarch64"})
SHA256 = re.compile(r"^[0-9a-f]{64}$")
PLACEHOLDER = re.compile(r"\{([^{}]*)\}")
PLACEHOLDERS = frozenset({"python", "port"})
# A path, then up to 255 printable ASCII characters: no space, no control.
READY_PATH = re.compile(r"^/[!-~]{0,255}$")
READY_TIMEOUT = (1, 300)
RUN_TIMEOUT = (1, 3600)
SERVER_ARGS = 32
# Empty marker files Playwright writes into a build; never part of the digest.
MARKERS = frozenset({"INSTALLATION_COMPLETE", "DEPENDENCIES_VALIDATED"})
SHELL_TITLE = re.compile(
    r"^Chrome Headless Shell (\S+) \(playwright chromium-headless-shell v([0-9]+)\)$"
)
INSTALL_LOCATION = re.compile(r"^\s+Install location:\s+(\S.*?)\s*$")
FORBIDDEN_KEYWORDS = frozenset({"channel", "executable_path"})
FORBIDDEN_CALLS = frozenset(
    {"connect_over_cdp", "launch_server", "launch_persistent_context"}
)
BROWSER_TYPES = frozenset({"chromium", "firefox", "webkit"})
DEAD_PROXY = "http://127.0.0.1:9"
NO_PROXY = "127.0.0.1,localhost,::1"
INSTALL_COMMAND = (
    'PLAYWRIGHT_BROWSERS_PATH="$PWD/.venv/ms-playwright" '
    ".venv/bin/playwright install --only-shell chromium"
)
CHILD_TIMEOUT = 120
KILL_GRACE = 5.0
LOG_TAIL = 40
USAGE = (
    "usage: e2e-check.py gate TMP GIT PLAYWRIGHT PLAYWRIGHT_VERSION PYTEST "
    "PYTEST_VERSION BROWSERS\n"
    "       e2e-check.py digest PLAYWRIGHT BROWSERS\n"
    "       e2e-check.py launch PLAYWRIGHT BROWSERS"
)
# Run by the venv's interpreter beside PLAYWRIGHT: one headless launch that renders a
# page set from a string, so it needs no network and no server.
LAUNCH_SCRIPT = """\
from playwright.sync_api import sync_playwright
with sync_playwright() as driver:
    browser = driver.chromium.launch()
    page = browser.new_page()
    page.set_content("<p id=probe>launched</p>")
    print(page.inner_text("#probe"))
    browser.close()
"""
LIBRARIES_HINT = (
    "a host missing the browser's system libraries fails here; "
    ".venv/bin/playwright install-deps --dry-run chromium-headless-shell lists the "
    "packages, which a root shell installs"
)


class Failure(Exception):
    """A problem that fails the check; the message is printed."""


@dataclass(frozen=True)
class Declaration:
    """tools/prism/e2e.toml, validated."""

    ui: bool
    server: tuple[str, ...] = ()
    ready_path: str = "/"
    ready_timeout: int = 0
    run_timeout: int = 0
    browser_sha256: tuple[tuple[str, str], ...] = ()


@dataclass(frozen=True)
class Spec:
    """One spec file and the tests it defines: (class name or "", function)."""

    path: str
    tests: frozenset[tuple[str, str]]


@dataclass
class Case:
    """One <testcase> of the JUnit report and its failure/error/skipped tags."""

    classname: str
    name: str
    outcomes: list[str] = field(default_factory=list)


def fail(problems: Sequence[str]) -> Failure:
    """One Failure listing every problem."""
    return Failure("\n".join(f"{NAME}: FAIL - {problem}" for problem in problems))


def run(argv: Sequence[str], env: dict[str, str]) -> subprocess.CompletedProcess[bytes]:
    """Run a child with exactly `env`; a hang or a failure to start fails."""
    try:
        return subprocess.run(
            list(argv),
            stdin=subprocess.DEVNULL,
            capture_output=True,
            env=env,
            timeout=CHILD_TIMEOUT,
            check=False,
        )
    except subprocess.TimeoutExpired:
        raise fail([f"{argv[0]} did not finish within {CHILD_TIMEOUT} s"]) from None
    except OSError as exc:
        raise fail([f"cannot run {argv[0]} ({exc.strerror})"]) from None


def indented(data: bytes) -> str:
    """Child output as text, indented for the report."""
    lines = data.decode("utf-8", "replace").strip().splitlines()
    return "\n".join(f"    {line}" for line in lines)


def child_env(tmp: str, venv_bin: str) -> dict[str, str]:
    """The environment every child starts from; nothing else is inherited."""
    home = os.path.join(tmp, "home")
    return {
        "PATH": os.pathsep.join((venv_bin, "/usr/bin", "/bin")),
        "HOME": home,
        "XDG_CACHE_HOME": os.path.join(home, ".cache"),
        "TMPDIR": os.path.join(tmp, "tmp"),
        "LANG": "C.UTF-8",
        "LC_ALL": "C.UTF-8",
        "PYTHONDONTWRITEBYTECODE": "1",
        "PYTHONNOUSERSITE": "1",
        "NO_COLOR": "1",
    }


def dead_proxy() -> dict[str, str]:
    """Proxy variables that send any non-loopback HTTP(S) to a closed port."""
    env: dict[str, str] = {}
    for name in ("http_proxy", "https_proxy", "all_proxy"):
        env[name] = DEAD_PROXY
        env[name.upper()] = DEAD_PROXY
    env["no_proxy"] = NO_PROXY
    env["NO_PROXY"] = NO_PROXY
    return env


def git_env(tmp: str) -> dict[str, str]:
    """git's environment: no user or system config, the hook's index if set."""
    env = {
        "PATH": "/usr/bin:/bin",
        "HOME": os.path.join(tmp, "home"),
        "LANG": "C.UTF-8",
        "GIT_CONFIG_NOSYSTEM": "1",
    }
    index = os.environ.get("GIT_INDEX_FILE")
    if index:
        env["GIT_INDEX_FILE"] = index
    return env


def int_in(value: object, bounds: tuple[int, int]) -> bool:
    """An integer (never a boolean) within the inclusive bounds."""
    return type(value) is int and bounds[0] <= value <= bounds[1]


def load_declaration() -> Declaration:
    """Read and validate tools/prism/e2e.toml; every problem is listed."""
    path = DECLARATION
    if not os.path.isfile(path):
        raise fail(
            [
                f"{path} not found: it must declare whether this project serves a "
                "browser UI (ui = false or ui = true; ADR-0013)"
            ]
        )
    try:
        with open(path, "rb") as handle:
            data = tomllib.load(handle)
    except (OSError, UnicodeDecodeError, tomllib.TOMLDecodeError) as exc:
        raise fail([f"{path} is not valid TOML ({exc})"]) from None
    table = data.get("e2e")
    if set(data) != {"e2e"} or not isinstance(table, dict):
        found = ", ".join(sorted(data)) or "nothing"
        raise fail([f"{path} must hold exactly one table, [e2e] (found: {found})"])
    ui = table.get("ui")
    if type(ui) is not bool:
        raise fail(
            [f"{path}: [e2e] ui must be true or false (a TOML boolean), not {ui!r}"]
        )
    if not ui:
        extra = sorted(set(table) - {"ui"})
        if extra:
            raise fail(
                [
                    f"{path}: with ui = false, [e2e] allows no other key; found "
                    f"{', '.join(extra)}"
                ]
            )
        return Declaration(ui=False)
    problems: list[str] = []
    missing = sorted(ACTIVATED_KEYS - set(table))
    extra = sorted(set(table) - ACTIVATED_KEYS)
    if missing:
        problems.append(f"{path}: ui = true needs {', '.join(missing)} (ADR-0013)")
    if extra:
        problems.append(f"{path}: [e2e] has unknown keys {', '.join(extra)}")
    server = table.get("server", [])
    argv: list[str] = []
    if (
        not isinstance(server, list)
        or not 1 <= len(server) <= SERVER_ARGS
        or not all(isinstance(arg, str) and arg and "\0" not in arg for arg in server)
    ):
        problems.append(
            f"{path}: server must be a list of 1 to {SERVER_ARGS} non-empty strings "
            "(an argv; no shell)"
        )
    else:
        argv = [str(arg) for arg in server]
        for arg in argv:
            names = set(PLACEHOLDER.findall(arg))
            rest = PLACEHOLDER.sub("", arg)
            if names - PLACEHOLDERS or "{" in rest or "}" in rest:
                problems.append(
                    f"{path}: server argument {arg!r}: the only placeholders are "
                    "{python} and {port}"
                )
    ready_path = table.get("ready_path", "/")
    if not isinstance(ready_path, str) or not READY_PATH.match(ready_path):
        problems.append(
            f"{path}: ready_path must start with / and hold at most 255 more "
            "printable characters, no space"
        )
    ready_timeout = table.get("ready_timeout", READY_TIMEOUT[1])
    if not int_in(ready_timeout, READY_TIMEOUT):
        problems.append(
            f"{path}: ready_timeout must be an integer from {READY_TIMEOUT[0]} to "
            f"{READY_TIMEOUT[1]} (seconds), not {ready_timeout!r}"
        )
    run_timeout = table.get("run_timeout", RUN_TIMEOUT[1])
    if not int_in(run_timeout, RUN_TIMEOUT):
        problems.append(
            f"{path}: run_timeout must be an integer from {RUN_TIMEOUT[0]} to "
            f"{RUN_TIMEOUT[1]} (seconds), not {run_timeout!r}"
        )
    digests = table.get("browser_sha256", {})
    pairs: list[tuple[str, str]] = []
    if (
        not isinstance(digests, dict)
        or not digests
        or not all(
            key in ARCHES and isinstance(value, str) and SHA256.match(value)
            for key, value in digests.items()
        )
    ):
        problems.append(
            f"{path}: [e2e.browser_sha256] must map x86_64 and/or aarch64 to a "
            "64-character lowercase hex sha256 (record it with: .venv/bin/python -I "
            "-B tools/prism/e2e-check.py digest .venv/bin/playwright "
            ".venv/ms-playwright)"
        )
    else:
        pairs = sorted((str(key), str(value)) for key, value in digests.items())
    if problems:
        raise fail(problems)
    return Declaration(
        ui=True,
        server=tuple(argv),
        ready_path=str(ready_path),
        ready_timeout=int(ready_timeout),
        run_timeout=int(run_timeout),
        browser_sha256=tuple(pairs),
    )


def list_files(git: str, tmp: str) -> list[str]:
    """Every file in the worktree that git lists, sorted."""
    result = run(
        [
            git,
            "-c",
            "core.excludesFile=/dev/null",
            "ls-files",
            "-z",
            "--cached",
            "--others",
            "--exclude-standard",
        ],
        git_env(tmp),
    )
    if result.returncode != 0:
        raise fail(
            [
                f"git ls-files exited {result.returncode} (is this a git work "
                f"tree?):\n{indented(result.stderr)}"
            ]
        )
    return sorted({os.fsdecode(path) for path in result.stdout.split(b"\0") if path})


def parse(path: str) -> ast.Module:
    """A Python file's AST; Failure-friendly errors are the caller's."""
    with open(path, "rb") as handle:
        return ast.parse(handle.read(), filename=path)


def imported(tree: ast.AST) -> list[tuple[int, str]]:
    """(line, dotted name) for every absolute import; `from a import b` gives
    both a and a.b."""
    found: list[tuple[int, str]] = []
    for node in ast.walk(tree):
        if isinstance(node, ast.Import):
            found.extend((node.lineno, alias.name) for alias in node.names)
        elif isinstance(node, ast.ImportFrom) and node.level == 0 and node.module:
            found.append((node.lineno, node.module))
            found.extend(
                (node.lineno, f"{node.module}.{alias.name}") for alias in node.names
            )
    return found


def ui_module(name: str) -> str | None:
    """The web-serving module a dotted import name falls under, if any."""
    for module in UI_MODULES:
        if name == module or name.startswith(module + "."):
            return module
    return None


def tripwire(files: Sequence[str]) -> list[str]:
    """Every sign of a browser UI in the tree (U1-U3)."""
    found: list[str] = []
    problems: list[str] = []
    for path in files:
        if path.startswith(SPEC_DIR):
            found.append(
                f"U1 {path}: a browser spec (only a project with a UI has one)"
            )
            continue
        if not path.startswith("src/"):
            continue
        suffix = posixpath.splitext(path)[1].lower()
        if suffix in UI_SUFFIXES:
            found.append(f"U2 {path}: a file a browser renders or runs ({suffix})")
        elif suffix == ".py":
            try:
                tree = parse(path)
            except (OSError, SyntaxError, ValueError) as exc:
                problems.append(
                    f"{path} cannot be read or parsed ({exc}), so the UI check "
                    "cannot see its imports"
                )
                continue
            seen: set[tuple[int, str]] = set()
            for line, name in imported(tree):
                module = ui_module(name)
                if module and (line, module) not in seen:
                    seen.add((line, module))
                    found.append(
                        f"U3 {path}:{line}: imports {module}, which serves HTTP to a "
                        "browser"
                    )
    if problems:
        raise fail(problems)
    return found


def inventory(tree: ast.Module) -> frozenset[tuple[str, str]]:
    """The tests a spec defines, as pytest collects them by default: module
    level test* functions and test* methods of top-level Test* classes."""
    tests: set[tuple[str, str]] = set()
    for node in tree.body:
        if isinstance(node, (ast.FunctionDef, ast.AsyncFunctionDef)):
            if node.name.startswith("test"):
                tests.add(("", node.name))
        elif isinstance(node, ast.ClassDef) and node.name.startswith("Test"):
            for item in node.body:
                if isinstance(
                    item, (ast.FunctionDef, ast.AsyncFunctionDef)
                ) and item.name.startswith("test"):
                    tests.add((node.name, item.name))
    return frozenset(tests)


def spec_rules(tree: ast.AST, path: str) -> list[str]:
    """What a spec may not do: load a plugin, or pick a browser other than the
    pinned build (another executable, a channel, a remote browser)."""
    problems: list[str] = []
    for node in ast.walk(tree):
        targets: list[ast.expr] = []
        if isinstance(node, ast.Assign):
            targets = node.targets
        elif isinstance(node, (ast.AnnAssign, ast.AugAssign)):
            targets = [node.target]
        for target in targets:
            if isinstance(target, ast.Name) and target.id == "pytest_plugins":
                problems.append(
                    f"{path}:{target.lineno}: pytest_plugins loads a plugin into the "
                    "run"
                )
        if not isinstance(node, ast.Call):
            continue
        for keyword in node.keywords:
            if keyword.arg in FORBIDDEN_KEYWORDS:
                problems.append(
                    f"{path}:{node.lineno}: {keyword.arg}= picks a browser other than "
                    "the pinned build"
                )
        func = node.func
        if not isinstance(func, ast.Attribute):
            continue
        if func.attr in FORBIDDEN_CALLS:
            problems.append(
                f"{path}:{node.lineno}: {func.attr}() runs a browser the gate does "
                "not pin"
            )
        elif (
            func.attr == "connect"
            and isinstance(func.value, ast.Attribute)
            and func.value.attr in BROWSER_TYPES
        ):
            problems.append(
                f"{path}:{node.lineno}: {func.value.attr}.connect() drives a remote "
                "browser the gate does not pin"
            )
        elif func.attr == "launch" and any(k.arg is None for k in node.keywords):
            problems.append(
                f"{path}:{node.lineno}: **kwargs into launch() can carry a browser "
                "choice; pass no browser options"
            )
    return problems


def load_specs(files: Sequence[str]) -> list[Spec]:
    """The spec files, their rules and their tests; every problem is listed."""
    problems: list[str] = []
    specs: list[Spec] = []
    entries = [path for path in files if path.startswith(SPEC_DIR)]
    for path in entries:
        if not SPEC_FILE.match(path):
            problems.append(
                f"{path}: tests/e2e/ may hold only tests/e2e/e2e_<name>.py spec files "
                "(no conftest.py, __init__.py, test_*.py, subdirectory or data file; "
                "ADR-0013)"
            )
    for required, kind in ((GOLDEN, "golden-path"), (ERROR, "error-path")):
        if required not in entries:
            problems.append(
                f"{required} is missing: a project with ui = true needs its {kind} "
                "spec (ADR-0013)"
            )
    for path in entries:
        if not SPEC_FILE.match(path):
            continue
        try:
            tree = parse(path)
        except (OSError, SyntaxError, ValueError) as exc:
            problems.append(f"{path} cannot be read or parsed ({exc})")
            continue
        problems.extend(spec_rules(tree, path))
        tests = inventory(tree)
        if not tests:
            problems.append(
                f"{path} defines no test (a module-level test_* function, or test_* "
                "methods of a Test* class)"
            )
        specs.append(Spec(path, tests))
    if problems:
        raise fail(problems)
    return specs


def check_pytest(pytest: str, version: str, env: dict[str, str]) -> None:
    """pytest must report the pinned version; the e2e ini must exist."""
    result = run([pytest, "--version"], env)
    first = result.stdout.decode("utf-8", "replace").strip().splitlines()[:1]
    found = first[0].removeprefix("pytest ") if first else ""
    if result.returncode != 0 or found != version:
        raise fail(
            [f"{pytest} reports version {found!r}; the pinned version is {version}"]
        )
    if not os.path.isfile(PYTEST_INI):
        raise fail([f"{PYTEST_INI} not found"])


def browser_build(
    playwright: str, browsers: str, env: dict[str, str]
) -> tuple[str, str, str]:
    """(browser version, revision, install location) of the pinned Playwright's
    chromium-headless-shell build, from `install --dry-run` (no download)."""
    dry_env = dict(env)
    dry_env["PLAYWRIGHT_BROWSERS_PATH"] = browsers
    argv = [playwright, "install", "--dry-run", "--only-shell", "chromium"]
    result = run(argv, dry_env)
    if result.returncode != 0:
        raise fail(
            [
                f"{' '.join(argv)} exited {result.returncode}:\n"
                f"{indented(result.stdout + result.stderr)}"
            ]
        )
    lines = result.stdout.decode("utf-8", "replace").splitlines()
    blocks: list[tuple[str, str, str]] = []
    for index, line in enumerate(lines):
        title = SHELL_TITLE.match(line)
        if not title:
            continue
        for follow in lines[index + 1 :]:
            if not follow.strip():
                break
            where = INSTALL_LOCATION.match(follow)
            if where:
                blocks.append((title.group(1), title.group(2), where.group(1)))
                break
    if len(blocks) != 1:
        raise fail(
            [
                "cannot read the chromium-headless-shell build and its install "
                f"location from {' '.join(argv)}:\n{indented(result.stdout)}"
            ]
        )
    version, revision, location = blocks[0]
    expected = os.path.join(browsers, f"chromium_headless_shell-{revision}")
    if location != expected:
        raise fail(
            [
                f"the pinned playwright puts chromium-headless-shell {revision} at "
                f"{location}, not at {expected}"
            ]
        )
    return version, revision, location


def sha256_file(path: str) -> str:
    """The sha256 of a file's content."""
    digest = hashlib.sha256()
    with open(path, "rb") as handle:
        for chunk in iter(lambda: handle.read(1 << 20), b""):
            digest.update(chunk)
    return digest.hexdigest()


def build_digest(directory: str) -> str:
    """sha256 over a build: one line per regular file ("f <sha256> <path>") or
    symlink ("l <target> <path>"), sorted by path as bytes, the two top-level
    marker files left out. File modes are not hashed."""
    lines: list[tuple[bytes, str]] = []
    pending = [""]
    while pending:
        rel = pending.pop()
        with os.scandir(os.path.join(directory, rel) if rel else directory) as found:
            for entry in found:
                child = posixpath.join(rel, entry.name) if rel else entry.name
                if not rel and entry.name in MARKERS:
                    continue
                if "\n" in child:
                    raise fail([f"{directory}: a file name holds a newline: {child!r}"])
                if entry.is_symlink():
                    lines.append(
                        (os.fsencode(child), f"l {os.readlink(entry.path)} {child}\n")
                    )
                elif entry.is_dir(follow_symlinks=False):
                    pending.append(child)
                elif entry.is_file(follow_symlinks=False):
                    lines.append(
                        (os.fsencode(child), f"f {sha256_file(entry.path)} {child}\n")
                    )
                else:
                    raise fail(
                        [
                            f"{directory}/{child} is not a regular file, directory or "
                            "symlink"
                        ]
                    )
    total = hashlib.sha256()
    for _, line in sorted(lines):
        total.update(os.fsencode(line))
    return total.hexdigest()


def installed_build(
    playwright: str, browsers: str, env: dict[str, str]
) -> tuple[str, str, str, str]:
    """(version, revision, location, sha256) of the installed pinned build."""
    version, revision, location = installed_location(playwright, browsers, env)
    return version, revision, location, build_digest(location)


def installed_location(
    playwright: str, browsers: str, env: dict[str, str]
) -> tuple[str, str, str]:
    """(version, revision, location) of the pinned build, which must be installed and
    complete."""
    version, revision, location = browser_build(playwright, browsers, env)
    if not os.path.isdir(location):
        raise fail(
            [
                f"chromium-headless-shell {revision} ({version}), the build the pinned "
                f"playwright needs, is not installed at {location}. Install it (an "
                f"unhashed download, approval-gated; ADR-0013): {INSTALL_COMMAND}"
            ]
        )
    if not os.path.isfile(os.path.join(location, "INSTALLATION_COMPLETE")):
        raise fail(
            [
                f"{location} has no INSTALLATION_COMPLETE marker: a partial install. "
                f"Remove it and install again: {INSTALL_COMMAND}"
            ]
        )
    return version, revision, location


def free_port() -> int:
    """A free TCP port on 127.0.0.1."""
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as sock:
        sock.bind(("127.0.0.1", 0))
        port: int = sock.getsockname()[1]
        return port


def exited(proc: subprocess.Popen[bytes]) -> bool:
    """True once the process has exited. It is not reaped, so its pid, which
    is also its process group id, cannot be reused before stop() reaps it."""
    if proc.returncode is not None:
        return True
    return (
        os.waitid(os.P_PID, proc.pid, os.WEXITED | os.WNOHANG | os.WNOWAIT) is not None
    )


def stop(proc: subprocess.Popen[bytes]) -> int:
    """Stop the process's group (SIGTERM, then SIGKILL after KILL_GRACE, so no
    straggler survives) and reap the leader; returns its exit status."""
    if proc.returncode is None:
        if not exited(proc):
            with contextlib.suppress(ProcessLookupError):
                os.killpg(proc.pid, signal.SIGTERM)
            deadline = time.monotonic() + KILL_GRACE
            while not exited(proc) and time.monotonic() < deadline:
                time.sleep(0.05)
        with contextlib.suppress(ProcessLookupError):
            os.killpg(proc.pid, signal.SIGKILL)
    return proc.wait()


def tail(path: str) -> str:
    """The last LOG_TAIL lines of a log, indented."""
    try:
        with open(path, "rb") as handle:
            data = handle.read()
    except OSError:
        return "    (no log)"
    lines = data.decode("utf-8", "replace").splitlines()[-LOG_TAIL:]
    return "\n".join(f"    {line}" for line in lines) or "    (empty log)"


def start_server(
    argv: Sequence[str], env: dict[str, str], log: str
) -> subprocess.Popen[bytes]:
    """Start the declared server in its own session, output to `log`."""
    try:
        with open(log, "wb") as handle:
            return subprocess.Popen(
                list(argv),
                stdin=subprocess.DEVNULL,
                stdout=handle,
                stderr=subprocess.STDOUT,
                env=env,
                start_new_session=True,
            )
    except OSError as exc:
        raise fail([f"cannot start the server {argv[0]} ({exc.strerror})"]) from None


def wait_ready(
    proc: subprocess.Popen[bytes], port: int, path: str, timeout: int, log: str
) -> None:
    """Poll GET http://127.0.0.1:<port><path> until a 2xx or 3xx answers."""
    deadline = time.monotonic() + timeout
    last = "no answer"
    while True:
        if exited(proc):
            status = stop(proc)
            raise fail(
                [
                    f"the server exited (status {status}) before it answered GET "
                    f"{path}; its log:\n{tail(log)}"
                ]
            )
        conn = http.client.HTTPConnection("127.0.0.1", port, timeout=1)
        try:
            conn.request("GET", path)
            response = conn.getresponse()
            response.read()
            if 200 <= response.status < 400:
                return
            last = f"HTTP {response.status}"
        except (OSError, http.client.HTTPException) as exc:
            last = type(exc).__name__
        finally:
            conn.close()
        if time.monotonic() >= deadline:
            raise fail(
                [
                    f"the server did not answer GET {path} on 127.0.0.1:{port} with a "
                    f"2xx or 3xx within ready_timeout = {timeout} s (last: {last}); its "
                    f"log:\n{tail(log)}"
                ]
            )
        time.sleep(0.1)


def run_specs(argv: Sequence[str], env: dict[str, str], timeout: int) -> int | None:
    """Run pytest in its own session; its output passes through. Returns its
    exit status, or None when it ran past `timeout` and was stopped."""
    try:
        proc = subprocess.Popen(
            list(argv), stdin=subprocess.DEVNULL, env=env, start_new_session=True
        )
    except OSError as exc:
        raise fail([f"cannot run {argv[0]} ({exc.strerror})"]) from None
    deadline = time.monotonic() + timeout
    timed_out = False
    try:
        while not exited(proc):
            if time.monotonic() >= deadline:
                timed_out = True
                break
            time.sleep(0.1)
    finally:
        status = stop(proc)
    if timed_out:
        # pytest was stopped mid-line; start the verdict on a line of its own.
        print(flush=True)
        return None
    return status


class JUnitReport(html.parser.HTMLParser):
    """pytest's JUnit XML report: suites, cases and each case's failure, error
    and skipped elements. bandit blocks every stdlib XML parser (B405-B409), so
    this reads the tags with the stdlib tokenizer; pytest writes the file."""

    def __init__(self) -> None:
        super().__init__(convert_charrefs=True)
        self.stack: list[str] = []
        self.suites: list[dict[str, str]] = []
        self.cases: list[Case] = []
        self.problems: list[str] = []

    def handle_starttag(self, tag: str, attrs: list[tuple[str, str | None]]) -> None:
        self.element(tag, attrs)
        self.stack.append(tag)

    def handle_startendtag(self, tag: str, attrs: list[tuple[str, str | None]]) -> None:
        self.element(tag, attrs)

    def handle_endtag(self, tag: str) -> None:
        if not self.stack or self.stack[-1] != tag:
            self.problems.append(f"the report closes <{tag}> out of order")
            return
        self.stack.pop()

    def element(self, tag: str, attrs: list[tuple[str, str | None]]) -> None:
        values = {key: value or "" for key, value in attrs}
        parent = self.stack[-1] if self.stack else ""
        if tag == "testsuites" and parent:
            self.problems.append("the report nests <testsuites>")
        elif tag == "testsuite":
            if parent != "testsuites":
                self.problems.append(
                    "the report has a <testsuite> outside <testsuites>"
                )
            self.suites.append(values)
        elif tag == "testcase":
            if parent != "testsuite":
                self.problems.append("the report has a <testcase> outside <testsuite>")
            self.cases.append(Case(values.get("classname", ""), values.get("name", "")))
        elif tag in ("failure", "error", "skipped"):
            if parent != "testcase" or not self.cases:
                self.problems.append(f"the report has a <{tag}> outside a <testcase>")
            else:
                message = values.get("message", "").strip()
                self.cases[-1].outcomes.append(f"{tag}: {message}" if message else tag)


def case_key(case: Case) -> tuple[str, str, str] | None:
    """(spec path, class, function) of a testcase, or None for any other shape."""
    parts = case.classname.split(".")
    if len(parts) not in (3, 4) or parts[:2] != ["tests", "e2e"]:
        return None
    if not SPEC_MODULE.match(parts[2]):
        return None
    function = case.name.split("[", 1)[0]
    if not function:
        return None
    return (f"tests/e2e/{parts[2]}.py", parts[3] if len(parts) == 4 else "", function)


def verdict(report: str, specs: Sequence[Spec]) -> int:
    """Every spec test ran and passed, and the report holds nothing else;
    returns the number of testcases."""
    try:
        with open(report, encoding="utf-8") as handle:
            text = handle.read()
    except (OSError, UnicodeDecodeError) as exc:
        raise fail([f"pytest wrote no readable JUnit report ({exc})"]) from None
    parser = JUnitReport()
    parser.feed(text)
    parser.close()
    problems = list(parser.problems)
    if parser.stack:
        problems.append(f"the report leaves <{parser.stack[-1]}> open")
    if len(parser.suites) != 1:
        problems.append(f"the report has {len(parser.suites)} <testsuite>s, not 1")
    else:
        suite = parser.suites[0]
        counts = {
            key: suite.get(key, "")
            for key in ("tests", "errors", "failures", "skipped")
        }
        if not all(value.isdigit() for value in counts.values()):
            problems.append(
                f"the report's <testsuite> counts are not numbers: {counts}"
            )
        elif (
            counts["errors"] != "0"
            or counts["failures"] != "0"
            or counts["skipped"] != "0"
        ):
            problems.append(
                f"the report counts {counts['failures']} failed, {counts['errors']} "
                f"errored and {counts['skipped']} skipped or xfailed specs"
            )
        elif int(counts["tests"]) != len(parser.cases):
            problems.append(
                f"the report counts {counts['tests']} tests but lists "
                f"{len(parser.cases)}"
            )
    if not parser.cases:
        problems.append("the report lists no testcase")
    expected = {(spec.path, cls, func) for spec in specs for cls, func in spec.tests}
    reported: set[tuple[str, str, str]] = set()
    for case in parser.cases:
        label = f"{case.classname}::{case.name}"
        for outcome in case.outcomes:
            problems.append(f"{label}: {outcome}")
        key = case_key(case)
        if key is None or key not in expected:
            problems.append(
                f"{label}: not a test the checker found in tests/e2e/ (the report "
                "must hold only the specs' tests)"
            )
        else:
            reported.add(key)
    for path, cls, func in sorted(expected - reported):
        name = f"{cls}::{func}" if cls else func
        problems.append(
            f"{path}::{name} is defined but never ran (deselected, not collected or "
            "dropped)"
        )
    passed = {key[0] for key in reported}
    for required in (GOLDEN, ERROR):
        if required not in passed:
            problems.append(f"no test from {required} ran")
    if problems:
        raise fail(problems)
    return len(parser.cases)


def plural(count: int, word: str) -> str:
    """`count word` or `count words`."""
    return f"{count} {word}" if count == 1 else f"{count} {word}s"


def activated(
    declaration: Declaration,
    files: Sequence[str],
    tmp: str,
    playwright: str,
    pytest: str,
    pytest_version: str,
    browsers: str,
    env: dict[str, str],
) -> None:
    """ui = true: specs, pins, build, server, pytest and the verdict."""
    root = os.getcwd()
    specs = load_specs(files)
    check_pytest(pytest, pytest_version, env)
    version, revision, location, measured = installed_build(playwright, browsers, env)
    arch = os.uname().machine
    recorded = dict(declaration.browser_sha256).get(arch)
    if recorded is None:
        raise fail(
            [
                f"{DECLARATION} records no browser_sha256 for this machine ({arch}); "
                f"the installed build {location} measures {measured}. Record it only "
                "after checking the install (ADR-0013)"
            ]
        )
    if measured != recorded:
        raise fail(
            [
                f"{location} measures sha256 {measured}, but {DECLARATION} records "
                f"{recorded} for {arch}: the installed build is not the recorded one "
                f"(replaced, tampered, or another download). Reinstall it "
                f"({INSTALL_COMMAND}), or record the new value after review"
            ]
        )
    port = free_port()
    base_url = f"http://127.0.0.1:{port}"
    python = os.path.join(root, ".venv", "bin", "python")
    server_argv = [
        arg.replace("{python}", python).replace("{port}", str(port))
        for arg in declaration.server
    ]
    server_env = dict(env)
    server_env["E2E_PORT"] = str(port)
    server_env["E2E_BASE_URL"] = base_url
    server_env["PYTHONPATH"] = os.path.join(root, "src")
    server_env.update(dead_proxy())
    spec_env = dict(env)
    spec_env["E2E_BASE_URL"] = base_url
    spec_env["PLAYWRIGHT_BROWSERS_PATH"] = browsers
    spec_env["PLAYWRIGHT_SKIP_VALIDATE_HOST_REQUIREMENTS"] = "1"
    spec_env["PYTEST_DISABLE_PLUGIN_AUTOLOAD"] = "1"
    spec_env["PYTHONHASHSEED"] = "0"
    spec_env["PYTHONSAFEPATH"] = "1"
    spec_env.update(dead_proxy())
    report = os.path.join(tmp, "junit.xml")
    pytest_argv = [
        pytest,
        "-c",
        PYTEST_INI,
        "--rootdir",
        root,
        "-p",
        "no:cacheprovider",
        "--noconftest",
        "--basetemp",
        os.path.join(tmp, "pytest"),
        "--junitxml",
        report,
        *[spec.path for spec in specs],
    ]
    log = os.path.join(tmp, "server.log")
    server = start_server(server_argv, server_env, log)
    try:
        wait_ready(server, port, declaration.ready_path, declaration.ready_timeout, log)
        status = run_specs(pytest_argv, spec_env, declaration.run_timeout)
    finally:
        stop(server)
    if status is None:
        raise fail(
            [
                f"the specs did not finish within run_timeout = "
                f"{declaration.run_timeout} s; pytest's process group was stopped. "
                f"The server's log:\n{tail(log)}"
            ]
        )
    if status != 0:
        hint = ": no tests were collected" if status == 5 else ""
        raise fail(
            [
                f"pytest exited {status}{hint}: the specs did not all pass (output "
                f"above). The server's log:\n{tail(log)}"
            ]
        )
    count = verdict(report, specs)
    print(
        f"{NAME}: {plural(count, 'spec')} in {plural(len(specs), 'file')} passed "
        f"against chromium-headless-shell {revision} ({version}, sha256 verified), "
        f"served on 127.0.0.1:{port}; none failed, skipped, xfailed or left unrun"
    )


def gate(args: Sequence[str]) -> int:
    """The `e2e` stage."""
    tmp, git, playwright, _playwright_version, pytest, pytest_version, browsers = args
    env = child_env(tmp, os.path.dirname(os.path.abspath(pytest)))
    declaration = load_declaration()
    files = list_files(git, tmp)
    found = tripwire(files)
    if declaration.ui:
        activated(
            declaration, files, tmp, playwright, pytest, pytest_version, browsers, env
        )
        return 0
    if found:
        raise fail(
            [
                *found,
                f"{DECLARATION} declares ui = false, but the tree shows a UI (listed "
                "above). Remove it, or activate the e2e stage: ui = true, the "
                "specs and the pinned browser build (ADR-0013)",
            ]
        )
    print(
        f"{NAME}: no UI declared ({DECLARATION}: ui = false) and none found in "
        f"{plural(len(files), 'file')} (no browser asset or web-serving import under "
        "src/, no tests/e2e/): no specs ran, no browser was launched"
    )
    return 0


def digest(args: Sequence[str]) -> int:
    """Print the sha256 of the installed pinned build, to record it."""
    playwright, browsers = args
    with tempfile.TemporaryDirectory(prefix="e2e-digest.") as tmp:
        os.mkdir(os.path.join(tmp, "home"))
        os.mkdir(os.path.join(tmp, "tmp"))
        env = child_env(tmp, os.path.dirname(os.path.abspath(playwright)))
        version, revision, location, measured = installed_build(
            playwright, os.path.abspath(browsers), env
        )
    print(f"# chromium-headless-shell {revision} ({version}) at {location}")
    print(f'{os.uname().machine} = "{measured}"')
    return 0


def launch(args: Sequence[str]) -> int:
    """Launch the installed pinned build once and have it render a page (ADR-0058)."""
    playwright, browsers = args
    with tempfile.TemporaryDirectory(prefix="e2e-launch.") as tmp:
        os.mkdir(os.path.join(tmp, "home"))
        os.mkdir(os.path.join(tmp, "tmp"))
        venv_bin = os.path.dirname(os.path.abspath(playwright))
        env = child_env(tmp, venv_bin)
        location_of = os.path.abspath(browsers)
        version, revision, location = installed_location(playwright, location_of, env)
        env.update(dead_proxy())
        env["PLAYWRIGHT_BROWSERS_PATH"] = location_of
        # Host validation would write DEPENDENCIES_VALIDATED under BROWSERS; the launch
        # below is the proof, as in the stage's own spec run.
        env["PLAYWRIGHT_SKIP_VALIDATE_HOST_REQUIREMENTS"] = "1"
        python = os.path.join(venv_bin, "python")
        result = run([python, "-I", "-B", "-c", LAUNCH_SCRIPT], env)
    if result.returncode != 0 or result.stdout.strip() != b"launched":
        raise fail(
            [
                f"chromium-headless-shell {revision} ({version}) at {location} did not "
                f"launch and render a page (exit {result.returncode}); {LIBRARIES_HINT}:\n"
                f"{indented((result.stdout + result.stderr)[-4000:])}"
            ]
        )
    print(
        f"{NAME}: OK - chromium-headless-shell {revision} ({version}) at {location} "
        "launched and rendered a page"
    )
    return 0


def on_signal(signum: int, _frame: types.FrameType | None) -> None:
    """SIGTERM/SIGHUP unwind through the finally blocks that stop the children."""
    raise SystemExit(128 + signum)


def main(argv: list[str]) -> int:
    """Check and judge; 0 pass, 1 fail, 2 usage."""
    if len(argv) == 9 and argv[1] == "gate":
        mode, args = gate, argv[2:]
    elif len(argv) == 4 and argv[1] == "digest":
        mode, args = digest, argv[2:]
    elif len(argv) == 4 and argv[1] == "launch":
        mode, args = launch, argv[2:]
    else:
        print(USAGE, file=sys.stderr)
        return 2
    signal.signal(signal.SIGTERM, on_signal)
    signal.signal(signal.SIGHUP, on_signal)
    try:
        return mode(args)
    except Failure as exc:
        print(str(exc))
        print(f"{NAME}: FAIL - fix the cause; nothing here can be skipped (ADR-0013)")
        return 1


if __name__ == "__main__":
    sys.exit(main(sys.argv))
