#!/usr/bin/env bash
# tools/prism/orchestrator-gate-test.sh - CLI self-test for ORCHESTRATOR.md's loop, for
# `agent-run.py recommend` and `self-tests`, and for self-test selection (ADR-0027).
#
# Run on demand: tools/prism/orchestrator-gate-test.sh   (exit 0 = all cases pass).
# Needs make dev, bwrap, strace, git, pgrep, setsid, flock, ssh-keygen, ssh. With
# --check-targets it only checks the sabotage targets, needs only make dev, and exits 0
# when every one is present (ADR-0040 section 9).
#
# Deliberately NOT chained into `make verify`. Run it after touching ORCHESTRATOR.md, the
# runner, the table, or the ledger.
#
# Every agent here is a stub at its real install path under a fake HOME, so no real agent
# starts and no model is called. A scripted Orchestrator runs the loop's commands, and a
# pty stands in for the human at `approve`. Signing keys are throwaway, and a push only
# ever reaches a bare repo in the temp dir. Fixtures are temp git repos holding copies of
# the runner and the real table. Bubblewrap cases cannot nest (INSTALL.md "Self-tests
# under a sandbox"), so run this directly on the host. No case skips.
#
# Safety by construction:
#   - fixtures live only in a mktemp dir under ${TMPDIR:-/tmp};
#   - the real worktree is only READ (group 19 compares a snapshot);
#   - an EXIT trap removes the temp dir and every process it started.
set -uo pipefail

SELF_NAME="orchestrator-gate-test"
unset MAKEFLAGS GNUMAKEFLAGS MFLAGS MAKEFILES MAKELEVEL MAKEOVERRIDES MAKECMDGOALS BASH_ENV ENV LD_PRELOAD
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(git -C "$HERE" rev-parse --show-toplevel 2>/dev/null || true)"
if [ -z "$ROOT" ]; then
  echo "$SELF_NAME: $HERE is not inside a git worktree" >&2
  exit 1
fi
ORCH="$ROOT/ORCHESTRATOR.md"
SCRIPT_SRC="$HERE/agent-run.py"
TABLE_SRC="$HERE/agents.toml"
GUARD_SRC="$HERE/guard.py"
PY="$ROOT/.venv/bin/python"
for f in "$ORCH" "$SCRIPT_SRC" "$TABLE_SRC"; do
  if [ ! -f "$f" ]; then
    echo "$SELF_NAME: $f not found" >&2
    exit 1
  fi
done
# --- the targets check (ADR-0040 section 9) ------------------------------------------
# Every sabotage edits a copy of the runner or the table, replacing text copied from it.
# This check reads this file as bash parses it, finds each call of the helpers below and
# looks for its from-text in the file that helper edits, so a target the code has moved
# away from is named, with its line and its case, before any case runs. A from-text in a
# variable counts when one plain assignment gives it; one only its case can know is
# dynamic, and the helper still refuses it when that case runs. Every helper here starts
# from a fresh copy (f), so none may find its from-text in an earlier call's to-text.
# --check-targets runs only this and needs no bubblewrap, so it runs inside a sandbox. A
# full run runs it before the tool and bubblewrap preflight and goes on; case 00g, first,
# counts it, and every other case still runs. agent-run-gate-test.sh holds the same check.
TARGET_HELPERS="mutate:0:runner:-:f sabotage:1:runner:c:f sabotage_impl:1:runner:c:f bad_table:1:table:c:f"
check_targets() { # check_targets <self-test> <runner> <table> [list]: 0 only when every target is present
  "$PY" -I - "$1" "$TARGET_HELPERS" "$2" "$3" "${@:4}" <<'PYEOF'
import json, re, sys

# argv: <self-test> <helpers> <runner> <table> [list]. Each helper is
# name:index:file:case:copy, index being where its from-text sits among its arguments,
# file "runner" or "table", case "c" when its first argument is the case's name, and copy
# "m" when it edits the copy an earlier call made or "f" when it makes a fresh copy.
NAME = re.compile(r"[A-Za-z_][A-Za-z0-9_]*")
CASE = re.compile(r"""["']([0-9]{2}[a-z]+[0-9]*) """)
FIXTURE = re.compile(r"[A-Za-z0-9_]*fixture")
KEYWORDS = {"if", "then", "else", "elif", "do", "while", "until", "!", "{", "}", "fi", "done", "esac"}
ANSI = {"n": "\n", "t": "\t", "r": "\r", "a": "\a", "b": "\b", "e": "\x1b", "\\": "\\", "'": "'", '"': '"'}


class Lexer:
    """The simple commands of a bash file: each its first line and its words, a word
    being (kind, text) parts, kind "bare", "quoted" or "dyn" (an expansion's source).
    Comments and here-document bodies are skipped, as bash skips them."""

    def __init__(self, src):
        self.s, self.i, self.line = src, 0, 1
        self.cmds, self.words, self.word, self.start = [], [], None, None
        self.heredocs, self.redirect = [], False

    def at(self, k=0):
        return self.s[self.i + k] if self.i + k < len(self.s) else ""

    def take(self, k=1):
        text = self.s[self.i : self.i + k]
        self.line += text.count("\n")
        self.i += k
        return text

    def add(self, kind, text):
        if self.word is None:
            self.word = []
            if not self.words:
                self.start = self.line
        if self.word and self.word[-1][0] == kind != "dyn":
            self.word[-1] = (kind, self.word[-1][1] + text)
        else:
            self.word.append((kind, text))

    def end_word(self):
        if self.word is not None and not self.redirect:
            self.words.append(self.word)
        elif self.word is not None:
            self.redirect = False
        self.word = None

    def end_cmd(self):
        self.end_word()
        if self.words:
            self.cmds.append((self.start, self.words))
        self.words, self.start = [], None

    def nested(self, close):
        # A $(...), `...` or <(...) is parsed apart, and its commands are kept beside the
        # outer ones: a helper called inside one runs too (ADR-0040 section 9).
        saved = (self.cmds, self.words, self.word, self.start, self.redirect)
        self.cmds, self.words, self.word, self.start, self.redirect = [], [], None, None, False
        self.parse(close)
        inner = self.cmds
        self.cmds, self.words, self.word, self.start, self.redirect = saved
        self.cmds.extend(inner)

    def single(self):
        line = self.line
        self.take()
        end = self.s.find("'", self.i)
        if end < 0:
            raise ValueError(f"a quote at line {line} never closes")
        return self.take(end - self.i + 1)[:-1]

    def ansi(self):
        self.take(2)
        out = []
        while self.at() != "'":
            if not self.at():
                raise ValueError("a $'...' quote never closes")
            if self.at() == "\\":
                out.append(ANSI.get(self.at(1), self.at() + self.at(1)))
                self.take(2)
            else:
                out.append(self.take())
        self.take()
        return "".join(out)

    def expansion(self):
        """At a $: skip one expansion and return its source, or None for a lone $."""
        begin = self.i
        if self.at(1) == "(":
            self.take(2)
            self.nested(")")
        elif self.at(1) == "{":
            self.take(2)
            depth = 1
            while depth:
                c = self.at()
                if not c:
                    raise ValueError("a ${ never closes")
                if c == "\\":
                    self.take(2)
                elif c == "'":
                    self.single()
                elif c == '"':
                    self.double()
                elif c == "$":
                    self.expansion()
                else:
                    depth += {"{": 1, "}": -1}.get(c, 0)
                    self.take()
        elif NAME.match(self.s, self.i + 1):
            self.take(1 + len(NAME.match(self.s, self.i + 1).group(0)))
        elif self.at(1) and (self.at(1).isdigit() or self.at(1) in "@*#?$!-"):
            self.take(2)
        else:
            self.take()
            return None
        return self.s[begin : self.i]

    def double(self):
        line = self.line
        self.take()
        parts, out = [], []
        while self.at() != '"':
            c = self.at()
            if not c:
                raise ValueError(f'a " at line {line} never closes')
            if c == "\\":
                if self.at(1) in '$`"\\':
                    out.append(self.at(1))
                elif self.at(1) != "\n":
                    out.append(c + self.at(1))
                self.take(2)
            elif c == "$" or c == "`":
                if c == "`":
                    self.take()
                    self.nested("`")
                    src = "`"
                else:
                    src = self.expansion()
                if src is None:
                    out.append("$")
                    continue
                if out:
                    parts.append(("quoted", "".join(out)))
                    out = []
                parts.append(("dyn", src))
            else:
                out.append(self.take())
        self.take()
        if out or not parts:
            parts.append(("quoted", "".join(out)))
        return parts

    def parse(self, close=None):
        depth = 0
        while self.i < len(self.s):
            c = self.at()
            if c == close and (close == "`" or depth == 0):
                self.end_cmd()
                self.take()
                return
            if c == "\n":
                self.end_cmd()
                self.take()
                for tag, strip in self.heredocs:
                    while self.i < len(self.s):
                        end = self.s.find("\n", self.i)
                        end = len(self.s) if end < 0 else end
                        body = self.take(end - self.i + 1).rstrip("\n")
                        if (body.lstrip("\t") if strip else body) == tag:
                            break
                self.heredocs = []
            elif c in " \t":
                self.end_word()
                self.take()
            elif c == "#" and self.word is None:
                end = self.s.find("\n", self.i)
                self.take((len(self.s) if end < 0 else end) - self.i)
            elif c == "\\":
                if self.at(1) == "\n":
                    self.end_word()
                else:
                    self.add("bare", self.at(1))
                self.take(2)
            elif c == "'":
                self.add("quoted", self.single())
            elif c == "$" and self.at(1) == "'":
                self.add("quoted", self.ansi())
            elif c == '"':
                for kind, text in self.double():
                    self.add(kind, text)
            elif c == "$":
                src = self.expansion()
                self.add("bare", "$") if src is None else self.add("dyn", src)
            elif c == "`":
                self.take()
                self.nested("`")
                self.add("dyn", "`")
            elif c in "<>":
                if self.s.startswith(("<(", ">("), self.i):
                    self.take(2)
                    self.nested(")")
                    self.add("dyn", "<(")
                    continue
                if self.word is not None and all(k == "bare" and t.isdigit() for k, t in self.word):
                    self.word = None
                self.end_word()
                op = self.take()
                while self.at() in "<>&|":
                    op += self.take()
                if op in ("<<", "<<-"):
                    while self.at() in " \t":
                        self.take()
                    m = re.match(r"(['\"]?)([A-Za-z_0-9]+)\1", self.s[self.i :])
                    if not m:
                        raise ValueError(f"a here-document at line {self.line} has no tag")
                    self.heredocs.append((m.group(2), op == "<<-"))
                    self.take(len(m.group(0)))
                elif op.endswith("&") and (self.at().isdigit() or self.at() == "-"):
                    self.take()
                else:
                    self.redirect = True
            elif c in ";&|":
                self.end_cmd()
                self.take()
            elif c == "(":
                if self.at(1) == ")" and len(self.words) + (self.word is not None) == 1:
                    self.word, self.words, self.start = None, [], None
                    self.take(2)
                    continue
                self.end_cmd()
                self.take()
                depth += 1
            elif c == ")":
                self.end_cmd()
                self.take()
                depth = max(0, depth - 1)
            else:
                self.add("bare", self.take())
        if close:
            raise ValueError(f"a {close} never closes")
        self.end_cmd()


def text_of(word):
    return "".join(t for _, t in word), any(k == "dyn" for k, _ in word)


def main():
    path, spec, runner, table = sys.argv[1:5]
    listing = sys.argv[5:] == ["list"]
    helpers = {}
    for item in spec.split():
        name, index, target, case, copy = item.split(":")
        helpers[name] = (int(index), target, case == "c", copy == "m")
    src = open(path, encoding="utf-8").read()
    files = {"runner": runner, "table": table}
    texts = {key: open(value, encoding="utf-8").read() for key, value in files.items()}
    lexer = Lexer(src)
    lexer.parse()
    # A variable resolves when its one plain assignment is static and nothing else sets it.
    values, unsure = {}, set()
    for _, words in lexer.cmds:
        kind, lead = words[0][0]
        name = lead.split("=", 1)[0]
        if kind == "bare" and "=" in lead and NAME.fullmatch(name):
            value, dyn = text_of([("quoted", lead.split("=", 1)[1])] + words[0][1:])
            values.setdefault(name, set()).add(None if dyn or len(words) > 1 else value)
        first, _ = text_of(words[0])
        if first in ("local", "declare", "typeset", "readonly", "export", "read", "for", "unset"):
            unsure.update(text_of(w)[0].split("=", 1)[0] for w in words[1:])
    lines = src.split("\n")
    # last: per file, the index of the nearest earlier call, which a fixture forgets.
    calls, earlier, last = [], [], {}
    for line, words in lexer.cmds:
        heads = [text_of(w) for w in words]
        k = 0
        while k < len(heads) and not heads[k][1] and heads[k][0] in KEYWORDS:
            k += 1
        if k < len(heads) and not heads[k][1] and heads[k][0] not in helpers and FIXTURE.fullmatch(heads[k][0]):
            last = {}
            continue
        if k == len(heads) or heads[k][1] or heads[k][0] not in helpers:
            continue
        name = heads[k][0]
        index, target, named, more = helpers[name]
        args = words[k + 1 :]
        if named and args:
            case = "for case " + text_of(args[0])[0].split(" ")[0]
        else:
            found = (CASE.search(text) for text in lines[line - 1 :])
            case = "near case " + next((m.group(1) for m in found if m), "?")
        prior = calls[last[target]] if more and target in last else None
        call = {"line": line, "helper": name, "file": target, "case": case, "needle": None, "to": None,
                "how": "no target", "after": prior["line"] if prior else None}
        if index < len(args):
            needle, dyn = text_of(args[index])
            how = "static"
            if dyn:
                parts = [part for part in args[index] if part[0] == "dyn" or part[1]]
                m = re.fullmatch(r"\$\{?([A-Za-z_][A-Za-z0-9_]*)\}?", parts[0][1]) if len(parts) == 1 else None
                known = values.get(m.group(1), set()) if m else set()
                if m and len(known) == 1 and None not in known and m.group(1) not in unsure:
                    needle, how = next(iter(known)), "resolved"
                else:
                    needle, how = None, "dynamic"
            call["needle"], call["how"] = needle, how
            if index + 1 < len(args) and not text_of(args[index + 1])[1]:
                call["to"] = text_of(args[index + 1])[0]
        calls.append(call)
        earlier.append((prior or {}).get("to") or "")
        last[target] = len(calls) - 1
    # A target is in the file, or for a helper that edits the copy an earlier call made,
    # in the to-text of the nearest earlier call on that file since the last fixture.
    stale = []
    for call, made in zip(calls, earlier):
        if call["needle"] is None:
            continue
        if call["needle"] in texts[call["file"]]:
            call["how"] = "checked" if call["how"] == "static" else "checked via a variable"
        elif made and call["needle"] in made:
            call["how"] = "after an earlier edit"
        else:
            call["how"] = "stale"
            stale.append(call)
    if listing:
        for call in calls:
            print(json.dumps(call, sort_keys=True))
        return 0
    for call in stale:
        shown = call["needle"] if len(call["needle"]) <= 100 else call["needle"][:100] + "..."
        where = files[call["file"]].rsplit("/", 1)[-1]
        print(f"targets: stale target at line {call['line']} {call['case']} ({call['helper']}, not in {where}): {ascii(shown)}")
    counts = {}
    for call in calls:
        counts[call["how"]] = counts.get(call["how"], 0) + 1
    order = ("checked", "checked via a variable", "after an earlier edit", "dynamic", "no target", "stale")
    print(f"targets: {len(calls)} helper calls: " + ", ".join(f"{counts.get(key, 0)} {key}" for key in order))
    if not calls:
        print("targets: FAIL - no helper call found, so nothing was checked")
        return 1
    return 1 if stale else 0


try:
    sys.exit(main())
except (OSError, ValueError, IndexError, KeyError) as error:
    print(f"targets: FAIL - the check could not read its files: {error}")
    sys.exit(1)
PYEOF
}
if [ "${1:-}" = --check-targets ]; then
  if [ "$#" -ne 1 ]; then
    echo "$SELF_NAME: --check-targets takes no other argument" >&2
    exit 1
  fi
  if [ ! -x "$PY" ]; then
    echo "$SELF_NAME: $PY not found - run make dev first" >&2
    exit 1
  fi
  check_targets "${BASH_SOURCE[0]}" "$SCRIPT_SRC" "$TABLE_SRC"
  exit
fi
# A full run checks the same here, before the tool and bubblewrap preflight, so every
# stale target is named even where bubblewrap cannot start. It never ends the run: case
# 00g, the first, counts the result, and every other case still runs.
if [ -x "$PY" ]; then
  TARGETS_OUT="$(check_targets "${BASH_SOURCE[0]}" "$SCRIPT_SRC" "$TABLE_SRC")"
  TARGETS_RC=$?
else
  TARGETS_OUT="targets: FAIL - $PY not found - run make dev first"
  TARGETS_RC=1
fi
printf '%s\n' "$TARGETS_OUT"
for t in git strace bwrap pgrep setsid sha256sum flock ssh-keygen; do
  if ! command -v "$t" >/dev/null 2>&1; then
    echo "$SELF_NAME: $t not found on PATH (needed: git, strace, bwrap, pgrep, setsid, sha256sum, flock, ssh-keygen)" >&2
    exit 1
  fi
done
if [ ! -x "$PY" ]; then
  echo "$SELF_NAME: $PY not found - run make dev first" >&2
  exit 1
fi
# The stub claude prints the real table's tested_version, so it follows the pin (ADR-0040
# section 9).
CLAUDE_STUB_VERSION="$("$PY" -I -c 'import sys, tomllib
print(tomllib.load(open(sys.argv[1], "rb"))["agents"]["claude-code"]["tested_version"])' "$TABLE_SRC" 2>/dev/null)"
DOTTED_VERSION='^[0-9]+\.[0-9]+\.[0-9]+$'
if ! [[ "$CLAUDE_STUB_VERSION" =~ $DOTTED_VERSION ]]; then
  echo "$SELF_NAME: agents.toml's claude-code tested_version is not a dotted version: '$CLAUDE_STUB_VERSION'" >&2
  exit 1
fi
if ! bwrap --ro-bind /usr /usr --symlink usr/bin /bin --symlink usr/lib /lib --symlink usr/lib64 /lib64 \
  --unshare-pid --new-session --die-with-parent -- true 2>/dev/null; then
  echo "$SELF_NAME: bwrap cannot start here. Its cases cannot nest: run this directly on the host (INSTALL.md \"Self-tests under a sandbox\")" >&2
  exit 1
fi

TMP="$(mktemp -d "${TMPDIR:-/tmp}/orch.XXXXXX")" || exit 1
TMP="$(realpath "$TMP")"
# Every runner call names a guard journal under TMP, so none reaches the real one (ADR-0056).
FG="$TMP/guard-default"
cleanup() {
  if [ -n "${TMP:-}" ] && [ -d "$TMP" ]; then
    chmod -R u+rwx -- "$TMP" 2>/dev/null
    rm -rf -- "$TMP"
  fi
}
# --- completion ledger (ROADMAP Session 1.30) ----------------------------------
# PLAN is every case group with its exact case count, in run order. The case body is
# ONE top-level command, so a fatal arithmetic error skips the rest of the body, not
# one loop. The verdict compares what ran with PLAN, and only an exact match prints OK.
PLAN="00:9 01:67 02:60 03:22 04:12 05:5 06:39 07:55 08:14 09:20 10:42 11:49 12:34 13:25 guard:9 19:3"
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
  git -C "$ROOT" --no-optional-locks status --porcelain --untracked-files=all --ignored 2>&1
  (cd "$ROOT" && git --no-optional-locks ls-files -z -c -o --exclude-standard | xargs -0 -r sha256sum 2>/dev/null)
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
  printf 'PASS  %s\n' "$1"
}
fail() {
  N=$((N + 1))
  FAILED=$((FAILED + 1))
  printf 'FAIL  %s\n' "$1"
}
check() { if [ "$2" -eq 0 ]; then pass "$1"; else fail "$1"; fi; }

# --- fixtures ----------------------------------------------------------------------

SEQ=0
PROMPT_ONE="prompt-one-canary-91c2"
PROMPT_TWO="prompt-two-canary-44aa"
# The human's side of `approve`, on a private pty: read to the code, then answer.
cat >"$TMP/approve-pty.py" <<'PYEOF'
import os, pty, re, select, sys, time
argv = sys.argv[1:]
pid, fd = pty.fork()
if pid == 0:
    os.execv(argv[0], argv)
buf = b""
answered = False
deadline = time.monotonic() + 60
while time.monotonic() < deadline:
    ready, _, _ = select.select([fd], [], [], 0.2)
    if ready:
        try:
            chunk = os.read(fd, 65536)
        except OSError:
            break
        if not chunk:
            break
        buf += chunk
    if not answered:
        found = re.search(rb"Type the code ([0-9a-f]{6}) ", buf)
        if found:
            answered = True
            os.write(fd, found.group(1) + b"\n")
sys.stdout.buffer.write(buf.replace(b"\r", b""))
sys.stdout.flush()
_, status = os.waitpid(pid, 0)
sys.exit(os.waitstatus_to_exitcode(status))
PYEOF
# A Prompt #1 built from the real ORCHESTRATOR.md, by a regex apart from the runner's.
# audit-texts.py <doc> <repo> <out> [--drop L] [--change L] [--request] [--no-repo] [--context N]
cat >"$TMP/audit-texts.py" <<'PYEOF'
import re, sys
doc, repo, out, *rest = sys.argv[1:]
def value(flag):
    return rest[rest.index(flag) + 1] if flag in rest else None
drop, change, context = value("--drop"), value("--change"), value("--context")
parts = []
for label, text in re.findall(r'^[ \t]+([a-z](?:\.[0-9]+)?)\. Prompt #1 must contain the text: "(.*)"$', open(doc, encoding="utf-8").read(), re.M):
    if label == drop:
        continue
    if "--no-repo" not in rest:
        text = text.replace("<repo>", repo)
    if "--request" in rest and label in ("d", "e"):
        text = text.replace("ROADMAP line(s)", "request.md line(s)").replace("docs/ROADMAP.md", "request.md")
    if label == change:
        text = text.replace(" ", "  ", 1)
    parts.append(text)
body = "\n".join(parts)
if context is not None:
    body += "x" * (int(context) - (len(body.encode()) - sum(len(part.encode()) for part in parts)))
open(out, "wb").write(body.encode())
PYEOF
# The runner with no agent above it, whichever agent started this self-test: a double fork,
# so its parent is init. Its output goes to a file, and this wrapper waits for its exit.
cat >"$TMP/detach.py" <<'PYEOF'
import os, sys, time
out, argv = sys.argv[1], sys.argv[2:]
done = out + ".rc"
if os.fork() == 0:
    os.setsid()
    if os.fork() != 0:
        os._exit(0)
    fd = os.open(out, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    os.dup2(os.open(os.devnull, os.O_RDONLY), 0)
    os.dup2(fd, 1)
    os.dup2(fd, 2)
    child = os.fork()
    if child == 0:
        os.execv(argv[0], argv)
    _, status = os.waitpid(child, 0)
    with open(done + ".tmp", "w") as handle:
        handle.write(str(os.waitstatus_to_exitcode(status)))
    os.rename(done + ".tmp", done)
    os._exit(0)
os.wait()
deadline = time.monotonic() + 120
while not os.path.exists(done) and time.monotonic() < deadline:
    time.sleep(0.02)
if not os.path.exists(done):
    sys.exit(99)
sys.stdout.buffer.write(open(out, "rb").read())
sys.stdout.flush()
sys.exit(int(open(done).read()))
PYEOF
# Answers every GET with a 401, on loopback, so git would want a password.
cat >"$TMP/http401.py" <<'PYEOF'
import http.server, os, sys
class Handler(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        self.send_response(401)
        self.send_header("WWW-Authenticate", 'Basic realm="fixture"')
        self.send_header("Content-Length", "0")
        self.end_headers()
    def log_message(self, *args):
        pass
server = http.server.HTTPServer(("127.0.0.1", 0), Handler)
with open(sys.argv[1] + ".tmp", "w") as handle:
    handle.write(str(server.server_port))
os.rename(sys.argv[1] + ".tmp", sys.argv[1])
server.serve_forever()
PYEOF
# A ledger entry the way bookkeep writes it (ADR-0030), plus a key the reader must ignore.
# rows.py <file> <count> <task> <topics or -> <agent:model:effort:adopted:unique:errors or :null>...
cat >"$TMP/rows.py" <<'PYEOF'
import json, sys
path, count, task, topics = sys.argv[1:5]
planners = []
for spec in sys.argv[5:]:
    agent, model, effort, *score = spec.split(":")
    judge = None if score == ["null"] else dict(zip(("adopted", "unique_findings", "errors"), map(int, score)))
    planners.append({"agent": agent, "requested": {"model": model, "effort": effort},
                     "reported": {"model": None, "effort": None}, "status": "ok", "judge": judge})
line = json.dumps({"v": 1, "date": "2026-11-06", "task_type": task,
                   "topics": [] if topics == "-" else topics.split(","),
                   "planners": planners, "a_later_key": {"ignored": True}})
with open(path, "a", encoding="utf-8") as out:
    for _ in range(int(count)):
        out.write(line + "\n")
PYEOF

write_stub() { # write_stub <file>: the one stub, which dispatches on its own name
  cat >"$1" <<'STUB'
#!/bin/sh
# Stub agent CLI. The environment is cleared, so its settings sit in a state root.
self="$(basename "$0")"
case "$self" in
  claude) conf="$HOME/.claude/stub.conf" ;;
  codex | codex.js) self=codex; conf="$HOME/.codex/stub.conf" ;;
  opencode) conf="$HOME/.config/opencode/stub.conf" ;;
  *) echo "unknown stub $self" >&2; exit 90 ;;
esac
HELP_DROP="@@none"
LOGIN_EXIT=0
SCRIPT=""
[ -f "$conf" ] && . "$conf"
help_text() {
  case "$self" in
    claude) words='-p --output-format stream-json --verbose --model --effort --max-budget-usd --resume --permission-mode plan bypassPermissions acceptEdits --permission-prompts none --setting-sources user --tools' ;;
    codex) words='exec resume review --json -m -c -s --sandbox danger-full-access read-only workspace-write --ephemeral --commit --ignore-rules' ;;
    opencode) words='run --format json -m --variant -s --agent' ;;
  esac
  for w in $words; do
    [ "$w" = "$HELP_DROP" ] || echo "  $w   described here"
  done
}
emit_claude() {
  echo '{"type":"system","subtype":"init","model":"claude-reported-1","session_id":"11111111-2222-3333-4444-555555555555"}'
  echo '{"type":"result","subtype":"success","is_error":false,"result":"plan text from the stub","session_id":"11111111-2222-3333-4444-555555555555","usage":{"input_tokens":11,"output_tokens":22},"total_cost_usd":0.1234}'
}
emit_codex() {
  echo '{"type":"thread.started","thread_id":"aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee"}'
  echo '{"type":"item.completed","item":{"id":"i3","type":"agent_message","text":"plan text from the stub"}}'
  echo '{"type":"turn.completed","usage":{"input_tokens":100,"cached_input_tokens":40,"output_tokens":7,"reasoning_output_tokens":3}}'
}
emit_opencode() {
  echo '{"type":"text","sessionID":"ses_abc123def456ABCDEFGHIJKLMN","part":{"type":"text","messageID":"m2","text":"plan text from the stub"}}'
  echo '{"type":"step_finish","sessionID":"ses_abc123def456ABCDEFGHIJKLMN","part":{"type":"step-finish","reason":"stop","cost":0,"tokens":{"input":20,"output":2,"reasoning":1,"total":23,"cache":{"read":6,"write":1}}}}'
}
for a in "$@"; do
  case "$a" in --help) help_text; exit 0 ;; esac
done
case "$self:$1" in
  claude:--version) echo "@CLAUDE_STUB_VERSION@ (Claude Code)"; exit 0 ;;
  codex:--version) echo "codex-cli 0.166.0"; exit 0 ;;
  opencode:--version) echo "1.19.5"; exit 0 ;;
  claude:auth) echo "owner@example.invalid"; exit "$LOGIN_EXIT" ;;
  codex:login) echo "owner@example.invalid"; exit "$LOGIN_EXIT" ;;
esac
echo "stub-argv: $*" >&2
stdin_sum="$(sha256sum | cut -d' ' -f1)"
echo "stub-stdin-sha256: $stdin_sum" >&2
# A review call runs in the review copy, which holds .review (ADR-0036): the real table
# reviews every commit. The stub reviewer finds nothing, in one text that is both a
# review of over 80 characters and a findings answer. A Codex review from builtin_argv
# prints that text alone, as `codex exec` prints its last message without --json.
if [ -d .review ]; then
  case "$self: $* " in
    claude:*)
      echo '{"type":"system","subtype":"init","model":"review-reported-1","session_id":"s-review"}'
      echo '{"type":"result","subtype":"success","is_error":false,"result":"{\"schema\": 1, \"findings\": [], \"earlier\": [], \"note\": \"the stub reviewer read the diff and found nothing to report\"}","session_id":"s-review","usage":{"input_tokens":3,"output_tokens":4},"total_cost_usd":0.25}'
      ;;
    codex:*" --json "*)
      echo '{"type":"thread.started","thread_id":"aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee"}'
      echo '{"type":"turn.started"}'
      echo '{"type":"item.completed","item":{"id":"i1","type":"agent_message","text":"{\"schema\": 1, \"findings\": [], \"earlier\": [], \"note\": \"the stub reviewer read the diff and found nothing to report\"}"}}'
      echo '{"type":"turn.completed","usage":{"input_tokens":3,"cached_input_tokens":0,"output_tokens":4,"reasoning_output_tokens":0}}'
      ;;
    codex:*) echo '{"schema": 1, "findings": [], "earlier": [], "note": "the stub reviewer read the diff and found nothing to report"}' ;;
  esac
  exit 0
fi
if [ -n "$SCRIPT" ]; then
  . "$SCRIPT"
fi
"emit_$self"
STUB
  sed -i "s/@CLAUDE_STUB_VERSION@/$CLAUDE_STUB_VERSION/" "$1"
  chmod 755 "$1"
}

new_home() { # new_home <dir>: a fake HOME with each stub at its real install path
  local h="$1"
  mkdir -p "$h/.local/bin" "$h/.local/share/claude/versions" "$h/.claude/plans" "$h/.claude/projects/p1/memory" \
    "$h/.ssh" "$h/.npm-global/bin" "$h/.npm-global/lib/node_modules/@openai/codex/bin" "$h/.opencode/bin" \
    "$h/.codex/sessions" "$h/.codex/rules" "$h/.codex/packages/rel" "$h/.config/opencode" \
    "$h/.local/share/opencode" "$h/.cache/opencode/bin" "$h/.local/state/opencode"
  printf '{}\n' >"$h/.claude.json"
  printf 'real-memory\n' >"$h/.claude/projects/p1/memory/MEMORY.md"
  printf 'model = "x"\n' >"$h/.codex/config.toml"
  printf '{"tokens":"secret"}\n' >"$h/.codex/auth.json"
  printf 'bin\n' >"$h/.codex/packages/rel/codex"
  printf 'lsp\n' >"$h/.cache/opencode/bin/lsp"
  write_stub "$h/.local/share/claude/versions/9.9.9"
  ln -s "$h/.local/share/claude/versions/9.9.9" "$h/.local/bin/claude"
  write_stub "$h/.npm-global/lib/node_modules/@openai/codex/bin/codex.js"
  ln -s ../lib/node_modules/@openai/codex/bin/codex.js "$h/.npm-global/bin/codex"
  write_stub "$h/.opencode/bin/opencode"
}

guard_files() { # guard_files <dir>: guard.py, and a guard.toml at guard.py's ceilings, so no fixture's own cases trip a cap (ADR-0056, ADR-0064)
  cp "$GUARD_SRC" "$1/"
  printf '%s\n' 'schema = 2' '[session]' 'spawns = 400' 'wall_hours = 72.0' '[run]' 'items = 50' 'commits_ahead = 200' 'wall_hours = 336.0' '[day]' 'spawns = 2000' '[landing]' 'files = 400' 'added_lines = 60000' 'removed_lines = 10000' 'removed_files = 50' >"$1/guard.toml"
}
new_fixture() { # new_fixture: sets FX (a temp repo), FH (its HOME), FT (its TMPDIR), FP (PATH)
  SEQ=$((SEQ + 1))
  FX="$TMP/f$SEQ/ck"
  FH="$TMP/f$SEQ/home"
  FT="$TMP/f$SEQ/tmp"
  FG="$TMP/f$SEQ/guard"
  mkdir -p "$FX/tools/prism" "$FX/src/pkg" "$FX/docs/sub" "$FX/ledger" "$FX/.codegraph" "$FT"
  cp "$SCRIPT_SRC" "$TABLE_SRC" "$FX/tools/prism/"
  # OpenCode is on, as the recommend cases pin its stub: the real table turns it off by
  # the human's word (ADR-0060), and its code stays. agy is off, as 02j pins a disabled
  # agent: the real table has it on. [developer] is the template's Claude Code, whose stub
  # the cases run, whatever agent the human chose there (ADR-0048).
  "$PY" -I - "$FX/tools/prism/agents.toml" <<'PYEOF'
import re, sys
text = open(sys.argv[1], encoding="utf-8").read()
text = re.sub(r'\n\[agents\.opencode\]\nenabled = false\ndisabled_reason = "[^"\n]*"\n', "\n[agents.opencode]\nenabled = true\n", text, count=1)
agy_on = "\n[agents.antigravity]\nenabled = true\n"
if text.count(agy_on) != 1:
    raise SystemExit("agents.toml: want exactly one [agents.antigravity], on")
text = text.replace(agy_on, '\n[agents.antigravity]\nenabled = false\ndisabled_reason = "off in the fixtures"\n')
head = "\n[developer]\n"
if text.count(head) != 1:
    raise SystemExit("agents.toml: want exactly one [developer]")
before, sep, rest = text.partition(head)
body, nxt, tail = rest.partition("\n[")
for key, value in (("agent", '"claude-code"'), ("model", '"claude-opus-5-5"'), ("effort", '"xhigh"')):
    body, found = re.subn(rf"^{key} = .*$", lambda _: f"{key} = {value}", body, count=1, flags=re.MULTILINE)
    if found != 1:
        raise SystemExit(f"agents.toml: [developer] has no {key}")
text = before + sep + body + nxt + tail
open(sys.argv[1], "w", encoding="utf-8").write(text)
PYEOF
  guard_files "$FX/tools/prism"
  printf '.codegraph/\n.ruff_cache/\n/.prism/\n*.log\n' >"$FX/.gitignore"
  printf 'readme\n' >"$FX/README.md"
  printf 'license\n' >"$FX/LICENSE"
  printf 'code\n' >"$FX/src/pkg/a.py"
  printf 'doc\n' >"$FX/docs/d.md"
  printf 'sub\n' >"$FX/docs/sub/s.txt"
  printf 'index\n' >"$FX/.codegraph/db"
  git -C "$FX" init -q .
  git -C "$FX" config user.email fixture@example.invalid
  git -C "$FX" config user.name fixture
  git -C "$FX" config core.hooksPath .git/hooks
  git -C "$FX" add -A
  git -C "$FX" commit -qm init
  new_home "$FH"
  FP="$FH/.local/bin:$FH/.npm-global/bin:$FH/.opencode/bin:/usr/bin:/bin"
  SCRIPT_UNDER="$FX/tools/prism/agent-run.py"
  LEDGER="$FX/ledger/ck.jsonl"
  conf_c="$FH/.claude/stub.conf"
}
commit_fx() { # commit_fx [message]: every change in the fixture, past any hook
  git -C "$FX" add -A
  git -C "$FX" -c core.hooksPath=/dev/null commit -q --allow-empty -m "${1:-a fixture change}"
}
set_conf() { # set_conf <agent> <line>...: replace that stub's settings
  local a="$1" f
  shift
  case "$a" in
    claude-code) f="$FH/.claude/stub.conf" ;;
    codex) f="$FH/.codex/stub.conf" ;;
    opencode) f="$FH/.config/opencode/stub.conf" ;;
  esac
  printf '%s\n' "$@" >"$f"
}
rows() { "$PY" -I "$TMP/rows.py" "$LEDGER" "$@"; }

ar() { # ar <args...>: run the runner with a scrubbed caller environment; sets OUT, RC
  OUT="$(env -i PATH="$FP" HOME="$FH" TMPDIR="$FT" LANG=C.UTF-8 PRISM_GUARD_DIR="$FG" "$PY" -I -B -S "$SCRIPT_UNDER" "$@" 2>&1 </dev/null)"
  RC=$?
}
ar_prompt() { # ar_prompt <prompt text> <args...>: the same, with the prompt on stdin
  local text="$1"
  shift
  OUT="$(printf '%s\n' "$text" | env -i PATH="$FP" HOME="$FH" TMPDIR="$FT" LANG=C.UTF-8 PRISM_GUARD_DIR="$FG" "$PY" -I -B -S "$SCRIPT_UNDER" "$@" 2>&1)"
  RC=$?
}
ar_notty() { # ar_notty <args...>: with no controlling terminal, as an agent's shell tool has
  OUT="$(setsid -w env -i PATH="$FP" HOME="$FH" TMPDIR="$FT" LANG=C.UTF-8 PRISM_GUARD_DIR="$FG" "$PY" -I -B -S "$SCRIPT_UNDER" "$@" 2>&1 </dev/null)"
  RC=$?
}
ar_approve() { # ar_approve <session> [gate]: the human, on a private pty
  OUT="$("$PY" -I -B -S "$TMP/approve-pty.py" /usr/bin/env -i PATH="$FP" HOME="$FH" TMPDIR="$FT" LANG=C.UTF-8 PRISM_GUARD_DIR="$FG" "$PY" -I -B -S "$SCRIPT_UNDER" approve "$1" "${2:-prompt2}" 2>&1 </dev/null)"
  RC=$?
}
sid_of() { sed -n 's/^agent-run: drafted session \([0-9a-f-]*\)$/\1/p' <<<"$OUT" | head -1; }
use_session() { # use_session <id>: sets SID and SDIR
  SID="$1"
  SDIR="$FX/.prism/sessions/$SID"
}
wait_run() { ar wait --timeout "${1:-60}" "$SID"; }
sfield() { # sfield <key>: one top-level field of state.json, as JSON
  "$PY" -I -c 'import json,sys
print(json.dumps(json.load(open(sys.argv[1])).get(sys.argv[2]), sort_keys=True))' "$SDIR/state.json" "$1" 2>/dev/null
}
gfield() { # gfield <python expression over gates>: from state.json, as JSON
  "$PY" -I -c 'import json,sys
g=json.load(open(sys.argv[1])).get("gates") or {}
print(json.dumps(eval(sys.argv[2]), sort_keys=True))' "$SDIR/state.json" "$1" 2>/dev/null
}
state_edit() { # state_edit <python body using s>: change state.json directly
  "$PY" -I - "$SDIR/state.json" "$1" <<'PYEOF'
import json, sys
s = json.load(open(sys.argv[1]))
exec(sys.argv[2])
json.dump(s, open(sys.argv[1], "w"))
PYEOF
}
receipt_edit() { # receipt_edit <from> <to>: change Prompt #1's binding, and make state.json agree
  "$PY" -I - "$SDIR/prompt1-binding.txt" "$SDIR/state.json" "$1" "$2" <<'PYEOF'
import hashlib, json, sys
path, state, old, new = sys.argv[1:5]
text = open(path).read()
if old not in text:
    raise SystemExit(3)
text = text.replace(old, new)
open(path, "w").write(text)
s = json.load(open(state))
s["bindings"]["prompt1"]["file_sha256"] = hashlib.sha256(text.encode()).hexdigest()
json.dump(s, open(state, "w"))
PYEOF
}
expect_rc() { # expect_rc <case> <exit> [needle]: last ar's exit, and text in its output
  if [ "$RC" -eq "$2" ] && { [ -z "${3:-}" ] || grep -qF -- "$3" <<<"$OUT"; }; then
    pass "$1"
  else
    fail "$1 (want exit $2 and '${3:-}', got exit $RC)"
    printf '%s\n' "$OUT" | sed 's/^/        /' | head -10
  fi
}
says() { # says <case> <needle>: text in the last ar's output
  if grep -qF -- "$2" <<<"$OUT"; then
    pass "$1"
  else
    fail "$1 (no '$2')"
    printf '%s\n' "$OUT" | sed 's/^/        /' | head -14
  fi
}
lacks() { # lacks <case> <needle>
  if grep -qF -- "$2" <<<"$OUT"; then
    fail "$1 (found '$2')"
  else
    pass "$1"
  fi
}
tree_of() { git -C "$FX" --no-optional-locks status --porcelain --untracked-files=all 2>&1; }
lock_is_free() { flock -n "$FX/.prism/lock" true; }
mutate() { # mutate <from> <to>: a copy of the script with one change; 0 only if it changed
  local m="$FX/tools/prism/agent-run.py"
  cp "$SCRIPT_SRC" "$m"
  "$PY" -I - "$m" "$1" "$2" <<'PYEOF'
import sys
path, old, new = sys.argv[1:4]
text = open(path, encoding="utf-8").read()
if old not in text:
    raise SystemExit(3)
open(path, "w", encoding="utf-8").write(text.replace(old, new))
PYEOF
}
# Each break to a copy must make the named behaviour fail. mutate fails if the text it
# replaces is gone, so a rename cannot leave a case proving nothing.
sabotage() { # sabotage <case> <from> <to> <the assertion command...>: fails if the assertion still holds
  local name="$1" from="$2" to="$3"
  shift 3
  new_fixture
  if ! mutate "$from" "$to"; then
    fail "$name (the mutation did not apply)"
    return
  fi
  if "$@"; then
    fail "$name (the assertion still holds on the mutant)"
  else
    pass "$name"
  fi
}
sabotage_impl() { # sabotage_impl: the same, on a fixture the developer can work in
  local name="$1" from="$2" to="$3"
  shift 3
  new_impl_fixture
  if ! mutate "$from" "$to"; then
    fail "$name (the mutation did not apply)"
    return
  fi
  commit_fx 'the mutant'
  if "$@"; then
    fail "$name (the assertion still holds on the mutant)"
  else
    pass "$name"
  fi
}
# --- the implementation phase's fixtures --------------------------------------------
mkdir -p "$TMP/keys"
ssh-keygen -q -t ed25519 -f "$TMP/keys/human" -N '' -C prism-approval
ssh-keygen -q -t ed25519 -f "$TMP/keys/agent" -N '' -C agent-own
ssh-keygen -q -t ed25519 -f "$TMP/keys/locked" -N 'throwaway-passphrase' -C prism-approval
approver_line() { printf 'prism-approver namespaces="prism-approval" %s\n' "$(cut -d' ' -f1,2 "$TMP/keys/$1.pub")"; }
add_approval_key() { # a bare origin whose master holds the human's key in approvers
  BARE="$TMP/f$SEQ/remote.git"
  BRANCH="$(git -C "$FX" symbolic-ref --short HEAD)"
  approver_line human >"$FX/tools/prism/approvers"
  git -C "$FX" add -A
  git -C "$FX" commit -qm 'add the approval key'
  git init -q --bare -b "$BRANCH" "$BARE"
  git -C "$FX" remote add origin "$BARE"
  git -C "$FX" push -q -u origin "$BRANCH" 2>/dev/null
}
sign_file() { # sign_file <file> [key]: the human's command, with a throwaway key
  rm -f -- "$1.sig"
  /usr/bin/ssh-keygen -q -Y sign -f "$TMP/keys/${2:-human}" -n prism-approval "$1" >/dev/null 2>&1
}
new_impl_fixture() { # a fixture the developer can work in: hook, Makefile, two self-tests, a key
  new_fixture
  mkdir -p "$FX/.githooks" "$FH/gate-mode"
  cat >"$FX/.githooks/pre-commit" <<'EOF'
#!/bin/sh
exec make -f Makefile verify
EOF
  chmod 755 "$FX/.githooks/pre-commit"
  cat >"$FX/Makefile" <<'EOF'
verify:
	@echo "verify: OK"
security:
	@echo "Ran 1 rules on 1 files: 0 findings."
secrets-history:
	@echo "secrets-history: OK"
deploy:
	@echo "deploy: OK - fixture"
graph-refresh:
	@echo "graph-refresh: OK"
EOF
  for name in stub other; do
    cat >"$FX/tools/prism/$name-gate-test.sh" <<EOF
#!/bin/sh
echo "$name" >>"\$HOME/gate-mode/trace"
if [ -e "\$HOME/gate-mode/$name-red" ]; then echo "$name-gate-test: FAILED - 1 of 5 checks failed"; exit 1; fi
echo "$name-gate-test: OK - 5/5 checks passed"
EOF
    chmod 755 "$FX/tools/prism/$name-gate-test.sh"
  done
  : >"$FH/gate-mode/trace"
  "$PY" -I - "$FX/tools/prism/agents.toml" <<'PYEOF'
import sys
path = sys.argv[1]
text = open(path, encoding="utf-8").read()
head = text[: text.index("\n[[self_tests]]\n") + 1]
for name, covers in (("stub", "docs/d.md"), ("other", "README.md")):
    head += f'[[self_tests]]\nname = "{name}"\nargv = ["tools/prism/{name}-gate-test.sh"]\nbaseline = 5\ntimeout_s = 60\ncovers = ["{covers}"]\n\n'
open(path, "w", encoding="utf-8").write(head)
PYEOF
  # close-draft scans the ledger line with the repo's gitleaks config (ADR-0030); the
  # fixture's extends the default ruleset, as the real one does.
  printf '[extend]\nuseDefault = true\n' >"$FX/tools/prism/gitleaks.toml"
  if [ -e "$HOME/.local/bin/gitleaks" ]; then ln -s "$HOME/.local/bin/gitleaks" "$FH/.local/bin/gitleaks"; fi
  add_approval_key
  git -C "$FX" config core.hooksPath .githooks
  ART="$TMP/f$SEQ/artifacts"
  MSG="$TMP/f$SEQ/message"
  SUM="$TMP/f$SEQ/summary"
  printf 'docs/d.md\n' >"$ART"
  printf 'Session 9.99: A change\n\n- One bullet.\n' >"$MSG"
  printf 'Appends one line to docs/d.md.\n' >"$SUM"
}
plans_ready() { # plans_ready: draft and start one planner, with no approval, and wait for it
  if [ -f "$FX/ORCHESTRATOR.md" ]; then
    texts_file
    ar_file "$PROMPT_FILE" draft --planner claude-code "$@"
  else
    ar_prompt "$PROMPT_ONE" draft --planner claude-code "$@"
  fi
  use_session "$(sid_of)"
  ar start "$SID"
  wait_run
}
draft2() { # draft2 [flags...]: Prompt #2 with the fixture's summary, artifacts and message
  ar_prompt "$PROMPT_TWO" draft-prompt2 "$SID" --choose 1 --why "the deepest plan" --summary "$SUM" --artifacts "$ART" --commit-message "$MSG" "$@"
}
# The human's last part, as they do it: the one command close-draft's block holds, typed
# once in their own terminal, here a private pty that types the passphrase when asked.
cat >"$TMP/close-pty.py" <<'PYEOF'
import os, pty, select, signal, sys, time
passphrase, cwd, argv = sys.argv[1].encode(), sys.argv[2], sys.argv[3:]
pid, fd = pty.fork()
if pid == 0:
    os.chdir(cwd)
    os.execv(argv[0], argv)
buf, out, ended = b"", b"", False
deadline = time.monotonic() + 300
while time.monotonic() < deadline:
    ready, _, _ = select.select([fd], [], [], 0.2)
    if not ready:
        continue
    try:
        chunk = os.read(fd, 65536)
    except OSError:
        ended = True
        break
    if not chunk:
        ended = True
        break
    buf += chunk
    out += chunk
    if b"Enter passphrase" in buf:
        os.write(fd, passphrase + b"\n")
        buf = b""
if not ended:
    os.kill(pid, signal.SIGKILL)
sys.stdout.buffer.write(out.replace(b"\r", b""))
sys.stdout.flush()
_, status = os.waitpid(pid, 0)
sys.exit(os.waitstatus_to_exitcode(status))
PYEOF
close_block() { # close_block <passphrase>: the one command under close-draft's "Close the cycle", typed once
  if [ ! -e "$FX/.venv/bin/python" ]; then
    mkdir -p "$FX/.venv/bin"
    ln -s "$PY" "$FX/.venv/bin/python"
    printf '.venv/\n' >>"$FX/.git/info/exclude"
  fi
  if [ ! -e "$FX/tools/prism/agent-run" ]; then
    cp "$HERE/agent-run" "$FX/tools/prism/agent-run"
    printf '/tools/prism/agent-run\n' >>"$FX/.git/info/exclude"
  fi
  if ! "$PY" -I -c 'import sys
lines = open(sys.argv[1], encoding="utf-8").read().split("\n")
fence = lines.index("```sh", lines.index("## Close the cycle"))
block = lines[fence + 1 : lines.index("```", fence + 1)]
if len(block) != 1:
    sys.exit(1)
sys.stdout.write(block[0] + "\n")' "$SDIR/close/end-block.md" >"$TMP/f$SEQ/block"; then
    OUT="close_block: the block is not one command"
    RC=99
    return 0
  fi
  local words
  read -r -a words <"$TMP/f$SEQ/block"
  OUT="$("$PY" -I -B -S "$TMP/close-pty.py" "$1" "$FX" /usr/bin/env -i PATH="$FP" HOME="$FH" TMPDIR="$FT" LANG=C.UTF-8 PRISM_GUARD_DIR="$FG" "${words[@]}" 2>&1 </dev/null)"
  RC=$?
}
locked_key() { # locked_key: the fixture's approval key becomes one with a passphrase
  approver_line locked >"$FX/tools/prism/approvers"
  commit_fx 'the approval key has a passphrase'
  git -C "$FX" push -q origin "$BRANCH" 2>/dev/null
  cp "$TMP/keys/locked" "$FH/.ssh/prism_approval"
  chmod 600 "$FH/.ssh/prism_approval"
}
cycle() { # cycle <path the developer appends to>: a planner, then the developer, to the end
  printf '%s\n' "$1" >"$ART"
  plans_ready
  draft2
  [ "$RC" -eq 0 ] || return 0
  ar_approve "$SID" prompt2
  [ "$RC" -eq 0 ] || return 0
  developer_appends "$1"
  ar implement "$SID"
  [ "$RC" -eq 0 ] || return 0
  wait_run
}
developer_appends() { # developer_appends <path>: the stub developer's script, in a state root
  printf 'echo "new line" >>%s\n' "$1" >"$FH/.claude/stub-script.sh"
  printf 'SCRIPT=%s\n' "$FH/.claude/stub-script.sh" >"$conf_c"
}
close_ready() { # close_ready: Steps 15-16, the stub judge (scoring nothing) and the close draft
  [ -e "$SDIR/close/ledger-line.json" ] && return 0
  "$PY" -I -c 'import json,sys
s=json.load(open(sys.argv[1]))
n=sum(1 for p in s["planners"] if p.get("usable"))
answer=json.dumps({"schema":1,"plans":{chr(65+i):{"errors":[],"unique":[],"adopted":[]} for i in range(n)}})
print(json.dumps({"type":"result","subtype":"success","is_error":False,"result":answer,"session_id":"s-judge","total_cost_usd":0.5}))' "$SDIR/state.json" >"$FH/.claude/judge-stream.jsonl"
  printf 'cat "$HOME/.claude/judge-stream.jsonl"\nexit 0\n' >"$FH/.claude/stub-script.sh"
  printf 'SCRIPT=%s\n' "$FH/.claude/stub-script.sh" >"$conf_c"
  ar judge "$SID"
  [ "$RC" -eq 0 ] || return 0
  ar wait --timeout 60 "$SID"
  [ "$RC" -eq 0 ] || return 0
  local item
  item="$("$PY" -I -c 'import json,sys; print(json.load(open(sys.argv[1])).get("roadmap_item") or "")' "$SDIR/state.json")"
  if [ -n "$item" ]; then
    ar close-draft "$SID" --roadmap-stamp "$item"
  else
    ar close-draft "$SID" --no-roadmap
  fi
}
accept_and_sign() { # accept_and_sign: the close, the human's two commands, then bookkeep
  close_ready
  ar accept "$SID"
  [ "$RC" -eq 0 ] || return 0
  sign_file "$SDIR/approvals/accept.txt"
  ar bookkeep "$SID"
}
bound_session() { # bound_session: in a new fixture, a session with all four bound things
  new_fixture
  bound_draft
}
bound_draft() { # bound_draft: in this fixture, drafted with all four, so bound, and not started
  printf 'Session 9.99 - A fixture line\n' >"$FX/docs/ROADMAP.md"
  commit_fx
  printf 'what was asked\n' >"$TMP/request$SEQ"
  ar_prompt "$PROMPT_ONE" draft --planner claude-code --task-type tool --topic runner --roadmap-item 9.99 --request "$TMP/request$SEQ"
  use_session "$(sid_of)"
}
refused_unrun() { # refused_unrun <case> <reason>: start refuses, nothing ran, and the phase stands
  ar start "$SID"
  if [ "$RC" -eq 3 ] && grep -qF -- "$2" <<<"$OUT" && [ ! -s "$SDIR/planners/1-claude-code/stderr.log" ] && [ "$(sfield phase)" = '"drafted"' ] && lock_is_free; then
    pass "$1"
  else
    fail "$1 (want exit 3 and '$2', got exit $RC, phase $(sfield phase))"
    printf '%s\n' "$OUT" | sed 's/^/        /' | head -6
  fi
}
selection_table() { # selection_table: self-tests of each shape, in the fixture's table
  "$PY" -I - "$FX/tools/prism/agents.toml" <<'PYEOF'
import sys
path = sys.argv[1]
text = open(path, encoding="utf-8").read()
head = text[: text.index("\n[[self_tests]]\n") + 1]
for name, covers, stage in (
    ("exact", '["docs/d.md"]', "[]"),
    ("prefix", '["docs/sub/"]', "[]"),
    ("suffix", '["*.py"]', "[]"),
    ("stage", "[]", '["README.md", "LICENSE"]'),
):
    head += f'[[self_tests]]\nname = "{name}"\nargv = ["tools/prism/{name}-gate-test.sh"]\nbaseline = 1\ntimeout_s = 60\ncovers = {covers}\nstage_reads = {stage}\n\n'
open(path, "w", encoding="utf-8").write(head)
PYEOF
}
st_paths() { # st_paths <path>...: which self-tests those paths select
  printf '%s\n' "$@" >"$TMP/paths$SEQ"
  ar self-tests --paths "$TMP/paths$SEQ"
}
runs() { sed -n 's/^self-tests: Runs: \([a-z0-9-]*\), because .*/\1/p' <<<"$OUT" | LC_ALL=C sort | tr '\n' ' ' | sed 's/ $//'; }
expect_runs() { # expect_runs <case> <names, sorted>: exactly those, and not a run-all
  if [ "$RC" -eq 0 ] && [ "$(runs)" = "$2" ] && ! grep -qF 'Runs all' <<<"$OUT"; then
    pass "$1"
  else
    fail "$1 (want '$2', got '$(runs)', exit $RC)"
    printf '%s\n' "$OUT" | sed 's/^/        /' | head -8
  fi
}
expect_all() { # expect_all <case> <needle>: a run-all, for that reason
  if [ "$RC" -eq 0 ] && grep -qF -- "Runs all" <<<"$OUT" && grep -qF -- "$2" <<<"$OUT"; then
    pass "$1"
  else
    fail "$1 (want a run-all for '$2', got exit $RC)"
    printf '%s\n' "$OUT" | sed 's/^/        /' | head -8
  fi
}
bad_table() { # bad_table <case> <from> <to> <needle>: the edit makes the table refuse
  local name="$1" from="$2" to="$3" needle="$4"
  cp "$TABLE_SRC" "$FX/tools/prism/agents.toml"
  if ! "$PY" -I - "$FX/tools/prism/agents.toml" "$from" "$to" <<'PYEOF'
import sys
path, old, new = sys.argv[1:4]
text = open(path, encoding="utf-8").read()
if old not in text:
    raise SystemExit(3)
open(path, "w", encoding="utf-8").write(text.replace(old, new, 1))
PYEOF
  then
    fail "$name (the fixture edit did not apply)"
    return
  fi
  ar check
  if [ "$RC" -eq 3 ] && grep -qF -- "$needle" <<<"$OUT"; then
    pass "$name"
  else
    fail "$name (want exit 3 and '$needle', got exit $RC)"
    printf '%s\n' "$OUT" | sed 's/^/        /' | head -6
  fi
}
# The assertions a sabotage breaks.
approve_needs_terminal() {
  plans_ready
  draft2
  ar_notty approve "$SID" prompt2
  [ "$RC" -eq 3 ] && grep -qF 'needs a terminal' <<<"$OUT" && [ ! -e "$SDIR/approvals/prompt2.txt" ]
}
forged_receipt_refused() { # a real binding with draft's record wiped: what a forger holds
  ar_prompt "$PROMPT_ONE" draft --planner claude-code
  use_session "$(sid_of)"
  state_edit 's["bindings"] = {}'
  ar start "$SID"
  [ "$RC" -eq 3 ] && grep -qF 'binding refused: tampered' <<<"$OUT"
}
missing_receipt_refused() {
  ar_prompt "$PROMPT_ONE" draft --planner claude-code
  use_session "$(sid_of)"
  rm "$SDIR/prompt1-binding.txt"
  ar start "$SID"
  [ "$RC" -eq 3 ] && grep -qF 'missing: draft wrote no binding' <<<"$OUT"
}
unsigned_push_refused() {
  cycle docs/d.md
  close_ready
  ar accept "$SID"
  ar push "$SID"
  [ "$RC" -eq 3 ] && grep -qF 'no signature' <<<"$OUT" && [ "$(git -C "$BARE" log -1 --format=%s "$BRANCH")" = 'add the approval key' ]
}
self_signed_push_refused() {
  cycle docs/d.md
  close_ready
  ar accept "$SID"
  sign_file "$SDIR/approvals/accept.txt" agent
  ar push "$SID"
  [ "$RC" -eq 3 ] && grep -qF 'does not verify' <<<"$OUT" && [ "$(git -C "$BARE" log -1 --format=%s "$BRANCH")" = 'add the approval key' ]
}
roadmap_no_file_refused() {
  ar_prompt "$PROMPT_ONE" draft --planner claude-code --roadmap-item 9.99
  [ "$RC" -eq 3 ] && grep -qF 'no docs/ROADMAP.md' <<<"$OUT"
}
roadmap_no_match_refused() {
  printf 'Session 1.01 - something else\n' >"$FX/docs/ROADMAP.md"
  ar_prompt "$PROMPT_ONE" draft --planner claude-code --roadmap-item 9.99
  [ "$RC" -eq 3 ] && grep -qF 'has 0 lines' <<<"$OUT"
}
unknown_type_refused() {
  ar_prompt "$PROMPT_ONE" draft --planner claude-code --task-type chore
  [ "$RC" -eq 2 ]
}
unknown_topic_refused() {
  ar_prompt "$PROMPT_ONE" draft --planner claude-code --topic nonsense
  [ "$RC" -eq 2 ] && grep -qF 'not in [recommend] topics' <<<"$OUT"
}
bad_ledger_refused() {
  printf 'not json\n' >"$LEDGER"
  ar recommend tool
  [ "$RC" -eq 3 ] && grep -qF 'ck.jsonl line 1 is not JSON' <<<"$OUT"
}
one_cell_stays_thin() {
  rows 6 tool - claude-code:claude-opus-5-5:xhigh:6:3:0
  ar recommend tool
  grep -qF 'tool: too thin' <<<"$OUT" && ! grep -qF 'leads tool' <<<"$OUT"
}
unknown_login_not_counted() {
  ar recommend tool
  grep -qF 'not counted: opencode: login unknown' <<<"$OUT"
}
no_login_not_counted() {
  set_conf codex 'LOGIN_EXIT=1'
  ar recommend tool
  grep -qF 'not counted: codex: not logged in' <<<"$OUT" && ! grep -qF -- '--planner codex' <<<"$OUT"
}
topic_decides() { # the fixture ledger: Opus wins the task type, Sol leads the topic
  rows 8 tool runner claude-code:claude-opus-5-5:xhigh:6:3:0 codex:gpt-6.1-sol:xhigh:2:1:1 claude-code:claude-sonnet-5-5:high:3:1:0
  rows 6 tool sandbox claude-code:claude-opus-5-5:xhigh:2:1:1 codex:gpt-6.1-sol:xhigh:5:4:0 claude-code:claude-sonnet-5-5:high:3:1:0
  ar recommend tool sandbox
  grep -qF '1 codex gpt-6.1-sol xhigh (leads sandbox)' <<<"$OUT"
}
request_change_refused() {
  bound_draft
  printf 'something else\n' >"$SDIR/request.md"
  ar start "$SID"
  [ "$RC" -eq 3 ] && grep -qF 'changed request' <<<"$OUT"
}
classification_change_refused() {
  bound_draft
  state_edit 's["task_type"] = "fix"'
  ar start "$SID"
  [ "$RC" -eq 3 ] && grep -qF 'changed classification' <<<"$OUT"
}
approve_sees_request_change() { # start refuses a changed request.md, and records why
  printf 'what was asked\n' >"$TMP/request$SEQ"
  ar_prompt "$PROMPT_ONE" draft --planner claude-code --request "$TMP/request$SEQ"
  use_session "$(sid_of)"
  printf 'something else\n' >"$SDIR/request.md"
  ar start "$SID"
  [ "$RC" -eq 3 ] && grep -qF 'binding refused: changed request' <<<"$OUT" && grep -qF '"start_refused"' "$SDIR/events.jsonl" && [ ! -s "$SDIR/planners/1-claude-code/stderr.log" ]
}
run_all_on_uv_lock() {
  st_paths uv.lock
  grep -qF 'Runs all' <<<"$OUT"
}
bad_range_runs_all() {
  ar self-tests --range nosuch..HEAD
  grep -qF 'Runs all' <<<"$OUT" && grep -qF 'could not compute the changed paths' <<<"$OUT"
}
untracked_counts() {
  selection_table
  commit_fx
  printf 'new\n' >"$FX/docs/sub/new.txt"
  ar self-tests --range HEAD..HEAD
  [ "$(runs)" = prefix ]
}
uncommitted_counts() {
  selection_table
  commit_fx
  printf 'changed\n' >>"$FX/docs/d.md"
  ar self-tests --range HEAD..HEAD
  [ "$(runs)" = exact ]
}
stage_reads_select_nothing() {
  selection_table
  st_paths README.md
  [ -z "$(runs)" ] && ! grep -qF 'Runs all' <<<"$OUT"
}
not_selected_needs_a_record() {
  cycle docs/d.md
  state_edit 'del s["gates"]["selection"]'
  ar accept "$SID"
  [ "$RC" -eq 3 ] && grep -qF 'self-test other' <<<"$OUT"
}
gate_stage_runs_only_selected() {
  cycle docs/d.md
  [ "$(cat "$FH/gate-mode/trace")" = stub ]
}
# --- the Session 1.39a fixtures (ADR-0028) -------------------------------------------
PROMPTS=0
DETACHED=0
STUBS=""
REAL_SSH="$(command -v ssh)"
FULL_TWO="make verify make security make deploy deploy: OK side-effect docs/ROADMAP.md"
ar_file() { # ar_file <file> <args...>: the runner, with that file on stdin
  local file="$1"
  shift
  OUT="$(env -i PATH="$FP" HOME="$FH" TMPDIR="$FT" LANG=C.UTF-8 PRISM_GUARD_DIR="$FG" "$PY" -I -B -S "$SCRIPT_UNDER" "$@" 2>&1 <"$file")"
  RC=$?
}
ar_pty() { # ar_pty <args...>: the runner on a private pty, as under a CLI that has a terminal
  OUT="$("$PY" -I -B -S "$TMP/approve-pty.py" /usr/bin/env -i PATH="$FP" HOME="$FH" TMPDIR="$FT" LANG=C.UTF-8 PRISM_GUARD_DIR="$FG" "$PY" -I -B -S "$SCRIPT_UNDER" "$@" 2>&1 </dev/null)"
  RC=$?
}
ar_detached() { # ar_detached <args...>: the runner with no agent above it
  DETACHED=$((DETACHED + 1))
  OUT="$("$PY" -I -B -S "$TMP/detach.py" "$TMP/detached$DETACHED" /usr/bin/env -i PATH="$FP" HOME="$FH" TMPDIR="$FT" LANG=C.UTF-8 PRISM_GUARD_DIR="$FG" "$PY" -I -B -S "$SCRIPT_UNDER" "$@" 2>&1 </dev/null)"
  RC=$?
}
with_orch() { # with_orch: the real ORCHESTRATOR.md in this fixture
  cp "$ORCH" "$FX/ORCHESTRATOR.md"
  commit_fx 'the real loop'
}
texts_file() { # texts_file [flags...]: a Prompt #1 from the real text; sets PROMPT_FILE
  PROMPTS=$((PROMPTS + 1))
  PROMPT_FILE="$TMP/prompt$PROMPTS"
  "$PY" -I -B -S "$TMP/audit-texts.py" "$ORCH" ck "$PROMPT_FILE" "$@"
}
draft_texts() { # draft_texts [texts_file flags...]: drafted from those texts
  texts_file "$@"
  ar_file "$PROMPT_FILE" draft --planner claude-code
}
audit_names_a_missing_text() { # draft refuses a Prompt #1 that lacks a text, naming it
  with_orch
  draft_texts --drop d
  [ "$RC" -eq 3 ] && grep -qF 'lacks the mandatory text d of ORCHESTRATOR.md Step 4' <<<"$OUT"
}
audit_warns_over_the_limit() {
  with_orch
  draft_texts --context 9000
  grep -qF 'over the 8192 it should need' <<<"$OUT"
}
approve_shows_the_audit() { # draft tells the Orchestrator what surrounds the texts
  with_orch
  draft_texts --context 9000
  grep -qF 'agent-run: WARNING - Prompt #1: all 9 mandatory texts present, 9000 bytes of context' <<<"$OUT"
}
audit_finds_a_changed_repo() {
  with_orch
  draft_texts
  grep -qF 'all 9 mandatory texts present' <<<"$OUT"
}
note_tells_planners_to_decide() {
  ar_prompt "$PROMPT_ONE" draft --planner claude-code
  use_session "$(sid_of)"
  grep -qF 'Decide every implementation question yourself, and ask only about decisions that change requirements' "$SDIR/prompt1.md"
}
prompt2_audit_runs() {
  with_orch
  plans_ready
  draft2
  grep -qF 'Prompt #2: MISSING required words of m, m.1, n, t.2, v,' <<<"$OUT"
}
fetch_fixture() { # a new fixture with a bare origin
  new_fixture
  bare_origin
}
bare_origin() { # this fixture gets a bare origin its branch tracks
  BARE="$TMP/f$SEQ/remote.git"
  BRANCH="$(git -C "$FX" symbolic-ref --short HEAD)"
  git init -q --bare -b "$BRANCH" "$BARE"
  git -C "$FX" remote add origin "$BARE"
  git -C "$FX" push -q -u origin "$BRANCH" 2>/dev/null
}
remote_advances() { # remote_advances: another clone pushes one commit to origin
  local c="$TMP/f$SEQ/elsewhere"
  rm -rf -- "$c"
  git clone -q "$BARE" "$c" 2>/dev/null
  git -C "$c" config user.email fixture@example.invalid
  git -C "$c" config user.name fixture
  git -C "$c" -c core.hooksPath=/dev/null commit -q --allow-empty -m 'from elsewhere'
  git -C "$c" push -q origin "$BRANCH" 2>/dev/null
}
ssh_stub() { # ssh_stub <mode>: a stub ssh first on the PATH, which records how it ran
  cat >"$FH/.local/bin/ssh" <<'EOF'
#!/bin/sh
echo "$$" >"$HOME/ssh-pid"
printf '%s\n' "$@" >"$HOME/ssh-argv"
env >"$HOME/ssh-env"
case "$(cat "$HOME/ssh-mode")" in
  hang) exec sleep 300 ;;
  tty)
    if ( : </dev/tty ) 2>/dev/null; then echo opened >"$HOME/ssh-tty"; else echo none >"$HOME/ssh-tty"; fi
    ;;
esac
echo "stub: Permission denied (publickey)." >&2
exit 255
EOF
  chmod 755 "$FH/.local/bin/ssh"
  printf '%s\n' "$1" >"$FH/ssh-mode"
  git -C "$FX" remote set-url origin 'git@prism-fetch-ck:o/ck.git'
  git -C "$FX" remote set-url --push origin "$BARE"
}
fetch_has_option() { # fetch_has_option <option>: ssh was given it
  bare_origin
  ssh_stub fail
  ar fetch
  grep -qxF -- "$1" "$FH/ssh-argv"
}
batch_mode_held() { fetch_has_option BatchMode=yes; }
connect_timeout_held() { fetch_has_option ConnectTimeout=10; }
terminal_prompt_off() {
  bare_origin
  ssh_stub fail
  ar fetch
  grep -qxF 'GIT_TERMINAL_PROMPT=0' "$FH/ssh-env"
}
password_refused() {
  bare_origin
  git -C "$FX" remote set-url origin 'https://u:pw-canary-fd@127.0.0.1:1/x.git'
  git -C "$FX" remote set-url --push origin "$BARE"
  ar fetch
  [ "$RC" -eq 3 ] && ! grep -qF pw-canary-fd <<<"$OUT"
}
ssh_command_stays_out() { # core.sshCommand may not run: this fetch's options must stand
  bare_origin
  ssh_stub fail
  printf '#!/bin/sh\ntouch "$HOME/own-ssh-ran"\nexit 255\n' >"$FT/own-ssh"
  chmod 755 "$FT/own-ssh"
  git -C "$FX" config core.sshCommand "$FT/own-ssh"
  ar fetch
  [ ! -e "$FH/own-ssh-ran" ] && [ -e "$FH/ssh-argv" ]
}
askpass_stays_silent() { # a 401 may not reach core.askPass
  bare_origin
  printf '#!/bin/sh\ntouch "$HOME/askpass-ran"\necho secret\n' >"$FT/askpass"
  chmod 755 "$FT/askpass"
  git -C "$FX" config core.askPass "$FT/askpass"
  "$PY" -I -B -S "$TMP/http401.py" "$TMP/port$SEQ" &
  local server=$! tries=0
  while [ ! -s "$TMP/port$SEQ" ] && [ "$tries" -lt 100 ]; do
    sleep 0.05
    tries=$((tries + 1))
  done
  git -C "$FX" remote set-url origin "http://127.0.0.1:$(cat "$TMP/port$SEQ")/x.git"
  git -C "$FX" remote set-url --push origin "$BARE"
  ar fetch
  local rc="$RC"
  kill -9 "$server" 2>/dev/null
  wait "$server" 2>/dev/null
  [ "$rc" -eq 5 ] && [ ! -e "$FH/askpass-ran" ]
}
terminal_stays_out() { # under a pty, ssh still cannot open /dev/tty
  bare_origin
  ssh_stub tty
  ar_pty fetch
  [ "$(cat "$FH/ssh-tty" 2>/dev/null)" = none ]
}
stub_wait() { # stub_wait <pid> <word>: until that process's comm or argv0 is that word
  local tries=0
  while [ "$tries" -lt 200 ]; do
    if [ "$(cat "/proc/$1/comm" 2>/dev/null)" = "$2" ] || [ "$(tr '\0' '\n' <"/proc/$1/cmdline" 2>/dev/null | sed -n 1p)" = "$2" ]; then
      return 0
    fi
    sleep 0.02
    tries=$((tries + 1))
  done
  return 1
}
stub_script() { # stub_script <name>: a looping script of that name; sets STUB_PATH
  local dir="$FT/agents$RANDOM$RANDOM"
  mkdir -p "$dir"
  STUB_PATH="$dir/$1"
  printf '#!/bin/sh\nwhile :; do sleep 1; done\n' >"$STUB_PATH"
  chmod 755 "$STUB_PATH"
}
stub_agent() { # stub_agent <name> <cwd> [arg...]: an agent-named process there; sets STUB
  local name="$1" cwd="$2"
  shift 2
  stub_script "$name"
  (cd "$cwd" && exec "$STUB_PATH" "$@") </dev/null >/dev/null 2>&1 &
  STUB=$!
  STUBS="$STUBS $STUB"
  stub_wait "$STUB" "$name"
}
stub_as() { # stub_as <argv0> <cwd> <script name>: argv0 and a script as argv1, comm bash
  stub_script "$3"
  (cd "$2" && exec -a "$1" bash "$STUB_PATH") </dev/null >/dev/null 2>&1 &
  STUB=$!
  STUBS="$STUBS $STUB"
  stub_wait "$STUB" "$1"
}
stub_bwrapped() { # stub_bwrapped <name> <cwd>: in another mount namespace, with the cwd hidden
  stub_script "$1"
  bwrap --ro-bind / / --dev /dev --proc /proc --tmpfs "$2" --chdir "$2" "$STUB_PATH" </dev/null >/dev/null 2>&1 &
  STUB=$!
  STUBS="$STUBS $STUB"
  sleep 0.3
}
clear_stubs() {
  local p
  for p in $STUBS; do
    kill -9 "$p" 2>/dev/null
    wait "$p" 2>/dev/null
  done
  STUBS=""
  pkill -9 -f -- "$FT/agents" 2>/dev/null
}
scan_start() { # scan_start: a session here, started with no agent above the runner
  ar_prompt "$PROMPT_ONE" draft --planner claude-code
  use_session "$(sid_of)"
  ar_detached start "$SID"
  local out="$OUT" rc="$RC"
  wait_run
  OUT="$out"
  RC="$rc"
}
parent_agent() { # parent_agent <name>: a stub agent in the checkout that runs its arguments
  PARENT="$FT/parent$RANDOM/$1"
  mkdir -p "${PARENT%/*}"
  cat >"$PARENT" <<EOF
#!/bin/sh
cd "$FX" || exit 9
child="\$1"
shift
if [ "\$child" != none ]; then
  "\$child" </dev/null >/dev/null 2>&1 &
  child_pid=\$!
  sleep 0.3
fi
"\$@"
rc=\$?
[ "\$child" = none ] || kill -9 "\$child_pid" 2>/dev/null
exit \$rc
EOF
  chmod 755 "$PARENT"
}
start_under_agent() { # start_under_agent <child or none>: started by a stub agent in the checkout
  parent_agent claude
  ar_prompt "$PROMPT_ONE" draft --planner claude-code
  use_session "$(sid_of)"
  DETACHED=$((DETACHED + 1))
  OUT="$("$PY" -I -B -S "$TMP/detach.py" "$TMP/detached$DETACHED" "$PARENT" "$1" /usr/bin/env -i PATH="$FP" HOME="$FH" TMPDIR="$FT" LANG=C.UTF-8 PRISM_GUARD_DIR="$FG" "$PY" -I -B -S "$SCRIPT_UNDER" start "$SID" 2>&1 </dev/null)"
  RC=$?
  local out="$OUT" rc="$RC"
  wait_run
  OUT="$out"
  RC="$rc"
}
start_warns() {
  stub_agent codex "$FX"
  scan_start
  local found=1
  grep -qF "pid $STUB codex" <<<"$OUT" && found=0
  clear_stubs
  return "$found"
}
implement_warns() {
  plans_ready
  draft2
  ar_approve "$SID" prompt2
  developer_appends docs/d.md
  stub_agent codex "$FX"
  ar_detached implement "$SID"
  local found=1
  grep -qF "pid $STUB codex" <<<"$OUT" && found=0
  wait_run
  clear_stubs
  return "$found"
}
own_tree_stays_out() {
  stub_script codex
  local child="$STUB_PATH"
  start_under_agent "$child"
  ! grep -qF WARNING <<<"$OUT"
}
nano_stays_out() {
  stub_as nano "$FX" codex
  scan_start
  local found=0
  grep -qF WARNING <<<"$OUT" && found=1
  clear_stubs
  return "$found"
}
sibling_stays_out() {
  mkdir -p "${FX}2"
  stub_agent codex "${FX}2"
  scan_start
  local found=0
  grep -qF WARNING <<<"$OUT" && found=1
  clear_stubs
  return "$found"
}
node_is_named() {
  stub_as node "$FX" codex.js
  scan_start
  local found=1
  grep -qF "pid $STUB codex" <<<"$OUT" && found=0
  clear_stubs
  return "$found"
}

# BEGIN cases
{

# --- 00 shape ----------------------------------------------------------------------
# The targets check ran before the preflight, which printed every stale target, and the
# first case counts it (ADR-0040 section 9). A grep of this file for a helper name where
# a command starts, with comments and here-document bodies left out as bash leaves them,
# must count as many calls as the check saw.
targets_text() { # targets_text <file>: its lines as bash reads their commands, each comment and here-document body left out
  awk '
    function code(s,   i, c, q, out) {
      q = ""; out = ""
      for (i = 1; i <= length(s); i++) {
        c = substr(s, i, 1)
        if (q == "" && c == "#" && (i == 1 || substr(s, i - 1, 1) ~ /[[:space:];&|(]/)) break
        if (c == "\\" && q != "\047") { out = out c substr(s, i + 1, 1); i++; continue }
        if (q == "" && (c == "\047" || c == "\"")) q = c
        else if (c == q) q = ""
        out = out c
      }
      return out
    }
    tag != "" { line = $0; if (strip) sub(/^\t+/, "", line); if (line == tag) tag = ""; next }
    {
      text = code($0)
      print text
      if (match(text, /(^|[^<])<<-?[[:space:]]*["\047]?[A-Za-z_][A-Za-z_0-9]*/)) {
        head = substr(text, RSTART, RLENGTH)
        sub(/^[^<]?<</, "", head)
        strip = head ~ /^-/
        sub(/^-?[[:space:]]*["\047]?/, "", head)
        tag = head
      }
    }
  ' "$1"
}
targets_names="$(tr ' ' '\n' <<<"$TARGET_HELPERS" | cut -d: -f1 | paste -sd'|')"
targets_count() { # targets_count <file>: how many helper names start a command there, inside $(...), `...` or <(...) too
  targets_text "$1" | { grep -oE "(^|[;&|!({\`]|\\<then|\\<else|\\<do|\\<if)[[:space:]]*($targets_names)[[:space:]]" || true; } | wc -l
}
targets_rc=$TARGETS_RC
targets_seen="$(sed -n 's/^targets: \([0-9][0-9]*\) helper calls: .*/\1/p' <<<"$TARGETS_OUT")"
targets_grep="$(targets_count "${BASH_SOURCE[0]}")"
[ "$targets_rc" -eq 0 ] && [ -n "$targets_seen" ] && [ "$targets_seen" -eq "$targets_grep" ]
check "00g the targets check, run before the preflight: every sabotage target is in the file its helper edits, and it saw each helper call this file holds (${targets_seen:-none} of $targets_grep)" $?
[ -x "$HERE/orchestrator-gate-test.sh" ]
check "00a this self-test is executable" $?
"$PY" -I -B - "$TABLE_SRC" <<'PYEOF'
import sys, tomllib
tests = tomllib.load(open(sys.argv[1], "rb"))["self_tests"]
item = next(t for t in tests if t["name"] == "orchestrator")
sys.exit(0 if item.get("profile", "host") == "host" and item["argv"] == ["tools/prism/orchestrator-gate-test.sh"] else 1)
PYEOF
check "00b the table lists it, to run on the host" $?
if ! grep -nE '[^|]\| *grep +-[a-zA-Z]*q' "${BASH_SOURCE[0]}" | grep -vF 'grep -nE' >/dev/null; then
  pass "00c guard-scan: no pipeline into grep -q in this file"
else
  fail "00c guard-scan: no pipeline into grep -q in this file"
fi
new_fixture
ar --help
expect_rc "00d --help lists recommend" 0 "agent-run.py recommend TASK_TYPE"
says "00e --help lists self-tests" "agent-run.py self-tests"
says "00f --help lists --topic" "--topic TOPIC"
# 00h runs --check-targets as a human would, on a copy of this self-test beside a copy
# of the runner with one, then two, of the targets the check lists taken out. Each one
# taken out holds no other target and is held by none, so exactly those go stale.
TC="$TMP/targets/ck"
mkdir -p "$TC/tools/prism"
git -C "$TC" init -q .
cp "${BASH_SOURCE[0]}" "$TABLE_SRC" "$TC/tools/prism/"
: >"$TC/ORCHESTRATOR.md"
ln -s "$ROOT/.venv" "$TC/.venv"
check_targets "${BASH_SOURCE[0]}" "$SCRIPT_SRC" "$TABLE_SRC" list >"$TMP/targets/list"
"$PY" -I - "$TMP/targets/list" "$SCRIPT_SRC" "$TMP/targets" <<'PYEOF'
import json, sys
calls = [json.loads(line) for line in open(sys.argv[1], encoding="utf-8")]
runner = open(sys.argv[2], encoding="utf-8").read()
out = sys.argv[3]
present = [c for c in calls if c["file"] == "runner" and c["how"].startswith("checked")]
def gone(text, picked):
    for c in picked:
        text = text.replace(c["needle"], "@@ gone @@")
    return text
def alone(picked):
    text = gone(runner, picked)
    return all(c["needle"] in text for c in present if c not in picked)
first = next(c for c in present if alone([c]))
second = next(c for c in present if c["line"] != first["line"] and alone([first, c]))
open(f"{out}/one.py", "w", encoding="utf-8").write(gone(runner, [first]))
open(f"{out}/two.py", "w", encoding="utf-8").write(gone(runner, [first, second]))
open(f"{out}/lines", "w", encoding="utf-8").write(f"{first['line']} {first['case']}\n{second['line']}\n")
PYEOF
targets_made=$?
targets_run() { # targets_run <runner>: --check-targets on the copy, with that runner; sets OUT, RC
  cp "$1" "$TC/tools/prism/agent-run.py"
  OUT="$(env -i PATH=/usr/bin:/bin bash "$TC/tools/prism/orchestrator-gate-test.sh" --check-targets 2>&1 </dev/null)"
  RC=$?
}
first_named="$(sed -n 1p "$TMP/targets/lines" 2>/dev/null)"
first_line="${first_named%% *}"
second_line="$(sed -n 2p "$TMP/targets/lines" 2>/dev/null)"
targets_run "$SCRIPT_SRC"
clean_rc=$RC clean_out="$OUT"
targets_run "$TMP/targets/one.py"
one_rc=$RC one_out="$OUT"
targets_run "$TMP/targets/two.py"
# Each helper here makes a fresh copy, so an earlier call's to-text never counts: line 3
# is stale.
printf '%s\n' 'new_fixture' "mutate 'REAL_POLL_S = 2.0' 'chain-gone-b'" "mutate 'chain-gone-b' 'y'" >"$TMP/targets/chain.sh"
chain_out="$(check_targets "$TMP/targets/chain.sh" "$SCRIPT_SRC" "$TABLE_SRC")"
chain_rc=$?
[ "$targets_made" -eq 0 ] && [ "$clean_rc" -eq 0 ] && grep -qF ', 0 stale' <<<"$clean_out" \
  && [ "$one_rc" -eq 1 ] && [ "$(grep -c '^targets: stale target ' <<<"$one_out")" = 1 ] && grep -qF "targets: stale target at line $first_named " <<<"$one_out" \
  && [ "$RC" -eq 1 ] && [ "$(grep -c '^targets: stale target ' <<<"$OUT")" = 2 ] && grep -qF "targets: stale target at line $first_line " <<<"$OUT" && grep -qF "targets: stale target at line $second_line " <<<"$OUT" \
  && [ "$chain_rc" -eq 1 ] && [ "$(sed -n 's/^targets: stale target at line \([0-9]*\) .*/\1/p' <<<"$chain_out" | tr '\n' ' ')" = "3 " ] \
  && grep -qxF 'targets: 2 helper calls: 1 checked, 0 checked via a variable, 0 after an earlier edit, 0 dynamic, 0 no target, 1 stale' <<<"$chain_out"
check "00h --check-targets exits 0 on this tree, and 1 on a runner with one target gone, naming its line and case, or with two gone, naming both; a fresh copy never keeps an earlier edit" $?
# 00i: a helper called inside $(...), `...` or <(...) runs, so the check sees it and a
# stale target there is named (lines 1-3); the cross-check counts no helper name in a
# comment or a here-document body (lines 4-8), as bash runs none of them.
# The helper's name and the here-document's start are built, so this file holds neither.
nh=mutate hd='<''<EOF'
{
  printf '%s\n' "out=\"\$($nh 'nested-gone-a' x)\"" "out=\`$nh 'nested-gone-b' y\`" "cat <($nh 'nested-gone-c' z)"
  printf '%s\n' "# ($nh commented-a x" "echo 'a # b' # ; $nh commented-b y" "cat $hd" "; $nh inbody-a z" 'EOF'
  printf '%s\n' "$nh 'REAL_POLL_S = 2.0' 'kept'"
} >"$TMP/targets/nested.sh"
nested_out="$(check_targets "$TMP/targets/nested.sh" "$SCRIPT_SRC" "$TABLE_SRC")"
nested_rc=$?
[ "$nested_rc" -eq 1 ] && [ "$(sed -n 's/^targets: stale target at line \([0-9]*\) .*/\1/p' <<<"$nested_out" | tr '\n' ' ')" = "1 2 3 " ] \
  && grep -qxF 'targets: 4 helper calls: 1 checked, 0 checked via a variable, 0 after an earlier edit, 0 dynamic, 0 no target, 3 stale' <<<"$nested_out" \
  && [ "$(targets_count "$TMP/targets/nested.sh")" -eq 4 ]
check "00i a helper called inside \$(...), backticks or <(...) is checked and its stale target named, and the cross-check counts no helper name in a comment or a here-document body" $?
group_end 00

# --- 01 the real ORCHESTRATOR.md ----------------------------------------------------
line_is() { # line_is <case> <exact line>
  grep -qxF -- "$2" "$ORCH"
  check "$1" $?
}
line_is "01a text a" "        a. Prompt #1 must contain the text: \"Staying on the 'master' branch, review the README.md, AGENTS.md, and PRISM.md documents in the codebase to get an understanding of the system, and it's rules and guidelines.\""
line_is "01b text b" '        b. Prompt #1 must contain the text: "Use the appropriate information-gathering mechanisms to minimize context — the code graph for code queries (.venv/bin/python -I -B tools/prism/graph-query.py <context|impact|query> <arg> --repo <repo>; only exit 0 is an answer, and make graph-refresh cures a missing or stale index); the governs: YAML front-matter on each ADR to find only the ADRs that govern the modules you are touching; the files named in the task plus ripgrep; and the existing tools/prism/importlinter.ini (module-boundary fitness function) as the authoritative declaration of what is allowed where. Do NOT read the full codebase."'
line_is "01c text c" '        c. Prompt #1 must contain the text: "Do NOT MAKE ANY EDITS! Your task is to create and display a plan for the human developer to review."'
line_is "01d text d" '        d. Prompt #1 must contain the text: "Start by restating the deliverables in your own words. If your understanding differs from docs/ROADMAP.md, say so and stop."'
line_is "01e text e" "        e. Prompt #1 must contain the text: \"Display an 'Artifact Table' containing every file, module, config entry, route, doc, and test the plan would touch. One row per artifact. Each row cites the docs/ROADMAP.md line range that justifies it. Each row should be in a clean format: '| Artifact | New / Edited | Purpose | ROADMAP line(s) |' and be clean.\""
line_is "01f text f" '        f. Prompt #1 must contain the text: "Generate an Out-of-scope list if applicable. This should include things that came up but were NOT included, one concise sentence each."'
line_is "01g text g" '        g. Prompt #1 must contain the text: "Write custom test code as needed, such that all new functions/abilities can be programmatically tested via CLI."'
line_is "01h text h" '        h. Prompt #1 must contain the text: "STOP WHEN DONE, and wait for a human response before making ANY edits."'
line_is "01i step 7 is kept" "7. You will review each plan, compare them against one another, and against the repo's goals/methods."
line_is "01j step 9: the screen is the review" "9. The approval screen is the human's review. You decide which plan to follow, and any edits to it, without discussing them first: \`agent-run approve <id> prompt2\` shows the human which planners ran, what the chosen plan does and the files it touches."
line_is "01k step 11: one approval" "11. The human accepts or rejects the plan once, at \`agent-run approve <id> prompt2\`."
line_is "01l step 14 is kept" "14. You will review the output by itself to verify we have followed the rules/guidelines, avoided scope-creep, etc."
grep -qE '^    10\.1\. Judge the SESSION, not only the plan\.' "$ORCH"
check "01m step 10.1 is kept" $?
for label in i j k l m m.1 n t u v x y z aa ab ac; do
  grep -qE "^        ${label//./\\.}\. " "$ORCH"
  check "01n label $label is in its place" $?
done
grep -qE '^                t\.1 make verify green' "$ORCH" && grep -qE '^                t\.2 side-effect verification ritual' "$ORCH"
check "01o t.1 and t.2 are in their places" $?
! grep -qE '^ +w\. ' "$ORCH"
check "01p 16w, the fetch, is gone" $?
for gone in 'G:\' 'My Drive' 'Google Drive' 'PowerShell' 'Desktop Commander' 'ssh.exe' 'OpenSSH' 'ssh <' 'Windows' 'laptop' 'upload' 'llm-N' 'orchestrator_' 'push to remote'; do
  ! grep -qiF -- "$gone" "$ORCH"
  check "01q no step assumes: $gone" $?
done
"$PY" -I -B -S "$SCRIPT_SRC" --help >"$TMP/usage.txt" 2>&1
"$PY" -I -B - "$ORCH" "$TMP/usage.txt" <<'PYEOF'
import re, sys
doc, usage = open(sys.argv[1], encoding="utf-8").read(), open(sys.argv[2], encoding="utf-8").read()
verbs = set(re.findall(r"agent-run ([a-z][a-z0-9-]+)", doc))
real = set(re.findall(r"agent-run\.py ([a-z][a-z0-9-]+)", usage))
sys.exit(0 if verbs and verbs <= real else 1)
PYEOF
check "01r every agent-run verb it names is a real verb" $?
"$PY" -I -B - "$ORCH" "$TMP/usage.txt" <<'PYEOF'
import re, sys
doc, usage = open(sys.argv[1], encoding="utf-8").read(), open(sys.argv[2], encoding="utf-8").read()
flags = set()
for segment in re.findall(r"`agent-run [^`]*`", doc):
    flags |= set(re.findall(r"--[a-z][a-z0-9-]*", segment))
sys.exit(0 if flags and all(flag in usage for flag in flags) else 1)
PYEOF
check "01s every flag it gives agent-run is a real flag" $?
"$PY" -I -B - "$ORCH" "$SCRIPT_SRC" <<'PYEOF'
import ast, re, sys
doc, script = open(sys.argv[1], encoding="utf-8").read(), open(sys.argv[2], encoding="utf-8").read()
real = next(ast.literal_eval(node.value) for node in ast.parse(script).body
            if isinstance(node, ast.Assign) and getattr(node.targets[0], "id", "") == "TASK_TYPES")
step = next(line for line in doc[doc.index("This is the loop"):].splitlines() if line.startswith("1. "))
sys.exit(0 if tuple(re.findall(r"`([a-z]+)`", step.split("(", 1)[1].split(")", 1)[0])) == real else 1)
PYEOF
check "01t Step 1's task types are exactly the runner's" $?
"$PY" -I -B - "$ORCH" <<'PYEOF'
import sys
doc = open(sys.argv[1], encoding="utf-8").read()
loop = doc[doc.index("This is the loop"):]
order = ["`agent-run recommend", "`agent-run draft --planner", "`agent-run start", "`agent-run wait",
         "`agent-run draft-prompt2", "`agent-run screen <id> prompt2`", "`tools/prism/agent-run approve <id> prompt2`",
         "`agent-run implement", "`agent-run judge <id>`", "`agent-run close-draft <id>`",
         '"Close the cycle"', "`tools/prism/agent-run close <id>`", "`agent-run ci <id>`"]
at = 0
for token in order:
    at = loop.find(token, at)
    if at < 0:
        sys.exit(1)
PYEOF
check "01u the loop runs the runner's verbs in order" $?
"$PY" -I -B - "$ORCH" <<'PYEOF'
import re, sys
doc = open(sys.argv[1], encoding="utf-8").read()
human = doc[doc.index("Only the human does these"):doc.index("This is the loop")]
want = ["`tools/prism/agent-run approve <id> prompt2`", "`tools/prism/agent-run close <id>`",
        "`tools/prism/agent-run waive <id>`", "`tools/prism/agent-run sign <id> detect-only`", "~/.ssh/prism_approval",
        "`tools/prism/agent-run resume`", "`resume` never is",
        "No agent creates a receipt or an accept", "never ask for a code or a passphrase",
        "the exact command the runner printed, verbatim"]
gone = ["agent-run accept", "agent-run bookkeep", "agent-run push", "paste", "&&", "prompt1"]
sys.exit(0 if all(text in human for text in want) and not any(text in human for text in gone) else 1)
PYEOF
check "01v the human's steps are named as the human's alone, in the wrapper form, resume among them, and Prompt #1 is not one of them" $?
"$PY" -I -B - "$ORCH" <<'PYEOF'
import re, sys
doc = open(sys.argv[1], encoding="utf-8").read()
part = doc[doc.index("**The human's part.**"):doc.index("**When you ask the human.**")]
items = re.findall(r"(?m)^(\d)\. (.*)$", part)
want = [
    ("1", 'Says "read ORCHESTRATOR.md" in a fresh session.'),
    ("2", "Gives the request or the ROADMAP item."),
    ("3", "Approves the chosen plan once, in their own terminal, at `agent-run approve <id> prompt2`."),
    ("4", "Completes the cycle with `tools/prism/agent-run finish-local <id>` locally, `tools/prism/agent-run close <id>` for signed hosting, or human-reviewed bookkeeping and a manual push for optional unsigned hosting (Step 17)."),
]
tail = ("The one exception to the four: on a host with no bubblewrap, "
        "`tools/prism/agent-run waive <id>` and `tools/prism/agent-run sign <id> detect-only` are the human's too.")
sys.exit(0 if items == want and tail in part and "Until Session 1.40b" not in doc else 1)
PYEOF
check "01x the human's part is exactly four things, with no interim, and the one exception" $?
"$PY" -I -B - "$ORCH" <<'PYEOF'
import re, sys
doc = open(sys.argv[1], encoding="utf-8").read()
part = doc[doc.index("**When you ask the human.**"):doc.index("**Your final message.**")]
items = re.findall(r"(?m)^(\d)\. (.*)$", part)
want = [
    ("1", "A decision that changes requirements: scope, deliverables, priorities or cost."),
    ("2", "Part of the request or the ROADMAP line that a plan leaves out of scope."),
    ("3", "A stop you cannot recover from."),
]
sys.exit(0 if items == want and "Every other question is decided by the planners, or by you between their plans." in part else 1)
PYEOF
check "01y the Orchestrator asks the human in exactly three cases" $?
line_is "01z the final message is at most five lines" "**Your final message.** At most five lines, saying what changed from the human's point of view: what the commit does, whether every gate is green, and what the human does next. Once local completion is confirmed, or the optional hosted push has landed, and every applicable gate is green, including hosted CI exiting 0 or reporting no CI with exit 6 (Step 18), it ends with exactly \`Task done. What next?\` as its own last line. Any stop before that ends with a \`NOT DONE: <reason>.\` line, then what the human must do. Handing the human a step of their part is not a stop."
! grep -qF 'prompt1' "$ORCH"
check "01aa no Prompt #1 approval is named anywhere" $?
grep -qF 'its subject is exactly `Bookkeeping for session <id>`' "$ORCH" && grep -qF 'copied verbatim and never composed' "$ORCH" && grep -qF 'send your final message, at most five lines' "$ORCH"
check "01ab Steps 17 and 18: the bookkeeping commit, the block verbatim, then the final message" $?
"$PY" -I -B - "$ORCH" <<'PYEOF'
import sys
doc = open(sys.argv[1], encoding="utf-8").read()
step = next(line for line in doc.splitlines() if line.startswith("17. "))
local = step.index("For local mode, hand the human the printed")
manual = step.index("For hosting explicitly chosen without signing")
signed = step.index("For optional hosted signed acceptance only")
want = ["do not run or retry the printed `close` command",
        'docs/AGENT-REFERENCE.md "Optional unsigned hosted completion"',
        "A missing or failing key in signed mode is a stop, never an unsigned fallback"]
sys.exit(0 if local < manual < signed and all(text in step[manual:signed] for text in want) else 1)
PYEOF
check "01bc Step 17 separates local, chosen unsigned hosting and signed hosting without a missing-key downgrade" $?
"$PY" -I -B - "$ROOT/docs/AGENT-REFERENCE.md" <<'PYEOF'
import sys
doc = open(sys.argv[1], encoding="utf-8").read()
part = doc.split("## Optional unsigned hosted completion\n", 1)[1].split("\n## ", 1)[0]
want = ["only when the human explicitly chose", "Do not run or retry",
        "ledger-line.json` exactly once", "ledger/<repo>.jsonl", "pre-commit hook",
        "ordinary commit subject", "never use the reserved `Bookkeeping for session <id>` subject",
        "`make verify`", "`make secrets-history`", "`make deploy`", "without overrides",
        "The agent never makes that commit or push", "edits session receipts",
        "does not mark the session signed, accepted or", "closed"]
flat = " ".join(part.split())
sys.exit(0 if all(text in flat for text in want) else 1)
PYEOF
check "01bd unsigned hosted bookkeeping stays human-only, gated and outside the reserved signed-close subject" $?
"$PY" -I -B - "$ORCH" <<'PYEOF'
import sys
doc = open(sys.argv[1], encoding="utf-8").read()
step = next(line for line in doc.splitlines() if line.startswith("18. "))
want = ["For local mode", "For signed hosting", "For hosting explicitly chosen without signing",
        "ordinary commit subject", "never a runner-accepted or closed session",
        "For either hosted route, run `agent-run ci <id>`",
        "(pushed by hand, contains <commit>)", "it is not closed"]
sys.exit(0 if all(text in step for text in want) else 1)
PYEOF
check "01be Step 18 checks either hosted push without calling an unsigned hand-push a runner close" $?
grep -qF 'The table'"'"'s `[reviewer]` is on by default in every cycle: a fresh read-only reviewer reviews each commit against Prompt #2 after the hook, `make verify`, `make security` and the early check on changed self-test scripts and `agent-run` groups, before the self-test pass and before `make deploy` (ADR-0041, ADR-0063).' "$ORCH" && grep -qF 'a major may not be declined' "$ORCH" && grep -qF 'stops the cycle as `review_blocked`, as a review that cannot run stops it as `review_failed`' "$ORCH" && grep -qF 'Only a session approved under the schema-5 table, before 1.43b dropped it, has no review, and its record says `not_declared` (ADR-0036)' "$ORCH" && ! grep -qF 'Under a schema-5 table no review runs' "$ORCH"
check "01ac Step 13: the independent review, before the self-tests, its two stops, and on by default" $?
grep -qF 'Read its `## Review` section and report each decline with its reason, name every minor marked `category_major`, and name any open major, a review that did not run, and a review that is `switched_off`, `not_declared` or has `no record`: none of them reads as passed.' "$ORCH"
check "01ad Step 17: each decline is reported, each category_major minor named, and a review that did not pass is named" $?
grep -qF 'Only a finding the reviewer itself rates major goes back to the developer, within the same attempts, and a missing rating counts as major' "$ORCH" && grep -qF 'A minor is listed in report.md and the ledger and never goes back, marked `category_major` where its category would make it major.' "$ORCH" && grep -qF 'A review fix amends the commit and runs no self-test.' "$ORCH" && grep -qF 'a red self-test'"'"'s fix gets a review round of its own, then runs only what its own change selects plus the red ones' "$ORCH"
check "01ba Step 13: only the reviewer's own majors go back, minors are listed, and a review fix runs no self-test" $?
grep -qF 'the code with `-off` after it, which the screen'"'"'s one added line offers, approves with the review switched off for this session only. It is typed at the terminal and no flag can carry it (ADR-0041)' "$ORCH" && grep -qF 'A review the human switched off at approval does not run, and its record says `switched_off`.' "$ORCH" && grep -qF 'Quote its `Self-test pass` wall-time line to the human.' "$ORCH"
check "01bb the review switch is typed at approval only, its record says switched_off, and Step 17 quotes the pass's wall time" $?
"$PY" -I -B - "$ORCH" <<'PYEOF'
import sys
doc = open(sys.argv[1], encoding="utf-8").read()
part = doc[doc.index("**Your final message.**"):doc.index("These three rules bind every step below:")]
done = ("Once local completion is confirmed, or the optional hosted push has landed, "
        "and every applicable gate is green, including hosted CI exiting 0 or "
        "reporting no CI with exit 6 (Step 18), "
        "it ends with exactly `Task done. What next?` as its own last line.")
sys.exit(0 if done in part and doc.count("Task done. What next?") == 1 else 1)
PYEOF
check "01ac once the push has landed and every gate is green, the final message ends with exactly Task done. What next?" $?
"$PY" -I -B - "$ORCH" <<'PYEOF'
import sys
doc = open(sys.argv[1], encoding="utf-8").read()
part = doc[doc.index("**Your final message.**"):doc.index("These three rules bind every step below:")]
stop = "Any stop before that ends with a `NOT DONE: <reason>.` line, then what the human must do."
handoff = "Handing the human a step of their part is not a stop."
sys.exit(0 if stop in part and handoff in part and doc.count("NOT DONE") == 1 else 1)
PYEOF
check "01ad any stop before that ends with NOT DONE: <reason>. and then what the human must do" $?
"$PY" -I -B - "$ORCH" <<'PYEOF'
import re, sys
doc = open(sys.argv[1], encoding="utf-8").read()
rule = ("Hand over only lines the runner prints, one command per line, each at most 79 characters, "
        "never joined with `&&` and never continued with a trailing backslash.")
handed = re.findall(r"`(tools/prism/agent-run [^`]*)`", doc)
sid = "20261116-000000-abc123"
lines = [text.replace("<id>", sid) for text in handed]
ok = rule in doc and len(sid) == 22 and bool(handed)
ok = ok and all(len(line) <= 79 and "&&" not in line and not line.endswith("\\") for line in lines)
ok = ok and {"tools/prism/agent-run close <id>", "tools/prism/agent-run approve <id> prompt2"} <= set(handed)
sys.exit(0 if ok else 1)
PYEOF
check "01ae every command it hands the human is in the wrapper form and, with a 22-character id, at most 79 characters" $?
"$PY" -I -B - "$ORCH" <<'PYEOF'
import re, sys
lines = open(sys.argv[1], encoding="utf-8").read().splitlines()
named = [line for line in lines if re.search(r"Claude|Codex|OpenCode|Gemini|Antigravity", line)]
sys.exit(0 if len(named) == 1 and named[0].lstrip().startswith("z. ") else 1)
PYEOF
check "01w vendor-neutral: only step z's browser example names an agent" $?
grep -qF 'every `Session` line in docs/ROADMAP.md with no `Completed`, `Completed by LLM`, or `Completed with autonomous LLM` stamp, top to bottom.' "$ORCH" \
  && grep -qF 'It stamps the item `Completed with autonomous LLM` and commits the ROADMAP stamp and ledger line through the hook, with no signature and no push, and the next item starts on top of it.' "$ORCH" \
  && grep -qF '(it stamps `Completed by LLM` for a human-approved session and `Completed with autonomous LLM` for an autonomous run; plain `Completed` is reserved for work a human did and is never written by the runner)' "$ORCH"
check "01bf ORCHESTRATOR.md names all three ROADMAP provenance stamps" $?
group_end 01

# --- 02 recommend -------------------------------------------------------------------
new_fixture
ar recommend tool
expect_rc "02a an empty ledger still answers" 0 "tool: no history (0 judged plans"
says "02b it says the jsonl is absent" "ledger/ck.jsonl: absent (bookkeep writes it), so 0 judged plans"
says "02c a cold start spreads as far as runs without queueing" "4 planners: spread as widely as possible up to what runs without queueing: anthropic 2 + openai 2"
says "02d first the first agent's first model and effort" "  1 claude-code claude-opus-5-5 xhigh (spread, 0 of 0 runs delivered, 0 judged)"
says "02e then the next agent" "  2 codex gpt-6.1-sol xhigh (spread, 0 of 0 runs delivered, 0 judged)"
says "02f then each agent's next model and effort" "  3 claude-code claude-sonnet-5-5 high (spread, 0 of 0 runs delivered, 0 judged)"
says "02g and so on" "  4 codex gpt-6.1-terra high (spread, 0 of 0 runs delivered, 0 judged)"
says "02h it prints the flags draft takes" "draft with: --task-type tool --planner claude-code,model=claude-opus-5-5,effort=xhigh --planner codex,model=gpt-6.1-sol,effort=xhigh"
says "02i an agent with a login that is never known is left out, saying why" "not counted: opencode: login unknown, which never counts as ok; add it by hand with --planner opencode"
says "02j a disabled agent is left out, saying why" "not counted: antigravity: disabled"
first_out="$OUT"
ar recommend tool
[ "$OUT" = "$first_out" ]
check "02k the answer is deterministic" $?
[ -z "$(tree_of)" ] && [ ! -e "$FX/.prism" ]
check "02l it writes nothing: no session, no lock, no change" $?

new_fixture
set_conf codex 'LOGIN_EXIT=1'
ar recommend tool
says "02m a logged-out agent is left out" "not counted: codex: not logged in"
says "02n the spread narrows to what is left" "2 planners: spread as widely as possible up to what runs without queueing: anthropic 2"
new_fixture
rm "$FH/.npm-global/bin/codex"
ar recommend tool
says "02o an agent not installed is left out" "not counted: codex: not installed"
new_fixture
set_conf codex 'HELP_DROP=--json'
ar recommend tool
says "02p flag drift is left out" "not counted: codex: flag drift"
new_fixture
set_conf codex 'LOGIN_EXIT=1'
set_conf claude-code 'LOGIN_EXIT=1'
ar recommend tool
expect_rc "02q no usable agent refuses" 3 "no installed, logged-in agent"

new_fixture
cat >"$FX/ledger/ck.md" <<'EOF'
# Ck Session Ledger

2026-11-05 - Session 1.35 - Claude Opus 5.5 xhigh (most in-depth, chosen, impl: rework: 2) - Codex GPT 6.1 Sol medium
2026-11-05 - Session 1.36 - Claude Opus 5.5 xhigh (most in-depth, chosen, impl: rework: 1) - Codex GPT 6.1 Sol medium
2026-11-05 - Session 1.37 - Claude Opus 5.5 xhigh (most in-depth, chosen, impl: clean) - Codex GPT 6.1 Sol xhigh
2026-11-05 - Session 1.38 - Claude Opus 5.5 xhigh (errors: 1, chosen, impl: clean) - Codex GPT 6.1 Sol xhigh
EOF
ar recommend tool
says "02r the .md is read in its own format, with its denominators" "Claude Opus 5.5 xhigh: 4 plans, 1 errors, 3 most in-depth, 4 chosen; of 4 implemented: 2 clean, 2 rework (3 defects)"
says "02s it is counted by session and plan" "ledger/ck.md: 4 sessions, 8 plans."
says "02t it says why it is never ranked" "written by a reviewer who knew the model"
says "02u so the .md alone is still no history" "tool: no history"
lacks "02v and nothing leads" "leads tool"

new_fixture
rows 3 tool runner claude-code:claude-opus-5-5:xhigh:4:2:0 codex:gpt-6.1-sol:xhigh:2:1:1
ar recommend tool runner
says "02w thin history is called too thin, with its sample size" "tool + runner: too thin (6 judged plans across 2 agent/model/effort cells, need 5 in each of 2)"
says "02x a thin cell says so" "n=3 (too thin)"
says "02y it widens, and says so" "runner, any task type (widened): too thin"
lacks "02z a thin group has no leader" "(leads"
says "02aa a thin spread takes the least-tried first" "  1 claude-code claude-opus-5-5 high (spread, 0 of 0 runs delivered, 0 judged)"

new_fixture
rows 5 tool - claude-code:claude-opus-5-5:xhigh:6:3:0 codex:gpt-6.1-sol:xhigh:2:1:1
ar recommend tool
says "02ab exactly the bar, 5 plans in each of 2 cells, is ranked" "tool: ranked (10 judged plans"
says "02ac the best mean leads, with a spread planner beside it" "  1 claude-code claude-opus-5-5 xhigh (leads tool)"

new_fixture
topic_decides
expect_rc "02ad a rich ledger answers" 0
says "02ae a non-winning model leads its topic" "  1 codex gpt-6.1-sol xhigh (leads sandbox)"
says "02af the task type's own winner stays beside it" "  2 claude-code claude-opus-5-5 xhigh (leads tool)"
says "02ag then a spread planner" "  3 claude-code claude-sonnet-5-5 medium (spread, 0 of 0 runs delivered, 0 judged)"
ar recommend tool
says "02ah with no topic, the overall winner leads" "  1 claude-code claude-opus-5-5 xhigh (leads tool)"
lacks "02ai and the topic's leader does not" "(leads sandbox)"
rows 6 docs ledger claude-code:claude-opus-5-5:xhigh:1:1:0 codex:gpt-6.1-sol:xhigh:9:9:0
ar recommend tool ledger
says "02aj a topic thin for this task type widens to any task type" "ledger, any task type (widened): ranked"
says "02ak and the wider group can still lead" "(leads ledger)"
set_conf codex 'LOGIN_EXIT=1'
ar recommend tool sandbox
says "02al a leader who cannot run now gives way to the next" "  1 claude-code claude-sonnet-5-5 high (leads sandbox)"

new_fixture
rows 2 tool - claude-code:claude-opus-5-5:xhigh:null
ar recommend tool
says "02am an unjudged plan is shown and not counted" "tool: no history (0 judged plans across 0 agent/model/effort cells, need 5 in each of 2, 2 unjudged)"
new_fixture
"$PY" -I -B - "$LEDGER" <<'PYEOF'
import json, sys
planner = {"agent": "codex", "requested": {"model": "asked", "effort": "low"}, "reported": {"model": "told", "effort": "high"},
           "judge": {"adopted": 1, "unique_findings": 1, "errors": 0}}
open(sys.argv[1], "w").write(json.dumps({"v": 1, "task_type": "tool", "planners": [planner]}) + "\n")
PYEOF
ar recommend tool
says "02an what the agent reported wins over what was asked" "codex told high: n=1"
new_fixture
bad_ledger_refused
check "02ao a line that is not JSON refuses the answer, naming the line" $?
printf '{"v":2,"planners":[]}\n' >"$LEDGER"
ar recommend tool
expect_rc "02ap an unknown version refuses" 3 "ck.jsonl line 1 is not a version 1 entry"
printf '{"v":1,"planners":[{"agent":"x","judge":{"adopted":-1,"unique_findings":0,"errors":0}}]}\n' >"$LEDGER"
ar recommend tool
expect_rc "02aq a bad judge count refuses" 3 "judge.adopted must be a count"
: >"$LEDGER"
ar recommend tool --planners 2
says "02ar --planners overrides" "2 planners: as asked with --planners"
ar recommend tool --planners 0
expect_rc "02as --planners 0 is a bad flag" 2
ar recommend tool --planners 17
expect_rc "02at --planners 17 is a bad flag" 2
ar recommend chore
expect_rc "02au an unknown task type is a bad flag" 2
ar recommend tool nonsense
expect_rc "02av an unknown topic is a bad flag, naming the list" 2 "not in [recommend] topics: approvals ci"
ar recommend tool runner runner
expect_rc "02aw a repeated topic is a bad flag" 2 "a topic is repeated"
trace="$TMP/rec-trace"
strace -f -qq -v -s 4096 -e trace=execve -o "$trace" env -i PATH="$FP" HOME="$FH" TMPDIR="$FT" LANG=C.UTF-8 PRISM_GUARD_DIR="$FG" "$PY" -I -B -S "$SCRIPT_UNDER" recommend tool >/dev/null 2>&1
execs="$(grep -E 'execve\("[^"]*/(claude|codex|opencode|codex\.js)", ' "$trace")"
allowed='"--version"|"--help"|"auth", "status"|"login", "status"'
[ -n "$execs" ] && ! grep -vE "$allowed" <<<"$execs" >/dev/null
check "02ax it calls no model: each agent exec is a version, help or login check" $?
new_fixture
rm "$FX/ledger/ck.jsonl" 2>/dev/null
repo_name="$(basename "$ROOT")"
cp "$ROOT/ledger/$repo_name.md" "$FX/ledger/ck.md"
ar recommend tool
expect_rc "02ay the real ledger reads" 0 "ledger/ck.md: "
# ledger_counts <ledger>: 0 when recommend printed a session count for ledger/ck.md and it
# equals the ledger's dated lines, every line that starts with a date. A new copy's
# ledger is its title alone, so 0 is an answer (ROADMAP Session 1.48, ADR-0043).
ledger_counts() {
  local read
  read="$(sed -n 's/^recommend: ledger\/ck\.md: \([0-9]*\) sessions.*/\1/p' <<<"$OUT")"
  [ -n "$read" ] && [ "$read" -eq "$(grep -cE '^[0-9]{4}-[0-9]{2}-[0-9]{2}' "$1")" ]
}
ledger_counts "$ROOT/ledger/$repo_name.md"
check "02az and every one of its dated lines counts as a session" $?
printf '# ck Session Ledger\n' >"$FX/ledger/ck.md"
ar recommend tool
[ "$RC" -eq 0 ] && grep -qF 'recommend: ledger/ck.md: 0 sessions, ' <<<"$OUT" && ledger_counts "$FX/ledger/ck.md"
check "02bc a ledger that is its title alone, as a new copy's is: 0 sessions, and 0 equals its 0 dated lines" $?
{
  printf '# ck Session Ledger\n\n'
  printf '%s\n' '2026-11-01 - Session 1.01 - Agent A (chosen)' 'A note the human wrote between lines.' \
    '2026-11-02 - Session 1.02 - Agent A - Agent B (chosen)' '' '2026-11-03 - Session 1.03a - Agent B (chosen, impl: clean)'
} >"$FX/ledger/ck.md"
ar recommend tool
[ "$RC" -eq 0 ] && grep -qF 'recommend: ledger/ck.md: 3 sessions, 4 plans.' <<<"$OUT" && ledger_counts "$FX/ledger/ck.md"
check "02bd a mixed ledger: its three dated lines are three sessions, and its title, a note and a blank line none" $?
printf '%s\n' '2026-11-04 - a dated line that is no session line' >>"$FX/ledger/ck.md"
ar recommend tool
[ "$RC" -eq 0 ] && grep -qF 'recommend: ledger/ck.md: 3 sessions, ' <<<"$OUT" && ! ledger_counts "$FX/ledger/ck.md"
check "02be sabotage: a dated line the runner does not count as a session turns the 02az comparison red" $?
# OpenCode's login from its loopback provider (ADR-0040): up, recommend counts it; down,
# it is not logged in. The stub provider answers GET <baseURL>/models.
cat >"$TMP/provider.py" <<'PYEOF'
import http.server, sys
status, body = int(sys.argv[1]), b'{"object":"list","data":[{"id":"m","object":"model"}]}'
class H(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        self.send_response(status)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)
    def log_message(self, *a):
        pass
s = http.server.HTTPServer(("127.0.0.1", 0), H)
print(s.server_address[1], flush=True)
s.serve_forever()
PYEOF
new_fixture
: >"$TMP/prov-port"
"$PY" -I "$TMP/provider.py" 200 >"$TMP/prov-port" 2>/dev/null &
prov_pid=$!
tries=0
while [ ! -s "$TMP/prov-port" ] && [ "$tries" -lt 100 ]; do sleep 0.05; tries=$((tries + 1)); done
"$PY" -I -c 'import json,sys
print(json.dumps({"provider": {"local": {"options": {"baseURL": "http://127.0.0.1:%s/v1" % sys.argv[1]}}}}))' "$(head -1 "$TMP/prov-port")" >"$FH/.config/opencode/opencode.json"
ar recommend tool
[ "$RC" -eq 0 ] && ! grep -qF 'not counted: opencode' <<<"$OUT" && grep -qF ' opencode (its default model) (its default effort) (spread' <<<"$OUT"
check "02ba with its loopback provider up, recommend counts OpenCode" $?
kill "$prov_pid" 2>/dev/null
wait "$prov_pid" 2>/dev/null
ar recommend tool
[ "$RC" -eq 0 ] && grep -qF 'not counted: opencode: not logged in' <<<"$OUT"
check "02bb with it down, recommend leaves OpenCode out as not logged in" $?
# Every started run counts as tried, a plan or none, so a cell that keeps delivering none
# is no longer picked first; a crashed one counts too, and a stopped run and one whose
# sandbox never started the agent are not (ADR-0044). Each cell here has four runs with
# no plan, but claude-opus-5-5 high, with three started runs, whose one plan was judged.
new_fixture
"$PY" -I -B - "$LEDGER" "$FX/tools/prism/agents.toml" <<'PYEOF'
import json, sys, tomllib
table = tomllib.load(open(sys.argv[2], "rb"))["agents"]
def p(agent, model, effort, status, judged=False):
    return {"agent": agent, "requested": {"model": model, "effort": effort}, "reported": {"model": None, "effort": None}, "status": status,
            "usable": status == "ok", "judge": {"adopted": 1, "unique_findings": 1, "errors": 0} if judged else None}
lines = []
for agent in ("claude-code", "codex"):
    for model in table[agent]["models"]:
        for effort in table[agent]["efforts"]:
            if (agent, model, effort) == ("claude-code", "claude-opus-5-5", "high"):
                runs = [p(agent, model, effort, s) for s in ("cut_off", "stopped", "crashed", "sandbox_failed")] + [p(agent, model, effort, "ok", True)]
            else:
                runs = [p(agent, model, effort, s) for s in ("over_budget", "over_budget", "timed_out", "timed_out")]
            lines.append({"v": 1, "task_type": "tool", "planners": runs})
open(sys.argv[1], "w").write("".join(json.dumps(line) + "\n" for line in lines))
PYEOF
ar recommend tool
says "02bf the least-tried cell goes first, each started run counted, cut off and crashed too, the stopped one and the one whose sandbox failed not, with its plans delivered and judged" "  1 claude-code claude-opus-5-5 high (spread, 1 of 3 runs delivered, 1 judged)"
says "02bg a cell whose four started runs delivered no plan says so" "  2 codex gpt-6.1-sol xhigh (spread, 0 of 4 runs delivered, 0 judged)"
lacks "02bh and the cell that tops the table, with no judged plan, no longer goes first" "  1 claude-code claude-opus-5-5 xhigh"
group_end 02

# --- 03 the whole loop, from a ROADMAP item -----------------------------------------
new_impl_fixture
printf 'Session 9.99 - A fixture line\n' >"$FX/docs/ROADMAP.md"
commit_fx
locked_key
# Step 3.1: the Orchestrator takes its planners from recommend.
ar recommend tool runner
flags="$(sed -n 's/^recommend: draft with: //p' <<<"$OUT")"
[ -n "$flags" ]
check "03a Step 3.1: recommend gives the flags for draft" $?
# Step 5: draft runs nothing.
read -r -a flag_words <<<"$flags"
ar_prompt "$PROMPT_ONE" draft "${flag_words[@]}" --roadmap-item 9.99
use_session "$(sid_of)"
DRAFT_OUT="$OUT"
[ "$RC" -eq 0 ] && [ "$(sfield phase)" = '"drafted"' ] && [ ! -s "$SDIR/planners/1-claude-code/stderr.log" ]
check "03b Step 5: draft records and runs nothing" $?
"$PY" -I -B - "$SDIR/state.json" <<'PYEOF'
import json, sys
s = json.load(open(sys.argv[1]))
want = [("claude-code", "claude-opus-5-5", "xhigh"), ("codex", "gpt-6.1-sol", "xhigh"), ("claude-code", "claude-sonnet-5-5", "high"), ("codex", "gpt-6.1-terra", "high")]
got = [(p["agent"], p["requested"]["model"], p["requested"]["effort"]) for p in s["planners"]]
sys.exit(0 if got == want and s["task_type"] == "tool" and s["topics"] == ["runner"] and s["roadmap_item"] == "9.99" else 1)
PYEOF
check "03c what recommend said is what was drafted, with its classification" $?
ar_notty approve "$SID" prompt1
expect_rc "03d Step 5: Prompt #1 takes no approval, and asking for one is a bad flag" 2 "needs no approval (ADR-0029)"
[ -z "$(ls -A "$SDIR/approvals")" ] && grep -qxF "classification task_type=tool topics=runner roadmap_item=9.99 request_sha256=-" "$SDIR/prompt1-binding.txt"
check "03e no approval exists, and the binding holds the classification" $?
grep -qxF "tools/prism/agent-run start $SID" <<<"$DRAFT_OUT" && grep -qF 'agent-run: scope ROADMAP item 9.99' <<<"$DRAFT_OUT"
check "03f draft hands the Orchestrator the start command and the scope source" $?
ar_notty start "$SID"
expect_rc "03g Step 5: the Orchestrator starts it, with no terminal" 0
wait_run
expect_rc "03h and waits: a usable plan" 0
[ "$(sfield phase)" = '"plans_ready"' ] && [ -s "$SDIR/planners/1-claude-code/plan.md" ]
check "03i Step 6: the plans are collected" $?
# Steps 7-12: the comparison, Prompt #2, its one approval.
printf 'Planner 1 measured most.\n' >"$TMP/comparison"
draft2 --comparison "$TMP/comparison"
expect_rc "03j Step 12: draft-prompt2 takes the summary and the comparison" 0
cmp -s "$TMP/comparison" "$SDIR/comparison.md" && grep -qF '## The chosen plan' "$SDIR/prompt2.md" && grep -qF 'plan text from the stub' "$SDIR/prompt2.md"
check "03k the reasoning is saved, and Prompt #2 carries the chosen plan" $?
ar_notty screen "$SID" prompt2
expect_rc "03l Step 12: the Orchestrator checks the screen, with no terminal" 0 "Does: Appends one line to docs/d.md."
ar_notty approve "$SID" prompt2
expect_rc "03m an agent cannot approve Prompt #2" 3 "needs a terminal"
ar_approve "$SID" prompt2
expect_rc "03n the human approves the plan, once" 0
# Step 13: the runner does the rest.
developer_appends docs/d.md
ar implement "$SID"
wait_run
expect_rc "03o Step 13: implement ends reported, every gate green" 0
"$PY" -I -B - "$SDIR/events.jsonl" <<'PYEOF'
import json, sys
names = [json.loads(line)["event"] for line in open(sys.argv[1])]
approvals = [name for name in names if name.endswith("_approved")]
sys.exit(0 if approvals == ["prompt2_approved"] and names.index("prompt2_approved") < names.index("reported") else 1)
PYEOF
check "03p the whole cycle held exactly one approval before the end, and it was Prompt #2's" $?
# Steps 14-16: the judge, then the close draft with the ROADMAP stamp.
close_ready
"$PY" -I -B - "$SDIR/close/ledger-line.json" "$SDIR/close/roadmap-change.txt" <<'PYEOF'
import json, sys
line = json.loads(open(sys.argv[1]).read())
change = open(sys.argv[2]).read()
ok = line["task_type"] == "tool" and line["topics"] == ["runner"] and line["roadmap"] == "9.99" and line["gates"]["selection"] is False
ok = ok and line["judge"]["outcome"] == "scored" and "+Session 9.99 - Completed by LLM " in change
sys.exit(0 if ok else 1)
PYEOF
check "03q the judge and close-draft: the final line carries the classification and the stamp" $?
# Step 17: nothing leaves until the human runs the one command close-draft's block holds.
[ "$(git -C "$BARE" log -1 --format=%s "$BRANCH")" = 'the approval key has a passphrase' ]
check "03r Step 15: nothing has left the machine yet" $?
close_block not-the-passphrase
[ "$RC" -eq 3 ] && [ "$(git -C "$BARE" log -1 --format=%s "$BRANCH")" = 'the approval key has a passphrase' ] && ! grep -qF 'pushed session' <<<"$OUT" && grep -qxF "tools/prism/agent-run close $SID" <<<"$OUT"
check "03s Step 17: a wrong passphrase stops the close at sign, nothing is pushed, and it prints the same command again" $?
close_block throwaway-passphrase
expect_rc "03t Step 17: the one command, run again with the passphrase, accepts, signs, bookkeeps and pushes" 0 "pushed session"
[ "$(git -C "$BARE" rev-parse "$BRANCH")" = "$(git -C "$FX" rev-parse HEAD)" ] && [ "$(git -C "$BARE" log -1 --format=%s "$BRANCH")" = "Bookkeeping for session $SID" ] && grep -q '^Session 9.99 - Completed by LLM ' <<<"$(git -C "$BARE" show "$BRANCH:docs/ROADMAP.md")"
check "03u and both commits reached the remote, the ROADMAP stamped" $?
git -C "$FX" remote set-url --push origin git@github.com:owner/repo.git
ar ci "$SID"
expect_rc "03v Step 18: ci names the missing read-only credential, and reports nothing as green" 3 "no CI token"
group_end 03

# --- 04 the whole loop, from request.md, with no ROADMAP ----------------------------
new_impl_fixture
[ ! -e "$FX/docs/ROADMAP.md" ]
check "04a this repo has no ROADMAP" $?
printf 'Add a fixture.\n\nIt has ```backticks``` and ````more````.\n' >"$TMP/request-walk"
ar_prompt "$PROMPT_ONE" draft --planner claude-code --task-type feature --topic docs --request "$TMP/request-walk"
use_session "$(sid_of)"
expect_rc "04b draft takes the request" 0
cmp -s "$TMP/request-walk" "$SDIR/request.md"
check "04c request.md is the human's bytes" $?
grep -qF '## request.md' "$SDIR/prompt1.md" && grep -qxF '1: Add a fixture.' "$SDIR/prompt1.md" && grep -qxF '3: It has ```backticks``` and ````more````.' "$SDIR/prompt1.md"
check "04d Prompt #1 carries it, numbered, because a planner cannot read .prism/" $?
grep -qxF '`````text' "$SDIR/prompt1.md"
check "04e its fence is longer than any run of backticks in it" $?
"$PY" -I -B - "$SDIR/prompt1.md" "$PROMPT_ONE" <<'PYEOF'
import sys
text = open(sys.argv[1], encoding="utf-8").read()
sys.exit(0 if text.index(sys.argv[2]) < text.index("## request.md") < text.index("## Questions for the human") else 1)
PYEOF
check "04f it comes after the prompt and before the headless note" $?
says "04g draft shows the scope source" "agent-run: scope request.md "
ar start "$SID"
expect_rc "04h start runs it with no approval" 0 "started session"
wait_run
expect_rc "04i the planner runs" 0
want_sum="$(sha256sum <"$SDIR/prompt1.md" | cut -d' ' -f1)"
grep -qF "stub-stdin-sha256: $want_sum" "$SDIR/planners/1-claude-code/stderr.log"
check "04j the planner received exactly those bytes" $?
draft2
ar_approve "$SID" prompt2
developer_appends docs/d.md
ar implement "$SID"
wait_run
expect_rc "04k it reaches a report with no ROADMAP at all" 0
accept_and_sign
ar push "$SID"
expect_rc "04l and pushes" 0
group_end 04

# --- 05 a thin-history spread, into a real run --------------------------------------
new_fixture
rows 3 tool runner claude-code:claude-opus-5-5:xhigh:4:2:0 codex:gpt-6.1-sol:xhigh:2:1:1
ar recommend tool runner
says "05a thin history says too thin" "too thin"
flags="$(sed -n 's/^recommend: draft with: //p' <<<"$OUT")"
read -r -a flag_words <<<"$flags"
ar_prompt "$PROMPT_ONE" draft "${flag_words[@]}"
use_session "$(sid_of)"
expect_rc "05b its spread drafts as it stands" 0
ar start "$SID"
wait_run
expect_rc "05c and runs" 0
"$PY" -I -B - "$SDIR/state.json" <<'PYEOF'
import json, sys
s = json.load(open(sys.argv[1]))
sys.exit(0 if len(s["planners"]) == 4 and all(p["status"] == "ok" for p in s["planners"]) else 1)
PYEOF
check "05d all four planners end ok" $?
"$PY" -I -B - "$SDIR/state.json" <<'PYEOF'
import json, sys
s = json.load(open(sys.argv[1]))
cells = {(p["agent"], p["requested"]["model"], p["requested"]["effort"]) for p in s["planners"]}
agents = {p["agent"] for p in s["planners"]}
models = {p["requested"]["model"] for p in s["planners"]}
sys.exit(0 if len(cells) == 4 and len(agents) == 2 and len(models) == 4 else 1)
PYEOF
check "05e as wide as it can be: two agents, four models, no repeats" $?
group_end 05

# --- 06 refusals, each with a sabotage ----------------------------------------------
new_impl_fixture
approve_needs_terminal
check "06a approve needs a terminal" $?
sabotage_impl "06b sabotage: approve with no terminal check" 'tty = os.open("/dev/tty", os.O_RDWR | os.O_NOCTTY)' 'tty = os.open("/dev/null", os.O_RDWR | os.O_NOCTTY)' approve_needs_terminal
new_fixture
forged_receipt_refused
check "06c a binding draft did not record is refused" $?
sabotage "06d sabotage: no check of draft's record" 'if hashlib.sha256(data).hexdigest() != binding_digest(state):' 'if False:' forged_receipt_refused
new_fixture
missing_receipt_refused
check "06e start with no binding is refused" $?
sabotage "06f sabotage: a missing binding reads as empty" 'raise ReceiptRefused(missing) from None' 'return b""' missing_receipt_refused
new_impl_fixture
unsigned_push_refused
check "06g push with no signature is refused, and nothing reaches the remote" $?
sabotage_impl "06h sabotage: a missing signature passes" $'raise ReceiptRefused(\n            "no signature: the human has not signed it. Nothing was pushed"\n        ) from None' 'return "x", "y"' unsigned_push_refused
new_impl_fixture
self_signed_push_refused
check "06i a signature from a key the agent made is refused" $?
sabotage_impl "06j sabotage: a bad signature passes" $'if done.returncode != 0:\n        raise ReceiptRefused(\n            "bad signature: it does not verify' $'if False:\n        raise ReceiptRefused(\n            "bad signature: it does not verify' self_signed_push_refused
new_fixture
roadmap_no_file_refused
check "06k --roadmap-item with no ROADMAP is refused" $?
sabotage "06l sabotage: no ROADMAP passes" 'return "this repo has no docs/ROADMAP.md to find it in: use --request"' 'return None' roadmap_no_file_refused
new_fixture
roadmap_no_match_refused
check "06m --roadmap-item matching no line is refused" $?
sabotage "06n sabotage: any count of lines passes" 'if count != 1:' 'if False:' roadmap_no_match_refused
new_fixture
printf 'Session 9.99 - one\nSession 9.99 - two\n' >"$FX/docs/ROADMAP.md"
ar_prompt "$PROMPT_ONE" draft --planner claude-code --roadmap-item 9.99
expect_rc "06o --roadmap-item matching two lines is refused" 3 "has 2 lines"
new_fixture
unknown_type_refused
check "06p an unknown --task-type is a bad flag" $?
sabotage "06q sabotage: any --task-type passes" 'elif flag == "--task-type" and value in TASK_TYPES:' 'elif flag == "--task-type":' unknown_type_refused
new_fixture
unknown_topic_refused
check "06r an unknown --topic is a bad flag, naming the list" $?
sabotage "06s sabotage: any --topic passes" 'if topic not in table.recommend.topics:' 'if False:' unknown_topic_refused
sabotage "06t sabotage: a bad ledger line is skipped" 'raise Refused(f"{NAME}: FAIL - {where} is not JSON") from None' 'continue' bad_ledger_refused
sabotage "06u sabotage: one sufficient cell is ranked" 'if len(enough) < rules.min_ranked_cells:' 'if False:' one_cell_stays_thin
sabotage "06v sabotage: an unknown login counts" 'if health.login != "ok":' 'if False:' unknown_login_not_counted
sabotage "06w sabotage: a logged-out agent counts" 'if health.login == "no":' 'if False:' no_login_not_counted
sabotage "06x sabotage: the topic is ignored" 'if topic is not None and topic not in as_list(row.get("topics")):' 'if False:' topic_decides

# Prompt #1's binding holds request.md, task_type, topics and roadmap_item. request.md
# sits under .prism/, which the tree hash leaves out, so nothing else would notice.
bound_session
grep -qxF "classification task_type=tool topics=runner roadmap_item=9.99 request_sha256=$(sha256sum <"$TMP/request$SEQ" | cut -d' ' -f1)" "$SDIR/prompt1-binding.txt"
check "06y the binding holds all four" $?
bound_session
printf 'something else\n' >"$SDIR/request.md"
refused_unrun "06z a changed request.md is refused, and nothing ran" "changed request"
bound_session
rm "$SDIR/request.md"
refused_unrun "06aa a deleted request.md is refused" "changed request"
new_fixture
ar_prompt "$PROMPT_ONE" draft --planner claude-code
use_session "$(sid_of)"
printf 'planted\n' >"$SDIR/request.md"
refused_unrun "06ab a request.md planted where none was drafted is refused" "changed request"
bound_session
printf 'something else\n' >"$SDIR/request.md"
state_edit 'import hashlib; s["request_sha256"] = hashlib.sha256(b"something else\n").hexdigest()'
refused_unrun "06ac request.md and state.json changed to agree still differ from the binding" "changed classification"
bound_session
state_edit 's["task_type"] = "fix"'
refused_unrun "06ad a changed task_type is refused" "changed classification"
bound_session
state_edit 's["topics"] = ["docs"]'
refused_unrun "06ae changed topics are refused" "changed classification"
bound_session
state_edit 's["roadmap_item"] = "1.01"'
refused_unrun "06af a changed roadmap_item is refused" "changed classification"
bound_session
receipt_edit 'task_type=tool' 'task_type=fix'
refused_unrun "06ag a binding edited to another classification is refused" "changed classification"
bound_session
receipt_edit 'classification task_type' 'classified task_type'
refused_unrun "06ah a binding with its classification line broken is tampered" "tampered: the classification"
bound_session
state_edit 's["topics"] = ["docs"]'
ar start "$SID"
bound_draft
ar start "$SID"
expect_rc "06ai drafting it again is how a changed classification recovers" 0
bound_session
ar start "$SID"
expect_rc "06aj control: an unchanged session starts" 0
new_fixture
approve_sees_request_change
check "06ak start refuses a changed request.md, records why, and runs nothing" $?
sabotage "06al sabotage: no check of request.md at start" $'if request_digest(sid) != state.get("request_sha256"):\n        raise ReceiptRefused("changed request' $'if False:\n        raise ReceiptRefused("changed request' request_change_refused
sabotage "06am sabotage: no check of the classification at start" 'if fields["scope"].partition("\n")[0] != classification_line(state):' 'if False:' classification_change_refused
group_end 06

# --- 07 selection -------------------------------------------------------------------
new_fixture
selection_table
st_paths docs/d.md
expect_runs "07a an exact path selects its self-test and no other" exact
st_paths docs/sub/deep/er.txt
expect_runs "07b dir/ selects anything under it" prefix
st_paths src/pkg/new.py
expect_runs "07c *.ext selects that suffix anywhere" suffix
st_paths docs/d.md docs/sub/s.txt src/pkg/a.py
expect_runs "07d several paths select each" "exact prefix suffix"
st_paths docs/other.md
expect_runs "07e an uncovered change selects none" ""
says "07f and each is named as not selected" "Not selected: exact, no changed path matches its covers"
says "07g the count is reported" "Changed paths: 1 (the --paths list)"
st_paths README.md LICENSE
expect_runs "07h a stage_reads path selects nothing" ""
st_paths docs/d.mdx
expect_runs "07i an exact path is exact" ""
st_paths docs/subway/x
expect_runs "07j dir/ is not a mere prefix of the name" ""
st_paths 'src/é.py'
expect_runs "07k a non-ASCII name still matches" suffix
says "07l and is printed safely" 'src/\xe9.py matches covers *.py'
for trigger in .githooks/pre-commit Makefile pyproject.toml uv.lock .gitignore; do
  st_paths docs/other.md "$trigger"
  expect_all "07m run-all: $trigger" "is under the run-all path"
done
st_paths docs/other.md tools/prism/agent-run.py
expect_all "07m run-all: tools/prism/agent-run.py, which decides selection itself" "tools/prism/agent-run.py decides or measures selection itself"
st_paths tools/prism/deep/er/x
expect_all "07n a tools/prism/ file with no map to decide it runs everything" "tools/prism/self-test-map.toml is missing"
st_paths Makefile.old toolsy/prism/x
expect_runs "07o a near name is not a run-all path" ""

new_fixture
selection_table
commit_fx
git -C "$FX" mv docs/d.md docs/sub/moved.md
commit_fx
ar self-tests --range HEAD~1..HEAD
expect_runs "07p a rename counts both sides" "exact prefix"
git -C "$FX" rm -q src/pkg/a.py
commit_fx
ar self-tests --range HEAD~1..HEAD
expect_runs "07q a delete counts" suffix
mkdir -p "$FX/src/pkg"
printf 'code\n' >"$FX/src/pkg/a.py"
commit_fx
chmod 755 "$FX/src/pkg/a.py"
commit_fx
ar self-tests --range HEAD~1..HEAD
expect_runs "07r a mode change counts" suffix
printf 'new\n' >"$FX/docs/sub/new.txt"
ar self-tests --range HEAD..HEAD
expect_runs "07s an untracked file counts" prefix
rm "$FX/docs/sub/new.txt"
printf 'changed\n' >>"$FX/README.md"
printf 'ignored\n' >"$FX/.codegraph/y.py"
ar self-tests --range HEAD..HEAD
expect_runs "07t an ignored file does not count" ""
git -C "$FX" checkout -q -- README.md
ar self-tests --range HEAD..HEAD
expect_all "07u an empty list fails closed" "could not compute the changed paths: the list is empty"
ar self-tests --range nosuch..HEAD
expect_all "07v a bad revision fails closed" "could not compute the changed paths: git failed"
git -C "$FX" checkout -q -b side HEAD~1 2>/dev/null
commit_fx 'on a side branch'
tip="$(git -C "$FX" rev-parse HEAD)"
git -C "$FX" checkout -q -
ar self-tests --range "$tip..HEAD"
expect_all "07w a start that is no ancestor fails closed" "could not compute the changed paths"
ar self-tests
expect_all "07x no upstream fails closed" "could not compute the changed paths"
cat >"$FH/.local/bin/git" <<EOF
#!/bin/sh
case "\$*" in *ls-files*) exit 1 ;; esac
exec $(command -v git) "\$@"
EOF
chmod 755 "$FH/.local/bin/git"
ar self-tests --range HEAD~1..HEAD
expect_all "07y git failing fails closed" "could not compute the changed paths: git failed"
ar self-tests --range 'a b'
expect_rc "07z a malformed range is a bad flag" 2

new_impl_fixture
cycle docs/d.md
expect_rc "07aa a covered change: wait says reported, green" 0
[ "$(cat "$FH/gate-mode/trace")" = stub ]
check "07ab the gate stage ran exactly the selected self-test" $?
[ "$(gfield 'g["self_tests"]["other"]')" = '{"reason": "no changed path matches its covers or its map rows", "status": "not_selected"}' ] && [ "$(gfield 'g["self_tests"]["stub"]["status"]')" = '"green"' ]
check "07ac state.json records both" $?
grep -qF '## The self-tests this change runs' "$SDIR/prompt2.md" && grep -qxF -- '- stub: docs/d.md matches covers docs/d.md' "$SDIR/prompt2.md"
check "07ad Prompt #2 carries the selection" $?
grep -qF -- '- Ran: stub, because docs/d.md matches covers docs/d.md' "$SDIR/report.md" && grep -qF -- '- Not selected: other, no changed path matches its covers' "$SDIR/report.md" && grep -qF -- '- self-test other: not selected' "$SDIR/report.md"
check "07ae report.md says what ran and why" $?
grep -qF -- '- Changed paths: 1 (git diff ' "$SDIR/report.md"
check "07af and how many paths, from what" $?
accept_and_sign
ar push "$SID"
expect_rc "07ag a selection accepts and pushes" 0
new_impl_fixture
cycle LICENSE
expect_rc "07ah an uncovered change: wait says reported, green" 0
[ ! -s "$FH/gate-mode/trace" ] && [ "$(gfield 'g["selection"]["not_selected"]')" = '["other", "stub"]' ]
check "07ai the gate stage ran none" $?
grep -qF -- '- None: no changed path matches any covers' "$SDIR/prompt2.md"
check "07aj Prompt #2 says none" $?
close_ready
ar accept "$SID"
expect_rc "07ak a change that selects none can still be accepted" 0
new_impl_fixture
cycle pyproject.toml
expect_rc "07al a run-all change: wait says reported, green" 0
[ "$(LC_ALL=C sort "$FH/gate-mode/trace" | tr '\n' ' ')" = 'other stub ' ] && [ "$(gfield 'g["selection"]["all"]')" = true ]
check "07am the gate stage ran them all" $?
grep -qF -- '- Ran all 2: pyproject.toml is under the run-all path pyproject.toml' "$SDIR/report.md" && grep -qF -- '- All 2: pyproject.toml is under the run-all path' "$SDIR/prompt2.md"
check "07an report.md and Prompt #2 say why" $?
new_impl_fixture
touch "$FH/gate-mode/stub-red"
cycle docs/d.md
expect_rc "07ao a selected red self-test is red: wait 5" 5
ar accept "$SID"
expect_rc "07ap and blocks accept" 3 "self-test stub"
new_impl_fixture
not_selected_needs_a_record
check "07aq not_selected with no recorded decision is red" $?
sabotage "07ar sabotage: a run-all path removed" $'    "uv.lock",\n    ".gitignore",\n)' $'    ".gitignore",\n)' run_all_on_uv_lock
sabotage "07as sabotage: a failed read treated as a change to nothing" $'return run_all_selection(\n            tests, "could not compute the changed paths: git failed", source, None\n        )' 'return select_self_tests(tests, ["README.md"], source)' bad_range_runs_all
sabotage "07at sabotage: untracked files ignored" 'names |= git_names("ls-files", "-z", "-o", "--exclude-standard")' 'pass' untracked_counts
sabotage "07au sabotage: uncommitted edits ignored" 'names |= git_names("diff", "--name-only", "-z", "--no-renames", "HEAD")' 'pass' uncommitted_counts
sabotage "07av sabotage: stage_reads selects" 'for entry in test.covers' 'for entry in (*test.covers, *test.stage_reads)' stage_reads_select_nothing
sabotage_impl "07aw sabotage: not_selected always passes" 'and not (as_dict(item).get("status") == "not_selected" and name in skipped)' 'and as_dict(item).get("status") != "not_selected"' not_selected_needs_a_record
sabotage_impl "07ax sabotage: the gate stage ignores the selection" 'if test.name in selection.chosen:' 'if True:' gate_stage_runs_only_selected
group_end 07

# --- 08 the real table --------------------------------------------------------------
new_fixture
cp "$TABLE_SRC" "$FX/tools/prism/agents.toml"
bad_table "08a a missing covers refuses the table" $'covers = ["*.py", "*.pyi", "*.ipynb"]\n' '' "is missing key(s): covers"
bad_table "08b covers of the wrong type" 'covers = ["*.py", "*.pyi", "*.ipynb"]' 'covers = "*.py"' "must be a list of strings"
bad_table "08c an entry climbing out" 'covers = ["*.py", "*.pyi", "*.ipynb"]' 'covers = ["../x"]' "must be a plain path"
bad_table "08d an absolute entry" 'covers = ["*.py", "*.pyi", "*.ipynb"]' 'covers = ["/etc/passwd"]' "must be an exact path"
bad_table "08e a stray glob" 'covers = ["*.py", "*.pyi", "*.ipynb"]' 'covers = ["docs/*.md"]' "must be an exact path"
bad_table "08f an entry under a run-all path" 'covers = ["*.py", "*.pyi", "*.ipynb"]' 'covers = [".githooks/x"]' "is under a run-all path"
cp "$TABLE_SRC" "$FX/tools/prism/agents.toml"
st_paths docs/PROBLEMS-TO-TACKLE.md
expect_runs "08g the real table: an unpinned doc selects none" ""
# module_of <root>: the one module a case here may name, chosen as init-gate-test.sh's
# template_shape chooses it (ADR-0048). In the template, whose repo is one of its own
# inherited_names, its one module; in a copy, the module of ADR-0001's successor, the
# docs/adr/<ns>-NNNN-<module>-module.md file its superseded_by names. Anything else fails
# closed, naming what it could not find.
module_of() {
  "$PY" -I -B - "$1" <<'PYEOF'
import os, re, sys, tomllib
root = sys.argv[1]


def listing(rel):
    where = os.path.join(root, rel)
    return sorted(os.listdir(where)) if os.path.isdir(where) else []


# Read as TOML: a value may be "double" or 'single' quoted, as project.toml's header allows.
try:
    with open(os.path.join(root, "tools/prism/project.toml"), "rb") as handle:
        ids = tomllib.load(handle)
except OSError as error:
    sys.exit(f"module_of: cannot read tools/prism/project.toml: {error.strerror}")
except tomllib.TOMLDecodeError as error:
    sys.exit(f"module_of: tools/prism/project.toml is not TOML: {error}")
modules = [d for d in listing("src") if os.path.isfile(os.path.join(root, "src", d, "__init__.py"))]
if not isinstance(ids.get("repo"), str) or not isinstance(ids.get("inherited_names"), str) or not ids["repo"]:
    sys.exit("module_of: tools/prism/project.toml has no repo or no inherited_names")
if ids["repo"] in ids["inherited_names"].split():
    if len(modules) != 1:
        sys.exit(f"module_of: the one module under src/ of the template is there {len(modules)} times, not once")
    print(modules[0])
    sys.exit(0)
samples = [n for n in listing("docs/adr") if re.fullmatch(r"0001-.*\.md", n)]
if len(samples) != 1:
    sys.exit(f"module_of: ADR-0001's file is there {len(samples)} times in docs/adr/, not once")
with open(os.path.join(root, "docs/adr", samples[0]), encoding="utf-8") as handle:
    numbers = re.findall(r'^superseded_by: "((?:[a-z][a-z0-9]{1,15}-)?[0-9]{4})"$', handle.read(), re.MULTILINE)
if len(numbers) != 1:
    sys.exit(f"module_of: docs/adr/{samples[0]} names its successor in superseded_by {len(numbers)} times, not once")
number = numbers[0]
files = [n for n in listing("docs/adr") if re.fullmatch(rf"{re.escape(number)}-.*\.md", n)]
if len(files) != 1:
    sys.exit(f"module_of: ADR-0001's successor ADR-{number} has {len(files)} files in docs/adr/, not one")
named = [m for m in modules if files[0] == f"{number}-{m.replace('_', '-')}-module.md"]
if len(named) != 1:
    sys.exit(f"module_of: ADR-0001's successor docs/adr/{files[0]} is not the {number}-<module>-module.md of one src/<module>/__init__.py")
print(named[0])
PYEOF
}
# module_fixture <dir> <repo>: two modules, alpha and omega, where alpha, the first in
# sorted order, has neither __main__.py nor test_init.py, and ADR-0001's successor is
# omega's module ADR. Repo Fixtpl is one of its inherited_names, so that tree is the
# template; any other repo makes it a copy.
module_fixture() {
  mkdir -p "$1/tools/prism" "$1/docs/adr" "$1/src/alpha" "$1/src/omega" "$1/tests/alpha" "$1/tests/omega"
  : >"$1/src/alpha/__init__.py"
  : >"$1/tests/alpha/test_alpha.py"
  : >"$1/src/omega/__init__.py"
  : >"$1/src/omega/__main__.py"
  : >"$1/tests/omega/test_init.py"
  : >"$1/tests/omega/test_main.py"
  printf 'repo = "%s"\ninherited_names = "Fixtpl fixtpl sample"\n' "$2" >"$1/tools/prism/project.toml"
  printf -- '---\nid: "0001"\nstatus: superseded\nsuperseded_by: "fx-0001"\n---\n' >"$1/docs/adr/0001-sample.md"
  : >"$1/docs/adr/fx-0001-omega-module.md"
}
# 08h names the module module_of chooses, the sample package in the template and a copy's
# own module in a copy (ADR-0048), so this file names no module and holds in either. It
# reads HEAD's tree through git archive, as init-gate-test.sh does: project.toml through
# git (its map row), and the rest only as blobs.
SCOPE_TREE="$TMP/scope-tree"
mkdir -p "$SCOPE_TREE"
git -C "$ROOT" archive HEAD -- tools/prism/project.toml docs/adr src tests | tar -x -C "$SCOPE_TREE"
# A module_of that fails turns 08h red itself, not only 08m: no stand-in name is selected.
if SCOPE_MODULE="$(module_of "$SCOPE_TREE" 2>&1)"; then
  st_paths "src/$SCOPE_MODULE/__main__.py" "tests/$SCOPE_MODULE/test_main.py"
  expect_runs "08h the real table: Python selects the two scope checks" "cs types"
else
  fail "08h the real table: Python selects the two scope checks (module_of found no module to name)"
  printf '        %s\n' "$SCOPE_MODULE"
  SCOPE_MODULE=no-module
fi
st_paths ORCHESTRATOR.md
expect_runs "08i the real table: ORCHESTRATOR.md selects what pins it" "deploy graph orchestrator"
st_paths ledger/README.md
expect_runs "08j the real table: the ledger selects this self-test" orchestrator
"$PY" -I -B - "$TABLE_SRC" "$HERE" <<'PYEOF'
import glob, os, sys, tomllib
tests = tomllib.load(open(sys.argv[1], "rb"))["self_tests"]
disk = {os.path.basename(p)[: -len("-gate-test.sh")] for p in glob.glob(sys.argv[2] + "/*-gate-test.sh")}
ok = {t["name"] for t in tests} == disk and all(isinstance(t.get("covers"), list) for t in tests)
sys.exit(0 if ok else 1)
PYEOF
check "08k every self-test on disk is listed, each with covers" $?
"$PY" -I -B - "$TABLE_SRC" <<'PYEOF'
import sys, tomllib
data = tomllib.load(open(sys.argv[1], "rb"))
agents = data["agents"]
ok = data["schema"] in (6, 7) and data["recommend"]["min_cell_plans"] == 5 and data["recommend"]["min_ranked_cells"] == 2
ok = ok and agents["claude-code"]["models"] and agents["codex"]["efforts"] and agents["opencode"]["models"] == []
sys.exit(0 if ok else 1)
PYEOF
check "08l the real table has the human's recommend values" $?
MO="$TMP/module-of"
module_fixture "$MO/copy" Fixcopy
module_fixture "$MO/template" Fixtpl
rm -r "$MO/template/src/alpha"
module_fixture "$MO/lost" Fixcopy
rm "$MO/lost/docs/adr/fx-0001-omega-module.md"
OUT="copy: $(module_of "$MO/copy" 2>&1); template: $(module_of "$MO/template" 2>&1); lost: $(module_of "$MO/lost" 2>&1); real: $SCOPE_MODULE"
if [ "$(module_of "$MO/copy" 2>/dev/null)" = omega ] && [ "$(module_of "$MO/template" 2>/dev/null)" = omega ] \
  && ! module_of "$MO/lost" >/dev/null 2>&1 && [[ "$OUT" == *"lost: module_of: ADR-0001's successor ADR-fx-0001 has 0 files in docs/adr/, not one;"* ]] \
  && [ -f "$SCOPE_TREE/src/$SCOPE_MODULE/__main__.py" ] && [ -f "$SCOPE_TREE/tests/$SCOPE_MODULE/test_main.py" ]; then
  pass "08m module_of: a copy whose first module has no __main__.py or test_init.py gives its successor ADR's module, the template its one module, a lost successor fails closed, and 08h's two paths are HEAD's"
else
  fail "08m module_of: a copy whose first module has no __main__.py or test_init.py gives its successor ADR's module, the template its one module, a lost successor fails closed, and 08h's two paths are HEAD's"
  printf '        %s\n' "$OUT"
fi
# 08n: project.toml's header allows key = 'value', so module_of reads it as TOML.
module_fixture "$MO/single-copy" Fixcopy
module_fixture "$MO/single-template" Fixtpl
rm -r "$MO/single-template/src/alpha"
sed -i "s/\"/'/g" "$MO/single-copy/tools/prism/project.toml" "$MO/single-template/tools/prism/project.toml"
OUT="copy: $(module_of "$MO/single-copy" 2>&1); template: $(module_of "$MO/single-template" 2>&1)"
[ "$OUT" = "copy: omega; template: omega" ] && grep -qx "repo = 'Fixcopy'" "$MO/single-copy/tools/prism/project.toml"
check "08n module_of reads a project.toml whose values are single-quoted, a copy's and the template's alike" $?
[ "$OUT" = "copy: omega; template: omega" ] || printf '        %s\n' "$OUT"
group_end 08

# --- 09 the real text of Session 1.39a (ADR-0028, as ADR-0029 rewrote it) ------------
line_is "09a text g.1" "        g.1. Prompt #1 must contain the text: \"Every implementation decision the task's scope does not already fix is yours, not the human's and not the Orchestrator's: treat anything else in this prompt that sounds like one as an open question. Justify each decision with evidence from this repo, research current security guidance and best practices for it, and cite each source; if you could not reach a source, say so rather than cite from memory. Bring the human only questions that change requirements: scope, deliverables, priorities or cost.\""
"$PY" -I -B - "$ORCH" <<'PYEOF'
import re, sys
labels = re.findall(r'^[ \t]+([a-z](?:\.[0-9]+)?)\. Prompt #1 must contain the text: ', open(sys.argv[1], encoding="utf-8").read(), re.M)
sys.exit(0 if labels == ["a", "b", "c", "d", "e", "f", "g", "g.1", "h"] else 1)
PYEOF
check "09b g.1 sits between g and h, so STOP stays last" $?
"$PY" -I -B - "$ORCH" <<'PYEOF'
import sys
doc = open(sys.argv[1], encoding="utf-8").read()
sys.exit(0 if doc.index("These three rules bind every step below:") < doc.index("Only the human does these") < doc.index("This is the loop") else 1)
PYEOF
check "09c the rules sit before the human's steps and the loop" $?
doc_has() { # doc_has <case> <text>: the real ORCHESTRATOR.md says it
  grep -qF -- "$2" "$ORCH"
  check "$1" $?
}
doc_has "09d five lines each" "At most five lines each, plus one fenced block of commands or one table, and a table only to compare plans or options."
doc_has "09e never restate" "Never restate tool output: name the file or command that holds it"
doc_has "09f documents are not shortened" "This limits your messages, not documents: no document is shortened for it."
doc_has "09g only what it needs" "**What you send a planner or the developer carries only what it needs.**"
doc_has "09h every mandatory text stays" "Every mandatory text stays, word for word."
doc_has "09i the test question" "would a different answer change what is delivered, its priority or its cost?"
doc_has "09j only in the three cases" "You ask the human only in the three cases above."
doc_has "09k never decides or recommends" "You never make or recommend an implementation decision, to the human or to planners."
doc_has "09l a neutral question" "as a neutral question: what must be decided and what binds it, with no preference, default, ranking or lone candidate."
doc_has "09m steps 6-12 are not narrowed" "This does not narrow Steps 6-12: you still compare, choose, combine, reject and change plans with your reasoning, because there you judge decisions planners made and justified, and a plan's question that falls in one of the three cases reaches the human in the plan's words, with no answer of your own."
doc_has "09n Step 2 keeps its fetch" 'Check the checkout: `git status -sb`, then `agent-run fetch`.'
doc_has "09o Step 2 runs it through the verb" 'In local mode this reads the private checkpoint without network access.'
doc_has "09p Step 2 still goes on after a failed fetch" 'For hosted mode: a fetch that needs a passphrase fails without a terminal; say so and go on, because the push inside `agent-run close` has a lease that refuses a moved upstream.'
doc_has "09q Step 2 asks only in the three cases" 'Ask the human nothing here outside the three cases; an open implementation question goes into Prompt #1 as a neutral question (Step 4).'
doc_has "09r Step 4 takes the open questions" 'Every open implementation question goes in as a neutral question. This prompt must:'
doc_has "09s Step 5 relays the warning" 'If `start` prints a WARNING about other agent processes, say so in one line; the run goes on.'
doc_has "09t Step 12 relays it too" 'run `agent-run implement <id>`. If it prints that WARNING, say so in one line; the run goes on.'
group_end 09

# --- 10 the prompt audit -------------------------------------------------------------
new_fixture
with_orch
draft_texts
expect_rc "10a every text present: drafted" 0 "agent-run: Prompt #1: all 9 mandatory texts present"
lacks "10b with no warning" "WARNING"
says "10c only what surrounds the texts counts as context" ", 8 bytes of context"
for label in a b c d e f g g.1 h; do
  draft_texts --drop "$label"
  expect_rc "10d dropping text $label is refused, naming it (ADR-0029)" 3 "lacks the mandatory text $label of ORCHESTRATOR.md Step 4"
done
printf 'what was asked\n' >"$TMP/request-audit"
texts_file --request
ar_file "$PROMPT_FILE" draft --planner claude-code --request "$TMP/request-audit"
expect_rc "10e a request.md session: d and e name request.md" 0 "all 9 mandatory texts present"
says "10f the carried request is not context" ", 8 bytes of context"
texts_file
ar_file "$PROMPT_FILE" draft --planner claude-code --request "$TMP/request-audit"
says "10g a request.md session still naming ROADMAP lacks d and e" "lacks the mandatory text d, e of"
draft_texts --request
says "10h a ROADMAP session naming request.md lacks d and e" "lacks the mandatory text d, e of"
draft_texts --context 8192
says "10i exactly 8192 bytes of context" "all 9 mandatory texts present, 8192 bytes of context"
lacks "10j is no warning" "WARNING"
draft_texts --context 8193
expect_rc "10k one byte more warns, and still drafts" 0 "agent-run: WARNING - Prompt #1: all 9 mandatory texts present, 8193 bytes of context, over the 8192 it should need"
draft_texts --change g.1
says "10l a reflowed text counts as missing" "lacks the mandatory text g.1 of"
draft_texts --no-repo
says "10m an unsubstituted repo counts as missing" "lacks the mandatory text b of"
new_fixture
ar_prompt "$PROMPT_ONE" draft --planner claude-code
expect_rc "10n no ORCHESTRATOR.md: drafted" 0 "drafted session"
lacks "10o and no audit line" "Prompt #1:"
new_fixture
with_orch
texts_file --request --context 9000
ar_file "$PROMPT_FILE" draft --planner claude-code --request "$TMP/request-audit"
use_session "$(sid_of)"
expect_rc "10p over the limit, past the request and the note, draft warns and still drafts" 0 "agent-run: WARNING - Prompt #1: all 9 mandatory texts present, 9000 bytes of context, over the 8192 it should need"
ar start "$SID"
expect_rc "10q start runs it anyway" 0 "started session"
wait_run
expect_rc "10r the planner ran" 0
cmp -s <(head -c "$(wc -c <"$PROMPT_FILE")" "$SDIR/prompt1.md") "$PROMPT_FILE"
check "10s the audit leaves the prompt's bytes alone" $?
new_impl_fixture
with_orch
plans_ready
draft2
expect_rc "10t a Prompt #2 with none of the words: drafted, each label named" 0 "agent-run: WARNING - Prompt #2: MISSING required words of m, m.1, n, t.2, v,"
ar_prompt "$FULL_TWO" draft-prompt2 "$SID" --choose 1 --why "the deepest plan" --summary "$SUM" --artifacts "$ART" --commit-message "$MSG"
expect_rc "10u all six words: no warning" 0 "agent-run: Prompt #2: all 6 required words present, $((${#FULL_TWO} + 1)) bytes of context"
for pair in "m|make verify" "m.1|make security" "n|make deploy" "n|deploy: OK" "t.2|side-effect" "v|docs/ROADMAP.md"; do
  ar_prompt "${FULL_TWO/${pair#*|}/}" draft-prompt2 "$SID" --choose 1 --why "the deepest plan" --summary "$SUM" --artifacts "$ART" --commit-message "$MSG"
  says "10v dropping '${pair#*|}' names ${pair%%|*}" "MISSING required words of ${pair%%|*},"
done
ar_prompt "$FULL_TWO" draft-prompt2 "$SID" --choose 1 --why "the deepest plan" --summary "$SUM" --artifacts "$ART" --commit-message "$MSG"
grep -qF 'agent-run: Prompt #2: all 6 required words present' <<<"$OUT"
told=$?
ar_notty screen "$SID" prompt2
[ "$told" -eq 0 ] && [ "$RC" -eq 0 ] && ! grep -qF 'required words' <<<"$OUT"
check "10w draft-prompt2 gives the audit to the Orchestrator, and the human's screen leaves it out" $?
sabotage "10x sabotage: a missing text drafts anyway" 'return [label for label, text in texts.items() if text not in body]' 'return []' audit_names_a_missing_text
sabotage "10y sabotage: no limit on context" 'over = size > PROMPT_CONTEXT_WARN_BYTES' 'over = False' audit_warns_over_the_limit
sabotage "10z sabotage: draft hides the audit" 'print_audit(prompt_audit("prompt1", body, request is not None))' 'pass' approve_shows_the_audit
sabotage "10aa sabotage: the repo is not substituted" 'text = text.replace("<repo>", ROOT.name)' 'pass' audit_finds_a_changed_repo
sabotage "10ab sabotage: the note stops telling planners to decide" 'Decide every implementation question yourself, and ask only about decisions ' 'Ask about decisions ' note_tells_planners_to_decide
sabotage_impl "10ac sabotage: Prompt #2 goes unchecked" 'print_audit(prompt_audit("prompt2", prompt.split(IMPLEMENTER_NOTE, 1)[0], False))' 'pass' prompt2_audit_runs
group_end 10

# --- 11 agent-run fetch --------------------------------------------------------------
fetch_fixture
ar --help
expect_rc "11a --help lists fetch" 0 "agent-run.py fetch"
ar fetch
expect_rc "11b nothing new: fetched" 0 "agent-run: fetch OK - origin/$BRANCH: 0 behind, 0 ahead"
says "11c one URL for both is noted" "fetches and pushes through one URL, so no read-only key is in use"
says "11d and it says where to look" 'INSTALL.md "The read-only fetch key"'
head_before="$(git -C "$FX" rev-parse HEAD)"
remote_advances
ar fetch
expect_rc "11e the remote moved: one behind" 0 "origin/$BRANCH: 1 behind, 0 ahead"
[ "$(git -C "$FX" rev-parse "refs/remotes/origin/$BRANCH")" = "$(git -C "$BARE" rev-parse "$BRANCH")" ]
check "11f the tracking ref holds the remote's tip, read directly" $?
[ "$(git -C "$FX" rev-parse HEAD)" = "$head_before" ]
check "11g HEAD did not move" $?
[ -z "$(tree_of)" ]
check "11h the tree did not change" $?
git -C "$FX" -c core.hooksPath=/dev/null commit -q --allow-empty -m 'local'
ar fetch
expect_rc "11i a local commit too: one each way" 0 "origin/$BRANCH: 1 behind, 1 ahead"
git -C "$FX" remote set-url --push origin "file://$BARE"
ar fetch
expect_rc "11j two URLs: fetched" 0 "fetch OK"
lacks "11k and no note" "no read-only key"
ar fetch extra
expect_rc "11l a stray argument is a bad flag" 2 "bad arguments"
git -C "$FX" remote set-url --push --delete origin "file://$BARE" 2>/dev/null
flock -o "$FX/.prism/lock" sleep 30 &
holder=$!
tries=0
while flock -n "$FX/.prism/lock" true && [ "$tries" -lt 100 ]; do
  sleep 0.02
  tries=$((tries + 1))
done
ar fetch
expect_rc "11m it refuses while a session holds the lock" 3 "another session is running"
kill -9 "$holder" 2>/dev/null
wait "$holder" 2>/dev/null
git -C "$FX" remote remove origin
ar fetch
expect_rc "11n no origin: refused" 3 "has no origin remote"
fetch_fixture
git -C "$FX" remote set-url origin 'https://u:pw-canary-fd@127.0.0.1:1/x.git'
git -C "$FX" remote set-url --push origin "$BARE"
ar fetch
expect_rc "11o a password in the fetch URL: refused" 3 "holds a password"
lacks "11p and never printed" "pw-canary-fd"
git -C "$FX" remote set-url origin "$BARE"
git -C "$FX" remote set-url --push origin 'https://u:pw-canary-fd@127.0.0.1:1/x.git'
ar fetch
expect_rc "11q a password in the push URL: refused" 3 "holds a password"
lacks "11r and never printed" "pw-canary-fd"
fetch_fixture
ssh_stub fail
ar fetch
expect_rc "11s a failed ssh exits 5 and says so" 5 "the fetch did not finish: stub: Permission denied (publickey)."
says "11t it tells the Orchestrator to go on, because the push lease refuses a moved upstream" "Say so and go on, because the push inside \`agent-run close\` has a lease that refuses a moved upstream."
for option in BatchMode=yes ConnectTimeout=10 ServerAliveInterval=5 ServerAliveCountMax=3 StrictHostKeyChecking=yes; do
  grep -qxF -- "$option" "$FH/ssh-argv"
  check "11u ssh is given $option" $?
done
grep -qxF 'GIT_TERMINAL_PROMPT=0' "$FH/ssh-env" && grep -qxF 'GIT_ASKPASS=' "$FH/ssh-env"
check "11v git's own prompts are off" $?
! grep -qE '^(DISPLAY|SSH_ASKPASS)=' "$FH/ssh-env"
check "11w ssh has no way to a graphical prompt" $?
ssh_stub tty
env -i HOME="$FH" PATH="$FP" "$PY" -I -B -S "$TMP/approve-pty.py" "$FH/.local/bin/ssh" >/dev/null 2>&1
[ "$(cat "$FH/ssh-tty" 2>/dev/null)" = opened ]
check "11x control: on that pty the stub can open /dev/tty" $?
new_fixture
terminal_stays_out
check "11y under a terminal, the fetch's ssh still cannot open it" $?
fetch_fixture
ssh_stub hang
mutate 'FETCH_TIMEOUT_S = 120.0' 'FETCH_TIMEOUT_S = 2.0'
began=$SECONDS
ar fetch
took=$((SECONDS - began))
expect_rc "11z a hanging ssh is cut off, exit 5" 5 "no answer within 2 s"
[ "$took" -lt 20 ]
check "11aa promptly (${took} s)" $?
! kill -0 "$(cat "$FH/ssh-pid")" 2>/dev/null
check "11ab and it does not outlive the fetch" $?
grep -qxF 'FETCH_TIMEOUT_S = 120.0' "$SCRIPT_SRC"
check "11ac the real limit is 120 s" $?
new_fixture
ssh_command_stays_out
check "11ad core.sshCommand does not run" $?
new_fixture
askpass_stays_silent
check "11ae a 401 does not reach core.askPass" $?
fetch_fixture
printf '#!/bin/sh\nexec %s -F /dev/null "$@"\n' "$REAL_SSH" >"$FH/.local/bin/ssh"
chmod 755 "$FH/.local/bin/ssh"
git -C "$FX" remote set-url origin 'ssh://git@127.0.0.1:1/x.git'
git -C "$FX" remote set-url --push origin "$BARE"
began=$SECONDS
ar fetch
took=$((SECONDS - began))
expect_rc "11af the real ssh against a closed port exits 5" 5 "the fetch did not finish"
[ "$took" -lt 15 ]
check "11ag at once (${took} s)" $?
new_impl_fixture
PUSHED="$TMP/f$SEQ/pushed.git"
git clone -q --bare "$BARE" "$PUSHED" 2>/dev/null
git -C "$FX" remote set-url --push origin "$PUSHED"
fetched_before="$(git -C "$BARE" rev-parse "$BRANCH")"
cycle docs/d.md
accept_and_sign
grep -qxF "remote_push_url $PUSHED" "$SDIR/approvals/accept.txt"
check "11ah the signed accept names the push URL" $?
ar push "$SID"
expect_rc "11ai the split survives the whole loop" 0 "pushed session"
[ "$(git -C "$PUSHED" rev-parse "$BRANCH")" = "$(git -C "$FX" rev-parse HEAD)" ]
check "11aj the commit lands through the push URL" $?
[ "$(git -C "$BARE" rev-parse "$BRANCH")" = "$fetched_before" ]
check "11ak and the fetch URL's repo did not move" $?
ar fetch
expect_rc "11al a fetch still reads the fetch URL: the feature and bookkeeping commits are ahead" 0 "0 behind, 2 ahead"
sabotage "11am sabotage: BatchMode dropped" '"ssh -o BatchMode=yes -o ConnectTimeout=10' '"ssh -o ConnectTimeout=10' batch_mode_held
sabotage "11an sabotage: ConnectTimeout dropped" '-o ConnectTimeout=10 ' '' connect_timeout_held
sabotage "11ao sabotage: GIT_TERMINAL_PROMPT dropped" '"GIT_TERMINAL_PROMPT": "0",' '' terminal_prompt_off
sabotage "11ap sabotage: GIT_ASKPASS left alone" '"GIT_ASKPASS": "",' '' askpass_stays_silent
sabotage "11aq sabotage: this fetch's ssh command dropped" '"GIT_SSH_COMMAND": FETCH_SSH,' '' ssh_command_stays_out
sabotage "11ar sabotage: a password in the fetch URL passes" $'if URL_PASSWORD_RE.search(url):\n        raise Refused(\n            f"{NAME}: FAIL - that remote\'s URL holds a password, which a planner can read "' $'if False:\n        raise Refused(\n            f"{NAME}: FAIL - that remote\'s URL holds a password, which a planner can read "' password_refused
sabotage "11as sabotage: no new session, so a terminal is reachable" 'start_new_session=True' 'start_new_session=False' terminal_stays_out
group_end 11

# --- 12 other agents in the checkout -------------------------------------------------
new_fixture
scan_start
expect_rc "12a control: nobody else here, started" 0 "started session"
lacks "12b with no warning" "WARNING"
stub_agent codex "$FX" secret-argv-canary-7f
scan_start
expect_rc "12c another agent here: it still starts" 0 "started session"
says "12d named by pid and table name" "pid $STUB codex"
says "12e saying what that means" "agent process(es) this run did not start have their working directory in this checkout"
says "12f and that the run goes on" "The run goes on."
lacks "12g its command line is never printed" "secret-argv-canary-7f"
grep -qF "pid $STUB codex" "$SDIR/events.jsonl" && ! grep -qF secret-argv-canary-7f "$SDIR/events.jsonl"
check "12h the event names it, with no command line" $?
[ "$(sfield phase)" = '"plans_ready"' ]
check "12i the planner ran to its end beside it" $?
clear_stubs
stub_agent claude "$FX"
scan_start
says "12j claude is named by its table name" "pid $STUB claude-code"
clear_stubs
stub_agent opencode "$FX/src"
scan_start
says "12k a working directory below the root counts" "pid $STUB opencode"
clear_stubs
stub_agent .opencode "$FX"
scan_start
says "12l a dotted launcher counts" "pid $STUB opencode"
clear_stubs
stub_as node "$FX" codex.js
scan_start
says "12m node running codex.js counts" "pid $STUB codex"
clear_stubs
stub_as python3 "$FX" agy
scan_start
says "12n a python-run agent counts, even one the table disables" "pid $STUB antigravity"
clear_stubs
stub_bwrapped codex "$FX"
scan_start
says "12o a sandboxed agent counts" "codex"
says "12p named as a warning" "WARNING"
clear_stubs
stub_agent codex "$FT"
scan_start
lacks "12q an agent elsewhere does not" "WARNING"
clear_stubs
mkdir -p "${FX}2"
stub_agent codex "${FX}2"
scan_start
lacks "12r nor one in a sibling path" "WARNING"
clear_stubs
stub_as nano "$FX" codex
scan_start
lacks "12s nor an editor with that file open" "WARNING"
clear_stubs
stub_agent sleeper "$FX"
scan_start
lacks "12t nor another process" "WARNING"
clear_stubs
start_under_agent none
expect_rc "12u the agent running this: started" 0 "started session"
lacks "12v and it is not named" "WARNING"
own_tree_stays_out
check "12w nor is a helper in its own tree" $?
stub_agent codex "$FX"
start_under_agent none
says "12x another agent outside its tree is" "pid $STUB codex"
lacks "12y while the agent running this still is not" "claude-code"
clear_stubs
new_impl_fixture
implement_warns
check "12z implement names another agent too" $?
grep -qF -- '- Other agents in the checkout when this started: pid ' "$SDIR/report.md"
check "12aa report.md lists it" $?
new_impl_fixture
cycle docs/d.md
! grep -qF 'Other agents' "$SDIR/report.md"
check "12ab a clean run's report.md has no such line" $?
sabotage "12ac sabotage: start does not warn" $'warn_foreign_agents(sid, table)\n    launch_supervisor(sid, table, lock_fd)' 'launch_supervisor(sid, table, lock_fd)' start_warns
sabotage_impl "12ad sabotage: implement does not warn" '"foreign_agents": warn_foreign_agents(sid, table),' '"foreign_agents": [],' implement_warns
sabotage "12ae sabotage: the Orchestrator's own tree is named" 'if outermost is not None and outermost in process_chain(name):' 'if False:' own_tree_stays_out
sabotage "12af sabotage: every argv word counts" 'if len(argv) > 1 and (first in INTERPRETERS or first.startswith("python")):' 'if len(argv) > 1:' nano_stays_out
sabotage "12ag sabotage: a sibling path counts" 'if cwd != root and not cwd.startswith(root + "/"):' 'if not cwd.startswith(root):' sibling_stays_out
sabotage "12ah sabotage: argv1 never counts" 'if len(argv) > 1 and (first in INTERPRETERS or first.startswith("python")):' 'if False:' node_is_named
group_end 12

# --- 13 selection by the map (ADR-0029) ----------------------------------------------
# tools/prism/ is no run-all path: each file there selects what the map says opens it, the
# gate-profile self-tests, which the canary cannot watch, and the canary, scoped to the host
# self-tests chosen. Anything the map cannot decide runs everything, saying why.
map_table() { # map_table: selection_table, plus a gate-profile test and the canary
  selection_table
  printf '%s\n' '[[self_tests]]' 'name = "test"' 'argv = ["tools/prism/test-gate-test.sh"]' 'baseline = 1' 'timeout_s = 60' 'profile = "gate"' 'covers = []' '' \
    '[[self_tests]]' 'name = "canary"' 'argv = ["tools/prism/canary-gate-test.sh"]' 'baseline = 1' 'timeout_s = 60' 'covers = []' >>"$FX/tools/prism/agents.toml"
  printf 'x\n' >"$FX/tools/prism/ruff.toml"
  printf 'x\n' >"$FX/tools/prism/empty.toml"
  write_map '"tools/prism/ruff.toml" = ["exact", "suffix"]' '"tools/prism/empty.toml" = []' '"tools/prism/gone.toml" = ["prefix"]'
}
write_map() { # write_map <row>...: the fixture's tools/prism/self-test-map.toml
  printf '%s\n' 'schema = 1' '' '[opens]' "$@" >"$FX/tools/prism/self-test-map.toml"
}
new_fixture
map_table
st_paths tools/prism/ruff.toml
expect_runs "13a a row selects its self-tests, and the gate-profile test the canary cannot watch" "exact suffix test"
says "13b and the canary, scoped to exactly those host self-tests" "Runs: canary --only exact,suffix, because tools/prism/ruff.toml is decided by the map"
st_paths tools/prism/empty.toml
expect_runs "13c an empty row still selects the gate-profile test" "test"
lacks "13d and, with no host self-test to watch, no canary" "Runs: canary"
st_paths tools/prism/new.sh
expect_all "13e a file with no row runs everything" "tools/prism/new.sh has no row in tools/prism/self-test-map.toml: new, renamed or never measured"
st_paths tools/prism/gone.toml
expect_all "13f a row whose file is gone runs everything" "tools/prism/gone.toml has a row in tools/prism/self-test-map.toml but no file: removed"
for four in agent-run.py agents.toml self-test-map.toml canary-gate-test.sh; do
  st_paths "tools/prism/$four"
  expect_all "13g $four decides or measures selection, so it runs everything" "tools/prism/$four decides or measures selection itself"
done
bad_map() { # bad_map <case> <needle> <map line>...: a map that cannot decide runs everything
  local name="$1" needle="$2"
  shift 2
  printf '%s\n' "$@" >"$FX/tools/prism/self-test-map.toml"
  st_paths tools/prism/ruff.toml
  expect_all "$name" "$needle"
}
bad_map "13h a map that is not TOML" "cannot be read as TOML" 'schema = 1' '[opens'
bad_map "13i a repeated row" "cannot be read as TOML" 'schema = 1' '[opens]' '"tools/prism/ruff.toml" = []' '"tools/prism/ruff.toml" = ["exact"]'
bad_map "13j another schema" "is not a schema 1 map of opens" 'schema = 2' '[opens]' '"tools/prism/ruff.toml" = []'
bad_map "13k a row outside tools/prism/" "is not a mapped path under tools/prism/" 'schema = 1' '[opens]' '"docs/d.md" = []'
bad_map "13l a row for one of the four" "is not a mapped path under tools/prism/" 'schema = 1' '[opens]' '"tools/prism/agents.toml" = []'
bad_map "13m a name that is not a host self-test" "names something that is not a host self-test" 'schema = 1' '[opens]' '"tools/prism/ruff.toml" = ["test"]'
bad_map "13n names out of table order" "repeats a name or is not in table order" 'schema = 1' '[opens]' '"tools/prism/ruff.toml" = ["suffix", "exact"]'
map_table
st_paths tools/prism/ruff.toml docs/sub/x
says "13o a row and a covers entry together: the canary watches every host self-test chosen" "Runs: canary --only exact,prefix,suffix, because"
bad_table "13p a covers entry for a folder in tools/prism/ is refused: the map decides that directory, file by file" 'covers = ["AGENTS.md", "ORCHESTRATOR.md"]' 'covers = ["tools/prism/"]' "which tools/prism/self-test-map.toml decides"
bad_table "13t a stage_reads entry for a file in tools/prism/ is refused: only covers may name one" 'stage_reads = ["*"]' 'stage_reads = ["tools/prism/ruff.toml"]' "which tools/prism/self-test-map.toml decides"
bad_table "13u a covers entry for a file that decides selection itself is refused" 'covers = ["AGENTS.md", "ORCHESTRATOR.md"]' 'covers = ["tools/prism/agent-run.py"]' "decides or measures selection itself"
map_table
sed -i 's|^covers = \["docs/sub/"\]$|covers = ["docs/sub/", "tools/prism/ruff.toml"]|' "$FX/tools/prism/agents.toml"
st_paths tools/prism/ruff.toml
expect_runs "13v a covers entry for an exact file in tools/prism/ adds its self-test to the file's row, and the canary watches it too" "exact prefix suffix test"
# The runner, end to end: a change to a mapped file runs its row and the scoped canary.
scoped_fixture() { # scoped_fixture: new_impl_fixture with a mapped file and a canary that honours --only
  new_impl_fixture
  printf 'conf\n' >"$FX/tools/prism/conf.toml"
  cat >"$FX/tools/prism/canary-gate-test.sh" <<'EOS'
#!/bin/sh
echo "canary $*" >>"$HOME/gate-mode/trace"
if [ "$1" = --only ] && [ -e "$HOME/gate-mode/canary-wrong-set" ]; then echo "canary-gate-test: OK - 3/3 checks passed, only: stub other"; exit 0; fi
if [ "$1" = --only ]; then echo "canary-gate-test: OK - 3/3 checks passed, only: $(printf '%s' "$2" | tr ',' ' ')"; exit 0; fi
echo "canary-gate-test: OK - 5/5 checks passed"
EOS
  chmod 755 "$FX/tools/prism/canary-gate-test.sh"
  printf '%s\n' '[[self_tests]]' 'name = "canary"' 'argv = ["tools/prism/canary-gate-test.sh"]' 'baseline = 5' 'timeout_s = 60' 'covers = []' >>"$FX/tools/prism/agents.toml"
  write_map '"tools/prism/conf.toml" = ["stub"]'
  commit_fx 'a mapped file and a scoped canary'
  git -C "$FX" push -q origin "$BRANCH" 2>/dev/null
}
scoped_fixture
cycle tools/prism/conf.toml
grep -qxF -- '- Ran: canary --only stub, because tools/prism/conf.toml is decided by the map, so the canary checks what ran now' "$SDIR/report.md" && grep -qxF -- '- Ran: stub, because the map says it opens tools/prism/conf.toml' "$SDIR/report.md"
check "13q report.md lists the row's self-test and the scoped canary, with why" $?
[ "$(gfield 'g["self_tests"]["canary"]["status"]')" = '"green"' ] && [ "$(gfield 'g["self_tests"]["canary"]["scoped"]')" = '["stub"]' ] && grep -qxE 'canary --only stub --jobs [1-9][0-9]*' "$FH/gate-mode/trace"
check "13r the scoped canary ran --only that set, told how many of its own to run at once, and its exact OK line made it green" $?
scoped_fixture
: >"$FH/gate-mode/canary-wrong-set"
cycle tools/prism/conf.toml
[ "$(gfield 'g["self_tests"]["canary"]["status"]')" = '"red"' ]
check "13s a scoped canary whose OK line names another set is red" $?
group_end 13

# --- guard: break a copy of this script on purpose ---------------------------------
# The copy keeps the real harness, ledger, verdict and exit guard; only its case body
# is replaced, so it is fast and cannot recurse.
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
  echo "BODY_ENDED=1"
}
guard_run() { # guard_run <name>, body on stdin: run the copy; sets OUT and RC
  local m="$TMP/guard-$1.sh"
  cat >"$m.body"
  awk -v here="$HERE" -v b="$m.body" '
    /^HERE=/ && !h { print "HERE=\"" here "\""; h = 1; next }
    $0 == "# BEGIN cases" { print; print "{"; while ((getline l < b) > 0) print l; print "}"; s = 1; next }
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
guard_run abort < <(printf 'for _i in 1 2; do _x=$((1 / 0)); done\npass "the check after the loop"\n'; guard_body "" | grep -v '^BODY_ENDED=1$')
guard_blocks "guard-c an aborted loop whose check still runs fails the completion case"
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
guard_run noend < <(guard_body "" | grep -v '^BODY_ENDED=1$')
guard_blocks "guard-i a body that never marks its end fails the completion case"
group_end guard

# --- 19 real tree ------------------------------------------------------------------
worktree_check "19a the real worktree is unchanged" "19a the real worktree changed during the test"
[ ! -e "$ROOT/.prism" ] || [ "$(git -C "$ROOT" --no-optional-locks status --porcelain --ignored -- .prism)" = "$(printf '!! .prism/')" ]
check "19b no case touched a real .prism/ beyond what was there" $?
left="$(pgrep -f -c -- "$TMP/" 2>/dev/null)" || true
pkill -9 -f -- "$TMP/" 2>/dev/null
[ "${left:-0}" = 0 ]
check "19c no process from this test is left (${left:-0})" $?
group_end 19
BODY_ENDED=1
}
# END cases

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
  echo "$SELF_NAME: OK - ${N}/${N} cases passed"
  exit 0
fi
echo "$SELF_NAME: FAILED - ${FAILED} of ${N} cases failed" >&2
exit 1
