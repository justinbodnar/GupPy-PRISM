#!/usr/bin/env bash
#
# tools/prism/imports-gate-test.sh — CLI self-test for the imports gate (the
# Makefile `imports` stage and tools/prism/importlinter.ini; ADR-0005).
#
# Run on demand: tools/prism/imports-gate-test.sh   (exit 0 = all cases pass)
# Needs the locked dev tools first: make dev
#
# Deliberately NOT chained into `make verify`. Run it after touching
# tools/prism/importlinter.ini or the imports recipe, or after bumping
# import-linter. Fixture cases run the REAL Makefile recipe (make -f
# <repo>/Makefile -C <fixture>) against a three-module fixture tree (alpha,
# beta, gamma; beta depends on alpha) whose config is derived from the REAL
# importlinter.ini: the public-surface section verbatim, and the
# [importlinter] and no-cycles sections with only their module lists
# rewritten. The per-module protected contracts are written here; case 00
# pins the real ones to the same shape. Each case asserts the exit code and
# case-specific lines of output, so a case cannot pass for the wrong reason.
#
# Safety by construction:
#   - every fixture lives in one throwaway mktemp dir; the real worktree is
#     only ever READ (case 13 compares git status snapshots, ignored files
#     included, plus content hashes);
#   - the stage runs lint-imports with --no-cache (case 11 checks it);
#   - the temp dir is removed by an EXIT trap (INT/TERM/HUP exit through it),
#     and case 14 re-checks that it is gone.

set -uo pipefail

# Case 13's snapshot counts ignored files, and a fresh clone has no bytecode
# yet, so a tool run here must not write any under .venv/.
export PYTHONDONTWRITEBYTECODE=1

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(git -C "$HERE" rev-parse --show-toplevel 2>/dev/null || true)"
if [ -z "$ROOT" ]; then
  echo "imports-gate-test: $HERE is not inside a git worktree" >&2
  exit 1
fi
MAKEFILE="$ROOT/Makefile"
CONFIG="$ROOT/tools/prism/importlinter.ini"
LINT="$ROOT/.venv/bin/lint-imports"
PY="$ROOT/.venv/bin/python"
for f in "$MAKEFILE" "$CONFIG"; do
  if [ ! -f "$f" ]; then
    echo "imports-gate-test: $f not found" >&2
    exit 1
  fi
done
PIN="$(sed -n 's/^IMPORTLINTER_VERSION := //p' "$MAKEFILE")"
if [ ! -x "$LINT" ] || [ ! -x "$PY" ]; then
  echo "imports-gate-test: $LINT or $PY not found - run make dev first" >&2
  exit 1
fi
VER="$("$LINT" --version 2>/dev/null | sed -n '1s/^import-linter \([^ ]*\).*/\1/p')"
if [ -z "$PIN" ] || [ "$VER" != "$PIN" ]; then
  echo "imports-gate-test: $LINT reports '$VER'; the Makefile pins '$PIN' - run make dev" >&2
  exit 1
fi

TMP="$(mktemp -d "${TMPDIR:-/tmp}/imports-gate-test.XXXXXX")" || exit 1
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
PLAN="00:1 01:2 02:1 03:1 04:3 05:5 06:1 07:1 08:2 09:1 10:2 11:3 12:1 guard:12 13:1 14:1"
SELF_NAME="imports-gate-test"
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

# stage <dir>: run the real imports recipe against <dir>; sets OUT, RC.
stage() {
  OUT="$(make -s --no-print-directory -f "$MAKEFILE" -C "$1" imports 2>&1)"
  RC=$?
}

# expect <case> <0|nonzero> <needle>...: assert RC and OUT of the last run.
# A needle starting with "!" must be absent from OUT.
expect() {
  local name="$1" want="$2" ok=1 needle
  shift 2
  if [ "$want" = 0 ]; then
    [ "$RC" -eq 0 ] || ok=0
  else
    [ "$RC" -ne 0 ] || ok=0
  fi
  for needle in "$@"; do
    if [ "${needle#!}" != "$needle" ]; then
      ! grep -qF -- "${needle#!}" <<<"$OUT" || ok=0
    else
      grep -qF -- "$needle" <<<"$OUT" || ok=0
    fi
  done
  if [ "$ok" -eq 1 ]; then
    pass "$name"
  else
    fail "$name: want exit $want and the needles, got exit $RC"
    printf '%s\n' "$OUT" | sed 's/^/        /'
  fi
}

# items <dir>: <dir>'s config as the stage's own flattener (the Makefile's
# IMPORTLINTER_ITEMS) prints it: one "<section> <key> <item>" line per item.
items() {
  make -s --no-print-directory -f "$MAKEFILE" -C "$1" \
    --eval 'imports-gate-test-items: ; @$(IMPORTLINTER_ITEMS) "$(IMPORTLINTER_CONFIG)"' \
    imports-gate-test-items
}

# section <id>: one section of the real config, verbatim.
section() { awk -v want="[$1]" '/^\[/ { p = ($0 == want) } p' "$CONFIG"; }

# set_list <key> <item>...: on stdin, replace <key>'s value with the items.
set_list() {
  local key="$1"
  shift
  LIST="$(printf '    %s\n' "$@")" awk -v key="$key" '
    skip && /^[ \t]+[^ \t]/ { next }
    { skip = 0 }
    $0 ~ ("^" key "[ \t]*=") { print key " ="; print ENVIRON["LIST"]; skip = 1; next }
    { print }'
}

# module_contract <module> <allowed importer>...: a per-module contract in
# the shape case 00 pins for the real ones.
module_contract() {
  local m="$1"
  shift
  printf '\n[importlinter:contract:%s]\nname = %s: only its declared dependents may import it\n' "$m" "$m"
  printf 'type = protected\nprotected_modules =\n    %s\nallowed_importers =\n' "$m"
  printf '    %s\n' "$@"
}

# config <roots> <layers> "<module>:<importer> [<importer>...]" ...: a
# fixture config derived from the real one. Every list is space-separated.
config() {
  local roots="$1" layers="$2" spec
  shift 2
  # shellcheck disable=SC2086 # the module lists are split on purpose
  section importlinter | set_list root_packages $roots
  section importlinter:contract:public-surface
  # shellcheck disable=SC2086
  section importlinter:contract:no-cycles | set_list layers $layers
  for spec in "$@"; do
    # shellcheck disable=SC2086
    module_contract "${spec%%:*}" ${spec#*:}
  done
}
BASE_ROOTS="alpha beta gamma"
BASE_LAYERS="gamma beta alpha"
BASE_SPECS=("alpha:beta" "beta:beta" "gamma:gamma")

# fixture <name>: the base tree under $TMP/<name>; prints its path. alpha
# re-exports from its own alpha._impl; beta imports alpha (declared).
fixture() {
  local t="$TMP/$1"
  mkdir -p "$t/tools/prism" "$t/.venv/bin" "$t/src/alpha/sub" "$t/src/beta" "$t/src/gamma"
  ln -s "$LINT" "$t/.venv/bin/lint-imports"
  ln -s "$PY" "$t/.venv/bin/python"
  # The stage runs lint-imports through .venv/bin/python (ADR-0045), which finds the
  # venv's packages by its pyvenv.cfg: the fixture's reads the real ones, read-only.
  cp "$ROOT/.venv/pyvenv.cfg" "$t/.venv/pyvenv.cfg"
  ln -s "$ROOT/.venv/lib" "$t/.venv/lib"
  printf 'from alpha._impl import value\n\n__all__ = ["value"]\n' >"$t/src/alpha/__init__.py"
  printf 'value = 1\n' >"$t/src/alpha/_impl.py"
  : >"$t/src/alpha/sub/__init__.py"
  printf 'deep = 2\n' >"$t/src/alpha/sub/deep.py"
  printf 'from alpha import value\n\n__all__ = ["value"]\n' >"$t/src/beta/__init__.py"
  : >"$t/src/gamma/__init__.py"
  config "$BASE_ROOTS" "$BASE_LAYERS" "${BASE_SPECS[@]}" >"$t/tools/prism/importlinter.ini"
  printf '%s' "$t"
}

# 00 the real config has the shape the fixtures assume, read with the
# stage's own flattener.
ITEMS="$(items "$ROOT")"
RC=$?
values() { # values <section> <key>: that key's items, one per line
  printf '%s\n' "$ITEMS" | awk -v s="$1" -v k="$2" '$1 == s && $2 == k { sub(/^[^ ]+ [^ ]+ /, ""); print }'
}
ok=0
problem() {
  ok=1
  echo "        $1"
}
[ "$RC" -eq 0 ] && [ -n "$ITEMS" ] || problem "the stage's flattener cannot read $CONFIG"
[ "$(values importlinter exclude_type_checking_imports)" = "False" ] ||
  problem "[importlinter] exclude_type_checking_imports must be False"
[ -z "$(values importlinter include_external_packages)" ] ||
  problem "[importlinter] include_external_packages must be unset"
PS=importlinter:contract:public-surface
[ "$(values "$PS" type)" = forbidden ] || problem "public-surface type must be forbidden"
[ "$(values "$PS" source_modules)" = "*" ] || problem "public-surface source_modules must be exactly *"
[ "$(values "$PS" forbidden_modules)" = "*.*" ] || problem "public-surface forbidden_modules must be exactly *.*"
[ "$(values "$PS" allow_indirect_imports)" = True ] || problem "public-surface allow_indirect_imports must be True"
[ -z "$(values "$PS" as_packages)" ] || problem "public-surface as_packages must be unset (default True)"
NC=importlinter:contract:no-cycles
[ "$(values "$NC" type)" = layers ] || problem "no-cycles type must be layers"
[ -z "$(values "$NC" containers)" ] || problem "no-cycles must have no containers"
ROOTS="$(values importlinter root_packages)"
[ -n "$ROOTS" ] || problem "[importlinter] has no root_packages"
for r in $ROOTS; do
  c="importlinter:contract:$r"
  [ "$(values "$c" type)" = protected ] || problem "[$c] type must be protected"
  [ "$(values "$c" protected_modules)" = "$r" ] || problem "[$c] protected_modules must be exactly $r"
  allowed="$(values "$c" allowed_importers)"
  [ -n "$allowed" ] || problem "[$c] has no allowed_importers"
  for a in $allowed; do
    grep -qxF -- "$a" <<<"$ROOTS" || problem "[$c] allowed_importers '$a' is not a root package"
  done
  ks="$(printf '%s\n' "$ITEMS" | awk -v s="$c" '$1 == s { print $2 }' | LC_ALL=C sort -u | tr '\n' ' ')"
  [ "$ks" = "allowed_importers name protected_modules type " ] ||
    problem "[$c] keys are '$ks'; want exactly allowed_importers name protected_modules type"
done
! grep -q . < <(awk '$2 == "ignore_imports" || $2 == "unmatched_ignore_imports_alerting"' <<<"$ITEMS") ||
  problem "ignore_imports / unmatched_ignore_imports_alerting must not appear in any contract"
check "00 real config shape: public-surface, no-cycles, one protected contract per root package, no ignore_imports" $ok
group_end 00

# 01 clean-pass.
d="$(fixture clean)"
grep -qxF "    *.*" "$d/tools/prism/importlinter.ini" && grep -qxF "    alpha" "$d/tools/prism/importlinter.ini"
check "01 the fixture config carries the real public-surface section and the fixture modules" $?
stage "$d"
expect "01 clean-pass: declared edge + intra-module re-export pass" 0 \
  "imports: OK - import-linter $PIN, 3 module(s) declared, every contract kept"
group_end 01

# 02 undeclared dependency: gamma (above alpha) imports alpha.
d="$(fixture undeclared-dep)"
printf 'from alpha import value\n\n__all__ = ["value"]\n' >"$d/src/gamma/__init__.py"
stage "$d"
expect "02 undeclared dependency: gamma -> alpha fails alpha's protected contract" nonzero \
  "Illegal imports of protected package alpha:" "- gamma -> alpha (l.1)" "!is not allowed to import"
group_end 02

# 03 cycle: alpha imports beta, and beta's contract allows it, so only
# no-cycles can stop it.
d="$(fixture cycle)"
printf 'from alpha._impl import value\nfrom beta import value as again\n\n__all__ = ["again", "value"]\n' \
  >"$d/src/alpha/__init__.py"
config "$BASE_ROOTS" "$BASE_LAYERS" "alpha:beta" "beta:alpha beta" "gamma:gamma" \
  >"$d/tools/prism/importlinter.ini"
stage "$d"
expect "03 cycle: alpha -> beta (declared) fails no-cycles" nonzero \
  "alpha is not allowed to import beta:" "- alpha -> beta (l.2)" "!Illegal imports"
group_end 03

# 04 reach-in by a declared dependent: public-surface alone stops it.
n=0
for form in "from alpha._impl import value|alpha._impl|beta -> alpha._impl (l.1)" \
  "from alpha import _impl as value|alpha._impl|beta -> alpha._impl (l.1)" \
  "import alpha.sub.deep as value|alpha.sub|beta -> alpha.sub.deep (l.1)"; do
  n=$((n + 1))
  code="${form%%|*}"
  rest="${form#*|}"
  target="${rest%%|*}"
  chain="${rest#*|}"
  d="$(fixture "reach-in-$n")"
  printf '%s\n\n__all__ = ["value"]\n' "$code" >"$d/src/beta/__init__.py"
  stage "$d"
  expect "04 reach-in: '$code' fails public-surface" nonzero \
    "beta is not allowed to import $target:" "$chain" "!Illegal imports"
done
group_end 04

# 05a undeclared module: delta is in no list and reaches into alpha._impl.
d="$(fixture undeclared-module)"
mkdir -p "$d/src/delta"
printf 'from alpha._impl import value\n\n__all__ = ["value"]\n' >"$d/src/delta/__init__.py"
stage "$d"
expect "05a undeclared module: src/delta/ fails all three declaration checks" nonzero \
  "imports: FAIL - src/delta/ is not in root_packages" \
  "imports: FAIL - src/delta/ is not a layer of [importlinter:contract:no-cycles]" \
  "imports: FAIL - src/delta/ has no [importlinter:contract:delta] with type = protected and protected_modules = delta"

# 05b the gap the check closes: lint-imports alone passes that tree.
OUT="$(cd "$d" && PYTHONPATH="$d/src" .venv/bin/lint-imports --config tools/prism/importlinter.ini --no-cache --no-logo 2>&1)"
RC=$?
expect "05b lint-imports alone cannot see undeclared src/delta/ (non-vacuous)" 0 "Contracts: 5 kept, 0 broken."

# 05c delta listed in root_packages only.
config "$BASE_ROOTS delta" "$BASE_LAYERS" "${BASE_SPECS[@]}" >"$d/tools/prism/importlinter.ini"
stage "$d"
expect "05c a module only in root_packages still fails" nonzero \
  "src/delta/ is not a layer" "src/delta/ has no [importlinter:contract:delta]" "!is not in root_packages"

# 05d delta fully declared, but its contract protects alpha instead.
config "$BASE_ROOTS delta" "delta $BASE_LAYERS" "${BASE_SPECS[@]}" "delta:delta" |
  sed '/^\[importlinter:contract:delta\]/,/^allowed_importers/ s/^    delta$/    alpha/' \
    >"$d/tools/prism/importlinter.ini"
stage "$d"
expect "05d a contract that protects the wrong module fails" nonzero \
  "src/delta/ has no [importlinter:contract:delta] with type = protected and protected_modules = delta" \
  "!is not in root_packages" "!is not a layer"

# 05e a root package with no module (native import-linter error).
d="$(fixture stale-root)"
config "$BASE_ROOTS omega" "$BASE_LAYERS" "${BASE_SPECS[@]}" >"$d/tools/prism/importlinter.ini"
stage "$d"
expect "05e a root package with no module fails" nonzero "Could not find package 'omega' in your Python path."
group_end 05

# 06 an import under `if TYPE_CHECKING:` is a dependency (gamma is above
# beta, so only beta's protected contract can stop it).
d="$(fixture type-checking)"
printf 'from typing import TYPE_CHECKING\n\nif TYPE_CHECKING:\n    import beta\n' >"$d/src/gamma/__init__.py"
stage "$d"
expect "06 TYPE_CHECKING import gamma -> beta (undeclared) fails" nonzero \
  "Illegal imports of protected package beta:" "- gamma -> beta (l.4)"
group_end 06

# 07 fail-closed: no .venv/bin/lint-imports.
d="$(fixture missing)"
rm "$d/.venv/bin/lint-imports"
stage "$d"
expect "07 fail-closed: a missing lint-imports fails" nonzero \
  "imports: FAIL - .venv/bin/lint-imports not found; install the locked dev tools: make dev"
group_end 07

# 08 fail-closed: a lint-imports that reports another version (a stub that
# would otherwise "pass" every check it is given). It is a Python script, as the
# real one is, so the stage runs it through .venv/bin/python (ADR-0045).
d="$(fixture version)"
rm "$d/.venv/bin/lint-imports"
printf '#!/usr/bin/python3\nprint("import-linter 0.0.0")\nprint("Contracts: 0 kept, 0 broken.")\n' >"$d/.venv/bin/lint-imports"
chmod +x "$d/.venv/bin/lint-imports"
stage "$d"
expect "08 fail-closed: a wrong lint-imports version fails" nonzero \
  "reports version '0.0.0'; the pinned version is $PIN" "!imports: OK"
# 08b a lint-imports whose shebang names no python is no Python script: it has no
# interpreter to take -I -B, so it runs as it is, as hook-gate-test's stubs do.
d="$(fixture shell-stub)"
rm "$d/.venv/bin/lint-imports"
printf '#!/bin/sh\necho "import-linter %s"\necho "Contracts: 0 kept, 0 broken."\n' "$PIN" >"$d/.venv/bin/lint-imports"
chmod +x "$d/.venv/bin/lint-imports"
stage "$d"
expect "08b a lint-imports that is no Python script runs as it is" 0 "imports: OK"
group_end 08

# 09 a missing config fails.
d="$(fixture no-config)"
rm "$d/tools/prism/importlinter.ini"
stage "$d"
expect "09 a missing importlinter.ini fails" nonzero "imports: FAIL - tools/prism/importlinter.ini not found"
group_end 09

# 10 an ambient PYTHONPATH cannot substitute a decoy package.
# The decoy lives outside the fixture: lint-imports puts its working
# directory first on sys.path.
d="$(fixture decoy)"
mkdir -p "$TMP/decoy-path/alpha"
printf 'import gamma\n' >"$TMP/decoy-path/alpha/__init__.py"
OUT="$(cd "$d" && PYTHONPATH="$TMP/decoy-path:$d/src" .venv/bin/lint-imports --config tools/prism/importlinter.ini --no-cache --no-logo 2>&1)"
RC=$?
expect "10 the decoy breaks the contracts when it is on the path (non-vacuous)" nonzero "- alpha -> gamma (l.1)"
OUT="$(PYTHONPATH="$TMP/decoy-path" make -s --no-print-directory -f "$MAKEFILE" -C "$d" imports 2>&1)"
RC=$?
expect "10 the stage ignores an ambient PYTHONPATH" 0 "imports: OK"
group_end 10

# 11 the stage never writes (no .import_linter_cache/, no other file).
d="$(fixture no-write)"
before="$(cd "$d" && find . | LC_ALL=C sort)"
stage "$d"
after="$(cd "$d" && find . | LC_ALL=C sort)"
[ "$RC" -eq 0 ] && [ "$before" = "$after" ]
check "11 the stage writes nothing into the tree it checks" $?
# 11b every Python the stage starts has -I and -B, and lint-imports never runs through
# its own shebang (ADR-0045 D12). The fixture's python logs each argv, then runs the
# real one; its lint-imports is the real script under a shebang that only logs.
d="$(fixture shim)"
mkdir -p "$d/trap"
printf '#!/bin/sh\necho shebang >>"%s/trap.log"\nexit 97\n' "$d" >"$d/trap/python"
chmod +x "$d/trap/python"
rm "$d/.venv/bin/python" "$d/.venv/bin/lint-imports"
printf '#!/bin/sh\nprintf "%%s\\n" "$*" >>"%s/argv.log"\nexec "%s" "$@"\n' "$d" "$PY" >"$d/.venv/bin/python"
chmod +x "$d/.venv/bin/python"
{ printf '#!%s/trap/python\n' "$d"; tail -n +2 "$LINT"; } >"$d/.venv/bin/lint-imports"
chmod +x "$d/.venv/bin/lint-imports"
stage "$d"
[ "$RC" -eq 0 ] && grep -qF "imports: OK" <<<"$OUT" && [ -s "$d/argv.log" ] && ! grep -qv '^-I -B ' "$d/argv.log" \
  && [ "$(grep -c 'lint-imports' "$d/argv.log")" -eq 2 ] && [ ! -e "$d/trap.log" ]
check "11b every Python the stage starts has -I and -B, and lint-imports never runs through its shebang" $?
# 11c a tool package with no __pycache__ has none after the stage, with
# PYTHONDONTWRITEBYTECODE unset; the same import without -B writes one (non-vacuous).
d="$(fixture bytecode)"
mkdir -p "$d/toolpkg"
printf 'MARK = 1\n' >"$d/toolpkg/toolmark.py"
rm "$d/.venv/bin/lint-imports"
{ head -n 1 "$LINT"; printf 'import sys\nsys.path.insert(0, "%s/toolpkg")\nimport toolmark\n' "$d"; tail -n +2 "$LINT"; } >"$d/.venv/bin/lint-imports"
chmod +x "$d/.venv/bin/lint-imports"
OUT="$(env -u PYTHONDONTWRITEBYTECODE make -s --no-print-directory -f "$MAKEFILE" -C "$d" imports 2>&1)"
RC=$?
none="$(find "$d/toolpkg" -name __pycache__)"
env -u PYTHONDONTWRITEBYTECODE "$PY" -I -c 'import sys; sys.path.insert(0, sys.argv[1]); import toolmark' "$d/toolpkg"
[ "$RC" -eq 0 ] && [ -z "$none" ] && [ -n "$(find "$d/toolpkg" -name __pycache__)" ]
check "11c the stage writes no bytecode for the tool's own imports, which an import without -B writes" $?
group_end 11

# 12 the real worktree passes the real gate.
stage "$ROOT"
expect "12 real-tree-pass: make imports over the real worktree exits 0" 0 "imports: OK"
group_end 12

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

# 13 nothing above wrote to the real worktree.
worktree_check "13 the real worktree is unchanged (git status incl. ignored + content hashes)" "13 the real worktree changed during the test"
group_end 13

cleanup
if [ ! -e "$TMP" ]; then
  pass "14 the temp dir is removed"
else
  fail "14 the temp dir $TMP still exists"
fi
group_end 14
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
  echo "imports-gate-test: OK - ${N}/${N} checks passed"
  exit 0
fi
echo "imports-gate-test: FAILED - ${FAILED} of ${N} checks failed"
exit 1
