#!/usr/bin/env python3
"""tools/prism/guard.py - the runner's hard backstops (ADR-0056).

agent-run.py loads this file and asks it before every agent it starts: a planner, the
developer, the reviewer or the judge. It answers from a host-wide, hash-chained journal
that lives outside every checkout, so deleting `.prism/` resets no counter:

    ~/.local/state/prism-guard/journal.jsonl    the passwd entry's home, never $HOME

Every copy of PRISM on the host that has merged this file shares it. The limits are the
least of three sources, so an edit to the worktree can only tighten them:

    CEILINGS below          hard maxima: raising one is the human's edit to this file
    the upstream guard.toml read from refs/remotes/<remote>/<branch>, checked against the
                            remote itself with `git ls-remote`, or the last verified copy
    the worktree guard.toml the operating values; with no upstream copy, these and the
                            ceilings decide, and nothing counts as drift

What it bounds: agent count and wall time per session, per autonomous run and per
rolling day, the size of an autonomous landing and the paths one may touch. A halt latch
(`agent-run halt`, or `touch <dir>/halt` from any shell) refuses every new agent; only
the human's signed `agent-run resume` clears it. A journal that is missing or broken
while a guard-aware session exists latches `tampered` the same way.

What it cannot bound: a process that skips the runner or rewrites it. That is detected
(guard drift at the --auto verbs, the journal's chain), not prevented: ADR-0056 has the
residual-risk table. PRISM_GUARD_DIR moves the journal for the self-tests; a session that
ran with it says so in state.json, events.jsonl and report.md.

The CLI is for the self-tests and the human (`agent-run guard status` prints the same):

    guard.py policy   --checkout DIR [--remote R --branch B] [--check-remote]
    guard.py register --checkout DIR --session ID
    guard.py admit    --checkout DIR --session ID --role ROLE
    guard.py settle   --checkout DIR --token T
    guard.py poll     --checkout DIR --session ID
    guard.py auto     --checkout DIR --session ID [--remote R --branch B]
    guard.py artifacts --checkout DIR PATH...
    guard.py land-check --checkout DIR --base REV --head REV
    guard.py drift    --checkout DIR [--remote R --branch B]
    guard.py auto-check --checkout DIR --remote R --branch B --check-remote
    guard.py halt     --checkout DIR [--host]
    guard.py verify   --checkout DIR
    guard.py status   --checkout DIR [--remote R --branch B]

Exit 0 is yes, 3 a refusal, 2 bad usage, 1 a fault. Standard library only.
"""

from __future__ import annotations

import contextlib
import fcntl
import grp
import hashlib
import json
import math
import os
import pwd
import secrets
import shutil
import subprocess
import sys
import tempfile
import time
import tomllib
from collections.abc import Iterator, Mapping, Sequence
from dataclasses import dataclass, field
from pathlib import Path

NAME = "guard"
SCHEMA = 2
LEGACY_SCHEMA = 1
GUARD_PY = "tools/prism/guard.py"
GUARD_TOML = "tools/prism/guard.toml"
GUARD_FILES = (GUARD_PY, GUARD_TOML)
SEAM_ENV = "PRISM_GUARD_DIR"
JOURNAL_NAME = "journal.jsonl"
HALT_NAME = "halt"
CACHE_NAME = "policy-cache.json"
LOCK_NAME = "lock"
ZERO = "0" * 64
DAY_S = 86400.0
HOUR_S = 3600.0
GIT_TIMEOUT_S = 30.0
REMOTE_TIMEOUT_S = 20.0
RESUME_MAGIC = "PRISM-GUARD-RESUME 1"
RESUME_REQUEST = "guard-resume.txt"
# The temp variables tempfile reads, which seam_root ignores.
TEMP_ENV = ("TMPDIR", "TEMP", "TMP")
EX_OK, EX_FAULT, EX_USAGE, EX_REFUSED = 0, 1, 2, 3

# Each limit: its guard.toml table and key.
LIMITS: dict[str, tuple[str, str]] = {
    "session_spawns": ("session", "spawns"),
    "session_wall_hours": ("session", "wall_hours"),
    "run_items": ("run", "items"),
    "run_commits_ahead": ("run", "commits_ahead"),
    "run_wall_hours": ("run", "wall_hours"),
    "day_spawns": ("day", "spawns"),
    "landing_files": ("landing", "files"),
    "landing_added_lines": ("landing", "added_lines"),
    "landing_removed_lines": ("landing", "removed_lines"),
    "landing_removed_files": ("landing", "removed_files"),
}
# Retired schema-1 money keys, accepted and ignored only when schema = 1 (ADR-0064).
LEGACY_MONEY_KEYS: dict[str, frozenset[str]] = {
    "session": frozenset({"usd"}),
    "run": frozenset({"usd"}),
    "day": frozenset({"usd"}),
}
# ADR-0056 D6 / ADR-0064: what a checkout with no guard.toml runs on.
DEFAULTS: dict[str, float] = {
    "session_spawns": 40,
    "session_wall_hours": 12.0,
    "run_items": 8,
    "run_commits_ahead": 24,
    "run_wall_hours": 48.0,
    "day_spawns": 150,
    "landing_files": 40,
    "landing_added_lines": 6000,
    "landing_removed_lines": 1000,
    "landing_removed_files": 5,
}
# The hard maxima. Only a hand edit to this protected file raises one.
CEILINGS: dict[str, float] = {
    "session_spawns": 400,
    "session_wall_hours": 72.0,
    "run_items": 50,
    "run_commits_ahead": 200,
    "run_wall_hours": 336.0,
    "day_spawns": 2000,
    "landing_files": 400,
    "landing_added_lines": 60000,
    "landing_removed_lines": 10000,
    "landing_removed_files": 50,
}
ROLES = ("planner", "developer", "reviewer", "judge")
# What an autonomous (--auto) session may never touch. Union only: a source can add a
# path, never remove one. A directory ends in /.
PROTECTED_BASE = (
    "tools/prism/approvers",
    GUARD_PY,
    GUARD_TOML,
    ".githooks/",
    ".github/",
)


class GuardError(Exception):
    """A fault: a file the guard needs is unreadable or malformed. It refuses."""


class Refusal(Exception):
    """A limit or a latch says no."""

    def __init__(self, scope: str, limit: str, value: object, cap: object) -> None:
        self.scope = scope
        self.limit = limit
        self.value = value
        self.cap = cap
        super().__init__(self.text())

    @property
    def stop_reason(self) -> str:
        return f"guard_{self.scope}_{self.limit}"

    def host_stop(self) -> bool:
        """ADR-0056 D10: the next item would stop the same way, so the run ends."""
        return self.scope in ("run", "day", "host")

    def text(self) -> str:
        if self.scope == "host":
            return f"the guard refuses every new agent: {self.value}"
        return (
            f"the guard's {self.scope} limit {self.limit} is {fmt(self.cap)}, and this "
            f"would make it {fmt(self.value)}"
        )


def fmt(value: object) -> str:
    if isinstance(value, float) and value.is_integer():
        return str(int(value))
    if isinstance(value, float):
        return f"{value:.2f}"
    return str(value)


def now() -> float:
    return time.time()


# --- where the journal lives ---------------------------------------------------------


def real_dir() -> Path:
    """From the passwd entry, which no environment variable can move."""
    return Path(pwd.getpwuid(os.getuid()).pw_dir) / ".local" / "state" / "prism-guard"


def seam_root() -> str:
    """The only checkouts the self-test seam may serve are the self-tests' throwaway
    copies, in the platform's own temp directory: tempfile's choice with TMPDIR, TEMP and
    TMP set aside, so no environment variable can widen the seam's reach."""
    saved = {name: os.environ.pop(name) for name in TEMP_ENV if name in os.environ}
    cached, tempfile.tempdir = tempfile.tempdir, None
    try:
        return os.path.join(os.path.realpath(tempfile.gettempdir()), "")
    finally:
        tempfile.tempdir = cached
        os.environ.update(saved)


def guard_dir(checkout: Path | None = None) -> tuple[Path, bool]:
    """(the journal's directory, whether the self-test seam moved it). The seam moves it
    only for a checkout under seam_root(), where every self-test builds its copies. For any
    other checkout a set seam is a fault, so no agent starts: one environment variable
    must not let an Orchestrator escape the host's journal, its halt and its day caps."""
    seam = os.environ.get(SEAM_ENV, "")
    if seam:
        where = os.path.realpath(checkout) if checkout is not None else ""
        root = seam_root()
        if not where.startswith(root):
            raise GuardError(
                f"{SEAM_ENV} moves the guard journal only for a checkout under "
                f"{root}, where the self-tests build their copies, and "
                f"{where or 'this caller names no checkout'} is not one"
            )
        return Path(os.path.abspath(seam)), True
    return real_dir(), False


def ensure_dir(directory: Path) -> None:
    directory.mkdir(mode=0o700, parents=True, exist_ok=True)
    with contextlib.suppress(OSError):
        os.chmod(directory, 0o700)


# --- policy --------------------------------------------------------------------------


@dataclass
class Parsed:
    limits: dict[str, float] = field(default_factory=dict)
    protected: list[str] = field(default_factory=list)
    schema: int = SCHEMA
    ignored: list[str] = field(default_factory=list)


def number(where: str, value: object) -> float:
    if isinstance(value, bool) or not isinstance(value, int | float):
        raise GuardError(f"{where} is not a number")
    if not math.isfinite(value) or value <= 0:
        raise GuardError(f"{where} must be above 0")
    return float(value)


def parse_toml(text: str, where: str) -> Parsed:
    """Strictly: an unknown table or key, or a value that is not a positive number, is
    a fault, never a silent default. Schema 1's retired money keys are still type-checked
    and ignored so upstream refs, cached policies and unmigrated copies keep working
    (ADR-0064)."""
    try:
        data = tomllib.loads(text)
    except tomllib.TOMLDecodeError as exc:
        raise GuardError(f"{where} is not TOML: {exc}") from None
    if "schema" not in data:
        raise GuardError(f"{where}: schema = {SCHEMA} is missing")
    raw_schema = data["schema"]
    if isinstance(raw_schema, bool) or raw_schema not in (LEGACY_SCHEMA, SCHEMA):
        raise GuardError(f"{where}: schema must be {LEGACY_SCHEMA} or {SCHEMA}")
    out = Parsed(schema=int(raw_schema))
    tables = {section for section, _ in LIMITS.values()}
    for key, value in data.items():
        if key == "schema":
            continue
        if key in tables:
            if not isinstance(value, dict):
                raise GuardError(f"{where}: [{key}] is not a table")
            known = {k for section, k in LIMITS.values() if section == key}
            legacy = (
                LEGACY_MONEY_KEYS.get(key, frozenset())
                if out.schema == LEGACY_SCHEMA
                else frozenset()
            )
            for sub, raw in value.items():
                if sub in known:
                    name = f"{key}_{sub}"
                    out.limits[name] = number(f"{where}: {key}.{sub}", raw)
                elif sub in legacy:
                    number(f"{where}: {key}.{sub}", raw)
                    out.ignored.append(f"{key}.{sub}")
                else:
                    raise GuardError(f"{where}: [{key}] has an unknown key {sub}")
        elif key == "assume_usd" and out.schema == LEGACY_SCHEMA:
            if not isinstance(value, dict):
                raise GuardError(f"{where}: [assume_usd] is not a table")
            for role, raw in value.items():
                if role not in ROLES:
                    raise GuardError(
                        f"{where}: [assume_usd] has an unknown role {role}"
                    )
                number(f"{where}: assume_usd.{role}", raw)
            out.ignored.append("assume_usd")
        elif key == "protected":
            paths = value.get("paths") if isinstance(value, dict) else None
            if not isinstance(value, dict) or set(value) != {"paths"}:
                raise GuardError(f"{where}: [protected] holds exactly paths")
            if not isinstance(paths, list) or not all(
                isinstance(p, str) and p and not p.startswith("/") for p in paths
            ):
                raise GuardError(f"{where}: protected.paths is not a list of paths")
            out.protected = [str(p) for p in paths]
        else:
            raise GuardError(f"{where}: unknown key {key}")
    return out


def legacy_ignored(checkout: Path) -> tuple[str, ...]:
    """Retired money keys ignored in the worktree's schema-1 guard.toml, if any."""
    path = checkout / GUARD_TOML
    if not path.is_file():
        return ()
    parsed = parse_toml(path.read_text("utf-8", "replace"), "the worktree guard.toml")
    return tuple(parsed.ignored)


@dataclass
class Policy:
    limits: dict[str, float]
    protected: tuple[str, ...]
    sources: dict[str, str]
    upstream: str
    ref: str | None
    upstream_sha: str | None
    # True only when this read ran `git ls-remote` and the tracking ref is the remote's
    # own tip: the --auto verbs need it, so a forged or stale ref cannot pass drift.
    verified: bool = False

    def to_json(self) -> dict[str, object]:
        return {
            "limits": self.limits,
            "protected": list(self.protected),
            "sources": self.sources,
            "upstream": self.upstream,
            "ref": self.ref,
            "upstream_sha": self.upstream_sha,
            "verified": self.verified,
        }


def git_bin() -> str:
    for candidate in ("/usr/bin/git", "/bin/git"):
        if os.access(candidate, os.X_OK):
            return candidate
    found = shutil.which("git")
    if not found:
        raise GuardError("git is not installed")
    return found


def git_env() -> dict[str, str]:
    return {
        "PATH": os.defpath,
        "LANG": "C.UTF-8",
        "GIT_CONFIG_NOSYSTEM": "1",
        "GIT_TERMINAL_PROMPT": "0",
        "GIT_ASKPASS": "",
        "HOME": str(Path(pwd.getpwuid(os.getuid()).pw_dir)),
    }


def git(checkout: Path, *args: str) -> bytes | None:
    """stdout, or None when git says no."""
    try:
        done = subprocess.run(
            [git_bin(), "-C", str(checkout), *args],
            stdin=subprocess.DEVNULL,
            capture_output=True,
            env=git_env(),
            timeout=GIT_TIMEOUT_S,
            check=False,
        )
    except (OSError, subprocess.TimeoutExpired):
        return None
    return done.stdout if done.returncode == 0 else None


def ref_sha(checkout: Path, ref: str) -> str | None:
    out = git(checkout, "rev-parse", "-q", "--verify", f"{ref}^{{commit}}")
    return out.decode().strip() if out else None


def show(checkout: Path, ref: str, path: str) -> bytes | None:
    return git(checkout, "show", f"{ref}:{path}")


def remote_env_default() -> dict[str, str]:
    env = git_env()
    env["GIT_SSH_COMMAND"] = "ssh -o BatchMode=yes -o ConnectTimeout=10"
    if "SSH_AUTH_SOCK" in os.environ:
        env["SSH_AUTH_SOCK"] = os.environ["SSH_AUTH_SOCK"]
    return env


def ls_remote(
    checkout: Path,
    remote: str,
    branch: str,
    env: Mapping[str, str] | None,
    timeout: float,
) -> str | None:
    """The remote's own tip for the branch, every prompt off; None offline."""
    try:
        done = subprocess.run(
            [
                git_bin(),
                "-C",
                str(checkout),
                "ls-remote",
                remote,
                f"refs/heads/{branch}",
            ],
            stdin=subprocess.DEVNULL,
            capture_output=True,
            env=dict(env) if env is not None else remote_env_default(),
            timeout=timeout,
            check=False,
            start_new_session=True,
        )
    except (OSError, subprocess.TimeoutExpired):
        return None
    if done.returncode != 0:
        return None
    for line in done.stdout.decode("ascii", "replace").splitlines():
        parts = line.split()
        if len(parts) == 2 and parts[1] == f"refs/heads/{branch}":
            return parts[0]
    return ""


def read_cache(directory: Path) -> dict[str, object]:
    try:
        data = json.loads((directory / CACHE_NAME).read_text("utf-8"))
    except (OSError, ValueError):
        return {}
    return data if isinstance(data, dict) else {}


def write_cache(directory: Path, key: str, entry: Mapping[str, object]) -> None:
    ensure_dir(directory)
    with locked(directory):
        data = read_cache(directory)
        data[key] = dict(entry)
        temp = directory / f".{CACHE_NAME}.{os.getpid()}"
        temp.write_text(json.dumps(data, sort_keys=True), "utf-8")
        os.replace(temp, directory / CACHE_NAME)


def load_policy(
    checkout: Path,
    remote: str | None,
    branch: str | None,
    *,
    check_remote: bool,
    remote_env: Mapping[str, str] | None = None,
    timeout: float = REMOTE_TIMEOUT_S,
    directory: Path | None = None,
) -> Policy:
    """min(CEILINGS, upstream, worktree) for each limit. The upstream copy counts only
    once `git ls-remote` shows the tracking ref is the remote's own tip; offline, or on
    a forged ref, the last verified copy stands in, never a higher value."""
    directory = directory or guard_dir(checkout)[0]
    path = checkout / GUARD_TOML
    if path.is_file():
        worktree = parse_toml(
            path.read_text("utf-8", "replace"), "the worktree guard.toml"
        )
        wsource = "worktree"
    else:
        worktree = Parsed(limits=dict(DEFAULTS))
        wsource = "default"
    upstream: Parsed | None = None
    ref = f"refs/remotes/{remote}/{branch}" if remote and branch else None
    sha = ref_sha(checkout, ref) if ref else None
    note = "no upstream ref"
    verified = False
    if ref and sha:
        key = f"{checkout}|{remote}|{branch}"
        if check_remote and remote and branch:
            tip = ls_remote(checkout, remote, branch, remote_env, timeout)
            if tip is None:
                note = "the remote did not answer"
            elif tip != sha:
                note = "the tracking ref is not the remote's tip"
            else:
                verified = True
        if verified:
            text = show(checkout, sha, GUARD_TOML)
            write_cache(
                directory,
                key,
                {
                    "sha": sha,
                    "toml": text.decode("utf-8", "replace") if text else None,
                    "at": now(),
                },
            )
            note = f"verified at {sha[:12]}"
            if text:
                upstream = parse_toml(
                    text.decode("utf-8", "replace"), "the upstream guard.toml"
                )
        else:
            entry = read_cache(directory).get(key)
            if isinstance(entry, dict) and isinstance(entry.get("sha"), str):
                toml = entry.get("toml")
                note = (
                    f"{note + ': ' if check_remote else ''}the last verified copy, at "
                    f"{str(entry['sha'])[:12]}"
                )
                if isinstance(toml, str):
                    upstream = parse_toml(toml, "the cached upstream guard.toml")
            else:
                text = show(checkout, sha, GUARD_TOML)
                note = (
                    f"{note + ': ' if check_remote else ''}never verified, the tracking "
                    f"ref at {sha[:12]}"
                )
                if text:
                    upstream = parse_toml(
                        text.decode("utf-8", "replace"), "the upstream guard.toml"
                    )
    limits: dict[str, float] = {}
    sources: dict[str, str] = {}
    for name in LIMITS:
        # On a tie the upstream copy is named: it is the one an edit here cannot move.
        candidates = [
            (CEILINGS[name], "ceiling"),
            (worktree.limits.get(name, DEFAULTS[name]), wsource),
        ]
        if upstream is not None:
            candidates.insert(
                0, (upstream.limits.get(name, DEFAULTS[name]), "upstream")
            )
        value, source = min(candidates, key=lambda c: c[0])
        limits[name] = value
        sources[name] = source
    protected: list[str] = list(PROTECTED_BASE)
    for extra in (*worktree.protected, *(upstream.protected if upstream else [])):
        if extra not in protected:
            protected.append(extra)
    return Policy(limits, tuple(protected), sources, note, ref, sha, verified)


def is_protected(policy: Policy, path: str) -> bool:
    return any(
        path == p or (p.endswith("/") and path.startswith(p)) for p in policy.protected
    )


# --- the journal ---------------------------------------------------------------------


@contextlib.contextmanager
def locked(directory: Path, *, shared: bool = False) -> Iterator[None]:
    """Held only around a read and an append, never across a spawn (ADR-0056 D11). A
    reader that appends nothing takes it shared, so it never sees half of another
    process's line and latches a healthy journal as tampered. Never nest it: flock on a
    second descriptor would wait for this process's own lock."""
    ensure_dir(directory)
    fd = os.open(directory / LOCK_NAME, os.O_RDWR | os.O_CREAT, 0o600)
    try:
        fcntl.flock(fd, fcntl.LOCK_SH if shared else fcntl.LOCK_EX)
        yield
    finally:
        os.close(fd)


def digest(prev: str, record: Mapping[str, object]) -> str:
    body = json.dumps(record, sort_keys=True, separators=(",", ":"))
    return hashlib.sha256((prev + body).encode("utf-8")).hexdigest()


@dataclass
class Spawn:
    token: str
    checkout: str
    session: str
    role: str
    at: float
    settled: bool = False
    pid: dict[str, object] | None = None


@dataclass
class View:
    """The journal, verified and folded."""

    exists: bool = False
    problem: str | None = None
    entries: list[dict[str, object]] = field(default_factory=list)
    head: str = ZERO
    spawns: dict[str, Spawn] = field(default_factory=dict)
    sessions: dict[tuple[str, str], float] = field(default_factory=dict)
    baselines: dict[str, set[str]] = field(default_factory=dict)
    host_halt: dict[str, object] | None = None
    halts: dict[str, dict[str, object]] = field(default_factory=dict)
    resumes: int = 0
    autos: list[dict[str, object]] = field(default_factory=list)
    humans: list[dict[str, object]] = field(default_factory=list)
    supervisors: list[dict[str, object]] = field(default_factory=list)


def read_view(directory: Path) -> View:
    view = View()
    path = directory / JOURNAL_NAME
    try:
        raw = path.read_bytes()
    except FileNotFoundError:
        view.problem = "missing"
        return view
    except OSError as exc:
        view.exists = True
        view.problem = f"the journal is unreadable: {exc.strerror}"
        return view
    view.exists = True
    prev = ZERO
    if not raw:
        # An empty chain, as a crash between create and first write leaves it. Not a
        # break: reconciliation still latches it once a guard-aware session exists.
        return view
    for n, line in enumerate(
        raw.split(b"\n")[:-1] if raw.endswith(b"\n") else raw.split(b"\n")
    ):
        try:
            entry = json.loads(line)
        except ValueError:
            view.problem = f"the journal is broken at line {n + 1}"
            return view
        if not isinstance(entry, dict):
            view.problem = f"the journal is broken at line {n + 1}"
            return view
        claimed = entry.pop("hash", None)
        if (
            entry.get("seq") != n
            or entry.get("prev") != prev
            or claimed != digest(prev, entry)
        ):
            view.problem = f"the journal's chain breaks at line {n + 1}"
            return view
        prev = str(claimed)
        entry["hash"] = prev
        view.entries.append(entry)
        fold(view, entry)
    if raw and not raw.endswith(b"\n"):
        view.problem = "the journal's last line is cut short"
    view.head = prev
    return view


def fold(view: View, e: Mapping[str, object]) -> None:
    kind = e.get("kind")
    ck = str(e.get("checkout", ""))
    sid = str(e.get("session", ""))
    raw_at = e.get("at")
    at = float(raw_at) if isinstance(raw_at, int | float) else 0.0
    if kind == "baseline":
        listed = e.get("sessions")
        known = view.baselines.setdefault(ck, set())
        if isinstance(listed, list):
            known.update(str(s) for s in listed if isinstance(s, str))
    elif kind == "session":
        view.sessions.setdefault((ck, sid), at)
    elif kind == "admit":
        token = str(e.get("token"))
        view.spawns[token] = Spawn(
            token,
            ck,
            sid,
            str(e.get("role")),
            at,
        )
    elif kind == "started":
        spawn = view.spawns.get(str(e.get("token")))
        if spawn is not None:
            spawn.pid = {k: e.get(k) for k in ("pid", "start_ticks", "boot_id")}
    elif kind == "settle":
        spawn = view.spawns.get(str(e.get("token")))
        if spawn is not None:
            spawn.settled = True
    elif kind == "halt":
        if e.get("host"):
            view.host_halt = dict(e)
        else:
            view.halts[ck] = dict(e)
    elif kind == "resume":
        view.host_halt = None
        view.halts.pop(ck, None)
        view.resumes += 1
        listed = e.get("sessions")
        if isinstance(listed, list):
            view.baselines.setdefault(ck, set()).update(
                str(s) for s in listed if isinstance(s, str)
            )
    elif kind == "auto":
        view.autos.append(dict(e))
    elif kind == "human":
        view.humans.append(dict(e))
    elif kind == "supervisor":
        view.supervisors.append(dict(e))


def auto_stands(view: View, ck: str, sid: str) -> bool:
    """Whether the journal's latest approval record for this checkout's session is an
    --auto one. Journal order decides: the human's approval at the terminal after it ends
    it, an --auto approval after that makes it stand again, and no record is no."""
    last = {"auto": -1.0, "human": -1.0}
    for kind, records in (("auto", view.autos), ("human", view.humans)):
        for r in records:
            seq = r.get("seq")
            if (
                isinstance(seq, int | float)
                and r.get("checkout") == ck
                and r.get("session") == sid
            ):
                last[kind] = float(seq)
    return last["auto"] > last["human"]


def append(directory: Path, view: View, record: dict[str, object]) -> dict[str, object]:
    """One chained line, appended under the lock the caller holds."""
    record = {**record, "seq": len(view.entries), "prev": view.head}
    record.setdefault("at", now())
    record["hash"] = digest(view.head, record)
    line = json.dumps(record, sort_keys=True, separators=(",", ":")) + "\n"
    fd = os.open(
        directory / JOURNAL_NAME, os.O_WRONLY | os.O_APPEND | os.O_CREAT, 0o600
    )
    try:
        os.write(fd, line.encode("utf-8"))
        os.fsync(fd)
    finally:
        os.close(fd)
    view.entries.append(record)
    view.head = str(record["hash"])
    fold(view, record)
    return record


# --- reconciliation ------------------------------------------------------------------


def session_ids(checkout: Path) -> list[str]:
    root = checkout / ".prism" / "sessions"
    try:
        return sorted(p.name for p in root.iterdir() if p.is_dir())
    except OSError:
        return []


def guard_aware(checkout: Path, directory: Path) -> list[str]:
    """This checkout's sessions whose state.json says this journal registered them. A
    session another journal registered (a seam, another host) is not this one's."""
    out: list[str] = []
    for sid in session_ids(checkout):
        try:
            state = json.loads(
                (checkout / ".prism" / "sessions" / sid / "state.json").read_text(
                    "utf-8"
                )
            )
        except (OSError, ValueError):
            continue
        block = state.get("guard") if isinstance(state, dict) else None
        if (
            isinstance(block, dict)
            and block.get("session") == sid
            and block.get("journal") == str(directory)
        ):
            out.append(sid)
    return out


def tamper_reason(view: View, checkout: Path, directory: Path) -> str | None:
    aware = guard_aware(checkout, directory)
    if view.problem == "missing":
        if aware:
            return (
                f"the journal is missing, and {len(aware)} guard-aware session(s) such as "
                f"{aware[0]} exist"
            )
        return None
    if view.problem:
        return view.problem
    ck = str(checkout)
    known = {s for (c, s) in view.sessions if c == ck} | view.baselines.get(ck, set())
    for sid in aware:
        if sid not in known:
            return f"session {sid} is guard-aware, but the journal never registered it"
    return None


@dataclass
class Latch:
    halted: list[str]
    tampered: str | None

    def reasons(self) -> list[str]:
        return [
            *self.halted,
            *([f"tampered: {self.tampered}"] if self.tampered else []),
        ]


def latch(
    view: View, checkout: Path, directory: Path, *, reconcile: bool = True
) -> Latch:
    halted: list[str] = []
    if (directory / HALT_NAME).exists():
        halted.append(f"halted: {directory / HALT_NAME} is present")
    if view.host_halt is not None:
        halted.append("halted: host-wide")
    if str(checkout) in view.halts:
        halted.append("halted: this checkout")
    if reconcile:
        tampered = tamper_reason(view, checkout, directory)
    else:
        tampered = view.problem if view.problem not in (None, "missing") else None
    return Latch(halted, tampered)


# --- the guard -----------------------------------------------------------------------


@dataclass
class Guard:
    checkout: Path
    directory: Path
    seam: bool

    @classmethod
    def here(cls, checkout: Path) -> Guard:
        directory, seam = guard_dir(checkout)
        return cls(checkout.resolve(), directory, seam)

    @property
    def ck(self) -> str:
        return str(self.checkout)

    def block(self, sid: str) -> dict[str, object]:
        """What state.json keeps: the journal that registered it, and the seam."""
        return {
            "session": sid,
            "journal": str(self.directory),
            "seam": str(self.directory) if self.seam else None,
            "registered_at": now(),
        }

    def view(self) -> View:
        """The journal for a caller that holds no lock: read under the shared lock. A
        caller inside `locked` reads with read_view, or it would wait for itself."""
        with locked(self.directory, shared=True):
            return read_view(self.directory)

    def refuse_latched(self, view: View) -> None:
        state = latch(view, self.checkout, self.directory)
        reasons = state.reasons()
        if reasons:
            raise Refusal(
                "host",
                "tampered" if state.tampered else "halted",
                "; ".join(reasons),
                "-",
            )

    def baseline(self, view: View) -> None:
        """The first guard-aware run in a checkout records the sessions already there,
        so a checkout older than the journal does not latch (ADR-0056, change 3)."""
        if self.ck not in view.baselines:
            append(
                self.directory,
                view,
                {
                    "kind": "baseline",
                    "checkout": self.ck,
                    "sessions": session_ids(self.checkout),
                },
            )

    def register(
        self,
        sid: str,
        supervisor: Mapping[str, object] | None = None,
        *,
        refuse: bool = True,
    ) -> dict[str, object] | None:
        """As a supervisor starts: the session and the supervisor, in the journal, and
        the block state.json keeps. Latched, it writes nothing and returns None, or with
        refuse, says no: a block the journal never saw would itself read as tampering."""
        with locked(self.directory):
            view = read_view(self.directory)
            if refuse:
                self.refuse_latched(view)
            if latch(view, self.checkout, self.directory).reasons():
                return None
            self.baseline(view)
            if (self.ck, sid) not in view.sessions:
                append(
                    self.directory,
                    view,
                    {
                        "kind": "session",
                        "checkout": self.ck,
                        "session": sid,
                        "seam": self.seam,
                    },
                )
            if supervisor is not None:
                append(
                    self.directory,
                    view,
                    {
                        "kind": "supervisor",
                        "checkout": self.ck,
                        "session": sid,
                        **dict(supervisor),
                    },
                )
        return self.block(sid)

    def note_supervisor(self, sid: str, identity: Mapping[str, object]) -> None:
        with locked(self.directory):
            view = read_view(self.directory)
            if view.problem not in (None, "missing"):
                return
            append(
                self.directory,
                view,
                {
                    "kind": "supervisor",
                    "checkout": self.ck,
                    "session": sid,
                    **dict(identity),
                },
            )

    def in_run(self, view: View, sid: str) -> list[dict[str, object]]:
        """The autonomous run this session belongs to: every --auto approval in this
        checkout on the same upstream tip. The human's push moves the tip, which ends it."""
        mine = [
            a
            for a in view.autos
            if a.get("checkout") == self.ck and a.get("session") == sid
        ]
        if not mine:
            return []
        tip = mine[-1].get("upstream")
        return [
            a
            for a in view.autos
            if a.get("checkout") == self.ck and a.get("upstream") == tip
        ]

    def since(self, view: View, sid: str) -> float | None:
        """When the session's wall hours started: its latest supervisor's launch, else
        its registration. Each launch (planning, the implementation, the judge) gets the
        full limit, so the human's wait to approve Prompt #2 never counts against it."""
        starts: list[float] = []
        for e in view.supervisors:
            at = e.get("at")
            if (
                e.get("checkout") == self.ck
                and e.get("session") == sid
                and isinstance(at, int | float)
            ):
                starts.append(float(at))
        if starts:
            return max(starts)
        return view.sessions.get((self.ck, sid))

    def check(self, policy: Policy, view: View, sid: str, at: float) -> None:
        lim = policy.limits
        mine = [
            s
            for s in view.spawns.values()
            if s.checkout == self.ck and s.session == sid
        ]
        if len(mine) + 1 > lim["session_spawns"]:
            raise Refusal("session", "spawns", len(mine) + 1, lim["session_spawns"])
        since = self.since(view, sid)
        hours = (at - since) / HOUR_S if since is not None else 0.0
        if hours > lim["session_wall_hours"]:
            raise Refusal(
                "session", "wall_hours", round(hours, 2), lim["session_wall_hours"]
            )
        day = [s for s in view.spawns.values() if at - s.at < DAY_S]
        if len(day) + 1 > lim["day_spawns"]:
            raise Refusal("day", "spawns", len(day) + 1, lim["day_spawns"])
        run = self.in_run(view, sid)
        if run:
            first = min(float(str(a.get("at"))) for a in run)
            run_hours = (at - first) / HOUR_S
            if run_hours > lim["run_wall_hours"]:
                raise Refusal(
                    "run", "wall_hours", round(run_hours, 2), lim["run_wall_hours"]
                )

    def admit(self, policy: Policy, sid: str, role: str) -> str:
        """A token for one agent, or Refusal."""
        if role not in ROLES:
            raise GuardError(f"unknown role {role}")
        at = now()
        with locked(self.directory):
            view = read_view(self.directory)
            self.refuse_latched(view)
            self.baseline(view)
            if (self.ck, sid) not in view.sessions:
                append(
                    self.directory,
                    view,
                    {
                        "kind": "session",
                        "checkout": self.ck,
                        "session": sid,
                        "seam": self.seam,
                    },
                )
            try:
                self.check(policy, view, sid, at)
            except Refusal as exc:
                append(
                    self.directory,
                    view,
                    {
                        "kind": "refuse",
                        "checkout": self.ck,
                        "session": sid,
                        "role": role,
                        "scope": exc.scope,
                        "limit": exc.limit,
                        "value": exc.value,
                        "cap": exc.cap,
                    },
                )
                raise
            token = secrets.token_hex(8)
            # Omit reserve_usd: older checkouts sharing the host journal default it to 0.0.
            append(
                self.directory,
                view,
                {
                    "kind": "admit",
                    "checkout": self.ck,
                    "session": sid,
                    "role": role,
                    "token": token,
                },
            )
        return token

    def started(self, token: str, identity: Mapping[str, object]) -> None:
        with locked(self.directory):
            view = read_view(self.directory)
            if view.problem:
                return
            append(
                self.directory,
                view,
                {"kind": "started", "token": token, **dict(identity)},
            )

    def settle(self, token: str) -> None:
        """Mark the admitted spawn finished. Writes settled_usd: 0.0 so concurrent older
        checkouts sharing the host journal also mark it settled rather than live."""
        with locked(self.directory):
            view = read_view(self.directory)
            spawn = view.spawns.get(token)
            if view.problem or spawn is None or spawn.settled:
                return
            append(
                self.directory,
                view,
                {
                    "kind": "settle",
                    "token": token,
                    "settled_usd": 0.0,
                },
            )

    def poll(self, policy: Policy, sid: str) -> Refusal | None:
        """Mid-run: a halt, a broken chain, or a wall limit passed. Cheap: no session scan."""
        view = self.view()
        state = latch(view, self.checkout, self.directory, reconcile=False)
        if state.reasons():
            return Refusal(
                "host",
                "tampered" if state.tampered else "halted",
                "; ".join(state.reasons()),
                "-",
            )
        at = now()
        since = self.since(view, sid)
        if (
            since is not None
            and (at - since) / HOUR_S > policy.limits["session_wall_hours"]
        ):
            return Refusal(
                "session",
                "wall_hours",
                round((at - since) / HOUR_S, 2),
                policy.limits["session_wall_hours"],
            )
        run = self.in_run(view, sid)
        if run:
            first = min(float(str(a.get("at"))) for a in run)
            if (at - first) / HOUR_S > policy.limits["run_wall_hours"]:
                return Refusal(
                    "run",
                    "wall_hours",
                    round((at - first) / HOUR_S, 2),
                    policy.limits["run_wall_hours"],
                )
        return None

    def auto(self, policy: Policy, sid: str) -> None:
        """approve --auto: one more item in this run, if the run's caps allow it. The
        guard counts the commits ahead itself, so no caller can pass none."""
        at = now()
        with locked(self.directory):
            view = read_view(self.directory)
            self.refuse_latched(view)
            self.baseline(view)
            ahead = commits_ahead(self.checkout, policy)
            tip = policy.upstream_sha
            run = [
                a
                for a in view.autos
                if a.get("checkout") == self.ck
                and a.get("upstream") == tip
                and a.get("session") != sid
            ]
            lim = policy.limits
            if len(run) + 1 > lim["run_items"]:
                raise Refusal("run", "items", len(run) + 1, lim["run_items"])
            if ahead > lim["run_commits_ahead"]:
                raise Refusal("run", "commits_ahead", ahead, lim["run_commits_ahead"])
            if run:
                first = min(float(str(a.get("at"))) for a in run)
                if (at - first) / HOUR_S > lim["run_wall_hours"]:
                    raise Refusal(
                        "run",
                        "wall_hours",
                        round((at - first) / HOUR_S, 2),
                        lim["run_wall_hours"],
                    )
            append(
                self.directory,
                view,
                {"kind": "auto", "checkout": self.ck, "session": sid, "upstream": tip},
            )

    def human(self, sid: str) -> bool:
        """The human approved this session's Prompt #2 at their terminal. It goes on
        record only over an --auto approval that stands, so the journal's latest approval
        record says who approved last and a session never approved with --auto adds no
        line. A journal that is missing or broken gets nothing: it shows no approval to
        answer, and a broken chain is never extended. True when it wrote the record."""
        with locked(self.directory):
            view = read_view(self.directory)
            if view.problem is not None or not auto_stands(view, self.ck, sid):
                return False
            append(
                self.directory,
                view,
                {"kind": "human", "checkout": self.ck, "session": sid},
            )
        return True

    def halt(self, host: bool, by: str) -> dict[str, object]:
        """The latch, in the journal, so deleting the halt file resumes nothing."""
        with locked(self.directory):
            view = read_view(self.directory)
            if host:
                fd = os.open(
                    self.directory / HALT_NAME, os.O_WRONLY | os.O_CREAT, 0o600
                )
                os.close(fd)
            if view.problem not in (None, "missing"):
                return {"kind": "halt", "host": host, "journal": "broken, not written"}
            return append(
                self.directory,
                view,
                {"kind": "halt", "checkout": self.ck, "host": host, "by": by},
            )

    def live(self, view: View, host: bool) -> list[Spawn]:
        """Admitted, started and unsettled: the groups a halt stops."""
        return [
            s
            for s in view.spawns.values()
            if s.pid is not None and not s.settled and (host or s.checkout == self.ck)
        ]

    def resume_request(self, view: View | None = None) -> str:
        """What the human signs. It names the latch it clears, so an old signature
        cannot clear a later one: this checkout's resume count and the halt records in
        force, never the journal's head, which every other copy's admit moves while the
        human signs. A broken or missing journal is frozen, so its digest binds it."""
        if view is None:
            view = self.view()
        state = latch(view, self.checkout, self.directory)
        try:
            journal = hashlib.sha256(
                (self.directory / JOURNAL_NAME).read_bytes()
            ).hexdigest()
        except OSError:
            journal = "missing"
        if view.problem:
            bound = f"journal_sha256 {journal}"
        else:
            mine = sum(
                1
                for e in view.entries
                if e.get("kind") == "resume" and e.get("checkout") == self.ck
            )
            halts = [h for h in (view.host_halt, view.halts.get(self.ck)) if h]
            marks = " ".join(str(h.get("hash")) for h in halts) or "-"
            bound = f"resumes {mine} halts {marks}"
        lines = [
            RESUME_MAGIC,
            f"checkout {self.ck}",
            f"journal {self.directory}",
            f"bound {bound}",
            *(f"latch {r}" for r in state.reasons()),
        ]
        return "\n".join(lines) + "\n"

    def resume(self, request: bytes, signer: str, sig_sha: str) -> str:
        """After the signature verified: clear the halts, and a broken journal is set
        aside and restarted, its sessions taken as this checkout's baseline."""
        with locked(self.directory):
            want = self.resume_request(read_view(self.directory)).encode("utf-8")
            if request != want:
                raise Refusal(
                    "host",
                    "stale",
                    "the signed request does not name the latch as it stands; run resume again",
                    "-",
                )
            view = read_view(self.directory)
            archived = None
            # A journal set aside takes every copy's registrations with it, so each
            # checkout it or the policy cache names starts the new chain from a baseline
            # of its sessions: one signed resume restarts the host (ADR-0056 D12).
            others = self.known_checkouts() if view.problem is not None else set()
            if view.problem not in (None, "missing"):
                archived = f"journal-{time.time_ns()}.broken"
                os.replace(self.directory / JOURNAL_NAME, self.directory / archived)
                view = View()
            with contextlib.suppress(FileNotFoundError):
                os.unlink(self.directory / HALT_NAME)
            append(
                self.directory,
                view,
                {
                    "kind": "resume",
                    "checkout": self.ck,
                    "signer": signer,
                    "sig_sha256": sig_sha,
                    "archived": archived,
                    "sessions": session_ids(self.checkout),
                },
            )
            for other in sorted(others - {self.ck}):
                if Path(other).is_dir():
                    append(
                        self.directory,
                        view,
                        {
                            "kind": "baseline",
                            "checkout": other,
                            "sessions": session_ids(Path(other)),
                            "by": "resume",
                            "signer": signer,
                        },
                    )
        return archived or ""

    def known_checkouts(self) -> set[str]:
        """Every checkout a journal line, however broken the chain, or the policy cache
        names: the copies whose sessions a set-aside journal registered."""
        found: set[str] = set()
        with contextlib.suppress(OSError):
            for line in (self.directory / JOURNAL_NAME).read_bytes().splitlines():
                with contextlib.suppress(ValueError):
                    entry = json.loads(line)
                    if isinstance(entry, dict) and isinstance(
                        entry.get("checkout"), str
                    ):
                        found.add(str(entry["checkout"]))
        for key in read_cache(self.directory):
            found.add(key.split("|", 1)[0])
        return {ck for ck in found if ck.startswith("/")}

    def usage(self, view: View) -> dict[str, float]:
        at = now()
        day = [s for s in view.spawns.values() if at - s.at < DAY_S]
        return {"day_spawns": len(day)}


# --- landing, artifacts, drift -------------------------------------------------------


def artifact_problems(policy: Policy, paths: Sequence[str]) -> list[str]:
    """approve --auto: a Prompt #2 whose list breaks the landing limits."""
    out = [f"{p} is protected" for p in paths if is_protected(policy, p)]
    if len(paths) > policy.limits["landing_files"]:
        out.append(
            f"{len(paths)} files, above the landing limit of {fmt(policy.limits['landing_files'])}"
        )
    return out


def land_problems(policy: Policy, checkout: Path, base: str, head: str) -> list[str]:
    """An autonomous landing: its diff against the session's starting HEAD."""
    stat = git(checkout, "diff", "--numstat", "--no-renames", "-z", base, head)
    gone = git(
        checkout,
        "diff",
        "--name-only",
        "--no-renames",
        "--diff-filter=D",
        "-z",
        base,
        head,
    )
    if stat is None or gone is None:
        return ["git could not diff the landing"]
    files: list[str] = []
    added = removed = 0
    for row in stat.decode("utf-8", "replace").split("\0"):
        parts = row.split("\t", 2)
        if len(parts) != 3:
            continue
        a, r, path = parts
        files.append(path)
        added += int(a) if a.isdigit() else 0
        removed += int(r) if r.isdigit() else 0
    deleted = [p for p in gone.decode("utf-8", "replace").split("\0") if p]
    lim = policy.limits
    out = [f"{p} is protected" for p in files if is_protected(policy, p)]
    for what, value, name in (
        ("files", len(files), "landing_files"),
        ("added lines", added, "landing_added_lines"),
        ("removed lines", removed, "landing_removed_lines"),
        ("removed files", len(deleted), "landing_removed_files"),
    ):
        if value > lim[name]:
            out.append(f"{value} {what}, above the landing limit of {fmt(lim[name])}")
    return out


def drift(checkout: Path, ref: str | None) -> list[str]:
    """A guard file that differs from the upstream ref's copy. While the upstream has no
    copy, nothing counts as drift (ADR-0056, change 1)."""
    out: list[str] = []
    if not ref:
        return out
    for path in GUARD_FILES:
        # Absent upstream is listed as nothing; a git that cannot answer is not absence,
        # so it counts as drift rather than letting a patched file pass.
        listed = git(checkout, "ls-tree", "--name-only", "-z", ref, "--", path)
        if listed is None:
            out.append(path)
            continue
        if not listed.strip(b"\0"):
            continue
        up = show(checkout, ref, path)
        if up is None:
            out.append(path)
            continue
        try:
            mine: bytes | None = (checkout / path).read_bytes()
        except OSError:
            mine = None
        if mine != up:
            out.append(path)
    return out


def commits_ahead(checkout: Path, policy: Policy) -> int:
    """How far HEAD is ahead of the upstream tip `git ls-remote` just verified. A count
    that cannot be known is a refusal, never none ahead (ADR-0056 D8)."""
    cap = policy.limits["run_commits_ahead"]
    if not (policy.verified and policy.upstream_sha):
        raise Refusal(
            "run", "commits_ahead", "unknown, as the upstream is not verified", cap
        )
    out = git(checkout, "rev-list", "--count", f"{policy.upstream_sha}..HEAD")
    text = out.decode("ascii", "replace").strip() if out is not None else ""
    if not text.isdigit():
        raise Refusal("run", "commits_ahead", "unknown, as git could not count", cap)
    return int(text)


def auto_problems(checkout: Path, policy: Policy) -> list[str]:
    """What stops an --auto verb before any limit: an upstream that `git ls-remote` did
    not just verify (offline, a forged or stale tracking ref, no upstream at all), or
    guard drift from the copy it verified (ADR-0056 D8)."""
    if not policy.verified or not policy.upstream_sha:
        return [
            f"guard_host_unverified: the upstream is not verified ({policy.upstream}), so "
            "nothing runs with --auto: the guard cannot tell its files from a patched copy"
        ]
    found = drift(checkout, policy.upstream_sha)
    if found:
        return [
            f"guard_host_drift: guard drift: {', '.join(found)} differ from {policy.ref} "
            f"at {policy.upstream_sha[:12]}"
        ]
    return []


def range_edits(checkout: Path, base: str, head: str) -> list[str]:
    out = git(
        checkout, "diff", "--name-only", "--no-renames", base, head, "--", *GUARD_FILES
    )
    if out is None:
        return list(GUARD_FILES)
    return [p for p in out.decode("utf-8", "replace").splitlines() if p]


# --- posture -------------------------------------------------------------------------


def posture() -> list[str]:
    """ADR-0056 D9: either one voids any root-owned layer."""
    names = set()
    for gid in os.getgroups():
        with contextlib.suppress(KeyError):
            names.add(grp.getgrgid(gid).gr_name)
    lines = [
        "lxd: "
        + (
            "yes - a member of lxd can become root, so no root-owned layer holds"
            if "lxd" in names
            else "no"
        )
    ]
    sudo = "/usr/bin/sudo"
    if os.access(sudo, os.X_OK):
        try:
            done = subprocess.run(
                [sudo, "-n", "true"],
                stdin=subprocess.DEVNULL,
                capture_output=True,
                env={"PATH": os.defpath},
                timeout=10,
                check=False,
                start_new_session=True,
            )
            passwordless = done.returncode == 0
        except (OSError, subprocess.TimeoutExpired):
            passwordless = False
        lines.append(
            "passwordless sudo: "
            + ("yes - so no root-owned layer holds" if passwordless else "no")
        )
    else:
        lines.append("passwordless sudo: no (sudo is not installed)")
    return lines


def immutable(path: Path) -> str:
    lsattr = "/usr/bin/lsattr"
    if not os.access(lsattr, os.X_OK) or not path.exists():
        return "unknown"
    try:
        done = subprocess.run(
            [lsattr, "-d", str(path)],
            stdin=subprocess.DEVNULL,
            capture_output=True,
            env={"PATH": os.defpath},
            timeout=10,
            check=False,
        )
    except (OSError, subprocess.TimeoutExpired):
        return "unknown"
    flags = done.stdout.decode("ascii", "replace").split(" ", 1)[0]
    if done.returncode != 0:
        return "unknown"
    return "immutable" if "i" in flags else ("append-only" if "a" in flags else "plain")


def status_lines(guard: Guard, policy: Policy) -> list[str]:
    view = guard.view()
    state = latch(view, guard.checkout, guard.directory)
    use = guard.usage(view)
    lim = policy.limits
    lines = [
        f"journal: {guard.directory / JOURNAL_NAME}"
        + (" (moved by PRISM_GUARD_DIR, the self-test seam)" if guard.seam else ""),
        f"latch: {'; '.join(state.reasons()) or 'none'}",
        f"upstream guard.toml: {policy.upstream}",
        "session caps: "
        f"{fmt(lim['session_spawns'])} agents, "
        f"{fmt(lim['session_wall_hours'])} h",
        "autonomous run caps: "
        f"{fmt(lim['run_items'])} items, "
        f"{fmt(lim['run_commits_ahead'])} commits ahead, {fmt(lim['run_wall_hours'])} h",
        "day caps (rolling 24 h, host-wide): "
        f"{fmt(lim['day_spawns'])} agents; used {fmt(use['day_spawns'])} agents",
        "autonomous landing: "
        f"{fmt(lim['landing_files'])} files, {fmt(lim['landing_added_lines'])} added, "
        f"{fmt(lim['landing_removed_lines'])} removed lines, "
        f"{fmt(lim['landing_removed_files'])} removed files",
        f"protected for --auto: {', '.join(policy.protected)}",
    ]
    for path in GUARD_FILES:
        try:
            sha = hashlib.sha256((guard.checkout / path).read_bytes()).hexdigest()[:12]
        except OSError:
            sha = "missing"
        lines.append(f"{path}: sha256 {sha}, {immutable(guard.checkout / path)}")
    found = drift(guard.checkout, policy.ref)
    lines.append(f"drift from upstream: {', '.join(found) or 'none'}")
    lines.append(f"journal file: {immutable(guard.directory / JOURNAL_NAME)}")
    lines.extend(posture())
    return lines


# --- CLI -----------------------------------------------------------------------------


def take(args: list[str], flag: str, default: str | None = None) -> str | None:
    if flag in args:
        i = args.index(flag)
        if i + 1 >= len(args):
            raise ValueError(flag)
        value = args[i + 1]
        del args[i : i + 2]
        return value
    return default


def take_bool(args: list[str], flag: str) -> bool:
    if flag in args:
        args.remove(flag)
        return True
    return False


def run(argv: Sequence[str]) -> int:
    if not argv or argv[0] in ("-h", "--help"):
        print(__doc__)
        return EX_OK if argv else EX_USAGE
    verb, args = argv[0], list(argv[1:])
    checkout_text = take(args, "--checkout")
    if not checkout_text:
        return EX_USAGE
    guard = Guard.here(Path(checkout_text))
    if verb == "settle":
        token = take(args, "--token")
        if take(args, "--cost") is not None or "--cost" in args:
            print(
                f"{NAME}: FAIL - money limits were removed (ADR-0064): omit --cost",
                file=sys.stderr,
            )
            return EX_USAGE
        if not token or args:
            return EX_USAGE
        guard.settle(token)
        print(f"{NAME}: settled {token}")
        return EX_OK
    remote = take(args, "--remote")
    branch = take(args, "--branch")
    check_remote = take_bool(args, "--check-remote")

    def policy() -> Policy:
        return load_policy(
            guard.checkout,
            remote,
            branch,
            check_remote=check_remote,
            directory=guard.directory,
        )

    if verb == "policy" and not args:
        print(json.dumps(policy().to_json(), sort_keys=True))
        return EX_OK
    if verb == "register":
        sid = take(args, "--session")
        if not sid or args:
            return EX_USAGE
        print(json.dumps(guard.register(sid), sort_keys=True))
        return EX_OK
    if verb == "admit":
        sid = take(args, "--session")
        role = take(args, "--role")
        if take(args, "--reserve") is not None or "--reserve" in args:
            print(
                f"{NAME}: FAIL - money limits were removed (ADR-0064): omit --reserve",
                file=sys.stderr,
            )
            return EX_USAGE
        if not sid or not role or args:
            return EX_USAGE
        token = guard.admit(policy(), sid, role)
        print(token)
        return EX_OK
    if verb == "poll":
        sid = take(args, "--session")
        if not sid or args:
            return EX_USAGE
        trip = guard.poll(policy(), sid)
        if trip is not None:
            raise trip
        print(f"{NAME}: OK")
        return EX_OK
    if verb == "auto":
        sid = take(args, "--session")
        if not sid or args:
            return EX_USAGE
        guard.auto(policy(), sid)
        print(f"{NAME}: OK - session {sid} is in the run")
        return EX_OK
    if verb == "artifacts":
        problems = artifact_problems(policy(), args)
        for problem in problems:
            print(f"{NAME}: {problem}")
        return EX_REFUSED if problems else EX_OK
    if verb == "land-check":
        base = take(args, "--base")
        head = take(args, "--head")
        if not base or not head or args:
            return EX_USAGE
        problems = land_problems(policy(), guard.checkout, base, head)
        for problem in problems:
            print(f"{NAME}: {problem}")
        return EX_REFUSED if problems else EX_OK
    if verb == "drift" and not args:
        read = policy()
        found = drift(guard.checkout, read.upstream_sha if read.verified else read.ref)
        for path in found:
            print(f"{NAME}: drift - {path} differs from the upstream copy")
        return EX_REFUSED if found else EX_OK
    if verb == "auto-check" and not args:
        problems = auto_problems(guard.checkout, policy())
        for problem in problems:
            print(f"{NAME}: {problem}")
        return EX_REFUSED if problems else EX_OK
    if verb == "halt":
        host = take_bool(args, "--host")
        if args:
            return EX_USAGE
        guard.halt(host, "guard.py")
        print(f"{NAME}: halted {'the host' if host else guard.ck}")
        return EX_OK
    if verb == "verify" and not args:
        view = guard.view()
        state = latch(view, guard.checkout, guard.directory)
        if state.reasons():
            print(f"{NAME}: FAIL - {'; '.join(state.reasons())}")
            return EX_REFUSED
        print(
            f"{NAME}: OK - {len(view.entries)} entries, chain intact, head {view.head[:12]}"
        )
        return EX_OK
    if verb == "status" and not args:
        for line in status_lines(guard, policy()):
            print(line)
        return EX_OK
    return EX_USAGE


def main(argv: Sequence[str]) -> int:
    try:
        code = run(argv)
    except Refusal as exc:
        print(f"{NAME}: REFUSED - {exc} ({exc.stop_reason})")
        return EX_REFUSED
    except GuardError as exc:
        print(f"{NAME}: FAIL - {exc}")
        return EX_FAULT
    except ValueError as exc:
        print(f"{NAME}: bad value: {exc}", file=sys.stderr)
        return EX_USAGE
    if code == EX_USAGE:
        print(f"{NAME}: usage - see guard.py --help", file=sys.stderr)
    return code


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
