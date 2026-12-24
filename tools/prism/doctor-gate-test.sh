#!/usr/bin/env bash
# tools/prism/doctor-gate-test.sh - CLI self-test for `make doctor` (Session 1.18,
# ADR-0017): the Makefile target and tools/prism/doctor-check.py.
#
# Run on demand from anywhere in the repo:
#     tools/prism/doctor-gate-test.sh
# Needs make, git, strace, bwrap, sha256sum, timeout, python3, the pinned uv and a
# .venv from `make dev`. Deliberately NOT chained into `make verify`. It never
# reaches the network, and nothing is skipped: a missing need fails the run.
#
# Fixture cases run COPIES of the real Makefile, INSTALL.md and checkers in
# throwaway git repos whose tools are stubs written at run time. PATH is a directory
# of symlinks and stubs and nothing else, so a real tool cannot leak in, and a case
# makes a tool "missing" by leaving it out. A small hand-written uv.lock with fake
# dist-info serves most cases, so an expected result never comes from the checker's
# own logic; the uv cross-check copies the real lock and .venv metadata. Stage
# agreement runs each stage's real recipe against the same stub doctor just judged.
# A case that cannot show its effect FAILS (a stale fixture).
#
# Safety by construction:
#   - every fixture, stub and temp dir lives under one mktemp dir (honoring TMPDIR)
#     that an EXIT trap removes;
#   - fixture runs get a HOME and a PATH inside that dir;
#   - the real worktree is only read: group 15 runs the real target, which writes
#     nothing, and compares a full snapshot.
set -uo pipefail

# make imports these two dotted names from the environment; bash cannot unset
# them, so re-run without them.
if grep -q '^\.\(SHELLFLAGS\|EXTRA_PREREQS\)=' <<<"$(env)"; then
  exec env -u .SHELLFLAGS -u .EXTRA_PREREQS bash "${BASH_SOURCE[0]}" "$@"
fi
for v in $(env | sed -n 's/^\(GIT_[A-Za-z0-9_]*\)=.*/\1/p'); do
  unset "$v"
done
unset MAKEFLAGS MFLAGS GNUMAKEFLAGS MAKEFILES MAKELEVEL MAKEOVERRIDES MAKECMDGOALS

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(git -C "$HERE" rev-parse --show-toplevel 2>/dev/null || true)"
if [ -z "$ROOT" ]; then
  echo "doctor-gate-test: $HERE is not inside a git worktree" >&2
  exit 1
fi
MAKEFILE="$ROOT/Makefile"
CHECKER="$ROOT/tools/prism/doctor-check.py"
GUIDE="$ROOT/INSTALL.md"
for f in "$MAKEFILE" "$CHECKER" "$GUIDE" "$ROOT/tools/prism/graph-query.py" "$ROOT/tools/prism/e2e-check.py"; do
  [ -f "$f" ] || { echo "doctor-gate-test: $f not found" >&2; exit 1; }
done
for t in make git strace bwrap sha256sum timeout python3; do
  command -v "$t" >/dev/null 2>&1 || { echo "doctor-gate-test: $t is required (it is never skipped)" >&2; exit 1; }
done
MAKE="$(command -v make)"
GIT="$(command -v git)"
STRACE="$(command -v strace)"
BWRAP="$(command -v bwrap)"
PYTHON3="$(command -v python3)"
TIMEOUT="$(command -v timeout)"
pin() { sed -n "s/^$1 := //p" "$MAKEFILE"; }
P_GITLEAKS="$(pin GITLEAKS_VERSION)"
P_MDL="$(pin MARKDOWNLINT_VERSION)"
P_UV="$(pin UV_VERSION)"
P_RUFF="$(pin RUFF_VERSION)"
P_IL="$(pin IMPORTLINTER_VERSION)"
P_MYPY="$(pin MYPY_VERSION)"
P_PYTEST="$(pin PYTEST_VERSION)"
P_COV="$(pin COVERAGE_VERSION)"
P_PA="$(pin PIP_AUDIT_VERSION)"
P_BANDIT="$(pin 'override BANDIT_VERSION')"
P_SEMGREP="$(pin 'override SEMGREP_VERSION')"
P_PLAYWRIGHT="$(pin 'override PLAYWRIGHT_VERSION')"
P_GIT_MIN="$(pin 'override DOCTOR_GIT_MIN')"
P_NODE_MIN="$(pin 'override DOCTOR_NODE_MIN')"
for p in "$P_GITLEAKS" "$P_MDL" "$P_UV" "$P_RUFF" "$P_IL" "$P_MYPY" "$P_PYTEST" "$P_COV" "$P_PA" "$P_BANDIT" "$P_SEMGREP" "$P_PLAYWRIGHT" "$P_GIT_MIN" "$P_NODE_MIN"; do
  [ -n "$p" ] || { echo "doctor-gate-test: a version pin was not found in $MAKEFILE" >&2; exit 1; }
done
P_GRAPH="$(sed -n 's/^ *"@colbymchenry\/codegraph-linux-x64": "\([^"]*\)".*/\1/p' "$ROOT/tools/prism/graph-tool/package.json")"
[ -n "$P_GRAPH" ] || { echo "doctor-gate-test: the graph tool's pin was not found" >&2; exit 1; }
REAL_UV="$(command -v uv || true)"
[ -n "$REAL_UV" ] || REAL_UV="${HOME:-}/.local/bin/uv"
[ "$("$REAL_UV" --version 2>/dev/null | sed -n '1s/^uv \([^ ]*\).*/\1/p')" = "$P_UV" ] || {
  echo "doctor-gate-test: uv $P_UV is required for the cross-check (it is never skipped)" >&2
  exit 1
}
[ -f "$ROOT/.venv/pyvenv.cfg" ] || {
  echo "doctor-gate-test: $ROOT/.venv is required for the cross-check; run: make dev" >&2
  exit 1
}

TMP="$(mktemp -d "${TMPDIR:-/tmp}/doctor-gate-test.XXXXXX")" || exit 1
cleanup() {
  if [ -n "${TMP:-}" ] && [ -d "$TMP" ]; then
    chmod -R u+rwx -- "$TMP" 2>/dev/null || true
    rm -rf -- "$TMP"
  fi
}
# --- completion ledger (ROADMAP Session 1.30) ----------------------------------
# PLAN is every case group with its exact case count, in run order. The case body
# below is ONE top-level command: bash answers a fatal arithmetic error by discarding
# the current top-level command and running on with the next, so this makes such an
# error skip the rest of the body, not one loop. The verdict compares what ran with
# PLAN, and only an exact match can print OK.
PLAN="00:11 01:4 02:53 03-04:198 05:15 06:26 07:11 08:12 09:10 10:13 11:12 12:3 13:33 14:17 guard:12 15:6"
SELF_NAME="doctor-gate-test"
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
TMP="$(cd "$TMP" && pwd -P)"
export GIT_CEILING_DIRECTORIES="$TMP"
export PYTHONDONTWRITEBYTECODE=1
LOG="$TMP/log"
BIN="$TMP/bin"
GOODHOME="$TMP/home"
STAGE_TMP="$TMP/stage-tmp"
mkdir -p "$LOG" "$BIN" "$GOODHOME" "$STAGE_TMP" "$TMP/fx" "$TMP/bins" "$TMP/homes" "$TMP/x"
USED="$LOG/used"

snapshot() {
  git -C "$ROOT" status --porcelain --untracked-files=all --ignored 2>&1
  (cd "$ROOT" && git ls-files -z -c -o --exclude-standard | xargs -0 -r sha256sum 2>/dev/null)
  find "$ROOT/.venv" -name __pycache__ 2>/dev/null | LC_ALL=C sort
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
show() { printf '%s\n' "$OUT" | head -60 | sed 's/^/        /'; }
check() { # check <case> <condition-status>
  if [ "$2" -eq 0 ]; then pass "$1"; else fail "$1"; fi
}

{
# BEGIN cases
has() { grep -qF -- "$1" <<<"$OUT"; }
BAD_RE='^(MISSING|WRONG VERSION|WRONG VALUE|STALE) '
OK_LINE_RE='^doctor: OK - [0-9]+ items; not checked: network, graph-index freshness, repo state \(make structure\)$'
FAIL_LINE_RE='^doctor: FAIL - [0-9]+ of [0-9]+ items need a fix; run each fix above, then make doctor again$'
bad_count() { grep -cE "$BAD_RE" <<<"$OUT"; }
line_for() { grep -E "^$1 +$2" <<<"$OUT" | head -1; }

# --- stubs and fixtures -------------------------------------------------------
stub() { # stub <path> <version-arg> <version-output>: logs $0, prints on that argument
  mkdir -p "$(dirname "$1")"
  printf '#!/bin/sh\necho "$0" >>"%s"\n[ "$1" = "%s" ] && { printf %s %s; exit 0; }\nexit 0\n' \
    "$USED" "$2" "'%s\n'" "'$3'" >"$1"
  chmod 755 "$1"
}
hang() { # hang <path>: never answers
  mkdir -p "$(dirname "$1")"
  printf '#!/bin/sh\nexec "%s" 300\n' "$(command -v sleep)" >"$1"
  chmod 755 "$1"
}

# The real tools a recipe or stage runs, each by name, and nothing else on PATH.
BASE_TOOLS="base64 basename cat chmod cp cut dirname env head install ln ls mkdir mktemp mv od readlink rm seq sha256sum sha512sum sleep sort tail tee timeout touch tr uname wc setsid find xargs cmp ps tar gzip sed grep awk bash sh"
for t in $BASE_TOOLS git python3 make; do
  real="$(command -v "$t" || true)"
  if [ -z "$real" ]; then
    echo "doctor-gate-test: $t is required (it is never skipped)" >&2
    exit 1
  fi
  ln -s "$real" "$BIN/$t"
done
stub "$BIN/node" --version "v$P_NODE_MIN.0.0"
for t in npm curl rg strace bwrap ssh; do
  stub "$BIN/$t" --version "$t stub"
done

stub "$GOODHOME/.local/bin/gitleaks" version "$P_GITLEAKS"
stub "$GOODHOME/.local/bin/uv" --version "uv $P_UV (stub)"
stub "$GOODHOME/.npm-global/bin/markdownlint-cli2" --help "markdownlint-cli2 v$P_MDL (stub)"
printf '[user]\n\tname = fixture\n\temail = fixture@example.invalid\n' >"$GOODHOME/.gitconfig"

g() { # git with a fixed identity and no hooks or signing
  local dir="$1"
  shift
  "$GIT" -C "$dir" -c user.name=fixture -c user.email=fixture@example.invalid -c commit.gpgsign=false -c core.hooksPath=/dev/null "$@"
}

T="$TMP/fx/.template"
mkdir -p "$T/docs" "$T/tools/prism/graph-tool/node_modules/@colbymchenry/codegraph-linux-x64/bin" "$T/.githooks" "$T/.codegraph" \
  "$T/.venv/bin" "$T/.venv/lib/python3.14/site-packages"
cp "$MAKEFILE" "$T/Makefile"
cp "$GUIDE" "$T/INSTALL.md"
cp "$ROOT/pyproject.toml" "$T/pyproject.toml"
cp "$CHECKER" "$ROOT/tools/prism/push-check.py" "$ROOT/tools/prism/graph-query.py" "$ROOT/tools/prism/e2e-check.py" "$ROOT/tools/prism/e2e.toml" "$T/tools/prism/"
for f in gitleaks.toml .markdownlint-cli2.jsonc importlinter.ini mypy.ini types-suppressions-check.py pytest.ini coverage.ini \
  coverage-floor coverage-floor-check.py audit-check.py security-check.py readme-sections-check.py; do
  : >"$T/tools/prism/$f"
done
cp "$ROOT/tools/prism/graph-tool/package.json" "$T/tools/prism/graph-tool/package.json"
GT="tools/prism/graph-tool/node_modules/@colbymchenry/codegraph-linux-x64"
printf '{\n  "name": "@colbymchenry/codegraph-linux-x64",\n  "version": "%s"\n}\n' "$P_GRAPH" >"$T/$GT/package.json"
printf '#!/bin/sh\n[ "$1" = --version ] && { echo "$(sed -n '"'"'s/^ *"version": "\\([^"]*\\)".*/\\1/p'"'"' "$(dirname "$0")/../package.json")"; exit 0; }\nexit 0\n' >"$T/$GT/bin/codegraph"
chmod 755 "$T/$GT/bin/codegraph"
printf '#!/bin/sh\nexit 0\n' >"$T/.githooks/pre-commit"
printf '#!/bin/sh\nexit 1\n' >"$T/.githooks/pre-merge-commit"
printf '#!/bin/sh\nexit 0\n' >"$T/.githooks/pre-push"
chmod 755 "$T/.githooks/pre-commit" "$T/.githooks/pre-merge-commit" "$T/.githooks/pre-push"
stub "$T/.venv/bin/ruff" --version "ruff $P_RUFF"
stub "$T/.venv/bin/lint-imports" --version "import-linter $P_IL"
stub "$T/.venv/bin/mypy" --version "mypy $P_MYPY"
stub "$T/.venv/bin/pytest" --version "pytest $P_PYTEST"
stub "$T/.venv/bin/coverage" --version "Coverage.py, version $P_COV with C extension"
stub "$T/.venv/bin/pip-audit" --version "pip-audit $P_PA"
stub "$T/.venv/bin/bandit" --version "bandit $P_BANDIT"
stub "$T/.venv/bin/semgrep" --version "$P_SEMGREP"
stub "$T/.venv/bin/playwright" --version "Version $P_PLAYWRIGHT"
stub "$T/.venv/bin/python" --version "Python 3.14.4"
printf 'home = /usr/bin\nversion_info = 3.14.4\n' >"$T/.venv/pyvenv.cfg"
dist() { # dist <fixture> <dir-name> <Name> <Version>
  local d="$1/.venv/lib/python3.14/site-packages/$2-$4.dist-info"
  mkdir -p "$d"
  printf 'Metadata-Version: 2.1\nName: %s\nVersion: %s\n' "$3" "$4" >"$d/METADATA"
}
# alpha needs gamma on linux and winonly on win32; beta[fast] brings delta-x.
cat >"$T/uv.lock" <<'EOF'
version = 1
revision = 5
requires-python = ">=3.12"

[[package]]
name = "fixture"
version = "0.1.0"
source = { editable = "." }

[package.optional-dependencies]
dev = [
    { name = "alpha" },
    { name = "beta", extra = ["fast"] },
]

[[package]]
name = "alpha"
version = "1.0"
source = { registry = "https://pypi.org/simple" }
dependencies = [
    { name = "gamma", marker = "sys_platform == 'linux'" },
    { name = "winonly", marker = "sys_platform == 'win32'" },
]

[[package]]
name = "beta"
version = "2.0"
source = { registry = "https://pypi.org/simple" }

[package.optional-dependencies]
fast = [
    { name = "delta-x" },
]

[[package]]
name = "delta-x"
version = "4.0"
source = { registry = "https://pypi.org/simple" }

[[package]]
name = "gamma"
version = "3.0"
source = { registry = "https://pypi.org/simple" }

[[package]]
name = "winonly"
version = "5.0"
source = { registry = "https://pypi.org/simple" }
EOF
dist "$T" alpha alpha 1.0
dist "$T" beta beta 2.0
dist "$T" gamma gamma 3.0
dist "$T" delta_x delta_x 4.0
printf '.venv/\n.codegraph/\nnode_modules/\n' >"$T/.gitignore"
"$GIT" -c init.defaultBranch=master init -q "$T"
g "$T" add -A
g "$T" commit -q -m init
"$GIT" -C "$T" config core.hooksPath .githooks

stamp() { # stamp <fixture>: what graph-refresh writes for this root and pin
  printf '{"repo": "%s", "root": "%s", "head": "fixture", "tool": "%s"}\n' "$(basename "$1")" "$1" "$P_GRAPH" >"$1/.codegraph/prism-stamp.json"
}
fixture() { # fixture <name>: a complete copy
  local dir="$TMP/fx/$1"
  cp -a "$T" "$dir"
  stamp "$dir"
  printf '%s\n' "$dir"
}
farm() { # farm <name> [tool...]: PATH without those tools
  local dir="$TMP/bins/$1" t
  shift
  cp -a "$BIN" "$dir"
  for t in "$@"; do rm -f -- "$dir/$t"; done
  printf '%s\n' "$dir"
}
home_copy() { # home_copy <name>: a HOME to mutate
  local dir="$TMP/homes/$1"
  cp -a "$GOODHOME" "$dir"
  printf '%s\n' "$dir"
}

# --- runners ------------------------------------------------------------------
DPATH="$BIN"
DHOME="$GOODHOME"
DTMP="$STAGE_TMP"
doc() { # doc <dir> [VAR=value...] [-- make args]: runs make doctor there; sets OUT, RC
  local dir="$1" e=()
  shift
  while [ "$#" -gt 0 ] && [ "$1" != -- ]; do e+=("$1"); shift; done
  [ "$#" -gt 0 ] && shift
  OUT="$(cd "$dir" && env -i PATH="$DPATH" HOME="$DHOME" TMPDIR="$DTMP" LC_ALL=C "${e[@]}" "$TIMEOUT" 120 "$MAKE" "$@" doctor 2>&1)"
  RC=$?
}
expect_ok() { # expect_ok <case>
  if [ "$RC" -eq 0 ] && grep -qE "$OK_LINE_RE" <<<"$OUT" && [ "$(bad_count)" = 0 ]; then
    pass "$1"
  else
    fail "$1 (exit $RC)"
    show
  fi
}
# expect_bad <case> <status> <name-regex> <exact fix> [other bad lines]: non-zero exit,
# that status on that item with that fix, the FAIL verdict, and no other bad lines.
expect_bad() {
  local name="$1" status="$2" item="$3" want="$4" others="${5:-0}" line
  line="$(line_for "$status" "$item")"
  if [ "$RC" -ne 0 ] && [ -n "$line" ] && [ "${line##* - fix: }" = "$want" ] &&
    grep -qE "$FAIL_LINE_RE" <<<"$OUT" && [ "$(bad_count)" = "$((others + 1))" ]; then
    pass "$name"
  else
    fail "$name (exit $RC, wanted: $status $item - fix: $want)"
    show
  fi
}
stage() { # stage <dir> <target>: the real recipe; sets SRC
  (cd "$1" && env -i PATH="$DPATH" HOME="$DHOME" TMPDIR="$DTMP" LC_ALL=C "$TIMEOUT" 120 "$MAKE" "$2" >/dev/null 2>&1)
  SRC=$?
}
block_of() { # block_of <name>: INSTALL.md's block on one line, read without the checker
  awk -v k="<!-- doctor-fix: $1 -->" '$0==k{f=1;next} f&&/^```sh$/{p=1;next} p&&/^```$/{exit} p' "$GUIDE" |
    sed 's/^ *//; s/ *$//' | awk 'NR>1{printf "; "} {printf "%s", $0}'
}
BLOCK_GITLEAKS="$(block_of gitleaks)"
BLOCK_UV="$(block_of uv)"
BLOCK_MDL="$(block_of markdownlint-cli2)"

# --- 00 shape -----------------------------------------------------------------
[ "$(git -C "$ROOT" ls-files -s tools/prism/doctor-gate-test.sh 2>/dev/null | cut -c1-6)" = 100755 ] || [ -x "$ROOT/tools/prism/doctor-gate-test.sh" ]
check "00a this self-test is executable" $?
[ ! -x "$CHECKER" ] && [ "$(head -c 2 "$CHECKER")" != '#!' ]
check "00b the checker has no execute bit and no shebang, like the other checkers" $?
grep -qE '^\.PHONY: .*\bdoctor\b' "$MAKEFILE"
check "00c doctor is .PHONY" $?
grep -qxF 'doctor: override SHELL := /bin/sh' "$MAKEFILE" && grep -qxF 'doctor: override .SHELLFLAGS := -c' "$MAKEFILE"
check "00d the target pins its shell" $?
grep -qF "$(printf '\t+@$(if $(DOCTOR_REFUSED),$(error doctor: FAIL - refused:')" "$MAKEFILE"
check "00e the first recipe line applies the refusals" $?
grep -qxF 'override GATE_GOALS := verify secrets-history deploy' "$MAKEFILE"
check "00f doctor is not a gate goal" $?
grep -qxF 'verify: secrets structure markdown readme-sections cs imports types test audit security-gate e2e' "$MAKEFILE"
check "00g doctor is not in the verify chain" $?
! grep -q 'VERIFY_MARK' < <(sed -n '/^doctor:$/,/^$/p' "$MAKEFILE")
check "00h the recipe has no VERIFY_MARK" $?
grep -qF 'env -i PATH="$$PATH" HOME=/dev/null XDG_CACHE_HOME=/dev/null TMPDIR=/dev/null LANG=C.UTF-8 LC_ALL=C.UTF-8 PYTHONDONTWRITEBYTECODE=1 GIT_OPTIONAL_LOCKS=0 "$$py" -I -B' < <(sed -n '/^doctor:$/,/^$/p' "$MAKEFILE")
check "00i the checker runs under the scrubbed environment, isolated, with no bytecode" $?
! grep -qE '[0-9]+\.[0-9]+\.[0-9]+' <<<"$(grep -vE '^\s*#' "$CHECKER" | grep -E "\"[^\"]*[0-9]+\.[0-9]+\.[0-9]+[^\"]*\"")"
check "00j the checker holds no version literal" $?
# Every *_VERSION pin needs a row in this test's tool table (group 03).
ROW_VARS=" GITLEAKS_VERSION MARKDOWNLINT_VERSION UV_VERSION RUFF_VERSION IMPORTLINTER_VERSION MYPY_VERSION PYTEST_VERSION COVERAGE_VERSION PIP_AUDIT_VERSION BANDIT_VERSION SEMGREP_VERSION PLAYWRIGHT_VERSION "
unknown=""
pins=0
for v in $(sed -n 's/^\(override \)\{0,1\}\([A-Z_]*_VERSION\) := .*/\2/p' "$MAKEFILE"); do
  pins=$((pins + 1))
  case "$ROW_VARS" in *" $v "*) ;; *) unknown="$unknown $v" ;; esac
done
[ "$pins" -gt 0 ] && [ -z "$unknown" ]
check "00k every *_VERSION pin in the Makefile has a row in the tool table${unknown:+ (none for:$unknown)}" $?
group_end 00

# --- 01 golden ----------------------------------------------------------------
G="$(fixture golden)"
doc "$G"
expect_ok "01a a complete fixture: every item OK, exit 0, the exact OK line"
GOLDEN="$OUT"
[ -z "$(grep -vE '^OK +|^doctor: OK' <<<"$OUT")" ]
check "01b it prints nothing but OK lines and the verdict" $?
grep -qE '^OK +git [0-9.]+ - ' <<<"$OUT" && grep -qE '^OK +browser build not needed' <<<"$OUT"
check "01c OS tools show their path, and the browser build is not needed with ui = false" $?
stage_ok=0
for s in secrets markdown cs imports types test audit security-gate e2e dev; do
  stage "$G" "$s"
  [ "$SRC" -eq 0 ] || { stage_ok=1; echo "        stage $s exited $SRC on the golden stubs"; }
done
check "01d every tool stage's real recipe passes on the same stubs" "$stage_ok"
group_end 01

COVERED=" "
cover() { COVERED="$COVERED$1 "; }
item_id() { # the id of a golden OK line
  local rest="${1#OK}" first second
  rest="${rest#"${rest%%[![:space:]]*}"}"
  first="${rest%% *}"
  second="$(cut -d' ' -f2 <<<"$rest")"
  case "$first" in
    CA | temp | graph | browser) printf '%s %s\n' "$first" "$second" ;;
    push) echo "push guard" ;;
    git) if [ "$second" = identity ]; then echo "git identity"; else echo git; fi ;;
    *) printf '%s\n' "${first%:}" ;;
  esac
}

# --- 02 missing ---------------------------------------------------------------
n=0
missing_tool() { # missing_tool <tool> <item-regex> <fix> [other bad lines]
  local d b
  n=$((n + 1))
  d="$(fixture "m$n")"
  b="$(farm "m$n" "$1")"
  DPATH="$b"
  doc "$d"
  DPATH="$BIN"
  expect_bad "02 missing $1" MISSING "$2" "$3" "${4:-0}"
}
missing_tool node 'node \(' "sudo apt-get install -y nodejs npm"
cover node
missing_tool make 'make \(' "sudo apt-get install -y make"
cover make
missing_tool npm 'npm \(' "sudo apt-get install -y npm"
cover npm
missing_tool curl 'curl \(' "sudo apt-get install -y curl"
cover curl
missing_tool rg 'rg \(' "sudo apt-get install -y ripgrep"
cover rg
missing_tool strace 'strace \(' "sudo apt-get install -y strace"
cover strace
missing_tool bwrap 'bwrap \(' "sudo apt-get install -y bubblewrap"
cover bwrap
missing_tool ssh 'ssh \(' "sudo apt-get install -y openssh-client"
cover ssh
# git takes the two git reads with it.
d="$(fixture m-git)"
DPATH="$(farm m-git git)"
doc "$d"
DPATH="$BIN"
expect_bad "02 missing git, and the hooks and identity reads with it" MISSING 'git \(' "sudo apt-get install -y git" 2
cover git
# coreutils and friends, tool by tool. uname also costs the platform item.
for spec in coreutils:base64 coreutils:basename coreutils:cat coreutils:chmod coreutils:cp coreutils:cut coreutils:dirname \
  coreutils:head coreutils:install coreutils:ln coreutils:ls coreutils:mkdir coreutils:mktemp coreutils:mv coreutils:od \
  coreutils:readlink coreutils:rm coreutils:seq coreutils:sha256sum coreutils:sha512sum coreutils:sleep coreutils:sort \
  coreutils:tail coreutils:tee coreutils:timeout coreutils:touch coreutils:tr coreutils:wc \
  util-linux:setsid findutils:find findutils:xargs diffutils:cmp procps:ps tar:tar gzip:gzip sed:sed grep:grep mawk:awk \
  bash:bash dash:sh; do
  pkg="${spec%%:*}"
  tool="${spec##*:}"
  missing_tool "$tool" "$pkg: $tool\$|$pkg: $tool " "sudo apt-get install -y $pkg"
  cover "$pkg"
done
d="$(fixture m-uname)"
DPATH="$(farm m-uname uname)"
doc "$d"
DPATH="$BIN"
expect_bad "02 missing uname, and the platform item with it" MISSING 'coreutils: uname' "sudo apt-get install -y coreutils" 1
grep -q . < <(line_for "WRONG VALUE" 'platform unknown')
check "02 ... the platform line says it cannot tell" $?
# env and python3 run the checker, so the recipe reports them itself.
d="$(fixture m-env)"
DPATH="$(farm m-env env)"
doc "$d"
DPATH="$BIN"
[ "$RC" -ne 0 ] && has "MISSING        coreutils: env - fix: sudo apt-get install -y coreutils" && has "nothing else was checked"
check "02 missing env: the recipe names it, with the fix, and says the rest went unchecked" $?
d="$(fixture m-python)"
DPATH="$(farm m-python python3)"
doc "$d"
DPATH="$BIN"
[ "$RC" -ne 0 ] && has "MISSING        python3 (make dev, this check) - fix: sudo apt-get install -y python3" && has "nothing else was checked"
check "02 missing python3: the recipe names it, with the fix, and says the rest went unchecked" $?
group_end 02
cover python3
# The rest of group 02's items live in the groups that test them; item_id coverage
# is checked after group 09.

# --- 03 wrong versions, and 04 agreement with each stage's real recipe ------------
# name|where|path|version arg|good|wrong|shape|stage|fix
BLOCK_FIX_GITLEAKS="$BLOCK_GITLEAKS"
TOOLS="$(
  cat <<EOF
ruff|venv|.venv/bin/ruff|--version|ruff $P_RUFF|ruff 0.0.1|ruff: $P_RUFF|cs|make dev
import-linter|venv|.venv/bin/lint-imports|--version|import-linter $P_IL|import-linter 0.1|import_linter $P_IL|imports|make dev
mypy|venv|.venv/bin/mypy|--version|mypy $P_MYPY|mypy 0.1|mypy: $P_MYPY|types|make dev
pytest|venv|.venv/bin/pytest|--version|pytest $P_PYTEST|pytest 0.1|pytest-$P_PYTEST|test|make dev
coverage|venv|.venv/bin/coverage|--version|Coverage.py, version $P_COV with C extension|Coverage.py, version 0.1 with C extension|Coverage.py, version $P_COV|test|make dev
pip-audit|venv|.venv/bin/pip-audit|--version|pip-audit $P_PA|pip-audit 0.1|pip_audit $P_PA|audit|make dev
bandit|venv|.venv/bin/bandit|--version|bandit $P_BANDIT|bandit 0.1|Bandit $P_BANDIT|security-gate|make dev
semgrep|venv|.venv/bin/semgrep|--version|$P_SEMGREP|0.1|semgrep $P_SEMGREP|security-gate|make dev
playwright|venv|.venv/bin/playwright|--version|Version $P_PLAYWRIGHT|Version 0.1|Version $P_PLAYWRIGHT extra|e2e|make dev
gitleaks|home|.local/bin/gitleaks|version|$P_GITLEAKS|0.1|v$P_GITLEAKS|secrets|BLOCK
uv|home|.local/bin/uv|--version|uv $P_UV (stub)|uv 0.1|uv-$P_UV|dev|BLOCK
markdownlint-cli2|home|.npm-global/bin/markdownlint-cli2|--help|markdownlint-cli2 v$P_MDL (stub)|markdownlint-cli2 v0.1 (stub)|markdownlint-cli2 v$P_MDL|markdown|BLOCK
EOF
)"
block_for() {
  case "$1" in
    gitleaks) printf '%s' "$BLOCK_GITLEAKS" ;;
    uv) printf '%s' "$BLOCK_UV" ;;
    markdownlint-cli2) printf '%s' "$BLOCK_MDL" ;;
  esac
}
n=0
while IFS='|' read -r name where path arg good wrong shape target fixtxt; do
  for mutation in missing wrong empty shape noexec; do
    n=$((n + 1))
    d="$(fixture "t$n")"
    h="$(home_copy "t$n")"
    if [ "$where" = venv ]; then file="$d/$path"; else file="$h/$path"; fi
    fix="$fixtxt"
    [ "$fix" = BLOCK ] && fix="$(block_for "$name")"
    want="WRONG VERSION"
    case "$mutation" in
      missing) rm -f -- "$file"; want=MISSING ;;
      wrong) stub "$file" "$arg" "$wrong" ;;
      empty) stub "$file" "$arg" "" ;;
      shape) stub "$file" "$arg" "$shape" ;;
      noexec)
        chmod 644 "$file"
        # A non-executable file is no find at all on these lookups.
        [ "$where" = home ] && want=MISSING
        ;;
    esac
    DHOME="$h"
    doc "$d"
    expect_bad "03 $name: $mutation" "$want" "$name( |\$)" "$fix"
    stage "$d" "$target"
    if [ "$SRC" -ne 0 ]; then pass "04 $name: $mutation also fails make $target"; else fail "04 $name: $mutation passes make $target, but doctor says $want"; fi
    DHOME="$GOODHOME"
  done
  cover "$name"
done <<<"$TOOLS"
# uv is read by the audit stage too.
d="$(fixture t-uv-audit)"
h="$(home_copy t-uv-audit)"
stub "$h/.local/bin/uv" --version "uv 0.1"
DHOME="$h"
stage "$d" audit
DHOME="$GOODHOME"
[ "$SRC" -ne 0 ]
check "04 uv: a wrong version also fails make audit" $?
# gitleaks compares ALL of its output.
d="$(fixture t-gl-lines)"
h="$(home_copy t-gl-lines)"
stub "$h/.local/bin/gitleaks" version "$P_GITLEAKS
extra"
DHOME="$h"
doc "$d"
expect_bad "03 gitleaks: a second output line" "WRONG VERSION" "gitleaks " "$BLOCK_GITLEAKS"
stage "$d" secrets
DHOME="$GOODHOME"
[ "$SRC" -ne 0 ]
check "04 gitleaks: a second output line also fails make secrets" $?
# A tool that never answers. The fixture shortens the limit.
d="$(fixture t-hang)"
sed -i 's/^override DOCTOR_TIMEOUT := .*/override DOCTOR_TIMEOUT := 1/' "$d/Makefile"
hang "$d/.venv/bin/mypy"
doc "$d"
expect_bad "03 a tool that hangs fails, within the limit" "WRONG VERSION" "mypy did not finish" "make dev"
# Floors.
d="$(fixture f-git)"
b="$(farm f-git git)"
printf '#!/bin/sh\n[ "$1" = --version ] && { echo "git version 2.0.0"; exit 0; }\nexec "%s" "$@"\n' "$GIT" >"$b/git"
chmod 755 "$b/git"
DPATH="$b"
doc "$d"
DPATH="$BIN"
expect_bad "03 git below DOCTOR_GIT_MIN" "WRONG VERSION" "git reports" "sudo apt-get install -y git"
d="$(fixture f-node)"
b="$(farm f-node node)"
stub "$b/node" --version "v$((P_NODE_MIN - 1)).9.9"
DPATH="$b"
doc "$d"
DPATH="$BIN"
expect_bad "03 node below DOCTOR_NODE_MIN" "WRONG VERSION" "node reports" "sudo apt-get install -y nodejs npm"
d="$(fixture f-python)"
b="$(farm f-python python3)"
printf '#!/bin/sh\n[ "$1" = --version ] && { echo "Python 3.11.9"; exit 0; }\nexec "%s" "$@"\n' "$PYTHON3" >"$b/python3"
chmod 755 "$b/python3"
DPATH="$b"
doc "$d"
DPATH="$BIN"
expect_bad "03 python3 below requires-python" "WRONG VERSION" "python3 reports" "sudo apt-get install -y python3"
d="$(fixture f-python-old)"
b="$(farm f-python-old python3)"
printf '#!/bin/sh\nexit 1\n' >"$b/python3"
chmod 755 "$b/python3"
DPATH="$b"
doc "$d"
DPATH="$BIN"
[ "$RC" -ne 0 ] && has "cannot import tomllib" && has "fix: sudo apt-get install -y python3" && has "nothing else was checked"
check "03 a python3 too old to run the checker: the recipe names it, with the fix" $?
d="$(fixture f-floor)"
printf '[project]\nname = "x"\n' >"$d/pyproject.toml"
doc "$d"
expect_bad "03 no readable requires-python fails" "WRONG VALUE" "pyproject.toml has no requires-python" "git restore pyproject.toml" 1

# The grid: each lookup order, through doctor and the real stage, on one set of stubs.
grid() { # grid <tool> <where in HOME> <arg> <good> <wrong> <stage> <fix>
  local tool="$1" rel="$2" arg="$3" good="$4" wrong="$5" target="$6" fix="$7" hs ps d h b dused sused dok
  for hs in good wrong absent; do
    for ps in good wrong absent; do
      n=$((n + 1))
      d="$(fixture "g$n")"
      h="$(home_copy "g$n")"
      b="$(farm "g$n")"
      case "$hs" in
        good) stub "$h/$rel/$tool" "$arg" "$good" ;;
        wrong) stub "$h/$rel/$tool" "$arg" "$wrong" ;;
        absent) rm -f -- "$h/$rel/$tool" ;;
      esac
      case "$ps" in
        good) stub "$b/$tool" "$arg" "$good" ;;
        wrong) stub "$b/$tool" "$arg" "$wrong" ;;
      esac
      DPATH="$b"
      DHOME="$h"
      : >"$USED"
      doc "$d"
      dok=1
      grep -qE "^OK +$tool " <<<"$OUT" && dok=0
      dused="$(grep -F "/$tool" "$USED" | LC_ALL=C sort -u)"
      local line
      line="$(grep -E "^(WRONG VERSION|MISSING) +$tool " <<<"$OUT" | head -1)"
      : >"$USED"
      stage "$d" "$target"
      sused="$(grep -F "/$tool" "$USED" | LC_ALL=C sort -u)"
      DPATH="$BIN"
      DHOME="$GOODHOME"
      if [ "$dok" -eq 0 ] && [ "$SRC" -eq 0 ] || { [ "$dok" -ne 0 ] && [ "$SRC" -ne 0 ]; }; then
        pass "04 $tool grid: HOME $hs, PATH $ps: doctor and make $target agree"
      else
        fail "04 $tool grid: HOME $hs, PATH $ps: doctor says $dok, make $target exits $SRC"
        show
      fi
      if [ "$dused" = "$sused" ]; then
        pass "04 $tool grid: HOME $hs, PATH $ps: both picked the same binary"
      else
        fail "04 $tool grid: HOME $hs, PATH $ps: doctor used [$dused], make $target used [$sused]"
      fi
      # The block installs into HOME. A wrong copy on PATH beats that for uv and
      # markdownlint-cli2, whose stages look on PATH first, so the line must say so.
      if [ "$ps" = wrong ] && [ "$tool" != gitleaks ]; then
        [ "${line##* - fix: }" = "remove $b/$tool, which shadows $h/$rel/$tool; then: $fix" ]
        check "04 $tool grid: HOME $hs, PATH wrong: the fix names the shadowing copy" $?
      elif [ "$dok" -ne 0 ]; then
        [ "${line##* - fix: }" = "$fix" ]
        check "04 $tool grid: HOME $hs, PATH $ps: the fix is the block alone" $?
      fi
    done
  done
}
n=0
grid gitleaks .local/bin version "$P_GITLEAKS" 0.1 secrets "$BLOCK_GITLEAKS"
grid uv .local/bin --version "uv $P_UV (stub)" "uv 0.1" dev "$BLOCK_UV"
grid markdownlint-cli2 .npm-global/bin --help "markdownlint-cli2 v$P_MDL (stub)" "markdownlint-cli2 v0.1 (stub)" markdown "$BLOCK_MDL"
group_end 03-04

# --- 05 hooks -------------------------------------------------------------------
d="$(fixture hook-unset)"
"$GIT" -C "$d" config --unset core.hooksPath
doc "$d"
expect_bad "05a core.hooksPath unset" MISSING 'core\.hooksPath' "make hooks"
d="$(fixture hook-other)"
"$GIT" -C "$d" config core.hooksPath .elsewhere
doc "$d"
expect_bad "05b core.hooksPath names another directory" "WRONG VALUE" 'git runs hooks from \.elsewhere' "make hooks"
d="$(fixture hook-noexec)"
chmod 644 "$d/.githooks/pre-commit"
doc "$d"
expect_bad "05c a hook git would skip, because it is not executable" "WRONG VALUE" '\.githooks/pre-commit is not executable' "chmod 755 .githooks/pre-commit"
d="$(fixture hook-gone)"
rm -f -- "$d/.githooks/pre-commit"
doc "$d"
expect_bad "05d the hook file is gone" MISSING '\.githooks/pre-commit' "git restore .githooks/pre-commit"
d="$(fixture merge-hook-gone)"
rm -f -- "$d/.githooks/pre-merge-commit"
doc "$d"
expect_bad "05f the merge hook is gone, so a merge with no conflicts would commit itself (ADR-0047)" MISSING '\.githooks/pre-merge-commit' "git restore .githooks/pre-merge-commit"
d="$(fixture merge-hook-noexec)"
chmod 644 "$d/.githooks/pre-merge-commit"
doc "$d"
expect_bad "05g a merge hook git would skip, because it is not executable" "WRONG VALUE" '\.githooks/pre-merge-commit is not executable' "chmod 755 .githooks/pre-merge-commit"
d="$(fixture hook-global)"
"$GIT" -C "$d" config --unset core.hooksPath
h="$(home_copy hook-global)"
printf '[core]\n\thooksPath = .githooks\n' >>"$h/.gitconfig"
DHOME="$h"
doc "$d"
DHOME="$GOODHOME"
expect_ok "05e set only in global config: the effective value counts"
d="$(fixture push-hook-gone)"
rm -f -- "$d/.githooks/pre-push"
doc "$d"
expect_bad "05h the push hook is gone, so a push leaves the machine unchecked (ADR-0061)" MISSING '\.githooks/pre-push' "git restore .githooks/pre-push"
d="$(fixture push-hook-noexec)"
chmod 644 "$d/.githooks/pre-push"
doc "$d"
expect_bad "05i a push hook git would skip, because it is not executable" "WRONG VALUE" '\.githooks/pre-push is not executable' "chmod 755 .githooks/pre-push"
d="$(fixture push-local-only)"
"$GIT" -C "$d" remote add prism-local "$d/.git/prism/checkpoint.git"
doc "$d"
expect_ok "05j push guard reports not needed when only prism-local exists"
d="$(fixture push-missing)"
"$GIT" -C "$d" remote add origin "https://example.invalid/repo.git"
doc "$d"
expect_bad "05k push guard reports MISSING with an external remote and no private-terms list" MISSING 'push guard: ~/\.config/prism/private-terms' "install -m 600 /dev/null ~/.config/prism/private-terms # then edit it by hand"
d="$(fixture push-mode)"
"$GIT" -C "$d" remote add origin "https://example.invalid/repo.git"
h="$(home_copy push-mode)"
mkdir -p "$h/.config/prism"
printf 'docprivmarker99\n' >"$h/.config/prism/private-terms"
chmod 644 "$h/.config/prism/private-terms"
DHOME="$h"
doc "$d"
DHOME="$GOODHOME"
if ! grep -qF 'docprivmarker99' <<<"$OUT"; then
  expect_bad "05l push guard reports WRONG VALUE for mode 0644 and never prints a term" "WRONG VALUE" 'push guard:.*has mode 0644' "chmod 600 ~/.config/prism/private-terms"
else
  fail "05l push guard leaked a term on mode 0644"
fi
d="$(fixture push-symlink)"
"$GIT" -C "$d" remote add origin "https://example.invalid/repo.git"
h="$(home_copy push-symlink)"
mkdir -p "$h/.config/prism"
printf 'docprivsym99\n' >"$h/real-terms"
chmod 600 "$h/real-terms"
ln -s "$h/real-terms" "$h/.config/prism/private-terms"
DHOME="$h"
doc "$d"
DHOME="$GOODHOME"
if ! grep -qF 'docprivsym99' <<<"$OUT"; then
  expect_bad "05m push guard reports WRONG VALUE for a symlink and never prints a term" "WRONG VALUE" 'push guard:.*is a symlink' "rm ~/.config/prism/private-terms && install -m 600 /dev/null ~/.config/prism/private-terms # then edit it by hand"
else
  fail "05m push guard leaked a term on symlink"
fi
d="$(fixture push-short)"
"$GIT" -C "$d" remote add origin "https://example.invalid/repo.git"
h="$(home_copy push-short)"
mkdir -p "$h/.config/prism"
printf 'x9z\n' >"$h/.config/prism/private-terms"
chmod 600 "$h/.config/prism/private-terms"
DHOME="$h"
doc "$d"
DHOME="$GOODHOME"
if ! grep -qF 'x9z' <<<"$OUT"; then
  expect_bad "05n push guard reports WRONG VALUE for a term shorter than 4 characters and never prints it" "WRONG VALUE" 'push guard:.*shorter than 4' "edit ~/.config/prism/private-terms so every term is at least 4 characters"
else
  fail "05n push guard leaked a short term"
fi
d="$(fixture push-ok)"
"$GIT" -C "$d" remote add origin "https://example.invalid/repo.git"
h="$(home_copy push-ok)"
mkdir -p "$h/.config/prism"
printf 'docprivok99\n' >"$h/.config/prism/private-terms"
chmod 600 "$h/.config/prism/private-terms"
DHOME="$h"
doc "$d"
DHOME="$GOODHOME"
if ! grep -qF 'docprivok99' <<<"$OUT" && grep -qE '^OK +push guard: ~/\.config/prism/private-terms \(1 listed' <<<"$OUT"; then
  expect_ok "05o push guard reports OK with a valid 0600 list and never prints a term"
else
  fail "05o push guard reports OK with a valid 0600 list and never prints a term"
fi
group_end 05
cover hooks
cover "push guard"

# --- 06 .venv ---------------------------------------------------------------------
d="$(fixture venv-py-gone)"
rm -f -- "$d/.venv/bin/python"
doc "$d"
expect_bad "06a .venv/bin/python missing" MISSING '\.venv/bin/python' "make dev"
cover .venv/bin/python
d="$(fixture venv-py-floor)"
stub "$d/.venv/bin/python" --version "Python 3.11.9"
doc "$d"
expect_bad "06b .venv/bin/python below the floor" "WRONG VERSION" '\.venv/bin/python reports' "make dev"
d="$(fixture venv-cfg)"
rm -f -- "$d/.venv/pyvenv.cfg"
doc "$d"
expect_bad "06c .venv/pyvenv.cfg missing" MISSING '\.venv/pyvenv\.cfg' "make dev"
d="$(fixture venv-cfg-empty)"
: >"$d/.venv/pyvenv.cfg"
doc "$d"
expect_bad "06d .venv/pyvenv.cfg names no Python" STALE '\.venv/pyvenv\.cfg names no Python' "make dev"
d="$(fixture venv-extra)"
dist "$d" cowsay cowsay 3.0
doc "$d"
expect_bad "06e an extra package" STALE '\.venv differs from uv\.lock: extra cowsay$|\.venv differs from uv\.lock: extra cowsay ' "make dev"
d="$(fixture venv-absent)"
rm -rf -- "$d/.venv/lib/python3.14/site-packages/gamma-3.0.dist-info"
doc "$d"
expect_bad "06f a missing package: a marked edge that applies" STALE '\.venv differs from uv\.lock: missing gamma' "make dev"
d="$(fixture venv-absent-extra)"
rm -rf -- "$d/.venv/lib/python3.14/site-packages/delta_x-4.0.dist-info"
doc "$d"
expect_bad "06g a missing package reached through an extra" STALE '\.venv differs from uv\.lock: missing delta-x' "make dev"
d="$(fixture venv-version)"
mv "$d/.venv/lib/python3.14/site-packages/beta-2.0.dist-info" "$d/.venv/lib/python3.14/site-packages/beta-2.1.dist-info"
sed -i 's/^Version: .*/Version: 2.1/' "$d/.venv/lib/python3.14/site-packages/beta-2.1.dist-info/METADATA"
doc "$d"
expect_bad "06h another version installed" STALE '\.venv differs from uv\.lock: another version of beta' "make dev"
d="$(fixture venv-win)"
dist "$d" winonly winonly 5.0
doc "$d"
expect_bad "06i a package whose marker is false must not be there" STALE '\.venv differs from uv\.lock: extra winonly' "make dev"
d="$(fixture venv-marker)"
sed -i "s/marker = \"sys_platform == 'linux'\"/marker = \"(sys_platform == 'linux')\"/" "$d/uv.lock"
doc "$d"
expect_bad "06j a marker it cannot evaluate fails" "WRONG VALUE" 'cannot evaluate the marker' "extend tools/prism/doctor-check.py (ADR-0017)"
d="$(fixture venv-marker-var)"
sed -i "s/marker = \"sys_platform == 'linux'\"/marker = \"unknown_var == 'linux'\"/" "$d/uv.lock"
doc "$d"
expect_bad "06k a marker on an unknown variable fails" "WRONG VALUE" 'cannot evaluate the marker clause' "extend tools/prism/doctor-check.py (ADR-0017)"
d="$(fixture venv-and)"
sed -i "s/marker = \"sys_platform == 'linux'\"/marker = \"sys_platform == 'linux' and python_full_version >= '3.12'\"/" "$d/uv.lock"
doc "$d"
expect_ok "06l and-clauses evaluate"
d="$(fixture venv-or)"
sed -i "s/marker = \"sys_platform == 'win32'\"/marker = \"sys_platform == 'win32' or python_full_version < '3.12'\"/" "$d/uv.lock"
doc "$d"
expect_ok "06m or-clauses evaluate"
d="$(fixture venv-lock-gone)"
rm -f -- "$d/uv.lock"
doc "$d"
expect_bad "06n uv.lock missing" MISSING 'uv\.lock' "git restore uv.lock"
d="$(fixture venv-lock-bad)"
printf 'not toml [[[\n' >"$d/uv.lock"
doc "$d"
expect_bad "06o uv.lock not TOML" "WRONG VALUE" 'uv\.lock is not valid TOML' "git restore uv.lock"
d="$(fixture venv-lock-shape)"
printf 'version = 1\n' >"$d/uv.lock"
doc "$d"
expect_bad "06p uv.lock of another shape" "WRONG VALUE" 'uv\.lock has an unknown shape' "git restore uv.lock"
d="$(fixture venv-lock-noroot)"
sed -i '/^source = { editable = "." }$/d' "$d/uv.lock"
doc "$d"
expect_bad "06q uv.lock with no editable root" "WRONG VALUE" 'uv\.lock has no editable root' "extend tools/prism/doctor-check.py (ADR-0017)"
d="$(fixture venv-unreadable)"
mkdir -p "$d/.venv/lib/python3.14/site-packages/broken-1.0.dist-info"
: >"$d/.venv/lib/python3.14/site-packages/broken-1.0.dist-info/METADATA"
doc "$d"
expect_bad "06r an unreadable dist-info is not ignored" STALE '\.venv differs from uv\.lock: extra <unreadable' "make dev"
cover .venv
# A script whose interpreter is gone: a moved folder. make dev does not cure this.
d="$(fixture venv-moved)"
printf '#!/nonexistent/.venv/bin/python\n' >"$d/.venv/bin/mypy"
chmod 755 "$d/.venv/bin/mypy"
doc "$d"
expect_bad "06s a bad interpreter prints the cure make dev is not" "WRONG VERSION" 'mypy cannot start: bad interpreter' "rm -rf .venv .codegraph && make dev"
stage "$d" types
[ "$SRC" -ne 0 ]
check "06t ... and make types fails on it too" $?

# Cross-check: the real lock and .venv metadata, doctor against the pinned uv. uv is
# the authority: it needs a writable temp dir, which is why doctor cannot be it.
UVHOME="$TMP/uvhome"
mkdir -p "$UVHOME" "$TMP/uvtmp"
cross() { # cross <name> <mutation>: both must agree on one state
  local d="$TMP/fx/$1" site
  mkdir -p "$d/.venv/bin"
  cp "$ROOT/pyproject.toml" "$ROOT/uv.lock" "$d/"
  cp "$CHECKER" "$d/doctor-check.py.keep"
  mkdir -p "$d/tools/prism" "$d/docs"
  cp "$CHECKER" "$ROOT/tools/prism/graph-query.py" "$ROOT/tools/prism/e2e-check.py" "$ROOT/tools/prism/e2e.toml" "$d/tools/prism/"
  rm -f -- "$d/doctor-check.py.keep"
  cp "$GUIDE" "$d/INSTALL.md"
  cp "$MAKEFILE" "$d/Makefile"
  cp "$ROOT/.venv/pyvenv.cfg" "$d/.venv/"
  ln -s "$PYTHON3" "$d/.venv/bin/python"
  site="$(cd "$ROOT/.venv/lib" && echo python*)/site-packages"
  mkdir -p "$d/.venv/lib/$site"
  cp -r "$ROOT/.venv/lib/$site"/*.dist-info "$d/.venv/lib/$site/"
  "$GIT" -c init.defaultBranch=master init -q "$d"
  case "$2" in
    none) ;;
    extra)
      mkdir -p "$d/.venv/lib/$site/cowsay-3.0.dist-info"
      printf 'Metadata-Version: 2.1\nName: cowsay\nVersion: 3.0\n' >"$d/.venv/lib/$site/cowsay-3.0.dist-info/METADATA"
      printf 'cowsay-3.0.dist-info/METADATA,,\n' >"$d/.venv/lib/$site/cowsay-3.0.dist-info/RECORD"
      ;;
    ruff) rm -rf -- "$d/.venv/lib/$site"/ruff-*.dist-info ;;
    librt) rm -rf -- "$d/.venv/lib/$site"/librt-*.dist-info ;;
    pytest)
      sed -i 's/^Version: .*/Version: 8.0.0/' "$d/.venv/lib/$site"/pytest-*.dist-info/METADATA
      mv "$d/.venv/lib/$site"/pytest-*.dist-info "$d/.venv/lib/$site/pytest-8.0.0.dist-info"
      ;;
  esac
  local urc drc
  (cd "$d" && env -i PATH=/usr/bin:/bin HOME="$UVHOME" TMPDIR="$TMP/uvtmp" LANG=C.UTF-8 "$REAL_UV" sync --check --locked --extra dev \
    --no-install-project --no-python-downloads --python python3 --offline --no-cache >/dev/null 2>&1)
  urc=$?
  doc "$d"
  drc=1
  grep -qE '^OK +\.venv matches uv\.lock' <<<"$OUT" && drc=0
  if { [ "$2" = none ] && [ "$urc" -eq 0 ] && [ "$drc" -eq 0 ]; } || { [ "$2" != none ] && [ "$urc" -ne 0 ] && [ "$drc" -ne 0 ]; }; then
    pass "06 cross-check, real lock, state $2: doctor and uv sync --check agree"
  else
    fail "06 cross-check, real lock, state $2: uv exits $urc, doctor says $drc"
    show
  fi
}
cross cross-none none
cross cross-extra extra
cross cross-ruff ruff
cross cross-librt librt
cross cross-pytest pytest
[ -z "$(find "$UVHOME" -mindepth 1 -print -quit)" ]
check "06 cross-check: uv wrote nothing to its HOME" $?
group_end 06

# --- 07 graph ---------------------------------------------------------------------
d="$(fixture graph-gone)"
rm -f -- "$d/$GT/bin/codegraph"
doc "$d"
expect_bad "07a launcher missing" MISSING 'graph tool' "make graph-install"
cover "graph tool"
d="$(fixture graph-noexec)"
chmod 644 "$d/$GT/bin/codegraph"
doc "$d"
expect_bad "07b launcher not executable" MISSING 'graph tool' "make graph-install"
d="$(fixture graph-version)"
sed -i 's/"version": ".*"/"version": "0.0.1"/' "$d/$GT/package.json"
doc "$d"
expect_bad "07c installed version differs from the pin" "WRONG VERSION" 'graph tool reports' "make graph-install"
gq="$(cd "$d" && env -i PATH=/usr/bin:/bin TMPDIR="$STAGE_TMP" "$PYTHON3" -I -B tools/prism/graph-query.py install-check 2>&1)"
grc=$?
[ "$grc" -ne 0 ] && grep -qF 'reports version' <<<"$gq"
check "07d ... and the wrapper's own install-check agrees" $?
d="$(fixture graph-right)"
(cd "$d" && env -i PATH=/usr/bin:/bin TMPDIR="$STAGE_TMP" "$PYTHON3" -I -B tools/prism/graph-query.py install-check >/dev/null 2>&1)
check "07e the wrapper's install-check passes on the fixture doctor calls OK" $?
d="$(fixture graph-pin)"
printf '{"dependencies": {"@colbymchenry/codegraph-linux-x64": "^1.0.0"}}\n' >"$d/tools/prism/graph-tool/package.json"
doc "$d"
expect_bad "07f a pin that is not exact" "WRONG VALUE" 'graph tool pin' "git restore tools/prism/graph-tool/package.json"
d="$(fixture index-gone)"
rm -rf -- "$d/.codegraph"
doc "$d"
expect_bad "07g the index is missing" MISSING 'graph index' "make graph-refresh"
cover "graph index"
d="$(fixture index-garbled)"
printf 'not json\n' >"$d/.codegraph/prism-stamp.json"
doc "$d"
expect_bad "07h the stamp is garbled" STALE 'graph index' "make graph-refresh"
d="$(fixture index-moved)"
printf '{"repo": "index-moved", "root": "/somewhere/else/index-moved", "head": "x", "tool": "%s"}\n' "$P_GRAPH" >"$d/.codegraph/prism-stamp.json"
doc "$d"
expect_bad "07i the stamp names another root: a moved folder" STALE 'graph index' "make graph-refresh"
d="$(fixture index-pin)"
printf '{"repo": "index-pin", "root": "%s", "head": "x", "tool": "0.0.1"}\n' "$d" >"$d/.codegraph/prism-stamp.json"
doc "$d"
expect_bad "07j the stamp names another pin" STALE 'graph index' "make graph-refresh"
d="$(fixture sibling-gone)"
rm -f -- "$d/tools/prism/graph-query.py"
doc "$d"
expect_bad "07k graph-query.py is gone" MISSING 'tools/prism/graph-query\.py' "git restore tools/prism/graph-query.py"
group_end 07

# --- 08 browser ---------------------------------------------------------------------
INSTALL='PLAYWRIGHT_BROWSERS_PATH="$PWD/.venv/ms-playwright" .venv/bin/playwright install --only-shell chromium'
activate() { # activate <fixture>: ui = true, a fake build, its digest recorded, a stub playwright
  local d="$1" digest
  mkdir -p "$d/.venv/ms-playwright/chromium_headless_shell-1248/chrome-linux"
  printf 'fake browser\n' >"$d/.venv/ms-playwright/chromium_headless_shell-1248/chrome-linux/headless_shell"
  : >"$d/.venv/ms-playwright/chromium_headless_shell-1248/INSTALLATION_COMPLETE"
  cat >"$d/.venv/bin/playwright" <<EOF
#!/bin/sh
echo "\$*" >>"$USED"
case "\$*" in
  --version) echo "Version $P_PLAYWRIGHT" ;;
  "install --dry-run --only-shell chromium")
    echo "Chrome Headless Shell 156.0.8078.4 (playwright chromium-headless-shell v1248)"
    echo "  Install location:    \$PLAYWRIGHT_BROWSERS_PATH/chromium_headless_shell-1248"
    echo "  Download url:        https://example.invalid/x.zip"
    ;;
esac
EOF
  chmod 755 "$d/.venv/bin/playwright"
  digest="$(cd "$d" && env -i PATH=/usr/bin:/bin TMPDIR="$STAGE_TMP" "$PYTHON3" -I -B tools/prism/e2e-check.py digest .venv/bin/playwright .venv/ms-playwright | sed -n '2p')"
  {
    printf '[e2e]\nui = true\nserver = ["{python}", "-m", "fixture", "{port}"]\nready_path = "/"\nready_timeout = 30\nrun_timeout = 120\n'
    printf '[e2e.browser_sha256]\n%s\n' "$digest"
  } >"$d/tools/prism/e2e.toml"
}
d="$(fixture ui-false)"
: >"$USED"
doc "$d"
expect_ok "08a ui = false: not required"
! grep -qF 'install' "$USED"
check "08b ui = false: playwright is never asked about a build" $?
cover "browser build"
d="$(fixture ui-true)"
activate "$d"
doc "$d"
expect_ok "08c ui = true with the recorded build: OK"
grep -qE '^OK +browser build 1248, digest matches' <<<"$OUT"
check "08d ... and the line says so" $?
d="$(fixture ui-gone)"
activate "$d"
rm -rf -- "$d/.venv/ms-playwright"
doc "$d"
expect_bad "08e ui = true, the build is missing" MISSING 'browser build' "$INSTALL"
d="$(fixture ui-revision)"
activate "$d"
mv "$d/.venv/ms-playwright/chromium_headless_shell-1248" "$d/.venv/ms-playwright/chromium_headless_shell-1000"
doc "$d"
expect_bad "08f ui = true, only another revision" MISSING 'browser build' "$INSTALL"
d="$(fixture ui-partial)"
activate "$d"
rm -f -- "$d/.venv/ms-playwright/chromium_headless_shell-1248/INSTALLATION_COMPLETE"
doc "$d"
expect_bad "08g ui = true, a partial install" MISSING 'browser build' "$INSTALL"
d="$(fixture ui-tampered)"
activate "$d"
printf 'tampered\n' >>"$d/.venv/ms-playwright/chromium_headless_shell-1248/chrome-linux/headless_shell"
doc "$d"
expect_bad "08h ui = true, the digest differs" "WRONG VERSION" 'browser build' "$INSTALL"
d="$(fixture ui-arch)"
activate "$d"
sed -i 's/^x86_64 = /aarch64 = /' "$d/tools/prism/e2e.toml"
doc "$d"
expect_bad "08i ui = true, no digest for this machine" "WRONG VALUE" 'browser build' ".venv/bin/python -I -B tools/prism/e2e-check.py digest .venv/bin/playwright .venv/ms-playwright"
d="$(fixture ui-bad)"
printf '[e2e]\nui = "maybe"\n' >"$d/tools/prism/e2e.toml"
doc "$d"
expect_bad "08j a malformed declaration" "WRONG VALUE" 'browser build' "see ADR-0013"
d="$(fixture ui-playwright)"
activate "$d"
rm -f -- "$d/.venv/bin/playwright"
doc "$d"
[ "$RC" -ne 0 ] && grep -qE '^MISSING +playwright ' <<<"$OUT" && grep -qE '^MISSING +browser build' <<<"$OUT"
check "08k ui = true with no playwright: both lines" $?
d="$(fixture sibling-e2e)"
rm -f -- "$d/tools/prism/e2e-check.py"
doc "$d"
expect_bad "08l e2e-check.py is gone" MISSING 'tools/prism/e2e-check\.py' "git restore tools/prism/e2e-check.py"
group_end 08

# --- 09 identity, CA, temp dir, platform -------------------------------------------
d="$(fixture id-none)"
h="$(home_copy id-none)"
rm -f -- "$h/.gitconfig"
DHOME="$h"
doc "$d"
DHOME="$GOODHOME"
ID_FIX='git config --global user.name "<your name>" && git config --global user.email "<your email>"'
expect_bad "09a no git identity" MISSING 'git user\.name and user\.email' "$ID_FIX"
cover "git identity"
d="$(fixture id-email)"
h="$(home_copy id-email)"
printf '[user]\n\tname = fixture\n' >"$h/.gitconfig"
DHOME="$h"
doc "$d"
DHOME="$GOODHOME"
expect_bad "09b only user.email missing" MISSING 'git user\.email' "$ID_FIX"
d="$(fixture id-local)"
h="$(home_copy id-local)"
rm -f -- "$h/.gitconfig"
"$GIT" -C "$d" config user.name local
"$GIT" -C "$d" config user.email local@example.invalid
DHOME="$h"
doc "$d"
DHOME="$GOODHOME"
expect_ok "09c an identity in the repo's own config counts"
d="$(fixture tmp-gone)"
DTMP="$TMP/does-not-exist"
doc "$d"
DTMP="$STAGE_TMP"
expect_bad "09d TMPDIR is not a directory" "WRONG VALUE" 'temp dir' "unset TMPDIR, or point it at a writable directory"
d="$(fixture tmp-ro)"
mkdir -p "$TMP/x/ro"
chmod 555 "$TMP/x/ro"
DTMP="$TMP/x/ro"
doc "$d"
DTMP="$STAGE_TMP"
expect_bad "09e TMPDIR is not writable" "WRONG VALUE" 'temp dir' "unset TMPDIR, or point it at a writable directory"
chmod 755 "$TMP/x/ro"
cover "temp dir"
d="$(fixture platform)"
b="$(farm platform uname)"
stub "$b/uname" -m aarch64
DPATH="$b"
doc "$d"
DPATH="$BIN"
[ "$RC" -ne 0 ] && [ "$(bad_count)" = 1 ] && grep -q 'no fix command exists, see INSTALL.md' < <(line_for "WRONG VALUE" 'platform aarch64')
check "09f another architecture fails, and says no fix command exists" $?
cover platform
# Masks that need a mount namespace: nothing here touches the real files.
masked() { # masked <fixture> <bwrap args...> -- [VAR=value...]: make doctor; sets OUT, RC
  local d="$1"
  shift
  local args=()
  while [ "$1" != -- ]; do args+=("$1"); shift; done
  shift
  OUT="$(cd "$d" && "$BWRAP" --ro-bind / / --dev /dev --proc /proc --bind "$TMP" "$TMP" "${args[@]}" --unshare-net --die-with-parent --new-session --chdir "$d" \
    env -i PATH="$DPATH" HOME="$DHOME" TMPDIR="$DTMP" LC_ALL=C "$@" "$MAKE" doctor 2>&1)"
  RC=$?
}
d="$(fixture ca-gone)"
masked "$d" --tmpfs /etc/ssl --
expect_bad "09g the CA store is missing" MISSING 'CA store' "sudo apt-get install -y ca-certificates"
cover "CA store"
# git on PATH, but not where the graph targets look. A private copy keeps it runnable.
d="$(fixture git-elsewhere)"
b="$(farm git-elsewhere git)"
cp "$(readlink -f "$GIT")" "$b/git"
DPATH="$b"
masked "$d" --ro-bind /dev/null "$(readlink -f "$GIT")" --
DPATH="$BIN"
expect_bad "09h git on PATH but not in /usr/bin:/bin" MISSING 'git in /usr/bin:/bin' "sudo apt-get install -y git"
# uid 0 in a user namespace is root to every check doctor makes (ADR-0058).
d="$(fixture as-root)"
masked "$d" --unshare-user --uid 0 --gid 0 --
expect_bad "09h1 running as root fails, distinguishing system packages from project setup" "WRONG VALUE" 'running as root' "run make doctor again from your regular user account (INSTALL.md)"
cover user

# Every item in the golden run has a case above.
uncovered=""
items=0
while IFS= read -r line; do
  case "$line" in OK*) ;; *) continue ;; esac
  items=$((items + 1))
  id="$(item_id "$line")"
  case "$COVERED" in *" $id "*) ;; *) uncovered="$uncovered [$id]" ;; esac
done <<<"$GOLDEN"
[ "$items" -gt 0 ] && [ -z "$uncovered" ]
check "09i every item in the golden run has a case${uncovered:+ (none for:$uncovered)}" $?
group_end 09

# --- 10 fix text ---------------------------------------------------------------------
for name in gitleaks uv markdownlint-cli2; do
  block="$(block_for "$name")"
  [ -n "$block" ] && sh -n -c "$block" 2>/dev/null
  check "10a $name: INSTALL.md's block, on one line, is valid shell" $?
  [ "$(awk -v k="<!-- doctor-fix: $name -->" '$0==k{print "y"}' "$GUIDE")" = y ]
  check "10b $name: exactly one marker in INSTALL.md" $?
done
# Everything a bare clone is told to run.
d="$(fixture bare)"
h="$(home_copy bare)"
rm -rf -- "$h/.local" "$h/.npm-global" "$d/.venv" "$d/.codegraph" "$d/$GT/bin"
"$GIT" -C "$d" config --unset core.hooksPath
DHOME="$h"
doc "$d"
DHOME="$GOODHOME"
[ "$RC" -ne 0 ]
check "10c a bare clone fails" $?
bare_fixes="$(sed -n 's/.* - fix: //p' <<<"$OUT")"
syntax=0
for want in "make hooks" "make dev" "make graph-install" "make graph-refresh" "$BLOCK_GITLEAKS" "$BLOCK_UV" "$BLOCK_MDL"; do
  grep -qxF -- "$want" <<<"$bare_fixes" || { syntax=1; echo "        not told to run: $want"; }
done
check "10d a bare clone is told every per-clone and per-user step" "$syntax"
syntax=0
fixes=0
while IFS= read -r f; do
  [ -z "$f" ] || fixes=$((fixes + 1))
  sh -n -c "$f" 2>/dev/null || { syntax=1; echo "        not valid shell: $f"; }
done <<<"$bare_fixes"
[ "$fixes" -gt 0 ] || syntax=1
check "10e every printed fix is valid shell" "$syntax"
[ "$(grep -n -m1 -F "$BLOCK_UV" <<<"$OUT" | cut -d: -f1)" -lt "$(grep -n -m1 -F ' - fix: make dev' <<<"$OUT" | cut -d: -f1)" ] &&
  [ "$(grep -n -m1 -F ' - fix: make dev' <<<"$OUT" | cut -d: -f1)" -lt "$(grep -n -m1 -F ' - fix: make graph-install' <<<"$OUT" | cut -d: -f1)" ] &&
  [ "$(grep -n -m1 -F ' - fix: make graph-install' <<<"$OUT" | cut -d: -f1)" -lt "$(grep -n -m1 -F ' - fix: make graph-refresh' <<<"$OUT" | cut -d: -f1)" ]
check "10f the fixes print in an order that works: uv, make dev, graph-install, graph-refresh" $?
d="$(fixture block-gone)"
sed -i '/<!-- doctor-fix: uv -->/d' "$d/INSTALL.md"
doc "$d"
expect_bad "10g a missing block fails even with the tool fine" STALE "INSTALL.md has no <!-- doctor-fix: uv --> block" "git restore INSTALL.md"
d="$(fixture block-pin)"
sed -i 's/gitleaks_8\.[0-9.]*_linux/gitleaks_0.0.1_linux/g; s/download\/v8\.[0-9.]*\//download\/v0.0.1\//; s/gitleaks_8\.[0-9.]*_/gitleaks_0.0.1_/g' "$d/INSTALL.md"
doc "$d"
expect_bad "10h a block that does not name its pin fails" STALE "INSTALL.md's gitleaks block does not name the pin $P_GITLEAKS" "update that block to $P_GITLEAKS and its checksum (ADR-0017)"
d="$(fixture block-setup)"
rm -f -- "$d/INSTALL.md"
doc "$d"
[ "$RC" -ne 0 ] && [ "$(grep -cE '^STALE +INSTALL.md has no' <<<"$OUT")" = 3 ]
check "10i no INSTALL.md at all fails three times" $?
group_end 10

# --- 11 read-only ---------------------------------------------------------------------
TRACE_SET="creat,open,openat,openat2,mkdir,mkdirat,rmdir,unlink,unlinkat,rename,renameat,renameat2,symlink,symlinkat,link,linkat,chmod,fchmod,fchmodat,chown,fchown,fchownat,lchown,truncate,ftruncate,utimensat,mknod,mknodat,setxattr,lsetxattr,fsetxattr,connect"
WRITE_RE='O_WRONLY|O_RDWR|O_CREAT|^[0-9]+ +(creat|mkdir|mkdirat|rmdir|unlink|unlinkat|rename|renameat|renameat2|symlink|symlinkat|link|linkat|chmod|fchmod|fchmodat|chown|fchown|fchownat|lchown|truncate|ftruncate|utimensat|mknod|mknodat|setxattr|lsetxattr|fsetxattr)\('
# Only a successful call counts: bandit and npm try a mkdir under HOME=/dev/null.
# The stubs' call log is this harness writing, not doctor.
writes() { grep -E "$WRITE_RE" "$1" | grep -vE ' = -1 E[A-Z]+' | grep -vE '"/dev/(null|tty)"' | grep -vF "\"$USED\""; }
connects() { grep -E 'connect\(.*AF_INET' "$1"; }
fx_state() { # a fixture's full state
  (cd "$1" && find . -path ./.git/index -prune -o -printf '%p %y %m %s %T@\n' | LC_ALL=C sort)
}
G11="$(fixture readonly)"
H11="$(home_copy readonly)"
E11="$TMP/x/empty"
mkdir -p "$E11"
state="$(fx_state "$G11")"
hstate="$(fx_state "$H11")"
DHOME="$H11"
DTMP="$E11"
OUT="$(cd "$G11" && env -i PATH="$DPATH" HOME="$DHOME" TMPDIR="$DTMP" LC_ALL=C "$STRACE" -f -qq -e "trace=$TRACE_SET" -o "$TMP/x/trace" "$MAKE" doctor 2>&1)"
RC=$?
expect_ok "11a under strace: every item OK"
w="$(writes "$TMP/x/trace")"
if [ -z "$w" ]; then pass "11b under strace: no successful write syscall outside /dev/null"; else fail "11b under strace: it wrote"; printf '%s\n' "$w" | head -10 | sed 's/^/        /'; fi
c="$(connects "$TMP/x/trace")"
if [ -z "$c" ]; then pass "11c under strace: no AF_INET or AF_INET6 connect"; else fail "11c under strace: it connected"; printf '%s\n' "$c" | head -10 | sed 's/^/        /'; fi
[ -s "$TMP/x/trace" ] && grep -qF 'pyvenv.cfg' "$TMP/x/trace"
check "11d (companion) the trace really saw the run" $?
sealed() { # sealed <cwd> [--bind dir]: a read-only root and no network; sets OUT, RC
  local cwd="$1"
  shift
  OUT="$("$BWRAP" --ro-bind / / --dev /dev --proc /proc "$@" --unshare-net --die-with-parent --new-session --chdir "$cwd" \
    env -i PATH="$DPATH" HOME="$DHOME" TMPDIR="$DTMP" LC_ALL=C "$MAKE" doctor 2>&1)"
  RC=$?
}
sealed "$G11" --bind "$E11" "$E11"
expect_ok "11e sealed, read-only root, no network, one empty writable TMPDIR: every item OK"
[ -z "$(find "$E11" -mindepth 1 -print -quit)" ]
check "11f ... and that TMPDIR stays empty" $?
sealed "$G11"
[ "$RC" -ne 0 ] && [ "$(bad_count)" = 1 ] && grep -qE '^WRONG VALUE +temp dir' <<<"$OUT" && [ "$(grep -cE '^OK ' <<<"$OUT")" -gt 30 ]
check "11g sealed, nothing writable at all: only the temp dir item notices" $?
[ "$(fx_state "$G11")" = "$state" ]
check "11h the fixture is unchanged, metadata and all" $?
[ "$(fx_state "$H11")" = "$hstate" ]
check "11i the caller's HOME is unchanged" $?
[ -z "$(find "$G11" -name __pycache__ -print -quit)" ]
check "11j no bytecode appeared" $?
DHOME="$GOODHOME"
DTMP="$STAGE_TMP"
"$BWRAP" --ro-bind / / --dev /dev --proc /proc --unshare-net --die-with-parent --new-session sh -c "touch '$G11/x'" 2>/dev/null
[ "$?" -ne 0 ] && [ ! -e "$G11/x" ]
check "11k (companion) that sandbox really blocks a write" $?
[ "$("$BWRAP" --ro-bind / / --dev /dev --proc /proc --unshare-net --die-with-parent --new-session tail -n +3 /proc/net/dev | wc -l)" = 1 ]
check "11l (companion) that sandbox has only a loopback interface" $?
group_end 11

# --- 12 environment ---------------------------------------------------------------------
d="$(fixture env-noise)"
doc "$d" PYTHONHOME=/nonexistent PYTHONPATH=/nonexistent UV_NO_CACHE=1 UV_PYTHON=/nonexistent GIT_DIR=/nonexistent GIT_WORK_TREE=/nonexistent \
  GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=core.hooksPath GIT_CONFIG_VALUE_0=/nonexistent GIT_CONFIG_PARAMETERS="'core.hookspath=/nonexistent'" \
  NODE_OPTIONS=--bad npm_config_prefix=/nonexistent XDG_CONFIG_HOME=/nonexistent PIP_INDEX_URL=http://127.0.0.1:9/
expect_ok "12a the caller's PYTHON*, UV_*, GIT_*, NODE_OPTIONS, npm_config_* and PIP_* change no verdict"
d="$(fixture env-exact)"
cat >"$d/.venv/bin/ruff" <<EOF
#!/bin/sh
env >"$LOG/ruff-env"
echo "ruff $P_RUFF"
EOF
doc "$d" SECRET_THING=1 PYTHONPATH=/x
sed 's/=.*//' "$LOG/ruff-env" | grep -vE '^(_|OLDPWD|PWD)$' | LC_ALL=C sort | tr '\n' ' ' >"$TMP/x/env-names"
[ "$(cat "$TMP/x/env-names")" = "GIT_OPTIONAL_LOCKS HOME LANG LC_ALL PATH PYTHONDONTWRITEBYTECODE TMPDIR XDG_CACHE_HOME " ]
check "12b a child's environment is exactly the listed one (got: $(cat "$TMP/x/env-names"))" $?
grep -qxF 'HOME=/dev/null' "$LOG/ruff-env" && grep -qxF 'TMPDIR=/dev/null' "$LOG/ruff-env" && grep -qxF 'XDG_CACHE_HOME=/dev/null' "$LOG/ruff-env" && grep -qxF 'PYTHONDONTWRITEBYTECODE=1' "$LOG/ruff-env"
check "12c a child can create nothing under HOME, TMPDIR or the cache, and writes no bytecode" $?
group_end 12

# --- 13 make channels ---------------------------------------------------------------------
d="$(fixture channels)"
refused() { # refused <case> [VAR=value...] [-- make args]
  local name="$1"
  shift
  doc "$d" "$@"
  if [ "$RC" -eq 2 ] && has "doctor: FAIL - refused:" && [ "$(grep -cE '^OK ' <<<"$OUT")" = 0 ] && ! has "doctor: OK"; then
    pass "13 refused before anything runs: $name"
  else
    fail "13 refused before anything runs: $name (exit $RC)"
    show
  fi
}
for flag in -n --just-print --dry-run --recon -t --touch -q --question -i --ignore-errors -e --environment-overrides; do
  refused "$flag" -- "$flag"
done
refused "MAKEFLAGS=i" MAKEFLAGS=i
refused "MAKEFLAGS=n" MAKEFLAGS=n
refused "GNUMAKEFLAGS=-n" GNUMAKEFLAGS=-n
refused "UV_VERSION=9 on the command line" -- UV_VERSION=9
refused "HOME=/x on the command line" -- HOME=/x
refused "MAKEFLAGS=UV_VERSION=9" MAKEFLAGS=UV_VERSION=9
refused "-e with UV_VERSION in the environment" UV_VERSION=9 -- -e
refused "--eval=.IGNORE:" -- --eval=.IGNORE:
printf 'PLAIN := 1\n' >"$TMP/x/plain.mk"
refused "MAKEFILES=<file>" MAKEFILES="$TMP/x/plain.mk"
refused "a second -f" -- -f Makefile -f "$TMP/x/plain.mk"
for setting in SHELL=/bin/true .SHELLFLAGS=-nc; do
  doc "$d" -- "$setting"
  expect_ok "13 inert, pinned: $setting on the command line"
done
d2="$(fixture channels-k)"
rm -f -- "$d2/.venv/bin/mypy"
doc "$d2" -- -k
[ "$RC" -ne 0 ] && grep -qE '^MISSING +mypy ' <<<"$OUT"
check "13 harmless: -k runs the recipe, and its failure still fails" $?
for residual in "-o doctor" "--old-file=doctor" "-W doctor" "--what-if=doctor"; do
  # shellcheck disable=SC2086
  doc "$d" -- $residual
  [ "$RC" -eq 0 ] && ! has "doctor: OK" && [ "$(grep -cE '^OK ' <<<"$OUT")" = 0 ]
  check "13 residual: $residual exits 0 with nothing run and no OK line (ADR-0017)" $?
done
d3="$(fixture channels-planted)"
printf 'doctor:\n\t@:; echo planted\n' >"$d3/GNUmakefile"
doc "$d3"
if [ "$RC" -eq 0 ] && has planted && ! has "doctor: OK"; then
  pass "13 residual: a planted GNUmakefile is another makefile, and prints no OK line (ADR-0012)"
else
  fail "13 residual: a planted GNUmakefile is another makefile, and prints no OK line (ADR-0012) (exit $RC)"
  show
fi
rm -f -- "$d3/GNUmakefile"
printf 'doctor:\n\t@:; echo replaced\n' >"$TMP/x/replace.mk"
doc "$d3" -- -f Makefile -f "$TMP/x/replace.mk"
if [ "$RC" -eq 0 ] && has replaced && ! has "doctor: OK"; then
  pass "13 residual: a later -f can replace the recipe, like an edit of this file (ADR-0012)"
else
  fail "13 residual: a later -f can replace the recipe, like an edit of this file (ADR-0012) (exit $RC)"
  show
fi
OUT="$(cd "$d" && env -i PATH="$BIN" HOME="$GOODHOME" TMPDIR="$STAGE_TMP" "$MAKE" -n verify 2>&1)"
RC=$?
[ "$RC" -eq 2 ] && has "verify: FAIL - refused:"
check "13 the existing guard on verify is unchanged" $?
OUT="$(cd "$d" && env -i PATH="$BIN" HOME="$GOODHOME" TMPDIR="$STAGE_TMP" "$MAKE" 2>&1 | head -1)"
! has "MISSING" && ! has "doctor:"
check "13 plain make still runs verify, not doctor" $?
group_end 13

# --- 14 docs ---------------------------------------------------------------------
grep -qF "gitleaks_${P_GITLEAKS}_linux_x64.tar.gz" "$GUIDE" && grep -qF "/v${P_GITLEAKS}/" "$GUIDE"
check "14a INSTALL.md's gitleaks block names GITLEAKS_VERSION" $?
grep -qF "/download/${P_UV}/" "$GUIDE"
check "14b INSTALL.md's uv block names UV_VERSION" $?
grep -qF "markdownlint-cli2-${P_MDL}.tgz" "$GUIDE"
check "14c INSTALL.md's markdownlint-cli2 block names MARKDOWNLINT_VERSION" $?
WF="$ROOT/.github/workflows/verify.yml"
sha="$(grep -E 'gitleaks\.tar\.gz" \| sha256sum' "$WF" | grep -oE '[0-9a-f]{64}' | head -1)"
[ -n "$sha" ] && grep -qF "$sha" "$GUIDE"
check "14d gitleaks' sha256 in verify.yml is the one in INSTALL.md" $?
grep -qF "markdownlint-cli2@${P_MDL}" "$WF" && grep -qF "uv==${P_UV}" "$WF" && grep -qF "gitleaks_${P_GITLEAKS}_" "$WF"
check "14e verify.yml still pins the same versions" $?
! grep -qF "pipx is the dev host's" "$WF"
check "14f verify.yml no longer says pipx is the dev host's install method" $?
! grep -qE '^\s*(- name:.*doctor|run:.*doctor)' "$WF"
check "14g CI runs no doctor step" $?
unknown=""
targets=0
for target in $(grep -oE '`make [a-z-]+`' "$GUIDE" | sed 's/`make //; s/`//' | LC_ALL=C sort -u); do
  targets=$((targets + 1))
  grep -qE "^$target:" "$MAKEFILE" || unknown="$unknown $target"
done
[ "$targets" -gt 0 ] && [ -z "$unknown" ]
check "14h every make target INSTALL.md names exists${unknown:+ (not found:$unknown)}" $?
APT="$(grep -m1 -F 'sudo apt-get install -y git' "$GUIDE")"
absent=""
for pkg in git make python3 nodejs npm curl ca-certificates ripgrep strace bubblewrap openssh-client; do
  grep -qE "( |^)$pkg( |$)" <<<"$APT" || absent="$absent $pkg"
done
[ -z "$absent" ]
check "14i every package doctor's fixes name for step 1 is in INSTALL.md's apt line${absent:+ (absent:$absent)}" $?
[ "$(grep -c 'sudo' <<<"$(sed -n '/^```sh$/,/^```$/p' "$GUIDE")")" = 2 ]
check "14j sudo appears in exactly one step, the apt lines" $?
! grep -qE 'curl[^|]*\|[[:space:]]*(sudo[[:space:]]+)?(ba)?sh' "$GUIDE"
check "14k no curl piped into a shell" $?
grep -qE '\((\.\./)?INSTALL\.md\)' "$ROOT/docs/DOWNSTREAM.md"
check "14l docs/DOWNSTREAM.md links to INSTALL.md" $?
! grep -qF 'make graph-install` and `make graph-refresh' "$ROOT/docs/DOWNSTREAM.md"
check "14m docs/DOWNSTREAM.md no longer lists the per-clone commands INSTALL.md owns" $?
! grep -qF 'not yet written' "$ROOT/PRISM.md" && grep -qF 'INSTALL.md' "$ROOT/PRISM.md" && grep -qF 'make doctor' "$ROOT/PRISM.md"
check "14n PRISM.md points at INSTALL.md and make doctor" $?
grep -qF '`make doctor`' "$ROOT/AGENTS.md" && grep -qF '`tools/prism/doctor-gate-test.sh`' "$ROOT/AGENTS.md" && grep -qF '`INSTALL.md`' "$ROOT/AGENTS.md"
check "14o AGENTS.md lists the target and the self-test" $?
grep -qE '^\| \[0017\]\(0017-.*\) \| .* \| (Proposed|Accepted) \|$' "$ROOT/docs/adr/README.md" && ls "$ROOT"/docs/adr/0017-*.md >/dev/null 2>&1
check "14p ADR-0017 exists and has its Index row" $?
grep -qE 'for f in .*INSTALL\.md' "$ROOT/tools/prism/check-structure.sh"
check "14q rule 8j reads INSTALL.md" $?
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
for l in "FAIL  snap changed" "+ ?? gate-wrote-this.txt" "+ !! ignored-dir/cache.bin" "+ AM tracked.txt" "- A  tracked.txt" "~ tracked.txt: content changed" ".venv/lib/__pycache__"; do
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

# --- 15 real tree ---------------------------------------------------------------------
REALOUT="$(cd "$ROOT" && "$STRACE" -f -qq -e "trace=$TRACE_SET" -o "$TMP/x/real-trace" "$MAKE" doctor 2>&1)"
REALRC=$?
echo "        make doctor on the real tree exited $REALRC:"
printf '%s\n' "$REALOUT" | grep -vE '^OK ' | sed 's/^/        /'
malformed="$(grep -vE '^(OK|MISSING|WRONG VERSION|WRONG VALUE|STALE) +|^doctor: (OK|FAIL) - |^make: \*\*\* ' <<<"$REALOUT" || true)"
[ -z "$malformed" ]
check "15a the real tree: well-formed output, whatever the verdict on this host" $?
w="$(writes "$TMP/x/real-trace")"
if [ -z "$w" ]; then pass "15b the real tree, real tools, under strace: no successful write"; else fail "15b the real tree: it wrote"; printf '%s\n' "$w" | head -10 | sed 's/^/        /'; fi
c="$(connects "$TMP/x/real-trace")"
if [ -z "$c" ]; then pass "15c the real tree, real tools, under strace: no AF_INET or AF_INET6 connect"; else fail "15c the real tree: it connected"; printf '%s\n' "$c" | head -10 | sed 's/^/        /'; fi
worktree_check "15d the real worktree is unchanged (git status incl. ignored, content hashes, .venv bytecode dirs)" "15d the real worktree changed during the test"
sleep 0.2
[ -z "$(ps -eo args | grep -F "$TMP" | grep -v grep || true)" ]
check "15e no fixture process is left" $?
cleanup
if [ ! -e "$TMP" ]; then
  pass "15f the temp dir is removed"
else
  fail "15f the temp dir $TMP still exists"
fi
group_end 15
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
  echo "doctor-gate-test: OK - ${N}/${N} checks passed"
  exit 0
fi
echo "doctor-gate-test: FAILED - ${FAILED} of ${N} checks failed"
exit 1
