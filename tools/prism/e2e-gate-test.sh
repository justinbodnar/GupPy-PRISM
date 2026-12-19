#!/usr/bin/env bash
#
# tools/prism/e2e-gate-test.sh — CLI self-test for the e2e gate (the Makefile
# `e2e` stage, tools/prism/e2e.toml, tools/prism/e2e-pytest.ini and
# tools/prism/e2e-check.py; ADR-0013).
#
# Run on demand: tools/prism/e2e-gate-test.sh [BROWSERS_DIR]   (exit 0 = all
# cases pass). BROWSERS_DIR defaults to <repo>/.venv/ms-playwright.
# Needs make, git, strace, bwrap, the locked dev tools (make dev) and the
# pinned chromium-headless-shell build installed in BROWSERS_DIR. It never
# downloads a browser, never reaches the network and never skips: without the
# build it exits 1 and prints the install command (an unhashed download from
# Playwright's CDN, so it needs approval; ADR-0013).
#
# Deliberately NOT chained into `make verify`. Run it after touching the e2e
# recipe, the checker, the declaration or the ini, or after bumping playwright
# or pytest (the expected messages are playwright 1.64.0's and pytest
# 9.1.1's). Fixture cases run the REAL Makefile recipe (make -f
# <repo>/Makefile -C <fixture> e2e) against fixture git worktrees that hold
# copies of the real checker, declaration and ini, symlinks to the real
# .venv/bin/python, pytest and playwright, and text written at run time: a
# stdlib http.server app, its golden-path and error-path specs, and fake
# browser builds. Activated fixtures link .venv/ms-playwright to BROWSERS_DIR
# and drive the real pinned browser. Each case asserts both the exit code and
# case-specific output, so a case cannot pass for the wrong reason;
# companions run the bare tools to show that each blocked channel is real.
#
# Safety by construction:
#   - everything lives in one throwaway mktemp dir; git never searches above
#     it (GIT_CEILING_DIRECTORIES) and fixture git ignores the global and
#     system config; the real worktree is only ever READ (case 20 compares git
#     status snapshots, ignored files included, plus content hashes);
#   - every stage run gets a TMPDIR and a HOME inside the temp dir, and group
#     18 checks that the stage left nothing there or in any fixture;
#   - BROWSERS_DIR is only read (18e compares its digest and mtimes);
#   - every probe that could touch the network runs sealed in
#     `bwrap --unshare-net`;
#   - the temp dir is removed by an EXIT trap (INT/TERM/HUP exit through it),
#     and case 20 re-checks that it is gone.

set -uo pipefail

# The caller's environment must not steer make, git, Python, pytest or
# Playwright here; the stage scrubs its own (group 11 sets these on purpose).
for v in $(env | sed -n 's/^\(PYTHON[A-Za-z0-9_]*\|PYTEST_[A-Za-z0-9_]*\|PLAYWRIGHT_[A-Za-z0-9_]*\|PW[A-Za-z0-9_]*\|DEBUG[A-Za-z0-9_]*\|SELENIUM_[A-Za-z0-9_]*\|npm_config_[A-Za-z0-9_]*\|npm_package_config_[A-Za-z0-9_]*\|NODE_[A-Za-z0-9_]*\|E2E_[A-Za-z0-9_]*\)=.*/\1/p'); do
  unset "$v"
done
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE MAKEFLAGS GNUMAKEFLAGS MFLAGS MAKEFILES MAKELEVEL DISPLAY WAYLAND_DISPLAY

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(git -C "$HERE" rev-parse --show-toplevel 2>/dev/null || true)"
if [ -z "$ROOT" ]; then
  echo "e2e-gate-test: $HERE is not inside a git worktree" >&2
  exit 1
fi
MAKEFILE="$ROOT/Makefile"
CHECK="$ROOT/tools/prism/e2e-check.py"
DECL="$ROOT/tools/prism/e2e.toml"
INI="$ROOT/tools/prism/e2e-pytest.ini"
PY="$ROOT/.venv/bin/python"
PYTEST="$ROOT/.venv/bin/pytest"
PW="$ROOT/.venv/bin/playwright"
VENV_BIN="$ROOT/.venv/bin"
for f in "$MAKEFILE" "$CHECK" "$DECL" "$INI" "$ROOT/pyproject.toml" "$ROOT/uv.lock"; do
  if [ ! -f "$f" ]; then
    echo "e2e-gate-test: $f not found" >&2
    exit 1
  fi
done
for t in make git strace bwrap sha256sum; do
  if ! command -v "$t" >/dev/null 2>&1; then
    echo "e2e-gate-test: $t not found on PATH (needed: make, git, strace, bwrap, sha256sum)" >&2
    exit 1
  fi
done
MAKE="$(command -v make)"
STRACE="$(command -v strace)"
BWRAP="$(command -v bwrap)"
PIN="$(sed -n 's/^override PLAYWRIGHT_VERSION := //p' "$MAKEFILE")"
PYTEST_PIN="$(sed -n 's/^PYTEST_VERSION := //p' "$MAKEFILE")"
if [ ! -x "$PY" ] || [ ! -x "$PYTEST" ] || [ ! -x "$PW" ]; then
  echo "e2e-gate-test: $PY, $PYTEST or $PW not found - run make dev first" >&2
  exit 1
fi
VER="$(env -i PATH=/usr/bin:/bin HOME=/nonexistent PYTHONDONTWRITEBYTECODE=1 "$PW" --version 2>/dev/null | sed -n '1s/^Version \([^ ]*\)$/\1/p')"
if [ -z "$PIN" ] || [ "$VER" != "$PIN" ]; then
  echo "e2e-gate-test: $PW reports '$VER'; the Makefile pins '$PIN' - run make dev" >&2
  exit 1
fi
VER="$(PYTHONDONTWRITEBYTECODE=1 "$PYTEST" --version 2>/dev/null | sed -n '1s/^pytest \([^ ]*\).*/\1/p')"
if [ -z "$PYTEST_PIN" ] || [ "$VER" != "$PYTEST_PIN" ]; then
  echo "e2e-gate-test: $PYTEST reports '$VER'; the Makefile pins '$PYTEST_PIN' - run make dev" >&2
  exit 1
fi
BROWSERS_ARG="${1:-$ROOT/.venv/ms-playwright}"
BROWSERS="$(cd "$BROWSERS_ARG" 2>/dev/null && pwd)" || BROWSERS=""
ARCH="$(uname -m)"
DIGEST_OUT=""
if [ -n "$BROWSERS" ]; then
  DIGEST_OUT="$(env -i PATH=/usr/bin:/bin TMPDIR="${TMPDIR:-/tmp}" "$PY" -I -B "$CHECK" digest "$PW" "$BROWSERS" 2>&1)"
fi
REAL_DIGEST="$(printf '%s\n' "$DIGEST_OUT" | sed -n "s/^$ARCH = \"\([0-9a-f]\{64\}\)\"$/\1/p")"
REV="$(printf '%s\n' "$DIGEST_OUT" | sed -n 's/^# chromium-headless-shell \([0-9]*\) (.*/\1/p')"
BVER="$(printf '%s\n' "$DIGEST_OUT" | sed -n 's/^# chromium-headless-shell [0-9]* (\([^)]*\)).*/\1/p')"
if [ -z "$REAL_DIGEST" ] || [ -z "$REV" ] || [ -z "$BVER" ]; then
  echo "e2e-gate-test: the pinned chromium-headless-shell build is not installed in '$BROWSERS_ARG':" >&2
  printf '%s\n' "$DIGEST_OUT" | sed 's/^/    /' >&2
  echo "e2e-gate-test: install it once (network; an unhashed download that needs approval, ADR-0013), then re-run:" >&2
  echo "    PLAYWRIGHT_BROWSERS_PATH=\"$BROWSERS_ARG\" $PW install --only-shell chromium" >&2
  exit 1
fi

TMP="$(mktemp -d "${TMPDIR:-/tmp}/e2e-gate-test.XXXXXX")" || exit 1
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
PLAN="00:5 01:2 02:16 03:19 04:8 05:4 06:3 07:6 08:7 09:6 10:12 11:28 12:9 13:8 14:5 15:2 16:5 17:3 18:5 19:9 guard:12 20:5"
SELF_NAME="e2e-gate-test"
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
# Every stage run below makes its temp dir here, with this HOME; group 18
# checks that both are left empty.
STAGE_TMP="$TMP/stage-tmp"
CALLER_HOME="$TMP/caller-home"
OUTDIR="$TMP/out"
mkdir -p "$STAGE_TMP" "$CALLER_HOME" "$OUTDIR" "$TMP/fx" "$TMP/st" "$TMP/bare-home" "$TMP/bare-tmp" "$TMP/empty-bin"
export TMPDIR="$STAGE_TMP"
: >"$TMP/start-marker"
sleep 1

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
show() { printf '%s\n' "$OUT" | tail -40 | sed 's/^/        /'; }

# fgit <args>: git for fixtures, with no global or system config.
fgit() { GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 git "$@"; }

# commit <dir>: commit everything in a fixture.
commit() {
  fgit -C "$1" add -A &&
    fgit -C "$1" -c user.name=e2e-gate-test -c user.email=e2e-gate-test@example.invalid \
      -c commit.gpgsign=false -c core.hooksPath=/dev/null commit -q -m fixture
}

# write <file>: stdin to a fixture file, making its directory.
write() {
  mkdir -p "$(dirname "$1")"
  cat >"$1"
}

# --- fixture text, written at run time ------------------------------------------

IFS= read -r -d '' LIB <<'EOF'
"""Fixture library (no UI)."""


def add(a: int, b: int) -> int:
    return a + b
EOF

IFS= read -r -d '' APP_MAIN <<'EOF'
"""Fixture UI: a home page with a link, an about page and a 404 page.

argv: PORT [MODE [OUT]]. Modes: ok; never (never binds); exit (exits 3); 500
(every page is a 500); stubborn (ignores SIGTERM); env (writes its argv port
and environment to OUT); proxy (tries http://192.0.2.1/ and writes the
outcome to OUT).
"""

import os
import signal
import sys
import time
import urllib.request
from http.server import BaseHTTPRequestHandler, HTTPServer

PORT = int(sys.argv[1])
MODE = sys.argv[2] if len(sys.argv) > 2 else "ok"
OUT = sys.argv[3] if len(sys.argv) > 3 else ""
PAGES = {
    "/": b"<!doctype html><title>Fixture</title><h1>Fixture home</h1><a href='/about'>About</a>",
    "/about": b"<!doctype html><title>About</title><h1>About the fixture</h1>",
}
MISSING = b"<!doctype html><title>Not found</title><h1>Page not found</h1>"


class Handler(BaseHTTPRequestHandler):
    def do_GET(self) -> None:
        body = PAGES.get(self.path, MISSING)
        status = 500 if MODE == "500" else (200 if self.path in PAGES else 404)
        self.send_response(status)
        self.send_header("Content-Type", "text/html; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, format: str, *args: object) -> None:
        return


if MODE == "never":
    time.sleep(3600)
if MODE == "exit":
    sys.exit(3)
if MODE == "stubborn":
    signal.signal(signal.SIGTERM, signal.SIG_IGN)
if MODE == "env":
    with open(OUT, "w") as handle:
        handle.write(f"argv-port={PORT}\n")
        for key in sorted(os.environ):
            handle.write(f"{key}={os.environ[key]}\n")
if MODE == "proxy":
    try:
        urllib.request.urlopen("http://192.0.2.1/", timeout=5)
        result = "reached 192.0.2.1"
    except Exception as exc:
        result = f"{type(exc).__name__}: {exc}"
    with open(OUT, "w") as handle:
        handle.write(result + "\n")
HTTPServer(("127.0.0.1", PORT), Handler).serve_forever()
EOF

# The golden-path spec, with @MARKERS@ that variants replace (golden below).
IFS= read -r -d '' GOLDEN_TMPL <<'EOF'
"""Golden path: the home page renders and its link leads to the about page."""

import os
import time
import warnings

import pytest
from playwright.sync_api import expect, sync_playwright

BASE_URL = os.environ["E2E_BASE_URL"]
@HEADER@


@DECORATOR@
def test_golden_path(@PARAMS@) -> None:
    @PRE@
    with sync_playwright() as p:
        browser = p.chromium.launch(@LAUNCH@)
        page = browser.new_page()
        @MID@
        page.goto(BASE_URL + "/")
        expect(page.get_by_role("heading", level=1)).to_have_text("@HEADING@")
        page.get_by_role("link", name="About").click()
        expect(page.get_by_role("heading", level=1)).to_have_text("About the fixture")
        browser.close()


@FOOTER@
EOF

IFS= read -r -d '' ERROR_TMPL <<'EOF'
"""Error path: an unknown URL renders the app's 404 page with status 404."""

import os

from playwright.sync_api import expect, sync_playwright

BASE_URL = os.environ["E2E_BASE_URL"]
@HEADER@


def test_error_path() -> None:
    with sync_playwright() as p:
        browser = p.chromium.launch()
        page = browser.new_page()
        response = page.goto(BASE_URL + "/no-such-page")
        assert response is not None
        assert response.status == @STATUS@
        expect(page.get_by_role("heading", level=1)).to_have_text("Page not found")
        browser.close()
EOF

IFS= read -r -d '' EXTRA_SPEC <<'EOF'
"""More specs: a Test class and a parametrized test."""

import os

import pytest
from playwright.sync_api import expect, sync_playwright

BASE_URL = os.environ["E2E_BASE_URL"]


class TestAbout:
    def test_about_heading(self) -> None:
        with sync_playwright() as p:
            browser = p.chromium.launch()
            page = browser.new_page()
            page.goto(BASE_URL + "/about")
            expect(page.get_by_role("heading", level=1)).to_have_text("About the fixture")
            browser.close()


@pytest.mark.parametrize("path", ["/", "/about"])
def test_pages_answer(path: str) -> None:
    with sync_playwright() as p:
        browser = p.chromium.launch()
        page = browser.new_page()
        response = page.goto(BASE_URL + path)
        assert response is not None
        assert response.status == 200
        browser.close()
EOF

# A bare launch, outside the stage, for the companions of group 11.
IFS= read -r -d '' LAUNCH_PY <<'EOF'
from playwright.sync_api import sync_playwright

with sync_playwright() as p:
    browser = p.chromium.launch(timeout=20000)
    print("LAUNCHED", browser.version)
    browser.close()
EOF
printf '%s\n' "$LAUNCH_PY" >"$TMP/launch.py"
printf '%s\n' 'console.log("INJECTED-BY-NODE_OPTIONS");' >"$TMP/inject.js"
write "$TMP/fakepkgs/playwright/__init__.py" <<'EOF'
print("FAKE-PLAYWRIGHT-FROM-PYTHONPATH")
EOF

# subst <text> [KEY=value ...]: replace each @KEY@ marker (unset ones become
# their default: PRE/MID pass, STATUS 404, HEADING Fixture home, others empty).
subst() {
  local text="$1" kv key value
  shift
  local -A values=([HEADER]="" [DECORATOR]="" [PARAMS]="" [PRE]="pass" [LAUNCH]="" [MID]="pass" [HEADING]="Fixture home" [FOOTER]="" [STATUS]="404")
  for kv in "$@"; do
    key="${kv%%=*}"
    value="${kv#*=}"
    values[$key]="$value"
  done
  for key in "${!values[@]}"; do
    text="${text//@${key}@/${values[$key]}}"
  done
  printf '%s\n' "$text"
}
golden() { # golden <dir> [KEY=value ...]
  local d="$1"
  shift
  subst "$GOLDEN_TMPL" "$@" | write "$d/tests/e2e/e2e_golden_path.py"
}
errorspec() { # errorspec <dir> [KEY=value ...]
  local d="$1"
  shift
  subst "$ERROR_TMPL" "$@" | write "$d/tests/e2e/e2e_error_path.py"
}

# act_decl <dir> [mode] [ready_timeout] [run_timeout] [digest-table-line]: an
# activated declaration serving the fixture app in <mode>; OUT is
# $OUTDIR/<fixture>.out.
act_decl() {
  local d="$1" mode="${2:-ok}" ready="${3:-20}" runt="${4:-120}" dig="${5:-$ARCH = \"$REAL_DIGEST\"}"
  write "$d/tools/prism/e2e.toml" <<EOF
[e2e]
ui = true
server = ["{python}", "-m", "fxui", "{port}", "$mode", "$OUTDIR/$(basename "$d").out"]
ready_path = "/"
ready_timeout = $ready
run_timeout = $runt

[e2e.browser_sha256]
$dig
EOF
}

# fixture <name> [noui|ui]: a fixture git worktree under $TMP/fx/<name>, with
# copies of the real checker and ini and links to the real tools; noui copies
# the real declaration and holds a plain library, ui serves the fixture app
# with the golden and error specs and links .venv/ms-playwright to
# BROWSERS_DIR. Prints its path.
fixture() {
  local t="$TMP/fx/$1" mode="${2:-noui}"
  mkdir -p "$t/tools/prism" "$t/.venv/bin"
  cp "$CHECK" "$t/tools/prism/e2e-check.py"
  cp "$INI" "$t/tools/prism/e2e-pytest.ini"
  ln -s "$PY" "$t/.venv/bin/python"
  ln -s "$PYTEST" "$t/.venv/bin/pytest"
  ln -s "$PW" "$t/.venv/bin/playwright"
  printf '.venv/\n' >"$t/.gitignore"
  if [ "$mode" = ui ]; then
    ln -s "$BROWSERS" "$t/.venv/ms-playwright"
    printf '%s\n' '"""Fixture UI package."""' | write "$t/src/fxui/__init__.py"
    printf '%s\n' "$APP_MAIN" | write "$t/src/fxui/__main__.py"
    golden "$t"
    errorspec "$t"
    act_decl "$t"
  else
    cp "$DECL" "$t/tools/prism/e2e.toml"
    printf '%s\n' "$LIB" | write "$t/src/fxlib/__init__.py"
  fi
  fgit -C "$t" init -q
  printf '%s' "$t"
}

# stage <dir> [VAR=value ...]: the real e2e target against <dir>, with the
# given extra environment; sets OUT, RC.
stage() {
  local d="$1"
  shift
  OUT="$(cd "$TMP" && env HOME="$CALLER_HOME" TMPDIR="$STAGE_TMP" "$@" "$MAKE" -s --no-print-directory -f "$MAKEFILE" -C "$d" e2e 2>&1)"
  RC=$?
}

# stage_args <dir> [VAR=value ...] -- <make args>: as stage, with make args.
stage_args() {
  local d="$1"
  shift
  local envs=()
  while [ "$#" -gt 0 ] && [ "$1" != "--" ]; do
    envs+=("$1")
    shift
  done
  [ "$#" -gt 0 ] && shift
  OUT="$(cd "$TMP" && env HOME="$CALLER_HOME" TMPDIR="$STAGE_TMP" "${envs[@]}" "$MAKE" -s --no-print-directory -f "$MAKEFILE" -C "$d" "$@" 2>&1)"
  RC=$?
}

# sealed <cmd...>: no network at all, a read-only root, $TMP writable.
sealed() {
  (cd "$TMP" && "$BWRAP" --unshare-net --ro-bind / / --bind "$TMP" "$TMP" --dev /dev --tmpfs /dev/shm --proc /proc "$@")
}

# bare_env: the emptied environment the bare companions start from.
bare_env() {
  env -i PATH="$VENV_BIN:/usr/bin:/bin" HOME="$TMP/bare-home" TMPDIR="$TMP/bare-tmp" LANG=C.UTF-8 PYTHONDONTWRITEBYTECODE=1 "$@"
}

# bare_pytest <dir> [VAR=value ...] -- [pytest args]: pytest alone, no stage.
bare_pytest() {
  local d="$1"
  shift
  local envs=()
  while [ "$#" -gt 0 ] && [ "$1" != "--" ]; do
    envs+=("$1")
    shift
  done
  [ "$#" -gt 0 ] && shift
  OUT="$(cd "$d" && bare_env E2E_BASE_URL=http://127.0.0.1:9 "${envs[@]}" "$PYTEST" -p no:cacheprovider --basetemp "$TMP/bare-pytest" "$@" 2>&1)"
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

# leftover: pids whose command line names a fixture, or whose environment is a
# stage's (TMPDIR under $STAGE_TMP/); polls up to 10 s for them to go.
leftover() {
  local tries=0 p found
  while :; do
    found=""
    for p in /proc/[0-9]*; do
      [ "${p#/proc/}" = "$$" ] && continue
      if grep -qF -- "$TMP/fx/" < <(tr '\0' ' ' <"$p/cmdline" 2>/dev/null); then found="$found ${p#/proc/}"; fi
      if grep -qF -- "TMPDIR=$STAGE_TMP/" < <(tr '\0' '\n' <"$p/environ" 2>/dev/null); then found="$found ${p#/proc/}"; fi
    done
    if [ -z "$found" ] || [ "$tries" -ge 20 ]; then
      printf '%s' "$found"
      return
    fi
    tries=$((tries + 1))
    sleep 0.5
  done
}

# tree_state <dir>: every path and file hash in a fixture (not .git).
tree_state() {
  (cd "$1" && find . -path ./.git -prune -o -print | LC_ALL=C sort &&
    find . -path ./.git -prune -o -type f -print0 | LC_ALL=C sort -z | xargs -0 -r sha256sum)
}

NOUI="e2e-check: no UI declared (tools/prism/e2e.toml: ui = false) and none found in"
NOUI_TAIL="no specs ran, no browser was launched"
OK_LINE="e2e: OK - playwright $PIN: tools/prism/e2e.toml holds (ADR-0013)"
FAIL_LINE="e2e: FAIL - the declaration in tools/prism/e2e.toml does not hold, or the specs did not all pass"
ACT="passed against chromium-headless-shell $REV ($BVER, sha256 verified)"
TWO="e2e-check: 2 specs in 2 files $ACT"

# --- 00 shape -----------------------------------------------------------------

P_PYPROJECT="$(sed -n 's/^  "playwright==\([^"]*\)",.*/\1/p' "$ROOT/pyproject.toml")"
P_LOCK="$("$PY" -I -B -c 'import sys, tomllib
d = tomllib.load(open(sys.argv[1], "rb"))
print(" ".join(p["version"] for p in d["package"] if p["name"] == "playwright"))' "$ROOT/uv.lock")"
[ -n "$PIN" ] && [ "$PIN" = "$P_PYPROJECT" ] && [ "$PIN" = "$P_LOCK" ]
check "00a the pins agree: Makefile PLAYWRIGHT_VERSION, pyproject.toml and uv.lock all say playwright $PIN" $?

"$PY" -I -B -c 'import sys, tomllib
sys.exit(0 if tomllib.load(open(sys.argv[1], "rb")) == {"e2e": {"ui": False}} else 1)' "$DECL"
check "00b the real tools/prism/e2e.toml is exactly [e2e] ui = false" $?

"$PY" -I -B - "$INI" <<'EOF'
import configparser
import sys

parser = configparser.ConfigParser(interpolation=None)
parser.read_string(open(sys.argv[1], encoding="utf-8").read())
want = {
    "python_files": "e2e_*.py",
    "python_classes": "Test",
    "python_functions": "test",
    "addopts": "--import-mode=importlib -ra",
    "strict": "true",
    "filterwarnings": "error",
    "empty_parameter_set_mark": "fail_at_collect",
    "junit_family": "xunit2",
    "junit_logging": "no",
}
sys.exit(0 if parser.sections() == ["pytest"] and dict(parser["pytest"]) == want else 1)
EOF
check "00c tools/prism/e2e-pytest.ini holds exactly the [pytest] keys and values ADR-0013 sets" $?

REC="$(awk '/^e2e:$/ {on = 1; next} on && /^$/ {exit} on' "$MAKEFILE")"
ok=0
[ "$(printf '%s\n' "$REC" | head -1)" = $'\t@$(VERIFY_MARK)' ] || ok=1
grep -qxF 'e2e: override SHELL := /bin/sh' "$MAKEFILE" || ok=1
grep -qxF 'e2e: override .SHELLFLAGS := -c' "$MAKEFILE" || ok=1
for v in "PLAYWRIGHT_VERSION := $PIN" 'PLAYWRIGHT := .venv/bin/playwright' 'E2E_PYTHON := .venv/bin/python' \
  'E2E_PYTEST := .venv/bin/pytest' 'E2E_CHECK := tools/prism/e2e-check.py' 'E2E_BROWSERS := .venv/ms-playwright'; do
  grep -qxF "override $v" "$MAKEFILE" || {
    ok=1
    echo "        missing: override $v"
  }
done
grep -qF 'scrubbed() { env -i PATH=/usr/bin:/bin ' <<<"$REC" || ok=1
grep -qF -- '-I -B "$(E2E_CHECK)" gate' <<<"$REC" || ok=1
check "00d the recipe: @\$(VERIFY_MARK) first, SHELL and .SHELLFLAGS pinned, every e2e variable override, env -i, the checker at -I -B" $ok

[ ! -x "$CHECK" ] && [ "$(head -c 2 "$CHECK")" != '#!' ] && [ -x "$HERE/e2e-gate-test.sh" ]
check "00e the checker is not executable and has no shebang; this self-test is executable" $?
group_end 00

# --- 01 no UI -------------------------------------------------------------------

NOUI_FX="$(fixture noui)"
stage "$NOUI_FX"
expect "01a ui = false over a tree with no UI passes and says that no spec ran and no browser was launched" 0 "$NOUI" "$NOUI_TAIL" "$OK_LINE"
(cd "$TMP" && env HOME="$CALLER_HOME" TMPDIR="$STAGE_TMP" "$STRACE" -f -qq -e trace=execve -o "$TMP/st/noui-exec.txt" \
  "$MAKE" -s --no-print-directory -f "$MAKEFILE" -C "$NOUI_FX" e2e >/dev/null 2>&1)
r=$?
[ "$r" -eq 0 ] && ! grep -qE 'execve\("[^"]*/(pytest|chrome-headless-shell)"' "$TMP/st/noui-exec.txt" &&
  grep -qE 'execve\("[^"]*/playwright/driver/node"' "$TMP/st/noui-exec.txt"
check "01b the no-UI path runs neither pytest nor a browser (strace execve); it runs only the pinned playwright's driver, for --version" $?
group_end 01

# --- 02 the UI tripwire (ui = false) ------------------------------------------

# trip <id> <label> <0|nonzero> <path> <content> <needle>...: ui = false plus
# one file.
trip() {
  local id="$1" label="$2" want="$3" path="$4" content="$5" d
  shift 5
  d="$(fixture "trip-$id")"
  printf '%s\n' "$content" | write "$d/$path"
  stage "$d"
  expect "02$id $label" "$want" "$@"
}
trip a "an .html under src/ blocks (U2)" nonzero src/fxlib/templates/index.html '<h1>x</h1>' \
  "U2 src/fxlib/templates/index.html: a file a browser renders or runs (.html)" "declares ui = false, but the tree shows a UI" "$FAIL_LINE"
trip b "a .css under src/ blocks (U2)" nonzero src/fxlib/static/app.css 'h1 { color: red; }' "U2 src/fxlib/static/app.css" "$FAIL_LINE"
trip c "a .js under src/ blocks (U2)" nonzero src/fxlib/static/app.js 'console.log(1);' "U2 src/fxlib/static/app.js" "$FAIL_LINE"
d="$(fixture trip-d)"
for f in App.tsx Page.vue Widget.svelte; do printf 'x\n' | write "$d/src/fxlib/ui/$f"; done
stage "$d"
expect "02d .tsx, .vue and .svelte under src/ each block (U2)" nonzero "U2 src/fxlib/ui/App.tsx" "U2 src/fxlib/ui/Page.vue" "U2 src/fxlib/ui/Widget.svelte"
trip e "import flask under src/ blocks (U3)" nonzero src/fxlib/web.py 'import flask' "U3 src/fxlib/web.py:1: imports flask, which serves HTTP to a browser" "$FAIL_LINE"
trip f "from http import server blocks (U3)" nonzero src/fxlib/srv.py 'from http import server' "U3 src/fxlib/srv.py:1: imports http.server" "$FAIL_LINE"
trip g "from wsgiref.simple_server import make_server blocks (U3)" nonzero src/fxlib/wsgi.py 'from wsgiref.simple_server import make_server' "imports wsgiref.simple_server" "$FAIL_LINE"
trip h "import streamlit as st blocks (U3)" nonzero src/fxlib/app.py 'import streamlit as st' "U3 src/fxlib/app.py:1: imports streamlit" "$FAIL_LINE"
trip i "a spec under tests/e2e/ blocks (U1)" nonzero tests/e2e/e2e_golden_path.py 'def test_x() -> None:
    pass' "U1 tests/e2e/e2e_golden_path.py: a browser spec" "$FAIL_LINE"
trip j "any file under tests/e2e/ blocks (U1)" nonzero tests/e2e/README.md '# specs' "U1 tests/e2e/README.md" "$FAIL_LINE"
d="$(fixture trip-k)"
printf '<p>x</p>\n' | write "$d/src/fxlib/page.htm"
commit "$d"
stage "$d"
expect "02k a committed (tracked) UI file blocks as an untracked one does" nonzero "U2 src/fxlib/page.htm" "$FAIL_LINE"
d="$(fixture trip-l)"
printf '.venv/\nsrc/fxlib/build/\n' >"$d/.gitignore"
printf '<p>x</p>\n' | write "$d/src/fxlib/build/out.html"
stage "$d"
expect "02l a gitignored .html does not count (not part of the tree)" 0 "$NOUI" "$OK_LINE"
trip m "a test using http.server does not count (only src/ is checked)" 0 tests/fxlib/test_srv.py 'from http.server import HTTPServer' "$NOUI" "$OK_LINE"
d="$(fixture trip-n)"
printf '<p>x</p>\n' | write "$d/docs/page.html"
printf 'x\n' | write "$d/tools/x.js"
stage "$d"
expect "02n .html and .js outside src/ (docs/, tools/) do not count" 0 "$NOUI" "$OK_LINE"
trip o "client and templating imports do not count (requests, jinja2, http.client, bare aiohttp)" 0 src/fxlib/client.py 'import requests
import jinja2
import http.client
import aiohttp' "$NOUI" "$OK_LINE"
trip p "a src/ Python file that does not parse fails closed" nonzero src/fxlib/bad.py 'def (:' "src/fxlib/bad.py cannot be read or parsed" "$FAIL_LINE"
group_end 02

# --- 03 the declaration ----------------------------------------------------------

# decl <id> <label> <content|-> <needle>...: a no-UI fixture whose declaration
# is <content> (- deletes it); each must fail.
decl() {
  local id="$1" label="$2" content="$3" d
  shift 3
  d="$(fixture "decl-$id")"
  if [ "$content" = "-" ]; then
    rm -f "$d/tools/prism/e2e.toml"
  else
    printf '%s' "$content" >"$d/tools/prism/e2e.toml"
  fi
  stage "$d"
  expect "03$id $label" nonzero "$@" "$FAIL_LINE"
}
ACT_BASE=$'[e2e]\nui = true\nserver = ["{python}", "-m", "fxui", "{port}"]\nready_path = "/"\nready_timeout = 20\nrun_timeout = 120\n\n[e2e.browser_sha256]\n'"$ARCH = \"$REAL_DIGEST\""$'\n'
decl a "a missing declaration fails" - "e2e-check: FAIL - tools/prism/e2e.toml not found: it must declare whether this project serves a browser UI"
decl b "an empty declaration fails" "" "tools/prism/e2e.toml must hold exactly one table, [e2e] (found: nothing)"
decl c "a declaration that is not TOML fails" $'[e2e\nui = false\n' "tools/prism/e2e.toml is not valid TOML"
decl d "a declaration without [e2e] fails" $'[other]\nui = false\n' "must hold exactly one table, [e2e] (found: other)"
decl e "[e2e] without ui fails" $'[e2e]\n' "[e2e] ui must be true or false (a TOML boolean), not None"
decl f "ui = \"false\" (a string) fails" $'[e2e]\nui = "false"\n' "not 'false'"
decl g "ui = 0 fails" $'[e2e]\nui = 0\n' "(a TOML boolean), not 0"
decl h "ui = false with any other key fails" $'[e2e]\nui = false\nserver = ["x"]\n' "with ui = false, [e2e] allows no other key; found server"
decl i "another table beside [e2e] fails" $'[e2e]\nui = false\n\n[extra]\nx = 1\n' "(found: e2e, extra)"
decl j "ui = true alone fails, naming every missing key" $'[e2e]\nui = true\n' "ui = true needs browser_sha256, ready_path, ready_timeout, run_timeout, server"
# act_text <sed script>: a valid activated declaration, edited by sed.
act_text() { printf '%s' "$ACT_BASE" | sed "$1"; }
decl k "a boolean timeout fails" "$(act_text 's/^ready_timeout = 20$/ready_timeout = true/')" "ready_timeout must be an integer from 1 to 300 (seconds), not True"
decl l "a float or too-large timeout fails" "$(act_text 's/^ready_timeout = 20$/ready_timeout = 1.5/; s/^run_timeout = 120$/run_timeout = 3601/')" \
  "not 1.5" "run_timeout must be an integer from 1 to 3600 (seconds), not 3601"
decl m "run_timeout = 0 fails" "$(act_text 's/^run_timeout = 120$/run_timeout = 0/')" "run_timeout must be an integer from 1 to 3600 (seconds), not 0"
decl n "an empty server argv fails" "$(act_text 's/^server = .*/server = []/')" "server must be a list of 1 to 32 non-empty strings"
decl o "an unknown placeholder fails" "$(act_text 's/"{port}"/"{bogus}"/')" "the only placeholders are {python} and {port}"
decl p "a malformed digest fails" "$(act_text 's/= "[0-9a-f]\{64\}"$/= "abc"/')" "[e2e.browser_sha256] must map x86_64 and/or aarch64"
decl q "an unknown machine key fails" "$(act_text "s/^$ARCH = /sparc = /")" "[e2e.browser_sha256] must map x86_64 and/or aarch64"
decl r "a ready_path without a leading / fails" "$(act_text 's|^ready_path = "/"$|ready_path = "health"|')" "ready_path must start with /"
decl s "an unknown key under ui = true fails" "$(act_text 's/^run_timeout = 120$/run_timeout = 120\nextra = 1/')" "[e2e] has unknown keys extra"
group_end 03

# --- 04 fail closed on the tools ------------------------------------------------

d="$(fixture tool-a)"
rm -f "$d/.venv/bin/playwright"
stage "$d"
expect "04a no .venv/bin/playwright fails" nonzero "e2e: FAIL - .venv/bin/playwright not found; install the locked dev tools: make dev"
d="$(fixture tool-b)"
rm -f "$d/.venv/bin/playwright"
printf '#!/bin/sh\necho "Version 1.63.0"\n' >"$d/.venv/bin/playwright"
chmod 755 "$d/.venv/bin/playwright"
stage "$d"
expect "04b a playwright that reports another version fails" nonzero "e2e: FAIL - .venv/bin/playwright reports version '1.63.0'; the pinned version is $PIN (run: make dev)"
d="$(fixture tool-c)"
rm -f "$d/.venv/bin/playwright"
printf '#!/bin/sh\necho nonsense\n' >"$d/.venv/bin/playwright"
chmod 755 "$d/.venv/bin/playwright"
stage "$d"
expect "04c a playwright whose --version output is garbled fails" nonzero "reports version ''; the pinned version is $PIN"
d="$(fixture tool-d)"
rm -f "$d/.venv/bin/python"
stage "$d"
expect "04d no .venv/bin/python fails" nonzero "e2e: FAIL - .venv/bin/python not found; install the locked dev tools: make dev"
d="$(fixture tool-e)"
rm -f "$d/tools/prism/e2e-check.py"
stage "$d"
expect "04e no checker fails" nonzero "e2e: FAIL - tools/prism/e2e-check.py not found"
d="$(fixture tool-f)"
stage "$d" PATH="$TMP/empty-bin"
expect "04f no git on PATH fails" nonzero "e2e: FAIL - git not found on PATH"
d="$(fixture tool-g ui)"
rm -f "$d/.venv/bin/pytest"
printf '#!/bin/sh\necho "pytest 0.0.0"\n' >"$d/.venv/bin/pytest"
chmod 755 "$d/.venv/bin/pytest"
stage "$d"
expect "04g activated: a pytest that reports another version fails" nonzero "reports version '0.0.0'; the pinned version is $PYTEST_PIN"
d="$(fixture tool-h ui)"
rm -f "$d/tools/prism/e2e-pytest.ini"
stage "$d"
expect "04h activated: no tools/prism/e2e-pytest.ini fails" nonzero "e2e-check: FAIL - tools/prism/e2e-pytest.ini not found"
group_end 04

# --- 05 activated: the golden path and the error path pass ------------------------

UI_FX="$(fixture ui ui)"
stage "$UI_FX"
expect "05a activated: the golden path and the error path pass against the pinned build, served by a stdlib http.server" 0 "$TWO" "served on 127.0.0.1:" "$OK_LINE"
d="$(fixture act-b ui)"
printf '%s\n' "$EXTRA_SPEC" | write "$d/tests/e2e/e2e_extra.py"
stage "$d"
expect "05b a third spec file with a Test class and a parametrized test counts every case" 0 "e2e-check: 5 specs in 3 files $ACT" "$OK_LINE"
left="$(leftover)"
[ -z "$left" ]
check "05c no fixture process (server, pytest, node, browser) outlives a passing stage${left:+ (left: $left)}" $?
d="$(fixture act-d ui)"
act_decl "$d" env
stage "$d" PWDEBUG=1 E2E_DECOY=1 PLAYWRIGHT_BROWSERS_PATH=/nonexistent http_proxy=http://decoy.invalid:3128 DISPLAY=:99
want="ALL_PROXY E2E_BASE_URL E2E_PORT HOME HTTPS_PROXY HTTP_PROXY LANG LC_ALL NO_COLOR NO_PROXY PATH PYTHONDONTWRITEBYTECODE PYTHONNOUSERSITE PYTHONPATH TMPDIR XDG_CACHE_HOME all_proxy http_proxy https_proxy no_proxy"
got="$(grep -v '^argv-port=' "$OUTDIR/act-d.out" 2>/dev/null | cut -d= -f1 | LC_ALL=C sort | tr '\n' ' ' | sed 's/ $//')"
argv_port="$(sed -n 's/^argv-port=//p' "$OUTDIR/act-d.out" 2>/dev/null)"
env_port="$(sed -n 's/^E2E_PORT=//p' "$OUTDIR/act-d.out" 2>/dev/null)"
[ "$RC" -eq 0 ] && [ "$got" = "$want" ] && [ -n "$argv_port" ] && [ "$argv_port" = "$env_port" ] &&
  grep -qxF 'http_proxy=http://127.0.0.1:9' "$OUTDIR/act-d.out"
check "05d the server sees exactly the stage's variables (none of the caller's decoys), {port} is the E2E_PORT it binds, and the dead proxy is set" $?
group_end 05

# --- 06 failing specs block ----------------------------------------------------------

d="$(fixture fail-a ui)"
golden "$d" HEADING="Not the fixture heading"
stage "$d"
expect "06a a failing golden-path spec blocks" nonzero "e2e-check: FAIL - pytest exited 1: the specs did not all pass" "$FAIL_LINE"
d="$(fixture fail-b ui)"
errorspec "$d" STATUS=200
stage "$d"
expect "06b a failing error-path spec blocks" nonzero "e2e-check: FAIL - pytest exited 1" "$FAIL_LINE"
d="$(fixture fail-c ui)"
golden "$d" HEADER="import e2e_gate_test_no_such_module"
stage "$d"
expect "06c a spec that fails to import (a collection error) blocks" nonzero "e2e-check: FAIL - pytest exited 2" "$FAIL_LINE"
group_end 06

# --- 07 zero or missing specs block ---------------------------------------------------

d="$(fixture zero-a ui)"
rm -rf "$d/tests/e2e"
stage "$d"
expect "07a ui = true with no spec at all blocks" nonzero "tests/e2e/e2e_golden_path.py is missing" "tests/e2e/e2e_error_path.py is missing" "$FAIL_LINE"
d="$(fixture zero-b ui)"
rm -f "$d/tests/e2e/e2e_error_path.py"
stage "$d"
expect "07b no error-path spec blocks" nonzero "tests/e2e/e2e_error_path.py is missing: a project with ui = true needs its error-path spec"
d="$(fixture zero-c ui)"
rm -f "$d/tests/e2e/e2e_golden_path.py"
stage "$d"
expect "07c no golden-path spec blocks" nonzero "tests/e2e/e2e_golden_path.py is missing: a project with ui = true needs its golden-path spec"
d="$(fixture zero-d ui)"
printf '%s\n' '"""No test here."""' '' '' 'def helper() -> int:' '    return 1' | write "$d/tests/e2e/e2e_golden_path.py"
stage "$d"
expect "07d a spec file that defines no test blocks" nonzero "tests/e2e/e2e_golden_path.py defines no test"
d="$(fixture zero-e ui)"
golden "$d"
sed -i 's/^def test_golden_path(/def check_golden_path(/' "$d/tests/e2e/e2e_golden_path.py"
stage "$d"
expect "07e a spec whose function is not named test* defines no test and blocks" nonzero "tests/e2e/e2e_golden_path.py defines no test"
d="$(fixture zero-f ui)"
golden "$d" HEADER="__test__ = False"
errorspec "$d" HEADER="__test__ = False"
stage "$d"
expect "07f zero specs collected (pytest exit 5) blocks" nonzero "e2e-check: FAIL - pytest exited 5: no tests were collected" "$FAIL_LINE"
group_end 07

# --- 08 skips block --------------------------------------------------------------------

skip_case() { # skip_case <id> <label> <KEY=value>...
  local id="$1" label="$2" d
  shift 2
  d="$(fixture "skip-$id" ui)"
  golden "$d" "$@"
  stage "$d"
  expect "08$id $label" nonzero "skipped" "$FAIL_LINE"
  SKIP_FX="$d"
}
skip_case a "@pytest.mark.skip blocks" DECORATOR='@pytest.mark.skip(reason="skipped by e2e-gate-test")'
SKIP_A="$SKIP_FX"
skip_case b "@pytest.mark.skipif(True) blocks" DECORATOR='@pytest.mark.skipif(True, reason="skipif by e2e-gate-test")'
skip_case c "pytest.skip() inside a spec blocks" PRE='pytest.skip("skipped inside the spec")'
skip_case d "a module-level pytestmark skip blocks" HEADER='pytestmark = pytest.mark.skip(reason="module skipped")'
skip_case e "pytest.importorskip of a missing module blocks" HEADER='pytest.importorskip("e2e_gate_test_no_such_module")'
d="$(fixture skip-f ui)"
golden "$d" DECORATOR='@pytest.mark.parametrize("value", [])' PARAMS="value: int"
stage "$d"
expect "08f an empty parametrize (empty_parameter_set_mark = fail_at_collect) blocks" nonzero "e2e-check: FAIL - pytest exited" "$FAIL_LINE"
bare_pytest "$SKIP_A" -- -c tools/prism/e2e-pytest.ini --rootdir "$SKIP_A" tests/e2e/e2e_golden_path.py
expect "08z companion: the same skipped spec passes bare pytest (exit 0, 1 skipped)" 0 "1 skipped"
group_end 08

# --- 09 xfail and strictness block ------------------------------------------------------

d="$(fixture xfail-a ui)"
golden "$d" DECORATOR='@pytest.mark.xfail(reason="expected failure")' PRE='assert False, "fails on purpose"'
stage "$d"
expect "09a an xfailed spec blocks (the report lists it as skipped)" nonzero "1 skipped or xfailed" "$FAIL_LINE"
XFAIL_A="$d"
d="$(fixture xfail-b ui)"
golden "$d" DECORATOR='@pytest.mark.xfail(reason="passes anyway")'
stage "$d"
expect "09b an xfail-marked spec that passes (strict XPASS) blocks" nonzero "e2e-check: FAIL - pytest exited 1" "$FAIL_LINE"
d="$(fixture xfail-c ui)"
golden "$d" PRE='pytest.xfail("xfail inside the spec")'
stage "$d"
expect "09c pytest.xfail() inside a spec blocks" nonzero "1 skipped or xfailed" "$FAIL_LINE"
d="$(fixture xfail-d ui)"
golden "$d" DECORATOR='@pytest.mark.e2e_gate_unknown_marker'
stage "$d"
expect "09d an unregistered marker (strict markers) blocks" nonzero "e2e-check: FAIL - pytest exited" "$FAIL_LINE"
d="$(fixture xfail-e ui)"
golden "$d" PRE='warnings.warn("a warning in a spec", UserWarning)'
stage "$d"
expect "09e a warning in a spec (filterwarnings = error) blocks" nonzero "e2e-check: FAIL - pytest exited 1" "$FAIL_LINE"
bare_pytest "$XFAIL_A" -- -c tools/prism/e2e-pytest.ini --rootdir "$XFAIL_A" tests/e2e/e2e_golden_path.py
expect "09z companion: the same xfailed spec passes bare pytest (exit 0, 1 xfailed)" 0 "1 xfailed"
group_end 09

# --- 10 deselection and collection channels -------------------------------------------

stage "$UI_FX" PYTEST_ADDOPTS="-k nothing_matches"
expect "10a PYTEST_ADDOPTS=-k from the caller is inert: both specs still run" 0 "$TWO" "$OK_LINE"
bare_pytest "$UI_FX" PYTEST_ADDOPTS="-k nothing_matches" -- -c tools/prism/e2e-pytest.ini --rootdir "$UI_FX" --collect-only -q tests/e2e
expect "10a companion: bare pytest with that PYTEST_ADDOPTS deselects every spec (exit 5)" nonzero "deselected"
d="$(fixture coll-b ui)"
write "$d/conftest.py" <<'EOF'
def pytest_collection_modifyitems(items):
    items[:] = [item for item in items if "error" not in item.nodeid]
EOF
write "$d/tests/conftest.py" <<'EOF'
def pytest_collection_modifyitems(items):
    items[:] = [item for item in items if "golden" not in item.nodeid]
EOF
stage "$d"
expect "10b conftest.py files that drop specs (root and tests/) are inert (--noconftest): both specs run" 0 "$TWO" "$OK_LINE"
bare_pytest "$d" -- --rootdir "$d" --collect-only -q tests/e2e/e2e_golden_path.py tests/e2e/e2e_error_path.py
[ "$RC" -ne 0 ] && ! grep -qF "::test_golden_path" <<<"$OUT" && ! grep -qF "::test_error_path" <<<"$OUT"
check "10b companion: bare pytest loads both conftest.py files and they drop both specs" $?
[ "$RC" -ne 0 ] || show
d="$(fixture coll-c ui)"
printf '[pytest]\naddopts = -k nothing_matches\n' | write "$d/pytest.ini"
printf '[tool.pytest.ini_options]\naddopts = "-k nothing_matches"\n' | write "$d/pyproject.toml"
stage "$d"
expect "10c a rootdir pytest.ini and pyproject.toml addopts are inert (-c tools/prism/e2e-pytest.ini)" 0 "$TWO" "$OK_LINE"
bare_pytest "$d" -- --rootdir "$d" --collect-only -q tests/e2e/e2e_golden_path.py tests/e2e/e2e_error_path.py
expect "10c companion: bare pytest reads that pytest.ini and deselects every spec" nonzero "2 deselected"
d="$(fixture coll-d ui)"
printf 'import pytest\n' | write "$d/tests/e2e/conftest.py"
stage "$d"
expect "10d a conftest.py in tests/e2e/ blocks" nonzero "tests/e2e/conftest.py: tests/e2e/ may hold only tests/e2e/e2e_<name>.py spec files"
d="$(fixture coll-e ui)"
golden "$d" HEADER='pytest_plugins = ["e2e_gate_test_plugin"]'
stage "$d"
expect "10e pytest_plugins in a spec blocks" nonzero "tests/e2e/e2e_golden_path.py:11: pytest_plugins loads a plugin into the run"
d="$(fixture coll-f ui)"
errorspec "$d" HEADER="__test__ = False"
stage "$d"
expect "10f a spec pytest does not collect (__test__ = False) blocks: a defined test never ran" nonzero \
  "tests/e2e/e2e_error_path.py::test_error_path is defined but never ran" "no test from tests/e2e/e2e_error_path.py ran"
d="$(fixture coll-g ui)"
golden "$d" FOOTER="test_alias = test_golden_path"
stage "$d"
expect "10g a test the checker did not find (an alias pytest collects) blocks" nonzero \
  "tests.e2e.e2e_golden_path::test_alias: not a test the checker found in tests/e2e/"
d="$(fixture coll-h ui)"
printf 'def test_x() -> None:\n    pass\n' | write "$d/tests/e2e/test_login.py"
stage "$d"
expect "10h a test_*.py in tests/e2e/ (the test stage would collect it) blocks" nonzero "tests/e2e/test_login.py: tests/e2e/ may hold only"
d="$(fixture coll-i ui)"
printf 'def test_x() -> None:\n    pass\n' | write "$d/tests/e2e/pages/e2e_page.py"
stage "$d"
expect "10i a spec in a subdirectory of tests/e2e/ blocks" nonzero "tests/e2e/pages/e2e_page.py: tests/e2e/ may hold only"
group_end 10

# --- 11 environment channels are inert ----------------------------------------------------

# Each variable alone, on the activated pass; then all of them together on
# both paths. Companions show the bare tools obey each one.
for kv in "PWDEBUG=1" "npm_config_pwdebug=1" "SELENIUM_REMOTE_URL=http://127.0.0.1:9" \
  "PLAYWRIGHT_NODEJS_PATH=/bin/false" "NODE_OPTIONS=--require=$TMP/inject.js" \
  "PLAYWRIGHT_BROWSERS_PATH=/nonexistent" "npm_config_playwright_browsers_path=/nonexistent" \
  "PLAYWRIGHT_HOST_PLATFORM_OVERRIDE=ubuntu20.04-x64" "PYTEST_PLUGINS=e2e_gate_test_no_such_plugin" \
  "PYTHONPATH=$TMP/fakepkgs" "DEBUG=pw:api" "DEBUGP=1" "DISPLAY=:99"; do
  stage "$UI_FX" "$kv"
  expect "11a ${kv%%=*} from the caller is inert on the activated path" 0 "$TWO" "$OK_LINE"
done
ALL_VARS=("PWDEBUG=1" "npm_config_pwdebug=1" "npm_package_config_pwdebug=1" "SELENIUM_REMOTE_URL=http://127.0.0.1:9"
  "SELENIUM_REMOTE_CAPABILITIES={}" "SELENIUM_REMOTE_HEADERS={}" "PLAYWRIGHT_NODEJS_PATH=/bin/false"
  "NODE_OPTIONS=--require=$TMP/inject.js" "NODE_EXTRA_CA_CERTS=/nonexistent" "NODE_TLS_REJECT_UNAUTHORIZED=0"
  "PLAYWRIGHT_BROWSERS_PATH=/nonexistent" "npm_config_playwright_browsers_path=/nonexistent"
  "PLAYWRIGHT_HOST_PLATFORM_OVERRIDE=ubuntu20.04-x64" "PLAYWRIGHT_SKIP_VALIDATE_HOST_REQUIREMENTS=0"
  "PLAYWRIGHT_SKIP_BROWSER_DOWNLOAD=1" "PLAYWRIGHT_DOWNLOAD_HOST=http://127.0.0.1:9"
  "PLAYWRIGHT_CHROMIUM_DOWNLOAD_HOST=http://127.0.0.1:9" "PLAYWRIGHT_SKIP_BROWSER_GC=1" "PW_VERSION_OVERRIDE=0.0.1"
  "PWDEBUGIMPL=1" "PWTEST_UNDER_TEST=1" "DEBUG=pw:*" "DEBUG_FILE=$OUTDIR/stage-debug.log" "DEBUGP=1"
  "INTERNAL_PW_GREENLET_DEBUG=1" "CI=1" "PYTEST_ADDOPTS=-k nothing_matches" "PYTEST_PLUGINS=e2e_gate_test_no_such_plugin"
  "PYTEST_DEBUG=1" "PYTHONPATH=$TMP/fakepkgs" "PYTHONSTARTUP=$TMP/inject.js" "PYTHONHASHSEED=1"
  "http_proxy=http://decoy.invalid:3128" "https_proxy=http://decoy.invalid:3128" "all_proxy=http://decoy.invalid:3128"
  "no_proxy=*" "DISPLAY=:99" "WAYLAND_DISPLAY=wayland-99" "E2E_BASE_URL=http://127.0.0.1:9"
  "XDG_CACHE_HOME=$TMP/decoy-cache")
stage "$UI_FX" "${ALL_VARS[@]}"
expect "11b every channel at once is inert on the activated path" 0 "$TWO" "$OK_LINE"
stage "$NOUI_FX" "${ALL_VARS[@]}"
expect "11c every channel at once is inert on the no-UI path (playwright --version runs under env -i too)" 0 "$NOUI" "$OK_LINE"
[ ! -e "$OUTDIR/stage-debug.log" ] && [ ! -e "$TMP/decoy-cache" ]
check "11d DEBUG_FILE and XDG_CACHE_HOME from the caller were never written" $?
OUT="$(bare_env "$PW" --version 2>&1)"
RC=$?
expect "11e control: bare playwright --version under an emptied environment prints the pin" 0 "Version $PIN"
OUT="$(bare_env PLAYWRIGHT_NODEJS_PATH=/bin/false "$PW" --version 2>&1)"
RC=$?
[ "$RC" -ne 0 ] && ! grep -qF "Version $PIN" <<<"$OUT"
check "11f companion: PLAYWRIGHT_NODEJS_PATH=/bin/false breaks bare playwright --version" $?
OUT="$(bare_env NODE_OPTIONS="--require=$TMP/inject.js" "$PW" --version 2>&1)"
RC=$?
expect "11g companion: NODE_OPTIONS=--require injects code into the bare driver" 0 "INJECTED-BY-NODE_OPTIONS"
OUT="$(bare_env PLAYWRIGHT_BROWSERS_PATH=/nonexistent "$PW" install --dry-run --only-shell chromium 2>&1)"
RC=$?
expect "11h companion: PLAYWRIGHT_BROWSERS_PATH moves the bare build lookup" 0 "Install location:    /nonexistent/chromium_headless_shell-$REV"
OUT="$(bare_env npm_config_playwright_browsers_path=/nonexistent "$PW" install --dry-run --only-shell chromium 2>&1)"
RC=$?
expect "11i companion: its npm_config_ alias moves it too (a name-based scrub would miss it)" 0 "Install location:    /nonexistent/chromium_headless_shell-$REV"
OUT="$(bare_env PLAYWRIGHT_SKIP_VALIDATE_HOST_REQUIREMENTS=1 PLAYWRIGHT_BROWSERS_PATH="$BROWSERS" "$PY" -I -B "$TMP/launch.py" 2>&1)"
RC=$?
expect "11j control: a bare launch of the pinned build works under an emptied environment" 0 "LAUNCHED $BVER"
for kv in "PWDEBUG=1" "npm_config_pwdebug=1" "SELENIUM_REMOTE_URL=http://127.0.0.1:9"; do
  OUT="$(bare_env PLAYWRIGHT_SKIP_VALIDATE_HOST_REQUIREMENTS=1 PLAYWRIGHT_BROWSERS_PATH="$BROWSERS" "$kv" "$PY" -I -B "$TMP/launch.py" 2>&1)"
  RC=$?
  [ "$RC" -ne 0 ] && ! grep -qF "LAUNCHED" <<<"$OUT"
  check "11k companion: ${kv%%=*} diverts a bare launch (headed with no display, or a remote hub), so it fails" $?
done
OUT="$(bare_env PLAYWRIGHT_SKIP_VALIDATE_HOST_REQUIREMENTS=1 PLAYWRIGHT_BROWSERS_PATH="$BROWSERS" DEBUG="pw:browser*" DEBUG_FILE="$OUTDIR/bare-debug.log" "$PY" -I -B "$TMP/launch.py" 2>&1)"
RC=$?
[ "$RC" -eq 0 ] && [ -s "$OUTDIR/bare-debug.log" ]
check "11l companion: DEBUG_FILE makes a bare launch write a log file" $?
OUT="$(bare_env PYTHONPATH="$TMP/fakepkgs" "$PY" -c 'import playwright' 2>&1)"
RC=$?
expect "11m companion: PYTHONPATH puts a fake playwright in front of the real one" 0 "FAKE-PLAYWRIGHT-FROM-PYTHONPATH"
bare_pytest "$UI_FX" PYTEST_PLUGINS=e2e_gate_test_no_such_plugin -- -c tools/prism/e2e-pytest.ini --rootdir "$UI_FX" --collect-only -q tests/e2e
expect "11n companion: PYTEST_PLUGINS makes bare pytest load a plugin" nonzero "e2e_gate_test_no_such_plugin"
group_end 11

# --- 12 launch options in spec code --------------------------------------------------------

d="$(fixture launch-a ui)"
golden "$d" LAUNCH="headless=False"
stage "$d"
expect "12a headless=False is inert: with no display a headed launch fails, so the stage blocks" nonzero "e2e-check: FAIL - pytest exited 1" "$FAIL_LINE"
d="$(fixture launch-b ui)"
golden "$d" LAUNCH="slow_mo=60000"
act_decl "$d" ok 20 6
stage "$d"
expect "12b slow_mo is inert: it can only run past run_timeout, so the stage blocks" nonzero "the specs did not finish within run_timeout = 6 s"
spec_rule() { # spec_rule <id> <label> <needle> <KEY=value>...
  local id="$1" label="$2" needle="$3" d
  shift 3
  d="$(fixture "rule-$id" ui)"
  golden "$d" "$@"
  stage "$d"
  expect "12$id $label" nonzero "$needle" "$FAIL_LINE"
}
spec_rule c 'channel= in a spec blocks (another browser)' 'channel= picks a browser other than the pinned build' LAUNCH='channel="chrome"'
spec_rule d 'executable_path= in a spec blocks' 'executable_path= picks a browser other than the pinned build' LAUNCH='executable_path="/bin/true"'
spec_rule e 'chromium.connect() in a spec blocks (a remote browser)' 'chromium.connect() drives a remote browser' \
  HEADER=$'def _remote(p) -> None:\n    p.chromium.connect("ws://127.0.0.1:9")'
spec_rule f 'connect_over_cdp() in a spec blocks' 'connect_over_cdp() runs a browser the gate does not pin' \
  HEADER=$'def _remote(p) -> None:\n    p.chromium.connect_over_cdp("http://127.0.0.1:9")'
spec_rule g 'launch_server() in a spec blocks' 'launch_server() runs a browser the gate does not pin' \
  HEADER=$'def _server(p) -> None:\n    p.chromium.launch_server()'
spec_rule h 'launch_persistent_context() in a spec blocks' 'launch_persistent_context() runs a browser the gate does not pin' \
  HEADER=$'def _profile(p) -> None:\n    p.chromium.launch_persistent_context("profile")'
spec_rule i '**kwargs into launch() blocks' '**kwargs into launch() can carry a browser choice' \
  HEADER='OPTIONS = {"timeout": 20000}' LAUNCH='**OPTIONS'
group_end 12

# --- 13 the browser build pin ------------------------------------------------------------

# fake_build <dir> <revision> [marker]: a tiny fake build in <dir>'s
# .venv/ms-playwright (a real directory, not the link).
fake_build() {
  local d="$1" rev="$2" b
  rm -f "$d/.venv/ms-playwright"
  b="$d/.venv/ms-playwright/chromium_headless_shell-$rev"
  mkdir -p "$b/chrome-headless-shell-linux64"
  printf '#!/bin/sh\nexit 1\n' >"$b/chrome-headless-shell-linux64/chrome-headless-shell"
  chmod 755 "$b/chrome-headless-shell-linux64/chrome-headless-shell"
  printf 'fake\n' >"$b/chrome-headless-shell-linux64/ABOUT"
  [ "${3:-marker}" = marker ] && : >"$b/INSTALLATION_COMPLETE"
}
d="$(fixture pin-a ui)"
rm -f "$d/.venv/ms-playwright"
stage "$d"
expect "13a no .venv/ms-playwright blocks, naming the install command" nonzero \
  "chromium-headless-shell $REV ($BVER), the build the pinned playwright needs, is not installed at $d/.venv/ms-playwright/chromium_headless_shell-$REV" \
  "install --only-shell chromium"
d="$(fixture pin-b ui)"
rm -f "$d/.venv/ms-playwright"
mkdir -p "$d/.venv/ms-playwright"
stage "$d"
expect "13b an empty .venv/ms-playwright blocks" nonzero "is not installed at $d/.venv/ms-playwright/chromium_headless_shell-$REV"
d="$(fixture pin-c ui)"
fake_build "$d" "$((REV - 1))"
stage "$d"
expect "13c only another revision installed (the wrong build) blocks" nonzero "is not installed at $d/.venv/ms-playwright/chromium_headless_shell-$REV"
d="$(fixture pin-d ui)"
fake_build "$d" "$REV" nomarker
stage "$d"
expect "13d a build without INSTALLATION_COMPLETE (a partial install) blocks" nonzero "has no INSTALLATION_COMPLETE marker: a partial install"
d="$(fixture pin-e ui)"
fake_build "$d" "$REV"
stage "$d"
expect "13e a build whose sha256 is not the recorded one (replaced or tampered) blocks, printing the measured value" nonzero \
  "measures sha256" "but tools/prism/e2e.toml records $REAL_DIGEST for $ARCH: the installed build is not the recorded one"
d="$(fixture pin-f ui)"
act_decl "$d" ok 20 120 "aarch64 = \"$REAL_DIGEST\""
[ "$ARCH" = aarch64 ] && act_decl "$d" ok 20 120 "x86_64 = \"$REAL_DIGEST\""
stage "$d"
expect "13f no recorded sha256 for this machine blocks" nonzero "records no browser_sha256 for this machine ($ARCH)"
d="$(fixture pin-g ui)"
rm -f "$d/.venv/bin/playwright"
printf '#!/bin/sh\ncase "$1" in\n  --version) echo "Version %s" ;;\n  install) printf "Chrome Headless Shell %s (playwright chromium-headless-shell v%s)\\n  Install location:    /elsewhere/chromium_headless_shell-%s\\n\\n" ;;\nesac\n' \
  "$PIN" "$BVER" "$REV" "$REV" >"$d/.venv/bin/playwright"
chmod 755 "$d/.venv/bin/playwright"
stage "$d"
expect "13g a playwright that puts the build outside .venv/ms-playwright blocks" nonzero \
  "the pinned playwright puts chromium-headless-shell $REV at /elsewhere/chromium_headless_shell-$REV, not at $d/.venv/ms-playwright/chromium_headless_shell-$REV"
d="$(fixture pin-h ui)"
fake_build "$d" "$REV"
FAKE_DIGEST="$(env -i PATH=/usr/bin:/bin TMPDIR="$TMP/bare-tmp" "$PY" -I -B "$CHECK" digest "$PW" "$d/.venv/ms-playwright" 2>/dev/null | sed -n "s/^$ARCH = \"\([0-9a-f]\{64\}\)\"$/\1/p")"
act_decl "$d" ok 20 120 "$ARCH = \"$FAKE_DIGEST\""
stage "$d"
expect "13h a fake build whose sha256 is recorded passes the preflight, but its specs cannot launch it, so the stage blocks" nonzero \
  "e2e-check: FAIL - pytest exited 1" "$FAIL_LINE"
group_end 13

# --- 14 the server ---------------------------------------------------------------------

d="$(fixture srv-a ui)"
act_decl "$d" never 2
stage "$d"
expect "14a a server that never answers blocks after ready_timeout" nonzero "the server did not answer GET / on 127.0.0.1:" "within ready_timeout = 2 s (last: ConnectionRefusedError)"
d="$(fixture srv-b ui)"
act_decl "$d" exit
stage "$d"
expect "14b a server that exits at once blocks, with its status" nonzero "the server exited (status 3) before it answered GET /"
d="$(fixture srv-c ui)"
act_decl "$d" 500 2
stage "$d"
expect "14c a server that answers 500 blocks after ready_timeout" nonzero "(last: HTTP 500)"
d="$(fixture srv-d ui)"
sed -i 's|^server = .*|server = ["/nonexistent/e2e-gate-test-server", "{port}"]|' "$d/tools/prism/e2e.toml"
stage "$d"
expect "14d a server command that does not exist blocks" nonzero "cannot start the server /nonexistent/e2e-gate-test-server"
d="$(fixture srv-e ui)"
act_decl "$d" stubborn
stage "$d"
left="$(leftover)"
[ "$RC" -eq 0 ] && [ -z "$left" ]
check "14e a server that ignores SIGTERM is killed after the grace period (stage passes; nothing left${left:+: $left})" $?
group_end 14

# --- 15 timeouts --------------------------------------------------------------------------

d="$(fixture slow-a ui)"
golden "$d" MID="time.sleep(60)"
act_decl "$d" ok 20 4
stage "$d"
expect "15a a spec that holds a live browser past run_timeout blocks" nonzero "e2e-check: FAIL - the specs did not finish within run_timeout = 4 s; pytest's process group was stopped"
left="$(leftover)"
[ -z "$left" ]
check "15b no pytest, node, browser or server process survives the timeout${left:+ (left: $left)}" $?
group_end 15

# --- 16 the network ---------------------------------------------------------------------

inet() { grep -E 'sa_family=AF_INET6?[,}]' "$1"; }
(cd "$TMP" && env HOME="$CALLER_HOME" TMPDIR="$STAGE_TMP" "$STRACE" -f -qq -e trace=connect,sendto,sendmsg -o "$TMP/st/noui-net.txt" \
  "$MAKE" -s --no-print-directory -f "$MAKEFILE" -C "$NOUI_FX" e2e >/dev/null 2>&1)
r=$?
[ "$r" -eq 0 ] && [ -z "$(inet "$TMP/st/noui-net.txt")" ]
check "16a the no-UI path makes no AF_INET or AF_INET6 connect, sendto or sendmsg at all (strace)" $?
# The activated path, traced with -yy (socket protocol and peer on every fd).
# Measured on the dev host: each browser makes one UDP connect() to
# [2001:4860:4860::8888]:443, Chromium's IPv6-reachability probe. A UDP
# connect() sends nothing (ENETUNREACH here), so it is counted, not failed.
# A TCP connect, or any datagram send, to a non-loopback address fails.
(cd "$TMP" && env HOME="$CALLER_HOME" TMPDIR="$STAGE_TMP" "$STRACE" -f -qq -yy -e trace=connect,sendto,sendmsg,sendmmsg \
  -o "$TMP/st/act-net.txt" "$MAKE" -s --no-print-directory -f "$MAKEFILE" -C "$UI_FX" e2e >/dev/null 2>&1)
r=$?
NET="$("$PY" -I -B - "$TMP/st/act-net.txt" <<'EOF'
import re
import sys

CALL = re.compile(r"^\d+\s+(connect|sendto|sendmsg|sendmmsg)\(\d+<([A-Za-z0-9-]+):\[(.*?)\]>(.*)$")
LOOPBACK = re.compile(r'inet_addr\("127\.[0-9.]+"\)|inet_pton\(AF_INET6, "::1"')
ADDRESS = re.compile(r"sa_family=AF_INET6?[,}]")
tcp_loopback = udp_probes = 0
bad = []
for line in open(sys.argv[1], encoding="utf-8", errors="replace"):
    found = CALL.match(line)
    if not found or not found.group(2).startswith(("TCP", "UDP")):
        continue
    call, proto, info, rest = found.groups()
    peer = info.split("->", 1)[1] if "->" in info else ""
    named = bool(ADDRESS.search(rest))
    off = (named and not LOOPBACK.search(rest)) or (
        peer != "" and not peer.startswith(("127.", "[::1]"))
    )
    if not off:
        if call == "connect" and proto.startswith("TCP") and named:
            tcp_loopback += 1
        continue
    if call == "connect" and proto.startswith("UDP"):
        udp_probes += 1
    else:
        bad.append(line.rstrip())
print(f"tcp-loopback={tcp_loopback} udp-probes={udp_probes} bad={len(bad)}")
for line in bad[:5]:
    print(f"        {line}")
EOF
)"
[ "$r" -eq 0 ] && grep -qE '^tcp-loopback=[1-9][0-9]* udp-probes=[0-9]+ bad=0$' <<<"$NET"
check "16b the activated path sends nothing off loopback: no TCP connect or datagram send to a non-loopback address (strace -yy; $(printf '%s\n' "$NET" | head -1))" $?
printf '%s\n' "$NET" | sed -n '2,$p'
OUT="$(sealed env HOME="$CALLER_HOME" TMPDIR="$STAGE_TMP" "$MAKE" -s --no-print-directory -f "$MAKEFILE" -C "$NOUI_FX" e2e 2>&1)"
RC=$?
expect "16c with no network at all (bwrap --unshare-net) the no-UI path passes" 0 "$NOUI" "$OK_LINE"
OUT="$(sealed env HOME="$CALLER_HOME" TMPDIR="$STAGE_TMP" "$MAKE" -s --no-print-directory -f "$MAKEFILE" -C "$UI_FX" e2e 2>&1)"
RC=$?
expect "16c with no network at all (bwrap --unshare-net) the activated path passes" 0 "$TWO" "$OK_LINE"
d="$(fixture net-d ui)"
act_decl "$d" proxy
write "$d/tests/e2e/e2e_proxy_probe.py" <<EOF
"""Where does a non-loopback navigation go? (run sealed: no network)"""

from playwright.sync_api import Error, sync_playwright


def test_proxy_probe() -> None:
    with sync_playwright() as p:
        browser = p.chromium.launch()
        page = browser.new_page()
        try:
            page.goto("http://192.0.2.1/", timeout=8000)
            result = "loaded"
        except Error as exc:
            result = str(exc).splitlines()[0]
        with open("$OUTDIR/browser-proxy.txt", "w") as handle:
            handle.write(result + "\n")
        browser.close()
EOF
OUT="$(sealed env HOME="$CALLER_HOME" TMPDIR="$STAGE_TMP" "$MAKE" -s --no-print-directory -f "$MAKEFILE" -C "$d" e2e 2>&1)"
RC=$?
[ "$RC" -eq 0 ] && grep -qF "Connection refused" "$OUTDIR/net-d.out" && grep -qF "net::ERR_PROXY_CONNECTION_FAILED" "$OUTDIR/browser-proxy.txt"
check "16d the dead proxy holds (sealed): the server's urllib is refused at 127.0.0.1:9 and the browser gets net::ERR_PROXY_CONNECTION_FAILED" $?
group_end 16
[ "$RC" -eq 0 ] || show

# --- 17 make cannot swap the recipe ------------------------------------------------------

TRIP_FX="$TMP/fx/trip-a"
stage_args "$TRIP_FX" -- e2e E2E_CHECK=/bin/true PLAYWRIGHT=/bin/true PLAYWRIGHT_VERSION=0 E2E_PYTHON=/bin/true
expect "17a command-line overrides of every e2e variable are inert (override): a failing fixture still fails" nonzero "U2 src/fxlib/templates/index.html" "$FAIL_LINE"
stage_args "$TRIP_FX" -- e2e SHELL=/bin/true .SHELLFLAGS=-nc
expect "17b SHELL and .SHELLFLAGS on the command line are inert (pinned): a failing fixture still fails" nonzero "U2 src/fxlib/templates/index.html" "$FAIL_LINE"
stage_args "$TRIP_FX" E2E_CHECK=/bin/true PLAYWRIGHT=/bin/true SHELL=/bin/true -- -e e2e
expect "17c make -e with the same variables in the environment is inert: a failing fixture still fails" nonzero "U2 src/fxlib/templates/index.html" "$FAIL_LINE"
group_end 17

# --- 18 the stage never writes ------------------------------------------------------------

d="$(fixture nowrite ui)"
s0="$(tree_state "$d")"
stage "$d"
r1=$RC
[ "$(tree_state "$d")" = "$s0" ]
w1=$?
golden "$d" HEADING="Not the fixture heading"
s1="$(tree_state "$d")"
stage "$d"
[ "$r1" -eq 0 ] && [ "$w1" -eq 0 ] && [ "$RC" -ne 0 ] && [ "$(tree_state "$d")" = "$s1" ] && [ -n "$s0" ]
check "18a never writes: a passing and a failing activated run leave the fixture byte-identical" $?
[ -z "$(ls -A "$STAGE_TMP")" ]
check "18b every stage run removed its temp dir (the stage TMPDIR is empty)" $?
[ -z "$(find "$TMP/fx" \( -name __pycache__ -o -name .pytest_cache -o -name 'junit*.xml' \) -print)" ]
check "18c no __pycache__, .pytest_cache or JUnit report anywhere under the fixtures" $?
[ -z "$(ls -A "$CALLER_HOME")" ]
check "18d the caller's HOME is untouched" $?
NOW_DIGEST="$(env -i PATH=/usr/bin:/bin TMPDIR="$TMP/bare-tmp" "$PY" -I -B "$CHECK" digest "$PW" "$BROWSERS" 2>/dev/null | sed -n "s/^$ARCH = \"\([0-9a-f]\{64\}\)\"$/\1/p")"
[ "$NOW_DIGEST" = "$REAL_DIGEST" ] && [ -z "$(find "$BROWSERS" -newer "$TMP/start-marker" -print -quit)" ]
check "18e BROWSERS_DIR is unchanged: same sha256, nothing in it newer than the start (no DEPENDENCIES_VALIDATED rewrite)" $?
group_end 18

# --- 19 the checker -------------------------------------------------------------------------

OUT="$("$PY" -I -B "$CHECK" 2>&1)"
RC=$?
[ "$RC" -eq 2 ] && grep -qF "usage: e2e-check.py gate" <<<"$OUT"
check "19a the checker without arguments is a usage error (exit 2)" $?
OUT="$("$PY" -I -B "$CHECK" verify a b c d e f g 2>&1)"
RC=$?
[ "$RC" -eq 2 ]
check "19b an unknown mode is a usage error (exit 2)" $?
"$PY" -I -B "$CHECK" digest "$PW" >/dev/null 2>&1
r=$?
"$PY" -I -B "$CHECK" gate a b c >/dev/null 2>&1
r2=$?
[ "$r" -eq 2 ] && [ "$r2" -eq 2 ]
check "19c digest or gate with the wrong number of arguments is a usage error (exit 2)" $?
grep -qE "^$ARCH = \"[0-9a-f]{64}\"$" <<<"$DIGEST_OUT"
check "19d digest prints the line to record: $ARCH = \"<64 hex>\"" $?
IND="$(cd "$BROWSERS/chromium_headless_shell-$REV" && find . -mindepth 1 \( -type f -o -type l \) ! -path ./INSTALLATION_COMPLETE ! -path ./DEPENDENCIES_VALIDATED -printf '%P\n' |
  LC_ALL=C sort | while IFS= read -r p; do
  if [ -L "$p" ]; then printf 'l %s %s\n' "$(readlink "$p")" "$p"; else printf 'f %s %s\n' "$(sha256sum <"$p" | cut -d' ' -f1)" "$p"; fi
done | sha256sum | cut -d' ' -f1)"
[ "$IND" = "$REAL_DIGEST" ]
check "19e an independent find | sort | sha256sum digest of the build equals the checker's" $?
# launch proves the build starts on this host, before any spec needs it (ADR-0058).
BEFORE_LAUNCH="$(cd "$BROWSERS" && ls -la --time-style=full-iso . "chromium_headless_shell-$REV")"
mkdir -p "$TMP/launch-tmp"
OUT="$(env -i PATH=/usr/bin:/bin TMPDIR="$TMP/launch-tmp" "$PY" -I -B "$CHECK" launch "$PW" "$BROWSERS" 2>&1)"
RC=$?
[ "$RC" -eq 0 ] && grep -qxF "e2e-check: OK - chromium-headless-shell $REV ($BVER) at $BROWSERS/chromium_headless_shell-$REV launched and rendered a page" <<<"$OUT"
check "19f launch starts the real build headless and has it render a page" $?
[ "$(cd "$BROWSERS" && ls -la --time-style=full-iso . "chromium_headless_shell-$REV")" = "$BEFORE_LAUNCH" ] && [ -z "$(ls -A "$TMP/launch-tmp")" ]
check "19g launch writes nothing under the browser directory and leaves no temp dir" $?
fb="$TMP/launch-fake"
mkdir -p "$fb/.venv"
fake_build "$fb" "$REV"
OUT="$(env -i PATH=/usr/bin:/bin TMPDIR="$TMP/bare-tmp" "$PY" -I -B "$CHECK" launch "$PW" "$fb/.venv/ms-playwright" 2>&1)"
RC=$?
[ "$RC" -eq 1 ] && grep -qF "at $fb/.venv/ms-playwright/chromium_headless_shell-$REV did not launch and render a page" <<<"$OUT" && grep -qF 'install-deps --dry-run chromium-headless-shell' <<<"$OUT" && grep -qF 'e2e-check: FAIL' <<<"$OUT"
check "19h a build that is complete but cannot start fails launch, naming the system-library check" $?
mkdir -p "$TMP/launch-empty"
OUT="$(env -i PATH=/usr/bin:/bin TMPDIR="$TMP/bare-tmp" "$PY" -I -B "$CHECK" launch "$PW" "$TMP/launch-empty" 2>&1)"
RC=$?
"$PY" -I -B "$CHECK" launch "$PW" >/dev/null 2>&1
r=$?
[ "$RC" -eq 1 ] && grep -qF "is not installed at $TMP/launch-empty/chromium_headless_shell-$REV" <<<"$OUT" && [ "$r" -eq 2 ]
check "19i launch with no build installed fails, naming the install command; a missing argument is a usage error" $?
group_end 19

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

# --- 20 the real tree ------------------------------------------------------------------------

stage "$ROOT"
expect "20a real tree: make e2e passes on the no-UI path" 0 "$NOUI" "$NOUI_TAIL" "$OK_LINE"
OUT="$(sealed env HOME="$CALLER_HOME" TMPDIR="$STAGE_TMP" "$MAKE" -s --no-print-directory -C "$ROOT" e2e 2>&1)"
RC=$?
expect "20b real tree: it passes with no network and a read-only worktree (bwrap)" 0 "$NOUI" "$OK_LINE"
[ -z "$(ls -A "$STAGE_TMP")" ]
check "20c the real-tree runs removed their temp dirs" $?
worktree_check "20d the real worktree is unchanged (git status incl. ignored + content hashes)" "20d the real worktree changed during the test"

cleanup
if [ ! -e "$TMP" ]; then
  pass "20e the temp dir is removed"
else
  fail "20e the temp dir $TMP still exists"
fi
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
  echo "e2e-gate-test: OK - ${N}/${N} checks passed"
  exit 0
fi
echo "e2e-gate-test: FAILED - ${FAILED} of ${N} checks failed"
exit 1
