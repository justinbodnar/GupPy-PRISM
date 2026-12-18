"""Deploy hook for `make deploy`, ORCHESTRATOR.md step n (ADR-0014).

The Makefile runs it from the repository root, under an emptied environment,
with the locked interpreter in isolated mode (-I: no cwd, PYTHONPATH or user
site on sys.path; -B: no bytecode):

    env -0 | env -i ... .venv/bin/python -I -B tools/prism/deploy-check.py run TMP GIT

TMP is the target's temp dir (home/ and tmp/ inside it), which an EXIT trap
removes; GIT is the executable the Makefile found. The caller's environment
arrives on stdin, NUL-separated, so a value never sits on an argv. It is read
only when the declaration names variables, and only those names are kept.

1. The declaration, tools/prism/deploy.toml, must parse and hold exactly the
   keys ADR-0014 allows. It says whether the project has a deploy target.
2. target = false: no step runs and nothing is deployed, and the check says so.
   If HEAD's copy of the declaration says target = true, this fails: an
   activated project leaves the deploy path only through a commit.
3. target = true, the activated path:
   - a commit must exist and the worktree must be clean, so what deploys is
     what was committed;
   - every pass_env variable must be set and non-empty in the caller's
     environment, or no step runs;
   - the preflight, step and postflight entries run in that order, each in its
     own session with its time limit, stdin /dev/null and an environment built
     from nothing plus the pass_env variables. The first one that fails, hangs
     or cannot start stops the chain, and the rest are named as not run. A step
     that outlives its limit is stopped by process group (SIGTERM, then SIGKILL
     after KILL_GRACE); anything left in its group when it exits is killed;
   - step output goes through this process, which replaces each pass_env value,
     and each line of a multi-line value, with [redacted:NAME]. Masking matches
     exact strings of at least MIN_REDACTED bytes, so a step must still not print
     a credential.

    .venv/bin/python -I -B tools/prism/deploy-check.py env-diff EXAMPLE LIVE [LIVE ...]

is a preflight a downstream can declare: every key EXAMPLE declares must have a
non-empty value in a LIVE file. At least one LIVE file must exist, and one inside
the worktree must be ignored by git. It prints key names, never values.

Stdlib only. Exit status: 0 pass, 1 fail, 2 usage error.
"""

import contextlib
import os
import re
import selectors
import shutil
import signal
import subprocess
import sys
import time
import tomllib
import types
from collections.abc import Callable, Mapping, Sequence
from dataclasses import dataclass

NAME = "deploy-check"
DECLARATION = "tools/prism/deploy.toml"
PHASES = ("preflight", "step", "postflight")
ACTIVATED_KEYS = frozenset({"target", "pass_env", *PHASES})
STEP_KEYS = frozenset({"name", "argv", "timeout"})
STEP_NAME = re.compile(r"^[a-z0-9][a-z0-9-]{0,63}$")
ENV_NAME = re.compile(r"^[A-Z_][A-Z0-9_]*$")
# The runner sets these for every step, so pass_env cannot replace them.
RUNNER_ENV = frozenset(
    {"PATH", "TMPDIR", "XDG_CACHE_HOME", "LANG", "LC_ALL", "NO_COLOR"}
)
# These change how a program starts or which repository and makefile it acts on.
CONTROL_ENV = re.compile(r"^(?:LD_|PYTHON|GIT_|MAKE|BASH_ENV$|ENV$|IFS$)")
MAX_STEPS = 32
MAX_ARGS = 64
MAX_PASS_ENV = 64
TIMEOUT = (1, 3600)
GIT_TIMEOUT = 60
KILL_GRACE = 5.0
DRAIN_GRACE = 1.0
POLL = 0.1
MIN_REDACTED = 4
MAX_PARTIAL = 65536
DIRTY_LINES = 20
SHELLS = frozenset({"sh", "bash", "dash", "zsh", "ksh", "mksh", "ash", "busybox"})
SHELL_FLAG = re.compile(r"^-[A-Za-z]*c[A-Za-z]*$")
URL_USERINFO = re.compile(r"://[^/@\s]*:[^/@\s]*@")
CREDENTIAL_NAME = re.compile(
    r"(?i)(?:passw(?:or)?d|passphrase|secret|token|credential|api[-_]?key|"
    r"private[-_]?key|(?:^|[-_])pwd(?:[-_]|$))"
)
# A flag that names where a credential is, not the credential.
REFERENCE_NAME = re.compile(r"(?i)[-_](?:file|path|env|stdin|fd)$")
ENV_LINE = re.compile(rb"^(?:export[ \t]+)?([A-Z_][A-Z0-9_]*)=(.*)$")
SIGNALS = (signal.SIGTERM, signal.SIGHUP, signal.SIGINT)
USAGE = (
    "usage: deploy-check.py run TMP GIT\n"
    "       deploy-check.py env-diff EXAMPLE LIVE [LIVE ...]"
)


class Failure(Exception):
    """A problem that fails the check; the message is printed."""


@dataclass(frozen=True)
class Step:
    """One declared step."""

    phase: str
    name: str
    argv: tuple[str, ...]
    timeout: int


@dataclass(frozen=True)
class Declaration:
    """tools/prism/deploy.toml, validated."""

    target: bool
    pass_env: tuple[str, ...] = ()
    steps: tuple[Step, ...] = ()


def fail(problems: Sequence[str]) -> Failure:
    """One Failure listing every problem."""
    return Failure("\n".join(f"{NAME}: FAIL - {problem}" for problem in problems))


def say(text: str) -> None:
    """Print at once, in order with the step output written around it."""
    print(text, flush=True)


def credential_arg(arg: str, following: bool) -> bool:
    """An argv item that looks like it carries a credential."""
    if URL_USERINFO.search(arg):
        return True
    name, sep, value = arg.partition("=")
    name = name.lstrip("-")
    if REFERENCE_NAME.search(name) or not CREDENTIAL_NAME.search(name):
        return False
    if sep:
        return bool(value)
    return arg.startswith("-") and following


def shell_one_liner(argv: Sequence[str]) -> bool:
    """A shell anywhere in the argv (behind env or sudo too) given a -c flag."""
    for index, arg in enumerate(argv):
        if os.path.basename(arg) in SHELLS and any(
            SHELL_FLAG.match(later) for later in argv[index + 1 :]
        ):
            return True
    return False


def step_problems(
    where: str, phase: str, entry: object
) -> tuple[list[str], Step | None]:
    """Validate one [[deploy.<phase>]] table; no message echoes a value."""
    if not isinstance(entry, dict) or set(entry) != STEP_KEYS:
        return [f"{where} must hold exactly name, argv and timeout"], None
    problems: list[str] = []
    name = entry["name"]
    if not isinstance(name, str) or not STEP_NAME.match(name):
        problems.append(f"{where}: name must match {STEP_NAME.pattern}")
        name = "?"
    argv = entry["argv"]
    good: tuple[str, ...] = ()
    if (
        not isinstance(argv, list)
        or not 1 <= len(argv) <= MAX_ARGS
        or not all(isinstance(arg, str) and arg and "\0" not in arg for arg in argv)
    ):
        problems.append(
            f"{where}: argv must be a list of 1 to {MAX_ARGS} non-empty strings "
            "(an argv; no shell)"
        )
    else:
        good = tuple(str(arg) for arg in argv)
        if shell_one_liner(good):
            problems.append(
                f"{where}: argv runs a shell with -c; put the commands in a committed "
                "script (a failure inside a one-liner can be masked)"
            )
        for index, arg in enumerate(good):
            if credential_arg(arg, index + 1 < len(good)):
                problems.append(
                    f"{where}: argv[{index}] looks like a credential (value not "
                    "shown); name the variable in pass_env and read it in the step"
                )
    timeout = entry["timeout"]
    if type(timeout) is not int or not TIMEOUT[0] <= timeout <= TIMEOUT[1]:
        problems.append(
            f"{where}: timeout must be an integer from {TIMEOUT[0]} to {TIMEOUT[1]} "
            "(seconds)"
        )
        timeout = TIMEOUT[0]
    return problems, Step(phase, str(name), good, timeout)


def parse_declaration(data: Mapping[str, object]) -> Declaration:
    """Validate the parsed TOML; every problem is listed."""
    path = DECLARATION
    table = data.get("deploy")
    if set(data) != {"deploy"} or not isinstance(table, dict):
        tables = ", ".join(sorted(data)) or "nothing"
        raise fail([f"{path} must hold exactly one table, [deploy] (found: {tables})"])
    target = table.get("target")
    if type(target) is not bool:
        raise fail([f"{path}: [deploy] target must be true or false (a TOML boolean)"])
    if not target:
        extra = sorted(set(table) - {"target"})
        if extra:
            raise fail(
                [
                    f"{path}: with target = false, [deploy] allows no other key; "
                    f"found {', '.join(extra)}"
                ]
            )
        return Declaration(target=False)
    problems: list[str] = []
    missing = sorted(ACTIVATED_KEYS - set(table))
    extra = sorted(set(table) - ACTIVATED_KEYS)
    if missing:
        problems.append(f"{path}: target = true needs {', '.join(missing)} (ADR-0014)")
    if extra:
        problems.append(f"{path}: [deploy] has unknown keys {', '.join(extra)}")
    names = table.get("pass_env", [])
    good_names: tuple[str, ...] = ()
    if (
        not isinstance(names, list)
        or len(names) > MAX_PASS_ENV
        or len(set(map(str, names))) != len(names)
        or not all(isinstance(item, str) and ENV_NAME.match(item) for item in names)
    ):
        problems.append(
            f"{path}: pass_env must list at most {MAX_PASS_ENV} distinct variable "
            "NAMES (never a value)"
        )
    else:
        good_names = tuple(str(item) for item in names)
        for item in good_names:
            if item in RUNNER_ENV or CONTROL_ENV.match(item):
                problems.append(
                    f"{path}: pass_env cannot name {item}: the runner sets it, or it "
                    "changes how programs start"
                )
    steps: list[Step] = []
    for phase in PHASES:
        entries = table.get(phase, [])
        if not isinstance(entries, list) or not 1 <= len(entries) <= MAX_STEPS:
            problems.append(
                f"{path}: [[deploy.{phase}]] must appear 1 to {MAX_STEPS} times: no "
                "phase can be left out"
            )
            continue
        for index, entry in enumerate(entries):
            found, step = step_problems(f"{path} deploy.{phase}[{index}]", phase, entry)
            problems.extend(found)
            if step is not None:
                steps.append(step)
    seen = [step.name for step in steps]
    for repeated in sorted({item for item in seen if seen.count(item) > 1} - {"?"}):
        problems.append(f"{path}: the step name {repeated} is used twice")
    if problems:
        raise fail(problems)
    return Declaration(True, good_names, tuple(steps))


def load_declaration() -> Declaration:
    """Read and validate tools/prism/deploy.toml."""
    if not os.path.isfile(DECLARATION):
        raise fail(
            [
                f"{DECLARATION} not found: it must declare whether this project has a "
                "deploy target (target = false or target = true; ADR-0014)"
            ]
        )
    try:
        with open(DECLARATION, "rb") as handle:
            data = tomllib.load(handle)
    except (OSError, UnicodeDecodeError, tomllib.TOMLDecodeError) as exc:
        raise fail([f"{DECLARATION} is not valid TOML ({exc})"]) from None
    return parse_declaration(data)


def git_env(tmp: str) -> dict[str, str]:
    """git's environment: no user or system config."""
    return {
        "PATH": "/usr/bin:/bin",
        "HOME": os.path.join(tmp, "home"),
        "LANG": "C.UTF-8",
        "GIT_CONFIG_NOSYSTEM": "1",
    }


def git_run(
    git: str, args: Sequence[str], env: dict[str, str]
) -> subprocess.CompletedProcess[bytes]:
    """Run git without touching the index; a hang or a failure to start fails."""
    try:
        return subprocess.run(
            [git, "--no-optional-locks", "-c", "core.excludesFile=/dev/null", *args],
            stdin=subprocess.DEVNULL,
            capture_output=True,
            env=env,
            timeout=GIT_TIMEOUT,
            check=False,
        )
    except subprocess.TimeoutExpired:
        raise fail([f"git did not finish within {GIT_TIMEOUT} s"]) from None
    except OSError as exc:
        raise fail([f"cannot run git ({exc.strerror})"]) from None


def require_work_tree(git: str, env: dict[str, str]) -> None:
    """Fail outside a git work tree."""
    result = git_run(git, ["rev-parse", "--is-inside-work-tree"], env)
    if result.returncode != 0 or result.stdout.strip() != b"true":
        raise fail(["this directory is not inside a git work tree"])


def head_commit(git: str, env: dict[str, str]) -> str | None:
    """HEAD's short hash, or None before the first commit."""
    result = git_run(git, ["rev-parse", "--verify", "--short=12", "HEAD"], env)
    return result.stdout.decode().strip() if result.returncode == 0 else None


def head_declares_target(git: str, env: dict[str, str]) -> bool:
    """Whether HEAD's committed declaration says target = true."""
    result = git_run(git, ["cat-file", "blob", f"HEAD:{DECLARATION}"], env)
    if result.returncode != 0:
        return False
    try:
        table = tomllib.loads(result.stdout.decode("utf-8")).get("deploy")
    except (UnicodeDecodeError, tomllib.TOMLDecodeError):
        return False
    return isinstance(table, dict) and table.get("target") is True


def caller_env(names: Sequence[str]) -> dict[str, str]:
    """The declared variables from stdin (`env -0`); every other one is dropped."""
    if not names:
        return {}
    wanted = {os.fsencode(name) for name in names}
    found: dict[str, str] = {}
    for entry in sys.stdin.buffer.read().split(b"\0"):
        name, sep, value = entry.partition(b"=")
        if sep and name in wanted and value:
            found[os.fsdecode(name)] = os.fsdecode(value)
    missing = [name for name in names if name not in found]
    if missing:
        raise fail(
            [
                "pass_env variables not set or empty in the caller's environment: "
                f"{', '.join(missing)}. No step ran"
            ]
        )
    return found


class Redactor:
    """Replaces each declared value in step output; holds back a partial match."""

    def __init__(self, values: Mapping[str, str]) -> None:
        pairs: list[tuple[bytes, bytes]] = []
        for name, value in values.items():
            mask = f"[redacted:{name}]".encode()
            for line in os.fsencode(value).splitlines():
                if len(line) >= MIN_REDACTED:
                    pairs.append((line, mask))
        pairs.sort(key=lambda pair: len(pair[0]), reverse=True)
        self.pairs = pairs
        self.keep = max((len(pair[0]) for pair in pairs), default=1) - 1
        self.buffer = b""

    def scrub(self, data: bytes) -> bytes:
        """Replace every whole value."""
        for needle, mask in self.pairs:
            data = data.replace(needle, mask)
        return data

    def feed(self, data: bytes) -> bytes:
        """What is safe to print now. A value holds no newline, so a complete line
        is safe; a very long partial line keeps only the tail a value could span."""
        if not self.pairs:
            return data
        self.buffer = self.scrub(self.buffer + data)
        cut = self.buffer.rfind(b"\n") + 1
        if len(self.buffer) - cut > MAX_PARTIAL:
            cut = len(self.buffer) - self.keep
        out, self.buffer = self.buffer[:cut], self.buffer[cut:]
        return out

    def flush(self) -> bytes:
        """The rest, at the end of a step."""
        out, self.buffer = self.scrub(self.buffer), b""
        return out


def exited(proc: subprocess.Popen[bytes]) -> bool:
    """True once the process has exited. It is not reaped, so its pid, which is
    also its process group id, cannot be reused before stop() reaps it."""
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


def emit(data: bytes) -> None:
    """Write step output through at once."""
    if data:
        sys.stdout.buffer.write(data)
        sys.stdout.buffer.flush()


def pump(
    proc: subprocess.Popen[bytes], fd: int, timeout: int, out: Callable[[bytes], None]
) -> bool:
    """Pass output on until the leader exits; False if the limit passes first."""
    os.set_blocking(fd, False)
    deadline = time.monotonic() + timeout
    with selectors.DefaultSelector() as selector:
        selector.register(fd, selectors.EVENT_READ)
        eof = False
        while True:
            left = deadline - time.monotonic()
            if left <= 0:
                return False
            if eof:
                time.sleep(min(left, POLL))
            elif selector.select(min(left, POLL)):
                data = os.read(fd, MAX_PARTIAL)
                if data:
                    out(data)
                else:
                    eof = True
                    selector.unregister(fd)
            if exited(proc):
                return True


def drain(fd: int, out: Callable[[bytes], None]) -> None:
    """What the group wrote before it stopped; a holder that escaped the group
    cannot keep this waiting past DRAIN_GRACE."""
    deadline = time.monotonic() + DRAIN_GRACE
    with selectors.DefaultSelector() as selector:
        selector.register(fd, selectors.EVENT_READ)
        while (left := deadline - time.monotonic()) > 0 and selector.select(left):
            data = os.read(fd, MAX_PARTIAL)
            if not data:
                return
            out(data)


def run_step(
    step: Step, env: dict[str, str], values: Mapping[str, str]
) -> tuple[bool, int]:
    """Run one step in its own session; (finished in time, exit status)."""
    redactor = Redactor(values)
    try:
        proc = subprocess.Popen(
            list(step.argv),
            stdin=subprocess.DEVNULL,
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT,
            env=env,
            start_new_session=True,
        )
    except OSError as exc:
        raise Failure(f"could not start ({exc.strerror})") from None
    stream = proc.stdout
    if stream is None:
        stop(proc)
        raise Failure("could not start (no output pipe)")
    fd = stream.fileno()
    finished = False
    status = 1
    try:
        finished = pump(proc, fd, step.timeout, lambda data: emit(redactor.feed(data)))
    finally:
        status = stop(proc)
        with contextlib.suppress(BrokenPipeError):
            drain(fd, lambda data: emit(redactor.feed(data)))
            emit(redactor.flush())
        stream.close()
    return finished, status


def child_env(tmp: str, values: Mapping[str, str]) -> dict[str, str]:
    """What a step sees: built from nothing, plus the declared variables."""
    home = os.path.join(tmp, "home")
    env = {
        "PATH": os.pathsep.join((os.path.abspath(".venv/bin"), "/usr/bin", "/bin")),
        "HOME": home,
        "XDG_CACHE_HOME": os.path.join(home, ".cache"),
        "TMPDIR": os.path.join(tmp, "tmp"),
        "LANG": "C.UTF-8",
        "LC_ALL": "C.UTF-8",
        "PYTHONDONTWRITEBYTECODE": "1",
        "PYTHONNOUSERSITE": "1",
        "NO_COLOR": "1",
    }
    env.update(values)
    return env


def outcome(status: int) -> str:
    """A step's exit status in words."""
    return f"was killed by signal {-status}" if status < 0 else f"exited {status}"


def activated(declaration: Declaration, tmp: str, git: str) -> int:
    """target = true: a clean, committed tree, then every step in order."""
    genv = git_env(tmp)
    commit = head_commit(git, genv)
    if commit is None:
        raise fail(["target = true needs a commit to deploy; this repository has none"])
    dirty = git_run(git, ["status", "--porcelain", "--untracked-files=all"], genv)
    if dirty.returncode != 0:
        raise fail([f"git status exited {dirty.returncode}"])
    if dirty.stdout.strip():
        lines = dirty.stdout.decode("utf-8", "replace").rstrip().splitlines()
        listing = "\n".join(f"    {line}" for line in lines[:DIRTY_LINES])
        raise fail(
            [
                "the worktree has uncommitted changes, so what would deploy is not "
                f"what was committed:\n{listing}"
            ]
        )
    values = caller_env(declaration.pass_env)
    env = child_env(tmp, values)
    steps = declaration.steps
    total = len(steps)
    names = ", ".join(declaration.pass_env) or "none"
    say(f"{NAME}: deploying commit {commit}: {total} steps, pass_env names: {names}")
    for index, step in enumerate(steps, 1):
        label = f"[{index}/{total} {step.phase}] {step.name}"
        rest = ", ".join(later.name for later in steps[index:]) or "none"
        say(f"{NAME}: {label}: running (limit {step.timeout} s)")
        started = time.monotonic()
        try:
            finished, status = run_step(step, env, values)
        except Failure as exc:
            raise fail([f"{label} {exc}; NOT run: {rest}"]) from None
        except SystemExit:
            say(f"{NAME}: FAIL - interrupted during {label}; NOT run: {rest}")
            raise
        took = time.monotonic() - started
        if not finished:
            raise fail(
                [
                    f"{label} did not finish within {step.timeout} s and was stopped; "
                    f"NOT run: {rest}"
                ]
            )
        if status != 0:
            raise fail([f"{label} {outcome(status)}; NOT run: {rest}"])
        say(f"{NAME}: {label}: OK in {took:.1f} s")
    say(
        f"{NAME}: deployed commit {commit}: {total} of {total} steps ran in order and "
        "passed"
    )
    return 0


def run(args: Sequence[str]) -> int:
    """The `deploy` target."""
    tmp, git = args
    declaration = load_declaration()
    genv = git_env(tmp)
    require_work_tree(git, genv)
    if declaration.target:
        return activated(declaration, tmp, git)
    if head_declares_target(git, genv):
        raise fail(
            [
                f"HEAD's {DECLARATION} says target = true but the worktree copy says "
                "target = false: an activated project leaves the deploy path only "
                "through a commit (ADR-0014)"
            ]
        )
    say(
        f"{NAME}: no deploy target declared ({DECLARATION}: target = false): no step "
        "ran, nothing was deployed"
    )
    return 0


def env_keys(path: str) -> dict[str, bool]:
    """Each key in a dotenv file and whether its value is non-empty; keeps no value."""
    try:
        with open(path, "rb") as handle:
            lines = handle.read().splitlines()
    except OSError as exc:
        raise fail([f"cannot read {path} ({exc.strerror})"]) from None
    keys: dict[str, bool] = {}
    for line in lines:
        match = ENV_LINE.match(line)
        if match:
            value = match.group(2).strip().strip(b"\"'")
            name = match.group(1).decode("ascii")
            keys[name] = keys.get(name, False) or bool(value)
    return keys


def env_diff(args: Sequence[str]) -> int:
    """Halt when the example declares a key no live file sets; names only."""
    example, *live = args
    if not os.path.isfile(example):
        raise fail([f"{example} not found: a drift check over nothing proves nothing"])
    declared = env_keys(example)
    if not declared:
        raise fail(
            [f"{example} declares no keys: a drift check over nothing proves nothing"]
        )
    git = shutil.which("git", path="/usr/bin:/bin")
    if git is None:
        raise fail(["git not found in /usr/bin or /bin"])
    present = [path for path in live if os.path.isfile(path)]
    if not present:
        raise fail([f"none of the live env files exists: {', '.join(live)}"])
    genv = git_env("/nonexistent")
    root = os.getcwd()
    problems: list[str] = []
    found: dict[str, bool] = {}
    for path in present:
        if os.path.commonpath([root, os.path.abspath(path)]) == root:
            ignored = git_run(git, ["check-ignore", "-q", "--", path], genv)
            if ignored.returncode != 0:
                problems.append(
                    f"{path} is inside the worktree and not ignored by git: a live "
                    "env file must not be committable"
                )
        for name, has_value in env_keys(path).items():
            found[name] = found.get(name, False) or has_value
    missing = sorted(name for name in declared if not found.get(name, False))
    if missing:
        problems.append(
            f"{example} declares keys not set in {', '.join(present)}: "
            f"{', '.join(missing)} (see {example} or the ADR that added each)"
        )
    if problems:
        raise fail(problems)
    say(
        f"env-diff: OK - {len(declared)} keys declared in {example}, all set in "
        f"{', '.join(present)}"
    )
    return 0


def on_signal(signum: int, _frame: types.FrameType | None) -> None:
    """The first signal unwinds through the finally that stops the step; later
    ones are ignored, so they cannot cut that cleanup short."""
    for other in SIGNALS:
        signal.signal(other, signal.SIG_IGN)
    raise SystemExit(128 + signum)


def main(argv: list[str]) -> int:
    """Check and run; 0 pass, 1 fail, 2 usage."""
    if len(argv) == 4 and argv[1] == "run":
        mode, args = run, argv[2:]
    elif len(argv) >= 4 and argv[1] == "env-diff":
        mode, args = env_diff, argv[2:]
    else:
        print(USAGE, file=sys.stderr)
        return 2
    for signum in SIGNALS:
        signal.signal(signum, on_signal)
    try:
        try:
            return mode(args)
        except Failure as exc:
            say(str(exc))
            say(f"{NAME}: FAIL - fix the cause; nothing here can be skipped (ADR-0014)")
            return 1
    except BrokenPipeError:
        with contextlib.suppress(OSError):
            os.dup2(os.open(os.devnull, os.O_WRONLY), sys.stdout.fileno())
        print(f"{NAME}: FAIL - the output was closed; no step runs on", file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main(sys.argv))
