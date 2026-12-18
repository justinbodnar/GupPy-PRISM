#!/usr/bin/env bash
# tools/prism/readme-sections-gate-test.sh — CLI self-test for the readme-sections
# gate (forbidden module-README H2s + docs/adr/ consistency, ADR-0006; the history
# rules H1-H6 against HEAD and in CI, ADR-0023 section 6).
#
# Run on demand: tools/prism/readme-sections-gate-test.sh   (exit 0 = all cases pass)
# Needs the locked dev tools first: make dev
#
# Deliberately NOT chained into `make verify`. Run it after touching
# tools/prism/readme-sections-check.py, the Makefile's readme-sections recipe,
# the ADR Status vocabulary or the workflow's history step. Every stage case runs
# the real Makefile recipe (make -f <real Makefile> -C <fixture> readme-sections)
# against a throwaway fixture: a git repo whose first commit holds a copy of the
# real checker. Every blocking case also requires the rule's own message (file:line
# included), so a case cannot pass for the wrong reason, and each of H1-H6 has a
# sabotage case: disable the rule's one line and its scenario must pass. The CI
# cases (r*, w*) run `readme-sections-check.py history` the way
# .github/workflows/verify.yml does, on fixture commit ranges. Group m takes a
# throwaway template's updates into a copy made the old way by real `git merge`
# (ADR-0047): the adoption, then the first update with the declared migration, then
# a second, each through the stage during the merge and the CI check, and the
# forbidden merges. Group lg checks LEGACY_EXEMPT, on this checkout's own history
# where it holds the two legacy commits.
#
# Safety by construction:
#   - fixtures live only in a mktemp dir under ${TMPDIR:-/tmp};
#   - the real worktree is only READ (case 38 compares a snapshot);
#   - an EXIT trap removes the temp dir (INT/TERM/HUP exit through it);
#   - case 39 re-checks the dir is gone.
set -uo pipefail

NAME=readme-sections-gate-test
# A git variable from a caller (a hook sets GIT_INDEX_FILE) would point a fixture's
# git, and the stage run in it, at another repository.
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES GIT_COMMON_DIR GIT_NAMESPACE
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(git -C "$HERE" rev-parse --show-toplevel 2>/dev/null || true)"
if [ -z "$ROOT" ]; then
  echo "$NAME: $HERE is not inside a git worktree" >&2
  exit 1
fi
MAKEFILE="$ROOT/Makefile"
CHECKER="$ROOT/tools/prism/readme-sections-check.py"
TEMPLATE="$ROOT/docs/adr/template.md"
WORKFLOW="$ROOT/.github/workflows/verify.yml"
PY="$ROOT/.venv/bin/python"
for f in "$MAKEFILE" "$CHECKER" "$TEMPLATE" "$WORKFLOW"; do
  [ -f "$f" ] || { echo "$NAME: $f not found" >&2; exit 1; }
done
[ -x "$PY" ] || { echo "$NAME: $PY not found - run make dev" >&2; exit 1; }

TMP="$(mktemp -d "${TMPDIR:-/tmp}/readme-sections-gate-test.XXXXXX")" || exit 1
cleanup() { if [ -n "${TMP:-}" ] && [ -d "$TMP" ]; then rm -rf -- "$TMP"; fi; }
# --- completion ledger (ROADMAP Session 1.30) ----------------------------------
# PLAN is every case group with its exact case count, in run order. The case body
# below is ONE top-level command: bash answers a fatal arithmetic error by discarding
# the current top-level command and running on with the next, so this makes such an
# error skip the rest of the body, not one loop. The verdict compares what ran with
# PLAN, and only an exact match can print OK.
PLAN="00:1 01:1 02-05:4 06:2 07:4 08:1 09:1 10:1 11:1 12:1 13:1 14:1 15:1 16:1 17:1 18:1 19:1 20:1 21:6 22:4 23:2 24:3 25:4 26:2 27:2 28:1 29:1 30:1 31:1 32:2 33:1 34:1 35:1 36:1 h:43 hs:6 r:28 w:6 ns:37 m:40 lg:6 37:2 guard:12 38:1 39:1"
SELF_NAME="readme-sections-gate-test"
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
pass() { N=$((N + 1)); printf 'PASS  %s\n' "$1"; }
fail() { N=$((N + 1)); FAILED=$((FAILED + 1)); printf 'FAIL  %s\n' "$1"; }
check() { if [ "$2" -eq 0 ]; then pass "$1"; else fail "$1"; fi; }

{
# BEGIN cases

# stage <dir>: run the real recipe against <dir>; sets OUT and RC
stage() {
  OUT="$(make -s --no-print-directory -f "$MAKEFILE" -C "$1" readme-sections 2>&1)"
  RC=$?
}

# expect <case> <0|nonzero> <dir> [needle ...]; a needle starting with ! must be absent
expect() {
  local name="$1" want="$2" dir="$3"
  shift 3
  stage "$dir"
  outcome "$name" "$want" "$@"
}

# hist_run <dir> <before> <after>: the workflow's command, run from <dir>; sets OUT and RC
hist_run() {
  OUT="$(cd "$1" && .venv/bin/python -I -B tools/prism/readme-sections-check.py history "$2" "$3" 2>&1)"
  RC=$?
}

# hexpect <case> <0|nonzero> <dir> <before> <after> [needle ...]: expect, for history
hexpect() {
  local name="$1" want="$2"
  hist_run "$3" "$4" "$5"
  shift 5
  outcome "$name" "$want" "$@"
}

# outcome <case> <0|nonzero> [needle ...]: judge OUT and RC from the last run
outcome() {
  local name="$1" want="$2" n ok=1
  shift 2
  if [ "$want" = 0 ]; then [ "$RC" -eq 0 ] || ok=0; else [ "$RC" -ne 0 ] || ok=0; fi
  for n in "$@"; do
    if [ "${n:0:1}" = "!" ]; then
      ! grep -qF -- "${n:1}" <<<"$OUT" || ok=0
    else
      grep -qF -- "$n" <<<"$OUT" || ok=0
    fi
  done
  if [ "$ok" -eq 1 ]; then
    pass "$name"
  else
    fail "$name: want exit $want and the expected text, got exit $RC"
    printf '%s\n' "$OUT" | sed 's/^/        /'
  fi
}

# adr <dir> <NNNN> <slug> <front-matter status> <body Status>: write an ADR
adr() {
  cat >"$1/docs/adr/$2-$3.md" <<EOF
---
id: "$2"
title: "Fixture $3"
status: $4
date: 2026-11-02
deciders: [Fixture]
governs: [all]
---

# ADR-$2: Fixture $3

- **Status:** $5
- **Date:** 2026-11-02
- **Deciders:** Fixture

## Context

Fixture.
EOF
}

# row_status <dir> <target file> <status>: rewrite that row's Status cell
row_status() {
  sed -i "s#^\(| \[[0-9]*\]($2) | [^|]* | \)[^|]* |\$#\1$3 |#" "$1/docs/adr/README.md"
}

# gitf <dir> <git args>: git in a fixture, with no global or system config, hooks or
# signing, so the host's git settings cannot change a case
gitf() {
  local d="$1"
  shift
  GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 git -C "$d" -c user.name=fixture \
    -c user.email=fixture@example.invalid -c commit.gpgsign=false -c core.hooksPath=/dev/null "$@"
}

# commit <dir> [message]: stage everything in <dir> and commit it, printing nothing
commit() {
  gitf "$1" add -A >/dev/null 2>&1 && gitf "$1" commit -q -m "${2:-fixture}" >/dev/null 2>&1
}

# rev <dir> [revision]: the full commit id
rev() { gitf "$1" rev-parse "${2:-HEAD}"; }

# fm_add <file> <lines>: insert <lines> (awk escapes, so \n splits) after governs:
fm_add() {
  awk -v t="$2" '{ print } /^governs:/ { print t }' "$1" >"$1.new" && mv "$1.new" "$1"
}

# fixture <name>: a clean tree (two modules, three ADRs, the real template.md, a
# ledger) whose Index rows sit on lines 9-11 and whose module READMEs have 7 lines,
# committed as the fixture repo's HEAD; prints its path
fixture() {
  local t="$TMP/$1"
  mkdir -p "$t/.venv/bin" "$t/tools/prism" "$t/src/alpha" "$t/src/beta" "$t/docs/adr"
  ln -s "$PY" "$t/.venv/bin/python"
  cp "$CHECKER" "$t/tools/prism/readme-sections-check.py"
  cp "$TEMPLATE" "$t/docs/adr/template.md"
  printf '# alpha Module\n\nAlpha.\n\n## Hard Rules\n\n- Be good.\n' >"$t/src/alpha/README.md"
  printf '# beta Module\n\nBeta.\n\n## Emitted Events\n\nNone.\n' >"$t/src/beta/README.md"
  : >"$t/src/alpha/__init__.py"
  : >"$t/src/beta/__init__.py"
  adr "$t" 0001 one accepted Accepted
  adr "$t" 0002 two proposed Proposed
  adr "$t" 0003 three accepted Accepted
  sed -i 's/^status: accepted$/status: "accepted"   # quoted, with an inline comment/' \
    "$t/docs/adr/0003-three.md"
  cat >"$t/docs/adr/README.md" <<'EOF'
# Fixture ADRs

See `template.md`. Status values: Proposed, Accepted, Deprecated, Superseded by ADR-NNNN.

## Index

| Number | Title | Status |
|---|---|---|
| [0001](0001-one.md) | One | Accepted |
| [0002](0002-two.md) | Two | Proposed |
| [0003](0003-three.md) | Three | Accepted |
EOF
  mkdir -p "$t/ledger"
  printf '# Fixture ledger\n\nAnything.\n' >"$t/ledger/README.md"
  printf '{"v":1}\n' >"$t/ledger/r.jsonl"
  printf 'line 1\n' >"$t/ledger/r.md"
  gitf "$t" init -q >/dev/null 2>&1
  commit "$t" base
  printf '%s' "$t"
}

A=src/alpha/README.md
R=docs/adr/README.md

# --- 00: the real recipe -----------------------------------------------------
recipe="$(sed -n '/^readme-sections:/,/^$/p' "$MAKEFILE")"
grep -qF -- '"$(READMESECTIONS_PYTHON)" -I -B "$(READMESECTIONS_CHECK)"' <<<"$recipe" &&
  ! grep -qF 'not wired yet' <<<"$recipe" &&
  grep -qx 'READMESECTIONS_PYTHON := .venv/bin/python' "$MAKEFILE" &&
  grep -qx 'READMESECTIONS_CHECK := tools/prism/readme-sections-check.py' "$MAKEFILE"
check "00 shape: the real readme-sections recipe runs the checker with -I -B and is not the stub" $?
group_end 00

# --- 01: clean pass ------------------------------------------------------------
d="$(fixture c01)"
expect "01 clean: a consistent fixture passes" 0 "$d" \
  "readme-sections: OK - 2 module README(s) clean; 3 ADR(s) 0001-0003"
group_end 01

# --- 02-09: module README sections ---------------------------------------------
i=2
for pair in "Allowed Module Interface|__all__" "Allowed Dependencies|allowed_importers" \
  "Known Callers|impact <Symbol>" "Subscribed Events|## Emitted Events"; do
  title="${pair%%|*}"
  hint="${pair#*|}"
  d="$(fixture "c0$i")"
  printf '\n## %s\n\nx\n' "$title" >>"$d/$A"
  expect "0$i rule M1: '## $title' in a module README blocks, with its line and hint" nonzero "$d" \
    "$A:9: forbidden section \"## $title\"" "$hint" "fix: delete the section"
  i=$((i + 1))
done
group_end 02-05

d="$(fixture c06)"
printf '\n## Allowed Module Interface\n\nx\n\n## Allowed Dependencies\n\nx\n\n## Known Callers\n\nx\n\n## Subscribed Events\n\nx\n' >>"$d/$A"
expect "06 rule M1: all four headers in one README are reported in one run" nonzero "$d" \
  "$A:9: forbidden section \"## Allowed Module Interface\"" \
  "$A:13: forbidden section \"## Allowed Dependencies\"" \
  "$A:17: forbidden section \"## Known Callers\"" \
  "$A:21: forbidden section \"## Subscribed Events\"" "FAILED - 4 violation(s)"
order="$(grep -o "$A:[0-9]*: forbidden" <<<"$OUT" | sed 's/[^0-9]//g' | tr '\n' ' ')"
[ "$order" = "9 13 17 21 " ]
check "06b rule M1: ... in file order (got: $order)" $?
group_end 06

d="$(fixture c07a)"
printf '\n## known callers\n\nx\n' >>"$d/$A"
expect "07a rule M1: a lowercase forbidden title blocks" nonzero "$d" \
  "$A:9: forbidden section \"## Known Callers\" (written as '## known callers')"
d="$(fixture c07b)"
printf '\n##   Known   Callers   ##\n\nx\n' >>"$d/$A"
expect "07b rule M1: extra inner spaces and closing #s block" nonzero "$d" \
  "$A:9: forbidden section \"## Known Callers\""
d="$(fixture c07c)"
printf '\n   ## Subscribed Events\n\nx\n' >>"$d/$A"
expect "07c rule M1: a 3-space-indented ATX H2 blocks" nonzero "$d" \
  "$A:9: forbidden section \"## Subscribed Events\""
d="$(fixture c07d)"
printf '\nAllowed Dependencies\n---\n\nx\n' >>"$d/$A"
expect "07d rule M1: a Setext H2 (--- underline) blocks" nonzero "$d" \
  "$A:9: forbidden section \"## Allowed Dependencies\" (written as 'Allowed Dependencies')"
group_end 07

d="$(fixture c08)"
printf '\n## Known Callers\n\nx\n' >>"$d/src/beta/README.md"
expect "08 rule M1: a forbidden H2 in a second module README blocks" nonzero "$d" \
  "src/beta/README.md:9: forbidden section \"## Known Callers\"" "!$A"
group_end 08

d="$(fixture c09)"
printf '\n### Known Callers\n\nx\n\n## Known Callers Policy\n\nx\n' >>"$d/$A"
printf '# Conventions\n\n## Allowed Dependencies\n' >"$d/src/MODULES-README.md"
printf '# Agents\n\n## Known Callers\n' >"$d/AGENTS.md"
printf '\n## Subscribed Events\n\nAn ADR may discuss it.\n' >>"$d/docs/adr/0002-two.md" # proposed, so not frozen
expect "09 legit: H3, other titles, and forbidden titles outside module READMEs pass" 0 "$d" \
  "readme-sections: OK"
group_end 09

# --- 10-13: status agreement -------------------------------------------------------
d="$(fixture c10)"
adr "$d" 0002 two proposed Accepted
expect "10 rule A5: front-matter vs body mismatch blocks" nonzero "$d" \
  "docs/adr/0002-two.md:12: ADR-0002 status disagrees" \
  "fix: set the body Status line (docs/adr/0002-two.md:12) to 'Proposed'"
group_end 10
d="$(fixture c11)"
row_status "$d" 0001-one.md Proposed
expect "11 rule A5: front-matter vs Index mismatch blocks (the baaba43 shape)" nonzero "$d" \
  "$R:9: ADR-0001 status disagrees" "fix: set the Index row ($R:9) to 'Accepted'"
group_end 11
d="$(fixture c12)"
adr "$d" 0001 one superseded "Superseded by ADR-0002"
row_status "$d" 0001-one.md "Superseded by ADR-0003"
expect "12 rule A5: body vs Index mismatch (different ADR-NNNN) blocks" nonzero "$d" \
  "ADR-0001 status disagrees" "Index row ($R:9) says 'Superseded by ADR-0003'"
group_end 12
d="$(fixture c13)"
row_status "$d" 0003-three.md Aed
expect "13 rules A3+A5: Index 'Aed' (the abc4ab6 shape) blocks twice" nonzero "$d" \
  "$R:11: Index row for 0003-three.md has status 'Aed', which is not a Status value" \
  "$R:11: ADR-0003 status disagrees"
group_end 13

# --- 14-17: Index coverage ---------------------------------------------------------
d="$(fixture c14)"
sed -i '/(0002-two.md)/d' "$d/$R"
expect "14 rule I2: an ADR file with no Index row blocks" nonzero "$d" \
  "docs/adr/0002-two.md: no row in the $R Index" "| [0002](0002-two.md) | Title | Status |"
group_end 14
d="$(fixture c15)"
printf '| [0004](0004-ghost.md) | Ghost | Proposed |\n' >>"$d/$R"
expect "15 rule I3: an orphan Index row blocks" nonzero "$d" \
  "$R:12: Index row points to 0004-ghost.md, which is not an ADR file"
group_end 15
d="$(fixture c16)"
printf '| [0002](0002-two.md) | Two again | Proposed |\n' >>"$d/$R"
expect "16 rule I4: a duplicate Index row blocks" nonzero "$d" \
  "$R:12: 0002-two.md has 2 Index rows (lines 10, 12)"
group_end 16
d="$(fixture c17)"
sed -i 's/^| \[0003\](0003-three.md)/| [0004](0003-three.md)/' "$d/$R"
expect "17 rule I1: row link text that is not the target's number blocks" nonzero "$d" \
  "$R:11: Index row link text [0004] does not match its target 0003-three.md"
group_end 17

# --- 18-20: numbering ----------------------------------------------------------------
d="$(fixture c18)"
rm "$d/docs/adr/0003-three.md"
adr "$d" 0004 four accepted Accepted
sed -i 's/^| \[0003\](0003-three.md) | Three |/| [0004](0004-four.md) | Four |/' "$d/$R"
expect "18 rule N1: a numbering gap blocks" nonzero "$d" \
  "docs/adr/: ADR numbering has a gap: 0003 missing (files run up to 0004)"
group_end 18
d="$(fixture c19)"
adr "$d" 0002 other proposed Proposed
printf '| [0002](0002-other.md) | Other | Proposed |\n' >>"$d/$R"
expect "19 rule N2: a reused number blocks" nonzero "$d" \
  "docs/adr/: ADR number 0002 is used by 2 files: 0002-other.md, 0002-two.md"
group_end 19
d="$(fixture c20)"
sed -i 's/^id: "0003"$/id: "0002"/' "$d/docs/adr/0003-three.md"
expect "20 rule N2: a front-matter id that is not the file's number blocks" nonzero "$d" \
  "docs/adr/0003-three.md:2: front-matter id '0002' does not match the file's number 0003"
group_end 20

# --- 21-28: malformed input ---------------------------------------------------------
F=docs/adr/0002-two.md
d="$(fixture c21a)"; sed -i '1d' "$d/$F"
expect "21a rule A2: no front-matter opener blocks" nonzero "$d" "$F:1: no YAML front-matter"
d="$(fixture c21b)"; sed -i '8d' "$d/$F"
expect "21b rule A2: unclosed front-matter blocks" nonzero "$d" \
  "$F: front-matter opened on line 1 is never closed"
d="$(fixture c21c)"; sed -i '/^status:/d' "$d/$F"
expect "21c rule A2: no status key blocks" nonzero "$d" "$F: front-matter has no 'status:' key"
d="$(fixture c21d)"; sed -i 's/^date: /status: accepted\ndate: /' "$d/$F"
expect "21d rule A2: two status keys block" nonzero "$d" \
  "$F:5: front-matter 'status:' appears 2 times (lines 4, 5)"
d="$(fixture c21e)"; sed -i '/^id:/d' "$d/$F"
expect "21e rule A2: no id key blocks" nonzero "$d" "$F: front-matter has no 'id:' key"
d="$(fixture c21f)"; sed -i '3i this line is not key-value' "$d/$F"
expect "21f rule A2: a non 'key: value' front-matter line blocks" nonzero "$d" \
  "$F:3: front-matter line is not 'key: value'"
group_end 21

d="$(fixture c22a)"; sed -i 's/^status: proposed$/status: approved/' "$d/$F"
expect "22a rule A3: an unknown front-matter status blocks" nonzero "$d" \
  "$F:4: front-matter status 'approved' is not one of"
d="$(fixture c22b)"; adr "$d" 0002 two proposed Approved
expect "22b rule A3: an unknown body Status blocks" nonzero "$d" \
  "$F:12: body Status 'Approved' is not a Status value"
d="$(fixture c22c)"; row_status "$d" 0001-one.md accepted
expect "22c rule A3: a lowercase Index status blocks" nonzero "$d" \
  "$R:9: Index row for 0001-one.md has status 'accepted'"
d="$(fixture c22d)"; row_status "$d" 0001-one.md "Accepted but partial"
expect "22d rule A3: an unparenthesised qualifier blocks (ForgeKit's first-word rule passes it)" \
  nonzero "$d" "$R:9: Index row for 0001-one.md has status 'Accepted but partial'"
group_end 22

d="$(fixture c23a)"; sed -i '/^- \*\*Status:\*\*/d' "$d/$F"
expect "23a rule A4: a missing body Status line blocks" nonzero "$d" "$F: no body Status line"
d="$(fixture c23b)"; sed -i 's/^- \*\*Date:\*\* /- **Status:** Proposed\n- **Date:** /' "$d/$F"
expect "23b rule A4: two body Status lines block" nonzero "$d" \
  "$F:13: 2 body Status lines (lines 12, 13)"
group_end 23

for pair in "a|0004_four.md" "b|4-four.md" "c|0004-Four.md"; do
  d="$(fixture "c24${pair%%|*}")"
  printf '# stray\n' >"$d/docs/adr/${pair#*|}"
  expect "24${pair%%|*} rule A1: a misnamed ADR file (${pair#*|}) blocks" nonzero "$d" \
    "docs/adr/${pair#*|}: not an ADR file name"
done
group_end 24

d="$(fixture c25a)"; rm "$d/$R"
expect "25a rule I1: a missing docs/adr/README.md blocks" nonzero "$d" "$R: not found"
d="$(fixture c25b)"; sed -i 's/^## Index$/## Table/' "$d/$R"
expect "25b rule I1: no '## Index' section blocks" nonzero "$d" "$R: no '## Index' section"
d="$(fixture c25c)"; sed -i 's/^| Number | Title | Status |$/| No | Title | State |/' "$d/$R"
expect "25c rule I1: a wrong Index header blocks" nonzero "$d" \
  "$R:7: Index table header must be '| Number | Title | Status |'"
d="$(fixture c25d)"; sed -i 's/^| \[0002\](0002-two.md) | Two | Proposed |$/| [0002](0002-two.md) | Proposed |/' "$d/$R"
expect "25d rule I1: a 2-cell Index row blocks" nonzero "$d" "$R:10: malformed Index row"
group_end 25

d="$(fixture c26a)"
adr "$d" 0003 three superseded "Superseded by ADR-0009"
row_status "$d" 0003-three.md "Superseded by ADR-0009"
expect "26a rule A5: 'Superseded by' a missing ADR blocks" nonzero "$d" \
  "docs/adr/0003-three.md:12: 'Superseded by ADR-0009' names no ADR file"
d="$(fixture c26b)"
adr "$d" 0003 three superseded "Superseded by ADR-0003"
row_status "$d" 0003-three.md "Superseded by ADR-0003"
expect "26b rule A5: 'Superseded by' itself blocks" nonzero "$d" \
  "docs/adr/0003-three.md:12: 'Superseded by ADR-0003' names ADR-0003 itself"
group_end 26

d="$(fixture c27a)"
adr "$d" 0003 three superseded "Superseded by ADR-0002"
sed -i '/^status:/a superseded_by: "0001"' "$d/docs/adr/0003-three.md"
row_status "$d" 0003-three.md "Superseded by ADR-0002"
expect "27a rule A5: superseded_by that disagrees with the Status line blocks" nonzero "$d" \
  "docs/adr/0003-three.md:5: front-matter superseded_by '0001' disagrees with 'Superseded by ADR-0002'"
d="$(fixture c27b)"
sed -i '/^status:/a superseded_by: "0002"' "$d/docs/adr/0001-one.md"
expect "27b rule A5: superseded_by on a non-superseded ADR blocks" nonzero "$d" \
  "docs/adr/0001-one.md:5: superseded_by is set but status is 'accepted'"
group_end 27

d="$(fixture c28)"; rm "$d"/src/*/README.md
expect "28 rule M1: no src/*/README.md at all blocks" nonzero "$d" "no src/*/README.md found"
group_end 28

# --- 29-32: legitimate cases pass -------------------------------------------------
d="$(fixture c29)"
adr "$d" 0001 one accepted "Accepted (§2 partially superseded by ADR-0003)"
row_status "$d" 0001-one.md "Accepted (§2 superseded by ADR-0003; see ADR-0002)"
expect "29 legit: qualifier suffixes 'Accepted (…)' pass, even when the texts differ" 0 "$d" \
  "readme-sections: OK"
group_end 29
d="$(fixture c30)"
# The superseding ADR got its supersedes: key while it was new (rule H4 freezes it now).
sed -i '/^status:/a supersedes: ["0002"]' "$d/docs/adr/0003-three.md"
commit "$d" supersedes
adr "$d" 0002 two superseded "Superseded by ADR-0003"
sed -i '/^status:/a superseded_by: "0003"' "$d/$F"
row_status "$d" 0002-two.md "Superseded by ADR-0003"
expect "30 legit: 'Superseded by ADR-NNNN' with superseded_by passes" 0 "$d" "readme-sections: OK"
group_end 30
d="$(fixture c31)"
adr "$d" 0001 one deprecated Deprecated
row_status "$d" 0001-one.md Deprecated
expect "31 legit: Deprecated passes" 0 "$d" "readme-sections: OK"
group_end 31
d="$(fixture c32)"
grep -qF -- '- **Status:** Proposed | Accepted' "$d/docs/adr/template.md" &&
  grep -q '^status: proposed' "$d/docs/adr/template.md"
check "32a non-vacuous: the fixture's real template.md would be an invalid ADR if scanned" $?
expect "32b legit: template.md and README.md are not ADRs" 0 "$d" "3 ADR(s) 0001-0003"
group_end 32

# --- 33-36: fail-closed and never writes ----------------------------------------
d="$(fixture c33)"; rm "$d/.venv/bin/python"
expect "33 fail-closed: no .venv/bin/python fails the stage" nonzero "$d" \
  "readme-sections: FAIL - .venv/bin/python not found; install the locked dev tools: make dev"
group_end 33
d="$(fixture c34)"; rm "$d/tools/prism/readme-sections-check.py"
expect "34 fail-closed: no checker fails the stage" nonzero "$d" \
  "readme-sections: FAIL - tools/prism/readme-sections-check.py not found"
group_end 34
d="$(fixture c35)"; printf '\n)\n' >>"$d/tools/prism/readme-sections-check.py"
expect "35 fail-closed: a crashing checker fails the stage" nonzero "$d" "SyntaxError"
group_end 35
d="$(fixture c36)"
listing() { (cd "$1" && find . -printf '%p %y %s %T@\n' | LC_ALL=C sort); }
before="$(listing "$d")"
stage "$d"
[ "$RC" -eq 0 ] && [ "$(listing "$d")" = "$before" ] && [ -z "$(find "$d" -name __pycache__)" ]
check "36 never writes: the fixture tree is identical after a run, no __pycache__" $?
group_end 36

# --- h: history rules H1-H6, the worktree and the index against HEAD -------------
# Each fixture's HEAD holds 0001 and 0003 accepted, 0002 proposed, and the ledger
# files r.jsonl ({"v":1}) and r.md (line 1). An ADR's line 18 is its last, "Fixture.".
# The s_* scenarios set D: each blocks by exactly one rule, so its sabotage is exact.
A1=docs/adr/0001-one.md
s_h1() { D="$(fixture "$1")" && rm "$D/docs/adr/0003-three.md" && sed -i '/(0003-three.md)/d' "$D/$R"; }
s_h2() { D="$(fixture "$1")" && adr "$D" 0001 one proposed Proposed && row_status "$D" 0001-one.md Proposed; }
s_h3() {
  D="$(fixture "$1")" && adr "$D" 0004 four accepted Accepted &&
    printf '| [0004](0004-four.md) | Four | Accepted |\n' >>"$D/$R"
}
s_h4() { D="$(fixture "$1")" && sed -i 's/^Fixture\.$/Fixture, edited./' "$D/$A1"; }
s_h5() { D="$(fixture "$1")" && printf '\n## Corrections\n\nFix without a date.\n' >>"$D/$A1"; }
s_h6() { D="$(fixture "$1")" && printf '{"v":2}\n' >"$D/ledger/r.jsonl"; }

d="$(fixture h01)"
adr "$d" 0002 two accepted Accepted
row_status "$d" 0002-two.md Accepted
sed -i 's/^Fixture\.$/Fixture, decided./' "$d/docs/adr/0002-two.md"
expect "h01 rules H2+H4 legit: proposed to accepted, with a body edit in the same change, passes" 0 "$d" \
  "readme-sections: OK" "history: 1 changed path(s) against HEAD keep H1-H6"
s_h2 h02
expect "h02 rule H2: a status moving back (accepted to proposed) blocks" nonzero "$D" \
  "$A1:4: ADR-0001 status moved back from 'accepted' in HEAD to 'proposed' (rule H2)" \
  "fix: restore 'accepted'" "FAILED - 1 violation(s)"
d="$(fixture h03)"
adr "$d" 0001 one superseded "Superseded by ADR-0003"
sed -i '/^status:/a superseded_by: "0003"' "$d/$A1"
row_status "$d" 0001-one.md "Superseded by ADR-0003"
expect "h03 rule H2 legit: accepted to superseded, with superseded_by, passes" 0 "$d" "readme-sections: OK"
d="$(fixture h04)"
adr "$d" 0001 one superseded "Superseded by ADR-0003"
row_status "$d" 0001-one.md "Superseded by ADR-0003"
commit "$d" superseded
adr "$d" 0001 one deprecated Deprecated
row_status "$d" 0001-one.md Deprecated
expect "h04 rule H2: superseded to deprecated blocks" nonzero "$d" \
  "$A1:4: ADR-0001 status moved back from 'superseded' in HEAD to 'deprecated' (rule H2)"
d="$(fixture h04b)"
sed -i 's/^status: proposed$/status: approved/' "$d/$F"
expect "h04b rule H2: a status that cannot be ranked blocks" nonzero "$d" \
  "$F:4: ADR-0002 status 'approved' cannot be ranked against 'proposed' in HEAD (rule H2)"
s_h3 h05
expect "h05 rule H3: a new ADR that is accepted blocks" nonzero "$D" \
  "docs/adr/0004-four.md:4: ADR-0004 is not in HEAD, so it is new, and its status is 'accepted': a new ADR starts proposed (rule H3)" \
  "FAILED - 1 violation(s)"
d="$(fixture h06)"
adr "$d" 0004 four proposed Proposed
printf '| [0004](0004-four.md) | Four | Proposed |\n' >>"$d/$R"
expect "h06 rule H3 legit: a new (untracked) proposed ADR is seen and passes" 0 "$d" \
  "readme-sections: OK" "history: 1 changed path(s)"
s_h1 h07
expect "h07 rule H1: deleting an ADR blocks" nonzero "$D" \
  "docs/adr/0003-three.md: ADR-0003 is in HEAD but is deleted or renamed here (rule H1)" \
  "FAILED - 1 violation(s)"
d="$(fixture h08)"
mv "$d/$F" "$d/docs/adr/0002-deux.md"
sed -i 's/(0002-two.md)/(0002-deux.md)/' "$d/$R"
expect "h08 rule H1: renaming an ADR blocks" nonzero "$d" \
  "$F: ADR-0002 is in HEAD but is deleted or renamed here (rule H1)"
d="$(fixture h09)"
printf '\n## Corrections\n\n**2026-11-12, Session 1.40a.** Fix.\n' >>"$d/$A1"
expect "h09 rule H4 legit: an appended, dated '## Corrections' section passes" 0 "$d" \
  "readme-sections: OK" "history: 1 changed path(s)"
d="$(fixture h10)"
fm_add "$d/$A1" 'notes: >\n  First note line,\n\n  second paragraph.'
expect "h10 rule H4 legit: adding a notes: key with continuation lines passes" 0 "$d" "readme-sections: OK"
commit "$d" notes
sed -i '/^notes: >$/,/^  second paragraph\.$/d' "$d/$A1"
sed -i 's/^status: "accepted".*$/status: deprecated/' "$d/docs/adr/0003-three.md"
sed -i 's/^- \*\*Status:\*\* Accepted$/- **Status:** Deprecated/' "$d/docs/adr/0003-three.md"
row_status "$d" 0003-three.md Deprecated
expect "h10b rule H4 legit: removing that notes: key, and rewriting a status line, pass" 0 "$d" \
  "readme-sections: OK" "history: 2 changed path(s)"
s_h4 h11
expect "h11 rule H4: editing an accepted ADR's body blocks" nonzero "$D" \
  "$A1:18: ADR-0001 is frozen ('accepted' in HEAD): line 18 differs from HEAD (rule H4)" \
  "FAILED - 1 violation(s)"
s_h4 h12
gitf "$D" add -A
gitf "$D" show "HEAD:$A1" >"$D/$A1"
expect "h12 rule H4: a staged-only body edit (the worktree put back) blocks" nonzero "$D" \
  "$A1:18 (staged): ADR-0001 is frozen ('accepted' in HEAD)" "!$A1:18: ADR-0001"
d="$(fixture h13)"
sed -i 's/^Fixture\.$/Fixture, edited./' "$d/$F"
expect "h13 rule H4 legit: a proposed ADR's body may change" 0 "$d" "readme-sections: OK"
d="$(fixture h14)"
printf '\n## Later\n\nx\n' >>"$d/$A1"
expect "h14 rule H4: an appended H2 that is not Corrections blocks" nonzero "$d" \
  "$A1:20: ADR-0001 is frozen ('accepted' in HEAD): line 20 is appended outside a '## Corrections' section (rule H4)"
d="$(fixture h15)"
printf '\n## Corrections\n\n**2026-11-12, Session 1.40a.** Fix.\n\n## Later\n\nx\n' >>"$d/$A1"
expect "h15 rule H4: an H2 after an appended Corrections section blocks" nonzero "$d" \
  "$A1:24: ADR-0001 is frozen ('accepted' in HEAD): line 24 appends an H2, 'Later'"
d="$(fixture h16)"
printf '\n## Corrections\n\n**2026-11-12, Session 1.40a.** Fix.\n\nLater\n===\n' >>"$d/$A1"
expect "h16 rule H4: a Setext H1 after an appended Corrections section blocks" nonzero "$d" \
  "$A1:25: ADR-0001 is frozen ('accepted' in HEAD): line 25 appends an H1, 'Later'"
d="$(fixture h17)"
truncate -s -1 "$d/$A1"
expect "h17 rule H4: removing an accepted ADR's last newline blocks" nonzero "$d" \
  "$A1:18: ADR-0001 is frozen ('accepted' in HEAD): line 18 differs from HEAD (rule H4)"
s_h5 h18
expect "h18 rule H5: an undated Corrections entry blocks" nonzero "$D" \
  "$A1:22: ADR-0001: the appended Corrections text on line 22 does not open with a dated entry" \
  "FAILED - 1 violation(s)"
d="$(fixture h19)"
printf '\n## Corrections\n\n**2026-13-45, Session 1.40a.** Fix.\n' >>"$d/$A1"
expect "h19 rule H5: an entry with no real date (2026-13-45) blocks" nonzero "$d" \
  "$A1:22: ADR-0001: the appended Corrections text on line 22 does not open with a dated entry"
d="$(fixture h20)"
printf '\n## Corrections\n' >>"$d/$A1"
expect "h20 rule H5: a Corrections heading with no entry blocks" nonzero "$d" \
  "$A1:20: ADR-0001: the appended Corrections text on line 20 does not open with a dated entry"
d="$(fixture h21)"
printf '\n## Corrections\n\n**2026-11-10, Session 1.39.** First.\n' >>"$d/$A1"
commit "$d" corrections
printf '\n**2026-11-12, Session 1.40a.** Second.\n' >>"$d/$A1"
expect "h21 rules H4+H5 legit: a dated entry appended to HEAD's Corrections section passes" 0 "$d" \
  "readme-sections: OK"
gitf "$d" show "HEAD:$A1" >"$d/$A1"
printf '\nAn undated afterthought.\n' >>"$d/$A1"
expect "h21b rule H5: an undated paragraph appended to HEAD's Corrections section blocks" nonzero "$d" \
  "$A1:24: ADR-0001: the appended Corrections text on line 24 does not open with a dated entry"
d="$(fixture h22)"
printf '{"v":2,"x":"two"}\n' >>"$d/ledger/r.jsonl"
printf 'line 2\n' >>"$d/ledger/r.md"
expect "h22 rule H6 legit: appending ledger lines passes" 0 "$d" \
  "readme-sections: OK" "history: 2 changed path(s)"
s_h6 h23
expect "h23 rule H6: rewriting a ledger line blocks" nonzero "$D" \
  "ledger/r.jsonl:1: not an append: HEAD's bytes are not a prefix of this file" "FAILED - 1 violation(s)"
d="$(fixture h24)"
: >"$d/ledger/r.md"
expect "h24 rule H6: truncating a ledger file blocks" nonzero "$d" "ledger/r.md:1: not an append"
d="$(fixture h25)"
rm "$d/ledger/r.md"
expect "h25 rule H6: deleting a ledger file blocks" nonzero "$d" \
  "ledger/r.md: a ledger file in HEAD is deleted here: the ledger is append-only (rule H6)"
i=0
for pair in 'not json|Expecting value' '[1]|a JSON array, not an object' \
  '{"v":NaN}|NaN is not JSON' '|Expecting value' '"s"|a JSON string, not an object'; do
  d="$(fixture "h26$i")"
  printf '%s\n' "${pair%%|*}" >>"$d/ledger/r.jsonl"
  expect "h26.$i rule H6: appending '${pair%%|*}' to a .jsonl ledger blocks" nonzero "$d" \
    "ledger/r.jsonl:2: an appended line is not one JSON object: ${pair#*|}"
  i=$((i + 1))
done
d="$(fixture h27)"
printf '{"v":2}' >>"$d/ledger/r.jsonl"
expect "h27 rule H6: a last ledger line with no newline blocks" nonzero "$d" \
  "ledger/r.jsonl:2: the last line has no newline"
d="$(fixture h28)"
printf '# Rewritten\n' >"$d/ledger/README.md"
expect "h28 rule H6 legit: rewriting ledger/README.md passes, as no protected path" 0 "$d" \
  "readme-sections: OK" "history: 0 changed path(s)"
d="$(fixture h29)"
printf '{"a":1}\n[2]\n' >"$d/ledger/new.jsonl"
expect "h29 rule H6: a new ledger file's lines are checked too" nonzero "$d" \
  "ledger/new.jsonl:2: an appended line is not one JSON object: a JSON array"
printf '{"a":1}\n{"b":2}\n' >"$d/ledger/new.jsonl"
expect "h29b rule H6 legit: a new, well-formed ledger file is seen and passes" 0 "$d" \
  "readme-sections: OK" "history: 1 changed path(s)"
s_h6 h30
gitf "$D" add -A
gitf "$D" show HEAD:ledger/r.jsonl >"$D/ledger/r.jsonl"
expect "h30 rule H6: a staged-only ledger rewrite blocks" nonzero "$D" \
  "ledger/r.jsonl:1 (staged): not an append" "!ledger/r.jsonl:1: not"
d="$(fixture h31)"
rm -rf "$d/.git"
export GIT_CEILING_DIRECTORIES="$TMP"
expect "h31 fail-closed: outside a git worktree the stage fails" nonzero "$d" \
  "readme-sections: FAIL - history: not inside a git worktree - rules H1-H6 compare with git history, so the check fails closed"
unset GIT_CEILING_DIRECTORIES
d="$(fixture h32)"
rm -rf "$d/.git"
gitf "$d" init -q >/dev/null 2>&1
expect "h32 legit: before the first commit there is nothing to compare, so it passes" 0 "$d" \
  "history: no commit yet, so nothing to compare"
d="$(fixture h33)"
OUT="$(cd "$d/docs" && ../.venv/bin/python -I -B ../tools/prism/readme-sections-check.py 2>&1)"
RC=$?
outcome "h33 fail-closed: run from a subdirectory, the history check refuses" nonzero \
  "readme-sections: FAIL - history: run from the repository root ("
# The runner's bookkeeping commit (ADR-0030): a new .jsonl, an appended line and one ADR
# flipped in its front matter, body Status line and index row, all in one change.
bookkeeping_change() {
  D="$(fixture "$1")" &&
    printf '{"v":1,"session":"s1","outcome":"accepted"}\n' >"$D/ledger/n.jsonl" &&
    printf '{"v":1,"session":"s2"}\n' >>"$D/ledger/r.jsonl" &&
    adr "$D" 0002 two accepted Accepted &&
    row_status "$D" 0002-two.md Accepted
}
bookkeeping_change h34
expect "h34 legit: a bookkeeping-shaped change (new .jsonl, an append, a three-place flip) passes" 0 "$D" \
  "readme-sections: OK" "history: 3 changed path(s) against HEAD keep H1-H6"
bookkeeping_change h35
row_status "$D" 0002-two.md Proposed
expect "h35 and one that flips only two of the three places blocks, naming the signed accept" nonzero "$D" \
  "ADR-0002 status disagrees" "through a signed accept's bookkeeping commit (ADR-0030)"
group_end h

# --- hs: sabotage: disable each rule's one line, and its blocking scenario passes ---
# sabotage <case> <scenario> <exact line> <replacement> [history]: the line must occur
# exactly once in the fixture's checker; with it replaced, the scenario must pass, so the
# rule's case blocks because of that line. [history] runs the CI check on BEF..AFT.
sabotage() {
  local name="$1" scenario="$2" from="$3" to="$4" mode="${5:-}" file n
  "$scenario" "$name"
  file="$D/tools/prism/readme-sections-check.py"
  n="$(grep -cxF -- "$from" "$file")"
  if [ "$n" != 1 ]; then
    fail "$name: the sabotage line occurs $n time(s), not once: $from"
    return
  fi
  "$PY" -I -c 'import sys
p, a, b = sys.argv[1:]
s = open(p, encoding="utf-8").read()
open(p, "w", encoding="utf-8").write(s.replace(a + "\n", b + "\n", 1))' "$file" "$from" "$to"
  if [ "$mode" = history ]; then
    hist_run "$D" "$BEF" "$AFT"
    outcome "$name" 0 "readme-sections: OK - history"
  else
    stage "$D"
    outcome "$name" 0 "readme-sections: OK"
  fi
}
sabotage "hs1 sabotage H1: with the deleted-ADR report emptied, h07's scenario passes" s_h1 \
  '    if new is None:' $'    if new is None:\n        return []\n    if False:'
sabotage "hs2 sabotage H2: with the moved-back test off, h02's scenario passes" s_h2 \
  '        elif new_rank < old_rank:' '        elif False:'
sabotage "hs3 sabotage H3: with the new-is-proposed test off, h05's scenario passes" s_h3 \
  '        if new_status != "proposed":' '        if False:'
sabotage "hs4 sabotage H4: with the frozen-text test off, h11's scenario passes" s_h4 \
  '    if mismatch is not None:' '    if False:'
sabotage "hs5 sabotage H5: with the dated-entry test off, h18's scenario passes" s_h5 \
  '    if dated is None or not real_date(dated.group(1)):' '    if False:'
sabotage "hs6 sabotage H6: with the prefix test off, h23's scenario passes" s_h6 \
  '    if before is not None and not after.startswith(before):' '    if False:'
group_end hs

# --- r: the CI check, readme-sections-check.py history <before> <after> -----------
# Each case runs it as the workflow does, on a range of fixture commits.
d="$(fixture r01)"
b="$(rev "$d")"
adr "$d" 0002 two accepted Accepted
row_status "$d" 0002-two.md Accepted
commit "$d" accept
printf '{"v":2}\n' >>"$d/ledger/r.jsonl"
commit "$d" ledger
printf '\n## Corrections\n\n**2026-11-12, Session 1.40a.** Fix.\n' >>"$d/$A1"
commit "$d" correction
a="$(rev "$d")"
hexpect "r01 history: a good range of three commits passes" 0 "$d" "$b" "$a" \
  "readme-sections: OK - history ${b:0:12}..${a:0:12}: 3 commit(s), each checked against every parent, keep H1-H6"
R01="$d" R01B="$b" R01A="$a"
d="$(fixture r02)"
b="$(rev "$d")"
printf '{"v":2}\n' >>"$d/ledger/r.jsonl"
commit "$d" ledger
sed -i 's/^Fixture\.$/Fixture, edited./' "$d/$A1"
commit "$d" bad
bad="$(rev "$d")"
p="$(rev "$d" HEAD~1)"
printf '{"v":3}\n' >>"$d/ledger/r.jsonl"
commit "$d" ledger-again
a="$(rev "$d")"
hexpect "r02 history: a bad commit inside a range fails, naming it and its parent" nonzero "$d" "$b" "$a" \
  "$A1:18 (commit ${bad:0:12}, against parent ${p:0:12}): ADR-0001 is frozen ('accepted' in parent ${p:0:12})" \
  "FAILED - 1 violation(s) in the history ${b:0:12}..${a:0:12}"
R02="$d" R02B="$b" R02A="$a" R02X="$bad" R02P="$p"
d="$(fixture r03)"
b="$(rev "$d")"
sed -i 's/^Fixture\.$/Fixture, edited./' "$d/$A1"
commit "$d" bad
bad="$(rev "$d")"
gitf "$d" show "$b:$A1" >"$d/$A1"
commit "$d" revert
a="$(rev "$d")"
[ -z "$(gitf "$d" diff --name-only "$b" "$a")" ]
check "r03a non-vacuous: the next range's net change is empty" $?
hexpect "r03b history: a bad commit fails even when a later commit reverts it" nonzero "$d" "$b" "$a" \
  "$A1:18 (commit ${bad:0:12}, against parent ${b:0:12})"
Z=0000000000000000000000000000000000000000
# A new branch (ADR-0057): before is all zeroes, so every commit after holds is walked,
# and the history's one root commit is checked on its own. r01's base is that root.
[ -z "$(gitf "$R01" rev-list --parents -n 1 "$R01B" | cut -s -d' ' -f2)" ] &&
  [ "$(gitf "$R01" rev-list --count "$R01A")" = 4 ]
check "r04a non-vacuous: r01's base is a root commit, and its branch holds 4 commits" $?
hexpect "r04 history: a new branch (before is all zeroes) walks every commit after holds, its one root on its own" 0 "$R01" "$Z" "$R01A" \
  "readme-sections: OK - history 000000000000..${R01A:0:12}: 4 commit(s), each checked against every parent, keep H1-H6; the new branch's root commit ${R01B:0:12} has no parent, so it is checked on its own: the tree rules and rule H6 (ADR-0057)"
hexpect "r04b history: a new repository's first push, one root commit, passes" 0 "$R01" "$Z" "$R01B" \
  "readme-sections: OK - history 000000000000..${R01B:0:12}: 1 commit(s)" \
  "the new branch's root commit ${R01B:0:12} has no parent"
hexpect "r04c history: a new branch still judges each later commit against its parent" nonzero "$R02" "$Z" "$R02A" \
  "$A1:18 (commit ${R02X:0:12}, against parent ${R02P:0:12}): ADR-0001 is frozen" \
  "FAILED - 1 violation(s) in the history 000000000000..${R02A:0:12}"
s_badroot() { # a new branch whose one root commit breaks a tree rule: its Index row
  # says ADR-0001 is Proposed, and the ADR says Accepted
  D="$(fixture "$1")"
  row_status "$D" 0001-one.md Proposed
  gitf "$D" add -A >/dev/null 2>&1
  BEF="$Z"
  AFT="$(gitf "$D" commit-tree "$(gitf "$D" write-tree)" -m bad-root)"
}
s_badroot r04d
hexpect "r04d history: a new branch whose root commit breaks a tree rule fails, naming the root" nonzero "$D" "$BEF" "$AFT" \
  "(root commit ${AFT:0:12}): ADR-0001 status disagrees" "FAILED - 1 violation(s)"
s_badledger() { # a new branch whose one root commit's ledger holds a line that is no
  # JSON object
  D="$(fixture "$1")"
  printf 'not json\n' >>"$D/ledger/r.jsonl"
  gitf "$D" add -A >/dev/null 2>&1
  BEF="$Z"
  AFT="$(gitf "$D" commit-tree "$(gitf "$D" write-tree)" -m bad-ledger-root)"
}
s_badledger r04e
hexpect "r04e history: a new branch whose root commit's ledger breaks rule H6 fails" nonzero "$D" "$BEF" "$AFT" \
  "ledger/r.jsonl:2 (root commit ${AFT:0:12}): an appended line is not one JSON object" \
  "FAILED - 1 violation(s)"
hexpect "r05 history: a deleted branch (after is all zeroes) fails" nonzero "$R01" "$R01B" "$Z" \
  "readme-sections: FAIL - history: after is the all-zeroes id: the push deleted the branch"
s_force() { # BEF is a pushed tip, AFT the amended commit that replaced it
  D="$(fixture "$1")"
  printf '{"v":2}\n' >>"$D/ledger/r.jsonl"
  commit "$D" pushed
  BEF="$(rev "$D")"
  gitf "$D" commit -q --amend -m rewritten >/dev/null 2>&1
  AFT="$(rev "$D")"
}
s_force r06
R06="$D" R06B="$BEF" R06A="$AFT"
hexpect "r06 history: a force-push (before is no ancestor of after) fails" nonzero "$D" "$BEF" "$AFT" \
  "before ${BEF:0:12} is not an ancestor of after ${AFT:0:12}: a force-push rewrote history"
hexpect "r06b history: a before that is not a commit in the clone fails" nonzero "$R01" \
  1111111111111111111111111111111111111111 "$R01A" \
  "readme-sections: FAIL - history: before 111111111111 is not a commit in this clone"
s_root() { # an unrelated root whose tree is the branch root's plus a file outside the
  # protected paths, so the merge, which keeps the branch's tree, is no adoption (ADR-0047)
  local t extra
  D="$(fixture "$1")"
  BEF="$(rev "$D")"
  t="$(gitf "$D" rev-parse 'HEAD^{tree}')"
  extra="$(printf 'unrelated\n' | gitf "$D" hash-object -w --stdin)"
  ROOT2="$(gitf "$D" commit-tree "$( { gitf "$D" ls-tree "$t"; printf '100644 blob %s\tunrelated.txt\n' "$extra"; } | gitf "$D" mktree)" -m unrelated)"
  AFT="$(gitf "$D" commit-tree "$t" -p "$BEF" -p "$ROOT2" -m merge)"
}
s_root r07
[ "$(gitf "$D" rev-parse "$ROOT2^{tree}")" != "$(gitf "$D" rev-parse "$BEF^{tree}")" ] \
  && [ -z "$(gitf "$D" diff --name-only "$BEF" "$ROOT2" -- docs/adr ledger)" ]
check "r07a non-vacuous: the unrelated root's tree is not the branch root's, so the merge is no adoption, and no protected path differs" $?
hexpect "r07 history: a root commit in the range (an unrelated-history merge) fails" nonzero "$D" "$BEF" "$AFT" \
  "readme-sections: FAIL - commit ${ROOT2:0:12}: a root commit has no parent to check it against" \
  "FAILED - 1 violation(s)"
hexpect "r07b history: a new branch whose history holds a second root fails, naming each root" nonzero "$D" "$Z" "$AFT" \
  "readme-sections: FAIL - commit ${BEF:0:12}: a root commit has no parent to check it against" \
  "readme-sections: FAIL - commit ${ROOT2:0:12}: a root commit has no parent to check it against" \
  "FAILED - 2 violation(s)"
d="$(fixture r08)"
b="$(rev "$d")"
br="$(gitf "$d" symbolic-ref --short HEAD)"
gitf "$d" checkout -q -b side
printf '{"v":2}\n' >>"$d/ledger/r.jsonl"
commit "$d" side
gitf "$d" checkout -q "$br"
adr "$d" 0004 four proposed Proposed
printf '| [0004](0004-four.md) | Four | Proposed |\n' >>"$d/$R"
commit "$d" main
gitf "$d" merge -q --no-ff --no-edit side >/dev/null 2>&1
a="$(rev "$d")"
[ "$(gitf "$d" rev-list --merges --count "$b..$a")" = 1 ]
check "r08a non-vacuous: the next range holds one merge commit" $?
hexpect "r08b history: a merge commit legal against both parents passes" 0 "$d" "$b" "$a" "3 commit(s)"
s_merge() {
  D="$(fixture "$1")"
  BEF="$(rev "$D")"
  local br
  br="$(gitf "$D" symbolic-ref --short HEAD)"
  gitf "$D" checkout -q -b side
  printf '{"v":2}\n' >>"$D/ledger/r.jsonl"
  commit "$D" side
  SIDE="$(rev "$D")"
  gitf "$D" checkout -q "$br"
  printf '{"v":3}\n' >>"$D/ledger/r.jsonl"
  commit "$D" main
  MAIN="$(rev "$D")"
  gitf "$D" merge -q --no-ff --no-edit side >/dev/null 2>&1
  printf '{"v":1}\n{"v":3}\n{"v":2}\n' >"$D/ledger/r.jsonl"
  commit "$D" merge
  AFT="$(rev "$D")"
}
s_merge r09
hexpect "r09 history: a merge legal against its first parent but not its second fails" nonzero "$D" "$BEF" "$AFT" \
  "ledger/r.jsonl:2 (commit ${AFT:0:12}, against parent ${SIDE:0:12}): not an append" \
  "!against parent ${MAIN:0:12}): not" "FAILED - 1 violation(s)"
hexpect "r10 history: an empty range (before equals after) fails" nonzero "$R01" "$R01A" "$R01A" \
  "readme-sections: FAIL - history: before equals after: the push brought no commit to check"
hexpect "r11 history: an id that is not a full commit id fails, so no revision syntax is read" nonzero \
  "$R01" 'HEAD~3' "$R01A" "readme-sections: FAIL - history: before 'HEAD~3' is not a full lowercase commit id"
git clone -q --depth 1 "file://$R01" "$TMP/r12" >/dev/null 2>&1
hexpect "r12 history: a shallow clone fails" nonzero "$TMP/r12" "$R01B" "$R01A" \
  "readme-sections: FAIL - history: the clone is shallow"
OUT="$(cd "$R01" && .venv/bin/python -I -B tools/prism/readme-sections-check.py history "$R01A" 2>&1)"
RC=$?
[ "$RC" -eq 2 ] && grep -qF 'usage: readme-sections-check.py [history <before> <after>]' <<<"$OUT"
check "r13 history: a missing argument is a usage error (exit 2)" $?
sabotage "r14s sabotage: with every parent but the first skipped, r09's merge passes" s_merge \
  '        out.append((parent, judged))' '        out.append((parent, judged if i == 0 else []))' history
sabotage "r15s sabotage: with the root-commit test off, r07's range passes" s_root \
  '    if not parents:' '    if False:' history
sabotage "r16s sabotage: with the ancestry test answering yes, r06's force-push passes" s_force \
  '    ancestor = git("merge-base", "--is-ancestor", before, after)' \
  '    ancestor = git("rev-parse", "HEAD")' history
sabotage "r17s sabotage: with the root's tree rules off, r04d's bad root passes" s_badroot \
  '    found = [v for rule in RULES for v in rule(tree_in(commit))]' \
  '    found: list[Violation] = []' history
sabotage "r18s sabotage: with the root's rule H6 off, r04e's bad ledger line passes" s_badledger \
  '        out.extend(check_ledger_history(path, None, blobs[oids[path]], side))' \
  '        pass' history
group_end r

# --- w: the workflow runs the CI check on every push to master --------------------
# The step is read from the real .github/workflows/verify.yml, then its own run line
# is run by bash -e, as Actions runs it, with BEFORE and AFTER set as its env: maps them.
WF_CMD="$("$PY" -I - "$WORKFLOW" <<'PYEOF'
import re
import sys

text = open(sys.argv[1], encoding="utf-8").read()
on, _, jobs = text.partition("\njobs:\n")
steps = re.split(r"(?m)^      - ", jobs.split("\n    steps:\n", 1)[1])[1:]
names = [re.match(r"(?:name|uses): (.*)", s).group(1) for s in steps]
mine = [s for s in steps if s.startswith("name: readme-sections history")]
want = [
    "if: github.event_name == 'push'",
    "env:",
    "BEFORE: ${{ github.event.before }}",
    "AFTER: ${{ github.event.after }}",
    'run: .venv/bin/python -I -B tools/prism/readme-sections-check.py history "$BEFORE" "$AFTER"',
]
ok = len(mine) == 1 and "branches: [master]" in on
if ok:
    lines = [line.strip() for line in mine[0].split("\n")]
    runs = [line for line in lines if line.startswith("run:")]
    ok = all(w in lines for w in want) and len(runs) == 1 and "${{" not in runs[0]
    dev = names.index("Install the locked dev tools (make dev)")
    ok = ok and dev < steps.index(mine[0]) and "fetch-depth: 0" in steps[0]
if not ok:
    sys.exit(1)
print(runs[0][len("run: "):])
PYEOF
)"
check "w1 the workflow has one history step: push only, ids through env:, no \${{ in run:, after make dev" $?
OUT="$(cd "$R01" && BEFORE="$R01B" AFTER="$R01A" bash --noprofile --norc -eo pipefail -c "$WF_CMD" 2>&1)"
RC=$?
outcome "w2 the workflow's own run line passes a good range" 0 "readme-sections: OK - history"
OUT="$(cd "$R02" && BEFORE="$R02B" AFTER="$R02A" bash --noprofile --norc -eo pipefail -c "$WF_CMD" 2>&1)"
RC=$?
outcome "w3 the workflow's own run line fails a range with a bad commit" nonzero "(rule H4)"
# ADR-0057: make secrets-history and make verify run whatever the history step found,
# once make dev has succeeded, so a red history step never hides them.
"$PY" -I - "$WORKFLOW" <<'PYEOF'
import re
import sys

text = open(sys.argv[1], encoding="utf-8").read()
steps = re.split(r"(?m)^      - ", text.partition("\njobs:\n")[2].split("\n    steps:\n", 1)[1])[1:]
heads = [step.split("\n", 1)[0] for step in steps]


def lines(head):
    if heads.count(head) != 1:
        sys.exit(1)
    body = steps[heads.index(head)].split("\n")
    return [line.strip() for line in body if not line.strip().startswith("#")]


guard = "if: ${{ !cancelled() && steps.dev.outcome == 'success' }}"
history = [h for h in heads if h.startswith("name: readme-sections history")]
ok = len(history) == 1 and "id: dev" in lines("name: Install the locked dev tools (make dev)")
ok = ok and not any("continue-on-error" in line for line in lines(history[0]))
for head in ("name: make secrets-history (every commit on every ref)", "name: make verify"):
    got = lines(head)
    ok = ok and guard in got and not any("continue-on-error" in line for line in got)
    ok = ok and heads.index(head) > heads.index(history[0])
sys.exit(0 if ok else 1)
PYEOF
check "w4 the workflow runs make secrets-history and make verify after the history step whatever it found, once make dev succeeded" $?
OUT="$(cd "$R01" && BEFORE="$Z" AFTER="$R01B" bash --noprofile --norc -eo pipefail -c "$WF_CMD" 2>&1)"
RC=$?
outcome "w5 the workflow's own run line passes a new repository's first push of one root commit" 0 \
  "readme-sections: OK - history 000000000000..${R01B:0:12}: 1 commit(s)" \
  "the new branch's root commit ${R01B:0:12} has no parent"
OUT="$(cd "$R06" && BEFORE="$R06B" AFTER="$R06A" bash --noprofile --norc -eo pipefail -c "$WF_CMD" 2>&1)"
RC=$?
outcome "w6 the workflow's own run line still fails a later force-push" nonzero \
  "before ${R06B:0:12} is not an ancestor of after ${R06A:0:12}: a force-push rewrote history"
group_end w

# --- ns: a copy's own ADR namespace and its one declared migration (ADR-0046) -------
# project <dir> <repo> [adr_namespace] [adr_migrated]: the fixture's
# tools/prism/project.toml; inherited_names is Template, so any other repo is a copy
project() {
  printf 'repo = "%s"\ninherited_names = "Template"\nadr_namespace = "%s"\nadr_migrated = "%s"\n' \
    "$2" "${3:-}" "${4:-}" >"$1/tools/prism/project.toml"
}
# nsadr <dir> <id> <slug> <status> <body Status>: an ADR in a namespace, with its row
nsadr() {
  adr "$1" "$2" "$3" "$4" "$5"
  printf '| [%s](%s-%s.md) | %s | %s |\n' "$2" "$2" "$3" "$3" "$5" >>"$1/$R"
}
d="$(fixture ns01)"
project "$d" Copy cp
nsadr "$d" cp-0001 own proposed Proposed
sed -i 's/^status: accepted$/status: superseded\nsuperseded_by: "cp-0001"/; s/^- \*\*Status:\*\* Accepted$/- **Status:** Superseded by ADR-cp-0001/' "$d/$A1"
row_status "$d" 0001-one.md "Superseded by ADR-cp-0001"
expect "ns01 a copy's own <ns>-NNNN ADR, superseding ADR-0001, passes in the tree and against HEAD" 0 "$d" \
  "readme-sections: OK - 2 module README(s) clean; 4 ADR(s) 0001-0003, cp-0001-0001" "history: 2 changed path(s)"
d="$(fixture ns02)"
nsadr "$d" cp-0001 own proposed Proposed
nsadr "$d" xy-0001 other proposed Proposed
expect "ns02 rule N3: two namespaces in one tree block" nonzero "$d" \
  "docs/adr/: ADR files use 2 namespaces (cp, xy)" "FAILED - 1 violation(s)"
d="$(fixture ns03)"
nsadr "$d" cp-0001 own proposed Proposed
nsadr "$d" cp-0003 third proposed Proposed
expect "ns03 rule N1: a gap within a namespace blocks, and the bare run is checked on its own" nonzero "$d" \
  "docs/adr/: ADR numbering in the namespace cp has a gap: cp-0002 missing (files run up to cp-0003)" \
  "FAILED - 1 violation(s)"
d="$(fixture ns04)"
nsadr "$d" cp-0001 own proposed Proposed
sed -i 's/^id: "cp-0001"$/id: "0001"/' "$d/docs/adr/cp-0001-own.md"
expect "ns04 rule N2: a namespaced file's id must be its <ns>-NNNN" nonzero "$d" \
  "docs/adr/cp-0001-own.md:2: front-matter id '0001' does not match the file's number cp-0001"
d="$(fixture ns05)"
nsadr "$d" cp-0001 own proposed Proposed
commit "$d" own
adr "$d" 0004 four proposed Proposed
printf '| [0004](0004-four.md) | Four | Proposed |\n' >>"$d/$R"
expect "ns05 rule H3: where the tree has its own ADRs in a namespace, a new bare ADR blocks" nonzero "$d" \
  "docs/adr/0004-four.md: ADR-0004 is new, and this copy's own ADRs are in the namespace cp" \
  "(rule H3, ADR-0046)" "FAILED - 1 violation(s)"
d="$(fixture ns06)"
digits="$(printf 'cp-\xd9\xa0\xd9\xa0\xd9\xa0\xd9\xa1-own.md')"
adr "$d" 0004 four proposed Proposed
mv "$d/docs/adr/0004-four.md" "$d/docs/adr/$digits"
printf '| [%s](%s) | Own | Proposed |\n' "${digits%%-own.md}" "$digits" >>"$d/$R"
expect "ns06 a file name or Index link with another script's digits is no ADR id: rules A1 and I1 block" nonzero "$d" \
  "docs/adr/$digits: not an ADR file name" "malformed Index row"

# old_copy <name>: a copy made before ADR-0046. The template's 0001-0005 (0003 cites
# ForgeKit's ADR-0006, another project's), the copy's own 0006 (accepted, superseding
# 0001) and 0007 (proposed, citing 0006), committed; prints its path.
old_copy() {
  local t
  t="$(fixture "$1")"
  project "$t" Copy
  adr "$t" 0001 one superseded "Superseded by ADR-0006"
  sed -i '/^status:/a superseded_by: "0006"' "$t/$A1"
  row_status "$t" 0001-one.md "Superseded by ADR-0006"
  printf '\nForgeKit'"'"'s ADR-0006 is cited here, another project'"'"'s.\n' >>"$t/docs/adr/0003-three.md"
  adr "$t" 0004 four accepted Accepted
  adr "$t" 0005 five proposed Proposed
  adr "$t" 0006 six accepted Accepted
  fm_add "$t/docs/adr/0006-six.md" 'supersedes: ["0001"]'
  printf '\nSee [ADR-0007](0007-seven.md) and ADR-0001.\nForgeKit'"'"'s ADR-0006 is another project'"'"'s.\n' >>"$t/docs/adr/0006-six.md"
  adr "$t" 0007 seven proposed Proposed
  printf '\nBuilds on ADR-0006.\n' >>"$t/docs/adr/0007-seven.md"
  printf '| [0004](0004-four.md) | Four | Accepted |\n| [0005](0005-five.md) | Five | Proposed |\n| [0006](0006-six.md) | Six | Accepted |\n| [0007](0007-seven.md) | Seven | Proposed |\n' >>"$t/$R"
  commit "$t" old-way
  printf '%s' "$t"
}
# migrate <dir>: the migration of 0006 and 0007 to cp-0001 and cp-0002, made by hand
# with sed, so it proves renumbered() and not itself: the moved files' ids, ADR-NNNN
# tokens and link; ADR-0001's superseded_by and Status line; the Index; adr_migrated.
migrate() {
  local m=docs/adr
  sed 's/^id: "0006"$/id: "cp-0001"/; s/ADR-0006/ADR-cp-0001/g; s/ADR-0007/ADR-cp-0002/g; s/(0007-seven\.md)/(cp-0002-seven.md)/' \
    "$1/$m/0006-six.md" >"$1/$m/cp-0001-six.md"
  sed 's/^id: "0007"$/id: "cp-0002"/; s/ADR-0006/ADR-cp-0001/g; s/ADR-0007/ADR-cp-0002/g' \
    "$1/$m/0007-seven.md" >"$1/$m/cp-0002-seven.md"
  rm "$1/$m/0006-six.md" "$1/$m/0007-seven.md"
  sed -i 's/^superseded_by: "0006"$/superseded_by: "cp-0001"/; s/^\(- \*\*Status:\*\* Superseded by ADR-\)0006$/\1cp-0001/' "$1/$A1"
  sed -i 's/^| \[0006\](0006-six\.md) |/| [cp-0001](cp-0001-six.md) |/; s/^| \[0007\](0007-seven\.md) |/| [cp-0002](cp-0002-seven.md) |/; s/| Superseded by ADR-0006 |$/| Superseded by ADR-cp-0001 |/' "$1/$R"
  project "$1" Copy cp "0006:cp-0001 0007:cp-0002"
}
d="$(old_copy ns07)"
b="$(rev "$d")"
cp "$d/docs/adr/0003-three.md" "$TMP/ns07-0003"
migrate "$d"
expect "ns07 the declared migration, unstaged, passes against HEAD" 0 "$d" \
  "readme-sections: OK - 2 module README(s) clean; 7 ADR(s) 0001-0005, cp-0001-0002"
gitf "$d" add -A
expect "ns07b ... and staged, as it is committed" 0 "$d" "readme-sections: OK"
commit "$d" migrate
a="$(rev "$d")"
cmp -s "$TMP/ns07-0003" "$d/docs/adr/0003-three.md" && [ "$(gitf "$d" diff --name-only "$b" "$a" -- docs/adr/0003-three.md)" = "" ]
check "ns07c the template's ADR-0003, which cites ForgeKit's ADR-0006, is byte for byte unchanged by the migration" $?
hexpect "ns07d ... and the CI check passes the migration's commit" 0 "$d" "$b" "$a" \
  "readme-sections: OK - history ${b:0:12}..${a:0:12}: 1 commit(s)"
NS07="$d" NS07A="$a"
d="$(old_copy ns08)"
b="$(rev "$d")"
migrate "$d"
sed -i "s/^ForgeKit's ADR-0006 is cited here/ForgeKit's ADR-cp-0001 is cited here/" "$d/docs/adr/0003-three.md"
expect "ns08 a migration that also rewrites a token in the template's ADR-0003 blocks" nonzero "$d" \
  "docs/adr/0003-three.md:20: ADR-0003 differs on line 20 from what the declared migration leaves there (rule H1, ADR-0046)" \
  "FAILED - 1 violation(s)"
commit "$d" migrate
hexpect "ns08b ... and so does the CI check" nonzero "$d" "$b" "$(rev "$d")" \
  "docs/adr/0003-three.md:20 (commit" "from what the declared migration leaves there"
d="$(old_copy ns09)"
migrate "$d"
sed -i 's/^# ADR-cp-0001: /# ADR-0006: /' "$d/docs/adr/cp-0001-six.md"
expect "ns09 a moved file that is not its old file renumbered blocks, naming the line" nonzero "$d" \
  "docs/adr/cp-0001-six.md:11: ADR-cp-0001, the move of docs/adr/0006-six.md, differs on line 11"
d="$(old_copy ns10)"
gitf "$d" mv docs/adr/0007-seven.md docs/adr/cp-0001-seven.md
sed -i 's/(0007-seven\.md)/(cp-0001-seven.md)/' "$d/$R"
project "$d" Copy cp
expect "ns10 an undeclared rename into the namespace blocks by rule H1" nonzero "$d" \
  "docs/adr/0007-seven.md: ADR-0007 is in HEAD but is deleted or renamed here (rule H1)"
d="$NS07"
sed -i 's/^adr_migrated = .*$/adr_migrated = "0005:cp-0003 0006:cp-0001 0007:cp-0002"/' "$d/tools/prism/project.toml"
mv "$d/docs/adr/0005-five.md" "$d/docs/adr/cp-0003-five.md"
sed -i 's/^id: "0005"$/id: "cp-0003"/; s/^# ADR-0005:/# ADR-cp-0003:/' "$d/docs/adr/cp-0003-five.md"
sed -i 's/^| \[0005\](0005-five\.md) |/| [cp-0003](cp-0003-five.md) |/' "$d/$R"
expect "ns11 a second migration, after the first is committed, blocks" nonzero "$d" \
  "tools/prism/project.toml: adr_migrated changed: it is set once" \
  "docs/adr/0005-five.md: ADR-0005 is in HEAD but is deleted or renamed here (rule H1)"
gitf "$d" checkout -q -- .
rm -f "$d/docs/adr/cp-0003-five.md"
project "$d" Copy cp
commit "$d" clear
mv "$d/docs/adr/0005-five.md" "$d/docs/adr/cp-0003-five.md"
project "$d" Copy cp "0005:cp-0003"
expect "ns11b ... and so does one after a commit that cleared adr_migrated, since the namespace has ADRs" nonzero "$d" \
  "the old side already has ADRs in the namespace cp: the migration runs once" \
  "docs/adr/0005-five.md: ADR-0005 is in HEAD but is deleted or renamed here (rule H1)"
d="$(old_copy ns12)"
b="$(rev "$d")"
migrate "$d"
sed -i 's/^repo = "Copy"$/repo = "Template"/' "$d/tools/prism/project.toml"
expect "ns12 the template, whose repo is one of inherited_names, cannot migrate" nonzero "$d" \
  "tools/prism/project.toml: adr_migrated is set, but repo is one of inherited_names, so this is the template" \
  "docs/adr/0006-six.md: ADR-0006 is in HEAD but is deleted or renamed here (rule H1)"
commit "$d" migrate
hexpect "ns12b ... and the CI check refuses it too" nonzero "$d" "$b" "$(rev "$d")" \
  "tools/prism/project.toml (commit" "only a copy migrates"
# A copy that merged the template's history before migrating: the template's own 0006,
# which cites ADR-0001 and its own number, sits beside the copy's 0006 (ADR-0046).
d="$(old_copy ns13)"
adr "$d" 0006 tsix accepted Accepted
printf '\nThe template'"'"'s ADR-0006, after ADR-0001.\n' >>"$d/docs/adr/0006-tsix.md"
printf '| [0006](0006-tsix.md) | Tsix | Accepted |\n' >>"$d/$R"
commit "$d" merged-the-template
b="$(rev "$d")"
cp "$d/docs/adr/0006-tsix.md" "$TMP/ns13-tsix"
migrate "$d"
expect "ns13 where a merge left the template's 0006 beside the copy's, moving only the copy's passes" 0 "$d" \
  "readme-sections: OK - 2 module README(s) clean; 8 ADR(s) 0001-0006, cp-0001-0002"
commit "$d" migrate
hexpect "ns13b ... and the CI check passes it" 0 "$d" "$b" "$(rev "$d")" "readme-sections: OK - history"
cmp -s "$TMP/ns13-tsix" "$d/docs/adr/0006-tsix.md"
check "ns13c ... and the template's 0006, which names ADR-0006, is byte for byte as it was" $?
d="$(old_copy ns14)"
adr "$d" 0006 tsix accepted Accepted
printf '| [0006](0006-tsix.md) | Tsix | Accepted |\n' >>"$d/$R"
commit "$d" merged-the-template
migrate "$d"
sed -i 's/^# ADR-0006: Fixture tsix$/# ADR-cp-0001: Fixture tsix/' "$d/docs/adr/0006-tsix.md"
expect "ns14 a migration that also renumbers the template's own 0006 blocks: only the file that moved is renumbered" nonzero "$d" \
  "docs/adr/0006-tsix.md:10: ADR-0006 differs on line 10 from what the declared migration leaves there (rule H1, ADR-0046)"
# A citation in a moved ADR may name another's ADR of that number: the copy's 0006
# cites ForgeKit's ADR-0006 on line 22. migrate renumbered it; the human sets it back.
d="$(old_copy ns15)"
b="$(rev "$d")"
migrate "$d"
sed -i "s/^ForgeKit's ADR-cp-0001 is another/ForgeKit's ADR-0006 is another/" "$d/docs/adr/cp-0001-six.md"
grep -qxF "ForgeKit's ADR-0006 is another project's." "$d/docs/adr/cp-0001-six.md" && grep -qxF '# ADR-cp-0001: Fixture six' "$d/docs/adr/cp-0001-six.md"
check "ns15a non-vacuous: the moved 0006 keeps ForgeKit's ADR-0006 and its own heading is renumbered" $?
expect "ns15 a moved ADR's citation kept as ADR-<old>, naming another project's ADR, passes" 0 "$d" "readme-sections: OK"
commit "$d" migrate
hexpect "ns15b ... and the CI check passes it" 0 "$d" "$b" "$(rev "$d")" "readme-sections: OK - history"
d="$(old_copy ns16)"
migrate "$d"
sed -i "s/^ForgeKit's ADR-cp-0001 is another/ForgeKit's ADR-0099 is another/" "$d/docs/adr/cp-0001-six.md"
expect "ns16 a moved ADR's citation set to a third number blocks: it is ADR-<old> or ADR-<new>, nothing else" nonzero "$d" \
  "docs/adr/cp-0001-six.md:22: ADR-cp-0001, the move of docs/adr/0006-six.md, differs on line 22"
# An ADR the migration must rewrite cannot be left as it was: with the template's 0006
# merged in, ADR-0001's superseded_by "0006" would still name a file that exists.
d="$(old_copy ns17)"
adr "$d" 0006 tsix accepted Accepted
printf '| [0006](0006-tsix.md) | Tsix | Accepted |\n' >>"$d/$R"
commit "$d" merged-the-template
b="$(rev "$d")"
migrate "$d"
gitf "$d" checkout -q HEAD -- "$A1"
expect "ns17 a migration that leaves ADR-0001's superseded_by on the moved number, unchanged, blocks" nonzero "$d" \
  "docs/adr/0001-one.md:5: ADR-0001 is unchanged, but the declared migration renumbers it on line 5 (rule H1, ADR-0046)"
commit "$d" migrate
hexpect "ns17b ... and so does the CI check" nonzero "$d" "$b" "$(rev "$d")" \
  "docs/adr/0001-one.md:5 (commit" "is unchanged, but the declared migration renumbers it"
d="$(old_copy ns18)"
b="$(rev "$d")"
migrate "$d"
sed -i 's/^| \[0004\](0004-four\.md) | Four |/| [0004](0004-four.md) | Fourth |/' "$d/$R"
expect "ns18 a migration that also edits another Index row blocks" nonzero "$d" \
  "docs/adr/README.md:" "differs on line" "from what the declared migration leaves there (rule H1, ADR-0046)"
commit "$d" migrate
hexpect "ns18b ... and so does the CI check" nonzero "$d" "$b" "$(rev "$d")" \
  "docs/adr/README.md:" "(commit" "from what the declared migration leaves there"
d="$(old_copy ns19)"
migrate "$d"
printf '# extra\n' >>"$d/tools/prism/project.toml"
expect "ns19 a migration that also edits tools/prism/project.toml beyond its two keys blocks" nonzero "$d" \
  "tools/prism/project.toml:5: differs on line 5 from what the declared migration leaves there (rule H1, ADR-0046)"
d="$(old_copy ns20)"
b="$(rev "$d")"
migrate "$d"
printf 'unrelated\n' >"$d/notes.txt"
gitf "$d" add -A
expect "ns20 a staged migration that also changes a path outside docs/adr/ and project.toml blocks" nonzero "$d" \
  "notes.txt (staged): changes in the declared migration's commit, which holds the migration alone (rule H1, ADR-0046)"
commit "$d" migrate
hexpect "ns20b ... and so does the CI check" nonzero "$d" "$b" "$(rev "$d")" \
  "notes.txt (commit" "changes in the declared migration's commit"
# A link names a file by its whole name, so a link to a moved file is renumbered in any ADR.
d="$(old_copy ns21)"
printf '\nSee [the module](0006-six.md).\n' >>"$d/$A1"
commit "$d" link
b="$(rev "$d")"
migrate "$d"
expect "ns21 a migration that leaves another ADR's link to a moved file as it was blocks" nonzero "$d" \
  "docs/adr/0001-one.md:" "ADR-0001 differs on line"
sed -i 's/(0006-six\.md)/(cp-0001-six.md)/' "$d/$A1"
expect "ns21b ... and with the link renumbered to the moved file's new name it passes" 0 "$d" "readme-sections: OK"
commit "$d" migrate
hexpect "ns21c ... and the CI check passes it" 0 "$d" "$b" "$(rev "$d")" "readme-sections: OK - history"
"$PY" -I -B - "$CHECKER" <<'EOF'
import importlib.util, sys
spec = importlib.util.spec_from_file_location("readme_sections_check", sys.argv[1])
module = importlib.util.module_from_spec(spec)
sys.modules[spec.name] = module
spec.loader.exec_module(module)
text = '---\nid: "0007"\nsupersedes:\n- "0006"\n- "0002"\ntitle: "x"\n---\n'
want = '---\nid: "cp-0002"\nsupersedes:\n- "cp-0001"\n- "0002"\ntitle: "x"\n---\n'
got = module.renumbered(text, {"0006": "cp-0001", "0007": "cp-0002"}, {}, True)
sys.exit(0 if got == want else 1)
EOF
check "ns22 renumbered(): a supersedes list's \"- \" items at column 0 are renumbered too" $?
group_end ns

# --- m: a copy made the old way takes the template's updates by git merge (ADR-0047) ---
# m_template <name>: a throwaway template; sets MT, MB, MN1, MN2. fixture()'s tree, then MB,
# the commit the copy is made from (ADR-0002 accepted, a ledger line, project.toml naming the
# template). Its first update, MN1, adds ADR-0004 and accepts it, with a ledger line. Its
# second, MN2, appends a dated correction to ADR-0003, a ledger line, and ADR-0005, proposed,
# whose Index row is the last, so the copy's rows, kept after ADR-0001's, never conflict.
m_template() {
  MT="$(fixture "$1")"
  project "$MT" Template
  adr "$MT" 0002 two accepted Accepted
  row_status "$MT" 0002-two.md Accepted
  printf '{"v":2}\n' >>"$MT/ledger/r.jsonl"
  commit "$MT" "the commit the copy is made from"
  MB="$(rev "$MT")"
  adr "$MT" 0004 four proposed Proposed
  printf '| [0004](0004-four.md) | Four | Proposed |\n' >>"$MT/$R"
  commit "$MT" "a new ADR"
  adr "$MT" 0004 four accepted Accepted
  row_status "$MT" 0004-four.md Accepted
  printf '{"v":3}\n' >>"$MT/ledger/r.jsonl"
  commit "$MT" "accepted"
  MN1="$(rev "$MT")"
  printf '\n## Corrections\n\n**2026-11-27, Session 1.52.** A template fix.\n' >>"$MT/docs/adr/0003-three.md"
  printf '{"v":4}\n' >>"$MT/ledger/r.jsonl"
  adr "$MT" 0005 five proposed Proposed
  printf '| [0005](0005-five.md) | Five | Proposed |\n' >>"$MT/$R"
  commit "$MT" "the second update"
  MN2="$(rev "$MT")"
}
# m_copy <name>: a copy made the old way from MB: one root commit holding MB's tree, then
# its own commit: repo Copy, its own ledger file, ADR-0001 superseded by its own 0004
# (accepted, in the template's range) and its own 0005 (proposed, citing 0004). Its remote
# template is fetched. Sets MC, MC0, MCH.
m_copy() {
  MC="$TMP/$1"
  mkdir -p "$MC"
  gitf "$MT" archive "$MB" | tar -x -C "$MC"
  gitf "$MC" init -q
  commit "$MC" "Initial commit"
  MC0="$(rev "$MC")"
  project "$MC" Copy
  printf '# Copy ledger\n' >"$MC/ledger/c.md"
  adr "$MC" 0001 one superseded "Superseded by ADR-0004"
  sed -i '/^status:/a superseded_by: "0004"' "$MC/$A1"
  row_status "$MC" 0001-one.md "Superseded by ADR-0004"
  adr "$MC" 0004 own accepted Accepted
  fm_add "$MC/docs/adr/0004-own.md" 'supersedes: ["0001"]'
  adr "$MC" 0005 mine proposed Proposed
  printf '\nBuilds on ADR-0004.\n' >>"$MC/docs/adr/0005-mine.md"
  printf '| [0004](0004-own.md) | Own | Accepted |\n| [0005](0005-mine.md) | Mine | Proposed |\n' >>"$MC/$R"
  commit "$MC" "the copy's own"
  MCH="$(rev "$MC")"
  gitf "$MC" remote add template "$MT"
  gitf "$MC" fetch -q template
}
m_adopt() { # step A, committed: sets MA
  gitf "$MC" merge -q -s ours --allow-unrelated-histories --no-edit "$MB" >/dev/null 2>&1
  MA="$(rev "$MC")"
}
# m_stepb: step B, not committed: merge MN1, resolve the Index as the human does (the
# template's rows, ADR-0001's as the copy has it, and the copy's own rows after it, moved),
# make the declared migration of 0004 and 0005 to cp-0001 and cp-0002 by hand with sed, so
# it proves renumbered() and not itself, and stage it all
m_stepb() { # m_stepb [commit]: MN1 unless another template commit with MN1's Index is given
  local m="$MC/docs/adr" at="${1:-$MN1}"
  gitf "$MC" merge -q --no-commit "$at" >/dev/null 2>&1
  gitf "$MC" show "$at:$R" | sed 's/^\(| \[0001\](0001-one\.md) | One | \)Accepted |$/\1Superseded by ADR-cp-0001 |\n| [cp-0001](cp-0001-own.md) | Own | Accepted |\n| [cp-0002](cp-0002-mine.md) | Mine | Proposed |/' >"$MC/$R"
  sed 's/^id: "0004"$/id: "cp-0001"/; s/^# ADR-0004: /# ADR-cp-0001: /' "$m/0004-own.md" >"$m/cp-0001-own.md"
  sed 's/^id: "0005"$/id: "cp-0002"/; s/^# ADR-0005: /# ADR-cp-0002: /; s/ADR-0004/ADR-cp-0001/g' "$m/0005-mine.md" >"$m/cp-0002-mine.md"
  rm "$m/0004-own.md" "$m/0005-mine.md"
  sed -i 's/^superseded_by: "0004"$/superseded_by: "cp-0001"/; s/^\(- \*\*Status:\*\* Superseded by ADR-\)0004$/\1cp-0001/' "$MC/$A1"
  project "$MC" Copy cp "0004:cp-0001 0005:cp-0002"
  gitf "$MC" add -A
}
m_template m01
m_copy m01c
[ "$(gitf "$MC" rev-parse "$MC0^{tree}")" = "$(gitf "$MC" rev-parse "$MB^{tree}")" ] \
  && ! gitf "$MC" merge-base "$MCH" "$MB" >/dev/null 2>&1 && [ "$(gitf "$MC" rev-list --count "$MCH")" = 2 ]
check "m00 non-vacuous: the copy's root commit holds the template commit's tree, and the two share no commit" $?
gitf "$MC" merge -q -s ours --allow-unrelated-histories --no-commit "$MB" >/dev/null 2>&1
expect "m01 step A, the adoption, passes the stage during the merge: it changes nothing, and the template's history is its base" 0 "$MC" \
  "readme-sections: OK" "the merge adopts the history of ${MB:0:12}, its base, which is not walked (ADR-0047)"
gitf "$MC" commit -q --no-edit
MA="$(rev "$MC")"
hexpect "m01b ... and the CI check passes the adoption's push, walking none of the template's history" 0 "$MC" "$MCH" "$MA" \
  "readme-sections: OK - history ${MCH:0:12}..${MA:0:12}: 1 commit(s)" "the history behind ${MB:0:12}, an adoption's base, is not walked"
m_stepb
[ -f "$MC/.git/MERGE_HEAD" ] && [ -z "$(gitf "$MC" ls-files -u)" ] && [ ! -e "$MC/docs/adr/0004-own.md" ] \
  && [ -f "$MC/docs/adr/0004-four.md" ] && [ -f "$MC/docs/adr/cp-0001-own.md" ] && [ -z "$(gitf "$MC" status --porcelain | grep -v '^[MADR] ')" ]
check "m02a non-vacuous: step B is a merge in progress, resolved and staged, the template's ADR-0004 beside the copy's own, moved to cp-0001" $?
expect "m02 step B, the template's first update merged with the declared migration, passes the stage against HEAD and MERGE_HEAD" 0 "$MC" \
  "readme-sections: OK - 2 module README(s) clean; 6 ADR(s) 0001-0004, cp-0001-0002" \
  "the merge of MERGE_HEAD ${MN1:0:12} keeps H1-H6 against HEAD and against MERGE_HEAD ${MN1:0:12}, and so do the 2 commit(s) HEAD..MERGE_HEAD"
gitf "$MC" commit -q --no-edit
MM1="$(rev "$MC")"
hexpect "m02b ... and the CI check passes steps A and B pushed together: both merges and the template's 2 commits since its base" 0 "$MC" "$MCH" "$MM1" \
  "readme-sections: OK - history ${MCH:0:12}..${MM1:0:12}: 4 commit(s)"
gitf "$MC" merge -q --no-commit "$MN2" >/dev/null 2>&1
rc=$?
[ "$rc" -eq 0 ] && [ -f "$MC/.git/MERGE_HEAD" ] && [ -z "$(gitf "$MC" ls-files -u)" ] && [ -z "$(gitf "$MC" diff --name-only)" ]
check "m03a non-vacuous: the second update merges with no conflict, and stops before its commit" $?
expect "m03 the second merge passes the stage against HEAD and MERGE_HEAD" 0 "$MC" \
  "the merge of MERGE_HEAD ${MN2:0:12} keeps H1-H6 against HEAD and against MERGE_HEAD ${MN2:0:12}, and so do the 1 commit(s) HEAD..MERGE_HEAD"
gitf "$MC" commit -q --no-edit
MM2="$(rev "$MC")"
hexpect "m03b ... and so does the CI check of its push" 0 "$MC" "$MM1" "$MM2" \
  "readme-sections: OK - history ${MM1:0:12}..${MM2:0:12}: 2 commit(s)"
blob() { gitf "$MC" rev-parse --verify --quiet "$1:$2"; }
ok=0
[ "$(gitf "$MC" rev-list --parents -n1 "$MA")" = "$MA $MCH $MB" ] || ok=1
[ "$(gitf "$MC" rev-list --parents -n1 "$MM1")" = "$MM1 $MA $MN1" ] || ok=1
[ "$(gitf "$MC" rev-list --parents -n1 "$MM2")" = "$MM2 $MM1 $MN2" ] || ok=1
[ "$(blob "$MM1" ledger/r.jsonl)" = "$(blob "$MN1" ledger/r.jsonl)" ] || ok=1
[ "$(blob "$MM2" ledger/r.jsonl)" = "$(blob "$MN2" ledger/r.jsonl)" ] || ok=1
[ "$(gitf "$MC" cat-file blob "$MM2:ledger/r.jsonl" | tail -1)" = '{"v":4}' ] || ok=1
[ "$(blob "$MM2" ledger/c.md)" = "$(blob "$MCH" ledger/c.md)" ] || ok=1
[ "$(blob "$MM2" docs/adr/0003-three.md)" = "$(blob "$MN2" docs/adr/0003-three.md)" ] || ok=1
[ -n "$(blob "$MM2" docs/adr/0005-five.md)" ] && [ -z "$(blob "$MM1" docs/adr/0005-five.md)" ] || ok=1
[ -n "$(blob "$MM1" docs/adr/cp-0001-own.md)" ] && [ -z "$(blob "$MM1" docs/adr/0004-own.md)" ] || ok=1
check "m04 git, read directly: steps A and B and the second merge each have two parents; the inherited ledger is the template's at each merge, the copy's own is unchanged, and the second merge holds the second update's correction, ledger line and ADR-0005" $ok
MAIN="$MC" MAIN_A="$MA" MAIN_CH="$MCH"
# Negative cases on the main copy. The template's branches are fetched as they are made.
gitf "$MT" checkout -q -b del "$MN2"
rm "$MT/docs/adr/0002-two.md"
commit "$MT" "deletes ADR-0002"
XD="$(rev "$MT")"
gitf "$MC" fetch -q template
gitf "$MC" merge -q --no-commit "$XD" >/dev/null 2>&1
expect "m05 an ADR deleted in a template-side commit blocks the merge: the walk of HEAD..MERGE_HEAD names that commit" nonzero "$MC" \
  "docs/adr/0002-two.md (commit ${XD:0:12}, against parent ${MN2:0:12}): ADR-0002 is in parent ${MN2:0:12} but is deleted or renamed here (rule H1)"
gitf "$MC" commit -q --no-edit
hexpect "m05b ... and the CI check fails its push, naming the same commit" nonzero "$MC" "$MM2" "$(rev "$MC")" \
  "docs/adr/0002-two.md (commit ${XD:0:12}, against parent ${MN2:0:12}): ADR-0002 is in parent"
gitf "$MC" reset -q --hard "$MM1"
gitf "$MC" merge -q --no-commit "$MN2" >/dev/null 2>&1
sed -i 's/^Fixture\.$/Fixture, edited./' "$MC/docs/adr/0002-two.md"
gitf "$MC" add -A
expect "m06 a frozen ADR edited in the resolution blocks against HEAD and against MERGE_HEAD (rule H4)" nonzero "$MC" \
  "docs/adr/0002-two.md:18: ADR-0002 is frozen ('accepted' in HEAD): line 18 differs from HEAD (rule H4)" \
  "docs/adr/0002-two.md:18 (against MERGE_HEAD ${MN2:0:12}): ADR-0002 is frozen ('accepted' in MERGE_HEAD ${MN2:0:12})"
gitf "$MC" commit -q --no-edit
x="$(rev "$MC")"
hexpect "m06b ... and the CI check names both parents" nonzero "$MC" "$MM1" "$x" \
  "docs/adr/0002-two.md:18 (commit ${x:0:12}, against parent ${MM1:0:12})" "docs/adr/0002-two.md:18 (commit ${x:0:12}, against parent ${MN2:0:12})"
gitf "$MC" reset -q --hard "$MM1"
gitf "$MC" merge -q --no-commit "$MN2" >/dev/null 2>&1
gitf "$MC" checkout -q "$MM1" -- ledger/r.jsonl
expect "m07 a merge that drops the template's new ledger line blocks against MERGE_HEAD (rule H6)" nonzero "$MC" \
  "ledger/r.jsonl:4 (against MERGE_HEAD ${MN2:0:12}): not an append: MERGE_HEAD ${MN2:0:12}'s bytes are not a prefix" "!ledger/r.jsonl:4: not"
gitf "$MC" reset -q --hard "$MM1"
printf '{"v":"copy"}\n' >>"$MC/ledger/r.jsonl"
commit "$MC" "the copy appends to the inherited ledger"
c8="$(rev "$MC")"
gitf "$MC" merge -q --no-commit "$MN2" >/dev/null 2>&1
{ gitf "$MC" show "$c8:ledger/r.jsonl"; printf '{"v":4}\n'; } >"$MC/ledger/r.jsonl"
gitf "$MC" add -A
expect "m08 a resolution that keeps both sides' lines in one ledger file blocks against the side whose bytes are not its prefix (rule H6)" nonzero "$MC" \
  "ledger/r.jsonl:4 (against MERGE_HEAD ${MN2:0:12}): not an append" "!ledger/r.jsonl:4: not"
gitf "$MC" reset -q --hard "$MM2"
# A second copy, made the old way from the same template commit.
m_copy m09c
T0="$(gitf "$MC" rev-list --max-parents=0 "$MN1")"
gitf "$MC" merge -q -s ours --allow-unrelated-histories --no-commit "$MN1" >/dev/null 2>&1
expect "m09 an unrelated merge whose second parent's tree is not the copy's root is no adoption: the template's root commit blocks it" nonzero "$MC" \
  "readme-sections: FAIL - commit ${T0:0:12}: a root commit has no parent to check it against" "!the merge adopts"
gitf "$MC" commit -q --no-edit
hexpect "m09b ... and so does the CI check" nonzero "$MC" "$MCH" "$(rev "$MC")" "commit ${T0:0:12}: a root commit has no parent"
gitf "$MC" reset -q --hard "$MCH"
m_adopt
z="$(gitf "$MC" commit-tree "$MC0^{tree}" -m "another history")"
gitf "$MC" merge -q -s ours --allow-unrelated-histories --no-commit "$z" >/dev/null 2>&1
expect "m10 a second adoption is no adoption, since the copy's history then has two roots: the new root commit blocks it" nonzero "$MC" \
  "readme-sections: FAIL - commit ${z:0:12}: a root commit has no parent to check it against" "!the merge adopts"
gitf "$MC" commit -q --no-edit
hexpect "m10b ... and so does the CI check" nonzero "$MC" "$MA" "$(rev "$MC")" "commit ${z:0:12}: a root commit has no parent"
gitf "$MC" reset -q --hard "$MCH"
gitf "$MC" merge -q -s ours --allow-unrelated-histories --no-commit "$MB" >/dev/null 2>&1
printf 'changed in the adoption\n' >"$MC/notes.txt"
gitf "$MC" add -A
expect "m11 an adoption merge that changes the tree is no adoption: the template's root commit blocks it" nonzero "$MC" \
  "readme-sections: FAIL - commit ${T0:0:12}: a root commit has no parent to check it against" "!the merge adopts"
gitf "$MC" commit -q --no-edit
hexpect "m11b ... and so does the CI check" nonzero "$MC" "$MCH" "$(rev "$MC")" "commit ${T0:0:12}: a root commit has no parent"
MC="$MAIN" MA="$MAIN_A" MCH="$MAIN_CH"
gitf "$MT" checkout -q -b o1 "$MN2"
printf 'one\n' >"$MT/o1.txt"
commit "$MT" o1
o1="$(rev "$MT")"
gitf "$MT" checkout -q -b o2 "$MN2"
printf 'two\n' >"$MT/o2.txt"
commit "$MT" o2
o2="$(rev "$MT")"
gitf "$MC" fetch -q template
gitf "$MC" merge -q --no-commit "$o1" "$o2" >/dev/null 2>&1
[ "$(grep -c . "$MC/.git/MERGE_HEAD")" = 2 ]
check "m12a non-vacuous: the next merge is an octopus, with two ids in MERGE_HEAD" $?
expect "m12 an octopus merge blocks the stage: a merge is judged against two parents" nonzero "$MC" \
  "readme-sections: FAIL - MERGE_HEAD: an octopus merge of 2 commits"
gitf "$MC" commit -q --no-edit
hexpect "m12b ... and the CI check refuses an octopus commit" nonzero "$MC" "$MM2" "$(rev "$MC")" "an octopus merge has 3 parents"
gitf "$MC" reset -q --hard "$MA"
m_stepb
sed -i 's/^status: proposed$/status: accepted/; s/^- \*\*Status:\*\* Proposed$/- **Status:** Accepted/' "$MC/docs/adr/cp-0002-mine.md"
sed -i 's/^| \[cp-0002\](cp-0002-mine\.md) | Mine | Proposed |$/| [cp-0002](cp-0002-mine.md) | Mine | Accepted |/' "$MC/$R"
gitf "$MC" add -A
expect "m13 a migration merge that also accepts one of the moved ADRs blocks: a moved ADR is its old file renumbered (rule H1, ADR-0046)" nonzero "$MC" \
  "docs/adr/cp-0002-mine.md:4: ADR-cp-0002, the move of docs/adr/0005-mine.md, differs on line 4 from what the declared migration leaves there (rule H1, ADR-0046)"
gitf "$MC" commit -q --no-edit
x="$(rev "$MC")"
hexpect "m13b ... and so does the CI check" nonzero "$MC" "$MCH" "$x" \
  "docs/adr/cp-0002-mine.md:4 (commit ${x:0:12}, against parent ${MA:0:12}): ADR-cp-0002, the move of docs/adr/0005-mine.md"
gitf "$MC" reset -q --hard "$MM2"
br="$(gitf "$MC" symbolic-ref --short HEAD)"
gitf "$MC" checkout -q -b feature
sed -i 's/^Fixture\.$/Fixture, edited./' "$MC/docs/adr/0002-two.md"
commit "$MC" "edits a frozen ADR"
f="$(rev "$MC")"
gitf "$MC" checkout -q "$br"
printf 'line 2\n' >>"$MC/ledger/c.md"
commit "$MC" "the copy's ledger"
g="$(rev "$MC")"
gitf "$MC" checkout -q feature
gitf "$MC" merge -q --no-edit "$br" >/dev/null 2>&1
hexpect "m14 a forbidden change behind the first parent of a merge of the copy's own branches fails the CI check, naming its commit" nonzero "$MC" "$g" "$(rev "$MC")" \
  "docs/adr/0002-two.md:18 (commit ${f:0:12}, against parent ${MM2:0:12}): ADR-0002 is frozen" "FAILED - 1 violation(s)"
gitf "$MC" checkout -q "$br"
gitf "$MC" reset -q --hard "$MM2"
gitf "$MC" checkout -q -b ca
printf 'a\n' >"$MC/a.txt"
commit "$MC" a1
a1="$(rev "$MC")"
gitf "$MC" checkout -q -b cb "$MM2"
printf 'b\n' >"$MC/b.txt"
commit "$MC" b1
b1="$(rev "$MC")"
gitf "$MC" merge -q --no-edit "$a1" >/dev/null 2>&1
gitf "$MC" checkout -q ca
gitf "$MC" merge -q --no-edit "$b1" >/dev/null 2>&1
nsadr "$MC" cp-0003 third proposed Proposed
commit "$MC" "a new ADR of the copy's"
adr "$MC" cp-0003 third accepted Accepted
sed -i 's/^| \[cp-0003\](cp-0003-third\.md) | third | Proposed |$/| [cp-0003](cp-0003-third.md) | third | Accepted |/' "$MC/$R"
commit "$MC" "accepted"
gitf "$MC" checkout -q cb
gitf "$MC" merge -q --no-commit ca >/dev/null 2>&1
[ "$(gitf "$MC" merge-base --all HEAD ca | grep -c .)" = 2 ] && [ -f "$MC/.git/MERGE_HEAD" ]
check "m15a non-vacuous: the next merge is a criss-cross, with two merge bases" $?
expect "m15 a criss-cross merge is judged strictly against each parent: nothing is carried, so the other side's accepted ADR is new against HEAD (rule H3)" nonzero "$MC" \
  "docs/adr/cp-0003-third.md:4: ADR-cp-0003 is not in HEAD, so it is new, and its status is 'accepted'"
gitf "$MC" merge --abort >/dev/null 2>&1
gitf "$MC" checkout -q "$br"
# Both sides changed ADR-0001 since the base: the copy superseded it, and the template
# appended a dated correction. In step B, the migration also rewrites it.
gitf "$MT" checkout -q -b fix1 "$MN1"
printf '\n## Corrections\n\n**2026-11-27, Session 1.52.** A template fix to ADR-0001.\n' >>"$MT/$A1"
commit "$MT" "corrects ADR-0001"
x1="$(rev "$MT")"
gitf "$MC" fetch -q template
gitf "$MC" reset -q --hard "$MA"
m_stepb "$x1"
grep -qxF 'superseded_by: "cp-0001"' "$MC/$A1" && grep -qF 'A template fix to ADR-0001.' "$MC/$A1"
check "m18a non-vacuous: step B's ADR-0001 holds the copy's supersession, migrated, and the template's correction" $?
expect "m18 a migration merge passes where both sides changed an ADR the migration rewrites: judged against HEAD's file as the migration leaves it" 0 "$MC" \
  "readme-sections: OK" "the merge of MERGE_HEAD ${x1:0:12} keeps H1-H6"
gitf "$MC" commit -q --no-edit
hexpect "m18b ... and so does the CI check" 0 "$MC" "$MCH" "$(rev "$MC")" "readme-sections: OK - history ${MCH:0:12}.."
gitf "$MC" reset -q --hard "$MA"
m_stepb "$x1"
gitf "$MC" show "$MA:$A1" | sed 's/^superseded_by: "0004"$/superseded_by: "cp-0001"/; s/^\(- \*\*Status:\*\* Superseded by ADR-\)0004$/\1cp-0001/' >"$MC/$A1"
gitf "$MC" add -A
expect "m19 ... and a resolution that drops the template's correction to it fails against MERGE_HEAD (rule H4)" nonzero "$MC" \
  "(against MERGE_HEAD ${x1:0:12}): ADR-0001 is frozen ('accepted' in MERGE_HEAD ${x1:0:12})" "!ADR-0001 is frozen ('superseded' in HEAD)"
gitf "$MC" reset -q --hard "$MM2"
# m16: the carried rule is what passes the second merge. With its test off, the
# template's new ADR-0005 is judged as new against the copy, whose own ADRs are in cp.
m_scenario() { # the template, an old-way copy, steps A and B, then the second merge; sets D, BEF, AFT
  m_template "$1"
  m_copy "$1c"
  m_adopt
  m_stepb
  gitf "$MC" commit -q --no-edit
  BEF="$(rev "$MC")"
  gitf "$MC" merge -q --no-edit "$MN2" >/dev/null 2>&1
  D="$MC" AFT="$(rev "$MC")"
}
m_scenario m16
hist_run "$D" "$BEF" "$AFT"
outcome "m16a control: the scenario's second merge passes the CI check" 0 "readme-sections: OK - history ${BEF:0:12}..${AFT:0:12}: 2 commit(s)"
carry_line='        if base.get(path) == mine.get(path) and new_oids.get(path) == theirs.get(path)'
file="$D/tools/prism/readme-sections-check.py"
if [ "$(grep -cxF -- "$carry_line" "$file")" = 1 ]; then
  "$PY" -I -c 'import sys
p, a, b = sys.argv[1:]
s = open(p, encoding="utf-8").read()
open(p, "w", encoding="utf-8").write(s.replace(a + "\n", b + "\n", 1))' "$file" "$carry_line" '        if False'
  hist_run "$D" "$BEF" "$AFT"
  outcome "m16 sabotage: with the carried rule off, the second merge fails: the template's new ADR-0005 is new against the copy (rule H3)" nonzero \
    "docs/adr/0005-five.md (commit ${AFT:0:12}, against parent ${BEF:0:12}): ADR-0005 is new, and this copy's own ADRs are in the namespace cp"
else
  fail "m16 sabotage: the carried rule's line does not occur exactly once: $carry_line"
fi
# A MERGE_HEAD the stage cannot read completely fails closed.
d="$(fixture m17)"
gd="$(gitf "$d" rev-parse --absolute-git-dir)"
: >"$gd/MERGE_HEAD"
expect "m17a an empty MERGE_HEAD fails closed" nonzero "$d" "readme-sections: FAIL - history: MERGE_HEAD is empty"
printf 'HEAD~1\n' >"$gd/MERGE_HEAD"
expect "m17b a MERGE_HEAD entry that is not a full commit id fails closed" nonzero "$d" \
  "readme-sections: FAIL - history: MERGE_HEAD holds 'HEAD~1', not a full commit id"
printf '1111111111111111111111111111111111111111\n' >"$gd/MERGE_HEAD"
expect "m17c a MERGE_HEAD naming no commit here fails closed" nonzero "$d" \
  "readme-sections: FAIL - history: MERGE_HEAD names 111111111111, which is no commit here"
rm "$gd/MERGE_HEAD"
mkdir "$gd/MERGE_HEAD"
expect "m17d a MERGE_HEAD that cannot be read (a directory) fails closed" nonzero "$d" \
  "readme-sections: FAIL - history: MERGE_HEAD cannot be read"
rmdir "$gd/MERGE_HEAD"
group_end m

# --- lg: the two legacy rule H4 violations of this template's history (ADR-0047) ----
# LEGACY_EXEMPT names them; lg01 and lg02 check the constant and the filter on any tree.
# lg03, lg04 and lg06 need the two commits behind this history's root, as this template
# has them. A history without them, a copy's, says so in the case's name and checks the
# filter instead: no case passes without checking something.
L1=77eacc22f08f88118fe0aded18fd87859d1d3fcc L1P=80a4f6a97abc31d9765a7d6cee11b1c38fd353dc
L2=37f116a053cfcc542e35f03f47bb514a2de00dd3 L2P=74c3e7a2e94918a01a5b806815b892f0a45740b0
LP1=docs/adr/0020-context-stats-and-per-agent-transcript-readers.md
LP2=docs/adr/0010-pip-audit-dependency-audit-gate.md
# lg_py <checker> <mode> [args]: run a check against the checker's own functions
lg_py() {
  "$PY" -I -B - "$@" <<'PYEOF'
import importlib.util, os, sys
path, mode, *rest = sys.argv[1:]
spec = importlib.util.spec_from_file_location("readme_sections_check", path)
module = importlib.util.module_from_spec(spec)
sys.modules[spec.name] = module
spec.loader.exec_module(module)
L1, L1P, LP1 = (
    "77eacc22f08f88118fe0aded18fd87859d1d3fcc",
    "80a4f6a97abc31d9765a7d6cee11b1c38fd353dc",
    "docs/adr/0020-context-stats-and-per-agent-transcript-readers.md",
)
L2, L2P, LP2 = (
    "37f116a053cfcc542e35f03f47bb514a2de00dd3",
    "74c3e7a2e94918a01a5b806815b892f0a45740b0",
    "docs/adr/0010-pip-audit-dependency-audit-gate.md",
)
V = module.Violation
tag = f" (commit {L1[:12]}, against parent {L1P[:12]})"
h4 = V(f"{LP1}:47{tag}", f"ADR-0020 is frozen: line 47 differs from parent {L1P[:12]} (rule H4)")
h5 = V(f"{LP1}:47{tag}", "ADR-0020: the appended Corrections text on line 47 does not open with a dated entry (rule H5)")
h1 = V(f"{LP1}{tag}", "ADR-0020 is in parent but is deleted or renamed here (rule H1)")
elsewhere = V(f"docs/adr/0021-other.md:3{tag}", "ADR-0021 is frozen: line 3 differs (rule H4)")
if mode == "constant":
    want = {(L1, L1P, LP1, "H4"), (L2, L2P, LP2, "H4")}
    sys.exit(0 if module.LEGACY_EXEMPT == want else 1)
if mode == "empty":  # the sabotage, where the history lacks the commits
    module.LEGACY_EXEMPT = frozenset()
    sys.exit(0 if module.exempt(L1, L1P, [h4]) == ([h4], 0) else 1)
if mode == "filter":
    zero = "0" * 40
    cases = [
        (module.exempt(L1, L1P, [h4]), ([], 1)),
        (module.exempt(L1, zero, [h4]), ([h4], 0)),
        (module.exempt(zero, L1P, [h4]), ([h4], 0)),
        (module.exempt(L2, L2P, [h4]), ([h4], 0)),
        (module.exempt(L1, L1P, [h5]), ([h5], 0)),
        (module.exempt(L1, L1P, [h1]), ([h1], 0)),
        (module.exempt(L1, L1P, [elsewhere]), ([elsewhere], 0)),
        (module.exempt(L1, L1P, [h4, h5, elsewhere]), ([h5, elsewhere], 1)),
    ]
    sys.exit(0 if all(got == want for got, want in cases) else 1)
if mode == "walk":  # the hook's walk of a merge's side commits, HEAD..MERGE_HEAD
    os.chdir(rest[0])
    walked = module.walk([L2, f"^{L1P}"])
    print(f"walked {walked.commits}, exempted {walked.exempted}, violations {len(walked.violations)}")
    sys.exit(0 if walked.exempted == 2 and not walked.violations and walked.commits > 2 else 1)
sys.exit(2)
PYEOF
}
lg_py "$CHECKER" constant
check "lg01 LEGACY_EXEMPT names exactly the two legacy violations, each by full commit and parent ids, path and rule H4" $?
lg_py "$CHECKER" filter
check "lg02 the exemption drops an H4 violation on exactly that commit, parent and path, and keeps one against another parent, in another commit, under another rule or on another path" $?
LHEAD="$(git -C "$ROOT" rev-parse HEAD)"
LROOT="$(git -C "$ROOT" rev-list --max-parents=0 --first-parent HEAD)"
legacy=0
if [ "$(git -C "$ROOT" rev-parse --is-shallow-repository)" = false ]; then
  for c in "$L1" "$L2"; do
    git -C "$ROOT" merge-base --is-ancestor "$c" HEAD 2>/dev/null \
      && git -C "$ROOT" merge-base --is-ancestor "$LROOT" "$c" 2>/dev/null && legacy=$((legacy + 1))
  done
fi
if [ "$legacy" = 2 ]; then
  hist_run "$ROOT" "$LROOT" "$LHEAD"
  outcome "lg03 this checkout's whole history, from its root commit, passes the CI check: the two legacy violations are exempt" 0 \
    "readme-sections: OK - history ${LROOT:0:12}..${LHEAD:0:12}" "2 legacy rule H4 violation(s) in LEGACY_EXEMPT's commits exempt"
  sed 's/^LEGACY_EXEMPT = frozenset($/LEGACY_EXEMPT = frozenset() \& frozenset(/' "$CHECKER" >"$TMP/lg04-check.py"
  OUT="$(cd "$ROOT" && "$PY" -I -B "$TMP/lg04-check.py" history "$LROOT" "$LHEAD" 2>&1)"
  RC=$?
  outcome "lg04 sabotage: with LEGACY_EXEMPT emptied, the same history fails with exactly the two legacy violations" nonzero \
    "$LP1:47 (commit ${L1:0:12}, against parent ${L1P:0:12}): ADR-0020 is frozen" \
    "$LP2:46 (commit ${L2:0:12}, against parent ${L2P:0:12}): ADR-0010 is frozen" "FAILED - 2 violation(s) in the history"
  OUT="$(lg_py "$CHECKER" walk "$ROOT" 2>&1)"
  RC=$?
  outcome "lg06 the hook's walk of a merge's side commits, over the two legacy commits, drops both and reports nothing" 0 "exempted 2, violations 0"
else
  ok=0
  [ "$legacy" = 0 ] || ok=1
  if [ "$LROOT" != "$LHEAD" ] && [ "$(git -C "$ROOT" rev-parse --is-shallow-repository)" = false ]; then
    hist_run "$ROOT" "$LROOT" "$LHEAD"
    [ "$RC" -eq 0 ] || ok=1
  fi
  check "lg03 this history does not hold the two legacy commits behind its root (a copy made without them): its own history from the root passes, and lg01 and lg02 check the exemption" $ok
  lg_py "$CHECKER" empty
  check "lg04 this history lacks the two legacy commits, so the sabotage runs on the filter: with LEGACY_EXEMPT emptied, it keeps the violation lg02 drops" $?
  lg_py "$CHECKER" filter
  check "lg06 this history lacks the two legacy commits, so the walk cannot reach them: the filter the walk uses is checked as in lg02" $?
fi
d="$(fixture lg05)"
adr "$d" 0020 x accepted Accepted
mv "$d/docs/adr/0020-x.md" "$d/$LP1"
commit "$d" "an accepted ADR at a legacy path"
b="$(rev "$d")"
sed -i 's/^Fixture\.$/Fixture, edited./' "$d/$LP1"
commit "$d" "edits it"
a="$(rev "$d")"
hexpect "lg05 a fixture commit with the same kind of violation on the same path still fails: only LEGACY_EXEMPT's named commits are exempt" nonzero "$d" "$b" "$a" \
  "$LP1:18 (commit ${a:0:12}, against parent ${b:0:12}): ADR-0020 is frozen ('accepted' in parent ${b:0:12}): line 18 differs" "!exempt"
group_end lg

# --- 37-39: the real tree ---------------------------------------------------------
expect "37 real-tree-pass: make readme-sections over the real worktree exits 0" 0 "$ROOT" \
  "readme-sections: OK"
# 37a: the real Index and the real project.toml agree on the ADR namespace (ADR-0048). The
# checker never reads project.toml (ADR-0046), so this case does, on the template and on a
# copy alike: the template (repo one of inherited_names) has an empty adr_namespace and no
# <ns>-NNNN row; a copy has one, and every namespaced row is in it.
OUT="$("$PY" -I -B - "$ROOT/tools/prism/project.toml" "$ROOT/docs/adr/README.md" <<'PYEOF' 2>&1
import re, sys, tomllib
with open(sys.argv[1], "rb") as handle:
    ids = tomllib.load(handle)
with open(sys.argv[2], encoding="utf-8") as handle:
    rows = re.findall(r"^\| \[([a-z][a-z0-9]*)-[0-9]{4}\]\(", handle.read(), re.MULTILINE)
ns = ids.get("adr_namespace", "")
if ids.get("repo") in ids.get("inherited_names", "").split():
    if ns or rows:
        sys.exit(f"the template: adr_namespace '{ns}', namespaced Index rows in {sorted(set(rows))}")
    print("the template: no namespace, no namespaced Index row")
else:
    if not ns or set(rows) - {ns}:
        sys.exit(f"a copy: adr_namespace '{ns}', namespaced Index rows in {sorted(set(rows))}")
    print(f"a copy: {len(rows)} namespaced Index row(s), all in {ns}")
PYEOF
)"
RC=$?
outcome "37a real tree: the ADR Index's namespaced rows agree with project.toml's adr_namespace" 0 "namespace"
group_end 37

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
worktree_check "38 the real worktree is unchanged (status + sha256 snapshot)" "38 the real worktree is unchanged (status + sha256 snapshot)"
group_end 38
cleanup
[ ! -e "$TMP" ]
check "39 cleanup: the temp dir is removed" $?
group_end 39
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
  echo "$NAME: OK - ${N}/${N} cases passed"
  exit 0
fi
echo "$NAME: FAILED - ${FAILED} of ${N} cases failed" >&2
exit 1
