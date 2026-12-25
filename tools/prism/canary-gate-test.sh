#!/usr/bin/env bash
# tools/prism/canary-gate-test.sh - proves no host-run self-test runs the repo's own code
# (ADR-0026), and measures what each one opens (ADR-0027, ADR-0029).
#
# Run on demand: tools/prism/canary-gate-test.sh   (exit 0 = all cases pass). The runner
# also runs it with the other self-tests, from [[self_tests]] in tools/prism/agents.toml,
# and scoped, `--only NAME[,NAME...]`, to exactly the host self-tests a change under
# tools/prism/ selected by tools/prism/self-test-map.toml. A scoped run's last line names
# that set: `canary-gate-test: OK - N/N checks passed, only: NAME ...`.
# Needs make dev, git, make, tar, timeout, and whatever the self-tests it runs need. The
# audit self-test reaches the network, as it always does. No case skips.
#
# Why: agent-run.py runs the self-tests after a commit and before any human has reviewed
# it, and the developer wrote src/ and tests/. A self-test that runs that code on the host
# undoes the developer's sandbox, so it must say profile = "gate" in the table. A grep
# cannot show that: the one such case found so far, test-gate-test.sh's case 16, calls
# `stage "$ROOT"`, which no grep for a path finds. This watches instead.
#
# How: a throwaway clone of the worktree as it stands, with a marker-writing line in every
# package under src/ and in tests/. Every self-test the table runs on the host then runs in
# its own clone of that. A self-test that runs the repo's code fires the marker, which names
# it by walking the process tree. Whether a self-test passes in the clone does not matter
# here, because the planted lines can fail lint: it only has to reach its verdict, so a run
# that died early cannot look clean. They run side by side, at most --jobs N at once
# (CANARY_JOBS by default), the longest first by the runner's seeds, and one the runner
# shards runs as the same parts, each in its own clone, so this costs about what the
# slowest part costs (ADR-0041, ADR-0044).
#
# The read guard (ADR-0027): selection runs a self-test only when a change touches its
# covers, so a stale list would be silent, and a later innocent session would take the red.
# So an inotify watcher on each clone records what that self-test opens, and a tracked path
# outside its covers, its stage_reads and the runner's run-all paths fails here, as does a
# covers entry it never opens. inotify names no process, which is why each has its own
# clone. Their snapshots hash every tracked file, which would read as "opens everything", so
# in the clones those lines use stat instead: that trips their guard-i case, and only that,
# and they still reach a verdict. A fresh clone's first git status re-reads files, so the
# index is refreshed before any watcher starts (ADR-0027 M48).
#
# The map (ADR-0029): tools/prism/ is no run-all path, so each file there selects the host
# self-tests measured opening it, by tools/prism/self-test-map.toml. That file is checked
# both ways, a row that misses a reader and a row naming one that never opened the file,
# and on a mismatch the corrected rows are printed. Reads through git count too: each clone
# keeps every object loose, and every tools/prism/ blob gets an inode watch, so an open
# through any path to it, or a hard link made to it, is that file's read. Opening a pack
# counts as reading all of tools/prism/, since a pack cannot be told apart by blob.
#
# Safety by construction:
#   - the clone, its copy of .venv and every temp file live in a mktemp dir;
#   - the real worktree is only READ (the last case compares a snapshot);
#   - an EXIT trap removes the temp dir.
set -uo pipefail

SELF_NAME="canary-gate-test"
ONLY=""
ALLOW_FILE=""
PARTS_ARGS=()
GROUPS_ARG=""
# The nested runs go CANARY_JOBS at a time, or --jobs N, which the runner passes so that
# no more than its PEAK_TEST_BODIES self-test bodies run at once (ADR-0041). When given
# --allow-file F, canary re-reads F before each nested start so it can borrow freed
# top-level slots once the runner's queue empties (ADR-0063).
CANARY_JOBS=6
JOBS="$CANARY_JOBS"
while [ "$#" -gt 0 ]; do
  if [ "$1" = "--only" ] && [ "$#" -ge 2 ] && [ -n "$2" ] && [ -z "$ONLY" ]; then
    ONLY="$2"
  elif [ "$1" = "--jobs" ] && [ "$#" -ge 2 ] && [[ "$2" =~ ^[1-9][0-9]?$ ]]; then
    JOBS="$2"
  elif [ "$1" = "--allow-file" ] && [ "$#" -ge 2 ] && [ -n "$2" ] && [ -z "$ALLOW_FILE" ]; then
    ALLOW_FILE="$2"
  elif [ "$1" = "--parts" ] && [ "$#" -ge 2 ] && [ -n "$2" ]; then
    PARTS_ARGS+=("$2")
  elif [ "$1" = "--groups" ] && [ "$#" -ge 2 ] && [ -n "$2" ] && [ -z "$GROUPS_ARG" ]; then
    GROUPS_ARG="$2"
  else
    echo "$SELF_NAME: usage: canary-gate-test.sh [--only NAME[,NAME...]] [--jobs N] [--allow-file FILE] [--parts NAME=i[,j...]] [--groups G[,G...]]" >&2
    exit 2
  fi
  shift 2
done
unset MAKEFLAGS GNUMAKEFLAGS MFLAGS MAKEFILES MAKELEVEL MAKEOVERRIDES MAKECMDGOALS BASH_ENV ENV LD_PRELOAD
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(git -C "$HERE" rev-parse --show-toplevel 2>/dev/null || true)"
if [ -z "$ROOT" ]; then
  echo "$SELF_NAME: $HERE is not inside a git worktree" >&2
  exit 1
fi
TABLE="$HERE/agents.toml"
MAP="$HERE/self-test-map.toml"
PY="$ROOT/.venv/bin/python"
for t in git make tar timeout; do
  if ! command -v "$t" >/dev/null 2>&1; then
    echo "$SELF_NAME: $t not found on PATH" >&2
    exit 1
  fi
done
if [ ! -x "$PY" ]; then
  echo "$SELF_NAME: $PY not found - run make dev first" >&2
  exit 1
fi
for f in "$TABLE" "$MAP"; do
  if [ ! -f "$f" ]; then
    echo "$SELF_NAME: $f not found" >&2
    exit 1
  fi
done

# A run with no --only prints the full verdict, so it never takes --parts or --groups:
# they leave the dead checks out for the self-test they narrow (ADR-0063).
if [ -z "$ONLY" ] && { [ "${#PARTS_ARGS[@]}" -gt 0 ] || [ -n "$GROUPS_ARG" ]; }; then
  echo "$SELF_NAME: --parts and --groups need --only: a full run checks every part" >&2
  exit 2
fi
# Validate --only, --parts and --groups up front before cloning so bad flags exit 2 fast.
HOST_TESTS="$("$PY" -I -B - "$TABLE" "$ONLY" <<'PYEOF'
import sys, tomllib
tests = tomllib.load(open(sys.argv[1], "rb"))["self_tests"]
host = [t["name"] for t in tests if t.get("profile", "host") == "host" and t["name"] != "canary"]
only = [name for name in sys.argv[2].split(",") if name] if sys.argv[2] else host
if len(set(only)) != len(only) or any(name not in host for name in only):
    sys.exit(2)
print(" ".join(name for name in host if name in only))
PYEOF
)"
if [ "$?" -ne 0 ]; then
  echo "$SELF_NAME: --only takes host self-tests from the table, each once: $ONLY" >&2
  exit 2
fi
PARTS_INFO="$("$PY" -I -B - "$HERE/agent-run.py" "$HERE/agent-run-gate-test.sh" "$HOST_TESTS" "$GROUPS_ARG" "${PARTS_ARGS[@]+"${PARTS_ARGS[@]}"}" <<'PYEOF'
import ast, re, sys

runner, ar_script, host_str, groups_arg, *parts_args = sys.argv[1:]
hosts = host_str.split()
tree = ast.parse(open(runner, encoding="utf-8").read())
sharded = {}
for node in tree.body:
    if isinstance(node, ast.Assign) and isinstance(node.targets[0], ast.Name) and node.targets[0].id == "SELF_TEST_SHARDS":
        sharded = {k: v for k, v in ast.literal_eval(node.value).items() if isinstance(v, int) and v > 1}

parts_by_name = {}
for spec in parts_args:
    m = re.fullmatch(r"([a-z0-9-]+)=([1-9](?:,[1-9])*)", spec)
    if not m:
        sys.exit(2)
    name, raw = m.group(1), m.group(2)
    if name in parts_by_name or name not in sharded or name not in hosts:
        sys.exit(2)
    nums = [int(x) for x in raw.split(",")]
    if len(set(nums)) != len(nums) or any(not 1 <= p <= sharded[name] for p in nums):
        sys.exit(2)
    parts_by_name[name] = nums

if groups_arg:
    if "agent-run" not in hosts or "agent-run" in parts_by_name:
        sys.exit(2)
    gids = groups_arg.split(",")
    if any(not g for g in gids) or len(set(gids)) != len(gids):
        sys.exit(2)
    plan_m = re.search(r'^PLAN="([^"]*)"', open(ar_script, encoding="utf-8").read(), re.M)
    valid = {tok.split(":")[0] for tok in plan_m.group(1).split()} if plan_m else set()
    if any(g not in valid for g in gids):
        sys.exit(2)

ordered = [name for name in hosts if name in parts_by_name]
pmap = " ".join(f"{name}:{','.join(str(p) for p in parts_by_name[name])}" for name in ordered)
psummary = " ".join(f"{name}={','.join(str(p) for p in parts_by_name[name])}" for name in ordered)
partial = [name for name in ordered if len(parts_by_name[name]) < sharded[name]]
if groups_arg and "agent-run" not in partial:
    partial.append("agent-run")
print(pmap)
print(psummary)
print(" ".join(partial))
PYEOF
)"
if [ "$?" -ne 0 ]; then
  echo "$SELF_NAME: invalid --parts or --groups argument" >&2
  exit 2
fi
PARTS_MAP="$(sed -n '1p' <<<"$PARTS_INFO")"
PARTS_SUMMARY="$(sed -n '2p' <<<"$PARTS_INFO")"
PARTIAL_TESTS="$(sed -n '3p' <<<"$PARTS_INFO")"

TMP="$(mktemp -d "${TMPDIR:-/tmp}/canary.XXXXXX")" || exit 1
TMP="$(realpath "$TMP")"
REACHED_VERDICT=0
on_exit() {
  local rc=$? pids tries=0
  pids="$(jobs -rp)"
  if [ -n "$pids" ]; then
    # shellcheck disable=SC2086
    kill -TERM $pids 2>/dev/null || true
    while [ "$tries" -lt 30 ]; do
      pids="$(jobs -rp)"
      [ -z "$pids" ] && break
      sleep 0.1
      tries=$((tries + 1))
    done
    pids="$(jobs -rp)"
    # shellcheck disable=SC2086
    [ -n "$pids" ] && kill -KILL $pids 2>/dev/null || true
    # shellcheck disable=SC2086
    wait $pids 2>/dev/null || true
  fi
  if [ -d "$TMP" ]; then
    chmod -R u+rwx -- "$TMP" 2>/dev/null || true
    rm -rf -- "$TMP"
  fi
  if [ "$REACHED_VERDICT" != 1 ]; then
    echo "FAIL  completion: exited $rc before the verdict"
    [ "$rc" -ne 0 ] || exit 1
  fi
}
trap on_exit EXIT
trap 'exit 130' INT TERM HUP

snapshot() {
  git -C "$ROOT" --no-optional-locks status --porcelain --untracked-files=all --ignored 2>&1
  (cd "$ROOT" && git --no-optional-locks ls-files -z -c -o --exclude-standard | xargs -0 -r sha256sum 2>/dev/null)
}
# snapshot_diff <before> <after>: what differs between two snapshots, never file
# contents or hashes (ROADMAP Session 1.33), so case 04 names what changed (Session
# 1.48). "+ line" appeared, "- line" went away, "~ path: content changed" is a hash
# that differs. First 20 lines, then a count.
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
BEFORE="$(snapshot)"

N=0
FAILED=0
pass() {
  N=$((N + 1))
  printf 'PASS  %s\n' "$1"
}
fail() {
  N=$((N + 1))
  FAILED=$((FAILED + 1))
  printf 'FAIL  %s\n' "$1"
}
check() { if [ "$2" -eq 0 ]; then pass "$1"; else fail "$1"; fi; }

# --- the clone ----------------------------------------------------------------------
C="$TMP/$(basename "$ROOT")"
MARKER="$TMP/canary-marker"
: >"$MARKER"
git clone -q --no-hardlinks "$ROOT" "$C"
# The worktree as it stands, so a self-test not yet committed is watched too.
(cd "$ROOT" && git ls-files -z -c -o --exclude-standard | tar --null --ignore-failed-read -T - -cf - 2>/dev/null) | tar -xf - -C "$C"
(cd "$ROOT" && git ls-files -z --deleted | (cd "$C" && xargs -0 -r rm -f --))
cp -a "$ROOT/.venv" "$C/.venv"
if [ -d "$ROOT/tools/prism/graph-tool/node_modules" ]; then
  cp -a "$ROOT/tools/prism/graph-tool/node_modules" "$C/tools/prism/graph-tool/node_modules"
fi
"$PY" -I -B - "$C" "$MARKER" <<'PYEOF'
import glob, os, sys
clone, marker = sys.argv[1:3]
note = '''

def _canary_note(where: str) -> None:
    import contextlib
    import os
    import re
    from pathlib import Path

    who = "no self-test"
    pid = os.getpid()
    with contextlib.suppress(OSError, ValueError, IndexError):
        while pid > 1:
            raw = Path(f"/proc/{pid}/cmdline").read_bytes().replace(b"\\0", b" ")
            found = re.search(r"[a-z-]+-gate-test\\.sh", raw.decode("utf-8", "replace"))
            if found:
                who = found.group(0)
                break
            stat = Path(f"/proc/{pid}/stat").read_text(encoding="utf-8")
            pid = int(stat.rpartition(")")[2].split()[1])
    with contextlib.suppress(OSError), open(MARKER_PATH, "a", encoding="utf-8") as handle:
        handle.write(f"{who} ran {where}\\n")


_canary_note(__file__)
'''.replace("MARKER_PATH", repr(marker))
targets = glob.glob(clone + "/src/*/__init__.py")
for name in ("tests/conftest.py", "tests/test_canary_marker.py"):
    path = os.path.join(clone, name)
    if not os.path.exists(path):
        open(path, "w", encoding="utf-8").write('"""Canary."""\n')
    targets.append(path)
for path in targets:
    with open(path, "a", encoding="utf-8") as handle:
        handle.write(note)
with open(os.path.join(clone, "tests/test_canary_marker.py"), "a", encoding="utf-8") as handle:
    handle.write('\n\ndef test_canary() -> None:\n    _canary_note("a collected test")\n')
PYEOF
git -C "$C" add -A
git -C "$C" -c user.name=canary -c user.email=canary@example.invalid -c core.hooksPath=/dev/null commit -qm canary
git -C "$C" config core.hooksPath .githooks

# The table, as the runner reads it: one line per self-test that runs on the host.
cat >"$TMP/one.py" <<'PYEOF'
import contextlib, os, signal, subprocess, sys, time, tomllib
clone, name, log, tmp = sys.argv[1:5]
extra = sys.argv[5:]
home = os.environ["HOME"]
def expand(word):
    return os.path.join(home, word[2:]) if word.startswith("~/") else word
tests = tomllib.load(open(os.path.join(clone, "tools/prism/agents.toml"), "rb"))["self_tests"]
test = next(item for item in tests if item["name"] == name)
env = {"PATH": os.environ["PATH"], "HOME": home, "LANG": "C.UTF-8", "LC_ALL": "C.UTF-8", "TMPDIR": tmp}
env.update({key: expand(value) for key, value in test.get("env", {}).items()})
proc = None
def teardown():
    if proc is None:
        return
    with contextlib.suppress(ProcessLookupError, PermissionError):
        os.killpg(proc.pid, signal.SIGTERM)
    deadline = time.monotonic() + 2.0
    while proc.poll() is None and time.monotonic() < deadline:
        time.sleep(0.05)
    with contextlib.suppress(ProcessLookupError, PermissionError):
        os.killpg(proc.pid, signal.SIGKILL)
    with contextlib.suppress(OSError):
        proc.wait()
def on_sig(signum, _frame):
    teardown()
    sys.exit(128 + signum)
for sig in (signal.SIGTERM, signal.SIGINT, signal.SIGHUP):
    signal.signal(sig, on_sig)
with open(log, "wb") as out:
    proc = subprocess.Popen(
        [expand(word) for word in test["argv"]] + extra,
        cwd=clone, env=env, stdin=subprocess.DEVNULL,
        stdout=out, stderr=out, start_new_session=True,
    )
    try:
        code = proc.wait(timeout=test["timeout_s"])
    except subprocess.TimeoutExpired:
        teardown()
        code = 124
    finally:
        with contextlib.suppress(ProcessLookupError, PermissionError):
            os.killpg(proc.pid, signal.SIGKILL)
sys.exit(code)
PYEOF
marker_fired() { [ -s "$MARKER" ]; }
named_in_marker() { grep -qF -- "$1" "$MARKER"; }
reached_verdict() { # the last line is that self-test's own summary, pass or fail; a
  # shard's OK line names its part and groups after it (ADR-0041), and --groups prints
  # GROUPS <list> - N/N cases passed or FAILED (ADR-0063); case 07d holds this
  tail -n 1 "$1" | grep -E ': (OK - [0-9]+/[0-9]+ (cases|checks) passed(, shard [1-9]/[1-9]: .+)?|FAILED - [0-9]+ of [0-9]+ (cases|checks) failed|GROUPS [a-z0-9,]+ - [0-9]+/[0-9]+ cases passed|GROUPS [a-z0-9,]+ FAILED - [0-9]+ of [0-9]+ cases failed \(plan: .+; ran: .*\))$' >/dev/null
}
# Each nested self-test gets a short TMPDIR inside canary's own $TMP so removing $TMP
# removes them on exit or signal while keeping paths short for context-stats.
mkdir -p "$TMP/t"
# What one process opens under a clone: an inotify watcher, stopped by SIGTERM.
cat >"$TMP/watch.py" <<'PYEOF'
import collections, ctypes, json, os, select, signal, struct, sys
root, out, ready = sys.argv[1:4]
libc = ctypes.CDLL(None, use_errno=True)
IN_OPEN, IN_ATTRIB, IN_CREATE, IN_ISDIR, IN_Q_OVERFLOW = 0x20, 0x4, 0x100, 0x40000000, 0x4000
fd = libc.inotify_init1(os.O_NONBLOCK | os.O_CLOEXEC)
SKIP = {".git", ".venv", "node_modules", "__pycache__", ".ruff_cache", ".mypy_cache", ".codegraph", ".prism", ".pytest_cache"}
watches = {}
def add(path):
    wd = libc.inotify_add_watch(fd, os.fsencode(path), IN_OPEN | IN_CREATE)
    if wd >= 0:
        watches[wd] = path
for base, dirs, _ in os.walk(root):
    dirs[:] = [name for name in dirs if name not in SKIP]
    add(base)
# Reads through git (ADR-0029): an inode watch on each tools/prism/ blob, which every
# clone keeps loose, sees an open by any path to it and a hard link made to it.
import subprocess
listing = subprocess.run(["git", "-C", root, "ls-tree", "-r", "-z", "HEAD", "--", "tools/prism/"],
                         capture_output=True, check=True).stdout
blobs = collections.defaultdict(list)
for entry in listing.split(b"\0"):
    if entry:
        meta, path = entry.split(b"\t", 1)
        if meta.split()[1] == b"blob":
            blobs[meta.split()[2].decode()].append(path.decode("utf-8", "replace"))
blob_watches, unloose = {}, []
for oid, paths in blobs.items():
    wd = libc.inotify_add_watch(fd, os.fsencode(os.path.join(root, ".git", "objects", oid[:2], oid[2:])), IN_OPEN | IN_ATTRIB)
    if wd >= 0:
        blob_watches[wd] = paths
    else:
        unloose.extend(paths)
pack_wd = libc.inotify_add_watch(fd, os.fsencode(os.path.join(root, ".git", "objects", "pack")), IN_OPEN | IN_CREATE)
git_opens = collections.Counter()
pack_opens = [0]
opens = collections.Counter()
overflow = [0]
stop = [False]
signal.signal(signal.SIGTERM, lambda *_: stop.__setitem__(0, True))
open(ready, "w").close()
def drain():
    while True:
        try:
            buf = os.read(fd, 1 << 20)
        except BlockingIOError:
            return
        at = 0
        while at < len(buf):
            wd, mask, _cookie, size = struct.unpack_from("iIII", buf, at)
            name = buf[at + 16 : at + 16 + size].rstrip(b"\0").decode("utf-8", "replace")
            at += 16 + size
            if mask & IN_Q_OVERFLOW:
                overflow[0] += 1
            elif wd in blob_watches and mask & (IN_OPEN | IN_ATTRIB):
                git_opens.update(blob_watches[wd])
            elif wd == pack_wd and mask & IN_OPEN and not mask & IN_ISDIR and name.endswith(".pack"):
                pack_opens[0] += 1
            elif wd in watches:
                path = os.path.join(watches[wd], name)
                if mask & IN_OPEN and not mask & IN_ISDIR:
                    opens[os.path.relpath(path, root)] += 1
                elif mask & IN_CREATE and mask & IN_ISDIR and name not in SKIP:
                    add(path)
while not stop[0]:
    select.select([fd], [], [], 0.5)
    drain()
drain()
json.dump({"opens": opens, "git_opens": git_opens, "pack_opens": pack_opens[0], "unloose": unloose,
           "overflow": overflow[0]}, open(out, "w"), sort_keys=True)
PYEOF
# reads.py <clone> <reads> <name> <mode> [map]: what was opened, against the table (modes
# undeclared and dead) or the map (tools-undeclared and tools-dead). A tracked path under
# tools/prism/ is the map's, not covers', and the four files with no row decide nothing.
cat >"$TMP/reads.py" <<'PYEOF'
import ast, json, subprocess, sys, tomllib
clone, reads, name, mode = sys.argv[1:5]
map_path = sys.argv[5] if len(sys.argv) > 5 else f"{clone}/tools/prism/self-test-map.toml"
data = json.load(open(reads))
if data["overflow"]:
    print(f"the watcher lost events ({data['overflow']} overflows)")
    sys.exit(1)
if data.get("unloose"):
    print(f"not a loose object, so a read through git is unseen: {data['unloose'][0]}")
    sys.exit(1)
script = open(f"{clone}/tools/prism/agent-run.py", encoding="utf-8").read()
constants = {node.targets[0].id: node.value for node in ast.parse(script).body
             if isinstance(node, ast.Assign) and isinstance(node.targets[0], ast.Name)}
run_all = ast.literal_eval(constants["RUN_ALL_PATHS"])
mapped_dir = ast.literal_eval(constants["MAPPED_DIR"])
unmapped = ast.literal_eval(constants["UNMAPPED_FILES"])
test = next(item for item in tomllib.load(open(f"{clone}/tools/prism/agents.toml", "rb"))["self_tests"] if item["name"] == name)
tracked = set(subprocess.run(["git", "-C", clone, "ls-files"], capture_output=True, text=True, check=True).stdout.split("\n"))
opened = {path for path in data["opens"] if path in tracked} | set(data.get("git_opens", {}))
if data.get("pack_opens"):
    opened |= {path for path in tracked if path.startswith(mapped_dir)}
def matches(path, entry):
    if entry == "*":
        return True
    if entry.startswith("*."):
        return path.endswith(entry[1:])
    return path.startswith(entry) if entry.endswith("/") else path == entry
def exempt(path):
    return path.startswith(mapped_dir) or any(path == item or (item.endswith("/") and path.startswith(item)) for item in run_all)
rows = tomllib.load(open(map_path, "rb")).get("opens", {}) if mode.startswith("tools-") else {}
if mode == "undeclared":
    declared = [*test["covers"], *test.get("stage_reads", [])]
    bad = sorted(path for path in opened if not exempt(path) and not any(matches(path, entry) for entry in declared))
elif mode == "dead":
    bad = []
    # A copy may lack a path the template's covers name, as one with no ROADMAP does
    # (ADR-0043): it has nothing to open, and nothing there selects. In the template a
    # missing path is a stale entry. The branch is rule 8m's (ADR-0048).
    ids = tomllib.load(open(f"{clone}/tools/prism/project.toml", "rb"))
    template = str(ids.get("repo", "")) in str(ids.get("inherited_names", "")).split()
    for entry in test["covers"]:
        candidates = [path for path in tracked if path and matches(path, entry)]
        wildcard = entry == "*" or entry.startswith("*.")
        if (wildcard or not template) and not candidates:
            continue
        if not any(path in opened for path in candidates):
            bad.append(entry)
elif mode == "tools-undeclared":
    # A path its covers name selects it already, and its stage_reads select nothing
    # (ADR-0027), so neither needs a row.
    explained = [*test["covers"], *test.get("stage_reads", [])]
    bad = sorted(path for path in opened if path.startswith(mapped_dir) and path not in unmapped
                 and name not in rows.get(path, []) and not any(matches(path, entry) for entry in explained))
else:
    bad = sorted(path for path, names in rows.items() if name in names and path not in opened)
for item in bad[:20]:
    print(item)
sys.exit(1 if bad else 0)
PYEOF
# map.py <clone> <map> <reads dir> <full|scoped> <partial csv> <name>...: the map against
# every measured self-test. A row keeps its entries for a self-test that did not run, and
# for a partial (part- or group-scoped) self-test keeps existing entries so tools-dead is
# not checked on parts while tools-undeclared still fails (ADR-0063).
cat >"$TMP/map.py" <<'PYEOF'
import ast, json, os, subprocess, sys, tomllib
clone, map_path, reads_dir, scope, partial_csv, *ran = sys.argv[1:]
partial = {name for name in partial_csv.split(",") if name}
script = open(f"{clone}/tools/prism/agent-run.py", encoding="utf-8").read()
constants = {node.targets[0].id: node.value for node in ast.parse(script).body
             if isinstance(node, ast.Assign) and isinstance(node.targets[0], ast.Name)}
mapped_dir = ast.literal_eval(constants["MAPPED_DIR"])
unmapped = ast.literal_eval(constants["UNMAPPED_FILES"])
tests = tomllib.load(open(f"{clone}/tools/prism/agents.toml", "rb"))["self_tests"]
order = [t["name"] for t in tests if t.get("profile", "host") == "host" and t["name"] != "canary"]
explained = {t["name"]: [*t["covers"], *t.get("stage_reads", [])] for t in tests}
def matches(path, entry):
    if entry == "*":
        return True
    if entry.startswith("*."):
        return path.endswith(entry[1:])
    return path.startswith(entry) if entry.endswith("/") else path == entry
try:
    data = tomllib.load(open(map_path, "rb"))
except (OSError, tomllib.TOMLDecodeError) as exc:
    print(f"the map cannot be read: {exc}")
    sys.exit(1)
rows = data.get("opens")
problems = []
if set(data) != {"schema", "opens"} or data.get("schema") != 1 or not isinstance(rows, dict):
    print("the map is not a schema 1 map with an [opens] table")
    sys.exit(1)
tracked = {path for path in subprocess.run(["git", "-C", clone, "ls-files"], capture_output=True, text=True,
           check=True).stdout.split("\n") if path.startswith(mapped_dir)}
for path, names in sorted(rows.items()):
    if path in unmapped:
        problems.append(f"forbidden row: {path} decides or measures selection, so it has none")
    elif not isinstance(names, list) or any(n not in order for n in names) or names != sorted(set(names), key=order.index):
        problems.append(f"bad row: {path} must list host self-tests, each once, in table order")
if scope == "full":
    for path in sorted(tracked - set(unmapped) - set(rows)):
        problems.append(f"missing row: {path}")
    for path in sorted(set(rows) - tracked):
        problems.append(f"extra row: {path} is not a tracked file")
opened = {}
for name in ran:
    reads = json.load(open(os.path.join(reads_dir, f"{name}.reads")))
    seen = set(reads["opens"]) | set(reads.get("git_opens", {}))
    if reads.get("pack_opens"):
        seen |= tracked
    opened[name] = {path for path in seen if not any(matches(path, entry) for entry in explained[name])}
corrected = []
for path in sorted((tracked - set(unmapped)) | (set(rows) - set(unmapped))):
    old = rows.get(path, []) if isinstance(rows.get(path, []), list) else []
    want = [
        n for n in order
        if (n in opened and (path in opened[n] or (n in partial and n in old)))
        or (n not in opened and n in old)
    ]
    if path in rows and want != old:
        corrected.append(f'"{path}" = {json.dumps(want)}')
for line in problems:
    print(line)
if corrected:
    print("corrected rows, as measured:")
    for line in corrected:
        print(f"  {line}")
sys.exit(1 if problems or corrected else 0)
PYEOF
clone_for() { # clone_for <name>: its own clone of the planted one, hash lines made stat
  local dir="$TMP/clones/$1/$(basename "$ROOT")"
  mkdir -p "$TMP/clones/$1"
  git clone -q --no-hardlinks "$C" "$dir"
  git -C "$dir" config gc.auto 0
  # Inside $TMP, so a hard link works: $HOME and $TMPDIR can be separate filesystems.
  cp -al "$C/.venv" "$dir/.venv"
  if [ -d "$C/tools/prism/graph-tool/node_modules" ]; then
    cp -al "$C/tools/prism/graph-tool/node_modules" "$dir/tools/prism/graph-tool/node_modules"
  fi
  sed -i -E '/cd "\$ROOT".*ls-files.*sha256sum/s/xargs -0 -r sha256sum/xargs -0 -r stat -c "%n %s %Y"/' "$dir"/tools/prism/*-gate-test.sh
  git -C "$dir" add -A
  git -C "$dir" -c user.name=canary -c user.email=canary@example.invalid -c core.hooksPath=/dev/null commit -qm reads
  git -C "$dir" config core.hooksPath .githooks
  loose_objects "$dir"
}
loose_objects() { # loose_objects <clone>: every object loose, so a blob's file is the blob alone
  local pack spare
  # Beside its own clone, so no two clones' preparations share a file (ADR-0041).
  spare="$(dirname "$1")/unpack.pack"
  for pack in "$1"/.git/objects/pack/*.pack; do
    [ -e "$pack" ] || continue
    mv -- "$pack" "$spare"
    rm -f -- "${pack%.pack}".*
    git -C "$1" unpack-objects -q <"$spare"
    rm -f -- "$spare"
  done
  rm -f -- "$1"/.git/objects/pack/multi-pack-index*
}
settle_clones() { # settle_clones <name>...: so git's racy-entry recheck cannot read as a read
  local name dir
  sleep 2
  for name in "$@"; do
    dir="$TMP/clones/$name/$(basename "$ROOT")"
    git -C "$dir" update-index -q --refresh
    git -C "$dir" status --porcelain >/dev/null
  done
}
current_allow() { # current_allow: read --allow-file if set and valid, else $JOBS
  local v=""
  if [ -n "$ALLOW_FILE" ] && [ -r "$ALLOW_FILE" ]; then
    read -r v <"$ALLOW_FILE" 2>/dev/null || v=""
    if [[ "$v" =~ ^[1-9][0-9]*$ ]]; then
      echo "$v"
      return
    fi
  fi
  echo "$JOBS"
}
is_partial() { # is_partial <name>: 0 when <name> ran only a subset of parts or groups
  case " $PARTIAL_TESTS " in *" $1 "*) return 0 ;; *) return 1 ;; esac
}
parts_for() { # parts_for <name>: space-separated part indices selected for sharded <name>
  local spec k
  for spec in $PARTS_MAP; do
    if [ "${spec%%:*}" = "$1" ]; then
      printf '%s\n' "${spec##*:}" | tr ',' ' '
      return
    fi
  done
  k="$(shard_count "$1")"
  [ "$k" -gt 0 ] && seq -s ' ' 1 "$k"
}
watched_run() { # watched_run <name or name@k>: that self-test, or its part k, in its own clone, watched
  local dir="$TMP/clones/$1/$(basename "$ROOT")" w="" one_pid="" tries=0 extra=() subtmp
  trap '[ -n "${one_pid:-}" ] && kill -TERM "$one_pid" 2>/dev/null || true; [ -n "${w:-}" ] && kill -TERM "$w" 2>/dev/null || true; wait 2>/dev/null || true; exit 130' INT TERM HUP
  case "$1" in
    *@*) extra=(--shard "${1##*@}/$(shard_count "${1%@*}")") ;;
    agent-run) [ -n "$GROUPS_ARG" ] && extra=(--groups "$GROUPS_ARG") ;;
  esac
  subtmp="$(mktemp -d "$TMP/t/XXXX")"
  "$PY" -I -B "$TMP/watch.py" "$dir" "$TMP/$1.reads" "$TMP/$1.ready" &
  w=$!
  while [ ! -e "$TMP/$1.ready" ] && [ "$tries" -lt 300 ]; do
    sleep 0.2
    tries=$((tries + 1))
  done
  "$PY" -I -B "$TMP/one.py" "$dir" "${1%@*}" "$TMP/$1.log" "$subtmp" "${extra[@]}" &
  one_pid=$!
  wait "$one_pid" || true
  one_pid=""
  kill -TERM "$w" 2>/dev/null || true
  wait "$w" 2>/dev/null || true
  w=""
  echo "end $1 $(date +%s%N)" >>"$TMP/pool.log"
}
# A self-test the runner shards, by SELF_TEST_SHARDS in the clone's own runner, runs as
# the same parts here, each part in its own clone with its own watcher; its reads are
# the union of its parts', and its log theirs one after another (ADR-0041).
SHARDED="$("$PY" -I -B - "$C/tools/prism/agent-run.py" <<'PYEOF'
import ast, sys
tree = ast.parse(open(sys.argv[1], encoding="utf-8").read())
found = {}
for node in tree.body:
    if isinstance(node, ast.Assign) and isinstance(node.targets[0], ast.Name) and node.targets[0].id == "SELF_TEST_SHARDS":
        found = ast.literal_eval(node.value)
print(" ".join(f"{name}:{count}" for name, count in found.items() if isinstance(count, int) and count > 1))
PYEOF
)"
shard_count() { # shard_count <name>: how many parts the runner runs it as, or 0
  local spec
  for spec in $SHARDED; do
    [ "${spec%%:*}" = "$1" ] && { echo "${spec##*:}"; return; }
  done
  echo 0
}
# The nested runs start in the runner's own order: the longest first by its
# SELF_TEST_SEED_SECONDS, a part named "<name> i/N" there, and a body with no seed after
# every seeded one, in table order, so it still runs (ADR-0044).
cat >"$TMP/order.py" <<'PYEOF'
import ast, sys
tree = ast.parse(open(sys.argv[1], encoding="utf-8").read())
seeds = {}
for node in tree.body:
    if isinstance(node, ast.Assign) and isinstance(node.targets[0], ast.Name) and node.targets[0].id == "SELF_TEST_SEED_SECONDS":
        seeds = ast.literal_eval(node.value)
counts = dict(spec.split(":") for spec in sys.argv[2].split())
def seed(item):
    name, _, part = item.partition("@")
    value = seeds.get(f"{name} {part}/{counts.get(name, 0)}" if part else name)
    return value if isinstance(value, int) and not isinstance(value, bool) and value > 0 else 0
print(" ".join(sorted(sys.argv[3:], key=seed, reverse=True)))
PYEOF
host_items() { # host_items: what runs, each sharded one as its selected parts, the longest first
  local name k i items=()
  for name in $HOST_TESTS; do
    if [ "$name" = "agent-run" ] && [ -n "$GROUPS_ARG" ]; then
      items+=("$name")
      continue
    fi
    k="$(shard_count "$name")"
    if [ "$k" -gt 0 ]; then
      for i in $(parts_for "$name"); do items+=("$name@$i"); done
    else
      items+=("$name")
    fi
  done
  "$PY" -I -B "$TMP/order.py" "$C/tools/prism/agent-run.py" "$SHARDED" "${items[@]}"
}
cat >"$TMP/merge.py" <<'PYEOF'
import collections, json, sys
out, parts = sys.argv[1], sys.argv[2:]
merged = {"opens": collections.Counter(), "git_opens": collections.Counter(), "pack_opens": 0, "unloose": [], "overflow": 0}
for path in parts:
    data = json.load(open(path))
    merged["opens"].update(data["opens"])
    merged["git_opens"].update(data.get("git_opens", {}))
    merged["pack_opens"] += data.get("pack_opens", 0)
    merged["unloose"] += data.get("unloose", [])
    merged["overflow"] += data.get("overflow", 0)
json.dump(merged, open(out, "w"), sort_keys=True)
PYEOF
run_all_host_tests() {
  local name item items k i allow
  items="$(host_items)"
  for item in $items; do
    clone_for "$item"
  done
  # shellcheck disable=SC2086
  settle_clones $items
  : >"$TMP/pool.log"
  : >"$TMP/start-order"
  for item in $items; do
    if [ -n "$ALLOW_FILE" ]; then
      while :; do
        allow="$(current_allow)"
        [ "$(jobs -rp | wc -l)" -lt "$allow" ] && break
        sleep 0.2
      done
    else
      allow="$JOBS"
      while [ "$(jobs -rp | wc -l)" -ge "$JOBS" ]; do
        wait -n
      done
    fi
    printf '%s\n' "$item" >>"$TMP/start-order"
    echo "start $item $(date +%s%N) $allow" >>"$TMP/pool.log"
    watched_run "$item" &
  done
  wait
  for name in $HOST_TESTS; do
    [ "$name" = "agent-run" ] && [ -n "$GROUPS_ARG" ] && continue
    k="$(shard_count "$name")"
    [ "$k" -gt 0 ] || continue
    # shellcheck disable=SC2046
    "$PY" -I -B "$TMP/merge.py" "$TMP/$name.reads" $(for i in $(parts_for "$name"); do printf '%s ' "$TMP/$name@$i.reads"; done)
    for i in $(parts_for "$name"); do cat "$TMP/$name@$i.log"; done >"$TMP/$name.log"
  done
}
reached_all() { # reached_all <name>: it, or every selected part of it, reached its own verdict
  local k i
  if [ "$1" = "agent-run" ] && [ -n "$GROUPS_ARG" ]; then
    reached_verdict "$TMP/$1.log"
    return
  fi
  k="$(shard_count "$1")"
  [ "$k" -gt 0 ] || { reached_verdict "$TMP/$1.log"; return; }
  for i in $(parts_for "$1"); do
    reached_verdict "$TMP/$1@$i.log" || return 1
  done
}
clone_of() { # clone_of <name>: its clone, or its first selected part's, all of them the same tree
  local first_p
  if [ "$1" = "agent-run" ] && [ -n "$GROUPS_ARG" ]; then
    printf '%s' "$TMP/clones/$1/$(basename "$ROOT")"
    return
  fi
  if [ "$(shard_count "$1")" -gt 0 ]; then
    first_p="$(parts_for "$1" | awk '{print $1}')"
    printf '%s' "$TMP/clones/$1@${first_p}/$(basename "$ROOT")"
  else
    printf '%s' "$TMP/clones/$1/$(basename "$ROOT")"
  fi
}
reads_check() { # reads_check <case> <name> <undeclared|dead>: a verdict first, so a dead run proves nothing
  local out
  if ! reached_all "$2"; then
    fail "$1 (it reached no verdict, so its reads prove nothing)"
    return
  fi
  if out="$("$PY" -I -B "$TMP/reads.py" "$(clone_of "$2")" "$TMP/$2.reads" "$2" "$3" 2>&1)"; then
    pass "$1"
  else
    fail "$1"
    printf '%s\n' "$out" | cut -c1-200 | sed 's/^/        /'
  fi
}

# --- shape --------------------------------------------------------------------------
[ -x "$HERE/canary-gate-test.sh" ]
check "00a this self-test is executable" $?
"$PY" -I -B - "$TABLE" "$HERE" <<'PYEOF'
import glob, os, sys, tomllib
tests = tomllib.load(open(sys.argv[1], "rb"))["self_tests"]
names = {t["name"] for t in tests}
disk = {os.path.basename(p)[: -len("-gate-test.sh")] for p in glob.glob(sys.argv[2] + "/*-gate-test.sh")}
sys.exit(0 if names == disk and "canary" in names else 1)
PYEOF
check "00b the table lists every self-test on disk, so a new one is watched as soon as it exists" $?
"$PY" -I -B - "$TABLE" <<'PYEOF'
import sys, tomllib
tests = tomllib.load(open(sys.argv[1], "rb"))["self_tests"]
sys.exit(0 if [t["name"] for t in tests if t.get("profile") == "gate"] == ["test"] else 1)
PYEOF
check "00c the test self-test alone runs in the gate profile" $?
[ -n "$HOST_TESTS" ] && ! grep -qw canary <<<"$HOST_TESTS" && ! grep -qw test <<<"$HOST_TESTS"
check "00d it watches the host-run self-tests, not itself" $?
! marker_fired
check "00e planting the marker fired nothing" $?
if [ -z "$ONLY" ]; then
  "$PY" -I -B "$TMP/map.py" "$C" "$C/tools/prism/self-test-map.toml" "$TMP" full "" >"$TMP/keys.out" 2>&1
  ! grep -qE '^(missing|extra|forbidden|bad) row' "$TMP/keys.out" && ! grep -qF 'cannot be read' "$TMP/keys.out" && ! grep -qF 'is not a schema 1 map' "$TMP/keys.out"
  check "00g the map has one row for each tracked tools/prism/ file but the four that decide selection" $?
  grep -E '^(missing|extra|forbidden|bad) row|cannot be read|not a schema' "$TMP/keys.out" | head -10 | sed 's/^/        /'
fi
"$PY" -I -B - "$C/tools/prism/self-test-map.toml" "$HOST_TESTS" <<'PYEOF'
import sys, tomllib
data = tomllib.load(open(sys.argv[1], "rb"))
ran = sys.argv[2].split()
sys.exit(0 if data.get("schema") == 1 and isinstance(data.get("opens"), dict) and ran else 1)
PYEOF
check "00h the map reads as schema 1, and the self-tests to watch are known: $HOST_TESTS" $?
(
  cd "$C" && env -i PATH="$PATH" HOME="$TMP/control-home" make test >"$TMP/control.log" 2>&1
)
marker_fired && named_in_marker 'src/' && named_in_marker 'tests/'
check "00f control: running the repo's tests really fires it, from src/ and from tests/" $?
: >"$MARKER"

# --- every host-run self-test ---------------------------------------------------------
run_all_host_tests
for name in $HOST_TESTS; do
  if reached_all "$name"; then
    pass "01 $name reached its verdict in the clone"
  else
    fail "01 $name reached its verdict in the clone"
    tail -n 6 "$TMP/$name.log" | cut -c1-200 | sed 's/^/        /'
  fi
  if named_in_marker "$name-gate-test.sh"; then
    fail "01 $name ran the repo's own code on the host: give it profile = \"gate\" in tools/prism/agents.toml (ADR-0026)"
    grep -F -- "$name-gate-test.sh" "$MARKER" | sort -u | sed 's/^/        /' | head -8
  else
    pass "01 $name did not run the repo's own code"
  fi
  reads_check "01 $name opens only what its covers and stage_reads declare" "$name" undeclared
  if is_partial "$name"; then
    pass "01 $name opens every path its covers names (not checked on parts)"
  else
    reads_check "01 $name opens every path its covers names" "$name" dead
  fi
  reads_check "01 $name opens no tools/prism/ file whose map row leaves it out" "$name" tools-undeclared
  if is_partial "$name"; then
    pass "01 $name opens every tools/prism/ file whose map row names it (not checked on parts)"
  else
    reads_check "01 $name opens every tools/prism/ file whose map row names it" "$name" tools-dead
  fi
done
if marker_fired && ! grep -qvF -e '-gate-test.sh' "$MARKER"; then
  pass "02 every firing was named, so none is unexplained"
elif marker_fired; then
  fail "02 something else ran the repo's own code"
  sort -u "$MARKER" | sed 's/^/        /' | head -8
else
  pass "02 the marker never fired"
fi
: >"$MARKER"

# --- the nested runs: bounded, and sharded as the runner shards (ADR-0041, ADR-0063) ------
"$PY" -I -B - "$TMP/pool.log" "$JOBS" "${ALLOW_FILE:+1}" <<'PYEOF'
import sys
events = []
max_allow = 0
for line in open(sys.argv[1]):
    parts = line.split()
    kind, at = parts[0], int(parts[2])
    allow = int(parts[3]) if kind == "start" and len(parts) > 3 else int(sys.argv[2])
    if kind == "start":
        max_allow = max(max_allow, allow)
    events.append((at, 0 if kind == "end" else 1))
live = peak = 0
for _, step in sorted(events):
    live += 1 if step else -1
    peak = max(peak, live)
bound = max_allow if sys.argv[3] else int(sys.argv[2])
sys.exit(0 if 0 < peak <= bound and live == 0 else 1)
PYEOF
check "07a the nested runs never ran more than --jobs ($JOBS) at once (or allowance peak when --allow-file is set)" $?
"$PY" -I -B - "$TMP/pool.log" "$JOBS" <<'PYEOF'
import sys
events = []
for line in open(sys.argv[1]):
    parts = line.split()
    kind, at = parts[0], int(parts[2])
    allow = int(parts[3]) if kind == "start" and len(parts) > 3 else int(sys.argv[2])
    events.append((at, 0 if kind == "end" else 1, allow))
live = peak = 0
within = True
for _, step, allow in sorted(events):
    if step:
        live += 1
        peak = max(peak, live)
        if live > allow:
            within = False
    else:
        live -= 1
sys.exit(0 if within and peak > 0 and live == 0 else 1)
PYEOF
rc_07g=$?
saved_allow="$ALLOW_FILE"
ALLOW_FILE="$TMP/allow-07g"
printf '9\n' >"$ALLOW_FILE"
a1_07g="$(current_allow)"
printf '11\n' >"$ALLOW_FILE"
a2_07g="$(current_allow)"
printf 'bogus\n' >"$ALLOW_FILE"
a3_07g="$(current_allow)"
rm -f "$ALLOW_FILE"
a4_07g="$(current_allow)"
ALLOW_FILE="$saved_allow"
[ "$rc_07g" -eq 0 ] && [ "$a1_07g" = 9 ] && [ "$a2_07g" = 11 ] && [ "$a3_07g" = "$JOBS" ] && [ "$a4_07g" = "$JOBS" ]
check "07g every nested start was within the allowance in force at that start, and --allow-file falls back to --jobs when invalid or missing" $?
ok_07=0
for bad in "--jobs 0" "--jobs x" "--jobs" "--only cs --only cs"; do
  # shellcheck disable=SC2086
  "$HERE/canary-gate-test.sh" $bad >/dev/null 2>&1 </dev/null
  [ "$?" -eq 2 ] || ok_07=1
done
[ "$ok_07" = 0 ]
check "07b --jobs refuses 0, junk and no number, and --only is given once, exit 2" $?
ok_07i=0
for bad in \
  "--parts bad" \
  "--parts agent-run=1" \
  "--groups 00" \
  "--parts cs=1" \
  "--parts agent-run=0" \
  "--parts agent-run=9" \
  "--parts agent-run=1,1" \
  "--only cs --parts agent-run=1" \
  "--parts agent-run=1 --parts agent-run=2" \
  "--groups 99" \
  "--groups 00,00" \
  "--only cs --groups 00" \
  "--only agent-run --parts agent-run=1 --groups 00" \
  "--groups 00 --groups 01" \
  "--allow-file /tmp/a --allow-file /tmp/b"; do
  # shellcheck disable=SC2086
  "$HERE/canary-gate-test.sh" $bad >/dev/null 2>&1 </dev/null
  [ "$?" -eq 2 ] || ok_07i=1
done
"$HERE/canary-gate-test.sh" --parts "" >/dev/null 2>&1 </dev/null
[ "$?" -eq 2 ] || ok_07i=1
"$HERE/canary-gate-test.sh" --groups "" >/dev/null 2>&1 </dev/null
[ "$?" -eq 2 ] || ok_07i=1
"$HERE/canary-gate-test.sh" --allow-file "" >/dev/null 2>&1 </dev/null
[ "$?" -eq 2 ] || ok_07i=1
[ "$ok_07i" = 0 ]
check "07i bad --parts, --groups or --allow-file exits 2, as --parts or --groups with no --only does" $?
# A green shard's OK line is a verdict: before this case, only a red shard's line was, so
# the canary went red on green parts and green on red ones (Session 1.46).
ok_07d=0
printf 'x: OK - 5/5 cases passed, shard 2/3: 24:2 25:3\n' >"$TMP/verdict-1"
reached_verdict "$TMP/verdict-1" || ok_07d=1
printf 'x: OK - 5/5 cases passed\n' >"$TMP/verdict-2"
reached_verdict "$TMP/verdict-2" || ok_07d=1
printf 'x: FAILED - 1 of 5 cases failed\n' >"$TMP/verdict-3"
reached_verdict "$TMP/verdict-3" || ok_07d=1
printf 'x: OK - 5/5 cases passed, shard 2/3: 24:2\nlater output\n' >"$TMP/verdict-4"
reached_verdict "$TMP/verdict-4" && ok_07d=1
printf 'x: OK - 5/5 cases passed, and more\n' >"$TMP/verdict-5"
reached_verdict "$TMP/verdict-5" && ok_07d=1
printf 'x: GROUPS 17,81 - 18/18 cases passed\n' >"$TMP/verdict-6"
reached_verdict "$TMP/verdict-6" || ok_07d=1
[ "$ok_07d" = 0 ]
check "07d a shard's own OK line is a verdict, as a whole run's, GROUPS and FAILED lines are; a later line or another tail is not" $?
# The order: the nested runs started longest first by the clone's own seeds, and a
# fixture's seeds put a seeded part before a body seeded lower, with one unseeded kept.
printf 'SELF_TEST_SEED_SECONDS = {"a": 5, "b 1/2": 50, "b 2/2": 7, "d": 9, "e": 0}\n' >"$TMP/seeds-fixture.py"
order_fixture="$("$PY" -I -B "$TMP/order.py" "$TMP/seeds-fixture.py" "b:2" a b@1 b@2 c d e)"
"$PY" -I -B - "$C/tools/prism/agent-run.py" "$SHARDED" "$TMP/start-order" "$PARTS_MAP" "$GROUPS_ARG" $HOST_TESTS <<'PYEOF'
import ast, sys
tree = ast.parse(open(sys.argv[1], encoding="utf-8").read())
seeds = next(ast.literal_eval(n.value) for n in tree.body if isinstance(n, ast.Assign) and isinstance(n.targets[0], ast.Name) and n.targets[0].id == "SELF_TEST_SEED_SECONDS")
counts = {name: int(k) for name, k in (spec.split(":") for spec in sys.argv[2].split())}
started = open(sys.argv[3]).read().split()
pmap = {spec.split(":")[0]: [int(x) for x in spec.split(":")[1].split(",")] for spec in sys.argv[4].split() if spec}
groups_arg = sys.argv[5]
want = []
for name in sys.argv[6:]:
    if name == "agent-run" and groups_arg:
        want.append((name, seeds.get(name, 0)))
        continue
    k = counts.get(name, 0)
    if k:
        parts = pmap.get(name, list(range(1, k + 1)))
        want += [(f"{name}@{i}", seeds.get(f"{name} {i}/{k}", 0)) for i in parts]
    else:
        want.append((name, seeds.get(name, 0)))
values = [dict(want)[item] for item in started]
sys.exit(0 if sorted(started) == sorted(item for item, _ in want) and values == sorted(values, reverse=True) else 1)
PYEOF
[ "$?" -eq 0 ] && [ "$order_fixture" = "b@1 d b@2 a c e" ]
check "07e the nested runs start longest first by the runner's seeds, each part by its own, and a body with no seed still runs, after them" $?
sharded_hosts=0
for spec in $SHARDED; do
  name="${spec%%:*}"
  k="${spec##*:}"
  grep -qw -- "$name" <<<"$HOST_TESTS" || continue
  [ "$name" = "agent-run" ] && [ -n "$GROUPS_ARG" ] && continue
  sharded_hosts=$((sharded_hosts + 1))
  sel_parts="$(parts_for "$name")"
  # shellcheck disable=SC2046
  "$PY" -I -B - "$(clone_of "$name")/tools/prism/$name-gate-test.sh" "$k" "$sel_parts" $(for i in $sel_parts; do printf '%s ' "$TMP/$name@$i.log"; done) <<'PYEOF'
import re, subprocess, sys
script, k, sel_str, logs = sys.argv[1], int(sys.argv[2]), sys.argv[3], sys.argv[4:]
sel = [int(x) for x in sel_str.split()]
if len(logs) != len(sel):
    sys.exit(1)
counts = []
for path in logs:
    last = open(path, encoding="utf-8", errors="replace").read().rstrip("\n").rsplit("\n", 1)[-1]
    found = re.search(r"OK - (\d+)/\1 cases passed|FAILED - \d+ of (\d+) cases failed", last)
    counts.append(int(found.group(1) or found.group(2)) if found else -(10**9))
if len(sel) == k:
    plan = re.search(r'^PLAN="([^"]*)"', open(script, encoding="utf-8").read(), re.M)
    full = sum(int(g.split(":")[1]) for g in plan.group(1).split()) + 1 if plan else -1
    sys.exit(0 if sum(counts) == full else 1)
cut_out = subprocess.run(["bash", script, "--print-cut", str(k)], capture_output=True, text=True, check=True).stdout
shares = {i: (1 if i == k else 0) for i in range(1, k + 1)}
for line in cut_out.splitlines():
    m = re.fullmatch(r"group [^\s]+ part (\d+)/(\d+) cases (\d+) lines \d+-\d+", line)
    if m and int(m.group(2)) == k:
        shares[int(m.group(1))] += int(m.group(3))
sys.exit(0 if all(got == shares[p] for got, p in zip(counts, sel)) else 1)
PYEOF
  check "07c $name ran as the selected part(s) of $k, each in its own clone, matching its PLAN share" $?
done

# --- the map, against every open measured ------------------------------------------------
partial_csv="$(printf '%s' "$PARTIAL_TESTS" | tr ' ' ',')"
# shellcheck disable=SC2086
if "$PY" -I -B "$TMP/map.py" "$C" "$C/tools/prism/self-test-map.toml" "$TMP" "${ONLY:+scoped}${ONLY:-full}" "$partial_csv" $HOST_TESTS >"$TMP/map.out" 2>&1; then
  pass "06 tools/prism/self-test-map.toml is what was measured, both ways"
else
  fail "06 tools/prism/self-test-map.toml is what was measured, both ways"
  head -40 "$TMP/map.out" | cut -c1-300 | sed 's/^/        /'
fi

if [ -z "$ONLY" ]; then
# --- it would catch one ----------------------------------------------------------------
clone_for test
settle_clones test
watched_run test >/dev/null 2>&1
named_in_marker 'test-gate-test.sh'
check "03a test-gate-test on the host fires it, which is why the table gives it the gate profile" $?
reads_check "03c test opens only what its covers and stage_reads declare" test undeclared
reads_check "03d test opens every path its covers names" test dead
: >"$MARKER"
cat >"$C/tools/prism/future-gate-test.sh" <<'EOF'
#!/bin/sh
# A self-test written later, which starts to run the repo's own tests.
make test >/dev/null 2>&1
echo "future-gate-test: OK - 1/1 checks passed"
EOF
chmod 755 "$C/tools/prism/future-gate-test.sh"
(
  cd "$C" && env -i PATH="$PATH" HOME="$TMP/control-home" tools/prism/future-gate-test.sh >"$TMP/future.log" 2>&1
)
named_in_marker 'future-gate-test.sh' && reached_verdict "$TMP/future.log"
check "03b a future self-test that runs the repo's code is caught, and named" $?

# --- the read guard would catch one ------------------------------------------------------
# hook declares nothing, so a real open of a doc, seen by the real watcher, is undeclared.
GUARD_NAME=hook
GUARD_DIR="$TMP/clones/$GUARD_NAME/$(basename "$ROOT")"
"$PY" -I -B "$TMP/watch.py" "$GUARD_DIR" "$TMP/control.reads" "$TMP/control.ready" &
control_pid=$!
tries=0
while [ ! -e "$TMP/control.ready" ] && [ "$tries" -lt 300 ]; do
  sleep 0.2
  tries=$((tries + 1))
done
cat "$GUARD_DIR/AGENTS.md" >/dev/null
sleep 1
kill -TERM "$control_pid"
wait "$control_pid"
! "$PY" -I -B "$TMP/reads.py" "$GUARD_DIR" "$TMP/control.reads" "$GUARD_NAME" undeclared >"$TMP/control.out" 2>&1 && grep -qxF 'AGENTS.md' "$TMP/control.out"
check "05a control: a self-test opening an undeclared doc is caught, and the doc named" $?
"$PY" -I -B - "$TMP/empty.reads" <<'PYEOF'
import json, sys
json.dump({"opens": {}, "overflow": 0}, open(sys.argv[1], "w"))
PYEOF
GRAPH_DIR="$TMP/clones/graph/$(basename "$ROOT")"
! "$PY" -I -B "$TMP/reads.py" "$GRAPH_DIR" "$TMP/empty.reads" graph dead >"$TMP/control.out" 2>&1 && grep -qxF 'PRISM.md' "$TMP/control.out"
check "05b control: a covers entry it never opened is caught, and the entry named" $?
# 05i: structure's covers name docs/ROADMAP.md, which a copy made with roadmap = [] lacks.
# In such a copy the missing path is passed over and the rest still checked; in the
# template the same missing path is a stale entry, and caught.
NOMAP="$TMP/no-roadmap"
odd=""
for shape in copy template; do
  rm -rf "$NOMAP"
  git clone -q "$GRAPH_DIR" "$NOMAP"
  git -C "$NOMAP" rm -q --ignore-unmatch docs/ROADMAP.md
  # Rule 8m's branch, set either way whichever tree this runs in.
  repo=Nomaptpl
  [ "$shape" = template ] || repo=Nomapcopy
  sed -i -E "s/^repo = .*\$/repo = \"$repo\"/; s/^inherited_names = .*\$/inherited_names = \"Nomaptpl\"/" "$NOMAP/tools/prism/project.toml"
  "$PY" -I -B "$TMP/reads.py" "$NOMAP" "$TMP/empty.reads" structure dead >"$TMP/nomap-$shape.out" 2>&1
  printf '%s: %s\n' "$shape" "$(tr '\n' ' ' <"$TMP/nomap-$shape.out")" >>"$TMP/nomap.out"
done
grep -qxF 'AGENTS.md' "$TMP/nomap-copy.out" && ! grep -qxF 'docs/ROADMAP.md' "$TMP/nomap-copy.out" \
  && grep -qxF 'AGENTS.md' "$TMP/nomap-template.out" && grep -qxF 'docs/ROADMAP.md' "$TMP/nomap-template.out" || odd=wrong
[ -z "$odd" ]
check "05i a copy with no ROADMAP passes over structure's docs/ROADMAP.md entry and checks the rest; the template still catches it" $?
[ -z "$odd" ] || sed 's/^/        /' "$TMP/nomap.out"
# The map's controls: a fixture map in which ruff.toml's row is empty, or names hook.
control_watch() { # control_watch <reads file> <command...>: the real watcher on hook's clone while it runs
  local out="$1" tries=0 pid
  shift
  rm -f "$TMP/control.ready"
  "$PY" -I -B "$TMP/watch.py" "$GUARD_DIR" "$out" "$TMP/control.ready" &
  pid=$!
  while [ ! -e "$TMP/control.ready" ] && [ "$tries" -lt 300 ]; do
    sleep 0.2
    tries=$((tries + 1))
  done
  "$@" >/dev/null 2>&1
  sleep 1
  kill -TERM "$pid"
  wait "$pid"
}
printf 'schema = 1\n[opens]\n"tools/prism/ruff.toml" = []\n' >"$TMP/map-empty.toml"
printf 'schema = 1\n[opens]\n"tools/prism/ruff.toml" = ["hook"]\n' >"$TMP/map-hook.toml"
control_watch "$TMP/c-cat.reads" cat "$GUARD_DIR/tools/prism/ruff.toml"
! "$PY" -I -B "$TMP/reads.py" "$GUARD_DIR" "$TMP/c-cat.reads" hook tools-undeclared "$TMP/map-empty.toml" >"$TMP/control.out" 2>&1 && grep -qxF 'tools/prism/ruff.toml' "$TMP/control.out"
check "05c control: an open of a tools/prism/ file its row leaves out is caught, and the file named" $?
! "$PY" -I -B "$TMP/reads.py" "$GUARD_DIR" "$TMP/empty.reads" hook tools-dead "$TMP/map-hook.toml" >"$TMP/control.out" 2>&1 && grep -qxF 'tools/prism/ruff.toml' "$TMP/control.out"
check "05d control: a row naming a self-test that never opened the file is caught" $?
control_watch "$TMP/c-git.reads" git -C "$GUARD_DIR" cat-file -p HEAD:tools/prism/ruff.toml
"$PY" -I -B - "$TMP/c-git.reads" "$GUARD_DIR" <<'PYEOF'
import json, subprocess, sys
data = json.load(open(sys.argv[1]))
oid = subprocess.run(["git", "-C", sys.argv[2], "rev-parse", "HEAD:tools/prism/ruff.toml"], capture_output=True, text=True).stdout.strip()
same = subprocess.run(["git", "-C", sys.argv[2], "ls-tree", "-r", "HEAD", "tools/prism/"], capture_output=True, text=True).stdout
want = {line.split("\t")[1] for line in same.splitlines() if line.split()[2] == oid}
sys.exit(0 if set(data["git_opens"]) == want and "tools/prism/ruff.toml" in want and not data["opens"] else 1)
PYEOF
check "05e control: a read of a blob through git, with no file opened, is that file's read" $?
control_watch "$TMP/c-link.reads" git clone -q "$GUARD_DIR" "$TMP/hardlinked"
"$PY" -I -B - "$TMP/c-link.reads" "$GUARD_DIR" <<'PYEOF'
import json, subprocess, sys
data = json.load(open(sys.argv[1]))
files = set(subprocess.run(["git", "-C", sys.argv[2], "ls-files", "tools/prism/"], capture_output=True, text=True).stdout.split())
sys.exit(0 if files and set(data["git_opens"]) == files else 1)
PYEOF
check "05f control: a clone that hard-links the objects reads every tools/prism/ file" $?
rm -rf -- "$TMP/hardlinked"
printf 'schema = 1\n[opens]\n"tools/prism/agent-run.py" = []\n"tools/prism/no-such-file.sh" = []\n' >"$TMP/map-rows.toml"
"$PY" -I -B "$TMP/map.py" "$GUARD_DIR" "$TMP/map-rows.toml" "$TMP" full "" >"$TMP/control.out" 2>&1
grep -qF 'forbidden row: tools/prism/agent-run.py' "$TMP/control.out" && grep -qF 'extra row: tools/prism/no-such-file.sh' "$TMP/control.out" && grep -qF 'missing row: tools/prism/ruff.toml' "$TMP/control.out"
check "05g control: a missing, an extra and a forbidden row are each caught" $?
only_tmp="$(mktemp -d "$TMP/t/XXXX")"
(cd "$ROOT" && env -i PATH="$PATH" HOME="${HOME:-/tmp}" TMPDIR="$only_tmp" LANG=C.UTF-8 "$HERE/canary-gate-test.sh" --only cs >"$TMP/only.log" 2>&1)
only_rc=$?
only_last="$(tail -n 1 "$TMP/only.log")"
[ "$only_rc" -eq 0 ] && grep -qE '^canary-gate-test: OK - ([0-9]+)/\1 checks passed, only: cs$' <<<"$only_last" && grep -qF 'PASS  01 cs reached its verdict' "$TMP/only.log" && [ "$(grep -c '^PASS  01 [a-z-]* reached its verdict' "$TMP/only.log")" -eq 1 ]
check "05h control: --only cs runs cs alone, and its OK line names exactly that set" $?
[ "$only_rc" -eq 0 ] || tail -n 6 "$TMP/only.log" | cut -c1-200 | sed 's/^/        /'
int_tmp="$(mktemp -d "$TMP/t/XXXX")"
(cd "$ROOT" && exec env -i PATH="$PATH" HOME="${HOME:-/tmp}" TMPDIR="$int_tmp" LANG=C.UTF-8 "$HERE/canary-gate-test.sh" --only cs >"$TMP/int.log" 2>&1) &
int_pid=$!
int_seen=0
int_tries=0
while [ "$int_tries" -lt 600 ] && kill -0 "$int_pid" 2>/dev/null; do
  if [ -n "$(find "$int_tmp" -maxdepth 4 -name 'cs-gate-test.*' 2>/dev/null)" ]; then
    int_seen=1
    kill -TERM "$int_pid" 2>/dev/null || true
    break
  fi
  sleep 0.05
  int_tries=$((int_tries + 1))
done
wait "$int_pid" 2>/dev/null || true
sleep 0.2
int_left="$(ls -A "$int_tmp" 2>/dev/null)"
int_procs="$(pgrep -f -c -- "$int_tmp" 2>/dev/null)" || true
if [ "${int_procs:-0}" != 0 ]; then
  pkill -9 -f -- "$int_tmp" 2>/dev/null || true
fi
[ "$int_seen" = 1 ] && [ -z "$int_left" ] && [ "${int_procs:-0}" = 0 ]
check "07f SIGTERM mid-run tears down nested self-test processes and leaves zero temp dirs behind" $?

# 07h: --parts runs only the named parts, logs dead checks as not checked on parts, and checks each PLAN share.
parts_repo="$TMP/parts-repo/$(basename "$ROOT")"
mkdir -p "$TMP/parts-repo"
git clone -q --no-hardlinks "$ROOT" "$parts_repo"
(cd "$ROOT" && git ls-files -z -c -o --exclude-standard | tar --null --ignore-failed-read -T - -cf - 2>/dev/null) | tar -xf - -C "$parts_repo"
(cd "$ROOT" && git ls-files -z --deleted | (cd "$parts_repo" && xargs -0 -r rm -f --))
cp -al "$C/.venv" "$parts_repo/.venv"
if [ -d "$C/tools/prism/graph-tool/node_modules" ]; then
  cp -al "$C/tools/prism/graph-tool/node_modules" "$parts_repo/tools/prism/graph-tool/node_modules"
fi
"$PY" -I -B - "$parts_repo/tools/prism/agent-run-gate-test.sh" <<'PYEOF'
import re, sys
p = sys.argv[1]
text = open(p, encoding="utf-8").read()
plan = re.search(r'^PLAN="([^"]*)"', text, re.M).group(1).split()
body = []
for tok in plan:
    gid, cnt = tok.split(":")
    body.append(f"# --- {gid} stub" if gid != "guard" else "# --- guard: stub")
    for k in range(int(cnt)):
        body.append(f'pass "{gid} stub {k}"')
    body.append(f"group_end {gid}")
body.append("BODY_ENDED=1")
s = text.index("\n# BEGIN cases\n") + 1
e = text.index("\n# END cases", s) + 1
new_text = text[:s] + "# BEGIN cases\n{\n" + "\n".join(body) + "\n}\n" + text[e:]
open(p, "w", encoding="utf-8").write(new_text)
PYEOF
git -C "$parts_repo" add -A
git -C "$parts_repo" -c user.name=canary -c user.email=canary@example.invalid -c core.hooksPath=/dev/null commit -qm parts-stub
parts_tmp="$(mktemp -d "$TMP/t/XXXX")"
(cd "$parts_repo" && env -i PATH="$PATH" HOME="${HOME:-/tmp}" TMPDIR="$parts_tmp" LANG=C.UTF-8 "$parts_repo/tools/prism/canary-gate-test.sh" --only agent-run --parts agent-run=2,5 >"$TMP/parts.log" 2>&1)
parts_rc=$?
parts_last="$(tail -n 1 "$TMP/parts.log")"
# Also verify a 1-case-short part fails 07c
"$PY" -I -B - "$parts_repo/tools/prism/agent-run-gate-test.sh" <<'PYEOF'
import sys
p = sys.argv[1]
t = open(p, encoding="utf-8").read()
t = t.replace('echo "$SELF_NAME: OK - ${N}/${N} cases passed', 'echo "$SELF_NAME: OK - $((N-1))/$((N-1)) cases passed', 1)
open(p, "w", encoding="utf-8").write(t)
PYEOF
parts_bad_tmp="$(mktemp -d "$TMP/t/XXXX")"
(cd "$parts_repo" && env -i PATH="$PATH" HOME="${HOME:-/tmp}" TMPDIR="$parts_bad_tmp" LANG=C.UTF-8 "$parts_repo/tools/prism/canary-gate-test.sh" --only agent-run --parts agent-run=2 >"$TMP/parts-bad.log" 2>&1)
parts_bad_rc=$?
[ "$parts_rc" -eq 0 ] \
  && grep -qE '^canary-gate-test: OK - ([0-9]+)/\1 checks passed, only: agent-run, parts: agent-run=2,5$' <<<"$parts_last" \
  && grep -qF '(not checked on parts)' "$TMP/parts.log" \
  && grep -qF 'PASS  07c agent-run ran as the selected part(s) of 6' "$TMP/parts.log" \
  && [ "$parts_bad_rc" -ne 0 ] && grep -qF 'FAIL  07c agent-run ' "$TMP/parts-bad.log"
check "07h --parts runs only the named parts, logs dead checks as not checked on parts, and enforces each part's exact PLAN share" $?
[ "$parts_rc" -eq 0 ] || tail -n 8 "$TMP/parts.log" | cut -c1-200 | sed 's/^/        /'

# 07j: scoped --groups watches only those groups and catches undeclared reads inside them.
git -C "$parts_repo" checkout -q -- tools/prism/agent-run-gate-test.sh
groups_tmp="$(mktemp -d "$TMP/t/XXXX")"
(cd "$parts_repo" && env -i PATH="$PATH" HOME="${HOME:-/tmp}" TMPDIR="$groups_tmp" LANG=C.UTF-8 "$parts_repo/tools/prism/canary-gate-test.sh" --only agent-run --groups 17 >"$TMP/groups.log" 2>&1)
groups_rc=$?
groups_last="$(tail -n 1 "$TMP/groups.log")"
# Plant an undeclared read of README.md inside group 17 (README.md is not in agent-run's covers)
"$PY" -I -B - "$parts_repo/tools/prism/agent-run-gate-test.sh" <<'PYEOF'
import sys
p = sys.argv[1]
t = open(p, encoding="utf-8").read().replace('# --- 17 stub\n', '# --- 17 stub\ncat "$ROOT/README.md" >/dev/null\n', 1)
open(p, "w", encoding="utf-8").write(t)
PYEOF
groups_bad_tmp="$(mktemp -d "$TMP/t/XXXX")"
(cd "$parts_repo" && env -i PATH="$PATH" HOME="${HOME:-/tmp}" TMPDIR="$groups_bad_tmp" LANG=C.UTF-8 "$parts_repo/tools/prism/canary-gate-test.sh" --only agent-run --groups 17 >"$TMP/groups-bad.log" 2>&1)
groups_bad_rc=$?
[ "$groups_rc" -eq 0 ] \
  && grep -qE '^canary-gate-test: OK - ([0-9]+)/\1 checks passed, only: agent-run, groups: 17$' <<<"$groups_last" \
  && grep -qF '(not checked on parts)' "$TMP/groups.log" \
  && [ "$groups_bad_rc" -ne 0 ] \
  && grep -qF 'FAIL  01 agent-run opens only what its covers and stage_reads declare' "$TMP/groups-bad.log" \
  && grep -qF 'README.md' "$TMP/groups-bad.log"
check "07j scoped --groups watches only those groups and catches an undeclared read inside them" $?
[ "$groups_rc" -eq 0 ] || tail -n 8 "$TMP/groups.log" | cut -c1-200 | sed 's/^/        /'
fi

# --- the real worktree ------------------------------------------------------------------
after="$(snapshot)"
[ "$after" = "$BEFORE" ]
check "04 the real worktree is unchanged" $?
[ "$after" = "$BEFORE" ] || snapshot_diff "$BEFORE" "$after"
if ! grep -nE '\| *grep +-[a-zA-Z]*q' "${BASH_SOURCE[0]}" | grep -vF 'grep -nE' >/dev/null; then
  pass "guard-scan no pipeline into grep -q in this file"
else
  fail "guard-scan no pipeline into grep -q in this file"
fi

hosts=0
for name in $HOST_TESTS; do hosts=$((hosts + 1)); done
if [ -z "$ONLY" ]; then
  want=$((hosts * 6 + 34 + sharded_hosts))
else
  want=$((hosts * 6 + 17 + sharded_hosts))
fi
REACHED_VERDICT=1
if [ "$N" -eq "$want" ]; then
  pass "completion: every case ran ($want before this one)"
else
  fail "completion: $N of $want cases ran"
fi
if [ "$FAILED" -eq 0 ] && [ -n "$ONLY" ]; then
  suffix=""
  if [ -n "$PARTS_SUMMARY" ]; then
    suffix=", parts: $PARTS_SUMMARY"
  elif [ -n "$GROUPS_ARG" ]; then
    suffix=", groups: $GROUPS_ARG"
  fi
  echo "$SELF_NAME: OK - ${N}/${N} checks passed, only: $HOST_TESTS${suffix}"
  exit 0
fi
if [ "$FAILED" -eq 0 ]; then
  echo "$SELF_NAME: OK - ${N}/${N} checks passed"
  exit 0
fi
echo "$SELF_NAME: FAILED - ${FAILED} of ${N} checks failed" >&2
exit 1
