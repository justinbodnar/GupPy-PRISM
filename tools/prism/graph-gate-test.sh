#!/usr/bin/env bash
#
# tools/prism/graph-gate-test.sh — CLI self-test for the code graph (the Makefile
# graph-install and graph-refresh targets, tools/prism/graph-query.py and
# tools/prism/graph-tool/; ADR-0015).
#
# Run on demand: tools/prism/graph-gate-test.sh [NODE_MODULES_DIR]   (exit 0 = all
# checks pass). NODE_MODULES_DIR defaults to tools/prism/graph-tool/node_modules.
# Needs make, git, timeout, strace, bwrap, sha256sum, .venv/bin/python (make dev)
# and the installed tool (make graph-install). It never reaches the network and
# never skips: without the tool it exits 1 and says how to install it.
#
# Deliberately NOT chained into `make verify`. Run it after touching the wrapper,
# the targets or the pin, and after every tool bump: the expected messages and
# the recall in group 02 are codegraph 1.6.2's. Fixtures are throwaway git repos
# that hold copies of the real wrapper and pin files and a link to the real tool;
# the targets run from the REAL Makefile (make -f <repo>/Makefile -C <fixture>).
# Each case asserts both the exit code and case-specific output, so a case cannot
# pass for the wrong reason. The real tool runs only through the wrapper; stubs
# stand in for the states a real tool cannot be made to produce on demand.
#
# Safety by construction:
#   - everything lives in one throwaway mktemp dir; the real worktree is only ever
#     READ, and this test never writes the real index (17a compares snapshots,
#     ignored files included);
#   - every caller gets a HOME and a TMPDIR inside the temp dir, and group 13
#     checks that nothing is left in them;
#   - the install target only ever runs against a stubbed npm, so no case reaches
#     the network or touches the real node_modules;
#   - group 14 runs sealed in `bwrap --unshare-net`, and group 13 counts connects
#     under strace;
#   - an EXIT trap (INT/TERM/HUP exit through it) kills fixture processes and
#     removes the temp dir, and the last cases check both.

set -uo pipefail

# make imports these two dotted names from the environment; bash cannot unset
# them, so re-run without them.
if grep -q '^\.\(SHELLFLAGS\|EXTRA_PREREQS\)=' <<<"$(env)"; then
  exec env -u .SHELLFLAGS -u .EXTRA_PREREQS bash "${BASH_SOURCE[0]}" "$@"
fi
# The caller's environment must not steer make, git, Python, npm or the tool here;
# the wrapper and the targets scrub their own (groups 13 and 16 set these on
# purpose).
for v in $(env | sed -n 's/^\(GIT_[A-Za-z0-9_]*\|PYTHON[A-Za-z0-9_]*\|CODEGRAPH_[A-Za-z0-9_]*\|npm_config_[A-Za-z0-9_]*\)=.*/\1/p'); do
  unset "$v"
done
unset DO_NOT_TRACK MAKEFLAGS GNUMAKEFLAGS MFLAGS MAKEFILES MAKELEVEL MAKEOVERRIDES MAKECMDGOALS BASH_ENV ENV LD_PRELOAD

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(git -C "$HERE" rev-parse --show-toplevel 2>/dev/null || true)"
if [ -z "$ROOT" ]; then
  echo "graph-gate-test: $HERE is not inside a git worktree" >&2
  exit 1
fi
PY="$ROOT/.venv/bin/python"
WRAPPER="$HERE/graph-query.py"
MAKEFILE="$ROOT/Makefile"
TOOL_DIR="$HERE/graph-tool"
PACKAGE='@colbymchenry/codegraph-linux-x64'
for cmd in make git timeout strace bwrap sha256sum; do
  if ! command -v "$cmd" >/dev/null 2>&1; then
    echo "graph-gate-test: $cmd not found" >&2
    exit 1
  fi
done
if [ ! -x "$PY" ]; then
  echo "graph-gate-test: $PY not found; install the locked dev tools: make dev" >&2
  exit 1
fi
if [ ! -f "$WRAPPER" ]; then
  echo "graph-gate-test: $WRAPPER not found" >&2
  exit 1
fi
TOOL_SRC="$(cd "${1:-$TOOL_DIR/node_modules}" 2>/dev/null && pwd -P || true)"
if [ -z "$TOOL_SRC" ] || [ ! -x "$TOOL_SRC/$PACKAGE/bin/codegraph" ]; then
  echo "graph-gate-test: the tool is not installed in '${1:-$TOOL_DIR/node_modules}'; run: make graph-install" >&2
  exit 1
fi
PIN="$("$PY" -I -B -c 'import json, sys
print(json.load(open(sys.argv[1], encoding="utf-8"))["dependencies"][sys.argv[2]])' "$TOOL_DIR/package.json" "$PACKAGE" 2>/dev/null || true)"
if [ -z "$PIN" ]; then
  echo "graph-gate-test: cannot read the pin from $TOOL_DIR/package.json" >&2
  exit 1
fi

TMP="$(mktemp -d "${TMPDIR:-/tmp}/graph-gate-test.XXXXXX")" || exit 1
TMP="$(cd "$TMP" && pwd -P)"
BACKGROUND=()
cleanup() {
  local p
  for p in "${BACKGROUND[@]:-}"; do
    [ -n "$p" ] && kill -9 "$p" 2>/dev/null
  done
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
PLAN="00:20 01:13 02:11 03:21 04:13 05:9 06:6 07:35 08:9 09:17 10:6 11:9 12:15 13:9 14:5 15:5 16:15 guard:13 17:3"
SELF_NAME="graph-gate-test"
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

CALLER_HOME="$TMP/caller-home"
RUN_TMP="$TMP/run-tmp"
mkdir -p "$CALLER_HOME" "$RUN_TMP"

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

# Fixture git ignores the global and system config and never searches above $TMP.
export GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null GIT_CEILING_DIRECTORIES="$TMP"
export GIT_AUTHOR_NAME=fixture GIT_AUTHOR_EMAIL=fixture@example.invalid
export GIT_COMMITTER_NAME=fixture GIT_COMMITTER_EMAIL=fixture@example.invalid
# Taken after these exports, so both snapshots read the same git config.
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
check() {
  if [ "$2" -eq 0 ]; then pass "$1"; else fail "$1"; fi
}

{
# BEGIN cases
show() { sed -n '1,12p' <<<"$1" | sed 's/^/        /'; }

# fixture <base> [folder]: a committed repo at $TMP/<base>/<folder> (default
# fxrepo). The wrapper copy is ignored, so its own symbols stay out of the graph.
# The source holds the call forms ADR-0002's boundary rules produce.
fixture() {
  local d="$TMP/$1/${2:-fxrepo}"
  mkdir -p "$d/src/alpha" "$d/src/beta" "$d/tests/beta" "$d/tools/prism/graph-tool"
  cat >"$d/src/alpha/core.py" <<'EOF'
"""Core."""


def helper(x: int) -> int:
    return x + 1


def compute(x: int) -> int:
    return helper(x)


class Engine:
    def start(self) -> int:
        return compute(1)

    @classmethod
    def build(cls) -> "Engine":
        return cls()

    @staticmethod
    def release() -> str:
        return "1"


def decorated(fn):
    return fn
EOF
  cat >"$d/src/alpha/__init__.py" <<'EOF'
"""The package root re-exports its public surface."""

from alpha.core import Engine, compute, decorated

__all__ = ["Engine", "compute", "decorated"]
EOF
  cat >"$d/src/beta/__init__.py" <<'EOF'
"""Calls alpha only through its package root."""

import alpha
from alpha import Engine
from alpha import compute as renamed


def via_attr() -> int:
    return alpha.compute(1)


def via_alias() -> int:
    return renamed(2)


def via_method() -> int:
    e = Engine()
    return e.start()


def via_classmethod() -> Engine:
    return Engine.build()


def via_static() -> str:
    return Engine.release()


def via_higher_order() -> list[int]:
    return list(map(alpha.compute, [1]))


@alpha.decorated
def with_decorator() -> int:
    return 1
EOF
  cat >"$d/tests/beta/test_beta.py" <<'EOF'
import beta


def test_via_attr() -> None:
    assert beta.via_attr() == 2
EOF
  cat >"$d/tools/prism/x-check.py" <<'EOF'
"""A hyphenated stdlib checker: not importable."""


def parse(s: str) -> str:
    return s.strip()


def entry() -> int:
    return len(parse(" a "))


if __name__ == "__main__":
    raise SystemExit(entry())
EOF
  printf 'name: ci\n' >"$d/ci.yml"
  printf '# Notes\n' >"$d/notes.md"
  printf 'echo hi\n' >"$d/script.sh"
  printf 'a = 1\n' >"$d/conf.toml"
  cat >"$d/.gitignore" <<'EOF'
.codegraph/
.venv
tools/prism/graph-tool/node_modules
tools/prism/graph-query.py
.stub-*
EOF
  cp "$WRAPPER" "$d/tools/prism/graph-query.py"
  cp "$TOOL_DIR/package.json" "$TOOL_DIR/package-lock.json" "$d/tools/prism/graph-tool/"
  ln -s "$TOOL_SRC" "$d/tools/prism/graph-tool/node_modules"
  ln -s "$ROOT/.venv" "$d/.venv"
  git -C "$d" init -q -b master
  git -C "$d" add -A
  git -C "$d" commit -qm init
  printf '%s' "$d"
}

# q <fixture> args...: the wrapper as an agent runs it, from the fixture root.
q() {
  local d="$1"
  shift
  (cd "$d" && timeout 120 env -i PATH=/usr/bin:/bin HOME="$CALLER_HOME" TMPDIR="$RUN_TMP" .venv/bin/python -I -B tools/prism/graph-query.py "$@") 2>&1
}
# mk <fixture> args...: the real Makefile, run against the fixture.
mk() {
  local d="$1"
  shift
  timeout 300 env HOME="$CALLER_HOME" TMPDIR="$RUN_TMP" make -f "$MAKEFILE" -C "$d" "$@" 2>&1
}
# expect <case> <want-exit> <needle> <fixture> args...
expect() {
  local name="$1" want="$2" needle="$3" d="$4" out rc
  shift 4
  out="$(q "$d" "$@")"
  rc=$?
  if [ "$rc" -eq "$want" ] && grep -qF -- "$needle" <<<"$out"; then
    pass "$name"
  else
    fail "$name: want exit $want and '$needle', got exit $rc"
    show "$out"
  fi
}
# expect_mk <case> <want-zero|want-nonzero> <needle> <fixture> args...
expect_mk() {
  local name="$1" want="$2" needle="$3" d="$4" out rc ok=1
  shift 4
  out="$(mk "$d" "$@")"
  rc=$?
  case "$want" in
    zero) [ "$rc" -eq 0 ] && ok=0 ;;
    nonzero) [ "$rc" -ne 0 ] && ok=0 ;;
  esac
  if [ "$ok" -eq 0 ] && grep -qF -- "$needle" <<<"$out"; then
    pass "$name"
  else
    fail "$name: want $want exit and '$needle', got exit $rc"
    show "$out"
  fi
}
short() { git -C "$1" rev-parse --short=12 HEAD; }

# The states below cannot be produced on demand with the real tool, so a stub
# stands in. It logs its argv and environment, answers --version with the pin
# and status from .stub-status.json, and runs the case's body for anything else.
status_json() {
  local overrides="${2:-}"
  [ -n "$overrides" ] || overrides='{}'
  "$PY" -I -B -c 'import json, sys
d, pin, over = sys.argv[1:4]
s = {"initialized": True, "version": pin, "projectPath": d,
     "indexPath": d + "/.codegraph", "fileCount": 1, "nodeCount": 9, "edgeCount": 9,
     "pendingChanges": {"added": 0, "modified": 0, "removed": 0},
     "worktreeMismatch": None,
     "index": {"builtWithVersion": pin, "reindexRecommended": False, "state": "complete"}}
def merge(a, b):
    for k, v in b.items():
        if v == "__delete__":
            a.pop(k, None)
        elif isinstance(v, dict) and isinstance(a.get(k), dict):
            merge(a[k], v)
        else:
            a[k] = v
merge(s, json.loads(over))
print(json.dumps(s))' "$1" "$PIN" "$overrides"
}
write_stub() {
  local d="$1" body="$2" bin="$1/tools/prism/graph-tool/node_modules/$PACKAGE/bin/codegraph"
  {
    printf '#!/bin/sh\n'
    printf 'printf "%%s\\n" "$*" >>"%s/.stub-log"\n' "$d"
    printf 'env >"%s/.stub-env"\n' "$d"
    printf 'case "$1" in\n'
    printf '  --version) %s ;;\n' "${STUB_VERSION:-echo $PIN; exit 0}"
    printf '  status) %s ;;\n' "${STUB_STATUS:-cat "$d/.stub-status.json"; exit 0}"
    printf 'esac\n'
    printf '%s\n' "$body"
  } >"$bin"
  chmod +x "$bin"
}
fake_index() {
  mkdir -p "$1/.codegraph"
  : >"$1/.codegraph/prism.lock"
  "$PY" -I -B -c 'import json, sys
d, head, pin = sys.argv[1:4]
json.dump({"repo": d.rsplit("/", 1)[1], "root": d, "head": head, "tool": pin},
          open(d + "/.codegraph/prism-stamp.json", "w", encoding="utf-8"))' "$1" "$(git -C "$1" rev-parse HEAD)" "$PIN"
}
ANSWERS='case "$1" in
  node) echo "**compute** (function)"; echo; echo "**Location:** src/alpha/core.py:8" ;;
  impact) echo "Impact of changing \"compute\" — 1 affected symbols:" ;;
  query) echo "Search Results for \"compute\":" ;;
esac'
# stub_fixture <base> [status-overrides] [body]
stub_fixture() {
  local d
  d="$(fixture "$1")"
  rm "$d/tools/prism/graph-tool/node_modules"
  mkdir -p "$d/tools/prism/graph-tool/node_modules/$PACKAGE/bin"
  status_json "$d" "${2:-}" >"$d/.stub-status.json"
  write_stub "$d" "${3:-$ANSWERS}"
  fake_index "$d"
  printf '%s' "$d"
}
R='--repo fxrepo'

# --- 00 shape -----------------------------------------------------------------
[ ! -x "$WRAPPER" ] && [ "$(head -c 2 "$WRAPPER")" != '#!' ]
check "00a the wrapper is not executable (mode 100644) and has no shebang" $?
[ -x "${BASH_SOURCE[0]}" ]
check "00b this self-test is executable" $?
"$PY" -I -B -c 'import json, re, sys
m = json.load(open(sys.argv[1], encoding="utf-8"))
ok = set(m) == {"name", "version", "private", "dependencies"} and m["private"] is True
ok = ok and list(m["dependencies"]) == [sys.argv[2]]
ok = ok and re.fullmatch(r"[0-9]+\.[0-9]+\.[0-9]+", m["dependencies"][sys.argv[2]])
sys.exit(0 if ok else 1)' "$TOOL_DIR/package.json" "$PACKAGE"
check "00c package.json: one dependency at one exact version, no scripts and no optional or dev dependency" $?
"$PY" -I -B -c 'import json, sys
lock = json.load(open(sys.argv[1], encoding="utf-8"))
name, pin = sys.argv[2:4]
pkgs = lock["packages"]
entry = pkgs.get("node_modules/" + name, {})
ok = lock["lockfileVersion"] == 3 and set(pkgs) == {"", "node_modules/" + name}
ok = ok and pkgs[""]["dependencies"] == {name: pin} and entry.get("version") == pin
ok = ok and entry.get("integrity", "").startswith("sha512-") and "optional" not in entry
ok = ok and entry.get("resolved", "").startswith("https://registry.npmjs.org/")
sys.exit(0 if ok else 1)' "$TOOL_DIR/package-lock.json" "$PACKAGE" "$PIN"
check "00d package-lock.json: that one package, a sha512, the npm registry, not optional (an optional package that fails its hash is skipped)" $?
grep -qxF '.codegraph/' "$ROOT/.gitignore" && grep -qxF 'node_modules/' "$ROOT/.gitignore" && ! grep -qF '.gitnexus' "$ROOT/.gitignore"
check "00e .gitignore holds .codegraph/ and node_modules/, and no .gitnexus" $?
grep -qF '"**/.codegraph/**"' "$HERE/.markdownlint-cli2.jsonc" && grep -qF '"**/node_modules/**"' "$HERE/.markdownlint-cli2.jsonc" && ! grep -qF '.gitnexus' "$HERE/.markdownlint-cli2.jsonc"
check "00f the markdown stage ignores both directories, and no .gitnexus" $?
for line in 'graph-install: override SHELL := /bin/sh' 'graph-install: override .SHELLFLAGS := -c' 'graph-refresh: override SHELL := /bin/sh' 'graph-refresh: override .SHELLFLAGS := -c' 'override GRAPH_PYTHON := .venv/bin/python' 'override GRAPH_QUERY := tools/prism/graph-query.py' 'override GRAPH_TOOL_DIR := tools/prism/graph-tool'; do
  grep -qxF -- "$line" "$MAKEFILE"
  check "00g Makefile: $line" $?
done
grep -qxF 'verify: secrets structure markdown readme-sections cs imports types test audit security-gate e2e' "$MAKEFILE"
check "00h the verify chain is unchanged: no graph stage" $?
grep -qxF 'override GATE_GOALS := verify secrets-history deploy' "$MAKEFILE"
check "00i the gate goals are unchanged" $?
grep -qF 'env -i PATH=/usr/bin:/bin LANG=C.UTF-8 PYTHONDONTWRITEBYTECODE=1 TMPDIR="$${TMPDIR:-/tmp}" "$(GRAPH_PYTHON)" -I -B "$(GRAPH_QUERY)" refresh' "$MAKEFILE"
check "00i2 graph-refresh runs the wrapper in isolated mode under a cleared environment" $?
grep -qF 'env -i PATH="$$(dirname "$$npm"):/usr/bin:/bin" HOME="$$tmp" TMPDIR="$$tmp"' "$MAKEFILE" && grep -qF 'env -i PATH=/usr/bin:/bin LANG=C.UTF-8 PYTHONDONTWRITEBYTECODE=1 TMPDIR="$$tmp" "$(GRAPH_PYTHON)" -I -B "$(GRAPH_QUERY)" install-check' "$MAKEFILE"
check "00i3 graph-install runs npm and the version check under a cleared environment" $?
[ ! -e "$ROOT/.mcp.json" ] && ! grep -qiE 'codegraph|graph-query' "$ROOT/pyproject.toml" "$ROOT/uv.lock" "$ROOT/.github/workflows/verify.yml"
check "00j no .mcp.json, and pyproject.toml, uv.lock and CI know nothing of the tool" $?
grep -qF '.venv/bin/python -I -B tools/prism/graph-query.py <context|impact|query> <arg> --repo <repo>' "$ROOT/ORCHESTRATOR.md" && grep -qF 'make graph-refresh' "$ROOT/ORCHESTRATOR.md" && grep -qF "tools/prism/graph-query.py <verb> <arg> --repo $(basename "$ROOT")" "$ROOT/AGENTS.md" && grep -qF 'tools/prism/graph-query.py context <Symbol> --repo' "$ROOT/PRISM.md"
check "00k ORCHESTRATOR.md, AGENTS.md and PRISM.md give the wrapper's command" $?
! grep -qE 'ssh\.exe|OpenSSH|ssh <' "$ROOT/ORCHESTRATOR.md"
check "00l ORCHESTRATOR.md runs the wrapper in this checkout: no ssh command and no ssh.exe" $?
group_end 00

# --- 01 golden ----------------------------------------------------------------
G="$(fixture golden)"
GHEAD="$(short "$G")"
expect_mk "01a make graph-refresh builds the index" zero "graph-refresh: OK - fxrepo at $GHEAD: build in" "$G" graph-refresh
"$PY" -I -B -c 'import json, sys
d, pin, head = sys.argv[1:4]
s = json.load(open(d + "/.codegraph/prism-stamp.json", encoding="utf-8"))
sys.exit(0 if s == {"repo": "fxrepo", "root": d, "head": head, "tool": pin} else 1)' "$G" "$PIN" "$(git -C "$G" rev-parse HEAD)"
check "01b the stamp names this repo, this root, HEAD and the pin, and nothing else" $?
expect_mk "01c a second refresh syncs" zero "graph-refresh: OK - fxrepo at $GHEAD: sync in" "$G" graph-refresh
expect "01d the first line names HEAD, the worktree and the index's commit" 0 "graph: current - fxrepo, HEAD $GHEAD (worktree clean), index built at $GHEAD, codegraph $PIN," "$G" context compute $R
expect "01e context answers with the definition" 0 "**Location:** src/alpha/core.py:8" "$G" context compute $R
expect "01f context answers with the callers" 0 "via_attr (src/beta/__init__.py:8)" "$G" context compute $R
expect "01g impact answers" 0 "Impact of changing \"compute\"" "$G" impact compute $R
expect "01h query answers" 0 "Search Results for \"compute\"" "$G" query compute $R
expect "01i a multi-word query answers" 0 "src/alpha/core.py" "$G" query alpha core $R
expect "01j context on a hyphenated checker" 0 "**Location:** tools/prism/x-check.py:4" "$G" context parse $R
expect "01k impact on a hyphenated checker" 0 "tools/prism/x-check.py" "$G" impact parse $R
expect "01l a class member by its qualified name" 0 "**start** (method)" "$G" context Engine.start $R
expect "01m a dotted name resolves to the exact symbol" 0 "**compute** (function)" "$G" context core.compute $R
group_end 01

# --- 02 recall: a tool bump that loses cross-module edges fails here ------------
edge() { # edge <case> <target> <dependent>
  local out rc
  out="$(q "$G" impact "$2" --depth 1 $R)"
  rc=$?
  if [ "$rc" -eq 0 ] && grep -qE "(function|method) +$3:[0-9]+" <<<"$out"; then
    pass "$1"
  else
    fail "$1: exit $rc"
    show "$out"
  fi
}
edge "02a method body calling a function: compute <- Engine.start" compute start
edge "02b package-root attribute call through a re-export: compute <- via_attr" compute via_attr
edge "02c aliased import through a re-export: compute <- via_alias" compute via_alias
edge "02d a reference passed to map: compute <- via_higher_order" compute via_higher_order
edge "02e same-file call: helper <- compute" helper compute
edge "02f method on an instance: Engine.start <- via_method" start via_method
edge "02g classmethod: Engine.build <- via_classmethod" build via_classmethod
edge "02h staticmethod: Engine.release <- via_static" release via_static
edge "02i a test calling through the package root: via_attr <- test_via_attr" via_attr test_via_attr
edge "02j inside a hyphenated checker: parse <- entry" parse entry
out="$(q "$G" impact helper $R)"
rc=$?
ok=0
[ "$rc" -eq 0 ] || ok=1
for s in compute start via_attr via_alias via_higher_order via_method test_via_attr; do
  grep -qE "(function|method) +$s:[0-9]+" <<<"$out" || ok=1
done
check "02k the default depth reaches all 7 true dependents of helper (the tool's own default of 2 does not)" "$ok"
group_end 02

# --- 03 answers ---------------------------------------------------------------
expect "03a context: no match exits 4" 4 "no match in a current index" "$G" context NoSuchSymbolXYZ $R
expect "03b impact: no match exits 4" 4 "no match in a current index" "$G" impact NoSuchSymbolXYZ $R
expect "03c query: no match exits 4" 4 "no match in a current index" "$G" query NoSuchSymbolXYZ $R
expect "03d context: a near miss does not answer about another symbol" 4 "no symbol named 'comput' in a current index; the closest is 'compute'" "$G" context comput $R
expect "03e context: the wrong case does not answer" 4 "no symbol named 'Compute'" "$G" context Compute $R
expect "03f context: a fuzzy hit on a file does not answer" 4 "no symbol named 'x-chec' in a current index; the closest is 'x-check.py'" "$G" context x-chec $R
expect "03g context: a made-up qualifier does not answer" 4 "no match in a current index" "$G" context nonsense.compute $R
expect "03h impact: a near miss exits 4" 4 "no match in a current index" "$G" impact comput $R
out="$(q "$G" context comput $R)"
! grep -qF 'Location' <<<"$out"
check "03i ... and prints none of the other symbol's answer" $?
expect "03j -- stops a query argument becoming a tool option (no usage text)" 0 'Search Results for "--help"' "$G" query $R -- --help
expect "03k an option-shaped symbol is refused" 2 "the following arguments are required: symbol" "$G" context --version $R
for verb in 'context compute' 'impact compute' 'query compute'; do
  d="$(stub_fixture "empty-${verb%% *}" '' 'exit 0')"
  expect "03l ${verb%% *}: empty output with exit 0 is not an answer" 1 "the tool gave no recognisable answer" "$d" $verb $R
  d="$(stub_fixture "noise-${verb%% *}" '' 'echo Usage: codegraph [options]')"
  expect "03m ${verb%% *}: unrecognised output is not an answer" 1 "the tool gave no recognisable answer" "$d" $verb $R
  d="$(stub_fixture "fail-${verb%% *}" '' 'echo boom >&2; exit 9')"
  expect "03n ${verb%% *}: a failing tool exits 1 and shows its error" 1 "the tool exited 9: boom" "$d" $verb $R
done
d="$(stub_fixture argv)"
q "$d" context compute $R >/dev/null
q "$d" context compute --file src/alpha/core.py $R >/dev/null
q "$d" impact compute $R >/dev/null
q "$d" impact compute --file src/alpha/core.py --depth 7 $R >/dev/null
q "$d" query alpha core --limit 3 $R >/dev/null
q "$d" query compute $R >/dev/null
grep -v -E '^(status|--version)' "$d/.stub-log" >"$TMP/argv.got"
cat >"$TMP/argv.want" <<'EOF'
node -- compute
node --file src/alpha/core.py -- compute
impact --depth 5 -- compute
impact --depth 7 --file src/alpha/core.py -- compute
query --limit 3 -- alpha core
query --limit 10 -- compute
EOF
cmp -s "$TMP/argv.got" "$TMP/argv.want"
check "03o each verb runs the mapped tool command, with -- before its argument" $?
group_end 03

# --- 04 flags -----------------------------------------------------------------
expect "04a no --repo exits 2" 2 "the following arguments are required: --repo" "$G" context compute
expect "04b impact: no --repo exits 2" 2 "the following arguments are required: --repo" "$G" impact compute
expect "04c query: no --repo exits 2" 2 "the following arguments are required: --repo" "$G" query compute
expect "04d a wrong --repo exits 2" 2 "--repo 'fxother' does not name this repository ('fxrepo')" "$G" context compute --repo fxother
expect "04e a wrong-case --repo exits 2" 2 "--repo 'FXREPO' does not name this repository" "$G" context compute --repo FXREPO
expect "04f --file: not a file exits 2" 2 "--file 'nosuch.py' is not a file in fxrepo" "$G" context compute --file nosuch.py $R
expect "04g impact --file: not a file exits 2" 2 "--file 'nosuch.py' is not a file in fxrepo" "$G" impact compute --file nosuch.py $R
expect "04h context --file: a real file without the symbol exits 4" 4 "no definition of 'compute' in notes.md" "$G" context compute --file notes.md $R
expect "04i impact --file: a real file without the symbol exits 4" 4 "no definition of" "$G" impact compute --file notes.md $R
expect "04j --file narrows to that file" 0 "**Location:** src/alpha/core.py:8" "$G" context compute --file src/alpha/core.py $R
expect "04k --depth 0 exits 2" 2 "must be 1 or more" "$G" impact compute --depth 0 $R
expect "04l --limit 0 exits 2" 2 "must be 1 or more" "$G" query compute --limit 0 $R
expect "04m no verb exits 2" 2 "the following arguments are required: verb" "$G"
group_end 04

# --- 05 tool ------------------------------------------------------------------
d="$(fixture no-tool)"
rm "$d/tools/prism/graph-tool/node_modules"
expect "05a a missing tool exits 1 and names the install" 1 "not found; run: make graph-install" "$d" context compute $R
d="$(stub_fixture not-exec)"
chmod -x "$d/tools/prism/graph-tool/node_modules/$PACKAGE/bin/codegraph"
expect "05b a launcher that cannot run exits 1 and names the install" 1 "not found; run: make graph-install" "$d" context compute $R
d="$(stub_fixture wrong-version '{"version":"0.0.1"}')"
expect "05c a wrong version exits 1 and names the install" 1 "the tool reports version '0.0.1'; the pin is $PIN; run: make graph-install" "$d" context compute $R
d="$(stub_fixture garbled-status)"
printf '{oops' >"$d/.stub-status.json"
expect "05d a garbled status from the right version exits 3" 3 "the index is unreadable; run: make graph-refresh" "$d" context compute $R
d="$(stub_fixture list-status)"
printf '[]' >"$d/.stub-status.json"
expect "05e a status that is not an object exits 3" 3 "the index is unreadable" "$d" context compute $R
d="$(STUB_STATUS='exit 7' stub_fixture failing-status)"
expect "05f a failing status from the right version exits 3" 3 "the index is unreadable" "$d" context compute $R
d="$(STUB_STATUS='exit 7' STUB_VERSION='exit 7' stub_fixture failing-tool)"
expect "05g a tool that cannot even report its version exits 1" 1 "the tool reports version None" "$d" context compute $R
d="$(STUB_STATUS='exit 7' STUB_VERSION='echo 0.0.1' stub_fixture failing-wrong)"
expect "05h a failing status from the wrong version exits 1" 1 "the tool reports version '0.0.1'" "$d" context compute $R
d="$(stub_fixture hang '' 'exec sleep 30')"
sed -i 's/^QUERY_TIMEOUT = .*/QUERY_TIMEOUT = 1/' "$d/tools/prism/graph-query.py"
expect "05i a hung verb hits the time limit and exits 1" 1 "timed out after 1s" "$d" context compute $R
group_end 05

# --- 06 pin -------------------------------------------------------------------
pinned() { # pinned <base> <sed-expression>
  local d
  d="$(stub_fixture "$1")"
  sed -i "$2" "$d/tools/prism/graph-tool/package.json"
  printf '%s' "$d"
}
d="$(pinned caret "s/\"$PIN\"/\"^$PIN\"/")"
expect "06a a caret pin exits 1" 1 "must pin $PACKAGE to one exact version" "$d" context compute $R
d="$(pinned partial "s/\"$PIN\"/\"1.6\"/")"
expect "06b a partial version exits 1" 1 "must pin $PACKAGE to one exact version" "$d" context compute $R
d="$(pinned other-package 's/codegraph-linux-x64/codegraph/')"
expect "06c another package exits 1" 1 "must pin $PACKAGE to one exact version" "$d" context compute $R
d="$(pinned garbled-pin 's/{/oops/')"
expect "06d a garbled package.json exits 1" 1 "cannot read the pin" "$d" context compute $R
d="$(stub_fixture no-pin)"
rm "$d/tools/prism/graph-tool/package.json"
expect "06e a missing package.json exits 1" 1 "cannot read the pin" "$d" context compute $R
d="$(pinned differs "s/\"$PIN\"/\"9.9.9\"/")"
expect "06f a pin the installed tool does not match exits 1" 1 "the pin is 9.9.9" "$d" context compute $R
group_end 06

# --- 07 index -----------------------------------------------------------------
STAMP="$G/.codegraph/prism-stamp.json"
cp "$STAMP" "$TMP/stamp.good"
stamp_with() { # stamp_with <key> <value>
  "$PY" -I -B -c 'import json, sys
s = json.load(open(sys.argv[1], encoding="utf-8"))
s[sys.argv[3]] = sys.argv[4]
json.dump(s, open(sys.argv[2], "w", encoding="utf-8"))' "$TMP/stamp.good" "$STAMP" "$1" "$2"
}
rm "$STAMP"
expect "07a no stamp exits 3" 3 "is missing or garbled; run: make graph-refresh" "$G" context compute $R
printf '{oops' >"$STAMP"
expect "07b a garbled stamp exits 3" 3 "is missing or garbled" "$G" context compute $R
printf '[]' >"$STAMP"
expect "07c a stamp that is not an object exits 3" 3 "is garbled" "$G" context compute $R
stamp_with repo fxother
expect "07d a stamp for another repo exits 3" 3 "this index was built for 'fxother'" "$G" context compute $R
stamp_with root /elsewhere/fxrepo
expect "07e a stamp for another root exits 3" 3 "at '/elsewhere/fxrepo'" "$G" context compute $R
stamp_with tool 0.0.1
expect "07f a stamp from another tool version exits 3" 3 "this index was stamped by tool '0.0.1'" "$G" context compute $R
cp "$TMP/stamp.good" "$STAMP"
expect "07g the good stamp answers again" 0 "**compute** (function)" "$G" context compute $R
rm "$G/.codegraph/prism.lock"
expect "07h no lock file exits 3" 3 "no index in" "$G" context compute $R
: >"$G/.codegraph/prism.lock"
mv "$G/.codegraph" "$TMP/index.held"
expect "07i no index exits 3" 3 "no index in $G/.codegraph; run: make graph-refresh" "$G" context compute $R
mv "$TMP/index.held" "$G/.codegraph"
cp "$G/.codegraph/codegraph.db" "$TMP/db.good"
head -c 4096 "$TMP/db.good" >"$G/.codegraph/codegraph.db"
expect "07j a truncated database exits 3" 3 "the index is unreadable" "$G" context compute $R
printf 'garbage' >"$G/.codegraph/codegraph.db"
expect "07k a garbage database exits 3" 3 "no index in" "$G" context compute $R
expect_mk "07l a refresh rebuilds a damaged database" zero ": build in" "$G" graph-refresh
expect "07m ... and it answers again" 0 "**compute** (function)" "$G" context compute $R
O="$(fixture other-source)"
printf 'def only_in_other() -> None:\n    pass\n' >"$O/src/alpha/extra.py"
git -C "$O" add -A
git -C "$O" commit -qm extra
expect_mk "07n (setup) another repo's index" zero "graph-refresh: OK" "$O" graph-refresh
d="$(fixture other-target)"
cp -a "$O/.codegraph" "$d/.codegraph"
expect "07o another repo's index with its stamp exits 3" 3 "run: make graph-refresh" "$d" context compute $R
d="$(fixture ident-target)"
I="$(fixture ident-source)"
expect_mk "07p (setup) an identical tree's index" zero "graph-refresh: OK" "$I" graph-refresh
cp -a "$I/.codegraph" "$d/.codegraph"
expect "07q an index copied from an identical tree exits 3: only the stamp can tell" 3 "this index was built for 'fxrepo' at '$I'" "$d" context compute $R
d="$(fixture fork fxother)"
cp -a "$I/.codegraph" "$d/.codegraph"
expect "07r a project copied with its index exits 3 under its own name" 3 "this index was built for 'fxrepo'" "$d" context compute --repo fxother
state() { # state <case> <overrides> <needle>
  local base d
  base="state-$(printf '%s' "$1" | cut -d' ' -f1)"
  d="$(stub_fixture "$base" "$2")"
  expect "$1" 3 "$3" "$d" context compute $R
}
d="$(stub_fixture state-control)"
expect "07s control: the stub's healthy status answers" 0 "**compute** (function)" "$d" context compute $R
state "07t not initialized" '{"initialized":false}' "no index in"
state "07u another project's index (walk-up)" '{"indexPath":"/elsewhere/.codegraph"}' "another project's index (/elsewhere/.codegraph)"
state "07v another worktree's index" '{"worktreeMismatch":{"worktreeRoot":"/x"}}' "another git worktree"
state "07w no index state" '{"index":"__delete__"}' "no index state"
state "07x a build in progress" '{"index":{"state":"indexing"}}' "the index state is 'indexing'"
state "07y a failed build" '{"index":{"state":"failed"}}' "the index state is 'failed'"
state "07z built by another version" '{"index":{"builtWithVersion":"0.0.1"}}' "built by version '0.0.1'"
state "07aa a reindex recommended" '{"index":{"reindexRecommended":true}}' "recommends a reindex"
state "07ab no reindex answer" '{"index":{"reindexRecommended":"__delete__"}}' "recommends a reindex"
state "07ac an empty index" '{"nodeCount":0}' "the index is empty"
state "07ad a node count that is not a number" '{"nodeCount":"9"}' "the index is empty"
state "07ae no pending changes reported" '{"pendingChanges":"__delete__"}' "no pending changes"
state "07af a pending addition" '{"pendingChanges":{"added":1}}' "the index is stale: 1 added"
state "07ag a pending modification" '{"pendingChanges":{"modified":2}}' "2 modified"
state "07ah a pending removal" '{"pendingChanges":{"removed":3}}' "3 removed"
state "07ai a pending count that is missing" '{"pendingChanges":{"added":"__delete__"}}' "the index is stale: None added"
group_end 07

# --- 08 walk-up: the tool resolves the nearest .codegraph, even across repos -----
P="$(fixture walk)"
expect_mk "08a (setup) a parent repo with an index" zero "graph-refresh: OK" "$P" graph-refresh
PDB="$(sha256sum "$P/.codegraph/codegraph.db")"
PSTAMP="$(sha256sum "$P/.codegraph/prism-stamp.json")"
C="$(fixture walk/fxrepo/nested fxchild)"
expect "08b a nested repo with no index exits 3" 3 "no index in $C/.codegraph" "$C" context compute --repo fxchild
out="$(q "$C" context compute --repo fxchild)"
! grep -qF 'Location' <<<"$out"
check "08c ... and never prints the parent's answer" $?
mkdir "$C/.codegraph"
: >"$C/.codegraph/prism.lock"
expect "08d a nested repo with only a lock names the parent's index" 3 "another project's index ($P/.codegraph), not $C/.codegraph" "$C" context compute --repo fxchild
expect "08e ... impact too" 3 "another project's index" "$C" impact compute --repo fxchild
expect "08f ... query too" 3 "another project's index" "$C" query compute --repo fxchild
expect_mk "08g a nested refresh builds its own index" zero "graph-refresh: OK - fxchild at $(short "$C"): build in" "$C" graph-refresh
[ "$(sha256sum "$P/.codegraph/codegraph.db")" = "$PDB" ] && [ "$(sha256sum "$P/.codegraph/prism-stamp.json")" = "$PSTAMP" ]
check "08h ... and leaves the parent's database and stamp byte-identical" $?
expect "08i ... and then answers from it" 0 "graph: current - fxchild," "$C" context compute --repo fxchild
group_end 08

# --- 09 stale -----------------------------------------------------------------
stale() { expect "$1" 3 "the index is stale: $2 since it was built; run: make graph-refresh" "$G" context compute $R; }
current() { expect "$1" 0 "graph: current - fxrepo," "$G" context compute $R; }
expect_mk "09a (setup) a current index" zero "graph-refresh: OK" "$G" graph-refresh
printf '\n\ndef added_fn() -> int:\n    return compute(1)\n' >>"$G/src/alpha/core.py"
stale "09b an edited .py is stale" "0 added, 1 modified, 0 removed"
expect "09c ... impact too" 3 "the index is stale" "$G" impact compute $R
expect "09d ... query too" 3 "the index is stale" "$G" query compute $R
git -C "$G" checkout -q src/alpha/core.py
current "09e reverting the edit makes it current"
printf 'def brand_new() -> None:\n    pass\n' >"$G/src/alpha/extra.py"
stale "09f an added .py is stale" "1 added, 0 modified, 0 removed"
mv "$G/src/alpha/extra.py" "$TMP/extra.held"
current "09g removing it makes it current"
mv "$G/src/beta/__init__.py" "$TMP/beta.held"
stale "09h a deleted .py is stale" "0 added, 0 modified, 1 removed"
mv "$TMP/beta.held" "$G/src/beta/__init__.py"
current "09i restoring it makes it current"
printf 'on: push\n' >>"$G/ci.yml"
stale "09j an edited YAML file is stale" "0 added, 1 modified, 0 removed"
git -C "$G" checkout -q ci.yml
cp -p "$G/src/alpha/core.py" "$TMP/core.held"
sed -i 's/x + 1/x + 2/' "$G/src/alpha/core.py"
touch -r "$TMP/core.held" "$G/src/alpha/core.py"
stale "09k a same-size edit with the mtime restored is stale" "0 added, 1 modified, 0 removed"
cp -p "$TMP/core.held" "$G/src/alpha/core.py"
current "09l restoring it makes it current"
printf '\n# a code change\n' >>"$G/src/alpha/core.py"
git -C "$G" commit -qam 'code change'
stale "09m a commit that changes code is stale" "0 added, 1 modified, 0 removed"
expect_mk "09n make graph-refresh cures it" zero "graph-refresh: OK - fxrepo at $(short "$G"): sync in" "$G" graph-refresh
current "09o ... and it answers"
git -C "$G" checkout -q HEAD~1
stale "09p checking out older code is stale" "0 added, 1 modified, 0 removed"
git -C "$G" checkout -q master
current "09q returning makes it current"
group_end 09

# --- 10 not stale: what the graph does not index cannot make it wrong -----------
BUILT="$(short "$G")"
printf 'more\n' >>"$G/notes.md"
git -C "$G" commit -qam 'docs only'
expect "10a a doc-only commit stays current, and the first line names both commits" 0 "HEAD $(short "$G") (worktree clean), index built at $BUILT," "$G" context compute $R
touch "$G/src/alpha/core.py"
expect "10b touch alone stays current" 0 "(worktree clean)" "$G" context compute $R
printf 'echo more\n' >>"$G/script.sh"
expect "10c an edited Bash file stays current, and the first line says dirty" 0 "(worktree dirty)" "$G" context compute $R
printf 'b = 2\n' >>"$G/conf.toml"
expect "10d an edited TOML file stays current" 0 "(worktree dirty)" "$G" context compute $R
printf 'more\n' >>"$G/notes.md"
expect "10e an edited Markdown file stays current" 0 "(worktree dirty)" "$G" context compute $R
git -C "$G" checkout -q script.sh conf.toml notes.md
expect "10f a clean worktree says clean again" 0 "(worktree clean)" "$G" context compute $R
group_end 10

# --- 11 races: the lock closes the gap a status check alone leaves --------------
holder() { # holder <lock-file> <EX|SH> <ready-file>: holds the lock until killed
  "$PY" -I -B -c 'import fcntl, os, sys, time
mode = getattr(fcntl, "LOCK_" + sys.argv[2])
fd = os.open(sys.argv[1], os.O_RDWR)
fcntl.flock(fd, mode)
open(sys.argv[3], "w").close()
time.sleep(120)' "$1" "$2" "$3" &
  HOLDER=$!
  BACKGROUND+=("$HOLDER")
  local i=0
  while [ ! -e "$3" ] && [ "$i" -lt 100 ]; do
    sleep 0.1
    i=$((i + 1))
  done
}
holder "$G/.codegraph/prism.lock" EX "$TMP/ex.ready"
expect "11a a refresh in progress: context exits 3" 3 "a refresh is running; retry when it finishes" "$G" context compute $R
expect "11b ... impact too" 3 "a refresh is running" "$G" impact compute $R
expect "11c ... query too" 3 "a refresh is running" "$G" query compute $R
expect_mk "11d ... and a second refresh is refused" nonzero "a refresh or a query holds the index; retry" "$G" graph-refresh
kill -9 "$HOLDER"
wait "$HOLDER" 2>/dev/null
expect "11e the lock released: it answers" 0 "**compute** (function)" "$G" context compute $R
holder "$G/.codegraph/prism.lock" SH "$TMP/sh.ready"
expect_mk "11f a query in progress: a refresh is refused" nonzero "a refresh or a query holds the index; retry" "$G" graph-refresh
[ -f "$STAMP" ]
check "11g ... and a refused refresh leaves the stamp alone" $?
expect "11h ... and queries still answer" 0 "**compute** (function)" "$G" context compute $R
kill -9 "$HOLDER"
wait "$HOLDER" 2>/dev/null
B="$(fixture big)"
mkdir -p "$B/src/big"
printf 'def big_target() -> int:\n    return 1\n' >"$B/src/big/__init__.py"
i=0
while [ "$i" -lt 300 ]; do
  printf 'from big import big_target\n\n\ndef caller_%s() -> int:\n    return big_target()\n' "$i" >"$B/src/big/m$i.py"
  i=$((i + 1))
done
git -C "$B" add -A
git -C "$B" commit -qm big
mk "$B" graph-refresh >"$TMP/race.out" 2>&1 &
RACE=$!
BACKGROUND+=("$RACE")
bad=0
refused=0
while kill -0 "$RACE" 2>/dev/null; do
  out="$(q "$B" impact big_target --depth 1 $R)"
  rc=$?
  case "$rc" in
    3) refused=$((refused + 1)) ;;
    0)
      c=0
      while [ "$c" -lt 300 ]; do
        grep -qE "function +caller_$c:[0-9]+" <<<"$out" || bad=$((bad + 1))
        c=$((c + 50))
      done
      ;;
    *) bad=$((bad + 1)) ;;
  esac
done
wait "$RACE"
rc=$?
[ "$rc" -eq 0 ] && [ "$bad" -eq 0 ] && [ "$refused" -gt 0 ]
check "11i queries during a real build: each exits 3 or gives the whole answer, never part of one ($refused refused)" $?
group_end 11

# --- 12 refresh failure ---------------------------------------------------------
d="$(stub_fixture sync-fails '' 'echo boom >&2; exit 5')"
expect_mk "12a a failing sync fails the refresh" nonzero "codegraph sync exited 5: boom" "$d" graph-refresh
[ ! -e "$d/.codegraph/prism-stamp.json" ]
check "12b ... and leaves no stamp" $?
expect "12c ... so queries fail closed" 3 "is missing or garbled" "$d" context compute $R
d="$(stub_fixture build-fails '{"initialized":false}' 'echo boom >&2; exit 5')"
expect_mk "12d a failing build fails the refresh" nonzero "codegraph build exited 5: boom" "$d" graph-refresh
[ ! -e "$d/.codegraph/prism-stamp.json" ]
check "12e ... and leaves no stamp" $?
d="$(stub_fixture sync-useless '{"pendingChanges":{"modified":1}}' 'exit 0')"
expect_mk "12f a sync that leaves the index stale fails the refresh" nonzero "the sync left no usable index" "$d" graph-refresh
[ ! -e "$d/.codegraph/prism-stamp.json" ]
check "12g ... and leaves no stamp" $?
d="$(stub_fixture build-useless '{"initialized":false}' 'exit 0')"
expect_mk "12h a build that leaves no index fails the refresh" nonzero "the build left no usable index" "$d" graph-refresh
d="$(stub_fixture sync-unreadable '{"pendingChanges":{"modified":1}}' 'printf "{oops" >"$PWD/.stub-status.json"; exit 0')"
expect_mk "12i a sync that leaves an unreadable index fails the refresh" nonzero "the sync left an unreadable index" "$d" graph-refresh
d="$(STUB_VERSION='echo 0.0.1' stub_fixture wrong-tool-refresh)"
cp "$d/.codegraph/prism-stamp.json" "$TMP/stamp.keep"
expect_mk "12j a wrong tool fails the refresh" nonzero "the tool reports version '0.0.1'" "$d" graph-refresh
cmp -s "$TMP/stamp.keep" "$d/.codegraph/prism-stamp.json"
check "12k ... before anything is touched: the stamp is unchanged" $?
d="$(fixture no-tool-refresh)"
rm "$d/tools/prism/graph-tool/node_modules"
expect_mk "12l a missing tool fails the refresh and names the install" nonzero "not found; run: make graph-install" "$d" graph-refresh
[ ! -e "$d/.codegraph" ]
check "12m ... and creates nothing" $?
d="$(stub_fixture killed '{"initialized":false}' 'echo $$ >"$PWD/.stub-pid"; exec sleep 60')"
(cd "$d" && exec env -i PATH=/usr/bin:/bin TMPDIR="$RUN_TMP" .venv/bin/python -I -B tools/prism/graph-query.py refresh) >/dev/null 2>&1 &
KILLED=$!
BACKGROUND+=("$KILLED")
i=0
while [ ! -s "$d/.stub-pid" ] && [ "$i" -lt 100 ]; do
  sleep 0.1
  i=$((i + 1))
done
kill -9 "$KILLED" 2>/dev/null
wait "$KILLED" 2>/dev/null
STUBPID="$(cat "$d/.stub-pid" 2>/dev/null || true)"
[ -n "$STUBPID" ] && kill -9 "$STUBPID" 2>/dev/null
[ -n "$STUBPID" ] && [ ! -e "$d/.codegraph/prism-stamp.json" ]
check "12n a refresh killed mid-build leaves no stamp" $?
status_json "$d" >"$d/.stub-status.json"
expect "12o ... so even a healthy-looking index fails closed" 3 "is missing or garbled" "$d" context compute $R
group_end 12
# A crashed refresh leaves its temp HOME behind; later cases count that dir.
find "$RUN_TMP" -mindepth 1 -delete 2>/dev/null

# --- 13 environment: the caller cannot re-enable telemetry -----------------------
d="$(stub_fixture env-dump)"
(cd "$d" && env -i PATH=/junk:/usr/bin:/bin HOME="$CALLER_HOME" TMPDIR="$RUN_TMP" CODEGRAPH_TELEMETRY=1 DO_NOT_TRACK=0 CODEGRAPH_NO_UPDATE_CHECK=0 CODEGRAPH_NO_DOWNLOAD=0 NODE_OPTIONS=--inspect LD_LIBRARY_PATH=/junk FOO=bar .venv/bin/python -I -B tools/prism/graph-query.py context compute $R) >/dev/null 2>&1
"$PY" -I -B -c 'import sys
got = {}
for line in open(sys.argv[1], encoding="utf-8"):
    k, _, v = line.rstrip("\n").partition("=")
    got[k] = v
for k in ("PWD", "OLDPWD", "_", "SHLVL"):
    got.pop(k, None)
home = got.pop("HOME", "")
tmp = got.pop("TMPDIR", "")
want = {"PATH": "/usr/bin:/bin", "LANG": "C.UTF-8", "LC_ALL": "C.UTF-8", "DO_NOT_TRACK": "1",
        "CODEGRAPH_TELEMETRY": "0", "CODEGRAPH_NO_UPDATE_CHECK": "1", "CODEGRAPH_NO_DOWNLOAD": "1",
        "GIT_OPTIONAL_LOCKS": "0"}
ok = got == want and home == tmp and home != sys.argv[2] and home.startswith(sys.argv[3] + "/")
if not ok:
    print("        got:", got, home, tmp)
sys.exit(0 if ok else 1)' "$d/.stub-env" "$CALLER_HOME" "$RUN_TMP"
check "13a the tool's environment is exactly the wrapper's, whatever the caller sets" $?
mk "$d" graph-refresh CODEGRAPH_TELEMETRY=1 >/dev/null 2>&1
! grep -qE '^CODEGRAPH_TELEMETRY=1|^DO_NOT_TRACK=0' "$d/.stub-env" && grep -qxF 'CODEGRAPH_TELEMETRY=0' "$d/.stub-env"
check "13b ... through make graph-refresh too" $?
HOME13="$TMP/home13"
TMP13="$TMP/tmp13"
mkdir -p "$HOME13" "$TMP13"
for verb in 'context compute' 'impact compute' 'query compute' 'refresh'; do
  args="$verb"
  [ "$verb" = refresh ] || args="$verb $R"
  (cd "$G" && env -i PATH=/usr/bin:/bin HOME="$HOME13" TMPDIR="$TMP13" CODEGRAPH_TELEMETRY=1 DO_NOT_TRACK=0 strace -f -qq -e trace=connect -o "$TMP/connect.log" .venv/bin/python -I -B tools/prism/graph-query.py $args) >/dev/null 2>&1
  rc=$?
  [ "$rc" -eq 0 ] && ! grep -q 'AF_INET' "$TMP/connect.log"
  check "13c strace: $verb exits 0 with no AF_INET or AF_INET6 connect, with telemetry asked for" $?
done
[ -z "$(find "$HOME13" -mindepth 1 -print -quit)" ]
check "13d nothing is written to the caller's HOME" $?
[ -z "$(find "$TMP13" -mindepth 1 -print -quit)" ]
check "13e the temp HOME is removed on exit" $?
[ -z "$(find "$TMP" -name 'telemetry-queue*' -print -quit)" ]
check "13f no telemetry queue exists anywhere" $?
group_end 13

# --- 14 no network --------------------------------------------------------------
sealed() { # sealed <cwd> args...: no network, nothing writable outside the temp dir
  local d="$1"
  shift
  bwrap --ro-bind / / --dev /dev --proc /proc --bind "$TMP" "$TMP" --unshare-net --die-with-parent --new-session --chdir "$d" "$@"
}
[ "$(sealed "$TMP" tail -n +3 /proc/net/dev | wc -l)" = 1 ]
check "14a (companion) the sandbox has only a loopback interface" $?
S="$(fixture sealed-run)"
SEALQ=(env -i PATH=/usr/bin:/bin HOME="$CALLER_HOME" TMPDIR="$RUN_TMP" .venv/bin/python -I -B tools/prism/graph-query.py)
out="$(sealed "$S" "${SEALQ[@]}" refresh 2>&1)"
rc=$?
[ "$rc" -eq 0 ] && grep -qF 'graph-refresh: OK' <<<"$out"
check "14b no network: refresh builds" $?
for verb in context impact query; do
  out="$(sealed "$S" "${SEALQ[@]}" "$verb" compute $R 2>&1)"
  rc=$?
  [ "$rc" -eq 0 ] && grep -qF 'graph: current' <<<"$out"
  check "14c no network: $verb answers" $?
done
group_end 14

# --- 15 docs safe: the --skip-agents-md analog ----------------------------------
D="$(fixture docs)"
printf '# Agents\n' >"$D/AGENTS.md"
printf '# Claude\n' >"$D/CLAUDE.md"
printf '# Orchestrator\n' >"$D/ORCHESTRATOR.md"
git -C "$D" add -A
git -C "$D" commit -qm docs
sums() { (cd "$D" && sha256sum AGENTS.md CLAUDE.md ORCHESTRATOR.md .gitignore .git/config; find .git/hooks -type f -exec sha256sum {} + 2>/dev/null | LC_ALL=C sort); }
DOCS="$(sums)"
mk "$D" graph-refresh >/dev/null 2>&1
mk "$D" graph-refresh >/dev/null 2>&1
q "$D" context compute $R >/dev/null
q "$D" impact compute $R >/dev/null
q "$D" query compute $R >/dev/null
[ "$(sums)" = "$DOCS" ]
check "15a the docs, .gitignore, .git/config and the hooks are byte-identical after refreshes and verbs" $?
[ -z "$(git -C "$D" status --porcelain)" ]
check "15b git status shows nothing new" $?
[ -z "$(find "$D/.codegraph" -name '*.md' -print -quit)" ]
check "15c the index holds no Markdown, so the markdown stage cannot trip on it" $?
d="$(fixture no-ignore)"
sed -i '/^\.codegraph\/$/d' "$d/.gitignore"
git -C "$d" add -A
git -C "$d" commit -qm 'drop the entry'
mk "$d" graph-refresh >/dev/null 2>&1
added="$(git -C "$d" add -n -A)" && grep -qF '.codegraph/.gitignore' <<<"$added"
check "15d (companion) without the repo's .gitignore entry, git add -A would commit the tool's own .gitignore" $?
touch "$D/src/alpha/core.py"
INDEXSUM="$(sha256sum "$D/.git/index")"
q "$D" impact compute $R >/dev/null
[ "$(sha256sum "$D/.git/index")" = "$INDEXSUM" ]
check "15e a query does not rewrite .git/index, even with a touched file to refresh" $?
group_end 15

# --- 16 recipes -------------------------------------------------------------------
d="$(fixture shell-pins)"
expect_mk "16a graph-refresh: SHELL and .SHELLFLAGS on the command line are inert" zero "graph-refresh: OK" "$d" graph-refresh SHELL=/bin/true .SHELLFLAGS=-nc
out="$(cd "$d" && timeout 120 env HOME="$CALLER_HOME" TMPDIR="$RUN_TMP" .SHELLFLAGS=-nc make -f "$MAKEFILE" graph-refresh 2>&1)"
rc=$?
[ "$rc" -eq 0 ] && grep -qF 'graph-refresh: OK' <<<"$out"
check "16b graph-refresh: .SHELLFLAGS in the environment is inert" $?
d="$(fixture no-python)"
rm "$d/.venv"
expect_mk "16c graph-refresh: a missing interpreter fails" nonzero "graph-refresh: FAIL - .venv/bin/python not found; install the locked dev tools: make dev" "$d" graph-refresh
d="$(fixture no-wrapper)"
rm "$d/tools/prism/graph-query.py"
expect_mk "16d graph-refresh: a missing wrapper fails" nonzero "graph-refresh: FAIL - tools/prism/graph-query.py not found" "$d" graph-refresh
FAKE="$TMP/fake-npm"
mkdir -p "$FAKE"
fake_npm() { # fake_npm <exit-status>
  cat >"$FAKE/npm" <<EOF
#!/bin/sh
printf '%s\n' "\$*" >"$FAKE/args"
env >"$FAKE/env"
exit $1
EOF
  chmod +x "$FAKE/npm"
}
run_install() { # run_install <fixture> [PATH]
  (cd "$1" && timeout 120 env PATH="${2:-$FAKE:/usr/bin:/bin}" HOME="$CALLER_HOME" TMPDIR="$RUN_TMP" npm_config_registry=http://registry.invalid/ npm_config_userconfig=/nonexistent "$(command -v make)" -f "$MAKEFILE" graph-install 2>&1)
}
d="$(fixture install-ok)"
fake_npm 0
out="$(run_install "$d")"
rc=$?
[ "$rc" -eq 0 ] && grep -qF "graph-install: OK - $PACKAGE $PIN" <<<"$out"
check "16e graph-install: a clean npm ci and the right version pass" $?
grep -qxF 'ci --prefix tools/prism/graph-tool --ignore-scripts --no-audit --no-fund --no-progress' "$FAKE/args"
check "16f graph-install: npm ci, the prefix, no install scripts" $?
"$PY" -I -B -c 'import sys
env = dict(line.rstrip("\n").split("=", 1) for line in open(sys.argv[1], encoding="utf-8") if "=" in line)
tmp = env.get("HOME", "")
ok = tmp.startswith(sys.argv[2] + "/prism-graph-install.") and tmp != sys.argv[3]
ok = ok and env.get("TMPDIR") == tmp and env.get("npm_config_cache") == tmp + "/cache"
ok = ok and env.get("npm_config_userconfig") == tmp + "/npmrc"
ok = ok and env.get("npm_config_globalconfig") == tmp + "/npmrc-global"
ok = ok and "npm_config_registry" not in env
sys.exit(0 if ok else 1)' "$FAKE/env" "$RUN_TMP" "$CALLER_HOME"
check "16g graph-install: HOME, cache and configs are its temp dir, and the caller's npm settings do not reach it" $?
[ -z "$(find "$RUN_TMP" -maxdepth 1 -name 'prism-graph-install.*' -print -quit)" ]
check "16h graph-install: the temp dir is removed" $?
d="$(fixture install-fails)"
fake_npm 1
out="$(run_install "$d")"
rc=$?
[ "$rc" -ne 0 ] && grep -qF 'graph-install: FAIL - npm ci failed' <<<"$out"
check "16i graph-install: a failed npm ci fails (a hash that does not verify lands here)" $?
d="$(fixture install-skipped)"
rm "$d/tools/prism/graph-tool/node_modules"
fake_npm 0
out="$(run_install "$d")"
rc=$?
[ "$rc" -ne 0 ] && grep -qF 'not found; run: make graph-install' <<<"$out"
check "16j graph-install: npm ci exiting 0 with nothing installed fails" $?
d="$(STUB_VERSION='echo 0.0.1' stub_fixture install-wrong)"
fake_npm 0
out="$(run_install "$d")"
rc=$?
[ "$rc" -ne 0 ] && grep -qF "the tool reports version '0.0.1'" <<<"$out"
check "16k graph-install: the wrong version installed fails" $?
d="$(fixture install-no-npm)"
EMPTY="$TMP/empty-path"
mkdir -p "$EMPTY"
out="$(run_install "$d" "$EMPTY")"
rc=$?
[ "$rc" -ne 0 ] && grep -qF 'graph-install: FAIL - npm not found on PATH' <<<"$out"
check "16l graph-install: no npm fails" $?
d="$(fixture install-no-python)"
rm "$d/.venv"
out="$(run_install "$d")"
rc=$?
[ "$rc" -ne 0 ] && grep -qF 'graph-install: FAIL - .venv/bin/python not found' <<<"$out"
check "16m graph-install: a missing interpreter fails" $?
d="$(fixture install-no-lock)"
rm "$d/tools/prism/graph-tool/package-lock.json"
out="$(run_install "$d")"
rc=$?
[ "$rc" -ne 0 ] && grep -qF 'package-lock.json not found' <<<"$out"
check "16n graph-install: a missing lock fails" $?
out="$(cd "$d" && timeout 60 env HOME="$CALLER_HOME" TMPDIR="$RUN_TMP" make -f "$MAKEFILE" verify -n 2>&1)"
grep -qF 'verify: FAIL - refused' <<<"$out"
check "16o the gate guard still refuses -n on verify" $?
group_end 16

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
# guard-m: both snapshots must read the same git config (a global core.excludesFile flips !! and ??).
order_ok="$(awk '/^export GIT_CONFIG_NOSYSTEM=1 /{e=NR} /^BEFORE="\$\(snapshot\)"$/{b=NR} END{print (e && b > e) ? 0 : 1}' "${BASH_SOURCE[0]}")"
check "guard-m the snapshot is taken after the git config isolation" "$order_ok"
SCAN_RE='(^|[^|])\|[[:space:]]*(LC_ALL=[^[:space:]]+[[:space:]]+)?(command[[:space:]]+)?[ef]?grep[[:space:]]([^|)]*[[:space:]])?(-q[[:alpha:]]*|-[[:alpha:]]*[a-df-z]q[[:alpha:]]*|--quiet|--silent)([[:space:]]|$)'
scan_found="$(awk '{ if (buf != "") $0 = buf " " $0; if ($0 ~ /\|[ \t]*\\?[ \t]*$/ && $0 !~ /\|\|[ \t]*\\?[ \t]*$/) { buf = $0; next } buf = ""; print }' "${BASH_SOURCE[0]}" | grep -vE '^[[:space:]]*#' | grep -E -- "$SCAN_RE")"
scan_sample="a | gr""ep -qF b"
if [ -z "$scan_found" ] && grep -qE -- "$SCAN_RE" <<<"$scan_sample"; then
  pass "guard-scan no pipeline into grep -q in this file (and the scan matches a sample)"
else
  fail "guard-scan a pipeline into grep -q came back: $scan_found"
fi
group_end guard

# --- 17 real tree ---------------------------------------------------------------
worktree_check "17a the real worktree is unchanged (git status incl. ignored + content hashes)" "17a the real worktree changed during the test"
for p in "${BACKGROUND[@]:-}"; do
  [ -n "$p" ] && kill -9 "$p" 2>/dev/null
done
sleep 0.2
[ -z "$(ps -eo args | grep -F "$TMP" | grep -v grep || true)" ]
check "17b no fixture process is left" $?
cleanup
if [ ! -e "$TMP" ]; then
  pass "17c the temp dir is removed"
else
  fail "17c the temp dir $TMP still exists"
fi
group_end 17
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
  echo "graph-gate-test: OK - ${N}/${N} checks passed"
  exit 0
fi
echo "graph-gate-test: FAILED - ${FAILED} of ${N} checks failed"
exit 1
