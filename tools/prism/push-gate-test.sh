#!/usr/bin/env bash
# Self-test for the pre-push leak check (.githooks/pre-push, Makefile push-check,
# and tools/prism/push-check.py; ADR-0061).
#
# Run on demand: tools/prism/push-gate-test.sh
# Uses temp repositories, temp bare remotes, and fake HOME directories only.
# Never reads, creates, or modifies ~/.config/prism on the real host.
# Fake secrets and private terms are generated at run time and masked in diagnostics.
set -uo pipefail

unset GITLEAKS_CONFIG GITLEAKS_CONFIG_TOML GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE \
  GIT_CONFIG_PARAMETERS GIT_CONFIG_COUNT GIT_ATTR_SOURCE \
  PRISM_PUSH_REMOTE PRISM_PUSH_URL \
  MAKEFLAGS GNUMAKEFLAGS MFLAGS MAKEFILES MAKELEVEL MAKECMDGOALS
export GIT_CONFIG_GLOBAL=/dev/null
export GIT_CONFIG_NOSYSTEM=1

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(git -C "$HERE" rev-parse --show-toplevel 2>/dev/null || true)"
if [ -z "$ROOT" ]; then
  echo "push-gate-test: $HERE is not inside a git worktree" >&2
  exit 1
fi

MAKEFILE="$ROOT/Makefile"
PHOOK="$ROOT/.githooks/pre-push"
CHECKER="$ROOT/tools/prism/push-check.py"
CONFIG="$ROOT/tools/prism/gitleaks.toml"
for f in "$MAKEFILE" "$PHOOK" "$CHECKER" "$CONFIG"; do
  [ -f "$f" ] || { echo "push-gate-test: $f not found" >&2; exit 1; }
done
for t in make git env sh bash python3 bwrap; do
  command -v "$t" >/dev/null 2>&1 || { echo "push-gate-test: $t is required (it is never skipped)" >&2; exit 1; }
done

MAKE="$(command -v make)"
GIT="$(command -v git)"
PYTHON3="$(command -v python3)"
BWRAP="$(command -v bwrap)"

PIN="$(sed -n 's/^GITLEAKS_VERSION := //p' "$MAKEFILE")"
if [ -z "$PIN" ]; then
  echo "push-gate-test: GITLEAKS_VERSION not found in $MAKEFILE" >&2
  exit 1
fi
GL=""
if [ -x "${HOME:-}/.local/bin/gitleaks" ]; then
  GL="${HOME}/.local/bin/gitleaks"
else
  GL="$(command -v gitleaks || true)"
fi
if [ -z "$GL" ]; then
  echo "push-gate-test: gitleaks not found in ~/.local/bin or on PATH" >&2
  exit 1
fi
GL_VER="$("$GL" version 2>/dev/null || true)"
if [ "$GL_VER" != "$PIN" ]; then
  echo "push-gate-test: $GL reports '$GL_VER'; pinned version is $PIN" >&2
  exit 1
fi

TMP="$(mktemp -d "${TMPDIR:-/tmp}/push-gate-test.XXXXXX")" || exit 1
TMP="$(cd "$TMP" && pwd -P)" || exit 1
cleanup() {
  if [ -n "${TMP:-}" ] && [ -d "$TMP" ]; then
    chmod -R u+rwx -- "$TMP" 2>/dev/null || true
    rm -rf -- "$TMP"
  fi
}

# --- completion ledger (ROADMAP Session 1.30) ----------------------------------
PLAN="01:4 02:4 03:7 04:9 05:2 06:3 07:6 08:9 09:4 10:4 11:7 guard:12 12:3"
SELF_NAME="push-gate-test"
GUARD_ARGS=("$@")
DONE=""
GROUP_MARK=0
BODY_ENDED=0
REACHED_VERDICT=0
COMPLETE=0
group_end() {
  DONE="${DONE:+$DONE }$1:$((N - GROUP_MARK))"
  GROUP_MARK=$N
}
on_exit() {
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
STAGE_TMP="$TMP/stage-tmp"
FXBIN="$TMP/bin"
mkdir -p "$STAGE_TMP" "$FXBIN" "$TMP/fx"
export TMPDIR="$STAGE_TMP"
ln -s "$GL" "$FXBIN/gitleaks"
FXPATH="$FXBIN:$(dirname "$MAKE"):$(dirname "$GIT"):$(dirname "$PYTHON3"):/usr/bin:/bin"

snapshot() {
  "$GIT" -C "$ROOT" --no-optional-locks status --porcelain --untracked-files=all --ignored 2>&1
  (cd "$ROOT" && "$GIT" --no-optional-locks ls-files -z -c -o --exclude-standard | xargs -0 -r sha256sum 2>/dev/null)
}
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
worktree_check() {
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
FAKES=()
pass() {
  N=$((N + 1))
  echo "PASS  $1"
}
fail() {
  N=$((N + 1))
  FAILED=$((FAILED + 1))
  echo "FAIL  $1"
}
mask() {
  local s="$1" f
  for f in "${FAKES[@]}"; do
    [ -n "$f" ] && s="${s//"$f"/<fake>}"
  done
  printf '%s' "$s"
}
show() {
  local m
  m="$(mask "$OUT")"
  printf '%s\n' "$m" | head -20 | sed 's/^/        /'
}
check() {
  if [ "$2" -eq 0 ]; then pass "$1"; else fail "$1"; fi
}

{
# BEGIN cases

rand_from() {
  LC_ALL=C tr -dc "$1" </dev/urandom 2>/dev/null | head -c "$2"
}
rnd() { rand_from 'A-Za-z0-9' "$1"; }
rnd_lower() { rand_from 'a-z0-9' "$1"; }
stripe_fake() {
  local p="sk" m="test" s
  s="$(printf '%s_%s_%s' "$p" "$m" "$(rnd 24)")"
  FAKES+=("$s")
  printf '%s' "$s"
}
term_fake() {
  local s="privterm$(rnd_lower 10)"
  FAKES+=("$s")
  printf '%s' "$s"
}

g() {
  local dir="$1"
  shift
  "$GIT" -C "$dir" -c user.name=fixture -c user.email=fixture@example.invalid \
    -c commit.gpgsign=false -c core.hooksPath=/dev/null "$@"
}

make_home() { # make_home <path> [term...]: fake HOME with 0600 private-terms
  local h="$1" t
  shift
  mkdir -p "$h/.config/prism"
  chmod 700 "$h/.config/prism"
  : >"$h/.config/prism/private-terms"
  for t in "$@"; do
    printf '%s\n' "$t" >>"$h/.config/prism/private-terms"
  done
  chmod 600 "$h/.config/prism/private-terms"
}

# fixture <name> [term...]: sets FX_REPO, FX_BARE, FX_HOME
fixture() {
  local name="$1"
  shift
  local base="$TMP/fx/$name"
  FX_REPO="$base/repo"
  FX_BARE="$base/remote.git"
  FX_HOME="$base/home"
  mkdir -p "$FX_REPO/.githooks" "$FX_REPO/tools/prism" "$FX_BARE"
  "$GIT" -c init.defaultBranch=master init -q --bare "$FX_BARE"
  "$GIT" -c init.defaultBranch=master init -q "$FX_REPO"
  cp "$MAKEFILE" "$FX_REPO/Makefile"
  cp -p "$PHOOK" "$FX_REPO/.githooks/pre-push"
  chmod 755 "$FX_REPO/.githooks/pre-push"
  cp "$CHECKER" "$FX_REPO/tools/prism/push-check.py"
  cp "$CONFIG" "$FX_REPO/tools/prism/gitleaks.toml"
  printf 'seed\n' >"$FX_REPO/README.md"
  g "$FX_REPO" add -A
  g "$FX_REPO" commit -q -m 'initial clean commit'
  "$GIT" -C "$FX_REPO" remote add origin "$FX_BARE"
  "$GIT" -C "$FX_REPO" config core.hooksPath .githooks
  make_home "$FX_HOME" "$@"
}

# push_fx <repo> <home> [path_override] [env_kv...] -- <git push args...>
push_fx() {
  local repo="$1" home="$2" path_use="$3"
  shift 3
  local extra=()
  while [ "$#" -gt 0 ] && [ "$1" != "--" ]; do
    extra+=("$1")
    shift
  done
  [ "${1:-}" = "--" ] && shift
  OUT="$(cd "$repo" && env -i PATH="$path_use" HOME="$home" TMPDIR="$STAGE_TMP" LC_ALL=C "${extra[@]}" \
    "$GIT" -c user.name=fixture -c user.email=fixture@example.invalid -c commit.gpgsign=false \
    push "$@" 2>&1)"
  RC=$?
}

ref_at() {
  "$GIT" -C "$1" rev-parse --verify "$2" 2>/dev/null || echo "absent"
}

# assert_blocked <case> <bare> <ref> <before_sha> <expected_needle> [forbidden...]
assert_blocked() {
  local title="$1" bare="$2" ref="$3" before="$4" needle="$5"
  shift 5
  local ok=0 after v
  after="$(ref_at "$bare" "$ref")"
  if [ "$RC" -eq 0 ]; then
    echo "        expected non-zero exit, got 0"
    ok=1
  fi
  if [ "$after" != "$before" ]; then
    echo "        remote ref $ref changed: before=$before after=$after"
    ok=1
  fi
  if [ -n "$needle" ] && ! grep -qF -- "$needle" <<<"$OUT"; then
    echo "        missing expected diagnostic: $needle"
    ok=1
  fi
  for v in "$@"; do
    case "$OUT" in
      *"$v"*)
        echo "        LEAKED forbidden value in output"
        ok=1
        ;;
    esac
  done
  if [ "$ok" -eq 0 ]; then
    pass "$title"
  else
    fail "$title"
    show
  fi
}

# --- 01 hook shape, forwarding, and clean push ---------------------------------
CMD="$(grep -v '^#' "$PHOOK" | sed -e ':a' -e '/\\$/N; s/[[:space:]]*\\\n[[:space:]]*/ /; ta' | sed '/^[[:space:]]*$/d')"
[ -x "$PHOOK" ] && [ "$(head -1 "$PHOOK")" = "#!/bin/sh" ] \
  && [ "$CMD" = 'exec env -u MAKEFLAGS -u GNUMAKEFLAGS -u MFLAGS -u MAKEFILES -u MAKELEVEL -u MAKECMDGOALS -u .SHELLFLAGS -u .EXTRA_PREREQS PRISM_PUSH_REMOTE="${1-}" PRISM_PUSH_URL="${2-}" make -f Makefile push-check' ]
check "01a pre-push hook is executable, /bin/sh, scrubs the 8 make vars, passes remote/URL, and runs make -f Makefile push-check" $?

TOY_BASE="$TMP/fx/toy01"
TOY_REPO="$TOY_BASE/repo"
TOY_BARE="$TOY_BASE/remote.git"
mkdir -p "$TOY_REPO/.githooks" "$TOY_BARE"
"$GIT" -c init.defaultBranch=master init -q --bare "$TOY_BARE"
"$GIT" -c init.defaultBranch=master init -q "$TOY_REPO"
cp -p "$PHOOK" "$TOY_REPO/.githooks/pre-push"
chmod 755 "$TOY_REPO/.githooks/pre-push"
cat >"$TOY_REPO/Makefile" <<'MKEOF'
.PHONY: push-check
push-check:
	@printf 'REMOTE=%s\nURL=%s\n' "$$PRISM_PUSH_REMOTE" "$$PRISM_PUSH_URL" >"$(CURDIR)/seen.txt"
	@cat >>"$(CURDIR)/seen.txt"
MKEOF
g "$TOY_REPO" add -A
g "$TOY_REPO" commit -q -m 'toy'
"$GIT" -C "$TOY_REPO" remote add origin "$TOY_BARE"
"$GIT" -C "$TOY_REPO" config core.hooksPath .githooks
TOY_HEAD="$("$GIT" -C "$TOY_REPO" rev-parse HEAD)"
push_fx "$TOY_REPO" "$TMP/fx/toy01" "$FXPATH" -- origin master
[ "$RC" -eq 0 ] \
  && grep -qxF "REMOTE=origin" "$TOY_REPO/seen.txt" \
  && grep -qxF "URL=$TOY_BARE" "$TOY_REPO/seen.txt" \
  && grep -qxF "refs/heads/master $TOY_HEAD refs/heads/master 0000000000000000000000000000000000000000" "$TOY_REPO/seen.txt"
check "01b pre-push forwards remote, URL, and git stdin ref updates unchanged into make push-check" $?

T1="$(term_fake)"
fixture clean01 "$T1"
HEAD1="$("$GIT" -C "$FX_REPO" rev-parse HEAD)"
push_fx "$FX_REPO" "$FX_HOME" "$FXPATH" -- -u origin master
[ "$RC" -eq 0 ] && [ "$(ref_at "$FX_BARE" refs/heads/master)" = "$HEAD1" ]
check "01c a clean initial push passes and lands in the bare remote" $?

printf 'second clean file\n' >"$FX_REPO/clean.txt"
g "$FX_REPO" add clean.txt
g "$FX_REPO" commit -q -m 'add clean file'
HEAD2="$("$GIT" -C "$FX_REPO" rev-parse HEAD)"
push_fx "$FX_REPO" "$FX_HOME" "$FXPATH" -- origin master
[ "$RC" -eq 0 ] && [ "$(ref_at "$FX_BARE" refs/heads/master)" = "$HEAD2" ]
check "01d a second clean push passes and advances the remote" $?
group_end 01

# --- 02 fake key in an added file ---------------------------------------------
T2="$(term_fake)"
fixture secfile02 "$T2"
push_fx "$FX_REPO" "$FX_HOME" "$FXPATH" -- -u origin master
BASE02="$(ref_at "$FX_BARE" refs/heads/master)"
K02A="$(stripe_fake)"
printf 'token = "%s"\n' "$K02A" >"$FX_REPO/leak.py"
g "$FX_REPO" add leak.py
g "$FX_REPO" commit -q -m 'add file'
push_fx "$FX_REPO" "$FX_HOME" "$FXPATH" -- origin master
assert_blocked "02a a fake key in an added file is blocked and redacted" "$FX_BARE" refs/heads/master "$BASE02" "secret redacted" "$K02A"

fixture secprose02 "$T2"
push_fx "$FX_REPO" "$FX_HOME" "$FXPATH" -- -u origin master
BASE02B="$(ref_at "$FX_BARE" refs/heads/master)"
PW02B="Fake-$(rnd 10)-9!"
FAKES+=("$PW02B")
printf 'login with gate-user:%s for access\n' "$PW02B" >"$FX_REPO/notes.md"
g "$FX_REPO" add notes.md
g "$FX_REPO" commit -q -m 'add docs'
push_fx "$FX_REPO" "$FX_HOME" "$FXPATH" -- origin master
assert_blocked "02b a prose credential pair in an added file is blocked and redacted" "$FX_BARE" refs/heads/master "$BASE02B" "secret redacted" "$PW02B"

fixture secpath02 "$T2"
push_fx "$FX_REPO" "$FX_HOME" "$FXPATH" -- -u origin master
BASE02C="$(ref_at "$FX_BARE" refs/heads/master)"
K02C="$(stripe_fake)"
SENS02="dir/${T2}-secret.py"
FAKES+=("$SENS02")
mkdir -p "$FX_REPO/dir"
printf 'token = "%s"\n' "$K02C" >"$FX_REPO/$SENS02"
g "$FX_REPO" add "$SENS02"
g "$FX_REPO" commit -q -m 'add file'
push_fx "$FX_REPO" "$FX_HOME" "$FXPATH" -- origin master
assert_blocked "02c a fake key in a file whose path holds a listed term prints a file name and hides both the key and the term" "$FX_BARE" refs/heads/master "$BASE02C" "a file name:1" "$K02C" "$T2" "$SENS02"

H02D="$TMP/fx/h02d-missing"
mkdir -p "$H02D"
FAKES+=("$H02D")
push_fx "$FX_REPO" "$H02D" "$FXPATH" -- origin master
assert_blocked "02d with a missing private-terms list, a full-history secret finding still hides the file path (fail closed)" "$FX_BARE" refs/heads/master "$BASE02C" "a file name:1" "$K02C" "$T2" "$SENS02" "$H02D"
group_end 02

# --- 03 fake key in commit message and annotated tag message -------------------
T3="$(term_fake)"
fixture secmsg03 "$T3"
push_fx "$FX_REPO" "$FX_HOME" "$FXPATH" -- -u origin master
BASE03="$(ref_at "$FX_BARE" refs/heads/master)"
K03A="$(stripe_fake)"
printf 'clean body\n' >"$FX_REPO/clean.txt"
g "$FX_REPO" add clean.txt
g "$FX_REPO" commit -q -m "clean file with key $K03A in message"
push_fx "$FX_REPO" "$FX_HOME" "$FXPATH" -- origin master
assert_blocked "03a a fake key only in a commit message is blocked and redacted" "$FX_BARE" refs/heads/master "$BASE03" "commit message" "$K03A"

fixture sectag03 "$T3"
push_fx "$FX_REPO" "$FX_HOME" "$FXPATH" -- -u origin master
K03B="$(stripe_fake)"
g "$FX_REPO" tag -a v-bad -m "release note with $K03B"
push_fx "$FX_REPO" "$FX_HOME" "$FXPATH" -- origin v-bad
assert_blocked "03b a fake key only in an annotated tag message is blocked and redacted" "$FX_BARE" refs/tags/v-bad "absent" "tag message" "$K03B"

g "$FX_REPO" tag -a v-good -m "clean release tag"
TAG_OID="$("$GIT" -C "$FX_REPO" rev-parse v-good)"
push_fx "$FX_REPO" "$FX_HOME" "$FXPATH" -- origin v-good
[ "$RC" -eq 0 ] && [ "$(ref_at "$FX_BARE" refs/tags/v-good)" = "$TAG_OID" ]
check "03c a clean annotated tag passes and lands in the remote" $?

K03D="$(stripe_fake)"
g "$FX_REPO" tag -a v-inner -m "inner note with $K03D"
g "$FX_REPO" -c advice.nestedTag=false tag -a v-outer -m "clean outer tag" v-inner
push_fx "$FX_REPO" "$FX_HOME" "$FXPATH" -- origin v-outer
assert_blocked "03d a fake key in the inner tag of a tag chain is blocked and redacted" "$FX_BARE" refs/tags/v-outer "absent" "tag message" "$K03D"

BLOB03="$(printf 'clean blob\n' | "$GIT" -C "$FX_REPO" hash-object -w --stdin)"
g "$FX_REPO" tag -a v-blob -m "clean blob tag" "$BLOB03"
push_fx "$FX_REPO" "$FX_HOME" "$FXPATH" -- origin v-blob
assert_blocked "03e an annotated tag that points at a blob is refused (fail closed)" "$FX_BARE" refs/tags/v-blob "absent" "points at a blob, which push-check cannot scan"

TREE03="$("$GIT" -C "$FX_REPO" rev-parse 'HEAD^{tree}')"
g "$FX_REPO" tag v-tree "$TREE03"
push_fx "$FX_REPO" "$FX_HOME" "$FXPATH" -- origin v-tree
assert_blocked "03f a ref that points straight at a tree is refused (fail closed)" "$FX_BARE" refs/tags/v-tree "absent" "pushed ref points at a tree"

fixture mergetag03 "$T3"
push_fx "$FX_REPO" "$FX_HOME" "$FXPATH" -- -u origin master
B03G="$(ref_at "$FX_BARE" refs/heads/master)"
K03G="$(stripe_fake)"
TREE03G="$("$GIT" -C "$FX_REPO" rev-parse 'HEAD^{tree}')"
WHO03="fixture <fixture@example.invalid> 1700000000 +0000"
M03G="$(printf 'tree %s\nparent %s\nauthor %s\ncommitter %s\nmergetag object %s\n type commit\n tag v-signed\n tagger %s\n \n release with %s\n\nclean merge message\n' \
  "$TREE03G" "$B03G" "$WHO03" "$WHO03" "$B03G" "$WHO03" "$K03G" | "$GIT" -C "$FX_REPO" hash-object -t commit -w --stdin)"
"$GIT" -C "$FX_REPO" update-ref refs/heads/master "$M03G"
push_fx "$FX_REPO" "$FX_HOME" "$FXPATH" -- origin master
assert_blocked "03g a fake key in a commit's mergetag header is blocked and redacted" "$FX_BARE" refs/heads/master "$B03G" "mergetag" "$K03G"
group_end 03

# --- 04 listed term in every field, case-insensitivity, and NFKC ---------------
T4="$(term_fake)"
fixture term04a "$T4"
push_fx "$FX_REPO" "$FX_HOME" "$FXPATH" -- -u origin master
B04A="$(ref_at "$FX_BARE" refs/heads/master)"
printf 'line 1\ncontains %s here\n' "$T4" >"$FX_REPO/doc.txt"
g "$FX_REPO" add doc.txt
g "$FX_REPO" commit -q -m 'add doc'
push_fx "$FX_REPO" "$FX_HOME" "$FXPATH" -- origin master
assert_blocked "04a listed term in an added line is blocked with path:line and no term" "$FX_BARE" refs/heads/master "$B04A" "doc.txt:2" "$T4"

fixture term04b "$T4"
push_fx "$FX_REPO" "$FX_HOME" "$FXPATH" -- -u origin master
B04B="$(ref_at "$FX_BARE" refs/heads/master)"
SENS_PATH="dir/${T4}-notes.txt"
FAKES+=("$SENS_PATH")
mkdir -p "$FX_REPO/dir"
printf 'clean contents\n' >"$FX_REPO/$SENS_PATH"
g "$FX_REPO" add "$SENS_PATH"
g "$FX_REPO" commit -q -m 'add file'
push_fx "$FX_REPO" "$FX_HOME" "$FXPATH" -- origin master
assert_blocked "04b listed term in a file name is blocked and names neither the term nor the path" "$FX_BARE" refs/heads/master "$B04B" "a file name" "$T4" "$SENS_PATH"

fixture term04c "$T4"
push_fx "$FX_REPO" "$FX_HOME" "$FXPATH" -- -u origin master
B04C="$(ref_at "$FX_BARE" refs/heads/master)"
AE04="${T4}@private.invalid"
FAKES+=("$AE04")
printf 'clean\n' >"$FX_REPO/a.txt"
g "$FX_REPO" add a.txt
GIT_AUTHOR_EMAIL="$AE04" g "$FX_REPO" commit -q -m 'clean msg'
push_fx "$FX_REPO" "$FX_HOME" "$FXPATH" -- origin master
assert_blocked "04c listed term in author email is blocked and email is withheld" "$FX_BARE" refs/heads/master "$B04C" "author email" "$T4" "$AE04"

fixture term04d "$T4"
push_fx "$FX_REPO" "$FX_HOME" "$FXPATH" -- -u origin master
B04D="$(ref_at "$FX_BARE" refs/heads/master)"
CN04="Name ${T4} Person"
FAKES+=("$CN04")
printf 'clean\n' >"$FX_REPO/b.txt"
g "$FX_REPO" add b.txt
GIT_COMMITTER_NAME="$CN04" g "$FX_REPO" commit -q -m 'clean msg'
push_fx "$FX_REPO" "$FX_HOME" "$FXPATH" -- origin master
assert_blocked "04d listed term in committer name is blocked and withheld" "$FX_BARE" refs/heads/master "$B04D" "committer name" "$T4" "$CN04"

fixture term04e "$T4"
push_fx "$FX_REPO" "$FX_HOME" "$FXPATH" -- -u origin master
B04E="$(ref_at "$FX_BARE" refs/heads/master)"
printf 'clean\n' >"$FX_REPO/c.txt"
g "$FX_REPO" add c.txt
g "$FX_REPO" commit -q -m "commit mentioning $T4"
push_fx "$FX_REPO" "$FX_HOME" "$FXPATH" -- origin master
assert_blocked "04e listed term in commit message is blocked and withheld" "$FX_BARE" refs/heads/master "$B04E" "commit message" "$T4"

fixture term04f "$T4"
push_fx "$FX_REPO" "$FX_HOME" "$FXPATH" -- -u origin master
TE04="${T4}@tagger.invalid"
FAKES+=("$TE04")
GIT_COMMITTER_EMAIL="$TE04" g "$FX_REPO" tag -a v-tagger -m 'clean tag msg'
push_fx "$FX_REPO" "$FX_HOME" "$FXPATH" -- origin v-tagger
assert_blocked "04f listed term in annotated tagger is blocked and withheld" "$FX_BARE" refs/tags/v-tagger "absent" "tagger" "$T4" "$TE04"

fixture term04g "$T4"
push_fx "$FX_REPO" "$FX_HOME" "$FXPATH" -- -u origin master
B04G="$(ref_at "$FX_BARE" refs/heads/master)"
T4_UPPER="$(printf '%s' "$T4" | tr 'a-z' 'A-Z')"
FAKES+=("$T4_UPPER")
printf 'value = %s\n' "$T4_UPPER" >"$FX_REPO/upper.txt"
g "$FX_REPO" add upper.txt
g "$FX_REPO" commit -q -m 'uppercase variant'
push_fx "$FX_REPO" "$FX_HOME" "$FXPATH" -- origin master
assert_blocked "04g matching ignores case and withholds the uppercase match" "$FX_BARE" refs/heads/master "$B04G" "term 1" "$T4" "$T4_UPPER"

fixture term04h "$T4"
push_fx "$FX_REPO" "$FX_HOME" "$FXPATH" -- -u origin master
B04H="$(ref_at "$FX_BARE" refs/heads/master)"
T4_FW="$("$PYTHON3" -I -B -c 'import sys; print("".join(chr(ord(c)+0xFEE0) if 33 <= ord(c) <= 126 else c for c in sys.argv[1]))' "$T4")"
FAKES+=("$T4_FW")
printf 'fullwidth %s\n' "$T4_FW" >"$FX_REPO/fw.txt"
g "$FX_REPO" add fw.txt
g "$FX_REPO" commit -q -m 'nfkc variant'
push_fx "$FX_REPO" "$FX_HOME" "$FXPATH" -- origin master
assert_blocked "04h matching NFKC-normalizes fullwidth characters and withholds the value" "$FX_BARE" refs/heads/master "$B04H" "term 1" "$T4" "$T4_FW"

fixture term04i "$T4"
printf '\357\273\277%s\n' "$T4" >"$FX_HOME/.config/prism/private-terms"
push_fx "$FX_REPO" "$FX_HOME" "$FXPATH" -- -u origin master
B04I="$(ref_at "$FX_BARE" refs/heads/master)"
printf 'bom %s\n' "$T4" >"$FX_REPO/bom.txt"
g "$FX_REPO" add bom.txt
g "$FX_REPO" commit -q -m 'bom check'
push_fx "$FX_REPO" "$FX_HOME" "$FXPATH" -- origin master
assert_blocked "04i a byte-order mark before the first listed term does not hide it" "$FX_BARE" refs/heads/master "$B04I" "bom.txt:1" "$T4"
group_end 04

# --- 05 derived term: home directory path only (Change 2) ----------------------
fixture deriv05a
push_fx "$FX_REPO" "$FX_HOME" "$FXPATH" -- -u origin master
B05A="$(ref_at "$FX_BARE" refs/heads/master)"
FAKES+=("$FX_HOME")
printf 'path = %s/work\n' "$FX_HOME" >"$FX_REPO/cfg.txt"
g "$FX_REPO" add cfg.txt
g "$FX_REPO" commit -q -m 'add path'
push_fx "$FX_REPO" "$FX_HOME" "$FXPATH" -- origin master
assert_blocked "05a derived home directory path blocks with an empty list and is withheld" "$FX_BARE" refs/heads/master "$B05A" "derived: home directory" "$FX_HOME"

fixture deriv05b
push_fx "$FX_REPO" "$FX_HOME" "$FXPATH" -- -u origin master
printf 'ordinary file\n' >"$FX_REPO/ok.txt"
g "$FX_REPO" add ok.txt
GIT_AUTHOR_EMAIL="person@example.org" GIT_COMMITTER_EMAIL="person@example.org" g "$FX_REPO" commit -q -m 'ordinary commit'
H05B="$("$GIT" -C "$FX_REPO" rev-parse HEAD)"
push_fx "$FX_REPO" "$FX_HOME" "$FXPATH" -- origin master
[ "$RC" -eq 0 ] && [ "$(ref_at "$FX_BARE" refs/heads/master)" = "$H05B" ]
check "05b with an empty list, an unlisted non-noreply user.email is not derived and passes" $?
group_end 05

# --- 06 only new commits are checked; first push scans root --------------------
T6="$(term_fake)"
fixture hist06 "$T6"
printf 'already published %s\n' "$T6" >"$FX_REPO/old.txt"
g "$FX_REPO" add old.txt
g "$FX_REPO" commit -q -m 'old published commit'
# Seed the remote directly to simulate already-published history.
g "$FX_REPO" push -q --no-verify -u origin master
printf 'new clean line\n' >"$FX_REPO/new.txt"
g "$FX_REPO" add new.txt
g "$FX_REPO" commit -q -m 'new clean commit'
H06A="$("$GIT" -C "$FX_REPO" rev-parse HEAD)"
push_fx "$FX_REPO" "$FX_HOME" "$FXPATH" -- origin master
[ "$RC" -eq 0 ] && [ "$(ref_at "$FX_BARE" refs/heads/master)" = "$H06A" ]
check "06a a term already on the remote does not block a later clean push" $?

printf 'cleaned up\n' >"$FX_REPO/old.txt"
g "$FX_REPO" add old.txt
g "$FX_REPO" commit -q -m 'remove old line'
H06B="$("$GIT" -C "$FX_REPO" rev-parse HEAD)"
push_fx "$FX_REPO" "$FX_HOME" "$FXPATH" -- origin master
[ "$RC" -eq 0 ] && [ "$(ref_at "$FX_BARE" refs/heads/master)" = "$H06B" ]
check "06b deleting a line that held a listed term passes (only added lines count)" $?

fixture root06 "$T6"
printf 'root leak %s\n' "$T6" >>"$FX_REPO/README.md"
g "$FX_REPO" add README.md
g "$FX_REPO" commit -q --amend -m 'root commit with term'
push_fx "$FX_REPO" "$FX_HOME" "$FXPATH" -- origin master
assert_blocked "06c a first push to an empty remote checks the root commit" "$FX_BARE" refs/heads/master "absent" "term 1" "$T6"
group_end 06

# --- 07 merge resolution and ASCII inside binary file --------------------------
T7="$(term_fake)"
fixture merge07 "$T7"
printf 'base line\n' >"$FX_REPO/shared.txt"
g "$FX_REPO" add shared.txt
g "$FX_REPO" commit -q -m 'shared base'
push_fx "$FX_REPO" "$FX_HOME" "$FXPATH" -- -u origin master
B07A="$(ref_at "$FX_BARE" refs/heads/master)"
g "$FX_REPO" checkout -q -b branch-a
printf 'side a\n' >"$FX_REPO/shared.txt"
g "$FX_REPO" add shared.txt
g "$FX_REPO" commit -q -m 'side a'
g "$FX_REPO" checkout -q master
printf 'side b\n' >"$FX_REPO/shared.txt"
g "$FX_REPO" add shared.txt
g "$FX_REPO" commit -q -m 'side b'
g "$FX_REPO" merge --no-commit branch-a >/dev/null 2>&1 || true
printf 'resolved with %s\n' "$T7" >"$FX_REPO/shared.txt"
g "$FX_REPO" add shared.txt
g "$FX_REPO" commit -q -m 'resolve conflict'
push_fx "$FX_REPO" "$FX_HOME" "$FXPATH" -- origin master
assert_blocked "07a a listed term added only in a merge conflict resolution is blocked" "$FX_BARE" refs/heads/master "$B07A" "term 1" "$T7"

fixture bin07 "$T7"
push_fx "$FX_REPO" "$FX_HOME" "$FXPATH" -- -u origin master
B07B="$(ref_at "$FX_BARE" refs/heads/master)"
"$PYTHON3" -I -B -c '
import pathlib, sys
data = b"\x89PNG\r\n\x1a\n\x00\x00\x00\x0dIHDR\x00\xff\xfe" + sys.argv[2].encode("ascii") + b"\x00\x00\xff\xd9"
pathlib.Path(sys.argv[1]).write_bytes(data)
' "$FX_REPO/img.bin" "$T7"
g "$FX_REPO" add img.bin
g "$FX_REPO" commit -q -m 'add binary'
push_fx "$FX_REPO" "$FX_HOME" "$FXPATH" -- origin master
assert_blocked "07b a listed term in ASCII inside a binary file is blocked" "$FX_BARE" refs/heads/master "$B07B" "term 1" "$T7"

fixture cfgmerge07 "$T7"
printf 'base line\n' >"$FX_REPO/shared.txt"
g "$FX_REPO" add shared.txt
g "$FX_REPO" commit -q -m 'shared base'
push_fx "$FX_REPO" "$FX_HOME" "$FXPATH" -- -u origin master
B07C="$(ref_at "$FX_BARE" refs/heads/master)"
g "$FX_REPO" checkout -q -b side-c
printf 'side a\n' >"$FX_REPO/shared.txt"
g "$FX_REPO" add shared.txt
g "$FX_REPO" commit -q -m 'side a'
g "$FX_REPO" checkout -q master
printf 'side b\n' >"$FX_REPO/shared.txt"
g "$FX_REPO" add shared.txt
g "$FX_REPO" commit -q -m 'side b'
g "$FX_REPO" merge --no-commit side-c >/dev/null 2>&1 || true
printf 'resolved %s\n' "$T7" >"$FX_REPO/shared.txt"
g "$FX_REPO" add shared.txt
g "$FX_REPO" commit -q -m 'merge conflict'
"$GIT" -C "$FX_REPO" config log.diffMerges combined
push_fx "$FX_REPO" "$FX_HOME" "$FXPATH" -- origin master
assert_blocked "07c repo config log.diffMerges=combined cannot hide a term in a merge resolution" "$FX_BARE" refs/heads/master "$B07C" "term 1" "$T7"

fixture cfgroot07 "$T7"
printf 'root %s\n' "$T7" >>"$FX_REPO/README.md"
g "$FX_REPO" add README.md
g "$FX_REPO" commit -q --amend -m 'root with term'
"$GIT" -C "$FX_REPO" config log.showRoot false
push_fx "$FX_REPO" "$FX_HOME" "$FXPATH" -- origin master
assert_blocked "07d repo config log.showRoot=false cannot hide a term in the root commit" "$FX_BARE" refs/heads/master "absent" "term 1" "$T7"

fixture cfgblank07 "$T7"
printf 'line 1\n\nline 3\n' >"$FX_REPO/blank.txt"
g "$FX_REPO" add blank.txt
g "$FX_REPO" commit -q -m 'seed blank context'
push_fx "$FX_REPO" "$FX_HOME" "$FXPATH" -- -u origin master
B07E="$(ref_at "$FX_BARE" refs/heads/master)"
printf 'line 1\n\nline 3\nadded %s\n' "$T7" >"$FX_REPO/blank.txt"
g "$FX_REPO" add blank.txt
g "$FX_REPO" commit -q -m 'add after blank context'
"$GIT" -C "$FX_REPO" config diff.suppressBlankEmpty true
"$GIT" -C "$FX_REPO" config diff.noprefix true
"$GIT" -C "$FX_REPO" config diff.mnemonicPrefix true
"$GIT" -C "$FX_REPO" config diff.relative true
"$GIT" -C "$FX_REPO" config log.showSignature true
push_fx "$FX_REPO" "$FX_HOME" "$FXPATH" -- origin master
assert_blocked "07e repo config diff.suppressBlankEmpty/noprefix/mnemonicPrefix/relative cannot hide added lines after a blank line" "$FX_BARE" refs/heads/master "$B07E" "blank.txt:4" "$T7"

fixture replace07 "$T7"
push_fx "$FX_REPO" "$FX_HOME" "$FXPATH" -- -u origin master
B07F="$(ref_at "$FX_BARE" refs/heads/master)"
printf 'real leak %s\n' "$T7" >"$FX_REPO/real.txt"
g "$FX_REPO" add real.txt
g "$FX_REPO" commit -q -m 'real dirty commit'
DIRTY07F="$("$GIT" -C "$FX_REPO" rev-parse HEAD)"
BASE_TREE07F="$("$GIT" -C "$FX_REPO" rev-parse "${B07F}^{tree}")"
CLEAN07F="$(printf 'clean replacement\n' | g "$FX_REPO" commit-tree "$BASE_TREE07F" -p "$B07F")"
g "$FX_REPO" replace "$DIRTY07F" "$CLEAN07F"
push_fx "$FX_REPO" "$FX_HOME" "$FXPATH" -- origin master
assert_blocked "07f a git replace ref cannot substitute a clean commit to hide a listed term" "$FX_BARE" refs/heads/master "$B07F" "term 1" "$T7"
group_end 07

# --- 08 fail closed + comments-only list ---------------------------------------
T8="$(term_fake)"
fixture fail08 "$T8"
push_fx "$FX_REPO" "$FX_HOME" "$FXPATH" -- -u origin master
printf 'clean change\n' >"$FX_REPO/clean.txt"
g "$FX_REPO" add clean.txt
g "$FX_REPO" commit -q -m 'clean change'
B08="$(ref_at "$FX_BARE" refs/heads/master)"

H08A="$TMP/fx/h08a"
mkdir -p "$H08A"
push_fx "$FX_REPO" "$H08A" "$FXPATH" -- origin master
assert_blocked "08a missing private-terms list fails closed with a fix line" "$FX_BARE" refs/heads/master "$B08" "install -m 600 /dev/null ~/.config/prism/private-terms"

H08B="$TMP/fx/h08b"
make_home "$H08B" "$T8"
chmod 644 "$H08B/.config/prism/private-terms"
push_fx "$FX_REPO" "$H08B" "$FXPATH" -- origin master
assert_blocked "08b mode 0644 list fails closed with chmod fix and no term" "$FX_BARE" refs/heads/master "$B08" "chmod 600 ~/.config/prism/private-terms" "$T8"

H08C="$TMP/fx/h08c"
mkdir -p "$H08C/.config/prism"
printf '%s\n' "$T8" >"$H08C/real-terms"
chmod 600 "$H08C/real-terms"
ln -s "$H08C/real-terms" "$H08C/.config/prism/private-terms"
push_fx "$FX_REPO" "$H08C" "$FXPATH" -- origin master
assert_blocked "08c symlink private-terms fails closed with fix and no term" "$FX_BARE" refs/heads/master "$B08" "symlink" "$T8"

H08D="$TMP/fx/h08d"
mkdir -p "$H08D/.config/prism"
: >"$H08D/.config/prism/private-terms"
chmod 600 "$H08D/.config/prism/private-terms"
OUT="$("$BWRAP" --ro-bind / / --dev /dev --proc /proc --bind "$TMP" "$TMP" \
  --ro-bind /etc/hosts "$H08D/.config/prism/private-terms" \
  --unshare-net --die-with-parent --new-session --chdir "$FX_REPO" \
  env -i PATH="$FXPATH" HOME="$H08D" TMPDIR="$STAGE_TMP" LC_ALL=C \
  "$GIT" -c user.name=fixture -c user.email=fixture@example.invalid -c commit.gpgsign=false \
  push origin master 2>&1)"
RC=$?
assert_blocked "08d someone else's file fails closed with fix and leaks no content" "$FX_BARE" refs/heads/master "$B08" "not owned by your user" "localhost"

H08E="$TMP/fx/h08e"
SHORT8="$(rnd_lower 3)"
FAKES+=("$SHORT8")
make_home "$H08E" "$SHORT8"
push_fx "$FX_REPO" "$H08E" "$FXPATH" -- origin master
assert_blocked "08e a 3-character term fails closed with fix and withholds the term" "$FX_BARE" refs/heads/master "$B08" "shorter than 4" "$SHORT8"

NOGL="$TMP/no-gl"
mkdir -p "$NOGL"
find /usr/bin -mindepth 1 -maxdepth 1 ! -name gitleaks ! -name '.*' -exec ln -s -t "$NOGL" {} +
[ -L /bin ] || find /bin -mindepth 1 -maxdepth 1 ! -name gitleaks ! -name '.*' -exec ln -sf -t "$NOGL" {} +
FAKES+=("$FX_HOME")
push_fx "$FX_REPO" "$FX_HOME" "$NOGL" -- origin master
assert_blocked "08f missing gitleaks fails closed with install fix and hides home path" "$FX_BARE" refs/heads/master "$B08" "gitleaks not found" "$FX_HOME"

H08G="$TMP/fx/h08g"
FAKES+=("$H08G")
make_home "$H08G" "$T8"
mkdir -p "$H08G/.local/bin"
printf '#!/bin/sh\nif [ "$1" = version ]; then echo 0.0.1; exit 0; fi\nexit 0\n' >"$H08G/.local/bin/gitleaks"
chmod 755 "$H08G/.local/bin/gitleaks"
push_fx "$FX_REPO" "$H08G" "$FXPATH" -- origin master
assert_blocked "08g wrong-version gitleaks stub fails closed naming the pin and hides home path" "$FX_BARE" refs/heads/master "$B08" "pinned version is $PIN" "$H08G"

NOPY="$TMP/no-py"
mkdir -p "$NOPY"
ln -s "$GL" "$NOPY/gitleaks"
find /usr/bin -mindepth 1 -maxdepth 1 ! -name python3 ! -name gitleaks ! -name '.*' -exec ln -s -t "$NOPY" {} +
[ -L /bin ] || find /bin -mindepth 1 -maxdepth 1 ! -name python3 ! -name gitleaks ! -name '.*' -exec ln -sf -t "$NOPY" {} +
push_fx "$FX_REPO" "$FX_HOME" "$NOPY" -- origin master
assert_blocked "08h missing python3 fails closed with fix" "$FX_BARE" refs/heads/master "$B08" "python3 not found"

H08I="$TMP/fx/h08i"
mkdir -p "$H08I/.config/prism"
printf '# comment line\n\n   # indented comment\n' >"$H08I/.config/prism/private-terms"
chmod 600 "$H08I/.config/prism/private-terms"
H08_HEAD="$("$GIT" -C "$FX_REPO" rev-parse HEAD)"
push_fx "$FX_REPO" "$H08I" "$FXPATH" -- origin master
[ "$RC" -eq 0 ] && [ "$(ref_at "$FX_BARE" refs/heads/master)" = "$H08_HEAD" ] && grep -qF "0 listed" <<<"$OUT"
check "08i a comments-only 0600 list passes a clean push and notes 0 listed" $?
group_end 08

# --- 09 branch deletion passes; MAKEFLAGS=-i and -k hardened (Change 1) --------
T9="$(term_fake)"
fixture del09 "$T9"
push_fx "$FX_REPO" "$FX_HOME" "$FXPATH" -- -u origin master
g "$FX_REPO" checkout -q -b feat
printf 'feature\n' >"$FX_REPO/feat.txt"
g "$FX_REPO" add feat.txt
g "$FX_REPO" commit -q -m 'feature commit'
push_fx "$FX_REPO" "$FX_HOME" "$FXPATH" -- origin feat
g "$FX_REPO" checkout -q master
push_fx "$FX_REPO" "$FX_HOME" "$FXPATH" -- origin --delete feat
[ "$RC" -eq 0 ] && [ "$(ref_at "$FX_BARE" refs/heads/feat)" = "absent" ]
check "09a pushing a branch deletion passes and removes the remote branch" $?

B09="$(ref_at "$FX_BARE" refs/heads/master)"
K09="$(stripe_fake)"
printf 'dirty %s and %s\n' "$T9" "$K09" >"$FX_REPO/dirty.txt"
g "$FX_REPO" add dirty.txt
g "$FX_REPO" commit -q -m 'dirty commit'

push_fx "$FX_REPO" "$FX_HOME" "$FXPATH" "MAKEFLAGS=-i" -- origin master
assert_blocked "09b MAKEFLAGS=-i in the environment still blocks a dirty push through the hook" "$FX_BARE" refs/heads/master "$B09" "secret redacted" "$T9" "$K09"

push_fx "$FX_REPO" "$FX_HOME" "$FXPATH" "MAKEFLAGS=-k" -- origin master
assert_blocked "09c MAKEFLAGS=-k in the environment still blocks a dirty push through the hook" "$FX_BARE" refs/heads/master "$B09" "secret redacted" "$T9" "$K09"

ok09d=0
grep -qxF 'override GATE_GOALS := verify secrets-history deploy' "$MAKEFILE" || ok09d=1
! grep -qE '^verify:.*[ ]push-check( |$)' "$MAKEFILE" || ok09d=1
for spec in "MAKEFLAGS=-i|" "MAKEFLAGS=-k|" "-|-i" "-|-k" "-|-n" "-|--eval=.IGNORE:" "-|GITLEAKS_SCAN=true"; do
  ev="${spec%%|*}"
  arg="${spec#*|}"
  if [ "$ev" = "-" ]; then
    OUT="$(cd "$FX_REPO" && env -i PATH="$FXPATH" HOME="$FX_HOME" TMPDIR="$STAGE_TMP" LC_ALL=C "$MAKE" "$arg" push-check 2>&1)"
  else
    OUT="$(cd "$FX_REPO" && env -i PATH="$FXPATH" HOME="$FX_HOME" TMPDIR="$STAGE_TMP" LC_ALL=C "$ev" "$MAKE" push-check 2>&1)"
  fi
  RC=$?
  if [ "$RC" -ne 2 ] || ! grep -qF "push-check: FAIL - refused:" <<<"$OUT" || ! grep -qF "ADR-0061" <<<"$OUT"; then
    echo "        hand push-check not refused for ($spec): rc=$RC"
    ok09d=1
  fi
done
check "09d push-check stays out of GATE_GOALS/verify and refuses MAKEFLAGS=-i/-k, -i/-k/-n, --eval and VAR=value naming ADR-0061" "$ok09d"
group_end 09

# --- 10 make push-check by hand + --no-verify limit ----------------------------
T10="$(term_fake)"
fixture hand10 "$T10"
push_fx "$FX_REPO" "$FX_HOME" "$FXPATH" -- -u origin master
B10="$(ref_at "$FX_BARE" refs/heads/master)"
printf 'hand leak %s\n' "$T10" >"$FX_REPO/hand.txt"
g "$FX_REPO" add hand.txt
g "$FX_REPO" commit -q -m 'dirty unpushed'
OUT="$(cd "$FX_REPO" && env -i PATH="$FXPATH" HOME="$FX_HOME" TMPDIR="$STAGE_TMP" LC_ALL=C "$MAKE" push-check 2>&1)"
RC=$?
assert_blocked "10a make push-check by hand fails on an unpushed dirty commit, withholds the term, and pushes nothing" "$FX_BARE" refs/heads/master "$B10" "term 1" "$T10"

fixture hand10clean "$T10"
push_fx "$FX_REPO" "$FX_HOME" "$FXPATH" -- -u origin master
B10B="$(ref_at "$FX_BARE" refs/heads/master)"
printf 'clean unpushed\n' >"$FX_REPO/ok.txt"
g "$FX_REPO" add ok.txt
g "$FX_REPO" commit -q -m 'clean unpushed'
OUT="$(cd "$FX_REPO" && env -i PATH="$FXPATH" HOME="$FX_HOME" TMPDIR="$STAGE_TMP" LC_ALL=C "$MAKE" push-check 2>&1)"
RC=$?
[ "$RC" -eq 0 ] && grep -qF "push-check: OK" <<<"$OUT" && [ "$(ref_at "$FX_BARE" refs/heads/master)" = "$B10B" ]
check "10b make push-check by hand exits 0 on an unpushed clean commit and pushes nothing" $?

fixture hand10noup "$T10"
OUT="$(cd "$FX_REPO" && env -i PATH="$FXPATH" HOME="$FX_HOME" TMPDIR="$STAGE_TMP" LC_ALL=C "$MAKE" push-check 2>&1)"
RC=$?
[ "$RC" -ne 0 ] && grep -qF "no upstream" <<<"$OUT"
check "10c make push-check by hand exits non-zero when the current branch has no upstream" $?

H10D="$("$GIT" -C "$TMP/fx/hand10/repo" rev-parse HEAD)"
push_fx "$TMP/fx/hand10/repo" "$TMP/fx/hand10/home" "$FXPATH" -- --no-verify origin master
[ "$RC" -eq 0 ] && [ "$(ref_at "$TMP/fx/hand10/remote.git" refs/heads/master)" = "$H10D" ]
check "10d git push --no-verify skips pre-push (proves the documented git limit)" $?
group_end 10

# --- 11 push-check.py --status (Change 2: no user.email WRONG VALUE) -----------
T11="$(term_fake)"
status_run() {
  local repo="$1" home="$2"
  OUT="$(cd "$repo" && env -i PATH="$FXPATH" HOME=/dev/null TMPDIR=/dev/null LC_ALL=C \
    "$PYTHON3" -I -B "$repo/tools/prism/push-check.py" "$home" --status 2>&1)"
  RC=$?
}

fixture st11 "$T11"
"$GIT" -C "$FX_REPO" remote remove origin
status_run "$FX_REPO" "$TMP/fx/no-such-home"
ok11a=0
[ "$RC" -eq 0 ] && grep -qE '^OK +push guard not needed - no remote to push to$' <<<"$OUT" || ok11a=1
"$GIT" -C "$FX_REPO" remote add prism-local "$FX_REPO/.git/prism/checkpoint.git"
status_run "$FX_REPO" "$TMP/fx/no-such-home"
[ "$RC" -eq 0 ] && grep -qE '^OK +push guard not needed - no remote to push to$' <<<"$OUT" || ok11a=1
check "11a --status reports OK not needed with no remote or only prism-local" "$ok11a"

"$GIT" -C "$FX_REPO" remote add origin "$FX_BARE"
status_run "$FX_REPO" "$TMP/fx/missing-home-11"
[ "$RC" -eq 1 ] && grep -qE '^MISSING +push guard: ' <<<"$OUT" \
  && grep -qF "install -m 600 /dev/null ~/.config/prism/private-terms" <<<"$OUT"
check "11b --status reports MISSING with the hand-edit fix when an external remote exists" $?

H11C="$TMP/fx/h11c"
make_home "$H11C" "$T11"
chmod 644 "$H11C/.config/prism/private-terms"
status_run "$FX_REPO" "$H11C"
[ "$RC" -eq 1 ] && grep -qE '^WRONG VALUE +push guard: ' <<<"$OUT" \
  && grep -qF "chmod 600 ~/.config/prism/private-terms" <<<"$OUT" && [[ "$OUT" != *"$T11"* ]]
check "11c --status reports WRONG VALUE for mode 0644 and never prints a term" $?

H11D="$TMP/fx/h11d"
mkdir -p "$H11D/.config/prism"
printf '%s\n' "$T11" >"$H11D/real-terms"
chmod 600 "$H11D/real-terms"
ln -s "$H11D/real-terms" "$H11D/.config/prism/private-terms"
status_run "$FX_REPO" "$H11D"
[ "$RC" -eq 1 ] && grep -qE '^WRONG VALUE +push guard: ' <<<"$OUT" \
  && grep -qF "symlink" <<<"$OUT" && [[ "$OUT" != *"$T11"* ]]
check "11d --status reports WRONG VALUE for a symlink and never prints a term" $?

H11E="$TMP/fx/h11e"
SHORT11="$(rnd_lower 3)"
FAKES+=("$SHORT11")
make_home "$H11E" "$SHORT11"
status_run "$FX_REPO" "$H11E"
[ "$RC" -eq 1 ] && grep -qE '^WRONG VALUE +push guard: ' <<<"$OUT" \
  && grep -qF "shorter than 4" <<<"$OUT" && [[ "$OUT" != *"$SHORT11"* ]]
check "11e --status reports WRONG VALUE for a short term and never prints it" $?

status_run "$FX_REPO" "$FX_HOME"
[ "$RC" -eq 0 ] && grep -qE '^OK +push guard: ' <<<"$OUT" && grep -qF "1 listed" <<<"$OUT" \
  && [[ "$OUT" != *"$T11"* ]]
check "11f --status reports OK with term count for a valid 0600 list and never prints a term" $?

H11G="$TMP/fx/h11g"
mkdir -p "$H11G/.config/prism"
: >"$H11G/.config/prism/private-terms"
chmod 600 "$H11G/.config/prism/private-terms"
OUT="$("$BWRAP" --ro-bind / / --dev /dev --proc /proc --bind "$TMP" "$TMP" \
  --ro-bind /etc/hosts "$H11G/.config/prism/private-terms" \
  --unshare-net --die-with-parent --new-session --chdir "$FX_REPO" \
  env -i PATH="$FXPATH" HOME=/dev/null TMPDIR=/dev/null LC_ALL=C \
  "$PYTHON3" -I -B "$FX_REPO/tools/prism/push-check.py" "$H11G" --status 2>&1)"
RC=$?
[ "$RC" -eq 1 ] && grep -qE '^WRONG VALUE +push guard: ' <<<"$OUT" \
  && grep -qF "not owned by your user" <<<"$OUT" && [[ "$OUT" != *"localhost"* ]]
check "11g --status reports WRONG VALUE for someone else's file and leaks no content" $?
group_end 11

# --- guard: completion ledger self-checks --------------------------------------
guard_body() {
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
guard_run() {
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
guard_blocks() {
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
snap_seed='ROOT="$TMP/snap"
git init -q "$ROOT"
printf "seed-content-marker\n" >"$ROOT/tracked.txt"
printf "ignored-dir/\n.venv/\n" >"$ROOT/.gitignore"
git -C "$ROOT" add -A
BEFORE="$(snapshot)"'
guard_snap() {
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

# --- 12 real worktree unchanged and cleanup ------------------------------------
worktree_check "12a the real worktree is unchanged (git status incl. ignored + content hashes)" "12a the real worktree changed during the test"
[ -z "$(find "$STAGE_TMP" -mindepth 1 -print -quit)" ]
check "12b stage temp directory stays empty" $?
cleanup
if [ -d "$TMP" ]; then fail "12c the self-test's temp dir is removed"; else pass "12c the self-test's temp dir is removed"; fi
group_end 12
# END cases
BODY_ENDED=1
}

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
  echo "push-gate-test: OK - ${N}/${N} checks passed"
  exit 0
fi
echo "push-gate-test: FAILED - ${FAILED} of ${N} checks failed"
exit 1
