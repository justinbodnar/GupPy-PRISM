"""Coverage-floor checker for the `test` stage of `make verify` (ADR-0008).

The Makefile runs it twice, with the locked interpreter in isolated mode
(-I: no cwd, PYTHONPATH or user site on sys.path; -B: no bytecode), from the
repository root:

    .venv/bin/python -I -B tools/prism/coverage-floor-check.py floor
    .venv/bin/python -I -B tools/prism/coverage-floor-check.py verdict REPORT

`floor` runs before the test suite. It validates tools/prism/coverage-floor
(comment lines starting with '#' and exactly one value line: a percentage
from 0 to 100 with at most one decimal) and enforces that the floor only
rises: the worktree value and the staged value must each be at least the
highest floor in any commit of HEAD's history that touches the file. A
missing or garbled floor, or a directory that is not a git worktree, fails
closed: absence never relaxes the gate.

`verdict` runs after a passing suite. It reads coverage.py's JSON report,
fails closed on a report that cannot be trusted (branch coverage off,
missing or non-integer totals, zero statements, more covered than measured,
a total that disagrees with coverage.py's own), and compares the total
(statements and branches together) with the floor exactly. Once coverage
clears the floor by 1.0 point it prints the floor to set (measured - 0.3,
rounded down to 0.1). Raising the floor is a human decision: this checker
never writes any file.

Stdlib only. Exit status: 0 pass, 1 fail, 2 usage error.
"""

import json
import math
import re
import subprocess
import sys
from fractions import Fraction
from pathlib import Path

FLOOR_FILE = "tools/prism/coverage-floor"
# 0 to 100 with at most one decimal, no leading zero: 0, 7.5, 99.7, 100.0.
VALUE = re.compile(r"100(?:\.0)?|(?:0|[1-9][0-9]?)(?:\.[0-9])?")
# ADR-0045 (ForgeKit), kept by ADR-0008: floor = measured - 0.3, rounded
# down to 0.1; the advisory fires once coverage clears the floor by 1.0.
RATCHET_MARGIN = Fraction(3, 10)
ADVISORY_TRIGGER = Fraction(1)
NAME = "coverage-floor-check"
FLOOR_FIX = (
    f"fix: restore {FLOOR_FILE}. The floor only rises, and raising it is a "
    "human decision (AGENTS.md Context discipline 6; ADR-0008)"
)


class FloorError(Exception):
    """A floor problem that fails the stage; the message names its source."""


def show_pct(value: Fraction) -> str:
    """Format a percentage to two decimals, rounded down (never up to 100)."""
    hundredths = math.floor(value * 100)
    return f"{hundredths // 100}.{hundredths % 100:02d}"


def show_floor(value: Fraction) -> str:
    """Format a floor, which has at most one decimal, as N.N."""
    tenths = math.floor(value * 10)
    return f"{tenths // 10}.{tenths % 10}"


def parse_floor(text: str, where: str) -> tuple[Fraction, int]:
    """Return the floor in `text` and its line number.

    Raises FloorError, naming `where`, unless `text` holds exactly one value
    line in the documented format.
    """
    values: list[tuple[int, str]] = []
    for number, raw in enumerate(text.splitlines(), start=1):
        line = raw.strip()
        if line and not line.startswith("#"):
            values.append((number, line))
    if len(values) != 1:
        lines = ", ".join(str(number) for number, _ in values) or "none"
        raise FloorError(
            f"{where}: expected exactly one value line, found {len(values)} "
            f"(lines: {lines})"
        )
    number, value = values[0]
    if not VALUE.fullmatch(value):
        raise FloorError(
            f"{where}:{number}: {value!r} is not a percentage from 0 to 100 "
            "with at most one decimal"
        )
    return Fraction(value), number


def read_worktree_floor() -> tuple[Fraction, int]:
    """Return the worktree floor and its line; raise FloorError if unusable."""
    try:
        text = Path(FLOOR_FILE).read_text(encoding="utf-8")
    except FileNotFoundError:
        raise FloorError(
            f"{FLOOR_FILE}: not found - restore it; a missing floor never "
            "relaxes the gate"
        ) from None
    except (OSError, UnicodeDecodeError) as exc:
        raise FloorError(f"{FLOOR_FILE}: cannot be read ({exc})") from None
    return parse_floor(text, FLOOR_FILE)


def git(*args: str) -> subprocess.CompletedProcess[bytes]:
    """Run git with `args` from the working directory; never raises on exit."""
    try:
        return subprocess.run(["git", *args], capture_output=True, check=False)
    except OSError as exc:
        raise FloorError(f"{NAME}: cannot run git ({exc})") from None


def git_ok(*args: str) -> bytes:
    """Return git's stdout for `args`; raise FloorError if git fails."""
    done = git(*args)
    if done.returncode != 0:
        detail = done.stderr.decode("utf-8", "replace").strip()
        raise FloorError(f"{NAME}: git {' '.join(args)} failed: {detail}")
    return done.stdout


def entries(listing: bytes) -> list[list[str]]:
    """Split NUL-terminated `git ls-tree -z` / `git ls-files -s -z` output.

    Each entry becomes the fields before its tab: `<mode> <type> <object>`
    for ls-tree, `<mode> <object> <stage>` for ls-files.
    """
    return [
        entry.split(b"\t", 1)[0].decode("ascii").split()
        for entry in listing.split(b"\0")
        if entry
    ]


def blob_text(oid: str, where: str) -> str:
    """Return the UTF-8 text of blob `oid`; raise FloorError otherwise."""
    try:
        return git_ok("cat-file", "blob", oid).decode("utf-8")
    except UnicodeDecodeError:
        raise FloorError(f"{where}: is not UTF-8") from None


def committed_floors() -> list[tuple[Fraction, str]]:
    """Return (floor, commit) for each commit of HEAD's history that has one.

    Versions that do not parse are skipped: they define no floor, so leaving
    them out can never lower the highest one. No commits yet means none.
    """
    if git("rev-parse", "--verify", "--quiet", "HEAD").returncode != 0:
        return []
    floors: list[tuple[Fraction, str]] = []
    for sha in git_ok("rev-list", "HEAD", "--", FLOOR_FILE).decode().split():
        # Empty when the commit deleted the file.
        for _mode, kind, oid in entries(git_ok("ls-tree", "-z", sha, "--", FLOOR_FILE)):
            if kind != "blob":
                continue
            try:
                text = blob_text(oid, f"{FLOOR_FILE} in {sha[:7]}")
                floors.append((parse_floor(text, sha)[0], sha))
            except FloorError:
                # Garbled or not UTF-8: no floor defined in this commit.
                continue
    return floors


def staged_floors() -> list[Fraction]:
    """Return the floor in each index entry of the file (none if unstaged).

    git sets GIT_INDEX_FILE for the pre-commit hook, so this reads the index
    being committed. A staged floor must parse, like the worktree one.
    """
    where = f"{FLOOR_FILE} (staged)"
    listing = git_ok("ls-files", "-s", "-z", "--", FLOOR_FILE)
    return [
        parse_floor(blob_text(oid, where), where)[0]
        for _mode, oid, _stage in entries(listing)
    ]


def check_rises(floor: Fraction, where: str, highest: Fraction, sha: str) -> str:
    """Return a problem if `floor` is below `highest`, else an empty string."""
    if floor < highest:
        return (
            f"{where}: the floor only rises: {show_floor(floor)} is below "
            f"{show_floor(highest)}, committed in {sha[:7]}"
        )
    return ""


def require_worktree() -> None:
    """Raise FloorError unless the working directory is in a git worktree."""
    inside = git("rev-parse", "--is-inside-work-tree")
    if inside.returncode != 0 or inside.stdout.strip() != b"true":
        raise FloorError(
            f"{NAME}: not inside a git worktree - the only-rises check needs "
            "git history, so it fails closed"
        )


def phase_floor() -> int:
    """Validate the floor and enforce that it only rises; 0 or 1."""
    worktree, line = read_worktree_floor()
    require_worktree()
    staged = staged_floors()
    history = committed_floors()
    if not history:
        print(f"{NAME}: floor {show_floor(worktree)} (no floor committed yet)")
        return 0
    highest, sha = max(history, key=lambda entry: entry[0])
    problems = [
        check_rises(worktree, f"{FLOOR_FILE}:{line}", highest, sha),
        *(
            check_rises(value, f"{FLOOR_FILE} (staged)", highest, sha)
            for value in staged
        ),
    ]
    problems = [problem for problem in problems if problem]
    if problems:
        for problem in problems:
            print(problem, file=sys.stderr)
        print(FLOOR_FIX, file=sys.stderr)
        return 1
    print(
        f"{NAME}: floor {show_floor(worktree)} (the highest committed floor is "
        f"{show_floor(highest)}, in {sha[:7]})"
    )
    return 0


def count(totals: dict[str, object], key: str) -> int:
    """Return the non-negative integer `totals[key]`; raise FloorError."""
    value = totals.get(key)
    if type(value) is not int or value < 0:
        raise FloorError(
            f"{NAME}: coverage report totals.{key} is {value!r}, not a "
            "non-negative integer - failing closed"
        )
    return value


def phase_verdict(report: str) -> int:
    """Compare the coverage total in `report` with the floor; 0 or 1."""
    floor = read_worktree_floor()[0]
    try:
        data: object = json.loads(Path(report).read_text(encoding="utf-8"))
    except (OSError, UnicodeDecodeError, ValueError) as exc:
        raise FloorError(
            f"{NAME}: coverage report {report} is missing or unparsable ({exc}) "
            "- failing closed"
        ) from None
    if not isinstance(data, dict):
        raise FloorError(f"{NAME}: coverage report is not a JSON object")
    meta = data.get("meta")
    if not isinstance(meta, dict) or meta.get("branch_coverage") is not True:
        raise FloorError(
            f"{NAME}: the coverage report has no branch data - branch coverage "
            "is off (tools/prism/coverage.ini [run] branch); failing closed"
        )
    totals = data.get("totals")
    if not isinstance(totals, dict):
        raise FloorError(f"{NAME}: the coverage report has no totals")
    statements = count(totals, "num_statements")
    branches = count(totals, "num_branches")
    covered_lines = count(totals, "covered_lines")
    covered_branches = count(totals, "covered_branches")
    if statements < 1:
        raise FloorError(
            f"{NAME}: the coverage report measured 0 statements - an empty "
            "source or a misconfiguration (coverage.py reports 0 of 0 as 100%); "
            "failing closed"
        )
    if covered_lines > statements or covered_branches > branches:
        raise FloorError(
            f"{NAME}: implausible coverage totals (more covered than measured) "
            "- failing closed"
        )
    units = statements + branches
    covered = covered_lines + covered_branches
    pct = Fraction(100 * covered, units)
    reported = totals.get("percent_covered")
    if (
        not isinstance(reported, (int, float))
        or isinstance(reported, bool)
        or abs(float(pct) - reported) > 1e-9
    ):
        raise FloorError(
            f"{NAME}: coverage.py's total {reported!r} disagrees with "
            f"{float(pct)!r} from its own counts - failing closed"
        )
    measured = f"({covered}/{units} statements and branches)"
    if pct < floor:
        print(
            f"{NAME}: coverage {show_pct(pct)}% is below the floor "
            f"{show_floor(floor)}% {measured}",
            file=sys.stderr,
        )
        print(
            "investigate: the table below lists the missing lines and branches "
            "per file. If a test was removed or skipped, restore it. The floor "
            f"only rises - never lower {FLOOR_FILE} to pass (AGENTS.md Context "
            "discipline 6; ADR-0008)",
            file=sys.stderr,
        )
        return 1
    if pct >= floor + ADVISORY_TRIGGER:
        suggested = Fraction(math.floor((pct - RATCHET_MARGIN) * 10), 10)
        print(
            f"advisory: coverage {show_pct(pct)}% exceeds the floor by "
            f"{show_pct(pct - floor)} points - set the value in {FLOOR_FILE} to "
            f"{show_floor(suggested)} (a human decision; ADR-0008)"
        )
    print(f"{NAME}: coverage {show_pct(pct)}% >= floor {show_floor(floor)}% {measured}")
    return 0


def main(argv: list[str]) -> int:
    """Dispatch to a phase; 2 on a usage error."""
    try:
        if argv == ["floor"]:
            return phase_floor()
        if len(argv) == 2 and argv[0] == "verdict":
            return phase_verdict(argv[1])
    except FloorError as exc:
        print(exc, file=sys.stderr)
        if str(exc).startswith(FLOOR_FILE):
            print(FLOOR_FIX, file=sys.stderr)
        return 1
    print(
        f"{NAME}: usage: {NAME}.py floor | {NAME}.py verdict REPORT.json "
        f"(got {argv!r}); for ad-hoc runs use .venv/bin/pytest directly",
        file=sys.stderr,
    )
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
