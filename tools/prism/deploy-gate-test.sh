#!/usr/bin/env bash
#
# tools/prism/deploy-gate-test.sh — CLI self-test for the deploy hook (the
# Makefile `deploy` target, tools/prism/deploy.toml and
# tools/prism/deploy-check.py; ADR-0014).
#
# Run on demand: tools/prism/deploy-gate-test.sh   (exit 0 = all cases pass).
# Needs make, git, timeout, setsid, strace, bwrap, sha256sum, base64 and
# .venv/bin/python (make dev). It never reaches the network and never skips.
#
# Deliberately NOT chained into `make verify`. Run it after touching the deploy
# recipe, the gate guard, the checker or the declaration. Fixture cases run the
# REAL Makefile recipe (make -f <repo>/Makefile -C <fixture> deploy) against
# fixture git worktrees that hold copies of the real checker and declaration, a
# symlink to the real .venv/bin/python, and fake local steps written at run time.
# Each case asserts both the exit code and case-specific output, so a case cannot
# pass for the wrong reason; companions show that a blocked channel is real.
#
# Safety by construction:
#   - everything lives in one throwaway mktemp dir; git never searches above it
#     and fixture git ignores the global and system config; the real worktree is
#     only ever READ (group 16 compares snapshots, ignored files included);
#   - every run gets a TMPDIR and a HOME inside the temp dir, and group 14 checks
#     that the target left nothing there or in any fixture;
#   - every make run has a watchdog, so a sabotaged checker fails a case instead
#     of hanging this script;
#   - decoy credentials are random and built at run time, so no secret-shaped
#     literal exists in this file, and anything this script shows has them masked;
#   - network probes run under strace and sealed in `bwrap --unshare-net`;
#   - an EXIT trap (INT/TERM/HUP exit through it) kills any fixture process and
#     removes the temp dir, and the last case checks that it is gone.

set -uo pipefail

# make imports these two dotted names from the environment; bash cannot unset
# them, so re-run without them.
if grep -q '^\.\(SHELLFLAGS\|EXTRA_PREREQS\)=' <<<"$(env)"; then
  exec env -u .SHELLFLAGS -u .EXTRA_PREREQS bash "${BASH_SOURCE[0]}" "$@"
fi
# The caller's environment must not steer make, git or Python here; the target
# scrubs its own (group 09 sets these on purpose).
for v in $(env | sed -n 's/^\(GIT_[A-Za-z0-9_]*\|PYTHON[A-Za-z0-9_]*\|DEPLOY_[A-Za-z0-9_]*\|FX_[A-Za-z0-9_]*\)=.*/\1/p'); do
  unset "$v"
done
unset MAKEFLAGS GNUMAKEFLAGS MFLAGS MAKEFILES MAKELEVEL MAKEOVERRIDES MAKECMDGOALS BASH_ENV ENV LD_PRELOAD

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(git -C "$HERE" rev-parse --show-toplevel 2>/dev/null || true)"
if [ -z "$ROOT" ]; then
  echo "deploy-gate-test: $HERE is not inside a git worktree" >&2
  exit 1
fi
MAKEFILE="$ROOT/Makefile"
CHECK="$ROOT/tools/prism/deploy-check.py"
DECL="$ROOT/tools/prism/deploy.toml"
PROJECT="$ROOT/tools/prism/project.toml"
ORCH="$ROOT/ORCHESTRATOR.md"
AGENTS="$ROOT/AGENTS.md"
PY="$ROOT/.venv/bin/python"
for f in "$MAKEFILE" "$CHECK" "$DECL" "$PROJECT" "$ORCH" "$AGENTS"; do
  if [ ! -f "$f" ]; then
    echo "deploy-gate-test: $f not found" >&2
    exit 1
  fi
done
for t in make git timeout setsid strace bwrap sha256sum base64; do
  if ! command -v "$t" >/dev/null 2>&1; then
    echo "deploy-gate-test: $t not found on PATH (needed: make, git, timeout, setsid, strace, bwrap, sha256sum, base64)" >&2
    exit 1
  fi
done
if [ ! -x "$PY" ]; then
  echo "deploy-gate-test: $PY not found - run make dev first" >&2
  exit 1
fi
MAKE="$(command -v make)"
TIMEOUT="$(command -v timeout)"
SETSID="$(command -v setsid)"
STRACE="$(command -v strace)"
BWRAP="$(command -v bwrap)"
GITBIN="$(command -v git)"
WATCHDOG=30

TMP="$(mktemp -d "${TMPDIR:-/tmp}/deploy-gate-test.XXXXXX")" || exit 1
export GIT_CEILING_DIRECTORIES="$TMP"

# fixture_pids: every process running in a fixture (steps run from their root).
fixture_pids() {
  local p cwd
  for p in /proc/[0-9]*; do
    cwd="$(readlink "$p/cwd" 2>/dev/null)" || continue
    case "$cwd" in
    "$TMP/fx/"*) printf ' %s' "${p#/proc/}" ;;
    esac
  done
}
cleanup() {
  if [ -n "${TMP:-}" ] && [ -d "$TMP" ]; then
    local pid
    for pid in $(fixture_pids); do kill -9 "$pid" 2>/dev/null; done
    rm -rf -- "$TMP"
  fi
}
# --- completion ledger (ROADMAP Session 1.30) ----------------------------------
# PLAN is every case group with its exact case count, in run order. The case body
# below is ONE top-level command: bash answers a fatal arithmetic error by discarding
# the current top-level command and running on with the next, so this makes such an
# error skip the rest of the body, not one loop. The verdict compares what ran with
# PLAN, and only an exact match can print OK.
PLAN="00:8 01:3 02:68 03:6 04:4 05:9 06:18 07:20 08:14 09:10 10:40 11:14 12:252 13:6 14:11 15:5 guard:12 16:11"
SELF_NAME="deploy-gate-test"
ONLY_GROUP=""
if [ "${1:-}" = "--group" ]; then
  if [ "$#" -ne 2 ] || [ "$2" != "00" ]; then
    echo "$SELF_NAME: usage: deploy-gate-test.sh [--group 00]" >&2
    exit 2
  fi
  ONLY_GROUP="$2"
elif [ "$#" -ne 0 ]; then
  echo "$SELF_NAME: usage: deploy-gate-test.sh [--group 00]" >&2
  exit 2
fi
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

# Every run below makes its temp dir here, with this HOME; group 14 checks that
# both are left empty.
STAGE_TMP="$TMP/stage-tmp"
CALLER_HOME="$TMP/caller-home"
ORDER="$TMP/order"
TRACE="$TMP/trace.log"
X="$TMP/x"
mkdir -p "$STAGE_TMP" "$CALLER_HOME" "$TMP/fx" "$TMP/empty-bin" "$X/other" "$X/fakebin"
export TMPDIR="$STAGE_TMP"
printf '.IGNORE:\n' >"$X/ignore.mk"
printf 'override MAKEFILES :=\nMAKEFILE_LIST :=\n.IGNORE:\n' >"$X/hide-override.mk"
printf 'undefine MAKEFILES\nMAKEFILE_LIST :=\n.IGNORE:\n' >"$X/hide-undefine.mk"
printf 'MAKEFILE_LIST :=\n.IGNORE:\n' >"$X/hide-list.mk"
printf '.PHONY: deploy\ndeploy:\n\t@echo other-makefile-ran\n' >"$X/other/Makefile"
sed 's/^override GATE_GOALS := verify secrets-history deploy$/override GATE_GOALS := verify secrets-history/' "$MAKEFILE" >"$X/unguarded.mk"

snapshot() {
  git -C "$ROOT" --no-optional-locks status --porcelain --untracked-files=all --ignored 2>&1
  (cd "$ROOT" && git --no-optional-locks ls-files -z -c -o --exclude-standard | xargs -0 -r sha256sum 2>/dev/null)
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
FAKES=()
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
mask() {
  local s="$1" f
  for f in "${FAKES[@]}"; do s="${s//"$f"/<fake>}"; done
  printf '%s\n' "$s"
}
show() { mask "$OUT" | tail -30 | cut -c1-300 | sed 's/^/        /'; }
# contains <text> <needle>: a fixed-string match with no pipe, so a large text
# cannot make the writer die of SIGPIPE under pipefail when grep -q stops early.
contains() {
  case "$1" in
  *"$2"*) return 0 ;;
  *) return 1 ;;
  esac
}
has() { contains "$OUT" "$1"; }

# rnd <bytes>: random hex; every decoy is built here at run time.
rnd() { head -c "$1" /dev/urandom | od -An -tx1 | tr -d ' \n'; }
fake() { # fake <bytes>: a decoy, in REPLY, registered for masking
  REPLY="$(rnd "$1")"
  FAKES+=("$REPLY")
}

# fgit <args>: git for fixtures, with no global or system config.
fgit() { GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 git "$@"; }

# commit <dir>: commit everything in a fixture.
commit() {
  fgit -C "$1" add -A &&
    fgit -C "$1" -c user.name=deploy-gate-test -c user.email=deploy-gate-test@example.invalid \
      -c commit.gpgsign=false -c core.hooksPath=/dev/null commit -q --allow-empty -m fixture
}

# write <file>: stdin to a fixture file, making its directory.
write() {
  mkdir -p "$(dirname "$1")"
  cat >"$1"
}

# fixture <name>: a git worktree with the real checker and target = false,
# committed; prints its path.
fixture() {
  local t="$TMP/fx/$1"
  mkdir -p "$t/tools/prism" "$t/tools/deploy" "$t/.venv/bin"
  cp "$CHECK" "$t/tools/prism/deploy-check.py"
  cp "$DECL" "$t/tools/prism/deploy.toml"
  ln -s "$PY" "$t/.venv/bin/python"
  printf '.venv/\n.env\n.env.local\n' >"$t/.gitignore"
  fgit -c init.defaultBranch=master -C "$t" init -q
  commit "$t"
  printf '%s' "$t"
}

# step <dir> <name> [sh body]: a fake local step that records its name in the
# order file, then runs the body.
step() {
  printf '#!/bin/sh\necho "ran %s"\necho %s >>"%s"\n%s\n' "$2" "$2" "$ORDER" "${3:-}" | write "$1/tools/deploy/$2"
  chmod 755 "$1/tools/deploy/$2"
}
chain() { # chain <dir>: the steps pre, one, two, health, all passing
  local s
  for s in pre one two health; do step "$1" "$s"; done
}
act_decl() { # act_decl <dir> [pass_env items] [limit]: the chain, declared
  cat >"$1/tools/prism/deploy.toml" <<EOF
[deploy]
target = true
pass_env = [${2:-}]

[[deploy.preflight]]
name = "pre"
argv = ["tools/deploy/pre"]
timeout = ${3:-20}

[[deploy.step]]
name = "one"
argv = ["tools/deploy/one"]
timeout = ${3:-20}

[[deploy.step]]
name = "two"
argv = ["tools/deploy/two"]
timeout = ${3:-20}

[[deploy.postflight]]
name = "health"
argv = ["tools/deploy/health"]
timeout = ${3:-20}
EOF
}
single() { # single <dir> <argv as TOML> [limit] [pass_env items]: one real step
  cat >"$1/tools/prism/deploy.toml" <<EOF
[deploy]
target = true
pass_env = [${4:-}]

[[deploy.preflight]]
name = "pre"
argv = ["true"]
timeout = 10

[[deploy.step]]
name = "one"
argv = $2
timeout = ${3:-10}

[[deploy.postflight]]
name = "health"
argv = ["true"]
timeout = 10
EOF
}
reset_order() { rm -f "$ORDER"; }
order() { if [ -f "$ORDER" ]; then tr '\n' ' ' <"$ORDER" | sed 's/ $//'; fi; }

# m <dir> [VAR=value ...] -- <make args>: the real Makefile against <dir>, with
# the given extra environment and make args; sets OUT, RC.
m() {
  local d="$1"
  shift
  local envs=()
  while [ "$#" -gt 0 ] && [ "$1" != "--" ]; do
    envs+=("$1")
    shift
  done
  [ "$#" -gt 0 ] && shift
  OUT="$(cd "$TMP" && "$TIMEOUT" -k 5 "$WATCHDOG" env HOME="$CALLER_HOME" TMPDIR="$STAGE_TMP" "${envs[@]}" "$MAKE" -s --no-print-directory -f "$MAKEFILE" -C "$d" "$@" 2>&1)"
  RC=$?
}
# stage <dir> [VAR=value ...]: as m, for the deploy goal.
stage() {
  local d="$1"
  shift
  m "$d" "$@" -- deploy
}
# bare <make args>: make with no -f or -C of ours; sets OUT, RC.
bare() {
  OUT="$(cd "$TMP" && "$TIMEOUT" -k 5 "$WATCHDOG" env HOME="$CALLER_HOME" TMPDIR="$STAGE_TMP" "$MAKE" --no-print-directory "$@" 2>&1)"
  RC=$?
}
# traced <file args...>: as stage under strace, writing $TRACE.
traced() { # traced <dir> <strace filter> [VAR=value ...]
  local d="$1" filter="$2"
  shift 2
  (cd "$TMP" && "$TIMEOUT" -k 5 "$WATCHDOG" env HOME="$CALLER_HOME" TMPDIR="$STAGE_TMP" "$@" \
    "$STRACE" -f -qq -s 65536 -e "trace=$filter" -o "$TRACE" \
    "$MAKE" -s --no-print-directory -f "$MAKEFILE" -C "$d" deploy >/dev/null 2>&1)
}
# sealed <cmd...>: no network at all, a read-only root, $TMP writable.
sealed() {
  (cd "$TMP" && "$BWRAP" --unshare-net --ro-bind / / --bind "$TMP" "$TMP" --dev /dev --tmpfs /dev/shm --proc /proc "$@")
}

# expect <case> <0|nonzero> <needle>...: assert RC and every needle in OUT. A
# needle starting with ! must be absent; one starting with != must not be a whole
# line (make --trace prints the recipe, so its text can appear inside an echo).
expect() {
  local name="$1" want="$2" ok=1 needle
  shift 2
  if [ "$want" = 0 ]; then
    [ "$RC" -eq 0 ] || ok=0
  else
    [ "$RC" -ne 0 ] || ok=0
  fi
  for needle in "$@"; do
    case "$needle" in
    '!='*) if grep -qxF -- "${needle#!=}" <<<"$OUT"; then ok=0; fi ;;
    '!'*) if has "${needle#!}"; then ok=0; fi ;;
    *) has "$needle" || ok=0 ;;
    esac
  done
  if [ "$ok" -eq 1 ]; then
    pass "$name"
  else
    fail "$name: want exit $want and every needle, got exit $RC"
    show
  fi
}
# expect_order <case> <wanted order>
expect_order() {
  if [ "$(order)" = "$2" ]; then
    pass "$1"
  else
    fail "$1: ran [$(order)], want [$2]"
  fi
}

# leftover: fixture processes; polls up to 5 s for them to go.
leftover() {
  local tries=0 found
  while :; do
    found="$(fixture_pids)"
    if [ -z "$found" ] || [ "$tries" -ge 10 ]; then
      printf '%s' "$found"
      return
    fi
    tries=$((tries + 1))
    sleep 0.5
  done
}
killall_fixture() {
  local pid
  for pid in $(fixture_pids); do kill -9 "$pid" 2>/dev/null; done
  sleep 0.1
}
# empty_stage: the target removed its temp dir; polls up to 5 s.
empty_stage() {
  local tries=0
  while [ -n "$(ls -A "$STAGE_TMP")" ] && [ "$tries" -lt 10 ]; do
    tries=$((tries + 1))
    sleep 0.5
  done
  [ -z "$(ls -A "$STAGE_TMP")" ]
}

# tree_state <dir>: every path and file hash in a fixture (not .git).
tree_state() {
  (cd "$1" && find . -path ./.git -prune -o -print | LC_ALL=C sort &&
    find . -path ./.git -prune -o -type f -print0 | LC_ALL=C sort -z | xargs -0 -r sha256sum)
}

NO_TARGET="deploy-check: no deploy target declared (tools/prism/deploy.toml: target = false): no step ran, nothing was deployed"
OK_LINE="deploy: OK - tools/prism/deploy.toml holds (ADR-0014)"
FAIL_LINE="deploy: FAIL - tools/prism/deploy.toml does not hold, or a deploy step did not pass (listed above; ADR-0014)"
ALL4="4 of 4 steps ran in order and passed"
ALL3="3 of 3 steps ran in order and passed"
CRED="looks like a credential (value not shown)"
DF="tools/prism/deploy.toml"
ACT_BASE='[deploy]
target = true
pass_env = []

[[deploy.preflight]]
name = "pre"
argv = ["true"]
timeout = 5

[[deploy.step]]
name = "one"
argv = ["true"]
timeout = 5

[[deploy.postflight]]
name = "health"
argv = ["true"]
timeout = 5
'
act_text() { printf '%s' "$ACT_BASE" | sed "$1"; }

# --- 00 shape -----------------------------------------------------------------

grep -qxF 'override GATE_GOALS := verify secrets-history deploy' "$MAKEFILE"
check "00a Makefile: deploy is a gate goal (the GATE_GOALS line)" $?

RECIPE="$(awk '/^deploy:$/{f=1;next} f&&/^$/{f=0} f' "$MAKEFILE")"
ok=0
for want in '$(words $(MAKEFILE_LIST))' 'env -0 | env -i PATH=/usr/bin:/bin' '"$(DEPLOY_PYTHON)" -I -B "$(DEPLOY_CHECK)" run "$$tmp" "$$git"' 'echo "$@: OK - tools/prism/deploy.toml holds (ADR-0014)"' "trap 'rm -rf -- \"\$\$tmp\"' EXIT"; do
  contains "$RECIPE" "$want" || {
    ok=1
    echo "        the recipe lacks: $want"
  }
done
for want in 'override DEPLOY_PYTHON := .venv/bin/python' 'override DEPLOY_CHECK := tools/prism/deploy-check.py' 'deploy: override SHELL := /bin/sh' 'deploy: override .SHELLFLAGS := -c'; do
  grep -qxF -- "$want" "$MAKEFILE" || {
    ok=1
    echo "        the Makefile lacks the line: $want"
  }
done
check "00b the recipe: one Makefile only, env -i with the environment on stdin, the checker at -I -B, the temp dir trap; override variables and pinned shell" $ok

"$PY" -I -B -c 'import sys, tomllib; sys.exit(0 if tomllib.load(open(sys.argv[1], "rb")) == {"deploy": {"target": False}} else 1)' "$DECL"
check "00c the real tools/prism/deploy.toml is exactly [deploy] target = false" $?

[ ! -x "$CHECK" ] && [ "$(head -c 2 "$CHECK")" != '#!' ] && [ -x "$HERE/deploy-gate-test.sh" ]
check "00d the checker is not executable and has no shebang; this self-test is executable" $?

STEP_N="$(grep -E '^[[:space:]]+n\. ' "$ORCH")"
STEP_T2="$(grep -E '^[[:space:]]+t\.2 ' "$ORCH")"
ok=0
for want in 'make deploy' 'tools/prism/deploy.toml' 'ADR-0014' 'deploy: OK'; do
  contains "$STEP_N" "$want" || {
    ok=1
    echo "        ORCHESTRATOR.md step n lacks: $want"
  }
done
if contains "$STEP_N" 'no-op'; then
  ok=1
  echo "        ORCHESTRATOR.md step n still says no-op"
fi
for want in 'AGENTS.md' 'ritual 2' 'N/A because'; do
  contains "$STEP_T2" "$want" || {
    ok=1
    echo "        ORCHESTRATOR.md step t.2 lacks: $want"
  }
done
check "00e ORCHESTRATOR.md steps n and t.2 name the real target and the ritual" $ok

ritual2_check() { # ritual2_check <agents.md> <project.toml>
  local agents="$1" proj="$2" ok=0 want tpl
  tpl="$("$PY" -I -B -c 'import sys, tomllib; d = tomllib.load(open(sys.argv[1], "rb")); print(1 if str(d.get("repo", "")) in str(d.get("inherited_names", "")).split() else 0)' "$proj" 2>/dev/null || echo 1)"
  for want in '**Side-effect inspection (ORCHESTRATOR.md t.2).**' '**The store:**' '**Two saves:**' '**A direct read after each save:**' '**The comparison:**' '**The evidence:**' 'N/A because' '## After the commit: `make deploy`'; do
    grep -qF -- "$want" "$agents" || {
      ok=1
      echo "        AGENTS.md lacks: $want"
    }
  done
  if [ "$tpl" = 1 ]; then
    grep -qF -- 'N/A because the base repo writes to no store' "$agents" || {
      ok=1
      echo "        AGENTS.md lacks: N/A because the base repo writes to no store"
    }
  fi
  return "$ok"
}
ritual2_check "$AGENTS" "$PROJECT"
check "00f AGENTS.md holds ritual 2's five required items, N/A guidance and the deploy section" $?
R2="$TMP/r2"
mkdir -p "$R2"
sed 's/The base repo reports: "N\/A because the base repo writes to no store:.*"/This project writes to SQLite (`sqlite3 app.db "SELECT * FROM items"`). Report "N\/A because ..." when a change writes nothing./' "$AGENTS" >"$R2/copy-agents.md"
printf 'repo = "R2copy"\ninherited_names = "R2tpl"\n' >"$R2/copy-project.toml"
printf 'repo = "R2tpl"\ninherited_names = "R2tpl"\n' >"$R2/tpl-project.toml"
ritual2_check "$R2/copy-agents.md" "$R2/copy-project.toml"
check "00g a copy's AGENTS.md naming a store (without the base-repo N/A sentence) passes" $?
r2_tpl=1
ritual2_check "$R2/copy-agents.md" "$R2/tpl-project.toml" >/dev/null 2>&1 || r2_tpl=0
sed '/\*\*The store:\*\*/d' "$R2/copy-agents.md" >"$R2/no-store.md"
r2_nostore=1
ritual2_check "$R2/no-store.md" "$R2/copy-project.toml" >/dev/null 2>&1 || r2_nostore=0
sed 's/N\/A because/not applicable because/g' "$R2/copy-agents.md" >"$R2/no-na.md"
r2_nona=1
ritual2_check "$R2/no-na.md" "$R2/copy-project.toml" >/dev/null 2>&1 || r2_nona=0
[ "$r2_tpl" -eq 0 ] && [ "$r2_nostore" -eq 0 ] && [ "$r2_nona" -eq 0 ]
check "00h the template still requires the base-repo N/A sentence, and a copy still requires the five items and N/A because" $?
group_end 00
if [ -z "$ONLY_GROUP" ]; then

# --- 01 no target -------------------------------------------------------------

D="$(fixture none)"
stage "$D"
expect "01a target = false passes and says that no step ran and nothing was deployed" 0 "$NO_TARGET" "$OK_LINE"

traced "$D" execve,connect,sendto,sendmsg
RAN="$(sed -n 's/^[0-9]* *execve("\([^"]*\)".* = 0$/\1/p' "$TRACE" | xargs -r -n1 basename | sort -u | tr '\n' ' ')"
ok=0
[ -n "$RAN" ] || ok=1
for name in $RAN; do
  case "$name" in
  make | sh | dash | env | git | mktemp | mkdir | rm | python | python3 | python3.*) ;;
  *)
    ok=1
    echo "        unexpected program: $name"
    ;;
  esac
done
grep -qE 'AF_INET6?' "$TRACE" && ok=1
check "01b the no-target path runs only make, sh, env, mktemp, mkdir, rm, python and git, and makes no network call (strace; ran: $RAN)" $ok

cp "$DECL" "$TMP/decl.copy"
rm "$D/$DF"
stage "$D"
expect "01c no declaration blocks" nonzero "tools/prism/deploy.toml not found: it must declare whether this project has a deploy target" "$FAIL_LINE" "!$OK_LINE"
group_end 01
cp "$TMP/decl.copy" "$D/$DF"

# --- 02 declaration -----------------------------------------------------------

D="$(fixture decl)"
decl() { printf '%s' "$1" >"$D/$DF"; }

decl ''
stage "$D"
expect "02a an empty declaration blocks" nonzero "must hold exactly one table, [deploy] (found: nothing)" "$FAIL_LINE"
decl 'not toml ['
stage "$D"
expect "02b text that is not TOML blocks" nonzero "is not valid TOML"
decl $'[other]\nx = 1\n'
stage "$D"
expect "02c a table other than [deploy] blocks" nonzero "must hold exactly one table, [deploy] (found: other)"
decl $'[deploy]\ntarget = false\n[other]\nx = 1\n'
stage "$D"
expect "02d an extra table beside [deploy] blocks" nonzero "must hold exactly one table, [deploy] (found: deploy, other)"
decl $'target = false\n'
stage "$D"
expect "02e a bare key with no [deploy] blocks" nonzero "must hold exactly one table, [deploy]"
decl $'[deploy]\n'
stage "$D"
expect "02f [deploy] with no target blocks" nonzero "target must be true or false (a TOML boolean)"
for bad in '"false"' '0' '"true"' '1'; do
  decl $'[deploy]\ntarget = '"$bad"$'\n'
  stage "$D"
  expect "02g target = $bad blocks (only a TOML boolean counts)" nonzero "target must be true or false (a TOML boolean)"
done
decl $'[deploy]\ntarget = false\nextra = 1\n'
stage "$D"
expect "02h target = false with another key blocks" nonzero "with target = false, [deploy] allows no other key; found extra"
decl $'[deploy]\ntarget = false\npass_env = []\n'
stage "$D"
expect "02i target = false with pass_env blocks" nonzero "with target = false, [deploy] allows no other key; found pass_env"
decl $'[deploy]\ntarget = true\n'
stage "$D"
expect "02j target = true alone names every missing key and phase" nonzero "target = true needs pass_env, postflight, preflight, step" "[[deploy.preflight]] must appear" "[[deploy.step]] must appear" "[[deploy.postflight]] must appear"
decl "$(act_text 's/^pass_env = \[\]$/pass_env = []\nextra = 1/')"
stage "$D"
expect "02k target = true with an unknown key blocks" nonzero "[deploy] has unknown keys extra"
decl "$(act_text 's/^pass_env = \[\]$/pass_env = "A"/')"
stage "$D"
expect "02l pass_env that is not a list blocks" nonzero "pass_env must list at most 64 distinct variable NAMES (never a value)"
decl "$(act_text 's/^pass_env = \[\]$/pass_env = ["lower"]/')"
stage "$D"
expect "02m a pass_env name that is not a variable name blocks" nonzero "pass_env must list"
decl "$(act_text 's/^pass_env = \[\]$/pass_env = ["A=1"]/')"
stage "$D"
expect "02n a value in pass_env blocks" nonzero "pass_env must list"
decl "$(act_text 's/^pass_env = \[\]$/pass_env = ["A", "A"]/')"
stage "$D"
expect "02o a name twice in pass_env blocks" nonzero "pass_env must list"
decl "$(act_text 's/^pass_env = \[\]$/pass_env = [1]/')"
stage "$D"
expect "02p a non-string in pass_env blocks" nonzero "pass_env must list"
LONG_ENV="$(for i in $(seq 1 65); do printf '"V%d",' "$i"; done)"
decl "$(act_text "s/^pass_env = \[\]\$/pass_env = [${LONG_ENV%,}]/")"
stage "$D"
expect "02q 65 pass_env names block" nonzero "pass_env must list at most 64"
for name in PATH TMPDIR XDG_CACHE_HOME LANG LC_ALL NO_COLOR LD_PRELOAD LD_LIBRARY_PATH PYTHONPATH GIT_DIR MAKEFLAGS BASH_ENV ENV IFS; do
  decl "$(act_text "s/^pass_env = \[\]\$/pass_env = [\"$name\"]/")"
  stage "$D"
  expect "02r pass_env cannot name $name" nonzero "pass_env cannot name $name"
done
decl "$(act_text 's/^timeout = 5$/timeout = 5\nextra = 1/')"
stage "$D"
expect "02s a step with an unknown key blocks" nonzero "deploy.preflight[0] must hold exactly name, argv and timeout"
decl "$(act_text '/^name = "pre"$/d')"
stage "$D"
expect "02t a step with no name blocks" nonzero "deploy.preflight[0] must hold exactly name, argv and timeout"
decl "$(act_text '0,/^argv = /{/^argv = /d}')"
stage "$D"
expect "02u a step with no argv blocks" nonzero "deploy.preflight[0] must hold exactly name, argv and timeout"
decl "$(act_text '0,/^timeout = /{/^timeout = /d}')"
stage "$D"
expect "02v a step with no timeout blocks" nonzero "deploy.preflight[0] must hold exactly name, argv and timeout"
LONG_NAME="$(printf 'n%.0s' $(seq 1 65))"
for bad in 'Pre' '-x' 'a b' "$LONG_NAME" ''; do
  decl "$(act_text "s/^name = \"pre\"\$/name = \"$bad\"/")"
  stage "$D"
  expect "02w the step name '${bad:0:8}' blocks" nonzero "name must match"
done
decl "$(act_text 's/^name = "one"$/name = "pre"/')"
stage "$D"
expect "02x a step name used in two phases blocks" nonzero "the step name pre is used twice"
for bad in '[]' '"true"' '[1]' '[""]' '["true", ""]'; do
  decl "$(act_text "0,/^argv = /s/^argv = .*/argv = $bad/")"
  stage "$D"
  expect "02y argv = $bad blocks" nonzero "argv must be a list of 1 to 64 non-empty strings (an argv; no shell)"
done
LONG_ARGV="$(for i in $(seq 1 65); do printf '"a",'; done)"
decl "$(act_text "0,/^argv = /s/^argv = .*/argv = [${LONG_ARGV%,}]/")"
stage "$D"
expect "02z 65 argv items block" nonzero "argv must be a list of 1 to 64"
for bad in 0 3601 -1 true '"5"' 1.5; do
  decl "$(act_text "0,/^timeout = /s/^timeout = .*/timeout = $bad/")"
  stage "$D"
  expect "02aa timeout = $bad blocks" nonzero "timeout must be an integer from 1 to 3600 (seconds)"
done
MANY="$(for i in $(seq 1 33); do printf '[[deploy.step]]\nname = "s%d"\nargv = ["true"]\ntimeout = 5\n\n' "$i"; done)"
decl "$(act_text '/^\[\[deploy.step\]\]$/,/^$/d')
$MANY"
stage "$D"
expect "02ab 33 entries in a phase block" nonzero "[[deploy.step]] must appear 1 to 32 times"
decl "$(act_text 's/^name = "pre"$/name = "BAD"/; s/^name = "one"$/name = "ALSO BAD"/')"
stage "$D"
expect "02ac every problem is listed in one run" nonzero "deploy.preflight[0]: name must match" "deploy.step[0]: name must match"

fake 16
DV="$REPLY"
for text in "[deploy]"$'\n'"target = \"$DV\""$'\n' "[deploy]"$'\n'"target = $DV"$'\n' "[deploy]"$'\n'"target = false"$'\n'"x = \"$DV\""$'\n' "$(act_text "s/^name = \"pre\"\$/name = \"$DV X\"/")" "$(act_text "0,/^argv = /s/^argv = .*/argv = [\"\", \"$DV\"]/")" "$(act_text "0,/^timeout = /s/^timeout = .*/timeout = \"$DV\"/")" "$(act_text "s/^pass_env = \[\]\$/pass_env = [\"$DV\"]/")"; do
  decl "$text"
  stage "$D"
  expect "02ad a bad declaration's message never echoes a value" nonzero "$FAIL_LINE" "!$DV"
done

D="$(fixture bounds)"
act_text 's/^timeout = 5$/timeout = 1/' >"$D/$DF"
commit "$D"
stage "$D"
expect "02ae timeout = 1, the lower bound, is accepted" 0 "$ALL3"
act_text 's/^timeout = 5$/timeout = 3600/' >"$D/$DF"
commit "$D"
stage "$D"
expect "02af timeout = 3600, the upper bound, is accepted" 0 "$ALL3"
act_text 's/^pass_env = \[\]$/pass_env = ["HOME"]/' >"$D/$DF"
commit "$D"
stage "$D" HOME="$CALLER_HOME"
expect "02ag pass_env may name HOME" 0 "$ALL3"
group_end 02

# --- 03 tools -----------------------------------------------------------------

D="$(fixture nopy)"
rm "$D/.venv/bin/python"
stage "$D"
expect "03a no .venv/bin/python fails" nonzero "deploy: FAIL - .venv/bin/python not found; install the locked dev tools: make dev"
printf 'not a program\n' >"$D/.venv/bin/python"
chmod 644 "$D/.venv/bin/python"
stage "$D"
expect "03b a .venv/bin/python that is not executable fails" nonzero "deploy: FAIL - .venv/bin/python not found"
D="$(fixture nocheck)"
rm "$D/tools/prism/deploy-check.py"
stage "$D"
expect "03c no checker fails" nonzero "deploy: FAIL - tools/prism/deploy-check.py not found"
D="$(fixture nogit)"
stage "$D" PATH="$TMP/empty-bin"
expect "03d no git on PATH fails" nonzero "deploy: FAIL - git not found on PATH"
stage "$D" TMPDIR=/nonexistent/deploy-gate-test
expect "03e no temp dir fails" nonzero "deploy: FAIL - cannot create a temp dir"
OUTSIDE="$TMP/fx/outside"
mkdir -p "$OUTSIDE/tools/prism" "$OUTSIDE/.venv/bin"
cp "$CHECK" "$OUTSIDE/tools/prism/deploy-check.py"
cp "$DECL" "$OUTSIDE/tools/prism/deploy.toml"
ln -s "$PY" "$OUTSIDE/.venv/bin/python"
stage "$OUTSIDE"
expect "03f outside a git work tree fails" nonzero "deploy-check: FAIL - this directory is not inside a git work tree" "$FAIL_LINE"
group_end 03

# --- 04 activated -------------------------------------------------------------

D="$(fixture act)"
chain "$D"
act_decl "$D"
commit "$D"
SHORT="$(fgit -C "$D" rev-parse --short=12 HEAD)"
reset_order
stage "$D"
expect "04a the ordered chain passes and reports the commit" 0 "deploy-check: deploying commit $SHORT: 4 steps, pass_env names: none" "deploy-check: deployed commit $SHORT: $ALL4" "$OK_LINE" "!NOT run"
expect_order "04b the order file shows preflight, the steps top to bottom, then postflight" "pre one two health"
expect "04c each step's header, output and status are reported" 0 "[1/4 preflight] pre: running (limit 20 s)" "ran pre" "[1/4 preflight] pre: OK in" "[2/4 step] one: running" "ran one" "[3/4 step] two: OK in" "[4/4 postflight] health: OK in" "ran health"

D="$(fixture forms)"
step "$D" one 'pwd -P'
printf 'import sys\nprint("python is", sys.executable)\n' | write "$D/tools/deploy/py-step.py"
cat >"$D/$DF" <<EOF
[deploy]
target = true
pass_env = []

[[deploy.preflight]]
name = "bare"
argv = ["true"]
timeout = 5

[[deploy.step]]
name = "relative"
argv = ["tools/deploy/one"]
timeout = 5

[[deploy.step]]
name = "shell-file"
argv = ["/bin/sh", "tools/deploy/one"]
timeout = 5

[[deploy.step]]
name = "venv-python"
argv = ["python", "-I", "-B", "tools/deploy/py-step.py"]
timeout = 5

[[deploy.postflight]]
name = "env-word"
argv = ["env", "APP_ENV=prod", "true"]
timeout = 5
EOF
commit "$D"
stage "$D"
ROOT_REAL="$(cd "$D" && pwd -P)"
expect "04d argv[0] may be a bare name, a path from the root or a shell given a file; steps run from the root; bare python is the venv's; env NAME=value is fine" 0 "5 of 5 steps ran in order and passed" "$ROOT_REAL" "python is $D/.venv/bin/python"
group_end 04

# --- 05 failing ---------------------------------------------------------------

for spec in "pre:one, two, health:" "one:two, health:pre" "two:health:pre one" "health:none:pre one two"; do
  IFS=: read -r bad rest before <<<"$spec"
  D="$(fixture "f-$bad")"
  chain "$D"
  step "$D" "$bad" 'echo "failing now"; exit 3'
  act_decl "$D"
  commit "$D"
  reset_order
  stage "$D"
  expect "05a $bad exits 3: blocks and names what did not run" nonzero "$bad exited 3; NOT run: $rest" "failing now" "$FAIL_LINE" "!$OK_LINE" "!steps ran in order"
  expect_order "05b $bad exits 3: nothing after it ran" "${before:+$before }$bad"
done

D="$(fixture f-two-entries)"
chain "$D"
step "$D" two 'exit 1'
act_decl "$D"
commit "$D"
stage "$D"
expect "05c the failure line is the checker's, then the chain's" nonzero "deploy-check: FAIL - [3/4 step] two exited 1; NOT run: health" "deploy-check: FAIL - fix the cause; nothing here can be skipped (ADR-0014)"
group_end 05

# --- 06 hanging ---------------------------------------------------------------

D="$(fixture h-plain)"
chain "$D"
step "$D" one 'sleep 60'
act_decl "$D" "" 1
commit "$D"
reset_order
SECONDS=0
stage "$D"
took=$SECONDS
expect "06a a step past its limit blocks and names what did not run" nonzero "[2/4 step] one did not finish within 1 s and was stopped; NOT run: two, health" "$FAIL_LINE"
expect_order "06b a hung step: nothing after it ran" "pre one"
left="$(leftover)"
[ "$took" -le 10 ] && [ -z "$left" ]
check "06c a hung step is stopped promptly (${took} s) and no process survives${left:+ (left: $left)}" $?

D="$(fixture h-term)"
chain "$D"
step "$D" one "trap '' TERM; sleep 60"
act_decl "$D" "" 1
commit "$D"
SECONDS=0
stage "$D"
took=$SECONDS
expect "06d a step that ignores SIGTERM blocks" nonzero "one did not finish within 1 s and was stopped"
left="$(leftover)"
[ "$took" -ge 5 ] && [ "$took" -le 15 ] && [ -z "$left" ]
check "06e SIGKILL follows the grace (${took} s) and neither it nor its child survives${left:+ (left: $left)}" $?

D="$(fixture h-closed)"
chain "$D"
step "$D" one 'exec 1>&- 2>&-; sleep 60'
act_decl "$D" "" 1
commit "$D"
stage "$D"
expect "06f a step that closes its output and hangs still hits the limit" nonzero "one did not finish within 1 s"
left="$(leftover)"
[ -z "$left" ]
check "06g and no process survives${left:+ (left: $left)}" $?

D="$(fixture h-bg)"
chain "$D"
step "$D" one 'sleep 60 & echo background-started'
act_decl "$D" "" 20
commit "$D"
SECONDS=0
stage "$D"
took=$SECONDS
expect "06h a background child holding the pipe: the step's exit 0 stands" 0 "background-started" "$ALL4"
left="$(leftover)"
[ "$took" -le 5 ] && [ -z "$left" ]
check "06i the run does not wait for it (${took} s), and it is killed with the group${left:+ (left: $left)}" $?

D="$(fixture h-setsid)"
chain "$D"
# The step waits for the child's pid, written after setsid: a child still in the group
# when the step ends is killed with it, which is correct and would fail this case.
step "$D" one "$SETSID sh -c 'echo \$\$ >\"$TMP/esc.pid\"; exec sleep 60' & until [ -s \"$TMP/esc.pid\" ]; do sleep 0.05; done; echo escaped-started"
act_decl "$D" "" 20
commit "$D"
SECONDS=0
stage "$D"
took=$SECONDS
expect "06j residual: a setsid child cannot wedge the run" 0 "escaped-started" "$ALL4"
sleep 0.2
left="$(fixture_pids)"
[ "$took" -le 8 ] && [ -n "$left" ]
check "06k residual: it does not hold the run (${took} s), and it survives its step (ADR-0014)" $?
killall_fixture

D="$(fixture h-stdin)"
chain "$D"
step "$D" one 'echo "stdin is $(readlink /proc/$$/fd/0)"; cat; echo stdin-closed; read -r reply; echo "read exit $?"'
act_decl "$D" "" 5
commit "$D"
stage "$D" FX_STDIN_DECOY=visible-if-stdin-leaks
expect "06l stdin is /dev/null: a step reading it sees end of file at once, and never the caller's environment" 0 "stdin is /dev/null" "stdin-closed" "read exit 1" "$ALL4" "!visible-if-stdin-leaks"

D="$(fixture h-flood)"
chain "$D"
step "$D" one 'while :; do echo flood; sleep 0.05; done'
act_decl "$D" "" 30
commit "$D"
reset_order
SECONDS=0
(cd "$TMP" && "$TIMEOUT" -k 5 "$WATCHDOG" env HOME="$CALLER_HOME" TMPDIR="$STAGE_TMP" "$MAKE" -s --no-print-directory -f "$MAKEFILE" -C "$D" deploy 2>"$TMP/closed.err" | head -n 8 >/dev/null
  echo "${PIPESTATUS[0]}" >"$TMP/closed.rc")
took=$SECONDS
OUT="$(cat "$TMP/closed.err")"
RC="$(cat "$TMP/closed.rc")"
expect "06m the reader of the output goes away: the run fails" nonzero "deploy-check: FAIL - the output was closed; no step runs on" "$FAIL_LINE"
expect_order "06n the reader goes away: the running step ends the chain" "pre one"
left="$(leftover)"
[ "$took" -le 10 ] && [ -z "$left" ]
check "06o it does not run to its limit (${took} s), and the step is killed${left:+ (left: $left)}" $?

D="$(fixture h-signal)"
chain "$D"
step "$D" one 'sleep 60'
act_decl "$D" "" 40
commit "$D"
reset_order
(cd "$TMP" && exec env HOME="$CALLER_HOME" TMPDIR="$STAGE_TMP" "$SETSID" "$MAKE" -s --no-print-directory -f "$MAKEFILE" -C "$D" deploy) >"$TMP/signal.out" 2>&1 &
SIGPID=$!
tries=0
while [ "$(order)" != "pre one" ] && [ "$tries" -lt 100 ]; do
  tries=$((tries + 1))
  sleep 0.1
done
kill -TERM -- "-$SIGPID" 2>/dev/null
wait "$SIGPID"
RC=$?
OUT="$(cat "$TMP/signal.out")"
expect "06p SIGTERM during a step: the run fails and names what did not run" nonzero "deploy-check: FAIL - interrupted during [2/4 step] one; NOT run: two, health"
expect_order "06q SIGTERM: nothing after the running step ran" "pre one"
left="$(leftover)"
empty_stage && [ -z "$left" ]
check "06r SIGTERM: the step is stopped and the temp dir removed${left:+ (left: $left)}" $?
group_end 06

# --- 07 skipped ---------------------------------------------------------------

D="$(fixture skip)"
for spec in "preflight:/^\[\[deploy.preflight\]\]\$/,/^\$/d" "step:/^\[\[deploy.step\]\]\$/,/^\$/d" "postflight:/^\[\[deploy.postflight\]\]\$/,\$d"; do
  phase="${spec%%:*}"
  act_text "${spec#*:}" >"$D/$DF"
  stage "$D"
  expect "07a a left-out $phase phase blocks before any step" nonzero "target = true needs $phase" "[[deploy.$phase]] must appear 1 to 32 times: no phase can be left out" "!running"
  act_text "${spec#*:}" | sed "s/^pass_env = \[\]\$/pass_env = []\n$phase = []/" >"$D/$DF"
  stage "$D"
  expect "07b an empty $phase phase blocks before any step" nonzero "[[deploy.$phase]] must appear 1 to 32 times: no phase can be left out" "!running"
done

for spec in "missing:could not start (No such file or directory)" "notexec:could not start (Permission denied)" "adir:could not start (Permission denied)" "badinterp:could not start (No such file or directory)"; do
  kind="${spec%%:*}"
  D="$(fixture "skip-$kind")"
  chain "$D"
  case "$kind" in
  missing) rm "$D/tools/deploy/two" ;;
  notexec) chmod 644 "$D/tools/deploy/two" ;;
  adir)
    rm "$D/tools/deploy/two"
    mkdir "$D/tools/deploy/two"
    touch "$D/tools/deploy/two/.keep"
    ;;
  badinterp)
    printf '#!/nonexistent/interpreter\n' >"$D/tools/deploy/two"
    chmod 755 "$D/tools/deploy/two"
    ;;
  esac
  act_decl "$D"
  commit "$D"
  reset_order
  stage "$D"
  expect "07c a step that cannot start ($kind) blocks; it is never skipped" nonzero "[3/4 step] two ${spec#*:}; NOT run: health" "$FAIL_LINE"
  expect_order "07d a step that cannot start ($kind): nothing after it ran" "pre one"
done

for code in 77 5 2 1 255; do
  D="$(fixture "skip-exit-$code")"
  chain "$D"
  step "$D" one "exit $code"
  act_decl "$D"
  commit "$D"
  stage "$D"
  expect "07e a step exiting $code (a skip convention elsewhere) blocks" nonzero "one exited $code; NOT run: two, health"
done
D="$(fixture skip-signal)"
chain "$D"
step "$D" one 'kill -9 $$'
act_decl "$D"
commit "$D"
stage "$D"
expect "07f a step killed by a signal blocks" nonzero "one was killed by signal 9; NOT run: two, health"
group_end 07

# --- 08 committed -------------------------------------------------------------

D="$(fixture dirty)"
chain "$D"
act_decl "$D"
commit "$D"
reset_order
echo new >"$D/untracked-file"
stage "$D"
expect "08a an untracked file blocks before any step" nonzero "uncommitted changes" "untracked-file" "$FAIL_LINE" "!running"
expect_order "08b a dirty tree: no step ran" ""
rm "$D/untracked-file"
echo changed >>"$D/tools/deploy/pre"
stage "$D"
expect "08c a modified tracked file blocks before any step" nonzero "uncommitted changes" "tools/deploy/pre" "!running"
fgit -C "$D" checkout -q -- tools/deploy/pre
echo staged >"$D/staged-file"
fgit -C "$D" add staged-file
stage "$D"
expect "08d a staged file blocks before any step" nonzero "uncommitted changes" "staged-file" "!running"
fgit -C "$D" rm -q --cached staged-file
rm "$D/staged-file"
echo ignored >"$D/.env"
stage "$D"
expect "08e a gitignored file does not count as dirty" 0 "$ALL4"
rm "$D/.env"

printf '[deploy]\ntarget = false\n' >"$D/$DF"
reset_order
stage "$D"
expect "08f an uncommitted flip of target = true to false blocks" nonzero "HEAD's tools/prism/deploy.toml says target = true but the worktree copy says target = false: an activated project leaves the deploy path only through a commit" "$FAIL_LINE" "!$NO_TARGET" "!$OK_LINE"
expect_order "08g the uncommitted flip: no step ran" ""
fgit -C "$D" add "$DF"
stage "$D"
expect "08h a staged flip still blocks: only a commit counts" nonzero "an activated project leaves the deploy path only through a commit"
commit "$D"
stage "$D"
expect "08i a committed flip passes as no target" 0 "$NO_TARGET" "$OK_LINE"
act_decl "$D"
stage "$D"
expect "08j an uncommitted flip of false to true blocks as a dirty tree" nonzero "uncommitted changes" "$DF" "!running"

D="$TMP/fx/nohead"
mkdir -p "$D/tools/prism" "$D/.venv/bin"
cp "$CHECK" "$D/tools/prism/deploy-check.py"
cp "$DECL" "$D/$DF"
ln -s "$PY" "$D/.venv/bin/python"
printf '.venv/\n' >"$D/.gitignore"
fgit -c init.defaultBranch=master -C "$D" init -q
stage "$D"
expect "08k target = false before the first commit passes" 0 "$NO_TARGET" "$OK_LINE"
fgit -C "$D" add -A
stage "$D"
expect "08l target = false staged but not in HEAD passes (the commit that adds the declaration)" 0 "$NO_TARGET" "$OK_LINE"
printf '%s' "$ACT_BASE" >"$D/$DF"
stage "$D"
expect "08m target = true before the first commit blocks" nonzero "target = true needs a commit to deploy; this repository has none"

D="$(fixture badhead)"
printf 'not toml [' >"$D/$DF"
commit "$D"
cp "$DECL" "$D/$DF"
stage "$D"
expect "08n a malformed committed declaration is not a committed target: a good worktree copy passes" 0 "$NO_TARGET"
group_end 08

# --- 09 environment -----------------------------------------------------------

fake 18
V1="$REPLY"
fake 12
V2="$REPLY"
D="$(fixture envs)"
single "$D" '["env"]' 10 '"FX_VISIBLE"'
commit "$D"
stage "$D" FX_VISIBLE="$V1" FX_DECOY="$V2" PYTHONPATH=/nonexistent PYTHONSTARTUP=/nonexistent PYTHONHOME=/nonexistent BASH_ENV=/nonexistent ENV=/nonexistent GIT_DIR=/nonexistent GIT_WORK_TREE=/nonexistent GIT_INDEX_FILE=/nonexistent DEPLOY_CHECK=/bin/true DEPLOY_PYTHON=/bin/true LD_PRELOAD=/nonexistent/decoy.so
expect "09a a run with decoys in the environment passes" 0 "$ALL3" "$OK_LINE" "!$V1" "!$V2"
SEEN="$(printf '%s\n' "$OUT" | sed -n 's/^\([A-Z_][A-Z0-9_]*\)=.*/\1/p' | LC_ALL=C sort -u | tr '\n' ' ')"
WANT="FX_VISIBLE HOME LANG LC_ALL NO_COLOR PATH PYTHONDONTWRITEBYTECODE PYTHONNOUSERSITE TMPDIR XDG_CACHE_HOME "
[ "$SEEN" = "$WANT" ]
check "09b a step sees exactly the 9 fixed names plus pass_env (saw: $SEEN)" $?
ok=0
has "PATH=$D/.venv/bin:/usr/bin:/bin" || ok=1
has "HOME=$STAGE_TMP/prism-deploy." || ok=1
has "TMPDIR=$STAGE_TMP/prism-deploy." || ok=1
has "FX_VISIBLE=[redacted:FX_VISIBLE]" || ok=1
check "09c its PATH starts with the venv, and HOME and TMPDIR are in the run's temp dir, not the caller's" $ok

(cd "$TMP" && env HOME="$CALLER_HOME" TMPDIR="$STAGE_TMP" FX_VISIBLE="$V1" FX_DECOY="$V2" \
  "$STRACE" -f -qq -v -s 65536 -e trace=execve -o "$TRACE" \
  "$MAKE" -s --no-print-directory -f "$MAKEFILE" -C "$D" deploy >/dev/null 2>&1)
CHECKER_EXEC="$(grep -F 'execve(".venv/bin/python"' "$TRACE" | grep -F 'deploy-check.py')"
ok=0
contains "$CHECKER_EXEC" 'PYTHONDONTWRITEBYTECODE=1' || ok=1
contains "$CHECKER_EXEC" "$V1" && ok=1
contains "$CHECKER_EXEC" "$V2" && ok=1
contains "$CHECKER_EXEC" 'FX_VISIBLE' && ok=1
contains "$CHECKER_EXEC" 'FX_DECOY' && ok=1
check "09c2 the checker itself starts with an emptied environment: no caller variable, declared or not, reaches it except on stdin (strace -v)" $ok

D="$(fixture env-value)"
fake 10
V3="$REPLY"
VALUE="a b=c 'q' \"d\" $V3
second line"
EXPECT_HASH="$(printf '%s' "$VALUE" | sha256sum | cut -d' ' -f1)"
step "$D" one 'printf "%s" "$FX_VALUE" | sha256sum'
single "$D" '["tools/deploy/one"]' 10 '"FX_VALUE"'
commit "$D"
stage "$D" FX_VALUE="$VALUE"
expect "09d a value with spaces, quotes, = and a newline reaches the step intact" 0 "$EXPECT_HASH" "!$V3"

D="$(fixture env-missing)"
chain "$D"
act_decl "$D" '"FX_ONE", "FX_TWO"'
commit "$D"
reset_order
stage "$D"
expect "09e pass_env variables that are not set block before any step, by name" nonzero "pass_env variables not set or empty in the caller's environment: FX_ONE, FX_TWO. No step ran" "$FAIL_LINE" "!running"
expect_order "09f unset pass_env: no step ran" ""
stage "$D" FX_ONE="$V1" FX_TWO=
expect "09g a pass_env variable set empty blocks, by name only" nonzero "in the caller's environment: FX_TWO. No step ran" "!$V1"
stage "$D" FX_ONE="$V1" FX_TWO="$V2"
expect "09h with both set the chain runs" 0 "$ALL4" "pass_env names: FX_ONE, FX_TWO" "!$V1" "!$V2"

D="$(fixture env-home)"
step "$D" one "[ \"\$HOME\" = \"$CALLER_HOME\" ] && echo got-the-caller-home"
single "$D" '["tools/deploy/one"]' 10 '"HOME"'
commit "$D"
stage "$D"
expect "09i pass_env HOME gives the step the caller's HOME" 0 "got-the-caller-home" "$ALL3"
group_end 09

# --- 10 secrets ---------------------------------------------------------------

fake 18
T1="$REPLY"
fake 12
ML1="$REPLY"
fake 12
ML2="$REPLY"
MULTI="$ML1
$ML2"
D="$(fixture redact)"
write "$D/tools/deploy/one" <<'EOF'
#!/bin/bash
echo "plain: $FX_TOKEN."
echo "stderr: $FX_TOKEN" >&2
printf 'split-'
printf '%s' "${FX_TOKEN:0:7}"
sleep 0.3
printf '%s\n' "${FX_TOKEN:7}"
printf '%s\n' "$FX_MULTI"
python -I -B -c "import os, sys; w = sys.stdout.buffer.write; w(b'x' * 70000); w(os.environ['FX_TOKEN'].encode()); w(b'y' * 70000); sys.stdout.buffer.flush()"
printf '\nno-final-newline %s' "$FX_TOKEN"
EOF
chmod 755 "$D/tools/deploy/one"
single "$D" '["tools/deploy/one"]' 10 '"FX_TOKEN", "FX_MULTI"'
commit "$D"
stage "$D" FX_TOKEN="$T1" FX_MULTI="$MULTI"
expect "10a a declared value is masked on stdout, on stderr, split across a pause, inside a 140 KiB line, with no final newline, and line by line when multi-line" 0 "$ALL3" "plain: [redacted:FX_TOKEN]." "stderr: [redacted:FX_TOKEN]" "split-[redacted:FX_TOKEN]" "xxxx[redacted:FX_TOKEN]yyyy" "no-final-newline [redacted:FX_TOKEN]" "[redacted:FX_MULTI]"
ok=0
for frag in "$T1" "${T1:0:7}" "${T1:7}" "$ML1" "$ML2"; do
  if has "$frag"; then
    ok=1
    echo "        a fragment of a declared value reached the output"
  fi
done
check "10b no declared value and no fragment of one reached the output" $ok

traced "$D" execve FX_TOKEN="$T1" FX_MULTI="$MULTI"
ok=0
grep -qF 'deploy-check.py' "$TRACE" || ok=1
grep -qF "$T1" "$TRACE" && ok=1
grep -qF "$ML1" "$TRACE" && ok=1
check "10c no value is on any argv (strace of every execve, from make down)" $ok
ok=0
if grep -rqF -- "$T1" "$D" "$STAGE_TMP" "$CALLER_HOME" 2>/dev/null; then ok=1; fi
check "10d no value is in any file the run could write (the fixture, TMPDIR, HOME)" $ok

D="$(fixture redact-residual)"
step "$D" one 'printf "short: %s\n" "$FX_SHORT"; printf "%s" "$FX_LONG" | base64'
single "$D" '["tools/deploy/one"]' 10 '"FX_SHORT", "FX_LONG"'
commit "$D"
fake 12
LONGV="$REPLY"
B64="$(printf '%s' "$LONGV" | base64)"
FAKES+=("$B64")
stage "$D" FX_SHORT=abc FX_LONG="$LONGV"
expect "10e residual: a value under 4 bytes and a transformed value are not masked (ADR-0014)" 0 "short: abc" "$B64" "!$LONGV"

DA="$(fixture argv)"
argv_stop() { # the argv under test sits behind a failing preflight, so it never runs
  cat >"$DA/$DF" <<EOF
[deploy]
target = true
pass_env = []

[[deploy.preflight]]
name = "stop"
argv = ["false"]
timeout = 5

[[deploy.step]]
name = "under-test"
argv = $1
timeout = 5

[[deploy.postflight]]
name = "health"
argv = ["true"]
timeout = 5
EOF
}
fake 12
AV="$REPLY"
URLV="$(printf '%s%s//%s:%s@%s' https : dep "$AV" host.example)"
for a in "[\"curl\", \"$URLV\"]" "[\"tool\", \"--password=$AV\"]" "[\"tool\", \"--password\", \"$AV\"]" "[\"tool\", \"--passwd=$AV\"]" "[\"tool\", \"--passphrase\", \"$AV\"]" "[\"tool\", \"--token\", \"$AV\"]" "[\"tool\", \"--secret=$AV\"]" "[\"tool\", \"--api-key=$AV\"]" "[\"tool\", \"--api_key=$AV\"]" "[\"tool\", \"--private-key=$AV\"]" "[\"tool\", \"--pwd=$AV\"]" "[\"env\", \"DB_PASSWORD=$AV\", \"tool\"]" "[\"env\", \"PGPASSWORD=$AV\", \"tool\"]" "[\"env\", \"API_TOKEN=$AV\", \"tool\"]" "[\"env\", \"MYSQL_PWD=$AV\", \"tool\"]" "[\"tool\", \"CREDENTIALS=$AV\"]"; do
  argv_stop "$a"
  stage "$DA"
  expect "10f a credential-shaped argv is refused before any step, with no value echoed" nonzero "$CRED" "$FAIL_LINE" "!running" "!$AV"
done
for a in '["sh", "-c", "exit 0"]' '["/bin/bash", "-ec", "exit 0"]' '["env", "sh", "-c", "exit 0"]' '["env", "A=1", "bash", "-c", "exit 0"]' '["sudo", "-n", "sh", "-c", "exit 0"]' '["nice", "dash", "-lc", "exit 0"]'; do
  argv_stop "$a"
  stage "$DA"
  expect "10g a shell one-liner is refused before any step: $a" nonzero "argv runs a shell with -c" "!running"
done
for a in '["tool", "--password-file", "/etc/x"]' '["tool", "--token-file=/etc/x"]' '["docker", "login", "--password-stdin"]' '["tool", "--secret-env", "NAME"]' '["tool", "--passive"]' '["tool", "--compass=north"]' '["tool", "--password"]' '["tool", "password", "rotate"]' '["env", "APP_ENV=prod", "tool"]' '["sudo", "-n", "systemctl", "reload", "x.service"]' '["curl", "-fsS", "--retry", "5", "--retry-connrefused", "http://127.0.0.1:8000/healthz"]' '["git", "pull", "ssh://git@host.example:22/x"]' '["bash", "tools/deploy/x.sh"]'; do
  argv_stop "$a"
  commit "$DA"
  reset_order
  stage "$DA"
  expect "10h a legitimate argv is accepted (and never run here: a preflight stops first): $a" nonzero "[1/3 preflight] stop exited 1; NOT run: under-test, health" "!$CRED" "!runs a shell"
done
group_end 10

# --- 11 env-diff --------------------------------------------------------------

D="$(fixture envdiff)"
ed() {
  OUT="$(cd "$D" && env -i PATH=/usr/bin:/bin "$PY" -I -B tools/prism/deploy-check.py env-diff "$@" 2>&1)"
  RC=$?
}
fake 16
E1="$REPLY"
fake 16
E2="$REPLY"
fake 16
E3="$REPLY"
ed .env.example .env
expect "11a a missing example blocks (ForgeKit's reader returns no keys and prints OK)" nonzero "deploy-check: FAIL - .env.example not found: a drift check over nothing proves nothing"
: >"$D/.env.example"
ed .env.example .env
expect "11b an example with no keys blocks" nonzero ".env.example declares no keys"
printf '# COMMENTED=1\nA_KEY=\nB_KEY=example\nexport C_KEY=x\nlower=1\n' >"$D/.env.example"
ed .env.example .env .env.local
expect "11c no live file blocks" nonzero "none of the live env files exists: .env, .env.local"
printf 'A_KEY=%s\nB_KEY=%s\n' "$E1" "$E2" >"$D/.env"
ed .env.example .env .env.local
expect "11d a key missing from the live files blocks, by name, and shows no value" nonzero ".env.example declares keys not set in .env: C_KEY" "!$E1" "!$E2"
printf 'A_KEY=%s\nB_KEY=\nexport C_KEY="%s"\n' "$E1" "$E3" >"$D/.env"
ed .env.example .env .env.local
expect "11e a key with an empty live value counts as not set" nonzero "declares keys not set in .env: B_KEY" "!$E1" "!$E3"
printf 'A_KEY=%s\nB_KEY=""\nC_KEY=%s\n' "$E1" "$E3" >"$D/.env"
ed .env.example .env
expect "11f a quoted empty value counts as not set too" nonzero "declares keys not set in .env: B_KEY"
printf 'A_KEY=%s\nB_KEY=%s\n' "$E1" "$E2" >"$D/.env"
printf 'export C_KEY=%s\nEXTRA=1\n' "$E3" >"$D/.env.local"
ed .env.example .env .env.local
expect "11g keys across two live files pass; export is read; an extra live key is fine" 0 "env-diff: OK - 3 keys declared in .env.example, all set in .env, .env.local" "!$E1" "!$E2" "!$E3"
printf 'A_KEY=%s\nB_KEY=%s\nC_KEY=%s\n' "$E1" "$E2" "$E3" >"$D/.env"
rm "$D/.env.local"
ed .env.example .env .env.local
expect "11h a missing optional live file is fine when another exists" 0 "all set in .env"
printf 'A_KEY=%s\nB_KEY=%s\nC_KEY=%s\n' "$E1" "$E2" "$E3" >"$D/.env.prod"
ed .env.example .env.prod
expect "11i a live file inside the worktree that git does not ignore blocks" nonzero ".env.prod is inside the worktree and not ignored by git: a live env file must not be committable" "!$E1"
fgit -C "$D" add -f .env
ed .env.example .env
expect "11j a live file git tracks blocks, even if an ignore pattern matches it" nonzero ".env is inside the worktree and not ignored by git"
fgit -C "$D" rm -q --cached .env
mkdir -p "$TMP/outside-env"
cp "$D/.env.prod" "$TMP/outside-env/live"
rm "$D/.env.prod"
ed .env.example "$TMP/outside-env/live"
expect "11k a live file outside the worktree passes" 0 "env-diff: OK - 3 keys" "!$E1"

D="$(fixture envdiff-chain)"
chain "$D"
printf 'A_KEY=x\n' >"$D/.env.example"
single "$D" '["tools/deploy/one"]'
sed -i 's|^argv = \["true"\]$|argv = ["python", "-I", "-B", "tools/prism/deploy-check.py", "env-diff", ".env.example", ".env"]|' "$D/$DF"
commit "$D"
fake 16
E4="$REPLY"
printf 'A_KEY=%s\n' "$E4" >"$D/.env"
reset_order
stage "$D"
expect "11l as a declared step it passes in a real chain" 0 "env-diff: OK - 1 keys declared" "$ALL3" "!$E4"
printf 'B_KEY=%s\n' "$E4" >"$D/.env"
reset_order
stage "$D"
expect "11m as a declared preflight it halts the chain" nonzero "declares keys not set in .env: A_KEY" "pre exited 1; NOT run: one, health" "!$E4"
expect_order "11n the env-diff failure: no later step ran" ""
group_end 11

# --- 12 make ------------------------------------------------------------------

FX_FAIL="$(fixture make-fail)"
chain "$FX_FAIL"
step "$FX_FAIL" health 'echo health-failing; exit 1'
act_decl "$FX_FAIL"
commit "$FX_FAIL"
FX_CLEAN="$(fixture make-clean)"
chain "$FX_CLEAN"
act_decl "$FX_CLEAN"
commit "$FX_CLEAN"

# "<make args>|<env VAR=value or ->|<token>"
REFUSE_CASES=(
  "-n deploy|-|-n" "--just-print deploy|-|-n" "--dry-run deploy|-|-n" "--recon deploy|-|-n"
  "-t deploy|-|-t" "--touch deploy|-|-t" "-q deploy|-|-q" "--question deploy|-|-q"
  "-k deploy|-|-k" "--keep-going deploy|-|-k" "-i deploy|-|-i" "--ignore-errors deploy|-|-i"
  "-e deploy|DEPLOY_CHECK=/bin/true|-e" "--environment-overrides deploy|DEPLOY_CHECK=/bin/true|-e"
  "--eval=.IGNORE: deploy|-|--eval" "-E .IGNORE: deploy|-|--eval"
  "deploy FOO=1|-|FOO=" "deploy PATH=$X/fakebin:/usr/bin:/bin|-|PATH=" "deploy HOME=$X|-|HOME=" "deploy TMPDIR=$X|-|TMPDIR="
  "deploy|MAKEFLAGS=i|-i" "deploy|MAKEFLAGS=-n|-n" "deploy|MAKEFLAGS=n|-n" "deploy|MAKEFLAGS=t|-t" "deploy|MAKEFLAGS=q|-q" "deploy|MAKEFLAGS=k|-k" "deploy|MAKEFLAGS=-e|-e"
  "deploy|MAKEFLAGS=--eval=.IGNORE:|--eval" "deploy|MAKEFLAGS=-f $X/ignore.mk|makefiles:[" "deploy|MAKEFLAGS=FOO=1|FOO="
  "deploy|GNUMAKEFLAGS=-i|-i" "deploy|GNUMAKEFLAGS=-n|-n"
  "deploy|MAKEFILES=$X/ignore.mk|MAKEFILES" "deploy|MAKEFILES=$X/hide-override.mk|MAKEFILES" "deploy|MAKEFILES=$X/hide-undefine.mk|MAKEFILES"
  "-i cs deploy|-|-i"
)
for st in fail clean; do
  if [ "$st" = fail ]; then F="$FX_FAIL"; else F="$FX_CLEAN"; fi
  for c in "${REFUSE_CASES[@]}"; do
    IFS='|' read -r args envv tok <<<"$c"
    read -r -a argv <<<"$args"
    reset_order
    if [ "$envv" = - ]; then m "$F" -- "${argv[@]}"; else m "$F" "$envv" -- "${argv[@]}"; fi
    expect "12a [$st] $([ "$envv" = - ] || printf 'env %s ' "$envv")make $args: refused before any recipe" nonzero "deploy: FAIL - refused:" "$tok" "!$OK_LINE" "!deploy-check"
    expect_order "12b [$st] $([ "$envv" = - ] || printf 'env %s ' "$envv")make $args: no step ran" ""
  done
  reset_order
  OUT="$(cd "$TMP" && env HOME="$CALLER_HOME" TMPDIR="$STAGE_TMP" "$MAKE" -s --no-print-directory -f "$X/ignore.mk" -f "$MAKEFILE" -C "$F" deploy 2>&1)"
  RC=$?
  expect "12c [$st] -f <.IGNORE file> -f Makefile: refused before any recipe" nonzero "deploy: FAIL - refused:" "makefiles:[" "!$OK_LINE"
  expect_order "12d [$st] -f <.IGNORE file> -f Makefile: no step ran" ""
  m "$F" MAKECMDGOALS=dev -- deploy
  expect "12e [$st] env MAKECMDGOALS=dev: refused, it would hide the goal" nonzero "MAKECMDGOALS was set from the environment"
  for planted in GNUmakefile makefile; do
    printf 'deploy:\n\t@echo planted-ran\n' >"$F/$planted"
    reset_order
    stage "$F"
    expect "12f [$st] a planted $planted beside the Makefile: refused" nonzero "deploy: FAIL - refused:" "$planted" "!planted-ran" "!$OK_LINE"
    expect_order "12g [$st] a planted $planted: no step ran" ""
    rm -f "$F/$planted"
  done
done

for c in "deploy DEPLOY_CHECK=/bin/true|-" "deploy DEPLOY_PYTHON=/bin/true|-" "deploy SHELL=/bin/true|-" "deploy .SHELLFLAGS=-nc|-" "deploy|MAKEFLAGS=DEPLOY_CHECK=/bin/true" "deploy|MAKEFLAGS=SHELL=/bin/true" "deploy|MAKEFLAGS=.SHELLFLAGS=-nc" "deploy|DEPLOY_CHECK=/bin/true" "deploy|DEPLOY_PYTHON=/bin/true" "deploy|.SHELLFLAGS=-nc" "deploy|SHELL=/bin/true" "deploy|.EXTRA_PREREQS=no-such-target"; do
  IFS='|' read -r args envv <<<"$c"
  read -r -a argv <<<"$args"
  name="$([ "$envv" = - ] || printf 'env %s ' "$envv")make $args"
  reset_order
  if [ "$envv" = - ]; then m "$FX_FAIL" -- "${argv[@]}"; else m "$FX_FAIL" "$envv" -- "${argv[@]}"; fi
  expect "12h [fail] $name: inert, the real chain runs and still blocks" nonzero "health exited 1; NOT run: none" "$FAIL_LINE" "!$OK_LINE"
  expect_order "12i [fail] $name: every step ran" "pre one two health"
  if [ "$envv" = - ]; then m "$FX_CLEAN" -- "${argv[@]}"; else m "$FX_CLEAN" "$envv" -- "${argv[@]}"; fi
  expect "12j [clean] $name: inert, the real chain passes" 0 "$ALL4" "$OK_LINE"
done

for flag in -s -j4 -B -r -R -L -w --trace --warn-undefined-variables --shuffle -Oline; do
  m "$FX_FAIL" -- "$flag" deploy
  expect "12k [fail] make $flag deploy: harmless, the chain blocks" nonzero "health exited 1" "$FAIL_LINE" "!=$OK_LINE"
  m "$FX_CLEAN" -- "$flag" deploy
  expect "12l [clean] make $flag deploy: harmless, the chain passes" 0 "$ALL4" "$OK_LINE"
done

for form in "-o deploy" "--old-file=deploy" "--assume-old=deploy" "-W deploy" "--what-if=deploy" "--new-file=deploy" "--assume-new=deploy"; do
  read -r -a argv <<<"$form"
  reset_order
  m "$FX_FAIL" -- "${argv[@]}" deploy
  expect "12m residual: make $form deploy exits 0, make hides it, but nothing ran and there is no OK line" 0 "!$OK_LINE" "!deploy-check"
  expect_order "12n residual: make $form deploy: no step ran" ""
done
for e in "MAKEFLAGS=-o deploy" "MAKEFLAGS=-W deploy" "GNUMAKEFLAGS=-o deploy"; do
  reset_order
  m "$FX_FAIL" "$e" -- deploy
  expect "12o residual: env $e make deploy exits 0, nothing ran and there is no OK line" 0 "!$OK_LINE" "!deploy-check"
  expect_order "12p residual: env $e: no step ran" ""
done
reset_order
OUT="$(cd "$TMP" && env HOME="$CALLER_HOME" TMPDIR="$STAGE_TMP" "$MAKE" -s --no-print-directory -f "$MAKEFILE" -f "$X/ignore.mk" -C "$FX_FAIL" deploy 2>&1)"
RC=$?
expect "12q residual: a later makefile with .IGNORE: exits 0, but the recipe stops first: no OK line" 0 "deploy: FAIL - make read more than this Makefile" "!$OK_LINE" "!deploy-check"
expect_order "12r residual: a later makefile: no step ran" ""
OUT="$(cd "$TMP" && env HOME="$CALLER_HOME" TMPDIR="$STAGE_TMP" "$MAKE" -s --no-print-directory -f "$X/hide-list.mk" -f "$MAKEFILE" -C "$FX_FAIL" deploy 2>&1)"
RC=$?
expect "12s residual: an earlier makefile that hides itself with .IGNORE: exits 0 over a failing chain, like an edit of the Makefile, but with no OK line" 0 "$FAIL_LINE" "!$OK_LINE"
for f in -v -h; do
  reset_order
  m "$FX_FAIL" -- "$f" deploy
  expect "12t residual: make $f deploy exits 0 before reading any makefile: no OK line" 0 "!$OK_LINE" "!deploy-check"
  expect_order "12u residual: make $f deploy: no step ran" ""
done
bare -C "$X/other" deploy
expect "12v residual: make -C <dir> deploy runs that dir's makefile: no OK line" 0 "other-makefile-ran" "!$OK_LINE"
PL="$TMP/fx/planted-plain"
mkdir -p "$PL"
cp "$MAKEFILE" "$PL/Makefile"
printf 'deploy:\n\t@echo planted-ran\n' >"$PL/GNUmakefile"
bare -C "$PL" deploy
expect "12w residual: plain make reads a planted GNUmakefile first: no OK line" 0 "planted-ran" "!$OK_LINE"
m "$FX_FAIL" -- -o verify verify
expect "12x residual: make -o verify verify exits 0 with no stage run and no green line (direct make only; the hook's argv is fixed)" 0 "!verify: OK" "!: OK"
m "$FX_FAIL" -- -o secrets-history secrets-history
expect "12y residual: make -o secrets-history secrets-history exits 0 with nothing run" 0 "!secrets-history: OK" "!gitleaks"

unguarded() { # unguarded [VAR=value ...] -- <make args>
  local envs=()
  while [ "$#" -gt 0 ] && [ "$1" != "--" ]; do
    envs+=("$1")
    shift
  done
  [ "$#" -gt 0 ] && shift
  OUT="$(cd "$TMP" && env HOME="$CALLER_HOME" TMPDIR="$STAGE_TMP" "${envs[@]}" "$MAKE" -s --no-print-directory -f "$X/unguarded.mk" -C "$FX_FAIL" "$@" 2>&1)"
  RC=$?
}
unguarded -- -i deploy
expect "12z companion: without deploy in GATE_GOALS, make -i exits 0 over a failing chain" 0 "$FAIL_LINE"
unguarded MAKEFLAGS=i -- deploy
expect "12aa companion: without it, MAKEFLAGS=i exits 0 over a failing chain" 0 "$FAIL_LINE"
unguarded -- --eval=.IGNORE: deploy
expect "12ab companion: without it, --eval=.IGNORE: exits 0 over a failing chain" 0 "$FAIL_LINE"
reset_order
unguarded -- -n deploy
expect "12ac companion: without it, make -n exits 0 and prints the recipe" 0 "deploy-check.py"
expect_order "12ad companion: make -n ran no step" ""
group_end 12

# --- 13 network ---------------------------------------------------------------

D="$(fixture net-none)"
traced "$D" connect,sendto,sendmsg
RC=$?
OUT=""
expect "13a the no-target path runs under strace" 0
if grep -qE 'AF_INET6?' "$TRACE"; then
  fail "13b the no-target path made a network call (strace)"
else
  pass "13b the no-target path makes no AF_INET or AF_INET6 connect or send (strace)"
fi
traced "$FX_CLEAN" connect,sendto,sendmsg
RC=$?
expect "13c the activated path runs under strace" 0
if grep -qE 'AF_INET6?' "$TRACE"; then
  fail "13d the activated path made a network call (strace)"
else
  pass "13d the activated path makes no AF_INET or AF_INET6 connect or send (strace)"
fi
OUT="$(sealed env HOME="$CALLER_HOME" TMPDIR="$STAGE_TMP" "$MAKE" -s --no-print-directory -f "$MAKEFILE" -C "$D" deploy 2>&1)"
RC=$?
expect "13e with no network at all (bwrap --unshare-net) the no-target path passes" 0 "$NO_TARGET" "$OK_LINE"
OUT="$(sealed env HOME="$CALLER_HOME" TMPDIR="$STAGE_TMP" "$MAKE" -s --no-print-directory -f "$MAKEFILE" -C "$FX_CLEAN" deploy 2>&1)"
RC=$?
expect "13f with no network at all the activated path passes" 0 "$ALL4" "$OK_LINE"
group_end 13

# --- 14 no writes -------------------------------------------------------------

D="$(fixture nowrite)"
chain "$D"
step "$D" two 'echo a >"$TMPDIR/step-file"; mkdir -p "$HOME/x"; echo b >"$HOME/x/y"'
act_decl "$D"
commit "$D"
before="$(tree_state "$D")"
# An old mtime makes the stat data stale and is not racy against the index's own
# timestamp, so a git that takes the optional lock would rewrite the index.
touch -t 200001010000 "$D/tools/deploy/pre"
INDEX_BEFORE="$(sha256sum "$D/.git/index")"
stage "$D"
expect "14a a passing run, with a step writing to its TMPDIR and HOME" 0 "$ALL4"
[ "$(tree_state "$D")" = "$before" ]
check "14b the fixture is byte-identical after a passing run" $?
[ "$(sha256sum "$D/.git/index")" = "$INDEX_BEFORE" ]
check "14c git never rewrites the index, even with stale stat data (--no-optional-locks)" $?
traced "$D" openat
if grep -qF 'index.lock' "$TRACE"; then
  fail "14c2 git tried to take the index lock (strace)"
else
  grep -qF '.git/index' "$TRACE"
  check "14c2 git reads the index and never tries to take its lock (strace)" $?
fi
empty_stage
check "14d the run's temp dir is gone, with what the step wrote in it" $?
[ -z "$(ls -A "$CALLER_HOME")" ]
check "14e the caller's HOME is untouched" $?
step "$D" health 'exit 1'
commit "$D"
before="$(tree_state "$D")"
stage "$D"
expect "14f a failing run" nonzero "health exited 1"
[ "$(tree_state "$D")" = "$before" ] && empty_stage && [ -z "$(ls -A "$CALLER_HOME")" ]
check "14g a failing run leaves the fixture byte-identical, no temp dir and no HOME files" $?
D="$(fixture nowrite-none)"
before="$(tree_state "$D")"
touch -t 200001010000 "$D/tools/prism/deploy.toml"
INDEX_BEFORE="$(sha256sum "$D/.git/index")"
stage "$D"
expect "14h a no-target run" 0 "$NO_TARGET"
[ "$(tree_state "$D")" = "$before" ] && [ "$(sha256sum "$D/.git/index")" = "$INDEX_BEFORE" ] && empty_stage && [ -z "$(ls -A "$CALLER_HOME")" ]
check "14i a no-target run leaves the fixture, the index, the temp dir and HOME as they were" $?
[ -z "$(find "$TMP/fx" -name __pycache__ -print -quit)" ]
check "14j no bytecode was written in any fixture" $?
group_end 14

# --- 15 usage -----------------------------------------------------------------

u() {
  OUT="$(cd "$FX_CLEAN" && env -i PATH=/usr/bin:/bin "$PY" -I -B tools/prism/deploy-check.py "$@" 2>&1)"
  RC=$?
}
USAGE_LINE="usage: deploy-check.py run TMP GIT"
u
[ "$RC" -eq 2 ] && has "$USAGE_LINE"
check "15a no arguments: exit 2 and the usage" $?
u run
[ "$RC" -eq 2 ] && has "$USAGE_LINE"
check "15b run with too few arguments: exit 2" $?
u run a b c
[ "$RC" -eq 2 ] && has "$USAGE_LINE"
check "15c run with too many arguments: exit 2" $?
u env-diff .env.example
[ "$RC" -eq 2 ] && has "$USAGE_LINE"
check "15d env-diff with no live file argument: exit 2" $?
u other a b
[ "$RC" -eq 2 ] && has "$USAGE_LINE"
check "15e an unknown mode: exit 2" $?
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

# --- 16 real tree -------------------------------------------------------------

OUT="$(cd "$TMP" && env HOME="$CALLER_HOME" TMPDIR="$STAGE_TMP" "$MAKE" -s --no-print-directory -C "$ROOT" deploy 2>&1)"
RC=$?
expect "16a real tree: make deploy passes with the explicit no-deploy line" 0 "$NO_TARGET" "$OK_LINE"
OUT="$(sealed env HOME="$CALLER_HOME" TMPDIR="$STAGE_TMP" "$MAKE" -s --no-print-directory -C "$ROOT" deploy 2>&1)"
RC=$?
expect "16b real tree: it passes with no network and a read-only worktree (bwrap)" 0 "$NO_TARGET" "$OK_LINE"
for c in "-n deploy|-|-n" "-i deploy|-|-i" "deploy|MAKEFLAGS=i|-i" "deploy FOO=1|-|FOO=" "deploy|MAKEFILES=$X/ignore.mk|MAKEFILES" "--eval=.IGNORE: deploy|-|--eval"; do
  IFS='|' read -r args envv tok <<<"$c"
  read -r -a argv <<<"$args"
  if [ "$envv" = - ]; then
    OUT="$(cd "$TMP" && env HOME="$CALLER_HOME" TMPDIR="$STAGE_TMP" "$MAKE" --no-print-directory -C "$ROOT" "${argv[@]}" 2>&1)"
  else
    OUT="$(cd "$TMP" && env HOME="$CALLER_HOME" TMPDIR="$STAGE_TMP" "$envv" "$MAKE" --no-print-directory -C "$ROOT" "${argv[@]}" 2>&1)"
  fi
  RC=$?
  expect "16c real tree: $([ "$envv" = - ] || printf 'env %s ' "$envv")make $args is refused before any recipe" nonzero "deploy: FAIL - refused:" "$tok" "!deploy-check" "!$OK_LINE"
done
empty_stage
check "16d the real-tree runs removed their temp dirs" $?
worktree_check "16e the real worktree is unchanged (git status incl. ignored + content hashes)" "16e the real worktree changed during the test"

killall_fixture
cleanup
if [ ! -e "$TMP" ]; then
  pass "16f the temp dir is removed"
else
  fail "16f the temp dir $TMP still exists"
fi
group_end 16
fi
# END cases
BODY_ENDED=1
}

# The verdict sits outside the body, so a discarded body still reaches it.
REACHED_VERDICT=1
if [ -n "$ONLY_GROUP" ]; then
  want=0
  for g in $PLAN; do
    [ "${g%%:*}" = "$ONLY_GROUP" ] && want="${g##*:}"
  done
  if [ "$BODY_ENDED" = 1 ] && [ "$DONE" = "$ONLY_GROUP:$want" ] && [ "$N" -eq "$want" ] && [ "$FAILED" -eq 0 ]; then
    echo "deploy-gate-test: GROUP $ONLY_GROUP - ${N}/${N} checks passed"
    exit 0
  fi
  echo "deploy-gate-test: GROUP $ONLY_GROUP FAILED - ${FAILED} of ${N} checks failed (plan $ONLY_GROUP:$want, ran $DONE)"
  exit 1
fi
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
  echo "deploy-gate-test: OK - ${N}/${N} checks passed"
  exit 0
fi
echo "deploy-gate-test: FAILED - ${FAILED} of ${N} checks failed"
exit 1
