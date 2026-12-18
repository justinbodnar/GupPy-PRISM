"""The code-graph wrapper: context, impact, query and refresh (ADR-0015).

The tool behind it, @colbymchenry/codegraph, exits 0 when it has no answer, when
it fuzzy-matched another symbol, when it walked up to a parent directory's index
and while its index is being rebuilt, and its telemetry is on by default. This
wrapper is the only sanctioned way to run it. Only exit 0 here is an answer.

Run by the locked interpreter in isolated mode (-I: no cwd, PYTHONPATH or user
site on sys.path; -B: no bytecode). The repository is the one this file lives in,
whatever the working directory:

    .venv/bin/python -I -B tools/prism/graph-query.py context SYM [--file F] --repo NAME
    .venv/bin/python -I -B tools/prism/graph-query.py impact SYM [--file F] [--depth N] --repo NAME
    .venv/bin/python -I -B tools/prism/graph-query.py query PHRASE... [--limit N] --repo NAME

`make graph-refresh` runs the refresh mode, and `make graph-install` runs the
install-check mode after its npm ci.

A verb runs these checks in order, and the first that fails ends the run:
1. --repo names this repository's folder.
2. tools/prism/graph-tool/package.json pins one exact version, and the installed
   launcher exists.
3. A shared lock on .codegraph/prism.lock, which refresh holds exclusively, so no
   answer can come from a half-built index.
4. The tool's own status: its version is the pin, and the index is initialized,
   this repository's, complete, built by the pin, non-empty and has no pending
   change to an indexed source. A doc-only commit changes no indexed source, so it
   leaves the index current.
5. The stamp refresh wrote names this repository, this root and the pin. Only the
   stamp catches an index copied from an identical tree.
6. --file, if given, is a real file in this repository.
7. The verb runs with `--` before its argument and a time limit, and must exit 0.
8. The answer names what was asked. The tool's `node` fuzzy-matches with exit 0,
   so context requires the exact symbol; no-match text exits 4; anything else,
   including empty output, exits 1.

The tool's environment is built from nothing, so the caller cannot re-enable its
telemetry or update check, and its HOME and TMPDIR are a temp dir removed on exit.

Stdlib only. Exit status: 0 an answer from a current index; 1 the tool is missing,
wrong or failed; 2 a usage error, or a --repo or --file that names nothing here; 3
the index is missing, stale, foreign or being rebuilt; 4 no match in a current
index. Self-test: tools/prism/graph-gate-test.sh
"""

import argparse
import fcntl
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import time
from collections.abc import Sequence
from dataclasses import dataclass
from pathlib import Path

PACKAGE = "@colbymchenry/codegraph-linux-x64"
TOOL_DIR = "tools/prism/graph-tool"
INDEX_DIR = ".codegraph"
STAMP = "prism-stamp.json"
LOCK = "prism.lock"
SAFE_PATH = "/usr/bin:/bin"
SEMVER = re.compile(r"[0-9]+\.[0-9]+\.[0-9]+")
GIT_TIMEOUT = 30
QUERY_TIMEOUT = 120
BUILD_TIMEOUT = 3600
# The tool's own default of 2 dropped true dependents on the recall fixture.
DEFAULT_DEPTH = 5
DEFAULT_LIMIT = 10
EX_FAIL = 1
EX_USAGE = 2
EX_INDEX = 3
EX_NO_MATCH = 4
REFRESH = "run: make graph-refresh"
INSTALL = "run: make graph-install"
PENDING = ("added", "modified", "removed")
# The first line of a context answer: one definition, or several of one name.
ONE_HIT = re.compile(r"\*\*(?P<name>.+?)\*\* \((?P<kind>[^)]+)\)")
MANY_HITS = re.compile(r'\*\*[0-9]+ definitions named "(?P<name>.+)"\*\*')
LOCATION = re.compile(r"^\*\*Location:\*\* (?P<file>.+):[0-9]+$", re.MULTILINE)
NO_MATCH = (
    "not found",
    "No results found",
    "No indexed file matches",
    "no definition of",
)

Status = dict[str, object]


class Stop(Exception):
    """A failure with its exit code; main() prints it."""

    def __init__(self, code: int, message: str) -> None:
        super().__init__(message)
        self.code = code


@dataclass(frozen=True)
class Problem:
    """Why an index cannot answer. Only a merely stale one can be synced."""

    message: str
    stale: bool = False


UNREADABLE = Problem(f"the index is unreadable; {REFRESH}")


def run(
    argv: Sequence[str], cwd: Path, env: dict[str, str], timeout: int
) -> subprocess.CompletedProcess[str]:
    try:
        return subprocess.run(
            list(argv),
            cwd=cwd,
            env=env,
            stdin=subprocess.DEVNULL,
            capture_output=True,
            encoding="utf-8",
            errors="replace",
            timeout=timeout,
            check=False,
        )
    except subprocess.TimeoutExpired as exc:
        raise Stop(EX_FAIL, f"{argv[0]} timed out after {timeout}s") from exc
    except OSError as exc:
        raise Stop(EX_FAIL, f"cannot run {argv[0]}: {exc}") from exc


def git(cwd: Path, *args: str) -> str:
    binary = shutil.which("git", path=SAFE_PATH) or shutil.which("git")
    if binary is None:
        raise Stop(EX_FAIL, "git not found")
    # GIT_OPTIONAL_LOCKS=0: a query must not rewrite .git/index.
    env = {"PATH": SAFE_PATH, "LC_ALL": "C.UTF-8", "GIT_OPTIONAL_LOCKS": "0"}
    done = run([binary, "-C", str(cwd), *args], cwd, env, GIT_TIMEOUT)
    if done.returncode != 0:
        raise Stop(EX_FAIL, f"git {args[0]} failed: {done.stderr.strip()}")
    return done.stdout.strip()


def repo_root() -> Path:
    here = Path(__file__).resolve().parent
    return Path(git(here, "rev-parse", "--show-toplevel")).resolve()


def pinned_version(root: Path) -> str:
    path = root / TOOL_DIR / "package.json"
    try:
        manifest = json.loads(path.read_text(encoding="utf-8"))
    except (OSError, ValueError) as exc:
        raise Stop(EX_FAIL, f"cannot read the pin from {path}: {exc}") from exc
    deps = manifest.get("dependencies") if isinstance(manifest, dict) else None
    version = deps.get(PACKAGE) if isinstance(deps, dict) else None
    if not isinstance(version, str) or not SEMVER.fullmatch(version):
        raise Stop(EX_FAIL, f"{path} must pin {PACKAGE} to one exact version")
    return version


def launcher(root: Path) -> Path:
    path = root / TOOL_DIR / "node_modules" / PACKAGE / "bin" / "codegraph"
    if not os.access(path, os.X_OK):
        raise Stop(EX_FAIL, f"{path} not found; {INSTALL}")
    return path


def tool_env(home: str) -> dict[str, str]:
    """Built from nothing: the caller's environment never reaches the tool."""
    return {
        "PATH": SAFE_PATH,
        "HOME": home,
        "TMPDIR": home,
        "LANG": "C.UTF-8",
        "LC_ALL": "C.UTF-8",
        "DO_NOT_TRACK": "1",
        "CODEGRAPH_TELEMETRY": "0",
        "CODEGRAPH_NO_UPDATE_CHECK": "1",
        "CODEGRAPH_NO_DOWNLOAD": "1",
        # The tool runs git itself, and a query must not rewrite .git/index.
        "GIT_OPTIONAL_LOCKS": "0",
    }


def tool(
    root: Path, home: str, *args: str, timeout: int = QUERY_TIMEOUT
) -> subprocess.CompletedProcess[str]:
    return run([str(launcher(root)), *args], root, tool_env(home), timeout)


def read_status(root: Path, home: str) -> Status | None:
    done = tool(root, home, "status", "--json")
    if done.returncode != 0:
        return None
    try:
        data = json.loads(done.stdout)
    except ValueError:
        return None
    return data if isinstance(data, dict) else None


def require_version(root: Path, home: str, pin: str, status: Status | None) -> None:
    """A status the tool cannot give may be the index's fault, so ask it directly."""
    if status is not None:
        found: object = status.get("version")
    else:
        done = tool(root, home, "--version")
        found = done.stdout.strip() if done.returncode == 0 else None
    if found != pin:
        raise Stop(
            EX_FAIL, f"the tool reports version {found!r}; the pin is {pin}; {INSTALL}"
        )


def index_problem(status: Status, root: Path, pin: str) -> Problem | None:
    """Why this index cannot answer, or None. The caller holds the lock."""
    if status.get("initialized") is not True:
        return Problem(f"no index in {root / INDEX_DIR}; {REFRESH}")
    # The tool walks up to the nearest .codegraph, even into another repository.
    expected = str(root / INDEX_DIR)
    if status.get("indexPath") != expected:
        found = status.get("indexPath")
        return Problem(
            f"the tool resolved another project's index ({found}), not {expected}; "
            f"{REFRESH}"
        )
    if status.get("worktreeMismatch") is not None:
        return Problem(f"the index belongs to another git worktree; {REFRESH}")
    state = status.get("index")
    if not isinstance(state, dict):
        return Problem(f"the tool reported no index state; {REFRESH}")
    if state.get("state") != "complete":
        return Problem(f"the index state is {state.get('state')!r}; {REFRESH}")
    if state.get("builtWithVersion") != pin:
        built = state.get("builtWithVersion")
        return Problem(f"the index was built by version {built!r}; {REFRESH}")
    if state.get("reindexRecommended") is not False:
        return Problem(f"the tool recommends a reindex; {REFRESH}")
    nodes = status.get("nodeCount")
    if not isinstance(nodes, int) or nodes <= 0:
        return Problem(f"the index is empty; {REFRESH}")
    pending = status.get("pendingChanges")
    if not isinstance(pending, dict):
        return Problem(f"the tool reported no pending changes; {REFRESH}")
    counts = [pending.get(key) for key in PENDING]
    if any(count != 0 for count in counts):
        summary = ", ".join(f"{n} {k}" for n, k in zip(counts, PENDING, strict=True))
        return Problem(
            f"the index is stale: {summary} since it was built; {REFRESH}", stale=True
        )
    return None


def read_stamp(root: Path, pin: str) -> dict[str, object]:
    path = root / INDEX_DIR / STAMP
    try:
        stamp = json.loads(path.read_text(encoding="utf-8"))
    except (OSError, ValueError) as exc:
        raise Stop(EX_INDEX, f"{path} is missing or garbled; {REFRESH}") from exc
    if not isinstance(stamp, dict):
        raise Stop(EX_INDEX, f"{path} is garbled; {REFRESH}")
    if stamp.get("repo") != root.name or stamp.get("root") != str(root):
        raise Stop(
            EX_INDEX,
            f"this index was built for {stamp.get('repo')!r} at "
            f"{stamp.get('root')!r}, not {root.name!r} at {str(root)!r}; {REFRESH}",
        )
    if stamp.get("tool") != pin:
        found = stamp.get("tool")
        raise Stop(EX_INDEX, f"this index was stamped by tool {found!r}; {REFRESH}")
    return stamp


def lock_shared(root: Path) -> bool:
    """False if there is no lock file. A held lock lasts until this process exits."""
    try:
        fd = os.open(root / INDEX_DIR / LOCK, os.O_RDONLY)
    except OSError:
        return False
    try:
        fcntl.flock(fd, fcntl.LOCK_SH | fcntl.LOCK_NB)
    except OSError as exc:
        raise Stop(EX_INDEX, "a refresh is running; retry when it finishes") from exc
    return True


def lock_exclusive(root: Path) -> None:
    """A held lock lasts until this process exits."""
    fd = os.open(root / INDEX_DIR / LOCK, os.O_RDWR | os.O_CREAT, 0o644)
    try:
        fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except OSError as exc:
        raise Stop(EX_INDEX, "a refresh or a query holds the index; retry") from exc


def verb_argv(args: argparse.Namespace) -> list[str]:
    """`--` stops an argument that starts with a dash from becoming a tool option."""
    file_flag = ["--file", args.file] if args.file is not None else []
    if args.verb == "context":
        return ["node", *file_flag, "--", args.symbol]
    if args.verb == "impact":
        return ["impact", "--depth", str(args.depth), *file_flag, "--", args.symbol]
    return ["query", "--limit", str(args.limit), "--", " ".join(args.phrase)]


def not_an_answer(text: str) -> Stop:
    first = text.splitlines()[0] if text else ""
    if any(mark in first for mark in NO_MATCH):
        return Stop(EX_NO_MATCH, f"no match in a current index: {first}")
    return Stop(EX_FAIL, f"the tool gave no recognisable answer: {text[:200]!r}")


def check_context(args: argparse.Namespace, text: str) -> None:
    first = text.splitlines()[0] if text else ""
    found = ONE_HIT.fullmatch(first) or MANY_HITS.fullmatch(first)
    if found is None:
        raise not_an_answer(text)
    wanted = {args.symbol, args.symbol.rsplit(".", 1)[-1]}
    if found.group("name") not in wanted:
        raise Stop(
            EX_NO_MATCH,
            f"no symbol named {args.symbol!r} in a current index; the closest is "
            f"{found.group('name')!r}",
        )
    if args.file is not None:
        wrong = [f for f in LOCATION.findall(text) if f != os.path.normpath(args.file)]
        if wrong:
            raise Stop(
                EX_NO_MATCH,
                f"no definition of {args.symbol!r} in {args.file} in a current index",
            )


def check_answer(args: argparse.Namespace, text: str) -> None:
    if args.verb == "context":
        check_context(args, text)
    elif args.verb == "impact":
        if not text.startswith(f'Impact of changing "{args.symbol}"'):
            raise not_an_answer(text)
    elif not text.startswith('Search Results for "'):
        raise not_an_answer(text)


def emit(text: str) -> None:
    """Whatever the locale, the tool's non-ASCII output must not crash the answer."""
    sys.stdout.buffer.write((text + "\n").encode("utf-8"))
    sys.stdout.buffer.flush()


def answer(args: argparse.Namespace) -> int:
    root = repo_root()
    if args.repo != root.name:
        raise Stop(
            EX_USAGE,
            f"--repo {args.repo!r} does not name this repository ({root.name!r})",
        )
    pin = pinned_version(root)
    launcher(root)
    locked = lock_shared(root)
    with tempfile.TemporaryDirectory(prefix="prism-graph.") as home:
        status = read_status(root, home)
        require_version(root, home, pin, status)
        if not locked:
            raise Stop(EX_INDEX, f"no index in {root / INDEX_DIR}; {REFRESH}")
        if status is None:
            raise Stop(EX_INDEX, UNREADABLE.message)
        problem = index_problem(status, root, pin)
        if problem is not None:
            raise Stop(EX_INDEX, problem.message)
        stamp = read_stamp(root, pin)
        if args.file is not None and not (root / args.file).is_file():
            raise Stop(EX_USAGE, f"--file {args.file!r} is not a file in {root.name}")
        done = tool(root, home, *verb_argv(args))
    if done.returncode != 0:
        raise Stop(EX_FAIL, f"the tool exited {done.returncode}: {done.stderr.strip()}")
    text = done.stdout.strip()
    check_answer(args, text)
    head = git(root, "rev-parse", "--short=12", "HEAD")
    tree = "dirty" if git(root, "status", "--porcelain") else "clean"
    built = str(stamp.get("head"))[:12]
    emit(
        f"graph: current - {root.name}, HEAD {head} (worktree {tree}), index built "
        f"at {built}, codegraph {pin}, {status.get('nodeCount')} nodes"
    )
    emit(text)
    return 0


def refresh() -> int:
    began = time.monotonic()
    root = repo_root()
    pin = pinned_version(root)
    launcher(root)
    index = root / INDEX_DIR
    with tempfile.TemporaryDirectory(prefix="prism-graph.") as home:
        # Before anything is touched: a wrong tool must not cost a good index.
        require_version(root, home, pin, None)
        index.mkdir(exist_ok=True)
        lock_exclusive(root)
        # Written back last, so a crash from here on leaves queries failing closed.
        stamp_path = index / STAMP
        stamp_path.unlink(missing_ok=True)
        status = read_status(root, home)
        problem = UNREADABLE if status is None else index_problem(status, root, pin)
        if problem is None or problem.stale:
            mode = "sync"
            done = tool(root, home, "sync", "--quiet", timeout=BUILD_TIMEOUT)
        else:
            mode = "build"
            for path in index.glob("codegraph.db*"):
                path.unlink()
            done = tool(root, home, "init", timeout=BUILD_TIMEOUT)
        if done.returncode != 0:
            raise Stop(
                EX_FAIL,
                f"codegraph {mode} exited {done.returncode}: {done.stderr.strip()}",
            )
        status = read_status(root, home)
        if status is None:
            raise Stop(EX_INDEX, f"the {mode} left an unreadable index")
        problem = index_problem(status, root, pin)
        if problem is not None:
            raise Stop(EX_INDEX, f"the {mode} left no usable index: {problem.message}")
    head = git(root, "rev-parse", "HEAD")
    stamp = {"repo": root.name, "root": str(root), "head": head, "tool": pin}
    temp = index / (STAMP + ".tmp")
    temp.write_text(json.dumps(stamp, indent=2) + "\n", encoding="utf-8")
    os.replace(temp, stamp_path)
    seconds = time.monotonic() - began
    print(
        f"graph-refresh: OK - {root.name} at {head[:12]}: {mode} in {seconds:.1f}s, "
        f"{status.get('fileCount')} files, {status.get('nodeCount')} nodes, "
        f"{status.get('edgeCount')} edges, codegraph {pin}"
    )
    return 0


def install_check() -> int:
    root = repo_root()
    pin = pinned_version(root)
    launcher(root)
    with tempfile.TemporaryDirectory(prefix="prism-graph.") as home:
        require_version(root, home, pin, None)
    print(f"graph-install: OK - {PACKAGE} {pin}, sha512-verified by npm ci")
    return 0


def positive(value: str) -> int:
    number = int(value)
    if number < 1:
        raise argparse.ArgumentTypeError("must be 1 or more")
    return number


def parser() -> argparse.ArgumentParser:
    top = argparse.ArgumentParser(
        prog="graph-query.py", description="The fail-closed code graph (ADR-0015)."
    )
    verbs = top.add_subparsers(dest="verb", required=True)
    context = verbs.add_parser("context", help="a symbol's source and its callers")
    context.add_argument("symbol")
    context.add_argument("--file", help="a repo-relative file holding the definition")
    impact = verbs.add_parser("impact", help="what a change to a symbol affects")
    impact.add_argument("symbol")
    impact.add_argument("--file", help="a repo-relative file holding the definition")
    impact.add_argument("--depth", type=positive, default=DEFAULT_DEPTH)
    query = verbs.add_parser("query", help="symbols matching a phrase")
    query.add_argument("phrase", nargs="+")
    query.add_argument("--limit", type=positive, default=DEFAULT_LIMIT)
    query.set_defaults(file=None)
    for sub in (context, impact, query):
        sub.add_argument("--repo", required=True, help="this repository's folder name")
    verbs.add_parser("refresh", help="sync or build the index (make graph-refresh)")
    verbs.add_parser("install-check", help="check the tool (make graph-install)")
    return top


def main(argv: Sequence[str]) -> int:
    args = parser().parse_args(argv)
    labels = {"refresh": "graph-refresh", "install-check": "graph-install"}
    try:
        if args.verb == "refresh":
            return refresh()
        if args.verb == "install-check":
            return install_check()
        return answer(args)
    except Stop as stop:
        print(f"{labels.get(args.verb, 'graph')}: FAIL - {stop}", file=sys.stderr)
        return stop.code


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
