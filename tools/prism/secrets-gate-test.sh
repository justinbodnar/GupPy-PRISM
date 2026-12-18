#!/usr/bin/env bash
#
# tools/prism/secrets-gate-test.sh - CLI self-test for the secrets gate (the
# Makefile `secrets` stage and `secrets-history` target, and
# tools/prism/gitleaks.toml; ADR-0009).
#
# Run on demand: tools/prism/secrets-gate-test.sh   (exit 0 = all cases pass)
# Needs the pinned gitleaks (install commands: ADR-0009) and the locked dev
# tools (make dev; case 01 reads the config with .venv/bin/python's tomllib).
#
# Deliberately NOT chained into `make verify`. Run it after touching the
# secrets recipe or gitleaks.toml, or after bumping gitleaks (the expected
# messages and rule IDs are gitleaks 8.30.1's). Fixture cases run the REAL
# Makefile recipe (make -f <repo>/Makefile -C <fixture>) against fixture git
# repos that hold a copy of the real gitleaks.toml. Each case asserts both the
# exit status and case-specific lines of output, so a case cannot pass for the
# wrong reason. Companion runs of bare gitleaks (without the stage's flags,
# checks and environment) show that each blocked trick or decoy really does
# hide a finding from the tool alone.
#
# Safety by construction:
#   - every fake secret is built at run time from random characters and joined
#     from fragments, so no secret-shaped literal exists in this file; fakes
#     are written only into fixtures under the temp dir, and output shown for
#     a failing case has every fake masked;
#   - every fixture lives in one throwaway mktemp dir, and git never searches
#     above it (GIT_CEILING_DIRECTORIES); git here ignores the global and
#     system config; the real worktree is only ever READ (case 17 compares git
#     status snapshots, ignored files included, plus content hashes);
#   - the temp dir is removed by an EXIT trap (INT/TERM/HUP exit through it),
#     and case 17 re-checks that it is gone.

set -uo pipefail

# The caller's environment must not steer gitleaks or git.
unset GITLEAKS_CONFIG GITLEAKS_CONFIG_TOML GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE \
  GIT_CONFIG_PARAMETERS GIT_CONFIG_COUNT GIT_ATTR_SOURCE
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(git -C "$HERE" rev-parse --show-toplevel 2>/dev/null || true)"
if [ -z "$ROOT" ]; then
  echo "secrets-gate-test: $HERE is not inside a git worktree" >&2
  exit 1
fi
MAKEFILE="$ROOT/Makefile"
CONFIG="$ROOT/tools/prism/gitleaks.toml"
WORKFLOW="$ROOT/.github/workflows/verify.yml"
ADR="$ROOT/docs/adr/0009-gitleaks-secret-scanning-gate.md"
PY="$ROOT/.venv/bin/python"
for f in "$MAKEFILE" "$CONFIG" "$WORKFLOW" "$ADR"; do
  if [ ! -f "$f" ]; then
    echo "secrets-gate-test: $f not found" >&2
    exit 1
  fi
done
if [ ! -x "$PY" ]; then
  echo "secrets-gate-test: $PY not found - run make dev first" >&2
  exit 1
fi
MAKE="$(command -v make || true)"
GIT="$(command -v git || true)"
if [ -z "$MAKE" ] || [ -z "$GIT" ]; then
  echo "secrets-gate-test: make and git must be on PATH" >&2
  exit 1
fi
PIN="$(sed -n 's/^GITLEAKS_VERSION := //p' "$MAKEFILE")"
TPL="$(sed -n 's/^GITLEAKS_TEMPLATE := //p' "$MAKEFILE")"
if [ -z "$PIN" ] || [ -z "$TPL" ]; then
  echo "secrets-gate-test: GITLEAKS_VERSION or GITLEAKS_TEMPLATE not found in $MAKEFILE" >&2
  exit 1
fi
# The same lookup as the stage: ~/.local/bin first, then PATH.
GL=""
if [ -x "$HOME/.local/bin/gitleaks" ]; then GL="$HOME/.local/bin/gitleaks"; else GL="$(command -v gitleaks || true)"; fi
if [ -z "$GL" ]; then
  echo "secrets-gate-test: gitleaks not found in $HOME/.local/bin or on PATH - install $PIN per ADR-0009" >&2
  exit 1
fi
VER="$("$GL" version 2>/dev/null)"
if [ "$VER" != "$PIN" ]; then
  echo "secrets-gate-test: $GL reports '$VER'; the Makefile pins '$PIN'" >&2
  exit 1
fi

TMP="$(mktemp -d "${TMPDIR:-/tmp}/secrets-gate-test.XXXXXX")" || exit 1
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
PLAN="01:1 02:1 03:4 04:7 05:2 06:1 07:1 08:9 09:2 10:2 11:2 12:4 13:16 14:11 15:1 16:2 guard:12 17:4"
SELF_NAME="secrets-gate-test"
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
# Every stage run below gets this TMPDIR; case 16 checks it stays empty.
STAGE_TMP="$TMP/stage-tmpdir"
mkdir -p "$STAGE_TMP"
export TMPDIR="$STAGE_TMP"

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

# Fake values and same-line context markers, masked in any shown output.
FAKES=()
mask() {
  local s="$1" f
  for f in "${FAKES[@]}"; do s="${s//"$f"/<fake>}"; done
  printf '%s\n' "$s"
}
show() { mask "$OUT" | sed 's/^/        /'; }
rand_from() { LC_ALL=C tr -dc "$1" </dev/urandom 2>/dev/null | head -c "$2"; }
rnd() { rand_from 'A-Za-z0-9' "$1"; }
# A Stripe TEST-mode-shaped key (default rule stripe-access-token), joined
# from fragments so this file holds no key-shaped literal.
stripe_fake() {
  local p="sk" m="test"
  printf '%s_%s_%s' "$p" "$m" "$(rnd 24)"
}
q='"'
bt='`'
sch="postgres:"

# put <file> <content>: write a fixture file (printf %b escapes), making dirs.
put() {
  mkdir -p "$(dirname "$1")"
  printf '%b' "$2" >"$1"
}
g() { # g <repo> <git args...>: git with a fixed identity, no signing, no hooks
  local d="$1"
  shift
  git -C "$d" -c user.email=gate-test@example.invalid -c user.name=gate-test \
    -c commit.gpgsign=false -c core.hooksPath=/dev/null "$@"
}
fixture() { # fixture <name>: a git repo holding a copy of the real config
  local d="$TMP/$1"
  mkdir -p "$d/tools/prism"
  git -c init.defaultBranch=master init -q "$d"
  cp "$CONFIG" "$d/tools/prism/gitleaks.toml"
  printf 'fixture\n' >"$d/README.md"
  g "$d" add -A
  g "$d" commit -q -m init
  printf '%s\n' "$d"
}
run_target() { # run_target <target> <dir> [VAR=value...]: sets OUT and RC
  local t="$1" d="$2"
  shift 2
  OUT="$(env "$@" "$MAKE" --no-print-directory -s -f "$MAKEFILE" -C "$d" "$t" 2>&1)"
  RC=$?
}
stage() { run_target secrets "$@"; }
hist() { run_target secrets-history "$@"; }
expect() { # expect <case> <pass|block> <expected output line>...
  local name="$1" want="$2" ok=0 l
  shift 2
  if [ "$want" = pass ]; then [ "$RC" -eq 0 ] || ok=1; else [ "$RC" -ne 0 ] || ok=1; fi
  for l in "$@"; do
    grep -qF -- "$l" <<<"$OUT" || ok=1
  done
  if [ "$ok" -eq 0 ]; then
    pass "$name"
  else
    fail "$name (exit $RC)"
    show
  fi
}
absent() { # absent <case> <value>...: none of the values appears in OUT
  local name="$1" ok=0 v
  shift
  for v in "$@"; do
    case "$OUT" in *"$v"*) ok=1 ;; esac
  done
  check "$name" $ok
}
bare() { # bare <dir> <gitleaks args...>: BARE = findings bare gitleaks reports
  local d="$1"
  shift
  BARE="$(cd "$d" && printf '%s' "$TPL" | "$GL" "$@" --no-banner --no-color --redact \
    --log-level error --exit-code 0 --report-format template \
    --report-template /dev/stdin --report-path - 2>/dev/null | grep -c '  finding: ')"
}
tree_state() { (cd "$1" && find . -type f -print0 | LC_ALL=C sort -z | xargs -0 sha256sum); }
OK_STAGED="secrets: OK - gitleaks $PIN, staged diff clean (redacted, no baseline)"
OK_HISTORY="secrets-history: OK - gitleaks $PIN, full history (every commit on every ref) clean (redacted, no baseline)"
FOUND_STAGED="secrets: FAIL - gitleaks $PIN found potential secrets in the staged diff"
FOUND_HISTORY="secrets-history: FAIL - gitleaks $PIN found potential secrets in the full history"
CFG_ARGS=(--config tools/prism/gitleaks.toml --ignore-gitleaks-allow)

# 01 the real config's shape: the default ruleset plus exactly the two custom
#    rules, one placeholder allowlist each, and no global allowlist.
"$PY" -I -B - "$CONFIG" <<'PYCHECK'
import sys
import tomllib

with open(sys.argv[1], "rb") as fh:
    c = tomllib.load(fh)
allow = [
    {
        "description": "A letters-only password part is a placeholder, not a credential",
        "regexes": ["^[^:]*:[A-Za-z_-]+$"],
    }
]
rules = c.get("rules", [])
ok = (
    set(c) == {"title", "extend", "rules"}
    and c["extend"] == {"useDefault": True}
    and [r.get("id") for r in rules] == ["credential-pair-in-prose", "url-credential-pair"]
    and all(set(r) == {"id", "description", "regex", "keywords", "allowlists"} for r in rules)
    and all(r["allowlists"] == allow for r in rules)
)
sys.exit(0 if ok else 1)
PYCHECK
check "01 config shape: useDefault, exactly the two custom rules, one placeholder allowlist each, no global allowlist" $?
group_end 01

# 02 CI installs the same pin, fetches the whole history and scans it.
grep -qF "releases/download/v$PIN/gitleaks_${PIN}_linux_x64.tar.gz" "$WORKFLOW" &&
  grep -qF "Install gitleaks $PIN" "$WORKFLOW" &&
  grep -qE '^[[:space:]]+fetch-depth: 0$' "$WORKFLOW" &&
  grep -qE '^[[:space:]]+run: make secrets-history$' "$WORKFLOW"
check "02 pins: verify.yml installs gitleaks $PIN, checks out with fetch-depth: 0 and runs make secrets-history" $?
group_end 02

# 03 a staged fake key blocks; the output names rule and file:line only.
d="$(fixture block03)"
FK="$(stripe_fake)"
MARK="ctxmark$(rnd 12)"
FAKES+=("$FK" "$MARK")
put "$d/notes.txt" "payment key: $FK $MARK\n"
g "$d" add notes.txt
stage "$d"
expect "03 block-staged: a staged fake key fails the stage with its rule and file:line" block \
  "stripe-access-token  notes.txt:1" "$FOUND_STAGED"
absent "03b redaction: the fake value never appears in the output" "$FK"
absent "03c no line context: a marker on the same line never appears in the output" "$MARK"
lines="$(printf '%s\n' "$OUT" | grep -c '  finding: ')"
bad="$(printf '%s\n' "$OUT" | grep '  finding: ' | grep -vc ' secret redacted$')"
[ "$lines" -ge 1 ] && [ "$bad" -eq 0 ]
check "03d every finding line says the secret was redacted (--redact is in force)" $?
group_end 03

# 04 each docs-credential form blocks: quoted, backticked, bare, URL userinfo,
#    and ForgeKit's ORCHESTRATOR.md step-ab shape.
d="$(fixture block04)"
P1="gate-test:Fake-$(rnd 10)-9!"
P2="gate-ops:$(rnd 10)9!x"
P3="gate-demo:$(rnd 10)-7#"
P4="gatedb:$(rnd 10)9!"
PAB="$(rand_from 'a-z' 6):$(rand_from 'A-Z' 1)$(rand_from 'a-z' 6)$(rand_from '0-9' 4)!!"
P5="gate-five:$(rnd 10)7%"
FAKES+=("$P1" "$P2" "$P3" "$P4" "$PAB" "$P5")
put "$d/docs/guide.md" "# Guide\n\nLog in to the staging dashboard with ${q}${P1}${q} today.\n\nThe Basic Auth credentials are ${bt}${P2}${bt} for now.\n\nAccount login: ${P3} for the demo\n\nDatabase URL: ${sch}//${P4}@db.example.invalid:5432/app\n\nab. Use the HTTP Basic Auth ${q}${PAB}${q}\n\nSign in as ${P5}.\n"
g "$d" add docs/guide.md
stage "$d"
expect "04a docs: a quoted pair after a credential word blocks" block "credential-pair-in-prose  docs/guide.md:3"
expect "04b docs: a backticked pair blocks" block "credential-pair-in-prose  docs/guide.md:5"
expect "04c docs: a bare pair blocks" block "credential-pair-in-prose  docs/guide.md:7"
expect "04d docs: a password in URL userinfo blocks" block "url-credential-pair  docs/guide.md:9"
expect "04e docs: ForgeKit's step-ab shape (HTTP Basic Auth + quoted pair) blocks" block "credential-pair-in-prose  docs/guide.md:11"
expect "04f docs: a bare pair ending a sentence blocks" block "credential-pair-in-prose  docs/guide.md:13"
absent "04g redaction: no docs pair appears in the output" "$P1" "$P2" "$P3" "$P4" "$PAB" "$P5"
group_end 04

# 05 placeholders pass; without the placeholder allowlists the rules would flag
#    some of them (non-vacuous companion).
d="$(fixture pass05)"
put "$d/docs/setup.md" "Log in with ${q}user:password${q} on the demo.\n\nSet the account to ${q}CHANGE_ME:CHANGE_ME${q} first.\n\nCredentials: ${q}<user>:<password>${q} go in the vault.\n\nThe auth flow calls ${bt}SecurityAuth::handle${bt} first.\n\nDSN: ${sch}//user:password@localhost/app\n\nUse the account (user:password, CHANGE_ME:CHANGE_ME), as in the docs.\n"
g "$d" add docs/setup.md
stage "$d"
expect "05 placeholders pass: quoted, bare before punctuation, angle-bracket, Class::method, a placeholder DSN" pass "$OK_STAGED"
sed '/^\[\[rules\.allowlists\]\]$/,/^regexes = /d' "$CONFIG" >"$TMP/noallow.toml"
! grep -q '^\[\[rules\.allowlists' "$TMP/noallow.toml"
na=$?
bare "$d" git --staged . --config "$TMP/noallow.toml" --ignore-gitleaks-allow
[ "$na" -eq 0 ] && [ "$BARE" -ge 2 ]
check "05b companion: without the placeholder allowlists the same file has findings ($BARE)" $?
group_end 05

# 06 a clean staged change passes.
d="$(fixture clean06)"
put "$d/docs/clean.md" "Nothing secret here.\n"
g "$d" add docs/clean.md
stage "$d"
expect "06 clean-pass: a clean staged change passes" pass "$OK_STAGED"
group_end 06

# 07/08 only added lines count for the staged scan; the history scan finds a
#       secret that a later commit removed, names its commit, and redacts it.
d="$(fixture hist07)"
FK2="$(stripe_fake)"
FAKES+=("$FK2")
put "$d/app.cfg" "payment key: $FK2\n"
g "$d" add app.cfg
g "$d" commit -q -m leak
LEAK="$(g "$d" rev-parse HEAD)"
put "$d/app.cfg" "payment key: removed\n"
g "$d" add app.cfg
g "$d" commit -q -m clean
put "$d/docs/new.md" "clean\n"
g "$d" add docs/new.md
stage "$d"
expect "07 staged scan sees only the staged diff: an old committed secret does not block it" pass "$OK_STAGED"
group_end 07
hist "$d"
expect "08 history: a secret added and later removed is found, with its commit" block \
  "stripe-access-token  app.cfg:1  commit ${LEAK:0:12}" "$FOUND_HISTORY"
absent "08b history redaction: the fake value never appears in the output" "$FK2"
d2="$(fixture clean08)"
hist "$d2"
expect "08c a clean history passes" pass "$OK_HISTORY"
git clone -q --depth 1 "file://$d" "$TMP/shallow08"
hist "$TMP/shallow08"
expect "08d a shallow clone fails closed" block "secrets-history: FAIL - this clone is shallow"
bare "$TMP/shallow08" git . "${CFG_ARGS[@]}"
check "08e companion: bare gitleaks on the shallow clone misses the old secret ($BARE)" "$BARE"
# 08f-h a merge (ADR-0048): git log -p shows no diff for a merge, so a secret that only a
# conflict's resolution adds is in no other commit. A copy takes the template's updates by
# merge (ADR-0047), so the history scan diffs a merge against each parent.
d="$(fixture merge08)"
put "$d/app.cfg" "payment key: none\n"
g "$d" add app.cfg
g "$d" commit -q -m base
g "$d" checkout -q -b side
put "$d/app.cfg" "payment key: side\n"
g "$d" commit -q -am side
g "$d" checkout -q master
put "$d/app.cfg" "payment key: main\n"
g "$d" commit -q -am main
g "$d" merge -q side >/dev/null 2>&1
conflicted=$?
FK3="$(stripe_fake)"
FAKES+=("$FK3")
put "$d/app.cfg" "payment key: $FK3\n"
g "$d" add app.cfg
g "$d" commit -q --no-edit
MERGE="$(g "$d" rev-parse HEAD)"
hist "$d"
OUT="merge exit $conflicted, parents $(g "$d" log -1 --format=%p HEAD)"$'\n'"$OUT"
[ "$conflicted" -ne 0 ] && [ "$(g "$d" rev-list --count --merges HEAD)" = 1 ] && [ "$(g "$d" log --format=%H -G "$FK3" --all | grep -c .)" = 0 ]
check "08f setup: the merge conflicted, and no commit but the merge adds the secret (git log -G finds none)" $?
expect "08g history: a secret only a merge's conflict resolution adds is found, with the merge's commit" block \
  "stripe-access-token  app.cfg:1  commit ${MERGE:0:12}" "$FOUND_HISTORY"
bare "$d" git . "${CFG_ARGS[@]}"
check "08h companion: bare gitleaks, with git log's default of no diff for a merge, misses it ($BARE)" "$BARE"
d2="$(fixture merge08-clean)"
g "$d2" checkout -q -b side
put "$d2/notes.md" "side\n"
g "$d2" add notes.md
g "$d2" commit -q -m side
g "$d2" checkout -q master
put "$d2/app.cfg" "payment key: main\n"
g "$d2" add app.cfg
g "$d2" commit -q -m main
g "$d2" merge -q --no-edit side >/dev/null 2>&1
hist "$d2"
OUT="merges: $(g "$d2" rev-list --count --merges HEAD)"$'\n'"$OUT"
expect "08i a clean history with a merge passes: diffing it against each parent adds no finding" pass "$OK_HISTORY" "merges: 1"
group_end 08

# 09 an inline gitleaks:allow comment is inert.
d="$(fixture allow09)"
FK3="$(stripe_fake)"
FAKES+=("$FK3")
put "$d/settings.txt" "payment key: $FK3 # gitleaks:allow\n"
g "$d" add settings.txt
bare "$d" git --staged . --config tools/prism/gitleaks.toml
check "09a companion: bare gitleaks honors the gitleaks:allow comment ($BARE findings)" "$BARE"
stage "$d"
expect "09b the stage ignores gitleaks:allow and blocks" block "stripe-access-token  settings.txt:1" "$FOUND_STAGED"
group_end 09

# 10 a .gitleaksignore file fails the scan.
d="$(fixture ignore10)"
FK4="$(stripe_fake)"
FAKES+=("$FK4")
put "$d/notes.txt" "payment key: $FK4\n"
g "$d" add notes.txt
put "$d/.gitleaksignore" "notes.txt:stripe-access-token:1\n"
bare "$d" git --staged . "${CFG_ARGS[@]}"
check "10a companion: bare gitleaks is silenced by the .gitleaksignore ($BARE findings)" "$BARE"
stage "$d"
expect "10b the stage fails closed on a .gitleaksignore" block "secrets: FAIL - .gitleaksignore exists"
group_end 10

# 11 a planted baseline is inert: the stage never passes --baseline-path.
d="$(fixture baseline11)"
FK5="$(stripe_fake)"
FAKES+=("$FK5")
put "$d/notes.txt" "payment key: $FK5\n"
g "$d" add notes.txt
g "$d" commit -q -m leak
(cd "$d" && "$GL" git . --config tools/prism/gitleaks.toml --no-banner --redact --log-level error \
  --exit-code 0 --report-format json --report-path tools/prism/gitleaks-baseline.json </dev/null)
bare "$d" git . "${CFG_ARGS[@]}" --baseline-path tools/prism/gitleaks-baseline.json
b11=$BARE
! grep -qF -- "$FK5" "$d/tools/prism/gitleaks-baseline.json"
nb=$?
[ "$b11" -eq 0 ] && [ "$nb" -eq 0 ]
check "11a companion: a redacted baseline silences bare gitleaks ($b11 findings) and holds no fake" $?
hist "$d"
expect "11b the history target ignores a planted baseline and blocks" block "stripe-access-token  notes.txt:1" "$FOUND_HISTORY"
group_end 11

# 12 config decoys: GITLEAKS_CONFIG, GITLEAKS_CONFIG_TOML and a root
#    .gitleaks.toml, each a config with no rules, do not replace the config.
d="$(fixture decoy12)"
FK6="$(stripe_fake)"
FAKES+=("$FK6")
put "$d/notes.txt" "payment key: $FK6\n"
g "$d" add notes.txt
put "$TMP/norules.toml" 'title = "decoy: no rules"\n'
BARE="$(cd "$d" && GITLEAKS_CONFIG="$TMP/norules.toml" "$GL" git --staged . --no-banner --redact \
  --log-level error --exit-code 0 --report-format json --report-path - 2>/dev/null | grep -c '"RuleID"')"
check "12a companion: GITLEAKS_CONFIG silences bare gitleaks without --config ($BARE findings)" "$BARE"
stage "$d" GITLEAKS_CONFIG="$TMP/norules.toml"
expect "12b the stage ignores GITLEAKS_CONFIG" block "stripe-access-token  notes.txt:1"
stage "$d" GITLEAKS_CONFIG_TOML='title = "decoy: no rules"'
expect "12c the stage ignores GITLEAKS_CONFIG_TOML" block "stripe-access-token  notes.txt:1"
cp "$TMP/norules.toml" "$d/.gitleaks.toml"
stage "$d"
expect "12d the stage ignores a root .gitleaks.toml" block "stripe-access-token  notes.txt:1"
group_end 12

# 13 git-output decoys: each blinds bare gitleaks; the stage defeats it or
#    fails closed.
decoy13() { # decoy13 <name>: a fixture with a staged fake key
  local dd
  dd="$(fixture "$1")"
  put "$dd/docs/notes.md" "payment key: $FK7\n"
  g "$dd" add docs/notes.md
  printf '%s\n' "$dd"
}
FK7="$(stripe_fake)"
FAKES+=("$FK7")
d="$(decoy13 color13a)"
g "$d" config color.ui always
bare "$d" git --staged . "${CFG_ARGS[@]}"
b=$BARE
stage "$d"
[ "$b" -eq 0 ]
check "13a companion: a local color.ui=always blinds bare gitleaks ($b findings)" $?
expect "13a the stage overrides color and blocks" block "stripe-access-token  docs/notes.md:1"
d="$(decoy13 gitc13b)"
BARE="$(cd "$d" && GIT_CONFIG_PARAMETERS="'color.diff'='always'" bash -c 'printf "%s" "$1" | "$2" git --staged . --config tools/prism/gitleaks.toml --no-banner --redact --log-level error --exit-code 0 --report-format template --report-template /dev/stdin --report-path - 2>/dev/null' _ "$TPL" "$GL" | grep -c '  finding: ')"
check "13b companion: git -c color.diff=always (GIT_CONFIG_PARAMETERS) blinds bare gitleaks ($BARE findings)" "$BARE"
stage "$d" GIT_CONFIG_PARAMETERS="'color.diff'='always'"
expect "13b the stage unsets GIT_CONFIG_PARAMETERS and blocks" block "stripe-access-token  docs/notes.md:1"
d="$(decoy13 attr13c)"
put "$d/.gitattributes" "* -diff\n"
bare "$d" git --staged . "${CFG_ARGS[@]}"
check "13c companion: a .gitattributes '* -diff' blinds bare gitleaks ($BARE findings)" "$BARE"
stage "$d"
expect "13c the stage reads attributes from the empty tree and blocks" block "stripe-access-token  docs/notes.md:1"
d="$(decoy13 attr13d)"
put "$d/docs/.gitattributes" "*.md binary\n"
bare "$d" git --staged . "${CFG_ARGS[@]}"
check "13d companion: a nested .gitattributes 'binary' blinds bare gitleaks ($BARE findings)" "$BARE"
stage "$d"
expect "13d the stage defeats a nested binary attribute and blocks" block "stripe-access-token  docs/notes.md:1"
d="$(decoy13 attrfile13e)"
put "$TMP/attrs13e" "* -diff\n"
g "$d" config core.attributesFile "$TMP/attrs13e"
bare "$d" git --staged . "${CFG_ARGS[@]}"
check "13e companion: core.attributesFile with '* -diff' blinds bare gitleaks ($BARE findings)" "$BARE"
stage "$d"
expect "13e the stage overrides core.attributesFile and blocks" block "stripe-access-token  docs/notes.md:1"
d="$(decoy13 info13f)"
put "$d/.git/info/attributes" "* -diff\n"
bare "$d" git --staged . "${CFG_ARGS[@]}"
check "13f companion: .git/info/attributes with '* -diff' blinds bare gitleaks ($BARE findings)" "$BARE"
stage "$d"
expect "13f the stage fails closed on a non-empty .git/info/attributes" block "attributes is not empty"
d="$(decoy13 histcolor13g)"
g "$d" commit -q -m leak
g "$d" config color.ui always
bare "$d" git . "${CFG_ARGS[@]}"
check "13g companion: color.ui=always blinds bare gitleaks' history scan ($BARE findings)" "$BARE"
hist "$d"
expect "13g the history target overrides color and blocks" block "stripe-access-token  docs/notes.md:1" "$FOUND_HISTORY"
d="$(decoy13 histattr13h)"
put "$d/.gitattributes" "* -diff\n"
g "$d" add .gitattributes
g "$d" commit -q -m leak
bare "$d" git . "${CFG_ARGS[@]}"
check "13h companion: a committed .gitattributes '* -diff' blinds bare gitleaks' history scan ($BARE findings)" "$BARE"
hist "$d"
expect "13h the history target defeats it and blocks" block "stripe-access-token  docs/notes.md:1" "$FOUND_HISTORY"
group_end 13

# 14 fail-closed.
d="$(fixture closed14)"
put "$d/docs/clean.md" "clean\n"
g "$d" add docs/clean.md
NOHOME="$TMP/nohome"
MINBIN="$TMP/minbin"
mkdir -p "$NOHOME" "$MINBIN"
ln -s "$GIT" "$MINBIN/git"
(PATH="$MINBIN" command -v gitleaks >/dev/null 2>&1)
nogl=$?
stage "$d" HOME="$NOHOME" PATH="$MINBIN"
[ "$nogl" -ne 0 ]
check "14a precondition: no gitleaks is reachable on the reduced PATH" $?
expect "14a no gitleaks: the stage fails and names the install commands" block \
  "secrets: FAIL - gitleaks not found in $NOHOME/.local/bin or on PATH" "commands: docs/adr/0009-gitleaks-secret-scanning-gate.md"
mkdir -p "$TMP/stub1/.local/bin" "$TMP/stub2/.local/bin"
put "$TMP/stub1/.local/bin/gitleaks" "#!/bin/sh\necho 8.0.0\n"
put "$TMP/stub2/.local/bin/gitleaks" "#!/bin/sh\nexit 0\n"
chmod +x "$TMP/stub1/.local/bin/gitleaks" "$TMP/stub2/.local/bin/gitleaks"
stage "$d" HOME="$TMP/stub1"
expect "14b a gitleaks reporting another version fails" block "reports version '8.0.0'; the pinned version is $PIN"
stage "$d" HOME="$TMP/stub2"
expect "14c a gitleaks reporting no version fails" block "reports version ''; the pinned version is $PIN"
PATHBIN="$TMP/pathbin"
mkdir -p "$PATHBIN"
ln -s "$GL" "$PATHBIN/gitleaks"
stage "$d" HOME="$NOHOME" PATH="$PATHBIN:$MINBIN:/usr/bin:/bin"
expect "14d with no ~/.local/bin copy, the pinned gitleaks on PATH is used" pass "$OK_STAGED"
d="$(fixture noconfig14)"
rm "$d/tools/prism/gitleaks.toml"
stage "$d"
expect "14e a missing config fails" block "secrets: FAIL - tools/prism/gitleaks.toml not found"
d="$(fixture badconfig14)"
put "$d/tools/prism/gitleaks.toml" "[[rules]\n"
stage "$d"
expect "14f a malformed config fails: gitleaks does not finish" block "secrets: FAIL - gitleaks exited 1 and did not finish the scan"
mkdir -p "$TMP/nogit/tools/prism"
cp "$CONFIG" "$TMP/nogit/tools/prism/gitleaks.toml"
(cd "$TMP/nogit" && "$GL" git --staged . --config tools/prism/gitleaks.toml --no-banner --log-level error </dev/null >/dev/null 2>&1)
check "14g companion: bare gitleaks exits 0 outside a git work tree" $?
stage "$TMP/nogit"
expect "14g outside a git work tree the stage fails" block "is not inside a git work tree"
d="$(fixture gitfail14)"
put "$TMP/garbage-index" "not an index\n"
(cd "$d" && GIT_INDEX_FILE="$TMP/garbage-index" "$GL" git --staged . --config tools/prism/gitleaks.toml --no-banner --log-level error </dev/null >/dev/null 2>&1)
check "14h companion: bare gitleaks exits 0 when git fails (a corrupt index)" $?
stage "$d" GIT_INDEX_FILE="$TMP/garbage-index"
expect "14h a git failure gitleaks only logs fails the stage" block "secrets: FAIL - gitleaks logged an error (above) but exited 0"
group_end 14

# 15 this session's own files scan clean, including a copy of the config under
#    a name the default path allowlist (gitleaks\.toml) does not skip.
d="$(fixture own15)"
for f in tools/prism/secrets-gate-test.sh docs/adr/0009-gitleaks-secret-scanning-gate.md \
  Makefile .github/workflows/verify.yml AGENTS.md src/MODULES-README.md docs/adr/README.md; do
  mkdir -p "$d/$(dirname "$f")"
  cp "$ROOT/$f" "$d/$f"
done
cp "$CONFIG" "$d/docs/ruleset-copy.toml"
g "$d" add -A
stage "$d"
expect "15 the session's files, and the config under another name, scan clean" pass "$OK_STAGED"
group_end 15

# 16 the stage never writes: fixtures are byte-identical after passing and
#    failing runs, and nothing is left in the stage TMPDIR.
d="$(fixture nowrite16)"
FK8="$(stripe_fake)"
FAKES+=("$FK8")
put "$d/notes.txt" "payment key: $FK8\n"
g "$d" add notes.txt
s0="$(tree_state "$d")"
stage "$d"
r1=$RC
hist "$d"
r2=$RC
[ "$r1" -ne 0 ] && [ "$r2" -eq 0 ] && [ "$(tree_state "$d")" = "$s0" ] && [ -n "$s0" ]
check "16a never writes: a failing staged run and a passing history run leave the fixture byte-identical" $?
[ -z "$(ls -A "$STAGE_TMP")" ]
check "16b nothing is left in the stage TMPDIR" $?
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

# 17 the real worktree passes the real gate and is unchanged.
stage "$ROOT"
expect "17a real tree: make secrets exits 0" pass "$OK_STAGED"
hist "$ROOT"
expect "17b real tree: make secrets-history exits 0" pass "$OK_HISTORY"
worktree_check "17c the real worktree is unchanged (git status incl. ignored + content hashes)" "17c the real worktree changed during the test"

cleanup
if [ ! -e "$TMP" ]; then
  pass "17d the temp dir is removed"
else
  fail "17d the temp dir $TMP still exists"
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
  echo "secrets-gate-test: OK - ${N}/${N} checks passed"
  exit 0
fi
echo "secrets-gate-test: FAILED - ${FAILED} of ${N} checks failed"
exit 1
