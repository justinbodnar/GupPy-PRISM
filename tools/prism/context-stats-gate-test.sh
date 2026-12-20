#!/usr/bin/env bash
#
# tools/prism/context-stats-gate-test.sh - CLI self-test for `make context-stats`
# (the Makefile target and tools/prism/context-stats.py; ADR-0020).
#
# Run on demand: tools/prism/context-stats-gate-test.sh   (exit 0 = all cases pass).
# Needs make, git, timeout, strace, bwrap, mkfifo, realpath, sha256sum and
# .venv/bin/python (make dev). It never reaches the network and never skips.
#
# Deliberately NOT chained into `make verify`. Run it after touching the script or
# its recipe. Direct cases run a copy of the real script inside a fixture checkout, so
# the script's own location makes the fixture the checkout. Recipe cases run the REAL
# Makefile against the fixture. Every transcript is synthetic JSONL or SQLite written
# here at run time, from hand-written table definitions that carry only the measured
# column names, and every field a real transcript would use for content holds a canary.
#
# It departs from the other self-tests' helpers in four places, because copying them
# unchanged would let these assertions pass for the wrong reason:
#   - TMP is resolved with realpath, because the script resolves its own path and an
#     unresolved symlink would give a false "no data". A normal fixture whose encoded
#     name reaches 150 characters stops the run, since it would otherwise drift into
#     the over-200 branch;
#   - CLAUDE_CONFIG_DIR, CODEX_HOME, XDG_DATA_HOME, OPENCODE_DB, AGENT and TREND are
#     unset, and HOME is always a fixture, so no case can open a real transcript;
#   - exit codes are compared exactly, on direct runs, because make turns every failure
#     into 2. stdout and stderr go to separate files, and on every direct run each line
#     of both must match the allow-list. make's own error line holds an absolute path,
#     so recipe cases are not held to it;
#   - strace runs on the script itself with a fresh trace file, and the Python exec and
#     the transcript open must appear in it, so a denied ptrace or a stale trace cannot
#     pass the "absent" checks.
#
# Group 19 is sabotage: it breaks a copy of the script on purpose and requires a named
# case to pass on the clean copy and fail on the mutant, with the group reaching its
# end marker. A replacement whose anchor no longer matches exactly once fails, so the
# group cannot rot unnoticed.
#
# Assertions use here-strings, never `printf | grep -q`, which fails under pipefail
# when the writer takes SIGPIPE.

set -uo pipefail

# make imports these two dotted names from the environment; bash cannot unset them.
if grep -q '^\.\(SHELLFLAGS\|EXTRA_PREREQS\)=' <<<"$(env)"; then
  exec env -u .SHELLFLAGS -u .EXTRA_PREREQS bash "${BASH_SOURCE[0]}" "$@"
fi
unset MAKEFLAGS GNUMAKEFLAGS MFLAGS MAKEFILES MAKELEVEL MAKEOVERRIDES MAKECMDGOALS BASH_ENV ENV LD_PRELOAD
unset CLAUDE_CONFIG_DIR CODEX_HOME XDG_DATA_HOME OPENCODE_DB AGENT TREND

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(git -C "$HERE" rev-parse --show-toplevel 2>/dev/null || true)"
if [ -z "$ROOT" ]; then
  echo "context-stats-gate-test: $HERE is not inside a git worktree" >&2
  exit 1
fi
MAKEFILE="$ROOT/Makefile"
SCRIPT_SRC="$ROOT/tools/prism/context-stats.py"
PY="$ROOT/.venv/bin/python"
for f in "$MAKEFILE" "$SCRIPT_SRC"; do
  if [ ! -f "$f" ]; then
    echo "context-stats-gate-test: $f not found" >&2
    exit 1
  fi
done
for t in make git timeout strace bwrap mkfifo realpath sha256sum; do
  if ! command -v "$t" >/dev/null 2>&1; then
    echo "context-stats-gate-test: $t not found on PATH (needed: make, git, timeout, strace, bwrap, mkfifo, realpath, sha256sum)" >&2
    exit 1
  fi
done
if [ ! -x "$PY" ]; then
  echo "context-stats-gate-test: $PY not found - run make dev first" >&2
  exit 1
fi
if [ "$(id -u)" -eq 0 ]; then
  echo "context-stats-gate-test: run this as a normal user: root ignores the file modes the unreadable-file cases depend on" >&2
  exit 1
fi
MAKE="$(command -v make)"
TIMEOUT="$(command -v timeout)"
STRACE="$(command -v strace)"
BWRAP="$(command -v bwrap)"
WATCHDOG=20

TMP="$(realpath -e "$(mktemp -d "${TMPDIR:-/tmp}/cs-gate.XXXXXX")")" || exit 1
export GIT_CEILING_DIRECTORIES="$TMP"
FXROOT="$TMP/f"
T_OUT="$TMP/stdout"
T_ERR="$TMP/stderr"
TRACE="$TMP/trace"
MUTANT="$TMP/mutant.py"
ALLOW="$TMP/allow"
mkdir -p "$FXROOT"

cleanup() {
  if [ -n "${TMP:-}" ] && [ -d "$TMP" ]; then
    chmod -R u+rwx "$TMP" 2>/dev/null
    rm -rf -- "$TMP"
  fi
}
# --- completion ledger (ROADMAP Session 1.30) ----------------------------------
# PLAN is every case group with its exact case count, in run order. The case body
# below is ONE top-level command: bash answers a fatal arithmetic error by discarding
# the current top-level command and running on with the next, so this makes such an
# error skip the rest of the body, not one loop. The verdict compares what ran with
# PLAN, and only an exact match can print OK.
PLAN="00:15 01:4 02:9 03:6 04:6 05:11 06:24 07:7 08:7 09:6 10:5 11:13 12:5 13:7 14:23 15:20 16:12 17:7 18:17 21:10 22:9 23:8 24:34 25:13 26:19 19:92 guard:12 20:4"
SELF_NAME="context-stats-gate-test"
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
  git -C "$ROOT" --no-optional-locks status --porcelain --untracked-files=all --ignored 2>&1
  (cd "$ROOT" && git --no-optional-locks ls-files -z -c -o --exclude-standard | xargs -0 -r sha256sum 2>/dev/null)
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

# The script under test. Group 19 points this at a mutant.
SCRIPT_UNDER_TEST="$SCRIPT_SRC"

# Every line the script may print on either stream.
TITLE="(claude-code|codex|opencode)"
cat >"$ALLOW" <<EOF
context-stats: $TITLE - latest of [0-9]+ sessions? started at this checkout's root
context-stats: $TITLE - first-turn load per session, oldest first
  started \(UTC\)         first-turn load  session
  [0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z +[0-9,]+  [0-9A-Za-z_-]{8,36}
  session            ([0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}|ses_[0-9a-f]{12}[0-9A-Za-z]{14})
  started            [0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z
  first-turn load    [0-9,]+ tokens
    [a-z_]+ +[0-9,]+
  skipped [0-9]+, malformed [0-9]+, unreadable [0-9]+
  min=[0-9,]+ median=[0-9,]+ mean=[0-9,]+ max=[0-9,]+ \([0-9]+ sessions?\)
context-stats: $TITLE - FAIL - [0-9]+ malformed transcripts?: the format may have changed \(ADR-0020\)
context-stats: $TITLE - FAIL - [0-9]+ transcripts? could not be read, so this report may miss sessions \(ADR-0020\)
context-stats: $TITLE - FAIL - the transcript location is unusable \(ADR-0020\)
context-stats: $TITLE - FAIL - the reader failed \(ADR-0020\)
context-stats: $TITLE - no first turn yet for this checkout \(skipped [0-9]+\)
context-stats: $TITLE - no transcripts for this checkout
context-stats: FAIL - bad arguments\. usage: context-stats\.py \[--agent NAME\] \[--trend\]
context-stats: FAIL - the report could not be written
usage: context-stats\.py \[--agent NAME\] \[--trend\]
context-stats: unsupported agent ('[A-Za-z0-9._-]{1,64}'|\(name not shown\)): readers exist for claude-code, codex, opencode \(ADR-0020\)
EOF

NO_CODEX="context-stats: codex - no transcripts for this checkout"
NO_CLAUDE="context-stats: claude-code - no transcripts for this checkout"
NO_OPENCODE="context-stats: opencode - no transcripts for this checkout"
UNUSABLE="the transcript location is unusable"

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

# sid <n>: a synthetic session id. The leading digits differ, so the trend's 8-character
# prefix tells sessions apart.
sid() { printf '%08x-0000-4000-8000-%012x' "$1" "$1"; }
S1="$(sid 1)"
S2="$(sid 2)"
S3="$(sid 3)"
S4="$(sid 4)"

# enc <path>: the project folder's name, computed here independently of the script.
enc() { LC_ALL=C.UTF-8 sed 's/[^a-zA-Z0-9]/-/g' <<<"$1"; }

OPS="$TMP/ops"

# fresh <name>: a clean fixture checkout at the same path every time, in FX.
fresh() {
  FX="$FXROOT/$1"
  chmod -R u+rwx "$FX" 2>/dev/null
  rm -rf -- "$FX"
  mkdir -p "$FX/tools/prism" "$FX/home"
  cp "$SCRIPT_UNDER_TEST" "$FX/tools/prism/context-stats.py"
  SCRIPT_PATH="$FX/tools/prism/context-stats.py"
  ODB="$FX/home/.local/share/opencode/opencode.db"
  : >"$OPS"
  ENVX=()
  if [ "${2:-}" != long ] && [ "${#FX}" -ge 150 ]; then
    echo "context-stats-gate-test: TMPDIR is too deep: a normal fixture's encoded name reached 150 characters; use a shorter TMPDIR" >&2
    exit 1
  fi
}

# Claude Code rows. c_asst <sid> <cwd> <ts> <input> <create> <read> [extra] [model] [sidechain]
c_mode() { printf '{"type":"mode","mode":"CANARY-MODE","sessionId":"%s"}\n' "$1"; }
c_user() {
  printf '{"type":"user","message":{"role":"user","content":"CANARY-USER-TEXT"},"isSidechain":false,"cwd":"%s","sessionId":"%s","timestamp":"%s"}\n' "$2" "$1" "$3"
}
c_asst() {
  printf '{"type":"assistant","isSidechain":%s,%s"cwd":"%s","sessionId":"%s","timestamp":"%s","message":{"id":"msg_canary_%s","model":"%s","role":"assistant","content":[{"type":"text","text":"CANARY-ASSISTANT-TEXT"}],"usage":{"input_tokens":%s,"cache_creation_input_tokens":%s,"cache_read_input_tokens":%s,"output_tokens":7}}}\n' \
    "${9:-false}" "${7:-}" "$2" "$1" "$3" "$4" "${8:-CANARY-MODEL}" "$4" "$5" "$6"
}
c_usage() { # c_usage <sid> <cwd> <ts> <raw usage JSON>
  printf '{"type":"assistant","isSidechain":false,"cwd":"%s","sessionId":"%s","timestamp":"%s","message":{"id":"msg_canary","model":"CANARY-MODEL","role":"assistant","content":[{"type":"text","text":"CANARY-ASSISTANT-TEXT"}],"usage":%s}}\n' "$2" "$1" "$3" "$4"
}
GOOD_USAGE='{"input_tokens":3,"cache_creation_input_tokens":2000,"cache_read_input_tokens":40000,"output_tokens":7}'

claude_dir() { printf '%s/.claude/projects/%s' "$FX/home" "$(enc "$FX")"; }

# cs <sid> <ts> <input> <create> <read>: one good session for this fixture, with a
# repeated row for the same response and a later, larger turn that must not count.
cs() {
  local d
  d="$(claude_dir)"
  mkdir -p "$d"
  {
    c_mode "$1"
    c_user "$1" "$FX" "$2"
    c_asst "$1" "$FX" "$2" "$3" "$4" "$5"
    c_asst "$1" "$FX" "$2" "$3" "$4" "$5"
    c_user "$1" "$FX" "$2"
    c_asst "$1" "$FX" "$2" 8 900000 800000
  } >"$d/$1.jsonl"
}

# Codex rows. x_meta <id> <cwd> <ts> [extra payload fields] [source JSON]
x_meta() {
  printf '{"timestamp":"%s","type":"session_meta","payload":{%s"id":"%s","timestamp":"%s","cwd":"%s","originator":"CANARY-ORIGINATOR","cli_version":"0.0.0","source":%s,"base_instructions":{"text":"CANARY-INSTRUCTIONS"}}}\n' \
    "$3" "${4:-}" "$1" "$3" "$2" "${5:-\"cli\"}"
}
x_text() {
  printf '{"timestamp":"%s","type":"response_item","payload":{"type":"message","role":"user","content":[{"type":"input_text","text":"CANARY-CODEX-TEXT"}]}}\n' "$1"
}
x_turn() { printf '{"timestamp":"%s","type":"turn_context","payload":{"cwd":"%s","model":"CANARY-MODEL"}}\n' "$1" "$2"; }
x_null() { printf '{"timestamp":"%s","type":"event_msg","payload":{"type":"token_count","info":null,"rate_limits":null}}\n' "$1"; }
# x_count <ts> <last input> <last cached> <cumulative input>
x_count() {
  printf '{"timestamp":"%s","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":%s,"cached_input_tokens":%s,"output_tokens":11,"reasoning_output_tokens":0,"total_tokens":%s},"last_token_usage":{"input_tokens":%s,"cached_input_tokens":%s,"output_tokens":11,"reasoning_output_tokens":0,"total_tokens":%s},"model_context_window":1000000},"rate_limits":null}}\n' \
    "$1" "$4" "$3" "$(($4 + 11))" "$2" "$3" "$(($2 + 11))"
}
x_path() { # x_path <YYYY/MM/DD> <id>: creates the folder and prints the rollout's path
  local d="$FX/home/.codex/sessions/$1"
  mkdir -p "$d"
  printf '%s/rollout-2026-03-04T05-06-07-%s.jsonl' "$d" "$2"
}
# xs <date folder> <id> <ts> <input> <cached>: one good rollout for this fixture.
xs() {
  {
    x_meta "$2" "$FX" "$3"
    x_text "$3"
    x_null "$3"
    x_count "$3" "$4" "$5" "$4"
    x_text "$3"
    x_count "$3" 12000 11000 "$(($4 + 12000))"
  } >"$(x_path "$1" "$2")"
}

# OpenCode: a synthetic SQLite database, built in one pass from the operations the
# helpers below queue up. The second argument is the state its files are left in:
#   clean           closed normally, so there is no -wal and no -shm
#   rollback        clean, but not in WAL mode
#   crashed         exited without closing: the rows exist only in -wal, -shm is left
#   crashed-no-shm  crashed, with -shm gone
#   empty           exited after a truncating checkpoint: -wal is empty, -shm is left
#   empty-no-shm    empty, with -shm gone
#   live            still open, with the rows only in -wal (ends itself after 30 s)
#   live-empty      still open after a truncating checkpoint: the dev host's usual state
OCFX="$TMP/ocfx.py"
READY="$TMP/ready"
cat >"$OCFX" <<'EOF'
import os
import sqlite3
import sys
import time

state, database, ops, ready, extra = sys.argv[1:6]
os.makedirs(os.path.dirname(database), exist_ok=True)
db = sqlite3.connect(database, isolation_level=None)
db.execute("PRAGMA journal_mode=" + ("DELETE" if state == "rollback" else "WAL")).fetchall()
db.execute("PRAGMA wal_autocheckpoint=0").fetchall()
db.executescript("""
CREATE TABLE project (id TEXT PRIMARY KEY, worktree TEXT NOT NULL, time_created INTEGER NOT NULL);
CREATE TABLE session (
  id TEXT PRIMARY KEY, project_id TEXT NOT NULL, parent_id TEXT, slug TEXT NOT NULL,
  directory TEXT NOT NULL, path TEXT, title TEXT NOT NULL, version TEXT NOT NULL,
  summary_diffs TEXT, metadata TEXT, permission TEXT, agent TEXT, model TEXT,
  time_created INTEGER NOT NULL, time_updated INTEGER NOT NULL, time_archived INTEGER);
CREATE TABLE message (
  id TEXT PRIMARY KEY, session_id TEXT NOT NULL, time_created INTEGER NOT NULL,
  time_updated INTEGER NOT NULL, data TEXT NOT NULL);
CREATE TABLE part (
  id TEXT PRIMARY KEY, message_id TEXT NOT NULL, session_id TEXT NOT NULL,
  time_created INTEGER NOT NULL, time_updated INTEGER NOT NULL, data TEXT NOT NULL);
CREATE TABLE session_message (
  id TEXT PRIMARY KEY, session_id TEXT NOT NULL, type TEXT NOT NULL, seq INTEGER NOT NULL,
  time_created INTEGER NOT NULL, time_updated INTEGER NOT NULL, data TEXT NOT NULL);
INSERT INTO project VALUES ('CANARY-PROJECT', 'CANARY-WORKTREE', 0);
""")
if state != "rollback":
    db.execute("PRAGMA wal_checkpoint(TRUNCATE)").fetchall()
with open(ops, encoding="utf-8") as lines:
    for line in lines:
        kind, *f = line.rstrip("\n").split("\t")
        if kind == "session":
            db.execute(
                "INSERT INTO session VALUES (?, 'CANARY-PROJECT', ?, 'CANARY-SLUG', ?, 'CANARY-PATH',"
                " 'CANARY-TITLE', 'CANARY-VERSION', '[\"CANARY-DIFFS\"]', '{\"k\":\"CANARY-METADATA\"}',"
                " '[\"CANARY-PERMISSION\"]', 'CANARY-AGENT', 'CANARY-MODEL', ?, 1999999999999, NULL)",
                (f[0], f[3] or None, f[1], f[2]),
            )
        elif kind == "message":
            db.execute("INSERT INTO message VALUES (?, ?, ?, 1999999999999, ?)", f)
        elif kind == "part":
            db.execute("INSERT INTO part VALUES (?, ?, ?, 0, 0, ?)", f)
        elif kind == "v2":
            db.execute(
                "INSERT INTO session_message VALUES (?, ?, 'CANARY-TYPE', 1, 0, 0, '{\"k\":\"CANARY-V2\"}')", f
            )
if extra:
    db.executescript(extra)
if state in ("clean", "rollback"):
    db.close()
    sys.exit(0)
if "empty" in state:
    db.execute("PRAGMA wal_checkpoint(TRUNCATE)").fetchall()
if state.endswith("no-shm"):
    os.unlink(database + "-shm")
if state.startswith("live"):
    open(ready, "w").close()
    time.sleep(30)
os._exit(0)
EOF

# oid <n>: a synthetic session id, in the measured shape. The trend shows its last eight.
oid() { printf 'ses_%012xAbCdEfGhIj%04d' "$1" "$1"; }
O1="$(oid 1)"
O2="$(oid 2)"
O3="$(oid 3)"
T0=1772600767000 # 2026-03-04T05:06:07Z
GOODT='{"input":9000,"output":7,"reasoning":0,"cache":{"read":0,"write":0}}'

o_op() {
  local IFS=$'\t'
  printf '%s\n' "$*" >>"$OPS"
}
o_session() { o_op session "$1" "$2" "$3" "${4:-}"; } # <id> <directory> <ms> [parent]
o_msg() { o_op message "$1" "$2" "$3" "$4"; }         # <message id> <session id> <ms> <raw data>
o_part() { o_op part "$1" "$2" "$3" "$4"; }           # <part id> <message id> <session id> <raw data>
o_user() {                                            # <session id> <message id> <ms>
  o_msg "$2" "$1" "$3" "{\"role\":\"user\",\"time\":{\"created\":$3},\"agent\":\"CANARY-AGENT\",\"model\":{\"providerID\":\"CANARY-PROVIDER\",\"modelID\":\"CANARY-MODEL\"},\"summary\":{\"diffs\":[\"CANARY-DIFF\"]}}"
  o_part "prt_${2}_a" "$2" "$1" '{"type":"text","text":"CANARY-USER-TEXT"}'
}
# o_tokens <input> <cache read> <cache write>
o_tokens() {
  printf '{"total":%s,"input":%s,"output":7,"reasoning":0,"cache":{"write":%s,"read":%s}}' "$(($1 + $2 + $3 + 7))" "$1" "$3" "$2"
}
# o_reply_raw <session id> <message id> <ms> <tokens JSON> <step tokens JSON, empty for none>
#             [time JSON] [extra message fields]
o_reply_raw() {
  local clock="${6:-}" extra="${7:-}"
  [ -n "$clock" ] || clock="{\"created\":$3,\"completed\":$(($3 + 5))}"
  o_msg "$2" "$1" "$3" "{\"role\":\"assistant\",${extra}\"time\":$clock,\"parentID\":\"CANARY-PARENT\",\"modelID\":\"CANARY-MODEL\",\"providerID\":\"CANARY-PROVIDER\",\"mode\":\"CANARY-MODE\",\"agent\":\"CANARY-AGENT\",\"path\":{\"cwd\":\"CANARY-CWD\",\"root\":\"CANARY-ROOT\"},\"cost\":0,\"tokens\":$4,\"finish\":\"CANARY-FINISH\"}"
  o_part "prt_${2}_a" "$2" "$1" '{"type":"step-start","snapshot":"CANARY-SNAPSHOT"}'
  o_part "prt_${2}_b" "$2" "$1" '{"type":"reasoning","text":"CANARY-REASONING"}'
  o_part "prt_${2}_c" "$2" "$1" '{"type":"tool","tool":"CANARY-TOOL","state":{"status":"completed","input":{"filePath":"CANARY-INPUT"},"output":"CANARY-OUTPUT"}}'
  [ -z "$5" ] || o_part "prt_${2}_d" "$2" "$1" "{\"type\":\"step-finish\",\"reason\":\"CANARY-REASON\",\"cost\":0,\"snapshot\":\"CANARY-SNAPSHOT\",\"tokens\":$5}"
}
# o_reply <session id> <message id> <ms> <input> <cache read> <cache write>
o_reply() {
  local t
  t="$(o_tokens "$4" "$5" "$6")"
  o_reply_raw "$1" "$2" "$3" "$t" "$t"
}
# ocs <session id> <ms> <input> <cache read> <cache write>: one good session for this
# fixture, with a later, larger turn that must not count.
ocs() {
  o_session "$1" "$FX" "$2"
  o_user "$1" "msg_${1}_1" "$2"
  o_reply "$1" "msg_${1}_2" "$(($2 + 1))" "$3" "$4" "$5"
  o_user "$1" "msg_${1}_3" "$(($2 + 2))"
  o_reply "$1" "msg_${1}_4" "$(($2 + 3))" 8 900000 800000
}
o_build() { "$PY" -I -B -S "$OCFX" "${1:-clean}" "$ODB" "$OPS" "$READY" "${2:-}" </dev/null; } # [state] [SQL]
# o_one <directory> [state]: session O1 with one reply of 9,000 tokens, built.
o_one() {
  o_session "$O1" "$1" "$T0"
  o_reply "$O1" msg_1 "$((T0 + 1))" 9000 0 0
  o_build "${2:-clean}"
}
# o_live <live|live-empty>: a writer holding the database open, until o_stop. Its working
# directory is the fixture, so group 20 sees it if it is ever left behind.
LIVE=""
o_live() {
  local i
  rm -f "$READY"
  (cd "$FX" && exec "$PY" -I -B -S "$OCFX" "$1" "$ODB" "$OPS" "$READY" "") </dev/null &
  LIVE=$!
  for i in $(seq 1 200); do
    [ -e "$READY" ] && return 0
    sleep 0.05
  done
  return 1
}
o_stop() { { kill -9 "$LIVE" && wait "$LIVE"; } 2>/dev/null; }
# o_files: the hash, modification time and size of all three files, or "absent".
o_files() {
  local f
  for f in "$ODB" "$ODB-wal" "$ODB-shm"; do
    if [ -e "$f" ]; then
      printf '%s %s %s\n' "$(sha256sum <"$f")" "$(stat -c '%.9Y %s' "$f")" "${f##*/}"
    else
      printf 'absent %s\n' "${f##*/}"
    fi
  done
}

# run [args...]: the fixture's script, directly, from the fixture. Sets RC, OUT, ERR, ALL.
run_in() {
  local cwd="$1"
  shift
  (cd "$cwd" && "$TIMEOUT" -k 2 "$WATCHDOG" env -i PATH=/usr/bin:/bin HOME="$FX/home" "${ENVX[@]+"${ENVX[@]}"}" \
    "$PY" -I -B -S "$SCRIPT_PATH" "$@") >"$T_OUT" 2>"$T_ERR" </dev/null
  RC=$?
  OUT="$(cat "$T_OUT")"
  ERR="$(cat "$T_ERR")"
  ALL="$OUT"$'\n'"$ERR"
}
run() { run_in "$FX" "$@"; }

has() { grep -qF -- "$1" <<<"$ALL"; }
show() { sed 's/^/      /' <<<"$ALL"; }
# allowed: 0 when every line on both streams matches the allow-list.
allowed() {
  ! LC_ALL=C grep -avxE -f "$ALLOW" "$T_OUT" >/dev/null && ! LC_ALL=C grep -avxE -f "$ALLOW" "$T_ERR" >/dev/null
}

# expect <case> <exact exit> <needle>...: a direct run's exit, needles and allow-list.
# A needle starting with ! must be absent.
expect() {
  local name="$1" want="$2" ok=1 why="" needle
  shift 2
  [ "$RC" -eq "$want" ] || {
    ok=0
    why=" want exit $want, got exit $RC;"
  }
  for needle in "$@"; do
    case "$needle" in
    '!'*) if has "${needle#!}"; then
      ok=0
      why="$why present: ${needle#!};"
    fi ;;
    *) has "$needle" || {
      ok=0
      why="$why missing: $needle;"
    } ;;
    esac
  done
  allowed || {
    ok=0
    why="$why a line is outside the allow-list;"
  }
  if [ "$ok" -eq 1 ]; then
    pass "$name"
  else
    fail "$name:$why"
    show
  fi
}

# same <case> <expected stdout>: exit 0, exact stdout, empty stderr, allow-list.
same() {
  if [ "$RC" -eq 0 ] && [ "$(cat "$T_OUT")" = "$2" ] && [ ! -s "$T_ERR" ] && allowed; then
    pass "$1"
  else
    fail "$1: got exit $RC and this output:"
    show
  fi
}

# --- 00 shape ----------------------------------------------------------------
group_00() {
  local chain gate
  [ ! -x "$SCRIPT_SRC" ] && [ "$(head -c 2 "$SCRIPT_SRC")" != '#!' ] && [ -x "$HERE/context-stats-gate-test.sh" ]
  check "00a the script is not executable and has no shebang; this self-test is executable" $?

  "$PY" -I -B -S -c '
import ast, sys
tree = ast.parse(open(sys.argv[1], encoding="utf-8").read())
names = set()
for node in ast.walk(tree):
    if isinstance(node, ast.Import):
        names |= {alias.name.split(".")[0] for alias in node.names}
    elif isinstance(node, ast.ImportFrom):
        names.add((node.module or "").split(".")[0])
banned = {"subprocess", "socket", "ssl", "urllib", "http", "ftplib", "smtplib", "multiprocessing", "shutil", "tempfile", "pty"}
sys.exit(1 if names - set(sys.stdlib_module_names) or names & banned else 0)
' "$SCRIPT_SRC"
  check "00b imports are stdlib only, with nothing that spawns, connects or writes temp files" $?

  "$PY" -I -B -S -c '
import ast, sys
tree = ast.parse(open(sys.argv[1], encoding="utf-8").read())
for function in ast.walk(tree):
    if isinstance(function, ast.FunctionDef) and function.name not in {"say", "warn", "main"}:
        for node in ast.walk(function):
            if isinstance(node, ast.Call) and getattr(node.func, "id", "") == "print":
                sys.exit(1)
' "$SCRIPT_SRC"
  check "00c only the core output functions call print, so a reader cannot print" $?

  grep -qE '^\.PHONY: .*\bcontext-stats\b' "$MAKEFILE"
  check "00d context-stats is .PHONY" $?

  chain="$(grep -E '^verify:' "$MAKEFILE")"
  gate="$(grep -E '^override GATE_GOALS :=' "$MAKEFILE")"
  [ "$chain" = "verify: secrets structure markdown readme-sections cs imports types test audit security-gate e2e" ]
  check "00e the verify chain is unchanged: not a stage" $?
  [ "$gate" = "override GATE_GOALS := verify secrets-history deploy" ]
  check "00f GATE_GOALS is unchanged: not a gate goal" $?
  ! grep -q 'context-stats' "$ROOT/.github/workflows/verify.yml"
  check "00g CI does not run it" $?

  grep -qxF 'context-stats: override SHELL := /bin/sh' "$MAKEFILE" && grep -qxF 'context-stats: override .SHELLFLAGS := -c' "$MAKEFILE"
  check "00h the recipe pins its shell" $?
  grep -qxF 'override CONTEXT_STATS_PYTHON := .venv/bin/python' "$MAKEFILE" && grep -qF -- '"$(CONTEXT_STATS_PYTHON)" -I -B -S "$(CONTEXT_STATS)"' "$MAKEFILE"
  check "00i the recipe runs the locked interpreter with -I -B -S" $?

  grep -qE '^\| \[0020\]\(0020-[a-z0-9-]+\.md\) \|' "$ROOT/docs/adr/README.md"
  check "00j ADR-0020 has an Index row" $?
  grep -qF '`make context-stats TREND=1`' "$ROOT/AGENTS.md" && ! grep -qF 'A context-stats gate is not yet wired' "$ROOT/AGENTS.md"
  check "00k AGENTS.md points the orient-phase floor at the command" $?
  local preamble
  preamble="$(sed -n '/^## Tool-permission preamble$/,/^## Module index$/p' "$ROOT/AGENTS.md")"
  grep -qF '`tools/prism/context-stats-gate-test.sh`' <<<"$preamble" && ! grep -qF 'make context-stats' <<<"$preamble"
  check "00l the preamble lists this self-test and not the command, which reads private transcripts" $?
  grep -qF '`make context-stats`' "$ROOT/PRISM.md" && grep -qF 'ADR-0020' "$ROOT/PRISM.md"
  check "00m PRISM.md's deferred item points at the command and the ADR" $?
  grep -qE '^\| \[0022\]\(0022-[a-z0-9-]+\.md\) \|' "$ROOT/docs/adr/README.md"
  check "00n ADR-0022 has an Index row" $?
  grep -qxF '## A self-hosted model' "$ROOT/docs/AGENT-REFERENCE.md" && grep -qF 'A reader, measured on one session (ADR-0022)' "$ROOT/docs/AGENT-REFERENCE.md" && ! grep -qF 'No reader, so' "$ROOT/docs/AGENT-REFERENCE.md"
  check "00o AGENT-REFERENCE.md has the self-hosted section and names OpenCode's reader" $?
}

# --- 01 Claude golden --------------------------------------------------------
group_01() {
  fresh g01
  cs "$S1" 2026-03-04T05:06:07.000Z 3 2000 40000
  run
  expect "01a one session: exit 0 and both readers report" 0 "claude-code - latest of 1 session started" "$NO_CODEX"
  same "01b exact report: input + cache creation + cache read of the first turn" "context-stats: claude-code - latest of 1 session started at this checkout's root
  session            $S1
  started            2026-03-04T05:06:07Z
  first-turn load    42,003 tokens
    input_tokens                     3
    cache_creation_input_tokens  2,000
    cache_read_input_tokens     40,000
  skipped 0, malformed 0, unreadable 0
$NO_CODEX
$NO_OPENCODE"
  expect "01c a later, larger turn does not count" 0 "42,003" "!900,000" "!1,700,008"
  run --agent claude-code
  expect "01d --agent claude-code reports only that reader" 0 "42,003" "!codex"
}

# --- 02 Claude trend ---------------------------------------------------------
group_02() {
  fresh g02
  cs "$S1" 2026-01-01T00:00:00.000Z 0 0 3000
  cs "$S2" 2026-01-02T00:00:00.000Z 0 0 1000
  cs "$S3" 2026-01-03T00:00:00.000Z 0 0 2000
  run --agent claude-code --trend
  same "02a exact trend: oldest first, 8-character ids" "context-stats: claude-code - first-turn load per session, oldest first
  started (UTC)         first-turn load  session
  2026-01-01T00:00:00Z            3,000  00000001
  2026-01-02T00:00:00Z            1,000  00000002
  2026-01-03T00:00:00Z            2,000  00000003
  min=1,000 median=2,000 mean=2,000 max=3,000 (3 sessions)
  skipped 0, malformed 0, unreadable 0"
  expect "02b min, mean and max" 0 "min=1,000" "mean=2,000" "max=3,000"
  expect "02c the median is of sorted loads, not the chronological middle" 0 "median=2,000"
  fresh g02
  cs "$S1" 2026-01-01T00:00:00.000Z 0 0 1000
  cs "$S2" 2026-01-02T00:00:00.000Z 0 0 2001
  run --agent claude-code --trend
  expect "02d an even count's median and mean print as integers" 0 "median=1,500" "mean=1,500" "!1,500.5" "!.5 "
  fresh g02
  cs "$S1" 2026-01-01T00:00:00.000Z 0 0 1234
  run --agent claude-code --trend
  expect "02e a single session" 0 "min=1,234 median=1,234 mean=1,234 max=1,234 (1 session)"
  fresh g02
  run --agent claude-code --trend
  expect "02f no sessions: no statistics line and no crash" 4 "$NO_CLAUDE" "!min="
  # Ids that share their first eight characters (ROADMAP Session 1.45).
  fresh g02
  cs 00000001-1000-4000-8000-000000000001 2026-01-01T00:00:00.000Z 0 0 3000
  cs 00000001-2000-4000-8000-000000000002 2026-01-02T00:00:00.000Z 0 0 1000
  run --agent claude-code --trend
  same "02g two ids with the same first eight: the column widens until they differ" "context-stats: claude-code - first-turn load per session, oldest first
  started (UTC)         first-turn load  session
  2026-01-01T00:00:00Z            3,000  00000001-1
  2026-01-02T00:00:00Z            1,000  00000001-2
  min=1,000 median=2,000 mean=2,000 max=3,000 (2 sessions)
  skipped 0, malformed 0, unreadable 0"
  fresh g02
  cs 00000001-1000-4000-8000-000000000001 2026-01-01T00:00:00.000Z 0 0 3000
  cs 00000001-2000-4000-8000-000000000002 2026-01-02T00:00:00.000Z 0 0 1000
  cs "$S3" 2026-01-03T00:00:00.000Z 0 0 2000
  run --agent claude-code --trend
  same "02h a mix: an id that already differs is cut to the same wider column" "context-stats: claude-code - first-turn load per session, oldest first
  started (UTC)         first-turn load  session
  2026-01-01T00:00:00Z            3,000  00000001-1
  2026-01-02T00:00:00Z            1,000  00000001-2
  2026-01-03T00:00:00Z            2,000  00000003-0
  min=1,000 median=2,000 mean=2,000 max=3,000 (3 sessions)
  skipped 0, malformed 0, unreadable 0"
  fresh g02
  cs 00000001-0000-4000-8000-000000000001 2026-01-01T00:00:00.000Z 0 0 3000
  cs 00000001-0000-4000-8000-000000000002 2026-01-02T00:00:00.000Z 0 0 1000
  run --agent claude-code --trend
  expect "02i ids that differ only in their last character print whole" 0 "00000001-0000-4000-8000-000000000001" "00000001-0000-4000-8000-000000000002"
}

# --- 03 Claude selection -----------------------------------------------------
group_03() {
  local d
  fresh g03
  cs "$S1" 2026-03-04T05:06:07.000Z 3 2000 40000
  d="$(claude_dir)"
  {
    c_mode "$S1.orphaned-2026-abc"
    c_user "$S1.orphaned-2026-abc" "$FX" 2026-03-05T00:00:00.000Z
    c_asst "$S1.orphaned-2026-abc" "$FX" 2026-03-05T00:00:00.000Z 1 1 1
  } >"$d/$S1.orphaned-2026-abc.jsonl"
  run --agent claude-code
  expect "03a a set-aside <session>.orphaned-*.jsonl is not a session" 0 "latest of 1 session" "42,003" "malformed 0"

  fresh g03
  cs "$S1" 2026-03-04T05:06:07.000Z 3 2000 40000
  d="$(claude_dir)"
  mkdir -p "$d/$S1/subagents"
  {
    c_mode "$S2"
    c_user "$S2" "$FX" 2026-03-05T00:00:00.000Z
    c_asst "$S2" "$FX" 2026-03-05T00:00:00.000Z 1 1 1
  } >"$d/$S1/subagents/$S2.jsonl"
  run --agent claude-code
  expect "03b a subagent transcript is not a session" 0 "latest of 1 session" "42,003"

  fresh g03
  cs "$S1" 2026-03-04T05:06:07.000Z 3 2000 40000
  d="$(claude_dir)"
  cp "$d/$S1.jsonl" "$d/notes.jsonl"
  cp "$d/$S1.jsonl" "$d/$S2.jsonl.superseded-2026"
  run --agent claude-code
  expect "03c other names are not sessions" 0 "latest of 1 session" "malformed 0"

  fresh g03
  cs "$S1" 2026-03-04T05:06:07.000Z 3 2000 40000
  d="$(claude_dir)"
  mkdir "$d/$S2.jsonl"
  run --agent claude-code
  expect "03d a directory named like a transcript is ignored" 0 "latest of 1 session" "malformed 0"

  fresh g03
  cs "$S1" 2026-03-04T05:06:07.000Z 3 2000 40000
  d="$(claude_dir)"
  mkfifo "$d/$S2.jsonl"
  run --agent claude-code
  expect "03e a FIFO named like a transcript neither hangs nor counts" 0 "latest of 1 session" "malformed 0"

  fresh g03
  cs "$S1" 2026-03-04T05:06:07.000Z 3 2000 40000
  d="$(claude_dir)"
  cp "$d/$S1.jsonl" "$FX/elsewhere.jsonl"
  ln -s "$FX/elsewhere.jsonl" "$d/$S2.jsonl"
  run --agent claude-code
  expect "03f a symlink named like a transcript is ignored" 0 "latest of 1 session" "malformed 0"
}

# --- 04 Claude first turn ----------------------------------------------------
group_04() {
  local d
  fresh g04
  d="$(claude_dir)"
  mkdir -p "$d"
  {
    c_mode "$S1"
    c_asst "$S1" "$FX" 2026-03-04T05:06:07.000Z 3 2000 40000
    c_asst "$S1" "$FX" 2026-03-04T05:06:07.000Z 3 2000 40000
    c_asst "$S1" "$FX" 2026-03-04T05:06:07.000Z 3 2000 40000
  } >"$d/$S1.jsonl"
  run --agent claude-code
  expect "04a repeated rows for one response count once" 0 "42,003" "!84,006" "!126,009"

  fresh g04
  d="$(claude_dir)"
  mkdir -p "$d"
  {
    c_mode "$S1"
    c_asst "$S1" "$FX" 2026-03-04T05:06:07.000Z 0 0 0 "" "<synthetic>"
    c_asst "$S1" "$FX" 2026-03-04T05:06:08.000Z 3 2000 40000
  } >"$d/$S1.jsonl"
  run --agent claude-code
  expect "04b a <synthetic> row is not a first turn" 0 "42,003"

  fresh g04
  d="$(claude_dir)"
  mkdir -p "$d"
  {
    c_mode "$S1"
    c_asst "$S1" "$FX" 2026-03-04T05:06:07.000Z 5 5 5 "" "" true
    c_asst "$S1" "$FX" 2026-03-04T05:06:08.000Z 3 2000 40000
  } >"$d/$S1.jsonl"
  run --agent claude-code
  expect "04c a sidechain row is not a first turn" 0 "42,003" "!first-turn load    15 tokens"

  fresh g04
  cs "$S1" 2026-03-05T00:00:00.000Z 0 0 5000
  cs "$S2" 2026-03-01T00:00:00.000Z 0 0 1000
  d="$(claude_dir)"
  touch -d '2026-01-01 00:00:00 UTC' "$d/$S1.jsonl"
  touch -d '2026-06-01 00:00:00 UTC' "$d/$S2.jsonl"
  run --agent claude-code
  expect "04d latest means started last, whatever the file times say" 0 "session            $S1" "5,000 tokens"

  fresh g04
  d="$(claude_dir)"
  mkdir -p "$d"
  {
    c_mode "$S1"
    c_asst "$S1" "$FX" 2026-03-04T05:06:07.000Z 3 2000 40000 '"forkedFrom":{"sessionId":"CANARY-PARENT"},'
  } >"$d/$S1.jsonl"
  run --agent claude-code
  expect "04e a fork starts with its parent's first turn, so it is skipped" 4 "no first turn yet for this checkout (skipped 1)" "!42,003"

  fresh g04
  d="$(claude_dir)"
  mkdir -p "$d"
  {
    c_mode "$S1"
    c_user "$S1" "$FX" 2026-03-04T05:06:09.000Z
    c_user "$S1" "$FX" 2026-03-04T05:06:07.000Z
    c_asst "$S1" "$FX" 2026-03-04T05:06:08.000Z 3 2000 40000
  } >"$d/$S1.jsonl"
  run --agent claude-code
  expect "04f started is the earliest timestamp among the rows read" 0 "started            2026-03-04T05:06:07Z"
}

# --- 05 Claude matching ------------------------------------------------------
group_05() {
  local d other long i emoji
  fresh "g05/my.repo_v2 x"
  cs "$S1" 2026-03-04T05:06:07.000Z 3 2000 40000
  run --agent claude-code
  expect "05a dots, underscores and spaces all encode to dashes" 0 "42,003"

  emoji=$'\U0001F600'
  fresh "g05/e${emoji}e"
  d="$FX/home/.claude/projects/$(enc "${FX//$emoji/--}")"
  mkdir -p "$d"
  {
    c_mode "$S1"
    c_asst "$S1" "$FX" 2026-03-04T05:06:07.000Z 3 2000 40000
  } >"$d/$S1.jsonl"
  run --agent claude-code
  expect "05b a non-BMP character encodes to two dashes (UTF-16 units)" 0 "42,003"

  fresh g05/a_b
  cs "$S1" 2026-03-04T05:06:07.000Z 3 2000 40000
  other="$FXROOT/g05/a-b"
  mkdir -p "$other"
  d="$(claude_dir)"
  {
    c_mode "$S2"
    c_user "$S2" "$other" 2026-03-05T00:00:00.000Z
    c_asst "$S2" "$other" 2026-03-05T00:00:00.000Z 0 0 77777
  } >"$d/$S2.jsonl"
  run --agent claude-code
  expect "05c two checkouts share one encoded folder: only this one's session counts" 0 "latest of 1 session" "42,003" "!77,777" "!$S2"

  long="$FXROOT/g05"
  for i in 1 2 3 4 5 6 7 8 9; do long="$long/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"; done
  fresh "${long#"$FXROOT"/}/repo" long
  d="$(enc "$FX")"
  d="$FX/home/.claude/projects/${d:0:200}"
  mkdir -p "$d-somehash" "$d-otherhash"
  {
    c_mode "$S1"
    c_asst "$S1" "$FX" 2026-03-04T05:06:07.000Z 3 2000 40000
  } >"$d-somehash/$S1.jsonl"
  {
    c_mode "$S2"
    c_user "$S2" "$FXROOT/foreign" 2026-03-05T00:00:00.000Z
    c_asst "$S2" "$FXROOT/foreign" 2026-03-05T00:00:00.000Z 0 0 77777
  } >"$d-otherhash/$S2.jsonl"
  run --agent claude-code
  expect "05d over 200 characters: found by prefix, and the cwd still decides" 0 "latest of 1 session" "42,003" "!77,777"

  fresh g05/rel
  d="$(claude_dir)"
  mkdir -p "$d"
  {
    c_mode "$S1"
    c_asst "$S1" "" 2026-03-04T05:06:07.000Z 3 2000 40000
  } >"$d/$S1.jsonl"
  run --agent claude-code
  expect "05e an empty cwd is malformed: realpath of it is the process's own directory" 3 "1 malformed transcript" "!42,003"

  fresh g05/nocwd
  d="$(claude_dir)"
  mkdir -p "$d"
  {
    c_mode "$S1"
    printf '{"type":"assistant","isSidechain":false,"sessionId":"%s","timestamp":"2026-03-04T05:06:07.000Z","message":{"model":"CANARY-MODEL","content":"CANARY-ASSISTANT-TEXT","usage":%s}}\n' "$S1" "$GOOD_USAGE"
  } >"$d/$S1.jsonl"
  run --agent claude-code
  expect "05f a first turn with no cwd seen is malformed: it could be another checkout's" 3 "1 malformed transcript" "!42,003"

  fresh g05/nosid
  d="$(claude_dir)"
  mkdir -p "$d"
  printf '{"type":"assistant","isSidechain":false,"cwd":"%s","timestamp":"2026-03-04T05:06:07.000Z","message":{"model":"CANARY-MODEL","content":"CANARY-ASSISTANT-TEXT","usage":%s}}\n' "$FX" "$GOOD_USAGE" >"$d/$S1.jsonl"
  run --agent claude-code
  expect "05g a first turn with no sessionId is malformed" 3 "1 malformed transcript" "!42,003"

  fresh g05/sub
  cs "$S1" 2026-03-04T05:06:07.000Z 3 2000 40000
  mkdir -p "$FX/src/deep"
  run_in "$FX/src/deep" --agent claude-code
  expect "05h run from a subdirectory: the checkout is where the script lives" 0 "42,003"

  fresh g05/real
  cs "$S1" 2026-03-04T05:06:07.000Z 3 2000 40000
  ln -s "$FX" "$FXROOT/g05/lnk"
  SCRIPT_PATH="$FXROOT/g05/lnk/tools/prism/context-stats.py"
  run_in "$FXROOT/g05/lnk" --agent claude-code
  expect "05i a checkout reached through a symlink resolves to the real path" 0 "42,003"
  rm -f "$FXROOT/g05/lnk"

  fresh g05/real2
  ln -s "$FXROOT/g05/real2" "$FXROOT/g05/lnk2"
  d="$(claude_dir)"
  mkdir -p "$d"
  {
    c_mode "$S1"
    c_asst "$S1" "$FXROOT/g05/lnk2" 2026-03-04T05:06:07.000Z 3 2000 40000
  } >"$d/$S1.jsonl"
  run --agent claude-code
  expect "05j a cwd recorded through a symlink (a symlinked TMPDIR) still matches" 0 "42,003"
  rm -f "$FXROOT/g05/lnk2"

  fresh g05/foreign
  d="$(claude_dir)"
  mkdir -p "$d"
  {
    c_mode "$S2"
    c_user "$S2" "$FXROOT/foreign" 2026-03-05T00:00:00.000Z
    c_asst "$S2" "$FXROOT/foreign" 2026-03-05T00:00:00.000Z 0 0 77777
  } >"$d/$S2.jsonl"
  run --agent claude-code
  expect "05k only another checkout's session: no data, not a number" 4 "$NO_CLAUDE" "!77,777"
}

# --- 06 Claude malformed -----------------------------------------------------
# bad <case> <description> <first-turn line, or several>: one transcript that must be
# malformed: exit 3, the count, and no number.
bad() {
  local name="$1" d
  fresh g06
  d="$(claude_dir)"
  mkdir -p "$d"
  {
    c_mode "$S1"
    printf '%b' "$3"
  } >"$d/$S1.jsonl"
  run --agent claude-code
  expect "$name $2" 3 "1 malformed transcript" "!first-turn load"
}
group_06() {
  local ok_row d
  fresh g06
  ok_row="$(c_asst "$S1" "$FX" 2026-03-04T05:06:07.000Z 3 2000 40000)"
  bad 06a "a garbled line before the first turn, which may have been the first turn" "{CANARY-GARBLED\n$ok_row\n"
  bad 06b "a non-object line before the first turn" "[1,2,3]\n$ok_row\n"
  bad 06c "a missing usage field is not zero" "$(c_usage "$S1" "$FX" 2026-03-04T05:06:07.000Z '{"input_tokens":3,"cache_creation_input_tokens":2000}')\n"
  bad 06d "a string usage field" "$(c_usage "$S1" "$FX" 2026-03-04T05:06:07.000Z '{"input_tokens":"3","cache_creation_input_tokens":2000,"cache_read_input_tokens":40000}')\n"
  bad 06e "a bool usage field" "$(c_usage "$S1" "$FX" 2026-03-04T05:06:07.000Z '{"input_tokens":true,"cache_creation_input_tokens":2000,"cache_read_input_tokens":40000}')\n"
  bad 06f "a float usage field" "$(c_usage "$S1" "$FX" 2026-03-04T05:06:07.000Z '{"input_tokens":3.5,"cache_creation_input_tokens":2000,"cache_read_input_tokens":40000}')\n"
  bad 06g "a negative usage field" "$(c_usage "$S1" "$FX" 2026-03-04T05:06:07.000Z '{"input_tokens":-3,"cache_creation_input_tokens":2000,"cache_read_input_tokens":40000}')\n"
  bad 06h "a null usage field" "$(c_usage "$S1" "$FX" 2026-03-04T05:06:07.000Z '{"input_tokens":null,"cache_creation_input_tokens":2000,"cache_read_input_tokens":40000}')\n"
  bad 06i "a zero total" "$(c_usage "$S1" "$FX" 2026-03-04T05:06:07.000Z '{"input_tokens":0,"cache_creation_input_tokens":0,"cache_read_input_tokens":0}')\n"
  bad 06j "a value above 10^12" "$(c_usage "$S1" "$FX" 2026-03-04T05:06:07.000Z '{"input_tokens":1000000000001,"cache_creation_input_tokens":0,"cache_read_input_tokens":0}')\n"
  bad 06k "a usage that is not an object" "$(c_usage "$S1" "$FX" 2026-03-04T05:06:07.000Z '"CANARY-USAGE"')\n"
  bad 06l "a message that is not an object" "{\"type\":\"assistant\",\"sessionId\":\"$S1\",\"cwd\":\"$FX\",\"timestamp\":\"2026-03-04T05:06:07.000Z\",\"message\":\"CANARY-MESSAGE\"}\n"
  bad 06m "a sessionId that differs from the file name" "$(c_asst "$S2" "$FX" 2026-03-04T05:06:07.000Z 3 2000 40000)\n"
  bad 06n "a timestamp that is not one" "$(c_asst "$S1" "$FX" CANARY-TIME 3 2000 40000)\n"
  bad 06o "a naive timestamp" "$(c_asst "$S1" "$FX" 2026-03-04T05:06:07 3 2000 40000)\n"
  bad 06p "an hour of 24, which Python versions read differently" "$(c_asst "$S1" "$FX" 2026-03-04T24:00:00Z 3 2000 40000)\n"
  bad 06q "a date that does not exist" "$(c_asst "$S1" "$FX" 2026-02-31T00:00:00Z 3 2000 40000)\n"
  bad 06r "a first turn with no timestamp seen" "{\"type\":\"assistant\",\"sessionId\":\"$S1\",\"cwd\":\"$FX\",\"message\":{\"usage\":$GOOD_USAGE}}\n"
  bad 06s "bytes that are not UTF-8" "\xff\xfe\xfd\n$ok_row\n"

  fresh g06
  d="$(claude_dir)"
  mkdir -p "$d"
  {
    c_mode "$S1"
    "$PY" -I -B -S -c 'print("[" * 200000)'
    c_asst "$S1" "$FX" 2026-03-04T05:06:07.000Z 3 2000 40000
  } >"$d/$S1.jsonl"
  run --agent claude-code
  expect "06t nesting too deep for the parser is malformed, not a crash" 3 "1 malformed transcript" "!Traceback"

  fresh g06
  d="$(claude_dir)"
  mkdir -p "$d"
  {
    c_mode "$S1"
    c_asst "$S1" "$FX" 2026-03-04T05:06:07.000Z 3 2000 40000
  } >"$d/$S1.jsonl"
  chmod 000 "$d/$S1.jsonl"
  run --agent claude-code
  expect "06u an unreadable file is malformed, and its path is not shown" 3 "1 malformed transcript" "!Permission" "!$FX"
  chmod u+rw "$d/$S1.jsonl"

  fresh g06
  cs "$S1" 2026-03-04T05:06:07.000Z 3 2000 40000
  d="$(claude_dir)"
  printf '{"type":"user","partial' >>"$d/$S1.jsonl"
  run --agent claude-code
  expect "06v a truncated line after the first turn changes nothing" 0 "42,003" "malformed 0"

  fresh g06
  d="$(claude_dir)"
  mkdir -p "$d"
  {
    c_mode "$S1"
    c_user "$S1" "$FX" 2026-03-04T05:06:07.000Z
    printf '{"type":"assistant","partial'
  } >"$d/$S1.jsonl"
  run --agent claude-code
  expect "06w a live session mid-write has no first turn yet" 4 "no first turn yet for this checkout (skipped 1)"

  fresh g06
  cs "$S1" 2026-03-04T05:06:07.000Z 3 2000 40000
  d="$(claude_dir)"
  printf '{CANARY-GARBLED\n' >"$d/$S2.jsonl"
  run --agent claude-code
  expect "06x a good session and a malformed one: the report prints, then exit 3" 3 "42,003" "malformed 1" "1 malformed transcript"
}

# --- 07 Claude empty and missing ---------------------------------------------
group_07() {
  local d
  fresh g07
  run
  expect "07a no agent data at all: no data from both readers" 4 "$NO_CLAUDE" "$NO_CODEX"
  fresh g07
  mkdir -p "$FX/home/.claude/projects/-some-other-project"
  run --agent claude-code
  expect "07b no folder for this checkout" 4 "$NO_CLAUDE"
  fresh g07
  mkdir -p "$(claude_dir)"
  run --agent claude-code
  expect "07c an empty folder" 4 "$NO_CLAUDE"
  fresh g07
  d="$(claude_dir)"
  mkdir -p "$d"
  : >"$d/$S1.jsonl"
  run --agent claude-code
  expect "07d an empty file is skipped" 4 "no first turn yet for this checkout (skipped 1)"
  fresh g07
  d="$(claude_dir)"
  mkdir -p "$d"
  {
    c_mode "$S1"
    c_user "$S1" "$FX" 2026-03-04T05:06:07.000Z
  } >"$d/$S1.jsonl"
  run --agent claude-code
  expect "07e rows but no reply yet is skipped" 4 "no first turn yet for this checkout (skipped 1)"
  fresh g07
  d="$(claude_dir)"
  mkdir -p "$d"
  printf '{"type":"mode","mode":"CANARY-MODE"}\n' >"$d/$S1.jsonl"
  run --agent claude-code
  expect "07f rows with no sessionId at all are not this format" 3 "1 malformed transcript"
  fresh g07
  d="$(claude_dir)"
  mkdir -p "$d"
  chmod 000 "$d"
  run --agent claude-code
  expect "07g a folder that cannot be listed is not 'no data'" 3 "the transcript location is unusable" "!$FX"
  chmod u+rwx "$d"
}

# --- 08 Codex golden and trend -----------------------------------------------
group_08() {
  fresh g08
  xs 2026/03/04 "$S1" 2026-03-04T05:06:07.000Z 9000 7000
  run --agent codex
  expect "08a one rollout: exit 0, and the header carries no unmeasured label" 0 "context-stats: codex - latest of 1 session started" "!unmeasured"
  same "08b exact report: last_token_usage.input_tokens of the first token_count" "context-stats: codex - latest of 1 session started at this checkout's root
  session            $S1
  started            2026-03-04T05:06:07Z
  first-turn load    9,000 tokens
    input_tokens                 9,000
    of_which_cached_input_tokens 7,000
  skipped 0, malformed 0, unreadable 0"
  expect "08c cached tokens are part of input tokens and are not added" 0 "9,000 tokens" "!16,000"
  expect "08d later events and cumulative counts do not count" 0 "9,000 tokens" "!12,000" "!21,000"
  expect "08e a token_count with null info is skipped" 0 "9,000 tokens"
  fresh g08
  xs 2026/02/28 "$S1" 2026-02-28T05:06:07.000Z 5000 0
  xs 2026/03/04 "$S2" 2026-03-04T05:06:07.000Z 9000 0
  xs 2026/03/02 "$S3" 2026-03-02T05:06:07.000Z 7000 0
  run --agent codex --trend
  expect "08f a trend across date folders, oldest first" 0 "min=5,000 median=7,000 mean=7,000 max=9,000 (3 sessions)"
  grep -q '00000001' <<<"$(sed -n 3p "$T_OUT")" && grep -q '00000003' <<<"$(sed -n 4p "$T_OUT")" && grep -q '00000002' <<<"$(sed -n 5p "$T_OUT")"
  check "08g the rows are in start order" $?
}

# --- 09 Codex matching -------------------------------------------------------
group_09() {
  local p
  fresh g09/repo
  p="$(x_path 2026/03/04 "$S1")"
  {
    x_meta "$S1" "$FXROOT/foreign" 2026-03-04T05:06:07.000Z
    x_count 2026-03-04T05:06:07.000Z 9000 7000 9000
  } >"$p"
  run --agent codex
  expect "09a a rollout from another directory is not this checkout's" 4 "no transcripts" "!9,000"

  fresh g09/repo
  p="$(x_path 2026/03/04 "$S1")"
  {
    x_meta "$S1" "$FX-2" 2026-03-04T05:06:07.000Z
    x_count 2026-03-04T05:06:07.000Z 9000 7000 9000
  } >"$p"
  run --agent codex
  expect "09b a path that merely starts the same is not this checkout" 4 "no transcripts" "!9,000"

  fresh g09/repo
  p="$(x_path 2026/03/04 "$S1")"
  {
    x_meta "$S1" "$FXROOT/foreign" 2026-03-04T05:06:07.000Z
    x_turn 2026-03-04T05:06:07.000Z "$FX"
    x_count 2026-03-04T05:06:07.000Z 9000 7000 9000
  } >"$p"
  run --agent codex
  expect "09c a later turn_context cannot claim another session" 4 "no transcripts" "!9,000"

  fresh g09/repo
  p="$(x_path 2026/03/04 "$S1")"
  {
    x_meta "$S1" "$FX" 2026-03-04T05:06:07.000Z
    x_turn 2026-03-04T05:06:07.000Z "$FXROOT/foreign"
    x_count 2026-03-04T05:06:07.000Z 9000 7000 9000
  } >"$p"
  run --agent codex
  expect "09d a later turn_context does not move a session away" 0 "9,000 tokens"

  fresh "g09/my.repo_v2 x"
  xs 2026/03/04 "$S1" 2026-03-04T05:06:07.000Z 9000 7000
  run --agent codex
  expect "09e dots, underscores and spaces in the checkout" 0 "9,000 tokens"

  fresh g09/repo
  p="$(x_path 2026/03/04 "$S1")"
  {
    x_meta "$S1" "" 2026-03-04T05:06:07.000Z
    x_count 2026-03-04T05:06:07.000Z 9000 7000 9000
  } >"$p"
  run --agent codex
  expect "09f an empty cwd cannot be attributed, and does not match the process's directory" 3 "1 transcript could not be read" "!9,000"
}

# --- 10 Codex skipped --------------------------------------------------------
group_10() {
  local p
  fresh g10
  p="$(x_path 2026/03/04 "$S1")"
  {
    x_meta "$S1" "$FX" 2026-03-04T05:06:07.000Z "\"forked_from_id\":\"$S2\","
    x_count 2026-03-04T05:06:07.000Z 9000 7000 9000
  } >"$p"
  run --agent codex
  expect "10a a fork can start with its parent's history, so it is skipped" 4 "(skipped 1)" "!9,000"

  fresh g10
  p="$(x_path 2026/03/04 "$S1")"
  {
    x_meta "$S1" "$FX" 2026-03-04T05:06:07.000Z "" '{"subagent":{"thread_spawn":{"parent_thread_id":"CANARY-PARENT"}}}'
    x_count 2026-03-04T05:06:07.000Z 9000 7000 9000
  } >"$p"
  run --agent codex
  expect "10b a sub-agent rollout is skipped" 4 "(skipped 1)" "!9,000"

  fresh g10
  p="$(x_path 2026/03/04 "$S1")"
  {
    x_meta "$S1" "$FX" 2026-03-04T05:06:07.000Z "" '{"internal":"CANARY-INTERNAL"}'
    x_count 2026-03-04T05:06:07.000Z 9000 7000 9000
  } >"$p"
  run --agent codex
  expect "10c an internal rollout is skipped" 4 "(skipped 1)" "!9,000"

  fresh g10
  p="$(x_path 2026/03/04 "$S1")"
  {
    x_meta "$S1" "$FX" 2026-03-04T05:06:07.000Z
    x_text 2026-03-04T05:06:07.000Z
    x_null 2026-03-04T05:06:07.000Z
  } >"$p"
  run --agent codex
  expect "10d a rollout with no usage yet is skipped" 4 "(skipped 1)"

  fresh g10
  p="$(x_path 2026/03/04 "$S1")"
  {
    x_meta "$S1" "$FX" 2026-03-04T05:06:07.000Z "" '"exec"'
    x_count 2026-03-04T05:06:07.000Z 9000 7000 9000
  } >"$p"
  run --agent codex
  expect "10e codex exec is a real session" 0 "9,000 tokens"
}

# --- 11 Codex malformed ------------------------------------------------------
group_11() {
  local p
  fresh g11
  printf '{"id":"%s","timestamp":"2026-03-04T05:06:07.000Z","instructions":"CANARY-LEGACY"}\n' "$S1" >"$(x_path 2026/03/04 "$S1")"
  run --agent codex
  expect "11a a legacy first line has no cwd, so it cannot be attributed" 3 "1 transcript could not be read" "!CANARY"

  fresh g11
  printf '{CANARY-GARBLED\n' >"$(x_path 2026/03/04 "$S1")"
  run --agent codex
  expect "11b a garbled first line cannot be attributed" 3 "1 transcript could not be read" "!CANARY"

  fresh g11
  p="$(x_path 2026/03/04 "$S1")"
  printf 'CANARY-COMPRESSED' >"$p.zst"
  run --agent codex
  expect "11c a compressed rollout might be this checkout's, so this is not 'no data'" 3 "1 transcript could not be read" "!CANARY"

  fresh g11
  p="$(x_path 2026/03/04 "$S1")"
  {
    x_meta "$S1" "$FX" 2026-03-04T05:06:07.000Z
    printf '{CANARY-GARBLED\n'
    x_count 2026-03-04T05:06:07.000Z 9000 7000 9000
  } >"$p"
  run --agent codex
  expect "11d a garbled line before the first token_count is malformed" 3 "1 malformed transcript" "!9,000"

  fresh g11
  p="$(x_path 2026/03/04 "$S1")"
  {
    x_meta "$S1" "$FX" 2026-03-04T05:06:07.000Z
    x_count 2026-03-04T05:06:07.000Z 9000 9001 9000
  } >"$p"
  run --agent codex
  expect "11e cached above input is malformed" 3 "1 malformed transcript" "!first-turn load"

  fresh g11
  p="$(x_path 2026/03/04 "$S1")"
  {
    x_meta "$S1" "$FX" 2026-03-04T05:06:07.000Z
    x_count 2026-03-04T05:06:07.000Z 9000 7000 9001
  } >"$p"
  run --agent codex
  expect "11f cumulative differing from last at the first event is malformed" 3 "1 malformed transcript" "!first-turn load"

  fresh g11
  p="$(x_path 2026/03/04 "$S1")"
  {
    x_meta "$S1" "$FX" 2026-03-04T05:06:07.000Z
    printf '{"timestamp":"2026-03-04T05:06:07.000Z","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":9000},"last_token_usage":{"input_tokens":"9000","cached_input_tokens":7000}}}}\n'
  } >"$p"
  run --agent codex
  expect "11g a string count is malformed" 3 "1 malformed transcript" "!first-turn load"

  fresh g11
  p="$(x_path 2026/03/04 "$S1")"
  {
    x_meta "CANARY-ID" "$FX" 2026-03-04T05:06:07.000Z
    x_count 2026-03-04T05:06:07.000Z 9000 7000 9000
  } >"$p"
  run --agent codex
  expect "11h an id that is not a UUID is malformed" 3 "1 malformed transcript" "!CANARY"

  fresh g11
  p="$(x_path 2026/03/04 "$S1")"
  {
    x_meta "$S1" "$FX" CANARY-TIME
    x_count 2026-03-04T05:06:07.000Z 9000 7000 9000
  } >"$p"
  run --agent codex
  expect "11i a bad timestamp is malformed" 3 "1 malformed transcript" "!CANARY"

  fresh g11
  p="$(x_path 2026/03/04 "$S1")"
  mkfifo "$p"
  run --agent codex
  expect "11j a FIFO named like a rollout neither hangs nor counts" 4 "no transcripts"

  fresh g11
  xs 2026/03/04 "$S1" 2026-03-04T05:06:07.000Z 9000 7000
  p="$(x_path 2026/03/01 "$S2")"
  printf 'CANARY-COMPRESSED' >"$p.zst"
  run --agent codex
  expect "11k an old compressed rollout beside a good session: the report stands" 0 "9,000 tokens" "unreadable 1"

  fresh g11
  xs 2026/03/04 "$S1" 2026-03-04T05:06:07.000Z 9000 7000
  p="$(x_path 2026/03/05 "$S2")"
  printf '{CANARY-GARBLED\n' >"$p"
  touch -d '2026-03-05 00:00:00 UTC' "$p"
  run --agent codex
  expect "11l an unreadable rollout newer than the reported session: not an answer" 3 "9,000 tokens" "1 transcript could not be read"

  fresh g11
  xs 2026/03/04 "$S1" 2026-03-04T05:06:07.000Z 9000 7000
  p="$(x_path 2026/03/01 "$S2")"
  printf '{CANARY-GARBLED\n' >"$p"
  touch -d '2026-03-01 00:00:00 UTC' "$p"
  run --agent codex
  expect "11m an unreadable rollout older than the reported session: the report stands" 0 "9,000 tokens" "unreadable 1"
}

# --- 12 Codex empty and missing ----------------------------------------------
group_12() {
  local p
  fresh g12
  run --agent codex
  expect "12a no .codex at all" 4 "no transcripts"
  fresh g12
  mkdir -p "$FX/home/.codex/sessions"
  run --agent codex
  expect "12b an empty sessions tree" 4 "no transcripts"
  fresh g12
  : >"$(x_path 2026/03/04 "$S1")"
  run --agent codex
  expect "12c a zero-byte rollout is nothing" 4 "no transcripts"
  fresh g12
  mkdir -p "$FX/home/.codex/sessions"
  {
    x_meta "$S1" "$FX" 2026-03-04T05:06:07.000Z
    x_count 2026-03-04T05:06:07.000Z 9000 7000 9000
  } >"$FX/home/.codex/sessions/rollout-x-$S1.jsonl"
  run --agent codex
  expect "12d a rollout outside a date folder is not read" 4 "no transcripts" "!9,000"
  fresh g12
  mkdir -p "$FX/home/.codex/sessions/2026/archive/04"
  {
    x_meta "$S1" "$FX" 2026-03-04T05:06:07.000Z
    x_count 2026-03-04T05:06:07.000Z 9000 7000 9000
  } >"$FX/home/.codex/sessions/2026/archive/04/rollout-x-$S1.jsonl"
  run --agent codex
  expect "12e a folder that is not a date is not read" 4 "no transcripts" "!9,000"
}

# --- 13 cross-format ---------------------------------------------------------
group_13() {
  local d p
  fresh g13
  cs "$S1" 2026-03-04T05:06:07.000Z 3 2000 40000
  xs 2026/03/04 "$S2" 2026-03-04T05:06:07.000Z 9000 7000
  run --agent claude-code
  local claude_only="$OUT" rc1=$RC
  run --agent codex
  [ "$rc1" -eq 0 ] && [ "$RC" -eq 0 ] &&
    grep -qF '42,003 tokens' <<<"$claude_only" && ! grep -qF '9,000 tokens' <<<"$claude_only" &&
    grep -qF '9,000 tokens' <<<"$OUT" && ! grep -qF '42,003' <<<"$OUT"
  check "13a each reader reads only its own agent's transcripts" $?

  fresh g13
  d="$(claude_dir)"
  mkdir -p "$d"
  {
    x_meta "$S1" "$FX" 2026-03-04T05:06:07.000Z
    x_count 2026-03-04T05:06:07.000Z 9000 7000 9000
  } >"$d/$S1.jsonl"
  run --agent claude-code
  expect "13b a Codex rollout in Claude Code's folder: malformed, no number" 3 "1 malformed transcript" "!first-turn load" "!9,000"

  fresh g13
  p="$(x_path 2026/03/04 "$S1")"
  {
    c_mode "$S1"
    c_asst "$S1" "$FX" 2026-03-04T05:06:07.000Z 3 2000 40000
  } >"$p"
  run --agent codex
  expect "13c a Claude Code transcript named as a rollout: unreadable, no number" 3 "1 transcript could not be read" "!first-turn load" "!42,003"

  fresh g13
  cs "$S1" 2026-03-04T05:06:07.000Z 3 2000 40000
  xs 2026/03/04 "$S2" 2026-03-04T05:06:07.000Z 9000 7000
  ocs "$O1" "$T0" 5000 0 0
  o_build
  run --agent opencode
  expect "13d OpenCode's reader reads only its own database" 0 "5,000 tokens" "!42,003" "!9,000"

  fresh g13
  mkdir -p "${ODB%/*}"
  {
    c_mode "$S1"
    c_asst "$S1" "$FX" 2026-03-04T05:06:07.000Z 3 2000 40000
  } >"$ODB"
  run --agent opencode
  expect "13e a Claude Code transcript at OpenCode's path: malformed, no number" 3 "1 malformed transcript" "!first-turn load" "!42,003"

  fresh g13
  o_one "$FX"
  d="$(claude_dir)"
  mkdir -p "$d"
  cp "$ODB" "$d/$S1.jsonl"
  run --agent claude-code
  [ "$RC" -ne 0 ] && ! has "first-turn load" && ! has "9,000"
  check "13f OpenCode's database in Claude Code's folder: no exit 0 and no number" $?

  fresh g13
  o_one "$FX"
  cp "$ODB" "$(x_path 2026/03/04 "$S1")"
  run --agent codex
  expect "13g OpenCode's database named as a rollout: unreadable, no number" 3 "1 transcript could not be read" "!first-turn load" "!9,000"
}

# --- 14 agent selection ------------------------------------------------------
group_14() {
  fresh g14
  cs "$S1" 2026-03-04T05:06:07.000Z 3 2000 40000
  xs 2026/03/04 "$S2" 2026-03-04T05:06:07.000Z 9000 7000
  run
  expect "14a no flag: every reader reports" 0 "42,003" "9,000 tokens"
  run --agent=codex
  expect "14b --agent=NAME works" 0 "9,000 tokens" "!42,003"
  run --agent antigravity
  expect "14c an agent with no reader is unsupported, even with data on disk" 5 "unsupported agent 'antigravity'" "readers exist for claude-code, codex, opencode" "!first-turn load"
  run --agent claude
  expect "14d no prefix guess: 'claude' is unsupported" 5 "unsupported agent 'claude'" "!first-turn load"
  run --agent $'x\x1b]0;CANARY-FLAG\x07'
  expect "14e a name with control bytes is not shown" 5 "unsupported agent (name not shown)" "!CANARY"
  run --agent "../$FX"
  expect "14f a name with a path is not shown" 5 "unsupported agent (name not shown)" "!$FX"
  run --agent ""
  expect "14g an empty name is unsupported" 5 "unsupported agent (name not shown)"

  fresh g14
  cs "$S1" 2026-03-04T05:06:07.000Z 3 2000 40000
  mv "$FX/home/.claude" "$FX/moved-claude"
  ENVX=(CLAUDE_CONFIG_DIR="$FX/moved-claude")
  run --agent claude-code
  expect "14h CLAUDE_CONFIG_DIR moves the root" 0 "42,003"
  ENVX=()
  run --agent claude-code
  expect "14i and without it that data is not found" 4 "$NO_CLAUDE"

  fresh g14
  xs 2026/03/04 "$S1" 2026-03-04T05:06:07.000Z 9000 7000
  mv "$FX/home/.codex" "$FX/moved-codex"
  ENVX=(CODEX_HOME="$FX/moved-codex")
  run --agent codex
  expect "14j CODEX_HOME moves the root" 0 "9,000 tokens"

  fresh g14
  cs "$S1" 2026-03-04T05:06:07.000Z 3 2000 40000
  ENVX=(CLAUDE_CONFIG_DIR=relative/dir)
  run --agent claude-code
  expect "14k a relative root is not silently replaced by the default" 3 "the transcript location is unusable" "!42,003"
  ENVX=(CLAUDE_CONFIG_DIR=)
  run --agent claude-code
  expect "14l an empty root likewise" 3 "the transcript location is unusable" "!42,003"
  ENVX=(CODEX_HOME=relative/dir)
  run --agent codex
  expect "14m a relative CODEX_HOME likewise" 3 "the transcript location is unusable"

  ENVX=(AI_AGENT=codex_0_agent CLAUDECODE=1 CODEX_SANDBOX=seatbelt)
  run
  expect "14n agent markers in the environment choose nothing" 0 "42,003" "$NO_CODEX"

  fresh g14
  cs "$S1" 2026-03-04T05:06:07.000Z 3 2000 40000
  xs 2026/03/04 "$S2" 2026-03-04T05:06:07.000Z 9000 7000
  ocs "$O1" "$T0" 5000 0 0
  o_build
  run
  expect "14o no flag: all three readers report" 0 "42,003" "9,000 tokens" "5,000 tokens"
  run --agent opencode
  expect "14p --agent opencode reports only that reader" 0 "5,000 tokens" "!42,003" "!9,000" "!claude-code" "!codex"

  fresh g14
  ocs "$O1" "$T0" 5000 0 0
  o_build
  mv "$FX/home/.local/share" "$FX/moved-data"
  ENVX=(XDG_DATA_HOME="$FX/moved-data")
  run --agent opencode
  expect "14q XDG_DATA_HOME moves the root" 0 "5,000 tokens"
  ENVX=()
  run --agent opencode
  expect "14r and without it that data is not found" 4 "$NO_OPENCODE"
  ENVX=(XDG_DATA_HOME=relative/dir)
  run --agent opencode
  expect "14s a relative XDG_DATA_HOME is not silently replaced by the default" 3 "$UNUSABLE" "!5,000"
  ENVX=(XDG_DATA_HOME=)
  run --agent opencode
  expect "14t an empty XDG_DATA_HOME likewise" 3 "$UNUSABLE" "!5,000"

  fresh g14
  ocs "$O1" "$T0" 5000 0 0
  o_build
  mv "$ODB" "$FX/elsewhere.db"
  : >"${ODB%/*}/opencode-dev.db"
  ENVX=(OPENCODE_DB="$FX/elsewhere.db")
  run --agent opencode
  expect "14u an absolute OPENCODE_DB wins, and the default folder's other channels are not counted" 0 "5,000 tokens" "unreadable 0"
  ENVX=(OPENCODE_DB=elsewhere.db)
  run --agent opencode
  expect "14v a relative OPENCODE_DB is refused" 3 "$UNUSABLE" "!5,000"
  ENVX=(OPENCODE_DB=:memory:)
  run --agent opencode
  expect "14w OPENCODE_DB=:memory: has nothing to read, and is refused" 3 "$UNUSABLE" "!5,000"
}

# --- 15 exit matrix ----------------------------------------------------------
group_15() {
  local d rc p
  fresh g15
  run
  expect "15a no data exits 4" 4 "$NO_CLAUDE" "$NO_CODEX"
  fresh g15
  d="$(claude_dir)"
  mkdir -p "$d"
  printf '{CANARY-GARBLED\n' >"$d/$S1.jsonl"
  run
  expect "15b malformed exits 3" 3 "1 malformed transcript"
  run --agent antigravity
  expect "15c unsupported exits 5" 5 "unsupported agent"
  run --nope
  expect "15d a bad flag exits 2" 2 "bad arguments"
  run --trend --trend
  expect "15e a repeated flag exits 2" 2 "bad arguments"
  run --agent
  expect "15f --agent with no value exits 2" 2 "bad arguments"
  run --agent codex --agent codex
  expect "15g a repeated --agent exits 2" 2 "bad arguments"
  run stray
  expect "15h a positional argument exits 2" 2 "bad arguments"
  run --help
  expect "15i --help prints usage and exits 0" 0 "usage: context-stats.py"

  fresh g15
  cs "$S1" 2026-03-04T05:06:07.000Z 3 2000 40000
  run
  expect "15j OK + NO-DATA is 0" 0 "42,003" "$NO_CODEX"
  printf 'CANARY-COMPRESSED' >"$(x_path 2026/03/01 "$S2").zst"
  run
  expect "15k OK + UNKNOWN is 0: old compressed rollouts cannot spoil a good report" 0 "42,003" "1 transcript could not be read"

  fresh g15
  cs "$S1" 2026-03-04T05:06:07.000Z 3 2000 40000
  p="$(x_path 2026/03/04 "$S2")"
  {
    x_meta "$S2" "$FX" 2026-03-04T05:06:07.000Z
    printf '{CANARY-GARBLED\n'
  } >"$p"
  run
  expect "15l OK + MALFORMED is 3, and the good report still prints" 3 "42,003" "1 malformed transcript"

  fresh g15
  printf 'CANARY-COMPRESSED' >"$(x_path 2026/03/01 "$S2").zst"
  run
  expect "15m NO-DATA + UNKNOWN is 3" 3 "$NO_CLAUDE" "1 transcript could not be read"

  fresh g15
  cs "$S1" 2026-03-04T05:06:07.000Z 3 2000 40000
  "$PY" -I -B -S -c '
import sys
text = open(sys.argv[1], encoding="utf-8").read()
old = "root = agent_root(environ, \"CODEX_HOME\", home, \".codex\")"
if text.count(old) != 1:
    sys.exit(3)
open(sys.argv[1], "w", encoding="utf-8").write(text.replace(old, "raise RuntimeError(\"CANARY-FAULT \" + str(home))"))
' "$SCRIPT_PATH"
  run
  expect "15n a reader fault exits 1 in constant text, and the other reader still reports" 1 "42,003" "context-stats: codex - FAIL - the reader failed" "!CANARY" "!Traceback" "!$FX"

  fresh g15
  cs "$S1" 2026-03-04T05:06:07.000Z 3 2000 40000
  ERR="$(cd "$FX" && env -i PATH=/usr/bin:/bin HOME="$FX/home" "$PY" -I -B -S "$SCRIPT_PATH" 2>&1 >/dev/full)"
  rc=$?
  [ "$rc" -eq 1 ] && [ "$ERR" = "context-stats: FAIL - the report could not be written" ]
  check "15o output that cannot be written exits 1 in constant text (/dev/full)" $?

  # No env here: a Rust env (uutils) reopens a closed stream on /dev/null before Python
  # starts, so the stream would not reach Python closed.
  (cd "$FX" && HOME="$FX/home" "$PY" -I -B -S "$SCRIPT_PATH" >&- 2>/dev/null)
  check "15p a closed stdout exits 1, not 0 with nothing printed" "$(($? == 1 ? 0 : 1))"

  {
    sleep 0.3
    (cd "$FX" && env -i PATH=/usr/bin:/bin HOME="$FX/home" "$PY" -I -B -S "$SCRIPT_PATH" 2>"$T_ERR")
  } | true
  rc=${PIPESTATUS[0]}
  [ "$rc" -eq 1 ] && [ "$(cat "$T_ERR")" = "context-stats: FAIL - the report could not be written" ]
  check "15q a closed pipe exits 1 in constant text" $?

  fresh g15
  ocs "$O1" "$T0" 5000 0 0
  o_build
  run
  expect "15r OpenCode OK + the others NO-DATA is 0" 0 "5,000 tokens" "$NO_CLAUDE" "$NO_CODEX"

  fresh g15
  cs "$S1" 2026-03-04T05:06:07.000Z 3 2000 40000
  ocs "$O1" "$T0" 5000 0 0
  o_build rollback
  run
  expect "15s OpenCode MALFORMED + another reader OK is 3, and the good report still prints" 3 "42,003" "1 malformed transcript" "!5,000"

  fresh g15
  cs "$S1" 2026-03-04T05:06:07.000Z 3 2000 40000
  "$PY" -I -B -S -c '
import sys
text = open(sys.argv[1], encoding="utf-8").read()
old = "        import sqlite3"
if text.count(old) != 1:
    sys.exit(3)
open(sys.argv[1], "w", encoding="utf-8").write(text.replace(old, "        raise ImportError(\"CANARY-NO-SQLITE \" + str(home))"))
' "$SCRIPT_PATH"
  run
  expect "15t a Python with no sqlite3 fails that reader in constant text, and the others still report" 1 "42,003" "context-stats: opencode - FAIL - the reader failed" "!CANARY" "!Traceback" "!$FX"
}

# --- 16 privacy --------------------------------------------------------------
group_16() {
  local d p
  fresh g16
  cs "$S1" 2026-03-04T05:06:07.000Z 3 2000 40000
  xs 2026/03/04 "$S2" 2026-03-04T05:06:07.000Z 9000 7000
  run
  expect "16a no transcript text, model, path or home in a good report" 0 "42,003" "!CANARY" "!$FX" "!/home" "!.jsonl" "!.claude" "!.codex" "!opencode.db"

  fresh g16
  d="$(claude_dir)"
  mkdir -p "$d"
  {
    c_mode "$S1"
    printf '{CANARY-GARBLED\n'
  } >"$d/$S1.jsonl"
  run
  expect "16b a malformed transcript's text and path are not shown" 3 "1 malformed transcript" "!CANARY" "!$FX" "!.jsonl"

  fresh g16
  run
  expect "16c the no-data path does not show the checkout" 4 "$NO_CLAUDE" "!$FX" "!/home"

  fresh g16
  p="$(x_path 2026/03/04 "$S1")"
  {
    x_meta 'CANARY-ID' "$FX" 2026-03-04T05:06:07.000Z
    x_count 2026-03-04T05:06:07.000Z 9000 7000 9000
  } >"$p"
  run --agent codex
  expect "16d a canary in the id field never reaches the output" 3 "1 malformed transcript" "!CANARY"

  fresh g16
  run $'--x\x1b]0;CANARY-FLAG\x07' /home/CANARY-PATH
  expect "16e a bad flag is not echoed: argparse would print it raw" 2 "bad arguments" "!CANARY"

  fresh g16
  d="$(claude_dir)"
  mkdir -p "$d"
  {
    c_mode "$S1"
    c_asst "$S1" "$FX" $'CANARY\\u001b]0;x' 3 2000 40000
  } >"$d/$S1.jsonl"
  run --agent claude-code
  expect "16f a control byte in a timestamp field never reaches the output" 3 "1 malformed transcript" "!CANARY"
  LC_ALL=C grep -qa $'\x1b' "$T_OUT" "$T_ERR"
  check "16g no escape byte on either stream" "$(($? == 1 ? 0 : 1))"

  fresh g16
  cs "$S1" 2026-03-04T05:06:07.000Z 3 2000 40000
  run --agent claude-code --trend
  expect "16h the trend view holds to the same allow-list" 0 "min=42,003" "!CANARY"

  fresh g16
  ocs "$O1" "$T0" 5000 0 0
  o_build
  run --agent opencode
  expect "16i no OpenCode title, text, tool input, model, path or home in a good report" 0 "5,000 tokens" "!CANARY" "!$FX" "!/home" "!opencode.db" "!.local"

  fresh g16
  o_session "$O1" "$FX" "$T0"
  o_msg msg_1 "$O1" "$((T0 + 1))" '{CANARY-GARBLED'
  o_build
  run --agent opencode
  expect "16j a malformed OpenCode row's text and path are not shown" 3 "1 malformed transcript" "!CANARY" "!$FX" "!opencode.db"

  fresh g16
  o_session CANARY-ID "$FX" "$T0"
  o_reply CANARY-ID msg_1 "$((T0 + 1))" 9000 0 0
  o_build
  run --agent opencode
  expect "16k a canary in OpenCode's id column never reaches the output" 3 "1 malformed transcript" "!CANARY"

  fresh g16
  ocs "$O1" "$T0" 5000 0 0
  o_build
  run --agent opencode --trend
  expect "16l OpenCode's trend view holds to the same allow-list" 0 "min=5,000" "!CANARY"
}

# --- 17 read-only ------------------------------------------------------------
traced() {
  rm -f "$TRACE"
  (cd "$FX" && "$TIMEOUT" -k 2 "$WATCHDOG" env -i PATH=/usr/bin:/bin HOME="$FX/home" \
    "$STRACE" -f -qq -s 4096 -e 'trace=%file,%network,%process' -o "$TRACE" \
    "$PY" -I -B -S "$SCRIPT_PATH" "$@") >"$T_OUT" 2>"$T_ERR" </dev/null
  RC=$?
}
group_17() {
  local d before after unrelated p
  fresh g17
  cs "$S1" 2026-03-04T05:06:07.000Z 3 2000 40000
  xs 2026/03/04 "$S2" 2026-03-04T05:06:07.000Z 9000 7000
  ocs "$O1" "$T0" 5000 0 0
  o_build
  unrelated="$FX/home/.claude/projects/-UNRELATED-PROJECT-CANARY"
  mkdir -p "$unrelated"
  cp "$(claude_dir)/$S1.jsonl" "$unrelated/$S3.jsonl"
  before="$(cd "$FX" && find . -type f -exec sha256sum {} + | LC_ALL=C sort; find . | LC_ALL=C sort; find . -type f -printf '%p %T@\n' | LC_ALL=C sort)"

  traced
  grep -qF "execve(\"$PY\"" "$TRACE" && grep -qF "$S1.jsonl\", O_RDONLY" "$TRACE" && grep -qF 'opencode.db", O_RDONLY' "$TRACE"
  check "17e positive control: the trace shows the Python exec and the transcript and database opens" $?
  ! grep -vqE '= -1 ' < <(grep -E 'open(at)?\(.*O_(WRONLY|RDWR|CREAT|TRUNC|APPEND)' "$TRACE") &&
    ! grep -qE '^[0-9]+ +(mkdir|mkdirat|rmdir|unlink|unlinkat|rename|renameat|renameat2|link|linkat|symlink|symlinkat|chmod|fchmodat|chown|fchownat|truncate|utimensat|mknod|mknodat)\(.*= 0$' "$TRACE"
  check "17a under strace: no write-mode open and no change to any path" $?
  ! grep -qE '^[0-9]+ +(socket|connect|bind|sendto|sendmsg)\(' "$TRACE"
  check "17b under strace: no socket and no connect" $?
  [ "$(grep -cE '^[0-9]+ +execve\(' "$TRACE")" -eq 1 ] && ! grep -qE '^[0-9]+ +(fork|vfork|clone|clone3)\(' "$TRACE"
  check "17c under strace: one exec and no child" $?
  ! grep -qF 'UNRELATED-PROJECT-CANARY' "$TRACE" && ! grep -qF "${REAL_HOME:-/nonexistent}/.claude" "$TRACE" && ! grep -qF "${REAL_HOME:-/nonexistent}/.codex" "$TRACE" && ! grep -qF "${REAL_HOME:-/nonexistent}/.local/share/opencode" "$TRACE"
  check "17d an unrelated project and the real home's transcripts are never touched" $?

  OUT="$(cd "$FX" && env -i PATH=/usr/bin:/bin HOME="$FX/home" "$BWRAP" --ro-bind / / --dev /dev --proc /proc --unshare-net --die-with-parent --new-session --chdir "$FX" "$PY" -I -B -S "$SCRIPT_PATH" 2>&1)"
  [ $? -eq 0 ] && grep -qF '42,003' <<<"$OUT" && grep -qF '9,000 tokens' <<<"$OUT" && grep -qF '5,000 tokens' <<<"$OUT"
  check "17f it reports with a read-only filesystem and no network (bwrap)" $?

  after="$(cd "$FX" && find . -type f -exec sha256sum {} + | LC_ALL=C sort; find . | LC_ALL=C sort; find . -type f -printf '%p %T@\n' | LC_ALL=C sort)"
  [ "$before" = "$after" ]
  check "17g transcripts are byte-identical, their times unchanged, and no file was added (no bytecode)" $?
}

# --- 18 recipe ---------------------------------------------------------------
# m [VAR=value ...] -- [make arguments]: the real recipe in the fixture.
m() {
  local envs=()
  while [ "$1" != -- ]; do
    envs+=("$1")
    shift
  done
  shift
  ALL="$(cd "$TMP" && "$TIMEOUT" -k 2 "$WATCHDOG" env -i PATH="$PATH" HOME="$FX/home" "${envs[@]+"${envs[@]}"}" \
    "$MAKE" -s --no-print-directory -f "$MAKEFILE" -C "$FX" context-stats "$@" 2>&1 </dev/null)"
  RC=$?
}
expect_m() {
  local name="$1" want="$2" ok=1 needle
  shift 2
  [ "$RC" -eq "$want" ] || ok=0
  for needle in "$@"; do
    case "$needle" in
    '!'*) if has "${needle#!}"; then ok=0; fi ;;
    *) has "$needle" || ok=0 ;;
    esac
  done
  if [ "$ok" -eq 1 ]; then
    pass "$name"
  else
    fail "$name: want make exit $want, got $RC"
    show
  fi
}
recipe_fixture() {
  fresh g18
  mkdir -p "$FX/.venv/bin"
  ln -s "$PY" "$FX/.venv/bin/python"
}
group_18() {
  local before after
  recipe_fixture
  cs "$S1" 2026-03-04T05:06:07.000Z 3 2000 40000
  xs 2026/03/04 "$S2" 2026-03-04T05:06:07.000Z 9000 7000
  before="$(cd "$FX" && find . | LC_ALL=C sort)"
  m --
  expect_m "18a the real recipe reports both readers" 0 "42,003" "9,000 tokens" "latest of 1 session"
  m -- TREND=1
  expect_m "18b TREND=1 gives the trend view" 0 "first-turn load per session, oldest first" "min=42,003"
  m -- AGENT=codex
  expect_m "18c AGENT=codex narrows to one reader" 0 "9,000 tokens" "!42,003"
  m -- AGENT=codex TREND=1
  expect_m "18d both together" 0 "min=9,000" "!42,003"
  m -- AGENT=antigravity
  expect_m "18e an unsupported agent fails through make with the script's message" 2 "unsupported agent 'antigravity'" "!first-turn load"
  m -- 'AGENT=co dex"$x'
  expect_m "18f an odd AGENT value reaches the script as one argument" 2 "unsupported agent (name not shown)" "!not found" "!Syntax error"
  m -- TREND=2
  expect_m "18g TREND=2 is refused without echoing the value" 2 "TREND takes only the value 1" "!first-turn load"
  m -- TREND=
  expect_m "18h an empty TREND is refused" 2 "TREND takes only the value 1" "!first-turn load"
  m -- 'TREND=1 1'
  expect_m "18i TREND='1 1' is refused" 2 "TREND takes only the value 1" "!first-turn load"
  m AGENT=codex TREND=1 --
  expect_m "18j ambient AGENT and TREND variables are ignored" 0 "42,003" "9,000 tokens" "latest of 1 session"
  m -- CONTEXT_STATS_PYTHON=/bin/true CONTEXT_STATS=/nonexistent
  expect_m "18k overrides of the interpreter and script are inert" 0 "42,003"
  after="$(cd "$FX" && find . | LC_ALL=C sort)"
  [ "$before" = "$after" ]
  check "18l the recipe adds nothing to the fixture" $?

  recipe_fixture
  m --
  expect_m "18m no data fails through make as 2, with the message" 2 "$NO_CLAUDE" "$NO_CODEX"

  recipe_fixture
  rm "$FX/.venv/bin/python"
  m --
  expect_m "18n a missing interpreter names the fix" 2 ".venv/bin/python not found" "make dev"

  recipe_fixture
  rm "$FX/tools/prism/context-stats.py"
  m --
  expect_m "18o a missing script fails" 2 "tools/prism/context-stats.py not found"

  recipe_fixture
  cs "$S1" 2026-03-04T05:06:07.000Z 3 2000 40000
  ocs "$O1" "$T0" 5000 0 0
  o_build
  m -- AGENT=opencode
  expect_m "18p AGENT=opencode narrows to that reader" 0 "5,000 tokens" "!42,003"
  m -- AGENT=opencode TREND=1
  expect_m "18q AGENT=opencode with TREND=1" 0 "min=5,000" "!42,003"
}

# --- 21 OpenCode golden and trend ---------------------------------------------
group_21() {
  fresh g21
  ocs "$O1" "$T0" 3 40000 2000
  o_build
  run
  expect "21a one session: exit 0 and every reader reports" 0 "opencode - latest of 1 session started" "$NO_CLAUDE" "$NO_CODEX"
  run --agent opencode
  same "21b exact report: input + cache read + cache write of the first request" "context-stats: opencode - latest of 1 session started at this checkout's root
  session            $O1
  started            2026-03-04T05:06:07Z
  first-turn load    42,003 tokens
    input_tokens            3
    cache_read_tokens  40,000
    cache_write_tokens  2,000
  skipped 0, malformed 0, unreadable 0"
  expect "21c a later, larger turn does not count" 0 "42,003" "!900,000" "!1,700,008"

  fresh g21
  o_session "$O1" "$FX" "$T0"
  o_user "$O1" msg_1 "$T0"
  o_user "$O1" msg_2 "$((T0 + 1))"
  o_reply "$O1" msg_3 "$((T0 + 2))" 13282 0 0
  o_build
  run --agent opencode
  expect "21d user rows before the first reply are not the first turn; no cache hit, as on a cold self-hosted model" 0 "13,282 tokens"

  fresh g21
  o_session "$O1" "$FX" "$T0"
  o_reply "$O1" msg_b "$((T0 + 1))" 2222 0 0
  o_reply "$O1" msg_a "$((T0 + 1))" 1111 0 0
  o_build
  run --agent opencode
  expect "21e a tie in time goes to the lower id" 0 "1,111 tokens" "!2,222"

  fresh g21
  o_session "$O1" "$FX" "$T0"
  o_reply_raw "$O1" msg_1 "$((T0 + 1))" "$GOODT" "$GOODT"
  o_build
  run --agent opencode
  expect "21f tokens.total is optional" 0 "9,000 tokens"

  fresh g21
  ocs "$O3" 1767398400000 0 2000 0
  ocs "$O1" 1767225600000 0 3000 0
  ocs "$O2" 1767312000000 0 1000 0
  o_build
  run --agent opencode --trend
  same "21g exact trend: oldest first, each id's last eight characters" "context-stats: opencode - first-turn load per session, oldest first
  started (UTC)         first-turn load  session
  2026-01-01T00:00:00Z            3,000  GhIj0001
  2026-01-02T00:00:00Z            1,000  GhIj0002
  2026-01-03T00:00:00Z            2,000  GhIj0003
  min=1,000 median=2,000 mean=2,000 max=3,000 (3 sessions)
  skipped 0, malformed 0, unreadable 0"

  # Two OpenCode ids with the same last eight (ROADMAP Session 1.45): still cut from the end.
  fresh g21
  ocs ses_000000000001AbCdEfGhIj0001 1767225600000 0 3000 0
  ocs ses_000000000002AbCdEFGhIj0001 1767312000000 0 1000 0
  o_build
  run --agent opencode --trend
  same "21j two ids with the same last eight: the column widens from the end until they differ" "context-stats: opencode - first-turn load per session, oldest first
  started (UTC)         first-turn load  session
  2026-01-01T00:00:00Z            3,000  fGhIj0001
  2026-01-02T00:00:00Z            1,000  FGhIj0001
  min=1,000 median=2,000 mean=2,000 max=3,000 (2 sessions)
  skipped 0, malformed 0, unreadable 0"

  fresh g21
  ocs "$O2" "$T0" 1000 0 0
  ocs "$O1" "$((T0 + 60000))" 9000 0 0
  o_build
  run --agent opencode
  expect "21h the latest session is the latest by start, and each session reads its own rows" 0 "latest of 2 sessions" "$O1" "9,000 tokens" "!1,000 tokens"

  fresh g21
  ocs "$O1" "$T0" 9000 0 0
  o_op v2 v2_1 "$O2"
  o_build
  run --agent opencode
  expect "21i a V2 row of another session does not touch this one" 0 "9,000 tokens"
}

# --- 22 OpenCode matching -----------------------------------------------------
group_22() {
  fresh g22/repo
  o_one "$FXROOT/foreign"
  run --agent opencode
  expect "22a a session from another directory is not this checkout's" 4 "no transcripts" "!9,000"

  fresh g22/repo
  o_one "$FXROOT/g22/repo-other"
  run --agent opencode
  expect "22b a path that merely starts the same is not this checkout" 4 "no transcripts" "!9,000"

  fresh "g22/my.repo_v2 x"
  o_one "$FX"
  run --agent opencode
  expect "22c dots, underscores and spaces in the checkout" 0 "9,000 tokens"

  fresh g22/repo
  rm -f "$FXROOT/g22-link"
  ln -s "$FX" "$FXROOT/g22-link"
  o_one "$FXROOT/g22-link"
  run --agent opencode
  expect "22d a recorded path through a symlink resolves to this checkout" 0 "9,000 tokens"

  fresh g22/repo
  ocs "$O1" "$T0" 9000 0 0
  o_session "$O2" "$FXROOT/foreign" "$((T0 + 60000))"
  o_reply "$O2" msg_foreign "$((T0 + 60001))" 7777 0 0
  o_build
  run --agent opencode
  expect "22e two checkouts in one database: only this one's session" 0 "latest of 1 session" "9,000 tokens" "!7,777"

  fresh g22/repo
  o_one relative/path
  run --agent opencode
  expect "22f a relative directory cannot be attributed" 3 "1 transcript could not be read" "!9,000"

  fresh g22/repo
  o_one ""
  run --agent opencode
  expect "22g an empty directory cannot be attributed, and does not match the process's directory" 3 "1 transcript could not be read" "!9,000"

  fresh g22/repo
  mkdir -p "$FX/sub"
  o_one "$FX/sub"
  run --agent opencode
  expect "22h a session started in a subdirectory is not counted" 4 "no transcripts" "!9,000"

  fresh g22/repo
  ocs "$O1" "$T0" 9000 0 0
  o_session "$O2" relative/path "$T0"
  o_build
  run --agent opencode
  expect "22i a good session beside a row that cannot be attributed: not an answer" 3 "9,000 tokens" "1 transcript could not be read"
}

# --- 23 OpenCode skipped ------------------------------------------------------
group_23() {
  local zero='{"input":0,"output":0,"reasoning":0,"cache":{"read":0,"write":0}}'
  fresh g23
  o_session "$O1" "$FX" "$T0" "$O2"
  o_reply "$O1" msg_1 "$((T0 + 1))" 9000 0 0
  o_build
  run --agent opencode
  expect "23a a child session is a sub-agent's, so it is skipped" 4 "(skipped 1)" "!9,000"

  fresh g23
  o_session "$O1" "$FX" "$T0"
  o_reply "$O1" msg_1 "$((T0 - 1000))" 9000 0 0
  o_build
  run --agent opencode
  expect "23b a first reply older than its session was copied by a fork, so it is skipped" 4 "(skipped 1)" "!9,000"

  fresh g23
  o_session "$O1" "$FX" "$T0"
  o_user "$O1" msg_1 "$T0"
  o_build
  run --agent opencode
  expect "23c no reply yet" 4 "(skipped 1)"

  fresh g23
  o_session "$O1" "$FX" "$T0"
  o_build
  run --agent opencode
  expect "23d no messages yet" 4 "(skipped 1)"

  fresh g23
  o_session "$O1" "$FX" "$T0"
  o_reply_raw "$O1" msg_1 "$((T0 + 1))" "$zero" "" "{\"created\":$((T0 + 1))}"
  o_build
  run --agent opencode
  expect "23e a first request still running has no counts yet" 4 "(skipped 1)"

  fresh g23
  o_session "$O1" "$FX" "$T0"
  o_reply_raw "$O1" msg_1 "$((T0 + 1))" "$zero" "" "" '"error":{"name":"CANARY-ERROR"},'
  o_build
  run --agent opencode
  expect "23f a first request that failed has no counts" 4 "(skipped 1)" "!CANARY"

  fresh g23
  o_session "$O1" "$FX" "$T0"
  o_reply "$O1" msg_1 "$((T0 + 1))" 9000 0 0
  o_build clean "UPDATE session SET time_archived = 1772600767001"
  run --agent opencode
  expect "23g an archived session still counts" 0 "9,000 tokens"

  fresh g23
  ocs "$O1" "$T0" 9000 0 0
  o_session "$O2" "$FX" "$T0" "$O1"
  o_build
  run --agent opencode
  expect "23h a skipped session beside a good one: the report stands and counts it" 0 "9,000 tokens" "skipped 1"
}

# --- 24 OpenCode malformed ----------------------------------------------------
o_is_bad() {
  run --agent opencode
  expect "$1" 3 "1 malformed transcript" "!first-turn load" "!CANARY"
}
# o_bad <case> <tokens JSON> [step tokens JSON]: a reply with these counts is malformed.
o_bad() {
  fresh g24
  o_session "$O1" "$FX" "$T0"
  o_reply_raw "$O1" msg_1 "$((T0 + 1))" "$2" "${3:-$2}"
  o_build
  o_is_bad "$1"
}
group_24() {
  o_bad "24a a string count" '{"input":"9000","output":7,"reasoning":0,"cache":{"read":0,"write":0}}'
  o_bad "24b a bool count" '{"input":true,"output":7,"reasoning":0,"cache":{"read":0,"write":0}}'
  o_bad "24c a float count" '{"input":9000.0,"output":7,"reasoning":0,"cache":{"read":0,"write":0}}'
  o_bad "24d a negative count" '{"input":-1,"output":7,"reasoning":0,"cache":{"read":0,"write":0}}'
  o_bad "24e tokens.input missing" '{"output":7,"reasoning":0,"cache":{"read":0,"write":0}}'
  o_bad "24f tokens.cache.read missing" '{"input":9000,"output":7,"reasoning":0,"cache":{"write":0}}'
  o_bad "24g tokens.cache.write missing" '{"input":9000,"output":7,"reasoning":0,"cache":{"read":0}}'
  o_bad "24h tokens.cache missing" '{"input":9000,"output":7,"reasoning":0}'
  o_bad "24i a count above 10^12" '{"input":1000000000001,"output":7,"reasoning":0,"cache":{"read":0,"write":0}}'
  o_bad "24j tokens is not an object" '"CANARY-TOKENS"'
  o_bad "24k a completed request with no counts" '{"input":0,"output":0,"reasoning":0,"cache":{"read":0,"write":0}}'
  o_bad "24l total below the load: cached tokens counted twice" '{"total":8999,"input":9000,"output":7,"reasoning":0,"cache":{"read":0,"write":0}}'
  o_bad "24m a null total" '{"total":null,"input":9000,"output":7,"reasoning":0,"cache":{"read":0,"write":0}}'

  fresh g24
  o_session "$O1" "$FX" "$T0"
  o_reply_raw "$O1" msg_1 "$((T0 + 1))" "$GOODT" ""
  o_build
  o_is_bad "24n a counted reply with no step-finish part"

  fresh g24
  o_session "$O1" "$FX" "$T0"
  o_reply_raw "$O1" msg_1 "$((T0 + 1))" "$GOODT" "$GOODT"
  o_part prt_extra msg_1 "$O1" "{\"type\":\"step-finish\",\"tokens\":$GOODT}"
  o_build
  o_is_bad "24o two step-finish parts in one message"

  o_bad "24p the step's input differs" "$GOODT" '{"input":9001,"output":7,"reasoning":0,"cache":{"read":0,"write":0}}'
  o_bad "24q the step's cache read differs" "$GOODT" '{"input":9000,"output":7,"reasoning":0,"cache":{"read":1,"write":0}}'
  o_bad "24r the step's cache write differs" "$GOODT" '{"input":9000,"output":7,"reasoning":0,"cache":{"read":0,"write":1}}'

  fresh g24
  o_session "$O1" "$FX" "$T0"
  o_msg msg_1 "$O1" "$((T0 + 1))" '{CANARY-GARBLED'
  o_build
  o_is_bad "24s a garbled message row"

  fresh g24
  o_session "$O1" "$FX" "$T0"
  o_msg msg_1 "$O1" "$((T0 + 1))" '["CANARY-ARRAY"]'
  o_build
  o_is_bad "24t a message row that is not an object"

  fresh g24
  o_session "$O1" "$FX" "$T0"
  o_msg msg_1 "$O1" "$((T0 + 1))" '{"role":"CANARY-ROLE"}'
  o_reply "$O1" msg_2 "$((T0 + 2))" 9000 0 0
  o_build
  o_is_bad "24u an unknown role before the first reply, which may have been the first turn"

  fresh g24
  o_session "$O1" "$FX" "$T0"
  o_reply "$O1" msg_1 "$((T0 + 1))" 9000 0 0
  o_part prt_x msg_1 "$O1" '{CANARY-GARBLED'
  o_build
  o_is_bad "24v a garbled part row"

  fresh g24
  o_session CANARY-ID "$FX" "$T0"
  o_reply CANARY-ID msg_1 "$((T0 + 1))" 9000 0 0
  o_build
  o_is_bad "24w an id in the wrong shape"

  fresh g24
  o_session "$O1" "$FX" CANARY-TIME
  o_reply "$O1" msg_1 "$((T0 + 1))" 9000 0 0
  o_build
  o_is_bad "24x a session time that is not a number"

  fresh g24
  o_session "$O1" "$FX" 1772600767
  o_reply "$O1" msg_1 "$((T0 + 1))" 9000 0 0
  o_build
  o_is_bad "24y a session time in seconds"

  fresh g24
  o_session "$O1" "$FX" "$T0"
  o_msg msg_1 "$O1" "$((T0 + 1))" "{\"role\":\"assistant\",\"tokens\":$GOODT}"
  o_build
  o_is_bad "24z a reply with no time object"

  fresh g24
  o_session "$O1" "$FX" "$T0"
  o_reply "$O1" msg_1 "$((T0 + 1))" 9000 0 0
  o_op v2 v2_1 "$O1"
  o_build
  o_is_bad "24aa the session also has V2 rows, which nobody has measured"

  fresh g24
  o_session "$O1" "$FX" "$T0"
  o_reply "$O1" msg_1 "$((T0 + 1))" 9000 0 0
  o_build clean "DROP TABLE part"
  o_is_bad "24ab a missing table"

  fresh g24
  o_session "$O1" "$FX" "$T0"
  o_reply "$O1" msg_1 "$((T0 + 1))" 9000 0 0
  o_build clean "ALTER TABLE session DROP COLUMN directory"
  o_is_bad "24ac a missing column"

  fresh g24
  mkdir -p "${ODB%/*}"
  printf 'CANARY-NOT-A-DATABASE, and long enough to have a header\n' >"$ODB"
  o_is_bad "24ad a file that is not a database"

  fresh g24
  o_session "$O1" "$FX" "$T0"
  o_reply "$O1" msg_1 "$((T0 + 1))" 9000 0 0
  o_build rollback
  o_is_bad "24ae a database not in WAL mode, which the open rule was not measured on"

  fresh g24
  o_session "$O1" "$FX" "$T0"
  o_reply "$O1" msg_1 "$((T0 + 1))" 9000 0 0
  o_build clean "DROP TABLE session_message"
  o_is_bad "24af no session_message table"

  fresh g24
  o_session "$O1" "$FX" "$T0"
  o_reply_raw "$O1" msg_1 "$((T0 + 1))" "$GOODT" "$GOODT" "{\"completed\":$((T0 + 2))}"
  o_build
  o_is_bad "24ag a reply with no created time"

  o_bad "24ah the step's tokens are not an object" "$GOODT" '"CANARY-TOKENS"'
}

# --- 25 OpenCode empty and missing --------------------------------------------
group_25() {
  fresh g25
  run --agent opencode
  expect "25a no opencode folder at all" 4 "$NO_OPENCODE"

  fresh g25
  mkdir -p "${ODB%/*}"
  run --agent opencode
  expect "25b an empty folder" 4 "$NO_OPENCODE"

  fresh g25
  mkdir -p "${ODB%/*}"
  : >"$ODB"
  run --agent opencode
  expect "25c a zero-byte file holds nothing yet" 4 "$NO_OPENCODE"

  fresh g25
  o_one "$FX"
  mv "$ODB" "$FX/elsewhere.db"
  ln -s "$FX/elsewhere.db" "$ODB"
  run --agent opencode
  expect "25d a symlink at the path is refused" 3 "$UNUSABLE" "!9,000"

  fresh g25
  mkdir -p "${ODB%/*}"
  mkfifo "$ODB"
  run --agent opencode
  expect "25e a FIFO at the path neither hangs nor counts" 3 "$UNUSABLE"

  fresh g25
  mkdir -p "$ODB"
  run --agent opencode
  expect "25f a directory at the path is refused" 3 "$UNUSABLE"

  fresh g25
  o_one "$FX"
  chmod 000 "$ODB"
  run --agent opencode
  expect "25g an unreadable file is refused, not called no data" 3 "$UNUSABLE" "!9,000"

  fresh g25
  mkdir -p "${ODB%/*}"
  : >"${ODB%/*}/opencode-dev.db"
  run --agent opencode
  expect "25h another channel's database might be this checkout's, so this is not 'no data'" 3 "1 transcript could not be read"

  fresh g25
  o_one "$FX"
  : >"${ODB%/*}/opencode-dev.db"
  run --agent opencode
  expect "25i another channel's database beside a good session: the report stands and counts it" 0 "9,000 tokens" "unreadable 1"

  fresh g25
  o_build
  run --agent opencode
  expect "25j a database with no sessions" 4 "$NO_OPENCODE"

  fresh g25
  mkdir -p "${ODB%/*}/opencode-dev.db"
  run --agent opencode
  expect "25k a directory named like another channel's database is not counted" 4 "$NO_OPENCODE"

  fresh g25
  o_one "$FX"
  mkfifo "$ODB-wal"
  run --agent opencode
  expect "25l a -wal that is not a regular file is refused" 3 "$UNUSABLE" "!9,000"

  fresh g25
  o_one "$FX"
  chmod 000 "${ODB%/*}"
  run --agent opencode
  expect "25m a folder that cannot be listed is refused" 3 "$UNUSABLE" "!9,000"
  chmod 755 "${ODB%/*}"
}

# --- 26 OpenCode read-only ----------------------------------------------------
# Every state the open rule covers (ADR-0022), with the hash, time and size of all three
# files compared across the read.
traced_io() { # as traced, with every call that could change a file's content
  rm -f "$TRACE"
  (cd "$FX" && "$TIMEOUT" -k 2 "$WATCHDOG" env -i PATH=/usr/bin:/bin HOME="$FX/home" \
    "$STRACE" -f -qq -s 4096 -e 'trace=%file,%network,%process,write,pwrite64,pwritev,pwritev2,ftruncate,fallocate,mmap' -o "$TRACE" \
    "$PY" -I -B -S "$SCRIPT_PATH" "$@") >"$T_OUT" 2>"$T_ERR" </dev/null
  RC=$?
}
bwrapped() { # the script with a read-only filesystem and no network; sets RC and OUT
  OUT="$(cd "$FX" && env -i PATH=/usr/bin:/bin HOME="$FX/home" "$BWRAP" --ro-bind / / --dev /dev --proc /proc --unshare-net --die-with-parent --new-session --chdir "$FX" "$PY" -I -B -S "$SCRIPT_PATH" --agent opencode 2>&1)"
  RC=$?
}
group_26() {
  local before others
  fresh g26
  o_one "$FX" crashed
  before="$(o_files)"
  run --agent opencode
  expect "26a a writer that crashed: rows living only in -wal are reported" 0 "9,000 tokens"
  [ "$before" = "$(o_files)" ]
  check "26b and no hash, time or size changed in any of the three files" $?

  fresh g26
  o_session "$O1" "$FX" "$T0"
  o_reply "$O1" msg_1 "$((T0 + 1))" 9000 0 0
  o_live live
  before="$(o_files)"
  run --agent opencode
  expect "26c a live writer: rows living only in -wal are reported" 0 "9,000 tokens"
  [ "$before" = "$(o_files)" ]
  check "26d and no hash, time or size changed" $?
  o_stop

  fresh g26
  o_session "$O1" "$FX" "$T0"
  o_reply "$O1" msg_1 "$((T0 + 1))" 9000 0 0
  o_live live-empty
  before="$(o_files)"
  run --agent opencode
  expect "26e a live writer with an empty -wal, the dev host's usual state: reported" 0 "9,000 tokens"
  [ "$before" = "$(o_files)" ]
  check "26f and no hash, time or size changed" $?
  o_stop

  fresh g26
  o_one "$FX"
  before="$(o_files)"
  run --agent opencode
  expect "26g a clean close, with no -wal and no -shm: reported" 0 "9,000 tokens"
  [ "$before" = "$(o_files)" ] && [ ! -e "$ODB-wal" ] && [ ! -e "$ODB-shm" ]
  check "26h and neither file was created" $?

  fresh g26
  o_one "$FX" empty
  before="$(o_files)"
  run --agent opencode
  [ "$RC" -eq 0 ] && has "9,000 tokens" && [ "$before" = "$(o_files)" ]
  check "26i an empty -wal with -shm and no writer: reported, nothing changed" $?

  fresh g26
  o_one "$FX" empty-no-shm
  before="$(o_files)"
  run --agent opencode
  [ "$RC" -eq 0 ] && has "9,000 tokens" && [ "$before" = "$(o_files)" ] && [ ! -e "$ODB-shm" ]
  check "26j an empty -wal with no -shm: reported, and -shm not created" $?

  fresh g26
  o_one "$FX" crashed-no-shm
  before="$(o_files)"
  run --agent opencode
  expect "26k rows in -wal with no -shm cannot be read without creating it, so it refuses" 3 "$UNUSABLE" "!9,000"
  [ "$before" = "$(o_files)" ] && [ ! -e "$ODB-shm" ]
  check "26l and nothing was created or changed" $?

  fresh g26
  o_one "$FX" crashed
  bwrapped
  [ "$RC" -eq 0 ] && grep -qF '9,000 tokens' <<<"$OUT"
  check "26m a read-only filesystem still shows rows living only in -wal (bwrap)" $?

  fresh g26
  o_one "$FX"
  bwrapped
  [ "$RC" -eq 0 ] && grep -qF '9,000 tokens' <<<"$OUT"
  check "26n a read-only filesystem with a clean database (bwrap)" $?

  fresh g26
  o_one "$FX"
  traced_io --agent opencode
  grep -qF 'opencode.db", O_RDONLY' "$TRACE" && ! grep -qE 'opencode\.db-(wal|shm)", O_' "$TRACE" &&
    ! grep -vqE '= -1 ' < <(grep -E 'open(at)?\(.*O_(WRONLY|RDWR|CREAT|TRUNC|APPEND)' "$TRACE")
  check "26o under strace, a clean database: only the database is opened, read-only" $?

  fresh g26
  o_one "$FX" crashed
  traced_io --agent opencode
  grep -qF 'opencode.db", O_RDONLY' "$TRACE" && grep -qF 'opencode.db-shm", O_RDONLY' "$TRACE" && grep -qF 'opencode.db-wal", O_RDWR|O_CREAT' "$TRACE"
  check "26p under strace, with a -wal: -shm is opened read-only, and SQLite's own -wal open is seen" $?
  others="$(grep -E 'open(at)?\(.*O_(WRONLY|RDWR|CREAT|TRUNC|APPEND)' "$TRACE" | grep -vE 'opencode\.db-wal"|= -1 ')"
  [ -z "$others" ] && ! grep -qE '^[0-9]+ +(pwrite64|pwritev|pwritev2|ftruncate|fallocate)\(' "$TRACE" &&
    ! grep -qE '^[0-9]+ +write\(([03-9]|[1-9][0-9]+),' "$TRACE" && ! grep -qE 'mmap\(.*PROT_WRITE.*MAP_SHARED' "$TRACE" &&
    ! grep -qE '^[0-9]+ +(mkdir|mkdirat|rmdir|unlink|unlinkat|rename|renameat|renameat2|link|linkat|symlink|symlinkat|chmod|fchmodat|chown|fchownat|truncate|utimensat|mknod|mknodat)\(.*= 0$' "$TRACE"
  check "26q and that is the only write-mode open: no call writes, truncates, maps for writing or changes a path" $?

  fresh g26
  ENVX=(XDG_DATA_HOME="$FX/da?ta#1%41 x")
  ODB="$FX/da?ta#1%41 x/opencode/opencode.db"
  o_one "$FX" crashed
  before="$(o_files)"
  run --agent opencode
  [ "$RC" -eq 0 ] && has "9,000 tokens" && [ "$before" = "$(o_files)" ]
  check "26r a data path holding ?, #, % and a space stays a path" $?

  fresh g26
  o_one "$FX"
  "$PY" -I -B -S -c '
import sys
text = open(sys.argv[1], encoding="utf-8").read()
old = "if state is not None and immutable_state(database) != state:"
if text.count(old) != 1:
    sys.exit(3)
open(sys.argv[1], "w", encoding="utf-8").write(text.replace(old, "os.utime(database)\n            " + old))
' "$SCRIPT_PATH"
  run --agent opencode
  expect "26s a database that changes during a read with no locks is not trusted" 3 "$UNUSABLE" "!first-turn load"
}

# --- 19 sabotage -------------------------------------------------------------
# mutate <old> <new>: an exact-once replacement in a copy of the real script, which must
# still compile. Exit 3 when the anchor does not match exactly once.
mutate() {
  "$PY" -I -B -S -c '
import sys
source, target, old, new = sys.argv[1:5]
text = open(source, encoding="utf-8").read()
if text.count(old) != 1:
    sys.exit(3)
text = text.replace(old, new)
compile(text, target, "exec")
open(target, "w", encoding="utf-8").write(text)
' "$SCRIPT_SRC" "$MUTANT" "$1" "$2" 2>/dev/null
}
group_run() {
  "group_$1"
  echo "END group_$1"
}
case_is() { # case_is <PASS|FAIL> <case id> <<<output
  grep -qE "^$1  $2( |:|\$)"
}
declare -A CLEAN=()
# sabotage <case> <label> <group> <must-fail case> <old> <new>
sabotage() {
  local id="$1" label="$2" group="$3" target="$4" old="$5" new="$6" out
  if [ -z "${CLEAN[$group]:-}" ]; then
    CLEAN[$group]="$(SCRIPT_UNDER_TEST="$SCRIPT_SRC" group_run "$group")"
  fi
  if ! mutate "$old" "$new"; then
    fail "$id $label: the anchor no longer matches exactly once, or the mutant does not compile"
    return
  fi
  out="$(SCRIPT_UNDER_TEST="$MUTANT" group_run "$group")"
  local clean=no broken=no ended=no
  case_is PASS "$target" <<<"${CLEAN[$group]}" && grep -qxF "END group_$group" <<<"${CLEAN[$group]}" && clean=yes
  case_is FAIL "$target" <<<"$out" && broken=yes
  grep -qxF "END group_$group" <<<"$out" && ended=yes
  if [ "$clean" = yes ] && [ "$broken" = yes ] && [ "$ended" = yes ]; then
    pass "$id $label: $target clean pass, mutant fail, end marker reached"
  else
    fail "$id $label: $target clean pass=$clean, mutant fail=$broken, end marker=$ended"
  fi
}
group_19() {
  # Wrong field.
  sabotage 19a "Claude reads output_tokens for cache_read_input_tokens" 01 01b \
    '    "cache_read_input_tokens",' '    "output_tokens",'
  sabotage 19b "Claude drops cache_creation_input_tokens" 01 01b \
    '    "cache_creation_input_tokens",
' ''
  sabotage 19c "Codex reads total_tokens for input_tokens" 08 08b \
    'prompt = count_of(last.get("input_tokens"))' 'prompt = count_of(last.get("total_tokens"))'
  sabotage 19d "Codex reads the last event, not the first" 08 08d \
    '    for row in rows(lines):
        info = token_count_info(row)' '    for row in list(rows(lines))[::-1]:
        info = token_count_info(row)'
  # Wrong cwd match.
  sabotage 19e "Claude drops the cwd check" 05 05c \
    'if not same_checkout(row["cwd"], checkout):' 'if False:'
  sabotage 19f "ForgeKit's /-only encoding" 05 05a \
    'ch if ch.isascii() and ch.isalnum() else "-" * (2 if ord(ch) > 0xFFFF else 1)' \
    'ch if ch != "/" else "-"'
  sabotage 19g "Codex drops the cwd match" 09 09a \
    '    if not ours:
        return Outcome.IGNORED' '    if False:
        return Outcome.IGNORED'
  sabotage 19h "a prefix match instead of equality" 09 09b \
    'return os.path.realpath(cwd) == str(checkout)' 'return os.path.realpath(cwd).startswith(str(checkout))'
  # Content leaked to output.
  sabotage 19i "prints message text" 16 16a \
    '        usage = message.get("usage")' '        say(str(message))
        usage = message.get("usage")'
  sabotage 19j "the malformed path prints the bad line" 16 16b \
    'raise Malformed from None' 'print(raw, file=sys.stderr); raise Malformed from None'
  sabotage 19k "the no-data path prints the cwd" 16 16c \
    'say(f"context-stats: {title} - no transcripts for this checkout")' \
    'say(f"context-stats: {title} - no transcripts for {os.getcwd()}")'
  sabotage 19l "the Codex session id is not validated" 16 16d \
    'if not isinstance(session_id, str) or UUID.fullmatch(session_id) is None:' 'if not isinstance(session_id, str):'
  sabotage 19m "a raw flag is echoed" 16 16e \
    'warn(f"context-stats: FAIL - bad arguments. {USAGE}")' 'warn(f"context-stats: FAIL - bad arguments {list(argv)}. {USAGE}")'
  # Wrong exit code.
  sabotage 19n "no data exits 0" 15 15a \
    '    return EX_NO_DATA' '    return EX_OK'
  sabotage 19o "malformed exits 0" 15 15b \
    '    if State.MALFORMED in states:
        return EX_UNTRUSTED' '    if State.MALFORMED in states:
        return EX_OK'
  sabotage 19p "unsupported exits 0" 15 15c \
    '        return EX_UNSUPPORTED' '        return EX_OK'
  sabotage 19q "a bad flag exits 0" 15 15d \
    '        return EX_USAGE' '        return EX_OK'
  # A reader reading the other's format.
  sabotage 19r "the registry's readers are swapped" 13 13a \
    'READERS: tuple[Reader, ...] = (ClaudeCodeReader(), CodexReader(), OpenCodeReader())' \
    'READERS: tuple[Reader, ...] = (CodexReader(name="claude-code"), ClaudeCodeReader(name="codex"), OpenCodeReader())'
  sabotage 19s "Codex adds cached tokens, Claude Code's sum" 08 08c \
    'return FirstTurn(session_id, started, prompt, parts)' 'return FirstTurn(session_id, started, prompt + cached, parts)'
  sabotage 19t "Claude Code accepts rows with no sessionId" 13 13b \
    '    if saw_row and not saw_session:
        raise Malformed
' ''
  # A guess.
  sabotage 19u "an unsupported agent falls back to the readers" 14 14c \
    'readers = READERS if agent is None else tuple(r for r in READERS if r.name == agent)' 'readers = READERS'
  # The rest of the plan's list.
  sabotage 19v "the median is the chronological middle" 02 02c \
    'round(statistics.median(loads))' 'loads[len(loads) // 2]'
  sabotage 19w "latest comes from the file time" 04 04d \
    '                    if isinstance(outcome, FirstTurn):
                        sessions.append(outcome)' '                    if isinstance(outcome, FirstTurn):
                        sessions.append(FirstTurn(outcome.session_id, datetime.fromtimestamp(entry.stat().st_mtime, UTC), outcome.total, outcome.parts))'
  sabotage 19x "any *.jsonl counts" 03 03a \
    'if not name.endswith(".jsonl") or not UUID.fullmatch(name[:-6]):' 'if not name.endswith(".jsonl"):'
  sabotage 19y "the scan recurses into subagents" 03 03b \
    '                for entry in listing:' \
    '                for entry in listing + [e for d in listing if d.is_dir() and os.path.isdir(d.path + "/subagents") for e in entries(d.path + "/subagents")]:'
  sabotage 19z "a <synthetic> row counts" 04 04b \
    'if message.get("model") == SYNTHETIC_MODEL:' 'if False:'
  sabotage 19aa "a sidechain row counts" 04 04c \
    ' or row.get("isSidechain") is True:' ':'
  sabotage 19ab "a Claude Code fork counts" 04 04e \
    'if "forkedFrom" in row:' 'if False:'
  sabotage 19ac "a relative cwd is accepted" 05 05e \
    'if not isinstance(cwd, str) or not os.path.isabs(cwd):' 'if not isinstance(cwd, str):'
  sabotage 19ad "a first turn with no cwd is accepted" 05 05f \
    'if started is None or not saw_cwd or row.get("sessionId") != stem:' 'if started is None or row.get("sessionId") != stem:'
  sabotage 19ae "a garbled line is skipped" 06 06a \
    'raise Malformed from None' 'continue'
  sabotage 19af "a missing field reads as 0" 06 06c \
    '    if type(value) is not int or not 0 <= value <= MAX_COUNT:' '    if value is None:
        return 0
    if type(value) is not int or not 0 <= value <= MAX_COUNT:'
  sabotage 19ag "a null info is not skipped" 08 08e \
    '    info = payload.get("info")
    if info is None:
        return None
' '    info = payload.get("info")
'
  sabotage 19ah "a Codex fork counts" 10 10a \
    'if payload.get("forked_from_id") is not None:' 'if False:'
  sabotage 19ai "a Codex sub-agent rollout counts" 10 10b \
    'if isinstance(source, dict) and CODEX_INTERNAL_SOURCES & source.keys():' 'if False:'
  sabotage 19aj "a compressed rollout is silently ignored" 11 11c \
    '            if entry.name.endswith(".jsonl.zst"):
                unattributable += 1
                continue' '            if entry.name.endswith(".jsonl.zst"):
                continue'
  sabotage 19ak "a cache file is written" 17 17a \
    '    states: list[State] = []' '    (home / "cache").write_text("x")
    states: list[State] = []'
  sabotage 19al "the run spawns a child" 17 17c \
    '    states: list[State] = []' '    os.system("true")
    states: list[State] = []'
  # A measured reader carries no label, and the label still works for the next
  # unmeasured reader (ADR-0020 section 11).
  sabotage 19am "a measured reader is labelled unmeasured" 08 08a \
    'UNMEASURED: frozenset[str] = frozenset()' 'UNMEASURED: frozenset[str] = frozenset({"codex"})'
  if mutate 'UNMEASURED: frozenset[str] = frozenset()' 'UNMEASURED: frozenset[str] = frozenset({"codex"})'; then
    SCRIPT_UNDER_TEST="$MUTANT"
    fresh g19an
    SCRIPT_UNDER_TEST="$SCRIPT_SRC"
    xs 2026/03/04 "$S1" 2026-03-04T05:06:07.000Z 9000 7000
    run --agent codex
    [ "$RC" -eq 0 ] && grep -qxF "context-stats: codex (reader unmeasured, ADR-0020) - latest of 1 session started at this checkout's root" "$T_OUT"
    check "19an a reader named in UNMEASURED prints the exact unmeasured label" $?
  else
    fail "19an a reader named in UNMEASURED prints the exact unmeasured label: the anchor no longer matches exactly once"
  fi
  # OpenCode: session fields.
  sabotage 19ao "OpenCode drops the directory match" 22 22a \
    'if not ours:
            continue' 'if False:
            continue'
  sabotage 19ap "the OpenCode session id is not validated" 16 16k \
    'if not isinstance(session_id, str) or OPENCODE_ID.fullmatch(session_id) is None:' 'if not isinstance(session_id, str):'
  sabotage 19aq "a child session counts" 23 23a \
    'if parent is not None:' 'if False:'
  sabotage 19ar "started comes from time_updated" 21 21b \
    '"SELECT id, directory, parent_id, time_created FROM session"' '"SELECT id, directory, parent_id, time_updated FROM session"'
  sabotage 19as "a bad directory does not block the report" 22 22i \
    'tuple(sessions), skipped, malformed, unreadable, blocked=bool(unreadable)' 'tuple(sessions), skipped, malformed, unreadable'
  sabotage 19at "a session time in seconds passes" 24 24y \
    'MIN_MILLISECONDS = 10**11' 'MIN_MILLISECONDS = 1'
  # OpenCode: message fields.
  sabotage 19au "a user row counts as the first turn" 21 21d \
    'if role == "assistant":' 'if True:'
  sabotage 19av "an unknown role is passed over" 24 24u \
    'if role != "user":' 'if False:'
  sabotage 19aw "the newest row comes first" 21 21c \
    'session_id = ? ORDER BY time_created, id' 'session_id = ? ORDER BY time_created DESC, id'
  sabotage 19ax "a tie in time goes to the higher id" 21 21e \
    'session_id = ? ORDER BY time_created, id' 'session_id = ? ORDER BY time_created, id DESC'
  sabotage 19ay "rows from every session count" 21 21h \
    'FROM message WHERE session_id = ?' 'FROM message WHERE ? IS NOT NULL'
  sabotage 19az "input reads output" 21 21b \
    '("input_tokens", count_of(tokens.get("input"))),' '("input_tokens", count_of(tokens.get("output"))),'
  sabotage 19ba "cache read is dropped" 21 21b \
    '("cache_read_tokens", count_of(cache.get("read"))),' '("cache_read_tokens", 0),'
  sabotage 19bb "cache write is dropped" 21 21b \
    '("cache_write_tokens", count_of(cache.get("write"))),' '("cache_write_tokens", 0),'
  sabotage 19bc "cached tokens are taken to be inside input" 21 21b \
    'load = sum(count for _, count in parts)' 'load = parts[0][1]'
  sabotage 19bd "the total check is gone" 24 24l \
    'if "total" in tokens and count_of(tokens["total"]) < load:' 'if False:'
  sabotage 19be "a fork's copied first turn counts" 23 23b \
    'if moment_of(clock.get("created")) < started:' 'if False:'
  sabotage 19bf "time.completed is not read: a running request is malformed" 23 23e \
    'if "completed" not in clock or "error" in message:' 'if "error" in message:'
  sabotage 19bg "error is not read: a failed request is malformed" 23 23f \
    'if "completed" not in clock or "error" in message:' 'if "completed" not in clock:'
  sabotage 19bh "a completed request with no counts is a load of 0" 24 24k \
    'if load == 0:' 'if False:'
  # OpenCode: part and session_message fields.
  sabotage 19bi "two step-finish parts pass" 24 24o \
    'if len(steps) != 1 or not isinstance(steps[0], dict):' 'if not steps or not isinstance(steps[0], dict):'
  sabotage 19bj "no step-finish part passes" 24 24n \
    'if len(steps) != 1 or not isinstance(steps[0], dict):' 'if False:'
  sabotage 19bk "the step's counts are not compared" 24 24p \
    'if not isinstance(step_tokens, dict) or opencode_parts(step_tokens) != parts:' 'if not isinstance(step_tokens, dict):'
  sabotage 19bl "the filter on part.data.type is gone" 21 21b \
    "\"WHERE message_id = ? AND json_extract(data, '\$.type') = 'step-finish'\"" '"WHERE message_id = ?"'
  sabotage 19bm "part.message_id is not read" 21 21b \
    '"WHERE message_id = ? AND json_extract' '"WHERE ? IS NOT NULL AND json_extract'
  sabotage 19bn "the V2 rows are ignored" 24 24aa \
    'if connection.execute(OPENCODE_V2_ROWS, (session_id,)).fetchone()[0]:' 'if False:'
  sabotage 19bo "session_message.session_id is not read" 21 21i \
    'FROM session_message WHERE session_id = ?' 'FROM session_message WHERE ? IS NOT NULL'
  # OpenCode: the open rule.
  sabotage 19bp "always mode=ro, which writes into -shm" 26 26b \
    'uri = f"{database.as_uri()}?{query}"' 'uri = f"{database.as_uri()}?mode=ro"'
  sabotage 19bq "always immutable=1, which misses the WAL" 26 26a \
    'uri = f"{database.as_uri()}?{query}"' 'uri = f"{database.as_uri()}?mode=ro&immutable=1"'
  sabotage 19br "always readonly_shm=1, which creates an absent -wal" 26 26h \
    'uri = f"{database.as_uri()}?{query}"' 'uri = f"{database.as_uri()}?mode=ro&readonly_shm=1"'
  sabotage 19cj "bare immutable=1, which opens the database for writing" 26 26o \
    'IMMUTABLE = "mode=ro&immutable=1"' 'IMMUTABLE = "immutable=1"'
  sabotage 19bs "the path is not quoted" 26 26r \
    'uri = f"{database.as_uri()}?{query}"' 'uri = f"file:{database}?{query}"'
  sabotage 19bt "rows in -wal with no -shm are read as immutable" 26 26k \
    'return None if shm is None else READ_ONLY_SHM' 'return IMMUTABLE if shm is None else READ_ONLY_SHM'
  sabotage 19bu "an empty -wal with no -shm is refused" 26 26j \
    'if wal is None or (wal == 0 and shm is None):' 'if wal is None:'
  sabotage 19bv "a read with no locks is not checked again" 26 26s \
    'if state is not None and immutable_state(database) != state:' 'if False:'
  sabotage 19bw "a -wal that is not a regular file passes" 25 25l \
    'if not stat.S_ISREG(status.st_mode):
        raise Malformed
    return status.st_size' 'return status.st_size'
  # OpenCode: the file and its location.
  sabotage 19bx "the WAL-format check is gone" 24 24ae \
    'if header[18:] != SQLITE_WAL_FORMAT:' 'if False:'
  sabotage 19by "a zero-byte file is malformed" 25 25c \
    'if not header:' 'if False:'
  sabotage 19bz "a missing column is not malformed" 24 24ac \
    'if not has_opencode_schema(connection):' 'if False:'
  sabotage 19ca "OPENCODE_DB is ignored" 14 14u \
    'value = environ.get("OPENCODE_DB")' 'value = None'
  sabotage 19cb "a relative OPENCODE_DB is accepted" 14 14v \
    'value = environ.get("OPENCODE_DB")
    if value is not None:
        return Path(value) if os.path.isabs(value) else None' 'value = environ.get("OPENCODE_DB")
    if value is not None:
        return Path(value)'
  sabotage 19cc "XDG_DATA_HOME is ignored" 14 14q \
    'root = agent_root(environ, "XDG_DATA_HOME", home, ".local/share")' 'root = agent_root({}, "XDG_DATA_HOME", home, ".local/share")'
  sabotage 19cd "the wrong file name" 21 21a \
    'root / "opencode" / "opencode.db"' 'root / "opencode" / "other.db"'
  sabotage 19ce "another channel's database is ignored" 25 25h \
    'OPENCODE_CHANNEL_DB.fullmatch(entry.name)' 'False'
  sabotage 19cf "a directory counts as a channel's database" 25 25k \
    'if OPENCODE_CHANNEL_DB.fullmatch(entry.name)
        and entry.is_file(follow_symlinks=False)' 'if OPENCODE_CHANNEL_DB.fullmatch(entry.name)'
  sabotage 19cg "an OpenCode id cannot pass the last check before output" 21 21b \
    'UUID.fullmatch(turn.session_id) is None
            and OPENCODE_ID.fullmatch(turn.session_id) is None' 'UUID.fullmatch(turn.session_id) is None'
  sabotage 19ch "the trend prints the clock end of the id" 21 21g \
    'return session_id[-width:] if session_id.startswith("ses_") else session_id[:width]' 'return session_id[:width]'
  sabotage 19cj "the column never widens" 02 02g \
    'if len(set(shown.values())) == len(unique) or width >= longest:' 'if True:'
  sabotage 19ck "an OpenCode column never widens" 21 21j \
    'if len(set(shown.values())) == len(unique) or width >= longest:' 'if True:'
  sabotage 19cl "the column starts under eight characters" 21 21g \
    '    width = 8
    while True:' '    width = 1
    while True:'
  sabotage 19cm "the column stops one short of the whole id" 02 02i \
    'width >= longest:' 'width >= longest - 1:'
  sabotage 19ci "part text is printed" 16 16i \
    'reply = first_opencode_reply(connection, session_id)' 'say(str(connection.execute("SELECT data FROM part").fetchall()))
    reply = first_opencode_reply(connection, session_id)'
}

# --- 20 real tree ------------------------------------------------------------
group_20() {
  [ "$GROUPS_DONE" = " 00 01 02 03 04 05 06 07 08 09 10 11 12 13 14 15 16 17 18 21 22 23 24 25 26 19" ]
  check "20d every group ran to its end (a fatal shell error would abort the rest silently)" $?
  worktree_check "20a the real worktree is unchanged (git status incl. ignored + content hashes + bytecode)" "20a the real worktree changed during the test"
  local left=""
  for p in /proc/[0-9]*; do
    case "$(readlink "$p/cwd" 2>/dev/null)" in
    "$TMP"/*) left="$left ${p#/proc/}" ;;
    esac
  done
  [ -z "$left" ]
  check "20b no fixture process is left" $?
  cleanup
  [ ! -e "$TMP" ]
  check "20c the temp dir is gone" $?
}

# The real HOME, kept only so group 17 can check the trace never goes there.
REAL_HOME="${HOME:-}"

GROUPS_DONE=""
for g in 00 01 02 03 04 05 06 07 08 09 10 11 12 13 14 15 16 17 18 21 22 23 24 25 26 19; do
  "group_$g"
  GROUPS_DONE="$GROUPS_DONE $g"
  group_end "$g"
done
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
group_20
group_end 20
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
  echo "context-stats-gate-test: OK - ${N}/${N} checks passed"
  exit 0
fi
echo "context-stats-gate-test: FAILED - ${FAILED} of ${N} checks failed"
exit 1
