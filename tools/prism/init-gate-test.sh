#!/usr/bin/env bash
# tools/prism/init-gate-test.sh - CLI self-test for `make init` (Session 1.41, ADR-0034):
# the Makefile target, tools/prism/init-repo.py and the docs that name them.
#
# Run on demand from anywhere in the repo:
#     tools/prism/init-gate-test.sh
# Needs make, git, tar, strace, bwrap, sha256sum, python3, ssh-keygen, node,
# markdownlint-cli2 and a .venv from `make dev`. Deliberately NOT chained into `make
# verify`. It never reaches the network, and nothing is skipped: a missing need fails the
# run. It proves init offline; `make verify` on a renamed copy needs `uv lock`, which
# needs the network (ADR-0034).
#
# The fixture is a template-shaped copy, as GitHub's "Use this template" makes one: the
# real worktree as `git add -A` would commit it, whatever is staged or not (case 00i), in
# a new git repo with one commit and no remote, in a folder named for the new repository.
# So the test proves what the next commit holds; in a clean clone that is HEAD's tree.
# In a copy that make init has already renamed, template_shape first puts that tree back
# in the template's shape (ADR-0043, group 12), so a pass there means the copy's own
# init-repo.py still installs a template-shaped tree.
# `make init` runs there under env -i with a fake HOME whose .ssh is empty, and a PATH
# whose ssh is a stub that records its argv and exits 255 and whose git logs each call
# before it runs the real one. The old names are read from the real tree's
# tools/prism/project.toml and src/, so this file names none of them: rule 9 scans it in
# the renamed copy, which is how case 04t proves init left no old name behind.
#
# ssh-keygen runs only in case 02w, as an oracle: `ssh-keygen -l -f` on synthetic public
# halves written here, with HOME a fixture directory that must stay empty. make init
# itself must run no OpenSSH program at all (cases 04x and 05d). Cases 07k to 07r and 07t
# to 07y run INSTALL.md's approval-key blocks with a stub ssh-keygen, under fixture HOMEs.
#
# Safety by construction:
#   - every fixture, stub, key and temp dir lives under one mktemp dir (honoring TMPDIR)
#     that an EXIT trap removes; the only key is a synthetic public half made here;
#   - fixture runs get a HOME and a PATH inside that dir, and the real HOME's ~/.ssh is
#     never read, listed or written;
#   - the real worktree is only read: it is never the cwd of make init, and group 09
#     compares a full snapshot.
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
  echo "init-gate-test: $HERE is not inside a git worktree" >&2
  exit 1
fi
MAKEFILE="$ROOT/Makefile"
INIT_PY="$ROOT/tools/prism/init-repo.py"
for f in "$MAKEFILE" "$INIT_PY" "$ROOT/tools/prism/project.toml" "$ROOT/tools/prism/agent-run.py" "$ROOT/.venv/bin/python"; do
  [ -e "$f" ] || { echo "init-gate-test: $f not found (a .venv comes from make dev)" >&2; exit 1; }
done
for t in make git tar strace bwrap sha256sum python3 ssh-keygen; do
  command -v "$t" >/dev/null 2>&1 || { echo "init-gate-test: $t is required (it is never skipped)" >&2; exit 1; }
done
MAKE="$(command -v make)"
GIT="$(command -v git)"
STRACE="$(command -v strace)"
BWRAP="$(command -v bwrap)"
PYTHON3="$(command -v python3)"
SSH_KEYGEN="$(command -v ssh-keygen)"
MDL="$(command -v markdownlint-cli2 || true)"
[ -n "$MDL" ] || MDL="${HOME:-}/.npm-global/bin/markdownlint-cli2"
[ -x "$MDL" ] || { echo "init-gate-test: markdownlint-cli2 is required (it is never skipped)" >&2; exit 1; }
NODE="$(command -v node || true)"
[ -n "$NODE" ] || { echo "init-gate-test: node is required for markdownlint-cli2 (it is never skipped)" >&2; exit 1; }

TMP="$(mktemp -d "${TMPDIR:-/tmp}/init-gate-test.XXXXXX")" || exit 1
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
PLAN="00:10 01:3 02:35 03:6 04:28 05:4 06:14 07:25 08:9 10:17 14:11 11:17 12:26 13:21 15:6 guard:16 09:3"
SELF_NAME="init-gate-test"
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
TMP="$(cd "$TMP" && pwd -P)"
export GIT_CEILING_DIRECTORIES="$TMP"
export PYTHONDONTWRITEBYTECODE=1
LOG="$TMP/log"
BIN="$TMP/bin"
FHOME="$TMP/home"
BAREHOME="$TMP/bare-home"
mkdir -p "$LOG" "$BIN" "$FHOME/.ssh" "$BAREHOME/.ssh" "$TMP/fx" "$TMP/x"
chmod 700 "$FHOME/.ssh" "$BAREHOME/.ssh"

snapshot() {
  git -C "$ROOT" status --porcelain --untracked-files=all --ignored 2>&1
  (cd "$ROOT" && git ls-files -z -c -o --exclude-standard | xargs -0 -r sha256sum 2>/dev/null)
  find "$ROOT/.venv" -name __pycache__ 2>/dev/null | LC_ALL=C sort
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
show() { printf '%s\n' "$OUT" | head -40 | sed 's/^/        /'; }
check() { # check <case> <condition-status>
  if [ "$2" -eq 0 ]; then pass "$1"; else fail "$1"; show; fi
}

{
# BEGIN cases
has() { grep -qF -- "$1" <<<"$OUT"; }
# --- the old names, the stubs and the fixture --------------------------------------
# Read as TOML: a value may be "double" or 'single' quoted, as project.toml's header allows.
idval() { "$PYTHON3" -I -c 'import sys, tomllib; print(tomllib.load(open(sys.argv[1], "rb")).get(sys.argv[2], ""))' "$ROOT/tools/prism/project.toml" "$1"; }
pep503() { printf '%s' "$1" | tr '[:upper:]' '[:lower:]' | sed -E 's/[-_.]+/-/g'; }
OLD_REPO="$(idval repo)"
OLD_DIST="$(pep503 "$OLD_REPO")"
OLD_MODULE="" # template_shape's choice, set once it is defined below
read -r -a INHERITED <<<"$(idval inherited_names)"

printf '#!/bin/sh\nprintf "%%s\\n" "$@" >>"%s/ssh-argv"\necho "stub ssh: refused" >&2\nexit 255\n' "$LOG" >"$BIN/ssh"
printf '#!/bin/sh\nprintf "%%s\\n" "$*" >>"%s/git-calls"\nexec "%s" "$@"\n' "$LOG" "$GIT" >"$BIN/git"
chmod 755 "$BIN/ssh" "$BIN/git"
# The fixture's new names, joined at run time: rule 9 scans this file in the renamed
# copy, where each is a current name, so none may appear here whole.
join() { local IFS=""; printf '%s' "$*"; }
PUBLIC_BOOTSTRAP="git clone https://github.com/justinbodnar/$(join Gup Py - PRISM).git $(join my - project)"
PUBLIC_BOOTSTRAP_CD="cd $(join my - project)"
MAINT1="$(join Mi ra ' ' Van tol)"
HOST1="$(join fixture-host - a)"
REPO2="$(join Birch - Gadgets)"
DIST2="$(pep503 "$REPO2")"
# adr_namespace as init derives it (ADR-0046): the dist name's letters and digits.
NS2="$(printf '%s' "$DIST2" | tr -cd 'a-z0-9' | sed 's/^[0-9]*//' | cut -c1-16)"
# A maintainer with YAML's flow and comment characters, ', ', ' #', '[', ']' and ': '.
# Each word stays one rule 9 can scan for without a false hit in the copy.
MAINT2="$(join Ka sk ', ' Or en ' #[' Q z9 ']: ' W q7)"
HOST2="$(join fixture-host - b)"
printf '[user]\n\tname = %s\n\temail = fixture@example.invalid\n' "$MAINT1" >"$FHOME/.gitconfig"
BASEPATH="$BIN:$(dirname "$PYTHON3"):$(dirname "$MDL"):$(dirname "$NODE"):/usr/bin:/bin"
# init looks for an agent that can review on PATH, inside its install_paths, and never
# runs one (ADR-0036). Each stub sits at its agent's real install path in a fixture HOME,
# and leaves a mark and exits 97 if anything runs it (case 10o). A HOME's stubs are on
# PATH only for runs under that HOME; the default HOME has claude-code's and Codex's.
stub_agent() { # stub_agent <path>
  printf '#!/bin/sh\necho "an agent stub ran: $0" >>"%s/agent-ran"\nexit 97\n' "$LOG" >"$1"
  chmod 755 "$1"
}
stub_home() { # stub_home <dir> <command>...: a fixture HOME with those agents' stubs
  local h="$1" a
  shift
  mkdir -p "$h/.ssh" "$h/.local/bin" "$h/.npm-global/bin"
  chmod 700 "$h/.ssh"
  for a in "$@"; do
    case "$a" in
      claude) stub_agent "$h/.local/bin/claude" ;;
      codex) stub_agent "$h/.npm-global/bin/codex" ;;
    esac
  done
}
stub_home "$FHOME" claude codex
FPATH="$FHOME/.local/bin:$FHOME/.npm-global/bin:$BASEPATH"
# Synthetic public halves, each blob a run of SSH strings (a uint32 length, then the
# bytes): ok-ed and ok-sk are well formed, and each other one is cut, padded or mistyped.
declare -A KEYS=()
while IFS=$'\t' read -r k v; do
  KEYS[$k]="$v"
done < <("$PYTHON3" -I -c '
import base64, struct
def s(b): return struct.pack(">I", len(b)) + b
ed, sk, pk = b"ssh-ed25519", b"sk-ssh-ed25519@openssh.com", bytes(range(32))
blobs = {
    "ok-ed": (ed, s(ed) + s(pk)),
    "ok-sk": (sk, s(sk) + s(pk) + s(b"ssh:")),
    "type-only": (ed, s(ed)),
    "short31": (ed, s(ed) + s(pk[:31])),
    "trailing": (ed, s(ed) + s(pk) + b"\x00"),
    "trailing-string": (ed, s(ed) + s(pk) + s(b"x")),
    "bad-length": (ed, b"\xff\xff\xff\xff" + ed + s(pk)),
    "sk-no-app": (sk, s(sk) + s(pk)),
    "sk-trailing": (sk, s(sk) + s(pk) + s(b"ssh:") + b"\x01"),
    "rsa-blob": (ed, s(b"ssh-rsa") + s(b"\x01\x00\x01") + s(b"\x00" + bytes(64))),
    "ed-as-sk": (sk, s(ed) + s(pk)),
}
for name, (kind, blob) in blobs.items():
    print(name + "\t" + kind.decode() + " " + base64.b64encode(blob).decode())
')
KEY="${KEYS[ok-ed]}"
SK_KEY="${KEYS[ok-sk]}"

g() { # git with a fixed identity and no hooks or signing
  local dir="$1"
  shift
  "$GIT" -C "$dir" -c user.name=fixture -c user.email=fixture@example.invalid -c commit.gpgsign=false -c core.hooksPath=/dev/null "$@"
}
# template_of <checkout> <dir>: the checkout's worktree as `git add -A` would commit it,
# whatever is staged (case 00i): HEAD's tree through git archive, then each path whose
# worktree differs from HEAD's, staged or not, and each untracked file that is not
# ignored; a path gone from the worktree is gone here too. Only what differs from HEAD is
# read directly, so in a clean checkout every read goes through git (the map).
template_of() {
  local template_source template_dest
  template_source="$(cd "$1" && pwd -P)" || return 1
  template_dest="$(cd "$2" && pwd -P)" || return 1
  "$GIT" -C "$1" archive HEAD | tar -x -C "$2"
  (cd "$1" && "$GIT" diff --name-only --no-renames -z --diff-filter=D HEAD --) | (
    while IFS= read -r -d '' deleted_file; do
      deleted_path="$template_dest/$deleted_file"
      deleted_parent="$(dirname -- "$deleted_path")"
      if [ "$(realpath -m -- "$deleted_parent")" != "$deleted_parent" ]; then
        echo "template_of: a deleted path has a redirected or noncanonical parent" >&2
        exit 1
      fi
      rm -f -- "$deleted_path" || exit 1
      while [[ "$deleted_parent" == "$template_dest/"* ]]; do
        deleted_relative="${deleted_parent#"$template_dest/"}"
        [ ! -e "$template_source/$deleted_relative" ] && [ ! -L "$template_source/$deleted_relative" ] || break
        [ ! -L "$deleted_parent" ] && [ "$(realpath -m -- "$deleted_parent")" = "$deleted_parent" ] || break
        rmdir -- "$deleted_parent" 2>/dev/null || break
        deleted_parent="$(dirname -- "$deleted_parent")"
      done
    done
  ) || return 1
  { (cd "$1" && "$GIT" diff --name-only --no-renames -z --diff-filter=d HEAD --) && (cd "$1" && "$GIT" ls-files -z -o --exclude-standard); } \
    | LC_ALL=C sort -z -u | while IFS= read -r -d '' f; do
      if [ -e "$1/$f" ] || [ -L "$1/$f" ]; then printf '%s\0' "$f"; fi
    done | (cd "$1" && tar --null --no-recursion -T - -cf -) | tar -x -C "$2"
}
# SHAPE_EDITS: what template_shape reverses in a copy, each a step of the copy's own
# make init (ADR-0043): the copy's names join inherited_names (names); ADR-0001 is
# accepted again (sample); the module's ADR and its Index row go (module-adr); a ROADMAP
# stands in for none (roadmap); an approver key stands in for none (approver); and
# [reviewer] is init's claude-code default again (reviewer).
SHAPE_EDITS="names sample module-adr roadmap approver reviewer"
# template_shape <dir> [edit]: the tree as the template had it before the copy's make
# init, with that one edit left out. In the template, whose repo is still one of its own
# inherited names, it changes nothing. Each edit finds its anchor exactly once, or it
# writes nothing, names the anchor and exits 1.
# The module is chosen once, as agent-run's and orchestrator's module_of choose it
# (ADR-0048): in the template its one module; in a copy, the module of ADR-0001's successor,
# the <ns>-NNNN-<module>-module.md file init wrote. A copy's other modules are not init's,
# so they always go, each by its anchors: src/ and tests/, importlinter.ini's three places
# and AGENTS.md's Module index bullet, and its own <id>-<m>-module.md ADR, namespaced or bare.
# Where a contract's bounds are not clear, drop_contract refuses (ADR-0048).
# The copy's own name goes from the text init does not write, as the template has none
# there (ADR-0049); template_shape <dir> own leaves that out, as a control.
# template_shape <dir> module prints the module and writes nothing.
template_shape() {
  "$PYTHON3" -I - "$1" "${2:-}" "$SHAPE_EDITS" "$PUBLIC_BOOTSTRAP" "$PUBLIC_BOOTSTRAP_CD" <<'PYEOF'
import base64, configparser, os, re, shutil, struct, sys, tomllib

root, skip, edits = sys.argv[1], sys.argv[2], sys.argv[3].split()
bootstrap, bootstrap_cd = sys.argv[4:6]
PROJECT, INDEX = "tools/prism/project.toml", "docs/adr/README.md"
APPROVERS, AGENTS = "tools/prism/approvers", "tools/prism/agents.toml"
ROADMAP, INI, GUIDE = "docs/ROADMAP.md", "tools/prism/importlinter.ini", "AGENTS.md"
if skip and skip not in edits and skip not in ("module", "own"):
    sys.exit(f"template_shape: there is no edit {skip}")
writes, removes, gone, done = {}, [], [], []
# A file, module or table that is not there at all ends in its name, not a traceback. It
# is set back before the first write.
sys.excepthook = lambda kind, value, _: print(
    f"template_shape: {kind.__name__}: {value}; nothing was written", file=sys.stderr)


def path(rel):
    return os.path.join(root, rel)


def read(rel):
    if rel not in writes:
        with open(path(rel), encoding="utf-8") as handle:
            writes[rel] = handle.read()
    return writes[rel]


def missing(anchor, count):
    sys.exit(f"template_shape: the anchor {anchor} is there {count} times, not once; nothing was written")


def once(rel, pattern, new, anchor):
    """The pattern's one match in rel replaced: by new, or by new(match) when callable."""
    text = read(rel)
    found = len(re.findall(pattern, text, re.MULTILINE))
    if found != 1:
        missing(anchor, found)
    writes[rel] = re.sub(pattern, new if callable(new) else lambda _: new, text, count=1, flags=re.MULTILINE)


def refuse(why):
    sys.exit(f"template_shape: {why}; nothing was written")


def drop_contract(other):
    """importlinter.ini without other's contract (ADR-0048): its header; its keys, values and
    the comments between them, up to a blank line, a section, or the comments that open the
    next section; and the comment paragraph just above it, if that paragraph opens with its
    name. One blank line goes with it: the one before, or, where comments run straight into
    it, the one after. A comment after its keys that opens no section is refused, and so is
    any line still naming it after. configparser must then read every other section with
    the same keys and values, or it refuses."""
    name = re.escape(other)
    names_it = re.compile(rf"# {name}[ (:]")
    text = read(INI)
    lines = text.split("\n")
    head = f"[importlinter:contract:{other}]"
    heads = [i for i, line in enumerate(lines) if line == head]
    if len(heads) != 1:
        missing(f"importlinter.ini's {head} section", len(heads))
    start, end = heads[0], heads[0] + 1
    while end < len(lines) and lines[end] and not lines[end].startswith("["):
        if lines[end].startswith(("#", ";")):
            run = end
            while run < len(lines) and lines[run].startswith(("#", ";")):
                run += 1
            if run < len(lines) and lines[run].startswith("["):
                break
            if run >= len(lines) or not lines[run]:
                refuse(f"importlinter.ini line {end + 1}, a comment after the keys of {head}, opens no section")
            end = run
        elif re.match(r"[A-Za-z_][\w.-]* *[=:]", lines[end]) or re.match(r"[ \t]+\S", lines[end]):
            end += 1
        else:
            refuse(f"importlinter.ini line {end + 1}, in {head}, is no key, value or comment")
    top = start
    while top > 0 and lines[top - 1].startswith("# "):
        top -= 1
    if top < start and names_it.match(lines[top]):
        start = top
    at_eof = end >= len(lines) - 1 and not "".join(lines[end:])
    before = start > 0 and lines[start - 1] == ""
    after = not at_eof and lines[end] == ""
    if before and (after or at_eof):
        start -= 1
    elif after and not before:
        end += 1
    new = "\n".join(lines[:start] + lines[end:])
    left = [n + 1 for n, line in enumerate(new.split("\n")) if names_it.match(line) or re.fullmatch(rf"[ \t]+{name}", line)]
    if left:
        refuse(f"importlinter.ini lines {left} still name {other} with its three places gone: another module's contract, or a comment not in the paragraph just above its own")

    def parsed(source):
        parser = configparser.ConfigParser(interpolation=None)
        parser.read_string(source)
        return {section: dict(parser[section]) for section in parser.sections()}

    # M stays, so a module it imports cannot go (ADR-0048): M is then named only in that
    # module's own allowed_importers, which goes with it.
    importers = parsed(text).get(head[1:-1], {}).get("allowed_importers", "").split()
    if any(i == module or i.startswith(f"{module}.") for i in importers):
        refuse(f"importlinter.ini's {head} lets {module}, which stays, import {other}, so {other} cannot go")
    if parsed(new) !={section: keys for section, keys in parsed(text).items() if section != head[1:-1]}:
        refuse(f"importlinter.ini's other sections would not keep their keys and values with {head} gone")
    writes[INI] = new


# key = "value" or key = 'value', as project.toml's header allows, read as TOML (ADR-0048).
ids = tomllib.loads(read(PROJECT))
repo, inherited = str(ids.get("repo", "")), str(ids.get("inherited_names", "")).split()
QUOTED = r"""(?:"[^"\n]*"|'[^'\n]*')"""
if not repo or not inherited:
    missing("repo and inherited_names in " + PROJECT, 0)
modules = sorted(d for d in os.listdir(path("src")) if os.path.isfile(path(f"src/{d}/__init__.py")))
if repo in inherited:
    if len(modules) != 1:
        missing("the one module under src/", len(modules))
    module = modules[0]
else:
    samples = sorted(n for n in os.listdir(path("docs/adr")) if re.fullmatch(r"0001-.*\.md", n))
    if len(samples) != 1:
        missing("ADR-0001's file", len(samples))
    sample = f"docs/adr/{samples[0]}"
    # NNNN, or the copy's own <ns>-NNNN (ADR-0046).
    numbers = re.findall(r'^superseded_by: "((?:[a-z][a-z0-9]{1,15}-)?[0-9]{4})"$', read(sample), re.MULTILINE)
    if len(numbers) != 1:
        missing("ADR-0001's superseded_by", len(numbers))
    number = numbers[0]
    successors = sorted(n for n in os.listdir(path("docs/adr")) if re.fullmatch(rf"{re.escape(number)}-.*\.md", n))
    if len(successors) != 1:
        missing(f"ADR-{number}'s file, ADR-0001's successor,", len(successors))
    # init named it for the module it renamed (ADR-0048).
    named = [m for m in modules if successors[0] == f"{number}-{m.replace('_', '-')}-module.md"]
    if len(named) != 1:
        missing(f"src/<module>/__init__.py of docs/adr/{successors[0]}, ADR-0001's successor,", len(named))
    module = named[0]
if skip == "module":
    print(module)
    sys.exit(0)
if repo in inherited:
    print("template_shape: nothing to do, the repo is one of its inherited names")
    sys.exit(0)
dist = re.sub(r"[-_.]+", "-", repo.lower())
# The copy's other modules: the template has one, which init renamed (ADR-0048).
for other in (m for m in modules if m != module):
    if not os.path.isdir(path(f"tests/{other}")):
        missing(f"tests/{other}/", 0)
    gone += [f"src/{other}", f"tests/{other}"]
    name = re.escape(other)
    # Nor may M's code or tests import it, which importlinter.ini declares only for src/.
    imports_it = re.compile(rf"\s*(?:from\s+{name}[\s.]|import\s+(?:[\w.]+\s*,\s*)*{name}(?:[\s.,]|$))")
    for top in ("src", "tests"):
        for folder, dirs, names in os.walk(path(f"{top}/{module}")):
            dirs[:] = sorted(d for d in dirs if d != "__pycache__")
            for rel in (os.path.relpath(os.path.join(folder, n), root) for n in sorted(names) if n.endswith((".py", ".pyi"))):
                for at, line in enumerate(read(rel).split("\n"), 1):
                    if imports_it.match(line):
                        refuse(f"{rel} line {at} imports {other}, and {module} stays, so {other} cannot go")
    for key in ("root_packages", "layers"):
        once(INI, rf"^({key} =\n(?:    (?!{name}\n)[^\n]*\n)*)    {name}\n", lambda m: m.group(1), f"importlinter.ini's {key} line {other}")
    drop_contract(other)
    # Its own module ADR, as init names one, <id>-<m>-module.md, in the copy's namespace or
    # bare as a copy made before ADR-0046 numbers its own, with its Index row.
    slug = re.escape(other.replace("_", "-"))
    adrs = sorted(n for n in os.listdir(path("docs/adr")) if re.fullmatch(rf"(?:[a-z][a-z0-9]{{1,15}}-)?[0-9]{{4}}-{slug}-module\.md", n))
    if len(adrs) > 1:
        missing(f"the module ADR of {other}, <id>-{other.replace('_', '-')}-module.md,", len(adrs))
    for adr in adrs:
        own = adr[: -len(f"-{other.replace('_', '-')}-module.md")]
        removes.append(f"docs/adr/{adr}")
        once(INDEX, rf"^\| \[{re.escape(own)}\]\({re.escape(adr)}\) \| .* \|\n", "", f"ADR-{own}'s Index row")
    found = read(GUIDE).count("\n## Module index\n")
    if found != 1:
        missing("AGENTS.md's ## Module index", found)
    head, sep, rest = read(GUIDE).partition("\n## Module index\n")
    section, nxt, tail = rest.partition("\n## ")
    bullet = rf"^- `{name}` —[^\n]*\n"
    found = len(re.findall(bullet, section, re.MULTILINE))
    if found != 1:
        missing(f"AGENTS.md's Module index bullet {other}", found)
    writes[GUIDE] = head + sep + re.sub(bullet, "", section, count=1, flags=re.MULTILINE) + nxt + tail
    done.append(f"module:{other}")
if skip != "names":
    names = " ".join(dict.fromkeys([*inherited, repo, dist, module]))
    once(PROJECT, rf"^inherited_names = {QUOTED}$", f'inherited_names = "{names}"', "inherited_names")
    # The template's ADR namespace and migration are empty (ADR-0046).
    once(PROJECT, rf"^adr_namespace = {QUOTED}$", 'adr_namespace = ""', "adr_namespace")
    once(PROJECT, rf"^adr_migrated = {QUOTED}$", 'adr_migrated = ""', "adr_migrated")
    done.append("names")
if skip != "sample":
    once(sample, rf'^status: superseded\nsuperseded_by: "{number}"$', "status: accepted", "ADR-0001's status")
    once(sample, rf"^- \*\*Status:\*\* Superseded by ADR-{number}$", "- **Status:** Accepted", "ADR-0001's Status line")
    once(INDEX, rf"^(\| \[0001\]\([^)]*\) \| [^|]* \| )Superseded by ADR-{number} \|$", lambda m: m.group(1) + "Accepted |", "ADR-0001's Index row")
    done.append("sample")
if skip != "module-adr":
    files = sorted(n for n in os.listdir(path("docs/adr")) if re.fullmatch(rf"{re.escape(number)}-.*\.md", n))
    if len(files) != 1:
        missing(f"ADR-{number}'s file", len(files))
    removes.append(f"docs/adr/{files[0]}")
    once(INDEX, rf"^\| \[{re.escape(number)}\]\([^)]*\) \| .* \|\n", "", f"ADR-{number}'s Index row")
    # The copy's other ADRs in its namespace go with it: the template has none (ADR-0046).
    space = number.rpartition("-")[0]
    for name in sorted(os.listdir(path("docs/adr"))) if space else []:
        own = re.fullmatch(rf"({re.escape(space)}-[0-9]{{4}})-.*\.md", name)
        if own and own.group(1) != number and f"docs/adr/{name}" not in removes:
            removes.append(f"docs/adr/{name}")
            once(INDEX, rf"^\| \[{own.group(1)}\]\([^)]*\) \| .* \|\n", "", f"ADR-{own.group(1)}'s Index row")
    # init named the module's ADR where the module's files and importlinter.ini named
    # ADR-0001 (its step 5); they name ADR-0001 again. A bare number hid this, being the
    # same in the copy and in the round trip; a namespace is not.
    texts = ["tools/prism/importlinter.ini"]
    for top in ("src", "tests"):
        for folder, dirs, names in os.walk(path(f"{top}/{module}")):
            dirs[:] = sorted(d for d in dirs if d != "__pycache__")
            texts += [os.path.relpath(os.path.join(folder, n), root) for n in sorted(names)
                      if n.endswith((".py", ".pyi", ".md", ".ini", ".toml", ".txt", ".cfg", ".json"))]
    for rel in texts:
        if f"ADR-{number}" in read(rel):
            writes[rel] = read(rel).replace(f"ADR-{number}", "ADR-0001")
    done.append("module-adr")
if skip != "roadmap" and not os.path.lexists(path(ROADMAP)):
    writes[ROADMAP] = f"# {repo} Roadmap\n\nA stand-in for the template's ROADMAP, which this copy no longer has (ADR-0043).\n"
    done.append("roadmap")
keys = [line for line in read(APPROVERS).split("\n") if line.strip() and not line.startswith("#")]
if skip != "approver" and not keys:
    form = '#   prism-approver namespaces="prism-approval" ssh-ed25519 AAAA...'
    found = read(APPROVERS).split("\n").count(form)
    if found != 1:
        missing("approvers' format line", found)
    # A synthetic public half, not the fixture's KEY: the template's key init removes.
    blob = base64.b64encode(b"".join(struct.pack(">I", len(b)) + b for b in (b"ssh-ed25519", bytes(range(32, 64))))).decode()
    writes[APPROVERS] = read(APPROVERS).rstrip("\n") + f'\nprism-approver namespaces="prism-approval" ssh-ed25519 {blob}\n'
    done.append("approver")
if skip != "reviewer":
    agent = tomllib.loads(read(AGENTS))["agents"]["claude-code"]
    # init-repo.py's REVIEWER_DEFAULT and REVIEWER_TIMEOUT_S, which 10k and 10l pin.
    want = (("agent", '"claude-code"'), ("model", f'"{agent["models"][0]}"'), ("effort", f'"{agent["efforts"][0]}"'),
            ("timeout_s", "1800"))
    text = read(AGENTS)
    if text.count("\n[reviewer]\n") != 1:
        missing("agents.toml's [reviewer]", text.count("\n[reviewer]\n"))
    head, sep, rest = text.partition("\n[reviewer]\n")
    body, nxt, tail = rest.partition("\n[")
    for key, value in want:
        found = len(re.findall(rf"^{key} = .*$", body, re.MULTILINE))
        if found != 1:
            missing(f"[reviewer] {key}", found)
        body = re.sub(rf"^{key} = .*$", lambda _: f"{key} = {value}", body, count=1, flags=re.MULTILINE)
    writes[AGENTS] = head + sep + body + nxt + tail
    done.append("reviewer")
# An ADR left that governs a module gone is an anchor not found (ADR-0048): a module's own
# ADR is its <id>-<m>-module.md, or in the copy's namespace, which the sweep takes.
for other in (m for m in modules if m != module):
    for adr in sorted(n for n in os.listdir(path("docs/adr")) if n.endswith(".md")):
        front = re.match(r"---\n(.*?)\n---\n", read(f"docs/adr/{adr}"), re.DOTALL)
        lists = re.findall(r"^governs: \[([^\]\n]*)\]$", front.group(1) if front else "", re.MULTILINE)
        if f"docs/adr/{adr}" not in removes and any(other in (g.strip().strip("\"'") for g in found.split(",")) for found in lists):
            refuse(f"docs/adr/{adr} governs {other}, whose module goes, and is not its <id>-{other.replace('_', '-')}-module.md")
# The copy's own text (ADR-0049). Rule 9 checks a copy only for the names it inherited, so a
# copy may name itself anywhere, but the template names itself only where init writes its
# name, which 04t proves there. So each whole word of the copy's repo, dist or module name,
# as rule 9 matches it, becomes "copy" in each file rule 9 scans, except where init writes
# it: src/M and tests/M, importlinter.ini, src/M/ and tests/M/ paths, --repo in AGENTS.md,
# ORCHESTRATOR.md and PRISM.md, M's Module index bullet, README.md's first, logo and credit
# lines, pyproject.toml's name and description, and the ADR Index rows rule 9 allows.
# template_shape <dir> own leaves this out.
if skip != "own":
    selves = sorted({repo, dist, module}, key=len, reverse=True)
    word = "|".join(f"(?i:{re.escape(n)})" if len(n) > 3 else re.escape(n) for n in selves)
    place = rf"(?:(?<![A-Za-z0-9_])|(?<=\\[nt]))(?:src|tests)/{re.escape(module)}(?=/)"
    bullet, logo = f"- `{module}`", re.compile(r"!\[[^\]]*\]\(docs/[A-Za-z0-9._-]+-logo\.png\)")
    text_suffixes = (".py", ".pyi", ".md", ".ini", ".toml", ".txt", ".cfg", ".json")
    ns = str(ids.get("adr_namespace", ""))
    mod_roots = (f"src/{module}/", f"tests/{module}/")
    mod_word = re.compile(rf"(?<![A-Za-z0-9_])(?:{word})(?![A-Za-z0-9_])")
    adr_ns_alts = "|".join(part for part in (re.escape(ns) if ns else "", word) if part)
    adr_ns = re.compile(
        rf"(?<![A-Za-z0-9_])ADR-(?:{adr_ns_alts})-(?!0001(?![0-9]))([0-9]{{4}})(?![A-Za-z0-9_])"
    )

    def plain(line, docs):
        keep = rf"--repo [A-Za-z0-9._-]+|{place}" if docs else place
        return re.sub(rf"({keep})|(?<![A-Za-z0-9_])(?:{word})(?![A-Za-z0-9_])", lambda m: m.group(1) or "copy", line)

    def mod_line(line):
        line = adr_ns.sub(r"ADR-copy-\1", line)
        return mod_word.sub(lambda m: m.group(0) if m.group(0) == module else "copy", line)

    def kept(rel, text):
        out, inside, in_project = [], False, False
        lines = text.split("\n")
        in_mod = rel == INI or (rel.startswith(mod_roots) and rel.endswith(text_suffixes))
        first_body = next((i for i in range(1, len(lines)) if lines[i].strip()), -1) if rel == f"src/{module}/README.md" else -1
        for n, line in enumerate(lines):
            if rel == GUIDE and re.match(r"##? ", line):
                inside = line == "## Module index"
            if rel == "pyproject.toml" and line.startswith("["):
                in_project = line.strip() == "[project]"
            if in_mod:
                if rel == f"src/{module}/__init__.py" and n == 0 and line.startswith('"""') and line.endswith('"""'):
                    pass
                elif n == first_body and ("Governing ADR:" in line or mod_word.search(line)):
                    pass
                else:
                    line = mod_line(line)
            elif rel == "README.md" and (n == 0 or logo.fullmatch(line) or re.fullmatch(r"Created by .+\.", line)
                    or line == bootstrap or (line == bootstrap_cd and n > 0 and lines[n - 1] == bootstrap)):
                pass
            elif rel == "pyproject.toml" and in_project and re.fullmatch(r'(?:name|description) = "[^"]*"', line):
                pass
            elif rel == INDEX and re.match(r"\| \[(?:[a-z][a-z0-9]*-)?[0-9]{4}\]\(", line):
                pass
            elif rel == GUIDE and inside and line.startswith(bullet):
                line = bullet + plain(line[len(bullet):], True)
            else:
                line = plain(line, rel in ("AGENTS.md", "ORCHESTRATOR.md", "PRISM.md"))
            out.append(line)
        return "\n".join(out)

    changed = 0
    for folder, dirs, names in os.walk(root):
        dirs[:] = sorted(d for d in dirs if d not in (".git", "__pycache__"))
        for rel in (os.path.relpath(os.path.join(folder, n), root).replace(os.sep, "/") for n in sorted(names)):
            inits = (*gone,)
            history = re.match(r"docs/adr/(?:[0-9]|[a-z].*-[0-9]{4}-)", rel) or (rel.startswith("ledger/") and rel != "ledger/README.md")
            if history or rel in (ROADMAP, "LICENSE", PROJECT, "uv.lock", *removes) or rel.startswith(tuple(f"{d}/" for d in inits)):
                continue
            if os.path.islink(path(rel)) or not os.path.isfile(path(rel)):
                continue
            if rel in writes:
                text = writes[rel]
            else:
                with open(path(rel), "rb") as handle:
                    data = handle.read()
                try:
                    text = data.decode("utf-8")
                except UnicodeDecodeError:
                    continue
                if "\0" in text:
                    continue
            if kept(rel, text) != text:
                writes[rel] = kept(rel, text)
                changed += 1
    if changed:
        done.append(f"own:{changed}")
sys.excepthook = sys.__excepthook__
for rel, text in writes.items():
    if not os.path.lexists(path(rel)) or text != open(path(rel), encoding="utf-8").read():
        with open(path(rel), "w", encoding="utf-8") as handle:
            handle.write(text)
for rel in removes:
    os.remove(path(rel))
for rel in gone:
    shutil.rmtree(path(rel))
print(f"template_shape: {repo} in the template's shape, by {' '.join(done) or 'no edit'}")
PYEOF
}
tree_sum() { # tree_sum <dir>: every path with its type and mode, then each file's hash; .git aside
  (cd "$1" && find . -path ./.git -prune -o -printf '%p %y %m\n' | LC_ALL=C sort \
    && find . -path ./.git -prune -o -type f -print0 | LC_ALL=C sort -z | xargs -0 -r sha256sum)
}
# The template-shaped tree, once, and one commit of it; each fixture is a copy of that.
# In a copy, template_shape first undoes what the copy's own make init recorded.
TEMPLATE="$TMP/template"
mkdir -p "$TEMPLATE"
template_of "$ROOT" "$TEMPLATE"
# The old module is the one template_shape keeps (ADR-0048): the template's one module, or
# a copy's own, never another module the copy added. It is read from that tree before
# shaping, so it opens no worktree file template_of does not (in a clean checkout, none).
if ! OLD_MODULE="$(template_shape "$TEMPLATE" module 2>&1)"; then
  echo "init-gate-test: $OLD_MODULE"
  exit 1
fi
# Prefer the advertised folder, but still test a real rename when this is already a copy.
REPO1=""
for init_repo_candidate in "$(join my - project)" "$(join Acme - Widgets)" "$(join Cedar - Tools)"; do
  init_repo_collision=0
  init_candidate_dist="$(pep503 "$init_repo_candidate")"
  for init_source_name in "$OLD_REPO" "$OLD_DIST" "$OLD_MODULE" "${INHERITED[@]}"; do
    init_source_dist="$(pep503 "$init_source_name")"
    if [ -n "$init_source_dist" ] && [[ "$init_candidate_dist" == *"$init_source_dist"* ]]; then
      init_repo_collision=1
      break
    fi
  done
  if [ "$init_repo_collision" = 0 ]; then
    REPO1="$init_repo_candidate"
    break
  fi
done
if [ -z "$REPO1" ]; then
  echo "init-gate-test: every primary fixture identity collides with a source or inherited name"
  exit 1
fi
DIST1="$(pep503 "$REPO1")"
MOD1="$(tr '[:upper:]-' '[:lower:]_' <<<"$REPO1")"
NS1="$(printf '%s' "$DIST1" | tr -cd 'a-z0-9' | sed 's/^[0-9]*//' | cut -c1-16)"
TREE_BEFORE_SHAPE="$(tree_sum "$TEMPLATE")"
if ! SHAPED="$(template_shape "$TEMPLATE" 2>&1)"; then
  echo "init-gate-test: $SHAPED"
  exit 1
fi
PRISTINE="$TMP/fx/pristine/$REPO1"
mkdir -p "$PRISTINE"
cp -a "$TEMPLATE/." "$PRISTINE/"
# The template ships no approval key (04z). A synthetic public half stands in for a key a
# copy inherits, so 04q and 06e still prove that make init removes it.
if [ "$(grep -v '^#' "$PRISTINE/tools/prism/approvers" | grep -c . || true)" = 0 ]; then
  INHERITED_KEY="$("$PYTHON3" -I -c 'import base64, struct
print(base64.b64encode(b"".join(struct.pack(">I", len(b)) + b for b in (b"ssh-ed25519", bytes(range(32, 64))))).decode())')"
  printf 'prism-approver namespaces="prism-approval" ssh-ed25519 %s\n' "$INHERITED_KEY" >>"$PRISTINE/tools/prism/approvers"
fi
"$GIT" -C "$PRISTINE" init -q -b master
g "$PRISTINE" add -A
g "$PRISTINE" commit -q -m "Initial commit"
fixture() { # fixture <name> <folder>: a copy of the template with one commit and no remote; prints its path
  local fx="$TMP/fx/$1/$2"
  mkdir -p "$fx"
  cp -a "$PRISTINE/." "$fx/"
  printf '%s' "$fx"
}
fx_state() { # a fixture's full state: files, modes, hashes, the index and the remote
  (cd "$1" && find . -path ./.git -prune -o -printf '%p %y %m\n' | LC_ALL=C sort)
  (cd "$1" && find . -path ./.git -prune -o -type f -print0 | LC_ALL=C sort -z | xargs -0 -r sha256sum)
  "$GIT" -C "$1" status --porcelain --untracked-files=all
  "$GIT" -C "$1" config --get-regexp '^remote\.' || true
}
answers() { # answers <fixture> <line>...: the answers file, one TOML line per argument
  local fx="$1"
  shift
  mkdir -p "$fx/.prism"
  printf '%s\n' "$@" >"$fx/.prism/init-answers.toml"
}
run_init() { # run_init <fixture> [home]: make init there; sets OUT and RC
  OUT="$(cd "$1" && env -i PATH="$FPATH" HOME="${2:-$FHOME}" LC_ALL=C "$MAKE" init 2>&1)"
  RC=$?
}
sealed() { # sealed <fixture> <bind .venv: 0|1> <command>...: read-only root, $TMP writable, no network
  local fx="$1" venv="$2"
  shift 2
  local args=()
  if [ "$venv" = 1 ]; then
    mkdir -p "$fx/.venv"
    args=(--ro-bind "$ROOT/.venv" "$fx/.venv")
  fi
  OUT="$("$BWRAP" --ro-bind / / --dev /dev --proc /proc --bind "$TMP" "$TMP" "${args[@]}" --unshare-net --die-with-parent --new-session --chdir "$fx" \
    env -i PATH="$FPATH" HOME="$FHOME" LC_ALL=C "$@" 2>&1)"
  RC=$?
}
toml_get() { # toml_get <file> <python expression over d>: one value, printed
  "$PYTHON3" -I -c 'import sys, tomllib; d = tomllib.load(open(sys.argv[1], "rb")); print(eval(sys.argv[2]))' "$1" "$2" 2>&1
}
money_lines() { # money_lines <agents.toml>: its retired money lines (ADR-0064), in file order
  grep -E '^(budget_flag|max_budget_usd) = ' "$1"
}
# The files rule 9 scans in a fixture, outside history: a grep for a name there.
scanned_hits() { # scanned_hits <fixture> <name>...: the files that still name one of them
  local fx="$1"
  shift
  local args=()
  for n in "$@"; do args+=(-e "$n"); done
  (cd "$fx" && "$GIT" ls-files -z -c -o --exclude-standard | tr '\0' '\n' \
    | grep -vE '^(docs/adr/[0-9]|docs/adr/[a-z][a-z0-9]*-[0-9]{4}-|ledger/|docs/ROADMAP\.md$|LICENSE$|uv\.lock$)' \
    | while IFS= read -r f; do
      [ -f "$f" ] && [ ! -L "$f" ] || continue
      if [ "$f" = README.md ]; then
        awk -v clone="$PUBLIC_BOOTSTRAP" -v cdline="$PUBLIC_BOOTSTRAP_CD" '
          { if ($0 != clone && !($0 == cdline && previous == clone)) print; previous = $0 }
        ' "$f" >"$TMP/x/scanned-readme"
        if grep -I -q -i -w -F "${args[@]}" -- "$TMP/x/scanned-readme"; then printf '%s\n' "$f"; fi
      else
        grep -I -l -i -w -F "${args[@]}" -- "$f"
      fi
    done)
}
connects() { grep -E 'connect\(.*AF_INET' "$1"; }
# venv_py <args>: the real .venv's interpreter, which imports from the real .venv. -I
# ignores PYTHONDONTWRITEBYTECODE, so -B keeps its bytecode out of the real tree (case 00j).
venv_py() { "$ROOT/.venv/bin/python" -I -B "$@"; }
deciders_ok() { # deciders_ok <adr> <name>: the line is deciders: ["<name>"], and YAML reads it as [name]
  grep -qxF "deciders: [\"$2\"]" "$1" && venv_py -c 'import sys, yaml
text = open(sys.argv[1], encoding="utf-8").read()
front = text.removeprefix("---\n").split("\n---\n", 1)[0]
sys.exit(0 if yaml.safe_load(front).get("deciders") == [sys.argv[2]] else 1)' "$1" "$2" >/dev/null 2>&1
}
runner_takes() { # runner_takes <line>: agent-run.py's own APPROVER_LINE_RE, built from its source, fullmatches it
  "$PYTHON3" -I -c 'import ast, re, sys
want = {"SIGN_PRINCIPAL", "SIGN_NAMESPACE", "APPROVER_LINE_RE"}
found = [n for n in ast.parse(open(sys.argv[1], encoding="utf-8").read()).body
         if isinstance(n, ast.Assign) and isinstance(n.targets[0], ast.Name) and n.targets[0].id in want]
space = {"re": re}
for n in found:
    exec(compile(ast.Module([n], []), sys.argv[1], "exec"), space)
sys.exit(0 if len(found) == 3 and space["APPROVER_LINE_RE"].fullmatch(sys.argv[2]) else 1)' "$ROOT/tools/prism/agent-run.py" "$1" >/dev/null 2>&1
}
# Every file, network and exec call, so a read of a .ssh or a run of an OpenSSH program
# by its absolute path shows: strace prints file names in full, whatever -s says.
TRACE_SET="%file,%network,execve"
trace_problems() { # trace_problems <trace>: each traced path under a .ssh, and each OpenSSH program run
  grep -F '/.ssh' "$1" | head -5
  grep -oE 'execve\("[^"]*"' "$1" | sed 's/^execve("//; s/"$//' | while IFS= read -r p; do
    case "${p##*/}" in
      ssh | ssh-keygen | ssh-add | ssh-agent | scp | sftp) printf 'ran %s\n' "$p" ;;
    esac
  done
}

M1="claude-sonnet-5-5"
A1=(
  "repo = \"$REPO1\""
  "remote = \"git@github.com:acme-fixture/$REPO1.git\""
  'visibility = "private"'
  'developer_agent = "claude-code"'
  "developer_model = \"$M1\""
  'developer_effort = "high"'
  'reviewer_agent = "claude-code"'
  'roadmap = ["Model the widget catalogue", "Add a command that lists widgets"]'
  "approval_key = \"$KEY fixture\""
  'fetch_key = true'
  'push_key = true'
  "dev_host = \"$HOST1\""
  'confirmed = true'
)
variant() { # variant <key> [<line>]: A1 with that key's line replaced, or left out
  local key="$1" line="${2:-}" l
  for l in "${A1[@]}"; do
    if [[ "$l" == "$key = "* ]]; then
      [ -n "$line" ] && printf '%s\n' "$line"
    else
      printf '%s\n' "$l"
    fi
  done
}
FX1="$(fixture one "$REPO1")"
mkdir -p "$FX1/.prism"
INITIAL="$(fx_state "$FX1")"

# --- 00 shape -----------------------------------------------------------------
grep -qE '^\.PHONY:.* init( |$)' "$MAKEFILE" && grep -qE '^init:$' "$MAKEFILE"
check "00a the Makefile has an init target, and it is .PHONY" $?
! grep -qE '^verify:.*[ ]init( |$)' "$MAKEFILE" && ! grep -qE '^override GATE_GOALS :=.*[ ]init( |$)' "$MAKEFILE"
check "00b init is no verify stage and no gate goal" $?
OUT="$("$PYTHON3" -I -c 'import ast, sys
tree = ast.parse(open(sys.argv[1]).read())
names = {a.name.split(".")[0] for n in ast.walk(tree) if isinstance(n, ast.Import) for a in n.names}
names |= {n.module.split(".")[0] for n in ast.walk(tree) if isinstance(n, ast.ImportFrom) and n.module}
other = sorted(names - set(sys.stdlib_module_names))
print(" ".join(other)); sys.exit(1 if other or not names else 0)' "$INIT_PY" 2>&1)"
check "00c init-repo.py imports only the standard library" $?
OUT="$("$PYTHON3" -I -c 'import ast, sys
def get(path):
    out = {}
    for n in ast.parse(open(path).read()).body:
        if isinstance(n, ast.Assign) and isinstance(n.targets[0], ast.Name):
            out[n.targets[0].id] = ast.unparse(n.value)
    return out
a, b = get(sys.argv[1]), get(sys.argv[2])
bad = [k for k in sys.argv[3:] if k not in a or a[k] != b.get(k)]
print(" ".join(bad)); sys.exit(1 if bad else 0)' "$INIT_PY" "$ROOT/tools/prism/agent-run.py" APPROVER_LINE_RE VALUE_RE SIGN_PRINCIPAL SIGN_NAMESPACE PARSERS 2>&1)"
check "00d init-repo.py's approvers line, value patterns and output parsers are agent-run.py's" $?
[ "$("$GIT" -C "$FX1" rev-list --count HEAD)" = 1 ] && [ -z "$("$GIT" -C "$FX1" remote)" ] && [ "$(basename "$FX1")" = "$REPO1" ]
check "00e (companion) the fixture has one commit, no remote, and the new repo's folder name" $?
[ -n "$OLD_REPO" ] && [ -n "$OLD_MODULE" ] && [ -d "$FX1/src/$OLD_MODULE" ] && [ "${#INHERITED[@]}" -gt 3 ]
check "00f (companion) the old names were read from the real tree" $?
OUT="$(cd "$FX1" && env -i PATH="$FPATH" HOME="$FHOME" LC_ALL=C "$MAKE" -n init 2>&1)"
RC=$?
[ "$RC" -ne 0 ] && has "init: FAIL - refused: -n" && [ "$(fx_state "$FX1")" = "$INITIAL" ]
check "00g make -n init is refused, and nothing is written" $?
OUT="$(cd "$FX1" && env -i PATH="$FPATH" HOME="$FHOME" LC_ALL=C "$MAKE" init HOME="$TMP/x" 2>&1)"
RC=$?
[ "$RC" -ne 0 ] && has "init: FAIL - refused: HOME=" && [ "$(fx_state "$FX1")" = "$INITIAL" ]
check "00h make init VAR=value is refused, and nothing is written" $?
# The template builder on a throwaway repo with each kind of change, staged or not.
TB="$TMP/tb/src"
mkdir -p "$TB" "$TMP/tb/out"
"$GIT" -C "$TB" init -q -b master
for f in kept staged-edit staged-rm unstaged-edit unstaged-rm; do printf '%s\n' "$f" >"$TB/$f.txt"; done
printf 'ignored.txt\n' >"$TB/.gitignore"
g "$TB" add -A
g "$TB" commit -q -m base
printf 'added\n' >"$TB/staged-add.txt"
printf 'edited\n' >"$TB/staged-edit.txt"
g "$TB" add -- staged-add.txt staged-edit.txt
g "$TB" rm -q -- staged-rm.txt
printf 'edited\n' >"$TB/unstaged-edit.txt"
rm -f -- "$TB/unstaged-rm.txt"
printf 'untracked\n' >"$TB/untracked.txt"
printf 'ignored\n' >"$TB/ignored.txt"
template_of "$TB" "$TMP/tb/out"
want="$(cd "$TB" && find . -path ./.git -prune -o -type f ! -name ignored.txt -print0 | LC_ALL=C sort -z | xargs -0 sha256sum)"
OUT="$(cd "$TMP/tb/out" && find . -type f -print0 | LC_ALL=C sort -z | xargs -0 sha256sum)"
[ "$OUT" = "$want" ] && [ -f "$TMP/tb/out/staged-add.txt" ] && [ ! -e "$TMP/tb/out/staged-rm.txt" ] \
  && [ "$(cat "$TMP/tb/out/staged-edit.txt")" = edited ] && [ -n "$("$GIT" -C "$TB" diff --cached --name-only)" ]
check "00i (companion) the template equals the worktree whatever is staged: a staged addition, edit and deletion, an unstaged edit and deletion, an untracked file" $?
# Bytecode goes to an empty prefix, so even a warm .venv shows what a run would write
# (ROADMAP Session 1.48, ADR-0043). The control, without -B, must write some.
venv_py -X pycache_prefix="$TMP/x/pyc" -c 'import sys, yaml; sys.exit(0 if sys.flags.dont_write_bytecode else 1)' >/dev/null 2>&1
rc_00j=$?
"$ROOT/.venv/bin/python" -I -X pycache_prefix="$TMP/x/pyc-control" -c 'import yaml' >/dev/null 2>&1
OUT="$(find "$TMP/x/pyc" -type f 2>/dev/null | head -3)"
[ "$rc_00j" -eq 0 ] && [ -z "$OUT" ] && [ -n "$(find "$TMP/x/pyc-control" -type f -name '*.pyc' -print -quit 2>/dev/null)" ]
check "00j venv_py runs the real .venv with dont_write_bytecode: it writes no bytecode, and the control without -B does" $?
rm -rf "$TMP/x/pyc" "$TMP/x/pyc-control"
group_end 00

# --- 01 no answers file ------------------------------------------------------------
run_init "$FX1"
[ "$RC" -ne 0 ] && has "init: FAIL - no .prism/init-answers.toml"
check "01a with no answers file it fails and says so" $?
sed '/^init: FAIL/,$d' <<<"$OUT" >"$TMP/x/template.toml"
TEMPLATE_KEYS="$("$PYTHON3" -I -c 'import sys, tomllib; d = tomllib.load(open(sys.argv[1], "rb")); print(" ".join(sorted(d)) if d["confirmed"] is False else "")' "$TMP/x/template.toml" 2>&1)"
OPTIONAL_KEYS="$(sed -n 's/^# \([a-z_]*\) = "" .*/\1/p' "$TMP/x/template.toml" | tr '\n' ' ')"
[ -n "$TEMPLATE_KEYS" ] && grep -qF 'confirmed' <<<"$TEMPLATE_KEYS" && grep -qF 'roadmap' <<<"$TEMPLATE_KEYS" && grep -qF 'maintainer' <<<"$OPTIONAL_KEYS"
check "01b ... and prints the template, which is TOML with confirmed = false and the derived keys commented" $?
[ "$(fx_state "$FX1")" = "$INITIAL" ]
check "01c ... and writes nothing" $?
group_end 01

# --- 02 refusals: each names its reason and writes nothing ---------------------------
refusal() { # refusal <fixture> <reason>, answers on stdin: 0 when init there refuses, names the reason and leaves the fixture as it was
  local fx="$1" home="${HOME_REFUSE:-$FHOME}" before
  before="$(fx_state "$fx")"
  mkdir -p "$fx/.prism"
  cat >"$fx/.prism/init-answers.toml"
  run_init "$fx" "$home"
  rm -f -- "${fx:?}/.prism/init-answers.toml"
  [ "$RC" -ne 0 ] && has "init: FAIL - " && has "$2" && has "Nothing was written" && [ "$(fx_state "$fx")" = "$before" ]
}
refuses() { # refuses <case> <reason>, answers on stdin: a refusal in FX1, which must stay as it was
  if refusal "$FX1" "$2" && [ "$(fx_state "$FX1")" = "$INITIAL" ]; then
    pass "$1"
  else
    fail "$1"
    show
  fi
}
# Each runs in this shell, its answers from a process substitution: a pipe into it would
# count the case in a subshell, which the completion case catches.
refuses "02a an answers file that is not TOML" "init-answers.toml is not TOML" < <(printf 'repo = "%s\n' "$REPO1")
refuses "02b an unknown key" "the answers have an unknown key 'colour'" < <(variant x; echo 'colour = "blue"')
refuses "02c a missing key" "the answers have no 'visibility'" < <(variant visibility)
refuses "02d a reserved package name: the standard library's" "module 'json' is reserved: a standard-library module" < <(variant x; echo 'module = "json"')
refuses "02e a reserved package name: the layout's" "module 'tests' is reserved" < <(variant x; echo 'module = "tests"')
refuses "02f an answers repo that is still the inherited name" "repo '$OLD_REPO' still holds the inherited name" < <(variant repo "repo = \"$OLD_REPO\"")
refuses "02g an answers repo that holds an inherited name" "repo '${OLD_MODULE}-tools' still holds the inherited name" < <(variant repo "repo = \"${OLD_MODULE}-tools\"")
refuses "02h a malformed approvers line: another key type" "approval_key is not an ed25519 public key" < <(variant approval_key 'approval_key = "ssh-rsa AAAAB3NzaC1yc2EAAAADAQABAAABAQ"')
refuses "02i a malformed approvers line: a blob of another type" "approval_key is not an ed25519 public key" < <(variant approval_key 'approval_key = "ssh-ed25519 AAAAB3NzaC1yc2EAAAADAQABAAABAQ"')
refuses "02j a folder that is not the repo's name" "the folder is '$REPO1', but repo is 'Other-Widgets'" < <(variant repo 'repo = "Other-Widgets"')
refuses "02k a remote that names another repository" "the remote names 'Other-Widgets'" < <(variant remote 'remote = "git@github.com:acme-fixture/Other-Widgets.git"')
refuses "02l a remote on another host with push_key = true: its alias is for github.com" "push_key = true needs a GitHub remote" < <(variant remote "remote = \"git@gitlab.example:acme-fixture/$REPO1.git\"")
refuses "02m a developer that is not in agents.toml" "developer_agent 'no-such-agent' is not in tools/prism/agents.toml" < <(variant developer_agent 'developer_agent = "no-such-agent"')
refuses "02n a public repository with a fetch key" "a public repository fetches over https" < <(variant visibility 'visibility = "public"')
HOME_REFUSE="$BAREHOME"
refuses "02o no git config user.name and no maintainer answer" "no maintainer" < <(variant x)
HOME_REFUSE=""
NOT_KEY="approval_key is not an ed25519 public key"
refuses "02q a key blob of the type alone" "$NOT_KEY" < <(variant approval_key "approval_key = \"${KEYS[type-only]}\"")
refuses "02r a key blob with 31 key bytes" "$NOT_KEY" < <(variant approval_key "approval_key = \"${KEYS[short31]}\"")
refuses "02s a key blob with a trailing byte" "$NOT_KEY" < <(variant approval_key "approval_key = \"${KEYS[trailing]}\"")
refuses "02t a key blob whose length prefix runs past its end" "$NOT_KEY" < <(variant approval_key "approval_key = \"${KEYS[bad-length]}\"")
refuses "02u a security key with no application" "$NOT_KEY" < <(variant approval_key "approval_key = \"${KEYS[sk-no-app]}\"")
refuses "02v a maintainer with a line separator, U+2028" "maintainer must be one printable line" < <(variant x; printf '%s\n' 'maintainer = "Kask\u2028Oren"')
# A remote on another host (ROADMAP Session 1.45): what init still refuses.
refuses "02y a remote on another host with fetch_key = true: its alias is for github.com" "fetch_key = true needs a GitHub remote" \
  < <(variant remote "remote = \"git@gitlab.example:acme-fixture/$REPO1.git\"" | sed 's/^push_key = true$/push_key = false/')
refuses "02z a remote helper, <transport>::, which can run a command" "names a remote helper (<transport>::)" < <(variant remote "remote = \"ext::fixture-helper/$REPO1\"")
refuses "02aa a remote that starts with '-', which git reads as an option" "which git reads as an option" < <(variant remote "remote = \"--upload-pack=touch/$REPO1\"")
PW="$(join s3 cr3t - fx)"
# The user part is built apart from each URL, so no URL in this file holds a literal
# pair the secrets gate would read as a credential.
UI="$(join fixture : "$PW")"
odd=""
for r in "https://$UI@gitlab.example/acme-fixture/$REPO1.git" "ssh://$UI@gitlab.example/acme-fixture/$REPO1.git" "$UI@gitlab.example:acme-fixture/$REPO1.git"; do
  if ! refusal "$FX1" "the remote holds a password in its user part, before the @" < <(variant remote "remote = \"$r\"") || has "$PW"; then
    odd="$odd [${r%%:*}]"
  fi
done
OUT="$odd"
[ -z "$odd" ] && [ "$(fx_state "$FX1")" = "$INITIAL" ]
check "02ab a password in an https, ssh:// or scp-like remote is refused, and never printed" $?
# A password may hold a slash, so the user part is all before the last @ (ADR-0040).
PWS="$(join s3 cr / 3t - fx)"
UIS="$(join fixture : "$PWS")"
odd=""
for r in "https://$UIS@gitlab.example/acme-fixture/$REPO1.git" "ssh://$UIS@gitlab.example/acme-fixture/$REPO1.git" "$UIS@gitlab.example:acme-fixture/$REPO1.git"; do
  if ! refusal "$FX1" "the remote holds a password in its user part, before the @" < <(variant remote "remote = \"$r\"") || has "s3cr" || has "3t-fx"; then
    odd="$odd [${r%%:*}]"
  fi
done
OUT="$odd"
[ -z "$odd" ] && [ "$(fx_state "$FX1")" = "$INITIAL" ]
check "02ai a password with a slash in it, in an https, ssh:// or scp-like remote, is refused, and no part of it is printed" $?
refuses "02ac a control character in the remote" "remote must be one printable line, with no space or control character" < <(variant remote "remote = \"git@gitlab.example:acme-fixture/\\u0007$REPO1.git\"")
refuses "02ad a github.com remote in another form keeps today's refusal" "is not git@github.com:<owner>/<repo>.git or https://github.com/<owner>/<repo>" \
  < <(variant remote "remote = \"https://github.com/acme-fixture/extra/$REPO1\"")
refuses "02ae a remote on another host that names another repository" "the remote names 'Other-Widgets'" \
  < <(variant remote 'remote = "ssh://git@gitlab.example/acme-fixture/Other-Widgets.git"' | sed -e 's/^push_key = true$/push_key = false/' -e 's/^fetch_key = true$/fetch_key = false/')
odd=""
for r in "http://gitlab.example/acme-fixture/$REPO1.git" "git://gitlab.example/acme-fixture/$REPO1.git" "../$REPO1.git"; do
  refusal "$FX1" "nor for another host [user@]host:path, ssh://, https://, file:// or an absolute path" < <(variant remote "remote = \"$r\"") || odd="$odd [$r]"
done
OUT="$odd"
[ -z "$odd" ] && [ "$(fx_state "$FX1")" = "$INITIAL" ]
check "02af an http://, git:// or relative remote is no form init takes" $?
refuses "02ag an https remote with a user name, where a token would go" "the https remote holds a user name" < <(variant remote "remote = \"https://fixture@gitlab.example/acme-fixture/$REPO1.git\"")
refuses "02ah a roadmap answer that is empty once its 'Session <n> - ' is removed" "is empty once its 'Session <n> - ' is removed" \
  < <(variant roadmap 'roadmap = ["Model the widget catalogue", "Session 1.02 - "]')
# The oracle: init's verdict on each synthetic half, from a preview, against ssh-keygen -l
# on the same line in a file, with HOME a fixture directory that must stay empty.
ORACLE="$TMP/oracle"
mkdir -p "$ORACLE/home"
odd=""
n_keys=0
for k in ok-ed ok-sk type-only short31 trailing trailing-string bad-length sk-no-app sk-trailing rsa-blob ed-as-sk; do
  n_keys=$((n_keys + 1))
  printf '%s oracle\n' "${KEYS[$k]}" >"$ORACLE/$k.pub"
  if env -i PATH="$FPATH" HOME="$ORACLE/home" LC_ALL=C "$SSH_KEYGEN" -l -f "$ORACLE/$k.pub" >/dev/null 2>&1; then want=given; else want=refused; fi
  answers "$FX1" "$(variant approval_key "approval_key = \"${KEYS[$k]} oracle\"" | grep -v '^confirmed')" 'confirmed = false'
  run_init "$FX1"
  got=other
  if [ "$RC" -ne 0 ] && has "init: PREVIEW - nothing written" && grep -qE '^  approval_key +given ' <<<"$OUT"; then
    got=given
  elif [ "$RC" -ne 0 ] && has "$NOT_KEY"; then
    got=refused
  fi
  [ "$got" = "$want" ] || odd="$odd $k(ssh-keygen $want, init $got)"
done
rm -f -- "${FX1:?}/.prism/init-answers.toml"
OUT="${odd:-}"
[ -z "$odd" ] && [ "$n_keys" = 11 ] && [ -z "$(find "$ORACLE/home" -mindepth 1 -print -quit)" ] && [ "$(fx_state "$FX1")" = "$INITIAL" ]
check "02w the key check agrees with ssh-keygen -l on each of 11 synthetic halves, both key types accepted, with a fixture HOME" $?
# A symlinked target: the refusal comes before any write, and the file it points at,
# outside the fixture, is not touched.
OUTSIDE="$TMP/outside"
mkdir -p "$OUTSIDE"
cp -p -- "$FX1/tools/prism/approvers" "$OUTSIDE/approvers"
outside_before="$(cd "$OUTSIDE" && ls -lA --time-style=+ . && sha256sum approvers)"
rm -f -- "$FX1/tools/prism/approvers"
ln -s "$OUTSIDE/approvers" "$FX1/tools/prism/approvers"
linked="$(fx_state "$FX1")"
answers "$FX1" "${A1[@]}"
run_init "$FX1"
rm -f -- "${FX1:?}/.prism/init-answers.toml"
ok=1
[ "$RC" -ne 0 ] && has "init: FAIL - tools/prism/approvers is or lies under a symlink" && has "Nothing was written" \
  && [ "$(fx_state "$FX1")" = "$linked" ] && [ "$(cd "$OUTSIDE" && ls -lA --time-style=+ . && sha256sum approvers)" = "$outside_before" ] || ok=0
rm -f -- "$FX1/tools/prism/approvers"
cp -p -- "$PRISTINE/tools/prism/approvers" "$FX1/tools/prism/approvers"
[ "$ok" = 1 ] && [ "$(fx_state "$FX1")" = "$INITIAL" ]
check "02x a symlinked target is refused before any write, and the file outside the fixture is unchanged" $?
OUT="$(cat "$LOG/ssh-argv" 2>/dev/null)"
[ ! -e "$LOG/ssh-argv" ] && [ -z "$(find "$FHOME/.ssh" "$BAREHOME/.ssh" -mindepth 1 -print -quit)" ]
check "02p no refusal ran ssh or touched a .ssh" $?
group_end 02

# --- 03 the preview: every value, the derived ones too, and nothing written ----------
{ variant dev_host | grep -v '^confirmed'; echo 'confirmed = false'; } >"$TMP/x/preview.toml"
answers "$FX1" "$(cat "$TMP/x/preview.toml")"
run_init "$FX1"
[ "$RC" -ne 0 ] && has "init: PREVIEW - nothing written"
check "03a confirmed = false previews and fails" $?
grep -qE "^  maintainer +$MAINT1 +git config user\\.name\$" <<<"$OUT"
check "03b the preview shows the maintainer from git config user.name" $?
grep -qE "^  dev_host +$(uname -n) +this host's name\$" <<<"$OUT"
check "03c the preview shows the dev host from this host's name" $?
grep -qE "^  dev_checkout +$FX1 +this checkout's path\$" <<<"$OUT"
check "03d the preview shows the checkout's path" $?
grep -qE "^  module +$MOD1 +derived from repo\$" <<<"$OUT" && grep -qE "^  fetch url +git@prism-fetch-$REPO1:acme-fixture/$REPO1\\.git +private\$" <<<"$OUT" \
  && grep -qE "^  push url +git@prism-push-$REPO1:acme-fixture/$REPO1\\.git +push_key\$" <<<"$OUT"
check "03e the preview shows the derived module and both remote URLs" $?
rm -f -- "${FX1:?}/.prism/init-answers.toml"
[ "$(fx_state "$FX1")" = "$INITIAL" ]
check "03f the preview writes nothing" $?
group_end 03

# --- 04 the first init: private, both keys, a ROADMAP, an approval key --------------
answers "$FX1" "${A1[@]}"
OUT="$(cd "$FX1" && env -i PATH="$FPATH" HOME="$FHOME" LC_ALL=C "$STRACE" -f -qq -e "trace=$TRACE_SET" -o "$TMP/x/trace" "$MAKE" init 2>&1)"
RC=$?
FIRST_OUT="$OUT"
[ "$RC" -eq 0 ] && grep -qE '^init: OK - [0-9]+ changes$' <<<"$OUT"
check "04a it exits 0 with an OK line" $?
c="$(connects "$TMP/x/trace")"
OUT="$c"
[ -z "$c" ]
check "04b under strace: no AF_INET or AF_INET6 connect" $?
OUT=""
[ -s "$TMP/x/trace" ] && grep -qF 'init-repo.py' "$TMP/x/trace"
check "04c (companion) the trace really saw the run" $?
[ ! -e "$LOG/ssh-argv" ] && [ -z "$(find "$FHOME/.ssh" -mindepth 1 -print -quit)" ] && [ "$(stat -c %a "$FHOME/.ssh")" = 700 ]
check "04d the stub ssh was never called, and the fake HOME's .ssh is still empty" $?
OUT="$(trace_problems "$TMP/x/trace")"
[ -z "$OUT" ] && grep -qF 'init-answers.toml' "$TMP/x/trace" && grep -qE 'execve\("[^"]*/git"' "$TMP/x/trace"
check "04x under strace $TRACE_SET: no path under a .ssh, and no ssh, ssh-keygen, ssh-add, ssh-agent, scp or sftp run (the trace saw the answers file and git)" $?
OUT="$(grep -E '^(-C [^ ]+ )?(fetch|push|pull|clone|ls-remote|remote|submodule|archive --remote)( |$)' "$LOG/git-calls")"
[ -z "$OUT" ] && [ -s "$LOG/git-calls" ]
check "04e init ran git, and no git command that reaches a remote" $?
p="$(grep -nE ' config --replace-all remote\.origin\.pushurl ' "$LOG/git-calls" | head -1 | cut -d: -f1)"
u="$(grep -nE ' config --replace-all remote\.origin\.url ' "$LOG/git-calls" | head -1 | cut -d: -f1)"
OUT="$(cat "$LOG/git-calls")"
[ -n "$p" ] && [ -n "$u" ] && [ "$p" -lt "$u" ]
check "04f it set remote.origin.pushurl before remote.origin.url" $?
OUT="$("$GIT" -C "$FX1" config --get-regexp '^remote\.origin\.')"
[ "$("$GIT" -C "$FX1" config --get-all remote.origin.pushurl)" = "git@prism-push-$REPO1:acme-fixture/$REPO1.git" ] \
  && [ "$("$GIT" -C "$FX1" config --get-all remote.origin.url)" = "git@prism-fetch-$REPO1:acme-fixture/$REPO1.git" ] \
  && [ "$("$GIT" -C "$FX1" config --get-all remote.origin.fetch)" = "+refs/heads/*:refs/remotes/origin/*" ]
check "04g origin: the push alias, the read-only fetch alias, and the fetch refspec" $?
P="$FX1/tools/prism/project.toml"
OUT="$(cat "$P")"
grep -qxF "repo = \"$REPO1\"" "$P" && grep -qxF "maintainer = \"$MAINT1\"" "$P" && grep -qxF "dev_host = \"$HOST1\"" "$P" \
  && grep -qxF "dev_checkout = \"$FX1\"" "$P" && [ "$(grep -E '^(inherited_names|chrome_profile|copyright_holder) ' "$P")" = "$(grep -E '^(inherited_names|chrome_profile|copyright_holder) ' "$TEMPLATE/tools/prism/project.toml")" ]
check "04h project.toml: the new names and hosts, and inherited_names kept" $?
OUT="$(head -3 "$FX1/README.md"; grep '^Created by' "$FX1/README.md")"
plain_readme=0
[ "$(head -1 "$FX1/README.md")" = "# $REPO1" ] && [ "$(grep -c '^Created by' "$FX1/README.md")" = 1 ] \
  && grep -qxF "Created by $MAINT1." "$FX1/README.md" && plain_readme=1
F04LOGO="$(fixture four-logo "$REPO1")"
"$PYTHON3" -I - "$F04LOGO/README.md" "$OLD_REPO" "$OLD_DIST" <<'PYEOF'
from pathlib import Path
import sys
path = Path(sys.argv[1])
text = path.read_text()
logo = f"![{sys.argv[2]}](docs/{sys.argv[3]}-logo.png)"
if logo not in text:
    first, _, rest = text.partition("\n")
    path.write_text(first + "\n\n" + logo + "\n" + rest.lstrip("\n"))
PYEOF
printf 'fixture logo asset\n' >"$TMP/x/logo-before04i"
cp "$TMP/x/logo-before04i" "$F04LOGO/docs/$OLD_DIST-logo.png"
answers "$F04LOGO" "${A1[@]}"
run_init "$F04LOGO"
[ "$plain_readme" = 1 ] && [ "$RC" -eq 0 ] && grep -qxF "![$REPO1](docs/$DIST1-logo.png)" "$F04LOGO/README.md" \
  && [ -f "$F04LOGO/docs/$DIST1-logo.png" ] && cmp -s "$TMP/x/logo-before04i" "$F04LOGO/docs/$DIST1-logo.png" \
  && [ ! -e "$F04LOGO/docs/$OLD_DIST-logo.png" ] \
  && [ "$(grep -c '^Created by' "$F04LOGO/README.md")" = 1 ] && grep -qxF "Created by $MAINT1." "$F04LOGO/README.md"
check "04i README title/credit rename correctly, and a legacy logo link and asset are both renamed" $?
OUT="$(grep -nE -- '--repo |^- `' "$FX1/AGENTS.md")"
! grep -qE -- "--repo $OLD_REPO( |$)" "$FX1/AGENTS.md" && grep -qF -- "--repo $REPO1" "$FX1/AGENTS.md" && grep -qE "^- \`$MOD1\` — " "$FX1/AGENTS.md"
check "04j AGENTS.md: --repo and the Module index" $?
OUT="$(sed -n '/^\[project\]/,/^\[/p' "$FX1/pyproject.toml")"
[ "$(toml_get "$FX1/pyproject.toml" 'd["project"]["name"]')" = "$DIST1" ] && [ "$(toml_get "$FX1/pyproject.toml" 'd["project"]["description"]')" = "$REPO1, a Python project on the PRISM base repo" ]
check "04k pyproject.toml: the dist name and the derived description" $?
OUT="$(ls "$FX1/src" "$FX1/tests"; head -1 "$FX1/src/$MOD1/README.md")"
[ -f "$FX1/src/$MOD1/__init__.py" ] && [ -d "$FX1/tests/$MOD1" ] && [ ! -e "$FX1/src/$OLD_MODULE" ] && [ ! -e "$FX1/tests/$OLD_MODULE" ] \
  && [ "$(head -1 "$FX1/src/$MOD1/README.md")" = "# $MOD1 Module" ] && grep -qxF "    $MOD1" "$FX1/tools/prism/importlinter.ini" \
  && ! grep -qw -- "$OLD_MODULE" "$FX1/tools/prism/importlinter.ini"
check "04l the module: moved, its README titled, importlinter.ini renamed" $?
N_ADR="$(sed -nE 's/^superseded_by: "(([a-z][a-z0-9]{1,15}-)?[0-9]{4})"$/\1/p' "$FX1"/docs/adr/0001-*.md)"
NEW_ADR="$FX1/docs/adr/$N_ADR-$DIST1-module.md"
OUT="$(head -12 "$FX1"/docs/adr/0001-*.md; head -10 "$NEW_ADR" 2>&1; grep -E "^\| \[(0001|$N_ADR)\]" "$FX1/docs/adr/README.md")"
[ -n "$N_ADR" ] && grep -qxF 'status: superseded' "$FX1"/docs/adr/0001-*.md && grep -qxF -- "- **Status:** Superseded by ADR-$N_ADR" "$FX1"/docs/adr/0001-*.md \
  && grep -qE "^\| \[0001\]\([^)]*\) \| [^|]* \| Superseded by ADR-$N_ADR \|$" "$FX1/docs/adr/README.md" \
  && [ -f "$NEW_ADR" ] && grep -qxF 'status: proposed' "$NEW_ADR" && grep -qxF 'supersedes: ["0001"]' "$NEW_ADR" && grep -qxF "governs: [$MOD1]" "$NEW_ADR" \
  && grep -qxF "| [$N_ADR]($N_ADR-$DIST1-module.md) | $MOD1 module | Proposed |" "$FX1/docs/adr/README.md" \
  && [ "$N_ADR" = "$NS1-0001" ] && [ -n "$NS1" ] \
  && [ "$(ls "$FX1"/docs/adr/[0-9][0-9][0-9][0-9]-*.md | wc -l)" = "$(ls "$TEMPLATE"/docs/adr/[0-9][0-9][0-9][0-9]-*.md | wc -l)" ]
check "04m ADR-0001 superseded, and the module's ADR proposed as <ns>-0001, the first of the copy's own, the template's count unchanged" $?
OUT="$(grep -E '^adr_' "$FX1/tools/prism/project.toml")"
[ "$(grep -c '^adr_namespace = ' "$FX1/tools/prism/project.toml")" = 1 ] && grep -qxF "adr_namespace = \"$NS1\"" "$FX1/tools/prism/project.toml" \
  && grep -qxF 'adr_migrated = ""' "$FX1/tools/prism/project.toml" \
  && grep -qE "^  adr_namespace +$NS1 +derived from repo\$" <<<"$FIRST_OUT"
check "04y project.toml: adr_namespace set once from repo, adr_migrated empty (ADR-0046)" $?
OUT="$(cat "$FX1/ledger/$REPO1.md"; "$GIT" -C "$FX1" status --porcelain -- ledger)"
[ "$(cat "$FX1/ledger/$REPO1.md")" = "# $REPO1 Session Ledger" ] && [ "$(wc -l <"$FX1/ledger/$REPO1.md")" = 1 ] \
  && [ "$("$GIT" -C "$FX1" status --porcelain -- ledger)" = "?? ledger/$REPO1.md" ]
check "04n the ledger: a one-line title, and every inherited ledger file untouched" $?
OUT="$(cat "$FX1/docs/ROADMAP.md")"
[ "$(head -1 "$FX1/docs/ROADMAP.md")" = "# $REPO1 Roadmap" ] && [ "$(grep -c '^Session ' "$FX1/docs/ROADMAP.md")" = 2 ] \
  && [ "$(grep '^Session ' "$FX1/docs/ROADMAP.md" | head -1)" = "Session 1.01 - Model the widget catalogue" ] \
  && [ "$(grep '^Session ' "$FX1/docs/ROADMAP.md" | tail -1)" = "Session 1.02 - Add a command that lists widgets" ]
check "04o docs/ROADMAP.md drafted from the answers, in order" $?
OUT="$(sed -n '/^\[developer\]/,/^$/p' "$FX1/tools/prism/agents.toml")"
[ "$(toml_get "$FX1/tools/prism/agents.toml" '(d["developer"]["agent"], d["developer"]["model"], d["developer"]["effort"])')" = "('claude-code', '$M1', 'high')" ] \
  && [ "$(toml_get "$FX1/tools/prism/agents.toml" '{k: v for k, v in d.items() if k not in ("developer", "judge")}')" = "$(toml_get "$TEMPLATE/tools/prism/agents.toml" '{k: v for k, v in d.items() if k not in ("developer", "judge")}')" ] \
  && [ "$(toml_get "$FX1/tools/prism/agents.toml" 'd["developer"]["timeout_s"]')" = "$(toml_get "$TEMPLATE/tools/prism/agents.toml" 'd["developer"]["timeout_s"]')" ]
check "04p agents.toml [developer] set, and every table outside developer/judge unchanged" $?
OUT="$(cat "$FX1/tools/prism/approvers")"
header="$(sed -n '/^[^#]/q;p' "$TEMPLATE/tools/prism/approvers" | sed -e :a -e '/^\n*$/{$d;N;ba' -e '}')"
inherited_keys="$(grep -v '^#' "$PRISTINE/tools/prism/approvers" | grep -c . || true)"
[ "$(sed -n '/^[^#]/q;p' "$FX1/tools/prism/approvers")" = "$header" ] && [ "$(grep -v '^#' "$FX1/tools/prism/approvers")" = "prism-approver namespaces=\"prism-approval\" $KEY" ] \
  && [ "$inherited_keys" -ge 1 ]
check "04q approvers: the header and the human's line; the inherited key is gone" $?
OUT="$(cat "$ROOT/tools/prism/approvers")"
if [[ " ${INHERITED[*]} " == *" $OLD_REPO "* ]]; then
  [ "$(grep -v '^#' "$ROOT/tools/prism/approvers" | grep -c . || true)" = 0 ] && [ "$header" = "$OUT" ]
else
  true # a copy's approvers holds its own owner's key, which make init wrote
fi
check "04z the template ships no approval key, only its header, so each owner's key comes from make init" $?
OUT="$FIRST_OUT"
has "init: next - no .venv yet, so run: uv lock, then make dev, then make agents-check (INSTALL.md)" && has 'read-only fetch key (chosen)' && has 'push key (chosen)'
check "04r with no .venv it names the next commands, and points at the human's credential steps" $?
OUT="$(bash "$FX1/tools/prism/check-structure.sh" "$FX1" 2>&1)"
errors="$(grep '^STRUCTURE ERROR' <<<"$OUT")"
[ "$(wc -l <<<"$errors")" = 2 ] && grep -qF "uv.lock's root package is '$OLD_DIST', not '$DIST1'; re-lock with: uv lock" <<<"$errors" \
  && grep -qE "^STRUCTURE ERROR: uv\.lock:[0-9]+ names '$OLD_DIST'" <<<"$errors"
check "04s the copy's structure check: the only errors left are uv.lock's, which uv lock fixes" $?
STAND="$TMP/fx/stand/$REPO1"
mkdir -p "$TMP/fx/stand"
cp -a "$FX1" "$STAND"
# The stand-in edits only the root package's name line, which is what rule 8f and rule 9
# read; the real uv lock, with the network, is the session's one-off proof (ADR-0034).
sed -i "s/^name = \"$OLD_DIST\"\$/name = \"$DIST1\"/" "$STAND/uv.lock"
OUT="$(bash "$STAND/tools/prism/check-structure.sh" "$STAND" 2>&1)"
grep -qx 'structure: OK - all structure checks passed (1 module(s))' <<<"$OUT"
check "04t with uv.lock's root name as uv lock writes it: structure OK, so rule 9 finds no old name, in this file and init-repo.py too" $?
OUT="$(sed -n 3p "$FX1/src/$MOD1/README.md"; head -1 "$FX1/src/$MOD1/__init__.py")"
grep -qxF "Governing ADR: ADR-$N_ADR, in \`docs/adr/\`." <(sed -n 3p "$FX1/src/$MOD1/README.md" | sed 's/.*Replace or extend it\. //') \
  && [ "$(head -1 "$FX1/src/$MOD1/__init__.py")" = "\"\"\"The $MOD1 package. See README.md in this directory.\"\"\"" ] \
  && grep -qF "ADR-$N_ADR" "$FX1/tests/$MOD1/test_init.py" && ! grep -qF 'ADR-0001' "$FX1/tests/$MOD1/test_init.py"
check "04u the module's README and docstring name the new ADR and no longer the base repo" $?
sealed "$FX1" 1 "$MAKE" -f Makefile readme-sections
[ "$RC" -eq 0 ] && has "readme-sections: OK"
check "04v the copy's make readme-sections, sealed, with .venv read-only: OK" $?
sealed "$FX1" 1 "$MAKE" -f Makefile markdown
[ "$RC" -eq 0 ] && has "markdown: OK"
check "04w the copy's make markdown, sealed: OK" $?
# The public starter keeps its branding; a renamed project describes the paradigm.
F04WHY="$(fixture four-why "$REPO1")"
"$PYTHON3" -I - "$F04WHY/README.md" <<'PYEOF'
from pathlib import Path
import re
import sys
path = Path(sys.argv[1])
text = path.read_text()
brand = "Gup" "Py"
text = re.sub(
    r"(?ms)^## Why (?:" + re.escape(brand) + r"|PRISM)\?\n.*?(?=^## |\Z)",
    "", text,
)
section = (
    f"## Why {brand}?\n\n"
    "![PRISM workflow](docs/PRISM-Workflow.png)\n\n"
    f"Give your next project a team. {brand} coordinates independent planners.\n\n"
)
assert text.count("\n## Quick start\n") == 1
path.write_text(text.replace("\n## Quick start\n", "\n" + section + "## Quick start\n", 1))
PYEOF
answers "$F04WHY" "${A1[@]}"
run_init "$F04WHY"
WHY_FIRST_RC=$RC
WHY_FIRST_OUT="$OUT"
# As in 04t, stand in only for the root-name part of the separate real uv lock.
sed -i "s/^name = \"$OLD_DIST\"\$/name = \"$DIST1\"/" "$F04WHY/uv.lock"
WHY_STRUCTURE_OUT="$(bash "$F04WHY/tools/prism/check-structure.sh" "$F04WHY" 2>&1)"
WHY_STRUCTURE_RC=$?
WHY_BEFORE="$(fx_state "$F04WHY")"
run_init "$F04WHY"
WHY_REPEAT_RC=$RC
WHY_REPEAT_OUT="$OUT"
WHY_BRAND="$(join Gup Py)"
WHY_CLONE="$(join 'git clone https://github.com/justinbodnar/' Gup Py '-PRISM.git my-' project)"
OUT="first=$WHY_FIRST_RC structure=$WHY_STRUCTURE_RC repeat=$WHY_REPEAT_RC"$'\n'"$WHY_STRUCTURE_OUT"$'\n'"$WHY_FIRST_OUT"$'\n'"$WHY_REPEAT_OUT"
[ "$WHY_FIRST_RC" -eq 0 ] && [ "$WHY_STRUCTURE_RC" -eq 0 ] && [ "$WHY_REPEAT_RC" -eq 0 ] \
  && grep -qx 'structure: OK - all structure checks passed (1 module(s))' <<<"$WHY_STRUCTURE_OUT" \
  && grep -qxF '## Why PRISM?' "$F04WHY/README.md" \
  && grep -qxF 'Give your next project a team. PRISM coordinates independent planners.' "$F04WHY/README.md" \
  && ! grep -qF "## Why $WHY_BRAND?" "$F04WHY/README.md" \
  && ! grep -qF "$WHY_BRAND coordinates" "$F04WHY/README.md" \
  && [ "$(grep -xcF '![PRISM workflow](docs/PRISM-Workflow.png)' "$F04WHY/README.md")" -eq 1 ] \
  && "$PYTHON3" -I -c 'import pathlib, sys; t = pathlib.Path(sys.argv[1]).read_text(); sys.exit(0 if "## Why PRISM?\n\n![PRISM workflow](docs/PRISM-Workflow.png)" in t else 1)' "$F04WHY/README.md" \
  && grep -qxF "$WHY_CLONE" "$F04WHY/README.md" \
  && grep -qxF 'init: OK - nothing to change' <<<"$WHY_REPEAT_OUT" \
  && [ "$(fx_state "$F04WHY")" = "$WHY_BEFORE" ]
check "04aa starter benefit branding becomes PRISM after rename; image-first link and public clone URL survive, structure passes and repeated init is unchanged" $?
F04PUSH="$TMP/fx/init-prepush"
cp -a "$FX1" "$F04PUSH"
H04PUSH="$TMP/fx/h04push"
mkdir -p "$H04PUSH"
PUSH_MODE="$("$GIT" -C "$F04PUSH" ls-files -s .githooks/pre-push | cut -d' ' -f1)"
(cd "$F04PUSH" && env -i PATH="$FPATH" HOME="$H04PUSH" LC_ALL=C "$MAKE" hooks >/dev/null 2>&1)
DOC_MISS="$(cd "$F04PUSH" && env -i PATH="$FPATH" HOME="$H04PUSH" LC_ALL=C "$MAKE" doctor 2>&1 || true)"
mkdir -p "$H04PUSH/.config/prism"
printf 'initcopyterm99\n' >"$H04PUSH/.config/prism/private-terms"
chmod 600 "$H04PUSH/.config/prism/private-terms"
DOC_OK="$(cd "$F04PUSH" && env -i PATH="$FPATH" HOME="$H04PUSH" LC_ALL=C "$MAKE" doctor 2>&1 || true)"
OUT="mode=$PUSH_MODE"$'\n'"$DOC_MISS"$'\n'"---"$'\n'"$DOC_OK"
[ "$PUSH_MODE" = 100755 ] && [ -x "$F04PUSH/.githooks/pre-push" ] \
  && grep -qE '^OK +hooks: \.githooks/pre-commit, pre-merge-commit and pre-push run$' <<<"$DOC_MISS" \
  && grep -qE '^MISSING +push guard: ~/\.config/prism/private-terms' <<<"$DOC_MISS" \
  && grep -qE '^OK +push guard: ~/\.config/prism/private-terms \(1 listed' <<<"$DOC_OK" \
  && ! grep -qF 'initcopyterm99' <<<"$DOC_OK"
check "04ab a copy made by make init keeps .githooks/pre-push at mode 100755 and doctor reports both the hook and push guard (ADR-0061)" $?
group_end 04

# --- 05 a second init with the same answers is a no-op -------------------------------
AFTER1="$(fx_state "$FX1")"
rm -f -- "$LOG/git-calls"
sealed "$FX1" 0 "$STRACE" -f -qq -e "trace=$TRACE_SET" -o "$TMP/x/trace2" "$MAKE" init
[ "$RC" -eq 0 ] && has "init: OK - nothing to change"
check "05a a second init, sealed with no network, has nothing to change" $?
[ "$(fx_state "$FX1")" = "$AFTER1" ]
check "05b ... and the tree, the index and the remote are byte for byte the same" $?
OUT="$(cat "$LOG/git-calls" 2>/dev/null)"
[ -s "$LOG/git-calls" ] && ! grep -qE ' (mv|rm|config --replace-all|config --add) ' "$LOG/git-calls"
check "05c ... and it ran git, but no git command that writes" $?
OUT="$(trace_problems "$TMP/x/trace2")"
[ -z "$OUT" ] && grep -qF 'init-answers.toml' "$TMP/x/trace2"
check "05d ... and under strace $TRACE_SET it read no path under a .ssh and ran no OpenSSH program" $?
group_end 05

# --- 06 changed answers re-rename: public, your own key, no ROADMAP, no approval key ---
FX2="$TMP/fx/one/$REPO2"
mv "$FX1" "$FX2"
answers "$FX2" \
  "repo = \"$REPO2\"" \
  "remote = \"https://github.com/birch-fixture/$REPO2\"" \
  'visibility = "public"' \
  'developer_agent = "codex"' \
  'developer_model = "gpt-fixture"' \
  'developer_effort = "medium"' \
  'reviewer_agent = "claude-code"' \
  'roadmap = []' \
  'approval_key = ""' \
  'fetch_key = false' \
  'push_key = false' \
  'module = "gadgetry"' \
  'description = "A second name for the fixture"' \
  "maintainer = \"$MAINT2\"" \
  "dev_host = \"$HOST2\"" \
  'confirmed = true'
run_init "$FX2"
[ "$RC" -eq 0 ] && grep -qE '^init: OK - [0-9]+ changes$' <<<"$OUT"
check "06a changed answers: it exits 0" $?
OUT="$(scanned_hits "$FX2" "$REPO1" "$DIST1" "$MOD1" "$MAINT1" "$HOST1"; grep -n -i -F -e "$REPO1" -e "$MOD1" -e "$MAINT1" -e "$HOST1" "$FX2/tools/prism/project.toml")"
[ -z "$OUT" ]
check "06b every first-run name is gone from the files rule 9 scans and from project.toml" $?
cp "$FX2/README.md" "$TMP/x/readme-before06n"
printf '\nA stale reference to %s.\n' "$REPO1" >>"$FX2/README.md"
OUT="$(scanned_hits "$FX2" "$REPO1" "$DIST1" "$MOD1" "$MAINT1" "$HOST1")"
stale_readme_seen=0
grep -qxF README.md <<<"$OUT" && stale_readme_seen=1
cp "$TMP/x/readme-before06n" "$FX2/README.md"
[ "$stale_readme_seen" = 1 ] && cmp -s "$TMP/x/readme-before06n" "$FX2/README.md"
check "06n the public README example does not hide another stale first-run name, and its original bytes are restored" $?
ADR2="$FX2/docs/adr/$N_ADR-gadgetry-module.md"
static=0
[ -d "$FX2/src/gadgetry" ] && [ -d "$FX2/tests/gadgetry" ] && [ ! -e "$FX2/src/$MOD1" ] && [ ! -e "$FX2/docs/adr/$N_ADR-$DIST1-module.md" ] \
  && grep -qxF 'governs: [gadgetry]' "$ADR2" && deciders_ok "$ADR2" "$MAINT2" \
  && grep -qxF "superseded_by: \"$N_ADR\"" "$FX2"/docs/adr/0001-*.md \
  && grep -qxF "| [$N_ADR]($N_ADR-gadgetry-module.md) | gadgetry module | Proposed |" "$FX2/docs/adr/README.md" && static=1
sealed "$FX2" 1 "$MAKE" -f Makefile readme-sections
OUT="$(ls "$FX2/src" "$FX2/docs/adr" | grep -E 'gadget|widget'; grep -E "^\| \[$N_ADR\]" "$FX2/docs/adr/README.md"; sed -n 1,10p "$ADR2"; printf '%s\n' "$OUT")"
[ "$static" = 1 ] && [ "$RC" -eq 0 ] && has "readme-sections: OK"
check "06c the module and its ADR renamed, under the same number; deciders is the maintainer as one YAML double-quoted string; the copy's sealed readme-sections OK" $?
OUT="$("$GIT" -C "$FX2" status --porcelain -- docs/ROADMAP.md)"
[ ! -e "$FX2/docs/ROADMAP.md" ]
check "06d roadmap = [] removes docs/ROADMAP.md" $?
OUT="$(cat "$FX2/tools/prism/approvers")"
[ "$(cat "$FX2/tools/prism/approvers")" = "$header" ]
check "06e no approval key: approvers is its header alone" $?
OUT="$("$GIT" -C "$FX2" config --get-regexp '^remote\.origin\.')"
[ "$("$GIT" -C "$FX2" config --get-all remote.origin.pushurl)" = "git@github.com:birch-fixture/$REPO2.git" ] \
  && [ "$("$GIT" -C "$FX2" config --get-all remote.origin.url)" = "https://github.com/birch-fixture/$REPO2.git" ]
check "06f public: fetch over https, push through your own GitHub key" $?
OUT="$(ls "$FX2/ledger")"
[ ! -e "$FX2/ledger/$REPO1.md" ] && [ "$(cat "$FX2/ledger/$REPO2.md")" = "# $REPO2 Session Ledger" ]
check "06g the first run's uncommitted ledger title is replaced by the new one" $?
OUT="$(sed -n '/^\[developer\]/,/^$/p' "$FX2/tools/prism/agents.toml")"
[ "$(toml_get "$FX2/tools/prism/agents.toml" '(d["developer"]["agent"], d["developer"]["model"], d["developer"]["effort"])')" = "('codex', 'gpt-fixture', 'medium')" ] \
  && [ "$(money_lines "$FX2/tools/prism/agents.toml")" = "$(money_lines "$TEMPLATE/tools/prism/agents.toml")" ]
check "06h another developer is set with no money key written" $?
OUT="$(bash "$FX2/tools/prism/check-structure.sh" "$FX2" 2>&1)"
errors="$(grep '^STRUCTURE ERROR' <<<"$OUT")"
[ "$(wc -l <<<"$errors")" = 2 ] && grep -qF "not '$DIST2'; re-lock with: uv lock" <<<"$errors"
check "06i the renamed copy's structure check: only uv.lock's errors" $?
g "$FX2" add -A
g "$FX2" commit -q -m "After init"
sed -i 's/^module = "gadgetry"$/module = "gizmo"/' "$FX2/.prism/init-answers.toml"
COMMITTED="$(fx_state "$FX2")"
run_init "$FX2"
[ "$RC" -ne 0 ] && has "init: FAIL - docs/adr/$N_ADR-gadgetry-module.md is committed, and an ADR file is never renamed" && has "Nothing was written" && [ "$(fx_state "$FX2")" = "$COMMITTED" ]
check "06j once the module's ADR is committed, a new module name refuses and writes nothing" $?
sed -i 's/^module = "gizmo"$/module = "gadgetry"/; s/^roadmap = \[\]$/roadmap = ["A first session"]/' "$FX2/.prism/init-answers.toml"
run_init "$FX2"
[ "$RC" -eq 0 ] && [ "$(head -1 "$FX2/docs/ROADMAP.md")" = "# $REPO2 Roadmap" ] && [ "$(grep -c '^Session ' "$FX2/docs/ROADMAP.md")" = 1 ]
check "06k with no ROADMAP committed, a roadmap answer drafts one" $?
g "$FX2" add -A
g "$FX2" commit -q -m "A roadmap"
sed -i 's/^roadmap = .*$/roadmap = ["Another first session"]/' "$FX2/.prism/init-answers.toml"
before="$(cat "$FX2/docs/ROADMAP.md")"
run_init "$FX2"
[ "$RC" -eq 0 ] && has "init: docs/ROADMAP.md: kept - it is committed, so it is the human's (ADR-0030)" && [ "$(cat "$FX2/docs/ROADMAP.md")" = "$before" ]
check "06l once a drafted ROADMAP is committed, init never rewrites it" $?
sed -i "s|^approval_key = .*\$|approval_key = \"$SK_KEY fixture\"|" "$FX2/.prism/init-answers.toml"
run_init "$FX2"
line="prism-approver namespaces=\"prism-approval\" $SK_KEY"
OUT="$OUT"$'\n'"$(cat "$FX2/tools/prism/approvers")"
[ "$RC" -eq 0 ] && [ "$(grep -v '^#' "$FX2/tools/prism/approvers")" = "$line" ] && runner_takes "$line"
check "06m a security key's public half (sk-ssh-ed25519@openssh.com) is accepted, and agent-run.py's APPROVER_LINE_RE takes its line" $?
group_end 06

# --- 07 docs ---------------------------------------------------------------------------
INSTALL="$ROOT/INSTALL.md"
OUT=""
missing=""
for word in 'make init' '.prism/init-answers.toml' 'uv lock' 'make dev' 'make agents-check' 'make doctor' 'make verify' 'git add -A' 'confirmed = true' 'Read ORCHESTRATOR.md'; do
  grep -qF -- "$word" "$INSTALL" || missing="$missing [$word]"
done
[ -z "$missing" ]
check "07a INSTALL.md names the commands this test ran and the steps after them${missing:+ (missing:$missing)}" $?
missing=""
for key in $TEMPLATE_KEYS $OPTIONAL_KEYS; do
  grep -qwF -- "$key" "$INSTALL" || missing="$missing $key"
done
steps="$(grep -E '^## [0-9]+\. ' "$INSTALL" | tr '\n' '|')"
[ -n "$TEMPLATE_KEYS" ] && [ -z "$missing" ] && grep -qF '|## 6. Verify and commit setup|## 7. Finish local setup or connect hosting|## 8. Start work|' <<<"|$steps"
check "07b INSTALL.md names every answers key${missing:+ (missing:$missing)}, with verification, conditional checkpoint/hosting, then the fresh-session handoff" $?
awk '/^## Hosted Git access$/ { q = 1; next } /^## / { q = 0 } q' "$INSTALL" >"$TMP/x/step3"
credential_docs=1
for heading in 'The approval key' 'The read-only fetch key' 'The push credential' 'The read-only CI token'; do
  awk -v h="## $heading" '$0 == h { q = 1; next } /^## / { q = 0 } q' "$INSTALL" >"$TMP/x/credential-doc"
  grep -qF '**Without it,**' "$TMP/x/credential-doc" || credential_docs=0
done
[ "$credential_docs" = 1 ] && grep -qF 'Give it a passphrase when `ssh-keygen` asks' "$TMP/x/step3"
check "07c all four conditional credentials explain their absence, and the hosted write key requires a passphrase" $?
unknown=""
for target in $(grep -oE '`make [a-z-]+`' "$INSTALL" | sed 's/`make //; s/`//' | LC_ALL=C sort -u); do
  grep -qE "^$target:" "$MAKEFILE" || unknown="$unknown $target"
done
[ -z "$unknown" ]
check "07d every make target INSTALL.md names exists${unknown:+ (not found:$unknown)}" $?
awk '/^## 7\. / { q = 1; next } /^## / { q = 0 } q' "$INSTALL" >"$TMP/x/step7"
first() { grep -nF -- "$1" "$TMP/x/step7" | head -1 | cut -d: -f1; }
at_push="$(first 'git push -u origin HEAD')"
at_fetch="$(first '.venv/bin/python -I -B -S tools/prism/agent-run.py fetch')"
awk '/^## The read-only fetch key$/ { q = 1; next } /^## / { q = 0 } q' "$INSTALL" >"$TMP/x/fetch-key"
OUT="$(cat "$TMP/x/step7")"
! grep -qE '(^|[^A-Za-z-])ssh-add([^A-Za-z-]|$)' <(grep -v 'never' "$INSTALL") && grep -qF "never read, list or write \`~/.ssh\`" "$INSTALL" \
  && [ -n "$at_push" ] && [ -n "$at_fetch" ] && [ "$at_push" -lt "$at_fetch" ] \
  && grep -qF 'git push --dry-run git@prism-fetch-' "$TMP/x/fetch-key" && grep -qF 'refused dry-run push' "$TMP/x/step7"
check "07e credentials stay human-only: hosted first push precedes fetch and the optional fetch key requires a refused dry-run push" $?
awk '/^## Quick start$/ { q = 1; next } /^## / { q = 0 } q' "$ROOT/README.md" >"$TMP/x/quick"
grep -qF 'Run INSTALL.md' "$TMP/x/quick" && grep -qF 'git clone https://github.com/' "$TMP/x/quick" \
  && grep -qF 'my-''project' "$TMP/x/quick" && grep -qF 'codex' "$TMP/x/quick" && grep -qF 'Read ORCHESTRATOR.md and do X' "$TMP/x/quick"
check "07f README quickstart clones into the project folder, supports either installed CLI and gives the install/fresh-session task prompts" $?
awk '/^## Rename a copy$/ { q = 1; next } /^## / { q = 0 } q' "$ROOT/docs/DOWNSTREAM.md" >"$TMP/x/rename"
grep -qF 'make init' "$TMP/x/rename" && grep -qF 'INSTALL.md' "$TMP/x/rename"
check "07g docs/DOWNSTREAM.md \"Rename a copy\" starts from make init and INSTALL.md" $?
grep -qF '`make init`' "$ROOT/docs/AGENT-REFERENCE.md" && grep -qF '`tools/prism/init-gate-test.sh`' "$ROOT/docs/AGENT-REFERENCE.md"
check "07h docs/AGENT-REFERENCE.md lists make init and this self-test" $?
! grep -qF 'will automate' "$ROOT/INSTALL.md" && grep -qF 'make init' "$ROOT/INSTALL.md"
check "07i INSTALL.md says what make init does, not what a later session will" $?
grep -qE '^\| \[0034\]\(0034-public-release-onboarding\.md\) \| .* \| (Proposed|Accepted) \|$' "$ROOT/docs/adr/README.md" \
  && grep -qxF 'id: "0034"' "$ROOT/docs/adr/0034-public-release-onboarding.md" && grep -qF 'INSTALL.md' "$ROOT/docs/adr/0034-public-release-onboarding.md"
check "07j ADR-0034 exists, names INSTALL.md, and has its Index row" $?
# INSTALL.md "The approval key": each block run as the human runs it, by sh, under a
# fixture HOME whose ssh-keygen is a stub that logs each call (ROADMAP Session 1.48,
# ADR-0043). ~ is the fixture's, so the real ~/.ssh is never named.
setup_block() { # setup_block <name>: the sh block after INSTALL.md's <!-- approval-key: <name> --> marker
  awk -v m="<!-- approval-key: $1 -->" '$0 == m { f = 1; next } f == 1 && $0 == "```sh" { f = 2; next } f == 2 && $0 == "```" { exit } f == 2 { print }' "$ROOT/INSTALL.md"
}
KB="$TMP/keyblocks"
mkdir -p "$KB/bin" "$KB/outside"
# A private half here is one line, "PUB <its public half>", which -y prints.
cat >"$KB/bin/ssh-keygen" <<'EOF'
#!/bin/sh
printf '%s\n' "$*" >>"$KB_LOG"
y=""
f=""
while [ "$#" -gt 0 ]; do
  case "$1" in
    -y) y=1 ;;
    -f) f="$2" && shift ;;
  esac
  shift
done
if [ -n "$y" ]; then
  [ -f "$f" ] || exit 1
  sed -n 's/^PUB //p' "$f"
  exit 0
fi
printf 'PUB ssh-ed25519 AAAAfresh prism-approval\n' >"$f"
printf 'ssh-ed25519 AAAAfresh prism-approval\n' >"$f.pub"
EOF
chmod 755 "$KB/bin/ssh-keygen"
printf 'a file a link points at\n' >"$KB/outside/target"
key_home() { # key_home <state>: a fixture HOME with ~/.ssh/prism_approval in that state; prints its path
  local h="$KB/$1/home" k
  rm -rf "$KB/$1"
  mkdir -p "$h/.ssh"
  chmod 700 "$h/.ssh"
  k="$h/.ssh/prism_approval"
  case "$1" in
    pair) printf 'PUB ssh-ed25519 AAAApair prism-approval\n' >"$k" && printf 'ssh-ed25519 AAAApair prism-approval\n' >"$k.pub" ;;
    differ) printf 'PUB ssh-ed25519 AAAAone prism-approval\n' >"$k" && printf 'ssh-ed25519 AAAAtwo prism-approval\n' >"$k.pub" ;;
    pub-only) printf 'ssh-ed25519 AAAApub prism-approval\n' >"$k.pub" ;;
    private-only) printf 'PUB ssh-ed25519 AAAAprivate prism-approval\n' >"$k" ;;
    linked) ln -s "$KB/outside/target" "$k" ;;
    linked-pub) printf 'PUB ssh-ed25519 AAAAlinked prism-approval\n' >"$k" && ln -s "$KB/outside/no-such-file" "$k.pub" ;;
    # A pair to replace, with the files an earlier rotation set aside still there.
    leftover) printf 'PUB ssh-ed25519 AAAAexposed prism-approval\n' >"$k" && printf 'ssh-ed25519 AAAAexposed prism-approval\n' >"$k.pub" \
      && printf 'an earlier private half\n' >"$k.old" && printf 'an earlier public half\n' >"$k.pub.old" ;;
  esac
  printf '%s' "$h"
}
key_state() { # key_state <home>: every path under it, with its type, mode and link, each file's hash, and the outside file's
  (cd "$1" && find . -printf '%p %y %m %l\n' | LC_ALL=C sort && find . -type f -print0 | LC_ALL=C sort -z | xargs -0 -r sha256sum)
  sha256sum <"$KB/outside/target"
  ls -A "$KB/outside"
}
run_block() { # run_block <home> <block text> [bin dir to look in first]: sh runs it there; sets OUT and RC, and CALLS to the stub's log
  rm -f -- "$KB/log"
  OUT="$(cd "$KB" && env -i PATH="${3:+$3:}$KB/bin:/usr/bin:/bin" HOME="$1" KB_LOG="$KB/log" LC_ALL=C sh -c "$2" 2>&1 </dev/null)"
  RC=$?
  CALLS="$(cat "$KB/log" 2>/dev/null)"
}
kept() { # kept <state> <block text> <said>: in that state the block calls no ssh-keygen, changes nothing and says so
  local h before
  h="$(key_home "$1")"
  before="$(key_state "$h")"
  run_block "$h" "$2"
  [ -z "$CALLS" ] && [ "$(key_state "$h")" = "$before" ] && has "$3"
}
MAKE_BLOCK="$(setup_block make)"
h="$(key_home fresh)"
run_block "$h" "$MAKE_BLOCK"
OUT="$OUT"$'\n'"calls: $CALLS"
[ "$RC" -eq 0 ] && [ "$CALLS" = "-t ed25519 -a 100 -f $h/.ssh/prism_approval -C prism-approval" ] && [ -f "$h/.ssh/prism_approval" ] && [ -f "$h/.ssh/prism_approval.pub" ]
check "07k INSTALL.md's approval-key block on a host with no key: ssh-keygen makes it, once, at ~/.ssh/prism_approval" $?
kept pair "$MAKE_BLOCK" "already exists: keep it, and check the pair below"
check "07l ... with the key there, it keeps both halves byte for byte, never calls ssh-keygen, and says to check the pair" $?
kept pub-only "$MAKE_BLOCK" "exists with no private half: stop, and change nothing"
check "07m ... with only the .pub, it changes nothing, never calls ssh-keygen, and says to stop" $?
kept private-only "$MAKE_BLOCK" "already exists, with no public half: keep it, and make the half below"
check "07n ... with only the private half, it keeps it, never calls ssh-keygen, and points at the public-half block" $?
odd=""
for s in linked linked-pub; do
  kept "$s" "$MAKE_BLOCK" "is a symlink: stop, and change nothing" || odd="$odd $s"
done
OUT="$OUT${odd:+ (wrong:$odd)}"
[ -z "$odd" ]
check "07o ... with either half a symlink, even a dangling one, it changes nothing there or where the link points, and says to stop" $?
GUARDLESS="$(sed -n '1p; s/^ *\(ssh-keygen -t .*\)$/\1/p' <<<"$MAKE_BLOCK")"
OUT="$GUARDLESS"
[ "$(wc -l <<<"$GUARDLESS")" = 2 ] && ! kept pair "$GUARDLESS" "already exists: keep it"
check "07p sabotage: the block with its guard removed calls ssh-keygen on a key that is there, and 07l turns red" $?
CHECK_BLOCK="$(setup_block check)"
odd=""
for want in "pair|1|the pair matches: reuse it" "differ|1|the halves differ: stop, and change nothing" \
  "pub-only|0|a half is missing: stop, and change nothing" "private-only|0|a half is missing: stop, and change nothing"; do
  IFS='|' read -r s asks said <<<"$want"
  h="$(key_home "$s")"
  before="$(key_state "$h")"
  calls=""
  [ "$asks" = 1 ] && calls="-y -f $h/.ssh/prism_approval"
  run_block "$h" "$CHECK_BLOCK"
  { [ "$CALLS" = "$calls" ] && [ "$(key_state "$h")" = "$before" ] && [ "$OUT" = "$said" ]; } || odd="$odd $s"
done
for s in linked linked-pub; do
  kept "$s" "$CHECK_BLOCK" "is a symlink: stop, and change nothing" || odd="$odd $s"
done
OUT="${odd:+wrong:$odd}"
[ -z "$odd" ]
check "07q the pair check: a matching pair says reuse it; halves that differ, a missing half, or either half a symlink, say stop; it writes nothing" $?
HALF_BLOCK="$(setup_block public-half)"
h="$(key_home private-only)"
run_block "$h" "$HALF_BLOCK"
ok=0
[ "$RC" -eq 0 ] && [ "$CALLS" = "-y -f $h/.ssh/prism_approval" ] && [ "$(cat "$h/.ssh/prism_approval.pub")" = "ssh-ed25519 AAAAprivate prism-approval" ] && ok=1
odd=""
kept pair "$HALF_BLOCK" "is there already: change nothing" || odd="$odd pair"
kept linked-pub "$HALF_BLOCK" "is there already: change nothing" || odd="$odd linked-pub"
kept linked "$HALF_BLOCK" "is a symlink: stop, and change nothing" || odd="$odd linked"
OUT="$OUT${odd:+ (wrong:$odd)}"
[ "$ok" = 1 ] && [ -z "$odd" ]
check "07r the public-half block makes the .pub from the private half, never from a linked one, and never writes over a .pub or a link that is there" $?
awk '/^## The approval key$/ { q = 1; next } /^## / { q = 0 } q' "$INSTALL" >"$TMP/x/install-key"
awk '/^## For the agent$/ { q = 1; next } /^## Pinned user tools$/ { q = 0 } q' "$INSTALL" >"$TMP/x/install-core"
OUT="$(cat "$TMP/x/install-key")"
grep -qF 'check the pair' "$TMP/x/install-key" && grep -qF 'Never overwrite either half' "$TMP/x/install-key" \
  && grep -qF 'The agent never runs any of this' "$TMP/x/install-key" \
  && grep -qF 'You never read, list or write' "$TMP/x/install-core" && ! grep -qE '^[[:space:]]*ssh-keygen ' "$TMP/x/install-core"
check "07s the agent leaves keys alone; human instructions check existing pairs and never overwrite either half" $?
# Replacing a key (the review of Session 1.48, finding 806ae47be66b): a move that mv -n
# skipped, because an earlier rotation's .old was there, left the exposed key in use.
ASIDE_BLOCK="$(setup_block set-aside)"
half_of() { # half_of <path>: what is there - a link and where it points, a file's hash, or none
  if [ -L "$1" ]; then printf 'link %s' "$(readlink -- "$1")"; elif [ -e "$1" ]; then sha256sum <"$1"; else printf 'none'; fi
}
gone() { [ ! -e "$1" ] && [ ! -L "$1" ] && [ ! -e "$1.pub" ] && [ ! -L "$1.pub" ]; }
replaced() { # replaced <state> <block text>: the old key is moved aside whole, nothing else changes, and the make block then makes another
  local h k one two rest old
  h="$(key_home "$1")"
  k="$h/.ssh/prism_approval"
  one="$(half_of "$k")"
  two="$(half_of "$k.pub")"
  rest="$(half_of "$k.old") $(half_of "$k.pub.old") $(sha256sum <"$KB/outside/target") $(ls -A "$KB/outside")"
  run_block "$h" "$2"
  old="$(sed -n 's/^moved aside to \(.*\): now make the new key with the first block$/\1/p' <<<"$OUT")"
  [ "$RC" -eq 0 ] && [ -z "$CALLS" ] && [ -n "$old" ] && [ "$(grep -c . <<<"$OUT")" = 1 ] && gone "$k" \
    && [ "$(half_of "$old")" = "$one" ] && [ "$(half_of "$old.pub")" = "$two" ] \
    && [ "$(half_of "$k.old") $(half_of "$k.pub.old") $(sha256sum <"$KB/outside/target") $(ls -A "$KB/outside")" = "$rest" ] || return 1
  run_block "$h" "$MAKE_BLOCK"
  [ "$CALLS" = "-t ed25519 -a 100 -f $k -C prism-approval" ] && [ "$(cat "$k.pub")" = "ssh-ed25519 AAAAfresh prism-approval" ] \
    && [ "$(half_of "$old")" = "$one" ] && [ "$(half_of "$old.pub")" = "$two" ]
}
odd=""
for s in pair differ private-only pub-only linked linked-pub leftover; do
  replaced "$s" "$ASIDE_BLOCK" || odd="$odd $s"
done
OUT="${odd:+wrong:$odd; }$OUT"
[ -n "$ASIDE_BLOCK" ] && [ -z "$odd" ]
check "07t the set-aside block moves a pair, one half or a link aside whole, even with an earlier rotation's .old files there, and the make block then makes another key" $?
# A name that is taken (date's answer is fixed), and an mv that skips and exits 0.
mkdir -p "$KB/bin-date" "$KB/bin-mv"
printf '#!/bin/sh\necho 20261125-120000\n' >"$KB/bin-date/date"
printf '#!/bin/sh\nexit 0\n' >"$KB/bin-mv/mv"
chmod 755 "$KB/bin-date/date" "$KB/bin-mv/mv"
not_moved() { # not_moved <block text> <bin dir> <said>, with the home in h: nothing there changed, it said so, and it never said moved
  local before
  before="$(key_state "$h")"
  run_block "$h" "$1" "$2"
  [ -z "$CALLS" ] && [ "$(key_state "$h")" = "$before" ] && has "$3" && ! has 'moved aside'
}
odd=""
for taken in private public dangling; do
  h="$(key_home pair)"
  case "$taken" in
    private) printf 'taken\n' >"$h/.ssh/prism_approval.old-20261125-120000" ;;
    public) printf 'taken\n' >"$h/.ssh/prism_approval.old-20261125-120000.pub" ;;
    dangling) ln -s "$KB/outside/no-such-file" "$h/.ssh/prism_approval.old-20261125-120000" ;;
  esac
  not_moved "$ASIDE_BLOCK" "$KB/bin-date" "NOT moved: $h/.ssh/prism_approval.old-20261125-120000 is there already" || odd="$odd taken-$taken"
done
for s in pair private-only pub-only linked linked-pub leftover; do
  h="$(key_home "$s")"
  said="NOT moved: $h/.ssh/prism_approval is still in place, and close still signs with it: stop"
  [ "$s" = pub-only ] && said="NOT moved: $h/.ssh/prism_approval.pub is still in place: stop"
  not_moved "$ASIDE_BLOCK" "$KB/bin-mv" "$said" || odd="$odd skipped-$s"
done
# The private half moves, and the .pub's move does nothing: the private half is put back,
# so the key is whole and no half is under another name.
mkdir -p "$KB/bin-pub"
printf '#!/bin/sh\ncase "$3" in *.pub) exit 0 ;; esac\nexec /bin/mv "$@"\n' >"$KB/bin-pub/mv"
chmod 755 "$KB/bin-pub/mv"
for s in pair leftover; do
  h="$(key_home "$s")"
  not_moved "$ASIDE_BLOCK" "$KB/bin-pub" "NOT moved: $h/.ssh/prism_approval.pub is still in place: stop" || odd="$odd half-$s"
done
h="$(key_home fresh)"
not_moved "$ASIDE_BLOCK" "" "no key was there: make the new key with the first block" || odd="$odd fresh"
OUT="${odd:+wrong:$odd; }$OUT"
[ -z "$odd" ]
check "07u ... where the new name is taken, or mv skips a move and exits 0, or moves one half and not the other, it says NOT moved and changes nothing; with no key there it says so" $?
# The instruction the finding read, and the block with its own look at the result cut out.
EARLIER=$'k=~/.ssh/prism_approval\nmv -n "$k" "$k.old"\nmv -n "$k.pub" "$k.pub.old"\necho "moved aside to $k.old: now make the new key with the first block"'
UNLOOKED="$(sed -e 's/^  if \[ -e "\$k" \] || \[ -L "\$k" \]; then$/  if false; then/' -e 's/^  elif \[ -e "\$k\.pub" \] || \[ -L "\$k\.pub" \]; then$/  elif false; then/' <<<"$ASIDE_BLOCK")"
ok=1
replaced leftover "$EARLIER" && ok=0
h="$(key_home leftover)"
run_block "$h" "$EARLIER"
run_block "$h" "$MAKE_BLOCK"
has "already exists: keep it" || ok=0
run_block "$h" "$CHECK_BLOCK"
has "the pair matches: reuse it" || ok=0
[ "$(grep -c 'if false; then$' <<<"$UNLOOKED")" = 2 ] || ok=0
for s in pair pub-only; do
  h="$(key_home "$s")"
  not_moved "$UNLOOKED" "$KB/bin-mv" "NOT moved: " && ok=0
done
grep -nE 'mv (-n )?~/' "$ROOT/INSTALL.md" "$INSTALL" && ok=0
[ "$ok" = 1 ]
check "07v sabotage: a move to a fixed .old name keeps the exposed key, so 07t is red; the block that does not look is caught by 07u; and no doc has an unchecked mv of the key" $?
# A private half ssh-keygen -y cannot read (the review of Session 1.48, finding
# d20439170dee): exit 255 and no output, as the real one answers a mistyped passphrase or
# bad permissions; no output and exit 0; and a key printed by a run that then fails.
mkdir -p "$KB/bin-typo" "$KB/bin-empty" "$KB/bin-late"
printf '#!/bin/sh\nprintf "%%s\\n" "$*" >>"$KB_LOG"\necho "Load key: incorrect passphrase supplied to decrypt private key" >&2\nexit 255\n' >"$KB/bin-typo/ssh-keygen"
printf '#!/bin/sh\nprintf "%%s\\n" "$*" >>"$KB_LOG"\nexit 0\n' >"$KB/bin-empty/ssh-keygen"
printf '#!/bin/sh\nprintf "%%s\\n" "$*" >>"$KB_LOG"\necho "ssh-ed25519 AAAApair prism-approval"\nexit 1\n' >"$KB/bin-late/ssh-keygen"
chmod 755 "$KB/bin-typo/ssh-keygen" "$KB/bin-empty/ssh-keygen" "$KB/bin-late/ssh-keygen"
unread() { # unread <state> <block text> <bin dir> <said>: it asked once, changed nothing, said so, and gave no verdict on the key
  local h before
  h="$(key_home "$1")"
  before="$(key_state "$h")"
  run_block "$h" "$2" "$3"
  [ "$CALLS" = "-y -f $h/.ssh/prism_approval" ] && [ "$(key_state "$h")" = "$before" ] \
    && has "$4: ssh-keygen could not read $h/.ssh/prism_approval, so run this" && ! grep -qE 'differ|missing|stop|reuse|replace' <<<"${OUT//"$h"/HOME}"
}
odd=""
for b in typo empty late; do
  for s in pair differ; do
    unread "$s" "$CHECK_BLOCK" "$KB/bin-$b" "NOT checked" || odd="$odd check-$b-$s"
  done
  unread private-only "$HALF_BLOCK" "$KB/bin-$b" "NOT made" || odd="$odd half-$b"
done
# The next try, with the passphrase right, answers on the same key.
h="$(key_home pair)"
run_block "$h" "$CHECK_BLOCK" "$KB/bin-typo"
run_block "$h" "$CHECK_BLOCK"
has "the pair matches: reuse it" || odd="$odd retry"
awk '/^## The approval key$/ { q = 1; next } /^## / { q = 0 } q' "$ROOT/INSTALL.md" >"$TMP/x/setup-key"
grep -qF 'A mistyped passphrase gives it, so run the check again' "$TMP/x/setup-key" && grep -qF 'A stop is not by itself a reason to replace a key' "$TMP/x/setup-key" \
  && grep -qF 'If the check answers without asking, the key has no passphrase' "$TMP/x/setup-key" \
  && ! grep -qF 'a pair that differs is a key to replace' "$TMP/x/setup-key" || odd="$odd text"
grep -qF 'NOT checked' "$TMP/x/install-key" && grep -qF 'run the check again' "$TMP/x/install-key" || odd="$odd install"
OUT="${odd:+wrong:$odd; }$OUT"
[ -z "$odd" ]
check "07w a private half ssh-keygen cannot read, as with a mistyped passphrase, gives NOT checked or NOT made, never a verdict on the key, and the next try answers" $?
FIRST_CHECK='k=~/.ssh/prism_approval
pub="$(ssh-keygen -y -f "$k" | cut -d" " -f1,2)"
if [ -n "$pub" ] && [ -f "$k.pub" ] && [ "$pub" = "$(cut -d" " -f1,2 "$k.pub")" ]; then
  echo "the pair matches: reuse it"
else
  echo "the halves differ, or one is missing: stop, and change nothing"
fi'
FIRST_HALF='k=~/.ssh/prism_approval
if [ -e "$k.pub" ] || [ -L "$k.pub" ]; then
  echo "$k.pub is there already: change nothing"
else
  pub="$(ssh-keygen -y -f "$k")" && printf "%s\n" "$pub" >"$k.pub"
fi'
ok=1
unread pair "$FIRST_CHECK" "$KB/bin-typo" "NOT checked" && ok=0
has "the halves differ, or one is missing: stop" || ok=0
unread private-only "$FIRST_HALF" "$KB/bin-typo" "NOT made" && ok=0
unread private-only "$FIRST_HALF" "$KB/bin-empty" "NOT made" && ok=0
[ "$ok" = 1 ]
check "07x sabotage: the check that took a mistyped passphrase for halves that differ, and the block that failed without a word, turn 07w red" $?
# After a replacement, what the copy's upstream still trusts: the file the runner reads.
UNTRUSTED_BLOCK="$(setup_block untrusted)"
UP="$KB/trust/copy"
mkdir -p "$KB/trust" "$UP/tools/prism"
"$GIT" init -q --bare -b master "$KB/trust/up.git"
"$GIT" -C "$UP" init -q -b master
trust() { # trust <key>...: the copy's approvers file with a header and those keys, committed
  { printf '# approvers\n'; for a in "$@"; do printf 'prism-approver namespaces="prism-approval" ssh-ed25519 %s\n' "$a"; done; } >"$UP/tools/prism/approvers"
  g "$UP" add -A
  g "$UP" commit -q -m approvers
}
trusted() { # trusted <home> <line>...: run there, the block prints exactly those lines, changes nothing and calls no ssh-keygen
  local home="$1" before
  shift
  before="$(key_state "$home")"
  run_block "$home" "cd '$UP'"$'\n'"$UNTRUSTED_BLOCK"
  [ -z "$CALLS" ] && [ "$(key_state "$home")" = "$before" ] && [ "$(LC_ALL=C sort <<<"$OUT")" = "$(printf '%s\n' "$@" | LC_ALL=C sort)" ]
}
odd=""
h="$(key_home fresh)"
O1="$h/.ssh/prism_approval.old-20261101-090000.pub"
O2="$h/.ssh/prism_approval.old-20261125-120000.pub"
printf 'ssh-ed25519 AAAAfirstold prism-approval\n' >"$O1"
printf 'ssh-ed25519 AAAAexposed prism-approval\n' >"$O2"
trust AAAAexposed AAAAfresh
run_block "$h" "cd '$UP'"$'\n'"$UNTRUSTED_BLOCK"
grep -qxF "NOT checked: the upstream's approvers file could not be read" <<<"$OUT" && ! grep -qF 'trusted here' <<<"$OUT" || odd="$odd no-upstream"
"$GIT" -C "$UP" remote add origin "$KB/trust/up.git"
g "$UP" push -q -u origin master
trusted "$h" "not trusted here: $O1" "STILL TRUSTED here: $O2, so delete its line and push" || odd="$odd appended"
trust AAAAfresh
trusted "$h" "not trusted here: $O1" "STILL TRUSTED here: $O2, so delete its line and push" || odd="$odd unpushed"
g "$UP" push -q origin master
trusted "$h" "not trusted here: $O1" "not trusted here: $O2" || odd="$odd pushed"
: >"$O1"
trusted "$h" "NOT checked: $O1 holds no key" "not trusted here: $O2" || odd="$odd empty"
OUT="${odd:+wrong:$odd; }$OUT"
[ -n "$UNTRUSTED_BLOCK" ] && [ -z "$odd" ]
check "07y after a replacement, the last block names a set-aside key the copy's upstream still trusts: with the old line kept, or deleted and not pushed, and not once it is pushed" $?
group_end 07

# --- 08 the ROADMAP is init's only while it is absent, the template's, or init's draft ---
# Each case has its own fixture. init8 runs make init there with A1's answers and the
# roadmap line given; the human's own text must survive it byte for byte.
init8() { # init8 <fixture> <roadmap line>: sets OUT and RC
  answers "$1" "$(variant roadmap "$2")"
  run_init "$1"
}
sum8() { if [ -f "$1/docs/ROADMAP.md" ]; then sha256sum <"$1/docs/ROADMAP.md"; else echo absent; fi; }
TWO='roadmap = ["Model the widget catalogue", "Add a command that lists widgets"]'
KEPT="init: docs/ROADMAP.md: kept - "
F8A="$(fixture eight-a "$REPO1")"
init8 "$F8A" "$TWO"
rc1=$RC
printf 'A line the human added.\n' >>"$F8A/docs/ROADMAP.md"
want="$(sum8 "$F8A")"
init8 "$F8A" 'roadmap = ["Something else"]'
OUT8A="$OUT"
[ "$rc1" -eq 0 ] && [ "$RC" -eq 0 ] && [ "$(sum8 "$F8A")" = "$want" ]
check "08a the human's edit to init's uncommitted draft is kept byte for byte" $?
case8b() { # case8b <fixture>: 0 when a ROADMAP the human wrote after a roadmap = [] init survives the next one
  local rc1 gone=0 want
  init8 "$1" 'roadmap = []'
  rc1=$RC
  [ -e "$1/docs/ROADMAP.md" ] || gone=1
  printf '# My own roadmap\n\nWritten by hand after init.\n' >"$1/docs/ROADMAP.md"
  want="$(sum8 "$1")"
  init8 "$1" 'roadmap = []'
  [ "$rc1" -eq 0 ] && [ "$gone" = 1 ] && [ "$RC" -eq 0 ] && [ "$(sum8 "$1")" = "$want" ]
}
F8B="$(fixture eight-b "$REPO1")"
case8b "$F8B"
c=$?
OUT8B="$OUT"
check "08b an untracked ROADMAP the human wrote after a roadmap = [] init survives the next init" "$c"
F8C="$(fixture eight-c "$REPO1")"
init8 "$F8C" 'roadmap = []'
rc1=$RC
g "$F8C" add -A
g "$F8C" commit -q -m "After init"
printf '# My own roadmap\n\nCommitted by hand.\n' >"$F8C/docs/ROADMAP.md"
g "$F8C" add -A
g "$F8C" commit -q -m "A roadmap of my own"
want="$(sum8 "$F8C")"
init8 "$F8C" 'roadmap = []'
OUT8C="$OUT"
[ "$rc1" -eq 0 ] && [ "$RC" -eq 0 ] && [ "$(sum8 "$F8C")" = "$want" ] && [ -z "$("$GIT" -C "$F8C" status --porcelain -- docs/ROADMAP.md)" ]
check "08c a committed ROADMAP the human wrote survives a roadmap = [] init, and stays committed" $?
F8D="$(fixture eight-d "$REPO1")"
printf '\nA line the human added before the first init.\n' >>"$F8D/docs/ROADMAP.md"
want="$(sum8 "$F8D")"
init8 "$F8D" 'roadmap = ["A first session"]'
OUT8D="$OUT"
[ "$RC" -eq 0 ] && [ "$(sum8 "$F8D")" = "$want" ] && grep -qE '^init: OK - [0-9]+ changes$' <<<"$OUT"
check "08d on the first run, an edited template ROADMAP is kept byte for byte, and the rest of init runs" $?
F8E="$(fixture eight-e "$REPO1")"
init8 "$F8E" "$TWO"
rc1=$RC
init8 "$F8E" 'roadmap = ["A different first session"]'
[ "$rc1" -eq 0 ] && [ "$RC" -eq 0 ] && [ "$(grep '^Session ' "$F8E/docs/ROADMAP.md")" = "Session 1.01 - A different first session" ] \
  && has "init: wrote docs/ROADMAP.md" && ! has "$KEPT"
check "08e (control) init's own unedited draft is drafted again from changed answers" $?
OUT="$OUT8A"$'\n'"$OUT8B"$'\n'"$OUT8C"$'\n'"$OUT8D"
grep -qxF "${KEPT}it is not make init's unedited draft, so the human wrote or edited it" <<<"$OUT8A" \
  && grep -qxF "${KEPT}it is not make init's unedited draft, so the human wrote or edited it" <<<"$OUT8B" \
  && grep -qxF "${KEPT}it is committed, so it is the human's (ADR-0030)" <<<"$OUT8C" \
  && grep -qxF "${KEPT}it differs from the template's committed text, so the human edited it" <<<"$OUT8D"
check "08f each ROADMAP init keeps is named, with its reason: init: docs/ROADMAP.md: kept - <reason>" $?
# An answer that already starts with "Session <n> - " (ROADMAP Session 1.45): init strips
# one such prefix and writes its own, so each line has exactly one.
F8G="$(fixture eight-g "$REPO1")"
init8 "$F8G" 'roadmap = ["Session 1.01 - Model the widget catalogue", "session 7 - Add a command that lists widgets", "Session 1.03 - Session 1.03 - Keep the rest"]'
OUT="$OUT"$'\n'"$(grep '^Session ' "$F8G/docs/ROADMAP.md" 2>&1)"
[ "$RC" -eq 0 ] && [ "$(grep '^Session ' "$F8G/docs/ROADMAP.md")" = "Session 1.01 - Model the widget catalogue
Session 1.02 - Add a command that lists widgets
Session 1.03 - Session 1.03 - Keep the rest" ] && grep -qE "^  roadmap +3 sessions +answers, 'Session <n> - ' removed from 3\$" <<<"$OUT"
check "08g a prefixed roadmap answer loses one leading 'Session <n> - ' for init's own, so it has exactly one (a twice-prefixed answer keeps its second)" $?
init8 "$F8G" 'roadmap = ["Session 1.01 - A different first session"]'
[ "$RC" -eq 0 ] && [ "$(grep '^Session ' "$F8G/docs/ROADMAP.md")" = "Session 1.01 - A different first session" ] \
  && has "init: wrote docs/ROADMAP.md" && ! has "$KEPT"
check "08h ... and that draft is still init's own, so changed answers draft it again" $?
# A session label may have a letter, as this repo's own 1.40a and 1.43b do (ADR-0040).
F8I="$(fixture eight-i "$REPO1")"
init8 "$F8I" 'roadmap = ["Session 1.40a - Model the widget catalogue", "session 2.3b.1 - Add a command that lists widgets"]'
OUT="$OUT"$'\n'"$(grep '^Session ' "$F8I/docs/ROADMAP.md" 2>&1)"
[ "$RC" -eq 0 ] && [ "$(grep '^Session ' "$F8I/docs/ROADMAP.md")" = "Session 1.01 - Model the widget catalogue
Session 1.02 - Add a command that lists widgets" ]
check "08i a 'Session 1.40a - ' or 'session 2.3b.1 - ' prefix is removed too, as a plain number's is" $?
group_end 08

# --- 10 the reviewer: its default, its checks, and [reviewer] (ADR-0036) ------------------
run_in() { # run_in <fixture> <home>: make init there under that HOME, with its stubs on PATH
  OUT="$(cd "$1" && env -i PATH="$2/.local/bin:$2/.npm-global/bin:$BASEPATH" HOME="$2" LC_ALL=C "$MAKE" init 2>&1)"
  RC=$?
}
template_reviewer() { sed -n 's/^reviewer_agent = "\(.*\)"$/\1/p' <<<"$OUT"; }
outside() { # outside <agents.toml> <table>...: sha256 of its text with those tables' bodies cut
  "$PYTHON3" -I -c 'import hashlib, sys
text = open(sys.argv[1], encoding="utf-8").read()
for name in sys.argv[2:]:
    head, sep, rest = text.partition("\n[" + name + "]\n")
    body, nxt, tail = rest.partition("\n[")
    text = head + sep + nxt + tail if sep else ""
print(hashlib.sha256(text.encode()).hexdigest())' "$@"
}
as_schema() { # as_schema <agents.toml> <7|6>: rewrite it with the retired money keys as that schema has them (ADR-0064): none in 7; in 6, where a copy keeps them, budget_flag and max_budget_usd in each [agents.<name>] and max_budget_usd in [developer], [judge] and [reviewer]. 0 only if it ends up so
  "$PYTHON3" -I - "$1" "$2" <<'PYEOF'
import re, sys
p, schema = sys.argv[1], sys.argv[2]
t = open(p, encoding="utf-8").read()
t = re.sub(r"^(?:budget_flag|max_budget_usd) = .*\n", "", t, flags=re.MULTILINE)
t, stated = re.subn(r"^schema = [0-9]+$", f"schema = {schema}", t, flags=re.MULTILINE)
want = []
def add(table, after, line):  # that line, under the table's <after> line
    global t
    head, sep, rest = t.partition(f"\n[{table}]\n")
    body, nxt, tail = rest.partition("\n[")
    body = re.sub(rf"^{after} = .*$", lambda m: f"{m.group(0)}\n{line}", body, count=1, flags=re.MULTILINE)
    t = head + sep + body + nxt + tail
    want.append(line)
agents = re.findall(r"^\[agents\.([a-z0-9-]+)\]$", t, re.MULTILINE)
if schema == "6":
    for name in agents:  # as the schema-6 template had them: claude-code alone has a cost cap
        capped = name == "claude-code"
        add(f"agents.{name}", "effort_flag", 'budget_flag = ["--max-budget-usd", "{usd}"]' if capped else "budget_flag = []")
        add(f"agents.{name}", "timeout_s", f"max_budget_usd = {'10.0' if capped else '0.0'}")
    for name, cap in (("developer", "0.0"), ("judge", "5.0"), ("reviewer", "10.0")):
        add(name, "timeout_s", f"max_budget_usd = {cap}")
open(p, "w", encoding="utf-8").write(t)
got = re.findall(r"^(?:budget_flag|max_budget_usd) = .*$", t, re.MULTILINE)
sys.exit(0 if stated == 1 and agents and sorted(got) == sorted(want) else 1)
PYEOF
}
REVIEWER_OF='tuple(d["reviewer"][k] for k in ("agent", "model", "effort", "timeout_s"))'
H_CODEX="$TMP/home-codex"
H_CLAUDE="$TMP/home-claude"
H_NONE="$TMP/home-none"
stub_home "$H_CODEX" codex
stub_home "$H_CLAUDE" claude
stub_home "$H_NONE"
for h in "$H_CODEX" "$H_CLAUDE" "$H_NONE"; do cp "$FHOME/.gitconfig" "$h/.gitconfig"; done
F10="$(fixture ten "$REPO1")"
mkdir -p "$F10/.prism"
TEN="$(fx_state "$F10")"
run_in "$F10" "$FHOME"
[ "$RC" -ne 0 ] && has "init: FAIL - no .prism/init-answers.toml" && [ "$(template_reviewer)" = claude-code ] && has 'claude-code is installed here: the default.'
check "10a the template's reviewer_agent is claude-code where it is installed" $?
run_in "$F10" "$H_CODEX"
[ "$RC" -ne 0 ] && [ "$(template_reviewer)" = codex ] && has 'claude-code is not installed here, so it was drawn at random from: codex.'
check "10b with claude-code not installed, the template's is drawn from the installed agents that can review" $?
run_in "$F10" "$H_NONE"
[ "$RC" -ne 0 ] && has 'init: FAIL - no agent that can review is installed here (claude-code or codex)' && has 'INSTALL.md "The agent"' && ! has 'reviewer_agent = ' && [ "$(fx_state "$F10")" = "$TEN" ]
check "10c with none installed there is no template: init refuses, names the fix, and writes nothing" $?
refusal "$F10" 'reviewer_agent "none" is refused: the review is on by default in every cycle (ADR-0036)' < <(variant reviewer_agent 'reviewer_agent = "none"')
check "10d reviewer_agent \"none\" is refused, with its own reason" $?
refusal "$F10" "reviewer_agent 'nobody' is not in tools/prism/agents.toml (antigravity claude-code codex opencode)" < <(variant reviewer_agent 'reviewer_agent = "nobody"')
check "10e an unknown reviewer is refused" $?
refusal "$F10" "reviewer_agent 'opencode' is disabled, so it cannot review (these can: claude-code codex)" < <(variant reviewer_agent 'reviewer_agent = "opencode"')
check "10f a disabled reviewer is refused" $?
# OpenCode, whose review mode is none, is off in the real table (ADR-0060), so this
# fixture's table turns it back on for the one refusal.
cp "$F10/tools/prism/agents.toml" "$TMP/x/agents-10g.toml"
venv_py -S - "$F10/tools/prism/agents.toml" <<'PYEOF'
import re, sys
text = open(sys.argv[1], encoding="utf-8").read()
text, found = re.subn(r'\n\[agents\.opencode\]\nenabled = false\ndisabled_reason = "[^"\n]*"\n', "\n[agents.opencode]\nenabled = true\n", text)
open(sys.argv[1], "w", encoding="utf-8").write(text)
sys.exit(0 if found == 1 else 1)
PYEOF
on_10g=$?
refusal "$F10" "reviewer_agent 'opencode' has review mode none, so it cannot review" < <(variant reviewer_agent 'reviewer_agent = "opencode"')
rc_10g=$?
cp "$TMP/x/agents-10g.toml" "$F10/tools/prism/agents.toml"
[ "$on_10g" -eq 0 ] && [ "$rc_10g" -eq 0 ]
check "10g an enabled agent that cannot review is refused" $?
refusal "$F10" "the answers have no 'reviewer_agent': INSTALL.md asks for it" < <(variant reviewer_agent)
check "10h the answers must name the reviewer" $?
HOME_REFUSE="$H_NONE"
refusal "$F10" 'no agent that can review is installed here (claude-code or codex)' < <(variant x)
check "10i with an answers file too, no installed agent that can review refuses before anything is written" $?
HOME_REFUSE=""
answers "$F10" "$(variant reviewer_agent 'reviewer_agent = "codex"' | grep -v '^confirmed')" 'confirmed = false'
before="$(fx_state "$F10")"
run_in "$F10" "$H_CLAUDE"
[ "$RC" -ne 0 ] && has "init: PREVIEW - nothing written" && grep -qE '^  reviewer +codex gpt-6\.1-sol xhigh ' <<<"$OUT" && has "init: WARN reviewer_agent 'codex' is not installed here, so make agents-check fails and implement refuses until it is" && [ "$(fx_state "$F10")" = "$before" ]
check "10j a reviewer that can review but is not installed here is shown with a warning" $?
answers "$F10" "$(variant reviewer_agent 'reviewer_agent = "codex"' | grep -v '^confirmed')" 'reviewer_model = "gpt-x"' 'reviewer_effort = "medium"' 'confirmed = false'
run_init "$F10"
[ "$RC" -ne 0 ] && has "init: PREVIEW - nothing written" && grep -qE '^  reviewer +codex gpt-x medium +answers$' <<<"$OUT" && grep -qE '^  reviewer timeout +1800 s ' <<<"$OUT" && ! grep -qE 'max_budget_usd|dollar cap|judge budget' <<<"$OUT"
check "10m reviewer_model and reviewer_effort override the agent's first, and preview shows no dollar cap" $?
odd=""
seen=""
for a in $(toml_get "$F10/tools/prism/agents.toml" '" ".join(d["agents"])'); do
  answers "$F10" "$(variant reviewer_agent "reviewer_agent = \"$a\"" | grep -v '^confirmed')" 'confirmed = false'
  run_init "$F10"
  init_v=other
  if [ "$RC" -ne 0 ] && has "init: PREVIEW - nothing written"; then init_v=takes; elif has "so it cannot review"; then init_v=refuses; fi
  run_v="$(venv_py -S - "$F10/tools/prism/agent-run.py" "$F10/tools/prism/agents.toml" "$a" <<'PYEOF'
import importlib.util, sys, tomllib
spec = importlib.util.spec_from_file_location("runner", sys.argv[1])
m = importlib.util.module_from_spec(spec)
sys.modules["runner"] = m
spec.loader.exec_module(m)
text = open(sys.argv[2], encoding="utf-8").read()
name = sys.argv[3]
agent = tomllib.loads(text)["agents"][name]
model = (agent.get("models") or ["m"])[0]
effort = (agent.get("efforts") or ["e"])[0]
block = f'[reviewer]\nagent = "{name}"\nmodel = "{model}"\neffort = "{effort}"\ntimeout_s = 1800\n'
head, sep, rest = text.partition("\n[reviewer]\n")
body, nxt, tail = rest.partition("\n[")
try:
    m.parse_table((head + "\n" + block + nxt + tail).encode())
    print("takes")
except m.Refused:
    print("refuses")
PYEOF
)"
  seen="$seen $a"
  [ "$init_v" = "$run_v" ] || odd="$odd $a(init $init_v, parse_table $run_v)"
done
rm -f -- "${F10:?}/.prism/init-answers.toml"
OUT="agents:$seen${odd:+; differ:$odd}"
[ -z "$odd" ] && [ "$seen" = " claude-code codex opencode antigravity" ]
check "10n for every agent in the table, init takes it as the reviewer exactly when agent-run.py's parse_table takes it as [reviewer]" $?
answers "$F10" "$(variant reviewer_agent 'reviewer_agent = "codex"')"
run_in "$F10" "$FHOME"
cp "$F10/tools/prism/agents.toml" "$TMP/x/agents-run1.toml"
OUT="$OUT"$'\n'"$(sed -n '/^\[reviewer\]/,/^$/p' "$F10/tools/prism/agents.toml")"
[ "$RC" -eq 0 ] && [ "$(toml_get "$F10/tools/prism/agents.toml" "$REVIEWER_OF")" = "('codex', 'gpt-6.1-sol', 'xhigh', 1800)" ] \
  && [ "$(outside "$F10/tools/prism/agents.toml" developer reviewer judge)" = "$(outside "$TEMPLATE/tools/prism/agents.toml" developer reviewer judge)" ]
check "10k a confirmed run with reviewer_agent codex: [reviewer] is codex, its first model and effort, 1800 s, and every other table but [developer] is the template's" $?
sed -i 's/^reviewer_agent = "codex"$/reviewer_agent = "claude-code"/' "$F10/.prism/init-answers.toml"
run_in "$F10" "$FHOME"
OUT="$OUT"$'\n'"$(sed -n '/^\[reviewer\]/,/^$/p' "$F10/tools/prism/agents.toml")"
[ "$RC" -eq 0 ] && [ "$(toml_get "$F10/tools/prism/agents.toml" "$REVIEWER_OF")" = "('claude-code', 'claude-opus-5-5', 'xhigh', 1800)" ] \
  && [ "$(outside "$F10/tools/prism/agents.toml" reviewer)" = "$(outside "$TMP/x/agents-run1.toml" reviewer)" ] \
  && [ "$(outside "$F10/tools/prism/agents.toml" developer judge)" = "$(outside "$TEMPLATE/tools/prism/agents.toml" developer judge)" ]
check "10l a second run with claude-code: [reviewer] takes it, nothing else moves, and [reviewer] matches the template's non-money fields" $?
F10S7="$TMP/fx/s7/$REPO1"
rm -rf "$TMP/fx/s7"
mkdir -p "$TMP/fx/s7"
cp -a "$PRISTINE/." "$F10S7/"
as_schema "$F10S7/tools/prism/agents.toml" 7
s7_fx=$?
g "$F10S7" add -A
g "$F10S7" commit -q --allow-empty -m "Schema 7 fixture"
answers "$F10S7" "$(variant reviewer_agent 'reviewer_agent = "codex"')"
run_in "$F10S7" "$FHOME"
s7_rc=$RC
s7_out="$OUT"
s7_parse="$(venv_py -S - "$F10S7/tools/prism/agent-run.py" "$F10S7/tools/prism/agents.toml" <<'PYEOF'
import importlib.util, sys
spec = importlib.util.spec_from_file_location("runner", sys.argv[1])
m = importlib.util.module_from_spec(spec)
sys.modules["runner"] = m
spec.loader.exec_module(m)
t = m.parse_table(open(sys.argv[2], "rb").read())
assert t.schema == 7 and not t.ignored_money_keys and t.reviewer.agent == "codex"
print("schema7-ok")
PYEOF
)"
OUT="$s7_out"$'\n'"$s7_parse"
[ "$s7_fx" -eq 0 ] && [ "$s7_rc" -eq 0 ] && [ "$s7_parse" = "schema7-ok" ] && ! grep -qE '^(budget_flag|max_budget_usd) =' "$F10S7/tools/prism/agents.toml"
check "10p make init runs cleanly on a schema-7 agents.toml with no money keys and parse_table accepts it" $?
F10S6="$TMP/fx/s6/$REPO1"
rm -rf "$TMP/fx/s6"
mkdir -p "$TMP/fx/s6"
cp -a "$PRISTINE/." "$F10S6/"
as_schema "$F10S6/tools/prism/agents.toml" 6
s6_fx=$?
g "$F10S6" add -A
g "$F10S6" commit -q -m "Schema 6 fixture"
s6_money="$(money_lines "$F10S6/tools/prism/agents.toml")"
answers "$F10S6" "$(variant reviewer_agent 'reviewer_agent = "codex"')"
run_in "$F10S6" "$FHOME"
s6_rc=$RC
s6_out="$OUT"
s6_parse="$(venv_py -S - "$F10S6/tools/prism/agent-run.py" "$F10S6/tools/prism/agents.toml" <<'PYEOF'
import importlib.util, sys
spec = importlib.util.spec_from_file_location("runner", sys.argv[1])
m = importlib.util.module_from_spec(spec)
sys.modules["runner"] = m
spec.loader.exec_module(m)
t = m.parse_table(open(sys.argv[2], "rb").read())
assert t.schema == 6 and set(t.ignored_money_keys) == {"budget_flag", "max_budget_usd"} and t.reviewer.agent == "codex"
print("schema6-ok")
PYEOF
)"
OUT="fixture=$s6_fx init=$s6_rc parse=$s6_parse; the money lines before and after:"$'\n'"$s6_money"$'\n'"--"$'\n'"$(money_lines "$F10S6/tools/prism/agents.toml")"$'\n'"$s6_out"
[ "$s6_fx" -eq 0 ] && [ "$s6_rc" -eq 0 ] && [ "$s6_parse" = "schema6-ok" ] && grep -qx 'schema = 6' "$F10S6/tools/prism/agents.toml" \
  && [ -n "$s6_money" ] && [ "$(money_lines "$F10S6/tools/prism/agents.toml")" = "$s6_money" ]
check "10q make init on a schema-6 agents.toml leaves every money line as it was, and parse_table accepts it" $?
OUT="$(cat "$LOG/agent-ran" 2>/dev/null)"
[ ! -e "$LOG/agent-ran" ]
check "10o init only looked for agents: no agent stub ran in any run" $?
group_end 10

# --- 14 the chosen developer is also the default judge, without another CLI ---------
JUDGE_OF='tuple(d["judge"][k] for k in ("agent", "model", "effort", "timeout_s"))'
codex14() {
  variant x | sed -e 's/^developer_agent = .*$/developer_agent = "codex"/' \
    -e 's/^developer_model = .*$/developer_model = "gpt-fixture"/' \
    -e 's/^developer_effort = .*$/developer_effort = "medium"/' \
    -e 's/^reviewer_agent = .*$/reviewer_agent = "codex"/'
}
F14="$(fixture fourteen "$REPO1")"
answers "$F14" "$(codex14 | sed 's/^confirmed = true$/confirmed = false/')"
before="$(fx_state "$F14")"
run_in "$F14" "$H_CODEX"
[ "$RC" -ne 0 ] && has 'init: PREVIEW - nothing written' \
  && grep -qE '^  judge +codex gpt-fixture medium +chosen developer$' <<<"$OUT" \
  && ! has "judge_agent 'claude-code'" && [ "$(fx_state "$F14")" = "$before" ]
check "14a Codex-only preview defaults the judge to the chosen developer and writes nothing" $?
answers "$F14" "$(codex14)"
run_in "$F14" "$H_CODEX"
[ "$RC" -eq 0 ] && [ "$(toml_get "$F14/tools/prism/agents.toml" "$JUDGE_OF")" = "('codex', 'gpt-fixture', 'medium', 1800)" ]
check "14b confirmed Codex-only setup writes the selected judge identity" $?
OUT="$(venv_py -S - "$F14/tools/prism/agent-run.py" "$F14/tools/prism/agents.toml" <<'PYEOF'
import importlib.util, sys
spec = importlib.util.spec_from_file_location("runner", sys.argv[1])
m = importlib.util.module_from_spec(spec)
sys.modules["runner"] = m
spec.loader.exec_module(m)
table = m.parse_table(open(sys.argv[2], "rb").read())
assert (table.judge.agent, table.judge.model, table.judge.effort, table.judge.timeout_s) == ("codex", "gpt-fixture", "medium", 1800)
print("judge table accepted by real runner parser")
PYEOF
)"
[ "$?" -eq 0 ] && has 'judge table accepted by real runner parser' \
  && [ "$(outside "$F14/tools/prism/agents.toml" developer reviewer judge)" = "$(outside "$TEMPLATE/tools/prism/agents.toml" developer reviewer judge)" ]
check "14c the actual runner accepts that judge, and unrelated table values remain byte-for-byte intact" $?
before="$(fx_state "$F14")"
run_in "$F14" "$H_CODEX"
[ "$RC" -eq 0 ] && has 'init: OK - nothing to change' && [ "$(fx_state "$F14")" = "$before" ]
check "14d the chosen judge is stable on repeated initialization" $?
# Explicit independent choice retains the judge's own timeout.
"$PYTHON3" -I - "$F14/tools/prism/agents.toml" <<'PYEOF'
from pathlib import Path
import sys
p = Path(sys.argv[1]); text = p.read_text()
head, sep, rest = text.partition("\n[judge]\n")
body, nxt, tail = rest.partition("\n[")
body = body.replace("timeout_s = 1800", "timeout_s = 1111")
p.write_text(head + sep + body + nxt + tail)
PYEOF
cp "$F14/tools/prism/agents.toml" "$TMP/x/agents14-independent.toml"
answers "$F14" "$(codex14)" 'judge_agent = "claude-code"' 'judge_model = "claude-sonnet-5-5"' 'judge_effort = "high"'
run_in "$F14" "$FHOME"
[ "$RC" -eq 0 ] && [ "$(toml_get "$F14/tools/prism/agents.toml" "$JUDGE_OF")" = "('claude-code', 'claude-sonnet-5-5', 'high', 1111)" ] \
  && [ "$(outside "$F14/tools/prism/agents.toml" judge)" = "$(outside "$TMP/x/agents14-independent.toml" judge)" ]
check "14e an explicitly independent judge retains its own model, effort and timeout" $?
answers "$F14" "$(codex14)" 'judge_agent = "codex"' 'judge_model = "gpt-judge-fixture"' 'judge_effort = "high"'
run_in "$F14" "$FHOME"
[ "$RC" -eq 0 ] && [ "$(toml_get "$F14/tools/prism/agents.toml" "$JUDGE_OF")" = "('codex', 'gpt-judge-fixture', 'high', 1111)" ]
check "14f explicit judge model/effort survive even when its backend matches the developer" $?
rm -f -- "$F14/.prism/init-answers.toml"
refusal "$F14" "judge_agent 'nobody' is not in tools/prism/agents.toml" < <(variant x; printf '%s\n' 'judge_agent = "nobody"')
check "14g an unknown judge is refused before any project writes" $?
refusal "$F14" "judge_agent 'opencode' is disabled" < <(variant x; printf '%s\n' 'judge_agent = "opencode"')
check "14h a disabled judge is refused before any project writes" $?
refusal "$F14" "judge_model 'two words' must match" < <(variant x; printf '%s\n' 'judge_model = "two words"')
check "14i an invalid judge model is refused before any project writes" $?
answers "$F14" "$(codex14 | sed 's/^confirmed = true$/confirmed = false/')" 'judge_agent = "claude-code"'
before="$(fx_state "$F14")"
run_in "$F14" "$H_CODEX"
[ "$RC" -ne 0 ] && has 'init: PREVIEW - nothing written' \
  && has "judge_agent 'claude-code' is not installed here, so make agents-check fails" \
  && [ "$(fx_state "$F14")" = "$before" ]
check "14j an explicitly chosen unavailable judge warns honestly instead of claiming readiness" $?
OUT="$(cat "$LOG/agent-ran" 2>/dev/null)"
[ ! -e "$LOG/agent-ran" ]
check "14k initialization only inspected executable paths and never invoked any agent" $?
group_end 14
# --- 11 a remote on another host: as given, url alone, and no CI to read (Session 1.45) ---
other() { # other <remote> <confirmed>: A1 with that remote, and no fetch or push key
  variant remote "remote = \"$1\"" | sed -e 's/^fetch_key = true$/fetch_key = false/' -e 's/^push_key = true$/push_key = false/' \
    -e "s/^confirmed = true\$/confirmed = $2/"
}
row() { printf '  %-15s %-44s %s' "$1" "$2" "$3"; }
F11="$(fixture eleven "$REPO1")"
mkdir -p "$F11/.prism"
F11_BEFORE="$(fx_state "$F11")"
for form in "11a scp-like|git@gitlab.example:acme-fixture/$REPO1.git|acme-fixture" \
  "11b ssh://|ssh://git@gitlab.example:2222/acme-fixture/$REPO1.git|acme-fixture" \
  "11c https://|https://gitlab.example/group/acme-fixture/$REPO1.git|acme-fixture" \
  "11d an absolute path|/srv/git/$REPO1.git|git" \
  "11e file://|file:///srv/git/$REPO1/|git" \
  "11j scp-like with no directory, as gitolite's|git@gitlab.example:$REPO1.git|(none)"; do
  IFS='|' read -r what r owner <<<"$form"
  answers "$F11" "$(other "$r" false)"
  run_init "$F11"
  rm -f -- "${F11:?}/.prism/init-answers.toml"
  [ "$RC" -ne 0 ] && has "init: PREVIEW - nothing written" && grep -qxF "$(row owner "$owner" 'answers (remote, not on GitHub)')" <<<"$OUT" \
    && grep -qxF "$(row 'push url' "$r" 'the remote as given, not on GitHub')" <<<"$OUT" \
    && grep -qxF "$(row 'fetch url' "$r" 'the remote as given')" <<<"$OUT" && [ "$(fx_state "$F11")" = "$F11_BEFORE" ]
  check "$what: the preview shows the remote as given for push and fetch, and its owner, and writes nothing" $?
done
R11="file://$TMP/remotes/$REPO1.git"
answers "$F11" "$(other "$R11" true)"
run_init "$F11"
OUT11="$OUT"
OUT="$OUT"$'\n'"$("$GIT" -C "$F11" config --get-regexp '^remote\.origin\.')"
[ "$RC" -eq 0 ] && grep -qE '^init: OK - [0-9]+ changes$' <<<"$OUT11" && [ "$("$GIT" -C "$F11" config --get-all remote.origin.url)" = "$R11" ] \
  && ! "$GIT" -C "$F11" config --get-all remote.origin.pushurl >/dev/null && [ "$("$GIT" -C "$F11" config --get-all remote.origin.fetch)" = "+refs/heads/*:refs/remotes/origin/*" ]
check "11f a file:// remote: init exits 0, url is the remote as given, it sets no pushurl, and the fetch refspec is set" $?
OUT="$OUT11"
has "init: your terminal, not the agent's; each is optional (INSTALL.md \"Credentials\"), with <repo> = $REPO1:" \
  && has '  no CI token: the remote is not on GitHub, so agent-run ci reports "no CI to read" (exit 6)' \
  && ! has 'read-only CI token' && ! has 'read-only fetch key' && ! has '<owner>' \
  && grep -qxF '  read-only CI token: INSTALL.md "The read-only CI token"' <<<"$FIRST_OUT"
check "11g its terminal steps leave out the CI token, fetch key and <owner>, and say ci has no CI to read (exit 6); a GitHub remote keeps the CI token step" $?
"$GIT" -C "$F11" config remote.origin.pushurl "git@github.com:acme-fixture/$REPO1.git"
run_init "$F11"
rc1=$RC
OUT11H="$OUT"
run_init "$F11"
OUT="$OUT11H"$'\n'"$OUT"
[ "$rc1" -eq 0 ] && grep -qxF 'init: removed remote.origin.pushurl' <<<"$OUT11H" && ! "$GIT" -C "$F11" config --get-all remote.origin.pushurl >/dev/null \
  && [ "$RC" -eq 0 ] && has "init: OK - nothing to change" && [ "$("$GIT" -C "$F11" config --get-all remote.origin.url)" = "$R11" ]
check "11h a pushurl left from before is removed, so pushes go to the remote as given, and the next run changes nothing" $?
STAND11="$TMP/fx/stand11/$REPO1"
mkdir -p "$TMP/fx/stand11"
cp -a "$F11" "$STAND11"
sed -i "s/^name = \"$OLD_DIST\"\$/name = \"$DIST1\"/" "$STAND11/uv.lock"
OUT="$(bash "$STAND11/tools/prism/check-structure.sh" "$STAND11" 2>&1)"
grep -qx 'structure: OK - all structure checks passed (1 module(s))' <<<"$OUT"
check "11i with uv.lock as uv lock writes it, the copy's structure check is OK: rule 8c reads the file:// remote's name" $?
# A local-only project uses a managed checkpoint inside Git, without user push.
# human creates, and visibility, fetch_key and push_key may be left out (ADR-0058).
local_answers() { # local_answers <confirmed>: A1 with remote "local", and no visibility, fetch_key or push_key
  variant remote 'remote = "local"' | grep -vE '^(visibility|fetch_key|push_key) = ' | sed "s/^confirmed = true\$/confirmed = $1/"
}
F11L="$(fixture eleven-local "$REPO1")"
mkdir -p "$F11L/.prism"
F11L_BEFORE="$(fx_state "$F11L")"
RL="$F11L/.git/prism/checkpoint.git"
answers "$F11L" "$(local_answers false)"
run_init "$F11L"
rm -f -- "${F11L:?}/.prism/init-answers.toml"
[ "$RC" -ne 0 ] && has "init: PREVIEW - nothing written" && grep -qxF "$(row checkpoint "$RL" 'local-only: managed internally, no user push')" <<<"$OUT" \
  && grep -qxF "$(row visibility private 'local-only')" <<<"$OUT" && grep -qxF "$(row 'push url' "$RL" 'the remote as given, not on GitHub')" <<<"$OUT" \
  && [ "$(fx_state "$F11L")" = "$F11L_BEFORE" ]
check "11k local preview shows the managed checkpoint and private, and writes nothing" $?
answers "$F11L" "$(local_answers true)"
run_init "$F11L"
rm -f -- "${F11L:?}/.prism/init-answers.toml"
[ "$RC" -eq 0 ] && [ "$("$GIT" -C "$F11L" config --get-all remote.prism-local.url)" = "$RL" ] && ! "$GIT" -C "$F11L" config --get-all remote.origin.url >/dev/null \
  && [ ! -e "$RL" ] && [ ! -e "$FHOME/git" ] && has 'tools/prism/agent-run init-local' && has '  no CI token: the remote is not on GitHub'
check "11l local init removes origin and prepares a managed checkpoint with no user bare-init or push" $?
refusal "$F11L" "so set push_key = false" < <(variant remote 'remote = "local"' | grep -vE '^(visibility|fetch_key) = ')
check "11m a local-only project still refuses push_key = true, which needs GitHub" $?
F11N="$(fixture eleven-default-local "$REPO1")"
answers "$F11N" "$(local_answers true | grep -vE '^(remote|roadmap|approval_key) = ')"
run_init "$F11N"
[ "$RC" -eq 0 ] && grep -qx 'workflow_mode = "local"' "$F11N/tools/prism/project.toml" \
  && ! "$GIT" -C "$F11N" remote get-url origin >/dev/null 2>&1
check "11n omitting hosting, roadmap and signing answers creates an explicit local project without origin" $?
[ ! -e "$F11N/.git/prism/checkpoint.git" ] && ! grep -qF 'git init --bare' <<<"$OUT" && ! grep -qF 'git push -u' <<<"$OUT"
check "11o local setup prints no user bare repository or push step, and leaves checkpoint seeding to init-local" $?
F11W="$(fixture eleven-shared "$REPO1")"
F11WT="$TMP/fx/eleven-linked/$REPO1"
mkdir -p "$(dirname "$F11WT")"
"$GIT" -C "$F11W" worktree add -qb shared-check "$F11WT" HEAD >/dev/null 2>&1
F11_CONFIG="$("$GIT" -C "$F11W" config --local --list)"
answers "$F11WT" "$(local_answers true)"
run_init "$F11WT"
[ "$RC" -ne 0 ] && has 'ordinary clone' && [ "$("$GIT" -C "$F11W" config --local --list)" = "$F11_CONFIG" ]
check "11p local init refuses a linked worktree before changing the shared Git configuration" $?
mkdir -p "$F11W/.prism"
F11_PRIMARY_BEFORE="$(fx_state "$F11W")"
answers "$F11W" "$(local_answers true)"
run_init "$F11W"
rm -f -- "$F11W/.prism/init-answers.toml"
[ "$RC" -ne 0 ] && has 'ordinary clone' && [ "$(fx_state "$F11W")" = "$F11_PRIMARY_BEFORE" ] \
  && [ "$("$GIT" -C "$F11W" config --local --list)" = "$F11_CONFIG" ]
check "11q local init refuses the primary shared repository before changing any project files or Git settings" $?
group_end 11

# --- 12 the template's shape, from a copy (ROADMAP Session 1.48, ADR-0043) --------------
# On a copy, every group above runs on the copy's tree put back in the template's shape.
# Here init makes a copy of the fixture template, with every answer that leaves the most
# to undo; it is committed, as a copy is, and shaped again. The first init's checks must
# hold on that, and each edit, left out, must turn at least one of them red.
T12A="$TMP/x/shape-again"
cp -a "$TEMPLATE" "$T12A"
OUT="$(template_shape "$T12A" 2>&1)"
rc_12=$?
OUT="$SHAPED"$'\n'"$OUT"
if [[ " ${INHERITED[*]} " == *" $OLD_REPO "* ]]; then
  [ "$TREE_BEFORE_SHAPE" = "$(tree_sum "$TEMPLATE")" ]
else
  [ "$TREE_BEFORE_SHAPE" != "$(tree_sum "$TEMPLATE")" ]
fi
[ "$?" -eq 0 ] && [ "$rc_12" -eq 0 ] && [ "$(tree_sum "$T12A")" = "$(tree_sum "$TEMPLATE")" ]
check "12a shaping acts only on a copy: the template's tree is unchanged by it, and a shaped tree shaped again is unchanged" $?
RT="$(fixture twelve "$REPO2")"
answers "$RT" "repo = \"$REPO2\"" "remote = \"https://github.com/birch-fixture/$REPO2\"" 'visibility = "public"' \
  'developer_agent = "codex"' 'developer_model = "gpt-fixture"' 'developer_effort = "medium"' 'reviewer_agent = "codex"' \
  'roadmap = []' 'approval_key = ""' 'fetch_key = false' 'push_key = false' "dev_host = \"$HOST2\"" 'confirmed = true'
run_init "$RT"
rc_rt=$RC
OUT_RT="$OUT"
# The stand-in for uv lock, as in 04t: the root package's name line.
sed -i "s/^name = \"$OLD_DIST\"\$/name = \"$DIST2\"/" "$RT/uv.lock"
g "$RT" add -A
g "$RT" commit -q -m "Start the project"
RT_RAW="$TMP/x/rt-raw"
mkdir -p "$RT_RAW"
template_of "$RT" "$RT_RAW"
rt_results() { # rt_results [edit [tree]]: the round trip's copy, or that tree, shaped without that edit; prints each first-init check that is red there
  local tag="${1:-all}${2:+-$(basename "$2")}"
  local t="$TMP/x/rt-$tag" fx="$TMP/fx/rt-$tag/$REPO1" fd="$TMP/fx/rt-$tag-d/$REPO1" n sum errors
  rm -rf "$t"
  cp -a "${2:-$RT_RAW}" "$t"
  template_shape "$t" "${1:-}" >/dev/null 2>&1 || { echo shape; return; }
  mkdir -p "$fx" "$fd"
  cp -a "$t/." "$fx/"
  "$GIT" -C "$fx" init -q -b master
  g "$fx" add -A
  g "$fx" commit -q -m "Initial commit"
  mkdir -p "$fx/.prism"
  cp -a "$fx/." "$fd/"
  refusal "$fx" "repo '$REPO2' still holds the inherited name" < <(variant repo "repo = \"$REPO2\"") || echo 02f
  answers "$fx" "${A1[@]}"
  run_init "$fx"
  { [ "$RC" -eq 0 ] && grep -qE '^init: OK - [0-9]+ changes$' <<<"$OUT"; } || echo 04a
  n="$(sed -nE 's/^superseded_by: "(([a-z][a-z0-9]{1,15}-)?[0-9]{4})"$/\1/p' "$fx"/docs/adr/0001-*.md)"
  { [ "$n" = "$NS1-0001" ] && [ -f "$fx/docs/adr/$n-$DIST1-module.md" ] && [ "$(ls "$fx"/docs/adr/[0-9][0-9][0-9][0-9]-*.md | wc -l)" = "$(ls "$t"/docs/adr/[0-9][0-9][0-9][0-9]-*.md | wc -l)" ]; } || echo 04m
  [ "$(outside "$fx/tools/prism/agents.toml" developer judge)" = "$(outside "$t/tools/prism/agents.toml" developer judge)" ] || echo 04p
  { [ "$(grep -v '^#' "$t/tools/prism/approvers" | grep -c .)" -ge 1 ] && [ "$(grep -v '^#' "$fx/tools/prism/approvers")" = "prism-approver namespaces=\"prism-approval\" $KEY" ]; } || echo 04q
  errors="$(bash "$fx/tools/prism/check-structure.sh" "$fx" 2>&1 | grep '^STRUCTURE ERROR')"
  { [ "$(wc -l <<<"$errors")" = 2 ] && grep -qF "uv.lock's root package is '$DIST2', not '$DIST1'" <<<"$errors" && grep -qE "^STRUCTURE ERROR: uv\.lock:[0-9]+ names '$DIST2'" <<<"$errors"; } || echo 04s
  { [ -n "$n" ] && grep -qF "ADR-$n" "$fx/tests/$MOD1/test_init.py"; } || echo 04u
  printf '\nA line the human added before the first init.\n' >>"$fd/docs/ROADMAP.md"
  sum="$(sha256sum <"$fd/docs/ROADMAP.md")"
  init8 "$fd" 'roadmap = ["A first session"]'
  { [ "$RC" -eq 0 ] && [ "$(sha256sum <"$fd/docs/ROADMAP.md")" = "$sum" ] && has "${KEPT}it differs from the template's committed text, so the human edited it"; } || echo 08d
}
red="$(rt_results)"
OUT="red: $(tr '\n' ' ' <<<"${red:-none}")"$'\n'"$OUT_RT"
[ "$rc_rt" -eq 0 ] && [ -z "$red" ]
check "12b the round trip: a copy init made, committed and shaped again gives the first init's results (02f 04a 04m 04p 04q 04s 04u 08d)" $?
letters=(c d e f g h)
i=0
for edit in $SHAPE_EDITS; do
  red="$(rt_results "$edit" | tr '\n' ' ')"
  OUT="red: ${red:-none}"
  [ -n "$red" ] && [ "$red" != "shape " ]
  check "12${letters[$i]} with the $edit edit left out, the round trip is red (${red% })" $?
  i=$((i + 1))
done
T12I="$TMP/x/rt-anchor"
cp -a "$RT_RAW" "$T12I"
sed -i '/^#   prism-approver namespaces=/d' "$T12I/tools/prism/approvers"
before="$(tree_sum "$T12I")"
OUT="$(template_shape "$T12I" 2>&1)"
rc_12=$?
[ "$rc_12" -ne 0 ] && has "template_shape: the anchor approvers' format line is there 0 times, not once; nothing was written" && [ "$(tree_sum "$T12I")" = "$before" ]
check "12i a missing anchor is refused by its name, after the edits before it were worked out, and nothing is written" $?
odd=""
for want in 'agents|KeyError' 'approvers|FileNotFoundError' 'src|FileNotFoundError'; do
  what="${want%%|*}"
  t12j="$TMP/x/rt-$what"
  rm -rf "$t12j"
  cp -a "$RT_RAW" "$t12j"
  case "$what" in
    agents) sed -i 's/^\[agents\.claude-code\]$/[agents.other-agent]/; s/^\[agents\.claude-code\./[agents.other-agent./' "$t12j/tools/prism/agents.toml" ;;
    approvers) rm "$t12j/tools/prism/approvers" ;;
    src) rm -r "$t12j/src" ;;
  esac
  before="$(tree_sum "$t12j")"
  OUT="$(template_shape "$t12j" 2>&1)"
  rc_12=$?
  { [ "$rc_12" -ne 0 ] && has "template_shape: ${want##*|}: " && has "nothing was written" && ! has Traceback && [ "$(tree_sum "$t12j")" = "$before" ]; } || odd="$odd $what"
done
OUT="${odd:+wrong:$odd; }$OUT"
[ -z "$odd" ]
check "12j a missing agent, approvers file or src/ is refused by its name, with no traceback, and nothing is written" $?
# 12k-12p: a copy with modules init did not make (ADR-0048), as a real copy adds its own. The
# round trip's copy gains each as a human adds one: its package and a test, its three
# importlinter.ini places, its AGENTS.md bullet, and its module ADR in the copy's namespace
# with an Index row. alpha sorts before the copy's own module and has neither __main__.py
# nor test_init.py; zulu sorts after it.
MOD2="$(tr '[:upper:]-' '[:lower:]_' <<<"$REPO2")"
add_module() { # add_module <tree> <module> <NNNN>: that module, with its ADR <NS2>-NNNN
  local t="$1" m="$2"
  mkdir -p "$t/src/$m" "$t/tests/$m"
  printf '"""The %s module."""\n' "$m" >"$t/src/$m/__init__.py"
  printf '# %s Module\n\nA module this copy added (ADR-%s).\n' "$m" "$NS2-$3" >"$t/src/$m/README.md"
  printf '"""Tests for the %s module."""\n\n\ndef test_%s() -> None:\n    assert True\n' "$m" "$m" >"$t/tests/$m/test_$m.py"
  "$PYTHON3" -I - "$t" "$m" "$NS2-$3" "$NS2-0001" <<'PYEOF'
import re, sys
t, m, adr, own = sys.argv[1:5]
slug = m.replace("_", "-")
def edit(rel, pattern, new):
    with open(f"{t}/{rel}", encoding="utf-8") as handle:
        text = handle.read()
    text, found = re.subn(pattern, new, text, count=1, flags=re.MULTILINE)
    if found != 1:
        sys.exit(f"add_module: no {pattern} in {rel}")
    with open(f"{t}/{rel}", "w", encoding="utf-8") as handle:
        handle.write(text)
for key in ("root_packages", "layers"):
    edit("tools/prism/importlinter.ini", rf"^({key} =\n(?:    [^\n]*\n)*)", lambda g: g.group(1) + f"    {m}\n")
edit("tools/prism/importlinter.ini", r"\n*\Z", f"\n\n# {m} (ADR-{adr}): imports no other first-party module; nothing imports it.\n"
     f"[importlinter:contract:{m}]\nname = {m}: only its declared dependents may import it (none)\ntype = protected\n"
     f"protected_modules =\n    {m}\nallowed_importers =\n    {m}\n")
edit("AGENTS.md", r"^(## Module index\n(?:(?!## )[^\n]*\n)*?- `[^`]+` —[^\n]*\n)", lambda g: g.group(1) + f"- `{m}` — a module this copy added.\n")
edit("docs/adr/README.md", rf"^(\| \[{own}\]\([^)]*\) \| .* \|\n)", lambda g: g.group(1) + f"| [{adr}]({adr}-{slug}-module.md) | {m} module | Proposed |\n")
with open(f"{t}/docs/adr/{adr}-{slug}-module.md", "w", encoding="utf-8") as handle:
    handle.write(f'---\nid: "{adr}"\ntitle: "{m} module"\nstatus: proposed\ndate: 2026-11-27\ndeciders: ["Fixture"]\ngoverns: [{m}]\n---\n\n# ADR-{adr}: {m} module\n')
PYEOF
}
RT_ONE="$TMP/x/rt-one"
rm -rf "$RT_ONE"
cp -a "$RT_RAW" "$RT_ONE"
template_shape "$RT_ONE" >/dev/null 2>&1
RT_TWO="$TMP/x/rt-two-raw"
cp -a "$RT_RAW" "$RT_TWO"
add_module "$RT_TWO" alpha 0002
RT_THREE="$TMP/x/rt-three-raw"
cp -a "$RT_TWO" "$RT_THREE"
add_module "$RT_THREE" zulu 0003
t12="$TMP/x/rt-two"
cp -a "$RT_TWO" "$t12"
OUT="$(template_shape "$t12" 2>&1)"
rc_12=$?
[ "$rc_12" -eq 0 ] && has "by module:alpha names" && [ -f "$RT_TWO/src/alpha/__init__.py" ] && [ ! -e "$RT_TWO/src/alpha/__main__.py" ] \
  && [ ! -e "$RT_TWO/tests/alpha/test_init.py" ] && [ "$(tree_sum "$t12")" = "$(tree_sum "$RT_ONE")" ]
check "12k a copy with a module it added, sorting first and with no __main__.py or test_init.py, shapes byte for byte as the same copy without it" $?
t12="$TMP/x/rt-three"
cp -a "$RT_THREE" "$t12"
OUT="$(template_shape "$RT_THREE" module 2>&1)"
choice="$OUT"
OUT="$OUT"$'\n'"$(template_shape "$t12" 2>&1)"
rc_12=$?
[ "$choice" = "$MOD2" ] && [ "$rc_12" -eq 0 ] && [ "$(tree_sum "$t12")" = "$(tree_sum "$RT_ONE")" ]
check "12l with two added modules, one sorting before the copy's own and one after, the old module is the copy's own ($MOD2), and the shape is the same" $?
odd=""
for want in "bullet|AGENTS.md's Module index bullet alpha" "layers|importlinter.ini's layers line alpha" "contract|importlinter.ini's [importlinter:contract:alpha] section" "tests|tests/alpha/"; do
  what="${want%%|*}"
  t12="$TMP/x/rt-anchor-$what"
  rm -rf "$t12"
  cp -a "$RT_TWO" "$t12"
  case "$what" in
    bullet) sed -i '/^- `alpha` — /d' "$t12/AGENTS.md" ;;
    layers) sed -i '/^layers =$/,/^$/{/^    alpha$/d}' "$t12/tools/prism/importlinter.ini" ;;
    contract) sed -i 's/^\[importlinter:contract:alpha\]$/[importlinter:contract:alpha-renamed]/' "$t12/tools/prism/importlinter.ini" ;;
    tests) rm -r "$t12/tests/alpha" ;;
  esac
  before="$(tree_sum "$t12")"
  OUT="$(template_shape "$t12" 2>&1)"
  rc_12=$?
  { [ "$rc_12" -ne 0 ] && has "template_shape: the anchor ${want#*|} is there 0 times, not once; nothing was written" && [ "$(tree_sum "$t12")" = "$before" ]; } || odd="$odd $what"
done
OUT="${odd:+wrong:$odd; }$OUT"
[ -z "$odd" ]
check "12m an added module with a missing anchor (its bullet, a layers line, its contract, its tests/) is refused by the anchor's name, and nothing is written" $?
t12="$TMP/x/template-two"
rm -rf "$t12"
cp -a "$TEMPLATE" "$t12"
mkdir -p "$t12/src/zulu"
: >"$t12/src/zulu/__init__.py"
before="$(tree_sum "$t12")"
OUT="$(template_shape "$t12" 2>&1)"
rc_12=$?
OUT="$OUT"$'\n'"$(template_shape "$t12" module 2>&1)"
[ "$rc_12" -ne 0 ] && [ "$(grep -cF "template_shape: the anchor the one module under src/ is there 2 times, not once; nothing was written" <<<"$OUT")" = 2 ] \
  && [ "$(tree_sum "$t12")" = "$before" ]
check "12n the template with two modules still fails, shaping and choosing alike: the one module under src/ is there 2 times" $?
red="$(rt_results "" "$RT_THREE")"
OUT="red: $(tr '\n' ' ' <<<"${red:-none}")"
[ -z "$red" ]
check "12o init-repo.py exits 0 on the copy with two added modules, shaped, and every first-init check of 12b holds there" $?
odd=""
for what in lost two nosrc; do
  t12="$TMP/x/rt-successor-$what"
  rm -rf "$t12"
  cp -a "$RT_TWO" "$t12"
  own="$(cd "$t12/docs/adr" && ls "$NS2"-0001-*.md)"
  case "$what" in
    lost) rm "$t12/docs/adr/$own"; want="the anchor ADR-$NS2-0001's file, ADR-0001's successor, is there 0 times" ;;
    two) cp "$t12/docs/adr/$own" "$t12/docs/adr/$NS2-0001-other.md"; want="the anchor ADR-$NS2-0001's file, ADR-0001's successor, is there 2 times" ;;
    nosrc) mv "$t12/src/$MOD2" "$t12/src/${MOD2}_moved"; want="the anchor src/<module>/__init__.py of docs/adr/$own, ADR-0001's successor, is there 0 times" ;;
  esac
  before="$(tree_sum "$t12")"
  OUT="$(template_shape "$t12" 2>&1)"
  rc_12=$?
  OUT="$OUT"$'\n'"$(template_shape "$t12" module 2>&1)"
  { [ "$rc_12" -ne 0 ] && [ "$(grep -cF "template_shape: $want, not once; nothing was written" <<<"$OUT")" = 2 ] && [ "$(tree_sum "$t12")" = "$before" ]; } || odd="$odd $what"
done
OUT="${odd:+wrong:$odd; }$OUT"
[ -z "$odd" ]
check "12p a copy whose ADR-0001 successor is lost, has two files, or names no module under src/ fails closed, naming it, shaping and choosing alike, and nothing is written" $?
# 12q: a human may put the added module's contract first, straight under the Declared
# dependencies comment block with no blank line, above the copy's own module's.
t12="$TMP/x/rt-two-top"
rm -rf "$t12"
cp -a "$RT_TWO" "$t12"
OUT="$("$PYTHON3" -I - "$t12/tools/prism/importlinter.ini" "$MOD2" <<'PYEOF' 2>&1
import re, sys
path, own = sys.argv[1:3]
with open(path, encoding="utf-8") as handle:
    text = handle.read()
block = re.search(r"\n\n(# alpha [^\n]*\n\[importlinter:contract:alpha\]\n(?:[^\n\[][^\n]*\n)*)\Z", text)
if not block:
    sys.exit("no alpha contract at the end")
text, found = re.subn(rf"^(#\n)(# {re.escape(own)} \()", lambda m: m.group(1) + block.group(1) + "\n" + m.group(2), text[: block.start()] + "\n", count=1, flags=re.MULTILINE)
if found != 1:
    sys.exit(f"no '#' line straight above '# {own} (' in importlinter.ini")
with open(path, "w", encoding="utf-8") as handle:
    handle.write(text)
print("moved: alpha's contract under the comment block")
PYEOF
)"
rc_12=$?
above="$(grep -B1 '^# alpha ' "$t12/tools/prism/importlinter.ini" | head -1)"
OUT="$OUT"$'\n'"the line above alpha's contract: '$above'"$'\n'"$(template_shape "$t12" 2>&1)"
[ "$rc_12" -eq 0 ] && [ "$above" = "#" ] && has "by module:alpha names" && [ "$(tree_sum "$t12")" = "$(tree_sum "$RT_ONE")" ]
check "12q an added module's contract straight under the Declared dependencies comments, with no blank line before it, shapes byte for byte as the copy without it" $?
# 12r: a copy made before ADR-0046 numbers its own ADRs bare, on from the template's last,
# so no namespace sweep removes the added module's ADR: it goes with its module.
t12="$TMP/x/rt-two-bare"
rm -rf "$t12"
cp -a "$RT_TWO" "$t12"
OUT="$("$PYTHON3" -I - "$t12" "$NS2" <<'PYEOF' 2>&1
import os, re, sys
root, ns = sys.argv[1:3]
adr = f"{root}/docs/adr"
top = max(int(n[:4]) for n in os.listdir(adr) if re.fullmatch(r"[0-9]{4}-.*\.md", n))
bare = {f"{ns}-{i:04d}": f"{top + i:04d}" for i in (1, 2)}
for name in sorted(os.listdir(adr)):
    own = re.fullmatch(rf"({re.escape(ns)}-[0-9]{{4}})(-.*\.md)", name)
    if own:
        os.rename(f"{adr}/{name}", f"{adr}/{bare[own.group(1)]}{own.group(2)}")
paths = [f"{adr}/{n}" for n in os.listdir(adr)] + [f"{root}/tools/prism/importlinter.ini", f"{root}/tools/prism/project.toml"]
for top_dir in ("src", "tests"):
    for folder, _, names in os.walk(f"{root}/{top_dir}"):
        paths += [os.path.join(folder, n) for n in names if n.endswith((".py", ".md"))]
for p in paths:
    with open(p, encoding="utf-8") as handle:
        text = handle.read()
    new = re.sub(r'^adr_namespace = ".*"$', 'adr_namespace = ""', text, flags=re.MULTILINE)
    for old, number in bare.items():
        new = new.replace(old, number)
    if new != text:
        with open(p, "w", encoding="utf-8") as handle:
            handle.write(new)
print("bare: " + " ".join(f"{old}={number}" for old, number in bare.items()))
PYEOF
)"
rc_12=$?
listed="$(cd "$t12/docs/adr" && ls | grep -E -- '-(alpha|[a-z0-9-]+)-module\.md$' | tr '\n' ' ')"
OUT="$OUT"$'\n'"module ADRs: $listed"$'\n'"$(template_shape "$t12" 2>&1)"
[ "$rc_12" -eq 0 ] && [[ "$listed" =~ ^[0-9]{4}-[a-z0-9-]+-module\.md\ [0-9]{4}-alpha-module\.md\ $ ]] && has "by module:alpha names" \
  && [ "$(tree_sum "$t12")" = "$(tree_sum "$RT_ONE")" ]
check "12r a copy whose own ADRs are still bare NNNN, with an added module, shapes byte for byte as the copy without it: the module's NNNN-alpha-module.md and its Index row go too" $?
# 12s-12t: importlinter.ini as a human may lay it out. 12s: alpha's contract runs straight
# into zulu's comment with no blank line, its own comment is two lines, and a note sits
# between its keys; it shapes as the plain layout. 12t: a comment after its keys that
# opens no section, and its name on the second line of the paragraph above it, each fail
# closed: the bounds are not clear, so nothing is written.
ini_edit() { # ini_edit <tree> <python over t, the ini's text>: fails unless it changed the text
  "$PYTHON3" -I - "$1/tools/prism/importlinter.ini" "$2" <<'PYEOF'
import re, sys
path, body = sys.argv[1:3]
with open(path, encoding="utf-8") as handle:
    t = before = handle.read()
exec(body)
if t == before:
    sys.exit(f"ini_edit: no change from {body}")
with open(path, "w", encoding="utf-8") as handle:
    handle.write(t)
PYEOF
}
t12="$TMP/x/rt-three-abut"
rm -rf "$t12"
cp -a "$RT_THREE" "$t12"
OUT="$(ini_edit "$t12" 't = t.replace("    alpha\n\n# zulu (", "    alpha\n# zulu (", 1).replace("first-party module; nothing imports it.\n[importlinter:contract:alpha]", "first-party module;\n# nothing imports it.\n[importlinter:contract:alpha]", 1).replace("(none)\ntype = protected\nprotected_modules =\n    alpha", "(none)\n# A note between its keys.\ntype = protected\nprotected_modules =\n    alpha", 1)' 2>&1)"
rc_12=$?
layout="$(grep -c -e '^# nothing imports it\.$' -e '^# A note between its keys\.$' "$t12/tools/prism/importlinter.ini") $(grep -B1 '^# zulu (' "$t12/tools/prism/importlinter.ini" | head -1)"
OUT="$OUT"$'\n'"layout: $layout"$'\n'"$(template_shape "$t12" 2>&1)"
[ "$rc_12" -eq 0 ] && [ "$layout" = "2     alpha" ] && has "by module:alpha module:zulu names" && [ "$(tree_sum "$t12")" = "$(tree_sum "$RT_ONE")" ]
check "12s alpha's contract with a two-line comment, a note between its keys and zulu's comment straight after it shapes byte for byte as the copy without either" $?
odd=""
for want in 'stray|a comment after the keys of [importlinter:contract:alpha], opens no section; nothing was written' \
  'second|still name alpha with its three places gone: another module'"'"'s contract, or a comment not in the paragraph just above its own; nothing was written'; do
  what="${want%%|*}"
  t12="$TMP/x/rt-two-$what"
  rm -rf "$t12"
  cp -a "$RT_TWO" "$t12"
  case "$what" in
    stray) ini_edit "$t12" 't = t.rstrip("\n") + "\n# A comment that opens no section.\n"' >/dev/null 2>&1 || odd="$odd $what-setup" ;;
    second) ini_edit "$t12" 't = t.replace("\n# alpha (", "\n# A note first.\n# alpha (", 1)' >/dev/null 2>&1 || odd="$odd $what-setup" ;;
  esac
  before="$(tree_sum "$t12")"
  OUT="$(template_shape "$t12" 2>&1)"
  rc_12=$?
  { [ "$rc_12" -ne 0 ] && has "${want#*|}" && [ "$(tree_sum "$t12")" = "$before" ]; } || odd="$odd $what"
done
OUT="${odd:+wrong:$odd; }$OUT"
[ -z "$odd" ]
check "12t a comment after alpha's keys that opens no section, or alpha named on the second line of the paragraph above its contract, fails closed: nothing is written" $?
# 12u: project.toml's header allows key = 'value', so a copy that single-quotes its values
# chooses the same module and shapes as the same copy double-quoted, apart from the quotes
# of the lines shaping leaves alone.
t12="$TMP/x/rt-two-single"
rm -rf "$t12"
cp -a "$RT_TWO" "$t12"
sed -i -E "s/^([a-z_]+) = \"([^\"']*)\"\$/\\1 = '\\2'/" "$t12/tools/prism/project.toml"
toml_of() { "$PYTHON3" -I -c 'import json, sys, tomllib; print(json.dumps(tomllib.load(open(sys.argv[1], "rb")), sort_keys=True))' "$1/tools/prism/project.toml"; }
singles="$(grep -c "^[a-z_]* = '" "$t12/tools/prism/project.toml")"
OUT="single-quoted lines: $singles"$'\n'"$(template_shape "$t12" module 2>&1)"
choice="${OUT##*$'\n'}"
OUT="$OUT"$'\n'"$(template_shape "$t12" 2>&1)"
rc_12=$?
same_toml=no
[ "$(toml_of "$t12")" = "$(toml_of "$RT_ONE")" ] && same_toml=yes
cp "$RT_ONE/tools/prism/project.toml" "$t12/tools/prism/project.toml"
OUT="$OUT"$'\n'"same TOML: $same_toml"
[ "$singles" -ge 5 ] && [ "$choice" = "$MOD2" ] && [ "$rc_12" -eq 0 ] && has "by module:alpha names" && [ "$same_toml" = yes ] \
  && [ "$(tree_sum "$t12")" = "$(tree_sum "$RT_ONE")" ]
check "12u a copy whose project.toml single-quotes its values chooses its own module and shapes as the same copy double-quoted" $?
# 12v: M stays, so alpha cannot go while M imports it: declared in alpha's allowed_importers,
# or in M's own code or tests, which importlinter.ini does not see. Each fails closed by the
# line, and nothing is written.
odd=""
for want in "declared|importlinter.ini's [importlinter:contract:alpha] lets $MOD2, which stays, import alpha, so alpha cannot go; nothing was written" \
  "src|src/$MOD2/_uses_alpha.py line 2 imports alpha, and $MOD2 stays, so alpha cannot go; nothing was written" \
  "tests|tests/$MOD2/test_uses_alpha.py line 3 imports alpha, and $MOD2 stays, so alpha cannot go; nothing was written"; do
  what="${want%%|*}"
  t12="$TMP/x/rt-two-uses-$what"
  rm -rf "$t12"
  cp -a "$RT_TWO" "$t12"
  case "$what" in
    declared) ini_edit "$t12" "t = t.replace('    alpha\nallowed_importers =\n    alpha\n', '    alpha\nallowed_importers =\n    alpha\n    $MOD2\n', 1)" >/dev/null 2>&1 || odd="$odd $what-setup" ;;
    src) printf '"""Uses alpha."""\nfrom alpha import thing\n' >"$t12/src/$MOD2/_uses_alpha.py" ;;
    tests) printf '"""Uses alpha."""\n\nimport os, alpha\n' >"$t12/tests/$MOD2/test_uses_alpha.py" ;;
  esac
  before="$(tree_sum "$t12")"
  OUT="$(template_shape "$t12" 2>&1)"
  rc_12=$?
  { [ "$rc_12" -ne 0 ] && has "${want#*|}" && [ "$(tree_sum "$t12")" = "$before" ]; } || odd="$odd $what"
done
OUT="${odd:+wrong:$odd; }$OUT"
[ -z "$odd" ]
check "12v the copy's own module importing an added one, declared in importlinter.ini or in its code or tests, fails closed by the line: nothing is written" $?
# 12w: an ADR outside the copy's namespace that governs an added module, under a name not
# its <id>-<m>-module.md, would stay while the module goes, so shaping fails closed; one in
# the namespace goes with the sweep, as 12k's does.
odd=""
for want in "bare|docs/adr/0999-alpha-notes.md governs alpha, whose module goes, and is not its <id>-alpha-module.md; nothing was written" \
  "namespaced|"; do
  what="${want%%|*}"
  t12="$TMP/x/rt-two-governs-$what"
  rm -rf "$t12"
  cp -a "$RT_TWO" "$t12"
  case "$what" in
    bare) adr="0999" ;;
    namespaced) adr="$NS2-0009" ;;
  esac
  printf -- '---\nid: "%s"\ntitle: "alpha notes"\nstatus: proposed\ndate: 2026-11-27\ndeciders: ["Fixture"]\ngoverns: [alpha]\n---\n\n# ADR-%s: alpha notes\n' "$adr" "$adr" >"$t12/docs/adr/$adr-alpha-notes.md"
  sed -i "/^| \[$NS2-0002\](/a | [$adr]($adr-alpha-notes.md) | alpha notes | Proposed |" "$t12/docs/adr/README.md"
  before="$(tree_sum "$t12")"
  OUT="$(template_shape "$t12" 2>&1)"
  rc_12=$?
  if [ "$what" = bare ]; then
    { [ "$rc_12" -ne 0 ] && has "${want#*|}" && [ "$(tree_sum "$t12")" = "$before" ]; } || odd="$odd $what"
  else
    { [ "$rc_12" -eq 0 ] && [ "$(tree_sum "$t12")" = "$(tree_sum "$RT_ONE")" ]; } || odd="$odd $what"
  fi
done
OUT="${odd:+wrong:$odd; }$OUT"
[ -z "$odd" ]
check "12w an ADR outside the namespace that governs an added module fails closed, nothing written; one in the namespace goes with the sweep" $?
# 12x: the copy's own text (ADR-0049). A copy that names itself where init does not write
# its name, in a doc of its own, src/MODULES-README.md, README.md past its first line and
# its Module index bullet, shapes with each of those words "copy" and no other file changed;
# init's places keep the name: README.md's first line, pyproject.toml's name, --repo, the
# bullet's module and a src/<module>/ path. Its round trip is then green, and red (04s)
# with that left out.
t12="$TMP/x/rt-own-raw"
rm -rf "$t12"
cp -a "$RT_RAW" "$t12"
printf '# Notes\n\n%s keeps notes on `%s` here, as %s, in src/%s/__init__.py.\n' "$REPO2" "$MOD2" "$DIST2" "$MOD2" >"$t12/docs/own-notes.md"
printf '\nThe %s copy of `%s`.\n' "$REPO2" "$MOD2" >>"$t12/src/MODULES-README.md"
printf '\n%s names itself here too.\n' "$REPO2" >>"$t12/README.md"
sed -i "s/^- \`$MOD2\` — /- \`$MOD2\` — $REPO2's own: /" "$t12/AGENTS.md"
t="$TMP/x/rt-own"
rm -rf "$t"
cp -a "$t12" "$t"
OUT="$(template_shape "$t" 2>&1)"
rc_12=$?
odd=""
[ "$rc_12" -eq 0 ] && has "own:4" || odd="$odd summary"
[ "$(cat "$t/docs/own-notes.md")" = "$(printf '# Notes\n\ncopy keeps notes on `copy` here, as copy, in src/%s/__init__.py.' "$MOD2")" ] || odd="$odd doc"
[ "$(tail -1 "$t/src/MODULES-README.md")" = 'The copy copy of `copy`.' ] || odd="$odd modules-readme"
{ [ "$(head -1 "$t/README.md")" = "# $REPO2" ] && [ "$(tail -1 "$t/README.md")" = "copy names itself here too." ]; } || odd="$odd readme"
grep -qx "name = \"$DIST2\"" "$t/pyproject.toml" || odd="$odd pyproject"
{ [ "$(grep -c -- "--repo $REPO2" "$t/AGENTS.md")" = "$(grep -c -- "--repo $REPO2" "$t12/AGENTS.md")" ] && grep -q -- "--repo $REPO2" "$t/AGENTS.md"; } || odd="$odd repo"
grep -q "^- \`$MOD2\` — copy's own: " "$t/AGENTS.md" || odd="$odd bullet"
red="$(rt_results "" "$t12")"
[ -z "$red" ] || odd="$odd round-trip:$(tr '\n' ',' <<<"$red")"
red="$(rt_results own "$t12")"
grep -qx 04s <<<"$red" || odd="$odd control:$(tr '\n' ',' <<<"${red:-none}")"
OUT="${odd:+wrong:$odd; }$OUT"
[ -z "$odd" ]
check "12x a copy's own text naming it shapes to copy, init's places keep the name, and the round trip is green there, red (04s) without that" $?
# 12y: a copy whose own src/<M>/, tests/<M>/, importlinter.ini and non-TEXT_SUFFIXES files
# name its repo, dist, mixed-case/upper-case module and namespaced ADRs shapes cleanly so
# the round trip (04s/04t/04u) passes while keeping exact-case module renaming intact.
t12="$TMP/x/rt-own-code"
rm -rf "$t12"
cp -a "$RT_RAW" "$t12"
MOD2_UPPER="$(tr '[:lower:]' '[:upper:]' <<<"$MOD2")"
MOD2_TITLE="$(tr '[:lower:]' '[:upper:]' <<<"${MOD2:0:1}")${MOD2:1}"
cat >"$t12/src/$MOD2/named.py" <<EOF
"""$REPO2 helper for $DIST2 ($MOD2_TITLE, $MOD2_UPPER, ADR-$NS2-0002)."""
PACKAGE = "$MOD2"
EOF
cat >"$t12/tests/$MOD2/test_named.py" <<EOF
"""Tests for $REPO2 ($DIST2, $MOD2_TITLE, $MOD2_UPPER, ADR-$NS2-0002)."""
import $MOD2
EOF
cat >"$t12/tests/$MOD2/fixture.yaml" <<EOF
name: $MOD2
project: $REPO2
path: src/$MOD2/named.py
EOF
printf '\n# %s (%s, %s, ADR-%s-0002)\n' "$REPO2" "$DIST2" "$MOD2_UPPER" "$NS2" >>"$t12/tools/prism/importlinter.ini"
red="$(rt_results "" "$t12")"
OUT="red: $(tr '\n' ' ' <<<"${red:-none}")"
[ -z "$red" ]
check "12y a copy naming itself in src/<M>/, tests/<M>/, importlinter.ini and a yaml fixture passes the round trip (04s/04u)" $?
# 12z: same when lower(repo) == module (e.g. repo = Widgets, module = widgets).
W12="$TMP/fx/w12/Widgets"
rm -rf "$TMP/fx/w12"
mkdir -p "$TMP/fx/w12"
cp -a "$PRISTINE/." "$W12/"
answers "$W12" \
  'repo = "Widgets"' \
  'remote = "https://github.com/birch-fixture/Widgets"' \
  'visibility = "public"' \
  'developer_agent = "codex"' \
  'developer_model = "gpt-fixture"' \
  'developer_effort = "medium"' \
  'reviewer_agent = "codex"' \
  'roadmap = []' \
  'approval_key = ""' \
  'fetch_key = false' \
  'push_key = false' \
  "dev_host = \"$HOST2\"" \
  'confirmed = true'
run_init "$W12"
sed -i "s/^name = \"$OLD_DIST\"\$/name = \"widgets\"/" "$W12/uv.lock"
cat >"$W12/src/widgets/named.py" <<'EOF'
"""Widgets helper (WIDGETS, ADR-widgets-0002)."""
PACKAGE = "widgets"
EOF
cat >"$W12/tests/widgets/fixture.yaml" <<'EOF'
name: widgets
project: Widgets
path: src/widgets/named.py
EOF
g "$W12" add -A
g "$W12" commit -q -m "Start Widgets"
W12_RAW="$TMP/x/w12-raw"
rm -rf "$W12_RAW"
mkdir -p "$W12_RAW"
template_of "$W12" "$W12_RAW"
W12_T="$TMP/x/w12-shaped"
rm -rf "$W12_T"
cp -a "$W12_RAW" "$W12_T"
OUT="$(template_shape "$W12_T" 2>&1)"
rc_shape=$?
W12_FX="$TMP/fx/w12-rt/$REPO1"
rm -rf "$TMP/fx/w12-rt"
mkdir -p "$W12_FX"
cp -a "$W12_T/." "$W12_FX/"
"$GIT" -C "$W12_FX" init -q -b master
g "$W12_FX" add -A
g "$W12_FX" commit -q -m "Initial commit"
mkdir -p "$W12_FX/.prism"
answers "$W12_FX" "${A1[@]}"
run_init "$W12_FX"
rc_init=$RC
sed -i 's/^name = "widgets"$/name = "'"$DIST1"'"/' "$W12_FX/uv.lock"
W12_STRUCT="$(bash "$W12_FX/tools/prism/check-structure.sh" "$W12_FX" 2>&1)"
rc_struct=$?
OUT="shape=$rc_shape init=$rc_init struct=$rc_struct"$'\n'"$W12_STRUCT"
[ "$rc_shape" -eq 0 ] && [ "$rc_init" -eq 0 ] && [ "$rc_struct" -eq 0 ] \
  && grep -qx 'structure: OK - all structure checks passed (1 module(s))' <<<"$W12_STRUCT" \
  && grep -qF "PACKAGE = \"$MOD1\"" "$W12_FX/src/$MOD1/named.py" \
  && grep -qF "path: src/$MOD1/named.py" "$W12_FX/tests/$MOD1/fixture.yaml"
check "12z when lower(repo) == module, self-names in src/<M>/ and non-TEXT_SUFFIXES tests/<M>/ shape cleanly and keep exact-case module renaming" $?
group_end 12

# --- 13 the declared migration of a copy made before ADR-0046 ----------------------------
# A copy made from the template as it stood at ADR-0035, the shape of a real one: it
# numbered its own ADRs on from there, 0036 (accepted, superseding 0001, linking 0037) and 0037
# (citing 0036). The template's own ADRs from 0036 on sit on the fixture's branch
# `template`, what a copy fetches as the template, and a copy that pulled this change has
# merged them: then the template's 0036 and 0037 share a number with the copy's, and its
# 0038 on are numbered past --first, yet all stay. The template's ADR-0011 and ADR-0013
# cite ForgeKit's ADR-0036, and its later ADRs its own ADR-0036; migrate-adrs must leave
# every one of them byte for byte as it is.
old_way() { # old_way <name> [merged [supersedes]]: that copy, committed, in a folder named for REPO2; prints its path
  local fx a n
  fx="$(fixture "$1" "$REPO2")"
  for a in "$fx"/docs/adr/[0-9][0-9][0-9][0-9]-*.md; do
    n="$(basename "$a" | cut -c1-4)"
    [ "$((10#$n))" -ge 36 ] || continue
    rm "$a"
    sed -i "/^| \[$n\](/d" "$fx/docs/adr/README.md"
  done
  g "$fx" add -A
  g "$fx" commit -q -m "The template at ADR-0035"
  g "$fx" checkout -q -b template
  cp "$PRISTINE/docs/adr/README.md" "$fx/docs/adr/README.md"
  for a in "$PRISTINE"/docs/adr/[0-9][0-9][0-9][0-9]-*.md; do
    n="$(basename "$a" | cut -c1-4)"
    [ "$((10#$n))" -ge 36 ] && cp "$a" "$fx/docs/adr/"
  done
  # supersedes: a template ADR that names the template's own 0036, as the copy's own run does
  [ "${3:-}" = supersedes ] && sed -i '/^governs:/a supersedes: ["0036"]' "$fx"/docs/adr/0038-*.md
  g "$fx" add -A
  g "$fx" commit -q -m "The template at its last ADR"
  g "$fx" checkout -q master
  sed -i "s/^repo = \".*\"\$/repo = \"$REPO2\"/; /^adr_namespace = /d; /^adr_migrated = /d" "$fx/tools/prism/project.toml"
  a="$(ls "$fx"/docs/adr/0001-*.md)"
  sed -i 's/^status: accepted$/status: superseded\nsuperseded_by: "0036"/; s/^- \*\*Status:\*\* Accepted$/- **Status:** Superseded by ADR-0036/' "$a"
  sed -i 's/^\(| \[0001\]([^)]*) | [^|]* | \)Accepted |$/\1Superseded by ADR-0036 |/' "$fx/docs/adr/README.md"
  printf -- '---\nid: "0036"\ntitle: "Own module"\nstatus: accepted\nsupersedes: ["0001"]\ndate: 2026-11-26\ndeciders: ["Fixture"]\ngoverns: [all]\n---\n\n# ADR-0036: Own module\n\n- **Status:** Accepted\n- **Date:** 2026-11-26\n- **Deciders:** Fixture\n\n## Context\n\nThe first of its own, before [ADR-0037](0037-own-next.md).\n' >"$fx/docs/adr/0036-own-module.md"
  printf -- '---\nid: "0037"\ntitle: "Own next"\nstatus: proposed\ndate: 2026-11-26\ndeciders: ["Fixture"]\ngoverns: [all]\n---\n\n# ADR-0037: Own next\n\n- **Status:** Proposed\n- **Date:** 2026-11-26\n- **Deciders:** Fixture\n\n## Context\n\nIt builds on ADR-0036.\nForgeKit'"'"'s ADR-0036 is another project'"'"'s.\n' >"$fx/docs/adr/0037-own-next.md"
  printf '| [0036](0036-own-module.md) | Own module | Accepted |\n| [0037](0037-own-next.md) | Own next | Proposed |\n' >>"$fx/docs/adr/README.md"
  g "$fx" add -A
  g "$fx" commit -q -m "A copy made before ADR-0046"
  if [ "${2:-}" = merged ]; then
    # Only the Index conflicts: the template's rows, ADR-0001's as the copy has it, then
    # the copy's own. A merge that commits itself runs no pre-commit hook, so a real
    # copy can hold this state.
    g "$fx" merge -q --no-edit template >/dev/null 2>&1 || true
    { g "$fx" show template:docs/adr/README.md \
        | sed 's/^\(| \[0001\]([^)]*) | [^|]* | \)Accepted |$/\1Superseded by ADR-0036 |/'
      printf '| [0036](0036-own-module.md) | Own module | Accepted |\n| [0037](0037-own-next.md) | Own next | Proposed |\n'
    } >"$fx/docs/adr/README.md.merged"
    mv "$fx/docs/adr/README.md.merged" "$fx/docs/adr/README.md"
    g "$fx" add -A
    g "$fx" commit -q --no-edit
  fi
  printf '%s' "$fx"
}
migrate() { # migrate <fixture> <args>...: init-repo.py migrate-adrs there, as the human runs it; sets OUT and RC
  local fx="$1"
  shift
  OUT="$(cd "$fx" && env -i PATH="$FPATH" HOME="$FHOME" LC_ALL=C "$PYTHON3" -I -B tools/prism/init-repo.py migrate-adrs . "$@" 2>&1)"
  RC=$?
}
rs_check() { # rs_check <fixture> [history <before> <after>]: the copy's readme-sections check; sets OUT and RC
  local fx="$1"
  shift
  OUT="$(cd "$fx" && venv_py tools/prism/readme-sections-check.py "$@" 2>&1)"
  RC=$?
}
# The template's own ADRs from 0036 on, as the fixture's branch template holds them.
TPL13="$(cd "$PRISTINE/docs/adr" && ls [0-9][0-9][0-9][0-9]-*.md | awk '$0 >= "0036"')"
TOP13="$(tail -1 <<<"$TPL13" | cut -c1-4)"
T36="$(head -1 <<<"$TPL13")"
OW="$(old_way thirteen merged)"
B13="$(g "$OW" rev-parse HEAD)"
A11="$(cd "$OW" && ls docs/adr/0011-*.md)"
A13="$(cd "$OW" && ls docs/adr/0013-*.md)"
SAMPLE13="$(cd "$OW" && ls docs/adr/0001-*.md)"
pairs="0036:$NS2-0001 0037:$NS2-0002"
cited="$(cd "$OW" && grep -l 'ADR-0036' docs/adr/[0-9][0-9][0-9][0-9]-*.md | grep -v own- | wc -l)"
migrate "$OW" --template template --first 0036
MIG13="$OUT"
want="$(printf '%s\n' " D docs/adr/0036-own-module.md" " D docs/adr/0037-own-next.md" " M $SAMPLE13" " M docs/adr/README.md" \
  " M tools/prism/project.toml" "?? docs/adr/$NS2-0001-own-module.md" "?? docs/adr/$NS2-0002-own-next.md" | LC_ALL=C sort)"
st="$(g "$OW" status --porcelain --untracked-files=all | LC_ALL=C sort)"
OUT="$OUT"$'\n'"$st"
[ "$RC" -eq 0 ] && has "init: OK - 2 ADR(s) moved into the namespace $NS2 ($pairs)" && [ "$st" = "$want" ] \
  && has "init: kept $(wc -l <<<"$TPL13") template ADR(s) numbered from 0036 on, as " && [ -f "$OW/docs/adr/$T36" ] \
  && [ "$cited" -ge 3 ] && grep -qF 'ADR-0036' "$OW/$A11" && grep -qF 'ADR-0036' "$OW/$A13" && g "$OW" diff --quiet -- "$A11" "$A13"
check "13a in a copy that merged the template's ADRs, migrate-adrs moves only its own 0036 and 0037; the template's $T36 to $TOP13, and every ADR citing ADR-0036, ForgeKit's or the template's, stay byte for byte" $?
rs_check "$OW"
rc_13="$RC"
g "$OW" add -A
rs_check "$OW"
[ "$rc_13" -eq 0 ] && [ "$RC" -eq 0 ] && has "readme-sections: OK" && has "ADR(s) 0001-$TOP13, $NS2-0001-0002"
check "13b the copy's readme-sections check passes the migration, unstaged and staged" $?
M1="$OW/docs/adr/$NS2-0001-own-module.md"
M2="$OW/docs/adr/$NS2-0002-own-next.md"
P13="$OW/tools/prism/project.toml"
OUT="$(head -12 "$M1"; tail -1 "$M1"; tail -1 "$M2"; grep -E '^(superseded_by|- \*\*Status)' "$OW/$SAMPLE13"; grep -E "^\| \[(0001|$NS2)" "$OW/docs/adr/README.md"; grep '^adr_' "$P13")"
grep -qxF "id: \"$NS2-0001\"" "$M1" && grep -qxF "# ADR-$NS2-0001: Own module" "$M1" && grep -qxF 'supersedes: ["0001"]' "$M1" \
  && grep -qxF "The first of its own, before [ADR-$NS2-0002]($NS2-0002-own-next.md)." "$M1" \
  && grep -qxF "id: \"$NS2-0002\"" "$M2" && grep -qxF "It builds on ADR-$NS2-0001." "$M2" \
  && grep -qxF "superseded_by: \"$NS2-0001\"" "$OW/$SAMPLE13" && grep -qxF -- "- **Status:** Superseded by ADR-$NS2-0001" "$OW/$SAMPLE13" \
  && grep -qE "^\| \[0001\]\([^)]*\) \| [^|]* \| Superseded by ADR-$NS2-0001 \|$" "$OW/docs/adr/README.md" \
  && grep -qxF "| [$NS2-0001]($NS2-0001-own-module.md) | Own module | Accepted |" "$OW/docs/adr/README.md" \
  && grep -qxF "| [$NS2-0002]($NS2-0002-own-next.md) | Own next | Proposed |" "$OW/docs/adr/README.md" \
  && grep -qE "^\| \[0036\]\($T36\) \| " "$OW/docs/adr/README.md" \
  && [ "$(grep -c '^adr_namespace = ' "$P13")" = 1 ] && grep -qxF "adr_namespace = \"$NS2\"" "$P13" \
  && [ "$(grep -c '^adr_migrated = ' "$P13")" = 1 ] && grep -qxF "adr_migrated = \"$pairs\"" "$P13"
check "13c the moved ADRs' ids, headings, link and citation, ADR-0001's superseded_by and Status line, the Index with the template's own 0036 row kept, and both keys added once" $?
g "$OW" commit -q -m "Move this copy's own ADRs into its namespace"
rs_check "$OW" history "$B13" "$(g "$OW" rev-parse HEAD)"
[ "$RC" -eq 0 ] && has "readme-sections: OK - history" && has ": 1 commit(s)"
check "13d the CI check passes the migration's commit" $?
l_own="$(grep -n -m1 "^It builds on ADR-$NS2-0001\.\$" "$M2" | cut -d: -f1)"
l_fk="$(grep -n -m1 "^ForgeKit's ADR-0036 is another project's\.\$" "$M2" | cut -d: -f1)"
OUT="$MIG13"
[ -n "$l_own" ] && [ -n "$l_fk" ] \
  && has "init: citation: renumbered ADR-0036 on docs/adr/$NS2-0002-own-next.md:$l_own, as this copy's own" \
  && has "init: citation: kept ADR-0036 on docs/adr/$NS2-0002-own-next.md:$l_fk, as another's: ForgeKit's ADR-0036" \
  && has "init: check each citation above"
check "13j in a moved ADR, a citation of ForgeKit's ADR-0036 is kept and one of the copy's own renumbered, each named for the human, and the gate took both (13b, 13d)" $?
before="$(fx_state "$OW")"
migrate "$OW" --template template --first 0036
[ "$RC" -eq 1 ] && has "adr_migrated is set in tools/prism/project.toml already: the migration runs once" && has "Nothing was written" \
  && [ "$(fx_state "$OW")" = "$before" ]
check "13e a second migrate-adrs refuses and writes nothing" $?
OW2="$(old_way thirteen-b merged)"
l11="$(grep -n -m1 'ADR-0036' "$OW2/$A11" | cut -d: -f1)"
migrate "$OW2" --template template --first 0036
rc_13="$RC"
sed -i "${l11}s/ADR-0036/ADR-$NS2-0001/" "$OW2/$A11"
rs_check "$OW2"
[ "$rc_13" -eq 0 ] && [ -n "$l11" ] && [ "$RC" -ne 0 ] \
  && has "$A11:$l11: ADR-0011 differs on line $l11 from what the declared migration leaves there (rule H1, ADR-0046)"
check "13f a migration that also rewrites ADR-0011's citation of ForgeKit's ADR-0036 is refused, naming the line" $?
odd=""
T13="$(fixture thirteen-t "$REPO2")"
before="$(fx_state "$T13")"
migrate "$T13" --template HEAD --first 0036
{ [ "$RC" -eq 1 ] && has "only a copy migrates" && [ "$(fx_state "$T13")" = "$before" ]; } || odd="$odd template"
OW3="$(old_way thirteen-c merged)"
before="$(fx_state "$OW3")"
migrate "$OW3" --template template --first $'0036\n'
{ [ "$RC" -eq 2 ] && has "usage: init-repo.py migrate-adrs ROOT --template REV --first NNNN"; } || odd="$odd newline"
migrate "$OW3" --template template --first "$(printf '\xd9\xa0\xd9\xa0\xd9\xa3\xd9\xa6')"
{ [ "$RC" -eq 2 ] && has "usage: init-repo.py migrate-adrs"; } || odd="$odd digits"
migrate "$OW3" --first 0036
{ [ "$RC" -eq 2 ] && has "usage: init-repo.py migrate-adrs ROOT --template REV"; } || odd="$odd no-template"
migrate "$OW3" --template template --first 0036 --namespace $'xy\n'
{ [ "$RC" -eq 1 ] && has "no usable ADR namespace"; } || odd="$odd namespace"
migrate "$OW3" --template -x --first 0036
{ [ "$RC" -eq 1 ] && has "--template '-x' is not a revision"; } || odd="$odd dash"
migrate "$OW3" --template no-such-branch --first 0036
{ [ "$RC" -eq 1 ] && has "--template no-such-branch is no commit here"; } || odd="$odd missing"
migrate "$OW3" --template HEAD --first 0036
{ [ "$RC" -eq 1 ] && has "--template HEAD is not a template"; } || odd="$odd self"
migrate "$OW3" --template template --first 0037
{ [ "$RC" -eq 1 ] && has "the first ADR the template at template does not have is 0036-own-module.md, not ADR-0037"; } || odd="$odd first"
[ "$(fx_state "$OW3")" = "$before" ] || odd="$odd written"
printf '\nAn uncommitted line.\n' >>"$OW3/docs/adr/0037-own-next.md"
before="$(fx_state "$OW3")"
migrate "$OW3" --template template --first 0036
{ [ "$RC" -eq 1 ] && has "has uncommitted changes" && [ "$(fx_state "$OW3")" = "$before" ]; } || odd="$odd dirty"
OUT="refused wrongly:${odd:- none}"
[ -z "$odd" ]
check "13g it refuses the template, no --template, a --template that is no revision, no commit, or not a template, a dirty docs/adr/, a --first with a trailing newline or other digits or past the copy's first, and a bad --namespace, writing nothing" $?
OW4="$(old_way thirteen-d)"
migrate "$OW4" --template template --first 0036
st="$(g "$OW4" status --porcelain --untracked-files=all | LC_ALL=C sort)"
rc_13="$RC"
OUT="$OUT"$'\n'"$st"
rs_check "$OW4"
[ "$rc_13" -eq 0 ] && [ "$st" = "$want" ] && [ ! -e "$OW4/docs/adr/$T36" ] && has "readme-sections: OK" && has "ADR(s) 0001-0035, $NS2-0001-0002"
check "13h a copy that only fetched the template, as branch template, migrates the same two ADRs" $?
OW5="$(old_way thirteen-e merged supersedes)"
before="$(fx_state "$OW5")"
migrate "$OW5" --template template --first 0036
[ "$RC" -eq 1 ] && has "docs/adr/0038-" && has "is the template's, byte for byte as a commit of the template up to template has it" \
  && has "Nothing was written" && [ "$(fx_state "$OW5")" = "$before" ]
check "13i a template ADR the copy never edited that names the template's own 0036 would be rewritten, so it refuses and writes nothing" $?
# The template edits that 0038 after the copy merged it: the copy's file is then an
# older template version, still never edited by the copy, so the refusal must hold.
OW6="$(old_way thirteen-f merged supersedes)"
a38="$(cd "$OW6" && ls docs/adr/0038-*.md)"
g "$OW6" checkout -q template
sed -i '/^governs:/a notes: "A later template edit."' "$OW6/$a38"
g "$OW6" commit -q -am "The template edits its 0038 later"
g "$OW6" checkout -q master
before="$(fx_state "$OW6")"
migrate "$OW6" --template template --first 0036
[ "$RC" -eq 1 ] && has "$a38 is the template's, byte for byte as a commit of the template up to template has it" \
  && has "Nothing was written" && [ "$(fx_state "$OW6")" = "$before" ]
check "13k with --template newer than the template commit the copy merged, an older template version of an ADR is still the template's, so it refuses and writes nothing" $?
OW7="$(old_way thirteen-g)"
printf '\xff\n' >>"$OW7/docs/adr/README.md"
g "$OW7" commit -q -am "An Index that is not UTF-8"
before="$(fx_state "$OW7")"
migrate "$OW7" --template template --first 0036
[ "$RC" -eq 1 ] && has "cannot read docs/adr/README.md" && has "Nothing was written" && [ "$(fx_state "$OW7")" = "$before" ]
check "13l an Index it cannot read refuses before the first write: no ADR is moved and the tree is as it was" $?
OW8="$(old_way thirteen-h)"
printf 'unrelated\n' >"$OW8/notes.txt"
before="$(fx_state "$OW8")"
migrate "$OW8" --template template --first 0036
[ "$RC" -eq 1 ] && has "the worktree has uncommitted changes" && [ "$(fx_state "$OW8")" = "$before" ]
check "13m an untracked file outside docs/adr/ refuses, so the migration's commit holds the migration alone" $?
rm "$OW8/notes.txt"
NAMESPACE13="$(join fixture legacy)"
"$PYTHON3" -I - "$OW8/tools/prism/project.toml" "$NAMESPACE13" <<'PYEOF'
from pathlib import Path
import json, re, sys, tomllib
path, namespace = Path(sys.argv[1]), sys.argv[2]
text = path.read_text()
names = " ".join(dict.fromkeys([*tomllib.loads(text)["inherited_names"].split(), namespace]))
text, count = re.subn(r'^inherited_names = .*$', lambda _: "inherited_names = " + json.dumps(names), text, flags=re.MULTILINE)
if count != 1:
    raise SystemExit("fixture identity has no unique inherited_names anchor")
path.write_text(text)
PYEOF
g "$OW8" add tools/prism/project.toml
g "$OW8" commit -q -m "An inherited fixture namespace"
before="$(fx_state "$OW8")"
migrate "$OW8" --template template --first 0036 --namespace "$NAMESPACE13"
[ "$RC" -eq 1 ] && has "the ADR namespace '$NAMESPACE13' holds the inherited name '$NAMESPACE13'" && [ "$(fx_state "$OW8")" = "$before" ]
check "13n a --namespace that holds an inherited name refuses, so rule 9 keeps finding stale references" $?
OW9="$(old_way thirteen-i)"
printf 'raise ValueError("a broken gate")\n' >"$OW9/tools/prism/readme-sections-check.py"
g "$OW9" commit -q -am "A gate that fails to load"
migrate "$OW9" --template template --first 0036
[ "$RC" -eq 1 ] && has "cannot load tools/prism/readme-sections-check.py: a broken gate" && ! has "Traceback"
check "13o a gate file that raises on load is a FAIL line, not a traceback" $?
OW10="$(old_way thirteen-j)"
printf "This copy's ADR-0036 is its module.\n%s's ADR-0036 is its own too.\n" "$REPO2" >>"$OW10/docs/adr/0037-own-next.md"
g "$OW10" commit -q -am "Citations by this copy's own possessives"
migrate "$OW10" --template template --first 0036
M10="$OW10/docs/adr/$NS2-0002-own-next.md"
rc_13="$RC"
g "$OW10" add -A
rs_check "$OW10"
[ "$rc_13" -eq 0 ] && [ "$RC" -eq 0 ] && grep -qxF "This copy's ADR-$NS2-0001 is its module." "$M10" \
  && grep -qxF "$REPO2's ADR-$NS2-0001 is its own too." "$M10" && grep -qxF "ForgeKit's ADR-0036 is another project's." "$M10"
check "13p a citation after this copy's own possessive, \"this copy's\" or its repo name, is renumbered; ForgeKit's stays" $?
# In the merge that brings the template's new gate to a copy made the old way (ADR-0047):
# the template's commit is MERGE_HEAD, the merge is resolved and staged, and the
# migration's changes are then all that is unstaged.
in_merge() { # in_merge <name>: an old-way copy in its merge of branch template, the Index resolved and staged; prints its path
  local fx
  fx="$(old_way "$1")"
  g "$fx" merge -q --no-commit template >/dev/null 2>&1 || true
  { g "$fx" show template:docs/adr/README.md \
      | sed 's/^\(| \[0001\]([^)]*) | [^|]* | \)Accepted |$/\1Superseded by ADR-0036 |/'
    printf '| [0036](0036-own-module.md) | Own module | Accepted |\n| [0037](0037-own-next.md) | Own next | Proposed |\n'
  } >"$fx/docs/adr/README.md.merged"
  mv "$fx/docs/adr/README.md.merged" "$fx/docs/adr/README.md"
  g "$fx" add -A
  printf '%s' "$fx"
}
OWq="$(in_merge thirteen-mq)"
migrate "$OWq" --template MERGE_HEAD --first 0036
st="$(g "$OWq" status --porcelain --untracked-files=all)"
OUT="$OUT"$'\n'"$st"
[ "$RC" -eq 0 ] && has "init: OK - 2 ADR(s) moved into the namespace $NS2 ($pairs). Complete the merge with them" \
  && has "init: kept $(wc -l <<<"$TPL13") template ADR(s) numbered from 0036 on, as " \
  && [ -f "$OWq/.git/MERGE_HEAD" ] && [ -f "$OWq/docs/adr/$T36" ] && [ -f "$OWq/docs/adr/$NS2-0001-own-module.md" ] \
  && [ ! -e "$OWq/docs/adr/0036-own-module.md" ] && grep -qxF "adr_migrated = \"$pairs\"" "$OWq/tools/prism/project.toml"
check "13q in the merge of the template a copy made the old way takes, migrate-adrs --template MERGE_HEAD moves only its own 0036 and 0037, keeps the template's, and leaves the merge in progress" $?
OWr="$(old_way thirteen-mr)"
g "$OWr" merge -q --no-commit template >/dev/null 2>&1 || true
before="$(fx_state "$OWr")"
migrate "$OWr" --template MERGE_HEAD --first 0036
[ -n "$(g "$OWr" ls-files -u)" ] && [ "$RC" -eq 1 ] && has "the merge has unmerged entries: resolve and stage every conflict first" \
  && has "Nothing was written" && [ "$(fx_state "$OWr")" = "$before" ]
check "13r in a merge with unmerged entries it refuses and writes nothing" $?
OWs="$(in_merge thirteen-ms)"
printf '\nAn unstaged line.\n' >>"$OWs/docs/adr/0037-own-next.md"
before="$(fx_state "$OWs")"
migrate "$OWs" --template MERGE_HEAD --first 0036
[ "$RC" -eq 1 ] && has "the worktree differs from the index: git add the merge's resolution first" \
  && has "Nothing was written" && [ "$(fx_state "$OWs")" = "$before" ]
check "13s in a merge whose worktree differs from the index it refuses and writes nothing" $?
OWt="$(in_merge thirteen-mt)"
before="$(fx_state "$OWt")"
migrate "$OWt" --template template --first 0036
odd=""
{ [ "$RC" -eq 1 ] && has "a merge is in progress: run the migration in it with --template MERGE_HEAD" && [ "$(fx_state "$OWt")" = "$before" ]; } || odd="$odd other-template"
OWt2="$(old_way thirteen-mu)"
before="$(fx_state "$OWt2")"
migrate "$OWt2" --template MERGE_HEAD --first 0036
{ [ "$RC" -eq 1 ] && has "no merge is in progress" && [ "$(fx_state "$OWt2")" = "$before" ]; } || odd="$odd no-merge"
OUT="refused wrongly:${odd:- none}"
[ -z "$odd" ]
check "13t in a merge it refuses a --template other than MERGE_HEAD, and outside one it refuses --template MERGE_HEAD, writing nothing" $?
# 13u: the shape of a real copy (ADR-0048). A copy whose declared migration moved its module ADR,
# a module it added (12k's alpha) and another ADR of its own into its namespace, so
# adr_migrated names all three, and whose importlinter.ini still cites its module ADR by
# the bare number the migration left there. Shaped, it gives the first init's results.
RT_MIG="$TMP/x/rt-migrated-raw"
rm -rf "$RT_MIG"
cp -a "$RT_TWO" "$RT_MIG"
printf -- '---\nid: "%s"\ntitle: "Own next"\nstatus: proposed\ndate: 2026-11-27\ndeciders: ["Fixture"]\ngoverns: [all]\n---\n\n# ADR-%s: Own next\n' \
  "$NS2-0003" "$NS2-0003" >"$RT_MIG/docs/adr/$NS2-0003-own-next.md"
sed -i "s/^\(| \[$NS2-0002\](.*\)\$/\1\n| [$NS2-0003]($NS2-0003-own-next.md) | Own next | Proposed |/" "$RT_MIG/docs/adr/README.md"
sed -i "s/^adr_migrated = \"\"\$/adr_migrated = \"0036:$NS2-0001 0037:$NS2-0002 0038:$NS2-0003\"/" "$RT_MIG/tools/prism/project.toml"
sed -i "s/^# $MOD2 (ADR-$NS2-0001): /# $MOD2 (ADR-0036): /" "$RT_MIG/tools/prism/importlinter.ini"
red="$(rt_results "" "$RT_MIG")"
OUT="red: $(tr '\n' ' ' <<<"${red:-none}")"$'\n'"$(grep -E '^adr_migrated = |^# '"$MOD2"' \(ADR-' "$RT_MIG/tools/prism/project.toml" "$RT_MIG/tools/prism/importlinter.ini")"
[ "$(grep -cxF "adr_migrated = \"0036:$NS2-0001 0037:$NS2-0002 0038:$NS2-0003\"" "$RT_MIG/tools/prism/project.toml")" = 1 ] \
  && [ "$(grep -cF "| [$NS2-0003]($NS2-0003-own-next.md) |" "$RT_MIG/docs/adr/README.md")" = 1 ] \
  && [ "$(grep -c "^# $MOD2 (ADR-0036): " "$RT_MIG/tools/prism/importlinter.ini")" = 1 ] && [ -z "$red" ]
check "13u a copy with a declared migration and a module it added, a real copy's shape, shaped, gives the first init's results (12b's checks)" $?
group_end 13

# --- 15 default-answers copy proof across copy-sensitive self-tests (ROADMAP 1.01) ---
# Build one real committed copy using init-repo.py's actual default answers (local mode,
# no origin, no ROADMAP, [developer] and [judge] defaulting to the template's developer),
# apply the documented downstream edits (raised guard.toml caps, named store in AGENTS.md
# ritual 2, copy self-names in src/<M>/, tests/<M>/, yaml and importlinter.ini), and run
# the copy-sensitive self-tests directly inside that copy.
CP15="$TMP/fx/default-copy/$REPO1"
H15="$TMP/home15"
T15="$TMP/t15"
rm -rf "$TMP/fx/default-copy" "$H15" "$T15"
mkdir -p "$TMP/fx/default-copy" "$T15"
stub_home "$H15" claude codex
stub_agent "$H15/.local/bin/agy"
cp "$FHOME/.gitconfig" "$H15/.gitconfig"
cp -a "$PRISTINE/." "$CP15/"
mkdir -p "$CP15/.prism"
"$PYTHON3" -I - "$TEMPLATE/tools/prism/agents.toml" "$CP15/.prism/init-answers.toml" "$REPO1" "$HOST1" <<'PYEOF'
import sys, tomllib
t = tomllib.load(open(sys.argv[1], "rb"))
d = t["developer"]
r = t["reviewer"]
lines = [
    f'repo = "{sys.argv[3]}"',
    f'developer_agent = "{d["agent"]}"',
    f'developer_model = "{d["model"]}"',
    f'developer_effort = "{d["effort"]}"',
    f'reviewer_agent = "{r["agent"]}"',
    f'dev_host = "{sys.argv[4]}"',
    "confirmed = true",
]
open(sys.argv[2], "w", encoding="utf-8").write("\n".join(lines) + "\n")
PYEOF
run_in "$CP15" "$H15"
rc15_init=$RC
sed -i "s/^name = \"$OLD_DIST\"\$/name = \"$DIST1\"/" "$CP15/uv.lock"
"$PYTHON3" -I - "$CP15/tools/prism/guard.toml" <<'PYEOF'
import re, sys
p = sys.argv[1]
t = open(p, encoding="utf-8").read()
t = re.sub(r"^spawns = 40$", "spawns = 80", t, count=1, flags=re.MULTILINE)
t = re.sub(r"^wall_hours = 12\.0$", "wall_hours = 24.0", t, count=1, flags=re.MULTILINE)
t = re.sub(r"^files = 40$", "files = 80", t, count=1, flags=re.MULTILINE)
open(p, "w", encoding="utf-8").write(t)
PYEOF
sed -i 's/The base repo reports: "N\/A because the base repo writes to no store:.*"/This copy writes to SQLite (`sqlite3 app.db "SELECT * FROM items"`). Report "N\/A because ..." when a change writes nothing./' "$CP15/AGENTS.md"
MOD1_UPPER="$(tr '[:lower:]' '[:upper:]' <<<"$MOD1")"
MOD1_TITLE="$(tr '[:lower:]' '[:upper:]' <<<"${MOD1:0:1}")${MOD1:1}"
cat >"$CP15/src/$MOD1/named.py" <<EOF
"""$MOD1_TITLE helper ($MOD1_UPPER, ADR-$NS1-0002)."""
PACKAGE = "$MOD1"
EOF
cat >"$CP15/tests/$MOD1/test_named.py" <<EOF
"""Tests for $MOD1_TITLE ($MOD1_UPPER, ADR-$NS1-0002)."""
import $MOD1
EOF
cat >"$CP15/tests/$MOD1/fixture.yaml" <<EOF
name: $MOD1
title: $MOD1_TITLE
path: src/$MOD1/named.py
EOF
printf '\n# %s (%s, ADR-%s-0002)\n' "$MOD1_TITLE" "$MOD1_UPPER" "$NS1" >>"$CP15/tools/prism/importlinter.ini"
g "$CP15" add -A
g "$CP15" commit -q -m "Default-answers copy with downstream edits"
CP15_RAW="$TMP/x/cp15-raw"
CP15_SHAPED="$TMP/x/cp15-shaped"
CP15_RT="$TMP/fx/cp15-rt/$REPO2"
rm -rf "$CP15_RAW" "$CP15_SHAPED" "$TMP/fx/cp15-rt"
mkdir -p "$CP15_RAW" "$CP15_RT"
template_of "$CP15" "$CP15_RAW"
ln -s "$ROOT/.venv" "$CP15/.venv"
CP15_PATH="$(dirname "$MDL"):$(dirname "$NODE"):/usr/local/bin:/usr/bin:/bin"
CP15_HOME="${HOME:-$FHOME}"
OUT="$(cd "$CP15" && env -i PATH="$CP15_PATH" HOME="$CP15_HOME" TMPDIR="$T15" LANG=C.UTF-8 bash tools/prism/structure-gate-test.sh --group real 2>&1)"
rc15a=$?
[ "$rc15_init" -eq 0 ] && [ "$rc15a" -eq 0 ] && grep -qE '^structure-gate-test: GROUP real - [0-9]+/[0-9]+ cases passed$' <<<"$OUT"
check "15a default-answers local copy passes structure-gate-test.sh --group real (126, 127, 127a)" $?
OUT="$(cd "$CP15" && env -i PATH="$CP15_PATH" HOME="$CP15_HOME" TMPDIR="$T15" LANG=C.UTF-8 bash tools/prism/agent-run-gate-test.sh --groups 00,29,44,65 2>&1)"
rc15b=$?
[ "$rc15b" -eq 0 ] && grep -qE '^agent-run-gate-test: GROUPS 00,29,44,65 - [0-9]+/[0-9]+ cases passed$' <<<"$OUT"
check "15b default-answers copy passes agent-run-gate-test.sh --groups 00,29,44,65 (00ac/ad, 29y, 44o, 65i)" $?
OUT="$(cd "$CP15" && env -i PATH="$CP15_PATH" HOME="$CP15_HOME" TMPDIR="$T15" LANG=C.UTF-8 bash tools/prism/guard-gate-test.sh 2>&1)"
rc15c=$?
[ "$rc15c" -eq 0 ] && grep -qE '^guard-gate-test: OK - [0-9]+/[0-9]+ checks passed$' <<<"$OUT"
check "15c default-answers copy with raised guard.toml caps passes guard-gate-test.sh" $?
OUT="$(cd "$CP15" && env -i PATH="$CP15_PATH" HOME="$CP15_HOME" TMPDIR="$T15" LANG=C.UTF-8 bash tools/prism/deploy-gate-test.sh --group 00 2>&1)"
rc15d=$?
[ "$rc15d" -eq 0 ] && grep -qE '^deploy-gate-test: GROUP 00 - [0-9]+/[0-9]+ checks passed$' <<<"$OUT"
check "15d default-answers copy naming its store in AGENTS.md ritual 2 passes deploy-gate-test.sh --group 00" $?
cp -a "$CP15_RAW" "$CP15_SHAPED"
CP15_SHAPE_OUT="$(template_shape "$CP15_SHAPED" 2>&1)"
rc15e_shape=$?
cp -a "$CP15_SHAPED/." "$CP15_RT/"
"$GIT" -C "$CP15_RT" init -q -b master
g "$CP15_RT" add -A
g "$CP15_RT" commit -q -m "Initial commit"
mkdir -p "$CP15_RT/.prism"
answers "$CP15_RT" \
  "repo = \"$REPO2\"" \
  "remote = \"https://github.com/birch-fixture/$REPO2\"" \
  'visibility = "public"' \
  'developer_agent = "codex"' \
  'developer_model = "gpt-fixture"' \
  'developer_effort = "medium"' \
  'reviewer_agent = "codex"' \
  'roadmap = []' \
  'approval_key = ""' \
  'fetch_key = false' \
  'push_key = false' \
  "dev_host = \"$HOST2\"" \
  'confirmed = true'
run_init "$CP15_RT"
rc15e_init=$RC
CP15_INIT_OUT="$OUT"
sed -i "s/^name = \"$DIST1\"\$/name = \"$DIST2\"/" "$CP15_RT/uv.lock"
CP15_STRUCT="$(bash "$CP15_RT/tools/prism/check-structure.sh" "$CP15_RT" 2>&1)"
rc15e_struct=$?
OUT="shape=$rc15e_shape init=$rc15e_init struct=$rc15e_struct"$'\n'"$CP15_SHAPE_OUT"$'\n'"$CP15_INIT_OUT"$'\n'"$CP15_STRUCT"
[ "$rc15e_shape" -eq 0 ] && [ "$rc15e_init" -eq 0 ] && [ "$rc15e_struct" -eq 0 ] \
  && grep -qx 'structure: OK - all structure checks passed (1 module(s))' <<<"$CP15_STRUCT"
check "15e default-answers copy naming itself in src/<M>/, tests/<M>/, yaml and importlinter.ini passes template_shape + make init + structure" $?
OUT="$(ls -A "$T15" 2>/dev/null)"
[ -z "$OUT" ]
check "15f zero temp directories remain in the copy self-tests' TMPDIR after running them" $?
group_end 15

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
for l in "FAIL  snap changed" "+ ?? gate-wrote-this.txt" "+ !! ignored-dir/cache.bin" "+ AM tracked.txt" "- A  tracked.txt" "~ tracked.txt: content changed" ".venv/lib/__pycache__"; do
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
# guard-l/m/n/o: a fixture whose init-repo.py is sabotaged one way, each a finding of
# this session's review; the case that finding needed must turn red against it.
sabotage() { # sabotage <fixture> <text> <replacement>: fails unless the text is there exactly once
  "$PYTHON3" -I -c 'import sys
path, old, new = sys.argv[1:4]
text = open(path, encoding="utf-8").read()
if text.count(old) != 1:
    sys.exit(f"sabotage: found {text.count(old)} times: {old[:60]}")
open(path, "w", encoding="utf-8").write(text.replace(old, new))' "$1/tools/prism/init-repo.py" "$2" "$3"
}
guard_red() { # guard_red <case> <sabotaged: 0|1> <case went red: 0|1>
  if [ "$2" = 1 ] && [ "$3" = 1 ]; then
    pass "$1"
  else
    fail "$1 (sabotaged=$2, red=$3)"
    show
  fi
}
GL="$(fixture guard-l "$REPO1")"
s=0
sabotage "$GL" $'    repo = None\n    try:\n' $'    os.listdir(os.path.join(argv[2], ".ssh"))\n    repo = None\n    try:\n' && s=1
answers "$GL" "$(variant x | grep -v '^confirmed')" 'confirmed = false'
OUT="$(cd "$GL" && env -i PATH="$FPATH" HOME="$FHOME" LC_ALL=C "$STRACE" -f -qq -e "trace=$TRACE_SET" -o "$TMP/x/trace-l" "$MAKE" init 2>&1)"
r=0
has "init: PREVIEW - nothing written" && [ -n "$(trace_problems "$TMP/x/trace-l")" ] && r=1
guard_red "guard-l a copy of init-repo.py that lists ~/.ssh turns the trace check of 04x and 05d red" "$s" "$r"
GM="$(fixture guard-m "$REPO1")"
s=0
sabotage "$GM" '    parts = ssh_strings(blob)
    if parts is None or len(parts) < 2' '    return blob[4 : 4 + len(kind)] == kind.encode("ascii")
    parts = ssh_strings(blob)
    if parts is None or len(parts) < 2' && s=1
r=0
refusal "$GM" "$NOT_KEY" < <(variant approval_key "approval_key = \"${KEYS[type-only]}\"") || r=1
guard_red "guard-m a copy that checks only the blob's type prefix turns 02q red" "$s" "$r"
GN="$(fixture guard-n "$REPO1")"
s=0
sabotage "$GN" 'deciders: ["{v.maintainer}"]' 'deciders: [{v.maintainer}]' && s=1
answers "$GN" "$(variant x)" "maintainer = \"$MAINT2\""
run_init "$GN"
r=0
adr_n="$(ls "$GN"/docs/adr/*-"$DIST1"-module.md 2>/dev/null | head -1)"
[ "$RC" -eq 0 ] && [ -f "$adr_n" ] && ! deciders_ok "$adr_n" "$MAINT2" && r=1
guard_red "guard-n a copy that writes deciders unquoted turns 06c's deciders check red" "$s" "$r"
GO="$(fixture guard-o "$REPO1")"
s=0
sabotage "$GO" '    reason = roadmap_kept(repo, old)
' '    reason = None
' && s=1
r=0
case8b "$GO" || r=1
guard_red "guard-o a copy that writes or removes docs/ROADMAP.md whatever its text turns 08b red" "$s" "$r"
group_end guard

# --- 09 real tree ----------------------------------------------------------------------
worktree_check "09a the real worktree is unchanged (git status incl. ignored, content hashes, .venv bytecode dirs)" "09a the real worktree changed during the test"
sleep 0.2
OUT=""
[ -z "$(ps -eo args | grep -F "$TMP" | grep -v grep || true)" ]
check "09b no fixture process is left" $?
cleanup
if [ ! -e "$TMP" ]; then
  pass "09c the temp dir is removed"
else
  fail "09c the temp dir $TMP still exists"
fi
group_end 09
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
  echo "init-gate-test: OK - ${N}/${N} checks passed"
  exit 0
fi
echo "init-gate-test: FAILED - ${FAILED} of ${N} checks failed"
exit 1
