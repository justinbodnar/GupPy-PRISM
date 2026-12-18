"""Doc-structure check: the readme-sections stage of `make verify` (ADR-0006).

Run it from the repository root, the way the Makefile stage does:

    .venv/bin/python -I -B tools/prism/readme-sections-check.py

-I keeps the working directory, PYTHONPATH and user site-packages off
sys.path; -B writes no bytecode. The check only reads files and runs
read-only git commands, so the stage never writes. Stdlib only. Exit 0 =
clean, 1 = at least one violation, 2 = usage error.

It checks three things and reports every violation in one run, each with the
file, the line, what disagrees and how to fix it:

1. No src/<module>/README.md has a forbidden H2 section (AGENTS.md "Module
   README discipline"): Allowed Module Interface, Allowed Dependencies,
   Known Callers, Subscribed Events. ATX and Setext H2s count; titles are
   compared case-insensitively with whitespace collapsed.
2. docs/adr/ is consistent. Every ADR file is named NNNN-kebab-case-title.md,
   or <ns>-NNNN-kebab-case-title.md for a copy's own ADR (ADR-0046), and has
   well-formed front-matter with one `id` and one `status`. Its
   front-matter status, its body Status line and its row in the
   docs/adr/README.md Index agree and use the Status vocabulary. Every ADR
   file has exactly one Index row, and every row points to an ADR file.
   Within each namespace the numbers run 0001..N with no gap or reuse, and
   a tree's own ADRs use one namespace. README.md and template.md are not
   ADRs.
3. History (ADR-0023 section 6): the worktree and the staged index, each
   against HEAD, keep rules H1-H6 below. During a merge (ADR-0047) the staged
   index is judged against HEAD and each id in MERGE_HEAD by the merge rule
   below, and every commit HEAD..MERGE_HEAD is walked. Outside a git worktree
   the stage fails closed; before the first commit there is nothing to compare.
   H1  an ADR file in HEAD is not deleted or renamed, except by the one
       declared migration (ADR-0046): a copy's commit that sets adr_migrated
       in tools/prism/project.toml, whose parent has no ADR in a namespace,
       moves exactly the listed ADRs into the copy's namespace, and leaves
       every ADR file byte for byte renumbered() of its parent's;
   H2  a front-matter status only moves forward: proposed < accepted <
       deprecated < superseded (it may stay the same);
   H3  an ADR file not in HEAD is proposed, and where the tree has its own
       ADRs in a namespace, it is in that namespace;
   H4  an ADR that is not proposed in HEAD is frozen: with its front-matter
       status:, superseded_by: and notes: keys and its body Status line left
       out of both sides, it is HEAD's text plus an appended suffix, which
       either continues HEAD's closing '## Corrections' section or opens one,
       and adds no other H1 or H2;
   H5  that suffix opens with a dated entry, **YYYY-MM-DD (ADR-0016's form);
   H6  every ledger/ file but ledger/README.md is append-only: HEAD's bytes
       are a prefix, it is not deleted, it ends with a newline, and each
       line appended to a .jsonl file is one JSON object.

`readme-sections-check.py history <before> <after>` checks rules H1-H6 for
every commit in before..after against each of its parents. CI runs it on a
push to master, where nothing is staged and the worktree equals HEAD. A push
it cannot check completely fails: a deleted branch (after is all zeroes), a
force-push (before is not an ancestor of after), an id that is not a commit
in the clone, a shallow clone, an empty range, or a root commit in the range.
A merge commit is checked against every parent. A created branch (before is
all zeroes) brought at most every commit after holds, so all of them are
walked, and the history's one root commit, which has no parent, is checked on
its own: the tree rules on the tree it holds, and rule H6 on each ledger file
in it as on a new file (ADR-0057). A second root fails, as in any range.

A merge (ADR-0047) has two parents; an octopus fails. Where they have one merge
base, a path one parent's side never touched since the base is carried, and not
judged against that parent, when the merge holds the other parent's bytes, or
when it is an ADR file the declared migration judges against the other parent:
that judgment covers it, and the other side's commits are walked. Every other
path is judged by the ordinary rules against each parent, so a conflict's
resolution, an edit both sides made or a change one side made and the merge
dropped fails against the parent it hides behind. In a merge that makes the
declared migration, an ADR file both sides changed is judged against the parent's
file as the migration leaves it. With no merge base or more than one, nothing is
carried. The one adoption, a copy made the old way joining the template's history
(`git merge -s ours --allow-unrelated-histories <base>`), is a merge of two
parents that share no commit, whose first parent's history has one root, whose
tree is the second parent's, and whose own tree is the first parent's: it changes
nothing, and the history behind its second parent, the template commit the copy
was made from, is never walked. Of this template's own
history, LEGACY_EXEMPT's two rule H4 violations, made before the rule, are
dropped wherever a walk reaches them; nothing else is exempt.

tools/prism/project.toml is read only for a comparison where an ADR path
vanished, the one change a migration can be, so a check of any other change
opens nothing outside docs/adr/ and ledger/.

Each rule is one function in RULES. Self-test (on demand, not chained into
`make verify`): tools/prism/readme-sections-gate-test.sh
"""

import json
import os
import re
import subprocess
import sys
from collections import Counter
from collections.abc import Callable, Iterable, Mapping
from dataclasses import dataclass, field
from datetime import date
from pathlib import Path

STAGE = "readme-sections"
SRC = Path("src")
ADR_DIR = Path("docs/adr")
INDEX = ADR_DIR / "README.md"
NOT_ADRS = frozenset({"README.md", "template.md"})

# Forbidden module-README H2 titles and the "put it here instead" hint for
# each (ForgeKit tools/prism/readme-sections-check.php, adapted to Python).
FORBIDDEN_H2: dict[str, tuple[str, ...]] = {
    "Allowed Module Interface": (
        "A module's public surface is declared in code: the names its",
        "src/<module>/__init__.py lists in __all__ (src/MODULES-README.md",
        '"Module Boundaries"). For the live shape and callers, query the',
        'code-graph tool (AGENTS.md "How to navigate the codebase"); a',
        "hand-curated table drifts from the code.",
    ),
    "Allowed Dependencies": (
        "Module-boundary rules live in tools/prism/importlinter.ini (each",
        "module's protected contract and its allowed_importers) and are",
        "enforced at commit time by the imports stage of make verify",
        "(ADR-0005). A README table is redundant with the gate and decays the",
        "moment the contracts change. Declaring a new dependency is",
        'approval-gated (AGENTS.md "When to stop and ask the developer" #4).',
    ),
    "Known Callers": (
        "Caller lists are graph-discoverable: query the code-graph tool",
        '(impact <Symbol>; AGENTS.md "How to navigate the codebase"). A',
        "hand-curated list rots on every new caller.",
    ),
    "Subscribed Events": (
        "Subscriptions are graph-discoverable. A subscriber declares the",
        "emitter as a dependency in tools/prism/importlinter.ini; the emitter",
        'documents its events in its own README\'s "## Emitted Events"',
        "section; event naming and the payload envelope are fixed by an ADR",
        "when a downstream first adds events (src/MODULES-README.md",
        '"Module Boundaries"). Load-bearing event semantics (idempotency,',
        'ordering, error handling) belong in "## Hard Rules".',
    ),
}
FIX_FORBIDDEN = (
    "fix: delete the section; move any load-bearing invariant (write-only,"
    " append-only, never-throws, no-PII, idempotency, ordering) into"
    ' "## Hard Rules"'
)

ATX_HEADING = re.compile(r"^ {0,3}(#{1,6})(?:[ \t]+(.*?))?(?:[ \t]+#+)?[ \t]*$")
SETEXT_UNDERLINE = re.compile(r"^ {0,3}(?:-+|=+)[ \t]*$")
SETEXT_H2_UNDERLINE = re.compile(r"^ {0,3}-+[ \t]*$")
# An ADR id is NNNN, the template's run, or <ns>-NNNN, a copy's own (ADR-0046): a
# namespace starts with a letter, so no bare number can reach it. Each id and file name
# pattern is ASCII [0-9] used with fullmatch: \d takes other scripts' digits, and $
# matches before a trailing newline.
NAMESPACE = r"[a-z][a-z0-9]{1,15}"
ADR_ID = rf"(?:{NAMESPACE}-)?[0-9]{{4}}"
ADR_NAME = re.compile(rf"({ADR_ID})-[a-z0-9]+(?:-[a-z0-9]+)*\.md")
FRONT_MATTER_KEY = re.compile(r"^([A-Za-z_][A-Za-z0-9_-]*):(.*)$")
BODY_STATUS = re.compile(r"^- \*\*Status:\*\*(.*)$")
STATUS_GRAMMAR = re.compile(
    rf"(Proposed|Accepted|Deprecated|Superseded by ADR-({ADR_ID}))( \(.+\))?"
)
INDEX_LINK = re.compile(rf"\[({ADR_ID})\]\(([^()\s]+)\)")
TABLE_SEPARATOR = re.compile(r"^\|(?:[ \t]*:?-+:?[ \t]*\|)+$")
INDEX_HEADER = ["Number", "Title", "Status"]
INDEX_ROW_PATTERN = "| [NNNN](NNNN-kebab-case-title.md) | Title | Status |"

# Front-matter status (docs/adr/template.md) -> the word the body Status
# line and the Index row use (docs/adr/README.md "Format").
FRONT_MATTER_STATUSES = {
    "proposed": "Proposed",
    "accepted": "Accepted",
    "deprecated": "Deprecated",
    "superseded": "Superseded",
}
STATUS_VOCABULARY = (
    "Proposed, Accepted, Deprecated or Superseded by ADR-NNNN, optionally"
    " followed by ' (qualifier)'"
)


@dataclass(frozen=True)
class Violation:
    where: str
    what: str
    detail: tuple[str, ...] = ()

    def render(self) -> str:
        lines = [f"{STAGE}: FAIL - {self.where}: {self.what}"]
        lines.extend(f"  {text}" for text in self.detail)
        return "\n".join(lines)


@dataclass(frozen=True)
class Located:
    line: int
    value: str


@dataclass
class TextFile:
    path: str
    lines: list[str] | None
    error: str | None


@dataclass
class AdrFile:
    path: str
    name: str
    number: str
    error: str | None = None
    has_front_matter: bool = False
    front_matter_closed: bool = False
    keys: dict[str, list[Located]] = field(default_factory=dict)
    bad_front_matter_lines: list[int] = field(default_factory=list)
    body_status: list[Located] = field(default_factory=list)
    body_start: int = 0  # index of the first line after the front-matter

    def single(self, key: str) -> Located | None:
        values = self.keys.get(key, [])
        return values[0] if len(values) == 1 else None


@dataclass(frozen=True)
class IndexRow:
    line: int
    number: str
    target: str
    status: str


@dataclass
class Index:
    error: str | None = None
    heading_line: int | None = None
    problems: list[Violation] = field(default_factory=list)
    rows: list[IndexRow] = field(default_factory=list)

    @property
    def usable(self) -> bool:
        return self.error is None and self.heading_line is not None


@dataclass
class Tree:
    readmes: list[TextFile]
    adrs: list[AdrFile]
    misnamed: list[str]
    index: Index

    def rows_for(self, name: str) -> list[IndexRow]:
        return [row for row in self.index.rows if row.target == name]


@dataclass(frozen=True)
class StatusSource:
    label: str
    where: str
    raw: str
    word: str  # "Accepted", ... or "?<raw>" when the value is not in the vocabulary
    number: str | None  # the NNNN of "Superseded by ADR-NNNN"


def read_lines(path: Path) -> tuple[list[str] | None, str | None]:
    if not path.is_file():
        return None, "not found"
    try:
        return path.read_text(encoding="utf-8").split("\n"), None
    except (OSError, UnicodeDecodeError) as exc:
        return None, f"cannot be read as UTF-8 text ({exc})"


def heading_key(title: str) -> str:
    return " ".join(title.casefold().split())


def setext_h2_title(lines: list[str], i: int) -> str | None:
    """The title of a Setext H2 whose text ends on line i, or None."""
    if i + 1 >= len(lines) or not SETEXT_H2_UNDERLINE.match(lines[i + 1]):
        return None
    if not lines[i].strip() or lines[i].startswith("    "):
        return None
    if SETEXT_UNDERLINE.match(lines[i]) or ATX_HEADING.match(lines[i]):
        return None
    start = i
    while (
        start > 0
        and lines[start - 1].strip()
        and not ATX_HEADING.match(lines[start - 1])
        and not SETEXT_UNDERLINE.match(lines[start - 1])
    ):
        start -= 1
    return " ".join(text.strip() for text in lines[start : i + 1])


def h2_titles(lines: list[str]) -> list[tuple[int, str]]:
    """(line number, title) of every ATX and Setext H2."""
    found = []
    for i, line in enumerate(lines):
        atx = ATX_HEADING.match(line)
        if atx:
            if len(atx.group(1)) == 2 and atx.group(2):
                found.append((i + 1, atx.group(2)))
            continue
        title = setext_h2_title(lines, i)
        if title:
            found.append((i + 1, title))
    return found


def scalar(raw: str) -> str:
    """A front-matter scalar: quotes and a trailing # comment removed."""
    raw = raw.strip()
    if raw[:1] in {'"', "'"}:
        end = raw.find(raw[0], 1)
        return raw[1:end] if end > 0 else raw
    return re.sub(r"[ \t]#.*$", "", raw).strip()


def parse_adr(path: Path, number: str) -> AdrFile:
    lines, error = read_lines(path)
    adr = AdrFile(path=path.as_posix(), name=path.name, number=number, error=error)
    if lines is not None:
        fill_adr(adr, lines)
    return adr


def fill_adr(adr: AdrFile, lines: list[str]) -> None:
    """Parse an ADR's front-matter keys and body Status lines into `adr`."""
    body_start = 0
    if lines[0].rstrip() == "---":
        adr.has_front_matter = True
        close = next(
            (i for i in range(1, len(lines)) if lines[i].rstrip() == "---"), None
        )
        if close is None:
            body_start = 1
        else:
            adr.front_matter_closed = True
            body_start = close + 1
            for i in range(1, close):
                text = lines[i]
                if not text.strip() or text.lstrip().startswith("#"):
                    continue
                if text[0] in " \t":
                    continue  # a nested value, e.g. a block-list item
                key = FRONT_MATTER_KEY.match(text)
                if key is None:
                    adr.bad_front_matter_lines.append(i + 1)
                    continue
                adr.keys.setdefault(key.group(1), []).append(
                    Located(i + 1, scalar(key.group(2)))
                )
    adr.body_start = body_start
    for i in range(body_start, len(lines)):
        status = BODY_STATUS.match(lines[i])
        if status:
            adr.body_status.append(Located(i + 1, status.group(1).strip()))


def table_cells(line: str) -> list[str] | None:
    text = line.strip()
    if len(text) < 2 or not text.startswith("|") or not text.endswith("|"):
        return None
    if text.endswith("\\|"):
        return None
    return [cell.strip() for cell in re.split(r"(?<!\\)\|", text[1:-1])]


def parse_index(path: Path) -> Index:
    lines, error = read_lines(path)
    return index_from(path.as_posix(), lines, error)


def index_from(where: str, lines: list[str] | None, error: str | None) -> Index:
    """The ADR Index table, parsed from the lines of the file at `where`."""
    index = Index(error=error)
    if lines is None:
        return index
    for i, line in enumerate(lines):
        atx = ATX_HEADING.match(line)
        if atx and len(atx.group(1)) == 2 and (atx.group(2) or "").strip() == "Index":
            index.heading_line = i + 1
            break
    if index.heading_line is None:
        return index
    table = []
    for i in range(index.heading_line, len(lines)):
        atx = ATX_HEADING.match(lines[i])
        if atx and len(atx.group(1)) <= 2:
            break
        if lines[i].lstrip().startswith("|"):
            table.append(i)
    if not table:
        index.problems.append(
            Violation(
                f"{where}:{index.heading_line}",
                "the '## Index' section has no table",
                (
                    f"fix: add the table: | Number | Title | Status |, then one {INDEX_ROW_PATTERN} row per ADR",
                ),
            )
        )
        return index
    header, rows = table[0], table[1:]
    if table_cells(lines[header]) != INDEX_HEADER:
        index.problems.append(
            Violation(
                f"{where}:{header + 1}",
                "Index table header must be '| Number | Title | Status |'",
                ("fix: restore the header row and its |---|---|---| separator",),
            )
        )
    if rows and TABLE_SEPARATOR.match(lines[rows[0]].strip()):
        rows = rows[1:]
    else:
        index.problems.append(
            Violation(
                f"{where}:{header + 2}",
                "Index table header is not followed by a |---|---|---| separator row",
                ("fix: add the separator row under the header",),
            )
        )
    for i in rows:
        cells = table_cells(lines[i])
        link = INDEX_LINK.fullmatch(cells[0]) if cells and len(cells) == 3 else None
        if cells is None or len(cells) != 3 or link is None:
            index.problems.append(
                Violation(
                    f"{where}:{i + 1}",
                    f"malformed Index row: {lines[i].strip()!r}",
                    (f"fix: every row is {INDEX_ROW_PATTERN}",),
                )
            )
            continue
        number, target = link.groups()
        if not target.startswith(number + "-"):
            index.problems.append(
                Violation(
                    f"{where}:{i + 1}",
                    f"Index row link text [{number}] does not match its target {target}",
                    (
                        "fix: the link text is the target file's ADR id, NNNN or <ns>-NNNN",
                    ),
                )
            )
        index.rows.append(IndexRow(i + 1, number, target, cells[2]))
    return index


def load_tree() -> Tree:
    readmes = []
    for path in sorted(SRC.glob("*/README.md")):
        lines, error = read_lines(path)
        readmes.append(TextFile(path.as_posix(), lines, error))
    adrs, misnamed = [], []
    if ADR_DIR.is_dir():
        for path in sorted(ADR_DIR.glob("*.md")):
            if path.name in NOT_ADRS:
                continue
            name = ADR_NAME.fullmatch(path.name)
            if name is None:
                misnamed.append(path.as_posix())
            else:
                adrs.append(parse_adr(path, name.group(1)))
    return Tree(readmes, adrs, misnamed, parse_index(INDEX))


def blob_lines(data: bytes | None) -> tuple[list[str] | None, str | None]:
    """read_lines() for a file's bytes in a commit, None where the commit has none."""
    if data is None:
        return None, "not found"
    try:
        return data.decode("utf-8").split("\n"), None
    except UnicodeDecodeError as exc:
        return None, f"cannot be read as UTF-8 text ({exc})"


def tree_in(rev: str) -> Tree:
    """load_tree() for the tree commit `rev` holds, read from git, not the worktree:
    the same module READMEs, ADR files and Index, in the same order."""
    folders = (SRC.as_posix(), ADR_DIR.as_posix())
    raw = git_ok("ls-tree", "-r", "-z", "--full-tree", rev, "--", *folders)
    oids = {path: fields[2] for fields, path in listing(raw) if fields[1] == "blob"}
    blobs = read_blobs(oids.values())

    def lines_of(path: str) -> tuple[list[str] | None, str | None]:
        return blob_lines(blobs[oids[path]] if path in oids else None)

    paths = sorted(oids, key=lambda path: path.split("/"))
    readmes = [
        TextFile(path, *lines_of(path))
        for path in paths
        if len(path.split("/")) == 3
        and path.split("/")[0] == SRC.as_posix()
        and path.endswith("/README.md")
    ]
    adrs, misnamed = [], []
    for path in paths:
        folder, _, filename = path.rpartition("/")
        if folder != ADR_DIR.as_posix() or not filename.endswith(".md"):
            continue
        if filename in NOT_ADRS:
            continue
        name = ADR_NAME.fullmatch(filename)
        if name is None:
            misnamed.append(path)
            continue
        lines, error = lines_of(path)
        adr = AdrFile(path=path, name=filename, number=name.group(1), error=error)
        if lines is not None:
            fill_adr(adr, lines)
        adrs.append(adr)
    index = index_from(INDEX.as_posix(), *lines_of(INDEX.as_posix()))
    return Tree(readmes, adrs, misnamed, index)


def parse_status(value: str) -> tuple[str, str | None] | None:
    status = STATUS_GRAMMAR.fullmatch(value)
    if status is None:
        return None
    word = "Superseded" if status.group(2) else status.group(1)
    return word, status.group(2)


def lines_list(located: list[Located]) -> str:
    return ", ".join(str(item.line) for item in located)


def split_id(adr_id: str) -> tuple[str, int]:
    """(namespace, number) of an ADR id; the namespace is "" for a bare NNNN."""
    namespace, _, number = adr_id.rpartition("-")
    return namespace, int(number)


def adr_id_of(path: str) -> str:
    """The ADR id a docs/adr/ file name holds, or "?" for a name that is not one."""
    match = ADR_NAME.fullmatch(path.rpartition("/")[2])
    return match.group(1) if match else "?"


# --- rules: each returns its violations; RULES runs them in order ----------


def check_module_readmes(tree: Tree) -> list[Violation]:
    """Rule M1: no forbidden H2 in any src/<module>/README.md."""
    if not tree.readmes:
        return [
            Violation(
                f"{SRC.as_posix()}/",
                "no src/*/README.md found (expected at least one module README)",
                (
                    "fix: run from the repo root; every module needs"
                    ' src/<module>/README.md (src/MODULES-README.md "New-module minimum")',
                ),
            )
        ]
    forbidden = {heading_key(title): title for title in FORBIDDEN_H2}
    out = []
    for readme in tree.readmes:
        if readme.lines is None:
            out.append(Violation(readme.path, f"{readme.error}"))
            continue
        for line, title in h2_titles(readme.lines):
            canonical = forbidden.get(heading_key(title))
            if canonical is None:
                continue
            written = readme.lines[line - 1].strip()
            what = f'forbidden section "## {canonical}"'
            if written != f"## {canonical}":
                what += f" (written as {written!r})"
            out.append(
                Violation(
                    f"{readme.path}:{line}",
                    what,
                    (*FORBIDDEN_H2[canonical], FIX_FORBIDDEN),
                )
            )
    return out


def check_adr_filenames(tree: Tree) -> list[Violation]:
    """Rule A1: every docs/adr/*.md but README.md and template.md is an ADR name."""
    return [
        Violation(
            path,
            "not an ADR file name: ADR files are named NNNN-kebab-case-title.md"
            ' (docs/adr/README.md "Format")',
            (
                "fix: rename it to NNNN-kebab-case-title.md with the next free"
                " number, or move it out of docs/adr/ (only README.md and"
                " template.md are not ADRs); a copy's own ADR is"
                " <ns>-NNNN-kebab-case-title.md, with <ns> its adr_namespace"
                " (ADR-0046)",
            ),
        )
        for path in tree.misnamed
    ]


def check_front_matter(tree: Tree) -> list[Violation]:
    """Rule A2: front-matter opens and closes, with one `id` and one `status`."""
    out = []
    copy = "fix: copy the front-matter block from docs/adr/template.md"
    for adr in tree.adrs:
        if adr.error is not None:
            out.append(Violation(adr.path, adr.error))
            continue
        if not adr.has_front_matter:
            out.append(
                Violation(
                    f"{adr.path}:1",
                    "no YAML front-matter: line 1 must be '---'",
                    (copy,),
                )
            )
            continue
        if not adr.front_matter_closed:
            out.append(
                Violation(
                    adr.path,
                    "front-matter opened on line 1 is never closed by a '---' line",
                    (copy,),
                )
            )
            continue
        for line in adr.bad_front_matter_lines:
            out.append(
                Violation(
                    f"{adr.path}:{line}",
                    "front-matter line is not 'key: value'",
                    (copy,),
                )
            )
        for key, example in (
            ("id", f'id: "{adr.number}"'),
            ("status", "status: proposed"),
        ):
            values = adr.keys.get(key, [])
            if not values:
                out.append(
                    Violation(
                        adr.path,
                        f"front-matter has no '{key}:' key",
                        (f"fix: add {example} (docs/adr/template.md)",),
                    )
                )
            elif len(values) > 1:
                out.append(
                    Violation(
                        f"{adr.path}:{values[1].line}",
                        f"front-matter '{key}:' appears {len(values)} times"
                        f" (lines {lines_list(values)})",
                        ("fix: keep exactly one",),
                    )
                )
    return out


def check_status_vocabulary(tree: Tree) -> list[Violation]:
    """Rule A3: every status value is in the Status vocabulary."""
    out = []
    for adr in tree.adrs:
        status = adr.single("status")
        if status is not None and status.value not in FRONT_MATTER_STATUSES:
            out.append(
                Violation(
                    f"{adr.path}:{status.line}",
                    f"front-matter status {status.value!r} is not one of"
                    " proposed, accepted, deprecated, superseded",
                    ("fix: use one of those lowercase words (docs/adr/template.md)",),
                )
            )
        for body in adr.body_status:
            if parse_status(body.value) is None:
                out.append(
                    Violation(
                        f"{adr.path}:{body.line}",
                        f"body Status {body.value!r} is not a Status value:"
                        f" {STATUS_VOCABULARY}",
                        ('fix: use a Status value (docs/adr/README.md "Format")',),
                    )
                )
    for row in tree.index.rows:
        if parse_status(row.status) is None:
            out.append(
                Violation(
                    f"{INDEX.as_posix()}:{row.line}",
                    f"Index row for {row.target} has status {row.status!r},"
                    f" which is not a Status value: {STATUS_VOCABULARY}",
                    ("fix: use the Status value the ADR's own Status line uses",),
                )
            )
    return out


def check_body_status_line(tree: Tree) -> list[Violation]:
    """Rule A4: exactly one body Status line."""
    out = []
    for adr in tree.adrs:
        if adr.error is not None:
            continue
        if not adr.body_status:
            out.append(
                Violation(
                    adr.path,
                    "no body Status line ('- **Status:** ...' under the H1)",
                    ("fix: add it as docs/adr/template.md does",),
                )
            )
        elif len(adr.body_status) > 1:
            out.append(
                Violation(
                    f"{adr.path}:{adr.body_status[1].line}",
                    f"{len(adr.body_status)} body Status lines"
                    f" (lines {lines_list(adr.body_status)})",
                    ("fix: keep exactly one",),
                )
            )
    return out


def status_sources(tree: Tree, adr: AdrFile) -> list[StatusSource]:
    sources = []
    status = adr.single("status")
    if status is not None:
        word = FRONT_MATTER_STATUSES.get(status.value, f"?{status.value}")
        sources.append(
            StatusSource(
                "front-matter status",
                f"{adr.path}:{status.line}",
                status.value,
                word,
                None,
            )
        )
    located = [("body Status line", adr.path, adr.body_status)]
    rows = tree.rows_for(adr.name)
    if rows:
        located.append(
            ("Index row", INDEX.as_posix(), [Located(rows[0].line, rows[0].status)])
        )
    for label, path, values in located:
        if len(values) != 1:
            continue
        parsed = parse_status(values[0].value)
        word, number = parsed if parsed else (f"?{values[0].value}", None)
        sources.append(
            StatusSource(
                label, f"{path}:{values[0].line}", values[0].value, word, number
            )
        )
    return sources


def agree(a: StatusSource, b: StatusSource) -> bool:
    if a.word != b.word:
        return False
    return a.number is None or b.number is None or a.number == b.number


def expected_value(source: StatusSource, model: StatusSource) -> str:
    if source.label == "front-matter status":
        return model.word.lower()
    if model.word == "Superseded":
        return f"Superseded by ADR-{model.number or 'NNNN'}"
    return model.word


def check_status_agreement(tree: Tree) -> list[Violation]:
    """Rule A5: front-matter, body Status line and Index row say one status."""
    out = []
    numbers = {adr.number for adr in tree.adrs}
    for adr in tree.adrs:
        sources = status_sources(tree, adr)
        if not all(agree(a, b) for a in sources for b in sources):
            odd = [
                s
                for s in sources
                if not any(agree(s, o) for o in sources if o is not s)
            ]
            rest = [s for s in sources if s not in odd]
            said = "; ".join(f"{s.label} ({s.where}) says {s.raw!r}" for s in sources)
            if (
                len(odd) == 1
                and len(rest) >= 2
                and all(agree(a, b) for a in rest for b in rest)
            ):
                model = next((s for s in rest if s.number), rest[0])
                fix = (
                    f"fix: set the {odd[0].label} ({odd[0].where}) to"
                    f" {expected_value(odd[0], model)!r} to match the other two, or"
                    " change all three deliberately in one commit; only the human"
                    " approves proposed to accepted, by hand or through a signed"
                    " accept's bookkeeping commit (ADR-0030)"
                )
                where = odd[0].where
            else:
                fix = (
                    "fix: make the front-matter status (lowercase), the body Status"
                    " line and the Index row say one status, in one commit"
                    ' (docs/adr/README.md "Approval")'
                )
                where = sources[0].where
            out.append(
                Violation(where, f"ADR-{adr.number} status disagrees: {said}", (fix,))
            )
        named = {}
        for source in sources:
            if source.number and source.number not in named:
                named[source.number] = source
        for number, source in named.items():
            if number == adr.number:
                out.append(
                    Violation(
                        source.where,
                        f"{source.raw!r} names ADR-{number} itself",
                        ("fix: name the ADR that supersedes this one",),
                    )
                )
            elif number not in numbers:
                out.append(
                    Violation(
                        source.where,
                        f"{source.raw!r} names no ADR file (no docs/adr/{number}-*.md)",
                        ("fix: name an existing ADR's number",),
                    )
                )
        superseded_by = adr.single("superseded_by")
        status = adr.single("status")
        if superseded_by is None:
            continue
        where = f"{adr.path}:{superseded_by.line}"
        if status is None or status.value != "superseded":
            shown = status.value if status else "missing"
            out.append(
                Violation(
                    where,
                    f"superseded_by is set but status is {shown!r}",
                    ("fix: set status: superseded, or remove superseded_by",),
                )
            )
        for source in sources:
            if source.number and source.number != superseded_by.value:
                out.append(
                    Violation(
                        where,
                        f"front-matter superseded_by {superseded_by.value!r} disagrees"
                        f" with {source.raw!r} ({source.label}, {source.where})",
                        ("fix: make superseded_by and the Status lines name one ADR",),
                    )
                )
                break
    return out


def check_index_table(tree: Tree) -> list[Violation]:
    """Rule I1: docs/adr/README.md has an '## Index' table of well-formed rows."""
    where = INDEX.as_posix()
    if tree.index.error is not None:
        return [
            Violation(
                where,
                f"{tree.index.error} (the ADR Index lives there)",
                ('fix: restore docs/adr/README.md with its "## Index" table',),
            )
        ]
    if tree.index.heading_line is None:
        return [
            Violation(
                where,
                "no '## Index' section",
                ("fix: restore the '## Index' heading above the ADR table",),
            )
        ]
    return list(tree.index.problems)


def check_missing_rows(tree: Tree) -> list[Violation]:
    """Rule I2: every ADR file has an Index row."""
    if not tree.index.usable:
        return []
    return [
        Violation(
            adr.path,
            f"no row in the {INDEX.as_posix()} Index",
            (
                "fix: add one in the same commit that creates the ADR:"
                f" | [{adr.number}]({adr.name}) | Title | Status |",
            ),
        )
        for adr in tree.adrs
        if not tree.rows_for(adr.name)
    ]


def check_orphan_rows(tree: Tree) -> list[Violation]:
    """Rule I3: every Index row points to an ADR file."""
    names = {adr.name for adr in tree.adrs}
    return [
        Violation(
            f"{INDEX.as_posix()}:{row.line}",
            f"Index row points to {row.target}, which is not an ADR file in docs/adr/",
            ("fix: point the row at an existing ADR file, or delete the row",),
        )
        for row in tree.index.rows
        if row.target not in names
    ]


def check_duplicate_rows(tree: Tree) -> list[Violation]:
    """Rule I4: no ADR file has more than one Index row."""
    out = []
    for target, count in Counter(row.target for row in tree.index.rows).items():
        if count < 2:
            continue
        rows = tree.rows_for(target)
        out.append(
            Violation(
                f"{INDEX.as_posix()}:{rows[1].line}",
                f"{target} has {count} Index rows"
                f" (lines {', '.join(str(row.line) for row in rows)})",
                ("fix: keep exactly one row per ADR file",),
            )
        )
    return out


def check_number_gaps(tree: Tree) -> list[Violation]:
    """Rule N1: within each namespace, ADR numbers run 0001..N with no gap."""
    out = []
    spaces: dict[str, set[int]] = {}
    for adr in tree.adrs:
        namespace, number = split_id(adr.number)
        spaces.setdefault(namespace, set()).add(number)
        if number == 0:
            out.append(
                Violation(
                    adr.path,
                    "ADR numbers start at 0001",
                    ("fix: renumber it to the next free number",),
                )
            )
    for namespace, numbers in sorted(spaces.items()):
        top = max(numbers)
        missing = sorted(set(range(1, top + 1)) - numbers)
        prefix = f"{namespace}-" if namespace else ""
        what = f"in the namespace {namespace} " if namespace else ""
        if missing:
            out.append(
                Violation(
                    f"{ADR_DIR.as_posix()}/",
                    f"ADR numbering {what}has a gap: "
                    + ", ".join(f"{prefix}{n:04d}" for n in missing)
                    + f" missing (files run up to {prefix}{top:04d})",
                    (
                        "fix: numbers are sequential and never reused"
                        ' (docs/adr/README.md "Numbering"): give an uncommitted new'
                        " ADR the next free number, or restore a deleted ADR"
                        " (deprecate or supersede it instead of deleting it)",
                    ),
                )
            )
    return out


def check_number_reuse(tree: Tree) -> list[Violation]:
    """Rule N2: no number is used twice; front-matter id equals the file's number."""
    out = []
    for number, count in sorted(Counter(adr.number for adr in tree.adrs).items()):
        if count < 2:
            continue
        files = ", ".join(adr.name for adr in tree.adrs if adr.number == number)
        out.append(
            Violation(
                f"{ADR_DIR.as_posix()}/",
                f"ADR number {number} is used by {count} files: {files}",
                (
                    "fix: numbers are never reused; give the newer ADR the next free number",
                ),
            )
        )
    for adr in tree.adrs:
        adr_id = adr.single("id")
        if adr_id is not None and adr_id.value != adr.number:
            out.append(
                Violation(
                    f"{adr.path}:{adr_id.line}",
                    f"front-matter id {adr_id.value!r} does not match the file's"
                    f" number {adr.number}",
                    (f'fix: set id: "{adr.number}"',),
                )
            )
    return out


def check_namespaces(tree: Tree) -> list[Violation]:
    """Rule N3: a tree's own ADRs use one namespace (ADR-0046). The structure stage's
    rule 8m holds that namespace to tools/prism/project.toml's adr_namespace."""
    spaces = sorted({split_id(adr.number)[0] for adr in tree.adrs} - {""})
    if len(spaces) < 2:
        return []
    return [
        Violation(
            f"{ADR_DIR.as_posix()}/",
            f"ADR files use {len(spaces)} namespaces ({', '.join(spaces)}): a copy's"
            " own ADRs are all in its one adr_namespace (ADR-0046)",
            (
                "fix: name each of this copy's own ADRs <adr_namespace>-NNNN-"
                "kebab-case-title.md, with the namespace in tools/prism/project.toml",
            ),
        )
    ]


RULES: tuple[Callable[[Tree], list[Violation]], ...] = (
    check_module_readmes,
    check_adr_filenames,
    check_front_matter,
    check_status_vocabulary,
    check_body_status_line,
    check_status_agreement,
    check_index_table,
    check_missing_rows,
    check_orphan_rows,
    check_duplicate_rows,
    check_number_gaps,
    check_number_reuse,
    check_namespaces,
)


# --- history rules H1-H6 (ADR-0023 section 6) --------------------------------
#
# A snapshot maps each protected path to its bytes. The rules compare two
# snapshots path by path, so a path whose bytes did not change is never
# reported. git access follows tools/prism/coverage-floor-check.py.

HISTORY_PATHS = ("docs/adr", "ledger")
LEDGER_README = "ledger/README.md"
STATUS_RANK = {"proposed": 0, "accepted": 1, "deprecated": 2, "superseded": 3}
UNFROZEN_KEYS = frozenset({"status", "superseded_by", "notes"})
DATED_ENTRY = re.compile(r"^\*\*([0-9]{4}-[0-9]{2}-[0-9]{2})")
COMMIT_ID = re.compile(r"^(?:[0-9a-f]{40}|[0-9a-f]{64})$")
FROZEN_RULE = (
    "An ADR that is not proposed is frozen: only its front-matter status:,"
    " superseded_by: and notes:, its body Status line and an appended"
    " '## Corrections' section of dated entries may change (ADR-0023 section 6)."
)
LEDGER_FIX = (
    "fix: restore the file's committed bytes and append instead; a ledger line"
    " is never edited or deleted (ledger/README.md)"
)
# The two violations of this template's own history that rule H4 refuses, made before
# the rule existed (2026-11-05). A copy made from an older template commit walks them
# when it merges the template (ADR-0047). Each is named by its commit, the parent it is
# judged against, its path and its rule, and nothing else is exempt: no other rule, path
# or parent in those commits, and nothing in any other commit. A constant, so no file a
# copy edits can widen it.
LEGACY_EXEMPT = frozenset(
    {
        (
            "77eacc22f08f88118fe0aded18fd87859d1d3fcc",
            "80a4f6a97abc31d9765a7d6cee11b1c38fd353dc",
            "docs/adr/0020-context-stats-and-per-agent-transcript-readers.md",
            "H4",
        ),
        (
            "37f116a053cfcc542e35f03f47bb514a2de00dd3",
            "74c3e7a2e94918a01a5b806815b892f0a45740b0",
            "docs/adr/0010-pip-audit-dependency-audit-gate.md",
            "H4",
        ),
    }
)
RULE_TAG = re.compile(r"\(rule (H[1-6])[,)]")

Snapshot = dict[str, bytes]


class HistoryError(Exception):
    """git cannot answer, or the push cannot be checked: the check fails closed."""


@dataclass(frozen=True)
class Migration:
    """The declared migration a comparison makes (ADR-0046): each listed ADR's old path
    and the path it moves to, the ids, and the old side's bytes to renumber."""

    mapping: dict[str, str]  # old id -> new id
    moves: dict[str, str]  # old path -> new path
    old: Snapshot

    @property
    def sources(self) -> dict[str, str]:
        return {new: old for old, new in self.moves.items()}

    @property
    def names(self) -> dict[str, str]:
        """Each moved file's old name -> new name, for renumbered()."""
        return {
            old.rpartition("/")[2]: new.rpartition("/")[2]
            for old, new in self.moves.items()
        }


@dataclass(frozen=True)
class Side:
    """What a comparison is against, and how its violations are labelled."""

    base: str  # "HEAD", or "parent <id>"
    tag: str  # appended to file:line: "", " (staged)", " (commit <id>, ...)"
    own: str | None = None  # the namespace of the new side's own ADRs, if it has one
    migration: Migration | None = None  # set only for the declared migration


# --- the declared migration (ADR-0046) ------------------------------------------
#
# A copy made before ADR-0046 numbered its own ADRs in the template's run. It moves
# them into its namespace once: init-repo.py migrate-adrs renames them, rewrites what
# renumbered() and renumbered_index() say, and sets adr_migrated in
# tools/prism/project.toml in the same commit. History accepts that commit's renames
# only where every ADR file is byte for byte renumbered() of its parent's. A copy that
# merged the template's ADRs first holds two files for a listed number: the one that
# is gone is the copy's, which moved, and the template's stays where it is.

PROJECT = "tools/prism/project.toml"
PROJECT_LINE = re.compile(r"([a-z_]+) = (?:\"([^\"\\]*)\"|'([^']*)')")
MIGRATION_PAIR = re.compile(rf"([0-9]{{4}}):({NAMESPACE})-([0-9]{{4}})")
# A listed id where renumbered() may rewrite one: a bare id in supersedes or
# superseded_by, an ADR-NNNN token, a link target's file name, a Superseded Status line.
BARE_TOKEN = re.compile(r"(?<![A-Za-z0-9_-])([0-9]{4})(?![A-Za-z0-9_-])")
ADR_TOKEN = re.compile(r"(?<![A-Za-z0-9_-])ADR-([0-9]{4})(?![0-9A-Za-z_])")
LINK_TARGET = re.compile(
    r"(\]\((?:[^()\s]*/)?)([0-9]{4}-[a-z0-9]+(?:-[a-z0-9]+)*\.md)((?:#[^()\s]*)?\))"
)
SUPERSEDED_LINE = re.compile(
    r"(- \*\*Status:\*\* Superseded by ADR-)([0-9]{4})(?![0-9])"
)
HEADING = re.compile(r"(# ADR-)([0-9]{4})(?![0-9A-Za-z_])")
INDEX_ROW_LINK = re.compile(r"(\|[ \t]*\[)([0-9]{4})(\]\()([0-9]{4}-[^()\s|]*)(\))")
INDEX_SUPERSEDED = re.compile(
    r"(\|[ \t]*Superseded by ADR-)([0-9]{4})((?: \([^|]*\))?[ \t]*\|[ \t]*)$"
)
ID_KEYS = frozenset({"supersedes", "superseded_by"})
MIGRATION_RULE = (
    "The declared migration (ADR-0046) moves only the ADRs adr_migrated lists, and"
    " every ADR file it leaves is renumbered() of its parent's: a moved ADR's id,"
    " heading, Superseded by Status line, links to moved files and supersedes and"
    " superseded_by ids, and each other ADR-NNNN citation in it either kept or"
    " renumbered, as the human chose; any other ADR's supersedes and superseded_by"
    " ids, its Superseded by ADR-NNNN Status line and its links to moved files."
    " docs/adr/README.md is renumbered_index() of its parent's and"
    " tools/prism/project.toml is migrated_project() of its parent's. No other path"
    " changes in that commit."
)
MIGRATION_FIX = (
    "fix: run tools/prism/init-repo.py migrate-adrs on a clean tree and commit"
    " its changes alone (docs/DOWNSTREAM.md)"
)


Cited = Callable[[str, re.Match[str]], bool]
# A comparison's reader: path -> (its old side's bytes, its new side's), None where absent.
Files = Callable[[str], tuple[bytes | None, bytes | None]]


def renumbered(
    text: str,
    mapping: Mapping[str, str],
    moves: Mapping[str, str],
    moved: bool,
    cited: Cited | None = None,
) -> str:
    """An ADR file's text once the migration is made: `mapping` is old id -> new id,
    `moves` each moved file's old name -> new name, and `moved` says whether this is
    one of them. Which file moves is given, not read from its id: a copy that merged
    the template's ADRs before migrating holds two files for one number, the
    template's, which stays, and its own, which moves.

    Pure, so the gate and init-repo.py migrate-adrs agree. A moved ADR gets its id, its
    heading's ADR-<old>, its body Status line's Superseded by ADR-<old>, its link
    targets to moved files and the listed ids in its supersedes and superseded_by
    renumbered. Its other ADR-<old> tokens for listed numbers are citations, and no
    text says whose ADR one names: this copy's, which moved, the template's of that
    number, or another project's, as ForgeKit's ADR-0036. `cited(line, match)` says
    which to renumber, and with no `cited` none is: the base the gate holds the new
    text to, with each citation in either form (citation_form). Any other ADR gets
    only the listed ids in supersedes and superseded_by, its body Status line's
    Superseded by ADR-<old>, and its link targets to moved files, which name a file by
    its whole name, so whose it is is never in doubt: no ADR-NNNN token in its body
    changes. A supersedes or superseded_by list goes on over indented lines and over
    "- " items at column 0, as YAML's block sequence allows.
    """

    def bare(match: re.Match[str]) -> str:
        return mapping.get(match.group(1), match.group(1))

    def token(match: re.Match[str]) -> str:
        return "ADR-" + mapping.get(match.group(1), match.group(1))

    def citation(line: str) -> Callable[[re.Match[str]], str]:
        def sub(match: re.Match[str]) -> str:
            if match.group(1) in mapping and cited is not None and cited(line, match):
                return token(match)
            return match.group(0)

        return sub

    def heading(match: re.Match[str]) -> str:
        return match.group(1) + mapping.get(match.group(2), match.group(2))

    def link(match: re.Match[str]) -> str:
        return (
            match.group(1) + moves.get(match.group(2), match.group(2)) + match.group(3)
        )

    def superseded(match: re.Match[str]) -> str:
        return match.group(1) + mapping.get(match.group(2), match.group(2))

    lines = text.split("\n")
    close = None
    if lines[0].rstrip() == "---":
        close = next(
            (i for i in range(1, len(lines)) if lines[i].rstrip() == "---"), None
        )
    in_ids = status_seen = heading_seen = False
    for i, line in enumerate(lines):
        if close is not None and 0 < i < close:
            key = FRONT_MATTER_KEY.match(line)
            if key is not None:
                in_ids = key.group(1) in ID_KEYS
            elif line.strip() and line[0] not in " \t-":
                in_ids = False
            if in_ids or (moved and key is not None and key.group(1) == "id"):
                line = BARE_TOKEN.sub(bare, line)
        elif i > (close or -1):
            if not status_seen and BODY_STATUS.match(line):
                status_seen = True
                line = SUPERSEDED_LINE.sub(superseded, line, count=1)
            elif moved and not heading_seen and HEADING.match(line):
                heading_seen = True
                line = HEADING.sub(heading, line, count=1)
        line = LINK_TARGET.sub(link, line)
        if moved:
            line = ADR_TOKEN.sub(citation(line), line)
        lines[i] = line
    return "\n".join(lines)


def migrated_project(text: str, namespace: str, pairs: str) -> str:
    """tools/prism/project.toml once the migration is made: adr_namespace and
    adr_migrated set, each appended after a blank line where a copy made before ADR-0046
    lacks it. Nothing else changes. Pure, as renumbered() is: init-repo.py migrate-adrs
    writes exactly this, and the gate holds the migration's commit to it."""
    for key, value in (("adr_namespace", namespace), ("adr_migrated", pairs)):
        pattern = re.compile(rf"^{key} = (?:\"[^\"]*\"|'[^']*')$", re.MULTILINE)
        line = f'{key} = "{value}"'
        found = pattern.search(text)
        if found is None:
            text = text.rstrip("\n") + f"\n\n{line}\n"
        else:
            text = text[: found.start()] + line + text[found.end() :]
    return text


def citations(
    text: str, mapping: Mapping[str, str], moves: Mapping[str, str]
) -> list[tuple[int, str, re.Match[str]]]:
    """(line number, line, match) of each citation in a moved ADR: an ADR-<old> token
    for a listed number that renumbered() leaves to `cited`, as its base has it."""
    base = renumbered(text, mapping, moves, True)
    return [
        (number, line, match)
        for number, line in enumerate(base.split("\n"), 1)
        for match in ADR_TOKEN.finditer(line)
        if match.group(1) in mapping
    ]


def citation_form(line: str, mapping: Mapping[str, str]) -> re.Pattern[str]:
    """A line of a moved ADR's base as the gate takes it: each citation in it may stay
    ADR-<old> or be ADR-<new>, as the human chose; nothing else in the line changes."""
    parts, at = [], 0
    for match in ADR_TOKEN.finditer(line):
        if match.group(1) not in mapping:
            continue
        new = "ADR-" + mapping[match.group(1)]
        parts += [
            re.escape(line[at : match.start()]),
            f"(?:{re.escape(match.group(0))}|{re.escape(new)})",
        ]
        at = match.end()
    return re.compile("".join([*parts, re.escape(line[at:])]), re.DOTALL)


def renumbered_index(
    text: str, mapping: Mapping[str, str], moves: Mapping[str, str]
) -> str:
    """docs/adr/README.md once the migration is made: each moved ADR's Index row, found
    by its file name, links its new id and file, and a Status cell's Superseded by
    ADR-<old> names the new id. Nothing else changes. Pure, as renumbered() is."""

    def row(match: re.Match[str]) -> str:
        old, name = match.group(2), match.group(4)
        if name not in moves or not name.startswith(f"{old}-") or old not in mapping:
            return match.group(0)
        return f"{match.group(1)}{mapping[old]}{match.group(3)}{moves[name]}{match.group(5)}"

    def cell(match: re.Match[str]) -> str:
        return (
            match.group(1)
            + mapping.get(match.group(2), match.group(2))
            + match.group(3)
        )

    lines = text.split("\n")
    heading = next(
        (i for i, line in enumerate(lines) if line.rstrip() == "## Index"), len(lines)
    )
    for i in range(heading + 1, len(lines)):
        if lines[i].lstrip().startswith("|"):
            line = INDEX_ROW_LINK.sub(row, lines[i], count=1)
            lines[i] = INDEX_SUPERSEDED.sub(cell, line, count=1)
    return "\n".join(lines)


@dataclass(frozen=True)
class Identity:
    """What history reads from one side's tools/prism/project.toml (ADR-0046)."""

    copy: bool  # its repo is not one of its inherited_names (ADR-0016)
    namespace: str  # adr_namespace
    migrated: str  # adr_migrated


def identity(raw: bytes | None) -> Identity:
    """The flat subset check-structure.sh's rule 8a reads; an absent file is the
    template's empty shape."""
    values: dict[str, str] = {}
    for line in (raw or b"").decode("utf-8", "replace").split("\n"):
        match = PROJECT_LINE.fullmatch(line)
        if match:
            values[match.group(1)] = match.group(2) or match.group(3) or ""
    repo = values.get("repo", "")
    copy = bool(repo) and repo not in values.get("inherited_names", "").split()
    return Identity(
        copy, values.get("adr_namespace", ""), values.get("adr_migrated", "")
    )


def own_namespace(paths: Iterable[str]) -> str | None:
    """The namespace of a side's own ADRs, or None where it has no ADR in one."""
    for path in sorted(paths):
        if protected(path) == "adr":
            namespace = split_id(adr_id_of(path))[0]
            if namespace:
                return namespace
    return None


def declared_migration(
    before: Identity,
    after: Identity,
    old_paths: set[str],
    new_paths: set[str],
    old: Snapshot,
    tag: str,
) -> tuple[list[Violation], Migration | None]:
    """The migration this comparison declares, or None, with why a declared one is
    refused. It is declared when the new side sets adr_migrated and the old side does
    not. It runs once, in a copy, whose old side has no ADR in a namespace: once one
    exists, rule H1 keeps it forever, so no second migration can follow."""
    if not after.migrated:
        return [], None
    where = f"{PROJECT}{tag}"
    if before.migrated:
        if after.migrated == before.migrated:
            return [], None
        return [
            Violation(
                where,
                "adr_migrated changed: it is set once, in the migration's own commit,"
                " and never changes after (rule H1, ADR-0046)",
                ("fix: restore its committed value",),
            )
        ], None
    problems = []
    if not after.copy:
        problems.append(
            "adr_migrated is set, but repo is one of inherited_names, so this is the"
            " template, whose own ADRs keep their numbers: only a copy migrates"
        )
    elif not re.fullmatch(NAMESPACE, after.namespace):
        problems.append(
            f"adr_migrated is set, but adr_namespace {after.namespace!r} is not a"
            f" namespace ({NAMESPACE})"
        )
    pairs = [MIGRATION_PAIR.fullmatch(pair) for pair in after.migrated.split(" ")]
    mapping = {p.group(1): f"{p.group(2)}-{p.group(3)}" for p in pairs if p}
    if not all(pairs):
        problems.append(
            f"adr_migrated {after.migrated!r} is not NNNN:<ns>-NNNN pairs, one space apart"
        )
    elif len(mapping) != len(pairs) or len(set(mapping.values())) != len(pairs):
        problems.append("adr_migrated lists an ADR id twice")
    if any(not new.startswith(f"{after.namespace}-") for new in mapping.values()):
        problems.append(
            f"adr_migrated moves an ADR outside adr_namespace {after.namespace!r}"
        )
    held = own_namespace(old_paths)
    if held is not None:
        problems.append(
            f"the old side already has ADRs in the namespace {held}: the migration"
            " runs once, before a copy has any"
        )
    moves = {}
    for old_id, new_id in sorted(mapping.items()):
        found = sorted(
            p for p in old_paths if protected(p) == "adr" and adr_id_of(p) == old_id
        )
        # The copy's file is the one that is gone; a template file of the same
        # number, merged in before the migration, stays.
        gone = [p for p in found if p not in new_paths]
        if len(gone) != 1:
            problems.append(
                f"adr_migrated lists ADR-{old_id}, but {len(gone)} of its"
                f" {len(found)} file(s) on the old side are gone, not one"
            )
            continue
        target = f"{ADR_DIR.as_posix()}/{new_id}{gone[0].rpartition('/')[2][4:]}"
        moves[gone[0]] = target
        if target not in new_paths or target in old_paths:
            problems.append(f"{gone[0]} is listed, but {target} is not its new file")
    if problems:
        return [
            Violation(where, f"{problem} (rule H1, ADR-0046)", (MIGRATION_FIX,))
            for problem in problems
        ], None
    return [], Migration(mapping, moves, old)


def first_difference(want: bytes, got: bytes) -> int:
    """The line of `got` where it first differs from `want`."""
    end = min(len(want), len(got))
    at = next((i for i in range(end) if want[i] != got[i]), end)
    return got.count(b"\n", 0, at) + 1


def check_migrated(
    path: str, old: bytes | None, new: bytes | None, side: Side, migration: Migration
) -> list[Violation]:
    """The declared migration's rule for one ADR path that differs: a listed ADR's
    file is its old file renumbered, and every other ADR is renumbered() of itself."""
    number = adr_id_of(path)
    if path in migration.moves:
        return []  # declared_migration proved it gone and its new file there
    source = migration.sources.get(path)
    if source is not None:
        old = migration.old.get(source)
        if old is None or new is None:
            return []
    elif old is None or new is None:
        what = "is new" if old is None else "is deleted or renamed"
        return [
            Violation(
                f"{path}{side.tag}",
                f"ADR-{number} {what} in the migration's commit, which adr_migrated"
                " does not declare (rule H1, ADR-0046)",
                (MIGRATION_RULE, MIGRATION_FIX),
            )
        ]
    want = renumbered(
        old.decode("utf-8", "surrogateescape"),
        migration.mapping,
        migration.names,
        source is not None,
    )
    if source is None:
        if new == want.encode("utf-8", "surrogateescape"):
            return []
        line = first_difference(want.encode("utf-8", "surrogateescape"), new)
    else:
        # A moved ADR: each citation in it may name this copy's ADR or another's of
        # that number, so it may stay ADR-<old> or be ADR-<new>, line by line.
        base = want.split("\n")
        got = new.decode("utf-8", "surrogateescape").split("\n")
        odd = [
            i
            for i in range(max(len(base), len(got)))
            if i >= len(base)
            or i >= len(got)
            or not citation_form(base[i], migration.mapping).fullmatch(got[i])
        ]
        if not odd:
            return []
        line = odd[0] + 1
    moved = f", the move of {source}," if source else ""
    return [
        Violation(
            f"{path}:{line}{side.tag}",
            f"ADR-{number}{moved} differs on line {line} from what the declared"
            f" migration leaves there (rule H1, ADR-0046)",
            (MIGRATION_RULE, MIGRATION_FIX),
        )
    ]


def check_unmoved(
    old: Snapshot, new: Snapshot, side: Side, only: set[str] | None = None
) -> list[Violation]:
    """The declared migration's rule for each ADR path whose bytes did not change
    (within `only`): compare() skips it, yet it too must be renumbered() of itself, so
    an ADR the migration rewrites, such as ADR-0001 superseded by a moved one, cannot
    be left as it was."""
    migration = side.migration
    if migration is None:
        return []
    out = []
    for path in sorted(set(old) & set(new)):
        if (
            protected(path) != "adr"
            or old[path] != new[path]
            or (only is not None and path not in only)
            or path in migration.moves
            or path in migration.sources
        ):
            continue
        raw = old[path]
        want = renumbered(
            raw.decode("utf-8", "surrogateescape"),
            migration.mapping,
            migration.names,
            False,
        ).encode("utf-8", "surrogateescape")
        if want != raw:
            line = first_difference(want, raw)
            out.append(
                Violation(
                    f"{path}:{line}{side.tag}",
                    f"ADR-{adr_id_of(path)} is unchanged, but the declared migration"
                    f" renumbers it on line {line} (rule H1, ADR-0046)",
                    (MIGRATION_RULE, MIGRATION_FIX),
                )
            )
    return out


def check_migrated_files(
    after: Identity, files: Files, side: Side, skip: frozenset[str] = frozenset()
) -> list[Violation]:
    """The declared migration's rule for docs/adr/README.md and
    tools/prism/project.toml: each is what the migration makes of its parent's,
    renumbered_index() and migrated_project(), and nothing else. A merge skips one the
    other side changed too, whose bytes resolve both (ADR-0047)."""
    migration = side.migration
    if migration is None:
        return []
    out = []
    index = INDEX.as_posix()
    old_index, new_index = files(index)
    old_project, new_project = files(PROJECT)

    def text(raw: bytes | None) -> str:
        return (raw or b"").decode("utf-8", "surrogateescape")

    wants: list[tuple[str, bytes | None, str]] = [
        (
            index,
            new_index,
            renumbered_index(text(old_index), migration.mapping, migration.names),
        ),
        (
            PROJECT,
            new_project,
            migrated_project(text(old_project), after.namespace, after.migrated),
        ),
    ]
    for path, new, made in wants:
        if path in skip:
            continue
        want = made.encode("utf-8", "surrogateescape")
        got = new or b""
        if got != want:
            line = first_difference(want, got)
            out.append(
                Violation(
                    f"{path}:{line}{side.tag}",
                    f"differs on line {line} from what the declared migration leaves"
                    " there (rule H1, ADR-0046)",
                    (MIGRATION_RULE, MIGRATION_FIX),
                )
            )
    return out


def check_migration_paths(changed: Iterable[str], side: Side) -> list[Violation]:
    """The declared migration's commit holds the migration alone: no path outside
    docs/adr/'s ADR files, its README.md and tools/prism/project.toml changes."""
    if side.migration is None:
        return []
    allowed = {INDEX.as_posix(), PROJECT}
    return [
        Violation(
            f"{path}{side.tag}",
            "changes in the declared migration's commit, which holds the migration"
            " alone (rule H1, ADR-0046)",
            (MIGRATION_RULE, MIGRATION_FIX),
        )
        for path in sorted(set(changed))
        if path not in allowed and protected(path) != "adr"
    ]


def git(*args: str, stdin: bytes | None = None) -> subprocess.CompletedProcess[bytes]:
    """Run git with `args` from the working directory; never raises on exit."""
    try:
        return subprocess.run(
            ["git", *args], input=stdin, capture_output=True, check=False
        )
    except OSError as exc:
        raise HistoryError(f"cannot run git ({exc})") from None


def git_ok(*args: str, stdin: bytes | None = None) -> bytes:
    """Return git's stdout for `args`; raise HistoryError if git fails."""
    done = git(*args, stdin=stdin)
    if done.returncode != 0:
        detail = done.stderr.decode("utf-8", "replace").strip()
        raise HistoryError(f"git {' '.join(args)} failed: {detail}")
    return done.stdout


def require_worktree() -> None:
    """Raise HistoryError unless the working directory is a worktree's root."""
    inside = git("rev-parse", "--is-inside-work-tree")
    if inside.returncode != 0 or inside.stdout.strip() != b"true":
        raise HistoryError(
            "not inside a git worktree - rules H1-H6 compare with git history,"
            " so the check fails closed"
        )
    top = git_ok("rev-parse", "--show-toplevel").decode("utf-8", "replace").strip()
    if Path(top).resolve() != Path.cwd().resolve():
        raise HistoryError(f"run from the repository root ({top}), so paths agree")


def protected(path: str) -> str | None:
    """'adr' or 'ledger' for a path rules H1-H6 protect, else None."""
    parent, _, name = path.rpartition("/")
    if parent == ADR_DIR.as_posix() and ADR_NAME.fullmatch(name):
        return "adr"
    if path.startswith("ledger/") and path != LEDGER_README:
        return "ledger"
    return None


def listing(raw: bytes) -> list[tuple[list[str], str]]:
    """(fields before the tab, path) of each entry of NUL-terminated git output."""
    out = []
    for entry in raw.split(b"\0"):
        if entry:
            meta, _, path = entry.partition(b"\t")
            out.append(
                (meta.decode("ascii").split(), path.decode("utf-8", "surrogateescape"))
            )
    return out


def tree_oids(rev: str) -> dict[str, str]:
    """Protected path -> blob id in commit `rev`."""
    raw = git_ok("ls-tree", "-r", "-z", "--full-tree", rev, "--", *HISTORY_PATHS)
    return {
        path: fields[2]
        for fields, path in listing(raw)
        if fields[1] == "blob" and protected(path)
    }


def read_blobs(oids: Iterable[str]) -> dict[str, bytes]:
    """Blob id -> bytes, read by one `git cat-file --batch`."""
    wanted = sorted(set(oids))
    if not wanted:
        return {}
    raw = git_ok(
        "cat-file", "--batch", stdin="".join(f"{oid}\n" for oid in wanted).encode()
    )
    blobs, pos = {}, 0
    for oid in wanted:
        end = raw.find(b"\n", pos)
        header = raw[pos:end].decode("ascii", "replace").split() if end >= 0 else []
        if len(header) != 3 or header[0] != oid or header[1] != "blob":
            raise HistoryError(f"git cat-file --batch cannot read blob {oid}")
        start = end + 1
        blobs[oid] = raw[start : start + int(header[2])]
        pos = start + int(header[2]) + 1
    return blobs


def read_worktree(paths: Iterable[str]) -> Snapshot:
    """Path -> bytes on disk (a symlink's target, as git stores it); absent paths left out."""
    snapshot = {}
    for path in paths:
        try:
            if os.path.islink(path):
                snapshot[path] = os.fsencode(os.readlink(path))
            elif os.path.isfile(path):
                snapshot[path] = Path(path).read_bytes()
        except OSError as exc:
            raise HistoryError(f"{path}: cannot be read ({exc})") from None
    return snapshot


def adr_text(path: str, raw: bytes) -> tuple[AdrFile, list[str]]:
    name = path.rpartition("/")[2]
    match = ADR_NAME.fullmatch(name)
    adr = AdrFile(path=path, name=name, number=match.group(1) if match else "?")
    lines = raw.decode("utf-8", "surrogateescape").split("\n")
    fill_adr(adr, lines)
    return adr, lines


def status_of(adr: AdrFile) -> tuple[str | None, int]:
    """The single front-matter status (None if missing or repeated) and its line."""
    values = adr.keys.get("status", [])
    if len(values) == 1:
        return values[0].value, values[0].line
    return None, values[1].line if len(values) > 1 else 1


def kept_lines(lines: list[str], adr: AdrFile) -> list[tuple[int, str]]:
    """(line number, text) of each line, less the lines rule H4 lets change.

    Those are the front-matter status:, superseded_by: and notes: keys, each
    with its indented continuation lines, and the first body Status line.
    """
    drop: set[int] = set()
    if adr.front_matter_closed:
        close = adr.body_start - 1
        i = 1
        while i < close:
            key = FRONT_MATTER_KEY.match(lines[i])
            if key is None or key.group(1) not in UNFROZEN_KEYS:
                i += 1
                continue
            last, j = i, i + 1
            while j < close and (not lines[j].strip() or lines[j][0] in " \t"):
                last = j if lines[j].strip() else last
                j += 1
            drop.update(range(i, last + 1))
            i = last + 1
    for i in range(adr.body_start, len(lines)):
        if BODY_STATUS.match(lines[i]):
            drop.add(i)
            break
    return [(i + 1, text) for i, text in enumerate(lines) if i not in drop]


def body_index(kept: list[tuple[int, str]], adr: AdrFile) -> int:
    """The index in `kept` of the first line after the front-matter."""
    return sum(1 for number, _ in kept if number - 1 < adr.body_start)


def top_headings(texts: list[str], start: int) -> list[tuple[int, int, str]]:
    """(index of the line that makes it a heading, level, title) of each H1 and H2."""
    found = []
    for i in range(start, len(texts)):
        atx = ATX_HEADING.match(texts[i])
        if atx:
            if len(atx.group(1)) <= 2:
                found.append((i, len(atx.group(1)), (atx.group(2) or "").strip()))
            continue
        above = texts[i - 1] if i > start else ""
        if (
            SETEXT_UNDERLINE.match(texts[i])
            and above.strip()
            and not above.startswith("    ")
            and not ATX_HEADING.match(above)
            and not SETEXT_UNDERLINE.match(above)
        ):
            found.append((i, 1 if "=" in texts[i] else 2, above.strip()))
    return found


def is_corrections(level: int, title: str) -> bool:
    return level == 2 and heading_key(title) == "corrections"


def real_date(text: str) -> bool:
    try:
        date.fromisoformat(text)
    except ValueError:
        return False
    return True


def check_frozen(
    old: tuple[AdrFile, list[str]],
    new: tuple[AdrFile, list[str]],
    old_status: str | None,
    side: Side,
) -> list[Violation]:
    """Rules H4 and H5 for an ADR that is not proposed on the old side."""
    adr = new[0]
    old_kept, new_kept = kept_lines(old[1], old[0]), kept_lines(new[1], adr)
    old_text = [text for _, text in old_kept]
    new_text = [text for _, text in new_kept]
    word = repr(old_status) if old_status else "no single status"
    frozen = f"ADR-{adr.number} is frozen ({word} in {side.base})"
    ends_with_newline = old_text[-1] == ""
    k = len(old_text) - 1 if ends_with_newline else len(old_text)
    mismatch = next(
        (i for i in range(k) if i >= len(new_text) or new_text[i] != old_text[i]), None
    )
    if mismatch is None and ends_with_newline and len(new_text) <= k:
        mismatch = k  # HEAD's last newline was removed
    if mismatch is not None:
        line = new_kept[min(mismatch, len(new_kept) - 1)][0]
        return [
            Violation(
                f"{adr.path}:{line}{side.tag}",
                f"{frozen}: line {line} differs from {side.base} (rule H4)",
                (
                    FROZEN_RULE,
                    f"fix: restore {side.base}'s text; append a correction as a"
                    " dated '## Corrections' entry at the end instead",
                ),
            )
        ]
    filled = [k + i for i, (_, text) in enumerate(new_kept[k:]) if text.strip()]
    if not filled:
        return []
    old_heads = top_headings(old_text, body_index(old_kept, old[0]))
    in_corrections = bool(old_heads) and is_corrections(*old_heads[-1][1:])
    opening = ATX_HEADING.match(new_text[filled[0]])
    opens = (
        not in_corrections
        and opening is not None
        and is_corrections(len(opening.group(1)), opening.group(2) or "")
    )
    if not in_corrections and not opens:
        line = new_kept[filled[0]][0]
        return [
            Violation(
                f"{adr.path}:{line}{side.tag}",
                f"{frozen}: line {line} is appended outside a '## Corrections'"
                " section (rule H4)",
                (
                    FROZEN_RULE,
                    "fix: open the appended text with a '## Corrections' heading",
                ),
            )
        ]
    added = [
        (index, level, title)
        for index, level, title in top_headings(new_text, body_index(new_kept, adr))
        if index >= k and not (opens and index == filled[0])
    ]
    if added:
        line = new_kept[added[0][0]][0]
        return [
            Violation(
                f"{adr.path}:{line}{side.tag}",
                f"{frozen}: line {line} appends an H{added[0][1]}, {added[0][2]!r};"
                " only one '## Corrections' section may be appended, with no"
                " other H1 or H2 (rule H4)",
                (
                    FROZEN_RULE,
                    "fix: make it part of a dated entry, as bold text or an H3",
                ),
            )
        ]
    entries = [index for index in filled if not (opens and index == filled[0])]
    at = entries[0] if entries else filled[0]
    dated = DATED_ENTRY.match(new_text[at]) if entries else None
    if dated is None or not real_date(dated.group(1)):
        line = new_kept[at][0]
        return [
            Violation(
                f"{adr.path}:{line}{side.tag}",
                f"ADR-{adr.number}: the appended Corrections text on line {line}"
                " does not open with a dated entry, **YYYY-MM-DD and a real date"
                " (rule H5)",
                (
                    "fix: open it as **YYYY-MM-DD, Session <id>.** followed by the"
                    " correction, the form of ADR-0016's '## Corrections' section",
                ),
            )
        ]
    return []


def check_adr_history(
    path: str, old: bytes | None, new: bytes | None, side: Side
) -> list[Violation]:
    """Rules H1-H5 for one ADR path whose bytes differ between the two sides."""
    number = adr_id_of(path)
    if side.migration is not None:
        return check_migrated(path, old, new, side, side.migration)
    if new is None:
        return [
            Violation(
                f"{path}{side.tag}",
                f"ADR-{number} is in {side.base} but is deleted or renamed here (rule H1)",
                (
                    f"fix: restore it from {side.base}; an ADR file is never deleted"
                    " or renamed - deprecate or supersede it instead"
                    ' (docs/adr/README.md "Numbering")',
                ),
            )
        ]
    after = adr_text(path, new)
    new_status, line = status_of(after[0])
    if old is None:
        if side.own is not None and not split_id(number)[0]:
            return [
                Violation(
                    f"{path}{side.tag}",
                    f"ADR-{number} is new, and this copy's own ADRs are in the"
                    f" namespace {side.own}: its new ADR is named {side.own}-NNNN, so"
                    " the template's bare numbers can never reach it (rule H3,"
                    " ADR-0046)",
                    (
                        f"fix: name it docs/adr/{side.own}-NNNN-kebab-case-title.md"
                        " with the next free number in that namespace, its id and"
                        f" heading ADR-{side.own}-NNNN",
                    ),
                )
            ]
        if new_status != "proposed":
            shown = repr(new_status) if new_status else "not a single status"
            return [
                Violation(
                    f"{path}:{line}{side.tag}",
                    f"ADR-{number} is not in {side.base}, so it is new, and its"
                    f" status is {shown}: a new ADR starts proposed (rule H3)",
                    (
                        "fix: set status: proposed, its body Status line and its Index"
                        " row to Proposed; it is accepted in a later commit the human"
                        " approves, by hand or through a signed accept's bookkeeping"
                        ' commit (docs/adr/README.md "Approval", ADR-0030)',
                    ),
                )
            ]
        return []
    before = adr_text(path, old)
    old_status = status_of(before[0])[0]
    out = []
    old_rank = STATUS_RANK.get(old_status or "")
    new_rank = STATUS_RANK.get(new_status or "")
    if old_rank is not None:
        if new_rank is None:
            shown = repr(new_status) if new_status else "not a single status"
            out.append(
                Violation(
                    f"{path}:{line}{side.tag}",
                    f"ADR-{number} status {shown} cannot be ranked against"
                    f" {old_status!r} in {side.base} (rule H2)",
                    (
                        "fix: use one status of proposed, accepted, deprecated,"
                        f" superseded, no earlier than {old_status!r}",
                    ),
                )
            )
        elif new_rank < old_rank:
            out.append(
                Violation(
                    f"{path}:{line}{side.tag}",
                    f"ADR-{number} status moved back from {old_status!r} in"
                    f" {side.base} to {new_status!r} (rule H2)",
                    (
                        f"fix: restore {old_status!r}. A status only moves forward:"
                        " proposed, accepted, deprecated, superseded. To change a"
                        " decision, write a new ADR that supersedes this one",
                    ),
                )
            )
    if old_status != "proposed":
        out.extend(check_frozen(before, after, old_status, side))
    return out


def json_object_problem(raw: bytes) -> str | None:
    """Why `raw` is not one JSON object (RFC 8259, UTF-8), or None."""

    def reject(name: str) -> None:
        raise ValueError(f"{name} is not JSON")

    try:
        value = json.loads(raw.decode("utf-8"), parse_constant=reject)
    except UnicodeDecodeError:
        return "not UTF-8"
    except ValueError as exc:
        return str(exc)
    if not isinstance(value, dict):
        kinds = {list: "array", str: "string", bool: "boolean", type(None): "null"}
        return f"a JSON {kinds.get(type(value), 'number')}, not an object"
    return None


def check_ledger_history(
    path: str, before: bytes | None, after: bytes | None, side: Side
) -> list[Violation]:
    """Rule H6 for one ledger path whose bytes differ between the two sides."""
    if after is None:
        return [
            Violation(
                f"{path}{side.tag}",
                f"a ledger file in {side.base} is deleted here: the ledger is"
                " append-only (rule H6)",
                (LEDGER_FIX,),
            )
        ]
    if before is not None and not after.startswith(before):
        i = next(
            (j for j in range(min(len(before), len(after))) if before[j] != after[j]),
            min(len(before), len(after)),
        )
        line = after.count(b"\n", 0, i) + 1
        return [
            Violation(
                f"{path}:{line}{side.tag}",
                f"not an append: {side.base}'s bytes are not a prefix of this file,"
                f" so line {line} or a later line was edited or removed (rule H6)",
                (LEDGER_FIX,),
            )
        ]
    out = []
    if after and not after.endswith(b"\n"):
        line = after.count(b"\n") + 1
        out.append(
            Violation(
                f"{path}:{line}{side.tag}",
                "the last line has no newline: every ledger line ends with one (rule H6)",
                ("fix: end the file with a newline",),
            )
        )
    if path.endswith(".jsonl"):
        start = 0 if before is None else before.rfind(b"\n") + 1
        rows = after[start:].split(b"\n")
        if rows[-1] == b"":
            rows.pop()
        first = after.count(b"\n", 0, start) + 1
        for offset, row in enumerate(rows):
            problem = json_object_problem(row)
            if problem is not None:
                out.append(
                    Violation(
                        f"{path}:{first + offset}{side.tag}",
                        f"an appended line is not one JSON object: {problem} (rule H6)",
                        (
                            "fix: append exactly one JSON object per line, then a newline",
                        ),
                    )
                )
                break
    return out


def compare(
    old: Snapshot, new: Snapshot, side: Side, only: set[str] | None = None
) -> list[Violation]:
    """Rules H1-H6 for every protected path whose bytes differ (within `only`)."""
    out = []
    for path in sorted(set(old) | set(new)):
        if old.get(path) == new.get(path) or (only is not None and path not in only):
            continue
        check = check_adr_history if protected(path) == "adr" else check_ledger_history
        out.extend(check(path, old.get(path), new.get(path), side))
    return out


def file_in(rev: str, want: str) -> bytes | None:
    """A file's bytes in commit `rev`, or None where it has none."""
    for fields, path in listing(
        git_ok("ls-tree", "-z", "--full-tree", rev, "--", want)
    ):
        if path == want and fields[1] == "blob":
            return read_blobs([fields[2]])[fields[2]]
    return None


def file_staged(want: str) -> bytes | None:
    """A file's staged bytes, or None where the index has none."""
    for fields, path in listing(git_ok("ls-files", "-s", "-z", "--", want)):
        if path == want and fields[2] == "0":
            return read_blobs([fields[1]])[fields[1]]
    return None


def files_in(old_rev: str, new_rev: str) -> Files:
    return lambda path: (file_in(old_rev, path), file_in(new_rev, path))


def changed_paths(*args: str) -> set[str]:
    """Every path a git diff --name-only with `args` names, renames as delete and add."""
    raw = git_ok("diff", "--no-renames", "--name-only", "-z", *args)
    return {p.decode("utf-8", "surrogateescape") for p in raw.split(b"\0") if p}


def vanished(old_paths: set[str], new_paths: set[str]) -> bool:
    """Whether an ADR path on the old side is gone: the one change a migration is."""
    return any(protected(p) == "adr" and p not in new_paths for p in old_paths)


def side_of(
    base: str,
    tag: str,
    old_paths: set[str],
    new_paths: set[str],
    old: Snapshot,
    files: Files,
    skip: frozenset[str] = frozenset(),
) -> tuple[list[Violation], Side]:
    """The Side for one comparison, with the declared migration's refusals and its
    rule for docs/adr/README.md and tools/prism/project.toml, less those in `skip`.
    Only a comparison where an ADR path vanished reads them."""
    own = own_namespace(new_paths)
    if not vanished(old_paths, new_paths):
        return [], Side(base, tag, own)
    before, after = files(PROJECT)
    now = identity(after)
    found, migration = declared_migration(
        identity(before), now, old_paths, new_paths, old, tag
    )
    side = Side(base, tag, own, migration)
    found.extend(check_migrated_files(now, files, side, skip))
    return found, side


# --- merges, the adoption and the walk (ADR-0047) ----------------------------------
#
# A copy takes the template's updates by git merge. Its first merge adopts the
# template's history: a copy made the old way holds the tree of one template commit,
# its base, and `git merge -s ours --allow-unrelated-histories <base>` makes that
# commit an ancestor without changing a byte. Every later merge has a merge base, so
# a path only one side changed is carried from it, and the commits that changed it are
# walked on their own. The walk never enters the history behind an adoption's base.


@dataclass(frozen=True)
class Parent:
    """One parent of a merge, and how its comparison is labelled (Side.base, Side.tag)."""

    rev: str
    base: str
    tag: str


@dataclass(frozen=True)
class Walk:
    """What a walk found: violations, commits walked, legacy violations exempted, the
    adoption bases whose history it did not enter, and the root commit a new branch's
    walk checked on its own (ADR-0057)."""

    violations: list[Violation]
    commits: int
    exempted: int
    bases: list[str]
    root: str | None = None


def tree_of(rev: str) -> str:
    return git_ok("rev-parse", "--verify", f"{rev}^{{tree}}").decode().strip()


def blob_id(rev: str, want: str) -> str | None:
    """A file's blob id in commit `rev`, or None where it has none."""
    for fields, path in listing(
        git_ok("ls-tree", "-z", "--full-tree", rev, "--", want)
    ):
        if path == want and fields[1] == "blob":
            return fields[2]
    return None


def merge_bases(one: str, two: str) -> list[str]:
    """Every merge base of two commits; none where they share no commit."""
    done = git("merge-base", "--all", one, two)
    if done.returncode == 1 and not done.stdout.strip():
        return []
    if done.returncode != 0:
        detail = done.stderr.decode("utf-8", "replace").strip()
        raise HistoryError(f"git merge-base --all failed: {detail}")
    return done.stdout.decode().split()


def adopts(first: str, second: str) -> bool:
    """Whether a merge of `second` into `first` that keeps first's tree is the
    adoption: the two share no commit, and first's history has exactly one root, whose
    tree is second's. A second adoption fails, since first then has two roots."""
    if merge_bases(first, second):
        return False
    roots = git_ok("rev-list", "--max-parents=0", first).split()
    return len(roots) == 1 and tree_of(roots[0].decode()) == tree_of(second)


def is_adoption(commit: str, parents: list[str]) -> bool:
    return (
        len(parents) == 2
        and tree_of(commit) == tree_of(parents[0])
        and adopts(parents[0], parents[1])
    )


def rule_of(violation: Violation) -> str | None:
    found = RULE_TAG.search(violation.what)
    return found.group(1) if found else None


def exempt(
    commit: str, parent: str, found: list[Violation]
) -> tuple[list[Violation], int]:
    """`found`, commit's violations against parent, less the LEGACY_EXEMPT ones: each
    on the named path, by the named rule. Returns the rest and how many were dropped."""
    keys = {(p, r) for c, q, p, r in LEGACY_EXEMPT if c == commit and q == parent}
    if not keys:
        return found, 0
    kept = [v for v in found if (v.where.partition(":")[0], rule_of(v)) not in keys]
    return kept, len(found) - len(kept)


def judge_parent(commit: str, parent: str, new_oids: dict[str, str]) -> list[Violation]:
    """Rules H1-H6 for commit against one parent, as for an ordinary commit."""
    old_oids = tree_oids(parent)
    changed = {
        p for p in set(old_oids) | set(new_oids) if old_oids.get(p) != new_oids.get(p)
    }
    blobs = read_blobs(
        [old_oids[p] for p in changed if p in old_oids]
        + [new_oids[p] for p in changed if p in new_oids]
    )
    old = {p: blobs[old_oids[p]] for p in changed if p in old_oids}
    new = {p: blobs[new_oids[p]] for p in changed if p in new_oids}
    out, side = side_of(
        f"parent {parent[:12]}",
        f" (commit {commit[:12]}, against parent {parent[:12]})",
        set(old_oids),
        set(new_oids),
        old,
        files_in(parent, commit),
    )
    out.extend(compare(old, new, side))
    if side.migration is not None:
        same = sorted(
            p
            for p in old_oids
            if protected(p) == "adr" and new_oids.get(p) == old_oids[p]
        )
        kept = read_blobs([old_oids[p] for p in same])
        snapshot = {p: kept[old_oids[p]] for p in same}
        out.extend(check_unmoved(snapshot, snapshot, side))
        out.extend(check_migration_paths(changed_paths(parent, commit), side))
    return out


def paired(rev: str, new_file: Callable[[str], bytes | None]) -> Files:
    """A comparison's reader: path -> (its bytes in commit rev, the new side's)."""
    return lambda path: (file_in(rev, path), new_file(path))


def carry(
    base: dict[str, str],
    mine: dict[str, str],
    theirs: dict[str, str],
    new_oids: dict[str, str],
    changed: set[str],
) -> set[str]:
    """The changed paths this parent's side never touched (base's bytes are its own)
    whose bytes in the merge are the other parent's: the merge's judgment against the
    other parent covers each, and the commits that changed it are walked."""
    return {
        path
        for path in changed
        if base.get(path) == mine.get(path) and new_oids.get(path) == theirs.get(path)
    }


def moved_cover(
    base: dict[str, str], mine: dict[str, str], changed: set[str], migration: Migration
) -> set[str]:
    """The changed ADR paths this parent's side never touched, where the declared
    migration is judged against the other parent: that judgment holds the merge's file
    to what the migration makes of the other parent's, and a moved file's old path must
    be one this side never touched either."""
    out = set()
    for path in changed:
        if protected(path) != "adr" or base.get(path) != mine.get(path):
            continue
        source = migration.sources.get(path)
        if source is None or base.get(source) == mine.get(source):
            out.add(path)
    return out


def judge_both(
    old: Snapshot, new: Snapshot, side: Side, migration: Migration, paths: set[str]
) -> list[Violation]:
    """In a merge that makes the declared migration, an ADR file both sides changed since
    the base and neither moved resolves both, so it cannot be the migration's exact
    rewrite of this parent's: it is judged by rules H1-H6 against this parent's file as
    the migration leaves it."""
    plain = Side(side.base, side.tag, side.own)
    out = []
    for path in sorted(paths):
        moved = renumbered(
            old[path].decode("utf-8", "surrogateescape"),
            migration.mapping,
            migration.names,
            False,
        ).encode("utf-8", "surrogateescape")
        if moved != new[path]:
            out.extend(check_adr_history(path, moved, new[path], plain))
    return out


def judge_merge(
    new_oids: dict[str, str],
    new_file: Callable[[str], bytes | None],
    parents: list[Parent],
) -> list[tuple[Parent, list[Violation]]]:
    """Rules H1-H6 for a merge of two parents, M, against each: its violations per parent.

    Where the parents have one merge base B, a path Pi's side never touched (B's bytes
    are Pi's) is carried, and not judged against Pi, when M holds the other parent's
    bytes: M's judgment against that parent covers it, and the commits B..Pj that made
    it are walked. Where the declared migration is judged against the other parent and
    not against Pi, an ADR file Pi never touched is carried too, since that judgment
    holds M's file to what the migration makes of the other parent's, and so is a moved
    file whose old path Pi never touched. Everything else is judged by the ordinary
    rules, so a conflict's resolution, an edit both sides made, or a change one side
    made that M dropped fails against the parent it hides behind. With no merge base or
    more than one, nothing is carried. A merge holds what both sides changed, so the
    migration's own-commit rule for paths outside docs/adr/ does not apply, the
    Index and project.toml, where the other side changed them too, resolve both, and
    so does an ADR file both sides changed, judged by judge_both.
    """
    bases = merge_bases(parents[0].rev, parents[1].rev)
    base = tree_oids(bases[0]) if len(bases) == 1 else None
    olds = [tree_oids(parent.rev) for parent in parents]
    found: list[list[Violation]] = []
    sides: list[Side] = []
    snaps: list[tuple[set[str], Snapshot, Snapshot]] = []
    for i, parent in enumerate(parents):
        old_oids, other = olds[i], parents[1 - i].rev
        changed = {
            p
            for p in set(old_oids) | set(new_oids)
            if old_oids.get(p) != new_oids.get(p)
        }
        blobs = read_blobs(
            [old_oids[p] for p in changed if p in old_oids]
            + [new_oids[p] for p in changed if p in new_oids]
        )
        old = {p: blobs[old_oids[p]] for p in changed if p in old_oids}
        new = {p: blobs[new_oids[p]] for p in changed if p in new_oids}
        skip: frozenset[str] = frozenset()
        if base is not None and vanished(set(old_oids), set(new_oids)):
            skip = frozenset(
                f
                for f in (INDEX.as_posix(), PROJECT)
                if blob_id(other, f) != blob_id(bases[0], f)
            )
        problems, side = side_of(
            parent.base,
            parent.tag,
            set(old_oids),
            set(new_oids),
            old,
            paired(parent.rev, new_file),
            skip,
        )
        found.append(problems)
        sides.append(side)
        snaps.append((changed, old, new))
    out = []
    for i, parent in enumerate(parents):
        changed, old, new = snaps[i]
        mine, theirs, side, their_side = olds[i], olds[1 - i], sides[i], sides[1 - i]
        carried = (
            set() if base is None else carry(base, mine, theirs, new_oids, changed)
        )
        if (
            base is not None
            and side.migration is None
            and their_side.migration is not None
        ):
            carried |= moved_cover(base, mine, changed, their_side.migration)
        rest = changed - carried
        judged = list(found[i])
        if base is not None and side.migration is not None:
            both = {
                p
                for p in rest
                if protected(p) == "adr"
                and p in old
                and p in new
                and base.get(p) != mine.get(p)
                and base.get(p) != theirs.get(p)
            }
            judged.extend(judge_both(old, new, side, side.migration, both))
            rest -= both
        judged.extend(compare(old, new, side, rest))
        if side.migration is not None:
            same = sorted(
                p for p in mine if protected(p) == "adr" and new_oids.get(p) == mine[p]
            )
            kept = read_blobs([mine[p] for p in same])
            snapshot = {p: kept[mine[p]] for p in same}
            judged.extend(check_unmoved(snapshot, snapshot, side))
        out.append((parent, judged))
    return out


def judge_commit(
    commit: str, parents: list[str], adoption: bool
) -> tuple[list[Violation], int]:
    """Rules H1-H6 for one commit against each of its parents, less LEGACY_EXEMPT's
    violations; returns the rest and how many were exempted."""
    if not parents:
        return [
            Violation(
                f"commit {commit[:12]}",
                "a root commit has no parent to check it against, so the push"
                " cannot be checked (rules H1-H6)",
                (
                    "fix: push only commits that descend from the branch's"
                    " checked history (no unrelated-history merge but the one"
                    " adoption, docs/DOWNSTREAM.md)",
                ),
            )
        ], 0
    if len(parents) > 2:
        return [
            Violation(
                f"commit {commit[:12]}",
                f"an octopus merge has {len(parents)} parents: a merge is judged"
                " against two (ADR-0047)",
                ("fix: merge one branch at a time",),
            )
        ], 0
    if adoption:
        return [], 0  # its tree is its first parent's; its second is the base
    new_oids = tree_oids(commit)
    labelled = [
        Parent(
            p, f"parent {p[:12]}", f" (commit {commit[:12]}, against parent {p[:12]})"
        )
        for p in parents
    ]
    judged = (
        judge_merge(new_oids, lambda path: file_in(commit, path), labelled)
        if len(parents) == 2
        else [(p, judge_parent(commit, p.rev, new_oids)) for p in labelled]
    )
    out, exempted = [], 0
    for parent, found in judged:
        kept, dropped = exempt(commit, parent.rev, found)
        out.extend(kept)
        exempted += dropped
    return out, exempted


def judge_root(commit: str) -> list[Violation]:
    """A new branch's one root commit, checked on its own (ADR-0057). It has no parent
    for rules H1-H5 to compare against, and rule H3 would refuse the accepted ADRs a
    history starts from, so its tree must pass the tree rules, and each of its ledger
    files rule H6 as a new file does: a final newline, one JSON object per .jsonl line."""
    tag = f" (root commit {commit[:12]})"
    found = [v for rule in RULES for v in rule(tree_in(commit))]
    out = [Violation(f"{v.where}{tag}", v.what, v.detail) for v in found]
    oids = tree_oids(commit)
    ledgers = sorted(path for path in oids if protected(path) == "ledger")
    blobs = read_blobs(oids[path] for path in ledgers)
    side = Side("no parent", tag)
    for path in ledgers:
        out.extend(check_ledger_history(path, None, blobs[oids[path]], side))
    return out


def rev_rows(spec: list[str]) -> list[list[str]]:
    rows = git_ok("rev-list", "--parents", "--reverse", *spec).decode()
    return [row.split() for row in rows.split("\n") if row]


def walk(spec: list[str], created: bool = False) -> Walk:
    """Rules H1-H6 for each commit `git rev-list <spec>` names, against every parent.
    The history behind an adoption's second parent is the base the copy was made from,
    which the copy holds byte for byte: it is not walked. In a created branch's walk,
    the history's one root commit is checked on its own, by judge_root (ADR-0057); with
    a second root, every root fails, as a root does in any range."""
    rows = rev_rows(spec)
    adoptions = {row[0] for row in rows if is_adoption(row[0], row[1:])}
    bases = sorted({row[2] for row in rows if row[0] in adoptions})
    if bases:
        rows = rev_rows([*spec, *(f"^{base}" for base in bases)])
    roots = [row[0] for row in rows if len(row) == 1]
    root = roots[0] if created and len(roots) == 1 else None
    out, exempted = [], 0
    for commit, *parents in rows:
        if commit == root:
            out.extend(judge_root(commit))
            continue
        found, dropped = judge_commit(commit, parents, commit in adoptions)
        out.extend(found)
        exempted += dropped
    return Walk(out, len(rows), exempted, bases, root)


def merge_heads() -> list[str]:
    """Each id in MERGE_HEAD, or none where no merge is in progress. An unreadable,
    empty or malformed file, or an id that is no commit here, fails closed."""
    where = git_ok("rev-parse", "--git-path", "MERGE_HEAD").decode().strip()
    if not os.path.lexists(where):
        return []
    try:
        raw = Path(where).read_bytes()
    except OSError as exc:
        raise HistoryError(f"MERGE_HEAD cannot be read ({exc})") from None
    lines = raw.split(b"\n")
    if lines[-1] == b"":
        lines.pop()
    if not lines:
        raise HistoryError("MERGE_HEAD is empty, so the merge's parents are unknown")
    ids = []
    for line in lines:
        text = line.decode("ascii", "replace")
        if not COMMIT_ID.match(text):
            raise HistoryError(f"MERGE_HEAD holds {text[:80]!r}, not a full commit id")
        if git("cat-file", "-e", f"{text}^{{commit}}").returncode != 0:
            raise HistoryError(f"MERGE_HEAD names {text[:12]}, which is no commit here")
        ids.append(text)
    return ids


def history_against_parents() -> tuple[list[Violation], str]:
    """Rules H1-H6 for what the next commit holds, against each of its parents.

    Returns the violations and a summary for the OK line. With one parent, HEAD,
    the worktree and the staged index are judged against it. During a merge the
    parents are HEAD and each id in MERGE_HEAD (ADR-0047): git sets GIT_INDEX_FILE
    for the pre-commit hook, so `ls-files` reads the index being committed.
    """
    require_worktree()
    if git("rev-parse", "--verify", "--quiet", "HEAD^{commit}").returncode != 0:
        return [], "no commit yet, so nothing to compare"
    merging = merge_heads()
    if not merging:
        return against_head()
    if len(merging) > 1:
        return [
            Violation(
                "MERGE_HEAD",
                f"an octopus merge of {len(merging)} commits: a merge is judged against"
                " two parents (ADR-0047)",
                ("fix: git merge --abort, then merge one branch at a time",),
            )
        ], ""
    head = git_ok("rev-parse", "--verify", "HEAD^{commit}").decode().strip()
    same = git("diff-index", "--cached", "--quiet", "HEAD", "--").returncode == 0
    if same and adopts(head, merging[0]):
        out, summary = against_head()
        return out, (
            f"{summary}; the merge adopts the history of {merging[0][:12]}, its base,"
            " which is not walked (ADR-0047)"
        )
    return against_merge(head, merging[0])


def staged_entries() -> tuple[dict[str, str], set[str]]:
    """Protected path -> staged blob id, and the protected paths with unmerged entries."""
    index: dict[str, str] = {}
    unmerged: set[str] = set()
    for fields, path in listing(git_ok("ls-files", "-s", "-z", "--", *HISTORY_PATHS)):
        if not protected(path) or fields[0] == "160000":
            continue
        if fields[2] != "0":
            unmerged.add(path)
        else:
            index[path] = fields[1]
    return index, unmerged


def untracked_protected() -> set[str]:
    raw = git_ok("ls-files", "-z", "-o", "--exclude-standard", "--", *HISTORY_PATHS)
    return {
        path
        for path in (p.decode("utf-8", "surrogateescape") for p in raw.split(b"\0"))
        if path and protected(path)
    }


def unmerged_violations(unmerged: set[str]) -> list[Violation]:
    return [
        Violation(
            f"{path} (staged)",
            "has unmerged index entries, so the history rules cannot read it",
            ("fix: resolve the merge and stage the file",),
        )
        for path in sorted(unmerged)
    ]


def against_merge(head: str, merging: str) -> tuple[list[Violation], str]:
    """The merge in progress: the staged index against HEAD and MERGE_HEAD by
    judge_merge, then each commit HEAD..MERGE_HEAD walked. The index is what the merge
    commit holds, so each protected path, the Index and project.toml must be staged as
    the worktree has them."""
    index, unmerged = staged_entries()
    candidates = set(tree_oids(head)) | set(index) | unmerged | untracked_protected()
    work = read_worktree(sorted(candidates))
    blobs = read_blobs(index.values())
    staged = {path: blobs[oid] for path, oid in index.items()}
    out: list[Violation] = []
    unstaged = sorted(
        p for p in candidates if p not in unmerged and staged.get(p) != work.get(p)
    )
    unstaged += [
        f
        for f in (INDEX.as_posix(), PROJECT)
        if file_staged(f) != read_worktree([f]).get(f)
    ]
    out.extend(
        Violation(
            path,
            "differs between the worktree and the index during a merge, and the merge"
            " commit holds the index (ADR-0047)",
            ("fix: git add it, so the gate judges what the merge commit holds",),
        )
        for path in unstaged
    )
    label = f"MERGE_HEAD {merging[:12]}"
    parents = [
        Parent(head, "HEAD", ""),
        Parent(merging, label, f" (against {label})"),
    ]
    for _, found in judge_merge(index, file_staged, parents):
        out.extend(found)
    out.extend(unmerged_violations(unmerged))
    walked = walk([merging, f"^{head}"])
    out.extend(walked.violations)
    return out, (
        f"the merge of {label} keeps H1-H6 against HEAD and against {label}, and so"
        f" do the {walked.commits} commit(s) HEAD..MERGE_HEAD{walk_note(walked)}"
    )


def walk_note(walked: Walk) -> str:
    """What the OK line adds about a walk's root checked on its own, its adoption
    bases and its legacy exemptions."""
    note = ""
    if walked.root is not None:
        note += (
            f"; the new branch's root commit {walked.root[:12]} has no parent, so it is"
            " checked on its own: the tree rules and rule H6 (ADR-0057)"
        )
    note += "".join(
        f"; the history behind {base[:12]}, an adoption's base, is not walked"
        for base in walked.bases
    )
    if walked.exempted:
        note += (
            f"; {walked.exempted} legacy rule H4 violation(s) in LEGACY_EXEMPT's"
            " commits exempt (ADR-0047)"
        )
    return note


def against_head() -> tuple[list[Violation], str]:
    """Rules H1-H6 for the worktree and the staged index against HEAD.

    The staged copy of a path is checked only where it differs from the worktree's,
    so one change is reported once.
    """
    head = tree_oids("HEAD")
    index, unmerged = staged_entries()
    candidates = set(head) | set(index) | unmerged | untracked_protected()
    work = read_worktree(sorted(candidates))
    blobs = read_blobs([*head.values(), *index.values()])
    old = {path: blobs[oid] for path, oid in head.items()}
    staged = {path: blobs[oid] for path, oid in index.items()}
    out, work_side = side_of(
        "HEAD",
        "",
        set(old),
        set(work),
        old,
        lambda path: (file_in("HEAD", path), read_worktree([path]).get(path)),
    )
    out.extend(compare(old, work, work_side))
    out.extend(check_unmoved(old, work, work_side))
    differs = {
        p for p in candidates if p not in unmerged and staged.get(p) != work.get(p)
    }
    staged_side = Side("HEAD", " (staged)", own_namespace(staged))
    unmoved_only: set[str] | None = differs
    if vanished(set(old), set(staged)):
        index_path = INDEX.as_posix()
        if set(staged) == set(work) and all(
            file_staged(path) == read_worktree([path]).get(path)
            for path in (PROJECT, index_path)
        ):
            # The worktree's comparison has judged this migration: report it once.
            staged_side = Side("HEAD", " (staged)", work_side.own, work_side.migration)
        else:
            found, staged_side = side_of(
                "HEAD",
                " (staged)",
                set(old),
                set(staged),
                old,
                lambda path: (file_in("HEAD", path), file_staged(path)),
            )
            out.extend(found)
            unmoved_only = None
        out.extend(
            check_migration_paths(changed_paths("--cached", "HEAD"), staged_side)
        )
    out.extend(compare(old, staged, staged_side, differs))
    out.extend(check_unmoved(old, staged, staged_side, unmoved_only))
    out.extend(unmerged_violations(unmerged))
    changed = {p for p in candidates if old.get(p) != work.get(p) or p in differs}
    return out, f"{len(changed)} changed path(s) against HEAD keep H1-H6"


def history_range(before: str, after: str) -> Walk:
    """Rules H1-H6 for each commit in before..after against each of its parents, a
    merge by judge_merge, the history behind an adoption's base not walked. Where the
    push created the branch, every commit after holds, its one root on its own.

    Raises HistoryError for a push that cannot be checked completely.
    """
    require_worktree()
    if git_ok("rev-parse", "--is-shallow-repository").strip() != b"false":
        raise HistoryError(
            "the clone is shallow, so a commit's parent may be missing; check out"
            " with fetch-depth: 0"
        )
    for name, value in (("before", before), ("after", after)):
        if not COMMIT_ID.match(value):
            raise HistoryError(f"{name} {value!r} is not a full lowercase commit id")
    if set(after) == {"0"}:
        raise HistoryError(
            "after is the all-zeroes id: the push deleted the branch, so there is"
            " no commit to check"
        )
    created = set(before) == {"0"}
    ids = [("after", after)] if created else [("before", before), ("after", after)]
    for name, value in ids:
        if git("cat-file", "-e", f"{value}^{{commit}}").returncode != 0:
            raise HistoryError(f"{name} {value[:12]} is not a commit in this clone")
    if created:
        # before is all zeroes: the push created the branch, so which commits it
        # brought is unknown. It brought at most every commit after holds, so all of
        # them are walked, the one root on its own (ADR-0057).
        return walk([after], created=True)
    if before == after:
        raise HistoryError("before equals after: the push brought no commit to check")
    ancestor = git("merge-base", "--is-ancestor", before, after)
    if ancestor.returncode == 1:
        raise HistoryError(
            f"before {before[:12]} is not an ancestor of after {after[:12]}: a"
            " force-push rewrote history the rules protect"
        )
    if ancestor.returncode != 0:
        raise HistoryError(
            f"git merge-base --is-ancestor failed ({ancestor.returncode})"
        )
    walked = walk([f"{before}..{after}"])
    if not walked.commits:
        raise HistoryError(f"{before[:12]}..{after[:12]} holds no commit to check")
    return walked


def report(tree: Tree, violations: list[Violation], history: str) -> None:
    if violations:
        for violation in violations:
            print(violation.render(), file=sys.stderr)
        print(
            f"{STAGE}: FAILED - {len(violations)} violation(s). The rules and the"
            " Status vocabulary are in ADR-0006, the history rules H1-H6 in"
            " ADR-0023 section 6; the forbidden-header list and its hints are in"
            " tools/prism/readme-sections-check.py.",
            file=sys.stderr,
        )
        return
    runs: dict[str, list[str]] = {}
    for adr in tree.adrs:
        runs.setdefault(split_id(adr.number)[0], []).append(adr.number)
    span = ",".join(f" {ids[0]}-{ids[-1].rpartition('-')[2]}" for ids in runs.values())
    print(
        f"{STAGE}: OK - {len(tree.readmes)} module README(s) clean;"
        f" {len(tree.adrs)} ADR(s){span}: front-matter, Status line and Index"
        f" row agree; history: {history}"
    )


def run_history(before: str, after: str) -> int:
    span = f"{before[:12]}..{after[:12]}"
    try:
        walked = history_range(before, after)
    except HistoryError as exc:
        walked = Walk([Violation("history", str(exc), (HISTORY_FIX,))], 0, 0, [])
    violations = walked.violations
    for violation in violations:
        print(violation.render(), file=sys.stderr)
    if violations:
        print(
            f"{STAGE}: FAILED - {len(violations)} violation(s) in the history"
            f" {span}. Rules H1-H6 are in ADR-0023 section 6 and docs/GATES.md.",
            file=sys.stderr,
        )
        return 1
    print(
        f"{STAGE}: OK - history {span}: {walked.commits} commit(s), each checked"
        f" against every parent, keep H1-H6{walk_note(walked)}"
    )
    return 0


HISTORY_FIX = (
    "fix: a push whose commits cannot all be checked fails closed; push the"
    " commits as fast-forward descendants of a checked commit"
)
USAGE = "usage: readme-sections-check.py [history <before> <after>]"


def main(argv: list[str]) -> int:
    if argv and argv[0] == "history" and len(argv) == 3:
        return run_history(argv[1], argv[2])
    if argv:
        print(f"{STAGE}: {USAGE}", file=sys.stderr)
        return 2
    tree = load_tree()
    violations = [violation for rule in RULES for violation in rule(tree)]
    try:
        found, history = history_against_parents()
    except HistoryError as exc:
        found, history = [Violation("history", str(exc))], ""
    violations.extend(found)
    report(tree, violations, history)
    return 1 if violations else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
