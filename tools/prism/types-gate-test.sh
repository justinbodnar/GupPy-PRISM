#!/usr/bin/env bash
#
# tools/prism/types-gate-test.sh — CLI self-test for the types gate (the
# Makefile `types` stage, tools/prism/mypy.ini and
# tools/prism/types-suppressions-check.py; ADR-0007).
#
# Run on demand: tools/prism/types-gate-test.sh   (exit 0 = all cases pass)
# Needs the locked dev tools first: make dev
#
# Deliberately NOT chained into `make verify`. Run it after touching
# tools/prism/mypy.ini, the checker or the types recipe, or after bumping mypy
# (the expected messages are mypy 2.4.0's). Fixture cases run the REAL
# Makefile recipe (make -f <repo>/Makefile -C <fixture>) against a fixture git
# worktree that holds a copy of the real mypy.ini and checker and symlinks to
# the real .venv/bin/mypy and .venv/bin/python, and assert both the exit code
# and case-specific lines of output, so a case cannot pass for the wrong
# reason. Companion runs of bare mypy (no checker, no stage) show that each
# blocked trick really does hide a finding from mypy.
#
# Safety by construction:
#   - every fixture lives in one throwaway mktemp dir, and git never searches
#     above it (GIT_CEILING_DIRECTORIES); the real worktree is only ever READ
#     (case 15 compares git status snapshots, ignored files included, plus
#     content hashes);
#   - cache_dir = /dev/null and the mypy environment variables unset, so no
#     run writes a cache (case 13 checks every fixture tree);
#   - the temp dir is removed by an EXIT trap (INT/TERM/HUP exit through it),
#     and case 16 re-checks that it is gone.

set -uo pipefail

# Case 15's snapshot counts ignored files, and a fresh clone has no bytecode
# yet, so a tool run here must not write any under .venv/.
export PYTHONDONTWRITEBYTECODE=1

# The caller's environment must not steer mypy, its output or git.
unset MYPYPATH PYTHONPATH MYPY_CACHE_DIR MYPY_NUM_WORKERS MYPY_FORCE_COLOR \
  FORCE_COLOR MYPY_FORCE_TERMINAL_WIDTH PYODIDE GIT_DIR GIT_WORK_TREE \
  GIT_INDEX_FILE

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(git -C "$HERE" rev-parse --show-toplevel 2>/dev/null || true)"
if [ -z "$ROOT" ]; then
  echo "types-gate-test: $HERE is not inside a git worktree" >&2
  exit 1
fi
MAKEFILE="$ROOT/Makefile"
CONFIG="$ROOT/tools/prism/mypy.ini"
CHECK="$ROOT/tools/prism/types-suppressions-check.py"
MYPY="$ROOT/.venv/bin/mypy"
PY="$ROOT/.venv/bin/python"
for f in "$MAKEFILE" "$CONFIG" "$CHECK" "$ROOT/pyproject.toml"; do
  if [ ! -f "$f" ]; then
    echo "types-gate-test: $f not found" >&2
    exit 1
  fi
done
PIN="$(sed -n 's/^MYPY_VERSION := //p' "$MAKEFILE")"
if [ ! -x "$MYPY" ] || [ ! -x "$PY" ]; then
  echo "types-gate-test: $MYPY or $PY not found - run make dev first" >&2
  exit 1
fi
VER="$("$MYPY" --version 2>/dev/null | sed -n '1s/^mypy \([^ ]*\).*/\1/p')"
if [ -z "$PIN" ] || [ "$VER" != "$PIN" ]; then
  echo "types-gate-test: $MYPY reports '$VER'; the Makefile pins '$PIN' - run make dev" >&2
  exit 1
fi

TMP="$(mktemp -d "${TMPDIR:-/tmp}/types-gate-test.XXXXXX")" || exit 1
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
PLAN="01:1 02:1 03:1 04:2 05:21 06:2 07:16 08:12 09:6 10:7 11:10 12:7 13:4 14:1 guard:12 15:1 16:1"
SELF_NAME="types-gate-test"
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
BEFORE="$(snapshot)"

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

# fixture <name>: a git worktree under $TMP/<name> with a copy of the real
# config and checker and the real mypy and python; prints its path.
fixture() {
  local t="$TMP/$1"
  mkdir -p "$t/tools/prism" "$t/.venv/bin" "$t/src"
  cp "$CONFIG" "$t/tools/prism/mypy.ini"
  cp "$CHECK" "$t/tools/prism/types-suppressions-check.py"
  ln -s "$MYPY" "$t/.venv/bin/mypy"
  ln -s "$PY" "$t/.venv/bin/python"
  # The stage runs mypy through .venv/bin/python (ADR-0045), which finds the venv's
  # packages by its pyvenv.cfg: the fixture's reads the real ones, read-only.
  cp "$ROOT/.venv/pyvenv.cfg" "$t/.venv/pyvenv.cfg"
  ln -s "$ROOT/.venv/lib" "$t/.venv/lib"
  git -C "$t" init -q
  printf '%s' "$t"
}

# put <file> <content>: write a fixture file (printf %b escapes), making dirs.
put() {
  mkdir -p "$(dirname "$1")"
  printf '%b' "$2" >"$1"
}

# stage <dir> [VAR=value ...]: run the real types target against <dir> with
# the given extra environment; sets OUT, RC.
stage() {
  local d="$1"
  shift
  OUT="$(env "$@" make -s --no-print-directory -f "$MAKEFILE" -C "$d" types 2>&1)"
  RC=$?
}

# bare <dir> [VAR=value ...]: run mypy alone (no checker, no stage) in <dir>.
bare() {
  local d="$1"
  shift
  OUT="$(cd "$d" && env "$@" "$MYPY" --config-file tools/prism/mypy.ini 2>&1)"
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

# has <case> <prefix> <code>: one line of OUT holds both <prefix> and <code>.
has() {
  if grep -qF -- "$3" < <(grep -F -- "$2" <<<"$OUT"); then
    pass "$1"
  else
    fail "$1: no line with '$2' and '$3'"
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

OK_LINE="types: OK - mypy $PIN strict, no findings, no inline suppressions"
FAIL_LINE="types: FAIL - mypy $PIN:"
CONFIG_LINE="types: FAIL - mypy reported a problem with tools/prism/mypy.ini"
BARE_OK="Success: no issues found in"

# 01 the real config's shape, read as mypy reads it (RawConfigParser).
OUT="$("$PY" -I -c '
import configparser, sys
c = configparser.RawConfigParser()
c.read_string(open(sys.argv[1], encoding="utf-8").read())
want = {
    "python_version": "3.12",
    "platform": "linux",
    "files": ".",
    "exclude_gitignore": "True",
    "mypy_path": "$MYPY_CONFIG_FILE_DIR/../../src",
    "explicit_package_bases": "True",
    "strict": "True",
    "warn_unreachable": "True",
    "strict_equality_for_none": "True",
    "enable_error_code": "mutable-override possibly-undefined redundant-expr truthy-bool truthy-iterable",
    "warn_unused_configs": "True",
    "cache_dir": "/dev/null",
}
bad = []
if c.defaults():
    bad.append(f"[DEFAULT] keys: {sorted(c.defaults())}")
if c.sections() != ["mypy"]:
    bad.append(f"sections: {c.sections()} (want only [mypy])")
got = dict(c.items("mypy")) if c.has_section("mypy") else {}
if "enable_error_code" in got:
    got["enable_error_code"] = " ".join(sorted(x.strip() for x in got["enable_error_code"].split(",")))
for k in sorted(set(want) | set(got)):
    if got.get(k) != want.get(k):
        bad.append(f"{k}: {got.get(k)!r} (want {want.get(k)!r})")
print("\n".join(bad) if bad else "config-shape: OK")
' "$CONFIG" 2>&1)"
if [ "$OUT" = "config-shape: OK" ]; then
  pass "01 config shape: only [mypy], no [DEFAULT], exactly the approved options"
else
  fail "01 config shape differs from the approved mypy.ini"
  show
fi
group_end 01

# 02 python_version tracks requires-python.
rp="$(sed -n 's/^requires-python *= *">=\([0-9][0-9]*\.[0-9][0-9]*\)".*/\1/p' "$ROOT/pyproject.toml")"
pv="$(sed -n 's/^python_version *= *//p' "$CONFIG")"
[ -n "$rp" ] && [ "$pv" = "$rp" ]
check "02 python_version ($pv) matches requires-python >=$rp" $?
group_end 02

# 03 clean pass: a typed module and a test file that imports it.
d="$(fixture clean)"
put "$d/src/m/__init__.py" '"""m."""\n\n__all__ = ["value"]\n\n\ndef value() -> int:\n    return 1\n'
put "$d/tests/m/test_value.py" 'from m import value\n\n\ndef test_value() -> None:\n    assert value() == 1\n'
stage "$d"
expect "03 clean pass: a typed module and its test pass" 0 "$OK_LINE" "$BARE_OK" "types-suppressions-check: OK"
group_end 03

# 04 block: a deliberately mistyped function.
d="$(fixture block)"
put "$d/src/m/__init__.py" 'def value() -> int:\n    return "a"\n'
stage "$d"
expect "04 block: a mistyped function fails types" nonzero "$FAIL_LINE" "[return-value]"
has "04 block: the finding names the file and line" "src/m/__init__.py:2: error:" "[return-value]"
group_end 04

# 05 every strictness option is really on (one file per option).
d="$(fixture strict)"
put "$d/src/s/__init__.py" ''
put "$d/src/s/o01.py" 'def f(x):\n    return x\n'
put "$d/src/s/o02.py" 'def f(x: int, y) -> int:\n    return x\n'
put "$d/src/s/o03.py" 'def f(x: list) -> None:\n    pass\n'
put "$d/src/s/o04.py" 'def u():\n    pass\n\n\ndef t() -> None:\n    u()\n'
put "$d/src/s/o05.py" 'def deco(fn):\n    return fn\n\n\n@deco\ndef g() -> int:\n    return 1\n'
put "$d/src/s/o06.py" 'from typing import Any\n\nB: Any = object\n\n\nclass C(B):\n    pass\n'
put "$d/src/s/o07.py" 'from typing import cast\n\nx = cast(int, 1)\n'
put "$d/src/s/o08.py" 'from typing import Any\n\n\ndef f(x: Any) -> int:\n    return x\n'
put "$d/src/s/o09.py" 'def f(x: int) -> bool:\n    return x == "a"\n'
put "$d/src/s/o10.py" 'def f(x: int) -> bool:\n    return x is None\n'
put "$d/src/s/o11.py" 'def f(x: int) -> None:\n    if isinstance(x, int):\n        return\n    print(x)\n'
put "$d/src/s/o12.py" 'def f(c: bool) -> None:\n    if c:\n        y = 1\n    print(y)\n'
put "$d/src/s/o13.py" 'def f(x: int) -> None:\n    if isinstance(x, int) and x > 0:\n        pass\n'
put "$d/src/s/o14.py" 'class Foo:\n    pass\n\n\ndef f(foo: Foo) -> None:\n    if foo:\n        pass\n'
put "$d/src/s/o15.py" 'from collections.abc import Iterable\n\n\ndef f(items: Iterable[int]) -> None:\n    if items:\n        pass\n'
put "$d/src/s/o16.py" 'class A:\n    x: float\n\n\nclass B(A):\n    x: int\n'
put "$d/src/s/o17.py" 'from warnings import deprecated\n'
put "$d/src/s/o18.py" 'def f(x):\n    return 1 + ""\n'
stage "$d"
expect "05 strictness: the fixture fails types" nonzero "$FAIL_LINE"
has "05a disallow_untyped_defs: an unannotated def" "src/s/o01.py:1: error:" "[no-untyped-def]"
has "05b disallow_incomplete_defs: a partly annotated def" "src/s/o02.py:1: error:" "[no-untyped-def]"
has "05c disallow_any_generics: a bare list" "src/s/o03.py:1: error:" "[type-arg]"
has "05d disallow_untyped_calls: an untyped call in typed code" "src/s/o04.py:6: error:" "[no-untyped-call]"
has "05e disallow_untyped_decorators: an untyped decorator" "src/s/o05.py:5: error:" "[untyped-decorator]"
has "05f disallow_subclassing_any: a class subclassing Any" "src/s/o06.py:6: error: Class cannot subclass" "[misc]"
has "05g warn_redundant_casts: a redundant cast" "src/s/o07.py:3: error:" "[redundant-cast]"
has "05h warn_return_any: returning Any" "src/s/o08.py:5: error:" "[no-any-return]"
has "05i strict_equality: a non-overlapping ==" "src/s/o09.py:2: error: Non-overlapping equality check" "[comparison-overlap]"
has "05j strict_equality_for_none: 'is None' on an int" "src/s/o10.py:2: error: Non-overlapping identity check" "[comparison-overlap]"
has "05k warn_unreachable: an unreachable statement" "src/s/o11.py:4: error:" "[unreachable]"
has "05l possibly-undefined: a name set in one branch" "src/s/o12.py:4: error:" "[possibly-undefined]"
has "05m redundant-expr: an always-true operand" "src/s/o13.py:2: error:" "[redundant-expr]"
has "05n truthy-bool: an object that is always true" "src/s/o14.py:6: error:" "[truthy-bool]"
has "05o truthy-iterable: an Iterable in a condition" "src/s/o15.py:5: error:" "[truthy-iterable]"
has "05p mutable-override: a covariant mutable attribute" "src/s/o16.py:6: error:" "[mutable-override]"
has "05q python_version 3.12: warnings.deprecated (3.13+) is missing" "src/s/o17.py:1: error:" "[attr-defined]"
has "05r check_untyped_defs: an error inside an untyped body" "src/s/o18.py:2: error:" "[operator]"

# 05s platform = linux: PYODIDE would otherwise make mypy assume emscripten
# and skip the linux branch (companion: the same config without the pin).
d="$(fixture platform)"
put "$d/src/p/__init__.py" 'import sys\n\nif sys.platform == "linux":\n    x: int = "a"\n'
stage "$d" PYODIDE=1
has "05s platform pin: the linux branch is checked even with PYODIDE set" "src/p/__init__.py:4: error:" "[assignment]"
sed '/^platform = /d' "$d/tools/prism/mypy.ini" >"$d/tools/prism/unpinned.ini"
OUT="$(cd "$d" && env PYODIDE=1 "$MYPY" --config-file tools/prism/unpinned.ini 2>&1)"
RC=$?
expect "05s companion: without the pin the same branch is skipped (non-vacuous)" 0 "$BARE_OK"
group_end 05
rm "$d/tools/prism/unpinned.ini"

# 06 no_implicit_reexport: a package root exports an imported name only
# through __all__ (ADR-0002 public surface).
d="$(fixture reexport)"
put "$d/src/pa/__init__.py" 'from pa._impl import thing\n'
put "$d/src/pa/_impl.py" 'thing = 1\n'
put "$d/src/pb/__init__.py" 'from pa import thing\n\nprint(thing)\n'
stage "$d"
has "06a re-export: importing a name the root does not re-export fails" "src/pb/__init__.py:1: error: Module \"pa\" does not explicitly export attribute \"thing\"" "[attr-defined]"
put "$d/src/pa/__init__.py" 'from pa._impl import thing\n\n__all__ = ["thing"]\n'
stage "$d"
expect "06b re-export: the same import passes once __all__ lists it" 0 "$OK_LINE"
group_end 06

# 07 every inline suppression form mypy honors is blocked. Each file has a
# real error that the suppression hides from bare mypy.
d="$(fixture suppress)"
put "$d/src/v/__init__.py" ''
put "$d/src/v/v01.py" 'x: int = "a"  # type: ignore\n'
put "$d/src/v/v02.py" 'x: int = "a"  #type:ignore\n'
put "$d/src/v/v03.py" 'x: int = "a"  # type: ignore[assignment]\n'
put "$d/src/v/v04.py" 'x: int = "a"  # type:ignore[assignment] # why\n'
put "$d/src/v/v05.py" 'x: int = "a"  #\ttype:\tignore\n'
put "$d/src/v/v06.py" '# type: ignore\nx: int = "a"\n'
put "$d/src/v/v07.py" '# mypy: ignore-errors\nx: int = "a"\n'
put "$d/src/v/v08.py" '# mypy:ignore-errors\nx: int = "a"\n'
put "$d/src/v/v09.py" 'x: int = "a"\n# mypy: ignore-errors\n'
put "$d/src/v/v10.py" 'from typing import no_type_check\n\n\n@no_type_check\ndef f() -> int:\n    return "a"\n'
put "$d/src/v/v11.py" 'from typing import no_type_check as nt\n\n\n@nt\ndef f() -> int:\n    return "a"\n'
put "$d/src/v/v12.py" 'x: int = (\n    "a"  # type: ignore\n)\n'
bare "$d"
expect "07 companion: bare mypy is silenced by all 12 forms (non-vacuous)" 0 "$BARE_OK"
stage "$d"
expect "07 suppressions: the stage fails although mypy alone passes" nonzero "$FAIL_LINE" "types-suppressions-check: FAIL" "$BARE_OK"
has "07a '# type: ignore'" "src/v/v01.py:1:" "[T1]"
has "07b '#type:ignore'" "src/v/v02.py:1:" "[T1]"
has "07c '# type: ignore[code]'" "src/v/v03.py:1:" "[T1]"
has "07d '# type:ignore[code] # why'" "src/v/v04.py:1:" "[T1]"
has "07e tab-separated type-ignore" "src/v/v05.py:1:" "[T1]"
has "07f file-level type-ignore on line 1" "src/v/v06.py:1:" "[T1]"
has "07g '# mypy: ignore-errors'" "src/v/v07.py:1:" "[T2]"
has "07h '# mypy:ignore-errors'" "src/v/v08.py:1:" "[T2]"
has "07i inline config after the code" "src/v/v09.py:2:" "[T2]"
has "07j @no_type_check" "src/v/v10.py:4:" "[T3]"
has "07k no_type_check imported under an alias" "src/v/v11.py:1:" "[T3]"
has "07l type-ignore inside a multi-line statement" "src/v/v12.py:2:" "[T1]"

# 07x the same phrases inside strings and docstrings are not suppressions.
d="$(fixture strings)"
put "$d/src/w/__init__.py" '"""Mentions # type: ignore and no_type_check."""\n\nNOTE = "# type: ignore"\nCODE = "x  # type: ignore[assignment]"\nNAME = "no_type_check"\n'
stage "$d"
expect "07x strings: type-ignore and no_type_check text in strings passes" 0 "$OK_LINE"

# 07y a column-0 inline-config line inside a docstring is blocked too.
d="$(fixture docstring-config)"
put "$d/src/w/__init__.py" '"""Doc.\n# mypy: ignore-errors\n"""\n\n\ndef f() -> int:\n    return 1\n'
stage "$d"
expect "07y docstring: a '# mypy:' line inside a string fails" nonzero "src/w/__init__.py:2: [T2]" "$FAIL_LINE"
group_end 07

# 08 a .pyi beside its .py hides the .py from mypy.
d="$(fixture shadow)"
put "$d/src/m/__init__.py" ''
put "$d/src/m/shadow.py" 'x: int = "a"\n'
put "$d/src/m/shadow.pyi" 'x: int\n'
bare "$d"
expect "08 companion: bare mypy never sees the .py error (non-vacuous)" 0 "$BARE_OK"
stage "$d"
expect "08 shadow stub: a .pyi beside its .py fails" nonzero "src/m/shadow.pyi:1: [T4]" "$FAIL_LINE"

# 08c code mypy skips as unreachable without any warning.
d="$(fixture skipped)"
put "$d/src/k/__init__.py" ''
put "$d/src/k/t1.py" 'from typing import TYPE_CHECKING\n\nif not TYPE_CHECKING:\n\n    def f() -> int:\n        return "a"\n'
put "$d/src/k/t2.py" 'from typing import TYPE_CHECKING\n\nif TYPE_CHECKING:\n    pass\nelse:\n\n    def f() -> int:\n        return "a"\n'
put "$d/src/k/t3.py" 'MYPY = False\nif not MYPY:\n\n    def f() -> int:\n        return "a"\n'
put "$d/src/k/t4.py" 'import sys\n\nassert sys.platform == "win32"\n\n\ndef f() -> int:\n    return "a"\n'
bare "$d"
expect "08c companion: bare mypy reports none of the four hidden errors (non-vacuous)" 0 "$BARE_OK"
stage "$d"
expect "08c skipped code: the stage fails" nonzero "$FAIL_LINE"
has "08c1 'if not TYPE_CHECKING:'" "src/k/t1.py:3:" "[T6]"
has "08c2 the else of 'if TYPE_CHECKING:'" "src/k/t2.py:3:" "[T6]"
has "08c3 'if not MYPY:'" "src/k/t3.py:2:" "[T6]"
has "08c4 a module-level platform assert" "src/k/t4.py:3:" "[T6]"

# 08d committed Python files that mypy never checks.
d="$(fixture scope-hole)"
put "$d/src/m/__init__.py" ''
put "$d/.gitignore" 'build/\n'
put "$d/.github/x.py" 'x: int = "a"\n'
put "$d/build/x.py" 'x: int = "a"\n'
git -C "$d" add -f .github/x.py build/x.py
bare "$d"
expect "08d companion: bare mypy checks neither file (non-vacuous)" 0 "$BARE_OK"
stage "$d"
expect "08d scope hole: the stage fails" nonzero "$FAIL_LINE"
has "08d1 a tracked .py under a dot-directory" ".github/x.py:1:" "[T7]"
has "08d2 a force-added .py matching .gitignore" "build/x.py:1:" "[T7]"
group_end 08

# 09 config problems: mypy ignores them and runs on, so the stage must fail.
d="$(fixture config-typo)"
put "$d/src/m/__init__.py" 'def f(x):\n    return x\n'
sed -i 's/^strict = True$/strictt = True/' "$d/tools/prism/mypy.ini"
bare "$d"
expect "09a companion: with 'strict' misspelt bare mypy exits 0 on an untyped def (non-vacuous)" 0 "Unrecognized option: strictt = True" "$BARE_OK"
stage "$d"
expect "09a a misspelt option fails" nonzero "$CONFIG_LINE"
d="$(fixture config-bool)"
put "$d/src/m/__init__.py" 'def f(x):\n    return x\n'
sed -i 's/^strict = True$/strict = Tru/' "$d/tools/prism/mypy.ini"
bare "$d"
expect "09b companion: 'strict = Tru' leaves bare mypy at exit 0 (non-vacuous)" 0 "strict: Not a boolean: Tru" "$BARE_OK"
stage "$d"
expect "09b an invalid boolean fails" nonzero "$CONFIG_LINE"
d="$(fixture config-unused)"
put "$d/src/m/__init__.py" ''
printf '\n[mypy-nomatch.*]\nignore_errors = True\n' >>"$d/tools/prism/mypy.ini"
stage "$d"
expect "09c an unused per-module section fails" nonzero "unused section(s): [mypy-nomatch.*]" "$CONFIG_LINE"
d="$(fixture config-code)"
put "$d/src/m/__init__.py" ''
sed -i 's/possibly-undefined/possibly-undefinedd/' "$d/tools/prism/mypy.ini"
stage "$d"
expect "09d an invalid error code fails" nonzero "Invalid error code(s): possibly-undefinedd" "$FAIL_LINE"
group_end 09

# 10 fail-closed.
d="$(fixture no-mypy)"
put "$d/src/m/__init__.py" ''
rm "$d/.venv/bin/mypy"
stage "$d"
expect "10a fail-closed: a missing mypy fails" nonzero "types: FAIL - .venv/bin/mypy not found; install the locked dev tools: make dev"
d="$(fixture wrong-version)"
put "$d/src/m/__init__.py" ''
rm "$d/.venv/bin/mypy"
# A Python script, as the real one is, so the stage runs it through .venv/bin/python.
printf '#!/usr/bin/python3\nprint("mypy 0.0.0 (compiled: no)")\n' >"$d/.venv/bin/mypy"
chmod +x "$d/.venv/bin/mypy"
stage "$d"
expect "10b fail-closed: a mypy reporting another version fails" nonzero "reports version '0.0.0'; the pinned version is $PIN"
# A mypy whose shebang names no python is no Python script: it has no interpreter to
# take -I -B, so it runs as it is, as hook-gate-test's stubs do (ADR-0045 D12).
d="$(fixture shell-stub)"
put "$d/src/m/__init__.py" ''
rm "$d/.venv/bin/mypy"
printf '#!/bin/sh\necho "mypy %s (compiled: no)"\n' "$PIN" >"$d/.venv/bin/mypy"
chmod +x "$d/.venv/bin/mypy"
stage "$d"
expect "10g a mypy that is no Python script runs as it is" 0 "$OK_LINE"
d="$(fixture no-config)"
put "$d/src/m/__init__.py" ''
rm "$d/tools/prism/mypy.ini"
stage "$d"
expect "10c fail-closed: a missing mypy.ini fails" nonzero "types: FAIL - tools/prism/mypy.ini not found"
d="$(fixture no-checker)"
put "$d/src/m/__init__.py" ''
rm "$d/tools/prism/types-suppressions-check.py"
stage "$d"
expect "10d fail-closed: a missing checker fails" nonzero "types: FAIL - tools/prism/types-suppressions-check.py not found"
d="$(fixture no-python)"
put "$d/src/m/__init__.py" ''
rm "$d/.venv/bin/python"
stage "$d"
expect "10e fail-closed: a missing .venv/bin/python fails" nonzero "types: FAIL - .venv/bin/python not found"
d="$(fixture no-git)"
put "$d/src/m/__init__.py" ''
rm -rf "$d/.git"
stage "$d"
expect "10f fail-closed: outside a git worktree the checker cannot list files" nonzero "types-suppressions-check: FAIL - cannot list the worktree's Python files with git" "$FAIL_LINE"
group_end 10

# 11 the caller's environment cannot steer the stage.
mkdir -p "$TMP/decoy" "$TMP/fake/mypy"
printf 'VALUE: int\n' >"$TMP/decoy/ghost.pyi"
d="$(fixture env-mypypath)"
put "$d/src/m/__init__.py" 'import ghost\n\nprint(ghost.VALUE)\n'
bare "$d" MYPYPATH="$TMP/decoy"
expect "11a companion: a MYPYPATH decoy makes bare mypy accept a missing import (non-vacuous)" 0 "$BARE_OK"
stage "$d" MYPYPATH="$TMP/decoy"
expect "11a MYPYPATH: the stage ignores the decoy and fails the import" nonzero "[import-not-found]" "$FAIL_LINE"
d="$(fixture env-cache)"
put "$d/src/m/__init__.py" ''
bare "$d" MYPY_CACHE_DIR="$d/.bare-cache"
[ -d "$d/.bare-cache" ]
check "11b companion: MYPY_CACHE_DIR makes bare mypy write a cache (non-vacuous)" $?
rm -rf "$d/.bare-cache"
stage "$d" MYPY_CACHE_DIR="$d/.stage-cache"
expect "11b MYPY_CACHE_DIR: the stage passes" 0 "$OK_LINE"
[ ! -e "$d/.stage-cache" ]
check "11b MYPY_CACHE_DIR: the stage wrote no cache" $?
d="$(fixture env-workers)"
put "$d/src/m/__init__.py" ''
bare "$d" MYPY_NUM_WORKERS=2
expect "11c companion: MYPY_NUM_WORKERS=2 breaks bare mypy (non-vacuous)" nonzero "Cache must be enabled in parallel mode"
stage "$d" MYPY_NUM_WORKERS=2
expect "11c MYPY_NUM_WORKERS: the stage is unaffected" 0 "$OK_LINE"
printf '' >"$TMP/fake/mypy/__init__.py"
printf 'import sys\n\n\ndef console_entry() -> None:\n    print("mypy %s (fake)")\n    sys.exit(0)\n' "$PIN" >"$TMP/fake/mypy/__main__.py"
OUT="$(env PYTHONDONTWRITEBYTECODE=1 PYTHONPATH="$TMP/fake" "$MYPY" --version 2>&1)"
RC=$?
expect "11d companion: a PYTHONPATH fake answers mypy --version (non-vacuous)" 0 "mypy $PIN (fake)"
d="$(fixture env-pythonpath)"
put "$d/src/m/__init__.py" 'def value() -> int:\n    return "a"\n'
stage "$d" PYTHONPATH="$TMP/fake"
expect "11d PYTHONPATH: the real mypy runs and the error fails the stage" nonzero "[return-value]" "$FAIL_LINE"
lacks "11d PYTHONPATH: the fake never ran" "(fake)"
group_end 11

# 12 scope: src/, tests/ (no __init__.py), hyphenated tools/ files and root
# files are checked; .gitignore'd files are not.
d="$(fixture scope)"
put "$d/.gitignore" 'ignored/\n'
put "$d/src/m/__init__.py" 'a: int = "a"\n'
put "$d/tests/m/test_a.py" 'b: int = "a"\n'
put "$d/tools/prism/x-y.py" 'c: int = "a"\n'
put "$d/top.py" 'e: int = "a"\n'
put "$d/ignored/z.py" 'f: int = "a"\n'
stage "$d"
expect "12 scope: the fixture fails" nonzero "$FAIL_LINE"
has "12a src/<module>/ is checked" "src/m/__init__.py:1: error:" "[assignment]"
has "12b tests/<module>/ without __init__.py is checked" "tests/m/test_a.py:1: error:" "[assignment]"
has "12c a hyphenated tools/prism/*.py is checked" "tools/prism/x-y.py:1: error:" "[assignment]"
has "12d a file at the root is checked" "top.py:1: error:" "[assignment]"
lacks "12e a .gitignore'd file is not checked" "ignored/z.py"
SOURCES="$(cd "$ROOT" && "$MYPY" --config-file tools/prism/mypy.ini -v 2>&1 | sed -n "s/.*Found source: *BuildSource(path='\.\/\([^']*\)'.*/\1/p")"
missing=0
scanned=0
while IFS= read -r -d '' f; do
  scanned=$((scanned + 1))
  if ! grep -qxF -- "$f" <<<"$SOURCES"; then
    missing=$((missing + 1))
    echo "        not a mypy source: $f"
  fi
done < <(git -C "$ROOT" -c core.excludesFile=/dev/null ls-files -z -c -o --exclude-standard -- '*.py' '*.pyi')
[ -n "$SOURCES" ] && [ "$scanned" -gt 0 ] && [ "$missing" -eq 0 ]
check "12f real tree: every tracked or unignored *.py/*.pyi file is a mypy source" $?
group_end 12

# 13 nothing above wrote a cache or bytecode, and a stage run changes nothing.
d="$(fixture nowrite)"
put "$d/src/m/__init__.py" 'def value() -> int:\n    return 1\n'
s0="$(tree_state "$d")"
stage "$d"
r1=$RC
[ "$(tree_state "$d")" = "$s0" ]
w1=$?
put "$d/src/m/__init__.py" 'def value() -> int:\n    return "a"\n'
s1="$(tree_state "$d")"
stage "$d"
[ "$r1" -eq 0 ] && [ "$w1" -eq 0 ] && [ "$RC" -ne 0 ] && [ "$(tree_state "$d")" = "$s1" ] && [ -n "$s0" ]
check "13 never writes: a passing and a failing run leave the fixture byte-identical" $?
[ -z "$(find "$TMP" \( -name .mypy_cache -o -name __pycache__ -o -name '.mypy_worker*' \) -print)" ]
check "13 no .mypy_cache, __pycache__ or worker file anywhere under the fixtures" $?
# 13c every Python the stage starts has -I and -B, and mypy never runs through its own
# shebang (ADR-0045 D12). The fixture's python logs each argv, then runs the real one;
# its mypy is the real script under a shebang that only logs.
d="$(fixture shim)"
put "$d/src/m/__init__.py" 'def value() -> int:\n    return 1\n'
mkdir -p "$d/trap"
printf '#!/bin/sh\necho shebang >>"%s/trap.log"\nexit 97\n' "$d" >"$d/trap/python"
chmod +x "$d/trap/python"
rm "$d/.venv/bin/python" "$d/.venv/bin/mypy"
printf '#!/bin/sh\nprintf "%%s\\n" "$*" >>"%s/argv.log"\nexec "%s" "$@"\n' "$d" "$PY" >"$d/.venv/bin/python"
chmod +x "$d/.venv/bin/python"
{ printf '#!%s/trap/python\n' "$d"; tail -n +2 "$MYPY"; } >"$d/.venv/bin/mypy"
chmod +x "$d/.venv/bin/mypy"
stage "$d"
[ "$RC" -eq 0 ] && grep -qxF "$OK_LINE" <<<"$OUT" && [ -s "$d/argv.log" ] && ! grep -qv '^-I -B ' "$d/argv.log" \
  && [ "$(grep -c '\.venv/bin/mypy' "$d/argv.log")" -eq 2 ] && [ ! -e "$d/trap.log" ]
check "13c every Python the stage starts has -I and -B, and mypy never runs through its shebang" $?
# 13d a tool package with no __pycache__ has none after the stage, with
# PYTHONDONTWRITEBYTECODE unset; the same import without -B writes one (non-vacuous).
d="$(fixture bytecode)"
put "$d/src/m/__init__.py" 'def value() -> int:\n    return 1\n'
mkdir -p "$TMP/toolpkg"
printf 'MARK = 1\n' >"$TMP/toolpkg/toolmark.py"
rm "$d/.venv/bin/mypy"
{ head -n 1 "$MYPY"; printf 'import sys\nsys.path.insert(0, "%s/toolpkg")\nimport toolmark\n' "$TMP"; tail -n +2 "$MYPY"; } >"$d/.venv/bin/mypy"
chmod +x "$d/.venv/bin/mypy"
stage "$d" -u PYTHONDONTWRITEBYTECODE
r13=$RC
none="$(find "$TMP/toolpkg" -name __pycache__)"
env -u PYTHONDONTWRITEBYTECODE "$PY" -I -c 'import sys; sys.path.insert(0, sys.argv[1]); import toolmark' "$TMP/toolpkg"
[ "$r13" -eq 0 ] && [ -z "$none" ] && [ -n "$(find "$TMP/toolpkg" -name __pycache__)" ]
check "13d the stage writes no bytecode for the tool's own imports, which an import without -B writes" $?
rm -rf "$TMP/toolpkg"
group_end 13

# 14 the real worktree passes the real gate.
stage "$ROOT"
expect "14 real-tree-pass: make types over the real worktree exits 0" 0 "$OK_LINE"
group_end 14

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

# 15 nothing above wrote to the real worktree.
worktree_check "15 the real worktree is unchanged (git status incl. ignored + content hashes)" "15 the real worktree changed during the test"
group_end 15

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
  echo "types-gate-test: OK - ${N}/${N} checks passed"
  exit 0
fi
echo "types-gate-test: FAILED - ${FAILED} of ${N} checks failed"
exit 1
