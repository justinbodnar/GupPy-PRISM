#!/usr/bin/env bash
# tools/prism/hook-gate-test.sh - CLI self-test for the gate runner's defenses
# against make's own environment (Session 1.25, ADR-0012): the pre-commit hook
# (.githooks/pre-commit: clears make's variables, runs `make -f Makefile
# verify`) and the Makefile (pinned shell, the VERIFY_MARK stage counter, and
# the gate guard for verify, secrets-history and deploy); and the merge hook
# (.githooks/pre-merge-commit: refuses every merge git would commit by itself, so
# `git commit` completes it through the pre-commit gate; Session 1.52, ADR-0047).
#
# Run on demand from anywhere in the repo:
#     tools/prism/hook-gate-test.sh
# Needs make, git, env, sh and bash. Deliberately NOT chained into `make
# verify`. It never reaches the network and needs no .venv.
#
# Fixture cases run COPIES of the real Makefile and the real hook in throwaway
# git repos whose tools are stubs written at run time: each stub prints the
# version the Makefile pins and exits 0, or exits 1 while <ctl>/fail-<stage>
# exists. So every stage's real recipe runs, in milliseconds, and any stage can
# be made to fail. Hook cases make a real `git commit`; group 13 makes real `git
# merge`s through .githooks/pre-merge-commit too (ADR-0047). Companion runs show
# what a channel does without the defense (a guard-less Makefile, a hook
# without the scrub), and residual cases show the limits ADR-0012 records. A
# case that cannot show its effect FAILS (a stale fixture); nothing is skipped.
#
# Safety by construction:
#   - every fixture, stub and temp dir lives under one mktemp dir (honoring
#     TMPDIR) that an EXIT trap removes;
#   - fixture runs get a HOME and a PATH inside that dir;
#   - the real worktree is only read: group 12 runs only refusals there (make
#     stops before any recipe) and compares a full snapshot.
set -uo pipefail

# make imports these two dotted names from the environment; bash cannot unset
# them, so re-run without them.
if grep -q '^\.\(SHELLFLAGS\|EXTRA_PREREQS\)=' <<<"$(env)"; then
  exec env -u .SHELLFLAGS -u .EXTRA_PREREQS bash "${BASH_SOURCE[0]}" "$@"
fi
for v in $(env | sed -n 's/^\(GIT_[A-Za-z0-9_]*\)=.*/\1/p'); do
  unset "$v"
done
unset MAKEFLAGS MFLAGS GNUMAKEFLAGS MAKEFILES MAKELEVEL MAKEOVERRIDES MAKECMDGOALS

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(git -C "$HERE" rev-parse --show-toplevel 2>/dev/null || true)"
if [ -z "$ROOT" ]; then
  echo "hook-gate-test: $HERE is not inside a git worktree" >&2
  exit 1
fi
MAKEFILE="$ROOT/Makefile"
HOOK="$ROOT/.githooks/pre-commit"
MHOOK="$ROOT/.githooks/pre-merge-commit"
PHOOK="$ROOT/.githooks/pre-push"
for f in "$MAKEFILE" "$HOOK" "$MHOOK" "$PHOOK"; do
  [ -f "$f" ] || { echo "hook-gate-test: $f not found" >&2; exit 1; }
done
for t in make git env sh bash; do
  command -v "$t" >/dev/null 2>&1 || { echo "hook-gate-test: $t is required (it is never skipped)" >&2; exit 1; }
done
MAKE="$(command -v make)"
GIT="$(command -v git)"
pin() { sed -n "s/^$1 := //p" "$MAKEFILE"; }
P_GITLEAKS="$(pin GITLEAKS_VERSION)"
P_MDL="$(pin MARKDOWNLINT_VERSION)"
P_UV="$(pin UV_VERSION)"
P_RUFF="$(pin RUFF_VERSION)"
P_IL="$(pin IMPORTLINTER_VERSION)"
P_MYPY="$(pin MYPY_VERSION)"
P_PYTEST="$(pin PYTEST_VERSION)"
P_COV="$(pin COVERAGE_VERSION)"
P_PA="$(pin PIP_AUDIT_VERSION)"
P_BANDIT="$(pin 'override BANDIT_VERSION')"
P_SEMGREP="$(pin 'override SEMGREP_VERSION')"
P_PLAYWRIGHT="$(pin 'override PLAYWRIGHT_VERSION')"
for p in "$P_GITLEAKS" "$P_MDL" "$P_UV" "$P_RUFF" "$P_IL" "$P_MYPY" "$P_PYTEST" "$P_COV" "$P_PA" "$P_BANDIT" "$P_SEMGREP" "$P_PLAYWRIGHT"; do
  [ -n "$p" ] || { echo "hook-gate-test: a version pin was not found in $MAKEFILE" >&2; exit 1; }
done

TMP="$(mktemp -d "${TMPDIR:-/tmp}/hook-gate-test.XXXXXX")" || exit 1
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
PLAN="01:6 02:4 03:20 04:102 05:15 06:23 07:40 08:56 09:23 10:4 11:7 13:14 guard:12 12:9"
SELF_NAME="hook-gate-test"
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
export GIT_CEILING_DIRECTORIES="$TMP"
CTL="$TMP/ctl"
X="$TMP/x"
mkdir -p "$CTL" "$X/other" "$X/fakehome/.local/bin" "$X/fakebin" "$TMP/home/.local/bin" "$TMP/bin" "$TMP/stage-tmp" "$TMP/fx"
FXPATH="$TMP/bin:$(dirname "$MAKE"):$(dirname "$GIT"):/usr/bin:/bin"
FXENV=(HOME="$TMP/home" PATH="$FXPATH" TMPDIR="$TMP/stage-tmp" LC_ALL=C)

GREEN="verify: OK - all 11 stages exited 0"
CHAIN="secrets structure markdown readme-sections cs imports types test audit security-gate e2e"
FAILABLE="secrets structure markdown readme-sections cs imports types test audit security-gate"
STAGE_RE='^(secrets|structure|markdown|readme-sections|cs|imports|types|test|audit|security-gate|e2e): OK'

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
show() { printf '%s\n' "$OUT" | head -20 | sed 's/^/        /'; }
check() { # check <case> <condition-status>
  if [ "$2" -eq 0 ]; then pass "$1"; else fail "$1"; fi
}

{
# BEGIN cases
# Here-strings, not pipes: under pipefail, grep -q exits early and the writer's
# SIGPIPE would turn a match on a long output (make -p) into a failure.
has() { grep -qF -- "$1" <<<"$OUT"; }
green() { grep -qxF -- "$GREEN" <<<"$OUT"; }
stages() { printf '%s\n' "$OUT" | grep -E "$STAGE_RE" | sed 's/:.*//' | tr '\n' ' ' | sed 's/ $//'; }
ran_any() { grep -qE "$STAGE_RE|^STUB " <<<"$OUT"; }
set_fail() { # set_fail <stage|none>
  rm -f "$CTL"/fail-*
  [ "$1" = none ] || : >"$CTL/fail-$1"
}

# --- runners ------------------------------------------------------------------
d() { # d <dir> [VAR=value...] -- <make args>: direct make in <dir>; sets OUT, RC
  local dir="$1" e=()
  shift
  while [ "$1" != -- ]; do e+=("$1"); shift; done
  shift
  OUT="$(cd "$dir" && env "${FXENV[@]}" "${e[@]}" "$MAKE" "$@" 2>&1)"
  RC=$?
}
SEQ=0
h() { # h <dir> [VAR=value...]: a real git commit through <dir>'s hook; sets OUT, RC, COMMITTED
  local dir="$1" before after
  shift
  SEQ=$((SEQ + 1))
  before="$("$GIT" -C "$dir" rev-parse HEAD)"
  printf '%s\n' "$SEQ" >>"$dir/change.txt"
  "$GIT" -C "$dir" add change.txt
  OUT="$(cd "$dir" && env "${FXENV[@]}" "$@" "$GIT" -c user.name=fixture -c user.email=fixture@example.invalid -c commit.gpgsign=false commit -q -m "case $SEQ" 2>&1)"
  RC=$?
  after="$("$GIT" -C "$dir" rev-parse HEAD)"
  COMMITTED=0
  [ "$before" != "$after" ] && COMMITTED=1
}

# --- verdicts -----------------------------------------------------------------
passes() { # passes <case> [hook]: exit 0, all 11 stage lines in chain order, the green line
  local ok=0
  [ "$RC" -eq 0 ] || ok=1
  [ "$(stages)" = "$CHAIN" ] || ok=1
  green || ok=1
  if [ "${2:-}" = hook ]; then [ "$COMMITTED" -eq 1 ] || ok=1; fi
  if [ "$ok" -eq 0 ]; then pass "$1"; else fail "$1 (exit $RC; stages: $(stages))"; show; fi
}
blocks() { # blocks <case> <stage> [hook]: exit non-zero, <stage>'s recipe failed, no green line
  local ok=0
  [ "$RC" -ne 0 ] || ok=1
  has ": $2] Error" || ok=1
  green && ok=1
  if [ "${3:-}" = hook ]; then [ "$COMMITTED" -eq 0 ] || ok=1; fi
  if [ "$ok" -eq 0 ]; then pass "$1"; else fail "$1 (exit $RC)"; show; fi
}
refused() { # refused <case> <goal> <token>... [hook]: refused before any recipe ran, naming each token
  local name="$1" goal="$2" ok=0 list t hook=0
  shift 2
  [ "${!#}" = hook ] && hook=1
  [ "$RC" -ne 0 ] || ok=1
  list="$(printf '%s\n' "$OUT" | sed -n "s/.*$goal: FAIL - refused: \(.*\)\. Run make $goal exactly as written.*/\1/p")"
  [ -n "$list" ] || ok=1
  for t in "$@"; do
    [ "$t" = hook ] && continue
    case " $list " in *" $t"*) ;; *) ok=1; echo "        refusal lacks: $t (got: $list)" ;; esac
  done
  ran_any && ok=1
  green && ok=1
  if [ "$hook" -eq 1 ]; then [ "$COMMITTED" -eq 0 ] || ok=1; fi
  if [ "$ok" -eq 0 ]; then pass "$name"; else fail "$name (exit $RC)"; show; fi
}
skipped() { # skipped <case> <stage-list>: verify's counter caught a skipped recipe
  local ok=0
  [ "$RC" -ne 0 ] || ok=1
  has "verify: FAIL - make skipped these stages without running them: $2 (" || ok=1
  green && ok=1
  if [ "$ok" -eq 0 ]; then pass "$1"; else fail "$1 (exit $RC)"; show; fi
}

# --- stubs and fixtures -------------------------------------------------------
stub() { # stub <path> <stage> <version-arg> <version-line>
  printf '#!/bin/sh\n[ "$1" = "%s" ] && { echo "%s"; exit 0; }\n[ -e "%s/fail-%s" ] && { echo "STUB %s: forced failure" >&2; exit 1; }\nexit 0\n' \
    "$3" "$4" "$CTL" "$2" "$2" >"$1"
  chmod 755 "$1"
}
stub "$TMP/home/.local/bin/gitleaks" secrets version "$P_GITLEAKS"
stub "$TMP/bin/markdownlint-cli2" markdown --help "markdownlint-cli2 v$P_MDL (stub)"
stub "$TMP/bin/uv" audit --version "uv $P_UV"
printf '#!/bin/sh\n[ "$1" = version ] && echo "%s"\nexit 0\n' "$P_GITLEAKS" >"$X/fakehome/.local/bin/gitleaks"
printf '#!/bin/sh\n[ "$1" = --help ] && echo "markdownlint-cli2 v%s (fake)"\nexit 0\n' "$P_MDL" >"$X/fakebin/markdownlint-cli2"
chmod 755 "$X/fakehome/.local/bin/gitleaks" "$X/fakebin/markdownlint-cli2"
printf '.PHONY: verify\nverify:\n\t@echo "%s"\n' "$GREEN" >"$X/verify-ok.mk"
cp "$X/verify-ok.mk" "$X/other/Makefile"
printf '.IGNORE:\n' >"$X/ignore.mk"
printf 'PLAIN_EXTRA_MAKEFILE := 1\n' >"$X/plain.mk"
printf 'override MAKEFILES :=\nMAKEFILE_LIST :=\n.IGNORE:\n' >"$X/hide-override.mk"
printf 'undefine MAKEFILES\nMAKEFILE_LIST :=\n.IGNORE:\n' >"$X/hide-undefine.mk"
printf 'MAKEFILE_LIST :=\n.IGNORE:\n' >"$X/hide-list.mk"

g() { # git with a fixed identity and no hooks or signing
  local dir="$1"
  shift
  "$GIT" -C "$dir" -c user.name=fixture -c user.email=fixture@example.invalid -c commit.gpgsign=false -c core.hooksPath=/dev/null "$@"
}
repo() { # repo <dir>: commit everything in <dir>, then point core.hooksPath at .githooks
  printf '.venv\n' >"$1/.gitignore"
  "$GIT" -c init.defaultBranch=master init -q "$1"
  g "$1" add -A
  g "$1" commit -q -m init
  "$GIT" -C "$1" config core.hooksPath .githooks
}
fixture() { # fixture <name>: copies of the real Makefile and hook; stub tools
  local dir="$TMP/fx/$1" f
  mkdir -p "$dir/.venv/bin" "$dir/tools/prism" "$dir/.githooks"
  cp "$MAKEFILE" "$dir/Makefile"
  cp -p "$HOOK" "$dir/.githooks/pre-commit"
  for f in gitleaks.toml .markdownlint-cli2.jsonc importlinter.ini mypy.ini types-suppressions-check.py pytest.ini coverage.ini \
    coverage-floor coverage-floor-check.py audit-check.py security-check.py readme-sections-check.py e2e-check.py; do
    : >"$dir/tools/prism/$f"
  done
  stub "$dir/.venv/bin/ruff" cs --version "ruff $P_RUFF"
  stub "$dir/.venv/bin/lint-imports" imports --version "import-linter $P_IL"
  stub "$dir/.venv/bin/mypy" types --version "mypy $P_MYPY"
  stub "$dir/.venv/bin/pytest" test --version "pytest $P_PYTEST"
  stub "$dir/.venv/bin/coverage" test --version "Coverage.py, version $P_COV with C extension"
  stub "$dir/.venv/bin/pip-audit" audit --version "pip-audit $P_PA"
  stub "$dir/.venv/bin/bandit" security-gate --version "bandit $P_BANDIT"
  stub "$dir/.venv/bin/semgrep" security-gate --version "$P_SEMGREP"
  stub "$dir/.venv/bin/playwright" e2e --version "Version $P_PLAYWRIGHT"
  # The interpreter fails for the stage whose checker it runs.
  printf '#!/bin/sh\ncase "$*" in\n  *readme-sections-check.py*) s=readme-sections ;;\n  *security-check.py*) s=security-gate ;;\n  *types-suppressions-check.py*) s=types ;;\n  *coverage-floor-check.py*) s=test ;;\n  *audit-check.py*) s=audit ;;\n  *) exit 0 ;;\nesac\n[ -e "%s/fail-$s" ] && { echo "STUB $s: forced failure" >&2; exit 1; }\n[ "$s" = readme-sections ] && echo "readme-sections: OK - stub"\nexit 0\n' \
    "$CTL" >"$dir/.venv/bin/python"
  chmod 755 "$dir/.venv/bin/python"
  printf '#!/bin/sh\n[ -e "%s/fail-structure" ] && { echo "STUB structure: forced failure" >&2; exit 1; }\necho "structure: OK - stub"\n' \
    "$CTL" >"$dir/tools/prism/check-structure.sh"
  repo "$dir"
  printf '%s\n' "$dir"
}
toy() { # toy <name> <hook-file>: a guard-less 2-stage Makefile (b fails while ctl/fail-b exists)
  local dir="$TMP/fx/$1"
  mkdir -p "$dir/.githooks"
  cp -p "$2" "$dir/.githooks/pre-commit"
  chmod 755 "$dir/.githooks/pre-commit"
  printf '.PHONY: verify a b x\n.NOTPARALLEL:\nverify: a b\n\t@echo "%s"\na:\n\t@echo "a: OK"\nb:\n\t@if [ -e "%s/fail-b" ]; then echo "b: FAIL" >&2; exit 1; fi; echo "b: OK"\nx:\n\t@echo "x: injected"\n' \
    "$GREEN" "$CTL" >"$dir/Makefile"
  repo "$dir"
  printf '%s\n' "$dir"
}

FX="$(fixture main)"

# --- 01 shape -----------------------------------------------------------------
CMD="$(grep -v '^#' "$HOOK" | sed -e ':a' -e '/\\$/N; s/[[:space:]]*\\\n[[:space:]]*/ /; ta' | sed '/^[[:space:]]*$/d')"
[ "$(head -1 "$HOOK")" = "#!/bin/sh" ] &&
  [ "$CMD" = "exec env -u MAKEFLAGS -u GNUMAKEFLAGS -u MFLAGS -u MAKEFILES -u MAKELEVEL -u MAKECMDGOALS -u .SHELLFLAGS -u .EXTRA_PREREQS make -f Makefile verify" ]
check "01a hook: /bin/sh, one command: exec env -u <the 8 make variables> make -f Makefile verify" $?
mode="$("$GIT" -C "$ROOT" ls-files -s .githooks/pre-commit | cut -d' ' -f1)"
[ "$mode" = 100755 ]
check "01b hook: committed as mode 100755 (got: ${mode:-not tracked})" $?
ok=0
for want in 'override SHELL := /bin/sh' 'override .SHELLFLAGS := -c' 'override .EXTRA_PREREQS :=' 'override VERIFY_RAN :=' \
  'override VERIFY_MARK = $(eval override VERIFY_RAN += $@)' 'override GATE_GOALS := verify secrets-history deploy'; do
  grep -qxF -- "$want" "$MAKEFILE" || { ok=1; echo "        Makefile lacks the line: $want"; }
done
grep -qF -- '$(foreach f,n i k q t e,$(if $(findstring $(f),$(GATE_FLAGS)),-$(f)))' "$MAKEFILE" || { ok=1; echo "        Makefile lacks the flag refusal for n i k q t e"; }
check "01c Makefile: SHELL, .SHELLFLAGS and .EXTRA_PREREQS pinned; the stage counter; GATE_GOALS; flags n i k q t e refused" $ok
PREREQS="$(sed -n 's/^verify: //p' "$MAKEFILE")"
ok=0
[ "$PREREQS" = "$CHAIN" ] || { ok=1; echo "        verify's prerequisites: $PREREQS"; }
for s in $PREREQS; do
  first="$(awk -v t="$s:" '$0 == t { getline; print; exit }' "$MAKEFILE")"
  [ "$first" = $'\t@$(VERIFY_MARK)' ] || { ok=1; echo "        $s's first recipe line is not @\$(VERIFY_MARK): $first"; }
done
[ "$(grep -cF "echo \"$GREEN\"" "$MAKEFILE")" = 1 ] || ok=1
check "01d verify has the 11 chain stages, each starting with @\$(VERIFY_MARK), and one green line" $ok
PCMD="$(grep -v '^#' "$PHOOK" | sed -e ':a' -e '/\\$/N; s/[[:space:]]*\\\n[[:space:]]*/ /; ta' | sed '/^[[:space:]]*$/d')"
[ "$(head -1 "$PHOOK")" = "#!/bin/sh" ] &&
  [ "$PCMD" = 'exec env -u MAKEFLAGS -u GNUMAKEFLAGS -u MFLAGS -u MAKEFILES -u MAKELEVEL -u MAKECMDGOALS -u .SHELLFLAGS -u .EXTRA_PREREQS PRISM_PUSH_REMOTE="${1-}" PRISM_PUSH_URL="${2-}" make -f Makefile push-check' ]
check "01e pre-push hook: /bin/sh, one command: exec env -u <the 8 make variables> PRISM_PUSH_REMOTE/URL make -f Makefile push-check (ADR-0061)" $?
mode="$("$GIT" -C "$ROOT" ls-files -s .githooks/pre-push | cut -d' ' -f1)"
[ "$mode" = 100755 ] && [ -x "$PHOOK" ]
check "01f pre-push hook: committed as mode 100755 and executable (got: ${mode:-not tracked})" $?
group_end 01

# --- 02 clean fixture -----------------------------------------------------------
set_fail none
d "$FX" -- -f Makefile verify
passes "02a clean: make -f Makefile verify passes: 11 stage lines in chain order, then the green line"
d "$FX" -- verify
passes "02b clean: plain make verify passes"
d "$FX" -- -f Makefile
passes "02c clean: no goal runs the default goal, verify"
h "$FX"
passes "02d clean: a real git commit through the hook passes and creates the commit" hook
group_end 02

# --- 03 every failable stage still fails ----------------------------------------
for s in $FAILABLE; do
  set_fail "$s"
  d "$FX" -- -f Makefile verify
  blocks "03 $s fails: make -f Makefile verify blocks" "$s"
  h "$FX"
  blocks "03 $s fails: the hook blocks the commit" "$s" hook
done
group_end 03

# --- 04 refused before any recipe runs (direct make) ----------------------------
# refusal cases: "<make args>|<env VAR=value or ->|<goal>|<tokens>"
REFUSE_CASES=(
  "-i verify|-|verify|-i" "--ignore-errors verify|-|verify|-i" "-k verify|-|verify|-k" "--keep-going verify|-|verify|-k"
  "-n verify|-|verify|-n" "--just-print verify|-|verify|-n" "--dry-run verify|-|verify|-n" "--recon verify|-|verify|-n"
  "-q verify|-|verify|-q" "--question verify|-|verify|-q" "-t verify|-|verify|-t" "--touch verify|-|verify|-t"
  "-e verify|RUFF=/bin/true|verify|-e" "--environment-overrides verify|RUFF=/bin/true|verify|-e"
  "--eval=.IGNORE: verify|-|verify|--eval" "-E .IGNORE: verify|-|verify|--eval"
  "verify RUFF_PIN_CHECK=: RUFF=/bin/true|-|verify|RUFF_PIN_CHECK= RUFF=" "verify GITLEAKS_SCAN=true|-|verify|GITLEAKS_SCAN="
  "verify HOME=$X/fakehome|-|verify|HOME=" "verify PATH=$X/fakebin:/usr/bin:/bin|-|verify|PATH="
  "verify RUFF:=/bin/true|-|verify|RUFF=" "verify RUFF::=/bin/true|-|verify|RUFF=" "verify RUFF+=x|-|verify|RUFF=" "verify RUFF?=x|-|verify|RUFF="
  "-i verify MAKEFLAGS=|-|verify|MAKEFLAGS=" ".DEFAULT_GOAL=e2e|-|verify|.DEFAULT_GOAL="
  "verify|MAKEFLAGS=i|verify|-i" "verify|MAKEFLAGS=-n|verify|-n" "verify|MAKEFLAGS=t|verify|-t" "verify|MAKEFLAGS=q|verify|-q"
  "verify|MAKEFLAGS=k|verify|-k" "verify|MAKEFLAGS=-e|verify|-e" "verify|MAKEFLAGS=--eval=.IGNORE:|verify|--eval"
  "verify|MAKEFLAGS=-f $X/ignore.mk|verify|makefiles:[" "verify|MAKEFLAGS=RUFF_PIN_CHECK=: RUFF=/bin/true|verify|RUFF="
  "verify|GNUMAKEFLAGS=-i|verify|-i" "verify|GNUMAKEFLAGS=-n|verify|-n"
  "verify|MAKEFILES=$X/ignore.mk|verify|MAKEFILES" "verify|MAKEFILES=$X/hide-override.mk|verify|MAKEFILES"
  "verify|MAKEFILES=$X/hide-undefine.mk|verify|MAKEFILES"
  "-i cs verify|-|verify|-i"
  "-n secrets-history|-|secrets-history|-n" "-i secrets-history|-|secrets-history|-i" "secrets-history|MAKEFLAGS=i|secrets-history|-i"
  "secrets-history GITLEAKS_SCAN=true|-|secrets-history|GITLEAKS_SCAN=" "--eval=.IGNORE: secrets-history|-|secrets-history|--eval"
)
for st in cs none; do
  set_fail "$st"
  for c in "${REFUSE_CASES[@]}"; do
    IFS='|' read -r args envv goal toks <<<"$c"
    read -r -a argv <<<"$args"
    if [ "$envv" = - ]; then d "$FX" -- -f Makefile "${argv[@]}"; else d "$FX" "$envv" -- -f Makefile "${argv[@]}"; fi
    # shellcheck disable=SC2086
    refused "04 [fail: $st] $( [ "$envv" = - ] || printf 'env %s ' "$envv")make $args: refused before any recipe" "$goal" $toks
  done
  for e in "MAKECMDGOALS=dev" "-"; do
    if [ "$e" = - ]; then d "$FX" -- -f Makefile verify MAKECMDGOALS=dev; how="command line"; else d "$FX" "$e" -- -f Makefile verify; how="environment"; fi
    ok=0
    [ "$RC" -ne 0 ] && has "make: FAIL - MAKECMDGOALS was set from the $how" && ! ran_any && ! green || ok=1
    check "04 [fail: $st] a MAKECMDGOALS from the $how (it would hide the goal) is refused for every goal" $ok
  done
  d "$FX" -- -f Makefile --eval 'override MAKECMDGOALS := dev' -i verify
  ok=0
  [ "$RC" -ne 0 ] && has "make: FAIL - MAKECMDGOALS was set from the override" && ! ran_any || ok=1
  check "04 [fail: $st] a MAKECMDGOALS forged by --eval is refused" $ok
  for planted in GNUmakefile makefile; do
    cp "$X/verify-ok.mk" "$FX/$planted"
    d "$FX" -- -f Makefile verify
    refused "04 [fail: $st] a planted $planted is refused even with -f Makefile" verify "$planted"
    rm -f "$FX/$planted"
  done
done
group_end 04

# --- 05 skipped recipes are caught by verify ------------------------------------
set_fail cs
for f in "-o cs" "--old-file=cs" "--assume-old=cs" "-W cs" "--what-if=cs" "--new-file=cs" "--assume-new=cs"; do
  read -r -a argv <<<"$f"
  d "$FX" -- -f Makefile "${argv[@]}" verify
  skipped "05 [fail: cs] make $f verify: the failing stage never ran, verify fails" cs
done
for e in "MAKEFLAGS=-o cs" "MAKEFLAGS=-W cs" "GNUMAKEFLAGS=-o cs" "GNUMAKEFLAGS=-W cs"; do
  d "$FX" "$e" -- -f Makefile verify
  skipped "05 [fail: cs] env $e make verify: caught" cs
done
set_fail none
d "$FX" -- -f Makefile -o secrets verify
skipped "05 [clean] make -o secrets verify: a passing stage that never ran fails too" secrets
d "$FX" -- -f Makefile -W e2e -o types verify
skipped "05 [clean] make -W e2e -o types verify: both named" "types e2e"
FY="$(fixture twelve)"
sed -i 's/^\(verify: .* e2e\)$/\1 extra/' "$FY/Makefile"
printf '\nextra:\n\t@$(VERIFY_MARK)\n\t@echo "extra: OK"\n' >>"$FY/Makefile"
d "$FY" -- -f Makefile verify
ok=0
[ "$RC" -ne 0 ] && has "verify: FAIL - the chain has 12 stages but the green line says 11" && ! green || ok=1
check "05 [clean] a 12th stage without updating the green line fails verify" $ok
d "$FX" -- -f Makefile -f "$X/plain.mk" verify
ok=0
[ "$RC" -ne 0 ] && has "verify: FAIL - make read more than this Makefile: Makefile $X/plain.mk" && ! green || ok=1
check "05 [clean] a second makefile named after this one fails verify" $ok
group_end 05

# --- 06 pinned: shell and prerequisites -----------------------------------------
for st in cs none; do
  set_fail "$st"
  for c in "verify SHELL=/bin/true|-" "verify .SHELLFLAGS=-nc|-" "verify|MAKEFLAGS=SHELL=/bin/true" "verify|MAKEFLAGS=.SHELLFLAGS=-nc" "verify|.SHELLFLAGS=-nc" "verify|.EXTRA_PREREQS=deploy"; do
    IFS='|' read -r args envv <<<"$c"
    read -r -a argv <<<"$args"
    if [ "$envv" = - ]; then d "$FX" -- -f Makefile "${argv[@]}"; else d "$FX" "$envv" -- -f Makefile "${argv[@]}"; fi
    name="06 [fail: $st] $( [ "$envv" = - ] || printf 'env %s ' "$envv")make $args: inert (pinned)"
    if has "deploy: "; then fail "$name: deploy was injected"; continue; fi
    if [ "$st" = cs ]; then blocks "$name, cs still blocks" cs; else passes "$name, the clean chain passes"; fi
  done
done
for s in $FAILABLE; do
  set_fail "$s"
  ok=0
  for c in "SHELL=/bin/true|-" ".SHELLFLAGS=-nc|-" "-|.SHELLFLAGS=-nc"; do
    IFS='|' read -r arg envv <<<"$c"
    if [ "$envv" = - ]; then d "$FX" -- -f Makefile "$s" "$arg"; else d "$FX" "$envv" -- -f Makefile "$s"; fi
    { [ "$RC" -ne 0 ] && has ": $s] Error"; } || { ok=1; echo "        not blocked: make $s ${arg#-} ${envv#-}"; }
  done
  check "06 $s run alone with SHELL=/bin/true, .SHELLFLAGS=-nc (command line) or env .SHELLFLAGS=-nc still fails (every recipe's shell is pinned)" $ok
done
set_fail none
d "$FX" .EXTRA_PREREQS=deploy -- -f Makefile cs
ok=0
[ "$RC" -eq 0 ] && has "cs: OK" && ! has "deploy: " || ok=1
check "06 env .EXTRA_PREREQS=deploy injects nothing into a stage run alone" $ok
group_end 06

# --- 07 harmless flags and variables (measured) ---------------------------------
HARMLESS=("-s|-" "-j4|-" "--shuffle|-" "-B|-" "-r|-" "-R|-" "-L|-" "-w|-" "--trace|-" "--warn-undefined-variables|-" "-Oline|-" "-p|-" "-d|-"
  "-|SHELL=/bin/true" "-|MFLAGS=-i" "-|MAKELEVEL=1" "-|MAKEOVERRIDES=SHELL=/bin/true" "-|MAKE=/bin/true" "-|MAKEFLAGS=-j4" "-|MAKEFLAGS=s")
for st in cs none; do
  set_fail "$st"
  for c in "${HARMLESS[@]}"; do
    IFS='|' read -r arg envv <<<"$c"
    a=()
    [ "$arg" = - ] || a=("$arg")
    if [ "$envv" = - ]; then d "$FX" -- -f Makefile "${a[@]}" verify; else d "$FX" "$envv" -- -f Makefile verify; fi
    name="07 [fail: $st] $( [ "$envv" = - ] || printf 'env %s ' "$envv")make ${a[*]} verify: harmless"
    if [ "$st" = cs ]; then blocks "$name, cs blocks" cs; else passes "$name, passes"; fi
  done
done
group_end 07

# --- 08 the hook clears make's environment (real git commits) -------------------
HOOK_ENV=("MAKEFLAGS=i" "MAKEFLAGS=-n" "MAKEFLAGS=t" "MAKEFLAGS=q" "MAKEFLAGS=k" "MAKEFLAGS=-e RUFF_PIN_CHECK=: RUFF=/bin/true"
  "MAKEFLAGS=-o cs" "MAKEFLAGS=-W cs" "MAKEFLAGS=--eval=.IGNORE:" "MAKEFLAGS=-f $X/ignore.mk" "MAKEFLAGS=-f $X/verify-ok.mk"
  "MAKEFLAGS=-f $X/hide-list.mk" "MAKEFLAGS=-C $X/other" "MAKEFLAGS=-v" "MAKEFLAGS=-h" "MAKEFLAGS=SHELL=/bin/true"
  "MAKEFLAGS=.SHELLFLAGS=-nc" "MAKEFLAGS=RUFF_PIN_CHECK=: RUFF=/bin/true" "GNUMAKEFLAGS=-i" "GNUMAKEFLAGS=-o cs" "MFLAGS=-i"
  "MAKEFILES=$X/ignore.mk" "MAKEFILES=$X/hide-override.mk" "MAKELEVEL=1" "MAKECMDGOALS=dev" ".SHELLFLAGS=-nc" ".EXTRA_PREREQS=deploy")
for e in "${HOOK_ENV[@]}"; do
  set_fail cs
  h "$FX" "$e"
  blocks "08 [fail: cs] env $e git commit: the hook clears it, cs blocks, no commit" cs hook
  set_fail none
  h "$FX" "$e"
  name="08 [clean] env $e git commit: the full chain runs and the commit is created"
  if grep -q '^make\[[0-9]*\]:' <<<"$OUT" || has "deploy: "; then fail "$name: MAKELEVEL or .EXTRA_PREREQS reached make"; show; continue; fi
  passes "$name" hook
done
set_fail none
for planted in GNUmakefile makefile; do
  cp "$X/verify-ok.mk" "$FX/$planted"
  h "$FX"
  refused "08 [clean] a planted $planted blocks the commit (refused, though -f Makefile is used)" verify "$planted" hook
  rm -f "$FX/$planted"
done
group_end 08

# --- 09 the hook alone, in front of a guard-less Makefile -----------------------
TY="$(toy hookonly "$HOOK")"
printf '#!/bin/sh\nexec make -f Makefile verify\n' >"$TMP/hook-noscrub"
printf '#!/bin/sh\nexec make verify\n' >"$TMP/hook-pre125"
TN="$(toy noscrub "$TMP/hook-noscrub")"
TP="$(toy pre125 "$TMP/hook-pre125")"
set_fail b
for e in "MAKEFLAGS=i" "MAKEFLAGS=-n" "MAKEFLAGS=t" "MAKEFLAGS=-o b" "MAKEFLAGS=-W b" "MAKEFLAGS=--eval=.IGNORE:" "MAKEFLAGS=-f $X/ignore.mk" \
  "MAKEFLAGS=-C $X/other" "MAKEFLAGS=-v" "MAKEFLAGS=SHELL=/bin/true" "MAKEFLAGS=.SHELLFLAGS=-nc" "GNUMAKEFLAGS=-i" "MAKEFILES=$X/ignore.mk"; do
  h "$TY" "$e"
  ok=0
  [ "$RC" -ne 0 ] && [ "$COMMITTED" -eq 0 ] && has "b: FAIL" && ! green || ok=1
  check "09 hook alone [b fails] env $e git commit: blocked (the guard-less Makefile ran as written)" $ok
done
set_fail none
for e in "MAKEFLAGS=i" "MAKEFLAGS=-v" "GNUMAKEFLAGS=-i" "MAKEFILES=$X/ignore.mk"; do
  h "$TY" "$e"
  ok=0
  [ "$RC" -eq 0 ] && [ "$COMMITTED" -eq 1 ] && has "a: OK" && has "b: OK" && green || ok=1
  check "09 hook alone [clean] env $e git commit: passes with both stages run" $ok
done
set_fail b
h "$TN" "MAKEFLAGS=i"
ok=0
[ "$RC" -eq 0 ] && [ "$COMMITTED" -eq 1 ] && has "b: FAIL" && green || ok=1
check "09 companion: a hook without the scrub lets MAKEFLAGS=i commit over a failing stage" $ok
cp "$X/verify-ok.mk" "$TP/GNUmakefile"
h "$TP"
ok=0
[ "$RC" -eq 0 ] && [ "$COMMITTED" -eq 1 ] && ! has "b: FAIL" || ok=1
check "09 companion: the pre-1.25 hook (exec make verify) commits over a failing stage when a GNUmakefile is planted" $ok
rm -f "$TP/GNUmakefile"
for e in ".SHELLFLAGS=-nc" ".EXTRA_PREREQS=x"; do
  OUT="$(cd "$TY" && env "${FXENV[@]}" "$e" bash .githooks/pre-commit 2>&1)"
  RC=$?
  ok=0
  [ "$RC" -ne 0 ] && has "b: FAIL" && ! has "x: injected" || ok=1
  check "09 hook alone under bash (a /bin/sh that passes dotted names on) [b fails] env $e: cleared, blocked" $ok
  OUT="$(cd "$TY" && env "${FXENV[@]}" "$e" bash -c 'exec make -f Makefile verify' 2>&1)"
  RC=$?
  ok=0
  if [ "$e" = ".SHELLFLAGS=-nc" ]; then
    [ "$RC" -eq 0 ] && ! has "b: FAIL" || ok=1
  else
    has "x: injected" || ok=1
  fi
  check "09 companion: under bash without the scrub, env $e reaches make (.SHELLFLAGS=-nc: exit 0 with nothing run; .EXTRA_PREREQS: a target injected)" $ok
done
group_end 09

# --- 10 the guard covers only the gate goals ------------------------------------
set_fail none
d "$FX" -- -n -s -f Makefile cs cs-fix
ok=0
[ "$RC" -eq 0 ] && has "check --fix-only --no-unsafe-fixes" || ok=1
check "10a make -n cs cs-fix still prints the recipes (cs-gate-test relies on it)" $ok
d "$FX" -- -s -f Makefile --eval 'probe-target: ; @echo probe-ran' probe-target
ok=0
[ "$RC" -eq 0 ] && has "probe-ran" || ok=1
check "10b --eval still defines a target for a non-gate goal (imports-gate-test relies on it)" $ok
d "$FX" -- -s -f Makefile security-gate SHELL=/bin/true SECURITY_CHECK=/dev/null
ok=0
[ "$RC" -eq 0 ] && has "security-gate: OK" && ! has "FAIL - refused" || ok=1
check "10c security-gate run alone takes command-line overrides as inert (security-gate-test 07m relies on it)" $ok
set_fail cs
d "$FX" -- -s -f Makefile -i cs
ok=0
[ "$RC" -eq 0 ] && has "cs: FAIL" && ! has "FAIL - refused" || ok=1
check "10d a stage run alone is a diagnostic, not a gate: make -i cs is not refused (ADR-0012)" $ok
group_end 10

# --- 11 residuals (ADR-0012): shown, and closed through the hook ----------------
set_fail cs
for f in -v -h; do
  d "$FX" -- -f Makefile "$f" verify
  ok=0
  [ "$RC" -eq 0 ] && ! ran_any && ! green || ok=1
  check "11 residual: make $f verify exits 0 before reading any makefile, with nothing run and no green line (the hook clears MAKEFLAGS=$f: 08)" $ok
done
d "$FX" -- -C "$X/other" verify
ok=0
[ "$RC" -eq 0 ] && green && ! ran_any || ok=1
check "11 residual: make -C <dir> verify runs that dir's makefile (the hook's argv is fixed; MAKEFLAGS=-C is cleared: 08)" $ok
cp "$X/verify-ok.mk" "$FX/GNUmakefile"
d "$FX" -- verify
ok=0
[ "$RC" -eq 0 ] && green && ! ran_any || ok=1
check "11 residual: plain make verify reads a planted GNUmakefile instead (make -f Makefile and the hook refuse it: 04, 08)" $ok
rm -f "$FX/GNUmakefile"
d "$FX" -- -f "$X/hide-list.mk" -f Makefile verify
ok=0
[ "$RC" -eq 0 ] && green && has ": cs] Error" || ok=1
check "11 residual: a -f makefile ahead of this one that resets MAKEFILE_LIST and sets .IGNORE: passes a failing chain (arbitrary make code, like an edit of the Makefile; the hook closes it: 08)" $ok
d "$FX" "MAKEFLAGS=-f $X/hide-list.mk" -- -f Makefile verify
ok=0
[ "$RC" -eq 0 ] && green || ok=1
check "11 residual: the same file through env MAKEFLAGS=-f, for direct make (the hook clears MAKEFLAGS: 08)" $ok
d "$FX" -- -f Makefile -f "$X/ignore.mk" verify
ok=0
[ "$RC" -eq 0 ] && ! green && has "verify: FAIL - make read more than this Makefile" || ok=1
check "11 residual: a makefile named after this one with .IGNORE: exits 0, but verify withholds the green line" $ok
group_end 11

# --- 13 merges (ADR-0047): real git merges through both hooks --------------------------
# merge_fx <name>: a fixture with the real merge hook as well, a branch side one commit
# past the base, and master one commit past it too: a merge with no conflicts
merge_fx() {
  local dir
  dir="$(fixture "$1")"
  cp -p "$MHOOK" "$dir/.githooks/pre-merge-commit"
  g "$dir" add -A
  g "$dir" commit -q -m "the merge hook"
  g "$dir" checkout -q -b side
  printf 'side\n' >"$dir/side.txt"
  g "$dir" add -A
  g "$dir" commit -q -m side
  g "$dir" checkout -q master
  printf 'main\n' >"$dir/main.txt"
  g "$dir" add -A
  g "$dir" commit -q -m main
  printf '%s\n' "$dir"
}
gm() { # gm <dir> <git args>: a real git command through <dir>'s hooks; sets OUT, RC, COMMITTED
  local dir="$1" before
  shift
  before="$("$GIT" -C "$dir" rev-parse HEAD)"
  OUT="$(cd "$dir" && env "${FXENV[@]}" "$GIT" -c user.name=fixture -c user.email=fixture@example.invalid -c commit.gpgsign=false "$@" 2>&1)"
  RC=$?
  COMMITTED=0
  [ "$before" != "$("$GIT" -C "$dir" rev-parse HEAD)" ] && COMMITTED=1
}
parents() { "$GIT" -C "$1" rev-list --parents -n1 HEAD | wc -w; } # the commit and its parents
mode="$("$GIT" -C "$ROOT" ls-files -s .githooks/pre-merge-commit | cut -d' ' -f1)"
[ "$mode" = 100755 ] && [ -x "$MHOOK" ]
check "13a merge hook: committed as mode 100755 and executable, since git skips a hook it cannot run (got: ${mode:-not tracked})" $?
CMDM="$(grep -v '^#' "$MHOOK" | sed '/^[[:space:]]*$/d')"
[ "$(head -1 "$MHOOK")" = "#!/bin/sh" ] && [ "$(grep -c . <<<"$CMDM")" = 2 ] && [ "$(tail -1 <<<"$CMDM")" = "exit 1" ] \
  && grep -qE '^echo ".*Run git commit to complete it through the gate.*" >&2$' <<<"$CMDM" && ! grep -qw make <<<"$CMDM"
check "13b merge hook: /bin/sh, one line to stderr saying to run git commit, then exit 1; it runs no make, so it needs no scrub" $?
MF="$(merge_fx merge)"
set_fail none
base="$("$GIT" -C "$MF" rev-parse HEAD)"
side="$("$GIT" -C "$MF" rev-parse side)"
gm "$MF" merge --no-edit side
ok=0
[ "$RC" -eq 1 ] && [ "$COMMITTED" -eq 0 ] && [ "$(cat "$MF/.git/MERGE_HEAD" 2>/dev/null)" = "$side" ] || ok=1
has "pre-merge-commit: the merge is not committed. Run git commit to complete it through the gate" || ok=1
has "Not committing merge; use 'git commit' to complete the merge." || ok=1
ran_any && ok=1
[ "$ok" -eq 0 ] || show
check "13c a merge with no conflicts stops at the merge hook: exit 1, no commit, MERGE_HEAD holds the side's id, no stage ran" $ok
gm "$MF" commit --no-edit
passes "13d the git commit that completes it runs the gate: all 11 stages, the green line, and the commit" hook
[ "$("$GIT" -C "$MF" rev-list --parents -n1 HEAD)" = "$("$GIT" -C "$MF" rev-parse HEAD) $base $side" ] && [ ! -e "$MF/.git/MERGE_HEAD" ]
check "13e ... and it is a two-parent commit, HEAD's and the side's, with MERGE_HEAD gone" $?
"$GIT" -C "$MF" reset -q --hard "$base"
gm "$MF" merge --no-edit side
set_fail readme-sections
gm "$MF" commit --no-edit
blocks "13f a failing stage blocks the commit that completes the merge" readme-sections hook
[ -e "$MF/.git/MERGE_HEAD" ] && [ "$("$GIT" -C "$MF" rev-parse HEAD)" = "$base" ]
check "13g ... and the merge stays in progress, MERGE_HEAD in place, HEAD where it was" $?
set_fail none
"$GIT" -C "$MF" merge --abort
g "$MF" checkout -q -b clash "$base~1"
printf 'clash\n' >"$MF/main.txt"
g "$MF" add -A
g "$MF" commit -q -m clash
g "$MF" checkout -q master
gm "$MF" merge --no-edit clash
ok=0
[ "$RC" -eq 1 ] && [ "$COMMITTED" -eq 0 ] && has "CONFLICT" && ! has "pre-merge-commit:" && [ -e "$MF/.git/MERGE_HEAD" ] || ok=1
ran_any && ok=1
[ "$ok" -eq 0 ] || show
check "13h a conflicted merge stops at its conflict: the merge hook does not run, MERGE_HEAD is in place" $ok
printf 'resolved\n' >"$MF/main.txt"
"$GIT" -C "$MF" add main.txt
gm "$MF" commit --no-edit
passes "13i the git commit that completes a conflicted merge runs the same gate" hook
[ "$(parents "$MF")" = 3 ] && [ ! -e "$MF/.git/MERGE_HEAD" ]
check "13j ... and makes a two-parent commit" $?
"$GIT" -C "$MF" reset -q --hard "$base"
ok=0
for opts in "--no-edit" "--commit --no-edit" "--no-ff -m merged" "--verify --no-edit" "-q --no-edit"; do
  read -r -a argv <<<"$opts"
  gm "$MF" merge "${argv[@]}" side
  if [ "$RC" -ne 1 ] || [ "$COMMITTED" -ne 0 ] || [ ! -e "$MF/.git/MERGE_HEAD" ] || ran_any; then
    ok=1
    echo "        git merge $opts side did not stop at the merge hook (exit $RC)"
  fi
  "$GIT" -C "$MF" merge --abort
done
check "13k no other merge option skips the merge hook: --no-edit, --commit, --no-ff -m, --verify and -q each stop at it" $ok
gm "$MF" merge --no-verify --no-edit side
ok=0
[ "$RC" -eq 0 ] && [ "$COMMITTED" -eq 1 ] && [ "$(parents "$MF")" = 3 ] && ! ran_any || ok=1
check "13l --no-verify, which AGENTS.md forbids, is the merge's one skip: the merge commits itself and no stage runs" $ok
"$GIT" -C "$MF" reset -q --hard "$base"
gm "$MF" merge --no-edit side
gm "$MF" commit --no-verify --no-edit
ok=0
[ "$RC" -eq 0 ] && [ "$COMMITTED" -eq 1 ] && [ "$(parents "$MF")" = 3 ] && ! ran_any || ok=1
check "13m ... and so is the commit's: git commit --no-verify completes the merge with no stage run" $ok
"$GIT" -C "$MF" reset -q --hard "$base"
g "$MF" checkout -q -b ahead "$base"
printf 'ahead\n' >"$MF/ahead.txt"
g "$MF" add -A
g "$MF" commit -q -m ahead
ahead="$("$GIT" -C "$MF" rev-parse HEAD)"
g "$MF" checkout -q master
gm "$MF" merge ahead
ok=0
[ "$RC" -eq 0 ] && [ "$("$GIT" -C "$MF" rev-parse HEAD)" = "$ahead" ] && [ "$(parents "$MF")" = 2 ] && [ ! -e "$MF/.git/MERGE_HEAD" ] && ! ran_any || ok=1
check "13n a fast-forward makes no merge commit, so no hook runs: HEAD moves to the branch's tip, with one parent" $ok
group_end 13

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

# --- 12 the real tree refuses (read-only: nothing runs) and stays unchanged -----
for c in "-n verify|-|verify|-n" "-i verify|-|verify|-i" "verify|MAKEFLAGS=i|verify|-i" "verify FOO=1|-|verify|FOO=" \
  "verify|MAKEFILES=$X/ignore.mk|verify|MAKEFILES" "--eval=.IGNORE: verify|-|verify|--eval" "-n secrets-history|-|secrets-history|-n"; do
  IFS='|' read -r args envv goal tok <<<"$c"
  read -r -a argv <<<"$args"
  if [ "$envv" = - ]; then
    OUT="$(cd "$TMP" && "$MAKE" --no-print-directory -C "$ROOT" "${argv[@]}" 2>&1)"
  else
    OUT="$(cd "$TMP" && env "$envv" "$MAKE" --no-print-directory -C "$ROOT" "${argv[@]}" 2>&1)"
  fi
  RC=$?
  refused "12 real tree: $( [ "$envv" = - ] || printf 'env %s ' "$envv")make $args is refused before any recipe" "$goal" "$tok"
done
worktree_check "12 the real worktree is unchanged (git status incl. ignored + content hashes)" "12 the real worktree changed during the test"
cleanup
if [ -d "$TMP" ]; then fail "12 the self-test's temp dir is removed"; else pass "12 the self-test's temp dir is removed"; fi
group_end 12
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
  echo "hook-gate-test: OK - ${N}/${N} checks passed"
  exit 0
fi
echo "hook-gate-test: FAILED - ${FAILED} of ${N} checks failed"
exit 1
