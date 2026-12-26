#!/usr/bin/env bash
# tools/prism/guard-gate-test.sh - CLI self-test for tools/prism/guard.py, tools/prism/guard.toml
# and the runner's halt and resume verbs (ADR-0056).
#
# Run on demand: tools/prism/guard-gate-test.sh   (exit 0 = all cases pass).
# Needs make dev, git, ssh-keygen, setsid and sha256sum. No agent starts, and no bubblewrap.
#
# Deliberately NOT chained into `make verify`. Run it after touching guard.py, guard.toml or
# the runner's guard section. agent-run-gate-test.sh group 77 drives the same guard through
# the real spawn sites, with stub agents.
#
# Safety by construction:
#   - every fixture is a temp git repo with a bare "remote" beside it, under one mktemp dir;
#   - every call sets PRISM_GUARD_DIR to a fixture's own directory, and case 11a proves the
#     real journal under the passwd home is exactly as it was before the run;
#   - signing keys are throwaway; the only processes signalled are sleepers this script
#     started, and case 06f proves one it did not register stays alive;
#   - an EXIT trap removes the temp dir and every process it started.

set -uo pipefail

SELF_NAME="guard-gate-test"
unset MAKEFLAGS GNUMAKEFLAGS MFLAGS MAKEFILES MAKELEVEL MAKEOVERRIDES MAKECMDGOALS BASH_ENV ENV LD_PRELOAD PRISM_GUARD_DIR
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(git -C "$HERE" rev-parse --show-toplevel 2>/dev/null || true)"
if [ -z "$ROOT" ]; then
  echo "$SELF_NAME: $HERE is not inside a git worktree" >&2
  exit 1
fi
PY="$ROOT/.venv/bin/python"
GUARD_SRC="$HERE/guard.py"
TOML_SRC="$HERE/guard.toml"
RUNNER_SRC="$HERE/agent-run.py"
for f in "$GUARD_SRC" "$TOML_SRC" "$RUNNER_SRC"; do
  if [ ! -f "$f" ]; then
    echo "$SELF_NAME: $f not found" >&2
    exit 1
  fi
done
if [ ! -x "$PY" ]; then
  echo "$SELF_NAME: $PY not found - run make dev first" >&2
  exit 1
fi
for t in git ssh-keygen setsid sha256sum; do
  if ! command -v "$t" >/dev/null 2>&1; then
    echo "$SELF_NAME: $t not found on PATH (needed: git, ssh-keygen, setsid, sha256sum)" >&2
    exit 1
  fi
done

PLAN=81
TMP="$(mktemp -d "${TMPDIR:-/tmp}/guard.XXXXXX")" || exit 1
TMP="$(realpath "$TMP")"
N=0
FAILED=0
VERDICT=0
SLEEPERS=()
cleanup() {
  local pid
  for pid in "${SLEEPERS[@]:-}"; do
    [ -n "$pid" ] && kill -9 -- "-$pid" 2>/dev/null
  done
  rm -rf -- "$TMP"
}
on_exit() { # no early exit may look like success
  local rc=$?
  cleanup
  if [ "$VERDICT" != 1 ]; then
    echo "$SELF_NAME: FAILED - it stopped before its verdict (exit $rc, $N of $PLAN cases)"
    exit 1
  fi
}
trap on_exit EXIT
trap 'exit 1' INT TERM HUP

pass() { N=$((N + 1)); echo "PASS $1"; }
fail() {
  N=$((N + 1))
  FAILED=$((FAILED + 1))
  echo "FAIL $1"
  if [ -n "${OUT:-}" ]; then printf '%s\n' "$OUT" | head -6 | sed 's/^/        /'; fi
}
check() { if [ "$2" -eq 0 ]; then pass "$1"; else fail "$1"; fi; }

REAL_DIR="$("$PY" -I -B -S -c 'import os, pwd; print(pwd.getpwuid(os.getuid()).pw_dir)')/.local/state/prism-guard"
real_sum() { if [ -e "$REAL_DIR" ]; then (cd "$REAL_DIR" && find . -type f -printf '%p %s %T@\n' | sort); else echo absent; fi; }
REAL_BEFORE="$(real_sum)"

mkdir -p "$TMP/home" "$TMP/keys"
BASELINE_TOML="$TMP/baseline-guard.toml"
"$PY" -I -B - "$GUARD_SRC" "$BASELINE_TOML" <<'PYEOF'
import importlib.util, json, sys
spec = importlib.util.spec_from_file_location("guard", sys.argv[1])
g = importlib.util.module_from_spec(spec)
sys.modules["guard"] = g
spec.loader.exec_module(g)
sections = {}
for flat, (sec, key) in g.LIMITS.items():
    sections.setdefault(sec, {})[key] = g.DEFAULTS[flat]
sections["protected"] = {"paths": []}
out = [f"schema = {g.SCHEMA}"]
for sec, table in sections.items():
    out.append(f"[{sec}]")
    out += [f"{k} = {json.dumps(v)}" for k, v in table.items()]
open(sys.argv[2], "w", encoding="utf-8").write("\n".join(out) + "\n")
PYEOF
SEQ=0
fixture_with() { # fixture_with <toml>: FX, a checkout with guard.py and <toml> pushed to BARE; FG, its guard dir
  SEQ=$((SEQ + 1))
  local d="$TMP/f$SEQ"
  FX="$d/ck"
  FG="$d/guard"
  BARE="$d/remote.git"
  mkdir -p "$FX/tools/prism"
  cp "$GUARD_SRC" "$FX/tools/prism/guard.py"
  cp "$1" "$FX/tools/prism/guard.toml"
  printf '/.prism/\n' >"$FX/.gitignore"
  printf 'a\n' >"$FX/a.txt"
  git -C "$FX" init -q -b master .
  git -C "$FX" config user.email fixture@example.invalid
  git -C "$FX" config user.name fixture
  git -C "$FX" add -A
  git -C "$FX" commit -qm init
  git init -q --bare -b master "$BARE"
  git -C "$FX" remote add origin "$BARE"
  git -C "$FX" push -q origin master
}
fixture() { fixture_with "$BASELINE_TOML"; }
fixture_real() { fixture_with "$TOML_SRC"; }
up() { git -C "$FX" add -A && git -C "$FX" commit -qm "$1" && git -C "$FX" push -q origin master; }
g() { # g <verb> [args]: guard.py in the fixture, scrubbed, on its own guard dir; sets OUT, RC
  OUT="$(env -i PATH=/usr/bin:/bin HOME="$TMP/home" LANG=C.UTF-8 PRISM_GUARD_DIR="$FG" "$PY" -I -B -S "$FX/tools/prism/guard.py" "$@" --checkout "$FX" 2>&1 </dev/null)"
  RC=$?
}
ar() { # ar <verb> [args]: the fixture's runner, scrubbed, on the same guard dir; sets OUT, RC
  OUT="$(env -i PATH=/usr/bin:/bin HOME="$TMP/home" LANG=C.UTF-8 PRISM_GUARD_DIR="$FG" "$PY" -I -B -S "$FX/tools/prism/agent-run.py" "$@" 2>&1 </dev/null)"
  RC=$?
}
gp() { g policy --remote origin --branch master "$@"; }
field() { "$PY" -I -c 'import json, sys
d = json.loads(sys.stdin.read())
for k in sys.argv[1].split("."):
    d = d[k]
print(d)' "$1" <<<"$OUT" 2>/dev/null; }
write_toml() { # write_toml <dest> [section.key=json...]: the synthetic D6 baseline guard.toml with these changed
  "$PY" -I - "$BASELINE_TOML" "$@" <<'PYEOF'
import json, sys, tomllib
data = tomllib.load(open(sys.argv[1], "rb"))
for item in sys.argv[3:]:
    key, value = item.split("=", 1)
    section, sub = key.split(".", 1)
    data.setdefault(section, {})[sub] = json.loads(value)
out = [f"schema = {data.pop('schema')}"]
for section, table in data.items():
    out.append(f"[{section}]")
    out += [f"{k} = {json.dumps(v)}" for k, v in table.items()]
open(sys.argv[2], "w").write("\n".join(out) + "\n")
PYEOF
}
journal_has() { grep -qF -- "$1" "$FG/journal.jsonl" 2>/dev/null; }
aware_session() { # aware_session <checkout> <id> <journal dir>: a session whose state.json says that journal registered it
  mkdir -p "$1/.prism/sessions/$2"
  printf '{"schema": 2, "id": "%s", "guard": {"session": "%s", "journal": "%s"}}\n' "$2" "$2" "$3" >"$1/.prism/sessions/$2/state.json"
}
mutant() { # mutant <from> <to>: the fixture's guard.py with one line changed; 0 only if it changed
  local f="$FX/tools/prism/guard.py"
  grep -qF -- "$1" "$f" || return 1
  "$PY" -I -c 'import sys
p, a, b = sys.argv[1:4]
s = open(p).read()
open(p, "w").write(s.replace(a, b, 1))' "$f" "$1" "$2"
  ! cmp -s "$f" "$GUARD_SRC"
}
sabotage() { # sabotage <case> <from> <to> <assertion...>: passes only if the assertion fails on the mutant
  local name="$1" from="$2" to="$3"
  shift 3
  fixture
  if ! mutant "$from" "$to"; then
    OUT="the target is gone from guard.py: $from"
    fail "$name (the mutation did not apply)"
    return
  fi
  if "$@"; then fail "$name (the assertion still holds on the mutant)"; else pass "$name"; fi
}

# --- 01 the real guard.toml ----------------------------------------------------------
check_policy_bounds() { # check_policy_bounds <caps|landing|all>: check OUT from gp --check-remote against guard.py bounds
  "$PY" -I -B - "$GUARD_SRC" "$1" "$OUT" <<'PYEOF'
import importlib.util, json, sys
spec = importlib.util.spec_from_file_location("guard", sys.argv[1])
g = importlib.util.module_from_spec(spec)
sys.modules["guard"] = g
spec.loader.exec_module(g)
mode = sys.argv[2]
data = json.loads(sys.argv[3])
upstream = str(data.get("upstream", ""))
if not upstream.startswith("verified at "):
    sys.exit(1)
limits, sources = data["limits"], data["sources"]
if "assume_usd" in data or any(k.endswith("_usd") for k in limits):
    sys.exit(1)
keys = [
    k for k in g.LIMITS
    if mode == "all" or (mode == "landing" and k.startswith("landing_")) or (mode == "caps" and not k.startswith("landing_"))
]
for k in keys:
    val = float(limits[k])
    if not (0 < val <= float(g.CEILINGS[k])) or sources.get(k) != "upstream":
        sys.exit(1)
PYEOF
}
fixture_real
gp --check-remote
[ "$RC" -eq 0 ] && check_policy_bounds caps
check "01a the real guard.toml parses as schema 2, its session/run/day caps stay within CEILINGS from upstream, and no money keys exist" $?
[ "$RC" -eq 0 ] && check_policy_bounds landing
check "01b its landing limits stay within CEILINGS from upstream, and the pushed copy is verified" $?
fixture
write_toml "$FX/tools/prism/guard.toml" session.spawns=80 session.wall_hours=24.0 landing.files=80
up raised
gp --check-remote
[ "$RC" -eq 0 ] && check_policy_bounds all
check "01c a guard.toml with caps raised within CEILINGS passes the policy bounds check" $?
fixture
write_toml "$FX/tools/prism/guard.toml" session.spawns=500
up over-ceiling
gp --check-remote
[ "$RC" -eq 0 ] && ! check_policy_bounds all
check "01d a guard.toml with a cap above CEILINGS fails the policy bounds check" $?
"$PY" -I -B - "$GUARD_SRC" <<'PYEOF'
import importlib.util, sys
spec = importlib.util.spec_from_file_location("guard", sys.argv[1])
g = importlib.util.module_from_spec(spec)
sys.modules["guard"] = g
spec.loader.exec_module(g)
want = {
    "session_spawns": 40, "session_wall_hours": 12.0,
    "run_items": 8, "run_commits_ahead": 24, "run_wall_hours": 48.0,
    "day_spawns": 150,
    "landing_files": 40, "landing_added_lines": 6000, "landing_removed_lines": 1000, "landing_removed_files": 5,
}
sys.exit(0 if g.SCHEMA == 2 and g.DEFAULTS == want and not hasattr(g, "ASSUME_FLOOR") else 1)
PYEOF
check "01e guard.DEFAULTS holds ADR-0064 non-money values with SCHEMA = 2 and no ASSUME_FLOOR" $?

# --- 02 tighten-only ------------------------------------------------------------------
policy_raise_capped() { # a worktree raise above the ceiling, with no upstream copy, stops at the ceiling
  write_toml "$FX/tools/prism/guard.toml" session.spawns=900
  g policy
  [ "$RC" -eq 0 ] && [ "$(field limits.session_spawns)" = 400 ] && [ "$(field sources.session_spawns)" = ceiling ]
}
fixture
write_toml "$FX/tools/prism/guard.toml" session.spawns=20
gp
[ "$RC" -eq 0 ] && [ "$(field limits.session_spawns)" = 20.0 ] && [ "$(field sources.session_spawns)" = worktree ]
check "02a a worktree edit that lowers a limit applies" $?
write_toml "$FX/tools/prism/guard.toml" session.spawns=300
gp --check-remote
[ "$RC" -eq 0 ] && [ "$(field limits.session_spawns)" = 40.0 ] && [ "$(field sources.session_spawns)" = upstream ]
check "02b a worktree raise has no effect while the verified upstream copy is lower" $?
write_toml "$FX/tools/prism/guard.toml" session.spawns=30
up lower
write_toml "$FX/tools/prism/guard.toml" session.spawns=40
gp --check-remote
[ "$RC" -eq 0 ] && [ "$(field limits.session_spawns)" = 30.0 ]
check "02c a pushed lower value binds a worktree that still says the old one" $?
fixture
git -C "$FX" remote remove origin
policy_raise_capped
check "02d with no upstream, a worktree raise stops at guard.py's ceiling" $?
fixture
write_toml "$FX/tools/prism/guard.toml" 'protected.paths=["docs/secret/"]'
g policy
[ "$RC" -eq 0 ] && grep -qF '"docs/secret/"' <<<"$OUT" && grep -qF '".githooks/"' <<<"$OUT" && grep -qF '"tools/prism/guard.toml"' <<<"$OUT"
check "02e the protected set can only grow" $?
printf 'schema = 2\n[session]\nspawns = 40\nbudget = 9\n' >"$FX/tools/prism/guard.toml"
g admit --session s1 --role planner
[ "$RC" -eq 1 ] && grep -qF 'unknown key budget' <<<"$OUT" && ! journal_has '"kind":"admit"'
check "02f a malformed guard.toml is a fault that admits nothing, never a silent default" $?
printf 'schema = 2\n[session]\nusd = 150.0\nspawns = 40\n' >"$FX/tools/prism/guard.toml"
g admit --session s1 --role planner
r1=$RC
o1="$OUT"
printf 'schema = 2\n[assume_usd]\nplanner = 10.0\n' >"$FX/tools/prism/guard.toml"
g admit --session s1 --role planner
[ "$r1" -eq 1 ] && grep -qF 'unknown key usd' <<<"$o1" && [ "$RC" -eq 1 ] && grep -qF 'unknown key assume_usd' <<<"$OUT" && ! journal_has '"kind":"admit"'
check "02g schema 2 strictly rejects usd keys and [assume_usd]" $?
fixture
cat >"$FX/tools/prism/guard.toml" <<'EOF'
schema = 1
[session]
usd = 1.0
spawns = 25
wall_hours = 12.0
[run]
usd = 2.0
items = 8
commits_ahead = 24
wall_hours = 48.0
[day]
usd = 3.0
spawns = 150
[landing]
files = 40
added_lines = 6000
removed_lines = 1000
removed_files = 5
[assume_usd]
planner = 10.0
developer = 50.0
reviewer = 10.0
judge = 5.0
[protected]
paths = []
EOF
up legacy-schema-1
gp --check-remote
r1=$RC
o1="$OUT"
g admit --session s1 --role developer
r2=$RC
IGN="$(env -i PATH=/usr/bin:/bin "$PY" -I -B -S - "$FX/tools/prism/guard.py" "$FX" <<'PY'
import importlib.util, sys
spec = importlib.util.spec_from_file_location("g", sys.argv[1])
g = importlib.util.module_from_spec(spec)
sys.modules["g"] = g
spec.loader.exec_module(g)
print(",".join(g.legacy_ignored(g.Path(sys.argv[2]))))
PY
)"
printf 'schema = 1\n[session]\nusd = -5.0\n' >"$FX/tools/prism/guard.toml"
g policy
r3=$RC
o3="$OUT"
[ "$r1" -eq 0 ] && [ "$(OUT="$o1" field limits.session_spawns)" = 25.0 ] && [ "$r2" -eq 0 ] && [ "$IGN" = "session.usd,run.usd,day.usd,assume_usd" ] && [ "$r3" -eq 1 ] && grep -qF 'must be above 0' <<<"$o3"
check "02h schema 1 with money keys parses and ignores them, reports legacy_ignored, and still faults on malformed values" $?

# --- 03 the upstream copy, verified ---------------------------------------------------
fixture
gp --check-remote
git -C "$FX" checkout -q -b forged
write_toml "$FX/tools/prism/guard.toml" session.spawns=300
git -C "$FX" commit -qam forged
git -C "$FX" update-ref refs/remotes/origin/master forged
git -C "$FX" checkout -q master
write_toml "$FX/tools/prism/guard.toml" session.spawns=300
gp --check-remote
[ "$RC" -eq 0 ] && [ "$(field limits.session_spawns)" = 40.0 ] && grep -qF "not the remote's tip: the last verified copy" <<<"$OUT"
check "03a a tracking ref forged with git update-ref is caught by ls-remote; the last verified copy stands" $?
git -C "$FX" remote set-url origin "$TMP/nowhere.git"
gp --check-remote
[ "$RC" -eq 0 ] && [ "$(field limits.session_spawns)" = 40.0 ] && grep -qF 'the remote did not answer: the last verified copy' <<<"$OUT"
check "03b offline, the last verified copy stands, never a higher value" $?
fixture
rm -rf "$FG"
write_toml "$FX/tools/prism/guard.toml" session.spawns=300
gp
[ "$RC" -eq 0 ] && [ "$(field limits.session_spawns)" = 40.0 ] && grep -qF 'never verified, the tracking ref' <<<"$OUT"
check "03c never verified, the tracking ref's copy still only tightens" $?

# --- 04 admissions and caps -----------------------------------------------------------
boundary_holds() { # three spawns fill a 3-spawn session; a fourth is refused
  write_toml "$FX/tools/prism/guard.toml" session.spawns=3
  local i
  for i in 1 2 3; do
    g admit --session s1 --role planner
    [ "$RC" -eq 0 ] || return 1
  done
  g admit --session s1 --role planner
  [ "$RC" -eq 3 ] && grep -qF 'guard_session_spawns' <<<"$OUT"
}
fixture
boundary_holds
check "04a exactly at the session's spawn limit is admitted, one over is refused" $?
journal_has '"kind":"refuse"' && [ "$(grep -c '"kind":"admit"' "$FG/journal.jsonl")" -eq 3 ]
check "04b a refusal is on record and admits nothing" $?
g admit --session s1 --role planner --reserve 10
r1=$RC
o1="$OUT"
g settle --token deadbeef --cost 1
[ "$r1" -eq 2 ] && grep -qF 'omit --reserve' <<<"$o1" && [ "$RC" -eq 2 ] && grep -qF 'omit --cost' <<<"$OUT"
check "04c retired --reserve and --cost CLI options are refused with guidance to omit them" $?
fixture
OUT="$(env -i PATH=/usr/bin:/bin HOME="$TMP/home" LANG=C.UTF-8 PRISM_GUARD_DIR="$FG" "$PY" -I -B -S - "$FX/tools/prism/guard.py" "$FX" <<'PY'
import importlib.util, json, sys
spec = importlib.util.spec_from_file_location("g", sys.argv[1])
g = importlib.util.module_from_spec(spec)
sys.modules["g"] = g
spec.loader.exec_module(g)
guard = g.Guard.here(g.Path(sys.argv[2]))
# Seed a journal with pre-ADR-0064 lines (admit with reserve_usd, refuse with usd, settle with cost_usd/settled_usd).
with g.locked(guard.directory):
    v = g.read_view(guard.directory)
    g.append(guard.directory, v, {"kind": "admit", "checkout": guard.ck, "session": "old", "role": "planner", "token": "old1", "reserve_usd": 10.0})
    g.append(guard.directory, v, {"kind": "started", "token": "old1", "pid": 111, "start_ticks": 1, "boot_id": "b"})
    g.append(guard.directory, v, {"kind": "refuse", "checkout": guard.ck, "session": "old", "role": "planner", "scope": "session", "limit": "usd", "value": 20.0, "cap": 15.0})
    g.append(guard.directory, v, {"kind": "settle", "token": "old1", "cost_usd": 1.25, "settled_usd": 1.25})
pol = g.load_policy(guard.checkout, None, None, check_remote=False, directory=guard.directory)
tok = guard.admit(pol, "new", "planner")
guard.started(tok, {"pid": 222, "start_ticks": 2, "boot_id": "b"})
live_mid = [s.token for s in guard.live(guard.view(), False)]
guard.settle(tok)
view = guard.view()
live_end = [s.token for s in guard.live(view, False)]
admit_new = [e for e in view.entries if e.get("kind") == "admit" and e.get("token") == tok][0]
settle_new = [e for e in view.entries if e.get("kind") == "settle" and e.get("token") == tok][0]
ok = (
    view.problem is None
    and live_mid == [tok]
    and live_end == []
    and len(view.spawns) == 2
    and guard.usage(view)["day_spawns"] == 2
    and "reserve_usd" not in admit_new
    and "cost_usd" not in settle_new
    and settle_new.get("settled_usd") == 0.0
)
print("ok" if ok else json.dumps({"problem": view.problem, "live_mid": live_mid, "live_end": live_end, "spawns": sorted(view.spawns), "admit": admit_new, "settle": settle_new}))
sys.exit(0 if ok else 1)
PY
)"
[ "$?" -eq 0 ] && [ "$OUT" = "ok" ]
check "04d shared journal reads pre-1.03 money lines, omits reserve_usd on admit, and writes settled_usd: 0.0 on settle for older checkouts" $?
fixture
g admit --session s1 --role planner
r1=$RC
T="$OUT"
g settle --token "$T"
r2=$RC
o2="$OUT"
cp "$FG/journal.jsonl" "$TMP/j04h"
g settle --token "$T"
[ "$r1" -eq 0 ] && [ "$r2" -eq 0 ] && grep -qF "guard: settled $T" <<<"$o2" && [ "$(grep -c "\"kind\":\"settle\".*\"token\":\"$T\"" "$TMP/j04h")" -eq 1 ] && [ "$RC" -eq 0 ] && cmp -s "$TMP/j04h" "$FG/journal.jsonl"
check "04h settle from the command line marks an admitted agent finished, and a repeat adds no line" $?
fixture
write_toml "$FX/tools/prism/guard.toml" session.spawns=2
g admit --session s1 --role planner && g admit --session s1 --role developer
g admit --session s1 --role judge
[ "$RC" -eq 3 ] && grep -qF 'guard_session_spawns' <<<"$OUT"
check "04e the session's agent count is a hard cap" $?
fixture
A="$FX"
write_toml "$A/tools/prism/guard.toml" day.spawns=3
g admit --session a1 --role planner && g admit --session a2 --role planner
AG="$FG"
fixture
FG="$AG"
write_toml "$FX/tools/prism/guard.toml" day.spawns=3
g admit --session b1 --role planner
r1=$RC
g admit --session b1 --role planner
[ "$r1" -eq 0 ] && [ "$RC" -eq 3 ] && grep -qF 'guard_day_spawns' <<<"$OUT"
check "04f the day cap is host-wide: two checkouts on one journal share it" $?
fixture
g admit --session s1 --role developer
sed -i 's/"at":[0-9.]*,"checkout"/"at":1,"checkout"/' "$FG/journal.jsonl"
g admit --session s1 --role planner
[ "$RC" -eq 3 ] && grep -qF 'chain breaks' <<<"$OUT"
check "04g an edited journal cannot buy back a session's wall time: the chain breaks" $?

# --- 05 the chain and reconciliation --------------------------------------------------
fixture
g admit --session s1 --role planner && g admit --session s1 --role reviewer
g verify
[ "$RC" -eq 0 ] && grep -qF 'chain intact' <<<"$OUT"
check "05a a journal the guard wrote verifies" $?
cp "$FG/journal.jsonl" "$TMP/j"
sed -i 's/"role":"planner"/"role":"judge"/' "$FG/journal.jsonl"
g verify
r1=$RC
cp "$TMP/j" "$FG/journal.jsonl"
sed -i '1d' "$FG/journal.jsonl"
g verify
r2=$RC
cp "$TMP/j" "$FG/journal.jsonl"
printf '{"cut' >>"$FG/journal.jsonl"
g admit --session s1 --role planner
[ "$r1" -eq 3 ] && [ "$r2" -eq 3 ] && [ "$RC" -eq 3 ] && grep -qF 'guard_host_tampered' <<<"$OUT"
check "05b an edited, a truncated or a cut-short journal latches tampered" $?
fixture
mkdir -p "$FX/.prism/sessions/old-1" "$FX/.prism/sessions/old-2"
g admit --session new-1 --role planner
[ "$RC" -eq 0 ] && grep -qF '"sessions":["old-1","old-2"]' "$FG/journal.jsonl"
check "05c a first run beside sessions older than the journal records them as the baseline, and does not latch" $?
aware_session "$FX" new-1 "$FG"
rm "$FG/journal.jsonl"
g admit --session new-2 --role planner
[ "$RC" -eq 3 ] && grep -qF 'the journal is missing' <<<"$OUT"
check "05d once a guard-aware session exists, a missing journal latches tampered" $?
fixture
A="$FX"
AG="$FG"
fixture
B="$FX"
FG="$AG"
aware_session "$B" b-1 "$AG"
g verify
rb=$RC
FX="$A"
g verify
[ "$rb" -eq 3 ] && [ "$RC" -eq 0 ]
check "05e reconciliation is per checkout: another copy's unregistered session does not trip this one" $?
aware_session "$A" a-9 "$TMP/another-journal"
g verify
[ "$RC" -eq 0 ]
check "05f a session another journal registered is not this one's to reconcile" $?

# --- 06 the halt latch and the kill switch ---------------------------------------------
fixture
A="$FX"
AG="$FG"
g halt
g admit --session s1 --role planner
ra=$RC
fixture
B="$FX"
FG="$AG"
g admit --session s2 --role planner
[ "$ra" -eq 3 ] && [ "$RC" -eq 0 ]
check "06a halt refuses every new agent in its checkout and leaves another copy alone" $?
g halt --host
g admit --session s2 --role planner
[ "$RC" -eq 3 ] && [ -e "$AG/halt" ] && grep -qF 'halted: host-wide' <<<"$OUT"
check "06b halt --host refuses in every copy, and leaves the halt file" $?
rm -f "$AG/halt"
g admit --session s2 --role planner
[ "$RC" -eq 3 ] && grep -qF 'halted: host-wide' <<<"$OUT"
check "06c deleting the halt file resumes nothing: the latch is in the journal" $?
fixture
mkdir -p "$FG" && : >"$FG/halt"
g admit --session s1 --role planner
[ "$RC" -eq 3 ] && grep -qF 'is present' <<<"$OUT"
check "06d touch <guard dir>/halt from any shell, with no runner, refuses new agents" $?
fixture
cp "$RUNNER_SRC" "$FX/tools/prism/agent-run.py"
setsid sleep 300 </dev/null >/dev/null 2>&1 &
S1=$!
SLEEPERS+=("$S1")
setsid sleep 300 </dev/null >/dev/null 2>&1 &
S2=$!
SLEEPERS+=("$S2")
sleep 0.3
T="$(env -i PATH=/usr/bin:/bin HOME="$TMP/home" PRISM_GUARD_DIR="$FG" "$PY" -I -B -S "$FX/tools/prism/guard.py" admit --session s1 --role developer --checkout "$FX" 2>&1)"
env -i PATH=/usr/bin:/bin PRISM_GUARD_DIR="$FG" "$PY" -I -B -S - "$FX/tools/prism/guard.py" "$FX" "$T" "$S1" <<'PYEOF'
import importlib.util, sys
spec = importlib.util.spec_from_file_location("g", sys.argv[1])
g = importlib.util.module_from_spec(spec)
sys.modules["g"] = g
spec.loader.exec_module(g)
pid = int(sys.argv[4])
data = open(f"/proc/{pid}/stat", "rb").read()
ticks = int(data[data.rindex(b")") + 2 :].split()[19])
boot = open("/proc/sys/kernel/random/boot_id").read().strip()
g.Guard.here(g.Path(sys.argv[2])).started(sys.argv[3], {"pid": pid, "start_ticks": ticks, "boot_id": boot})
PYEOF
ar halt
sleep 0.5
[ "$RC" -eq 0 ] && grep -qF '1 process group(s) the runner started were stopped' <<<"$OUT" && ! kill -0 "$S1" 2>/dev/null
check "06e agent-run halt stops the live process group the journal names" $?
kill -0 "$S2" 2>/dev/null
check "06f a process the runner did not start is never signalled" $?
setsid sleep 300 </dev/null >/dev/null 2>&1 &
S3=$!
SLEEPERS+=("$S3")
sleep 0.3
sed -i "s/\"pid\":$S1,/\"pid\":$S3,/" "$FG/journal.jsonl"
ar halt
sleep 0.3
kill -0 "$S3" 2>/dev/null
check "06g a recycled pid, whose start time differs, is left alone" $?

# --- 07 resume needs the human's signature --------------------------------------------
ssh-keygen -q -t ed25519 -f "$TMP/keys/human" -N '' -C prism-approval
ssh-keygen -q -t ed25519 -f "$TMP/keys/other" -N '' -C other
fixture
cp "$RUNNER_SRC" "$FX/tools/prism/agent-run.py"
printf 'prism-approver namespaces="prism-approval" %s\n' "$(cut -d' ' -f1,2 "$TMP/keys/human.pub")" >"$FX/tools/prism/approvers"
up approvers
REQ="$FX/.prism/guard-resume.txt"
sign() { rm -f -- "$REQ.sig"; ssh-keygen -q -Y sign -f "$TMP/keys/$1" -n "$2" "$REQ" >/dev/null 2>&1; }
ar halt
ar resume
[ "$RC" -eq 3 ] && grep -qF "needs the human's signature" <<<"$OUT" && [ -s "$REQ" ]
check "07a resume with no signature is refused, and leaves the request to sign" $?
sign human not-prism
ar resume
r1=$RC
sign other prism-approval
ar resume
r2=$RC
g verify
[ "$r1" -eq 3 ] && [ "$r2" -eq 3 ] && [ "$RC" -eq 3 ]
check "07b a signature in another namespace, or by a key the upstream approvers lack, is refused" $?
sign human prism-approval
cp "$REQ" "$TMP/old-req"
cp "$REQ.sig" "$TMP/old-req.sig"
ar resume
r1=$RC
g verify
[ "$r1" -eq 0 ] && [ "$RC" -eq 0 ] && journal_has '"kind":"resume"' && journal_has '"signer":"SHA256:'
check "07c the human's signature clears the latch, and the journal names the signer" $?
ar halt
cp "$TMP/old-req" "$REQ"
cp "$TMP/old-req.sig" "$REQ.sig"
ar resume
r1=$RC
g verify
[ "$r1" -eq 3 ] && [ "$RC" -eq 3 ]
check "07d an old signature cannot clear a later halt" $?
fixture
cp "$RUNNER_SRC" "$FX/tools/prism/agent-run.py"
printf 'prism-approver namespaces="prism-approval" %s\n' "$(cut -d' ' -f1,2 "$TMP/keys/human.pub")" >"$FX/tools/prism/approvers"
up approvers
REQ="$FX/.prism/guard-resume.txt"
g admit --session s1 --role planner
aware_session "$FX" s1 "$FG"
sed -i '2s/"seam":true/"seam":false/' "$FG/journal.jsonl"
ar resume
sign human prism-approval
ar resume
r1=$RC
g admit --session s2 --role planner
[ "$r1" -eq 0 ] && [ "$RC" -eq 0 ] && ls "$FG"/journal-*.broken >/dev/null 2>&1
check "07e after a tamper trip, the signed resume keeps the broken journal aside and starts a new chain" $?
fixture
cp "$RUNNER_SRC" "$FX/tools/prism/agent-run.py"
printf 'prism-approver namespaces="prism-approval" %s\n' "$(cut -d' ' -f1,2 "$TMP/keys/human.pub")" >"$FX/tools/prism/approvers"
up approvers
A="$FX"
AG="$FG"
REQ="$A/.prism/guard-resume.txt"
fixture
B="$FX"
FG="$AG"
g admit --session b1 --role planner
aware_session "$B" b1 "$AG"
FX="$A"
g admit --session a1 --role planner
aware_session "$A" a1 "$AG"
sed -i '2s/"seam":true/"seam":false/' "$AG/journal.jsonl"
FX="$B"
g admit --session b1 --role developer
rb=$RC
FX="$A"
ar resume
sign human prism-approval
ar resume
ra=$RC
FX="$B"
g admit --session b1 --role developer
[ "$rb" -eq 3 ] && [ "$ra" -eq 0 ] && [ "$RC" -eq 0 ] && journal_has "\"by\":\"resume\",\"checkout\":\"$B\""
check "07f one signed resume after a broken journal re-baselines every copy the old chain named, so another checkout's guard-aware session is admitted again" $?

# --- 08 landing, artifacts and drift ---------------------------------------------------
fixture
BASE="$(git -C "$FX" rev-parse HEAD)"
mkdir -p "$FX/src" "$FX/.github"
printf '1\n2\n3\n' >"$FX/src/x.py"
printf 'y\n' >"$FX/src/y.py"
git -C "$FX" add -A && git -C "$FX" commit -qm two
g land-check --base "$BASE" --head HEAD
r1=$RC
write_toml "$FX/tools/prism/guard.toml" landing.files=1 landing.added_lines=3
g land-check --base "$BASE" --head HEAD
[ "$r1" -eq 0 ] && [ "$RC" -eq 3 ] && grep -qF '2 files, above the landing limit of 1' <<<"$OUT" && grep -qF '4 added lines, above the landing limit of 3' <<<"$OUT"
check "08a an autonomous landing past the file or line limits is refused" $?
git -C "$FX" checkout -q tools/prism/guard.toml
B2="$(git -C "$FX" rev-parse HEAD)"
printf 'on: push\n' >"$FX/.github/w.yml"
git -C "$FX" rm -q a.txt
git -C "$FX" add -A && git -C "$FX" commit -qm protected
write_toml "$FX/tools/prism/guard.toml" landing.removed_files=0.5
g land-check --base "$B2" --head HEAD
[ "$RC" -eq 3 ] && grep -qF '.github/w.yml is protected' <<<"$OUT" && grep -qF '1 removed files' <<<"$OUT"
check "08b a landing that touches a protected path, or removes files past the limit, is refused" $?
git -C "$FX" checkout -q tools/prism/guard.toml
g artifacts src/a.py tools/prism/guard.py docs/b.md
r1=$RC
o1="$OUT"
g artifacts src/a.py docs/b.md
[ "$r1" -eq 3 ] && grep -qF 'tools/prism/guard.py is protected' <<<"$o1" && [ "$RC" -eq 0 ]
check "08c approve --auto's list check: a protected path is refused, a plain list passes" $?
fixture
git -C "$FX" rm -q --cached tools/prism/guard.py tools/prism/guard.toml
git -C "$FX" commit -qm 'no guard files upstream'
git -C "$FX" push -q -f origin master
printf '# local\n' >>"$FX/tools/prism/guard.toml"
g drift --remote origin --branch master
r1=$RC
git -C "$FX" add -A && git -C "$FX" commit -qm 'the guard files' && git -C "$FX" push -q origin master
g drift --remote origin --branch master
r2=$RC
printf '# drifted\n' >>"$FX/tools/prism/guard.py"
g drift --remote origin --branch master
[ "$r1" -eq 0 ] && [ "$r2" -eq 0 ] && [ "$RC" -eq 3 ] && grep -qF 'tools/prism/guard.py differs from the upstream copy' <<<"$OUT"
check "08d with no upstream guard files nothing is drift; once pushed, a worktree edit is" $?
forged_ref_refused() { # the --auto trust check refuses a tracking ref git update-ref forged
  git -C "$FX" checkout -q -b forged-12f
  printf '# forged\n' >>"$FX/tools/prism/guard.py"
  git -C "$FX" commit -qam forged
  git -C "$FX" update-ref refs/remotes/origin/master forged-12f
  g auto-check --remote origin --branch master --check-remote
  [ "$RC" -eq 3 ] && grep -qF "the upstream is not verified (the tracking ref is not the remote's tip" <<<"$OUT"
}
fixture
g auto-check --remote origin --branch master
r1=$RC
o1="$OUT"
g auto-check --remote origin --branch master --check-remote
r2=$RC
printf '# local\n' >>"$FX/tools/prism/guard.py"
g auto-check --remote origin --branch master --check-remote
r3=$RC
o3="$OUT"
git -C "$FX" checkout -q tools/prism/guard.py
forged_ref_refused
[ "$r1" -eq 3 ] && grep -qF 'the upstream is not verified' <<<"$o1" && [ "$r2" -eq 0 ] && [ "$r3" -eq 3 ] && grep -qF 'guard drift: tools/prism/guard.py differ from refs/remotes/origin/master at' <<<"$o3"
check "08e the --auto trust check needs an upstream git ls-remote just verified: unchecked or forged it refuses, verified it compares drift with that tip" $?

# --- 09 the autonomous run ------------------------------------------------------------
fixture
write_toml "$FX/tools/prism/guard.toml" run.items=2
up 'two items'
g auto --session i1 --remote origin --branch master --check-remote && g auto --session i2 --remote origin --branch master --check-remote
g auto --session i3 --remote origin --branch master --check-remote
r1=$RC
o1="$OUT"
printf 'b\n' >>"$FX/a.txt"
up 'the human pushed'
g auto --session i3 --remote origin --branch master --check-remote
[ "$r1" -eq 3 ] && grep -qF 'guard_run_items' <<<"$o1" && [ "$RC" -eq 0 ]
check "09a a run's item cap is hard, and the human's push starts a new run" $?
write_toml "$FX/tools/prism/guard.toml" run.commits_ahead=1
git -C "$FX" commit -q --allow-empty -m 'one ahead'
g auto --session i4 --remote origin --branch master --check-remote
r1=$RC
git -C "$FX" commit -q --allow-empty -m 'two ahead'
g auto --session i4 --remote origin --branch master --check-remote
[ "$r1" -eq 0 ] && [ "$RC" -eq 3 ] && grep -qF 'commits_ahead is 1, and this would make it 2 (guard_run_commits_ahead)' <<<"$OUT"
check "09b the guard counts the commits ahead of the verified tip itself, and refuses a run past the cap" $?
unverified_count_refused() { # with no ls-remote check, the count is unknown, and unknown refuses
  g auto --session u1 --remote origin --branch master
  [ "$RC" -eq 3 ] && grep -qF 'would make it unknown, as the upstream is not verified (guard_run_commits_ahead)' <<<"$OUT"
}
unverified_count_refused
check "09d a commits-ahead count against an unverified upstream refuses, never reads as none ahead" $?
cat >"$FX/tools/prism/guard.toml" <<'EOF'
schema = 1
[session]
usd = 1.0
spawns = 40
wall_hours = 12.0
[run]
usd = 1.0
items = 8
commits_ahead = 24
wall_hours = 48.0
[day]
usd = 1.0
spawns = 150
[assume_usd]
planner = 10.0
developer = 50.0
reviewer = 10.0
judge = 5.0
EOF
g admit --session i3 --role developer
r1=$RC
g admit --session i3 --role judge
[ "$r1" -eq 0 ] && [ "$RC" -eq 0 ]
check "09c an autonomous run enforces no dollar cap even when schema-1 guard.toml carries small usd limits" $?
fixture
OUT="$(env -i PATH=/usr/bin:/bin HOME="$TMP/home" LANG=C.UTF-8 PRISM_GUARD_DIR="$FG" "$PY" -I -B -S - "$FX/tools/prism/guard.py" "$FX" "$(git -C "$FX" rev-parse HEAD)" 2>&1 <<'PY'
import importlib.util, sys
spec = importlib.util.spec_from_file_location("g", sys.argv[1])
g = importlib.util.module_from_spec(spec)
sys.modules["g"] = g
spec.loader.exec_module(g)
guard = g.Guard.here(g.Path(sys.argv[2]))
pol = g.load_policy(guard.checkout, None, None, check_remote=False, directory=guard.directory)
# r1's --auto approval as auto() records it, dated an hour more than the run's wall hours ago.
with g.locked(guard.directory):
    v = g.read_view(guard.directory)
    guard.baseline(v)
    g.append(guard.directory, v, {"kind": "auto", "checkout": guard.ck, "session": "r1", "upstream": sys.argv[3], "at": g.now() - (pol.limits["run_wall_hours"] + 1) * 3600})
PY
)"
r0=$?
g admit --session r1 --role developer
r1=$RC
o1="$OUT"
g admit --session r2 --role developer
[ "$r0" -eq 0 ] && [ "$r1" -eq 3 ] && grep -qF 'guard_run_wall_hours' <<<"$o1" && [ "$RC" -eq 0 ]
check "09e an item's agents are held to their run's wall hours at admit, and a session outside the run is admitted" $?
latest_approval_decides() { # no record is no, an auto yes, a later human no, a second auto yes again; another session's or checkout's human changes nothing
  OUT="$(env -i PATH=/usr/bin:/bin HOME="$TMP/home" LANG=C.UTF-8 PRISM_GUARD_DIR="$FG" "$PY" -I -B -S - "$FX/tools/prism/guard.py" "$FX" 2>&1 <<'PY'
import importlib.util, sys
spec = importlib.util.spec_from_file_location("g", sys.argv[1])
g = importlib.util.module_from_spec(spec)
sys.modules["g"] = g
spec.loader.exec_module(g)
guard = g.Guard.here(g.Path(sys.argv[2]))
seen = []
def note():
    seen.append(g.auto_stands(guard.view(), guard.ck, "o1"))
def add(kind, ck=guard.ck, sid="o1"):
    with g.locked(guard.directory):
        v = g.read_view(guard.directory)
        g.append(guard.directory, v, {"kind": kind, "checkout": ck, "session": sid})
note()
add("auto")
note()
add("human", sid="o2")
add("human", ck=guard.ck + "-other")
note()
add("human")
note()
add("auto")
note()
print(seen)
PY
  )"
  [ "$?" -eq 0 ] && [ "$OUT" = "[False, True, True, False, True]" ]
}
human_approves() { # human_approves <session>: Guard.human in the fixture, on its guard dir; sets OUT (True when it wrote the record) and RC
  OUT="$(env -i PATH=/usr/bin:/bin HOME="$TMP/home" LANG=C.UTF-8 PRISM_GUARD_DIR="$FG" "$PY" -I -B -S - "$FX/tools/prism/guard.py" "$FX" "$1" 2>&1 <<'PY'
import importlib.util, sys
spec = importlib.util.spec_from_file_location("g", sys.argv[1])
g = importlib.util.module_from_spec(spec)
sys.modules["g"] = g
spec.loader.exec_module(g)
print(g.Guard.here(g.Path(sys.argv[2])).human(sys.argv[3]))
PY
  )"
  RC=$?
}
human_recorded_once() { # one human record after an --auto approval, none for a session never approved with --auto, none for a second call
  g auto --session h1 --remote origin --branch master --check-remote
  [ "$RC" -eq 0 ] || return 1
  cp "$FG/journal.jsonl" "$TMP/j09g"
  human_approves h0
  [ "$RC" -eq 0 ] && [ "$OUT" = False ] && cmp -s "$TMP/j09g" "$FG/journal.jsonl" || return 1
  human_approves h1
  [ "$RC" -eq 0 ] && [ "$OUT" = True ] && [ "$(($(wc -l <"$TMP/j09g") + 1))" -eq "$(wc -l <"$FG/journal.jsonl")" ] && [ "$(grep -c "\"checkout\":\"$FX\",.*\"kind\":\"human\",.*\"session\":\"h1\"}\$" "$FG/journal.jsonl")" -eq 1 ] || return 1
  cp "$FG/journal.jsonl" "$TMP/j09g"
  human_approves h1
  [ "$RC" -eq 0 ] && [ "$OUT" = False ] && cmp -s "$TMP/j09g" "$FG/journal.jsonl"
}
broken_chain_not_extended() { # no journal is made where none is, and a chain that is cut short after an --auto approval gets no line
  human_approves j1
  [ "$RC" -eq 0 ] && [ "$OUT" = False ] && [ ! -e "$FG/journal.jsonl" ] || return 1
  g auto --session j1 --remote origin --branch master --check-remote
  [ "$RC" -eq 0 ] || return 1
  printf '{"cut' >>"$FG/journal.jsonl"
  cp "$FG/journal.jsonl" "$TMP/j09j"
  human_approves j1
  [ "$RC" -eq 0 ] && [ "$OUT" = False ] && cmp -s "$TMP/j09j" "$FG/journal.jsonl"
}
fixture
latest_approval_decides
check "09f the journal's latest approval record for a checkout's session decides whether its --auto approval stands, in journal order" $?
fixture
human_recorded_once
check "09g Guard.human records the human's approval once over an --auto approval that stands, and adds no line for a session never approved with --auto or for a second call" $?
fixture
write_toml "$FX/tools/prism/guard.toml" run.items=2
up 'two items'
g auto --session i1 --remote origin --branch master --check-remote
r1=$RC
human_approves i1
o2="$OUT"
g verify
r3=$RC
o3="$OUT"
g auto --session i2 --remote origin --branch master --check-remote
r4=$RC
g auto --session i3 --remote origin --branch master --check-remote
[ "$r1" -eq 0 ] && [ "$o2" = True ] && [ "$r3" -eq 0 ] && grep -qF 'chain intact' <<<"$o3" && [ "$r4" -eq 0 ] && [ "$RC" -eq 3 ] && grep -qF 'guard_run_items' <<<"$OUT"
check "09h a journal that holds a human record verifies, and its session still counts as an item of its run: the item cap refuses the same third item" $?
fixture
g admit --session s1 --role planner
r1=$RC
OUT="$(env -i PATH=/usr/bin:/bin HOME="$TMP/home" LANG=C.UTF-8 PRISM_GUARD_DIR="$FG" "$PY" -I -B -S - "$FX/tools/prism/guard.py" "$FX" 2>&1 <<'PY'
import importlib.util, sys
spec = importlib.util.spec_from_file_location("g", sys.argv[1])
g = importlib.util.module_from_spec(spec)
sys.modules["g"] = g
spec.loader.exec_module(g)
guard = g.Guard.here(g.Path(sys.argv[2]))
# A line another copy's newer guard.py wrote, of a kind this reader has no branch for.
with g.locked(guard.directory):
    v = g.read_view(guard.directory)
    g.append(guard.directory, v, {"kind": "a-kind-of-a-later-guard", "checkout": guard.ck, "session": "s1", "word": "x"})
view = guard.view()
print(view.problem, len(view.entries), view.entries[-1]["kind"])
PY
)"
r2=$?
o2="$OUT"
g admit --session s1 --role planner
r3=$RC
g verify
r4=$RC
o4="$OUT"
# The same for a human record and a guard.py with no branch for one, as an older copy's.
g auto --session s1 --remote origin --branch master --check-remote
r5=$RC
human_approves s1
o6="$OUT"
mutant $'    elif kind == "human":\n        view.humans.append(dict(e))\n' ''
r7=$?
g verify
r8=$RC
o8="$OUT"
g admit --session s1 --role planner
[ "$r1" -eq 0 ] && [ "$r2" -eq 0 ] && [ "$o2" = "None 4 a-kind-of-a-later-guard" ] && [ "$r3" -eq 0 ] && [ "$r4" -eq 0 ] && grep -qF 'chain intact' <<<"$o4" && [ "$r5" -eq 0 ] && [ "$o6" = True ] && [ "$r7" -eq 0 ] && [ "$r8" -eq 0 ] && grep -qF 'chain intact' <<<"$o8" && [ "$RC" -eq 0 ]
check "09i a record of a kind the reader does not know leaves the journal verified and its chain open to the next admission, and so does a human record for a guard.py with no branch for it, as an older copy's" $?
fixture
broken_chain_not_extended
check "09j Guard.human makes no journal where none is, and never extends a chain that is cut short" $?

# --- 10 where the journal lives -------------------------------------------------------
OUT="$(env -i PATH=/usr/bin:/bin HOME="$TMP/elsewhere" XDG_STATE_HOME="$TMP/elsewhere" "$PY" -I -B -S - "$GUARD_SRC" <<'PYEOF'
import importlib.util, sys
spec = importlib.util.spec_from_file_location("g", sys.argv[1])
g = importlib.util.module_from_spec(spec)
sys.modules["g"] = g
spec.loader.exec_module(g)
print(g.guard_dir()[0], g.guard_dir()[1])
PYEOF
)"
[ "$OUT" = "$REAL_DIR False" ]
check "10a the journal's home comes from the passwd entry, not \$HOME or XDG_STATE_HOME" $?
fixture
g register --session s1
[ "$RC" -eq 0 ] && [ "$(field seam)" = "$FG" ] && [ "$(field journal)" = "$FG" ] && journal_has '"seam":true'
check "10b a session registered under PRISM_GUARD_DIR says so in its block and in the journal" $?

# --- 11 the real journal --------------------------------------------------------------
[ "$(real_sum)" = "$REAL_BEFORE" ]
check "11a the real journal under the passwd home is exactly as it was before the run" $?
fixture
g status --remote origin --branch master
[ "$RC" -eq 0 ] && grep -qF 'session caps: 40 agents, 12 h' <<<"$OUT" && ! grep -qF '$' <<<"$OUT" && grep -q '^lxd: ' <<<"$OUT" && grep -q '^passwordless sudo: ' <<<"$OUT" && grep -qF 'moved by PRISM_GUARD_DIR' <<<"$OUT"
check "11b status prints the caps, the seam and the host's posture" $?

# --- 12 sabotage: each control above, on a guard.py with its rule removed ---------------
sabotage "12a sabotage: no min, so a worktree raise passes the ceiling" 'value, source = min(candidates, key=lambda c: c[0])' 'value, source = max(candidates, key=lambda c: c[0])' policy_raise_capped
settled_not_live() {
  OUT="$(env -i PATH=/usr/bin:/bin HOME="$TMP/home" LANG=C.UTF-8 PRISM_GUARD_DIR="$FG" "$PY" -I -B -S - "$FX/tools/prism/guard.py" "$FX" <<'PY'
import importlib.util, sys
spec = importlib.util.spec_from_file_location("g", sys.argv[1])
g = importlib.util.module_from_spec(spec)
sys.modules["g"] = g
spec.loader.exec_module(g)
guard = g.Guard.here(g.Path(sys.argv[2]))
pol = g.load_policy(guard.checkout, None, None, check_remote=False, directory=guard.directory)
tok = guard.admit(pol, "s1", "planner")
guard.started(tok, {"pid": 12345, "start_ticks": 1, "boot_id": "b"})
before = len(guard.live(guard.view(), False))
guard.settle(tok)
after = len(guard.live(guard.view(), False))
sys.exit(0 if before == 1 and after == 0 else 1)
PY
  )"
  [ "$?" -eq 0 ]
}
sabotage "12b sabotage: settle does not mark a spawn finished" 'spawn.settled = True' 'pass' settled_not_live
chain_holds() { g admit --session s1 --role planner && g admit --session s1 --role planner && sed -i 's/"role":"planner"/"role":"judge"/' "$FG/journal.jsonl" && g verify; [ "$RC" -eq 3 ]; }
sabotage "12c sabotage: the chain is not checked" 'or claimed != digest(prev, entry)' 'or False' chain_holds
file_halts() { mkdir -p "$FG" && : >"$FG/halt" && g admit --session s1 --role planner; [ "$RC" -eq 3 ]; }
sabotage "12d sabotage: the halt file is ignored" 'if (directory / HALT_NAME).exists():' 'if False:' file_halts
spawns_capped() { write_toml "$FX/tools/prism/guard.toml" session.spawns=1 && g admit --session s1 --role planner && g admit --session s1 --role planner; [ "$RC" -eq 3 ]; }
sabotage "12e sabotage: no agent-count cap" 'if len(mine) + 1 > lim["session_spawns"]:' 'if False:' spawns_capped
sabotage "12f sabotage: the --auto trust check takes an unverified tracking ref" 'if not policy.verified or not policy.upstream_sha:' 'if False:' forged_ref_refused
sabotage "12g sabotage: the commits-ahead count trusts an unverified tracking ref" 'if not (policy.verified and policy.upstream_sha):' 'if False:' unverified_count_refused
sabotage "12h sabotage: any --auto record counts, whatever came after it" 'return last["auto"] > last["human"]' 'return last["auto"] >= 0' latest_approval_decides
sabotage "12i sabotage: Guard.human writes its record whatever the journal holds" 'if view.problem is not None or not auto_stands(view, self.ck, sid):' 'if False:' human_recorded_once
sabotage "12j sabotage: Guard.human extends a broken chain" 'if view.problem is not None or not auto_stands(view, self.ck, sid):' 'if not auto_stands(view, self.ck, sid):' broken_chain_not_extended

# --- 13 findings from ROADMAP 2.02's review, fixed by hand -----------------------------
gpy() { # gpy <args...> <<'PY': python with the fixture's guard.py loaded as g, on the fixture's guard dir; sets OUT, RC
  OUT="$(env -i PATH=/usr/bin:/bin HOME="$TMP/home" LANG=C.UTF-8 PRISM_GUARD_DIR="$FG" "$PY" -I -B -S - "$FX/tools/prism/guard.py" "$@" 2>&1)"
  RC=$?
}
fixture
OUT="$(env -i PATH=/usr/bin:/bin HOME="$TMP/home" LANG=C.UTF-8 PRISM_GUARD_DIR="$FG" "$PY" -I -B -S "$FX/tools/prism/guard.py" admit --session s1 --role planner --checkout /var/empty/prism-not-under-tmp 2>&1 </dev/null)"
RC=$?
[ "$RC" -eq 1 ] && grep -qF 'only for a checkout under /tmp/' <<<"$OUT" && [ ! -e "$FG/journal.jsonl" ]
check "13a the seam moves the journal only for a checkout under /tmp: for any other it is a fault that admits nothing" $?
reader_waits() { # a poll that lands while another process is mid-append waits for the line, and reads no tamper
  g admit --session s1 --role planner || return 1
  rm -f "$TMP/half"
  env -i PATH=/usr/bin:/bin PRISM_GUARD_DIR="$FG" "$PY" -I -B -S - "$FX/tools/prism/guard.py" "$FG" "$TMP/half" <<'PY' &
import importlib.util, json, os, sys, time
spec = importlib.util.spec_from_file_location("g", sys.argv[1])
g = importlib.util.module_from_spec(spec)
sys.modules["g"] = g
spec.loader.exec_module(g)
d = g.Path(sys.argv[2])
with g.locked(d):
    view = g.read_view(d)
    rec = {"kind": "note", "seq": len(view.entries), "prev": view.head, "at": g.now()}
    rec["hash"] = g.digest(view.head, rec)
    line = (json.dumps(rec, sort_keys=True, separators=(",", ":")) + "\n").encode()
    fd = os.open(d / g.JOURNAL_NAME, os.O_WRONLY | os.O_APPEND)
    os.write(fd, line[:20])
    open(sys.argv[3], "w").write("half\n")
    time.sleep(1.5)
    os.write(fd, line[20:])
    os.close(fd)
PY
  local writer=$! i
  for i in $(seq 50); do [ -e "$TMP/half" ] && break; sleep 0.1; done
  g poll --session s1
  wait "$writer"
  [ "$RC" -eq 0 ] && grep -qF 'guard: OK' <<<"$OUT"
}
fixture
reader_waits
check "13b a poll that lands mid-append waits for the line under the shared lock, and latches no false tamper" $?
fixture
A="$FX"
fixture
B="$FX"
FX="$A"
gpy "$A" "$B" <<'PY'
import importlib.util, sys
spec = importlib.util.spec_from_file_location("g", sys.argv[1])
g = importlib.util.module_from_spec(spec)
sys.modules["g"] = g
spec.loader.exec_module(g)
a = g.Guard.here(g.Path(sys.argv[2]))
b = g.Guard.here(g.Path(sys.argv[3]))
a.halt(False, "test")
r1 = a.resume_request()
pol = g.load_policy(b.checkout, None, None, check_remote=False, directory=b.directory)
b.settle(b.admit(pol, "b1", "planner"))
r2 = a.resume_request()
a.halt(False, "again")
r3 = a.resume_request()
print("same" if r1 == r2 else "moved", "new" if r2 != r3 else "old")
PY
[ "$RC" -eq 0 ] && [ "$OUT" = "same new" ]
check "13c another copy's admits leave a pending resume request as it was, and a later halt changes it" $?
fixture
mkdir -p "$FG"
: >"$FG/journal.jsonl"
g admit --session s1 --role planner
r1=$RC
aware_session "$FX" s1 "$FG"
: >"$FG/journal.jsonl"
g admit --session s2 --role planner
[ "$r1" -eq 0 ] && [ "$RC" -eq 3 ] && grep -qF 'guard_host_tampered' <<<"$OUT"
check "13d an empty journal is an empty chain, not a break, and still latches once a guard-aware session exists" $?
fixture
gpy "$FX" <<'PY'
import importlib.util, sys
spec = importlib.util.spec_from_file_location("g", sys.argv[1])
g = importlib.util.module_from_spec(spec)
sys.modules["g"] = g
spec.loader.exec_module(g)
print(",".join(g.drift(g.Path(sys.argv[2]), "f" * 40)))
PY
[ "$RC" -eq 0 ] && [ "$OUT" = "tools/prism/guard.py,tools/prism/guard.toml" ]
check "13e drift fails closed: an upstream git cannot read counts as drift, never as no copy" $?
wall_from_launch() { # a session registered 13 h ago is past its wall hours until a supervisor launches it again
  gpy "$FX" <<'PY'
import importlib.util, sys
spec = importlib.util.spec_from_file_location("g", sys.argv[1])
g = importlib.util.module_from_spec(spec)
sys.modules["g"] = g
spec.loader.exec_module(g)
guard = g.Guard.here(g.Path(sys.argv[2]))
pol = g.load_policy(guard.checkout, None, None, check_remote=False, directory=guard.directory)
with g.locked(guard.directory):
    v = g.read_view(guard.directory)
    guard.baseline(v)
    g.append(guard.directory, v, {"kind": "session", "checkout": guard.ck, "session": "w1", "seam": True, "at": g.now() - 13 * 3600})
try:
    guard.admit(pol, "w1", "planner")
    print("admitted")
except g.Refusal as exc:
    print(exc.stop_reason)
with g.locked(guard.directory):
    v = g.read_view(guard.directory)
    g.append(guard.directory, v, {"kind": "supervisor", "checkout": guard.ck, "session": "w1", "pid": 1})
guard.admit(pol, "w1", "planner")
print("admitted")
PY
  [ "$RC" -eq 0 ] && [ "$OUT" = "$(printf 'guard_session_wall_hours\nadmitted')" ]
}
fixture
wall_from_launch
check "13f a session's wall hours run from its latest supervisor's launch, so the wait for approval never counts" $?
fixture
cp "$RUNNER_SRC" "$FX/tools/prism/agent-run.py"
printf 'prism-approver namespaces="prism-approval" %s\n' "$(cut -d' ' -f1,2 "$TMP/keys/human.pub")" >"$FX/tools/prism/approvers"
up approvers
REQ="$FX/.prism/guard-resume.txt"
ar halt
git -C "$FX" checkout -q -b forged-13g
printf 'prism-approver namespaces="prism-approval" %s\n' "$(cut -d' ' -f1,2 "$TMP/keys/other.pub")" >"$FX/tools/prism/approvers"
git -C "$FX" commit -qam 'an approvers file that names the Orchestrator key'
git -C "$FX" update-ref refs/remotes/origin/master forged-13g
git -C "$FX" checkout -q master
ar resume
sign other prism-approval
ar resume
r1=$RC
o1="$OUT"
g verify
[ "$r1" -eq 3 ] && grep -qF 'resume needs the upstream verified by git ls-remote' <<<"$o1" && [ "$RC" -eq 3 ]
check "13g resume refuses a tracking ref git update-ref forged to name another key in approvers, and the latch stays" $?
sabotage "13h sabotage: a poll reads the journal with no lock" 'with locked(self.directory, shared=True):' 'with contextlib.nullcontext():' reader_waits
sabotage "13i sabotage: wall hours from the session's first registration" 'since = self.since(view, sid)' 'since = view.sessions.get((self.ck, sid), at)' wall_from_launch

# --- verdict --------------------------------------------------------------------------
VERDICT=1
if [ "$N" -ne "$PLAN" ]; then
  echo "$SELF_NAME: FAILED - $N cases ran, the plan has $PLAN"
  exit 1
fi
if [ "$FAILED" -eq 0 ]; then
  echo "$SELF_NAME: OK - ${N}/${N} checks passed"
  exit 0
fi
echo "$SELF_NAME: FAILED - ${FAILED} of ${N} checks failed"
exit 1
