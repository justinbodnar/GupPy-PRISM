"""Pre-push leak check for commits and annotated tags leaving the machine (ADR-0061).

Standard library only; run under system `python3 -I -B` inside `env -i` from
`make push-check` (invoked by `.githooks/pre-push` or by hand) and from
`make doctor` via `--status`.

Never prints a private term, a matched line, a secret, an email, or a file path
that contains any private term (ADR-0009 section 5).
"""

from __future__ import annotations

import errno
import json
import os
import re
import shutil
import stat
import subprocess
import sys
import unicodedata
from collections.abc import Mapping, Sequence
from dataclasses import dataclass
from pathlib import Path

LIST_REL = Path(".config") / "prism" / "private-terms"
LIST_DISPLAY = "~/.config/prism/private-terms"
MIN_TERM_LEN = 4
GITLEAKS_FOUND = 3
LOCAL_REMOTE = "prism-local"

STATUS_OK = "OK"
STATUS_MISSING = "MISSING"
STATUS_WRONG_VALUE = "WRONG VALUE"

FIX_CREATE_LIST = (
    "install -m 600 /dev/null ~/.config/prism/private-terms # then edit it by hand"
)
FIX_CHMOD_LIST = "chmod 600 ~/.config/prism/private-terms"
FIX_REPLACE_LIST = (
    "rm ~/.config/prism/private-terms && "
    "install -m 600 /dev/null ~/.config/prism/private-terms # then edit it by hand"
)

LOG_ERR_RE = re.compile(r"(^|[^A-Za-z])(ERR|FTL)([^A-Za-z]|$)")
HUNK_RE = re.compile(rb"^@@ -\d+(?:,\d+)? \+(\d+)(?:,\d+)? @@")
HEX_OID_RE = re.compile(r"^[0-9a-fA-F]{40,64}$")
GITLEAKS_FINDING_RE = re.compile(
    r"^(  finding: \S+  )(.+):(\d+)"
    r"((?:  commit [0-9a-fA-F]{12})?  secret (?:redacted|NOT REDACTED))$"
)
VER_FAIL_RE = re.compile(r"^(push-check: FAIL - )(.+)( reports version .*)$")
ATTR_FAIL_RE = re.compile(r"^(push-check: FAIL - )(.+)( is not empty; .*)$")

USAGE = (
    "usage: push-check.py <HOME> --status | "
    "push-check.py --filter-history <HOME> <RC> | "
    "push-check.py <HOME> <GITLEAKS_VERSION> <GITLEAKS_CONFIG>"
)


@dataclass(frozen=True)
class Term:
    """One normalized private term; label never reveals the needle."""

    label: str
    needle: str


@dataclass(frozen=True)
class StatusProblem:
    """One doctor-compatible failure line for the private-terms file."""

    status: str
    text: str
    fix: str


@dataclass(frozen=True)
class MessageItem:
    """One commit message, tagger line, or tag message to scan with gitleaks stdin."""

    kind: str
    short_oid: str
    field: str
    payload: bytes


class CheckError(Exception):
    """Fail-closed error with an optional fix line."""

    def __init__(self, message: str, fix: str = "") -> None:
        super().__init__(message)
        self.fix = fix


def format_doctor_line(status: str, text: str, fix: str = "") -> str:
    tail = f" - fix: {fix}" if fix else ""
    return f"{status:<14} {text}{tail}"


def normalize(text: str) -> str:
    return unicodedata.normalize("NFKC", text).casefold()


def is_zero_oid(oid: str) -> bool:
    return bool(oid) and all(ch == "0" for ch in oid)


def load_private_terms(home_dir: str) -> tuple[list[Term], StatusProblem | None]:
    """Open and validate <HOME>/.config/prism/private-terms without following symlinks."""
    if not home_dir:
        return [], StatusProblem(
            STATUS_MISSING, f"push guard: {LIST_DISPLAY}", FIX_CREATE_LIST
        )
    path = Path(home_dir) / LIST_REL
    flags = os.O_RDONLY | getattr(os, "O_NOFOLLOW", 0) | getattr(os, "O_NONBLOCK", 0)
    try:
        fd = os.open(path, flags)
    except (FileNotFoundError, NotADirectoryError):
        return [], StatusProblem(
            STATUS_MISSING, f"push guard: {LIST_DISPLAY}", FIX_CREATE_LIST
        )
    except OSError as exc:
        if exc.errno == errno.ELOOP:
            return [], StatusProblem(
                STATUS_WRONG_VALUE,
                f"push guard: {LIST_DISPLAY} is a symlink (must be a regular 0600 file)",
                FIX_REPLACE_LIST,
            )
        if exc.errno == errno.EISDIR:
            return [], StatusProblem(
                STATUS_WRONG_VALUE,
                f"push guard: {LIST_DISPLAY} is a directory (must be a regular 0600 file)",
                FIX_CREATE_LIST,
            )
        if exc.errno == errno.EACCES:
            return [], StatusProblem(
                STATUS_WRONG_VALUE,
                f"push guard: {LIST_DISPLAY} is not readable by your user",
                FIX_CHMOD_LIST,
            )
        detail = exc.strerror or str(exc.errno)
        return [], StatusProblem(
            STATUS_WRONG_VALUE,
            f"push guard: {LIST_DISPLAY} cannot be opened ({detail})",
            FIX_CREATE_LIST,
        )

    raw = b""
    handed_off = False
    try:
        info = os.fstat(fd)
        if not stat.S_ISREG(info.st_mode):
            return [], StatusProblem(
                STATUS_WRONG_VALUE,
                f"push guard: {LIST_DISPLAY} is not a regular file",
                FIX_REPLACE_LIST,
            )
        if info.st_uid != os.getuid():
            return [], StatusProblem(
                STATUS_WRONG_VALUE,
                f"push guard: {LIST_DISPLAY} is not owned by your user",
                FIX_REPLACE_LIST,
            )
        mode = stat.S_IMODE(info.st_mode)
        if mode != 0o600:
            return [], StatusProblem(
                STATUS_WRONG_VALUE,
                f"push guard: {LIST_DISPLAY} has mode {mode:04o} (must be 0600)",
                FIX_CHMOD_LIST,
            )
        handed_off = True
        with os.fdopen(fd, "rb") as handle:
            raw = handle.read()
    except OSError as exc:
        detail = exc.strerror or str(exc.errno)
        return [], StatusProblem(
            STATUS_WRONG_VALUE,
            f"push guard: {LIST_DISPLAY} could not be read ({detail})",
            FIX_CREATE_LIST,
        )
    finally:
        if not handed_off:
            os.close(fd)

    try:
        # utf-8-sig drops a leading byte-order mark, which would otherwise
        # stick to the first term so that it never matched.
        content = raw.decode("utf-8-sig")
    except UnicodeDecodeError:
        return [], StatusProblem(
            STATUS_WRONG_VALUE,
            f"push guard: {LIST_DISPLAY} is not valid UTF-8",
            "edit ~/.config/prism/private-terms as UTF-8 text",
        )

    terms: list[Term] = []
    for line_no, raw_line in enumerate(content.splitlines(), start=1):
        stripped = raw_line.strip()
        if not stripped or stripped.startswith("#"):
            continue
        norm = normalize(stripped)
        if len(norm) < MIN_TERM_LEN:
            return [], StatusProblem(
                STATUS_WRONG_VALUE,
                f"push guard: {LIST_DISPLAY} line {line_no} has a term shorter than "
                f"{MIN_TERM_LEN} characters",
                "edit ~/.config/prism/private-terms so every term is at least 4 characters",
            )
        terms.append(Term(f"term {len(terms) + 1}", norm))
    return terms, None


def home_candidates(home_dir: str) -> list[str]:
    """Return normalized home directory path candidates, longest first."""
    if not home_dir:
        return []
    candidates: list[str] = []
    for cand in (home_dir.rstrip("/"), os.path.realpath(home_dir).rstrip("/")):
        if len(normalize(cand)) >= MIN_TERM_LEN and cand not in candidates:
            candidates.append(cand)
    candidates.sort(key=len, reverse=True)
    return candidates


def redact_home_path(text: str, home_dir: str) -> str:
    """Replace any occurrence of the home directory path with `~`."""
    out = text
    for cand in home_candidates(home_dir):
        out = re.sub(re.escape(cand), "~", out, flags=re.IGNORECASE)
    return out


def derived_terms(home_dir: str) -> list[Term]:
    """Return the sole derived term: the home directory path (ADR-0061)."""
    seen: set[str] = set()
    out: list[Term] = []
    for cand in home_candidates(home_dir):
        norm = normalize(cand)
        if norm not in seen:
            seen.add(norm)
            out.append(Term("derived: home directory", norm))
    return out


def base_git_env() -> dict[str, str]:
    return {
        "PATH": os.environ.get("PATH", "/usr/bin:/bin"),
        "HOME": os.devnull,
        "LANG": "C.UTF-8",
        "LC_ALL": "C.UTF-8",
        "GIT_CONFIG_GLOBAL": os.devnull,
        "GIT_CONFIG_NOSYSTEM": "1",
        "GIT_NO_REPLACE_OBJECTS": "1",
        "GIT_OPTIONAL_LOCKS": "0",
        "GIT_TERMINAL_PROMPT": "0",
    }


def run_git(
    git_bin: str, args: Sequence[str], env: Mapping[str, str]
) -> subprocess.CompletedProcess[bytes]:
    return subprocess.run(
        [git_bin, "--no-replace-objects", *args],
        stdin=subprocess.DEVNULL,
        capture_output=True,
        env=dict(env),
        check=False,
    )


def build_scan_git_env(git_bin: str) -> dict[str, str]:
    env = base_git_env()
    empty = run_git(git_bin, ["hash-object", "-t", "tree", os.devnull], env)
    if empty.returncode != 0:
        raise CheckError("cannot compute empty git tree for GIT_ATTR_SOURCE")
    empty_tree = empty.stdout.decode("ascii", "replace").strip()
    if not HEX_OID_RE.match(empty_tree):
        raise CheckError("git hash-object returned an unexpected empty tree id")
    overrides = (
        ("color.ui", "never"),
        ("color.diff", "never"),
        ("core.attributesFile", os.devnull),
        ("core.quotePath", "false"),
        ("core.useReplaceRefs", "false"),
        ("log.diffMerges", "separate"),
        ("log.showRoot", "true"),
        ("log.showSignature", "false"),
        ("log.mailmap", "false"),
        ("log.follow", "false"),
        ("diff.suppressBlankEmpty", "false"),
        ("diff.noprefix", "false"),
        ("diff.mnemonicPrefix", "false"),
        ("diff.renames", "false"),
        ("diff.relative", "false"),
        ("diff.ignoreSubmodules", "none"),
        ("i18n.logOutputEncoding", "utf-8"),
    )
    env["GIT_CONFIG_COUNT"] = str(len(overrides))
    for idx, (key, value) in enumerate(overrides):
        env[f"GIT_CONFIG_KEY_{idx}"] = key
        env[f"GIT_CONFIG_VALUE_{idx}"] = value
    env["GIT_ATTR_SOURCE"] = empty_tree
    return env


def run_status(home_dir: str) -> int:
    git_bin = shutil.which("git")
    if git_bin is None:
        print(
            format_doctor_line(
                STATUS_OK, "push guard not needed - no remote to push to"
            )
        )
        return 0
    env = base_git_env()
    inside = run_git(git_bin, ["rev-parse", "--is-inside-work-tree"], env)
    if inside.returncode != 0 or inside.stdout.strip() != b"true":
        print(
            format_doctor_line(
                STATUS_OK, "push guard not needed - no remote to push to"
            )
        )
        return 0
    remotes_proc = run_git(git_bin, ["remote"], env)
    if remotes_proc.returncode != 0:
        print(
            format_doctor_line(
                STATUS_WRONG_VALUE,
                "push guard: git remote failed",
                "check the git repository configuration",
            )
        )
        return 1
    external = [
        name.strip()
        for name in remotes_proc.stdout.decode("utf-8", "replace").splitlines()
        if name.strip() and name.strip() != LOCAL_REMOTE
    ]
    if not external:
        print(
            format_doctor_line(
                STATUS_OK, "push guard not needed - no remote to push to"
            )
        )
        return 0
    terms, problem = load_private_terms(home_dir)
    if problem is not None:
        print(format_doctor_line(problem.status, problem.text, problem.fix))
        return 1
    if not terms:
        print(
            format_doctor_line(
                STATUS_OK,
                f"push guard: {LIST_DISPLAY} (0 listed; only derived: home directory)",
            )
        )
    else:
        print(
            format_doctor_line(
                STATUS_OK,
                f"push guard: {LIST_DISPLAY} ({len(terms)} listed, plus derived: home directory)",
            )
        )
    return 0


def find_gitleaks(home_dir: str, expected_version: str, config_path: str) -> str:
    candidate = Path(home_dir) / ".local" / "bin" / "gitleaks" if home_dir else None
    gl: str | None = None
    if candidate is not None and candidate.is_file() and os.access(candidate, os.X_OK):
        gl = str(candidate)
    else:
        gl = shutil.which("gitleaks")
    if gl is None:
        raise CheckError(
            "gitleaks not found in ~/.local/bin or on PATH",
            f"install the pinned, sha256-verified {expected_version} into ~/.local/bin "
            "(commands: docs/adr/0009-gitleaks-secret-scanning-gate.md)",
        )
    gl_env = {
        "PATH": os.environ.get("PATH", "/usr/bin:/bin"),
        "HOME": os.devnull,
        "TMPDIR": os.devnull,
        "LANG": "C.UTF-8",
        "LC_ALL": "C.UTF-8",
    }
    try:
        ver_proc = subprocess.run(
            [gl, "version"],
            stdin=subprocess.DEVNULL,
            capture_output=True,
            env=gl_env,
            check=False,
        )
    except OSError as exc:
        gl_display = redact_home_path(gl, home_dir)
        raise CheckError(
            f"cannot run {gl_display}: {exc.strerror or exc.errno}",
            f"install the pinned {expected_version} into ~/.local/bin",
        ) from exc
    ver = ver_proc.stdout.decode("utf-8", "replace").strip()
    if ver_proc.returncode != 0 or ver != expected_version:
        gl_display = redact_home_path(gl, home_dir)
        raise CheckError(
            f"{gl_display} reports version {ver!r}; the pinned version is {expected_version}",
            f"install the pinned {expected_version} into ~/.local/bin",
        )
    if not Path(config_path).is_file():
        raise CheckError(
            f"{config_path} not found",
            f"git restore {config_path}",
        )
    if os.path.lexists(".gitleaksignore"):
        raise CheckError(
            ".gitleaksignore exists; gitleaks always loads it and silences findings (ADR-0009)",
            "rm .gitleaksignore",
        )
    return gl


def run_gitleaks_stdin(
    gl: str, config_path: str, payload: bytes
) -> list[tuple[str, bool]]:
    """Run gitleaks stdin on payload. Returns list of (rule_id, is_redacted)."""
    if not payload.strip():
        return []
    gl_env = {
        "PATH": os.environ.get("PATH", "/usr/bin:/bin"),
        "HOME": os.devnull,
        "TMPDIR": os.devnull,
        "LANG": "C.UTF-8",
        "LC_ALL": "C.UTF-8",
    }
    try:
        proc = subprocess.run(
            [
                gl,
                "stdin",
                "--config",
                config_path,
                "--no-banner",
                "--no-color",
                "--redact",
                "--ignore-gitleaks-allow",
                "--max-decode-depth",
                "5",
                "--log-level",
                "warn",
                "--exit-code",
                str(GITLEAKS_FOUND),
                "--report-format",
                "json",
                "--report-path",
                "-",
            ],
            input=payload,
            capture_output=True,
            env=gl_env,
            check=False,
        )
    except OSError as exc:
        raise CheckError(
            f"failed to run gitleaks stdin: {exc.strerror or exc.errno}"
        ) from exc

    stderr_text = proc.stderr.decode("utf-8", "replace")
    stdout_text = proc.stdout.decode("utf-8", "replace").strip()

    if proc.returncode == 0:
        if LOG_ERR_RE.search(stderr_text):
            raise CheckError(
                "gitleaks stdin logged an error while exiting 0; the scan cannot be trusted"
            )
        if stdout_text:
            try:
                parsed_empty = json.loads(stdout_text)
            except json.JSONDecodeError as exc:
                raise CheckError(
                    "gitleaks stdin returned non-JSON output on exit 0; the scan cannot be trusted"
                ) from exc
            if not isinstance(parsed_empty, list) or parsed_empty:
                raise CheckError(
                    "gitleaks stdin reported unexpected JSON on exit 0; the scan cannot be trusted"
                )
        return []

    if proc.returncode == GITLEAKS_FOUND:
        try:
            parsed = json.loads(stdout_text)
        except json.JSONDecodeError:
            return [("unknown-rule", True)]
        if not isinstance(parsed, list) or not parsed:
            return [("unknown-rule", True)]
        findings: list[tuple[str, bool]] = []
        for entry in parsed:
            if isinstance(entry, dict):
                rule_raw = entry.get("RuleID")
                rule = str(rule_raw) if rule_raw else "unknown-rule"
                redacted = entry.get("Secret") == "REDACTED"
                findings.append((rule, redacted))
            else:
                findings.append(("unknown-rule", True))
        return findings

    raise CheckError(
        f"gitleaks stdin exited {proc.returncode} and did not finish the scan"
    )


def unquote_git_path(raw: bytes) -> str:
    """Decode a git diff path, handling C-quoted paths when present."""
    if len(raw) >= 2 and raw.startswith(b'"') and raw.endswith(b'"'):
        inner = raw[1:-1]
        out = bytearray()
        i = 0
        n = len(inner)
        escapes = {
            ord("a"): 7,
            ord("b"): 8,
            ord("f"): 12,
            ord("n"): 10,
            ord("r"): 13,
            ord("t"): 9,
            ord("v"): 11,
            ord("\\"): 92,
            ord('"'): 34,
        }
        while i < n:
            ch = inner[i]
            if ch == 92 and i + 1 < n:
                nxt = inner[i + 1]
                if nxt in escapes:
                    out.append(escapes[nxt])
                    i += 2
                    continue
                if i + 3 < n and all(48 <= inner[j] <= 55 for j in range(i + 1, i + 4)):
                    out.append(int(inner[i + 1 : i + 4], 8))
                    i += 4
                    continue
            out.append(ch)
            i += 1
        return out.decode("utf-8", "replace")
    return raw.decode("utf-8", "replace")


def parse_plus_path(line: bytes) -> str | None:
    """Extract the destination path from a unified diff `+++ ` header line."""
    rest = line[4:]
    if rest == b"/dev/null":
        return None
    if rest.startswith(b"b/"):
        return rest[2:].decode("utf-8", "replace")
    if rest.startswith(b'"b/') and rest.endswith(b'"'):
        decoded = unquote_git_path(rest)
        return decoded[2:] if decoded.startswith("b/") else decoded
    return unquote_git_path(rest)


def matching_terms(text: str, terms: Sequence[Term]) -> list[Term]:
    if not text or not terms:
        return []
    folded = normalize(text)
    return [term for term in terms if term.needle in folded]


def path_matches_any(path: str, terms: Sequence[Term]) -> bool:
    if not path or not terms:
        return False
    folded = normalize(path)
    return any(term.needle in folded for term in terms)


def commit_exists(git_bin: str, oid: str, env: Mapping[str, str]) -> bool:
    proc = run_git(git_bin, ["cat-file", "-e", f"{oid}^{{commit}}"], env)
    return proc.returncode == 0


def collect_commits(
    git_bin: str,
    local_commit: str,
    remote_oid: str,
    remote_name: str,
    configured_remotes: set[str],
    env: Mapping[str, str],
) -> list[str]:
    argv = ["rev-list", local_commit]
    excludes: list[str] = []
    if (
        remote_oid
        and not is_zero_oid(remote_oid)
        and commit_exists(git_bin, remote_oid, env)
    ):
        excludes.append(remote_oid)
    if remote_name and remote_name in configured_remotes:
        excludes.append(f"--remotes={remote_name}")
    if excludes:
        argv.append("--not")
        argv.extend(excludes)
    proc = run_git(git_bin, argv, env)
    if proc.returncode != 0:
        raise CheckError(f"git rev-list failed for {local_commit[:12]}")
    return [
        line.strip()
        for line in proc.stdout.decode("ascii", "replace").splitlines()
        if line.strip()
    ]


MAX_TAG_CHAIN = 64


def tag_chain(
    git_bin: str, tag_oid: str, env: Mapping[str, str]
) -> tuple[list[str], str, str]:
    """Follow an annotated tag through every tag it points at.

    Returns (tag_oids, target_oid, target_type): each tag in the chain is
    pushed, so each one's tagger and message must be scanned, not only the
    outermost one's.
    """
    chain: list[str] = []
    oid = tag_oid
    while True:
        if oid in chain or len(chain) >= MAX_TAG_CHAIN:
            raise CheckError(f"annotated tag chain at {tag_oid[:12]} is too long")
        chain.append(oid)
        proc = run_git(git_bin, ["cat-file", "tag", oid], env)
        if proc.returncode != 0:
            raise CheckError(f"git cat-file tag failed for {oid[:12]}")
        target = kind = ""
        for raw_hdr in proc.stdout.partition(b"\n\n")[0].splitlines():
            if raw_hdr.startswith(b"object "):
                target = raw_hdr[len(b"object ") :].decode("ascii", "replace").strip()
            elif raw_hdr.startswith(b"type "):
                kind = raw_hdr[len(b"type ") :].decode("ascii", "replace").strip()
        if not HEX_OID_RE.match(target) or not kind:
            raise CheckError(f"annotated tag {oid[:12]} has no object or type")
        if kind != "tag":
            return chain, target, kind
        oid = target


def collect_push_targets(
    git_bin: str,
    remote_name: str,
    env: Mapping[str, str],
) -> tuple[list[str], list[str]]:
    """Return deduplicated (commits, annotated_tags) in the push range."""
    remotes_proc = run_git(git_bin, ["remote"], env)
    if remotes_proc.returncode != 0:
        raise CheckError("git remote failed")
    configured_remotes = {
        line.strip()
        for line in remotes_proc.stdout.decode("utf-8", "replace").splitlines()
        if line.strip()
    }

    commits: list[str] = []
    seen_commits: set[str] = set()
    tags: list[str] = []
    seen_tags: set[str] = set()

    if remote_name:
        raw_stdin = sys.stdin.read()
        for line_no, raw_line in enumerate(raw_stdin.splitlines(), start=1):
            stripped = raw_line.strip()
            if not stripped:
                continue
            parts = stripped.split()
            if len(parts) != 4:
                raise CheckError(
                    f"malformed pre-push stdin line {line_no}; expected 4 fields"
                )
            _, local_oid, _, remote_oid = parts
            if is_zero_oid(local_oid):
                continue
            if not HEX_OID_RE.match(local_oid):
                raise CheckError(
                    f"invalid local object id on pre-push stdin line {line_no}"
                )
            obj_type_proc = run_git(git_bin, ["cat-file", "-t", local_oid], env)
            if obj_type_proc.returncode != 0:
                raise CheckError(f"cannot inspect pushed object {local_oid[:12]}")
            obj_type = obj_type_proc.stdout.decode("ascii", "replace").strip()
            commit_oid: str | None = None
            if obj_type == "tag":
                chain, target, target_type = tag_chain(git_bin, local_oid, env)
                if local_oid != remote_oid:
                    for tag_oid in chain:
                        if tag_oid not in seen_tags:
                            seen_tags.add(tag_oid)
                            tags.append(tag_oid)
                if target_type != "commit":
                    # A tree or blob has no commit range: its content would
                    # leave unscanned, so refuse it (fail closed).
                    raise CheckError(
                        f"pushed tag {local_oid[:12]} points at a {target_type}, "
                        "which push-check cannot scan",
                        "push tags that point at commits",
                    )
                commit_oid = target
            elif obj_type == "commit":
                commit_oid = local_oid
            else:
                raise CheckError(
                    f"pushed ref points at a {obj_type} ({local_oid[:12]}), "
                    "which push-check cannot scan",
                    "push only commits, and tags that point at commits",
                )
            if commit_oid:
                for sha in collect_commits(
                    git_bin,
                    commit_oid,
                    remote_oid,
                    remote_name,
                    configured_remotes,
                    env,
                ):
                    if sha not in seen_commits:
                        seen_commits.add(sha)
                        commits.append(sha)
        return commits, tags

    # Manual `make push-check`: check HEAD against its configured upstream.
    head_proc = run_git(git_bin, ["rev-parse", "--verify", "HEAD"], env)
    if head_proc.returncode != 0:
        raise CheckError("cannot resolve HEAD")
    head_oid = head_proc.stdout.decode("ascii", "replace").strip()

    up_oid_proc = run_git(git_bin, ["rev-parse", "--verify", "@{upstream}"], env)
    if up_oid_proc.returncode != 0:
        raise CheckError(
            "current branch has no upstream configured (nothing was pushed)",
            "set an upstream with `git branch --set-upstream-to=<remote>/<branch>`, or run `git push`",
        )
    upstream_oid = up_oid_proc.stdout.decode("ascii", "replace").strip()

    branch_proc = run_git(git_bin, ["symbolic-ref", "--short", "HEAD"], env)
    inferred_remote = ""
    if branch_proc.returncode == 0:
        branch_name = branch_proc.stdout.decode("utf-8", "replace").strip()
        rem_proc = run_git(
            git_bin, ["config", "--get", f"branch.{branch_name}.remote"], env
        )
        if rem_proc.returncode == 0:
            inferred_remote = rem_proc.stdout.decode("utf-8", "replace").strip()

    for sha in collect_commits(
        git_bin, head_oid, upstream_oid, inferred_remote, configured_remotes, env
    ):
        if sha not in seen_commits:
            seen_commits.add(sha)
            commits.append(sha)
    return commits, tags


def scan_commit(
    git_bin: str,
    sha: str,
    terms: Sequence[Term],
    env: Mapping[str, str],
    findings: list[str],
    seen_findings: set[str],
    messages: list[MessageItem],
) -> None:
    short = sha[:12]

    def record(line: str) -> None:
        if line not in seen_findings:
            seen_findings.add(line)
            findings.append(line)

    meta = run_git(
        git_bin,
        [
            "show",
            "-s",
            "--no-notes",
            "--no-mailmap",
            "--no-show-signature",
            "--encoding=utf-8",
            "--format=%an%x00%ae%x00%cn%x00%ce%x00%B",
            sha,
        ],
        env,
    )
    if meta.returncode != 0:
        raise CheckError(f"git show failed for commit {short}")
    raw_fields = meta.stdout.split(b"\x00", 4)
    if len(raw_fields) != 5:
        raise CheckError(f"unexpected metadata format for commit {short}")
    field_specs = (
        ("author name", raw_fields[0]),
        ("author email", raw_fields[1]),
        ("committer name", raw_fields[2]),
        ("committer email", raw_fields[3]),
        ("commit message", raw_fields[4]),
    )
    for field_name, raw_val in field_specs:
        text = raw_val.decode("utf-8", "replace")
        for term in matching_terms(text, terms):
            record(f"  finding: {term.label}  {field_name}  commit {short}")

    if raw_fields[4].strip():
        messages.append(MessageItem("commit", short, "commit message", raw_fields[4]))

    # A merged signed tag travels in the commit's mergetag header, with its own
    # tagger and message, which the format above does not print.
    raw_commit = run_git(git_bin, ["cat-file", "commit", sha], env)
    if raw_commit.returncode != 0:
        raise CheckError(f"git cat-file commit failed for {short}")
    mergetags: list[bytes] = []
    in_mergetag = False
    for raw_hdr in raw_commit.stdout.partition(b"\n\n")[0].split(b"\n"):
        if raw_hdr.startswith(b" "):
            if in_mergetag:
                mergetags[-1] += b"\n" + raw_hdr[1:]
            continue
        in_mergetag = raw_hdr.startswith(b"mergetag ")
        if in_mergetag:
            mergetags.append(raw_hdr[len(b"mergetag ") :])
    for payload in mergetags:
        for term in matching_terms(payload.decode("utf-8", "replace"), terms):
            record(f"  finding: {term.label}  mergetag  commit {short}")
        messages.append(MessageItem("commit", short, "mergetag", payload))

    # File names added or modified in this commit (excluding deletions).
    names_proc = run_git(
        git_bin,
        [
            "diff-tree",
            "--no-commit-id",
            "--name-only",
            "--diff-filter=d",
            "--no-renames",
            "--no-relative",
            "-r",
            "-m",
            "--diff-merges=separate",
            "--root",
            "-z",
            sha,
        ],
        env,
    )
    if names_proc.returncode != 0:
        raise CheckError(f"git diff-tree failed for commit {short}")
    for raw_path in names_proc.stdout.split(b"\x00"):
        if not raw_path:
            continue
        path_text = raw_path.decode("utf-8", "replace")
        for term in matching_terms(path_text, terms):
            record(f"  finding: {term.label}  file name  commit {short}  a file name")

    # Added lines across the commit (and each parent for merges, ASCII inside binaries).
    patch_proc = run_git(
        git_bin,
        [
            "log",
            "-1",
            "-p",
            "-m",
            "--diff-merges=separate",
            "--root",
            "--text",
            "--no-ext-diff",
            "--no-textconv",
            "--no-color",
            "--no-renames",
            "--no-relative",
            "--no-show-signature",
            "--no-mailmap",
            "--no-notes",
            "--src-prefix=a/",
            "--dst-prefix=b/",
            "--format=",
            sha,
        ],
        env,
    )
    if patch_proc.returncode != 0:
        raise CheckError(f"git log -p failed for commit {short}")

    current_path: str | None = None
    path_sensitive = False
    in_hunk = False
    new_line = 0

    for raw_line in patch_proc.stdout.split(b"\n"):
        if raw_line.startswith(b"diff --git "):
            current_path = None
            path_sensitive = False
            in_hunk = False
            continue
        if not in_hunk:
            if raw_line.startswith(b"+++ "):
                current_path = parse_plus_path(raw_line)
                path_sensitive = (
                    path_matches_any(current_path, terms)
                    if current_path is not None
                    else False
                )
                continue
            hunk_match = HUNK_RE.match(raw_line)
            if hunk_match is not None:
                new_line = int(hunk_match.group(1))
                in_hunk = True
                continue
            continue

        if raw_line.startswith(b"@@ "):
            hunk_match = HUNK_RE.match(raw_line)
            if hunk_match is not None:
                new_line = int(hunk_match.group(1))
                continue
        if raw_line.startswith(b"+"):
            added_text = raw_line[1:].decode("utf-8", "replace")
            matched = matching_terms(added_text, terms)
            if matched:
                if current_path is None or path_sensitive:
                    loc = f"a file name:{new_line}"
                else:
                    loc = f"{current_path}:{new_line}"
                for term in matched:
                    record(
                        f"  finding: {term.label}  added line  commit {short}  {loc}"
                    )
            new_line += 1
        elif raw_line.startswith(b" "):
            new_line += 1
        elif raw_line.startswith(b"-") or raw_line.startswith(b"\\"):
            continue


def scan_annotated_tag(
    git_bin: str,
    tag_oid: str,
    terms: Sequence[Term],
    env: Mapping[str, str],
    findings: list[str],
    seen_findings: set[str],
    messages: list[MessageItem],
) -> None:
    short = tag_oid[:12]

    def record(line: str) -> None:
        if line not in seen_findings:
            seen_findings.add(line)
            findings.append(line)

    proc = run_git(git_bin, ["cat-file", "tag", tag_oid], env)
    if proc.returncode != 0:
        raise CheckError(f"git cat-file tag failed for {short}")
    raw = proc.stdout
    header_bytes, sep, body_bytes = raw.partition(b"\n\n")
    if not sep:
        header_bytes, body_bytes = raw, b""

    for raw_hdr in header_bytes.splitlines():
        if raw_hdr.startswith(b"tagger "):
            tagger_bytes = raw_hdr[len(b"tagger ") :]
            tagger_text = tagger_bytes.decode("utf-8", "replace")
            for term in matching_terms(tagger_text, terms):
                record(f"  finding: {term.label}  tagger  tag {short}")
            if tagger_bytes.strip():
                messages.append(MessageItem("tag", short, "tagger", tagger_bytes))
        elif raw_hdr.startswith(b"tag "):
            tag_name_text = raw_hdr[len(b"tag ") :].decode("utf-8", "replace")
            for term in matching_terms(tag_name_text, terms):
                record(f"  finding: {term.label}  tag name  tag {short}")

    if body_bytes:
        body_text = body_bytes.decode("utf-8", "replace")
        for term in matching_terms(body_text, terms):
            record(f"  finding: {term.label}  tag message  tag {short}")
        if body_bytes.strip():
            messages.append(MessageItem("tag", short, "tag message", body_bytes))


def scan_messages_for_secrets(
    gl: str,
    config_path: str,
    messages: Sequence[MessageItem],
    findings: list[str],
    seen_findings: set[str],
) -> None:
    if not messages:
        return

    def record(line: str) -> None:
        if line not in seen_findings:
            seen_findings.add(line)
            findings.append(line)

    if len(messages) > 1:
        combined = b"\n\n---\n\n".join(item.payload for item in messages)
        batch_hits = run_gitleaks_stdin(gl, config_path, combined)
        if not batch_hits:
            return
    else:
        batch_hits = []

    found_any = False
    for item in messages:
        hits = run_gitleaks_stdin(gl, config_path, item.payload)
        for rule_id, is_redacted in hits:
            found_any = True
            redacted = "redacted" if is_redacted else "NOT REDACTED"
            record(
                f"  finding: {rule_id}  {item.field}  {item.kind} {item.short_oid}  "
                f"secret {redacted}"
            )
    if batch_hits and not found_any:
        for rule_id, is_redacted in batch_hits:
            redacted = "redacted" if is_redacted else "NOT REDACTED"
            record(f"  finding: {rule_id}  pushed messages  secret {redacted}")


def run_push_check(home_dir: str, gitleaks_version: str, gitleaks_config: str) -> int:
    git_bin = shutil.which("git")
    if git_bin is None:
        raise CheckError("git not found on PATH", "sudo apt-get install -y git")
    env = build_scan_git_env(git_bin)
    inside = run_git(git_bin, ["rev-parse", "--is-inside-work-tree"], env)
    if inside.returncode != 0 or inside.stdout.strip() != b"true":
        raise CheckError("current directory is not inside a git work tree")

    attrs_proc = run_git(git_bin, ["rev-parse", "--git-path", "info/attributes"], env)
    if attrs_proc.returncode == 0:
        attrs_path = attrs_proc.stdout.decode("utf-8", "replace").strip()
        if (
            attrs_path
            and os.path.exists(attrs_path)
            and os.path.getsize(attrs_path) > 0
        ):
            attrs_display = redact_home_path(attrs_path, home_dir)
            raise CheckError(
                f"{attrs_display} is not empty; diff attributes can hide content from the scan (ADR-0009)",
                f"empty or remove {attrs_display}",
            )

    gl = find_gitleaks(home_dir, gitleaks_version, gitleaks_config)

    listed, problem = load_private_terms(home_dir)
    if problem is not None:
        raise CheckError(problem.text, problem.fix)

    all_terms = [*listed, *derived_terms(home_dir)]
    remote_name = os.environ.get("PRISM_PUSH_REMOTE", "").strip()
    commits, tags = collect_push_targets(git_bin, remote_name, env)

    findings: list[str] = []
    seen_findings: set[str] = set()
    messages: list[MessageItem] = []

    for sha in commits:
        scan_commit(git_bin, sha, all_terms, env, findings, seen_findings, messages)
    for tag_oid in tags:
        scan_annotated_tag(
            git_bin, tag_oid, all_terms, env, findings, seen_findings, messages
        )
    scan_messages_for_secrets(gl, gitleaks_config, messages, findings, seen_findings)

    for line in findings:
        print(line, flush=True)

    if not listed:
        print(
            f"push-check: note - {LIST_DISPLAY} has 0 listed terms; "
            "only the derived term (home directory) was checked",
            flush=True,
        )

    if findings:
        print(
            f"push-check: FAIL - found {len(findings)} potential leak(s) in the pushed range "
            "(listed above; terms and values withheld; ADR-0061)",
            file=sys.stderr,
        )
        return 1

    print(
        f"push-check: OK - {len(commits)} commit(s) and {len(tags)} annotated tag(s) clean "
        f"({len(listed)} listed, plus derived: home directory; gitleaks {gitleaks_version})"
    )
    return 0


def run_filter_history(home_dir: str, rc_arg: str) -> int:
    """Filter SECRETS_HISTORY_SCAN output so no private term or home path leaks."""
    if not rc_arg.isdecimal():
        print(
            "push-check: FAIL - invalid full-history scan exit status (ADR-0061)",
            file=sys.stderr,
            flush=True,
        )
        return 1
    hist_rc = int(rc_arg)
    listed, list_problem = load_private_terms(home_dir)
    all_terms = [*listed, *derived_terms(home_dir)]

    cwd_raw = os.getcwd()
    cwd_candidates: list[str] = []
    for cand in (cwd_raw.rstrip("/"), os.path.realpath(cwd_raw).rstrip("/")):
        if cand and cand not in cwd_candidates and path_matches_any(cand, all_terms):
            cwd_candidates.append(cand)
    cwd_candidates.sort(key=len, reverse=True)

    raw_text = sys.stdin.read()
    lines = raw_text.splitlines()
    saw_finding = False

    for raw_line in lines:
        if not raw_line:
            continue
        match = GITLEAKS_FINDING_RE.match(raw_line)
        if match is not None:
            saw_finding = True
            prefix, file_path, lineno, suffix = match.groups()
            if list_problem is not None or path_matches_any(file_path, all_terms):
                print(f"{prefix}a file name:{lineno}{suffix}", flush=True)
            else:
                print(raw_line, flush=True)
            continue

        if raw_line.startswith("  finding:"):
            saw_finding = True
            cleaned = redact_home_path(raw_line, home_dir)
            if list_problem is not None or matching_terms(cleaned, all_terms):
                print("  finding: (redacted; ADR-0061)", flush=True)
            else:
                print(cleaned, flush=True)
            continue

        if raw_line.startswith("push-check: OK"):
            print(redact_home_path(raw_line, home_dir), flush=True)
            continue

        if raw_line.startswith("push-check: "):
            cleaned = redact_home_path(raw_line, home_dir)
            for cand in cwd_candidates:
                cleaned = re.sub(re.escape(cand), ".", cleaned, flags=re.IGNORECASE)
            ver_match = VER_FAIL_RE.match(cleaned)
            if ver_match is not None and (
                list_problem is not None
                or path_matches_any(ver_match.group(2), all_terms)
            ):
                cleaned = f"{ver_match.group(1)}gitleaks{ver_match.group(3)}"
            attr_match = ATTR_FAIL_RE.match(cleaned)
            if attr_match is not None and (
                list_problem is not None
                or path_matches_any(attr_match.group(2), all_terms)
            ):
                cleaned = (
                    f"{attr_match.group(1)}.git/info/attributes{attr_match.group(3)}"
                )
            print(cleaned, file=sys.stderr, flush=True)
            continue

        cleaned = redact_home_path(raw_line, home_dir)
        if list_problem is not None or matching_terms(cleaned, all_terms):
            print(
                "  (gitleaks diagnostic redacted; ADR-0061)",
                file=sys.stderr,
                flush=True,
            )
        else:
            print(cleaned, file=sys.stderr, flush=True)

    if hist_rc != 0:
        return 1
    if saw_finding:
        print(
            "push-check: FAIL - full-history scan printed findings while exiting 0 (ADR-0061)",
            file=sys.stderr,
            flush=True,
        )
        return 1
    return 0


def main(argv: Sequence[str]) -> int:
    if len(argv) == 2 and argv[1] == "--status":
        return run_status(os.environ.get("HOME", ""))
    if len(argv) == 3 and argv[2] == "--status":
        return run_status(argv[1])
    if len(argv) == 3 and argv[1] == "--status":
        return run_status(argv[2])
    if len(argv) == 4 and argv[1] == "--filter-history":
        return run_filter_history(argv[2], argv[3])
    if len(argv) == 4:
        try:
            return run_push_check(argv[1], argv[2], argv[3])
        except CheckError as exc:
            print(f"push-check: FAIL - {exc}", file=sys.stderr)
            if exc.fix:
                print(f"push-check: fix: {exc.fix}", file=sys.stderr)
            return 1
    print(f"push-check: FAIL - {USAGE}", file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv))
