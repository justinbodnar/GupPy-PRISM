#!/usr/bin/env bash
#
# tools/prism/structure-gate-test.sh — CLI self-test for the structure gate
# (tools/prism/check-structure.sh, ADR-0003, ADR-0015, ADR-0016, ADR-0018,
# ADR-0021).
#
# Run on demand: tools/prism/structure-gate-test.sh   (exit 0 = all cases pass)
#
# Deliberately NOT chained into `make verify`. Run it after touching
# check-structure.sh. Each case builds a fixture tree, runs the check against
# it, and asserts both the exit code and a rule-specific line of output, so a
# case cannot pass for the wrong reason.
#
# Safety by construction:
#   - every fixture is its own git repository in one throwaway mktemp dir, with
#     made-up names and hosts; the real worktree is only ever READ (case 27
#     compares `git status` snapshots);
#   - the temp dir is removed by an EXIT trap (INT/TERM/HUP exit through it),
#     and case 28 re-checks that it is gone.

set -uo pipefail
# Fixtures are their own repositories, whatever a calling git exported.
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CHECK="$HERE/check-structure.sh"
if [ ! -f "$CHECK" ]; then
  echo "structure-gate-test: $CHECK not found" >&2
  exit 1
fi
REAL_ROOT="$(git -C "$HERE" rev-parse --show-toplevel 2>/dev/null || true)"

TMP="$(mktemp -d "${TMPDIR:-/tmp}/structure-gate-test.XXXXXX")" || exit 1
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
PLAN="base:27 rule8:66 rule9:65 rule8k:21 rule8l:11 rule8m:14 rule10:73 guard:12 real:18"
SELF_NAME="structure-gate-test"
ONLY_GROUP=""
if [ "${1:-}" = "--group" ]; then
  if [ "$#" -ne 2 ] || [ "$2" != "real" ]; then
    echo "$SELF_NAME: usage: structure-gate-test.sh [--group real]" >&2
    exit 2
  fi
  ONLY_GROUP="$2"
elif [ "$#" -ne 0 ]; then
  echo "$SELF_NAME: usage: structure-gate-test.sh [--group real]" >&2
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

snapshot() { git -C "$REAL_ROOT" status --porcelain --untracked-files=all --ignored 2>&1; }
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
BEFORE=""
if [ -n "$REAL_ROOT" ]; then
  BEFORE="$(snapshot)"
fi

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

{
# BEGIN cases

# The SPDX MIT text (license-list-data v3.29.0, text/MIT.txt), held here
# independently of the check's hash. mit_text <notice-line>...: print it.
mit_text() {
  printf 'MIT License\n\n'
  printf '%s\n' "$@"
  cat <<'EOF'

Permission is hereby granted, free of charge, to any person obtaining a copy of this software and
associated documentation files (the "Software"), to deal in the Software without restriction, including
without limitation the rights to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is furnished to do so, subject to the
following conditions:

The above copyright notice and this permission notice shall be included in all copies or substantial
portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR IMPLIED, INCLUDING BUT NOT
LIMITED TO THE WARRANTIES OF MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO
EVENT SHALL THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER
IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE
USE OR OTHER DEALINGS IN THE SOFTWARE.
EOF
}
FXNOTICE='Copyright (c) 2026 Fx Holder LLC'

# fixture <name>: build a compliant tree under $TMP/<name> and print its path.
# Two modules (alpha, beta), plus non-module noise the check must ignore
# (an .egg-info dir, a __pycache__ dir, the src/MODULES-README.md file) and
# module-like bullets outside the "## Module index" section. It is a git
# repository whose folder, origin, title, package name, lock root, checkouts,
# ledger file, license and credit all agree with its project.toml. alpha is the
# sample module: it is named in inherited_names, as the base repo's sample
# package is.
fixture() {
  local t="$TMP/$1" dist
  dist="$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]' | sed -E 's/[-_.]+/-/g')"
  mkdir -p "$t/src/alpha" "$t/src/beta" "$t/tests/alpha" "$t/tests/beta" \
    "$t/src/alpha.egg-info" "$t/src/__pycache__" "$t/tools/prism" "$t/ledger" "$t/docs/adr"
  : >"$t/src/alpha/__init__.py"
  : >"$t/src/beta/__init__.py"
  printf '# alpha Module\n\nThe alpha module.\n' >"$t/src/alpha/README.md"
  printf '# beta Module\n\nThe beta module.\n' >"$t/src/beta/README.md"
  : >"$t/tests/alpha/.gitkeep"
  : >"$t/tests/beta/.gitkeep"
  printf 'Name: alpha\n' >"$t/src/alpha.egg-info/PKG-INFO"
  printf '# %s\n\nLicense: MIT. See [`LICENSE`](LICENSE).\n\nCreated by Fxfirst Fxlast.\n' "$1" >"$t/README.md"
  mit_text "$FXNOTICE" >"$t/LICENSE"
  printf '__pycache__/\n' >"$t/.gitignore"
  printf '# Fixture Module Conventions\n' >"$t/src/MODULES-README.md"
  cat >"$t/AGENTS.md" <<'EOF'
# AGENTS.md

Query with: graph-query.py context <Symbol> --repo FIXTURENAME

## Context discipline (mandatory)

Why: `docs/AGENT-REFERENCE.md` § "Session economics".

## Before committing

Stages: `docs/GATES.md` § "Gate catalogue". As written: `docs/GATES.md` § "Running the gate as written".

## After the commit: `make deploy`

The rest: `docs/GATES.md` § "Deploy declaration".

## Refreshing the code-graph index

History: `docs/AGENT-REFERENCE.md` § "Code-graph refresh notes".

## Session economics

Patterns: `docs/AGENT-REFERENCE.md` § "Session economics".

## Tool-permission preamble

Full list: `docs/AGENT-REFERENCE.md` § "Pre-approved operations".

- `gamma` — a bullet outside the module index; it must not count.

## Module index

One-line orientation only.

- `beta` — the second module.
- `alpha` — the first module.

## Module README discipline

Detail: `docs/AGENT-REFERENCE.md` § "Module README discipline".

- `delta` — another bullet outside the module index.

## Starter prompt template

For the human: `docs/AGENT-REFERENCE.md` § "Starter prompt template".
EOF
  sed -i "s/FIXTURENAME/$1/" "$t/AGENTS.md"
  printf '# Fixture gates\n\n## Gate catalogue\n\nStages.\n\n## Running the gate as written\n\nAs written.\n\n## Deploy declaration\n\nDeploy.\n' >"$t/docs/GATES.md"
  printf '# Fixture reference\n\n## Pre-approved operations\n\nList.\n\n## Session economics\n\nCost.\n\n## Code-graph refresh notes\n\nNotes.\n\n## Module README discipline\n\nDetail.\n\n## Starter prompt template\n\nPrompt.\n' >"$t/docs/AGENT-REFERENCE.md"
  printf '[project]\nname = "%s"\nlicense = "MIT"\n' "$dist" >"$t/pyproject.toml"
  printf 'version = 1\n\n[[package]]\nname = "%s"\nversion = "0.1.0"\nsource = { editable = "." }\n' "$dist" >"$t/uv.lock"
  printf '# Ledger\n' >"$t/ledger/$1.md"
  cat >"$t/tools/prism/project.toml" <<EOF
# A fixture.
repo = "$1"
maintainer = "Fxfirst Fxlast"
copyright_holder = "Fx Holder LLC"
dev_host = "fxdevhost"
dev_checkout = "~/$1"
chrome_profile = "Fx Profile"
inherited_names = "oldrepo oldhost alpha"
adr_namespace = "fxns"
adr_migrated = ""
EOF
  printf 'one\ntwo\nthree\nfour\nfive\nsix\nseven\n' >"$t/ORCHESTRATOR.md"
  git -C "$t" init -q -b master
  git -C "$t" remote add origin "git@example.invalid:fx/$1.git"
  printf '%s' "$t"
}

# expect <case> <want-exit> <want-output-substring> <root>
expect() {
  local name="$1" want="$2" needle="$3" root="$4" out rc
  out="$(bash "$CHECK" "$root" 2>&1)"
  rc=$?
  if [ "$rc" -eq "$want" ] && grep -qF -- "$needle" <<<"$out"; then
    pass "$name"
  else
    fail "$name: want exit $want and '$needle', got exit $rc"
    printf '%s\n' "$out" | sed 's/^/        /'
  fi
}

ID=tools/prism/project.toml
setkey() { # setkey <dir> <key> <value>: replace one line of the fixture's project.toml
  local tmp
  tmp="$(grep -v "^$2 = " "$1/$ID")"
  printf '%s\n%s = "%s"\n' "$tmp" "$2" "$3" >"$1/$ID"
}
# A maintainer named for two common words (ADR-0040). The phrase is built from parts,
# never written out, so case 127a's real-tree copy, which scans this file, finds it
# only where a case puts it.
MT_FIRST="Mark"
MT_NAME="$MT_FIRST Test"
MT_LOWER="$(printf '%s' "$MT_NAME" | tr '[:upper:]' '[:lower:]')"

if [ -z "$ONLY_GROUP" ]; then
d="$(fixture good)"
expect "01 compliant tree passes (egg-info, __pycache__ and outside-index bullets ignored)" 0 "structure: OK" "$d"

d="$(fixture rule1a)"
mkdir -p "$d/src/gamma"
printf '# gamma Module\n' >"$d/src/gamma/README.md"
expect "02 rule 1a: a directory under src/ without __init__.py blocks" 1 "src/gamma/ has no __init__.py" "$d"

d="$(fixture rule1)"
rm "$d/src/beta/README.md"
expect "03 rule 1: a module without README.md blocks" 1 "src/beta/ is missing README.md" "$d"

d="$(fixture rule2-missing)"
sed -i '/^- `beta`/d' "$d/AGENTS.md"
expect "04 rule 2: a module missing from the index blocks" 1 'AGENTS.md "Module index" does not match' "$d"

d="$(fixture rule2-extra)"
sed -i '/^- `alpha`/a - `omega` — no such module.' "$d/AGENTS.md"
expect "05 rule 2: an index entry with no module blocks" 1 'AGENTS.md "Module index" does not match' "$d"

d="$(fixture rule2-dup)"
sed -i '/^- `alpha`/a - `alpha` — listed twice.' "$d/AGENTS.md"
expect "06 rule 2: a module listed twice blocks" 1 'AGENTS.md "Module index" does not match' "$d"

d="$(fixture rule2-nosection)"
sed -i 's/^## Module index$/## Modules/' "$d/AGENTS.md"
expect "07 rule 2: a missing '## Module index' section blocks" 1 "AGENTS.md has no '## Module index' section" "$d"

d="$(fixture rule2-moved)"
sed -i '/^- `beta`/d' "$d/AGENTS.md"
printf -- '- `beta` — moved out of the index.\n' >>"$d/AGENTS.md"
expect "08 rule 2: a module bullet outside the index section does not count" 1 'AGENTS.md "Module index" does not match' "$d"

d="$(fixture rule4-missing)"
rm -r "$d/tests/beta"
expect "09 rule 4: a missing tests/<module>/ blocks" 1 "tests/beta/ is missing" "$d"

d="$(fixture rule4-empty)"
rm "$d/tests/beta/.gitkeep"
expect "10 rule 4: an empty tests/<module>/ blocks" 1 "tests/beta/ is empty" "$d"

d="$(fixture rule5-bare)"
printf '# beta\n' >"$d/src/beta/README.md"
expect "11 rule 5: an H1 without ' Module' blocks" 1 "src/beta/README.md line 1 should be '# beta Module', got '# beta'" "$d"

d="$(fixture rule5-case)"
printf '# Beta Module\n' >"$d/src/beta/README.md"
expect "12 rule 5: an H1 with the wrong case blocks" 1 "got '# Beta Module'" "$d"

d="$(fixture rule5-line2)"
printf '\n# beta Module\n' >"$d/src/beta/README.md"
expect "13 rule 5: an H1 on line 2 blocks" 1 "line 1 should be '# beta Module', got ''" "$d"

d="$(fixture rule5-suffix)"
printf '# beta Module (sample)\n' >"$d/src/beta/README.md"
expect "14 rule 5: an H1 with trailing text blocks" 1 "got '# beta Module (sample)'" "$d"

n=15
for f in README.md AGENTS.md .gitignore src/MODULES-README.md; do
  d="$(fixture "rule6-$n")"
  rm "$d/$f"
  expect "$n rule 6: a missing $f blocks" 1 "Required file missing: $f" "$d"
  n=$((n + 1))
done

d="$(fixture rule6-license)"
rm "$d/LICENSE"
expect "18a rule 6: a missing LICENSE blocks" 1 "Required file missing: LICENSE" "$d"

d="$(fixture aggregate)"
rm "$d/src/beta/README.md" "$d/.gitignore"
expect "19 every error is reported in one run" 1 "Total structure errors: 2" "$d"

expect "20 a ROOT that cannot be entered exits 2" 2 "cannot enter" "$TMP/no-such-dir"

d="$(fixture rule7-agents)"
sed -i 's/--repo rule7-agents/--repo Other/' "$d/AGENTS.md"
expect "21 rule 7: AGENTS.md naming another repo blocks" 1 "AGENTS.md says --repo 'Other', but the repository folder is 'rule7-agents'" "$d"

d="$(fixture rule7-orch)"
printf 'ssh fxhost cd x && graph-query.py query y --repo fxother\n' >>"$d/ORCHESTRATOR.md"
expect "22 rule 7: ORCHESTRATOR.md naming another repo blocks" 1 "ORCHESTRATOR.md says --repo 'fxother', but the repository folder is 'rule7-orch'" "$d"

d="$(fixture rule7-prism)"
printf 'graph-query.py query y --repo fxother\n' >"$d/PRISM.md"
expect "23 rule 7: PRISM.md naming another repo blocks" 1 "PRISM.md says --repo 'fxother', but the repository folder is 'rule7-prism'" "$d"

d="$(fixture rule7-none)"
sed -i '/--repo rule7-none/d' "$d/AGENTS.md"
expect "24 rule 7: AGENTS.md naming no --repo blocks" 1 "AGENTS.md names no '--repo <name>'" "$d"

d="$(fixture rule7-case)"
sed -i 's/--repo rule7-case/--repo Rule7-Case/' "$d/AGENTS.md"
expect "25 rule 7: the match is case-sensitive" 1 "AGENTS.md says --repo 'Rule7-Case'" "$d"

d="$(fixture rule7-prose)"
printf 'The `--repo` flag and --repo <name> are placeholders.\n' >>"$d/ORCHESTRATOR.md"
expect "26 rule 7: prose and placeholders do not count" 0 "structure: OK" "$d"

group_end base

# --- rule 8: every name agrees with tools/prism/project.toml (ADR-0016) -------

d="$(fixture id-missing)"
rm "$d/$ID"
expect "29 rule 8a: no project.toml blocks" 1 "Required file missing: $ID" "$d"

d="$(fixture id-unknown)"
printf 'extra = "x"\n' >>"$d/$ID"
expect "30 rule 8a: an unknown key blocks" 1 "unknown key 'extra'" "$d"

n=31
for k in repo maintainer dev_host dev_checkout chrome_profile inherited_names; do
  d="$(fixture "id-nokey-$n")"
  sed -i "/^$k = /d" "$d/$ID"
  expect "$n rule 8a: a missing $k blocks" 1 "is missing the key '$k'" "$d"
  n=$((n + 1))
done

# The laptop's keys are gone (ADR-0027): one left in a copy is unknown, not ignored.
d="$(fixture id-leftover-host)"
printf 'orchestrator_host = "Fxo"\n' >>"$d/$ID"
expect "37 rule 8a: a leftover orchestrator_host blocks as unknown" 1 "unknown key 'orchestrator_host'" "$d"

d="$(fixture id-leftover-checkout)"
printf "orchestrator_checkout = 'X:\\\\Fx Drive\\\\id-leftover-checkout'\n" >>"$d/$ID"
expect "38 rule 8a: a leftover orchestrator_checkout blocks as unknown" 1 "unknown key 'orchestrator_checkout'" "$d"

d="$(fixture id-nokey-holder)"
sed -i "/^copyright_holder = /d" "$d/$ID"
expect "38a rule 8a: a missing copyright_holder blocks" 1 "is missing the key 'copyright_holder'" "$d"

d="$(fixture id-dup)"
printf 'dev_host = "fxsecond"\n' >>"$d/$ID"
expect "39 rule 8a: a key set twice blocks" 1 "sets 'dev_host' twice" "$d"

d="$(fixture id-empty)"
setkey "$d" chrome_profile ""
expect "40 rule 8a: an empty value blocks" 1 "'chrome_profile' is empty" "$d"

d="$(fixture id-section)"
printf '[hosts]\n' >>"$d/$ID"
expect "41 rule 8a: a section header blocks" 1 "is not a comment or a key" "$d"

d="$(fixture id-trailing)"
printf 'extra = "x" # note\n' >>"$d/$ID"
expect "42 rule 8a: a trailing comment blocks" 1 "is not a comment or a key" "$d"

d="$(fixture id-array)"
printf 'extra = ["x"]\n' >>"$d/$ID"
expect "43 rule 8a: a non-string value blocks" 1 "is not a comment or a key" "$d"

d="$(fixture id-repo-space)"
setkey "$d" repo "a b"
expect "44 rule 8a: repo outside rule 7's character class blocks" 1 "'repo' must match" "$d"

d="$(fixture id-host-slash)"
setkey "$d" dev_host "a/b"
expect "45 rule 8a: dev_host outside the class blocks" 1 "'dev_host' must match" "$d"

d="$(fixture id-host-space)"
setkey "$d" dev_host "a b"
expect "46 rule 8a: dev_host with a space blocks" 1 "'dev_host' must match" "$d"

d="$(fixture id-checkout-space)"
setkey "$d" dev_checkout "~/a b"
expect "47 rule 8a: dev_checkout with a space blocks" 1 "'dev_checkout' must match" "$d"

d="$(fixture id-inherited)"
setkey "$d" inherited_names "a;b"
expect "48 rule 8a: a bad inherited name blocks" 1 "'inherited_names' must be names" "$d"

d="$(fixture folder-other)"
setkey "$d" repo other
expect "49 rule 8b: repo differing from the folder blocks" 1 "says repo 'other', but the repository folder is 'folder-other'" "$d"

d="$(fixture git-none)"
rm -rf "$d/.git"
expect "50 rule 8c: a root that is not a git repository blocks" 1 "is not the root of a git repository" "$d"

mkdir -p "$TMP/parent"
git -C "$TMP/parent" init -q -b master
mv "$(fixture git-nested)" "$TMP/parent/git-nested"
rm -rf "$TMP/parent/git-nested/.git"
expect "51 rule 8c: a folder inside another repository blocks" 1 "is not the root of a git repository" "$TMP/parent/git-nested"

d="$(fixture origin-none)"
git -C "$d" remote remove origin
expect "52 rule 8c: no origin remote blocks" 1 "has no origin remote" "$d"

d="$(fixture origin-template)"
git -C "$d" remote set-url origin git@example.invalid:fx/oldrepo.git
expect "53 rule 8c: a copy still pointing at its template blocks" 1 "the origin remote is 'oldrepo'" "$d"

for pair in "a https://example.invalid/fx/origin-form" "b https://example.invalid/fx/origin-form/" "c /srv/git/origin-form.git" "d file:///srv/origin-form" "g git@example.invalid:origin-form.git"; do
  l="${pair%% *}"
  u="${pair#* }"
  d="$TMP/form-$l/origin-form"
  mkdir -p "$TMP/form-$l"
  mv "$(fixture origin-form)" "$d"
  git -C "$d" remote set-url origin "$u"
  expect "54$l rule 8c: origin form $u passes" 0 "structure: OK" "$d"
done
d="$TMP/form-alias/origin-form"
mkdir -p "$TMP/form-alias"
mv "$(fixture origin-form)" "$d"
git -C "$d" remote set-url origin 'git@prism-fetch-origin-form:o/origin-form.git'
git -C "$d" remote set-url --push origin 'git@github.com:o/origin-form.git'
expect "54e rule 8c: a read-only fetch alias passes (ADR-0028)" 0 "structure: OK" "$d"
git -C "$d" remote set-url origin 'git@prism-fetch-origin-form:o/oldrepo.git'
expect "54f rule 8c: an alias to another repository blocks" 1 "the origin remote is 'oldrepo'" "$d"

d="$(fixture h1-stale)"
sed -i '1s/.*/# oldrepo/' "$d/README.md"
expect "55 rule 8d: a stale README title blocks" 1 "README.md line 1 should be '# h1-stale', got '# oldrepo'" "$d"

d="$(fixture h1-line2)"
printf '\n# h1-line2\n' >"$d/README.md"
expect "56 rule 8d: the title on line 2 blocks" 1 "README.md line 1 should be '# h1-line2', got ''" "$d"

d="$(fixture py-missing)"
rm "$d/pyproject.toml"
expect "57 rule 8e: no pyproject.toml blocks" 1 "Required file missing: pyproject.toml" "$d"

d="$(fixture py-noname)"
printf '[project]\nversion = "1"\n' >"$d/pyproject.toml"
expect "58 rule 8e: no [project] name blocks" 1 "pyproject.toml has no [project] name" "$d"

d="$(fixture py-othertable)"
printf '[tool.x]\nname = "py-othertable"\n\n[project]\nversion = "1"\n' >"$d/pyproject.toml"
expect "59 rule 8e: a name in another table does not count" 1 "pyproject.toml has no [project] name" "$d"

d="$(fixture py-stale)"
printf '[project]\nname = "oldrepo"\n' >"$d/pyproject.toml"
expect "60 rule 8e: a stale name blocks" 1 "[project] name is 'oldrepo'; the PEP 503 form of repo 'py-stale' is 'py-stale'" "$d"

d="$(fixture Fx_Repo.Name)"
expect "61 rule 8e: PEP 503 normalization: Fx_Repo.Name and fx-repo-name agree" 0 "structure: OK" "$d"

d="$(fixture Fx_Repo.Other)"
printf '[project]\nname = "fx_repo.other"\nlicense = "MIT"\n' >"$d/pyproject.toml"
expect "62 rule 8e: an unnormalized spelling of the same name passes" 0 "structure: OK" "$d"

d="$(fixture lock-missing)"
rm "$d/uv.lock"
expect "63 rule 8f: no uv.lock blocks" 1 "Required file missing: uv.lock" "$d"

d="$(fixture lock-stale)"
sed -i 's/^name = "lock-stale"$/name = "oldrepo"/' "$d/uv.lock"
expect "64 rule 8f: a stale lock root blocks" 1 "uv.lock's root package is 'oldrepo', not 'lock-stale'" "$d"

d="$(fixture lock-noroot)"
printf '[[package]]\nname = "idna"\nsource = { registry = "https://example.invalid" }\n' >"$d/uv.lock"
expect "65 rule 8f: a lock with no editable root blocks" 1 "uv.lock has no editable root package" "$d"

d="$(fixture checkout-dev)"
setkey "$d" dev_checkout "~/other"
expect "66 rule 8g: dev_checkout ending in another name blocks" 1 "'dev_checkout' ends in 'other', not repo 'checkout-dev'" "$d"

d="$(fixture checkout-slash)"
setkey "$d" dev_checkout "~/checkout-slash/"
expect "67 rule 8g: dev_checkout with a trailing slash still compares its last segment" 0 "structure: OK" "$d"

d="$(fixture checkout-l7)"
sed -i '7s/.*/The checkout is elsewhere./' "$d/ORCHESTRATOR.md"
expect "68 rule 8g: ORCHESTRATOR.md line 7 may say anything now" 0 "structure: OK" "$d"

d="$(fixture checkout-moved)"
sed -i '1i The first line moved everything down.' "$d/ORCHESTRATOR.md"
expect "69 rule 8g: its lines may move, because none is cited by number" 0 "structure: OK" "$d"

d="$(fixture checkout-noorch)"
rm "$d/ORCHESTRATOR.md"
expect "70 rule 6: no ORCHESTRATOR.md blocks, a guard 8g used to give" 1 "Required file missing: ORCHESTRATOR.md" "$d"

adr() { # adr <dir> <status> <governs>
  printf -- '---\nid: "0001"\nstatus: %s\ngoverns: %s\n---\n\n# ADR-0001: Fixture\n' "$2" "$3" >"$1/docs/adr/0001-fixture.md"
}

d="$(fixture adr-gone)"
adr "$d" accepted '[gamma]'
expect "71 rule 8h: an accepted ADR governing no module blocks" 1 "0001-fixture.md is accepted but governs 'gamma'" "$d"

d="$(fixture adr-comment)"
adr "$d" 'accepted   # note' '[gamma]   # note'
expect "72 rule 8h: comments on the lines do not hide it" 1 "0001-fixture.md is accepted but governs 'gamma'" "$d"

d="$(fixture adr-some)"
adr "$d" accepted '[alpha, gamma]'
expect "73 rule 8h: one missing module of two blocks" 1 "governs 'gamma'" "$d"

d="$(fixture adr-ok)"
adr "$d" accepted '[alpha, beta]'
expect "74 rule 8h: accepted ADRs governing real modules pass" 0 "structure: OK" "$d"

d="$(fixture adr-all)"
adr "$d" accepted '[all]'
expect "75 rule 8h: governs [all] passes" 0 "structure: OK" "$d"

d="$(fixture adr-superseded)"
adr "$d" superseded '[gamma]'
expect "76 rule 8h: a superseded ADR is not in force" 0 "structure: OK" "$d"

d="$(fixture adr-proposed)"
adr "$d" proposed '[gamma]'
expect "77 rule 8h: a proposed ADR is not in force" 0 "structure: OK" "$d"

d="$(fixture adr-body)"
adr "$d" superseded '[alpha]'
printf 'status: accepted\ngoverns: [gamma]\n' >>"$d/docs/adr/0001-fixture.md"
expect "78 rule 8h: only the front matter counts" 0 "structure: OK" "$d"

d="$(fixture ledger-none)"
rm "$d/ledger/ledger-none.md"
expect "79 rule 8i: no ledger file blocks" 1 "ledger/ledger-none.md is missing" "$d"

d="$(fixture ledger-other)"
mv "$d/ledger/ledger-other.md" "$d/ledger/oldrepo.md"
expect "80 rule 8i: only an inherited ledger file blocks" 1 "ledger/ledger-other.md is missing" "$d"

d="$(fixture ph-typo)"
printf 'ssh <dev_hostname> now\n' >>"$d/ORCHESTRATOR.md"
expect "81 rule 8j: a placeholder that is no key blocks" 1 "ORCHESTRATOR.md uses the placeholder '<dev_hostname>'" "$d"

d="$(fixture ph-prism)"
printf 'on <orchestrator_laptop> now\n' >"$d/PRISM.md"
expect "82 rule 8j: PRISM.md too" 1 "PRISM.md uses the placeholder '<orchestrator_laptop>'" "$d"

d="$(fixture ph-downstream)"
printf 'use <chrome_id> now\n' >"$d/docs/DOWNSTREAM.md"
expect "83 rule 8j: docs/DOWNSTREAM.md too" 1 "docs/DOWNSTREAM.md uses the placeholder '<chrome_id>'" "$d"

d="$(fixture ph-setup)"
printf 'on <dev_machine> now\n' >"$d/INSTALL.md"
expect "83a rule 8j: INSTALL.md too" 1 "INSTALL.md uses the placeholder '<dev_machine>'" "$d"

d="$(fixture ph-holder)"
printf 'held by <copyright_owner> now\n' >"$d/docs/DOWNSTREAM.md"
expect "83b rule 8j: a copyright placeholder that is no key blocks" 1 "docs/DOWNSTREAM.md uses the placeholder '<copyright_owner>'" "$d"

d="$(fixture ph-ok)"
printf 'held by <copyright_holder>\n' >>"$d/ORCHESTRATOR.md"
printf 'ssh <dev_host> cd <dev_checkout>, --repo <repo>, <maintainer>, <chrome_profile>\n<context|impact|query> <arg> <new-repo> <basename of the origin remote>\n' >>"$d/ORCHESTRATOR.md"
expect "84 rule 8j: real keys and other <...> text pass" 0 "structure: OK" "$d"

d="$(fixture ph-removed)"
printf 'ssh <orchestrator_host> now\n' >>"$d/ORCHESTRATOR.md"
expect "84a rule 8j: a removed key's placeholder blocks" 1 "ORCHESTRATOR.md uses the placeholder '<orchestrator_host>'" "$d"

group_end rule8

# --- rule 9: no stray or stale name (ADR-0016) --------------------------------

d="$(fixture nine-host)"
printf 'ssh fxdevhost\n' >>"$d/AGENTS.md"
expect "85 rule 9: the dev host in a doc blocks" 1 "names 'fxdevhost'" "$d"

d="$(fixture nine-case)"
printf 'ssh FXDEVHOST\n' >>"$d/AGENTS.md"
expect "86 rule 9: any case blocks" 1 "names 'FXDEVHOST'" "$d"

d="$(fixture nine-script)"
printf '#!/bin/sh\n# measured on fxdevhost\n' >"$d/tools/prism/some-script.sh"
expect "87 rule 9: a comment in a script blocks, with file and line" 1 "tools/prism/some-script.sh:2 names 'fxdevhost'" "$d"

d="$(fixture nine-short)"
setkey "$d" dev_host Fxo
printf 'From Fxo run this.\n' >>"$d/AGENTS.md"
expect "88 rule 9: a short host name in its exact case blocks" 1 "names 'Fxo'" "$d"

d="$(fixture nine-short-lower)"
setkey "$d" dev_host Fxo
printf 'import fxo\nFXO fXo\n' >"$d/tools/prism/some.py"
expect "89 rule 9: a short name in another case passes" 0 "structure: OK" "$d"

d="$(fixture nine-word)"
printf 'fxdevhosts and myfxdevhost and fxdevhost_x\n' >>"$d/AGENTS.md"
expect "90 rule 9: a longer word containing the name passes" 0 "structure: OK" "$d"

d="$(fixture nine-orch)"
printf 'Fetch from ~/nine-orch today.\n' >>"$d/ORCHESTRATOR.md"
expect "91 rule 9: the checkout path in ORCHESTRATOR.md blocks, on any line" 1 "ORCHESTRATOR.md:8 names '~/nine-orch'" "$d"

d="$(fixture nine-orch-other)"
printf 'Fetch from ~/nine-orch-other today.\n' >"$d/PRISM.md"
expect "92 rule 9: the checkout path in another doc blocks" 1 "PRISM.md:1 names '~/nine-orch-other'" "$d"

d="$(fixture nine-devpath)"
printf 'cd ~/nine-devpath\n' >>"$d/AGENTS.md"
expect "93 rule 9: the dev checkout blocks" 1 "names '~/nine-devpath'" "$d"

d="$(fixture nine-chrome)"
printf 'Use the Fx Profile window.\n' >>"$d/AGENTS.md"
expect "94 rule 9: the Chrome profile blocks" 1 "names 'Fx Profile'" "$d"

d="$(fixture nine-person)"
printf 'Fxfirst reviews this.\n' >>"$d/AGENTS.md"
expect "95 rule 9: one word of the maintainer's name blocks" 1 "names 'Fxfirst'" "$d"

d="$(fixture nine-person-last)"
printf 'Ask Fxlast.\n' >>"$d/AGENTS.md"
expect "96 rule 9: the other word too" 1 "names 'Fxlast'" "$d"

vocab_fixture() { # vocab_fixture <name> <prose line>: maintainer MT_NAME, its credit, and one prose line
  local t
  t="$(fixture "$1")"
  setkey "$t" maintainer "$MT_NAME"
  sed -i "s/^Created by .*/Created by ${MT_NAME}./" "$t/README.md"
  printf '%s\n' "$2" >>"$t/AGENTS.md"
  printf '%s' "$t"
}

d="$(vocab_fixture nine-vocab 'run the test and mark it.')"
expect "96a rule 9: a maintainer word the prose uses in lowercase is vocabulary" 0 "structure: OK" "$d"

d="$(vocab_fixture nine-vocab-phrase 'run the test and mark it.')"
printf '%s reviews this.\n' "$MT_NAME" >>"$d/AGENTS.md"
expect "96b rule 9: the full name as a phrase still blocks" 1 "names '${MT_NAME}'" "$d"

d="$(vocab_fixture nine-vocab-phrase-case 'run the test and mark it.')"
printf 'ask %s.\n' "$MT_LOWER" >>"$d/PRISM.md"
expect "96c rule 9: the phrase in any case blocks" 1 "PRISM.md:1 names '${MT_LOWER}'" "$d"

d="$(vocab_fixture nine-vocab-start 'run the test and mark it.')"
printf 'Test the build. Mark it done.\n' >>"$d/AGENTS.md"
expect "96d rule 9: vocabulary in its written case, as a sentence starts, passes" 0 "structure: OK" "$d"

d="$(vocab_fixture nine-vocab-one 'run the test.')"
printf '%s reviews this.\n' "$MT_FIRST" >>"$d/AGENTS.md"
expect "96e rule 9: a word the prose never uses in lowercase still blocks alone" 1 "names '${MT_FIRST}'" "$d"

d="$(fixture nine-vocab-fx)"
printf 'run the test and mark it.\nFxfirst reviews this.\n' >>"$d/AGENTS.md"
expect "96f rule 9: Fxfirst alone still blocks beside unrelated vocabulary" 1 "names 'Fxfirst'" "$d"

d="$(fixture nine-repo)"
printf 'nine-repo keeps the same loop.\n' >>"$d/README.md"
expect "97 rule 9: the repo name in prose blocks" 1 "README.md:6 names 'nine-repo'" "$d"

d="$(fixture Nine-Dist)"
printf 'see nine-dist here\n' >>"$d/AGENTS.md"
expect "98 rule 9: the PEP 503 form in prose blocks" 1 "names 'nine-dist'" "$d"

d="$(fixture nine-twice)"
printf 'query --repo nine-twice, then read nine-twice again\n' >>"$d/AGENTS.md"
expect "99 rule 9: a second mention on an allowed line blocks" 1 "names 'nine-twice'" "$d"

d="$(fixture nine-otherdoc)"
printf 'query --repo nine-otherdoc\n' >"$d/docs/notes.md"
expect "100 rule 9: --repo in a doc rule 7 does not read blocks" 1 "docs/notes.md:1 names" "$d"

d="$(fixture nine-h1)"
printf '# nine-h1\n' >"$d/PRISM.md"
expect "101 rule 9: the README's allowance does not cover another file" 1 "PRISM.md:1 names 'nine-h1'" "$d"

d="$(fixture nine-h1-line)"
printf '# nine-h1-line\n' >>"$d/README.md"
expect "102 rule 9: the title allowance covers line 1 only" 1 "README.md:6 names" "$d"

d="$(fixture nine-ok)"
printf '\n![nine-ok](docs/nine-ok-logo.png)\n' >>"$d/README.md"
printf 'x' >"$d/docs/nine-ok-logo.png"
sed -i '/^\[project\]/a description = "nine-ok - a fixture"' "$d/pyproject.toml"
expect "103 rule 9: every allowed position together passes" 0 "structure: OK" "$d"

d="$(fixture nine-logo-none)"
printf '\n![nine-logo-none](docs/nine-logo-none-logo.png)\n' >>"$d/README.md"
expect "104 rule 9: a logo line with no file blocks" 1 "README.md:7 names" "$d"

d="$(fixture nine-logo-alt)"
printf '\n![The nine-logo-alt logo](docs/nine-logo-alt-logo.png)\n' >>"$d/README.md"
printf 'x' >"$d/docs/nine-logo-alt-logo.png"
expect "105 rule 9: a logo line in another form blocks" 1 "README.md:7 names" "$d"

d="$(fixture nine-desc-stale)"
sed -i '/^\[project\]/a description = "oldrepo - a fixture"' "$d/pyproject.toml"
expect "106 rule 9: a stale name in the description blocks" 1 "pyproject.toml:2 names 'oldrepo'" "$d"

d="$(fixture nine-history)"
printf 'fxdevhost oldrepo Fxfirst\n' | tee "$d/docs/adr/0009-history.md" "$d/ledger/oldrepo.md" "$d/docs/ROADMAP.md" "$d/LICENSE" >/dev/null
printf '%s\n' "$FXNOTICE" >>"$d/LICENSE"
sed -i 's/^license = "MIT"$/license = "LicenseRef-Fx"/' "$d/pyproject.toml"
sed -i 's/^License: MIT\./License: LicenseRef-Fx./' "$d/README.md"
printf -- '---\nstatus: proposed\ngoverns: [all]\n---\nfxdevhost\n' >"$d/docs/adr/0009-history.md"
expect "107 rule 9: ADR files, inherited ledgers, the ROADMAP and LICENSE are history" 0 "structure: OK" "$d"

d="$(fixture nine-ledger-readme)"
printf 'In this clone that resolves to nine-ledger-readme.\n' >"$d/ledger/README.md"
expect "108 rule 9: ledger/README.md is scanned" 1 "ledger/README.md:1 names" "$d"

d="$(fixture nine-adr-readme)"
printf 'nine-adr-readme uses ADRs.\n' >"$d/docs/adr/README.md"
expect "109 rule 9: docs/adr/README.md prose is scanned" 1 "docs/adr/README.md:1 names" "$d"

d="$(fixture nine-adr-row)"
printf '| [0001](0001-oldrepo-thing.md) | oldrepo thing | Accepted |\n' >"$d/docs/adr/README.md"
expect "110 rule 9: an ADR Index row is history" 0 "structure: OK" "$d"

d="$(fixture nine-template)"
printf 'oldrepo\n' >"$d/docs/adr/template.md"
expect "111 rule 9: docs/adr/template.md is scanned" 1 "docs/adr/template.md:1 names 'oldrepo'" "$d"

# The public bootstrap command stays literal in README, including in a copy.
# Build its inherited name from parts so this test's own source is not a hit.
PUBLIC_TEMPLATE_REPO='Gup''Py-PRISM'
PUBLIC_DEST='my-''project'
PUBLIC_BOOTSTRAP="git clone https://github.com/justinbodnar/${PUBLIC_TEMPLATE_REPO}.git ${PUBLIC_DEST}"
PUBLIC_CD="cd ${PUBLIC_DEST}"
bootstrap_fixture() {
  local t
  t="$(fixture "$1")"
  setkey "$t" inherited_names "oldrepo oldhost alpha $PUBLIC_TEMPLATE_REPO"
  printf '%s' "$t"
}

d="$(bootstrap_fixture nine-bootstrap)"
printf '%s\n' "$PUBLIC_BOOTSTRAP" >>"$d/README.md"
expect "111a rule 9: the exact public bootstrap command in a copy's README passes" 0 "structure: OK" "$d"

d="$(bootstrap_fixture nine-bootstrap-private)"
printf 'git clone https://github.com/private-owner/%s.git %s\n' "$PUBLIC_TEMPLATE_REPO" "$PUBLIC_DEST" >>"$d/README.md"
expect "111b rule 9: a different owner URL is not a public-bootstrap allowance" 1 "README.md:6 names '$PUBLIC_TEMPLATE_REPO'" "$d"

d="$(bootstrap_fixture nine-bootstrap-extra)"
printf '%s oldhost\n' "$PUBLIC_BOOTSTRAP" >>"$d/README.md"
expect "111c rule 9: extra inherited data on the bootstrap line blocks" 1 "README.md:6 names" "$d"

d="$(bootstrap_fixture nine-bootstrap-otherdoc)"
printf '%s\n' "$PUBLIC_BOOTSTRAP" >"$d/PRISM.md"
expect "111d rule 9: the bootstrap allowance applies only to README" 1 "PRISM.md:1 names '$PUBLIC_TEMPLATE_REPO'" "$d"

d="$(bootstrap_fixture nine-bootstrap-near)"
printf '%s-extra\n' "$PUBLIC_BOOTSTRAP" >>"$d/README.md"
expect "111e rule 9: a near-match command is still scanned" 1 "README.md:6 names '$PUBLIC_TEMPLATE_REPO'" "$d"

d="$(bootstrap_fixture "$PUBLIC_DEST")"
BOOTSTRAP_README="$(cat "$d/README.md")"
printf '%s\n%s\n%s\n' "$BOOTSTRAP_README" "$PUBLIC_BOOTSTRAP" "$PUBLIC_CD" >"$d/README.md"
expect "111f rule 9: the exact bootstrap pair passes for its advertised destination" 0 "structure: OK" "$d"

printf '%s\n%s\n' "$BOOTSTRAP_README" "$PUBLIC_CD" >"$d/README.md"
expect "111g rule 9: a standalone change-directory command is still scanned" 1 "README.md:6 names '$PUBLIC_DEST'" "$d"

printf '%s\n%s\n%s extra\n' "$BOOTSTRAP_README" "$PUBLIC_BOOTSTRAP" "$PUBLIC_CD" >"$d/README.md"
expect "111h rule 9: extra text on the change-directory line blocks" 1 "README.md:7 names '$PUBLIC_DEST'" "$d"

printf '%s\ngit clone https://github.com/private-owner/%s.git %s\n%s\n' "$BOOTSTRAP_README" "$PUBLIC_TEMPLATE_REPO" "$PUBLIC_DEST" "$PUBLIC_CD" >"$d/README.md"
expect "111i rule 9: a private URL cannot authorize the following directory line" 1 "README.md:7 names '$PUBLIC_DEST'" "$d"

printf '%s\n%s\n\n%s\n' "$BOOTSTRAP_README" "$PUBLIC_BOOTSTRAP" "$PUBLIC_CD" >"$d/README.md"
expect "111j rule 9: the directory line must immediately follow the clone" 1 "README.md:8 names '$PUBLIC_DEST'" "$d"

printf '%s\n' "$BOOTSTRAP_README" >"$d/README.md"
printf '%s\n%s\n' "$PUBLIC_BOOTSTRAP" "$PUBLIC_CD" >"$d/PRISM.md"
expect "111k rule 9: the exact pair in another document is still scanned" 1 "PRISM.md:2 names '$PUBLIC_DEST'" "$d"
printf 'General workflow.\n' >"$d/PRISM.md"

printf '%s\n%s\n%s\nProject: %s.\n' "$BOOTSTRAP_README" "$PUBLIC_BOOTSTRAP" "$PUBLIC_CD" "$PUBLIC_DEST" >"$d/README.md"
expect "111l rule 9: unrelated project prose after the pair is still scanned" 1 "README.md:8 names '$PUBLIC_DEST'" "$d"

printf '%s\n%s-extra\n%s\n' "$BOOTSTRAP_README" "$PUBLIC_BOOTSTRAP" "$PUBLIC_CD" >"$d/README.md"
expect "111m rule 9: a near-match clone cannot authorize the directory line" 1 "README.md:7 names '$PUBLIC_DEST'" "$d"

d="$(fixture nine-ignored)"
printf '*.ignored\n' >>"$d/.gitignore"
printf 'fxdevhost\n' >"$d/notes.ignored"
expect "112 rule 9: an ignored file does not count" 0 "structure: OK" "$d"

d="$(fixture nine-untracked)"
printf 'fxdevhost\n' >"$d/notes.txt"
expect "113 rule 9: an untracked file counts" 1 "notes.txt:1 names" "$d"

d="$(fixture nine-tracked)"
printf 'fxdevhost\n' >"$d/notes.txt"
git -C "$d" add notes.txt
expect "114 rule 9: a staged file counts" 1 "notes.txt:1 names" "$d"

d="$(fixture nine-binary)"
printf 'fxdevhost\0binary\n' >"$d/docs/blob.bin"
expect "115 rule 9: a binary file does not count" 0 "structure: OK" "$d"

d="$(fixture nine-space)"
printf 'fxdevhost\n' >"$d/docs/a file.md"
expect "116 rule 9: a file name with a space is scanned" 1 "docs/a file.md:1 names" "$d"

d="$(fixture nine-stale)"
printf 'Built from oldrepo.\n' >>"$d/AGENTS.md"
expect "117 rule 9: an inherited name blocks: the half-done rename" 1 "names 'oldrepo'" "$d"

d="$(fixture nine-stale-host)"
printf 'ssh oldhost\n' >>"$d/AGENTS.md"
expect "118 rule 9: an inherited host blocks after a machine change" 1 "names 'oldhost'" "$d"

d="$(fixture nine-module-current)"
printf 'The alpha module, in `alpha`.\n' >>"$d/AGENTS.md"
expect "119 rule 9: an inherited name that is a current module passes" 0 "structure: OK" "$d"

d="$(fixture nine-sample-dirs)"
printf 'fxdevhost nine-sample-dirs\n' >>"$d/src/alpha/README.md"
printf 'fxdevhost\n' >"$d/tests/alpha/note.txt"
expect "120 rule 9: the sample module's own src/ and tests/ are not scanned" 0 "structure: OK" "$d"

d="$(fixture nine-other-module)"
printf 'fxdevhost\n' >>"$d/src/beta/README.md"
expect "121 rule 9: any other module is scanned" 1 "src/beta/README.md:4 names 'fxdevhost'" "$d"

d="$(fixture nine-module-gone)"
sed -i '/^- `alpha`/d' "$d/AGENTS.md"
rm -rf "$d/src/alpha" "$d/tests/alpha"
printf 'The alpha package.\n' >>"$d/README.md"
expect "122 rule 9: once the module is gone its name is stale" 1 "README.md:6 names 'alpha'" "$d"

d="$(fixture nine-module-renamed)"
mv "$d/src/alpha" "$d/src/gamma"
mv "$d/tests/alpha" "$d/tests/gamma"
printf '# gamma Module\n\nCopied from alpha.\n' >"$d/src/gamma/README.md"
sed -i 's/^- `alpha`.*/- `gamma` — renamed./' "$d/AGENTS.md"
expect "123 rule 9: a renamed module's files are scanned" 1 "src/gamma/README.md:3 names" "$d"

d="$(fixture nine-all)"
printf 'one fxdevhost\n' >"$d/docs/one.md"
printf 'two fxdevhost\n' >"$d/docs/two.md"
printf 'three fxdevhost\n' >"$d/docs/three.md"
expect "124 rule 9: every hit is reported in one run" 1 "Total structure errors: 3" "$d"

d="$(fixture nine-rule7-still)"
sed -i 's/--repo nine-rule7-still/--repo Other/' "$d/AGENTS.md"
expect "125 rule 7 still fires beside the new rules" 1 "AGENTS.md says --repo 'Other'" "$d"

d="$(fixture beta)"
expect "128 rule 9: a repo named for its module passes: the module is not a stray name" 0 "structure: OK" "$d"
mv "$d" "$TMP/beta-128"

d="$(fixture Beta)"
expect "129 rule 9: so does one that differs only in case" 0 "structure: OK" "$d"

d="$(fixture beta)"
printf 'ssh fxdevhost\n' >>"$d/AGENTS.md"
expect "130 rule 9: such a repo still blocks a stray host" 1 "names 'fxdevhost'" "$d"
mv "$d" "$TMP/beta-130"

d="$(fixture beta)"
printf 'Built from oldrepo.\n' >>"$d/AGENTS.md"
expect "131 rule 9: and a stale inherited name" 1 "names 'oldrepo'" "$d"
mv "$d" "$TMP/beta-131"

d="$(fixture beta)"
printf 'cd ~/beta\n' >>"$d/AGENTS.md"
expect "132 rule 9: and its checkout" 1 "names '~/beta'" "$d"

group_end rule9

# --- rule 8k: the license (ADR-0018) --------------------------------------------

# The fixture's text with SPDX's own notice line must hash to SPDX's published file.
SPDX_SHA="$(mit_text 'Copyright (c) <year> <copyright holders>' | sha256sum | cut -d' ' -f1)"
if [ "$SPDX_SHA" = b05785f9f18e6716bab63424b11454513b9943a222595b70411009202fc592b5 ]; then
  pass "133 this test's text is the SPDX MIT file, v3.29.0, byte for byte"
else
  fail "133 this test's text is the SPDX MIT file, v3.29.0, byte for byte: got $SPDX_SHA"
fi

d="$(fixture lic-holder-key)"
setkey "$d" copyright_holder "Other Holder"
expect "134 rule 8k: a holder the notice does not name blocks" 1 "LICENSE has no line 'Copyright (c) <year> Other Holder'" "$d"

d="$(fixture lic-holder-line)"
sed -i '3s/.*/Copyright (c) 2026 Other Holder/' "$d/LICENSE"
expect "135 rule 8k: a notice naming another holder blocks" 1 "LICENSE has no line 'Copyright (c) <year> Fx Holder LLC'" "$d"

d="$(fixture lic-holder-more)"
sed -i '3s/$/ and Others/' "$d/LICENSE"
expect "136 rule 8k: more text after the holder's name blocks" 1 "LICENSE has no line" "$d"

d="$(fixture lic-noyear)"
sed -i '3s/.*/Copyright (c) Fx Holder LLC/' "$d/LICENSE"
expect "137 rule 8k: a notice with no year blocks" 1 "LICENSE has no line" "$d"

d="$(fixture lic-reword)"
sed -i 's/free of charge/for a fee/' "$d/LICENSE"
expect "138 rule 8k: one changed phrase in the text blocks" 1 "LICENSE is not the SPDX MIT text" "$d"

d="$(fixture lic-cut)"
sed -i '/^The above copyright notice/,/^portions of the Software\.$/d' "$d/LICENSE"
expect "139 rule 8k: a removed condition blocks" 1 "LICENSE is not the SPDX MIT text" "$d"

d="$(fixture lic-crlf)"
sed -i 's/$/\r/' "$d/LICENSE"
expect "140 rule 8k: CRLF line ends block" 1 "LICENSE is not the SPDX MIT text" "$d"

d="$(fixture lic-nonl)"
truncate -s -1 "$d/LICENSE"
expect "141 rule 8k: no final newline blocks" 1 "LICENSE is not the SPDX MIT text" "$d"

d="$(fixture lic-extra)"
printf '\nAlso, do not use this for evil.\n' >>"$d/LICENSE"
expect "142 rule 8k: an added term blocks" 1 "LICENSE is not the SPDX MIT text" "$d"

d="$(fixture lic-rewrap)"
{ mit_text "$FXNOTICE" | sed -n 1,5p; mit_text "$FXNOTICE" | sed -n '6,$p' | fold -s -w 72; } >"$d/LICENSE"
expect "143 rule 8k: the same words wrapped differently block" 1 "LICENSE is not the SPDX MIT text" "$d"

d="$(fixture lic-moved)"
{ mit_text "$FXNOTICE" | sed 3d; printf '%s\n' "$FXNOTICE"; } >"$d/LICENSE"
expect "144 rule 8k: a notice moved below the text blocks" 1 "LICENSE is not the SPDX MIT text" "$d"

d="$(fixture lic-hidden)"
mit_text "$FXNOTICE" >"$d/LICENSE"
printf 'Copyright (c) 2026 Extra Term\n' >>"$d/LICENSE"
expect "145 rule 8k: a notice-shaped line after the text blocks" 1 "LICENSE is not the SPDX MIT text" "$d"

d="$(fixture lic-two)"
mit_text "$FXNOTICE" 'Copyright (c) 2027 Fx Downstream Inc.' >"$d/LICENSE"
expect "146 rule 8k: a copy's own notice beside the inherited one passes" 0 "structure: OK" "$d"

d="$(fixture lic-range)"
mit_text 'Copyright (c) 2026-2027 Fx Holder LLC' >"$d/LICENSE"
expect "147 rule 8k: a year range passes" 0 "structure: OK" "$d"

d="$(fixture lic-py-none)"
sed -i '/^license = /d' "$d/pyproject.toml"
expect "148 rule 8k: no [project] license blocks" 1 "pyproject.toml has no [project] license" "$d"

d="$(fixture lic-py-table)"
sed -i 's/^license = .*/license = { text = "MIT" }/' "$d/pyproject.toml"
expect "149 rule 8k: the deprecated table form blocks" 1 "pyproject.toml has no [project] license" "$d"

d="$(fixture lic-py-other)"
printf '[project]\nname = "lic-py-other"\n\n[tool.x]\nlicense = "MIT"\n' >"$d/pyproject.toml"
expect "150 rule 8k: a license in another table does not count" 1 "pyproject.toml has no [project] license" "$d"

d="$(fixture lic-py-mismatch)"
sed -i 's/^license = .*/license = "Apache-2.0"/' "$d/pyproject.toml"
sed -i 's/^License: MIT\./License: Apache-2.0./' "$d/README.md"
expect "151 rule 8k: MIT text under another license field blocks" 1 'LICENSE is the MIT text, but pyproject.toml says license = "Apache-2.0"' "$d"

d="$(fixture lic-relicense)"
sed -i 's/^license = .*/license = "LicenseRef-Fx"/' "$d/pyproject.toml"
sed -i 's/^License: MIT\./License: LicenseRef-Fx./' "$d/README.md"
{ printf 'Fx Terms\n\n%s\n\nAll rights reserved.\n\n' "$FXNOTICE"; mit_text 'Copyright (c) 2026 Fx Upstream'; } >"$d/LICENSE"
expect "152 rule 8k: a relicense naming the holder, with the base's text kept, passes" 0 "structure: OK" "$d"

d="$(fixture lic-relicense-noholder)"
sed -i 's/^license = .*/license = "LicenseRef-Fx"/' "$d/pyproject.toml"
sed -i 's/^License: MIT\./License: LicenseRef-Fx./' "$d/README.md"
printf 'Fx Terms\n\nAll rights reserved.\n' >"$d/LICENSE"
expect "153 rule 8k: a relicense without the holder's notice blocks" 1 "LICENSE has no line" "$d"

group_end rule8k

# --- rule 8l and rule 9: the README's license line and credit (ADR-0018) ----------

d="$(fixture rd-license)"
sed -i 's/^License: MIT\./License: Apache-2.0./' "$d/README.md"
expect "154 rule 8l: a README stating another license blocks" 1 "README.md has no line 'License: MIT." "$d"

d="$(fixture rd-credit-none)"
sed -i '/^Created by /d' "$d/README.md"
expect "155 rule 8l: no credit line blocks" 1 "README.md should have the line 'Created by Fxfirst Fxlast.' exactly once, found 0" "$d"

d="$(fixture rd-credit-altered)"
sed -i 's/^Created by .*/Created by Someone Else./' "$d/README.md"
expect "156 rule 8l: a credit naming someone else blocks" 1 "exactly once, found 0" "$d"

d="$(fixture rd-credit-more)"
sed -i 's/^Created by .*/Created by Fxfirst Fxlast and friends./' "$d/README.md"
expect "157 rule 9: a credit with more text gets no allowance" 1 "README.md:5 names" "$d"

d="$(fixture rd-credit-case)"
sed -i 's/^Created by .*/created by fxfirst fxlast./' "$d/README.md"
expect "158 rule 9: a credit in another case gets no allowance" 1 "README.md:5 names" "$d"

d="$(fixture rd-credit-twice)"
printf 'Created by Fxfirst Fxlast.\n' >>"$d/README.md"
expect "159 rule 8l: the exact credit twice blocks" 1 "exactly once, found 2" "$d"

d="$(fixture rd-second-mention)"
printf 'Ask Fxfirst Fxlast.\n' >>"$d/README.md"
expect "160 rule 9: a second line naming the maintainer in README.md blocks" 1 "README.md:6 names" "$d"

d="$(fixture rd-elsewhere)"
printf 'Created by Fxfirst Fxlast.\n' >>"$d/AGENTS.md"
expect "161 rule 9: the credit's allowance does not cover another file" 1 "AGENTS.md" "$d"

d="$(fixture rd-stale-credit)"
setkey "$d" maintainer "Fxnew Person"
expect "162 rule 8l: a new maintainer with the old credit blocks" 1 "'Created by Fxnew Person.' exactly once, found 0" "$d"

d="$(fixture nine-holder)"
printf 'Owned by Fx Holder LLC.\n' >>"$d/AGENTS.md"
expect "163 rule 9: the holder's name in a doc blocks" 1 "names 'Fx Holder LLC'" "$d"

d="$(fixture nine-holder-readme)"
printf 'Owned by fx holder llc.\n' >>"$d/README.md"
expect "164 rule 9: in the README too, any case" 1 "names 'fx holder llc'" "$d"

group_end rule8l

# --- rule 8m: the ADR namespace (ADR-0046) --------------------------------------
# The fixture is a copy: its repo is not one of inherited_names, and its namespace is fxns.
nsadr() { # nsadr <dir> <id> <status> <governs>: an ADR file named for the id
  printf -- '---\nid: "%s"\nstatus: %s\ngoverns: %s\n---\n\n# ADR-%s: Fixture\n' "$2" "$3" "$4" "$2" >"$1/docs/adr/$2-fixture.md"
}
d="$(fixture ns-ok)"
nsadr "$d" fxns-0001 accepted '[alpha]'
expect "8m01 rule 8m: a copy's own ADR in its adr_namespace passes" 0 "structure: OK" "$d"
d="$(fixture ns-unset)"
setkey "$d" adr_namespace ""
expect "8m02 rule 8m: a copy with no adr_namespace blocks" 1 "this copy has no 'adr_namespace'" "$d"
d="$(fixture ns-nokey)"
sed -i '/^adr_namespace = /d' "$d/$ID"
expect "8m03 rule 8a: a missing adr_namespace key blocks, though it may be empty" 1 "is missing the key 'adr_namespace'" "$d"
d="$(fixture ns-template)"
setkey "$d" inherited_names "oldrepo oldhost alpha ns-template"
expect "8m04 rule 8m: the template, whose repo is an inherited name, with an adr_namespace blocks" 1 \
  "this is the template, whose adr_namespace is empty" "$d"
setkey "$d" adr_namespace ""
expect "8m05 rule 8m: ... and with both keys empty it passes" 0 "structure: OK" "$d"
setkey "$d" adr_migrated "0006:fxns-0001"
expect "8m06 rule 8m: ... but the template's adr_migrated set blocks" 1 "the template's 'adr_migrated' is empty" "$d"
odd=""
i=0
for bad in Fxns f 1fxns fx-ns abcdefghijklmnopq "$(printf 'fx\xd9\xa1')"; do
  i=$((i + 1))
  d="$(fixture "ns-bad-$i")"
  setkey "$d" adr_namespace "$bad"
  out="$(bash "$CHECK" "$d" 2>&1)"
  [ "$?" -eq 1 ] && grep -qF "'adr_namespace' must match ^[a-z][a-z0-9]{1,15}\$, got '$bad'" <<<"$out" || odd="$odd [$bad]"
done
if [ -z "$odd" ]; then
  pass "8m07 rule 8m: an uppercase, one-letter, digit-first, hyphenated, 17-character or non-ASCII-digit adr_namespace blocks"
else
  fail "8m07 rule 8m: these adr_namespace values did not block as they should:$odd"
fi
d="$(fixture ns-moved)"
nsadr "$d" fxns-0001 proposed '[alpha]'
setkey "$d" adr_namespace fxnew
expect "8m08 rule 8m: changing adr_namespace once an ADR is in it blocks" 1 \
  "docs/adr/fxns-0001-fixture.md is in the namespace 'fxns', but tools/prism/project.toml says adr_namespace 'fxnew'" "$d"
d="$(fixture ns-migrated)"
nsadr "$d" fxns-0001 proposed '[alpha]'
nsadr "$d" fxns-0002 proposed '[alpha]'
setkey "$d" adr_migrated "0006:fxns-0001 0007:fxns-0002"
expect "8m09 rule 8m: a well-formed adr_migrated, each pair naming its moved file, passes" 0 "structure: OK" "$d"
setkey "$d" adr_migrated "0006:other-0001"
expect "8m10 rule 8m: an adr_migrated outside adr_namespace blocks" 1 "'adr_migrated' must be NNNN:fxns-NNNN pairs" "$d"
setkey "$d" adr_migrated "0006:fxns-0001 0008:fxns-0003"
expect "8m10b rule 8m: a pair naming no moved file blocks" 1 "adr_migrated moved an ADR to fxns-0003, but docs/adr/ has 0 files for it, not one" "$d"
d="$(fixture ns-governs)"
nsadr "$d" fxns-0001 accepted '[gamma]'
expect "8m11 rule 8h: an accepted namespaced ADR governing no module blocks" 1 "fxns-0001-fixture.md is accepted but governs 'gamma'" "$d"
d="$(fixture nsname)"
setkey "$d" adr_namespace nsname
nsadr "$d" nsname-0001 proposed '[alpha]'
printf '# ADRs\n\n## Index\n\n| [nsname-0001](nsname-0001-fixture.md) | nsname module | Proposed |\n' >"$d/docs/adr/README.md"
printf '\nGoverned by ADR-nsname-0001.\n' >>"$d/src/beta/README.md"
expect "8m12 rule 9: where adr_namespace is the repo's name, an ADR id and an Index row naming it pass" 0 "structure: OK" "$d"
printf '\nThe nsname project.\n' >>"$d/src/beta/README.md"
expect "8m13 rule 9: ... but the name alone still blocks" 1 "src/beta/README.md:7 names 'nsname'" "$d"
group_end rule8m

# --- rule 10: the auto-loaded budget and the moved rules' pointers (ADR-0021) ----

BUDGET=16384

# pad <file> <bytes>: grow a file to exactly that many bytes of plain text.
pad() {
  local have
  have="$(wc -c <"$1")"
  head -c "$(($2 - have))" /dev/zero | tr '\0' 'x' >>"$1"
}
# big <file>: create a file holding the whole budget, parents included.
big() {
  mkdir -p "$(dirname "$1")"
  head -c "$BUDGET" /dev/zero | tr '\0' 'y' >"$1"
}
# replace_text <file> <fixed-string> <replacement>: replace every occurrence.
replace_text() {
  local body
  body="$(
    cat "$1"
    printf x
  )"
  body="${body%x}"
  printf '%s' "${body//"$2"/"$3"}" >"$1"
}

d="$(fixture b10-at)"
pad "$d/AGENTS.md" "$BUDGET"
expect "165 rule 10a: AGENTS.md exactly at the budget passes" 0 "structure: OK" "$d"

d="$(fixture b10-over)"
pad "$d/AGENTS.md" $((BUDGET + 1))
expect "166 rule 10a sabotage: an AGENTS.md one byte over the budget blocks" 1 "total 16385 bytes, over the 16384-byte budget" "$d"

d="$(fixture b10-pretrim)"
pad "$d/AGENTS.md" 30875
expect "167 rule 10a sabotage: the size AGENTS.md had before its trim blocks" 1 "total 30875 bytes, over the 16384-byte budget" "$d"

d="$(fixture b10-longlines)"
for _ in 1 2 3 4 5 6 7 8 9 10; do
  printf '%01700d\n' 0 >>"$d/AGENTS.md"
done
expect "168 rule 10a: the unit is bytes, so a few very long lines block" 1 "over the 16384-byte budget" "$d"

d="$(fixture b10-multibyte)"
head -c 8200 /dev/zero | tr '\0' 'e' | sed 's/e/é/g' >>"$d/AGENTS.md"
expect "169 rule 10a: the unit is bytes, so 8,200 two-byte characters block" 1 "over the 16384-byte budget" "$d"

d="$(fixture b10-sum)"
pad "$d/AGENTS.md" $((BUDGET - 4))
printf 'A small file.\n' >"$d/CLAUDE.md"
expect "170a rule 10a: a small CLAUDE.md tipping the sum blocks and is named" 1 "CLAUDE.md = 14" "$d"
expect "170b rule 10a: AGENTS.md is named beside it" 1 "AGENTS.md = 16380" "$d"

i=0
for f in AGENTS.override.md GEMINI.md .cursorrules .claude/rules/x.md .cursor/rules/x.mdc .github/copilot-instructions.md \
  src/alpha/AGENTS.md src/alpha/.claude/rules/y.md; do
  i=$((i + 1))
  d="$(fixture "b10-name-$i")"
  big "$d/$f"
  expect "171.$i rule 10a: $f counts" 1 "$f = $BUDGET" "$d"
done

d="$(fixture b10-local)"
printf 'CLAUDE.local.md\n' >>"$d/.gitignore"
big "$d/CLAUDE.local.md"
expect "172 rule 10a: a gitignored CLAUDE.local.md counts, because an agent loads it" 1 "CLAUDE.local.md = $BUDGET" "$d"

d="$(fixture b10-symlink)"
mv "$d/AGENTS.md" "$TMP/b10-symlink-target.md"
pad "$TMP/b10-symlink-target.md" $((BUDGET + 1))
ln -s "$TMP/b10-symlink-target.md" "$d/AGENTS.md"
expect "173 rule 10a: a symlinked AGENTS.md counts at its target's size" 1 "AGENTS.md = 16385" "$d"

d="$(fixture b10-dangling)"
ln -s "$TMP/no-such-file" "$d/CLAUDE.md"
expect "174 rule 10a: a dangling CLAUDE.md symlink blocks" 1 "CLAUDE.md is an auto-loaded instruction file that cannot be read" "$d"

d="$(fixture b10-unreadable)"
big "$d/CLAUDE.md"
chmod 000 "$d/CLAUDE.md"
expect "175 rule 10a: an unreadable auto-loaded file blocks" 1 "CLAUDE.md is an auto-loaded instruction file that cannot be read" "$d"
chmod 644 "$d/CLAUDE.md"

d="$(fixture b10-sealed)"
mkdir "$d/sealed"
chmod 000 "$d/sealed"
expect "176 rule 10a: a directory the search cannot read blocks" 1 "could not read every directory" "$d"
chmod 755 "$d/sealed"

i=0
for f in .venv/AGENTS.md node_modules/pkg/AGENTS.md .codegraph/CLAUDE.md src/__pycache__/GEMINI.md .prism/sessions/x/AGENTS.md; do
  i=$((i + 1))
  d="$(fixture "b10-pruned-$i")"
  big "$d/$f"
  expect "177.$i rule 10a: $f is pruned and does not count" 0 "structure: OK" "$d"
done

# The prune matches the whole name, so a lookalike still counts.
d="$(fixture b10-prism-lookalike)"
big "$d/.prism-lookalike/AGENTS.md"
expect "177.6 rule 10a: .prism-lookalike/AGENTS.md still counts" 1 "over the 16384-byte budget" "$d"

# Sabotage for 177.5: the same tree against a copy of the check with the prune removed.
d="$(fixture b10-prism-noprune)"
big "$d/.prism/sessions/x/AGENTS.md"
noprune="$TMP/check-structure-noprune.sh"
sed 's/ -o -name \.prism \\) -prune/ \\) -prune/' "$CHECK" >"$noprune"
out="$(bash "$noprune" "$d" 2>&1)"
rc=$?
if ! cmp -s "$CHECK" "$noprune" && [ "$rc" -eq 1 ] && grep -qF "over the 16384-byte budget" <<<"$out"; then
  pass "177.7 rule 10a sabotage: without the prune, the tree 177.5 passes blocks"
else
  fail "177.7 rule 10a sabotage: without the prune, the tree 177.5 passes blocks (exit $rc)"
  printf '%s\n' "$out" | sed 's/^/        /'
fi

d="$(fixture b10-ondemand)"
pad "$d/docs/GATES.md" 40000
expect "178 rule 10a: a large on-demand doc is outside the budget" 0 "structure: OK" "$d"

d="$(fixture b10-import)"
printf 'See @docs/GATES.md for the stages.\n' >>"$d/AGENTS.md"
expect "179 rule 10b: an import token inside a line blocks" 1 "starts a word with an at-sign" "$d"

d="$(fixture b10-import-start)"
printf '@docs/GATES.md\n' >>"$d/AGENTS.md"
expect "180 rule 10b: an import token at the start of a line blocks" 1 "starts a word with an at-sign" "$d"

d="$(fixture b10-import-other)"
printf '@AGENTS.md\n' >"$d/CLAUDE.md"
expect "181 rule 10b: another auto-loaded file is checked and located too" 1 "CLAUDE.md:1 starts a word with an at-sign" "$d"

d="$(fixture b10-import-fine)"
printf 'Mail user@host, or run `@scope/tool`.\n' >>"$d/AGENTS.md"
expect "182 rule 10b: an address and a code span pass" 0 "structure: OK" "$d"

POINTER_ENTRIES=(
  'Context discipline (mandatory)|docs/AGENT-REFERENCE.md|Session economics'
  'Before committing|docs/GATES.md|Gate catalogue'
  'Before committing|docs/GATES.md|Running the gate as written'
  'After the commit: `make deploy`|docs/GATES.md|Deploy declaration'
  'Refreshing the code-graph index|docs/AGENT-REFERENCE.md|Code-graph refresh notes'
  'Session economics|docs/AGENT-REFERENCE.md|Session economics'
  'Tool-permission preamble|docs/AGENT-REFERENCE.md|Pre-approved operations'
  'Module README discipline|docs/AGENT-REFERENCE.md|Module README discipline'
  'Starter prompt template|docs/AGENT-REFERENCE.md|Starter prompt template'
)

# strip_section_pointer <agents-file> <section> <pointer>: remove the pointer from
# that section only, since one pointer can appear in two sections.
strip_section_pointer() {
  local out="" line in_section=0
  while IFS= read -r line || [ -n "$line" ]; do
    if [ "$line" = "## $2" ]; then
      in_section=1
    elif [[ "$line" == "## "* ]]; then
      in_section=0
    fi
    if [ "$in_section" -eq 1 ]; then
      line="${line//"$3"/}"
    fi
    out+="$line"$'\n'
  done <"$1"
  printf '%s' "$out" >"$1"
}

i=0
for entry in "${POINTER_ENTRIES[@]}"; do
  i=$((i + 1))
  IFS='|' read -r p_section p_doc p_heading <<<"$entry"
  p_text="\`$p_doc\` § \"$p_heading\""
  d="$(fixture "b10-pointer-$i")"
  strip_section_pointer "$d/AGENTS.md" "$p_section" "$p_text"
  expect "183.$i rule 10c sabotage: \"$p_section\" losing its pointer to \"$p_heading\" blocks" 1 "AGENTS.md \"$p_section\" has no pointer $p_text" "$d"
done

d="$(fixture b10-elsewhere)"
replace_text "$d/AGENTS.md" 'Stages: `docs/GATES.md` § "Gate catalogue". ' ''
printf 'Stages: `docs/GATES.md` § "Gate catalogue".\n' >>"$d/AGENTS.md"
expect "184 rule 10c: a pointer in another section does not count" 1 'AGENTS.md "Before committing" has no pointer `docs/GATES.md` § "Gate catalogue"' "$d"

d="$(fixture b10-wrong-heading)"
replace_text "$d/AGENTS.md" '§ "Gate catalogue"' '§ "Gate list"'
expect "185 rule 10c: a pointer naming the wrong heading blocks" 1 'AGENTS.md "Before committing" has no pointer `docs/GATES.md` § "Gate catalogue"' "$d"

d="$(fixture b10-no-section)"
replace_text "$d/AGENTS.md" '## Starter prompt template' '## Starter'
expect "186 rule 10c: a removed section blocks" 1 "AGENTS.md has no '## Starter prompt template' section" "$d"

i=0
for entry in 'docs/GATES.md|Gate catalogue' 'docs/GATES.md|Running the gate as written' 'docs/GATES.md|Deploy declaration' \
  'docs/AGENT-REFERENCE.md|Pre-approved operations' 'docs/AGENT-REFERENCE.md|Session economics' \
  'docs/AGENT-REFERENCE.md|Code-graph refresh notes' 'docs/AGENT-REFERENCE.md|Module README discipline' \
  'docs/AGENT-REFERENCE.md|Starter prompt template'; do
  i=$((i + 1))
  IFS='|' read -r p_doc p_heading <<<"$entry"
  d="$(fixture "b10-home-$i")"
  replace_text "$d/$p_doc" "## $p_heading" '## Renamed'
  expect "187.$i rule 10c sabotage: $p_doc losing \"$p_heading\" blocks" 1 "$p_doc has no '## $p_heading' section" "$d"
done

d="$(fixture b10-missing-doc)"
printf 'See `docs/NOPE.md`.\n' >>"$d/AGENTS.md"
expect "188 rule 10d sabotage: a pointer to a missing doc blocks" 1 "AGENTS.md names docs/NOPE.md, which does not exist" "$d"

d="$(fixture b10-no-gates)"
rm "$d/docs/GATES.md"
expect "189 rule 10d sabotage: deleting docs/GATES.md blocks" 1 "AGENTS.md names docs/GATES.md, which does not exist" "$d"

d="$(fixture b10-no-reference)"
rm "$d/docs/AGENT-REFERENCE.md"
expect "190 rule 10d sabotage: deleting docs/AGENT-REFERENCE.md blocks" 1 "AGENTS.md names docs/AGENT-REFERENCE.md, which does not exist" "$d"

d="$(fixture b10-nested-path)"
printf 'See `docs/adr/README.md`.\n' >>"$d/AGENTS.md"
expect "191 rule 10d: a missing nested docs path blocks" 1 "AGENTS.md names docs/adr/README.md, which does not exist" "$d"

d="$(fixture b10-glob)"
printf 'ADRs live at `docs/adr/*.md`.\n' >>"$d/AGENTS.md"
expect "192 rule 10d: a glob is not a path" 0 "structure: OK" "$d"

# ROADMAP is optional, and request.md is the scope source without it (ADR-0027).
d="$(fixture b10-no-roadmap)"
printf 'The plan is `docs/ROADMAP.md`.\n' >>"$d/AGENTS.md"
expect "192a rule 10d: AGENTS.md may name docs/ROADMAP.md when the file is absent" 0 "structure: OK" "$d"

d="$(fixture b10-roadmap-only)"
printf 'The plan is `docs/ROADMAP.md`, and see `docs/ROADMAPS.md`.\n' >>"$d/AGENTS.md"
expect "192b rule 10d: that exemption is exact, so a near name still blocks" 1 "AGENTS.md names docs/ROADMAPS.md, which does not exist" "$d"

d="$(fixture b10-aggregate)"
replace_text "$d/AGENTS.md" 'Stages: `docs/GATES.md` § "Gate catalogue". ' ''
printf 'See `docs/NOPE.md`.\n' >>"$d/AGENTS.md"
pad "$d/AGENTS.md" $((BUDGET + 1))
expect "193 rule 10: every error is reported in one run" 1 "Total structure errors: 3" "$d"

d="$(fixture b10-no-agents)"
rm "$d/AGENTS.md"
expect "194 rule 10: with no AGENTS.md only rule 6 reports it" 1 "Total structure errors: 1" "$d"

d="$(fixture b10-no-identity)"
rm "$d/tools/prism/project.toml"
pad "$d/AGENTS.md" $((BUDGET + 1))
expect "195 rule 10: a broken project.toml cannot hide it" 1 "over the 16384-byte budget" "$d"

# The same sabotage against the real text, so the manifest and the real AGENTS.md
# cannot drift apart. Other rules fire on a copy, so each case names its own line.
real_copy() {
  local t f
  t="$(fixture "$1")"
  cp "$REAL_ROOT/AGENTS.md" "$t/AGENTS.md"
  sed -i "s/--repo $(basename "$REAL_ROOT")/--repo $1/" "$t/AGENTS.md"
  cp "$REAL_ROOT/INSTALL.md" "$t/INSTALL.md"
  for f in GATES AGENT-REFERENCE DOWNSTREAM ROADMAP adr/README adr/template; do
    [ -f "$REAL_ROOT/docs/$f.md" ] && cp "$REAL_ROOT/docs/$f.md" "$t/docs/$f.md"
  done
  printf '%s' "$t"
}

if [ -z "$REAL_ROOT" ]; then
  fail "196 the real AGENTS.md and docs hold no rule 10 error (not inside a git worktree)"
else
  d="$(real_copy b10-real)"
  out="$(bash "$CHECK" "$d" 2>&1)"
  if grep -qF 'ADR-0021' <<<"$out"; then
    fail "196 the real AGENTS.md and docs hold no rule 10 error"
    sed 's/^/        /' <<<"$out"
  else
    pass "196 the real AGENTS.md and docs hold no rule 10 error"
  fi
  i=0
  for entry in "${POINTER_ENTRIES[@]}"; do
    i=$((i + 1))
    IFS='|' read -r p_section p_doc p_heading <<<"$entry"
    p_text="\`$p_doc\` § \"$p_heading\""
    d="$(real_copy "b10-real-$i")"
    strip_section_pointer "$d/AGENTS.md" "$p_section" "$p_text"
    expect "197.$i rule 10c sabotage on the real text: \"$p_section\" losing \"$p_heading\" blocks" 1 "AGENTS.md \"$p_section\" has no pointer $p_text" "$d"
  done
  d="$(real_copy b10-real-pretrim)"
  pad "$d/AGENTS.md" $((BUDGET + 1))
  expect "198 rule 10a sabotage on the real text: padding it past the budget blocks" 1 "total 16385 bytes, over the 16384-byte budget" "$d"
fi

group_end rule10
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
# guard-i/j/k: the snapshot diff, on a throwaway repo: the copy points REAL_ROOT at it, so
# the real worktree is never written. The stub body follows, so PLAN stays met.
snap_seed='REAL_ROOT="$TMP/snap"
git init -q "$REAL_ROOT"
printf "seed-content-marker\n" >"$REAL_ROOT/tracked.txt"
printf "ignored-dir/\n.venv/\n" >"$REAL_ROOT/.gitignore"
git -C "$REAL_ROOT" add -A
BEFORE="$(snapshot)"'
guard_snap() { # guard_snap <name> <sabotage line>...: a copy that changes the throwaway repo; sets OUT and RC
  local name="$1"
  shift
  guard_run "$name" < <(printf '%s\n' "$snap_seed" "$@" 'worktree_check "snap unchanged" "snap changed"'; guard_body "")
}
guard_snap snapi 'printf "edited-content-marker\n" >"$REAL_ROOT/tracked.txt"' ': >"$REAL_ROOT/gate-wrote-this.txt"' 'mkdir "$REAL_ROOT/ignored-dir"; : >"$REAL_ROOT/ignored-dir/cache.bin"' 'mkdir -p "$REAL_ROOT/.venv/lib/__pycache__"'
snap_ok=1
for l in "FAIL  snap changed" "+ ?? gate-wrote-this.txt" "+ !! ignored-dir/cache.bin" "+ AM tracked.txt" "- A  tracked.txt"; do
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
guard_snap snapj 'for _i in $(seq 1 60); do : >"$REAL_ROOT/many-$_i.txt"; done'
if [ "$(grep -cE '^        [-+~] ' <<<"$OUT")" -eq 20 ] && grep -qF "... and 40 more changed snapshot lines" <<<"$OUT"; then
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
scan_found="$(awk '{ if (buf != "") $0 = buf " " $0; if ($0 ~ /\|[ \t]*\\?[ \t]*$/ && $0 !~ /\|\|[ \t]*\\?[ \t]*$/) { buf = $0; next } buf = ""; print }' "${BASH_SOURCE[0]}" "$CHECK" | grep -vE '^[[:space:]]*#' | grep -E -- "$SCAN_RE")"
scan_sample="a | gr""ep -qF b"
if [ -z "$scan_found" ] && grep -qE -- "$SCAN_RE" <<<"$scan_sample"; then
  pass "guard-scan no pipeline into grep -q in this file or check-structure.sh (and the scan matches a sample)"
else
  fail "guard-scan a pipeline into grep -q came back: $scan_found"
fi
group_end guard
fi

# --- the real tree --------------------------------------------------------------

# id_check <root>: its project.toml is valid TOML with exactly the keys the check reads,
# listed here literally (ADR-0023), all strings, the seven names set. The two namespace
# keys branch as rule 8m does, by whether repo is one of inherited_names, and ADR-0001's
# status must agree (ADR-0048): the template has both keys empty and ADR-0001 accepted; a
# copy has an adr_namespace rule 8m's pattern takes, any adr_migrated (rule 8m, which case
# 127 runs, checks its pairs) and ADR-0001 superseded. Prints the first reason it fails.
id_check() {
  "$REAL_ROOT/.venv/bin/python" -I -B - "$1" <<'PYEOF'
import glob, os, re, sys, tomllib
root = sys.argv[1]
keys = {"repo", "maintainer", "copyright_holder", "dev_host", "dev_checkout", "chrome_profile", "inherited_names"}
spaced = {"adr_namespace", "adr_migrated"}  # rule 8m (ADR-0046)
optional = {"workflow_mode"}  # ADR-0059
with open(os.path.join(root, "tools/prism/project.toml"), "rb") as handle:
    table = tomllib.load(handle)
missing = (keys | spaced) - set(table)
extra = set(table) - (keys | spaced | optional)
if missing or extra:
    sys.exit(f"id_check: the keys differ by {sorted(missing | extra)}")
if not all(isinstance(v, str) for v in table.values()) or not all(table[k] for k in keys):
    sys.exit("id_check: a value is not a string, or a name is empty")
if "workflow_mode" in table and table["workflow_mode"] not in {"local", "hosted"}:
    sys.exit(f"id_check: workflow_mode '{table['workflow_mode']}' is not 'local' or 'hosted'")
template = table["repo"] in table["inherited_names"].split()
samples = glob.glob(os.path.join(glob.escape(root), "docs", "adr", "0001-*.md"))
if len(samples) != 1:
    sys.exit(f"id_check: docs/adr/ has {len(samples)} ADR-0001 files, not one")
with open(samples[0], encoding="utf-8") as handle:
    text = handle.read()
front = text[4:].partition("\n---\n")[0] if text.startswith("---\n") else ""
status = re.findall(r"^status: *(\S+) *$", front, re.MULTILINE)
want = "accepted" if template else "superseded"
if status != [want]:
    sys.exit(f"id_check: ADR-0001's status is {status}, but this is {'the template' if template else 'a copy'}, so it is {want}")
if template and (table["adr_namespace"] or table["adr_migrated"]):
    sys.exit("id_check: the template sets adr_namespace or adr_migrated")
if not template and not re.fullmatch(r"[a-z][a-z0-9]{1,15}", table["adr_namespace"]):
    sys.exit(f"id_check: the copy's adr_namespace '{table['adr_namespace']}' is not [a-z][a-z0-9]{{1,15}}")
PYEOF
}
if [ -z "$REAL_ROOT" ]; then
  fail "126 the real project.toml is valid TOML with the keys the check reads (not inside a git worktree)"
elif OUT="$(id_check "$REAL_ROOT" 2>&1)"; then
  pass "126 the real project.toml is valid TOML with exactly the keys the check reads, its ADR namespace keys and ADR-0001's status agreeing"
else
  fail "126 the real project.toml is valid TOML with exactly the keys the check reads, its ADR namespace keys and ADR-0001's status agreeing"
  printf '%s\n' "$OUT" | sed 's/^/        /'
fi
# 126a-g: id_check on fixtures, so each branch is proven on any tree, the template's and a
# copy's alike. The fixture is a copy (its repo is not one of its inherited_names).
id_case() { # id_case <case> <want-exit> <want-output-substring> <fixture name> <ADR-0001 status> [<key> <value>]...
  local name="$1" want="$2" needle="$3" d out rc
  d="$(fixture "$4")"
  printf -- '---\nid: "0001"\ntitle: "Sample"\nstatus: %s\n---\n\n# ADR-0001: Sample\n' "$5" >"$d/docs/adr/0001-sample.md"
  shift 5
  while [ "$#" -ge 2 ]; do
    setkey "$d" "$1" "$2"
    shift 2
  done
  out="$(id_check "$d" 2>&1)"
  rc=$?
  if [ "$rc" -eq "$want" ] && grep -qF -- "$needle" <<<"${out:-passed}"; then
    pass "$name"
  else
    fail "$name: want exit $want and '$needle', got exit $rc"
    printf '%s\n' "$out" | sed 's/^/        /'
  fi
}
id_case "126a a copy with adr_namespace and adr_migrated set and ADR-0001 superseded passes" 0 passed id-copy superseded adr_migrated "0036:fxns-0001"
id_case "126b a copy with an empty adr_namespace fails" 1 "the copy's adr_namespace '' is not" id-copy-nons superseded adr_namespace ""
id_case "126c a template with adr_namespace set fails" 1 "the template sets adr_namespace or adr_migrated" id-tpl-ns accepted repo oldrepo
id_case "126d a copy whose ADR-0001 is still accepted fails" 1 "ADR-0001's status is ['accepted'], but this is a copy, so it is superseded" id-copy-st accepted
id_case "126e a copy with a namespace rule 8m refuses fails" 1 "the copy's adr_namespace 'Fx-1' is not" id-copy-badns superseded adr_namespace "Fx-1"
id_case "126f an extra key fails" 1 "the keys differ by ['extra']" id-extra superseded extra "x"
id_case "126g a template with both keys empty and ADR-0001 accepted passes" 0 passed id-tpl accepted repo oldrepo adr_namespace ""
id_case "126h a copy with workflow_mode = local passes" 0 passed id-copy-local superseded workflow_mode local
id_case "126i a copy with workflow_mode = hosted passes" 0 passed id-copy-hosted superseded workflow_mode hosted
bad_wm_ok=0
for bad_wm in "hybrid" "" "BOOL"; do
  d="$(fixture "id-bad-wm-${bad_wm:-empty}")"
  printf -- '---\nid: "0001"\ntitle: "Sample"\nstatus: superseded\n---\n\n# ADR-0001: Sample\n' >"$d/docs/adr/0001-sample.md"
  if [ "$bad_wm" = BOOL ]; then
    printf 'workflow_mode = true\n' >>"$d/$ID"
  else
    setkey "$d" workflow_mode "$bad_wm"
  fi
  if id_check "$d" >/dev/null 2>&1; then
    bad_wm_ok=1
  fi
done
if [ "$bad_wm_ok" -eq 0 ]; then
  pass "126j workflow_mode outside local/hosted or non-string fails"
else
  fail "126j workflow_mode outside local/hosted or non-string fails"
fi
d="$(fixture id-missing-req-wm)"
printf -- '---\nid: "0001"\ntitle: "Sample"\nstatus: superseded\n---\n\n# ADR-0001: Sample\n' >"$d/docs/adr/0001-sample.md"
setkey "$d" workflow_mode local
sed -i '/^dev_host = /d' "$d/$ID"
out="$(id_check "$d" 2>&1)"
rc=$?
if [ "$rc" -eq 1 ] && grep -qF -- "the keys differ by ['dev_host']" <<<"$out"; then
  pass "126k a missing required key still fails when workflow_mode is present"
else
  fail "126k a missing required key still fails when workflow_mode is present: got exit $rc"
  printf '%s\n' "$out" | sed 's/^/        /'
fi

if [ -n "$REAL_ROOT" ]; then
  expect "127 the real tree passes" 0 "structure: OK" "$REAL_ROOT"
else
  fail "127 the real tree passes (not inside a git worktree)"
fi

# 127a/b: rule 9 over a copy of the files case 127 reads, with MT_NAME as maintainer and
# README.md's credit changed to match: a fresh copy of the real tree must pass with a name
# made of words its prose uses (ADR-0040). 127b proves the copy was scanned at all.
real_copy() { # real_copy <dest>: the real worktree's tracked and untracked files, as a fresh repository
  local dest="$1" f mode
  mkdir -p "$dest"
  while IFS= read -r -d '' f; do
    [ -f "$REAL_ROOT/$f" ] || [ -L "$REAL_ROOT/$f" ] || continue
    mkdir -p "$dest/$(dirname -- "$f")"
    cp -P -p -- "$REAL_ROOT/$f" "$dest/$f"
  done < <(git -C "$REAL_ROOT" ls-files -co --exclude-standard -z)
  git -C "$dest" init -q -b master
  mode="$("$REAL_ROOT/.venv/bin/python" -I -B -c 'import sys, tomllib; print(tomllib.load(open(sys.argv[1], "rb")).get("workflow_mode", "hosted"))' "$dest/$ID" 2>/dev/null || echo hosted)"
  if [ "$mode" != "local" ]; then
    git -C "$dest" remote add origin "git@example.invalid:fx/$(basename -- "$dest").git"
  fi
}
if [ -n "$REAL_ROOT" ]; then
  real_repo="$(sed -n 's/^repo = "\(.*\)"$/\1/p' "$REAL_ROOT/$ID")"
  d="$TMP/real-vocab/$real_repo"
  real_copy "$d"
  setkey "$d" maintainer "$MT_NAME"
  sed -i "s/^Created by .*\.\$/Created by ${MT_NAME}./" "$d/README.md"
  expect "127a rule 9: a copy of the real tree with a maintainer named for common words passes" 0 "structure: OK" "$d"
  printf '%s reviews this.\n' "$MT_NAME" >>"$d/AGENTS.md"
  expect "127b rule 9: the same copy with the full name in prose blocks" 1 "AGENTS.md:$(wc -l <"$d/AGENTS.md") names '${MT_NAME}'" "$d"
else
  fail "127a rule 9: a copy of the real tree with a maintainer named for common words passes (not inside a git worktree)"
  fail "127b rule 9: the same copy with the full name in prose blocks (not inside a git worktree)"
fi
d="$(fixture local-mode-copy)"
setkey "$d" workflow_mode local
git -C "$d" remote remove origin
out1="$(bash "$CHECK" "$d" 2>&1)"
rc1=$?
git -C "$d" remote add origin "git@example.invalid:fx/local-mode-copy.git"
out2="$(bash "$CHECK" "$d" 2>&1)"
rc2=$?
if [ "$rc1" -eq 0 ] && grep -qF "structure: OK" <<<"$out1" && [ "$rc2" -eq 1 ] && grep -qF "local-only setup must not retain an origin remote" <<<"$out2"; then
  pass "127c a local-mode copy with no origin passes, and adding origin fails rule 8c"
else
  fail "127c a local-mode copy with no origin passes, and adding origin fails rule 8c (rc1=$rc1 rc2=$rc2)"
  printf '%s\n---\n%s\n' "$out1" "$out2" | sed 's/^/        /'
fi

if [ -z "$REAL_ROOT" ]; then
  echo "SKIP  27 the real worktree is unchanged (not inside a git worktree)"
else
  worktree_check "27 the real worktree is unchanged (git status snapshot)" "27 the real worktree changed during the test"
fi

cleanup
if [ ! -e "$TMP" ]; then
  pass "28 the temp dir is removed"
else
  fail "28 the temp dir $TMP still exists"
fi
group_end real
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
    echo "structure-gate-test: GROUP $ONLY_GROUP - ${N}/${N} cases passed"
    exit 0
  fi
  echo "structure-gate-test: GROUP $ONLY_GROUP FAILED - ${FAILED} of ${N} cases failed (plan $ONLY_GROUP:$want, ran $DONE)"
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
  echo "structure-gate-test: OK - ${N}/${N} cases passed"
  exit 0
fi
echo "structure-gate-test: FAILED - ${FAILED} of ${N} cases failed"
exit 1
