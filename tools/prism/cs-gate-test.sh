#!/usr/bin/env bash
#
# tools/prism/cs-gate-test.sh — CLI self-test for the cs gate (the Makefile
# `cs` stage and `cs-fix` target, tools/prism/ruff.toml; ADR-0004).
#
# Run on demand: tools/prism/cs-gate-test.sh   (exit 0 = all cases pass)
# Needs the locked dev tools first: make dev
#
# Deliberately NOT chained into `make verify`. Run it after touching
# tools/prism/ruff.toml or the cs / cs-fix recipes, or after bumping ruff.
# Fixture cases run the REAL Makefile recipe (make -f <repo>/Makefile -C
# <fixture>) against a fixture tree that holds a copy of the real ruff.toml
# and a symlink to the real .venv/bin/ruff, and assert both the exit code and
# a case-specific line of output, so a case cannot pass for the wrong reason.
#
# Safety by construction:
#   - every fixture lives in one throwaway mktemp dir; the real worktree is
#     only ever READ (case 14 compares git status snapshots, ignored files
#     included, plus content hashes);
#   - RUFF_NO_CACHE=true, so no ruff run writes a cache anywhere, except group 16's,
#     which unset it on purpose and write only inside their own fixtures;
#   - the temp dir is removed by an EXIT trap (INT/TERM/HUP exit through it),
#     and case 15 re-checks that it is gone.

set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(git -C "$HERE" rev-parse --show-toplevel 2>/dev/null || true)"
if [ -z "$ROOT" ]; then
  echo "cs-gate-test: $HERE is not inside a git worktree" >&2
  exit 1
fi
MAKEFILE="$ROOT/Makefile"
CONFIG="$ROOT/tools/prism/ruff.toml"
RUFF="$ROOT/.venv/bin/ruff"
for f in "$MAKEFILE" "$CONFIG" "$ROOT/pyproject.toml"; do
  if [ ! -f "$f" ]; then
    echo "cs-gate-test: $f not found" >&2
    exit 1
  fi
done
PIN="$(sed -n 's/^RUFF_VERSION := //p' "$MAKEFILE")"
if [ ! -x "$RUFF" ]; then
  echo "cs-gate-test: $RUFF not found - run make dev first" >&2
  exit 1
fi
VER="$("$RUFF" --version 2>/dev/null | sed -n '1s/^ruff \([^ ]*\).*/\1/p')"
if [ -z "$PIN" ] || [ "$VER" != "$PIN" ]; then
  echo "cs-gate-test: $RUFF reports '$VER'; the Makefile pins '$PIN' - run make dev" >&2
  exit 1
fi
export RUFF_NO_CACHE=true

TMP="$(mktemp -d "${TMPDIR:-/tmp}/cs-gate-test.XXXXXX")" || exit 1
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
PLAN="01:1 02:1 03:1 04:4 05:4 06:3 07:2 08:2 09:2 10:1 11:1 12:2 13:1 16:6 guard:12 14:1 15:1"
SELF_NAME="cs-gate-test"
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

# fixture <name>: an empty tree under $TMP/<name> with a copy of the real
# config and the real ruff binary; prints its path.
fixture() {
  local t="$TMP/$1"
  mkdir -p "$t/tools/prism" "$t/.venv/bin"
  cp "$CONFIG" "$t/tools/prism/ruff.toml"
  ln -s "$RUFF" "$t/.venv/bin/ruff"
  printf '%s' "$t"
}

# stage <dir> <target>: run the real Makefile target against <dir>; sets OUT, RC.
stage() {
  OUT="$(make -s --no-print-directory -f "$MAKEFILE" -C "$1" "$2" 2>&1)"
  RC=$?
}

# expect <case> <0|nonzero> <needle>: assert RC and OUT of the last stage run.
expect() {
  local name="$1" want="$2" needle="$3" ok=1
  if [ "$want" = 0 ]; then
    [ "$RC" -eq 0 ] || ok=0
  else
    [ "$RC" -ne 0 ] || ok=0
  fi
  grep -qF -- "$needle" <<<"$OUT" || ok=0
  if [ "$ok" -eq 1 ]; then
    pass "$name"
  else
    fail "$name: want exit $want and '$needle', got exit $RC"
    printf '%s\n' "$OUT" | sed 's/^/        /'
  fi
}

hash_of() { sha256sum "$1" | cut -d' ' -f1; }

MISFORMATTED="x = {  'a':1 }"

# 01 block-format: mis-formatted but lint-clean.
d="$(fixture block-format)"
printf '%s\n' "$MISFORMATTED" >"$d/sample.py"
stage "$d" cs
expect "01 block-format: a mis-formatted (lint-clean) file fails cs" nonzero "1 file would be reformatted"
group_end 01

# 02 block-lint: format-clean but an unused import.
d="$(fixture block-lint)"
printf 'import os\n' >"$d/sample.py"
stage "$d" cs
expect "02 block-lint: an unused import (format-clean) fails cs" nonzero "F401"
group_end 02

# 03 clean-pass.
d="$(fixture clean)"
printf 'def value() -> int:\n    return 1\n' >"$d/sample.py"
stage "$d" cs
expect "03 clean-pass: a compliant file passes cs" 0 "cs: OK"
group_end 03

# 04 fix-converges: unsorted imports + bad formatting, all safe-fixable.
d="$(fixture fix-converges)"
printf 'import sys\nimport os\n%s\nprint(os.sep, sys.argv, x)\n' "$MISFORMATTED" >"$d/sample.py"
h0="$(hash_of "$d/sample.py")"
stage "$d" cs-fix
expect "04 fix-converges: cs-fix exits 0" 0 "cs-fix: OK"
h1="$(hash_of "$d/sample.py")"
[ "$h1" != "$h0" ]
check "04 fix-converges: the file was rewritten" $?
stage "$d" cs
expect "04 fix-converges: cs passes after cs-fix" 0 "cs: OK"
stage "$d" cs-fix
h2="$(hash_of "$d/sample.py")"
[ "$RC" -eq 0 ] && [ "$h2" = "$h1" ]
check "04 fix-converges: a second cs-fix exits 0 and changes nothing" $?
group_end 04

# 05 unsafe-fixes-off, behavior: the only finding (F841) has an unsafe fix.
d="$(fixture unsafe)"
printf 'def value() -> int:\n    unused = 1\n    return 2\n' >"$d/sample.py"
h0="$(hash_of "$d/sample.py")"
OUT="$(cd "$d" && "$RUFF" check --config tools/prism/ruff.toml --unsafe-fixes --diff sample.py 2>&1)"
RC=$?
expect "05 unsafe-fixes-off: the fixture has an unsafe fix (non-vacuous)" nonzero "-    unused = 1"
stage "$d" cs-fix
expect "05 unsafe-fixes-off: cs-fix leaves the finding and fails" nonzero "F841"
[ "$(hash_of "$d/sample.py")" = "$h0" ]
check "05 unsafe-fixes-off: cs-fix did not change the file" $?
stage "$d" cs
expect "05 unsafe-fixes-off: cs still fails" nonzero "F841"
group_end 05

# 06 unsafe-fixes-off, settings: resolved config and recipe text.
SETTINGS="$(cd "$ROOT" && "$RUFF" check --show-settings --config "$CONFIG" . 2>&1)"
ok=0
for line in "unsafe_fixes = disabled" "fix = false" "linter.safety_table.forced_safe = []" \
  "linter.preview = disabled" "formatter.preview = disabled"; do
  grep -qxF -- "$line" <<<"$SETTINGS" || {
    ok=1
    echo "        missing resolved setting: $line"
  }
done
check "06 settings: unsafe fixes disabled, no forced-safe rules, fix off, preview off" $ok
RECIPES="$(make -n -s --no-print-directory -f "$MAKEFILE" -C "$ROOT" cs cs-fix 2>&1)"
ok=0
grep -qE -- '(^|[[:space:]])--unsafe-fixes' <<<"$RECIPES" && ok=1
grep -qF -- 'check --fix-only --no-unsafe-fixes' <<<"$RECIPES" || ok=1
check "06 recipes: no --unsafe-fixes anywhere; cs-fix passes --no-unsafe-fixes" $ok
ruff_calls="$(grep -oE -- '\.venv/bin/ruff" (check|format) [^;&|]*' <<<"$RECIPES")"
[ "$(wc -l <<<"$ruff_calls")" -eq 6 ] && ! grep -vqF -- ' --no-cache ' <<<"$ruff_calls"
check "06 recipes: all 6 ruff calls in cs and cs-fix pass --no-cache, so none reads or writes a cache (ADR-0029)" $?
group_end 06

# 07 noqa comments are inert (--ignore-noqa).
d="$(fixture noqa-line)"
printf 'import os  # noqa: F401\n' >"$d/sample.py"
stage "$d" cs
expect "07 noqa: a line-level '# noqa: F401' does not exempt" nonzero "F401"
d="$(fixture noqa-file)"
printf '# ruff: noqa\nimport os\n' >"$d/sample.py"
stage "$d" cs
expect "07 noqa: a file-level '# ruff: noqa' does not exempt" nonzero "F401"
group_end 07

# 08 fail-closed: no .venv/bin/ruff.
d="$(fixture missing)"
rm "$d/.venv/bin/ruff"
printf 'def value() -> int:\n    return 1\n' >"$d/sample.py"
stage "$d" cs
expect "08 fail-closed: a missing ruff fails cs" nonzero "cs: FAIL - .venv/bin/ruff not found; install the locked dev tools: make dev"
stage "$d" cs-fix
expect "08 fail-closed: a missing ruff fails cs-fix" nonzero "cs-fix: FAIL - .venv/bin/ruff not found"
group_end 08

# 09 fail-closed: a ruff that reports another version (a stub that would
# otherwise "pass" every command it is given).
d="$(fixture version)"
rm "$d/.venv/bin/ruff"
printf '#!/bin/sh\necho "ruff 0.0.0"\n' >"$d/.venv/bin/ruff"
chmod +x "$d/.venv/bin/ruff"
printf 'def value() -> int:\n    return 1\n' >"$d/sample.py"
stage "$d" cs
expect "09 fail-closed: a wrong ruff version fails cs" nonzero "reports version '0.0.0'; the pinned version is $PIN"
stage "$d" cs-fix
expect "09 fail-closed: a wrong ruff version fails cs-fix" nonzero "reports version '0.0.0'"
group_end 09

# 10 target-version tracks requires-python.
rp="$(sed -n 's/^requires-python *= *">=\([0-9][0-9]*\.[0-9][0-9]*\)".*/\1/p' "$ROOT/pyproject.toml")"
tv="$(printf '%s\n' "$SETTINGS" | sed -n 's/^linter\.unresolved_target_version = //p')"
[ -n "$rp" ] && [ "$tv" = "$rp" ]
check "10 target-version ($tv) matches requires-python >=$rp" $?
group_end 10

# 11 the selected lint rules do not conflict with the formatter.
d="$(fixture compat)"
printf 'def value() -> int:\n    return 1\n' >"$d/sample.py"
OUT="$(cd "$d" && "$RUFF" format --check --config tools/prism/ruff.toml . 2>&1)"
RC=$?
[ "$RC" -eq 0 ] && ! grep -qi 'conflicts when used with the formatter' <<<"$OUT"
check "11 no formatter-conflict warning for the selected rules" $?
group_end 11

# 12 scope: every tracked or unignored Python file is checked; Markdown is not.
LISTED="$(cd "$ROOT" && "$RUFF" check --show-files --config "$CONFIG" . 2>/dev/null)"
missing=0
scanned=0
while IFS= read -r -d '' f; do
  scanned=$((scanned + 1))
  if ! grep -qxF -- "$ROOT/$f" <<<"$LISTED"; then
    missing=$((missing + 1))
    echo "        not in ruff's scope: $f"
  fi
done < <(git -C "$ROOT" ls-files -z -c -o --exclude-standard -- '*.py' '*.pyi' '*.ipynb')
[ "$scanned" -gt 0 ] && [ "$missing" -eq 0 ]
check "12 scope: every tracked or unignored *.py/*.pyi/*.ipynb file is in ruff's file list" $?
d="$(fixture markdown)"
printf '# Doc\n\n```python\n%s\n```\n' "$MISFORMATTED" >"$d/doc.md"
stage "$d" cs
expect "12 scope: a mis-formatted Python block in a .md file is out of scope" 0 "cs: OK"
group_end 12

# 13 the real worktree passes the real gate.
stage "$ROOT" cs
expect "13 real-tree-pass: make cs over the real worktree exits 0" 0 "cs: OK"
group_end 13

# 16 no cache is trusted or written (ADR-0029). These runs unset RUFF_NO_CACHE, so only the
# recipe's --no-cache keeps ruff from its cache. A copy of the Makefile without the flag is
# the sabotage: it reproduces the Session 1.40a refusal, and it trusts a poisoned cache.
NOFLAG="$TMP/Makefile.no-cache-flag"
sed 's/ --no-cache / /' "$MAKEFILE" >"$NOFLAG"
stage_cached() { # stage_cached <dir> <target> [makefile]: as stage, with ruff's cache allowed
  OUT="$(env -u RUFF_NO_CACHE make -s --no-print-directory -f "${3:-$MAKEFILE}" -C "$1" "$2" 2>&1)"
  RC=$?
}
warm_cache() { # warm_cache <dir>: bare ruff, as an editor or a hand run leaves it
  (cd "$1" && env -u RUFF_NO_CACHE "$RUFF" format --check --diff --config tools/prism/ruff.toml . >/dev/null 2>&1
    env -u RUFF_NO_CACHE "$RUFF" check --no-fix --ignore-noqa --config tools/prism/ruff.toml . >/dev/null 2>&1)
}
cache_snap() { # cache_snap <dir>: every path under .ruff_cache with its size, mtime, mode and sha256
  (cd "$1" && find .ruff_cache -printf '%p %s %T@ %m\n' | LC_ALL=C sort && find .ruff_cache -type f -exec sha256sum {} + | LC_ALL=C sort)
}
d="$(fixture ro-cache)"
printf 'def value() -> int:\n    return 1\n' >"$d/sample.py"
warm_cache "$d"
printf 'def other() -> int:\n    return 2\n' >"$d/added.py"
chmod -R a-w "$d/.ruff_cache"
snap_before="$(cache_snap "$d")"
stage_cached "$d" cs
ok=0
[ "$RC" -eq 0 ] && grep -qF 'cs: OK' <<<"$OUT" && ! grep -qF 'Failed to create temporary file' <<<"$OUT" || ok=1
[ -n "$snap_before" ] && [ "$(cache_snap "$d")" = "$snap_before" ] || ok=1
check "16a a stale read-only .ruff_cache and a new file: cs passes, and the cache is unchanged" $ok
stage_cached "$d" cs "$NOFLAG"
[ "$RC" -ne 0 ] && grep -qF 'Failed to create temporary file' <<<"$OUT" && grep -qF 'cs: FAIL' <<<"$OUT"
check "16b sabotage: without --no-cache the same tree fails as Session 1.40a's commit did" $?
chmod -R u+w "$d/.ruff_cache"
# The format leg is the one ruff 0.17.1 caches: `check --ignore-noqa` reads and writes no
# entry (ADR-0029 M), so the poison is a format change with the mtime put back.
d="$(fixture poisoned)"
printf 'X = 1\n' >"$d/sample.py"
touch -d '2026-01-01 00:00:00' "$d/sample.py"
warm_cache "$d"
cp -p "$d/sample.py" "$TMP/poisoned-ref"
printf '%s\n' "$MISFORMATTED" >"$d/sample.py"
touch -r "$TMP/poisoned-ref" "$d/sample.py"
stage_cached "$d" cs
expect "16c a poisoned cache (content changed, mtime restored) is not trusted: cs fails" nonzero "1 file would be reformatted"
stage_cached "$d" cs "$NOFLAG"
expect "16d sabotage: without --no-cache the poisoned cache passes, so 16c detects trust" 0 "cs: OK"
d="$(fixture no-cache-left)"
printf 'def value() -> int:\n    return 1\n' >"$d/sample.py"
stage_cached "$d" cs
[ "$RC" -eq 0 ] && [ ! -e "$d/.ruff_cache" ]
check "16e cs with no cache present leaves none behind" $?
stage_cached "$d" cs-fix
[ "$RC" -eq 0 ] && [ ! -e "$d/.ruff_cache" ]
check "16f cs-fix leaves none behind either" $?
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
SCAN_RE='(^|[^|])\|[[:space:]]*(LC_ALL=[^[:space:]]+[[:space:]]+)?(command[[:space:]]+)?[ef]?grep[[:space:]]([^|)]*[[:space:]])?(-q[[:alpha:]]*|-[[:alpha:]]*[a-df-z]q[[:alpha:]]*|--quiet|--silent)([[:space:]]|$)'
scan_found="$(awk '{ if (buf != "") $0 = buf " " $0; if ($0 ~ /\|[ \t]*\\?[ \t]*$/ && $0 !~ /\|\|[ \t]*\\?[ \t]*$/) { buf = $0; next } buf = ""; print }' "${BASH_SOURCE[0]}" | grep -vE '^[[:space:]]*#' | grep -E -- "$SCAN_RE")"
scan_sample="a | gr""ep -qF b"
if [ -z "$scan_found" ] && grep -qE -- "$SCAN_RE" <<<"$scan_sample"; then
  pass "guard-scan no pipeline into grep -q in this file (and the scan matches a sample)"
else
  fail "guard-scan a pipeline into grep -q came back: $scan_found"
fi
group_end guard

# 14 nothing above wrote to the real worktree.
worktree_check "14 the real worktree is unchanged (git status incl. ignored + content hashes)" "14 the real worktree changed during the test"
group_end 14

cleanup
if [ ! -e "$TMP" ]; then
  pass "15 the temp dir is removed"
else
  fail "15 the temp dir $TMP still exists"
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
  echo "cs-gate-test: OK - ${N}/${N} checks passed"
  exit 0
fi
echo "cs-gate-test: FAILED - ${FAILED} of ${N} checks failed"
exit 1
