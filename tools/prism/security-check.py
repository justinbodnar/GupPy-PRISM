"""Security-scan checker for `make security-gate` and `make security` (ADR-0011).

The Makefile runs it from the repository root, under an emptied environment,
with the locked interpreter in isolated mode (-I: no cwd, PYTHONPATH or user
site on sys.path; -B: no bytecode):

    .venv/bin/python -I -B tools/prism/security-check.py gate|advisory \
        TMP GIT BANDIT SEMGREP BANDIT_VERSION SEMGREP_VERSION

TMP is the stage's temp dir, which an EXIT trap removes; GIT, BANDIT and
SEMGREP are the executables the Makefile checked. `gate` (the security-gate
stage) fails on any finding; `advisory` (`make security`, ORCHESTRATOR.md m.1)
reports findings and passes. Both fail when a scan cannot be trusted. Steps:

1. Configs. The three bandit profiles (tools/prism/bandit.toml,
   bandit-tools.toml, bandit-advisory.toml) must parse and hold only the keys
   used there; every skip must be a test bandit loads; the two semgrep rule
   files must declare unique rule ids. bandit must load exactly BANDIT_TESTS
   (the 75 tests of bandit 1.9.4): a plugin that fails to load cannot vanish
   silently. Update the set with the pin.
2. Files. git lists the worktree: tracked and untracked files, minus ignored
   ones, with the GIT_INDEX_FILE a commit hook passes. Every *.py is scanned;
   *.pyi stubs carry no runtime code and are not. A listed *.py that is not
   in the worktree (its index copy would be committed unscanned), a *.pyw, an
   *.ipynb, or a file without a .py suffix whose first line is a python
   shebang fails, because neither scanner would see it. A file directly in a
   directory listed in bandit-tools.toml [tool.prism.security] dirs is in the
   tools scope; every other one is in the code scope.
3. bandit, once per scope, with that scope's profile (gate: bandit.toml;
   advisory: bandit-advisory.toml; both: bandit-tools.toml for the tools
   scope): every test at every severity and confidence, # nosec inert, no
   default excludes, the files passed explicitly, so a .bandit file is never
   read. The report must list no error, cover exactly the scope's files and
   agree with bandit's exit status, and stderr must be empty.
4. semgrep, once over every file, with the OCaml engine (scan --experimental)
   and only the repo-owned rule files: no registry, no metrics, no version
   check, # nosemgrep inert, no size limit, warnings and timeouts fatal
   (--strict), paths matched against the repository root. The report must list
   no error and no skipped rule, cover exactly the files, show every declared
   rule run and agree with semgrep's exit status, and stderr must be empty.

Every child gets an emptied environment: PATH starting with the venv's bin
directory, HOME, XDG_CACHE_HOME and TMPDIR inside TMP, C.UTF-8 and no bytecode,
so no SEMGREP_*, PYTHON*, proxy or CA variable reaches a scanner and nothing
is written outside TMP. A child that runs longer than CHILD_TIMEOUT fails.
Each scan prints its findings (rule and file:line only) and one line in the
m.1 shape, "Ran N rules on M files: K findings.". All three scans always run,
so one pass reports everything.

Stdlib only. Exit status: 0 pass, 1 fail, 2 usage error.
"""

import json
import os
import posixpath
import re
import subprocess
import sys
import tomllib
from collections.abc import Sequence
from dataclasses import dataclass, field

NAME = "security-check"
MODES = ("gate", "advisory")
CODE_PROFILE = "tools/prism/bandit.toml"
TOOLS_PROFILE = "tools/prism/bandit-tools.toml"
ADVISORY_PROFILE = "tools/prism/bandit-advisory.toml"
RULE_FILES = (
    "tools/prism/semgrep-security.yaml",
    "tools/prism/semgrep-boundaries.yaml",
)
TEST_ID = re.compile(r"\bB[0-9]{3}\b")
BANDIT_TESTS = frozenset(
    TEST_ID.findall(
        """
        B101 B102 B103 B104 B105 B106 B107 B108 B110 B112 B113 B201 B202 B301 B302
        B303 B304 B305 B306 B307 B308 B310 B311 B312 B313 B314 B315 B316 B317 B318
        B319 B321 B323 B324 B401 B402 B403 B404 B405 B406 B407 B408 B409 B411 B412
        B413 B415 B501 B502 B503 B504 B505 B506 B507 B508 B509 B601 B602 B603 B604
        B605 B606 B607 B608 B609 B610 B611 B612 B613 B614 B615 B701 B702 B703 B704
        """
    )
)
LOADED_HEADER = "The following tests were discovered and loaded:"
RULE_ID = re.compile(r"^\s*- id:\s*(\S+)\s*$")
UNSCANNABLE = (".pyw", ".ipynb")
CHILD_TIMEOUT = 300
SEMGREP_TIMEOUT = "5"
SEMGREP_TIMEOUT_THRESHOLD = "3"
USAGE = (
    f"{NAME}: usage: {NAME}.py gate|advisory TMP GIT BANDIT SEMGREP "
    "BANDIT_VERSION SEMGREP_VERSION"
)

Finding = tuple[str, str, int]


class Failure(Exception):
    """A problem that stops the check before any scan; the message is printed."""


@dataclass(frozen=True)
class Profile:
    """One bandit profile: its file, its skipped tests and, for the tools
    scope, the directories whose files it scans."""

    path: str
    skips: frozenset[str]
    dirs: tuple[str, ...]


@dataclass
class Scan:
    """One scanner run: what it ran, what it found, and why it is untrusted."""

    label: str
    rules: int
    files: int
    findings: list[Finding] = field(default_factory=list)
    problems: list[str] = field(default_factory=list)


def table(value: object, where: str, allowed: set[str]) -> dict[str, object]:
    """`value` as a TOML table whose keys are all in `allowed`."""
    if not isinstance(value, dict):
        raise Failure(f"{NAME}: {where} must be a table")
    unknown = sorted(str(key) for key in value if key not in allowed)
    if unknown:
        raise Failure(
            f"{NAME}: {where} has unsupported key(s) {', '.join(unknown)}; "
            f"only {', '.join(sorted(allowed))} may appear (ADR-0011)"
        )
    return {str(key): item for key, item in value.items()}


def strings(value: object, where: str) -> tuple[str, ...]:
    """`value` as a non-empty list of distinct non-empty strings."""
    if not isinstance(value, list) or not value:
        raise Failure(f"{NAME}: {where} must be a non-empty list of strings")
    items: list[str] = []
    for item in value:
        if not isinstance(item, str) or not item or item in items:
            raise Failure(f"{NAME}: {where} must list distinct non-empty strings")
        items.append(item)
    return tuple(items)


def load_profile(path: str, *, scoped: bool) -> Profile:
    """Read one bandit profile; only the keys the profiles use are accepted."""
    try:
        with open(path, "rb") as handle:
            data = tomllib.load(handle)
    except OSError as exc:
        raise Failure(f"{NAME}: cannot read {path} ({exc.strerror})") from None
    except tomllib.TOMLDecodeError as exc:
        raise Failure(f"{NAME}: {path} is not valid TOML ({exc})") from None
    top = table(data, path, {"tool"})
    tool = table(
        top.get("tool"),
        f"{path} [tool]",
        {"bandit", "prism"} if scoped else {"bandit"},
    )
    bandit = table(
        tool.get("bandit"), f"{path} [tool.bandit]", {"skips", "assert_used"}
    )
    skips: tuple[str, ...] = ()
    if "skips" in bandit:
        skips = strings(bandit["skips"], f"{path} [tool.bandit] skips")
    if "assert_used" in bandit:
        assert_used = table(
            bandit["assert_used"], f"{path} [tool.bandit.assert_used]", {"skips"}
        )
        strings(assert_used.get("skips"), f"{path} [tool.bandit.assert_used] skips")
    unknown = sorted(set(skips) - BANDIT_TESTS)
    if unknown:
        raise Failure(
            f"{NAME}: {path} skips {', '.join(unknown)}, which bandit does not load"
        )
    dirs: tuple[str, ...] = ()
    if scoped:
        prism = table(tool.get("prism"), f"{path} [tool.prism]", {"security"})
        security = table(
            prism.get("security"), f"{path} [tool.prism.security]", {"dirs"}
        )
        dirs = strings(security.get("dirs"), f"{path} [tool.prism.security] dirs")
        for directory in dirs:
            if directory != posixpath.normpath(directory) or directory.startswith(
                ("/", "..")
            ):
                raise Failure(
                    f"{NAME}: {path} dirs entry {directory!r} must be a "
                    "normalized path relative to the repository root"
                )
    return Profile(path=path, skips=frozenset(skips), dirs=dirs)


def rule_ids(paths: Sequence[str]) -> frozenset[str]:
    """The rule ids the semgrep rule files declare; each file declares one
    or more, and no id appears twice."""
    ids: list[str] = []
    for path in paths:
        try:
            with open(path, encoding="utf-8") as handle:
                lines = handle.read().splitlines()
        except (OSError, UnicodeDecodeError) as exc:
            raise Failure(f"{NAME}: cannot read {path} ({exc})") from None
        found = [match.group(1) for line in lines if (match := RULE_ID.match(line))]
        if not found:
            raise Failure(f"{NAME}: {path} declares no rule")
        ids.extend(found)
    repeated = sorted({rule for rule in ids if ids.count(rule) > 1})
    if repeated:
        raise Failure(f"{NAME}: rule id(s) declared twice: {', '.join(repeated)}")
    return frozenset(ids)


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
        raise Failure(
            f"{NAME}: {argv[0]} did not finish within {CHILD_TIMEOUT} s"
        ) from None
    except OSError as exc:
        raise Failure(f"{NAME}: cannot run {argv[0]} ({exc.strerror})") from None


def indented(data: bytes) -> str:
    """Child output as text, indented for the report."""
    lines = data.decode("utf-8", "replace").strip().splitlines()
    return "\n".join(f"    {line}" for line in lines)


def scanner_env(tmp: str, venv_bin: str) -> dict[str, str]:
    """The only environment a scanner sees."""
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


def python_shebang(path: str) -> bool:
    """True when the file's first line is a #! line that names python."""
    try:
        with open(path, "rb") as handle:
            first = handle.readline(512)
    except OSError:
        return False
    return first.startswith(b"#!") and b"python" in first


def list_files(git: str, tmp: str) -> list[str]:
    """Every *.py in the worktree, sorted; anything neither scanner would see
    fails."""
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
        raise Failure(
            f"{NAME}: git ls-files exited {result.returncode} (is this a git work "
            f"tree?):\n{indented(result.stderr)}"
        )
    listed = sorted({os.fsdecode(path) for path in result.stdout.split(b"\0") if path})
    files: list[str] = []
    problems: list[str] = []
    for path in listed:
        suffix = posixpath.splitext(path)[1]
        if suffix == ".py":
            if os.path.isfile(path):
                files.append(path)
            else:
                problems.append(
                    f"{path}: listed by git but not in the worktree, so its index "
                    "copy would be committed unscanned (git rm it, or restore it)"
                )
        elif suffix in UNSCANNABLE:
            problems.append(
                f"{path}: neither scanner reads {suffix} files (convert it to .py)"
            )
        elif suffix != ".pyi" and os.path.isfile(path) and python_shebang(path):
            problems.append(
                f"{path}: a python script without the .py suffix is not scanned "
                "(rename it to .py)"
            )
    if problems:
        raise Failure("\n".join(f"{NAME}: FAIL - {problem}" for problem in problems))
    if not files:
        raise Failure(f"{NAME}: git lists no Python file to scan")
    return files


def loaded_tests(bandit: str, env: dict[str, str]) -> None:
    """bandit must load exactly BANDIT_TESTS."""
    result = run([bandit, "-h"], env)
    if result.returncode != 0 or result.stderr.strip():
        raise Failure(
            f"{NAME}: {bandit} -h exited {result.returncode}:\n{indented(result.stderr)}"
        )
    listing = result.stdout.decode("utf-8", "replace").partition(LOADED_HEADER)[2]
    loaded = frozenset(TEST_ID.findall(listing))
    missing = sorted(BANDIT_TESTS - loaded)
    extra = sorted(loaded - BANDIT_TESTS)
    if missing or extra:
        raise Failure(
            f"{NAME}: bandit loads a different test set than this checker pins "
            f"(missing: {', '.join(missing) or 'none'}; unexpected: "
            f"{', '.join(extra) or 'none'}); a plugin may have failed to load"
        )


def read_json(path: str) -> object:
    """A JSON report, or None when it is missing or unreadable."""
    try:
        with open(path, encoding="utf-8") as handle:
            data: object = json.load(handle)
    except (OSError, UnicodeDecodeError, json.JSONDecodeError):
        return None
    return data


def compare(scan: Scan, tool: str, scanned: set[str], files: Sequence[str]) -> None:
    """The scanner must have scanned exactly `files`."""
    for path in sorted(set(files) - scanned):
        scan.problems.append(f"{tool} did not scan {path}")
    for path in sorted(scanned - set(files)):
        scan.problems.append(f"{tool} scanned {path}, which it was not given")


def agree(scan: Scan, tool: str, returncode: int) -> None:
    """The exit status must match the report: 1 with findings, 0 without."""
    if returncode in (0, 1) and (returncode == 1) != bool(scan.findings):
        scan.problems.append(
            f"{tool} exited {returncode} but its report lists "
            f"{len(scan.findings)} finding(s)"
        )


def bandit_scan(
    bandit: str,
    version: str,
    profile: Profile,
    scope: str,
    files: Sequence[str],
    tmp: str,
    env: dict[str, str],
) -> Scan:
    """One bandit run over one scope."""
    scan = Scan(
        label=f"bandit {version}, {scope} scope ({profile.path})",
        rules=len(BANDIT_TESTS - profile.skips),
        files=len(files),
    )
    report = os.path.join(tmp, f"bandit-{scope}.json")
    argv = [
        bandit,
        "-q",
        "-f",
        "json",
        "-o",
        report,
        "-x",
        "",
        "--ignore-nosec",
        "--severity-level",
        "all",
        "--confidence-level",
        "all",
        "-c",
        profile.path,
        "--",
        *files,
    ]
    try:
        result = run(argv, env)
    except Failure as exc:
        scan.problems.append(str(exc))
        return scan
    if result.stderr.strip():
        scan.problems.append(
            "bandit printed diagnostics (a config, plugin or parse problem):\n"
            + indented(result.stderr)
        )
    if result.returncode not in (0, 1):
        scan.problems.append(f"bandit exited {result.returncode}: it did not finish")
    data = read_json(report)
    if not isinstance(data, dict):
        scan.problems.append("bandit wrote no readable JSON report")
        return scan
    errors = data.get("errors")
    results = data.get("results")
    metrics = data.get("metrics")
    if not isinstance(errors, list) or not isinstance(results, list):
        scan.problems.append("bandit's report has no errors or results list")
        return scan
    if not isinstance(metrics, dict):
        scan.problems.append("bandit's report has no metrics")
        return scan
    for error in errors:
        where = error.get("filename", "?") if isinstance(error, dict) else "?"
        reason = error.get("reason", error) if isinstance(error, dict) else error
        scan.problems.append(f"bandit could not scan {strip(where)}: {reason}")
    scanned = {strip(str(path)) for path in metrics if path != "_totals"}
    compare(scan, "bandit", scanned, files)
    for issue in results:
        if not isinstance(issue, dict):
            scan.problems.append("bandit's report holds a malformed result")
            continue
        line = issue.get("line_number")
        scan.findings.append(
            (
                str(issue.get("test_id")),
                strip(str(issue.get("filename"))),
                line if isinstance(line, int) else 0,
            )
        )
    agree(scan, "bandit", result.returncode)
    return scan


def strip(path: object) -> str:
    """bandit names explicit targets with a leading ./; drop it."""
    name = str(path)
    return name[2:] if name.startswith("./") else name


def semgrep_scan(
    semgrep: str,
    version: str,
    rules: frozenset[str],
    files: Sequence[str],
    env: dict[str, str],
) -> Scan:
    """One semgrep run over every file."""
    scan = Scan(
        label=f"semgrep {version}, OCaml engine ({', '.join(RULE_FILES)})",
        rules=len(rules),
        files=len(files),
    )
    configs = [item for path in RULE_FILES for item in ("--config", path)]
    argv = [
        semgrep,
        "scan",
        "--experimental",
        *configs,
        "--metrics",
        "off",
        "--disable-version-check",
        "--disable-nosem",
        "--no-rewrite-rule-ids",
        "--project-root",
        ".",
        "--no-git-ignore",
        "--max-target-bytes",
        "0",
        "--timeout",
        SEMGREP_TIMEOUT,
        "--timeout-threshold",
        SEMGREP_TIMEOUT_THRESHOLD,
        "--strict",
        "--error",
        "--time",
        "--json",
        "--quiet",
        "--",
        *files,
    ]
    try:
        result = run(argv, env)
    except Failure as exc:
        scan.problems.append(str(exc))
        return scan
    if result.stderr.strip():
        scan.problems.append("semgrep printed diagnostics:\n" + indented(result.stderr))
    if result.returncode not in (0, 1):
        scan.problems.append(
            f"semgrep exited {result.returncode}: it did not finish (a rule error, "
            "a timeout or a target error)"
        )
    try:
        data: object = json.loads(result.stdout)
    except (UnicodeDecodeError, json.JSONDecodeError):
        scan.problems.append("semgrep printed no readable JSON report")
        return scan
    if not isinstance(data, dict):
        scan.problems.append("semgrep's report is not a JSON object")
        return scan
    if data.get("version") != version:
        scan.problems.append(
            f"semgrep's report says version {data.get('version')!r}, not {version}"
        )
    errors = data.get("errors")
    if not isinstance(errors, list):
        scan.problems.append("semgrep's report has no errors list")
        errors = []
    for error in errors:
        if isinstance(error, dict):
            message = str(error.get("message", "")).strip().splitlines()
            scan.problems.append(
                f"semgrep error ({error.get('type')}, {error.get('level')}) in "
                f"{error.get('path', '?')}: {message[0] if message else ''}"
            )
        else:
            scan.problems.append(f"semgrep error: {error}")
    skipped = data.get("skipped_rules")
    if skipped:
        scan.problems.append(f"semgrep skipped rules: {skipped}")
    paths = data.get("paths")
    scanned = paths.get("scanned") if isinstance(paths, dict) else None
    if not isinstance(scanned, list):
        scan.problems.append("semgrep's report lists no scanned paths")
        scanned = []
    compare(scan, "semgrep", {str(path) for path in scanned}, files)
    timing = data.get("time")
    ran = timing.get("rules") if isinstance(timing, dict) else None
    if not isinstance(ran, list) or {str(rule) for rule in ran} != rules:
        scan.problems.append(
            f"semgrep ran rules {ran!r}, not the declared {sorted(rules)}"
        )
    results = data.get("results")
    if not isinstance(results, list):
        scan.problems.append("semgrep's report has no results list")
        results = []
    for match in results:
        start = match.get("start") if isinstance(match, dict) else None
        if not isinstance(match, dict) or not isinstance(start, dict):
            scan.problems.append("semgrep's report holds a malformed result")
            continue
        line = start.get("line")
        scan.findings.append(
            (
                str(match.get("check_id")),
                str(match.get("path")),
                line if isinstance(line, int) else 0,
            )
        )
    agree(scan, "semgrep", result.returncode)
    return scan


def plural(count: int, word: str) -> str:
    """`count word` or `count words`."""
    return f"{count} {word}" if count == 1 else f"{count} {word}s"


def report(scan: Scan) -> None:
    """Print a scan's findings, its problems and its m.1 summary line."""
    for rule, path, line in sorted(scan.findings, key=lambda item: (item[1], item[2])):
        print(f"  finding: {rule} {path}:{line}")
    for problem in scan.problems:
        print(f"{NAME}: FAIL - {problem}")
    print(
        f"{NAME}: {scan.label}: Ran {plural(scan.rules, 'rule')} on "
        f"{plural(scan.files, 'file')}: {plural(len(scan.findings), 'finding')}."
    )


def main(argv: list[str]) -> int:
    """Check, scan and judge; 0 pass, 1 fail, 2 usage."""
    if len(argv) != 8 or argv[1] not in MODES:
        print(USAGE, file=sys.stderr)
        return 2
    mode, tmp, git, bandit, semgrep, bandit_version, semgrep_version = argv[1:]
    env = scanner_env(tmp, os.path.dirname(os.path.abspath(semgrep)))
    try:
        gate_code = load_profile(CODE_PROFILE, scoped=False)
        advisory_code = load_profile(ADVISORY_PROFILE, scoped=False)
        tools = load_profile(TOOLS_PROFILE, scoped=True)
        rules = rule_ids(RULE_FILES)
        loaded_tests(bandit, env)
        files = list_files(git, tmp)
    except Failure as exc:
        print(str(exc))
        print(f"{NAME}: FAIL - the scan cannot start; fix the cause (ADR-0011)")
        return 1
    code = gate_code if mode == "gate" else advisory_code
    tool_files = [path for path in files if posixpath.dirname(path) in tools.dirs]
    code_files = [path for path in files if posixpath.dirname(path) not in tools.dirs]
    scans: list[Scan] = []
    for profile, scope, scope_files in (
        (code, "code", code_files),
        (tools, "tools", tool_files),
    ):
        if not scope_files:
            empty = Scan(
                f"bandit {bandit_version}, {scope} scope ({profile.path})", 0, 0
            )
            empty.problems.append(f"no Python file is in the {scope} scope")
            scans.append(empty)
            continue
        scans.append(
            bandit_scan(bandit, bandit_version, profile, scope, scope_files, tmp, env)
        )
    scans.append(semgrep_scan(semgrep, semgrep_version, rules, files, env))
    for scan in scans:
        report(scan)
    findings = sum(len(scan.findings) for scan in scans)
    if any(scan.problems for scan in scans):
        print(
            f"{NAME}: FAIL - a scan cannot be trusted (listed above); there is no "
            "baseline and nothing to skip: fix the cause (ADR-0011)"
        )
        return 1
    if findings and mode == "gate":
        print(
            f"{NAME}: FAIL - {plural(findings, 'finding')} (listed above). # nosec "
            "and # nosemgrep are inert: fix the code. An exemption is a reviewed, "
            "path-scoped edit of tools/prism/bandit*.toml or a semgrep rule file "
            "(ADR-0011)"
        )
        return 1
    if findings:
        print(
            f"{NAME}: {plural(findings, 'advisory finding')} (listed above): report "
            "them; the Orchestrator judges severity (ORCHESTRATOR.md m.1)"
        )
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
