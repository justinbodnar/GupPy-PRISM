#!/usr/bin/env bash
# tools/prism/security-gate-test.sh - CLI self-test for the security scan:
# `make security-gate` (blocking, chain stage 10 of 11) and `make security`
# (advisory, ORCHESTRATOR.md m.1), both one Makefile recipe (ADR-0011).
#
# Run on demand from anywhere in the repo:
#     tools/prism/security-gate-test.sh
# Needs make, git, strace, bwrap and the locked dev tools (`make dev`:
# .venv/bin/python, bandit 1.9.4, semgrep 1.181.0). Deliberately NOT chained
# into `make verify`: it takes minutes. It never reaches the network: the
# stage needs none, and every bare-tool companion that could phone home runs
# sealed in `bwrap --unshare-net`.
#
# Fixture cases run the REAL Makefile recipe (make -f <repo Makefile> -C
# <fixture>) against throwaway git repos holding copies of the five configs
# and the checker, with .venv pointing at the real one, or at a directory of
# symlinks plus wrappers. Insecure fixtures are text written at run time and
# never executed. Companion runs call a bare tool without the stage's flags,
# checks or environment, to show that each trick the stage blocks really does
# fool the tool alone. A case that cannot show its effect FAILS (a stale
# fixture); nothing is ever skipped.
#
# Safety by construction:
#   - every fixture, wrapper, report and temp dir lives under one mktemp dir
#     (honoring TMPDIR) that an EXIT trap removes;
#   - every run gets a HOME and XDG_CACHE_HOME inside that dir;
#   - the real worktree is only read: case 11 compares a full snapshot.
set -uo pipefail

for v in $(env | sed -n 's/^\(PYTHON[A-Za-z0-9_]*\|SEMGREP_[A-Za-z0-9_]*\|BANDIT_[A-Za-z0-9_]*\|GIT_[A-Za-z0-9_]*\)=.*/\1/p'); do
  unset "$v"
done
unset MAKEFLAGS MFLAGS GNUMAKEFLAGS MAKEFILES
export PYTHONDONTWRITEBYTECODE=1

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(git -C "$HERE" rev-parse --show-toplevel 2>/dev/null || true)"
if [ -z "$ROOT" ]; then
  echo "security-gate-test: $HERE is not inside a git worktree" >&2
  exit 1
fi
MAKEFILE="$ROOT/Makefile"
CHECK="$ROOT/tools/prism/security-check.py"
CONFIGS=(bandit.toml bandit-tools.toml bandit-advisory.toml semgrep-security.yaml semgrep-boundaries.yaml)
PY="$ROOT/.venv/bin/python"
BANDIT="$ROOT/.venv/bin/bandit"
SEMGREP="$ROOT/.venv/bin/semgrep"
VENV_BIN="$ROOT/.venv/bin"
for f in "$MAKEFILE" "$CHECK"; do
  [ -f "$f" ] || { echo "security-gate-test: $f not found" >&2; exit 1; }
done
for f in "${CONFIGS[@]}"; do
  [ -f "$ROOT/tools/prism/$f" ] || { echo "security-gate-test: tools/prism/$f not found" >&2; exit 1; }
done
for t in "$PY" "$BANDIT" "$SEMGREP"; do
  [ -x "$t" ] || { echo "security-gate-test: $t not found; run make dev first" >&2; exit 1; }
done
MAKE="$(command -v make || true)"
for t in make git strace bwrap; do
  command -v "$t" >/dev/null 2>&1 || { echo "security-gate-test: $t is required (it is never skipped)" >&2; exit 1; }
done
BPIN="$(sed -n 's/^override BANDIT_VERSION := //p' "$MAKEFILE")"
SPIN="$(sed -n 's/^override SEMGREP_VERSION := //p' "$MAKEFILE")"

TMP="$(mktemp -d "${TMPDIR:-/tmp}/security-gate-test.XXXXXX")" || exit 1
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
PLAN="01:3 02:2 03:20 04:25 05:4 06:14 07:15 08:12 09:43 10:13 guard:12 11:8"
SELF_NAME="security-gate-test"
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
export GIT_CEILING_DIRECTORIES="$TMP"
STAGE_TMP="$TMP/stage-tmpdir"
CALLER_HOME="$TMP/caller-home"
BH="$TMP/bare-home"
BT="$TMP/bare-tmp"
mkdir -p "$STAGE_TMP" "$CALLER_HOME" "$BH" "$BT" "$TMP/bin" "$TMP/fx" "$TMP/st"

OK_GATE="security-gate: OK - bandit $BPIN + semgrep $SPIN (OCaml engine)"
FAIL_GATE="security-gate: FAIL - bandit $BPIN + semgrep $SPIN"
OK_ADV="security (on-demand, advisory): OK - bandit $BPIN + semgrep $SPIN"
FAIL_ADV="security (on-demand, advisory): FAIL -"
SHELL_RULE="prism-shell-command-injection"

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
show() { printf '%s\n' "$OUT" | head -40 | sed 's/^/        /'; }
check() { # check <case> <condition-status>
  if [ "$2" -eq 0 ]; then pass "$1"; else fail "$1"; fi
}

{
# BEGIN cases
expect() { # expect <case> <pass|block> <fixed-string line>...: RC and OUT
  local name="$1" want="$2" ok=1 l
  shift 2
  if [ "$want" = pass ] && [ "$RC" -ne 0 ]; then ok=0; fi
  if [ "$want" = block ] && [ "$RC" -eq 0 ]; then ok=0; fi
  for l in "$@"; do
    if ! grep -qF -- "$l" <<<"$OUT"; then
      ok=0
      echo "        missing: $l"
    fi
  done
  if [ "$ok" -eq 1 ]; then pass "$name"; else fail "$name (exit $RC)"; show; fi
}
absent() { # absent <case> <fixed-string>...: none appears in OUT
  local name="$1" ok=1 l
  shift
  for l in "$@"; do
    if grep -qF -- "$l" <<<"$OUT"; then
      ok=0
      echo "        unexpected: $l"
    fi
  done
  if [ "$ok" -eq 1 ]; then pass "$name"; else fail "$name"; show; fi
}
tree_state() { # every file under a fixture, .git included; the .venv link is not followed
  (cd "$1" && find . -path ./.venv -prune -o -type f -print0 | LC_ALL=C sort -z | xargs -0 -r sha256sum)
}
g() { # git with a fixed identity and no hooks or signing
  local d="$1"
  shift
  git -C "$d" -c user.name=fixture -c user.email=fixture@example.invalid -c commit.gpgsign=false -c core.hooksPath=/dev/null "$@"
}
put() { # put <file> <line>...: write the lines (text only; never executed)
  local f="$1"
  shift
  mkdir -p "$(dirname "$f")"
  printf '%s\n' "$@" >"$f"
}
fixture() { # fixture <name>: a git repo holding copies of the configs and the checker
  local d="$TMP/fx/$1" f
  mkdir -p "$d/tools/prism" "$d/src/pkg" "$d/tests/pkg"
  git -c init.defaultBranch=master init -q "$d"
  for f in "${CONFIGS[@]}"; do cp "$ROOT/tools/prism/$f" "$d/tools/prism/$f"; done
  cp "$CHECK" "$d/tools/prism/security-check.py"
  ln -s "$ROOT/.venv" "$d/.venv"
  printf '.venv\n' >"$d/.gitignore"
  : >"$d/src/pkg/__init__.py"
  put "$d/tests/pkg/test_ok.py" "def test_ok() -> None:" "    assert 1 + 1 == 2"
  g "$d" add -A
  g "$d" commit -q -m init
  printf '%s\n' "$d"
}
venv_dir() { # replace the .venv link with a dir of links the case can swap
  rm -f "$1/.venv"
  mkdir -p "$1/.venv/bin"
  ln -s "$PY" "$1/.venv/bin/python"
  ln -s "$BANDIT" "$1/.venv/bin/bandit"
  ln -s "$SEMGREP" "$1/.venv/bin/semgrep"
  ln -s "$VENV_BIN/pysemgrep" "$1/.venv/bin/pysemgrep"
}
run_target() { # run_target <target> <dir> [VAR=value...]: sets OUT and RC
  local t="$1" d="$2"
  shift 2
  OUT="$(cd "$TMP" && env TMPDIR="$STAGE_TMP" HOME="$CALLER_HOME" "$@" "$MAKE" -s --no-print-directory -f "$MAKEFILE" -C "$d" "$t" 2>&1)"
  RC=$?
}
stage() { run_target security-gate "$@"; }
adv() { run_target security "$@"; }
sealed() { # sealed <dir> <cmd>...: no network at all; only $TMP is writable
  local d="$1"
  shift
  bwrap --unshare-net --ro-bind / / --bind "$TMP" "$TMP" --dev /dev --proc /proc --chdir "$d" "$@"
}
bare_sg() { # bare_sg <dir> <report> [VAR=value...] -- <semgrep args>: sealed; sets RC
  local d="$1" report="$2" vars=()
  shift 2
  while [ "$#" -gt 0 ] && [ "$1" != -- ]; do vars+=("$1"); shift; done
  shift
  sealed "$d" env -i PATH="$VENV_BIN:/usr/bin:/bin" HOME="$BH" XDG_CACHE_HOME="$BH/.cache" TMPDIR="$BT" LANG=C.UTF-8 "${vars[@]}" "$SEMGREP" "$@" >"$report" 2>"$report.err"
  RC=$?
}
bare_bandit() { # bare_bandit <dir> <report> [VAR=value...] -- <bandit args>: sets RC
  local d="$1" report="$2" vars=()
  shift 2
  while [ "$#" -gt 0 ] && [ "$1" != -- ]; do vars+=("$1"); shift; done
  shift
  (cd "$d" && env -i PATH=/usr/bin:/bin HOME="$BH" XDG_CACHE_HOME="$BH/.cache" LANG=C.UTF-8 PYTHONDONTWRITEBYTECODE=1 "${vars[@]}" "$BANDIT" -q -f json -o "$report" "$@" >"$report.out" 2>"$report.err")
  RC=$?
}
cat >"$TMP/bin/count.py" <<'PYCOUNT'
"""count.py REPORT KIND [FIELD]: one number from a bandit or semgrep JSON report."""
import json
import sys

path, kind = sys.argv[1], sys.argv[2]
try:
    data = json.load(open(path, encoding="utf-8"))
except Exception:
    print(-1)
    raise SystemExit(0)
if kind == "results":
    print(len(data.get("results", [])))
elif kind.startswith("results:"):
    print(len([r for r in data.get("results", []) if r.get("test_id") == kind[8:]]))
elif kind.startswith("results-in:"):
    print(len([r for r in data.get("results", []) if r.get("path") == kind[11:]]))
elif kind == "errors":
    print(len(data.get("errors", [])))
elif kind == "bandit-files":
    print(len([k for k in data.get("metrics", {}) if k != "_totals"]))
elif kind == "semgrep-files":
    print(len(data.get("paths", {}).get("scanned", [])))
elif kind == "result-lines":
    print(" ".join(sorted({str(r.get("start", {}).get("line")) for r in data.get("results", [])}, key=int)))
PYCOUNT
count() { "$PY" -I "$TMP/bin/count.py" "$@"; }
inet() { grep -cE 'AF_INET6?' "$1"; }

# --- 01 shape: pins, configs, rules, recipe -----------------------------------
SHAPE="$("$PY" -I - "$ROOT" "$BPIN" "$SPIN" <<'PYSHAPE'
import re, sys, tomllib
root, bpin, spin = sys.argv[1:4]
out = []
proj = tomllib.load(open(f"{root}/pyproject.toml", "rb"))
lock = tomllib.load(open(f"{root}/uv.lock", "rb"))
dev = proj["project"]["optional-dependencies"]["dev"]
pk = {p["name"]: p for p in lock["package"]}
meta = proj["tool"]["uv"].get("dependency-metadata", [])
out.append("pins" if bpin == "1.9.4" and spin == "1.181.0" and f"bandit=={bpin}" in dev and f"semgrep=={spin}" in dev
           and pk["bandit"]["version"] == bpin and pk["semgrep"]["version"] == spin else "pins-BAD")
out.append("nodeps" if not pk["semgrep"].get("dependencies") and meta == [{"name": "semgrep", "version": spin,
           "requires-dist": []}] else "nodeps-BAD")
want = {
    "bandit.toml": {"tool": {"bandit": {"skips": ["B404", "B603", "B607"], "assert_used": {"skips": ["./tests/*"]}}}},
    "bandit-tools.toml": {"tool": {"prism": {"security": {"dirs": ["tools/prism"]}}, "bandit": {"skips": ["B310", "B404", "B603", "B607"]}}},
    "bandit-advisory.toml": {"tool": {"bandit": {"assert_used": {"skips": ["./tests/*"]}}}},
}
for name, shape in want.items():
    got = tomllib.load(open(f"{root}/tools/prism/{name}", "rb"))
    out.append(name if got == shape else f"{name}-BAD")
ids = {}
for name in ("semgrep-security.yaml", "semgrep-boundaries.yaml"):
    lines = [l for l in open(f"{root}/tools/prism/{name}", encoding="utf-8").read().splitlines() if not l.lstrip().startswith("#")]
    body = "\n".join(lines)
    ids[name] = [m.group(1) for l in lines if (m := re.match(r"^\s*- id:\s*(\S+)\s*$", l))]
    bad = ("pattern-regex" in body or "metavariable-regex" in body
           or body.count("languages: [python]") != len(ids[name]) or body.count("severity: ERROR") != len(ids[name]))
    out.append(f"{name}-BAD" if bad else name)
    if name == "semgrep-security.yaml" and "paths:" in body:
        out.append("paths-in-security-BAD")
    if name == "semgrep-boundaries.yaml" and body.count("paths:") != len(ids[name]):
        out.append("boundaries-paths-BAD")
ok = (ids["semgrep-security.yaml"] == ["prism-shell-command-injection", "prism-tls-verification-disabled", "prism-yaml-unsafe-load"]
      and ids["semgrep-boundaries.yaml"] == ["prism-dynamic-import", "prism-public-surface-undeclared", "prism-module-name-invalid", "prism-unspecced-mock", "prism-unguarded-agent-spawn"])
out.append("ids" if ok else f"ids-BAD {ids}")
print(" ".join(out))
PYSHAPE
)"
[ "$SHAPE" = "pins nodeps bandit.toml bandit-tools.toml bandit-advisory.toml semgrep-security.yaml semgrep-boundaries.yaml ids" ]
check "01a pins agree (Makefile, pyproject, uv.lock = $BPIN / $SPIN); semgrep is locked with no dependencies (dependency-metadata); the three bandit TOMLs and two rule files have their exact shape ($SHAPE)" $?
RECIPE="$(sed -n '/^override SECURITY_SCAN = /,/^\tesac$/p' "$MAKEFILE")"
ok=0
for want in 'override BANDIT_VERSION := ' 'override SEMGREP_VERSION := ' 'override BANDIT := .venv/bin/bandit' 'override SEMGREP := .venv/bin/semgrep' \
  'override SECURITY_PYTHON := .venv/bin/python' 'override SECURITY_CHECK := tools/prism/security-check.py' 'override SECURITY_SCAN = ' \
  'security-gate: override SHELL := /bin/sh' 'security-gate: override .SHELLFLAGS := -c' 'security: override SHELL := /bin/sh' \
  'security: override .SHELLFLAGS := -c' '@$(call SECURITY_SCAN,gate)' '@$(call SECURITY_SCAN,advisory)'; do
  grep -qF -- "$want" "$MAKEFILE" || { ok=1; echo "        Makefile lacks: $want"; }
done
for want in '--version --experimental' 'env -i PATH=/usr/bin:/bin HOME="$$tmp/home" XDG_CACHE_HOME="$$tmp/home/.cache"' \
  "trap 'rm -rf -- \"\$\$tmp\"' EXIT" 'GIT_INDEX_FILE=$$GIT_INDEX_FILE'; do
  grep -qF -- "$want" <<<"$RECIPE" || { ok=1; echo "        recipe lacks: $want"; }
done
check "01b recipe: every variable is override, SHELL and .SHELLFLAGS pinned, literal modes, version through the OCaml engine, env -i with a temp HOME, GIT_INDEX_FILE passed through" $ok

SHAPE_RULES="$("$PY" -I - "$ROOT" <<'PYRULES'
import re, sys
raw = open(f"{sys.argv[1]}/tools/prism/semgrep-boundaries.yaml", encoding="utf-8").read().splitlines()
text = "\n".join(l for l in raw if not l.lstrip().startswith("#")) + "\n"
blocks = {m.group(1): m.group(2) for m in re.finditer(r"^  - id: (\S+)\n(.*?)(?=^  - id: |\Z)", text, re.M | re.S)}
want = {
    "prism-dynamic-import": ["src/"],
    "prism-public-surface-undeclared": ["src/*/__init__.py"],
    "prism-module-name-invalid": ["src/*[A-Z]*/", "src/*-*/", "src/*.*/", "src/[0-9]*/"],
    "prism-unspecced-mock": ["tests/"],
    "prism-unguarded-agent-spawn": ["tools/prism/agent-run.py"],
}
out = []
for rule, globs in want.items():
    block = blocks.get(rule, "")
    got = re.findall(r'^        - "([^"]*)"$', block, re.M)
    out.append("ok" if got == globs and "exclude:" not in block else f"BAD:{rule}:{got}")
root = blocks.get("prism-public-surface-undeclared", "")
one = text.count("go_deeper_stmt: false") == 1 and "go_deeper_stmt: false" in root
out.append("ok" if one else "BAD:go_deeper_stmt")
out.append("ok" if root.count("__all__: $T = ...") == 2 else "BAD:annotated-guards")
print(" ".join(out))
PYRULES
)"
[ "$SHAPE_RULES" = "ok ok ok ok ok ok ok" ]
check "01c each boundaries rule has exactly its approved paths and no exclude, only the root rule sets go_deeper_stmt: false, and it keeps both annotated __all__ patterns ($SHAPE_RULES)" $?
group_end 01

# --- 02 clean fixture --------------------------------------------------------
CFX="$(fixture clean)"
stage "$CFX"
expect "02a a clean fixture passes the gate, with each scan's m.1 line" pass "$OK_GATE" \
  "(tools/prism/bandit.toml): Ran 72 rules on 2 files: 0 findings." \
  "(tools/prism/bandit-tools.toml): Ran 71 rules on 1 file: 0 findings." \
  "semgrep-boundaries.yaml): Ran 8 rules on 3 files: 0 findings."
adv "$CFX"
expect "02b ... and the advisory scan (75 rules in the code scope)" pass "$OK_ADV" \
  "(tools/prism/bandit-advisory.toml): Ran 75 rules on 2 files: 0 findings." \
  "(tools/prism/bandit-tools.toml): Ran 71 rules on 1 file: 0 findings."
group_end 02

# --- 03 bandit by scope (D2) --------------------------------------------------
n=0
for spec in "B602|subprocess.run(cmd, shell=True)|import subprocess" "B605|os.system(cmd)|import os" "$SHELL_RULE|subprocess.run([\"sh\", \"-c\", cmd])|import subprocess"; do
  rule="${spec%%|*}"; rest="${spec#*|}"; call="${rest%%|*}"; imp="${rest#*|}"
  for where in src/pkg tests/pkg tools/prism; do
    n=$((n + 1))
    F="$(fixture "s$n")"
    put "$F/$where/planted_$n.py" "$imp" "" "" "def run(cmd: str) -> None:" "    $call"
    stage "$F"
    expect "03a-c $call blocks in $where/ ($rule)" block "$FAIL_GATE" "finding: $rule $where/planted_$n.py:5"
  done
done
for where in src/pkg tools/prism tests/pkg; do
  F="$(fixture "assert-${where//\//-}")"
  put "$F/$where/asserts.py" "def check(x: int) -> int:" "    assert x > 0" "    return x"
  stage "$F"
  if [ "$where" = tests/pkg ]; then
    expect "03d assert passes in tests/ (B101 is path-scoped to ./tests/*)" pass "$OK_GATE"
  else
    expect "03d assert (B101) still blocks in $where/" block "$FAIL_GATE" "finding: B101 $where/asserts.py:2"
  fi
done
for where in src/pkg tests/pkg tools/prism; do
  F="$(fixture "url-${where//\//-}")"
  put "$F/$where/fetch.py" "import urllib.request" "" "" "def fetch(url: str) -> None:" "    urllib.request.urlopen(url)"
  stage "$F"
  if [ "$where" = tools/prism ]; then
    expect "03e urlopen passes in tools/prism/ (B310 is path-scoped to bandit-tools.toml dirs)" pass "$OK_GATE"
  else
    expect "03e urlopen (B310) still blocks in $where/" block "$FAIL_GATE" "finding: B310 $where/fetch.py:5"
  fi
done
for spec in "B311|import random|    return int(random.random() * 10)" "B307|import builtins|    return int(eval(s))" "B324|import hashlib|    return len(hashlib.md5(s.encode()).hexdigest())"; do
  rule="${spec%%|*}"; rest="${spec#*|}"; imp="${rest%%|*}"; body="${rest#*|}"
  F="$(fixture "sev-$rule")"
  put "$F/src/pkg/sev.py" "$imp" "" "" "def f(s: str) -> int:" "$body"
  stage "$F"
  expect "03f no severity or confidence threshold: $rule blocks" block "$FAIL_GATE" "finding: $rule src/pkg/sev.py:5"
done
F="$(fixture excl)"
put "$F/src/pkg/CVS_tools.py" "import subprocess" "" "" "def run(cmd: str) -> None:" "    subprocess.run(cmd, shell=True)"
stage "$F"
expect "03g a file whose path holds a default-exclude name (CVS) is scanned and blocks (-x '' clears bandit's substring excludes)" block "$FAIL_GATE" "finding: B602 src/pkg/CVS_tools.py:5"
bare_bandit "$F" "$TMP/b03g.json" -- -c tools/prism/bandit.toml -- src/pkg/CVS_tools.py
[ "$(count "$TMP/b03g.json" bandit-files)" = 0 ] && [ "$(count "$TMP/b03g.json" results)" = 0 ] && [ "$RC" -eq 0 ]
check "03h companion: bare bandit with the stage's -c config but without -x '' drops that explicit file (0 files, exit 0)" $?
group_end 03

# --- 04 semgrep rules --------------------------------------------------------
F="$(fixture rules)"
cat >"$F/src/pkg/shells.py" <<'PYF'
import asyncio
import os
import pty
import subprocess


def f(c: str, loop: asyncio.AbstractEventLoop) -> None:
    subprocess.run(["sh", "-e", "-c", c])
    subprocess.run(["sh", "-c", "--", c])
    subprocess.run(["/usr/local/bin/bash", "-c", c])
    subprocess.run(["/usr/bin/env", "sh", "-c", c])
    argv = ["bash", "-c", c]
    subprocess.run(argv)
    subprocess.run(c, **{"shell": True})
    opts = {"check": True}
    subprocess.run(["ls"], **opts)
    loop.subprocess_shell(asyncio.SubprocessProtocol, c)
    os.execl("/bin/sh", "sh", "-c", c)
    os.spawnv(os.P_WAIT, "/bin/sh", ["sh", "-c", c])
    pty.spawn(["sh", "-c", c])
    subprocess.run(["sh", "-c", "ls -l"])
    subprocess.run(["ls", "-c", c])
    subprocess.run(["sh", "script.sh", c])
    subprocess.run(["grep", "-c", "sh", c])
    subprocess.run(["git", "status"], check=True)
PYF
cat >"$F/src/pkg/tls.py" <<'PYF'
import ssl


def f() -> None:
    ctx = ssl.create_default_context()
    ctx.check_hostname = False
    ctx.verify_mode = ssl.CERT_NONE
    ssl._create_default_https_context = ssl._create_unverified_context
    safe = ssl.create_default_context()
    safe.load_default_certs()
PYF
cat >"$F/src/pkg/yamls.py" <<'PYF'
import yaml


def f(s: str) -> None:
    yaml.unsafe_load(s)
    yaml.unsafe_load_all(s)
    yaml.safe_load(s)
PYF
cat >"$F/src/pkg/dyn.py" <<'PYF'
import importlib
import importlib.machinery
import importlib.util
import runpy
import site
import sys
import zipimport


def f(n: str, p: str) -> None:
    importlib.import_module(n)
    __import__(n)
    importlib.util.spec_from_file_location(n, p)
    spec = importlib.util.find_spec(n)
    importlib.util.module_from_spec(spec)
    importlib.machinery.SourceFileLoader(n, p)
    zipimport.zipimporter(p)
    runpy.run_path(p)
    runpy.run_module(n)
    sys.path.insert(0, p)
    sys.path += [p]
    sys.path[:0] = [p]
    sys.meta_path.insert(0, object())
    sys.modules[n] = sys
    site.addsitedir(p)
    importlib.reload(sys)
PYF
cp "$F/src/pkg/dyn.py" "$F/tests/pkg/test_dyn.py"
stage "$F"
need=()
for l in 8 9 10 11 12 14 16 17 18 19 20 21; do need+=("finding: $SHELL_RULE src/pkg/shells.py:$l"); done
expect "04a the shell rule blocks its 12 measured shapes (-e -c, -c --, any dir, env, an argv in a variable, **kwargs, loop.subprocess_shell, os.execl, os.spawnv, pty.spawn, a literal script)" block "$FAIL_GATE" "${need[@]}"
absent "04b ... and passes ls -c, sh script.sh, grep -c sh and git status" "$SHELL_RULE src/pkg/shells.py:13" "$SHELL_RULE src/pkg/shells.py:15" \
  "$SHELL_RULE src/pkg/shells.py:22" "$SHELL_RULE src/pkg/shells.py:23" "$SHELL_RULE src/pkg/shells.py:24" "$SHELL_RULE src/pkg/shells.py:25"
expect "04c the TLS rule blocks check_hostname = False, ssl.CERT_NONE and a monkeypatched default context" block "$FAIL_GATE" \
  "finding: prism-tls-verification-disabled src/pkg/tls.py:6" "finding: prism-tls-verification-disabled src/pkg/tls.py:7" "finding: prism-tls-verification-disabled src/pkg/tls.py:8"
absent "04d ... and passes the default context" "prism-tls-verification-disabled src/pkg/tls.py:5" "prism-tls-verification-disabled src/pkg/tls.py:9" "prism-tls-verification-disabled src/pkg/tls.py:10"
expect "04e the YAML rule blocks unsafe_load and unsafe_load_all" block "$FAIL_GATE" "finding: prism-yaml-unsafe-load src/pkg/yamls.py:5" "finding: prism-yaml-unsafe-load src/pkg/yamls.py:6"
absent "04f ... and passes safe_load" "prism-yaml-unsafe-load src/pkg/yamls.py:7"
need=()
for l in 11 12 13 15 16 17 18 19 20 21 22 23 24 25; do need+=("finding: prism-dynamic-import src/pkg/dyn.py:$l"); done
expect "04g the dynamic-import rule blocks 14 import-system shapes in src/" block "$FAIL_GATE" "${need[@]}"
absent "04h ... passes find_spec and reload, and does not apply to tests/" "prism-dynamic-import src/pkg/dyn.py:14" "prism-dynamic-import src/pkg/dyn.py:26" "prism-dynamic-import tests/"
F="$(fixture modern)"
cat >"$F/src/pkg/modern.py" <<'PYF'
import ssl
import subprocess
from typing import Any

import yaml

type Alias = list[int]


class Box[T]:
    def get[U](self, x: U, c: str) -> U:
        subprocess.run(["sh", "-c", c])
        return x


def m(v: object, d: dict[str, Any], s: str, n: str) -> str:
    match v:
        case {"k": int(x)} if x > 0:
            ssl._create_default_https_context = ssl._create_unverified_context
        case _:
            pass
    try:
        yaml.unsafe_load(s)
    except* ValueError:
        __import__(n)
    return f"{d["k"]}"
PYF
stage "$F"
expect "04i every rule still blocks in a file that uses PEP 695 generics and type, match, except* and PEP 701 f-strings" block "$FAIL_GATE" \
  "finding: $SHELL_RULE src/pkg/modern.py:12" "finding: prism-tls-verification-disabled src/pkg/modern.py:19" \
  "finding: prism-yaml-unsafe-load src/pkg/modern.py:23" "finding: prism-dynamic-import src/pkg/modern.py:25"
cat >"$TMP/v1-rule.yaml" <<'YAMLV1'
rules:
  - id: v1-shell
    languages: [python]
    severity: ERROR
    message: m
    patterns:
      - pattern: subprocess.$FN([$SH, $FLAG, $CMD, ...], ...)
      - metavariable-regex:
          metavariable: $SH
          regex: ^['"](sh|bash)['"]$
      - metavariable-regex:
          metavariable: $FLAG
          regex: ^['"]-c['"]$
YAMLV1
put "$F/src/pkg/plain.py" "import subprocess" "" "" "def f(c: str) -> None:" '    subprocess.run(["sh", "-c", c])'
bare_sg "$F" "$TMP/s04.json" -- scan --experimental --config "$TMP/v1-rule.yaml" --metrics off --disable-version-check --json --quiet -- src/pkg/plain.py src/pkg/modern.py
[ "$(count "$TMP/s04.json" results)" = 1 ] && [ "$RC" -eq 0 ]
check "04j companion: the same shell check written with metavariable-regex finds the plain file and silently nothing in the modern one" $?

# The shape rules (ADR-0019): each blocks a planted violation and passes a clean twin.
ROOT_RULE="prism-public-surface-undeclared"
NAME_RULE="prism-module-name-invalid"
MOCK_RULE="prism-unspecced-mock"
F="$(fixture rootbad)"
put "$F/src/rdoc/__init__.py" '"""Docstring only."""'
put "$F/src/rbind/__init__.py" "x = 1"
put "$F/src/rment/__init__.py" '"""Only mentions __all__ = [] here."""'
put "$F/src/raug/__init__.py" '__all__ += ["a"]'
put "$F/src/rglob/__init__.py" 'globals()["__all__"] = []'
put "$F/src/rdef/__init__.py" "def f():" "    __all__ = []"
put "$F/src/rdefa/__init__.py" "def f() -> None:" "    __all__ = []"
put "$F/src/rasync/__init__.py" "async def f():" "    __all__ = []"
put "$F/src/rclass/__init__.py" "class C:" "    __all__ = []"
put "$F/src/rif/__init__.py" "import sys" "" "if sys.platform:" "    __all__ = []"
put "$F/src/relse/__init__.py" "import sys" "" "if sys.platform:" "    pass" "else:" "    __all__ = []"
put "$F/src/rtry/__init__.py" "try:" "    __all__ = []" "except ValueError:" "    pass"
put "$F/src/rwith/__init__.py" 'with open("x") as h:' "    __all__ = []"
put "$F/src/rfor/__init__.py" "for i in []:" "    __all__ = []"
put "$F/src/rwhile/__init__.py" "while False:" "    __all__ = []"
put "$F/src/rmatch/__init__.py" "import sys" "" "match sys.platform:" "    case _:" "        __all__ = []"
put "$F/src/rboth/__init__.py" "__all__: list[str] = []" "" "" "def f() -> None:" '    __all__ = ["nested"]'
put "$F/src/rbare/__init__.py" "__all__: list[str]"
put "$F/src/rannd/__init__.py" "def f():" "    __all__: list[str] = []"
put "$F/src/rannc/__init__.py" "class C:" "    __all__: list[str] = []"
put "$F/src/rannif/__init__.py" "import sys" "" "if sys.platform:" "    __all__: list[str] = []"
stage "$F"
need=()
for m in rdoc rbind rment raug rglob rdef rdefa rasync rclass rif relse rtry rwith rfor rwhile rmatch rboth rbare rannd rannc rannif; do need+=("finding: $ROOT_RULE src/$m/__init__.py:"); done
expect "04k the root rule blocks a docstring or binding with no __all__, __all__ only in a docstring, only augmented, only through globals(), only annotated with no value, or nested (plain or annotated) in def, async def, class, if, else, try, with, for, while or match" block "$FAIL_GATE" "${need[@]}"
F="$(fixture rootok)"
put "$F/src/olist/__init__.py" '"""Ok."""' "" '__all__ = ["a"]' "a = 1" "" "" "def f() -> None:" "    x = 1" "    del x"
put "$F/src/oann/__init__.py" "__all__: list[str] = []"
put "$F/src/ostr/__init__.py" '__all__: "list[str]" = []'
put "$F/src/otup/__init__.py" '__all__ = ("a",)' "a = 1"
put "$F/src/otc/__init__.py" "from typing import TYPE_CHECKING" "" "if TYPE_CHECKING:" "    import os" "" "__all__: list[str] = []"
put "$F/src/oaug/__init__.py" '__all__ = ["a"]' "a = 1" "b = 2" "if a:" '    __all__ += ["b"]'
put "$F/src/omod/__init__.py" "type X = int" "" "" "def f[T](a: T) -> T:" "    match a:" "        case _:" "            return a" "" "" '__all__ = ["f"]'
put "$F/src/olist/sub/__init__.py" "y = 1"
put "$F/src/olist/plain.py" "z = 1"
put "$F/src/__init__.py" "z = 1"
put "$F/tests/pkg/__init__.py" "z = 1"
stage "$F"
expect "04l clean twin: a list, annotated or tuple __all__, one after an if TYPE_CHECKING block, one with a conditional +=, one in modern syntax, a subpackage root, a non-root file, src/__init__.py and tests/**/__init__.py all pass" pass "$OK_GATE"
F="$(fixture rootlimit)"
mkdir -p "$F/src/empty"
: >"$F/src/empty/__init__.py"
put "$F/src/comment/__init__.py" "# only a comment"
put "$F/src/passonly/__init__.py" "pass"
stage "$F"
expect "04m known limit, pinned: an empty, comment-only or pass-only root binds no name and is not flagged" pass "$OK_GATE"
put "$F/src/comment/__init__.py" "# only a comment" "x = 1"
stage "$F"
expect "04m companion: one binding in that comment-only root blocks" block "$FAIL_GATE" "finding: $ROOT_RULE src/comment/__init__.py:2"
F="$(fixture rootcopy)"
put "$F/src/rif/__init__.py" "import sys" "" "if sys.platform:" "    __all__ = []"
put "$F/src/rdef/__init__.py" "def f():" "    __all__ = []"
put "$F/src/rbind/__init__.py" "x = 1"
put "$F/src/rann/__init__.py" "__all__: list[str] = []"
put "$F/src/rannd/__init__.py" "def f():" "    __all__: list[str] = []"
"$PY" -I - "$ROOT/tools/prism/semgrep-boundaries.yaml" "$TMP" "$ROOT_RULE" <<'PYCOPY'
import re, sys
path, tmp, rule = sys.argv[1:]
text = open(path, encoding="utf-8").read()
block = re.search(rf"^  - id: {rule}\n.*?(?=^  - id: |\Z)", text, re.M | re.S).group(0)
option = "    options:\n      go_deeper_stmt: false\n"
arm = block[block.index("      - patterns:\n          - pattern-either:\n              - pattern: __all__ = ..."):]
guard1 = "          - pattern-not-inside: |\n              ...\n              __all__: $T = ...\n              ...\n"
guard2 = "              - pattern: |\n                  __all__: $T = ...\n"
assert option in block and arm and guard1 in block and guard2 in block
open(f"{tmp}/root-no-guards.yaml", "w", encoding="utf-8").write("rules:\n" + block.replace(guard1, "").replace(guard2, ""))
open(f"{tmp}/root-no-option.yaml", "w", encoding="utf-8").write("rules:\n" + block.replace(option, ""))
open(f"{tmp}/root-no-arm.yaml", "w", encoding="utf-8").write("rules:\n" + block.replace(arm, ""))
PYCOPY
bare_sg "$F" "$TMP/s04n1.json" -- scan --experimental --config "$TMP/root-no-option.yaml" --metrics off --disable-version-check --project-root . --json --quiet -- src/rif/__init__.py src/rbind/__init__.py
[ "$(count "$TMP/s04n1.json" results-in:src/rif/__init__.py)" = 0 ] && [ "$(count "$TMP/s04n1.json" results-in:src/rbind/__init__.py)" != 0 ]
check "04n companion: without go_deeper_stmt: false the root rule misses __all__ nested in an if, and still finds a plain binding" $?
bare_sg "$F" "$TMP/s04n2.json" -- scan --experimental --config "$TMP/root-no-arm.yaml" --metrics off --disable-version-check --project-root . --json --quiet -- src/rdef/__init__.py src/rbind/__init__.py
[ "$(count "$TMP/s04n2.json" results-in:src/rdef/__init__.py)" = 0 ] && [ "$(count "$TMP/s04n2.json" results-in:src/rbind/__init__.py)" != 0 ]
check "04n companion: without its second arm the root rule misses __all__ nested in a def, and still finds a plain binding" $?
bare_sg "$F" "$TMP/s04n3.json" -- scan --experimental --config "$TMP/root-no-guards.yaml" --metrics off --disable-version-check --project-root . --json --quiet -- src/rann/__init__.py src/rannd/__init__.py
[ "$(count "$TMP/s04n3.json" results-in:src/rann/__init__.py)" = 0 ] && [ "$(count "$TMP/s04n3.json" results-in:src/rannd/__init__.py)" != 0 ]
check "04n companion: the annotated patterns are guards on this semgrep, not load-bearing: a copy without them still passes an annotated __all__ and still blocks a nested one, because __all__ = ... matches both" $?
F="$(fixture namebad)"
put "$F/src/Upper/code.py" "x = 1"
put "$F/src/foo-bar/code.py" "x = 1"
put "$F/src/a.b/code.py" "x = 1"
put "$F/src/1abc/code.py" "x = 1"
stage "$F"
expect "04o the name rule blocks an uppercase letter, a hyphen, a dot and a leading digit in a module directory" block "$FAIL_GATE" \
  "finding: $NAME_RULE src/Upper/code.py:1" "finding: $NAME_RULE src/foo-bar/code.py:1" "finding: $NAME_RULE src/a.b/code.py:1" "finding: $NAME_RULE src/1abc/code.py:1"
F="$(fixture nameok)"
put "$F/src/ok_name/__init__.py" "__all__: list[str] = []"
put "$F/src/ok2/code.py" "x = 1"
put "$F/src/ok2/Sub/code.py" "x = 1"
put "$F/src/ok2/sub-x/code.py" "x = 1"
put "$F/src/ok2/a.b/code.py" "x = 1"
put "$F/tests/Upper/test_x.py" "x = 1"
stage "$F"
expect "04p clean twin: lowercase names with an underscore or digit, subdirectories of a good module and tests/Upper pass" pass "$OK_GATE"
F="$(fixture mockbad)"
cat >"$F/tests/pkg/test_mocks.py" <<'PYF'
from unittest import mock
from unittest.mock import MagicMock as MM, patch as pp
import unittest
import unittest.mock
import unittest.mock as um
kw = {}
b01 = mock.Mock()
b02 = mock.MagicMock(name="x")
b03 = mock.AsyncMock()
b04 = mock.NonCallableMock()
b05 = mock.NonCallableMagicMock()
b06 = MM()
b07 = um.Mock(return_value=1)
b08 = unittest.mock.Mock()
b09 = mock.Mock(**kw)
b10 = mock.MagicMock(**kw)
b10a = mock.AsyncMock(**kw)
b10b = mock.NonCallableMock(**kw)
b10c = mock.NonCallableMagicMock(**kw)
b10d = mock.MagicMock(name="x", **kw)
b11 = mock.patch("a.b")
b12 = pp("a.b")
b13 = um.patch(target="a.b")
b14 = mock.patch.object(object, "x")
b15 = um.patch.object(target=object, attribute="x")
def fn():
    with mock.patch("a.b") as m:
        return m
@mock.patch("a.b")
def test_deco(m): ...
@mock.patch.object(object, "x")
def test_deco2(m): ...
PYF
stage "$F"
need=()
for l in 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25 27 29 31; do need+=("finding: $MOCK_RULE tests/pkg/test_mocks.py:$l"); done
expect "04q the mock rule blocks all five mock classes with no spec, a ** expansion, and patch and patch.object as a call, in a with and as a decorator, in every import spelling" block "$FAIL_GATE" "${need[@]}"
F="$(fixture mockok)"
cat >"$F/tests/pkg/test_mocks.py" <<'PYF'
from unittest import mock
import unittest.mock as um
g01 = mock.Mock(spec=object)
g02 = mock.MagicMock(spec_set=object)
g03 = mock.Mock(object)
g04 = mock.create_autospec(object)
g05 = um.MagicMock(spec=object, name="x")
g06 = mock.patch("a.b", autospec=True)
g07 = mock.patch("a.b", new=1)
g08 = mock.patch("a.b", 1)
g09 = mock.patch("a.b", spec=object)
g10 = mock.patch("a.b", spec_set=object)
g11 = mock.patch("a.b", new_callable=object)
g12 = mock.patch.object(object, "x", autospec=True)
g13 = mock.patch.object(object, "x", new=1)
g14 = mock.patch.object(object, "x", 1)
g15 = mock.patch.object(object, "x", new_callable=object)
g15a = mock.patch.object(object, "x", spec=object)
g15b = mock.patch.object(object, "x", spec_set=object)
g15c = mock.AsyncMock(spec=object)
g15d = mock.NonCallableMock(spec_set=object)
g15e = mock.NonCallableMagicMock(object)
g16 = mock.mock_open()
g17 = mock.PropertyMock()
g18 = mock.patch.dict("os.environ", {})
@mock.patch("a.b", autospec=True)
def test_deco_ok(m): ...
PYF
stage "$F"
expect "04r clean twin: spec=, spec_set=, a positional spec, create_autospec, autospec=True, new=, a positional new, new_callable=, mock_open, PropertyMock and patch.dict pass" pass "$OK_GATE"
F="$(fixture mockscope)"
put "$F/src/pkg/helper.py" "from unittest.mock import MagicMock" "" "m = MagicMock()"
put "$F/tools/prism/helper.py" "from unittest.mock import MagicMock" "" "m = MagicMock()"
stage "$F"
expect "04s the mock rule does not apply outside tests/" pass "$OK_GATE"
F="$(fixture modernshape)"
put "$F/src/mroot/__init__.py" "type X = int" "" "" "def f[T](a: T) -> T:" "    match a:" "        case _:" "            return a"
put "$F/src/Mname/code.py" "type X = int" "" "" "def f[T](a: T) -> T:" "    match a:" "        case _:" "            return a"
put "$F/tests/pkg/test_modern.py" "from unittest.mock import MagicMock" "" "type X = int" "" "" "def f[T](a: T) -> object:" "    match a:" "        case _:" "            return MagicMock()"
stage "$F"
expect "04t each shape rule still blocks in a file that uses PEP 695 generics and type, and match" block "$FAIL_GATE" \
  "finding: $ROOT_RULE src/mroot/__init__.py:" "finding: $NAME_RULE src/Mname/code.py:" "finding: $MOCK_RULE tests/pkg/test_modern.py:9"
# ADR-0056 D1: an agent starts only through guarded_popen.
SPAWN_RULE="prism-unguarded-agent-spawn"
F="$(fixture spawnbad)"
put "$F/tools/prism/agent-run.py" "import subprocess" "" "" "def spawn(argv: list[str]) -> None:" "    subprocess.Popen(argv)" "" "" "def other() -> None:" '    p = subprocess.Popen(["true"])' "    p.wait()"
stage "$F"
expect "04u a bare subprocess.Popen in agent-run.py, outside guarded_popen and the allow-listed sites, blocks (ADR-0056)" block "$FAIL_GATE" \
  "finding: $SPAWN_RULE tools/prism/agent-run.py:5" "finding: $SPAWN_RULE tools/prism/agent-run.py:9"
F="$(fixture spawnok)"
put "$F/tools/prism/agent-run.py" "import subprocess" "" "" "def guarded_popen(argv: list[str]) -> subprocess.Popen[bytes]:" "    return subprocess.Popen(argv)" "" "" "def capture(argv: list[str]) -> None:" "    subprocess.Popen(argv).wait()" "" "" \
  "def run_logged(argv: list[str]) -> None:" "    subprocess.Popen(argv).wait()" "" "" "def launch_supervisor(argv: list[str]) -> None:" "    subprocess.Popen(argv).wait()"
put "$F/tools/prism/other.py" "import subprocess" "" '_ = subprocess.Popen(["true"]).wait()'
stage "$F"
expect "04v clean twin: Popen inside guarded_popen, capture, run_logged or launch_supervisor, or in another file, passes" pass "$OK_GATE"
group_end 04

# --- 05 advisory (D2 d) ------------------------------------------------------
F="$(fixture adv)"
put "$F/src/pkg/sub.py" "import subprocess" "" "" "def status() -> None:" '    subprocess.run(["git", "status"], check=True)'
stage "$F"
expect "05a subprocess inventory (git status) passes the gate" pass "$OK_GATE"
adv "$F"
expect "05b make security reports B404, B603 and B607 at their file:line and exits 0" pass "$OK_ADV" \
  "finding: B404 src/pkg/sub.py:1" "finding: B603 src/pkg/sub.py:5" "finding: B607 src/pkg/sub.py:5" "3 advisory findings (listed above)"
put "$F/src/pkg/shell.py" "import subprocess" "" "" "def run(cmd: str) -> None:" "    subprocess.run(cmd, shell=True)"
adv "$F"
expect "05c a gate-blocking finding (B602) is reported by make security with exit 0" pass "$OK_ADV" "finding: B602 src/pkg/shell.py:5"
venv_dir "$F"
rm -f "$F/.venv/bin/semgrep"
adv "$F"
expect "05d make security still fails when the scan cannot run (no semgrep)" block "security: FAIL - .venv/bin/semgrep not found"
group_end 05

# --- 06 inert in-file and ignore-file channels -------------------------------
F="$(fixture nosec)"
put "$F/src/pkg/n.py" "import subprocess" "" "" "def run(cmd: str) -> None:" "    subprocess.run(cmd, shell=True)  # nosec" "    subprocess.run(cmd, shell=True)  # nosec B602"
stage "$F"
expect "06a # nosec and # nosec B602 are inert (--ignore-nosec)" block "$FAIL_GATE" "finding: B602 src/pkg/n.py:5" "finding: B602 src/pkg/n.py:6"
bare_bandit "$F" "$TMP/b06a.json" -- -- src/pkg/n.py
[ "$(count "$TMP/b06a.json" results:B602)" = 0 ]
check "06b companion: bare bandit honors both: no B602" $?
F="$(fixture dotbandit)"
put "$F/src/pkg/x.py" "import subprocess" "" "" "def run(cmd: str) -> None:" "    subprocess.run(cmd, shell=True)"
put "$F/src/.bandit" "[bandit]" "skips: B602,B101" "exclude: src"
stage "$F"
expect "06c a planted .bandit (skips, exclude) is inert: files are explicit targets" block "$FAIL_GATE" "finding: B602 src/pkg/x.py:5"
bare_bandit "$F" "$TMP/b06c.json" -- -r src tests
[ "$(count "$TMP/b06c.json" results)" = 0 ] && [ "$RC" -eq 0 ]
check "06d companion: bare bandit -r src tests honors the .bandit and passes" $?
F="$(fixture nosem)"
put "$F/src/pkg/s.py" "import subprocess" "" "" "def run(c: str) -> None:" \
  '    subprocess.run(["sh", "-c", c])  # nosemgrep' '    subprocess.run(["sh", "-c", c])  # nosem' \
  "    subprocess.run([\"sh\", \"-c\", c])  # nosemgrep: $SHELL_RULE" '    subprocess.run(["sh", "-c", c])  # NOSEMGREP' \
  "    # nosemgrep" '    subprocess.run(["sh", "-c", c])'
stage "$F"
expect "06e the five nosemgrep forms are inert (--disable-nosem)" block "$FAIL_GATE" "finding: $SHELL_RULE src/pkg/s.py:5" \
  "finding: $SHELL_RULE src/pkg/s.py:6" "finding: $SHELL_RULE src/pkg/s.py:7" "finding: $SHELL_RULE src/pkg/s.py:8" "finding: $SHELL_RULE src/pkg/s.py:10"
bare_sg "$F" "$TMP/s06e.json" -- scan --experimental --config "$ROOT/tools/prism/semgrep-security.yaml" --metrics off --disable-version-check --json --quiet -- src/pkg/s.py
[ "$(count "$TMP/s06e.json" results)" = 0 ] && [ "$RC" -eq 0 ]
check "06f companion: bare semgrep honors all five and passes" $?
F="$(fixture semgrepignore)"
put "$F/src/pkg/s.py" "import subprocess" "" "" "def run(c: str) -> None:" '    subprocess.run(["sh", "-c", c])'
put "$F/.semgrepignore" "*.py"
put "$F/src/.semgrepignore" "*"
stage "$F"
expect "06g root and nested .semgrepignore files are inert: files are explicit targets" block "$FAIL_GATE" "finding: $SHELL_RULE src/pkg/s.py:5"
bare_sg "$F" "$TMP/s06g.json" -- scan --experimental --config "$ROOT/tools/prism/semgrep-security.yaml" --metrics off --disable-version-check --json --quiet src tests
[ "$(count "$TMP/s06g.json" results)" = 0 ] && [ "$RC" -eq 0 ]
check "06h companion: bare semgrep with directory targets honors them and passes" $?
F="$(fixture builtin-ignore)"
put "$F/tests/pkg/test_s.py" "import subprocess" "" "" "def test_run(c: str) -> None:" '    subprocess.run(["sh", "-c", c])'
stage "$F"
expect "06i a finding in tests/ blocks (semgrep's built-in ignore list never applies)" block "$FAIL_GATE" "finding: $SHELL_RULE tests/pkg/test_s.py:5"
bare_sg "$F" "$TMP/s06i.json" -- scan --experimental --config "$ROOT/tools/prism/semgrep-security.yaml" --metrics off --disable-version-check --json --quiet src tests
[ "$(count "$TMP/s06i.json" results)" = 0 ] && [ "$RC" -eq 0 ]
check "06j companion: bare semgrep with directory targets silently skips tests/ and passes" $?
F="$(fixture nosemshape)"
put "$F/src/nr1/__init__.py" "x = 1  # nosemgrep"
put "$F/src/nr2/__init__.py" "x = 1  # nosem"
put "$F/src/nr3/__init__.py" "x = 1  # nosemgrep: $ROOT_RULE"
put "$F/src/nr4/__init__.py" "x = 1  # NOSEMGREP"
put "$F/src/nr5/__init__.py" "# nosemgrep" "x = 1"
put "$F/src/Nn1/code.py" "x = 1  # nosemgrep"
put "$F/src/Nn2/code.py" "x = 1  # nosem"
put "$F/src/Nn3/code.py" "x = 1  # nosemgrep: $NAME_RULE"
put "$F/src/Nn4/code.py" "x = 1  # NOSEMGREP"
put "$F/src/Nn5/code.py" "# nosemgrep" "x = 1"
put "$F/tests/pkg/test_n.py" "from unittest.mock import MagicMock" "" "a = MagicMock()  # nosemgrep" "b = MagicMock()  # nosem" \
  "c = MagicMock()  # nosemgrep: $MOCK_RULE" "d = MagicMock()  # NOSEMGREP" "# nosemgrep" "e = MagicMock()"
stage "$F"
expect "06x1 the five nosemgrep forms are inert on the root rule" block "$FAIL_GATE" "finding: $ROOT_RULE src/nr1/__init__.py:1" \
  "finding: $ROOT_RULE src/nr2/__init__.py:1" "finding: $ROOT_RULE src/nr3/__init__.py:1" "finding: $ROOT_RULE src/nr4/__init__.py:1" "finding: $ROOT_RULE src/nr5/__init__.py:2"
expect "06x2 the five nosemgrep forms are inert on the name rule" block "$FAIL_GATE" "finding: $NAME_RULE src/Nn1/code.py:1" \
  "finding: $NAME_RULE src/Nn2/code.py:1" "finding: $NAME_RULE src/Nn3/code.py:1" "finding: $NAME_RULE src/Nn4/code.py:1" "finding: $NAME_RULE src/Nn5/code.py:2"
expect "06x3 the five nosemgrep forms are inert on the mock rule" block "$FAIL_GATE" "finding: $MOCK_RULE tests/pkg/test_n.py:3" \
  "finding: $MOCK_RULE tests/pkg/test_n.py:4" "finding: $MOCK_RULE tests/pkg/test_n.py:5" "finding: $MOCK_RULE tests/pkg/test_n.py:6" "finding: $MOCK_RULE tests/pkg/test_n.py:8"
mapfile -t targets < <(cd "$F" && find src tests -name '*.py' | LC_ALL=C sort)
bare_sg "$F" "$TMP/s06x.json" -- scan --experimental --config "$ROOT/tools/prism/semgrep-boundaries.yaml" --metrics off --disable-version-check --project-root . --json --quiet -- "${targets[@]}"
[ "$(count "$TMP/s06x.json" results)" = 0 ] && [ "$RC" -eq 0 ]
check "06x4 companion: bare semgrep honors all five on all three rules and passes" $?
group_end 06

# --- 07 environment and make --------------------------------------------------
F="$(fixture baseline)"
put "$F/src/pkg/s.py" "import subprocess" "" "" "def run(c: str) -> None:" '    subprocess.run(["sh", "-c", c])'
g "$F" add -A
g "$F" commit -q -m planted
stage "$F" SEMGREP_BASELINE_COMMIT=HEAD SEMGREP_RULES="$TMP/v1-rule.yaml"
expect "07a SEMGREP_BASELINE_COMMIT=HEAD and SEMGREP_RULES are inert" block "$FAIL_GATE" "finding: $SHELL_RULE src/pkg/s.py:5"
bare_sg "$F" "$TMP/s07a.json" SEMGREP_BASELINE_COMMIT=HEAD -- scan --experimental --config "$ROOT/tools/prism/semgrep-security.yaml" --metrics off --disable-version-check --json --quiet -- src/pkg/s.py
[ "$(count "$TMP/s07a.json" results)" = 0 ] && [ "$RC" -eq 0 ]
check "07b companion: bare semgrep with SEMGREP_BASELINE_COMMIT=HEAD hides the committed finding" $?
put "$TMP/empty-scope.yaml" "rules:" "  - id: nothing" "    languages: [python]" "    severity: ERROR" "    message: m" "    paths:" "      include:" '        - "nowhere/"' "    pattern: foo()"
bare_sg "$F" "$TMP/s07c.json" SEMGREP_RULES="$TMP/empty-scope.yaml" -- scan --experimental --metrics off --disable-version-check --json --quiet -- src/pkg/s.py
[ "$(count "$TMP/s07c.json" results)" = 0 ] && [ "$RC" -eq 0 ]
check "07c companion: bare semgrep without --config takes SEMGREP_RULES and passes" $?
F="$(fixture record)"
venv_dir "$F"
LOG="$TMP/record.log"
for tool in bandit semgrep; do
  real="$BANDIT"
  [ "$tool" = semgrep ] && real="$SEMGREP"
  rm -f "$F/.venv/bin/$tool"
  cat >"$F/.venv/bin/$tool" <<PYREC
#!$PY -I
import json, os, sys
if sys.argv[1:2] in (["-q"], ["scan"]):
    with open("$LOG", "a", encoding="utf-8") as handle:
        dirs = [os.environ.get(k, "") for k in ("HOME", "XDG_CACHE_HOME", "TMPDIR")]
        handle.write(json.dumps({"tool": "$tool", "argv": sys.argv[1:], "env": sorted(os.environ), "dirs": dirs}) + "\n")
os.execv("$real", ["$real", *sys.argv[1:]])
PYREC
  chmod +x "$F/.venv/bin/$tool"
done
stage "$F" SEMGREP_APP_TOKEN=fake SEMGREP_SEND_METRICS=on BANDIT_CONFIG=x PYTHONPATH="$TMP/nowhere" PYTHONWARNINGS=error \
  HTTPS_PROXY=http://127.0.0.1:9 https_proxy=http://127.0.0.1:9 REQUESTS_CA_BUNDLE=/dev/null SSL_CERT_FILE=/dev/null CURL_CA_BUNDLE=/dev/null
expect "07d a clean run passes with a polluted caller environment" pass "$OK_GATE"
record_check() { # record_check <dir prefix>: sets RECORD to OK or the problems
  RECORD="$("$PY" -I - "$LOG" "$1" <<'PYCHK'
import json, sys
log, prefix = sys.argv[1:3]
want_env = ["HOME", "LANG", "LC_ALL", "NO_COLOR", "PATH", "PYTHONDONTWRITEBYTECODE", "PYTHONNOUSERSITE", "TMPDIR", "XDG_CACHE_HOME"]
scan_bandit = ["-q", "-f", "json", "-o", None, "-x", "", "--ignore-nosec", "--severity-level", "all", "--confidence-level", "all", "-c", None, "--"]
scan_semgrep = ["scan", "--experimental", "--config", "tools/prism/semgrep-security.yaml", "--config", "tools/prism/semgrep-boundaries.yaml",
                "--metrics", "off", "--disable-version-check", "--disable-nosem", "--no-rewrite-rule-ids", "--project-root", ".",
                "--no-git-ignore", "--max-target-bytes", "0", "--timeout", "5", "--timeout-threshold", "3", "--strict", "--error",
                "--time", "--json", "--quiet", "--"]
bad = []
seen = {"bandit": 0, "semgrep": 0}
for line in open(log, encoding="utf-8"):
    rec = json.loads(line)
    tool, argv = rec["tool"], rec["argv"]
    seen[tool] += 1
    if rec["env"] != sorted(want_env):
        bad.append(f"{tool} env {rec['env']}")
    if not all(v.startswith(prefix) for v in rec["dirs"]):
        bad.append(f"{tool} dirs {rec['dirs']}")
    if tool == "bandit":
        head = argv[: len(scan_bandit)]
        if len(head) != len(scan_bandit) or any(w is not None and w != h for w, h in zip(scan_bandit, head)):
            bad.append(f"bandit argv {argv}")
    elif argv[: len(scan_semgrep)] != scan_semgrep:
        bad.append(f"semgrep argv {argv}")
if seen != {"bandit": 2, "semgrep": 1}:
    bad.append(f"scans seen {seen}")
print("OK" if not bad else "\n".join(bad))
PYCHK
)"
}
record_check "$STAGE_TMP/prism-security."
[ "$RECORD" = OK ]
check "07e recording wrappers: both scanners get exactly the fixed argv and an environment of exactly 9 variables (no SEMGREP_*, BANDIT_*, PYTHONPATH, PYTHONWARNINGS, proxy or CA variable), with HOME, XDG_CACHE_HOME and TMPDIR inside the stage's temp dir${RECORD:+ ($RECORD)}" $?
: >"$LOG"
DIRECT="$TMP/direct"
mkdir -p "$DIRECT/home" "$DIRECT/tmp"
OUT="$(cd "$F" && env SEMGREP_APP_TOKEN=fake SEMGREP_SEND_METRICS=on SEMGREP_RULES="$TMP/v1-rule.yaml" BANDIT_CONFIG=x PYTHONPATH="$TMP/nowhere" \
  HTTPS_PROXY=http://127.0.0.1:9 REQUESTS_CA_BUNDLE=/dev/null SSL_CERT_FILE=/dev/null HOME="$CALLER_HOME" \
  "$PY" -I -B tools/prism/security-check.py gate "$DIRECT" "$(command -v git)" .venv/bin/bandit .venv/bin/semgrep "$BPIN" "$SPIN" 2>&1)"
RC=$?
record_check "$DIRECT/"
[ "$RC" -eq 0 ] && [ "$RECORD" = OK ]
check "07o the checker's own scrub, with no Makefile env -i in front: run directly in a polluted environment, it still gives each scanner exactly the 9 variables and the fixed argv (exit $RC)${RECORD:+ ($RECORD)}" $?
FAKE="$TMP/fakepkg"
mkdir -p "$FAKE/bandit/cli" "$FAKE/semgrep/console_scripts"
: >"$FAKE/bandit/__init__.py"; : >"$FAKE/bandit/cli/__init__.py"; : >"$FAKE/semgrep/__init__.py"; : >"$FAKE/semgrep/console_scripts/__init__.py"
put "$FAKE/bandit/cli/main.py" "def main() -> int:" "    print('bandit $BPIN')" "    return 0"
put "$FAKE/semgrep/console_scripts/entrypoint.py" "def main() -> int:" "    print('$SPIN')" "    return 0"
F="$(fixture pythonpath)"
put "$F/src/pkg/x.py" "import subprocess" "" "" "def run(cmd: str) -> None:" "    subprocess.run(cmd, shell=True)"
stage "$F" PYTHONPATH="$FAKE"
expect "07f fake bandit and semgrep packages on PYTHONPATH are inert" block "$FAIL_GATE" "finding: B602 src/pkg/x.py:5"
OUT="$(env -i PATH=/usr/bin:/bin HOME="$BH" PYTHONPATH="$FAKE" PYTHONDONTWRITEBYTECODE=1 "$BANDIT" --version 2>&1; sealed "$F" env -i PATH=/usr/bin:/bin HOME="$BH" TMPDIR="$BT" PYTHONPATH="$FAKE" "$SEMGREP" --version --experimental 2>&1)"
[ "$OUT" = "$(printf 'bandit %s\n%s' "$BPIN" "$SPIN")" ]
check "07g companion: the bare launchers import the fakes, which forge the pinned versions" $?
POISON="$TMP/poison-home"
mkdir -p "$POISON"
(cd "$F" && env -i PATH=/usr/bin:/bin HOME="$POISON" LANG=C.UTF-8 PYTHONDONTWRITEBYTECODE=1 "$BANDIT" --version >/dev/null 2>&1)
"$PY" -I - "$POISON/.cache/python-entrypoints" <<'PYPOISON'
import json, os, sys
d = sys.argv[1]
for name in os.listdir(d):
    p = os.path.join(d, name)
    data = json.load(open(p, encoding="utf-8"))
    data["groups"]["bandit.plugins"] = [e for e in data["groups"]["bandit.plugins"] if e[0] != "subprocess_popen_with_shell_equals_true"]
    json.dump(data, open(p, "w", encoding="utf-8"))
PYPOISON
(cd "$F" && env -i PATH=/usr/bin:/bin HOME="$POISON" LANG=C.UTF-8 PYTHONDONTWRITEBYTECODE=1 "$BANDIT" -q -f json -o "$TMP/b07h.json" -- src/pkg/x.py >/dev/null 2>&1)
[ "$(count "$TMP/b07h.json" results:B602)" = 0 ] && [ "$(count "$TMP/b07h.json" results:B404)" = 1 ]
check "07h companion: a poisoned stevedore cache under HOME makes bare bandit drop B602 (B404 still reported)" $?
stage "$F" HOME="$POISON"
expect "07i ... while the stage, with its own HOME and XDG_CACHE_HOME, still blocks it" block "$FAIL_GATE" "finding: B602 src/pkg/x.py:5"
SGENV="$TMP/semgrep-env"
mkdir -p "$SGENV"
F="$(fixture semgrep-files)"
stage "$F" SEMGREP_SETTINGS_FILE="$SGENV/settings.yml" SEMGREP_LOG_FILE="$SGENV/semgrep.log" SEMGREP_VERSION_CACHE_PATH="$SGENV/version"
expect "07j SEMGREP_SETTINGS_FILE, SEMGREP_LOG_FILE and SEMGREP_VERSION_CACHE_PATH are inert" pass "$OK_GATE"
[ -z "$(find "$SGENV" -mindepth 1 -print -quit)" ]
check "07k ... nothing is written at those paths" $?
bare_sg "$F" "$TMP/s07l.json" SEMGREP_SETTINGS_FILE="$SGENV/settings.yml" -- scan --experimental --config "$ROOT/tools/prism/semgrep-security.yaml" --metrics on --json --quiet -- src/pkg/__init__.py
[ -s "$SGENV/settings.yml" ]
check "07l companion: bare semgrep with --metrics on writes the settings file SEMGREP_SETTINGS_FILE names" $?
F="$(fixture makevars)"
put "$F/src/pkg/x.py" "import subprocess" "" "" "def run(cmd: str) -> None:" "    subprocess.run(cmd, shell=True)"
put "$TMP/bin/pass-check.py" "print('security-check: faked')"
printf '#!/bin/sh\necho "bandit %s"\nexit 0\n' "$BPIN" >"$TMP/bin/fakebandit"
chmod +x "$TMP/bin/fakebandit"
ok=0
for args in "SECURITY_CHECK=$TMP/bin/pass-check.py" "SECURITY_SCAN=true" "SHELL=/bin/true" ".SHELLFLAGS=-n" "BANDIT=$TMP/bin/fakebandit" "SECURITY_PYTHON=/bin/true"; do
  OUT="$(cd "$TMP" && env TMPDIR="$STAGE_TMP" HOME="$CALLER_HOME" "$MAKE" -s --no-print-directory -f "$MAKEFILE" -C "$F" security-gate "$args" 2>&1)"
  RC=$?
  if [ "$RC" -eq 0 ] || ! grep -qF "finding: B602 src/pkg/x.py:5" <<<"$OUT"; then ok=1; echo "        not blocked: make security-gate $args"; fi
  OUT="$(cd "$TMP" && env TMPDIR="$STAGE_TMP" HOME="$CALLER_HOME" MAKEFLAGS="$args" "$MAKE" -s --no-print-directory -f "$MAKEFILE" -C "$F" security-gate 2>&1)"
  RC=$?
  if [ "$RC" -eq 0 ] || ! grep -qF "finding: B602 src/pkg/x.py:5" <<<"$OUT"; then ok=1; echo "        not blocked: MAKEFLAGS=$args"; fi
done
OUT="$(cd "$TMP" && env TMPDIR="$STAGE_TMP" HOME="$CALLER_HOME" BANDIT="$TMP/bin/fakebandit" SECURITY_SCAN=true "$MAKE" -e -s --no-print-directory -f "$MAKEFILE" -C "$F" security-gate 2>&1)"
RC=$?
if [ "$RC" -eq 0 ]; then ok=1; echo "        not blocked: make -e with BANDIT and SECURITY_SCAN in the environment"; fi
check "07m command-line, MAKEFLAGS and make -e overrides (the checker, the macro, SHELL, .SHELLFLAGS, BANDIT, the interpreter) are inert" $ok
put "$TMP/companion.mk" "x: MODE := gate" "x:" '	@echo "mode=$(MODE)"'
OUT="$(MAKEFLAGS=MODE=advisory "$MAKE" -s -f "$TMP/companion.mk" x 2>&1)"
[ "$OUT" = "mode=advisory" ]
check "07n companion: without override, MAKEFLAGS flips a target-specific mode" $?
group_end 07

# --- 08 network ----------------------------------------------------------------
F="$(fixture net)"
stage "$F" HTTPS_PROXY=http://127.0.0.1:9 HTTP_PROXY=http://127.0.0.1:9 ALL_PROXY=http://127.0.0.1:9 https_proxy=http://127.0.0.1:9 http_proxy=http://127.0.0.1:9 all_proxy=http://127.0.0.1:9
expect "08a the gate passes with every proxy variable on a closed port" pass "$OK_GATE"
adv "$F" HTTPS_PROXY=http://127.0.0.1:9 HTTP_PROXY=http://127.0.0.1:9 ALL_PROXY=http://127.0.0.1:9
expect "08b ... and so does the advisory scan" pass "$OK_ADV"
for t in security-gate security; do
  (cd "$TMP" && env TMPDIR="$STAGE_TMP" HOME="$CALLER_HOME" strace -f -qq -e trace=connect,sendto,sendmsg -o "$TMP/st/$t.txt" "$MAKE" -s --no-print-directory -f "$MAKEFILE" -C "$F" "$t" >/dev/null 2>&1)
  r=$?
  found="$(inet "$TMP/st/$t.txt")"
  [ "$r" -eq 0 ] && [ -f "$TMP/st/$t.txt" ] && [ "$found" = 0 ]
  check "08c strace: make $t makes no AF_INET or AF_INET6 connect, sendto or sendmsg ($found found, exit $r)" $?
done
OUT="$(cd "$TMP" && bwrap --unshare-net --ro-bind / / --bind "$TMP" "$TMP" --dev /dev --proc /proc env TMPDIR="$STAGE_TMP" HOME="$CALLER_HOME" "$MAKE" -s --no-print-directory -f "$MAKEFILE" -C "$F" security-gate 2>&1)"
RC=$?
expect "08d with no network at all (bwrap --unshare-net) the gate passes" pass "$OK_GATE"
for spec in "--metrics on|" "|SEMGREP_SEND_METRICS=on" "--config p/python|"; do
  flag="${spec%%|*}"; var="${spec#*|}"
  args=(scan --experimental --json --quiet)
  if [ "$flag" = "--config p/python" ]; then args+=(--config p/python); else args+=(--config "$ROOT/tools/prism/semgrep-security.yaml"); fi
  [ "$flag" = "--metrics on" ] && args+=(--metrics on)
  sealed "$F" env -i PATH="$VENV_BIN:/usr/bin:/bin" HOME="$BH" XDG_CACHE_HOME="$BH/.cache" TMPDIR="$BT" LANG=C.UTF-8 $var strace -f -qq -e trace=connect -o "$TMP/st/c.txt" "$SEMGREP" "${args[@]}" -- src/pkg/__init__.py >/dev/null 2>&1
  found="$(inet "$TMP/st/c.txt")"
  [ "$found" -gt 0 ]
  check "08e companion (sealed): bare semgrep with ${flag:-$var} attempts the network ($found inet connects, none reached)" $?
done
for var in "" "SEMGREP_ENABLE_VERSION_CHECK=1"; do
  args=(scan --experimental --config "$ROOT/tools/prism/semgrep-security.yaml" --metrics off --json --quiet)
  [ -z "$var" ] && args+=(--enable-version-check)
  sealed "$F" env -i PATH="$VENV_BIN:/usr/bin:/bin" HOME="$BH" XDG_CACHE_HOME="$BH/.cache" TMPDIR="$BT" LANG=C.UTF-8 $var strace -f -qq -e trace=connect -o "$TMP/st/v.txt" "$SEMGREP" "${args[@]}" -- src/pkg/__init__.py >/dev/null 2>&1
  [ "$(inet "$TMP/st/v.txt")" = 0 ]
  check "08f measured-inert channel: the OCaml engine makes no version-check call even with ${var:---enable-version-check} (the stage passes --disable-version-check anyway)" $?
done
for flags in "" "--project-root . --no-git-ignore"; do
  # shellcheck disable=SC2086
  sealed "$F" env -i PATH="$VENV_BIN:/usr/bin:/bin" HOME="$BH" XDG_CACHE_HOME="$BH/.cache" TMPDIR="$BT" LANG=C.UTF-8 strace -f -qq -e trace=execve -o "$TMP/st/git.txt" "$SEMGREP" scan --experimental --config "$ROOT/tools/prism/semgrep-security.yaml" --metrics off --disable-version-check $flags --json --quiet -- src/pkg/__init__.py >/dev/null 2>&1
  c="$(grep -v ENOENT "$TMP/st/git.txt" | grep -c 'execve("[^"]*/git"')"
  [ "$c" = 0 ]
  check "08g measured-inert channel: with explicit targets, semgrep execs git $c time(s) with ${flags:-its default flags} (the stage's --project-root . --no-git-ignore keep it so)" $?
done
group_end 08

# --- 09 fail-closed ----------------------------------------------------------
F="$(fixture missing)"
venv_dir "$F"
rm -f "$F/.venv/bin/bandit"
stage "$F"
expect "09a no .venv/bin/bandit fails" block "security-gate: FAIL - .venv/bin/bandit not found; install the locked dev tools: make dev"
for v in 1.9.3 ""; do
  printf '#!/bin/sh\n[ -n "%s" ] && echo "bandit %s"\nexit 0\n' "$v" "$v" >"$F/.venv/bin/bandit"
  chmod +x "$F/.venv/bin/bandit"
  stage "$F"
  expect "09b bandit reporting version '$v' fails" block "security-gate: FAIL - .venv/bin/bandit reports version '$v'; the pinned version is $BPIN"
done
rm -f "$F/.venv/bin/bandit"
ln -s "$BANDIT" "$F/.venv/bin/bandit"
rm -f "$F/.venv/bin/semgrep"
stage "$F"
expect "09c no .venv/bin/semgrep fails" block "security-gate: FAIL - .venv/bin/semgrep not found; install the locked dev tools: make dev"
for v in 1.180.0 ""; do
  printf '#!/bin/sh\n[ -n "%s" ] && echo "%s"\nexit 0\n' "$v" "$v" >"$F/.venv/bin/semgrep"
  chmod +x "$F/.venv/bin/semgrep"
  stage "$F"
  expect "09d semgrep reporting version '$v' fails" block "security-gate: FAIL - .venv/bin/semgrep --version --experimental reports '$v'; the pinned version is $SPIN"
done
rm -f "$F/.venv/bin/semgrep" "$F/.venv/bin/python"
ln -s "$SEMGREP" "$F/.venv/bin/semgrep"
stage "$F"
expect "09e no .venv/bin/python fails" block "security-gate: FAIL - .venv/bin/python not found; install the locked dev tools: make dev"
ln -s "$PY" "$F/.venv/bin/python"
rm -f "$F/tools/prism/security-check.py"
stage "$F"
expect "09f no checker fails" block "security-gate: FAIL - tools/prism/security-check.py not found"
for f in "${CONFIGS[@]}"; do
  F="$(fixture "nocfg-$f")"
  rm -f "$F/tools/prism/$f"
  stage "$F"
  expect "09g no tools/prism/$f fails" block "security-check: cannot read tools/prism/$f" "$FAIL_GATE"
done
F="$(fixture pycli)"
(cd "$TMP" && env TMPDIR="$STAGE_TMP" HOME="$CALLER_HOME" strace -f -qq -e trace=execve,openat -o "$TMP/st/pycli.txt" "$MAKE" -s --no-print-directory -f "$MAKEFILE" -C "$F" security-gate >/dev/null 2>&1)
r=$?
[ "$r" -eq 0 ] && ! grep -qE 'execve\("[^"]*pysemgrep"|/semgrep/(cli|main)\.py"' < <(grep -v ENOENT "$TMP/st/pycli.txt")
check "09h D1(b): a real run never execs pysemgrep and never opens semgrep/cli.py or semgrep/main.py (exit $r)" $?
for mode in drop-scan legacy pro drop-version; do
  F="$(fixture "pycli-$mode")"
  venv_dir "$F"
  rm -f "$F/.venv/bin/semgrep"
  cat >"$F/.venv/bin/semgrep" <<PYWRAP
#!$PY -I
import os, sys
args = sys.argv[1:]
mode = "$mode"
if mode == "drop-scan" and args[:1] == ["scan"]:
    args = [a for a in args if a != "--experimental"]
if mode == "legacy" and args[:1] == ["scan"]:
    args = ["scan", "--legacy", *[a for a in args[1:] if a != "--experimental"]]
if mode == "pro" and args[:1] == ["scan"]:
    args = [*args[:-1], "--pro", args[-1]] if "--" not in args else [*args[: args.index("--")], "--pro", *args[args.index("--"):]]
if mode == "drop-version" and "--version" in args:
    args = [a for a in args if a != "--experimental"]
os.execv("$SEMGREP", ["$SEMGREP", *args])
PYWRAP
  chmod +x "$F/.venv/bin/semgrep"
  OUT="$(cd "$TMP" && bwrap --unshare-net --ro-bind / / --bind "$TMP" "$TMP" --dev /dev --proc /proc env TMPDIR="$STAGE_TMP" HOME="$CALLER_HOME" "$MAKE" -s --no-print-directory -f "$MAKEFILE" -C "$F" security-gate 2>&1)"
  RC=$?
  if [ "$mode" = drop-version ]; then
    expect "09i D1(b): a --version that reaches the Python CLI fails the pin check (sealed)" block "security-gate: FAIL - .venv/bin/semgrep --version --experimental reports ''"
  else
    expect "09i D1(b): a scan that reaches the Python CLI ($mode) fails the gate (sealed)" block "semgrep printed no readable JSON report" "$FAIL_GATE"
    OUT="$(cd "$TMP" && bwrap --unshare-net --ro-bind / / --bind "$TMP" "$TMP" --dev /dev --proc /proc env TMPDIR="$STAGE_TMP" HOME="$CALLER_HOME" "$MAKE" -s --no-print-directory -f "$MAKEFILE" -C "$F" security 2>&1)"
    RC=$?
    expect "09j ... and the advisory scan ($mode)" block "semgrep printed no readable JSON report" "$FAIL_ADV"
  fi
done
F="$(fixture badtoml)"
put "$F/tools/prism/bandit.toml" "[tool.bandit" 'skips = ["B404"]'
stage "$F"
expect "09k a malformed bandit TOML fails" block "security-check: tools/prism/bandit.toml is not valid TOML" "$FAIL_GATE"
F="$(fixture unknownskip)"
put "$F/tools/prism/bandit.toml" "[tool.bandit]" 'skips = ["B404", "B603", "B607", "B999"]' "" "[tool.bandit.assert_used]" 'skips = ["./tests/*"]'
stage "$F"
expect "09l an unknown skip id fails" block "skips B999, which bandit does not load" "$FAIL_GATE"
bare_bandit "$F" "$TMP/b09l.json" -- -c tools/prism/bandit.toml -- src/pkg/__init__.py
[ "$RC" -eq 0 ] && grep -qF "Unknown test found in profile: B999" "$TMP/b09l.json.err"
check "09m companion: bare bandit only warns about it and exits 0" $?
F="$(fixture extrakey)"
put "$F/tools/prism/bandit.toml" "[tool.bandit]" 'skips = ["B404", "B603", "B607"]' 'exclude_dirs = ["src"]' "" "[tool.bandit.assert_used]" 'skips = ["./tests/*"]'
put "$F/src/pkg/x.py" "import subprocess" "" "" "def run(cmd: str) -> None:" "    subprocess.run(cmd, shell=True)"
stage "$F"
expect "09n a bandit key the profiles do not use (exclude_dirs) fails" block "has unsupported key(s) exclude_dirs" "$FAIL_GATE"
bare_bandit "$F" "$TMP/b09n.json" -- -c tools/prism/bandit.toml -- src/pkg/x.py
[ "$(count "$TMP/b09n.json" results)" = 0 ] && [ "$RC" -eq 0 ]
check "09o companion: bare bandit with that config silently drops src/ and passes" $?
F="$(fixture testset)"
venv_dir "$F"
rm -f "$F/.venv/bin/bandit"
cat >"$F/.venv/bin/bandit" <<PYSET
#!$PY -I
import os, subprocess, sys
if sys.argv[1:] == ["-h"]:
    out = subprocess.run(["$BANDIT", "-h"], capture_output=True, text=True).stdout
    sys.stdout.write("".join(l for l in out.splitlines(keepends=True) if "B602" not in l))
    raise SystemExit(0)
os.execv("$BANDIT", ["$BANDIT", *sys.argv[1:]])
PYSET
chmod +x "$F/.venv/bin/bandit"
stage "$F"
expect "09p a bandit that loads a different test set (B602 missing) fails" block "bandit loads a different test set than this checker pins (missing: B602" "$FAIL_GATE"
for spec in 'yaml|rules:\n  - id: x\n    languages: [python\n' 'pattern|rules:\n  - id: x\n    languages: [python]\n    severity: ERROR\n    message: m\n    pattern: subprocess.run(\n' \
  'key|rules:\n  - id: x\n    languages: [python]\n    severity: ERROR\n    message: m\n    patern: foo()\n' 'lang|rules:\n  - id: x\n    languages: [pythn]\n    severity: ERROR\n    message: m\n    pattern: foo()\n'; do
  kind="${spec%%|*}"
  F="$(fixture "rule-$kind")"
  printf "${spec#*|}" >"$F/tools/prism/semgrep-boundaries.yaml"
  stage "$F"
  expect "09q a semgrep rule-file error ($kind) fails" block "semgrep exited " "$FAIL_GATE"
  bare_sg "$F" "$TMP/s09q.json" -- scan --experimental --config tools/prism/semgrep-boundaries.yaml --metrics off --disable-version-check --json --quiet -- src/pkg/__init__.py
  [ "$RC" -eq 7 ]
  check "09r companion: bare semgrep also exits 7 on it ($kind; exit $RC)" $?
done
F="$(fixture norules)"
put "$F/tools/prism/semgrep-boundaries.yaml" "rules: []"
stage "$F"
expect "09s a rule file that declares no rule fails" block "security-check: tools/prism/semgrep-boundaries.yaml declares no rule" "$FAIL_GATE"
F="$(fixture syntax)"
put "$F/src/pkg/broken.py" "def broken(:" "    pass"
stage "$F"
expect "09t a syntax error fails (bandit reports it; the scan is not complete)" block "bandit could not scan src/pkg/broken.py: syntax error" "$FAIL_GATE"
bare_bandit "$F" "$TMP/b09t.json" -- -- src/pkg/broken.py
[ "$RC" -eq 0 ] && [ "$(count "$TMP/b09t.json" errors)" = 1 ]
check "09u companion: bare bandit lists the error and exits 0" $?
bare_sg "$F" "$TMP/s09t.json" -- scan --experimental --config "$ROOT/tools/prism/semgrep-security.yaml" --metrics off --disable-version-check --strict --json --quiet -- src/pkg/broken.py
[ "$RC" -eq 0 ] && [ "$(count "$TMP/s09t.json" errors)" = 0 ] && [ "$(count "$TMP/s09t.json" semgrep-files)" = 1 ]
check "09v companion: bare semgrep, even with --strict, scans it with no error and exits 0" $?
F="$(fixture nocode)"
rm -f "$F/src/pkg/__init__.py" "$F/tests/pkg/test_ok.py"
g "$F" add -A
g "$F" commit -q -m nocode
stage "$F"
expect "09w no Python file in the code scope fails" block "no Python file is in the code scope" "$FAIL_GATE"
mkdir -p "$TMP/emptydir"
(cd "$TMP/emptydir" && env -i PATH=/usr/bin:/bin HOME="$BH" XDG_CACHE_HOME="$BH/.cache" PYTHONDONTWRITEBYTECODE=1 "$BANDIT" -q -f json -o "$TMP/b09w.json" -r . >/dev/null 2>&1)
r1=$?
bare_sg "$TMP/emptydir" "$TMP/s09w.json" -- scan --experimental --config "$ROOT/tools/prism/semgrep-security.yaml" --metrics off --disable-version-check --json --quiet .
[ "$r1" -eq 0 ] && [ "$RC" -eq 0 ] && [ "$(count "$TMP/s09w.json" semgrep-files)" = 0 ]
check "09x companions: bare bandit -r and bare semgrep over an empty directory both exit 0" $?
F="$(fixture huge)"
"$PY" -I -c 'import sys; open(sys.argv[1], "w").write("# " + "x" * 1100000 + "\nimport subprocess\n\n\ndef f(c: str) -> None:\n    subprocess.run([\"sh\", \"-c\", c])\n")' "$F/src/pkg/huge.py"
stage "$F"
expect "09y a file over 1,000,000 bytes is scanned and blocks (--max-target-bytes 0)" block "$FAIL_GATE" "finding: $SHELL_RULE src/pkg/huge.py:6"
bare_sg "$F" "$TMP/s09y.json" -- scan --experimental --config "$ROOT/tools/prism/semgrep-security.yaml" --metrics off --disable-version-check --json --quiet -- src/pkg/huge.py
[ "$RC" -eq 0 ] && [ "$(count "$TMP/s09y.json" semgrep-files)" = 0 ]
check "09z companion: bare semgrep skips it silently and exits 0" $?
group_end 09
F="$(fixture timeout)"
"$PY" -I -c 'import sys; open(sys.argv[1], "w").write("".join(f"x{i} = {i}\n" for i in range(60000)) + "import subprocess\n\n\ndef f(c: str) -> None:\n    subprocess.run([\"sh\", \"-c\", c])\n")' "$F/src/pkg/gen.py"
stage "$F"
if grep -qF "semgrep error (Timeout" <<<"$OUT"; then
  expect "10a a semgrep timeout fails (--strict, and the checker fails on any error)" block "semgrep error (Timeout" "$FAIL_GATE"
else
  fail "10a STALE FIXTURE: the 60k-line file no longer trips semgrep's 5 s timeout here; make it larger (never skip)"
  show
fi
bare_sg "$F" "$TMP/s10a.json" -- scan --experimental --config "$ROOT/tools/prism/semgrep-security.yaml" --metrics off --disable-version-check --max-target-bytes 0 --json --quiet -- src/pkg/gen.py
[ "$RC" -eq 0 ] && [ "$(count "$TMP/s10a.json" results)" = 0 ]
check "10b companion: bare semgrep without --strict exits 0 and misses the planted call" $?
F="$(fixture scope-nogit)"
put "$F/src/pkg/d.py" "import importlib" "" "" "def f(n: str) -> None:" "    importlib.import_module(n)"
NOGIT="$TMP/fx/scope-copy"
mkdir -p "$NOGIT"
(cd "$F" && tar --exclude=./.git --exclude=./.venv -cf - .) | (cd "$NOGIT" && tar -xf -)
bare_sg "$NOGIT" "$TMP/s10c.json" -- scan --experimental --config tools/prism/semgrep-boundaries.yaml --metrics off --disable-version-check --no-git-ignore --json --quiet -- src/pkg/d.py
c1="$(count "$TMP/s10c.json" results)"
bare_sg "$NOGIT" "$TMP/s10d.json" -- scan --experimental --config tools/prism/semgrep-boundaries.yaml --metrics off --disable-version-check --no-git-ignore --project-root . --json --quiet -- src/pkg/d.py
c2="$(count "$TMP/s10d.json" results)"
[ "$c1" = 0 ] && [ "$c2" = 1 ]
check "10c companion: outside git, the src/ rule matches nothing without --project-root ($c1) and fires with it ($c2)" $?
for side in bandit semgrep; do
  F="$(fixture "drop-$side")"
  put "$F/src/pkg/zz_last.py" "X = 1"
  venv_dir "$F"
  real="$BANDIT"
  [ "$side" = semgrep ] && real="$SEMGREP"
  rm -f "$F/.venv/bin/$side"
  cat >"$F/.venv/bin/$side" <<PYDROP
#!$PY -I
import os, sys
args = sys.argv[1:]
if "--" in args and len(args) > args.index("--") + 2:
    args = args[:-1]
os.execv("$real", ["$real", *args])
PYDROP
  chmod +x "$F/.venv/bin/$side"
  stage "$F"
  expect "10d a $side that scans one file less fails (the scanned-set check)" block "$side did not scan" "$FAIL_GATE"
done
F="$(fixture deleted)"
put "$F/src/pkg/gone.py" "X = 1"
g "$F" add -A
g "$F" commit -q -m gone
rm -f "$F/src/pkg/gone.py"
stage "$F"
expect "10e a .py deleted in the worktree but still in the index fails" block "src/pkg/gone.py: listed by git but not in the worktree" "$FAIL_GATE"
cp "$F/.git/index" "$TMP/next-index"
env GIT_INDEX_FILE="$TMP/next-index" git -C "$F" rm -q --cached src/pkg/gone.py
stage "$F" GIT_INDEX_FILE="$TMP/next-index"
expect "10f ... while a commit hook's GIT_INDEX_FILE with the deletion staged passes (passed through to git)" pass "$OK_GATE"
for spec in "src/pkg/gui.pyw|X = 1|neither scanner reads .pyw files" "src/nb.ipynb|{}|neither scanner reads .ipynb files" "scripts/tool|#!/usr/bin/env python3|a python script without the .py suffix is not scanned"; do
  path="${spec%%|*}"; rest="${spec#*|}"; body="${rest%%|*}"; msg="${rest#*|}"
  F="$(fixture "unscannable-${path//\//-}")"
  put "$F/$path" "$body"
  stage "$F"
  expect "10g $path fails ($msg)" block "$path: $msg" "$FAIL_GATE"
done
F="$TMP/fx/notgit"
mkdir -p "$F/tools/prism" "$F/src/pkg"
for f in "${CONFIGS[@]}"; do cp "$ROOT/tools/prism/$f" "$F/tools/prism/$f"; done
cp "$CHECK" "$F/tools/prism/security-check.py"
ln -s "$ROOT/.venv" "$F/.venv"
: >"$F/src/pkg/__init__.py"
stage "$F"
expect "10h outside a git work tree fails" block "security-check: git ls-files exited" "$FAIL_GATE"
F="$(fixture stderr)"
put "$F/src/pkg/esc.py" "import re" "" 'PAT = re.compile("\d+")'
stage "$F"
expect "10i a diagnostic on bandit's stderr (a SyntaxWarning) fails" block "bandit printed diagnostics" "$FAIL_GATE"
bare_bandit "$F" "$TMP/b10i.json" -- -- src/pkg/esc.py
[ "$RC" -eq 0 ] && [ "$(count "$TMP/b10i.json" results)" = 0 ] && grep -qF "invalid escape sequence" "$TMP/b10i.json.err"
check "10j companion: bare bandit only warns and exits 0" $?
group_end 10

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

# --- 11 no writes, real tree, cleanup -------------------------------------------
F="$(fixture nowrite)"
mkdir -p "$TMP/home-empty"
FBEFORE="$(tree_state "$F")"
stage "$F" HOME="$TMP/home-empty"
r1=$RC
adv "$F" HOME="$TMP/home-empty"
r2=$RC
[ "$r1" -eq 0 ] && [ "$r2" -eq 0 ] && [ -z "$(find "$TMP/home-empty" -mindepth 1 -print -quit)" ]
check "11a both targets pass and write nothing under the caller's HOME (no stevedore or semgrep cache)" $?
[ -z "$(find "$STAGE_TMP" -mindepth 1 -print -quit)" ]
check "11b TMPDIR is empty after every stage run (the EXIT trap removed the temp dir)" $?
[ -n "$FBEFORE" ] && [ "$(tree_state "$F")" = "$FBEFORE" ]
check "11c the fixture is byte-identical, .git included" $?
OUT="$(cd "$TMP" && env TMPDIR="$STAGE_TMP" HOME="$CALLER_HOME" "$MAKE" --no-print-directory -s -C "$ROOT" security-gate 2>&1)"
RC=$?
expect "11d real tree: make security-gate passes" pass "$OK_GATE" "(tools/prism/bandit.toml): Ran 72 rules on" "(tools/prism/bandit-tools.toml): Ran 71 rules on" "): Ran 8 rules on"
absent "11e ... with no finding" "finding:"
OUT="$(cd "$TMP" && bwrap --unshare-net --ro-bind / / --bind "$TMP" "$TMP" --dev /dev --proc /proc env TMPDIR="$STAGE_TMP" HOME="$CALLER_HOME" "$MAKE" --no-print-directory -s -C "$ROOT" security 2>&1)"
RC=$?
expect "11f real tree: make security passes with no network and a read-only worktree (bwrap)" pass "$OK_ADV" "(tools/prism/bandit-advisory.toml): Ran 75 rules on"
worktree_check "11g the real worktree is unchanged (git status incl. ignored + content hashes)" "11g the real worktree changed during the test"
cleanup
if [ -d "$TMP" ]; then fail "11h the self-test's temp dir is removed"; else pass "11h the self-test's temp dir is removed"; fi
group_end 11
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
  echo "security-gate-test: OK - ${N}/${N} checks passed"
  exit 0
fi
echo "security-gate-test: FAILED - ${FAILED} of ${N} checks failed"
exit 1
