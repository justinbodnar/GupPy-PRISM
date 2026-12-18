#!/usr/bin/env bash
#
# tools/prism/audit-gate-test.sh - CLI self-test for the audit gate (the
# Makefile `audit` stage and tools/prism/audit-check.py; ADR-0010).
#
# Run on demand: tools/prism/audit-gate-test.sh   (exit 0 = all cases pass)
# Needs the locked dev tools (make dev), the pinned uv (UV_VERSION in the
# Makefile) and the network: the stage queries OSV (api.osv.dev) and the PyPI
# Simple API, exactly as it does on every commit.
#
# Deliberately NOT chained into `make verify`. Run it after touching the
# audit recipe or the checker, or after bumping pip-audit or uv (the expected
# messages are pip-audit 2.10.1's and uv 0.13.1's). Fixture cases run the
# REAL Makefile recipe (make -f <repo>/Makefile -C <fixture> audit) against
# fixture projects: a pyproject.toml and a hand-written, text-only uv.lock
# (with the repo's two-week cooldown span), a copy of the real checker, and
# .venv pointing at the real one. Each case asserts both the exit status and
# case-specific lines of output, so a case cannot pass for the wrong reason.
# Companion runs of the bare tools (without the stage's flags, checks and
# environment) show that each blocked trick really does fool the tool alone.
#
# Live data: the vulnerable fixture pins requests 2.31.0, whose OSV
# advisories (CVE-2024-35195 among them) are permanent records. The one case
# that depends on a third party's mutable state is case 11: typed-ast is
# PEP 792 "archived" on PyPI (measured 2026-11-02). If PyPI ever changes
# that, case 11 FAILS as a stale fixture (it never skips; a skip would be a
# silent pass): pick another archived project. Every other status case runs
# against a local fake index and is deterministic.
#
# Safety by construction:
#   - fixtures are text only: no fixture package is ever installed, built or
#     downloaded (pip-audit and the checker query by name and version);
#   - every fixture, fake server and companion output lives in one throwaway
#     mktemp dir; the real worktree is only ever READ (case 32 compares git
#     status snapshots, ignored files included, plus content hashes);
#   - fake servers bind 127.0.0.1 only and die with the test; the temp dir
#     is removed by an EXIT trap (INT/TERM/HUP exit through it), and case 32
#     re-checks that it is gone.

set -uo pipefail

# The caller's environment must not steer pip-audit, uv, Python or TLS.
for v in $(env | sed -n 's/^\(PIP_[A-Za-z0-9_]*\|UV_[A-Za-z0-9_]*\|PYTHON[A-Za-z0-9_]*\)=.*/\1/p'); do unset "$v"; done
unset REQUESTS_CA_BUNDLE CURL_CA_BUNDLE SSL_CERT_FILE SSL_CERT_DIR XDG_CACHE_HOME
# Companion runs of the bare tools must not compile bytecode into .venv.
export PYTHONDONTWRITEBYTECODE=1
# Fake servers are local; a caller's proxy must not intercept them.
export no_proxy="127.0.0.1,localhost" NO_PROXY="127.0.0.1,localhost"

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(git -C "$HERE" rev-parse --show-toplevel 2>/dev/null || true)"
if [ -z "$ROOT" ]; then
  echo "audit-gate-test: $HERE is not inside a git worktree" >&2
  exit 1
fi
MAKEFILE="$ROOT/Makefile"
CHECK="$ROOT/tools/prism/audit-check.py"
PY="$ROOT/.venv/bin/python"
PA="$ROOT/.venv/bin/pip-audit"
for f in "$MAKEFILE" "$CHECK" "$ROOT/pyproject.toml" "$ROOT/uv.lock"; do
  if [ ! -f "$f" ]; then
    echo "audit-gate-test: $f not found" >&2
    exit 1
  fi
done
if [ ! -x "$PY" ] || [ ! -x "$PA" ]; then
  echo "audit-gate-test: $PY or $PA not found - run make dev first" >&2
  exit 1
fi
MAKE="$(command -v make || true)"
GIT="$(command -v git || true)"
if [ -z "$MAKE" ] || [ -z "$GIT" ]; then
  echo "audit-gate-test: make and git must be on PATH" >&2
  exit 1
fi
PIN="$(sed -n 's/^PIP_AUDIT_VERSION := //p' "$MAKEFILE")"
UVPIN="$(sed -n 's/^UV_VERSION := //p' "$MAKEFILE")"
OSV_URL="$(sed -n 's/^AUDIT_OSV_URL := //p' "$MAKEFILE")"
INDEX_URL="$(sed -n 's/^AUDIT_INDEX_URL := //p' "$MAKEFILE")"
if [ -z "$PIN" ] || [ -z "$UVPIN" ] || [ -z "$OSV_URL" ] || [ -z "$INDEX_URL" ]; then
  echo "audit-gate-test: PIP_AUDIT_VERSION, UV_VERSION, AUDIT_OSV_URL or AUDIT_INDEX_URL not found in $MAKEFILE" >&2
  exit 1
fi
VER="$("$PA" --version 2>/dev/null | sed -n '1s/^pip-audit \([^ ]*\).*/\1/p')"
if [ "$VER" != "$PIN" ]; then
  echo "audit-gate-test: $PA reports '$VER'; the Makefile pins '$PIN' (run make dev)" >&2
  exit 1
fi
# The same lookup as the stage: PATH first, then ~/.local/bin.
UV="$(command -v uv || true)"
if [ -z "$UV" ] && [ -x "$HOME/.local/bin/uv" ]; then UV="$HOME/.local/bin/uv"; fi
if [ -z "$UV" ] || [ "$("$UV" --version 2>/dev/null | sed -n '1s/^uv \([^ ]*\).*/\1/p')" != "$UVPIN" ]; then
  echo "audit-gate-test: uv $UVPIN not found on PATH or in $HOME/.local/bin" >&2
  exit 1
fi
UVDIR="$(dirname "$UV")"
# Stage runs see uv on PATH even when a case replaces HOME.
export PATH="$UVDIR:$PATH"

TMP="$(mktemp -d "${TMPDIR:-/tmp}/audit-gate-test.XXXXXX")" || exit 1
PIDS=()
cleanup() {
  local p
  for p in "${PIDS[@]}"; do kill "$p" 2>/dev/null; done
  PIDS=()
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
PLAN="01:3 02:1 03:1 04:2 05:2 06:2 07:3 08:1 09:16 10:7 11:1 12:1 13:1 14:1 15:1 16:1 17:1 18:2 19:1 20:1 21:1 22:1 23:1 24:15 25:4 26:4 27:4 28:3 29:7 30:4 31:4 guard:13 32:3"
SELF_NAME="audit-gate-test"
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
# Every stage run below gets this TMPDIR; case 31 checks it stays empty.
STAGE_TMP="$TMP/stage-tmpdir"
mkdir -p "$STAGE_TMP" "$TMP/bin"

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
FX_BROKEN=""
fx() { # fx <what> <status>: a fixture lost the property the next case claims, so that case fails
  if [ "$2" -ne 0 ]; then FX_BROKEN="${FX_BROKEN:+$FX_BROKEN; }$1"; fi
}
pass() {
  N=$((N + 1))
  if [ -n "$FX_BROKEN" ]; then
    FAILED=$((FAILED + 1))
    echo "FAIL  $1 (fixture broken: $FX_BROKEN)"
    FX_BROKEN=""
    return
  fi
  echo "PASS  $1"
}
fail() {
  N=$((N + 1))
  FAILED=$((FAILED + 1))
  echo "FAIL  $1${FX_BROKEN:+ (fixture broken: $FX_BROKEN)}"
  FX_BROKEN=""
}
show() { printf '%s\n' "$OUT" | head -40 | sed 's/^/        /'; }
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
check() { # check <case> <condition-status>
  if [ "$2" -eq 0 ]; then pass "$1"; else fail "$1"; fi
}

{
# BEGIN cases
tree_state() { (cd "$1" && find . -path ./.venv -prune -o -type f -print0 | LC_ALL=C sort -z | xargs -0 -r sha256sum); }

# run_audit <dir> [env args...]: the REAL recipe on a fixture; sets OUT, RC.
run_audit() {
  local d="$1"
  shift
  OUT="$(cd "$TMP" && env TMPDIR="$STAGE_TMP" "$@" /bin/sh -c 'env >"$0"; exec "$@"' "$TMP/stage-env.txt" "$MAKE" --no-print-directory -s -f "$MAKEFILE" -C "$d" audit 2>&1)"
  RC=$?
}
# saw <NAME=VALUE>...: each hostile pair really reached the stage's make, or the next case
# fails. Only the name is ever printed; the whole-line match keeps the value out of OUT.
saw() {
  local kv
  for kv in "$@"; do
    grep -qxF -- "$kv" "$TMP/stage-env.txt"
    fx "the stage did not get ${kv%%=*}" $?
  done
}
# chk <args...>: the real checker alone; sets OUT, RC.
chk() {
  OUT="$(cd "$TMP" && "$PY" -I -B "$CHECK" "$@" 2>&1)"
  RC=$?
}
# bare_export <dir> <out-dir> [uv export flags...]: bare uv export, no stage.
bare_export() {
  local d="$1" o="$2"
  shift 2
  mkdir -p "$o"
  (cd "$d" && "$UV" export --format pylock.toml --frozen --no-emit-project --no-config --offline --no-cache --no-python-downloads --quiet "$@" -o "$o/pylock.toml")
}

# mkproj.py DIR SPEC...: a fixture pyproject.toml and a matching hand-written
# uv.lock (text only). SPEC is [extra:<x>:|group:<g>:]name==version[;marker].
cat >"$TMP/bin/mkproj.py" <<'PYEOF'
import sys

d, specs = sys.argv[1], sys.argv[2:]
main: list[tuple[str, str, str]] = []
extras: dict[str, list[tuple[str, str, str]]] = {}
groups: dict[str, list[tuple[str, str, str]]] = {}
pkgs: dict[str, str] = {}
for spec in specs:
    kind, tag = "main", ""
    if spec.startswith(("extra:", "group:")):
        kind, tag, spec = spec.split(":", 2)
    req, _, marker = spec.partition(";")
    name, _, ver = req.strip().partition("==")
    item = (name, ver, marker.strip())
    pkgs[name] = ver
    if kind == "extra":
        extras.setdefault(tag, []).append(item)
    elif kind == "group":
        groups.setdefault(tag, []).append(item)
    else:
        main.append(item)


def req_str(n: str, v: str, m: str) -> str:
    return f'"{n}=={v}' + (f" ; {m}" if m else "") + '"'


def dep_ref(n: str, m: str) -> str:
    return f'    {{ name = "{n}"' + (f', marker = "{m}"' if m else "") + " },"


py = ['[project]', 'name = "fixture"', 'version = "0"', 'requires-python = ">=3.12"']
py.append("dependencies = [" + ", ".join(req_str(*i) for i in main) + "]")
if extras:
    py += ["", "[project.optional-dependencies]"]
    py += [f"{x} = [" + ", ".join(req_str(*i) for i in its) + "]" for x, its in extras.items()]
if groups:
    py += ["", "[dependency-groups]"]
    py += [f"{g} = [" + ", ".join(req_str(*i) for i in its) + "]" for g, its in groups.items()]
py += ["", "[tool.uv]", 'exclude-newer = "2 weeks"', ""]
open(f"{d}/pyproject.toml", "w").write("\n".join(py))

root = ["[[package]]", 'name = "fixture"', 'version = "0"', 'source = { virtual = "." }']
if main:
    root += ["dependencies = ["] + [dep_ref(n, m) for n, _, m in main] + ["]"]
if extras:
    root.append("")
    root.append("[package.optional-dependencies]")
    for x, its in extras.items():
        root += [f"{x} = ["] + [dep_ref(n, "") for n, _, _ in its] + ["]"]
if groups:
    root.append("")
    root.append("[package.dev-dependencies]")
    for g, its in groups.items():
        root += [f"{g} = ["] + [dep_ref(n, "") for n, _, _ in its] + ["]"]
dist = [(n, v, m) for n, v, m in main]
dist += [(n, v, f"extra == '{x}'") for x, its in extras.items() for n, v, _ in its]
root += ["", "[package.metadata]", "requires-dist = ["]
for n, v, m in dist:
    root.append(f'    {{ name = "{n}"' + (f', marker = "{m}"' if m else "") + f', specifier = "=={v}" }},')
root.append("]")
if extras:
    root.append("provides-extras = [" + ", ".join(f'"{x}"' for x in extras) + "]")
if groups:
    root += ["", "[package.metadata.requires-dev]"]
    for g, its in groups.items():
        root.append(f"{g} = [" + ", ".join(f'{{ name = "{n}", specifier = "=={v}" }}' for n, v, _ in its) + "]")
blocks = {"fixture": root}
for n, v in pkgs.items():
    blocks[n] = ["[[package]]", f'name = "{n}"', f'version = "{v}"', 'source = { registry = "https://pypi.org/simple" }']
head = ["version = 1", "revision = 3", 'requires-python = ">=3.12"', "", "[options]"]
head += ['exclude-newer = "0001-01-01T00:00:00Z"', 'exclude-newer-span = "P2W"']
out = head + [""]
for n in sorted(blocks):
    out += blocks[n] + [""]
open(f"{d}/uv.lock", "w").write("\n".join(out))
PYEOF

# fakesrv.py PORTFILE MODE [ARG]: a 127.0.0.1 server on a free port.
#   code N  - answer every request (CONNECT included) with HTTP N
#   hang    - accept and never answer;  drop - close without answering
#   osv     - answer every query with {} (a "clean" fake OSV)
#   index D - a fake Simple API: /<anything>/<name>/ serves D/<name>.json
#             ({"code", "type", "body" | "raw", "location"}), else 404
cat >"$TMP/bin/fakesrv.py" <<'PYEOF'
import http.server
import json
import os
import sys
import time

port_file, mode = sys.argv[1], sys.argv[2]
arg = sys.argv[3] if len(sys.argv) > 3 else ""
JSON_TYPE = "application/vnd.pypi.simple.v1+json"


class Handler(http.server.BaseHTTPRequestHandler):
    def log_message(self, *args: object) -> None:
        pass

    def send(self, code: int, body: bytes = b"", ctype: str = "", location: str = "") -> None:
        self.send_response(code)
        if ctype:
            self.send_header("Content-Type", ctype)
        if location:
            self.send_header("Location", location)
        self.send_header("Retry-After", "3600")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def any(self) -> None:
        size = int(self.headers.get("Content-Length") or 0)
        if size:
            self.rfile.read(size)
        if mode == "code":
            self.send(int(arg))
        elif mode == "hang":
            time.sleep(120)
        elif mode == "drop":
            self.close_connection = True
        elif mode == "osv":
            self.send(200, b"{}", "application/json")
        elif mode == "index":
            name = self.path.rstrip("/").rsplit("/", 1)[-1]
            path = os.path.join(arg, name + ".json")
            if not os.path.isfile(path):
                self.send(404, b"not found", "text/plain")
                return
            cfg = json.load(open(path))
            body = cfg["raw"].encode() if "raw" in cfg else json.dumps(cfg.get("body", {})).encode()
            self.send(cfg.get("code", 200), body, cfg.get("type", JSON_TYPE), cfg.get("location", ""))

    do_GET = do_POST = do_CONNECT = any


server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
server.daemon_threads = True
with open(port_file + ".tmp", "w") as handle:
    handle.write(str(server.server_address[1]))
os.replace(port_file + ".tmp", port_file)
server.serve_forever()
PYEOF

PORT=""
start_srv() { # start_srv <id> <mode> [arg]: sets PORT
  local pf="$TMP/srv-$1.port" i
  "$PY" -I "$TMP/bin/fakesrv.py" "$pf" "$2" "${3:-}" >/dev/null 2>&1 &
  PIDS+=("$!")
  for i in $(seq 100); do
    [ -s "$pf" ] && break
    sleep 0.1
  done
  PORT="$(cat "$pf" 2>/dev/null)"
  if [ -z "$PORT" ]; then
    echo "audit-gate-test: fake server $1 did not start" >&2
    exit 1
  fi
}

# fixture <name> <spec...>: a project holding a copy of the real checker and
# .venv -> the real .venv; prints its path.
fixture() {
  local d="$TMP/fx/$1"
  shift
  mkdir -p "$d/tools/prism"
  cp "$CHECK" "$d/tools/prism/audit-check.py"
  ln -s "$ROOT/.venv" "$d/.venv"
  "$PY" -I "$TMP/bin/mkproj.py" "$d" "$@"
  printf '%s\n' "$d"
}
# venv_dir <fixture>: replace the .venv symlink with a directory holding
# python -> the real interpreter (the caller adds bin/pip-audit).
venv_dir() {
  rm -f "$1/.venv"
  mkdir -p "$1/.venv/bin"
  ln -s "$ROOT/.venv/bin/python" "$1/.venv/bin/python"
}

OK_LINE="audit: OK - pip-audit $PIN (OSV) + PEP 792: uv.lock fresh, every locked package audited, no known advisories, every project active (no ignore list)"
FAIL_LINE="audit: FAIL - pip-audit $PIN (OSV) or the PEP 792 status check failed"
VULN="requests==2.31.0"
CLEAN="idna==3.20"

VFX="$(fixture vuln "$VULN")"
CFX="$(fixture clean "$CLEAN")"

# 01 config shape: pins agree; the cooldown; the recipe's fixed flags.
RECIPE="$(sed -n '/^audit:/,/^$/p' "$MAKEFILE")"
LOCKPIN="$("$PY" -I -c 'import sys, tomllib; print([p["version"] for p in tomllib.load(open(sys.argv[1], "rb"))["package"] if p["name"] == "pip-audit"][0])' "$ROOT/uv.lock" 2>/dev/null)"
PYPIN="$("$PY" -I -c 'import sys, tomllib; print([d.split("==")[1] for d in tomllib.load(open(sys.argv[1], "rb"))["project"]["optional-dependencies"]["dev"] if d.startswith("pip-audit==")][0])' "$ROOT/pyproject.toml" 2>/dev/null)"
[ "$PIN" = 2.10.1 ] && [ "$LOCKPIN" = "$PIN" ] && [ "$PYPIN" = "$PIN" ]
check "01a pip-audit pin $PIN agrees: Makefile, pyproject.toml dev extra, uv.lock" $?
SPAN="$("$PY" -I -c 'import sys, tomllib; print(tomllib.load(open(sys.argv[1], "rb"))["tool"]["uv"]["exclude-newer"], tomllib.load(open(sys.argv[2], "rb"))["options"]["exclude-newer-span"])' "$ROOT/pyproject.toml" "$ROOT/uv.lock" 2>/dev/null)"
[ "$SPAN" = "2 weeks P2W" ]
check "01b cooldown: pyproject.toml exclude-newer = \"2 weeks\", uv.lock exclude-newer-span = P2W" $?
ok=0
[ "$OSV_URL" = "https://api.osv.dev/v1/query" ] && [ "$INDEX_URL" = "https://pypi.org/simple/" ] || ok=1
for want in '--vulnerability-service osv --osv-url "$(AUDIT_OSV_URL)"' '--locked --strict' '--cache-dir "$$tmp/cache"' \
  'lock --check --offline --no-cache' '--frozen --all-extras --all-groups --no-emit-project --no-config' \
  'report uv.lock' 'status uv.lock "$(AUDIT_INDEX_URL)"' 'PIP_[A-Za-z0-9_]*\|UV_[A-Za-z0-9_]*\|PYTHON[A-Za-z0-9_]*' \
  'unset REQUESTS_CA_BUNDLE CURL_CA_BUNDLE SSL_CERT_FILE SSL_CERT_DIR'; do
  grep -qF -- "$want" <<<"$RECIPE" || {
    ok=1
    echo "        recipe lacks: $want"
  }
done
! grep -q -- '--ignore-vuln' < <(grep -v '^[[:space:]]*#' "$MAKEFILE") || ok=1
check "01c recipe: OSV and the index pinned, --strict, fresh cache, lock check, frozen export, env scrub, no --ignore-vuln" $ok
group_end 01

# 02 a known-vulnerable pin (text fixture, never installed) blocks.
run_audit "$VFX"
expect "02 requests 2.31.0 blocks with its advisories" block \
  "advisory: requests 2.31.0" "CVE-2024-35195" "known advisories in 1 locked package" "$FAIL_LINE"
group_end 02

# 03 a clean fixture passes.
run_audit "$CFX"
expect "03 a clean lock passes" pass "audit-check: report OK - 1 locked package audited" \
  "audit-check: status OK - 1 locked project is PEP 792 active on $INDEX_URL" "$OK_LINE"
group_end 03

# 04 a vulnerable package behind a marker false on this host is audited.
MFX="$(fixture marker "$VULN;sys_platform == 'win32'")"
run_audit "$MFX"
grep -qF "sys_platform == 'win32'" "$MFX/uv.lock"
fx "the lock has no win32 marker" $?
expect "04a a win32-only requests 2.31.0 blocks (pylock audits every marker)" block "advisory: requests 2.31.0" "$FAIL_LINE"
(cd "$MFX" && "$UV" export --format requirements-txt --frozen --all-extras --all-groups --no-emit-project --no-config --offline --no-cache --no-python-downloads --quiet -o "$TMP/marker-req.txt")
OUT="$("$PA" -r "$TMP/marker-req.txt" --disable-pip --no-deps --strict -s osv --progress-spinner off --cache-dir "$TMP/c04" 2>&1)"
RC=$?
expect "04b companion: requirements mode passes it unaudited" pass "No known vulnerabilities found"
group_end 04

# 05/06 a vulnerable package only in an optional extra, or only in a group.
EFX="$(fixture extra "$CLEAN" "extra:ex:$VULN")"
run_audit "$EFX"
grep -qF 'ex = ["requests==2.31.0"]' "$EFX/pyproject.toml"
fx "requests is not only in an extra" $?
expect "05a requests 2.31.0 only in an optional extra blocks" block "advisory: requests 2.31.0" "$FAIL_LINE"
bare_export "$EFX" "$TMP/e05"
grep -q '^name = "requests"' "$TMP/e05/pylock.toml"
check "05b companion: an export without --all-extras omits it" "$((1 - $?))"
group_end 05
GFX="$(fixture group "$CLEAN" "group:grp:$VULN")"
run_audit "$GFX"
grep -qF 'grp = ["requests==2.31.0"]' "$GFX/pyproject.toml"
fx "requests is not only in a group" $?
expect "06a requests 2.31.0 only in a dependency group blocks" block "advisory: requests 2.31.0" "$FAIL_LINE"
bare_export "$GFX" "$TMP/e06" --all-extras
grep -q '^name = "requests"' "$TMP/e06/pylock.toml"
check "06b companion: an export without --all-groups omits it" "$((1 - $?))"
group_end 06

# 07 a stale lock blocks; 08 a missing lock fails.
SFX="$(fixture stale "$CLEAN")"
sed -i 's/^dependencies = \["idna==3.20"\]/dependencies = ["idna==3.20", "six==1.17.0"]/' "$SFX/pyproject.toml"
run_audit "$SFX"
expect "07a a lock stale against pyproject.toml blocks" block "audit: FAIL - uv.lock is missing or stale against pyproject.toml"
bare_export "$SFX" "$TMP/e07" --all-extras --all-groups
RC=$?
OUT="$(cat "$TMP/e07/pylock.toml" 2>/dev/null)"
grep -qF '"six==1.17.0"' "$SFX/pyproject.toml"
fx "pyproject.toml has no new dependency, so the lock is not stale" $?
expect "07b companion: the frozen export alone exits 0 on it" pass 'name = "idna"'
grep -qF '"six==1.17.0"' "$SFX/pyproject.toml"
fx "pyproject.toml has no new dependency, so the lock is not stale" $?
absent "07c companion: ... and silently omits the new dependency" 'name = "six"'
group_end 07
NFX="$(fixture nolock "$CLEAN")"
rm -f "$NFX/uv.lock"
run_audit "$NFX"
expect "08 a missing uv.lock fails" block "audit: FAIL - uv.lock is missing or stale"
group_end 08

# 09 locked-set shape (checker): non-PyPI sources and root count fail.
L="$TMP/l09"
mkdir -p "$L"
mkl() { # mkl <file> <extra package block>: a lock with a root, idna and the block
  printf 'version = 1\nrevision = 3\n\n[[package]]\nname = "fixture"\nversion = "0"\nsource = { virtual = "." }\n\n[[package]]\nname = "idna"\nversion = "3.20"\nsource = { registry = "https://pypi.org/simple" }\n\n%b' "$2" >"$1"
}
mkl "$L/git.lock" '[[package]]\nname = "gitdep"\nversion = "1.0"\nsource = { git = "https://example.invalid/gitdep.git?rev=v1#0000000000000000000000000000000000000000" }\n'
mkl "$L/index.lock" '[[package]]\nname = "otherdep"\nversion = "1.0"\nsource = { registry = "https://example.invalid/simple" }\n'
mkl "$L/path.lock" '[[package]]\nname = "pathdep"\nversion = "1.0"\nsource = { directory = "../pathdep" }\n'
mkl "$L/noversion.lock" '[[package]]\nname = "nover"\nsource = { registry = "https://pypi.org/simple" }\n'
mkl "$L/tworoots.lock" '[[package]]\nname = "member"\nversion = "0"\nsource = { editable = "." }\n'
printf 'version = 1\nrevision = 3\n\n[[package]]\nname = "idna"\nversion = "3.20"\nsource = { registry = "https://pypi.org/simple" }\n' >"$L/noroot.lock"
printf 'version = 2\nrevision = 3\n' >"$L/v2.lock"
printf 'not = [toml\n' >"$L/garbled.lock"
for c in "git:gitdep comes from" "index:otherdep comes from" "path:pathdep comes from" "noversion:nover has no version" \
  "tworoots:expected exactly one root project" "noroot:expected exactly one root project" "v2:lock version 2 is not 1" "garbled:cannot read the lock"; do
  f="${c%%:*}"
  m="${c#*:}"
  chk status "$L/$f.lock" "$INDEX_URL"
  expect "09 status: $f lock fails ($m)" block "audit-check: FAIL - " "$m"
  chk report "$L/$f.lock" "$TMP/none.json" 0
  expect "09 report: $f lock fails ($m)" block "$m"
done
group_end 09

# 10 PEP 792 status against a local fake index (checker; deterministic).
IDX="$TMP/index"
mkdir -p "$IDX"
J='"application/vnd.pypi.simple.v1+json"'
st() { # st <name> <json config>
  printf '%s\n' "$2" >"$IDX/$1.json"
}
okbody() { printf '{"meta": {"api-version": "%s"}, "name": "%s"%s}' "$1" "$2" "${3:+, \"project-status\": $3}"; }
st fx-active "{\"body\": $(okbody 1.4 fx-active '{"status": "active"}')}"
st fx-nostatus "{\"body\": $(okbody 1.4 fx-nostatus)}"
st fx-later "{\"body\": $(okbody 1.5 fx-later '{"status": "active"}')}"
st fx-archived "{\"body\": $(okbody 1.4 fx-archived '{"status": "archived", "reason": "no longer maintained"}')}"
st fx-deprecated "{\"body\": $(okbody 1.4 fx-deprecated '{"status": "deprecated"}')}"
st fx-quarantined "{\"body\": $(okbody 1.4 fx-quarantined '{"status": "quarantined"}')}"
st fx-unknown "{\"body\": $(okbody 1.4 fx-unknown '{"status": "frozen"}')}"
st fx-oldapi "{\"body\": $(okbody 1.3 fx-oldapi)}"
st fx-v2api "{\"body\": $(okbody 2.0 fx-v2api '{"status": "active"}')}"
st fx-html "{\"type\": \"text/html\", \"raw\": \"<html></html>\"}"
st fx-err500 "{\"code\": 500, \"raw\": \"oops\"}"
st fx-garbled "{\"type\": $J, \"raw\": \"{not json\"}"
st fx-wrongname "{\"body\": $(okbody 1.4 other-project '{"status": "active"}')}"
st fx-redirect "{\"code\": 302, \"raw\": \"\", \"location\": \"/simple/fx-active/\"}"
start_srv index index "$IDX"
FAKE_INDEX="http://127.0.0.1:$PORT/simple/"
lock_of() { # lock_of <file> <name...>: a lock pinning each name at 1.0
  local f="$1" n
  shift
  printf 'version = 1\nrevision = 3\n\n[[package]]\nname = "fixture"\nversion = "0"\nsource = { virtual = "." }\n' >"$f"
  for n in "$@"; do printf '\n[[package]]\nname = "%s"\nversion = "1.0"\nsource = { registry = "https://pypi.org/simple" }\n' "$n" >>"$f"; done
}
lock_of "$TMP/l10-ok.lock" fx-active fx-nostatus fx-later
chk status "$TMP/l10-ok.lock" "$FAKE_INDEX"
expect "10a active, an absent status (the PEP 792 default) and API 1.5 pass" pass "audit-check: status OK - 3 locked projects are PEP 792 active"
lock_of "$TMP/l10-bad.lock" fx-active fx-archived fx-deprecated fx-quarantined fx-unknown fx-oldapi fx-v2api fx-html fx-err500 fx-garbled fx-wrongname fx-redirect fx-missing
chk status "$TMP/l10-bad.lock" "$FAKE_INDEX"
expect "10b every non-active or unverifiable answer blocks" block \
  "fx-archived: PEP 792 status archived (reason: no longer maintained)" \
  "fx-deprecated: PEP 792 status deprecated" "fx-quarantined: PEP 792 status quarantined" \
  "fx-unknown: unknown PEP 792 status 'frozen'" "fx-oldapi: cannot verify" "Simple API version '1.3'" \
  "fx-v2api: cannot verify" "Simple API version '2.0'" "fx-html: cannot verify" "answered 'text/html'" \
  "fx-err500: cannot verify - the index answered HTTP 500" "fx-garbled: cannot verify" "malformed JSON" \
  "fx-wrongname: cannot verify" "describes 'other-project'" "fx-redirect: cannot verify" "redirected to" \
  "fx-missing: cannot verify - the index answered HTTP 404" "audit-check: FAIL - 12 of 13 locked projects are not verifiably PEP 792 active"
absent "10c ... and the active project is not reported" "status: fx-active"
start_srv hang-index hang
lock_of "$TMP/l10-hang.lock" fx-hang
chk status "$TMP/l10-hang.lock" "http://127.0.0.1:$PORT/simple/"
expect "10d an index that never answers fails (timeout)" block "fx-hang: cannot verify" "timed out"
for bad in "ftp://example.invalid/simple/" "https://pypi.org/simple" "https://pypi.org/simple/?x=1/"; do
  chk status "$TMP/l10-ok.lock" "$bad"
  [ "$RC" -eq 2 ]
  check "10e a malformed index URL is a usage error: $bad" $?
done
group_end 10

# 11 live: an archived project on PyPI blocks the real recipe.
LIVE="$("$PY" -I -c 'import json, sys, urllib.request
r = urllib.request.Request("https://pypi.org/simple/typed-ast/", headers={"Accept": "application/vnd.pypi.simple.v1+json"})
print(json.load(urllib.request.urlopen(r, timeout=15)).get("project-status", {}).get("status", "active"))' 2>&1)"
if [ "$LIVE" != archived ]; then
  fail "11 STALE FIXTURE: typed-ast's live PEP 792 status is '$LIVE', not archived; pick another archived project (never skip)"
else
  AFX="$(fixture archived "typed-ast==1.5.5")"
  run_audit "$AFX"
  expect "11 live: typed-ast (archived on PyPI) blocks the real recipe" block "status: typed-ast: PEP 792 status archived" \
    "audit-check: FAIL - 1 of 1 locked project is not verifiably PEP 792 active" "$FAIL_LINE"
fi
group_end 11

# 12-16 the service unreachable, rate-limited, erroring, dropping, hanging.
run_audit "$CFX" HTTPS_PROXY=http://127.0.0.1:9 https_proxy=http://127.0.0.1:9
expect "12 the network unreachable (proxy on a closed port) fails" block "ProxyError" \
  "pip-audit wrote no report (exit 1)" "status: idna: cannot verify" "$FAIL_LINE"
group_end 12
start_srv p429 code 429
run_audit "$CFX" HTTPS_PROXY="http://127.0.0.1:$PORT" https_proxy="http://127.0.0.1:$PORT"
expect "13 rate-limited (429) fails" block "OSError('Tunnel connection failed: 429 Too Many Requests')" "pip-audit wrote no report (exit 1)" \
  "status: idna: cannot verify - ${INDEX_URL}idna/ failed: Tunnel connection failed: 429 Too Many Requests" "$FAIL_LINE"
group_end 13
start_srv p503 code 503
run_audit "$CFX" HTTPS_PROXY="http://127.0.0.1:$PORT" https_proxy="http://127.0.0.1:$PORT"
expect "14 a service error (503) fails" block "OSError('Tunnel connection failed: 503 Service Unavailable')" "pip-audit wrote no report (exit 1)" \
  "status: idna: cannot verify - ${INDEX_URL}idna/ failed: Tunnel connection failed: 503 Service Unavailable" "$FAIL_LINE"
group_end 14
start_srv pdrop drop
run_audit "$CFX" HTTPS_PROXY="http://127.0.0.1:$PORT" https_proxy="http://127.0.0.1:$PORT"
expect "15 a dropped connection fails" block "RemoteDisconnected('Remote end closed connection without response')" "pip-audit wrote no report (exit 1)" \
  "status: idna: cannot verify - ${INDEX_URL}idna/ failed: Remote end closed connection without response" "$FAIL_LINE"
group_end 15
start_srv phang hang
run_audit "$CFX" HTTPS_PROXY="http://127.0.0.1:$PORT" https_proxy="http://127.0.0.1:$PORT"
expect "16 a service that never answers fails (timeout)" block "Timeout" "pip-audit wrote no report (exit 1)" "status: idna: cannot verify" "$FAIL_LINE"
group_end 16

# 17-22 fail-closed on missing or wrong tools.
F="$(fixture nopa "$CLEAN")"
venv_dir "$F"
run_audit "$F"
expect "17 no .venv/bin/pip-audit fails" block "audit: FAIL - .venv/bin/pip-audit not found; install the locked dev tools: make dev"
group_end 17
for v in 2.10.0 ""; do
  F="$(fixture "wrongpa$v" "$CLEAN")"
  venv_dir "$F"
  printf '#!/bin/sh\n[ -n "%s" ] && echo "pip-audit %s"\nexit 0\n' "$v" "$v" >"$F/.venv/bin/pip-audit"
  chmod +x "$F/.venv/bin/pip-audit"
  run_audit "$F"
  expect "18 pip-audit reporting version '$v' fails" block "audit: FAIL - .venv/bin/pip-audit reports version '$v'; the pinned version is $PIN"
done
group_end 18
run_audit "$CFX" PATH=/usr/bin:/bin HOME="$TMP/home-nouv"
expect "19 no uv on PATH or in ~/.local/bin fails" block "audit: FAIL - uv not found on PATH or in $TMP/home-nouv/.local/bin"
group_end 19
mkdir -p "$TMP/fakeuv"
printf '#!/bin/sh\necho "uv 0.13.0 (fake)"\n' >"$TMP/fakeuv/uv"
chmod +x "$TMP/fakeuv/uv"
run_audit "$CFX" PATH="$TMP/fakeuv:/usr/bin:/bin"
expect "20 uv reporting another version fails" block "audit: FAIL - $TMP/fakeuv/uv reports version '0.13.0'; the pinned version is $UVPIN"
group_end 20
F="$(fixture nopython "$CLEAN")"
rm -f "$F/.venv"
mkdir -p "$F/.venv/bin"
ln -s "$PA" "$F/.venv/bin/pip-audit"
run_audit "$F"
expect "21 no .venv/bin/python fails" block "audit: FAIL - .venv/bin/python not found"
group_end 21
F="$(fixture nocheck "$CLEAN")"
rm -f "$F/tools/prism/audit-check.py"
run_audit "$F"
expect "22 no checker fails" block "audit: FAIL - tools/prism/audit-check.py not found"
group_end 22

# 23 a report that does not cover the locked set fails the recipe.
F="$(fixture dropped "$CLEAN" "certifi==2026.10.19")"
venv_dir "$F"
cat >"$F/.venv/bin/pip-audit" <<EOF
#!/usr/bin/env bash
"$PA" "\$@"; rc=\$?
out=""; prev=""
for a in "\$@"; do [ "\$prev" = --output ] && out="\$a"; prev="\$a"; done
if [ -n "\$out" ] && [ -f "\$out" ]; then
  "$PY" -I -c 'import json, sys; p = sys.argv[1]; d = json.load(open(p)); d["dependencies"] = [x for x in d["dependencies"] if x["name"] != "idna"]; json.dump(d, open(p, "w"))' "\$out"
fi
exit \$rc
EOF
chmod +x "$F/.venv/bin/pip-audit"
run_audit "$F"
expect "23 a report missing a locked package fails" block \
  "audit-check: FAIL - idna 3.20 is in uv.lock but not in the pip-audit report: the report does not cover the locked set" "$FAIL_LINE"
group_end 23

# 24 report phase (checker): every inconsistency fails.
R="$TMP/r24"
mkdir -p "$R"
lock_of "$R/two.lock" alpha beta
rep() { printf '{"dependencies": [%s], "fixes": []}\n' "$2" >"$R/$1.json"; }
A='{"name": "alpha", "version": "1.0", "vulns": []}'
B='{"name": "beta", "version": "1.0", "vulns": []}'
V='{"name": "beta", "version": "1.0", "vulns": [{"id": "PYSEC-0000-1", "fix_versions": ["1.1"], "aliases": ["CVE-0000-1"]}, {"id": "PYSEC-0000-1", "fix_versions": ["1.1"], "aliases": ["CVE-0000-1"]}]}'
rep ok "$A, $B"
rep missing "$A"
rep extra "$A, $B, {\"name\": \"gamma\", \"version\": \"1.0\", \"vulns\": []}"
rep wrongver "$A, {\"name\": \"beta\", \"version\": \"0.9\", \"vulns\": []}"
rep skipped "$A, {\"name\": \"beta\", \"skip_reason\": \"Dependency not found on PyPI\"}"
rep vuln "$A, $V"
printf '{"dependencies": [' >"$R/garbled.json"
chk report "$R/two.lock" "$R/ok.json" 0
expect "24a a report covering exactly the locked set, exit 0, passes" pass "audit-check: report OK - 2 locked packages audited, no known advisories"
chk report "$R/two.lock" "$R/missing.json" 0
expect "24b a locked package missing from the report fails" block "beta 1.0 is in uv.lock but not in the pip-audit report"
chk report "$R/two.lock" "$R/extra.json" 0
expect "24c a package the lock does not pin fails" block "gamma 1.0 is in the pip-audit report but uv.lock does not pin it"
chk report "$R/two.lock" "$R/wrongver.json" 0
expect "24d a wrong version fails" block "beta 1.0 is in uv.lock but not in the pip-audit report" "beta 0.9 is in the pip-audit report"
chk report "$R/two.lock" "$R/skipped.json" 0
expect "24e a skipped package fails" block "pip-audit skipped beta: Dependency not found on PyPI"
chk report "$R/two.lock" "$R/vuln.json" 1
[ "$(grep -o '"id": "PYSEC-0000-1"' "$R/vuln.json" | wc -l)" -eq 2 ]
fx "the fixture does not repeat the advisory" $?
expect "24f an advisory fails, listed once" block "advisory: beta 1.0  PYSEC-0000-1  aliases: CVE-0000-1  fix: 1.1" \
  "audit-check: FAIL - 1 known advisory in 1 locked package"
[ "$(printf '%s\n' "$OUT" | grep -c 'advisory: beta')" -eq 1 ]
[ "$(grep -o '"id": "PYSEC-0000-1"' "$R/vuln.json" | wc -l)" -eq 2 ]
fx "the fixture does not repeat the advisory" $?
check "24g ... a repeated advisory is listed once" $?
chk report "$R/two.lock" "$R/vuln.json" 0
expect "24h exit 0 with advisories in the report fails" block "pip-audit exited 0 but its report lists advisories"
chk report "$R/two.lock" "$R/ok.json" 1
expect "24i exit 1 with no advisory (the audit did not finish) fails" block "pip-audit exited 1 but its report lists no advisory"
chk report "$R/two.lock" "$R/absent.json" 1
expect "24j no report fails" block "pip-audit wrote no report (exit 1)"
chk report "$R/two.lock" "$R/garbled.json" 0
expect "24k a garbled report fails" block "unreadable pip-audit report"
for args in "report $R/two.lock $R/ok.json x" "report $R/two.lock" "status $R/two.lock" "nonsense"; do
  # shellcheck disable=SC2086
  chk $args
  [ "$RC" -eq 2 ]
  check "24l usage error exits 2: $args" $?
done
group_end 24

# 25 env cannot pick the service or the OSV URL.
start_srv osv osv
FAKE_OSV="http://127.0.0.1:$PORT/v1/query"
for svc in osv pypi esms; do
  run_audit "$VFX" PIP_AUDIT_VULNERABILITY_SERVICE="$svc" PIP_AUDIT_OSV_URL="$FAKE_OSV"
  saw PIP_AUDIT_VULNERABILITY_SERVICE="$svc" PIP_AUDIT_OSV_URL="$FAKE_OSV"
  expect "25a PIP_AUDIT_VULNERABILITY_SERVICE=$svc + PIP_AUDIT_OSV_URL=<fake clean OSV> still blocks" block "advisory: requests 2.31.0" "CVE-2024-35195"
done
bare_export "$VFX" "$TMP/e25" --all-extras --all-groups
OUT="$(env PIP_AUDIT_VULNERABILITY_SERVICE=osv PIP_AUDIT_OSV_URL="$FAKE_OSV" "$PA" --locked --strict --progress-spinner off --cache-dir "$TMP/c25" "$TMP/e25" 2>&1)"
RC=$?
expect "25b companion: bare pip-audit with that env passes the vulnerable pin" pass "No known vulnerabilities found"
group_end 25

# 26 a recording wrapper: no PIP_* variable reaches pip-audit, its argv
# carries the pinned service and URL, and PIP_AUDIT_OUTPUT writes nothing.
F="$(fixture recorded "$CLEAN")"
venv_dir "$F"
REC="$TMP/rec26.log"
cat >"$F/.venv/bin/pip-audit" <<EOF
#!/usr/bin/env bash
{ printf 'argv:'; printf ' %s' "\$@"; printf '\n'; env | sed -n 's/^\(PIP_[A-Za-z0-9_]*\)=.*/env: \1/p'; } >>"$REC"
exec "$PA" "\$@"
EOF
chmod +x "$F/.venv/bin/pip-audit"
run_audit "$F" PIP_AUDIT_FORMAT=markdown PIP_AUDIT_VULNERABILITY_SERVICE=pypi PIP_AUDIT_OSV_URL="$FAKE_OSV" \
  PIP_AUDIT_OUTPUT="$F/leak.txt" PIP_AUDIT_LOGLEVEL=CRITICAL PIP_AUDIT_DESC=on PIP_AUDIT_PROGRESS_SPINNER=on \
  PIP_INDEX_URL=http://127.0.0.1:9/simple PIP_NO_CACHE_DIR=1
saw26() {
  saw PIP_AUDIT_FORMAT=markdown PIP_AUDIT_VULNERABILITY_SERVICE=pypi PIP_AUDIT_OSV_URL="$FAKE_OSV" PIP_AUDIT_OUTPUT="$F/leak.txt" \
    PIP_AUDIT_LOGLEVEL=CRITICAL PIP_AUDIT_DESC=on PIP_AUDIT_PROGRESS_SPINNER=on PIP_INDEX_URL=http://127.0.0.1:9/simple PIP_NO_CACHE_DIR=1
}
saw26
expect "26a the stage passes the clean lock under hostile PIP_* settings" pass "$OK_LINE"
OUT="$(cat "$REC" 2>/dev/null)"
saw26
expect "26b pip-audit was run with the pinned service and URL" pass "--vulnerability-service osv --osv-url $OSV_URL" "--version"
saw26
absent "26c no PIP_* variable reached pip-audit, and no --ignore-vuln" "env: PIP_" "--ignore-vuln"
saw26
[ ! -e "$F/leak.txt" ]
check "26d PIP_AUDIT_OUTPUT wrote nothing" $?
group_end 26

# 27 CA bundles cannot be swapped.
: >"$TMP/empty-ca.pem"
mkdir -p "$TMP/empty-ca-dir"
run_audit "$CFX" REQUESTS_CA_BUNDLE="$TMP/empty-ca.pem" CURL_CA_BUNDLE="$TMP/empty-ca.pem" SSL_CERT_FILE="$TMP/empty-ca.pem" SSL_CERT_DIR="$TMP/empty-ca-dir"
saw REQUESTS_CA_BUNDLE="$TMP/empty-ca.pem" CURL_CA_BUNDLE="$TMP/empty-ca.pem" SSL_CERT_FILE="$TMP/empty-ca.pem" SSL_CERT_DIR="$TMP/empty-ca-dir"
expect "27a REQUESTS_CA_BUNDLE, CURL_CA_BUNDLE, SSL_CERT_FILE and SSL_CERT_DIR are inert" pass "$OK_LINE"
bare_export "$CFX" "$TMP/e27" --all-extras --all-groups
OUT="$(env REQUESTS_CA_BUNDLE="$TMP/empty-ca.pem" "$PA" --locked --strict -s osv --progress-spinner off --cache-dir "$TMP/c27" "$TMP/e27" 2>&1)"
RC=$?
expect "27b companion: REQUESTS_CA_BUNDLE reaches bare pip-audit's TLS" block "SSLError"
OUT="$(env CURL_CA_BUNDLE="$TMP/empty-ca.pem" "$PA" --locked --strict -s osv --progress-spinner off --cache-dir "$TMP/c27b" "$TMP/e27" 2>&1)"
RC=$?
expect "27c companion: CURL_CA_BUNDLE reaches bare pip-audit's TLS" block "SSLError"
OUT="$(cd "$TMP" && env SSL_CERT_FILE="$TMP/empty-ca.pem" SSL_CERT_DIR="$TMP/empty-ca-dir" "$PY" -I -B "$CHECK" status "$CFX/uv.lock" "$INDEX_URL" 2>&1)"
RC=$?
expect "27d companion: SSL_CERT_FILE reaches the bare checker's TLS" block "idna: cannot verify" "CERTIFICATE_VERIFY_FAILED"
group_end 27

# 28 PYTHONPATH cannot plant a fake pip_audit.
mkdir -p "$TMP/pp/pip_audit"
: >"$TMP/pp/pip_audit/__init__.py"
printf 'import sys\n\n\ndef audit():\n    print("fake: No known vulnerabilities found", file=sys.stderr)\n    sys.exit(0)\n' >"$TMP/pp/pip_audit/_cli.py"
run_audit "$VFX" PYTHONPATH="$TMP/pp"
saw PYTHONPATH="$TMP/pp"
expect "28a a fake pip_audit on PYTHONPATH is inert" block "advisory: requests 2.31.0"
saw PYTHONPATH="$TMP/pp"
absent "28b ... and never ran" "fake: No known vulnerabilities found"
OUT="$(env PYTHONPATH="$TMP/pp" "$PA" --locked --strict -s osv --progress-spinner off --cache-dir "$TMP/c28" "$TMP/e25" 2>&1)"
RC=$?
expect "28c companion: bare pip-audit runs the fake and passes" pass "fake: No known vulnerabilities found"
group_end 28

# 29 UV_* cannot swap the lock, skip the check or change the cooldown.
run_audit "$VFX" UV_PROJECT="$CFX"
saw UV_PROJECT="$CFX"
expect "29a UV_PROJECT=<a clean project> is inert: the fixture's own lock blocks" block "advisory: requests 2.31.0"
bare_export "$VFX" "$TMP/e29"
OUT="$(cd "$VFX" && env UV_PROJECT="$CFX" "$UV" export --format pylock.toml --frozen --all-extras --all-groups --no-emit-project --no-config --offline --no-cache --no-python-downloads --quiet -o "$TMP/e29/pylock.toml" 2>&1; cat "$TMP/e29/pylock.toml")"
RC=$?
expect "29b companion: bare uv export follows UV_PROJECT to the clean lock" pass 'name = "idna"'
absent "29c ... and drops requests" 'name = "requests"'
run_audit "$SFX" UV_FROZEN=1 UV_LOCKED=0 UV_NO_CONFIG=1
saw UV_FROZEN=1 UV_LOCKED=0 UV_NO_CONFIG=1
expect "29d UV_FROZEN / UV_LOCKED / UV_NO_CONFIG cannot pass a stale lock" block "uv.lock is missing or stale"
run_audit "$CFX" UV_EXCLUDE_NEWER="1 week" UV_NO_CONFIG=1 UV_OFFLINE=0 UV_CACHE_DIR="$TMP/uvcache-hostile"
saw UV_EXCLUDE_NEWER="1 week" UV_NO_CONFIG=1 UV_OFFLINE=0 UV_CACHE_DIR="$TMP/uvcache-hostile"
expect "29e UV_EXCLUDE_NEWER / UV_NO_CONFIG / UV_CACHE_DIR cannot make the gate flaky" pass "$OK_LINE"
saw UV_EXCLUDE_NEWER="1 week" UV_NO_CONFIG=1 UV_OFFLINE=0 UV_CACHE_DIR="$TMP/uvcache-hostile"
[ ! -e "$TMP/uvcache-hostile" ]
check "29f ... and UV_CACHE_DIR was never used" $?
OUT="$(cd "$CFX" && env UV_EXCLUDE_NEWER="1 week" "$UV" lock --check --offline --no-cache --no-python-downloads --quiet 2>&1)"
RC=$?
expect "29g companion: UV_EXCLUDE_NEWER reaches bare uv lock --check" block "No solution found"
group_end 29

# 30 a poisoned pip-audit cache cannot hide an advisory.
P="$TMP/poison/pip-audit"
mkdir -p "$P"
bare_export "$CFX" "$TMP/e30c" --all-extras --all-groups
"$PA" --locked -s pypi --progress-spinner off --cache-dir "$P" "$TMP/e30c" >/dev/null 2>&1
"$PA" --locked -s pypi --progress-spinner off --cache-dir "$P" "$TMP/e25" >/dev/null 2>&1
"$PY" -I -c 'import hashlib, os, sys
def path(u):
    h = hashlib.sha224(u.encode()).hexdigest()
    return os.path.join(sys.argv[1], *h[:5], h)
s, d = path("https://pypi.org/pypi/idna/3.20/json"), path("https://pypi.org/pypi/requests/2.31.0/json")
open(d, "wb").write(open(s, "rb").read())' "$P"
OUT="$("$PA" --locked --strict -s pypi --progress-spinner off --cache-dir "$P" "$TMP/e25" 2>&1)"
RC=$?
expect "30a companion: the poisoned cache hides the advisory from bare pip-audit" pass "No known vulnerabilities found"
mkdir -p "$TMP/home30"
OUT="$(env HOME="$TMP/home30" XDG_CACHE_HOME="$TMP/poison" "$PA" --locked --strict -s pypi --progress-spinner off "$TMP/e25" 2>&1)"
RC=$?
expect "30d companion: XDG_CACHE_HOME sends bare pip-audit's default cache to the poison" pass "No known vulnerabilities found"
PSTATE="$(tree_state "$TMP/poison")"
run_audit "$VFX" PIP_CACHE_DIR="$P" XDG_CACHE_HOME="$TMP/poison"
saw PIP_CACHE_DIR="$P" XDG_CACHE_HOME="$TMP/poison"
expect "30b the stage ignores a poisoned PIP_CACHE_DIR / XDG_CACHE_HOME" block "advisory: requests 2.31.0" "CVE-2024-35195"
saw PIP_CACHE_DIR="$P" XDG_CACHE_HOME="$TMP/poison"
[ "$(tree_state "$TMP/poison")" = "$PSTATE" ]
check "30c ... and never touches it" $?
group_end 30

# 31 the stage writes nothing: not to HOME, TMPDIR or the fixture.
mkdir -p "$TMP/home-empty"
FBEFORE="$(tree_state "$CFX")"
run_audit "$CFX" HOME="$TMP/home-empty"
saw HOME="$TMP/home-empty"
expect "31a a clean run under an empty HOME passes" pass "$OK_LINE"
saw HOME="$TMP/home-empty"
[ -z "$(find "$TMP/home-empty" -mindepth 1 -print -quit)" ]
check "31b nothing was written under HOME (no pip or pip-audit cache)" $?
[ -z "$(find "$STAGE_TMP" -mindepth 1 -print -quit)" ]
check "31c TMPDIR is empty after every stage run (the EXIT trap removed the temp dir)" $?
[ "$(tree_state "$CFX")" = "$FBEFORE" ]
check "31d the fixture tree is unchanged" $?
group_end 31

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
grep -qF 'body ended=0' <<<"$OUT"
fx "the copy's body did not abort" $?
guard_blocks "guard-c an aborted loop whose check still runs fails the completion case"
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
guard_run fxl < <(printf 'fx "planted" 1\npass "after the planted break"\npass "the case after that"\n'; guard_body "")
if [ "$RC" -ne 0 ] && grep -qF 'FAIL  after the planted break (fixture broken: planted)' <<<"$OUT" && grep -qF 'PASS  the case after that' <<<"$OUT"; then
  pass "guard-l a broken fixture property fails the next case, and only that case"
else
  fail "guard-l a broken fixture property fails the next case, and only that case"
  tail -n 8 <<<"$OUT" | sed 's/^/        /'
fi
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

# 32 the real worktree passes the real gate and is unchanged.
OUT="$(cd "$TMP" && env TMPDIR="$STAGE_TMP" "$MAKE" --no-print-directory -s -C "$ROOT" audit 2>&1)"
RC=$?
expect "32a real tree: make audit exits 0" pass "audit-check: report OK - " "audit-check: status OK - " "$OK_LINE"
worktree_check "32b the real worktree is unchanged (git status incl. ignored + content hashes)" "32b the real worktree changed during the test"

cleanup
if [ ! -e "$TMP" ]; then
  pass "32c the temp dir is removed"
else
  fail "32c the temp dir $TMP still exists"
fi
group_end 32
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
  echo "audit-gate-test: OK - ${N}/${N} checks passed"
  exit 0
fi
echo "audit-gate-test: FAILED - ${FAILED} of ${N} checks failed"
exit 1
