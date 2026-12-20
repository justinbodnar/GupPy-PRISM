"""The first run of a new copy, `make init` (ROADMAP Session 1.41, ADR-0034).

INSTALL.md has the agent ask the human its questions, write the answers to
.prism/init-answers.toml (gitignored), and run `make init`, which runs this under the
system python3 with env -i, because .venv does not exist yet on a fresh clone.

What it does, in this order, each step idempotent (docs/DOWNSTREAM.md "Rename a copy"
steps 2-8, which stay the by-hand list):
  1. tools/prism/project.toml: repo, maintainer, dev_host, dev_checkout, and
     chrome_profile if answered. inherited_names stays, so rule 9 finds what is missed.
     adr_namespace is set once (ADR-0046): the answer, else repo's PEP 503 form with
     only its letters and digits, from its first letter, cut to 16. A later run keeps it.
  2. AGENTS.md, ORCHESTRATOR.md, PRISM.md: every --repo; AGENTS.md's Module index.
  3. README.md: line 1, the logo (git mv), the credit line.
  4. pyproject.toml: [project] name and description.
  5. The module: git mv of src/ and tests/, its name in them and in importlinter.ini,
     and its src/ and tests/ paths in any other file rule 9 scans.
  6. The module's ADR: a new proposed one that supersedes ADR-0001, and both Index rows.
     It is <adr_namespace>-0001, the first in the copy's own run, which the template's
     bare NNNN can never reach (ADR-0046).
  7. ledger/<repo>.md with a one-line title. An inherited ledger file is never touched.
  8. docs/ROADMAP.md: drafted from the answers, or removed for none, only while it is
     absent, the template's committed text on the first run, or init's own unedited,
     uncommitted draft. Any other text is the human's (ADR-0030): init prints
     "docs/ROADMAP.md: kept - <reason>" and never touches it, and never uses git rm -f.
  9. tools/prism/agents.toml [developer]: agent, model, effort; and [reviewer]: agent,
     model, effort, timeout_s 1800 and max_budget_usd (ADR-0036). [judge] defaults to
     the chosen developer; optional judge answers select an independent judge.
 10. tools/prism/approvers: its header and the human's line, if any. The template's key
     is always removed, so the base repo's maintainer cannot sign this copy's accepts.
 11. The origin remote: remote.origin.pushurl first, then url. No network call. A
     remote on another host than GitHub (ROADMAP Session 1.45) is set as given, as
     url alone: init removes any pushurl, and writes no alias, so push_key and
     fetch_key = true are refused for it. Local work uses a managed checkpoint inside
     .git, without hosting, signing keys or a human initial push.

It never runs `uv lock` (that needs the network), never reads, lists or writes ~/.ssh,
and never fetches, pushes or runs ssh or any other OpenSSH program: it checks a pasted
approval key's whole blob itself. Each write is atomic and refuses a symlinked target
or directory. Every value, answered or derived from this host
(git config user.name, the host name, the checkout path), is printed before anything is
written, and nothing is written until the answers say confirmed = true. The old names
come from the checkout itself (project.toml, src/), so this file names none of them.

`init-repo.py migrate-adrs ROOT --template REV --first NNNN [--namespace NS]` is the one
declared migration of a copy made before ADR-0046. The copy's own ADRs are the bare ADR
files the template's commit REV does not have; the template's, from 0036 on or sharing
a number with one of the copy's as a merge of the template's history leaves them, stay.
On a clean tree, or in the merge of the template that a copy made the old way takes
(--template MERGE_HEAD, ADR-0047), it moves the copy's own, the first of which must be
ADR-<first>, to <adr_namespace>-0001 on, in order, rewrites what the readme-sections
gate's own renumbered() and renumbered_index() say, and sets adr_migrated, and the namespace if
unset, in tools/prism/project.toml. A citation in a moved ADR, an ADR-<old> past its id
and heading, may name another's ADR of that number: it renumbers one unless another's
possessive comes just before it ("ForgeKit's ADR-0036"), and prints each for the human
to check; the gate takes either form there. Its changes are committed alone, or with
the merge they are made in. It refuses the
template, a REV that is not this copy's template, a copy that has migrated or has an ADR
in a namespace already, a namespace holding an inherited name, a template ADR the copy
never edited (as any template commit up to REV had it) that it would rewrite, and a
dirty worktree; in a merge, another --template than MERGE_HEAD, unmerged entries, and a
worktree that is not the index. It reads and checks everything before its first write.

Stdlib only. Usage: init-repo.py ROOT ANSWERS HOME
Exit: 0 done, or nothing to change; 1 refused, previewed, or no answers file (the
template is printed); 2 usage.
Self-test: tools/prism/init-gate-test.sh
"""

import base64
import binascii
import contextlib
import datetime
import importlib.util
import keyword
import os
import re
import secrets
import shutil
import stat
import subprocess
import sys
import tempfile
import tomllib
from collections.abc import Callable, Mapping, Sequence
from dataclasses import dataclass
from pathlib import Path
from typing import Any

NAME = "init"
PROJECT = "tools/prism/project.toml"
AGENTS_TOML = "tools/prism/agents.toml"
APPROVERS = "tools/prism/approvers"
IMPORTLINTER = "tools/prism/importlinter.ini"
ADR_DIR = "docs/adr"
ADR_INDEX = "docs/adr/README.md"
ADR_TEMPLATE = "docs/adr/template.md"
SAMPLE_ADR = "0001"
ROADMAP = "docs/ROADMAP.md"
ROADMAP_MARK = "Drafted by `make init` from the answers in `INSTALL.md`."
REPO_DOCS = ("AGENTS.md", "ORCHESTRATOR.md", "PRISM.md")
TEXT_SUFFIXES = (".py", ".pyi", ".md", ".ini", ".toml", ".txt", ".cfg", ".json")

# tools/prism/agent-run.py's APPROVER_LINE_RE and VALUE_RE, which the self-test
# compares with these, so what init writes is what the runner reads.
SIGN_PRINCIPAL = "prism-approver"
SIGN_NAMESPACE = "prism-approval"
APPROVER_LINE_RE = re.compile(
    rf'{SIGN_PRINCIPAL} namespaces="{SIGN_NAMESPACE}" '
    r"(?:ssh-ed25519|sk-ssh-ed25519@openssh\.com) [A-Za-z0-9+/=]{16,4096}"
)
VALUE_RE = re.compile(r"[A-Za-z0-9._:/@+-]{1,128}")
# agent-run.py's output parsers, which the self-test also compares. The reviewer is
# claude-code where it can review and is installed, with the human's caps (ADR-0036).
PARSERS = ("claude-stream-json", "codex-jsonl", "opencode-json", "agy-stream-json")
REVIEWER_DEFAULT = "claude-code"
REVIEWER_TIMEOUT_S = 1800
REVIEWER_BUDGET_USD = 10.0
# The two key types APPROVER_LINE_RE takes, and the size of an Ed25519 public key.
KEY_TYPES = ("ssh-ed25519", "sk-ssh-ed25519@openssh.com")
ED25519_KEY_BYTES = 32

# check-structure.sh's own character classes (rules 7 and 8a).
NAME_RE = re.compile(r"[A-Za-z0-9._-]+")
CHECKOUT_RE = re.compile(r"[A-Za-z0-9._~/-]+")
MODULE_RE = re.compile(r"[a-z][a-z0-9_]{0,63}")
# readme-sections-check.py's NAMESPACE and ADR file names (ADR-0046): ASCII [0-9], used
# with fullmatch, so another script's digit or a trailing newline is refused.
NAMESPACE_RE = re.compile(r"[a-z][a-z0-9]{1,15}")
BARE_ADR_RE = re.compile(r"([0-9]{4})-[a-z0-9]+(?:-[a-z0-9]+)*\.md")
SPACED_ADR_RE = re.compile(r"[a-z][a-z0-9]{1,15}-[0-9]{4}-[a-z0-9]+(?:-[a-z0-9]+)*\.md")
GATE = "tools/prism/readme-sections-check.py"
OWNER_RE = re.compile(r"[A-Za-z0-9][A-Za-z0-9-]{0,38}")
# A project.toml or pyproject.toml value: one line, no quote or backslash. plain()
# adds str.isprintable(), which also refuses C1 controls and the Unicode line and
# paragraph separators, so the value is one line in YAML and Markdown too.
PLAIN_RE = re.compile(r"[^\"\\\x00-\x1f\x7f]{1,200}")
REMOTE_RES = (
    re.compile(r"git@github\.com:([^/\s]+)/([^/\s]+?)(?:\.git)?"),
    re.compile(r"ssh://git@github\.com/([^/\s]+)/([^/\s]+?)(?:\.git)?"),
    re.compile(r"https://github\.com/([^/\s]+)/([^/\s]+?)(?:\.git)?/?"),
)
# A remote on another host (ROADMAP Session 1.45). git reads <transport>::<address> as a
# remote helper, which can run a command from the URL (CVE-2015-7545), so HELPER_RE is
# refused whatever follows it. URL_RE is scheme://authority/path; SCP_RE is git's
# scp-like [user@]host:path, with no slash before the first colon.
HELPER_RE = re.compile(r"[A-Za-z0-9+.-]*::")
URL_RE = re.compile(r"([A-Za-z][A-Za-z0-9+.-]*)://([^/]*)(/.*)?")
SCP_RE = re.compile(r"(?:([A-Za-z0-9._-]+)@)?([A-Za-z0-9.-]+):(.*)")
HOST_RE = re.compile(r"[A-Za-z0-9.-]+(?::[0-9]{1,5})?")
USER_RE = re.compile(r"[A-Za-z0-9._-]+")
# One "Session <n> - " the human may have typed before a ROADMAP answer (Session 1.45).
SESSION_PREFIX_RE = re.compile(
    r"session [0-9]+[a-z]?(?:\.[0-9]+[a-z]?)* -(?: |$)", re.IGNORECASE
)
FETCH_REFSPEC = "+refs/heads/*:refs/remotes/origin/*"
# Not a package name: a directory of this layout, or a tool the gates import.
RESERVED = frozenset(
    {
        "src",
        "tests",
        "test",
        "docs",
        "tools",
        "ledger",
        "build",
        "dist",
        "site",
        "conftest",
        "pytest",
        "_pytest",
        "pluggy",
        "mypy",
        "ruff",
        "coverage",
        "bandit",
        "semgrep",
        "playwright",
        "importlinter",
        "pip_audit",
        "pip",
        "setuptools",
        "uv",
    }
)

KEYS_STR = (
    "repo",
    "remote",
    "visibility",
    "developer_agent",
    "developer_model",
    "developer_effort",
    "reviewer_agent",
    "reviewer_model",
    "reviewer_effort",
    "judge_agent",
    "judge_model",
    "judge_effort",
    "approval_key",
    "module",
    "description",
    "maintainer",
    "dev_host",
    "dev_checkout",
    "chrome_profile",
    "adr_namespace",
)
KEYS_BOOL = ("fetch_key", "push_key", "confirmed")
KEYS_REQUIRED = (
    "repo",
    "remote",
    "visibility",
    "developer_agent",
    "developer_model",
    "developer_effort",
    "reviewer_agent",
    "roadmap",
    "approval_key",
    "fetch_key",
    "push_key",
    "confirmed",
)
# Local mode uses a managed private checkpoint in Git's own directory. No hosting,
# credential, bare-repository command or user push is needed.
LOCAL_REMOTE = "local"
LOCAL_ALIAS = "prism-local"
LOCAL_DEFAULTS: dict[str, str | bool] = {
    "remote": LOCAL_REMOTE,
    "visibility": "private",
    "fetch_key": False,
    "push_key": False,
}

TEMPLATE = """\
# .prism/init-answers.toml - the answers `make init` reads (INSTALL.md). Gitignored.
# The agent writes this file from the human's answers in chat. Strings are "quoted".

# 1. The project's name: the new repository's name. The folder must have it too.
repo = ""

# 2. Local-only by default. Omit this answer or use "local": the installer manages its private
#    checkpoint automatically; visibility, fetch_key and push_key may be omitted.
#    Hosted, as GitHub shows it, and whether the repository is public:
#    git@github.com:<owner>/<repo>.git or https://github.com/<owner>/<repo>
#    Another host: [user@]host:path, ssh://, https://, file:// or an absolute path,
#    ending in <repo>, with no password; then fetch_key and push_key stay false.
remote = "local"
visibility = ""            # "public" or "private"

# 3. The fixed developer: an enabled agent in tools/prism/agents.toml, a model, an effort.
developer_agent = "{agent}"
developer_model = "{model}"
developer_effort = "{effort}"
#    The fixed reviewer, which reviews every commit (ADR-0036): an installed agent that
#    can review, never "none". {reviewer_note}
reviewer_agent = "{reviewer}"
# reviewer_model = ""      # the agent's first models entry in tools/prism/agents.toml
# reviewer_effort = ""     # the agent's first efforts entry
#    The plan judge uses the chosen developer unless the human chooses another.
# judge_agent = ""         # optional independent judge backend
# judge_model = ""         # chosen developer model, or independent agent's first
# judge_effort = ""        # chosen developer effort, or independent agent's first

# 4. The ROADMAP: one line per session, in order, without "Session <n> - ", which
#    make init writes. [] means no ROADMAP.
roadmap = []

# 5. The credentials (INSTALL.md "Credentials"). Each one is optional.
approval_key = ""          # the approval key's public half, "ssh-ed25519 AAAA...", or ""
fetch_key = false          # private repository: true once the read-only fetch key exists
push_key = false           # true: pushes use their own key; false: your GitHub key

# Derived unless set here (make init shows each value and where it came from):
# module = ""              # from repo: lowercase, each run of other characters a _
# description = ""         # from repo
# maintainer = ""          # git config user.name
# dev_host = ""            # this host's name
# dev_checkout = ""        # this checkout's path, ~/ for one under your home
# chrome_profile = ""      # kept from tools/prism/project.toml

# 6. The human's yes to the values make init shows. false shows them and writes nothing.
confirmed = false
"""


class Refused(Exception):
    """A named reason to write nothing more."""


@dataclass(frozen=True)
class Values:
    repo: str
    dist: str
    owner: str
    visibility: str
    module: str
    adr_namespace: str
    description: str
    maintainer: str
    dev_host: str
    dev_checkout: str
    chrome_profile: str | None
    agent: str
    model: str
    effort: str
    budget: float
    reviewer: str
    reviewer_model: str
    reviewer_effort: str
    reviewer_budget: float
    reviewer_warning: str | None
    judge: str
    judge_model: str
    judge_effort: str
    judge_budget: float
    judge_warning: str | None
    roadmap: tuple[str, ...]
    approver_line: str | None
    fetch_url: str
    push_url: str
    fetch_key: bool
    push_key: bool
    github: bool
    local: bool


@dataclass(frozen=True)
class Old:
    repo: str
    module: str
    inherited: tuple[str, ...]
    namespace: str


def pep503(name: str) -> str:
    return re.sub(r"[-_.]+", "-", name).lower()


def plain(value: str) -> bool:
    """One printable line with no quote or backslash, so it is safe in a TOML basic
    string and in a YAML double-quoted scalar, which need only those two escaped."""
    return bool(PLAIN_RE.fullmatch(value)) and value.isprintable()


def default_mode() -> int:
    """The mode a new file gets from open(), under this process's umask."""
    mask = os.umask(0o022)
    os.umask(mask)
    return 0o666 & ~mask


def word_re(word: str, flags: int = 0) -> re.Pattern[str]:
    return re.compile(rf"(?<![A-Za-z0-9_]){re.escape(word)}(?![A-Za-z0-9_])", flags)


def names_re(names: Sequence[str]) -> Callable[[str], bool]:
    """Rule 9's match: whole words, any case, but exact case for 3 characters or fewer."""
    patterns = [word_re(n, re.IGNORECASE if len(n) > 3 else 0) for n in names if n]
    return lambda text: any(p.search(text) for p in patterns)


class Repo:
    """The checkout: file reads, writes and git, each change recorded."""

    def __init__(self, root: Path, home: str) -> None:
        self.root = root
        self.home = home
        git = shutil.which("git")
        if git is None:
            raise Refused("git is not on PATH - fix: sudo apt-get install -y git")
        self.git_path = git
        self.changes: list[str] = []

    def env(self) -> dict[str, str]:
        return {
            "PATH": os.environ.get("PATH", "/usr/bin:/bin"),
            "HOME": self.home,
            "LANG": "C.UTF-8",
            "LC_ALL": "C.UTF-8",
            "GIT_TERMINAL_PROMPT": "0",
        }

    def git(self, *args: str, check: bool = True) -> tuple[int, str]:
        done = subprocess.run(
            [self.git_path, "-C", str(self.root), *args],
            env=self.env(),
            stdin=subprocess.DEVNULL,
            capture_output=True,
            text=True,
            check=False,
            timeout=60,
        )
        if check and done.returncode != 0:
            said = (done.stderr.strip().splitlines() or [""])[0][:200]
            raise Refused(f"git {' '.join(args[:2])} exited {done.returncode}: {said}")
        return done.returncode, done.stdout

    def path(self, rel: str) -> Path:
        return self.root / rel

    def exists(self, rel: str) -> bool:
        return self.path(rel).exists()

    def read(self, rel: str) -> str:
        try:
            return self.path(rel).read_text(encoding="utf-8")
        except (OSError, UnicodeDecodeError) as error:
            raise Refused(f"cannot read {rel}: {error}") from error

    def safe_target(self, rel: str) -> Path:
        """The path, refused when it or a directory between the root and it is a
        symlink, so no write or removal follows one out of the checkout."""
        target = self.path(rel)
        at = self.root
        for part in Path(rel).parts:
            at = at / part
            if at.is_symlink():
                raise Refused(
                    f"{rel} is or lies under a symlink ({at.relative_to(self.root)}), "
                    "and init writes only real files in the checkout"
                )
        return target

    def write(self, rel: str, text: str) -> None:
        """Atomic: a unique temp file in the target's directory, made with O_EXCL by
        mkstemp, given the target's mode, synced, then os.replace'd onto it."""
        target = self.safe_target(rel)
        if target.is_file() and target.read_text(encoding="utf-8") == text:
            return
        target.parent.mkdir(parents=True, exist_ok=True)
        self.safe_target(rel)
        mode = stat.S_IMODE(target.lstat().st_mode) if target.exists() else None
        handle, temp = tempfile.mkstemp(
            dir=target.parent, prefix=f".{target.name}.", suffix=".init-tmp"
        )
        try:
            with os.fdopen(handle, "wb") as out:
                out.write(text.encode("utf-8"))
                out.flush()
                os.fchmod(out.fileno(), default_mode() if mode is None else mode)
                os.fsync(out.fileno())
            os.replace(temp, target)
        except BaseException:
            with contextlib.suppress(FileNotFoundError):
                os.unlink(temp)
            raise
        if f"wrote {rel}" not in self.changes:
            self.changes.append(f"wrote {rel}")

    def edit(self, rel: str, change: Callable[[str], str]) -> None:
        before = self.read(rel)
        after = change(before)
        if after != before:
            self.write(rel, after)

    def tracked(self, rel: str) -> bool:
        return self.git("ls-files", "--error-unmatch", "--", rel, check=False)[0] == 0

    def head_text(self, rel: str) -> str | None:
        code, out = self.git("show", f"HEAD:{rel}", check=False)
        return out if code == 0 else None

    def index_text(self, rel: str) -> str | None:
        """The staged blob, or None when the index has no entry for rel."""
        code, out = self.git("show", f":{rel}", check=False)
        return out if code == 0 else None

    def move(self, old: str, new: str) -> None:
        if old == new or not self.exists(old):
            return
        if self.exists(new):
            raise Refused(f"cannot move {old} to {new}: {new} exists")
        if self.tracked(old):
            self.git("mv", "--", old, new)
        else:
            self.path(new).parent.mkdir(parents=True, exist_ok=True)
            os.rename(self.path(old), self.path(new))
        self.changes.append(f"moved {old} -> {new}")

    def remove(self, rel: str) -> None:
        """Remove a file the caller has shown is init's own. Never `git rm -f`: the
        index entry goes with `git rm --cached`, which git refuses when the staged
        blob is neither HEAD's nor the file's, and then the file is unlinked."""
        target = self.safe_target(rel)
        if not target.exists():
            return
        if self.tracked(rel):
            self.git("rm", "-q", "--cached", "--", rel)
        target.unlink()
        self.changes.append(f"removed {rel}")

    def config_all(self, key: str) -> list[str]:
        code, out = self.git("config", "--get-all", key, check=False)
        return out.splitlines() if code == 0 else []

    def set_config(self, key: str, value: str) -> None:
        if self.config_all(key) == [value]:
            return
        self.git("config", "--replace-all", key, value)
        self.changes.append(f"set {key} {value}")

    def scanned(self) -> list[str]:
        """The files rule 9 scans, as `git add -A` would commit them, minus history."""
        _, out = self.git("ls-files", "-z", "-c", "-o", "--exclude-standard")
        files = []
        for rel in sorted(set(out.split("\0"))):
            if not rel or self.path(rel).is_symlink() or not self.path(rel).is_file():
                continue
            history = re.fullmatch(
                r"docs/adr/(?:[0-9]|[a-z].*-[0-9]{4}-).*", rel, re.DOTALL
            ) or rel.startswith("ledger/")
            if rel != "ledger/README.md" and history:
                continue
            if rel not in (ROADMAP, "LICENSE", PROJECT, "uv.lock"):
                files.append(rel)
        return files


# --- reading -------------------------------------------------------------------------


def flat_toml(text: str, where: str) -> dict[str, str]:
    """project.toml's flat subset (check-structure.sh rule 8a)."""
    out = {}
    for line in text.splitlines():
        match = re.fullmatch(r"([a-z_]+) = (?:\"([^\"\\]*)\"|'([^']*)')", line)
        if match:
            out[match.group(1)] = match.group(2) or match.group(3) or ""
        elif line and not line.startswith("#"):
            raise Refused(f'{where} has a line that is not key = "value": {line[:80]}')
    return out


def read_old(repo: Repo) -> Old:
    ids = flat_toml(repo.read(PROJECT), PROJECT)
    for key in ("repo", "inherited_names"):
        if not ids.get(key):
            raise Refused(f"{PROJECT} has no {key}")
    modules = sorted(
        entry.name
        for entry in repo.path("src").iterdir()
        if entry.is_dir() and (entry / "__init__.py").is_file()
    )
    if len(modules) != 1:
        raise Refused(
            f"init renames a copy with exactly one module under src/, and this one has "
            f"{len(modules)}: rename it by hand (docs/DOWNSTREAM.md)"
        )
    return Old(
        repo=ids["repo"],
        module=modules[0],
        inherited=tuple(ids["inherited_names"].split()),
        namespace=ids.get("adr_namespace", ""),
    )


def load_answers(path: Path) -> dict[str, Any]:
    try:
        with path.open("rb") as handle:
            data = tomllib.load(handle)
    except tomllib.TOMLDecodeError as error:
        raise Refused(f"{path.name} is not TOML: {error}") from error
    except OSError as error:
        raise Refused(f"cannot read {path.name}: {error}") from error
    known = {*KEYS_STR, *KEYS_BOOL, "roadmap"}
    for key in data:
        if key not in known:
            raise Refused(f"the answers have an unknown key '{key}'")
    data.setdefault("roadmap", [])
    data.setdefault("approval_key", "")
    local = data.get("remote", LOCAL_REMOTE) == LOCAL_REMOTE
    for key in KEYS_REQUIRED:
        if key not in data and not (local and key in LOCAL_DEFAULTS):
            raise Refused(f"the answers have no '{key}': INSTALL.md asks for it")
    for key in KEYS_STR:
        if key in data and not isinstance(data[key], str):
            raise Refused(f"'{key}' must be a quoted string")
    for key in KEYS_BOOL:
        if key in data and not isinstance(data[key], bool):
            raise Refused(f"'{key}' must be true or false")
    roadmap = data["roadmap"]
    if not isinstance(roadmap, list) or not all(isinstance(i, str) for i in roadmap):
        raise Refused("'roadmap' must be a list of quoted strings, or [] for none")
    return data


def text_of(answers: dict[str, Any], key: str) -> str:
    value = answers.get(key, "")
    return value.strip() if isinstance(value, str) else ""


def roadmap_item(item: str) -> str:
    """A ROADMAP answer without one leading "Session <n> - ", which roadmap_draft
    writes itself; refused when nothing is left (ROADMAP Session 1.45)."""
    match = SESSION_PREFIX_RE.match(item)
    left = item[match.end() :].strip() if match else item
    if not left:
        raise Refused(
            f"the roadmap item '{item}' is empty once its 'Session <n> - ' is removed"
        )
    return left


def names_problem(value: str, what: str, old: Old) -> str | None:
    """Why value would leave an inherited name for rule 9 to find, or None."""
    for name in old.inherited:
        if names_re([name])(value):
            return f"{what} '{value}' still holds the inherited name '{name}'"
        if pep503(name) == pep503(value):
            return f"{what} '{value}' is the inherited name '{name}'"
    return None


def derive_namespace(repo: str) -> str:
    """adr_namespace's default (ADR-0046): repo's PEP 503 form with only its letters and
    digits, from its first letter, cut to 16; "" where fewer than 2 are left."""
    name = re.sub(r"[^a-z0-9]", "", pep503(repo)).lstrip("0123456789")[:16]
    return name if NAMESPACE_RE.fullmatch(name) else ""


def namespace_of(answers: dict[str, Any], name: str, old: Old) -> tuple[str, str]:
    """(adr_namespace, where it came from). init sets it once: a value project.toml
    already holds is kept, and an answer that differs from it is refused."""
    given = text_of(answers, "adr_namespace")
    if old.namespace:
        if given and given != old.namespace:
            raise Refused(
                f"adr_namespace is '{old.namespace}' in {PROJECT}, and init sets it once "
                f"(ADR-0046): leave it out of the answers, or give '{old.namespace}'"
            )
        return old.namespace, "kept: init sets it once"
    namespace = given or derive_namespace(name)
    if not namespace:
        raise Refused(
            f"repo '{name}' leaves no ADR namespace: set adr_namespace in the answers, "
            "a letter then 1 to 15 lowercase letters or digits (ADR-0046)"
        )
    if not NAMESPACE_RE.fullmatch(namespace):
        raise Refused(
            f"adr_namespace '{namespace}' must be a letter then 1 to 15 lowercase "
            "letters or digits (ADR-0046)"
        )
    problem = names_problem(namespace, "adr_namespace", old)
    if problem:
        raise Refused(problem)
    return namespace, "answers" if given else "derived from repo"


def derive_module(repo: str) -> str:
    name = re.sub(r"[^a-z0-9]+", "_", repo.lower()).strip("_")
    return f"p_{name}" if name[:1].isdigit() else name


def module_problem(module: str, old: Old) -> str | None:
    if not MODULE_RE.fullmatch(module):
        return (
            f"module '{module}' must be lowercase letters, digits and _, from a letter"
        )
    if keyword.iskeyword(module) or keyword.issoftkeyword(module):
        return f"module '{module}' is reserved: a Python keyword"
    if module in sys.stdlib_module_names:
        return f"module '{module}' is reserved: a standard-library module"
    if module in RESERVED:
        return f"module '{module}' is reserved: a directory or a tool the gates use"
    return names_problem(module, "module", old)


def host_maintainer(repo: Repo) -> str:
    code, out = repo.git("config", "--get", "user.name", check=False)
    return out.strip() if code == 0 else ""


def checkout_of(root: Path, home: str) -> str:
    if home and home != "/" and os.path.isabs(home):
        try:
            rel = root.relative_to(Path(home).resolve())
        except ValueError:
            return str(root)
        return f"~/{rel.as_posix()}"
    return str(root)


def developer_of(repo: Repo, answers: dict[str, Any]) -> tuple[str, str, str, float]:
    """The [developer] values, checked as agent-run.py's load_developer checks them."""
    try:
        table = tomllib.loads(repo.read(AGENTS_TOML))
    except tomllib.TOMLDecodeError as error:
        raise Refused(f"{AGENTS_TOML} is not TOML: {error}") from error
    agents = table.get("agents", {})
    developer = table.get("developer", {})
    name = text_of(answers, "developer_agent")
    model = text_of(answers, "developer_model")
    effort = text_of(answers, "developer_effort")
    agent = agents.get(name) if isinstance(agents, dict) else None
    if not isinstance(agent, dict):
        known = " ".join(sorted(agents)) if isinstance(agents, dict) else ""
        raise Refused(f"developer_agent '{name}' is not in {AGENTS_TOML} ({known})")
    if agent.get("enabled") is not True:
        raise Refused(f"developer_agent '{name}' is disabled in {AGENTS_TOML}")
    if not agent.get("model_flag") or not agent.get("effort_flag"):
        raise Refused(f"developer_agent '{name}' has no model or effort flag")
    for key, value in (("developer_model", model), ("developer_effort", effort)):
        if not VALUE_RE.fullmatch(value):
            raise Refused(f"{key} '{value}' must match {VALUE_RE.pattern}")
    # agent-run.py: above 0 exactly when the agent has a native cost cap.
    kept = developer.get("max_budget_usd") if isinstance(developer, dict) else None
    budget = kept if isinstance(kept, float) else 0.0
    if not agent.get("budget_flag"):
        budget = 0.0
    elif budget <= 0:
        own = agent.get("max_budget_usd")
        budget = own if isinstance(own, float) and own > 0 else 10.0
    return name, model, effort, budget


def expand_home(path: str, home: str) -> str:
    if path == "~":
        return home
    return home + path[1:] if path.startswith("~/") else path


def review_problem(agent: object) -> str | None:
    """Why agent-run.py's parse_table would refuse this agent as [reviewer], or why its
    reviewer_problem could never pass for it; None if it can review (ADR-0036)."""
    if not isinstance(agent, dict):
        return "is not an agent's table"
    if agent.get("enabled") is not True:
        return "is disabled"
    review = agent.get("review")
    if not isinstance(review, dict) or review.get("mode") not in ("builtin", "prompt"):
        return "has review mode none"
    if not agent.get("model_flag") or not agent.get("effort_flag"):
        return "has no model or effort flag"
    if not agent.get("transcript_paths"):
        return "has no transcript_paths, so it could read the developer's session"
    if agent.get("output_parser") not in PARSERS:
        return "has no output parser"
    if not agent.get("models"):
        return "lists no models, so it has no default model"
    login = agent.get("login_check")
    if not isinstance(login, dict) or not login.get("argv"):
        return "has no login check, so its login is never known to be ok"
    return None


def installed(agent: dict[str, Any], table: dict[str, Any], home: str) -> bool:
    """agent-run.py's install rule (find_binary and inside_profile): its command on this
    PATH, inside its install_paths or the sandbox's ro_binds. It only looks."""
    argv = agent.get("argv")
    if not isinstance(argv, list) or not argv or not isinstance(argv[0], str):
        return False
    binary = shutil.which(argv[0], path=os.environ.get("PATH", os.defpath))
    if binary is None:
        return False
    sandbox = table.get("sandbox")
    binds = sandbox.get("ro_binds", []) if isinstance(sandbox, dict) else []
    real = os.path.abspath(binary)
    for root in [*agent.get("install_paths", []), *binds]:
        if not isinstance(root, str):
            continue
        path = expand_home(root, home)
        if real == path or real.startswith(path.rstrip("/") + "/"):
            return True
    return False


def agents_of(repo: Repo) -> dict[str, Any]:
    try:
        return tomllib.loads(repo.read(AGENTS_TOML))
    except tomllib.TOMLDecodeError as error:
        raise Refused(f"{AGENTS_TOML} is not TOML: {error}") from error


def reviewers(table: dict[str, Any], home: str) -> tuple[list[str], list[str]]:
    """(the agents that can review, sorted; those of them installed here)."""
    agents = table.get("agents")
    if not isinstance(agents, dict):
        return [], []
    able = sorted(
        name for name, agent in agents.items() if review_problem(agent) is None
    )
    return able, [name for name in able if installed(agents[name], table, home)]


def no_reviewer(able: Sequence[str]) -> Refused:
    names = " or ".join(able) or f"none in {AGENTS_TOML}"
    return Refused(
        f"no agent that can review is installed here ({names}), and the review is on "
        f'by default in every cycle (ADR-0036): install one first (INSTALL.md "The '
        'agent")'
    )


def default_reviewer(table: dict[str, Any], home: str) -> tuple[str, str]:
    """(the template's reviewer_agent, how it was chosen): claude-code where it can
    review and is installed, else one drawn at random from those that can. It is drawn
    once, into the template, so the preview and the confirmed run read the same answer
    and a rerun never draws again."""
    able, present = reviewers(table, home)
    if not present:
        raise no_reviewer(able)
    if REVIEWER_DEFAULT in present:
        return REVIEWER_DEFAULT, f"{REVIEWER_DEFAULT} is installed here: the default."
    pick = secrets.choice(present)
    return pick, (
        f"{REVIEWER_DEFAULT} is not installed here, so it was drawn at random from: "
        f"{' '.join(present)}."
    )


def reviewer_of(
    repo: Repo, answers: dict[str, Any]
) -> tuple[str, str, str, float, str | None]:
    """The [reviewer] values, checked as agent-run.py's parse_table, load_developer and
    reviewer_problem check them. (agent, model, effort, budget, a warning or None)."""
    table = agents_of(repo)
    agents = table.get("agents", {})
    name = text_of(answers, "reviewer_agent")
    if name == "none":
        raise Refused(
            'reviewer_agent "none" is refused: the review is on by default in every '
            "cycle (ADR-0036), so name an agent that can review"
        )
    agent = agents.get(name) if isinstance(agents, dict) else None
    if not isinstance(agent, dict):
        known = " ".join(sorted(agents)) if isinstance(agents, dict) else ""
        raise Refused(f"reviewer_agent '{name}' is not in {AGENTS_TOML} ({known})")
    able, present = reviewers(table, repo.home)
    problem = review_problem(agent)
    if problem:
        raise Refused(
            f"reviewer_agent '{name}' {problem}, so it cannot review (these can: "
            f"{' '.join(able) or 'none'})"
        )
    if not present:
        raise no_reviewer(able)
    warning = None
    if name not in present:
        warning = (
            f"reviewer_agent '{name}' is not installed here, so make agents-check fails "
            f'and implement refuses until it is (INSTALL.md "The agent")'
        )
    models, efforts = agent.get("models") or [], agent.get("efforts") or []
    model = text_of(answers, "reviewer_model") or str(models[0])
    effort = text_of(answers, "reviewer_effort") or (str(efforts[0]) if efforts else "")
    if not effort:
        raise Refused(
            f"reviewer_agent '{name}' lists no efforts in {AGENTS_TOML}, so set "
            "reviewer_effort"
        )
    for key, value in (("reviewer_model", model), ("reviewer_effort", effort)):
        if not VALUE_RE.fullmatch(value):
            raise Refused(f"{key} '{value}' must match {VALUE_RE.pattern}")
    # agent-run.py: above 0 exactly when the agent has a native cost cap.
    budget = REVIEWER_BUDGET_USD if agent.get("budget_flag") else 0.0
    return name, model, effort, budget, warning


def judge_of(
    repo: Repo, answers: dict[str, Any], developer: tuple[str, str, str]
) -> tuple[str, str, str, float, str | None]:
    """Use the chosen developer by default, or an explicitly independent judge.

    Keep the judge's timeout and native dollar cap; a backend without a native
    cap must have 0.0, exactly as agent-run.py's load_developer requires.
    """
    table = agents_of(repo)
    agents = table.get("agents", {})
    name = text_of(answers, "judge_agent") or developer[0]
    agent = agents.get(name) if isinstance(agents, dict) else None
    if not isinstance(agent, dict):
        raise Refused(f"judge_agent '{name}' is not in {AGENTS_TOML}")
    if agent.get("enabled") is not True:
        raise Refused(f"judge_agent '{name}' is disabled in {AGENTS_TOML}")
    for key in ("model_flag", "effort_flag", "transcript_paths"):
        if not agent.get(key):
            raise Refused(f"judge_agent '{name}' has no {key}")
    if agent.get("output_parser") not in PARSERS:
        raise Refused(f"judge_agent '{name}' has no output parser")
    same = name == developer[0]
    models, efforts = agent.get("models") or [], agent.get("efforts") or []
    model = text_of(answers, "judge_model") or (
        developer[1] if same else str(models[0]) if models else ""
    )
    effort = text_of(answers, "judge_effort") or (
        developer[2] if same else str(efforts[0]) if efforts else ""
    )
    for key, value in (("judge_model", model), ("judge_effort", effort)):
        if not VALUE_RE.fullmatch(value):
            raise Refused(f"{key} '{value}' must match {VALUE_RE.pattern}")
    current = table.get("judge", {})
    kept = current.get("max_budget_usd") if isinstance(current, dict) else None
    budget = kept if isinstance(kept, float) and kept > 0 else 5.0
    if not agent.get("budget_flag"):
        budget = 0.0
    warning = None
    if not installed(agent, table, repo.home):
        warning = (
            f"judge_agent '{name}' is not installed here, so make agents-check fails "
            'and plan judging refuses until it is (INSTALL.md "The agent")'
        )
    return name, model, effort, budget, warning


def ssh_strings(blob: bytes) -> list[bytes] | None:
    """The blob as SSH strings, each a uint32 length and then that many bytes (RFC
    4251 section 5), or None when a length or a stray byte runs past the end."""
    parts: list[bytes] = []
    at = 0
    while at < len(blob):
        if len(blob) - at < 4:
            return None
        size = int.from_bytes(blob[at : at + 4], "big")
        at += 4
        if size > len(blob) - at:
            return None
        parts.append(blob[at : at + size])
        at += size
    return parts


def key_blob_ok(kind: str, blob: bytes) -> bool:
    """The whole public key blob, with nothing after it: the type, equal to the text
    type (RFC 4253 section 6.6), then exactly 32 key bytes (RFC 8709 section 4), and
    for a security key a non-empty printable-ASCII application (PROTOCOL.u2f)."""
    parts = ssh_strings(blob)
    if parts is None or len(parts) < 2 or parts[0] != kind.encode("ascii"):
        return False
    if len(parts[1]) != ED25519_KEY_BYTES:
        return False
    if kind == KEY_TYPES[0]:
        return len(parts) == 2
    return (
        len(parts) == 3 and bool(parts[2]) and all(0x20 <= c < 0x7F for c in parts[2])
    )


def approver_of(key: str) -> str | None:
    if not key:
        return None
    fields = key.split()
    if len(fields) not in (2, 3):
        raise Refused("approval_key must be the public half: ssh-ed25519 AAAA...")
    line = f'{SIGN_PRINCIPAL} namespaces="{SIGN_NAMESPACE}" {fields[0]} {fields[1]}'
    try:
        blob = base64.b64decode(fields[1], validate=True)
    except binascii.Error:
        blob = b""
    if (
        fields[0] not in KEY_TYPES
        or not APPROVER_LINE_RE.fullmatch(line)
        or not key_blob_ok(fields[0], blob)
    ):
        raise Refused(
            "approval_key is not an ed25519 public key (ssh-ed25519 AAAA... or "
            "sk-ssh-ed25519@openssh.com AAAA...), so the tools/prism/approvers line "
            "would be malformed"
        )
    return line


# The refusal never prints the remote, and it names the user part in words, not as a
# sample pair: the secrets gate reads such a pair after a credential word as a credential.
USERINFO_REFUSAL = (
    "the remote holds a password in its user part, before the @: a credential goes in "
    "no URL"
)
NOT_GITHUB_FORM = (
    "git@github.com:<owner>/<repo>.git or https://github.com/<owner>/<repo>"
)


def remote_host(remote: str) -> tuple[str, str]:
    """(host, path) of a remote in a form init takes, or Refused. The host is "" for a
    local path. Its checks come first, so a refused remote is never parsed further,
    and a remote with a password is never printed."""
    if not remote.isprintable() or any(c.isspace() for c in remote):
        raise Refused(
            "remote must be one printable line, with no space or control character"
        )
    # Before any refusal that prints the remote: a password may hold a slash, so the user
    # part is all before the last @, not only the authority (ADR-0040).
    scheme, sep, rest = remote.partition("://")
    before, at, _ = (rest if sep else remote).rpartition("@")
    if at and ":" in before:
        raise Refused(USERINFO_REFUSAL)
    if at and sep and scheme.lower() in ("http", "https"):
        raise Refused(
            "the https remote holds a user name, where a token would go: a credential "
            "goes in no URL"
        )
    if remote.startswith("-"):
        raise Refused(
            f"remote '{remote}' starts with '-', which git reads as an option"
        )
    if HELPER_RE.match(remote):
        raise Refused(
            f"remote '{remote}' names a remote helper (<transport>::), which can run a "
            "command (CVE-2015-7545)"
        )
    url = URL_RE.fullmatch(remote)
    if url:
        scheme, authority, path = url.group(1).lower(), url.group(2), url.group(3) or ""
        user, at, host = authority.rpartition("@")
        if ":" in user:
            raise Refused(USERINFO_REFUSAL)
        if scheme == "https" and at:
            raise Refused(
                "the https remote holds a user name, where a token would go: a credential "
                "goes in no URL"
            )
        if scheme == "file":
            if authority or not path.startswith("/"):
                raise Refused(f"remote '{remote}' is not file:///<absolute path>")
            return "", path
        named_host = scheme in ("ssh", "https") and HOST_RE.fullmatch(host)
        if named_host and path and (not at or USER_RE.fullmatch(user)):
            return host.rsplit(":", 1)[0], path
    elif remote.startswith("/"):
        return "", remote
    else:
        scp = SCP_RE.fullmatch(remote)
        if scp and re.match(r"[^/]*@", scp.group(3)):
            raise Refused(USERINFO_REFUSAL)
        if scp and scp.group(3):
            return scp.group(2), scp.group(3)
    raise Refused(
        f"remote '{remote}' is not {NOT_GITHUB_FORM}, nor for another host "
        "[user@]host:path, ssh://, https://, file:// or an absolute path (INSTALL.md)"
    )


def remote_name(remote: str) -> str:
    """The name rule 8c reads from the origin remote: basename -s .git of its path, which
    for git's scp-like [user@]host:path is what follows the first colon, so
    git@host:REPO.git names REPO (ADR-0040)."""
    path = remote
    if "://" not in remote and not remote.startswith("/"):
        head, colon, rest = remote.partition(":")
        if colon and "/" not in head:
            path = rest
    base = path.rstrip("/").rsplit("/", 1)[-1]
    return base[: -len(".git")] if base.endswith(".git") and base != ".git" else base


def remote_of(remote: str, name: str) -> tuple[str, bool]:
    """(owner, on GitHub) of the answer's remote. A github.com remote takes exactly one
    of REMOTE_RES's forms; another host's owner is the path's parent segment when it is
    a GitHub-shaped name, else "", and is only shown (ROADMAP Session 1.45)."""
    host, path = remote_host(remote)
    github = host.lower() == "github.com"
    if github:
        for pattern in REMOTE_RES:
            match = pattern.fullmatch(remote)
            if match:
                owner, named = match.group(1), match.group(2)
                break
        else:
            raise Refused(f"remote '{remote}' is not {NOT_GITHUB_FORM}")
        if not OWNER_RE.fullmatch(owner):
            raise Refused(f"the remote's owner '{owner}' is not a GitHub account name")
    else:
        named = remote_name(remote)
        parts = path.rstrip("/").split("/")
        parent = parts[-2] if len(parts) >= 2 else ""
        owner = parent if OWNER_RE.fullmatch(parent) else ""
    if named != name:
        raise Refused(
            f"the remote names '{named}', but repo is '{name}' (rule 8c reads the "
            "origin remote's name)"
        )
    return owner, github


def values_of(
    repo: Repo, answers: dict[str, Any], old: Old
) -> tuple[Values, list[tuple[str, str, str]]]:
    shown: list[tuple[str, str, str]] = []

    def pick(key: str, derived: str, source: str) -> str:
        given = text_of(answers, key)
        value = given or derived
        shown.append((key, value, "answers" if given else source))
        return value

    name = text_of(answers, "repo")
    if not NAME_RE.fullmatch(name) or name in (".", ".."):
        raise Refused(f"repo '{name}' must be letters, digits, '.', '_' and '-'")
    problem = names_problem(name, "repo", old)
    if problem:
        raise Refused(problem)
    folder = repo.root.name
    if folder != name:
        raise Refused(
            f"the folder is '{folder}', but repo is '{name}' (rule 8b): rename it with "
            f"cd .. && mv {folder} {name} && cd {name}, then run make init again"
        )
    shown.append(("repo", name, "answers"))
    remote = text_of(answers, "remote") or LOCAL_REMOTE
    local = remote == LOCAL_REMOTE
    if local:
        _, git_dir = repo.git("rev-parse", "--absolute-git-dir")
        remote = str(Path(git_dir.strip()) / "prism" / "checkpoint.git")
        shown.append(
            ("checkpoint", remote, "local-only: managed internally, no user push")
        )
    owner, github = ("", False) if local else remote_of(remote, name)
    if github:
        shown.append(("owner", owner, "answers (remote)"))
    else:
        shown.append(("owner", owner or "(none)", "answers (remote, not on GitHub)"))
    given_visibility = bool(text_of(answers, "visibility"))
    visibility = text_of(answers, "visibility")
    if local and not given_visibility:
        visibility = str(LOCAL_DEFAULTS["visibility"])
    if visibility not in ("public", "private"):
        raise Refused(f'visibility must be "public" or "private", not \'{visibility}\'')
    source = "answers" if given_visibility else "local-only"
    shown.append(("visibility", visibility, source))
    module = pick("module", derive_module(name), "derived from repo")
    problem = module_problem(module, old)
    if problem:
        raise Refused(problem)
    namespace, source = namespace_of(answers, name, old)
    shown.append(("adr_namespace", namespace, source))
    description = pick(
        "description", f"{name}, a Python project on the PRISM base repo", "derived"
    )
    if not plain(description):
        raise Refused(
            "description must be one printable line, with no quote or backslash"
        )
    maintainer = pick("maintainer", host_maintainer(repo), "git config user.name")
    if not maintainer:
        raise Refused(
            "no maintainer: git config user.name is not set here, so set maintainer "
            "in the answers (INSTALL.md)"
        )
    if not plain(maintainer):
        raise Refused(
            "maintainer must be one printable line, with no quote or backslash"
        )
    dev_host = pick("dev_host", os.uname().nodename, "this host's name")
    if not NAME_RE.fullmatch(dev_host):
        raise Refused(f"dev_host '{dev_host}' must match [A-Za-z0-9._-]+")
    dev_checkout = pick(
        "dev_checkout", checkout_of(repo.root, repo.home), "this checkout's path"
    )
    if not CHECKOUT_RE.fullmatch(dev_checkout):
        raise Refused(f"dev_checkout '{dev_checkout}' must match [A-Za-z0-9._~/-]+")
    if dev_checkout.rstrip("/").rsplit("/", 1)[-1] != name:
        raise Refused(f"dev_checkout '{dev_checkout}' must end in '{name}' (rule 8g)")
    chrome = text_of(answers, "chrome_profile") or None
    if chrome is not None and not plain(chrome):
        raise Refused(
            "chrome_profile must be one printable line, with no quote or backslash"
        )
    shown.append(
        ("chrome_profile", chrome or "(kept)", "answers" if chrome else "kept")
    )
    agent, model, effort, budget = developer_of(repo, answers)
    shown.append(("developer", f"{agent} {model} {effort}", "answers"))
    shown.append(
        ("max_budget_usd", f"{budget}", "kept, or 0.0 for an agent with no cap")
    )
    reviewer, r_model, r_effort, r_budget, r_warning = reviewer_of(repo, answers)
    given = all(text_of(answers, key) for key in ("reviewer_model", "reviewer_effort"))
    source = "answers" if given else "answers; else the agent's first model and effort"
    shown.append(("reviewer", f"{reviewer} {r_model} {r_effort}", source))
    caps = f"${r_budget}" if r_budget > 0 else "no dollar cap"
    shown.append(
        (
            "reviewer caps",
            f"{REVIEWER_TIMEOUT_S} s, {caps}",
            "fixed; no dollar cap for an agent with no cost cap",
        )
    )
    judge, j_model, j_effort, j_budget, j_warning = judge_of(
        repo, answers, (agent, model, effort)
    )
    given = any(
        text_of(answers, key) for key in ("judge_agent", "judge_model", "judge_effort")
    )
    source = "answers" if given else "chosen developer"
    shown.append(("judge", f"{judge} {j_model} {j_effort}", source))
    caps = f"${j_budget}" if j_budget > 0 else "no dollar cap"
    shown.append(("judge budget", caps, "kept for capped agents; otherwise none"))
    given_items = tuple(" ".join(str(item).split()) for item in answers["roadmap"])
    if any(not item or not item.isprintable() for item in given_items):
        raise Refused("each roadmap item must be one printable line")
    roadmap = tuple(roadmap_item(item) for item in given_items)
    if len(roadmap) > 99:
        raise Refused("the roadmap has more than 99 sessions")
    plural = "" if len(roadmap) == 1 else "s"
    count = f"{len(roadmap)} session{plural}" if roadmap else "none"
    cut = sum(a != b for a, b in zip(given_items, roadmap, strict=True))
    source = f"answers, 'Session <n> - ' removed from {cut}" if cut else "answers"
    shown.append(("roadmap", count, source))
    approver = approver_of(text_of(answers, "approval_key"))
    shown.append(("approval_key", "given" if approver else "none", "answers"))
    fetch_key = answers.get("fetch_key") is True
    push_key = answers.get("push_key") is True
    if not github and (push_key or fetch_key):
        key = "push_key" if push_key else "fetch_key"
        raise Refused(
            f"{key} = true needs a GitHub remote: its alias is for github.com, and this "
            f"remote is not on GitHub, so set {key} = false"
        )
    if visibility == "public" and fetch_key:
        raise Refused("a public repository fetches over https: set fetch_key = false")
    path = f"{owner}/{name}.git"
    if not github:
        push_url = fetch_url = remote
        shown.append(("push url", push_url, "the remote as given, not on GitHub"))
    else:
        push_url = (
            f"git@prism-push-{name}:{path}" if push_key else f"git@github.com:{path}"
        )
        if visibility == "public":
            fetch_url = f"https://github.com/{path}"
        elif fetch_key:
            fetch_url = f"git@prism-fetch-{name}:{path}"
        else:
            fetch_url = push_url
        shown.append(
            ("push url", push_url, "push_key" if push_key else "your GitHub key")
        )
    shown.append(
        ("fetch url", fetch_url, visibility if github else "the remote as given")
    )
    values = Values(
        repo=name,
        dist=pep503(name),
        owner=owner,
        visibility=visibility,
        module=module,
        adr_namespace=namespace,
        description=description,
        maintainer=maintainer,
        dev_host=dev_host,
        dev_checkout=dev_checkout,
        chrome_profile=chrome,
        agent=agent,
        model=model,
        effort=effort,
        budget=budget,
        reviewer=reviewer,
        reviewer_model=r_model,
        reviewer_effort=r_effort,
        reviewer_budget=r_budget,
        reviewer_warning=r_warning,
        judge=judge,
        judge_model=j_model,
        judge_effort=j_effort,
        judge_budget=j_budget,
        judge_warning=j_warning,
        roadmap=roadmap,
        approver_line=approver,
        fetch_url=fetch_url,
        push_url=push_url,
        fetch_key=fetch_key,
        push_key=push_key,
        github=github,
        local=local,
    )
    return values, shown


# --- the steps -----------------------------------------------------------------------


def set_lines(text: str, pattern: str, line: str, where: str) -> str:
    """Replace the one line matching pattern (anchored, multiline) with line."""
    found = len(re.findall(pattern, text, re.MULTILINE))
    if found != 1:
        raise Refused(f"{where}: expected one line matching {pattern}, found {found}")
    return re.sub(pattern, lambda _: line, text, flags=re.MULTILINE)


def table_part(text: str, header: str, where: str) -> tuple[str, str, str]:
    """(before, the table's body, after) for a [header] line; after starts at the next
    table header, or is empty."""
    head, sep, rest = text.partition(f"\n[{header}]\n")
    if not sep:
        raise Refused(f"{where} has no [{header}] table")
    body, nxt, tail = rest.partition("\n[")
    return head + sep, body, nxt + tail


def project_change(v: Values) -> Callable[[str], str]:
    pairs = [
        ("repo", v.repo),
        ("maintainer", v.maintainer),
        ("dev_host", v.dev_host),
        ("dev_checkout", v.dev_checkout),
    ]
    if v.chrome_profile is not None:
        pairs.append(("chrome_profile", v.chrome_profile))

    def change(text: str) -> str:
        for key, value in pairs:
            pattern = rf"^{key} = (?:\"[^\"]*\"|'[^']*')$"
            text = set_lines(text, pattern, f'{key} = "{value}"', PROJECT)
        text = set_key(set_key(text, "adr_namespace", v.adr_namespace), "adr_migrated")
        return set_key(text, "workflow_mode", "local" if v.local else "hosted")

    return change


def set_key(text: str, key: str, value: str | None = None) -> str:
    """project.toml with key set to value, or kept where value is None; a key a copy
    made before ADR-0046 lacks is appended, so rule 8a finds every key once."""
    pattern = rf"^{key} = (?:\"[^\"]*\"|'[^']*')$"
    if not re.search(pattern, text, re.MULTILINE):
        return text.rstrip("\n") + f'\n\n{key} = "{value or ""}"\n'
    if value is None:
        return text
    return set_lines(text, pattern, f'{key} = "{value}"', PROJECT)


def step_project(repo: Repo, v: Values) -> None:
    repo.edit(PROJECT, project_change(v))


def step_agents_md(repo: Repo, v: Values, old: Old) -> None:
    for rel in REPO_DOCS:
        if repo.exists(rel):
            repo.edit(
                rel, lambda t: re.sub(r"--repo [A-Za-z0-9._-]+", f"--repo {v.repo}", t)
            )
    bullet = f"- `{old.module}`"

    def index(text: str) -> str:
        lines = text.split("\n")
        inside = False
        for i, line in enumerate(lines):
            if line == "## Module index":
                inside = True
            elif re.match(r"^##? ", line):
                inside = False
            elif inside and line.startswith(bullet):
                lines[i] = f"- `{v.module}`{line[len(bullet) :]}"
        return "\n".join(lines)

    repo.edit("AGENTS.md", index)


LOGO_RE = re.compile(r"^!\[[^\]]*\]\(docs/([A-Za-z0-9._-]+)-logo\.png\)$", re.MULTILINE)


def logo_move(repo: Repo, v: Values) -> tuple[str, str] | None:
    match = LOGO_RE.search(repo.read("README.md"))
    if not match or not repo.exists(f"docs/{match.group(1)}-logo.png"):
        return None
    return f"docs/{match.group(1)}-logo.png", f"docs/{v.dist}-logo.png"


def readme_change(v: Values, logo: bool) -> Callable[[str], str]:
    def change(text: str) -> str:
        first, sep, rest = text.partition("\n")
        text = f"# {v.repo}{sep}{rest}"
        if logo:
            text = LOGO_RE.sub(lambda _: f"![{v.repo}](docs/{v.dist}-logo.png)", text)
        # Starter promotion describes the paradigm, not the renamed application.
        starter_brand = "".join(("Gup", "Py"))
        starter_heading = f"\n## Why {starter_brand}?\n"
        if v.repo != f"{starter_brand}-PRISM" and starter_heading in text:
            before, _, after = text.partition(starter_heading)
            following = re.search(r"(?m)^## ", after)
            end = following.start() if following else len(after)
            pitch = after[:end].replace(
                f"{starter_brand} coordinates", "PRISM coordinates", 1
            )
            text = before + "\n## Why PRISM?\n" + pitch + after[end:]
        credit = f"Created by {v.maintainer}."
        return set_lines(text, r"^Created by .+\.$", credit, "README.md")

    return change


def step_readme(repo: Repo, v: Values) -> None:
    move = logo_move(repo, v)
    if move:
        repo.move(*move)
    repo.edit("README.md", readme_change(v, repo.exists(f"docs/{v.dist}-logo.png")))


def pyproject_change(v: Values) -> Callable[[str], str]:
    def change(text: str) -> str:
        head, body, tail = table_part(text, "project", "pyproject.toml")
        body = set_lines(
            body, r'^name = "[^"]*"$', f'name = "{v.dist}"', "pyproject.toml"
        )
        line = f'description = "{v.description}"'
        body = set_lines(body, r'^description = "[^"]*"$', line, "pyproject.toml")
        return head + body + tail

    return change


def step_pyproject(repo: Repo, v: Values) -> None:
    repo.edit("pyproject.toml", pyproject_change(v))


def adr_file(repo: Repo, number: str) -> str | None:
    found = sorted(p.name for p in repo.path(ADR_DIR).glob(f"{number}-*.md"))
    if len(found) > 1:
        raise Refused(f"{ADR_DIR} has {len(found)} files for ADR-{number}")
    return f"{ADR_DIR}/{found[0]}" if found else None


def front_value(text: str, key: str) -> str | None:
    match = re.search(r"\A---\n(.*?)\n---\n", text, re.DOTALL)
    if not match:
        return None
    for line in match.group(1).split("\n"):
        if line.startswith(f"{key}:"):
            value = re.sub(r"\s+#.*$", "", line[len(key) + 1 :]).strip()
            return value.strip('"')
    return None


def next_adr(repo: Repo, namespace: str) -> str:
    """The next free id in the namespace: each runs from 0001 (ADR-0046)."""
    width = len(namespace) + 1
    files = repo.path(ADR_DIR).glob(f"{namespace}-[0-9][0-9][0-9][0-9]-*.md")
    top = max((int(p.name[width : width + 4]) for p in files), default=0)
    return f"{namespace}-{top + 1:04d}"


def assistant_note(repo: Repo) -> str:
    text = repo.read(ADR_TEMPLATE)
    pattern = r"^## AI assistant note \(do not delete\)\n.*?(?=^## )"
    match = re.search(pattern, text, re.MULTILINE | re.DOTALL)
    if not match:
        raise Refused(f"{ADR_TEMPLATE} has no 'AI assistant note' section to copy")
    return match.group(0).rstrip("\n")


def module_adr_text(repo: Repo, v: Values, number: str, sample: str) -> str:
    # deciders holds the maintainer as a YAML double-quoted scalar, the one style that
    # takes any printable string (YAML 1.2.2 section 7.3.1): plain() has refused the
    # two characters it would escape, '"' and '\', and every non-printable one.
    today = datetime.date.today().isoformat()
    note = assistant_note(repo)
    m = v.module
    return f"""---
id: "{number}"
title: "{m} module"
status: proposed
supersedes: ["{SAMPLE_ADR}"]
date: {today}
deciders: ["{v.maintainer}"]
governs: [{m}]
---

# ADR-{number}: {m} module

- **Status:** Proposed
- **Date:** {today}
- **Deciders:** {v.maintainer}

## Context

This repository is a copy of the PRISM base repo, renamed by `make init` \
(`INSTALL.md`). ADR-{SAMPLE_ADR} governed the base repo's sample package, and an \
accepted ADR may govern only a module that exists (rule 8h of \
`tools/prism/check-structure.sh`), so the renamed package needs an ADR of its own. \
It is the first of this copy's own ADRs, in its namespace, `{v.adr_namespace}`, which \
the template's numbers never reach (ADR-0046).

## Decision

`{m}` is this project's package: a regular package at `src/{m}/`, in the src layout, \
with its tests in `tests/{m}/`. It starts as the sample package's code, renamed. Its \
boundary contract is `[importlinter:contract:{m}]` in `tools/prism/importlinter.ini`.

## Consequences

- ADR-{SAMPLE_ADR} is superseded by this ADR.
- The package's code is still the sample's. Replacing it is the project's first real \
work, under the conventions in `src/MODULES-README.md`.
- Until the human accepts this ADR, no accepted ADR governs `{m}`.

## Alternatives considered

- **Keep the sample's name:** rejected. The name would describe the base repo, not \
this project.

{note}

## References

- [ADR-{SAMPLE_ADR}]({sample}), which this ADR supersedes.
- `INSTALL.md`, and `docs/DOWNSTREAM.md` "Rename a copy", steps 6 and 7.
"""


def set_index_row(text: str, number: str, row: Callable[[str | None], str]) -> str:
    """The Index row for number: row(the current row, or None) replaces or appends it."""
    lines = text.rstrip("\n").split("\n")
    at = [i for i, line in enumerate(lines) if line.startswith(f"| [{number}](")]
    if len(at) > 1:
        raise Refused(f"{ADR_INDEX} has {len(at)} rows for ADR-{number}")
    if at:
        lines[at[0]] = row(lines[at[0]])
    else:
        lines.append(row(None))
    return "\n".join(lines) + "\n"


@dataclass(frozen=True)
class ModulePlan:
    sample: str
    number: str
    current: str | None
    final: str
    moving: bool


def module_plan(repo: Repo, v: Values, old: Old) -> ModulePlan:
    """Where the module and its ADR go, or why not. It writes nothing."""
    sample = adr_file(repo, SAMPLE_ADR)
    if sample is None:
        raise Refused(f"there is no ADR-{SAMPLE_ADR} to supersede")
    sample_text = repo.read(sample)
    status = front_value(sample_text, "status")
    mine = front_value(sample_text, "superseded_by") if status == "superseded" else None
    if status not in ("accepted", "superseded") or (
        status == "superseded" and not mine
    ):
        raise Refused(
            f"ADR-{SAMPLE_ADR} is {status}; init expects it accepted, or superseded by "
            "the ADR an earlier make init wrote"
        )
    if mine and not mine.startswith(f"{v.adr_namespace}-"):
        raise Refused(
            f"ADR-{SAMPLE_ADR} is superseded by ADR-{mine}, which is not in adr_namespace "
            f"'{v.adr_namespace}': a copy made before ADR-0046 moves its own ADRs there "
            "once, with init-repo.py migrate-adrs (docs/DOWNSTREAM.md)"
        )
    number = mine or next_adr(repo, v.adr_namespace)
    current = adr_file(repo, number) if mine else None
    if mine and current is None:
        raise Refused(
            f"ADR-{SAMPLE_ADR} is superseded by ADR-{number}, which has no file"
        )
    if current is not None:
        governs = front_value(repo.read(current), "governs")
        if governs not in (f"[{old.module}]", f"[{v.module}]"):
            raise Refused(f"{current} governs {governs}, not the module init renames")
    moving = old.module != v.module
    # NNNN-kebab-case-title.md (docs/adr/README.md "Format"), so no underscore.
    wanted = f"{ADR_DIR}/{number}-{v.module.replace('_', '-')}-module.md"
    final = wanted if current is None or moving else current
    if current is not None and current != final and repo.head_text(current) is not None:
        raise Refused(
            f"{current} is committed, and an ADR file is never renamed "
            "(docs/adr/README.md): rename the module by hand, with a new ADR"
        )
    if current != final and repo.exists(final):
        raise Refused(f"cannot write {final}: it exists")
    if moving:
        for top in ("src", "tests"):
            if repo.exists(f"{top}/{v.module}"):
                raise Refused(
                    f"cannot move {top}/{old.module}: {top}/{v.module} exists"
                )
    if current is None or current != final:
        assistant_note(repo)
    if not any(
        line.startswith(f"| [{SAMPLE_ADR}](")
        for line in repo.read(ADR_INDEX).split("\n")
    ):
        raise Refused(f"{ADR_INDEX} has no row for ADR-{SAMPLE_ADR}")
    return ModulePlan(sample, number, current, final, moving)


def preflight(repo: Repo, v: Values, old: Old) -> ModulePlan:
    """Every refusal a step could make, before the first write, so a refusal leaves
    the checkout as it was. Each edit runs on the current text, and is thrown away."""
    if (
        not (repo.root / ".git").is_dir()
        or (repo.root / ".git").is_symlink()
        or (repo.root / ".git/commondir").exists()
        or (repo.root / ".git/config").is_symlink()
        or (
            (repo.root / ".git/worktrees").is_dir()
            and any((repo.root / ".git/worktrees").iterdir())
        )
    ):
        raise Refused(
            "setup requires an ordinary clone, not a linked or redirected Git directory"
        )
    for rel in (
        PROJECT,
        *REPO_DOCS,
        "README.md",
        "pyproject.toml",
        AGENTS_TOML,
        APPROVERS,
        IMPORTLINTER,
        ADR_DIR,
        ADR_INDEX,
        ROADMAP,
        f"ledger/{v.repo}.md",
        f"ledger/{old.repo}.md",
        f"src/{old.module}",
        f"tests/{old.module}",
    ):
        repo.safe_target(rel)
    roadmap_kept(repo, old)
    project_change(v)(repo.read(PROJECT))
    move = logo_move(repo, v)
    if move and move[0] != move[1] and repo.exists(move[1]):
        raise Refused(f"cannot move {move[0]} to {move[1]}: it exists")
    readme_change(v, False)(repo.read("README.md"))
    pyproject_change(v)(repo.read("pyproject.toml"))
    judge_change(v)(reviewer_change(v)(developer_change(v)(repo.read(AGENTS_TOML))))
    approvers_change(v)(repo.read(APPROVERS))
    return module_plan(repo, v, old)


def step_module(repo: Repo, v: Values, old: Old, plan: ModulePlan) -> None:
    sample, number, current, final, moving = (
        plan.sample,
        plan.number,
        plan.current,
        plan.final,
        plan.moving,
    )

    # The module's directories, then its name in them and wherever rule 9 scans.
    if moving:
        for top in ("src", "tests"):
            repo.move(f"{top}/{old.module}", f"{top}/{v.module}")
    whole = word_re(old.module)
    inside = [
        p.relative_to(repo.root).as_posix()
        for top in ("src", "tests")
        for p in sorted(repo.path(f"{top}/{v.module}").rglob("*"))
        if p.is_file()
        and not p.is_symlink()
        and "__pycache__" not in p.parts
        and p.suffix in TEXT_SUFFIXES
    ]

    def in_module(text: str) -> str:
        text = whole.sub(v.module, text) if moving else text
        return text.replace(f"ADR-{SAMPLE_ADR}", f"ADR-{number}")

    for rel in [*inside, IMPORTLINTER]:
        repo.edit(rel, in_module)
    if moving:
        # A path may follow a word boundary or a printf escape: '\ntests/<module>/x'.
        paths = re.compile(
            rf"(?:(?<![A-Za-z0-9_])|(?<=\\[nt]))(src|tests)/{re.escape(old.module)}(?=/)"
        )
        for rel in repo.scanned():
            if rel in inside or rel == IMPORTLINTER:
                continue
            try:
                text = repo.path(rel).read_text(encoding="utf-8")
            except (OSError, UnicodeDecodeError):
                continue
            after = paths.sub(lambda m: f"{m.group(1)}/{v.module}", text)
            if "\0" not in text and after != text:
                repo.write(rel, after)

    # The module README's first paragraph and the docstring, which named the base repo.
    named = names_re([old.repo, *old.inherited])
    readme = f"src/{v.module}/README.md"
    if repo.exists(readme):
        # No link: the ADR's file name holds the module's kebab form, which for a
        # module named after the project is the dist name rule 9 blocks here.
        paragraph = (
            "The project's package, renamed by `make init` from the base repo's sample: "
            "minimal code that the `make verify` gates run against. Replace or extend it. "
            f"Governing ADR: ADR-{number}, in `docs/adr/`."
        )

        def first_paragraph(text: str) -> str:
            lines = text.split("\n")
            for i in range(1, len(lines)):
                if lines[i].strip():
                    if named(lines[i]) or "Governing ADR:" in lines[i]:
                        lines[i] = paragraph
                    break
            return "\n".join(lines)

        repo.edit(readme, first_paragraph)
    init_py = f"src/{v.module}/__init__.py"
    if repo.exists(init_py):

        def docstring(text: str) -> str:
            first, sep, rest = text.partition("\n")
            if first.startswith('"""') and first.endswith('"""') and named(first):
                first = (
                    f'"""The {v.module} package. See README.md in this directory."""'
                )
            return first + sep + rest

        repo.edit(init_py, docstring)

    # The ADR: a new one, or init's earlier, uncommitted one, renamed and written anew.
    sample_name = sample.rsplit("/", 1)[-1]
    if current is not None and current != final:
        repo.move(current, final)
    if current is None or current != final:
        repo.write(final, module_adr_text(repo, v, number, sample_name))

    def supersede(text: str) -> str:
        if not re.search(r"^status: accepted$", text, re.MULTILINE):
            return text
        text = re.sub(
            r"^status: accepted$",
            f'status: superseded\nsuperseded_by: "{number}"',
            text,
            count=1,
            flags=re.MULTILINE,
        )
        return re.sub(
            r"^- \*\*Status:\*\* Accepted$",
            f"- **Status:** Superseded by ADR-{number}",
            text,
            count=1,
            flags=re.MULTILINE,
        )

    repo.edit(sample, supersede)
    file_name = final.rsplit("/", 1)[-1]

    def module_row(row: str | None) -> str:
        # Written with the ADR; a kept ADR keeps its row, and so its status.
        if row is None or current != final:
            return f"| [{number}]({file_name}) | {v.module} module | Proposed |"
        return row

    def rows(text: str) -> str:
        def sample_row(row: str | None) -> str:
            if row is None:
                raise Refused(f"{ADR_INDEX} has no row for ADR-{SAMPLE_ADR}")
            if row.endswith("| Accepted |"):
                return row[: -len("| Accepted |")] + f"| Superseded by ADR-{number} |"
            return row

        text = set_index_row(text, SAMPLE_ADR, sample_row)
        return set_index_row(text, number, module_row)

    repo.edit(ADR_INDEX, rows)


def unstaged_or_matching(repo: Repo, rel: str, now: str) -> bool:
    """Whether git rm --cached can drop rel's index entry: none, HEAD's, or the file's."""
    staged = repo.index_text(rel)
    return staged is None or staged in (now, repo.head_text(rel))


def step_ledger(repo: Repo, v: Values, old: Old) -> None:
    mine = f"ledger/{v.repo}.md"
    if not repo.exists(mine):
        repo.write(mine, f"# {v.repo} Session Ledger\n")
    # A title the earlier run wrote and nobody committed: H6 binds only HEAD's files.
    earlier = f"ledger/{old.repo}.md"
    title = f"# {old.repo} Session Ledger\n"
    if (
        old.repo != v.repo
        and repo.exists(earlier)
        and repo.head_text(earlier) is None
        and repo.read(earlier) == title
        and unstaged_or_matching(repo, earlier, title)
    ):
        repo.remove(earlier)


def roadmap_draft(name: str, items: Sequence[str]) -> str:
    lines = [
        f"# {name} Roadmap",
        "",
        f"{ROADMAP_MARK} Only the human edits this file, by hand or through a "
        "signed accept's bookkeeping commit (ADR-0030).",
        "",
        "## Block 1",
    ]
    for i, item in enumerate(items, start=1):
        lines += ["", f"Session 1.{i:02d} - {item}"]
    return "\n".join(lines) + "\n"


def own_draft(text: str) -> bool:
    """Whether text is byte for byte a draft init renders from its own title and its
    own `Session 1.NN - ` lines, so nobody has edited it since init wrote it."""
    title = re.fullmatch(r"# (.+) Roadmap", text.partition("\n")[0])
    items = re.findall(r"^Session 1\.[0-9]{2} - (.+)$", text, re.MULTILINE)
    if title is None or not items:
        return False
    return roadmap_draft(title.group(1), items) == text


def roadmap_kept(repo: Repo, old: Old) -> str | None:
    """None when init may write or remove docs/ROADMAP.md, else why it keeps it. Init
    owns the file only (a) while it is absent, (b) on the first run, while it is the
    template's committed text, or (c) while it is init's own unedited draft, not yet
    committed. Any other text is the human's (ADR-0030), and init never touches it."""
    if not repo.exists(ROADMAP):
        return None
    now = repo.read(ROADMAP)
    head = repo.head_text(ROADMAP)
    if not unstaged_or_matching(repo, ROADMAP, now):
        return "its staged text is neither the committed one nor the file's"
    if now == head:
        if old.repo in old.inherited:
            return None
        return "it is committed, so it is the human's (ADR-0030)"
    if own_draft(now):
        return None
    if old.repo in old.inherited and head is not None:
        return "it differs from the template's committed text, so the human edited it"
    return "it is not make init's unedited draft, so the human wrote or edited it"


def step_roadmap(repo: Repo, v: Values, old: Old) -> None:
    draft = roadmap_draft(v.repo, v.roadmap) if v.roadmap else None
    now = repo.read(ROADMAP) if repo.exists(ROADMAP) else None
    if now == draft:
        return
    reason = roadmap_kept(repo, old)
    if reason is not None:
        print(f"{NAME}: {ROADMAP}: kept - {reason}")
    elif draft is None:
        repo.remove(ROADMAP)
    else:
        repo.write(ROADMAP, draft)


def developer_change(v: Values) -> Callable[[str], str]:
    def change(text: str) -> str:
        head, body, tail = table_part(text, "developer", AGENTS_TOML)
        for key, value in (
            ("agent", v.agent),
            ("model", v.model),
            ("effort", v.effort),
        ):
            body = set_lines(
                body, rf'^{key} = "[^"]*"$', f'{key} = "{value}"', AGENTS_TOML
            )
        budget = f"max_budget_usd = {v.budget}"
        body = set_lines(body, r"^max_budget_usd = .*$", budget, AGENTS_TOML)
        after = head + body + tail
        developer = tomllib.loads(after).get("developer", {})
        got = (developer.get("agent"), developer.get("model"), developer.get("effort"))
        if got != (v.agent, v.model, v.effort):
            raise Refused(f"{AGENTS_TOML} [developer] did not take the new values")
        return after

    return change


def step_developer(repo: Repo, v: Values) -> None:
    repo.edit(AGENTS_TOML, developer_change(v))


def reviewer_change(v: Values) -> Callable[[str], str]:
    """[reviewer] alone, as developer_change rewrites [developer] alone (ADR-0036)."""
    want = (
        v.reviewer,
        v.reviewer_model,
        v.reviewer_effort,
        REVIEWER_TIMEOUT_S,
        v.reviewer_budget,
    )

    def change(text: str) -> str:
        head, body, tail = table_part(text, "reviewer", AGENTS_TOML)
        for key, value in (
            ("agent", v.reviewer),
            ("model", v.reviewer_model),
            ("effort", v.reviewer_effort),
        ):
            body = set_lines(
                body, rf'^{key} = "[^"]*"$', f'{key} = "{value}"', AGENTS_TOML
            )
        timeout = f"timeout_s = {REVIEWER_TIMEOUT_S}"
        body = set_lines(body, r"^timeout_s = .*$", timeout, AGENTS_TOML)
        budget = f"max_budget_usd = {v.reviewer_budget}"
        body = set_lines(body, r"^max_budget_usd = .*$", budget, AGENTS_TOML)
        after = head + body + tail
        reviewer = tomllib.loads(after).get("reviewer", {})
        keys = ("agent", "model", "effort", "timeout_s", "max_budget_usd")
        if tuple(reviewer.get(key) for key in keys) != want:
            raise Refused(f"{AGENTS_TOML} [reviewer] did not take the new values")
        return after

    return change


def step_reviewer(repo: Repo, v: Values) -> None:
    repo.edit(AGENTS_TOML, reviewer_change(v))


def judge_change(v: Values) -> Callable[[str], str]:
    """Change only the judge identity and compatible budget, retaining its timeout."""

    def change(text: str) -> str:
        head, body, tail = table_part(text, "judge", AGENTS_TOML)
        for key, value in (
            ("agent", v.judge),
            ("model", v.judge_model),
            ("effort", v.judge_effort),
        ):
            body = set_lines(
                body, rf'^{key} = "[^"]*"$', f'{key} = "{value}"', AGENTS_TOML
            )
        body = set_lines(
            body,
            r"^max_budget_usd = .*$",
            f"max_budget_usd = {v.judge_budget}",
            AGENTS_TOML,
        )
        return head + body + tail

    return change


def step_judge(repo: Repo, v: Values) -> None:
    repo.edit(AGENTS_TOML, judge_change(v))


def approvers_change(v: Values) -> Callable[[str], str]:
    def change(text: str) -> str:
        header = []
        for line in text.split("\n"):
            if line.startswith("#") or not line.strip():
                header.append(line)
            else:
                break
        while header and not header[-1].strip():
            header.pop()
        if not header:
            raise Refused(f"{APPROVERS} has no header to keep")
        lines = [*header, v.approver_line] if v.approver_line else header
        return "\n".join(lines) + "\n"

    return change


def step_approvers(repo: Repo, v: Values) -> None:
    repo.edit(APPROVERS, approvers_change(v))


def step_remote(repo: Repo, v: Values) -> None:
    if (
        not (repo.root / ".git").is_dir()
        or (repo.root / ".git").is_symlink()
        or (repo.root / ".git/commondir").exists()
        or (repo.root / ".git/config").is_symlink()
        or (
            (repo.root / ".git/worktrees").is_dir()
            and any((repo.root / ".git/worktrees").iterdir())
        )
    ):
        raise Refused(
            "setup requires an ordinary clone, not a linked or redirected Git directory"
        )
    if v.local:
        if repo.config_all("remote.origin.url"):
            repo.git("remote", "remove", "origin")
            repo.changes.append("removed the template origin for local-only setup")
        repo.set_config(f"remote.{LOCAL_ALIAS}.url", v.fetch_url)
        repo.set_config(
            f"remote.{LOCAL_ALIAS}.fetch",
            f"+refs/heads/*:refs/remotes/{LOCAL_ALIAS}/*",
        )
        return
    if v.github:
        repo.set_config("remote.origin.pushurl", v.push_url)
    elif repo.config_all("remote.origin.pushurl"):
        # Another host: the remote as given, as url alone, so no pushurl is left.
        repo.git("config", "--unset-all", "remote.origin.pushurl")
        repo.changes.append("removed remote.origin.pushurl")
    repo.set_config("remote.origin.url", v.fetch_url)
    if not repo.config_all("remote.origin.fetch"):
        repo.git("config", "--add", "remote.origin.fetch", FETCH_REFSPEC)
        repo.changes.append(f"set remote.origin.fetch {FETCH_REFSPEC}")


def your_terminal(v: Values) -> list[str]:
    """What only the human does, in their own terminal (ADR-0034): pointers, no keys.
    A remote not on GitHub has no fetch key, push key or CI token step: each is for
    GitHub, and agent-run ci has no CI to read there (ROADMAP Session 1.45)."""
    owner = f" and <owner> = {v.owner}" if v.github else ""
    out = [
        f"{NAME}: your terminal, not the agent's; each is optional (INSTALL.md "
        f'"Credentials"), with <repo> = {v.repo}{owner}:'
    ]
    if not v.approver_line:
        out.append('  approval key: none yet - INSTALL.md "The approval key"')
    if v.github and v.visibility == "private":
        state = "chosen" if v.fetch_key else "not chosen"
        out.append(
            f'  read-only fetch key ({state}): INSTALL.md "The read-only fetch key"'
        )
    if v.push_key:
        out.append('  push key (chosen): INSTALL.md "The push credential"')
    if v.github:
        out.append('  read-only CI token: INSTALL.md "The read-only CI token"')
    else:
        out.append(
            '  no CI token: the remote is not on GitHub, so agent-run ci reports "no '
            'CI to read" (exit 6)'
        )
    if v.local:
        out.append(
            "  after the setup commit, the installer runs: tools/prism/agent-run init-local"
        )
        out.append("  local-only setup needs no hosting, signing key or user push")
    else:
        out.append(
            "  and the first push, after the first commit: git push -u origin HEAD"
        )
    return out


def run(repo: Repo, answers_rel: str) -> int:
    answers_path = repo.root / answers_rel
    if not answers_path.is_file():
        try:
            agents = tomllib.loads(repo.read(AGENTS_TOML))
        except tomllib.TOMLDecodeError:
            agents = {}
        table = agents.get("developer", {})
        fields = {k: table.get(k, "") for k in ("agent", "model", "effort")}
        fields["reviewer"], fields["reviewer_note"] = default_reviewer(
            agents, repo.home
        )
        print(TEMPLATE.format(**fields), end="")
        print(
            f"{NAME}: FAIL - no {answers_rel}: the agent writes it from the human's "
            "answers, starting from the template above (INSTALL.md)"
        )
        return 1
    old = read_old(repo)
    answers = load_answers(answers_path)
    values, shown = values_of(repo, answers, old)
    print(f"{NAME}: the values, shown before anything is written:")
    for key, value, source in shown:
        print(f"  {key:<15} {value:<44} {source}")
    if values.reviewer_warning:
        print(f"{NAME}: WARN {values.reviewer_warning}")
    if values.judge_warning:
        print(f"{NAME}: WARN {values.judge_warning}")
    if answers["confirmed"] is not True:
        print(
            f"{NAME}: PREVIEW - nothing written. Show the human these values; once they "
            f"agree, set confirmed = true in {answers_rel} and run make init again"
        )
        return 1
    plan = preflight(repo, values, old)
    try:
        step_project(repo, values)
        step_agents_md(repo, values, old)
        step_readme(repo, values)
        step_pyproject(repo, values)
        step_module(repo, values, old, plan)
        step_ledger(repo, values, old)
        step_roadmap(repo, values, old)
        step_developer(repo, values)
        step_reviewer(repo, values)
        step_judge(repo, values)
        step_approvers(repo, values)
        step_remote(repo, values)
    finally:
        for change in repo.changes:
            print(f"{NAME}: {change}")
    for line in your_terminal(values):
        print(line)
    count = len(repo.changes)
    if count:
        print(f"{NAME}: OK - {count} change{'s' if count != 1 else ''}")
    else:
        print(f"{NAME}: OK - nothing to change")
    return 0


# --- the declared migration (ADR-0046) -----------------------------------------------

Cited = Callable[[str, re.Match[str]], bool]
RenumberAdr = Callable[
    [str, Mapping[str, str], Mapping[str, str], bool, Cited | None], str
]
RenumberIndex = Callable[[str, Mapping[str, str], Mapping[str, str]], str]
Citations = Callable[
    [str, Mapping[str, str], Mapping[str, str]], list[tuple[int, str, re.Match[str]]]
]
MigrateProject = Callable[[str, str, str], str]
# A revision as the human types one: a branch, a tag, FETCH_HEAD, an id, ~ or ^.
REV_RE = re.compile(r"[A-Za-z0-9_][A-Za-z0-9._/@^~{}-]{0,199}")
# A citation written as another's possessive, "ForgeKit's ADR-0036" or "the template's
# ADR-0036", names that owner's ADR, not this copy's.
POSSESSIVE_RE = re.compile(r"([A-Za-z0-9][\w.-]*)(?:'|’)s\s+$")
# Possessives that name this copy itself: "this copy's ADR-0036", "the module's ADR-0036".
OWN_OWNERS = frozenset({"copy", "project", "repo", "repository", "module"})


def citer(repo_name: str) -> Cited:
    """migrate-adrs' first choice for a citation in a moved ADR, which no text settles:
    this copy's own ADR, which moved, unless another's possessive comes just before it.
    A possessive of this copy itself, its repo name or one of OWN_OWNERS, is its own.
    The human checks each, and the gate takes either form (ADR-0046)."""
    own = OWN_OWNERS | {repo_name.lower()}

    def cites_own(line: str, match: re.Match[str]) -> bool:
        owner = POSSESSIVE_RE.search(line[: match.start()])
        return owner is None or owner.group(1).lower() in own

    return cites_own


def gate_renumbering(
    repo: Repo,
) -> tuple[RenumberAdr, RenumberIndex, Citations, MigrateProject]:
    """The readme-sections gate's own renumbered(), renumbered_index(), citations() and
    migrated_project(), loaded from the checkout without bytecode, so what migrate-adrs
    writes is what the gate checks."""
    path = repo.path(GATE)
    spec = importlib.util.spec_from_file_location("prism_readme_sections_check", path)
    if spec is None or spec.loader is None:
        raise Refused(f"cannot load {GATE}")
    module = importlib.util.module_from_spec(spec)
    sys.dont_write_bytecode = True
    sys.modules[spec.name] = module
    try:
        spec.loader.exec_module(module)
        adr, index = module.renumbered, module.renumbered_index
        cited_in, project = module.citations, module.migrated_project
    except Exception as error:  # any failure of the checkout's own gate file
        raise Refused(f"cannot load {GATE}: {error}") from error
    return adr, index, cited_in, project


def utf8(repo: Repo, rel: str) -> str:
    """A file's exact text, newlines as they are, so a rewrite changes only its ids."""
    try:
        return repo.path(rel).read_bytes().decode("utf-8")
    except (OSError, UnicodeDecodeError) as error:
        raise Refused(f"cannot read {rel}: {error}") from error


def blobs_in(repo: Repo, rev: str) -> dict[str, str]:
    """Each bare ADR file name in docs/adr/ at rev -> its blob id."""
    _, out = repo.git("ls-tree", "-z", rev, "--", f"{ADR_DIR}/")
    found = {}
    for entry in out.split("\0"):
        meta, _, path = entry.partition("\t")
        name = path.rpartition("/")[2]
        if meta.split()[1:2] == ["blob"] and BARE_ADR_RE.fullmatch(name):
            found[name] = meta.split()[2]
    return found


def template_versions(repo: Repo, rev: str) -> dict[str, set[str]]:
    """Each bare ADR file name in docs/adr/ -> every blob id it has had in the template's
    history up to rev, its file at rev included. A copy's file equal to any of them is
    the template's as some commit had it, so the copy never edited it, even where it
    merged or was made from an older template commit than rev."""
    versions: dict[str, set[str]] = {
        name: {blob} for name, blob in blobs_in(repo, rev).items()
    }
    _, out = repo.git(
        "log",
        "--format=",
        "--raw",
        "--no-abbrev",
        "--no-renames",
        "--root",
        "-z",
        rev,
        "--",
        f"{ADR_DIR}/",
    )
    fields = out.split("\0")
    for at, meta in enumerate(fields[:-1]):
        parts = meta.lstrip("\n").split()
        if len(parts) != 5 or not parts[0].startswith(":"):
            continue
        name = fields[at + 1].rpartition("/")[2]
        if BARE_ADR_RE.fullmatch(name):
            versions.setdefault(name, set()).update(
                blob for blob in parts[2:4] if blob.strip("0")
            )
    return versions


def template_at(repo: Repo, rev: str, inherited: Sequence[str]) -> tuple[str, str]:
    """(the commit id, the template's repo name) for --template rev, refused unless it
    is this copy's template: its project.toml's repo is one of its own inherited_names
    (it is the template, ADR-0016) and of this copy's (it is this copy's)."""
    if not REV_RE.fullmatch(rev):
        raise Refused(f"--template '{rev}' is not a revision")
    code, out = repo.git(
        "rev-parse",
        "--verify",
        "--quiet",
        "--end-of-options",
        f"{rev}^{{commit}}",
        check=False,
    )
    if code != 0:
        raise Refused(
            f"--template {rev} is no commit here: fetch the template first, as "
            "docs/DOWNSTREAM.md says, and name what you fetched"
        )
    commit = out.strip()
    code, text = repo.git("show", f"{commit}:{PROJECT}", check=False)
    ids = flat_toml(text, f"{rev}:{PROJECT}") if code == 0 else {}
    name = ids.get("repo", "")
    if not name or name not in ids.get("inherited_names", "").split():
        raise Refused(
            f"--template {rev} is not a template: its {PROJECT} names repo '{name}', "
            "which is not one of its own inherited_names"
        )
    if name not in inherited:
        raise Refused(
            f"--template {rev} is the template '{name}', which is not one of this "
            "copy's inherited_names, so it is not this copy's template"
        )
    return commit, name


def migrate_adrs(repo: Repo, first: str, given: str, rev: str) -> int:
    """Move a copy's own bare ADRs into its namespace, once. They are the bare ADR files
    the template at rev does not have: a template ADR, even one numbered from first on
    or sharing a number with one of the copy's, stays where it is (ADR-0046)."""
    ids = flat_toml(repo.read(PROJECT), PROJECT)
    repo_name = ids.get("repo", "")
    if not repo_name or repo_name in ids.get("inherited_names", "").split():
        raise Refused(
            f"repo '{repo_name}' is one of inherited_names, so this is the template, "
            "whose ADRs keep their numbers: only a copy migrates (ADR-0046)"
        )
    if ids.get("adr_migrated"):
        raise Refused(
            f"adr_migrated is set in {PROJECT} already: the migration runs once (ADR-0046)"
        )
    namespace = ids.get("adr_namespace", "") or given or derive_namespace(repo_name)
    if ids.get("adr_namespace") and given and given != ids["adr_namespace"]:
        raise Refused(
            f"adr_namespace is '{ids['adr_namespace']}' in {PROJECT}, not '{given}'"
        )
    if not NAMESPACE_RE.fullmatch(namespace):
        raise Refused(
            f"no usable ADR namespace ('{namespace}'): give --namespace NS, a letter "
            "then 1 to 15 lowercase letters or digits (ADR-0046)"
        )
    for name in ids.get("inherited_names", "").split():
        if names_re([name])(namespace) or pep503(name) == pep503(namespace):
            raise Refused(
                f"the ADR namespace '{namespace}' holds the inherited name '{name}', "
                "which rule 9 would then stop finding: give --namespace NS (ADR-0046)"
            )
    if repo.git("rev-parse", "--verify", "--quiet", "HEAD", check=False)[0] != 0:
        raise Refused("there is no commit yet to migrate from")
    dirty = repo.git("status", "--porcelain", "--untracked-files=all")[1]
    merging = merge_in_progress(repo, rev, dirty)
    if dirty and not merging:
        raise Refused(
            "the worktree has uncommitted changes: commit or stash them first, so "
            "the migration's commit holds the migration alone"
        )
    names = sorted(p.name for p in repo.path(ADR_DIR).glob("*.md"))
    if any(SPACED_ADR_RE.fullmatch(name) for name in names):
        raise Refused(
            f"{ADR_DIR}/ has an ADR in a namespace already: the migration runs once, "
            "before a copy has any (ADR-0046)"
        )
    commit, template = template_at(repo, rev, ids.get("inherited_names", "").split())
    theirs = blobs_in(repo, commit)
    bare = [name for name in names if BARE_ADR_RE.fullmatch(name)]
    own = [name for name in bare if name not in theirs]
    if not own:
        raise Refused(
            f"every bare ADR in {ADR_DIR}/ is a file of the template at {rev}, so this "
            "copy has none of its own to move"
        )
    if own[0][:4] != first:
        raise Refused(
            f"the first ADR the template at {rev} does not have is {own[0]}, not "
            f"ADR-{first}: give --first {own[0][:4]}, or --template the commit this "
            "copy was made from or has merged"
        )
    if len({name[:4] for name in own}) != len(own):
        raise Refused(
            f"{ADR_DIR}/ has two files of this copy's own for one ADR number, so which "
            "one moves to which new number is not clear"
        )
    mapping = {name[:4]: f"{namespace}-{i:04d}" for i, name in enumerate(own, 1)}
    moves = {name: f"{mapping[name[:4]]}{name[4:]}" for name in own}
    adr, index, cited_in, migrated_project = gate_renumbering(repo)
    cites_own = citer(repo_name)
    texts = {f"{ADR_DIR}/{name}": utf8(repo, f"{ADR_DIR}/{name}") for name in bare}
    after = {
        rel: adr(text, mapping, moves, rel.rpartition("/")[2] in moves, cites_own)
        for rel, text in texts.items()
    }
    # Every read and every refusal comes before the first write, so a refusal or an
    # unreadable file leaves the tree as it was, never half-migrated.
    index_before = utf8(repo, ADR_INDEX)
    index_after = index(index_before, mapping, moves)
    pairs = " ".join(f"{old}:{new}" for old, new in mapping.items())
    project_after = migrated_project(utf8(repo, PROJECT), namespace, pairs)
    # Each citation in a moved ADR, and what it was taken to name, for the human.
    notes = []
    for name in own:
        for number, line, match in cited_in(texts[f"{ADR_DIR}/{name}"], mapping, moves):
            where = f"{ADR_DIR}/{moves[name]}:{number}"
            old = match.group(0)
            if cites_own(line, match):
                notes.append(f"renumbered {old} on {where}, as this copy's own")
            else:
                notes.append(
                    f"kept {old} on {where}, as another's: {line.strip()[:80]}"
                )
    # A template ADR the copy never edited names only the template's ADRs: one the
    # migration would rewrite would end up naming this copy's instead. Never edited
    # means equal to the file as any template commit up to rev had it, since the copy
    # may have been made from, or merged, an older one than rev. In a merge, the
    # merged index holds the files, the template's carried in among them.
    mine = staged_blobs(repo) if merging else blobs_in(repo, "HEAD")
    versions = template_versions(repo, commit)
    for name in sorted(set(versions) & set(bare)):
        rel = f"{ADR_DIR}/{name}"
        if mine.get(name) in versions[name] and after[rel] != texts[rel]:
            raise Refused(
                f"{rel} is the template's, byte for byte as a commit of the template up "
                f"to {rev} has it, and it names a number this migration moves, which "
                "there is the template's ADR, not this copy's: the migration would "
                "rewrite it, so it refuses (ADR-0046)"
            )
    # The index is left as HEAD, or the merge in progress, has it, so the gate judges
    # the worktree as one migration, and the human's git add -A stages it whole. New
    # files are written first and old ones removed last; a symlinked target is refused
    # before any write.
    for rel in [
        *texts,
        *(f"{ADR_DIR}/{moves[name]}" for name in own),
        ADR_INDEX,
        PROJECT,
    ]:
        repo.safe_target(rel)
    for name in bare:
        rel = f"{ADR_DIR}/{name}"
        if name in own:
            repo.write(f"{ADR_DIR}/{moves[name]}", after[rel])
        elif after[rel] != texts[rel]:
            repo.write(rel, after[rel])
    if index_after != index_before:
        repo.write(ADR_INDEX, index_after)
    repo.write(PROJECT, project_after)
    for name in own:
        rel = f"{ADR_DIR}/{name}"
        repo.safe_target(rel).unlink()
        repo.changes.append(f"moved {rel} -> {ADR_DIR}/{moves[name]}")
    kept = sorted(name for name in bare if name in theirs and name[:4] >= first)
    for change in repo.changes:
        print(f"{NAME}: {change}")
    if kept:
        print(
            f"{NAME}: kept {len(kept)} template ADR(s) numbered from {first} on, as "
            f"{template} has them at {rev}: {' '.join(kept)}"
        )
    for note in notes:
        print(f"{NAME}: citation: {note}")
    if notes:
        print(
            f"{NAME}: check each citation above: it may name this copy's moved ADR, the "
            "template's of that number, or another project's, and no text says which. "
            "Set any taken wrongly to the other form, ADR-<old> or ADR-<new>, before you "
            "commit; the gate takes either there, and nothing else (ADR-0046)"
        )
    finish = (
        "Complete the merge with them: git add -A, make verify, git commit"
        if merging
        else "Commit these changes alone: git add -A, make verify, git commit"
    )
    print(
        f"{NAME}: OK - {len(own)} ADR(s) moved into the namespace {namespace} "
        f"({pairs}). {finish}. "
        "A file outside docs/adr/ that names a moved ADR by its old number is not "
        "changed; update it in a later commit (docs/DOWNSTREAM.md)"
    )
    return 0


def merge_in_progress(repo: Repo, rev: str, dirty: str) -> bool:
    """Whether the migration runs in a merge in progress (ADR-0047): a copy made the old
    way migrates in the merge that brings the template's new gate. Then the template must
    be named --template MERGE_HEAD, which holds one commit, no index entry may be
    unmerged, and the worktree must be the index, so the migration's changes are all
    that is unstaged. Raises Refused for a merge the migration may not run in."""
    _, where = repo.git("rev-parse", "--git-path", "MERGE_HEAD")
    path = repo.root / where.strip()
    if not os.path.lexists(path):
        if rev == "MERGE_HEAD":
            raise Refused(
                "--template MERGE_HEAD names the template's commit being merged, and "
                "no merge is in progress"
            )
        return False
    if rev != "MERGE_HEAD":
        raise Refused(
            "a merge is in progress: run the migration in it with --template "
            "MERGE_HEAD, the template's commit being merged (docs/DOWNSTREAM.md)"
        )
    try:
        heads = path.read_text(encoding="ascii").split()
    except (OSError, UnicodeDecodeError) as error:
        raise Refused(f"cannot read MERGE_HEAD: {error}") from error
    if len(heads) != 1:
        raise Refused(
            f"MERGE_HEAD holds {len(heads)} commits: the migration runs in a merge of "
            "the template alone"
        )
    if repo.git("ls-files", "-u")[1].strip():
        raise Refused(
            "the merge has unmerged entries: resolve and stage every conflict first, "
            "so the migration reads the merged tree"
        )
    if any(line[1:2] != " " for line in dirty.splitlines() if line):
        raise Refused(
            "the worktree differs from the index: git add the merge's resolution "
            "first, so the migration's changes are all that is unstaged"
        )
    return True


def staged_blobs(repo: Repo) -> dict[str, str]:
    """Each bare ADR file name in docs/adr/ in the index -> its staged blob id."""
    _, out = repo.git("ls-files", "-s", "-z", "--", f"{ADR_DIR}/")
    found = {}
    for entry in out.split("\0"):
        meta, _, path = entry.partition("\t")
        fields = meta.split()
        parent, _, name = path.rpartition("/")
        if (
            len(fields) == 3
            and fields[2] == "0"
            and parent == ADR_DIR
            and BARE_ADR_RE.fullmatch(name)
        ):
            found[name] = fields[1]
    return found


MIGRATE_USAGE = (
    "usage: init-repo.py migrate-adrs ROOT --template REV --first NNNN [--namespace NS]"
)


def migrate_main(argv: Sequence[str]) -> int:
    args = list(argv[1:])
    flags: dict[str, str] = {}
    while len(args) >= 2 and args[0] in ("--template", "--first", "--namespace"):
        flag, value = args[0], args[1]
        if flag in flags:
            break
        flags[flag] = value
        del args[:2]
    first = flags.get("--first", "")
    if (
        not argv
        or args
        or not re.fullmatch(r"[0-9]{4}", first)
        or first == "0000"
        or "--template" not in flags
    ):
        print(f"{NAME}: {MIGRATE_USAGE}", file=sys.stderr)
        return 2
    root = Path(argv[0]).resolve()
    if not (root / ".git").exists() or not (root / PROJECT).is_file():
        print(f"{NAME}: FAIL - {root} is not the root of a PRISM checkout")
        return 1
    # Not main()'s words: guard-l of the self-test sabotages those, found exactly once.
    checkout: Repo | None = None
    try:
        checkout = Repo(root, os.environ.get("HOME", ""))
        return migrate_adrs(
            checkout, first, flags.get("--namespace", ""), flags["--template"]
        )
    except Refused as reason:
        wrote = checkout is not None and bool(checkout.changes)
        more = "Some was written" if wrote else "Nothing was written"
        print(f"{NAME}: FAIL - {reason}. {more}")
        return 1


def main(argv: Sequence[str]) -> int:
    if argv[:1] == ["migrate-adrs"]:
        return migrate_main(argv[1:])
    if len(argv) != 3:
        print(f"{NAME}: usage: init-repo.py ROOT ANSWERS HOME", file=sys.stderr)
        return 2
    root = Path(argv[0]).resolve()
    if not (root / ".git").exists() or not (root / PROJECT).is_file():
        print(f"{NAME}: FAIL - {root} is not the root of a PRISM checkout")
        return 1
    repo = None
    try:
        repo = Repo(root, argv[2])
        return run(repo, argv[1])
    except Refused as reason:
        more = (
            "Nothing more was written"
            if repo and repo.changes
            else "Nothing was written"
        )
        print(
            f"{NAME}: FAIL - {reason}. {more}; each step is idempotent, so fix it and run make init again"
        )
        return 1


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
