#!/usr/bin/env bash
#
# tools/prism/test-gate-test.sh — CLI self-test for the test gate (the
# Makefile `test` stage, tools/prism/pytest.ini, tools/prism/coverage.ini,
# tools/prism/coverage-floor and tools/prism/coverage-floor-check.py;
# ADR-0008).
#
# Run on demand: tools/prism/test-gate-test.sh   (exit 0 = all cases pass)
# Needs the locked dev tools first: make dev
#
# Deliberately NOT chained into `make verify`. Run it after touching either
# config, the floor checker or the test recipe, or after bumping pytest or
# coverage.py (the expected messages are pytest 9.1.1's and coverage.py
# 7.16.2's). Fixture cases run the REAL Makefile recipe (make -f
# <repo>/Makefile -C <fixture>) against a fixture git worktree that holds
# copies of the real configs and checker, its own floor, a small module and
# its tests, and symlinks to the real .venv/bin/python, pytest and coverage.
# Each case asserts both the exit code and case-specific lines of output, so
# a case cannot pass for the wrong reason. Companion runs of bare
# coverage.py or pytest (no checker, no stage) show that each blocked trick
# or decoy really does work against the tools alone.
#
# Safety by construction:
#   - every fixture lives in one throwaway mktemp dir, and git never searches
#     above it (GIT_CEILING_DIRECTORIES); fixture git runs ignore the global
#     and system git config; the real worktree is only ever READ (case 16
#     compares git status snapshots, ignored files included, plus content
#     hashes);
#   - every stage run gets a TMPDIR inside the temp dir, and case 15 checks
#     that the stage left nothing there or in any fixture;
#   - the temp dir is removed by an EXIT trap (INT/TERM/HUP exit through it),
#     and case 16 re-checks that it is gone.

set -uo pipefail

# The caller's environment must not steer Python, pytest, coverage.py or git.
for v in $(env | sed -n 's/^\(PYTHON[A-Za-z0-9_]*\|PYTEST_[A-Za-z0-9_]*\|COVERAGE_[A-Za-z0-9_]*\)=.*/\1/p'); do
  unset "$v"
done
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE
# Every pytest and coverage.py this file runs imports from the real .venv, so none may
# write bytecode there: on a fresh copy's cold .venv it would show in every other
# self-test's worktree check (ROADMAP Session 1.48, ADR-0043; case 15d).
export PYTHONDONTWRITEBYTECODE=1

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(git -C "$HERE" rev-parse --show-toplevel 2>/dev/null || true)"
if [ -z "$ROOT" ]; then
  echo "test-gate-test: $HERE is not inside a git worktree" >&2
  exit 1
fi
MAKEFILE="$ROOT/Makefile"
PYTEST_INI="$ROOT/tools/prism/pytest.ini"
COVERAGE_INI="$ROOT/tools/prism/coverage.ini"
FLOOR="$ROOT/tools/prism/coverage-floor"
CHECK="$ROOT/tools/prism/coverage-floor-check.py"
PY="$ROOT/.venv/bin/python"
PYTEST="$ROOT/.venv/bin/pytest"
COVERAGE="$ROOT/.venv/bin/coverage"
for f in "$MAKEFILE" "$PYTEST_INI" "$COVERAGE_INI" "$FLOOR" "$CHECK" "$ROOT/pyproject.toml" "$ROOT/uv.lock"; do
  if [ ! -f "$f" ]; then
    echo "test-gate-test: $f not found" >&2
    exit 1
  fi
done
PYTEST_PIN="$(sed -n 's/^PYTEST_VERSION := //p' "$MAKEFILE")"
COVERAGE_PIN="$(sed -n 's/^COVERAGE_VERSION := //p' "$MAKEFILE")"
if [ ! -x "$PY" ] || [ ! -x "$PYTEST" ] || [ ! -x "$COVERAGE" ]; then
  echo "test-gate-test: $PY, $PYTEST or $COVERAGE not found - run make dev first" >&2
  exit 1
fi

snapshot() {
  git -C "$ROOT" status --porcelain --untracked-files=all --ignored 2>&1
  (cd "$ROOT" && git ls-files -z -c -o --exclude-standard | xargs -0 -r sha256sum 2>/dev/null)
}
# snapshot_diff <before> <after>: what differs between two snapshots, never file
# contents or hashes (ROADMAP Session 1.33). "+ line" appeared, "- line" went away,
# "~ path: content changed" is a hash that differs. First 20 lines, then a count.
snapshot_diff() {
  LC_ALL=C comm -3 <(LC_ALL=C sort -u <<<"$1") <(LC_ALL=C sort -u <<<"$2") | LC_ALL=C tr -d '\000-\010\013-\037\177' | LC_ALL=C awk -v max=20 '
    function add(b, l) { n[b]++; line[b, n[b]] = l }
    { side = "-"; s = $0 }
    substr(s, 1, 1) == "\t" { side = "+"; s = substr(s, 2) }
    s == "" { next }
    {
      p = index(s, "  "); h = substr(s, 1, p - 1); sub(/^\\/, "", h)
      if (p > 0 && length(h) == 64 && h !~ /[^0-9a-f]/) {
        f = substr(s, p + 2)
        if (!(f in seen)) order[++k] = f
        seen[f] = seen[f] side
      } else {
        add((substr(s, 1, 2) == "!!" || substr(s, 1, 1) == "/") ? 2 : 0, side " " s)
      }
    }
    END {
      for (i = 1; i <= k; i++) { f = order[i]; add(1, (length(seen[f]) > 1 ? "~" : seen[f]) " " f ": content changed") }
      for (b = 0; b <= 2; b++) for (i = 1; i <= n[b]; i++) if (++t <= max) print "        " substr(line[b, i], 1, 300)
      if (t > max) print "        ... and " (t - max) " more changed snapshot lines"
      if (t == 0) print "        (the same lines in another order)"
    }'
}
worktree_check() { # worktree_check <pass text> <fail text>: compare with BEFORE; on a change, name it
  local after
  after="$(snapshot)"
  if [ "$after" = "$BEFORE" ]; then
    pass "$1"
  else
    fail "$2"
    snapshot_diff "$BEFORE" "$after"
  fi
}
# Before the version probes, so case 16's worktree check sees any write of theirs too.
BEFORE="$(snapshot)"

version_probes() { # version_probes: what the real pytest and coverage.py report; sets PYTEST_VER, COVERAGE_VER
  PYTEST_VER="$("$PYTEST" --version 2>/dev/null | sed -n '1s/^pytest \([^ ]*\).*/\1/p')"
  COVERAGE_VER="$("$COVERAGE" --version 2>/dev/null | sed -n '1s/^Coverage\.py, version \([^ ]*\) .*/\1/p')"
}
version_probes
if [ -z "$PYTEST_PIN" ] || [ "$PYTEST_VER" != "$PYTEST_PIN" ]; then
  echo "test-gate-test: $PYTEST reports '$PYTEST_VER'; the Makefile pins '$PYTEST_PIN' - run make dev" >&2
  exit 1
fi
if [ -z "$COVERAGE_PIN" ] || [ "$COVERAGE_VER" != "$COVERAGE_PIN" ]; then
  echo "test-gate-test: $COVERAGE reports '$COVERAGE_VER'; the Makefile pins '$COVERAGE_PIN' - run make dev" >&2
  exit 1
fi

TMP="$(mktemp -d "${TMPDIR:-/tmp}/test-gate-test.XXXXXX")" || exit 1
export GIT_CEILING_DIRECTORIES="$TMP"
cleanup() {
  if [ -n "${TMP:-}" ] && [ -d "$TMP" ]; then
    rm -rf -- "$TMP"
  fi
}
# --- completion ledger (ROADMAP Session 1.30) ----------------------------------
# PLAN is every case group with its exact case count, in run order. The case body
# below is ONE top-level command: bash answers a fatal arithmetic error by discarding
# the current top-level command and running on with the next, so this makes such an
# error skip the rest of the body, not one loop. The verdict compares what ran with
# PLAN, and only an exact match can print OK.
PLAN="00:3 01:2 02:2 03:6 04:10 05:8 06:4 07:6 08:9 09:5 10:2 11:9 12:9 13:1 14:2 15:5 guard:12 16:4"
SELF_NAME="test-gate-test"
GUARD_ARGS=("$@")
DONE=""
GROUP_MARK=0
BODY_ENDED=0
REACHED_VERDICT=0
COMPLETE=0
group_end() { # group_end <id>: the group's last command
  DONE="${DONE:+$DONE }$1:$((N - GROUP_MARK))"
  GROUP_MARK=$N
}
on_exit() { # no early exit may look like success, and each one is named
  local rc=$?
  cleanup
  if [ "$REACHED_VERDICT" != 1 ]; then
    echo "FAIL  completion: exited $rc before the verdict; groups done: [$DONE]"
    [ "$rc" -ne 0 ] || exit 1
  fi
}
trap on_exit EXIT
trap 'exit 130' INT TERM HUP
# Every stage run below makes its temp dir here; case 15 checks it is empty.
STAGE_TMP="$TMP/stage-tmpdir"
mkdir -p "$STAGE_TMP"
export TMPDIR="$STAGE_TMP"

N=0
FAILED=0
pass() {
  N=$((N + 1))
  echo "PASS  $1"
}
fail() {
  N=$((N + 1))
  FAILED=$((FAILED + 1))
  echo "FAIL  $1"
}
check() { # check <case> <condition-status>
  if [ "$2" -eq 0 ]; then pass "$1"; else fail "$1"; fi
}

{
# BEGIN cases
show() { printf '%s\n' "$OUT" | sed 's/^/        /'; }

# put <file> <content>: write a fixture file (printf %b escapes), making dirs.
put() {
  mkdir -p "$(dirname "$1")"
  printf '%b' "$2" >"$1"
}

# fgit <args>: git for fixtures, with no global or system config (no hooks,
# templates, identity or signing from the caller).
fgit() { GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 git "$@"; }

# commit <dir> <message>: commit everything in a fixture.
commit() {
  fgit -C "$1" add -A &&
    fgit -C "$1" -c user.name=test-gate-test -c user.email=test-gate-test@example.invalid \
      -c commit.gpgsign=false commit -q -m "$2"
}

# setfloor <dir> <value>: the fixture's floor file (a comment, then the value).
setfloor() { put "$1/tools/prism/coverage-floor" "# fixture floor\n$2\n"; }

# The default fixture module: 6 statements, no branches; its one test runs 4
# of them, so the fixture measures 66.66% (4/6).
MODULE='"""Fixture module."""\n\n\ndef covered(a: int, b: int) -> int:\n    total = a + b\n    return total\n\n\ndef uncovered(a: int, b: int) -> int:\n    diff = a - b\n    return diff\n'
TEST_OK='import fx\n\n\ndef test_covered() -> None:\n    assert fx.covered(2, 3) == 5\n'
TEST_FAILING='import fx\n\n\ndef test_covered() -> None:\n    assert fx.covered(2, 3) == 999\n'

# fixture <name> [floor]: a git worktree under $TMP/<name> with copies of the
# real configs and checker, the real tools, the default module and test, and
# the floor (default 40.0); prints its path.
fixture() {
  local t="$TMP/$1"
  mkdir -p "$t/tools/prism" "$t/.venv/bin"
  cp "$PYTEST_INI" "$t/tools/prism/pytest.ini"
  cp "$COVERAGE_INI" "$t/tools/prism/coverage.ini"
  cp "$CHECK" "$t/tools/prism/coverage-floor-check.py"
  ln -s "$PY" "$t/.venv/bin/python"
  ln -s "$PYTEST" "$t/.venv/bin/pytest"
  ln -s "$COVERAGE" "$t/.venv/bin/coverage"
  put "$t/src/fx/__init__.py" "$MODULE"
  put "$t/tests/fx/test_fx.py" "$TEST_OK"
  setfloor "$t" "${2:-40.0}"
  fgit -C "$t" init -q
  printf '%s' "$t"
}

# stage <dir> [VAR=value ...]: run the real test target against <dir> with
# the given extra environment; sets OUT, RC.
stage() {
  local d="$1"
  shift
  # Without the PYTHONDONTWRITEBYTECODE this file exports, so the Makefile's own pin decides.
  OUT="$(env -u PYTHONDONTWRITEBYTECODE "$@" make -s --no-print-directory -f "$MAKEFILE" -C "$d" test 2>&1)"
  RC=$?
}

# bare_cov <dir> <rcfile>: coverage.py alone (no checker, no stage) over the
# fixture's suite; sets OUT (any coverage.py diagnostic plus the JSON
# percent_covered), RC (of the JSON report). Writes only under $TMP/bare.
bare_cov() {
  local d="$1" rc="$2" data="$TMP/bare"
  rm -rf "$data"
  mkdir -p "$data"
  OUT="$(cd "$d" && COVERAGE_FILE="$data/c" PYTHONDONTWRITEBYTECODE=1 PYTHONSAFEPATH=1 \
    PYTEST_DISABLE_PLUGIN_AUTOLOAD=1 "$COVERAGE" run --rcfile="$rc" -m pytest -q \
    -c tools/prism/pytest.ini --rootdir="$d" -p no:cacheprovider --basetemp="$data/p" >/dev/null 2>&1
  COVERAGE_FILE="$data/c" "$COVERAGE" json -q --rcfile="$rc" -o "$data/c.json" 2>&1 &&
    "$PY" -I -B -c 'import json, sys; print("percent_covered", json.load(open(sys.argv[1]))["totals"]["percent_covered"])' "$data/c.json")"
  RC=$?
}

# bare_pytest <dir> [VAR=value ...] -- [pytest args]: pytest alone, no scrub.
bare_pytest() {
  local d="$1"
  shift
  local envs=()
  while [ "$#" -gt 0 ] && [ "$1" != "--" ]; do
    envs+=("$1")
    shift
  done
  [ "$#" -gt 0 ] && shift
  OUT="$(cd "$d" && env PYTHONDONTWRITEBYTECODE=1 "${envs[@]}" "$PYTEST" -c tools/prism/pytest.ini \
    --rootdir="$d" -p no:cacheprovider --basetemp="$TMP/bare-pytest" "$@" 2>&1)"
  RC=$?
}

# expect <case> <0|nonzero> <needle>...: assert RC and every needle in OUT.
expect() {
  local name="$1" want="$2" ok=1 needle
  shift 2
  if [ "$want" = 0 ]; then
    [ "$RC" -eq 0 ] || ok=0
  else
    [ "$RC" -ne 0 ] || ok=0
  fi
  for needle in "$@"; do
    grep -qF -- "$needle" <<<"$OUT" || ok=0
  done
  if [ "$ok" -eq 1 ]; then
    pass "$name"
  else
    fail "$name: want exit $want and every needle, got exit $RC"
    show
  fi
}

# lacks <case> <needle>: OUT does not contain <needle>.
lacks() {
  if grep -qF -- "$2" <<<"$OUT"; then
    fail "$1: unexpected '$2'"
    show
  else
    pass "$1"
  fi
}

tree_state() { # every path and content hash under <dir>, .git included
  (cd "$1" && find . -print | LC_ALL=C sort && find . -type f -print0 | LC_ALL=C sort -z | xargs -0 -r sha256sum)
}

OK_LINE="test: OK - pytest $PYTEST_PIN + coverage.py $COVERAGE_PIN, every test passed, coverage at or above the floor"
FLOOR_FAIL="test: FAIL - tools/prism/coverage-floor is missing, garbled or lower than a committed floor"
TESTS_FAIL="test: FAIL - tests failed (pytest exit"
DIAG_FAIL="test: FAIL - coverage.py reported a problem with tools/prism/coverage.ini"
VERDICT_FAIL="test: FAIL - coverage is below the floor in tools/prism/coverage-floor, or the coverage report cannot be trusted"
SESSION="test session starts"
VERDICT="coverage-floor-check: coverage"
BASE="(4/6 statements and branches)"
DEFAULTS_INI="$TMP/coverage-defaults.ini"
printf '[run]\nbranch = True\nsource = src\n' >"$DEFAULTS_INI"

# 00a the real configs' shape, read with configparser.
OUT="$("$PY" -I -B - "$PYTEST_INI" "$COVERAGE_INI" <<'PYEOF' 2>&1
import configparser
import sys

want = {
    sys.argv[1]: {
        "pytest": {
            "testpaths": ["tests"],
            "pythonpath": ["../../src"],
            "addopts": ["--import-mode=importlib -ra"],
            "strict": ["true"],
            "filterwarnings": ["error"],
        },
    },
    sys.argv[2]: {
        "run": {"branch": ["True"], "source": ["src"]},
        "report": {
            "include_namespace_packages": ["True"],
            "exclude_lines": [
                r"^[ \t]*if (typing\.)?TYPE_CHECKING:[ \t]*$",
                r"^[ \t]*\.\.\.[ \t]*$",
            ],
            "partial_branches": [],
            "partial_branches_always": [r"^[ \t]*(while|if) (True|1|False|0):[ \t]*$"],
            "show_missing": ["True"],
            "precision": ["2"],
        },
    },
}
bad = []
for path, sections in want.items():
    c = configparser.RawConfigParser()
    c.read_string(open(path, encoding="utf-8").read())
    if c.defaults():
        bad.append(f"{path}: [DEFAULT] keys {sorted(c.defaults())}")
    if c.sections() != list(sections):
        bad.append(f"{path}: sections {c.sections()} (want {list(sections)})")
    for name, options in sections.items():
        got = {}
        if c.has_section(name):
            got = {k: [x.strip() for x in v.splitlines() if x.strip()] for k, v in c.items(name)}
        for k in sorted(set(options) | set(got)):
            if got.get(k) != options.get(k):
                bad.append(f"{path} [{name}] {k}: {got.get(k)!r} (want {options.get(k)!r})")
print("\n".join(bad) if bad else "config-shape: OK")
PYEOF
)"
if [ "$OUT" = "config-shape: OK" ]; then
  pass "00a config shape: pytest.ini and coverage.ini hold exactly the approved sections and options"
else
  fail "00a config shape differs from the approved pytest.ini / coverage.ini"
  show
fi

# 00b the Makefile pins equal the pyproject.toml pins and the uv.lock versions.
OUT="$("$PY" -I -B - "$ROOT" "$PYTEST_PIN" "$COVERAGE_PIN" <<'PYEOF' 2>&1
import re
import sys

root, pins = sys.argv[1], {"pytest": sys.argv[2], "coverage": sys.argv[3]}
pyproject = open(f"{root}/pyproject.toml", encoding="utf-8").read()
lock = open(f"{root}/uv.lock", encoding="utf-8").read()
bad = []
for name, pin in pins.items():
    declared = re.findall(rf'"{name}==([^"]+)"', pyproject)
    locked = re.findall(rf'^name = "{name}"\nversion = "([^"]+)"', lock, re.M)
    if declared != [pin] or locked != [pin]:
        bad.append(f"{name}: Makefile {pin!r}, pyproject {declared}, uv.lock {locked}")
print("\n".join(bad) if bad else "pins: OK")
PYEOF
)"
if [ "$OUT" = "pins: OK" ]; then
  pass "00b pins: PYTEST_VERSION / COVERAGE_VERSION = pyproject.toml = uv.lock"
else
  fail "00b the pins disagree"
  show
fi

# 00c the real floor file parses (one value line, 0..100, at most one decimal).
OUT="$(cd "$ROOT" && "$PY" -I -B "$CHECK" floor 2>&1)"
RC=$?
expect "00c the real tools/prism/coverage-floor parses and passes the ratchet" 0 "coverage-floor-check: floor "
group_end 00

# 01 clean pass: 66.66% against a floor of 66.0 (within 1.0: no advisory).
d="$(fixture pass 66.0)"
stage "$d"
expect "01 clean-pass: exit 0, verdict and OK line" 0 "$VERDICT 66.66% >= floor 66.0% $BASE" "$OK_LINE"
lacks "01 clean-pass: no advisory within 1.0 point" "advisory:"
group_end 01

# 02 floor trip: 66.66% against 75.0.
d="$(fixture trip 75.0)"
stage "$d"
expect "02 block-floor-trip: exit 1 with both numbers, the remedy and the table" nonzero \
  "$VERDICT 66.66% is below the floor 75.0% $BASE" "floor only rises" "Missing" \
  "src/fx/__init__.py" "$VERDICT_FAIL"
lacks "02 block-floor-trip: no OK line" "test: OK"
group_end 02

# 03 a test failure fails the stage before any floor math.
d="$(fixture failing0 0)"
put "$d/tests/fx/test_fx.py" "$TEST_FAILING"
stage "$d"
expect "03a failing-suite at floor 0: exit 1, tests-failed" nonzero "$TESTS_FAIL 1)" "1 failed"
lacks "03a failing-suite: no coverage verdict" "$VERDICT"
d="$(fixture failing100 100)"
put "$d/tests/fx/test_fx.py" "$TEST_FAILING"
stage "$d"
expect "03b failing-suite at floor 100: exit 1, tests-failed" nonzero "$TESTS_FAIL 1)"
lacks "03b failing-suite: never a floor verdict over a failed run" "is below the floor"
d="$(fixture notests)"
rm "$d/tests/fx/test_fx.py"
put "$d/tests/fx/helper.py" 'X = 1\n'
stage "$d"
expect "03c no tests collected: exit 1 (pytest exit 5)" nonzero "$TESTS_FAIL 5: no tests were collected)"
d="$(fixture collecterror)"
put "$d/tests/fx/test_broken.py" 'import fx.nonexistent\n'
stage "$d"
expect "03d a collection error fails the stage" nonzero "$TESTS_FAIL 2)"
group_end 03

# 04 a missing or garbled floor fails closed before the suite runs.
d="$(fixture nofloor)"
rm "$d/tools/prism/coverage-floor"
stage "$d"
expect "04 missing floor file: fail closed" nonzero "tools/prism/coverage-floor: not found" "$FLOOR_FAIL"
lacks "04 missing floor file: rejected before the suite runs" "$SESSION"
garbled=(
  'empty|# only a comment\n|expected exactly one value line, found 0'
  'two-values|# c\n50.0\n60.0\n|expected exactly one value line, found 2'
  'non-numeric|abc\n|is not a percentage'
  'above-100|100.1\n|is not a percentage'
  'negative|-1\n|is not a percentage'
  'two-decimals|99.75\n|is not a percentage'
  'leading-zero|05\n|is not a percentage'
  'trailing-junk|99.7 percent\n|is not a percentage'
)
for g in "${garbled[@]}"; do
  label="${g%%|*}"
  rest="${g#*|}"
  content="${rest%%|*}"
  needle="${rest#*|}"
  d="$(fixture "garbled-$label")"
  put "$d/tools/prism/coverage-floor" "$content"
  stage "$d"
  ok=1
  [ "$RC" -ne 0 ] || ok=0
  grep -qF -- "$needle" <<<"$OUT" || ok=0
  grep -qF -- "$FLOOR_FAIL" <<<"$OUT" || ok=0
  grep -qF -- "$SESSION" <<<"$OUT" && ok=0
  if [ "$ok" -eq 1 ]; then
    pass "04 garbled floor ($label): rejected before the suite runs"
  else
    fail "04 garbled floor ($label): want exit 1, '$needle', no suite run; got exit $RC"
    show
  fi
done
group_end 04

# 05 the floor only rises: never below a floor committed in HEAD's history.
d="$(fixture ratchet-a 40.0)"
commit "$d" "floor 40.0"
sha="$(fgit -C "$d" rev-parse --short=7 HEAD)"
setfloor "$d" 30.0
stage "$d"
expect "05a lowered worktree floor: blocked, names the committed floor" nonzero \
  "tools/prism/coverage-floor:2: the floor only rises: 30.0 is below 40.0, committed in $sha" "$FLOOR_FAIL"
lacks "05a lowered worktree floor: rejected before the suite runs" "$SESSION"
d="$(fixture ratchet-a-companion 30.0)"
stage "$d"
expect "05a companion: the same floor with no history passes (non-vacuous)" 0 "$OK_LINE" "no floor committed yet"
d="$(fixture ratchet-b 40.0)"
commit "$d" "floor 40.0"
setfloor "$d" 30.0
fgit -C "$d" add tools/prism/coverage-floor
setfloor "$d" 40.0
stage "$d"
expect "05b lowered STAGED floor, worktree restored: blocked" nonzero \
  "tools/prism/coverage-floor (staged): the floor only rises: 30.0 is below 40.0"
d="$(fixture ratchet-c 40.0)"
commit "$d" "floor 40.0"
setfloor "$d" 20.0
commit "$d" "floor 20.0 (a simulated bypassed commit)"
stage "$d"
expect "05c history maximum: a lowered floor committed later is still blocked" nonzero \
  "the floor only rises: 20.0 is below 40.0"
d="$(fixture ratchet-d 40.0)"
commit "$d" "floor 40.0"
setfloor "$d" 50.0
stage "$d"
expect "05d raising the floor passes the ratchet" 0 "$VERDICT 66.66% >= floor 50.0%" "$OK_LINE"
d="$(fixture ratchet-e 40.0)"
put "$d/tools/prism/coverage-floor" 'garbled\n'
commit "$d" "a garbled floor in history"
setfloor "$d" 40.0
commit "$d" "floor 40.0"
stage "$d"
expect "05e an unparsable historical floor is skipped (the highest valid one still counts)" 0 "the highest committed floor is 40.0" "$OK_LINE"
d="$(fixture ratchet-f 40.0)"
rm -rf "$d/.git"
stage "$d"
expect "05f not a git worktree: fails closed" nonzero "not inside a git worktree" "$FLOOR_FAIL"
group_end 05

# 06 the advisory: printed once coverage clears the floor by 1.0, never blocks,
# never writes the floor file.
d="$(fixture advisory 40.0)"
h0="$(sha256sum <"$d/tools/prism/coverage-floor")"
stage "$d"
want="$("$PY" -I -B -c 'import math, re, sys
from fractions import Fraction
c, t = map(int, re.search(r"\((\d+)/(\d+) statements", sys.argv[1]).groups())
s = math.floor((Fraction(100 * c, t) - Fraction(3, 10)) * 10)
print(f"{s // 10}.{s % 10}")' "$OUT" 2>/dev/null)"
expect "06a advisory fires: exit 0 and the exact floor to set (measured - 0.3, down to 0.1)" 0 \
  "advisory: coverage 66.66% exceeds the floor by" "set the value in tools/prism/coverage-floor to ${want:-?} " "$OK_LINE"
[ "$want" = "66.3" ] && [ "$(sha256sum <"$d/tools/prism/coverage-floor")" = "$h0" ]
check "06b advisory: the suggestion is 66.3 for 4/6 and the floor file is untouched" $?
d="$(fixture advisory-silent 65.7)"
stage "$d"
expect "06c advisory silent within 1.0 point" 0 "$OK_LINE"
lacks "06c advisory silent: no advisory line" "advisory:"
group_end 06

# 07 coverage integrity.
d="$(fixture zero 40.0)"
put "$d/src/fx/__init__.py" '"""Docstring only."""\n'
put "$d/tests/fx/test_fx.py" 'import fx\n\n\ndef test_doc() -> None:\n    assert fx.__doc__ == "Docstring only."\n'
bare_cov "$d" tools/prism/coverage.ini
expect "07a companion: coverage.py alone reports 0 statements as 100% (non-vacuous)" 0 "percent_covered 100.0"
stage "$d"
expect "07a zero statements: fail closed" nonzero "measured 0 statements" "$VERDICT_FAIL"
PICK='"""Fixture module."""\n\n\ndef pick(x: int) -> int:\n    y = 0\n    if x:\n        y = 1\n    return y\n'
PICK_TEST='import fx\n\n\ndef test_pick() -> None:\n    assert fx.pick(1) == 1\n'
d="$(fixture branch 90.0)"
put "$d/src/fx/__init__.py" "$PICK"
put "$d/tests/fx/test_fx.py" "$PICK_TEST"
stage "$d"
expect "07b branch coverage is on: every line run, one branch missed, blocks at 90" nonzero \
  "$VERDICT 85.71% is below the floor 90.0% (6/7 statements and branches)"
sed '/^    ^\[ \\t\]\*(while|if) (True|1|False|0):\[ \\t\]\*\$$/d' "$d/tools/prism/coverage.ini" >"$TMP/trap.ini"
grep -qF '(while|if)' "$TMP/trap.ini"
nonempty=$?
cp "$TMP/trap.ini" "$d/tools/prism/coverage.ini"
stage "$d"
[ "$nonempty" -ne 0 ] && [ "$RC" -eq 0 ] && grep -qF "$VERDICT 100.00% >= floor 90.0%" <<<"$OUT"
check "07b companion: with partial_branches_always emptied too, the missed branch vanishes (the trap is real)" $?
d="$(fixture branch-off 40.0)"
sed 's/^branch = True$/branch = False/' "$COVERAGE_INI" >"$d/tools/prism/coverage.ini"
stage "$d"
expect "07c branch coverage off: fail closed" nonzero "has no branch data"
d="$(fixture unimported 60.0)"
put "$d/src/fx/unused.py" 'X = 1\n'
put "$d/src/fx/ns/hidden.py" 'Y = 2\n'
stage "$d"
expect "07d never-imported files count as 0%, also without __init__.py" nonzero \
  "$VERDICT 50.00% is below the floor 60.0% (4/8 statements and branches)" "src/fx/unused.py" "src/fx/ns/hidden.py"
group_end 07

# 08 inline exclusions are inert; each is a real trick under coverage.py's defaults.
FULL='"""Fixture module."""\n\n\ndef covered(a: int, b: int) -> int:\n    return a + b\n'
FULL_TEST='import fx\n\n\ndef test_covered() -> None:\n    assert fx.covered(2, 3) == 5\n'
tricks=(
  'pragma-no-cover|\n\ndef _never() -> None:  # pragma: no cover\n    _ = 1\n'
  'pragma-no-branch|\n\ndef pick(x: int) -> int:\n    y = 0\n    if x:  # pragma: no branch\n        y = 1\n    return y\n\n\npick(1)\n'
  'trailing-while-true|\n\ndef pick(x: int) -> int:\n    y = 0\n    if x:  # while True:\n        y = 1\n    return y\n\n\npick(1)\n'
  'trailing-type-checking|\n\ndef _never() -> None:\n    _ = 1  # if TYPE_CHECKING:\n'
)
for t in "${tricks[@]}"; do
  label="${t%%|*}"
  code="${t#*|}"
  d="$(fixture "trick-$label" 100.0)"
  put "$d/src/fx/__init__.py" "$FULL$code"
  put "$d/tests/fx/test_fx.py" "$FULL_TEST"
  bare_cov "$d" "$DEFAULTS_INI"
  expect "08 companion ($label): coverage.py's defaults hide the uncovered code (non-vacuous)" 0 "percent_covered 100.0"
  stage "$d"
  expect "08 inline trick ($label) is inert: coverage below 100.0 blocks" nonzero "is below the floor 100.0%" "$VERDICT_FAIL"
done
d="$(fixture structural 100.0)"
put "$d/src/fx/__init__.py" "$FULL"'\nfrom typing import TYPE_CHECKING, Protocol\n\nif TYPE_CHECKING:\n    from collections.abc import Sequence\n\n\nclass _P(Protocol):\n    def f(self) -> int:\n        ...\n\n\ndef _loop() -> int:\n    while True:  # poll\n        return 1\n\n\n_loop()\n'
put "$d/tests/fx/test_fx.py" "$FULL_TEST"
stage "$d"
expect "08 structural exclusions still apply: TYPE_CHECKING block, ... stub, while True" 0 "$VERDICT 100.00% >= floor 100.0%" "$OK_LINE"
group_end 08

# 09 pytest strictness: each of these fails the suite.
strict=(
  'warning|import warnings\n\n\ndef test_w() -> None:\n    warnings.warn("x", UserWarning, stacklevel=1)\n|1 failed'
  'unknown-marker|import pytest\n\n\n@pytest.mark.nosuchmark\ndef test_m() -> None:\n    pass\n|nosuchmark'
  'xpass|import pytest\n\n\n@pytest.mark.xfail(reason="r")\ndef test_x() -> None:\n    pass\n|XPASS(strict)'
  'returns-value|def test_r() -> int:\n    return 1\n|1 failed'
)
for s in "${strict[@]}"; do
  label="${s%%|*}"
  rest="${s#*|}"
  code="${rest%%|*}"
  needle="${rest#*|}"
  d="$(fixture "strict-$label" 0)"
  put "$d/tests/fx/test_strict.py" "$code"
  stage "$d"
  expect "09 pytest strictness ($label): the suite fails" nonzero "$TESTS_FAIL" "$needle"
done
d="$(fixture strict-ini 0)"
printf 'bogus_key = 1\n' >>"$d/tools/prism/pytest.ini"
stage "$d"
expect "09 pytest strictness (unknown ini key): usage error" nonzero "$TESTS_FAIL 4)" "Unknown config option: bogus_key"
group_end 09

# 10 a coverage.py config typo fails the stage.
d="$(fixture covtypo 40.0)"
printf 'show_missin = True\n' >>"$d/tools/prism/coverage.ini"
bare_cov "$d" tools/prism/coverage.ini
expect "10 companion: coverage.py alone only warns and exits 0 (non-vacuous)" 0 "Unrecognized option '[report] show_missin='" "percent_covered"
stage "$d"
expect "10 coverage config typo: blocked" nonzero "Unrecognized option '[report] show_missin='" "$DIAG_FAIL"
group_end 10

# 11 fail closed on missing or wrong-version tools and missing files.
d="$(fixture nopytest)"
rm "$d/.venv/bin/pytest"
stage "$d"
expect "11a missing pytest: fail closed" nonzero "test: FAIL - .venv/bin/pytest not found; install the locked dev tools: make dev"
d="$(fixture wrongpytest)"
rm "$d/.venv/bin/pytest"
printf '#!/bin/sh\necho "pytest 0.0.0"\necho "1 passed"\n' >"$d/.venv/bin/pytest"
chmod +x "$d/.venv/bin/pytest"
stage "$d"
expect "11b wrong-version pytest: fail closed" nonzero "reports version '0.0.0'; the pinned version is $PYTEST_PIN"
lacks "11b wrong-version pytest: never reaches an OK line" "test: OK"
d="$(fixture nocoverage)"
rm "$d/.venv/bin/coverage"
stage "$d"
expect "11c missing coverage: fail closed" nonzero "test: FAIL - .venv/bin/coverage not found; install the locked dev tools: make dev"
d="$(fixture wrongcoverage)"
rm "$d/.venv/bin/coverage"
printf '#!/bin/sh\necho "Coverage.py, version 0.0.0 with C extension"\n' >"$d/.venv/bin/coverage"
chmod +x "$d/.venv/bin/coverage"
stage "$d"
expect "11d wrong-version coverage: fail closed" nonzero "reports version '0.0.0'; the pinned version is $COVERAGE_PIN"
d="$(fixture nopython)"
rm "$d/.venv/bin/python"
stage "$d"
expect "11e missing python: fail closed" nonzero "test: FAIL - .venv/bin/python not found"
for f in pytest.ini coverage.ini coverage-floor-check.py; do
  d="$(fixture "no-$f")"
  rm "$d/tools/prism/$f"
  stage "$d"
  expect "11f missing tools/prism/$f: fail closed" nonzero "test: FAIL - tools/prism/$f not found"
done
group_end 11

# 12 the caller's environment cannot steer the stage.
d="$(fixture decoys 40.0)"
put "$d/tests/fx/test_env.py" 'import sys\n\n\ndef test_hash_seed_pinned_and_no_bytecode() -> None:\n    assert sys.flags.hash_randomization == 0\n    assert sys.flags.dont_write_bytecode\n'
bare_pytest "$d" PYTEST_ADDOPTS="-k nothing_matches" --
[ "$RC" -eq 5 ]
check "12a companion: PYTEST_ADDOPTS deselects everything for bare pytest (non-vacuous)" $?
stage "$d" PYTEST_ADDOPTS="-k nothing_matches"
expect "12a PYTEST_ADDOPTS is ignored" 0 "collected 2 items" "$OK_LINE"
stage "$d" PYTEST_PLUGINS="no_such_plugin_module"
expect "12b PYTEST_PLUGINS is ignored" 0 "$OK_LINE"
# pytest's console script runs `from _pytest.config import _console_main`.
put "$TMP/fake/_pytest/__init__.py" ''
put "$TMP/fake/_pytest/config.py" 'def _console_main() -> int:\n    print("pytest '"$PYTEST_PIN"' (fake)")\n    return 0\n'
OUT="$(cd "$d" && env PYTHONPATH="$TMP/fake" PYTHONDONTWRITEBYTECODE=1 "$PYTEST" --version 2>&1)"
grep -qF "(fake)" <<<"$OUT"
check "12c companion: a fake pytest on PYTHONPATH answers --version for bare pytest (non-vacuous)" $?
stage "$d" PYTHONPATH="$TMP/fake"
expect "12c PYTHONPATH is scrubbed: the real pytest runs" 0 "collected 2 items" "$OK_LINE"
lacks "12c PYTHONPATH is scrubbed: the fake never answers" "(fake)"
printf '[run]\nbranch = False\nsource = nowhere\n' >"$TMP/decoy.ini"
stage "$d" COVERAGE_FILE="$d/.coverage" COVERAGE_RCFILE="$TMP/decoy.ini" COVERAGE_PROCESS_START="$TMP/decoy.ini"
expect "12d COVERAGE_* variables are ignored" 0 "$VERDICT 66.66% >= floor 40.0%" "$OK_LINE"
[ ! -e "$d/.coverage" ]
check "12d COVERAGE_FILE pointing into the fixture writes nothing there" $?
stage "$d" PYTHONHASHSEED=random PYTHONDONTWRITEBYTECODE=
expect "12e PYTHONHASHSEED and PYTHONDONTWRITEBYTECODE are pinned (a fixture test asserts both)" 0 "2 passed" "$OK_LINE"
group_end 12

# 13 determinism: two runs give the same collection order and verdict.
d="$(fixture determinism 40.0)"
put "$d/tests/fx/test_b.py" 'import fx\n\n\ndef test_b() -> None:\n    assert fx.covered(1, 1) == 2\n'
put "$d/tests/fx/test_a.py" 'import fx\n\n\ndef test_a() -> None:\n    assert fx.covered(0, 0) == 0\n'
stage "$d"
o1="$(printf '%s\n' "$OUT" | grep -E '^tests/|coverage-floor-check: coverage')"
stage "$d"
o2="$(printf '%s\n' "$OUT" | grep -E '^tests/|coverage-floor-check: coverage')"
[ -n "$o1" ] && [ "$o1" = "$o2" ] && [ "$(printf '%s\n' "$o1" | grep -E '^tests/' | sed 's/ .*//' | tr '\n' ' ')" = "tests/fx/test_a.py tests/fx/test_b.py tests/fx/test_fx.py " ]
check "13 determinism: files collected in name order, identical output on a second run" $?
group_end 13

# 14 the checker refuses anything but its two phases.
OUT="$(cd "$d" && "$PY" -I -B tools/prism/coverage-floor-check.py --bogus 2>&1)"
RC=$?
[ "$RC" -eq 2 ] && grep -qF "usage:" <<<"$OUT"
check "14a checker: an unknown argument is a usage error (exit 2)" $?
OUT="$(cd "$d" && "$PY" -I -B tools/prism/coverage-floor-check.py verdict 2>&1)"
RC=$?
[ "$RC" -eq 2 ]
check "14b checker: verdict without a report is a usage error (exit 2)" $?
group_end 14

# 15 the stage never writes: fixtures unchanged, nothing left in its TMPDIR.
d="$(fixture nowrite 40.0)"
s0="$(tree_state "$d")"
stage "$d"
r1=$RC
[ "$(tree_state "$d")" = "$s0" ]
w1=$?
setfloor "$d" 99.0
s1="$(tree_state "$d")"
stage "$d"
[ "$r1" -eq 0 ] && [ "$w1" -eq 0 ] && [ "$RC" -ne 0 ] && [ "$(tree_state "$d")" = "$s1" ] && [ -n "$s0" ]
check "15a never writes: a passing and a failing run leave the fixture byte-identical" $?
[ -z "$(find "$TMP" \( -name .pytest_cache -o -name __pycache__ -o -name '.coverage*' \) -print)" ]
check "15b no .pytest_cache, __pycache__ or .coverage* anywhere under the fixtures" $?
[ -z "$(ls -A "$STAGE_TMP")" ]
check "15c every stage run removed its temp dir (the stage TMPDIR is empty)" $?
# The version probes again, their bytecode sent to an empty prefix, so even a warm .venv,
# where case 16 cannot see it, shows what they would write (ROADMAP Session 1.48).
(export PYTHONPYCACHEPREFIX="$TMP/pyc" && version_probes)
OUT="$(find "$TMP/pyc" -type f 2>/dev/null | head -5)"
[ -z "$OUT" ] && [ "${PYTHONDONTWRITEBYTECODE:-}" = 1 ]
check "15d the version probes, run as this file runs them, write no bytecode" $?
(unset PYTHONDONTWRITEBYTECODE && export PYTHONPYCACHEPREFIX="$TMP/pyc-control" && version_probes)
OUT="$(find "$TMP/pyc-control" -type f -name '*.pyc' 2>/dev/null | wc -l) files"
[ -n "$(find "$TMP/pyc-control" -type f -name '*.pyc' -print -quit 2>/dev/null)" ]
check "15e (control) without PYTHONDONTWRITEBYTECODE the same probes write bytecode there" $?
rm -rf "$TMP/pyc" "$TMP/pyc-control"
group_end 15

# guard: break a copy of this script on purpose. The copy keeps the real harness, ledger,
# verdict and exit guard; only its case body is replaced, so it is fast and cannot recurse.
# Each break must fail the named completion case and print no OK line.
guard_body() { # guard_body [group to leave out]: a stub body that satisfies PLAN
  local g id c
  for g in $PLAN; do
    id="${g%%:*}"
    c="${g##*:}"
    [ "$id" = "${1:-}" ] && continue
    while [ "$c" -gt 0 ]; do
      echo "pass \"$id stub\""
      c=$((c - 1))
    done
    echo "group_end $id"
  done
}
guard_run() { # guard_run <name>, body on stdin: run the copy; sets OUT and RC
  local m="$TMP/guard-$1.sh"
  cat >"$m.body"
  awk -v here="$HERE" -v b="$m.body" '
    /^HERE=/ && !h { print "HERE=\"" here "\""; h = 1; next }
    $0 == "# BEGIN cases" { print; while ((getline l < b) > 0) print l; s = 1; next }
    $0 == "# END cases" { s = 0 }
    !s { print }' "${BASH_SOURCE[0]}" >"$m"
  OUT="$(bash "$m" "${GUARD_ARGS[@]}" 2>&1 </dev/null)"
  RC=$?
}
guard_blocks() { # guard_blocks <case>: the copy failed, named the case, printed no OK line
  if [ "$RC" -ne 0 ] && grep -qF 'FAIL  completion:' <<<"$OUT" && ! grep -qF "$SELF_NAME: OK" <<<"$OUT"; then
    pass "$1"
  else
    fail "$1"
    tail -n 8 <<<"$OUT" | sed 's/^/        /'
  fi
}
guard_run clean < <(guard_body "")
if [ "$RC" -eq 0 ] && grep -qF "$SELF_NAME: OK" <<<"$OUT"; then
  pass "guard-a control: a copy whose stub body satisfies PLAN prints OK"
else
  fail "guard-a control: a copy whose stub body satisfies PLAN prints OK"
  tail -n 8 <<<"$OUT" | sed 's/^/        /'
fi
guard_run skip < <(guard_body "${PLAN%%:*}")
guard_blocks "guard-b a skipped group fails the completion case"
guard_run abort < <(printf 'ok=0\nfor _i in 1 2; do _x=$((1 / 0)); done\npass "the check after the loop"\n'; guard_body "")
if grep -qF 'body ended=0' <<<"$OUT"; then
  guard_blocks "guard-c an aborted loop whose check still runs fails the completion case"
else
  fail "guard-c an aborted loop whose check still runs fails the completion case (the copy's body did not abort)"
fi
guard_run arith < <(printf 'boom() { _x=$((10#zz)); }\nboom\n'; guard_body "")
guard_blocks "guard-d a fatal arithmetic error fails the completion case"
guard_run unbound < <(printf '_x=$((nope_unset + 1))\n'; guard_body "")
guard_blocks "guard-e an arithmetic error that exits the shell (set -u) fails the completion case"
guard_run exit0 < <(printf 'exit 0\n'; guard_body "")
guard_blocks "guard-f a stray exit 0 fails the completion case"
guard_run lost < <(guard_body "" | sed '0,/^pass /s//( pass /; 0,/^( pass .*/s//& )/')
guard_blocks "guard-g a case counted in a subshell fails the completion case"
guard_run extra < <(printf 'pass "extra"\n'; guard_body "")
guard_blocks "guard-h one case too many fails the completion case"
# guard-i/j/k: the snapshot diff, on a throwaway repo: the copy points ROOT at it, so
# the real worktree is never written. The stub body follows, so PLAN stays met.
snap_seed='ROOT="$TMP/snap"
git init -q "$ROOT"
printf "seed-content-marker\n" >"$ROOT/tracked.txt"
printf "ignored-dir/\n.venv/\n" >"$ROOT/.gitignore"
git -C "$ROOT" add -A
BEFORE="$(snapshot)"'
guard_snap() { # guard_snap <name> <sabotage line>...: a copy that changes the throwaway repo; sets OUT and RC
  local name="$1"
  shift
  guard_run "$name" < <(printf '%s\n' "$snap_seed" "$@" 'worktree_check "snap unchanged" "snap changed"'; guard_body "")
}
guard_snap snapi 'printf "edited-content-marker\n" >"$ROOT/tracked.txt"' ': >"$ROOT/gate-wrote-this.txt"' 'mkdir "$ROOT/ignored-dir"; : >"$ROOT/ignored-dir/cache.bin"' 'mkdir -p "$ROOT/.venv/lib/__pycache__"'
snap_ok=1
for l in "FAIL  snap changed" "+ ?? gate-wrote-this.txt" "+ !! ignored-dir/cache.bin" "+ AM tracked.txt" "- A  tracked.txt" "~ tracked.txt: content changed"; do
  grep -qF -- "$l" <<<"$OUT" || {
    snap_ok=0
    echo "        missing: $l"
  }
done
for l in seed-content-marker edited-content-marker; do
  if grep -qF -- "$l" <<<"$OUT"; then
    snap_ok=0
    echo "        unexpected: $l"
  fi
done
if grep -qE '[0-9a-f]{64}' <<<"$OUT"; then
  snap_ok=0
  echo "        unexpected: a content hash"
fi
if [ "$snap_ok" = 1 ]; then
  pass "guard-i a changed worktree names each path and status, never contents or hashes"
else
  fail "guard-i a changed worktree names each path and status, never contents or hashes"
fi
guard_snap snapj 'for _i in $(seq 1 60); do : >"$ROOT/many-$_i.txt"; done'
if [ "$(grep -cE '^        [-+~] ' <<<"$OUT")" -eq 20 ] && grep -qF "... and 100 more changed snapshot lines" <<<"$OUT"; then
  pass "guard-j many changes print 20 lines and a count"
else
  fail "guard-j many changes print 20 lines and a count"
  tail -n 8 <<<"$OUT" | sed 's/^/        /'
fi
guard_snap snapk
if grep -qF "PASS  snap unchanged" <<<"$OUT" && ! grep -qE '^        [-+~] |more changed snapshot lines' <<<"$OUT"; then
  pass "guard-k an unchanged worktree prints no diff"
else
  fail "guard-k an unchanged worktree prints no diff"
  tail -n 8 <<<"$OUT" | sed 's/^/        /'
fi
SCAN_RE='(^|[^|])\|[[:space:]]*(LC_ALL=[^[:space:]]+[[:space:]]+)?(command[[:space:]]+)?[ef]?grep[[:space:]]([^|)]*[[:space:]])?(-q[[:alpha:]]*|-[[:alpha:]]*[a-df-z]q[[:alpha:]]*|--quiet|--silent)([[:space:]]|$)'
scan_found="$(awk '{ if (buf != "") $0 = buf " " $0; if ($0 ~ /\|[ \t]*\\?[ \t]*$/ && $0 !~ /\|\|[ \t]*\\?[ \t]*$/) { buf = $0; next } buf = ""; print }' "${BASH_SOURCE[0]}" | grep -vE '^[[:space:]]*#' | grep -E -- "$SCAN_RE")"
scan_sample="a | gr""ep -qF b"
if [ -z "$scan_found" ] && grep -qE -- "$SCAN_RE" <<<"$scan_sample"; then
  pass "guard-scan no pipeline into grep -q in this file (and the scan matches a sample)"
else
  fail "guard-scan a pipeline into grep -q came back: $scan_found"
fi
group_end guard

# 16 the real worktree passes the real gate and is unchanged.
stage "$ROOT"
expect "16 real-tree-pass: make test over the real worktree exits 0" 0 "$OK_LINE"
[ -z "$(ls -A "$STAGE_TMP")" ]
check "16 the real-tree run removed its temp dir" $?
worktree_check "16 the real worktree is unchanged (git status incl. ignored + content hashes)" "16 the real worktree changed during the test"

cleanup
if [ ! -e "$TMP" ]; then
  pass "16 the temp dir is removed"
else
  fail "16 the temp dir $TMP still exists"
fi
group_end 16
# END cases
BODY_ENDED=1
}

# The verdict sits outside the body, so a discarded body still reaches it.
REACHED_VERDICT=1
want=0
for g in $PLAN; do want=$((want + ${g##*:})); done
if [ "$BODY_ENDED" = 1 ] && [ "$DONE" = "$PLAN" ] && [ "$N" -eq "$want" ]; then
  COMPLETE=1
  pass "completion: every group ran to its end ($want cases in plan)"
else
  fail "completion: body ended=$BODY_ENDED, $N of $want cases"
  echo "        plan: $PLAN"
  echo "        ran:  $DONE"
fi

if [ "$COMPLETE" = 1 ] && [ "$FAILED" -eq 0 ]; then
  echo "test-gate-test: OK - ${N}/${N} checks passed"
  exit 0
fi
echo "test-gate-test: FAILED - ${FAILED} of ${N} checks failed"
exit 1
