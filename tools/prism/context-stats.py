"""First-turn token load per session, through one reader per agent (ADR-0020).

First-turn load is the prompt size of a session's first API request: what the
agent had loaded before it did anything. `make context-stats` runs this file for
the latest session on this checkout, and `make context-stats TREND=1` across
sessions. It is advisory: no chain, gate or CI step reads its verdict.

Run by the locked interpreter with no site (-I: no cwd, PYTHONPATH or user site on
sys.path; -B: no bytecode; -S: no .pth file runs and no third-party import works):

    .venv/bin/python -I -B -S tools/prism/context-stats.py [--agent NAME] [--trend]

The checkout is the repository this file lives in, whatever the working directory.
Without --agent every reader reports, because one checkout can have sessions from
several agents. An agent with no reader gets "unsupported", never a guess.

Every transcript format is undocumented and may change. A reader therefore counts
anything it cannot trust as malformed instead of skipping past it, so a format
change shows up as exit 3 and not as a wrong number.

Transcripts hold conversation text and possibly secrets. Readers never print. The
core prints only constant text, integers, UTC timestamps and validated session ids,
on both streams, and exception text is never formatted. A reader stops at the first
turn, so later rows are never parsed. It reads, and writes nothing. OpenCode keeps
its sessions in SQLite, which is opened so that no file changes (ADR-0022).

Exit codes (only 0 is an answer; through make, any other becomes make's 2):
    0  a report was printed
    1  tool fault: a reader failed, or the output could not be written
    2  bad flag
    3  malformed: transcripts exist but cannot be trusted
    4  no data: no transcripts for this checkout
    5  unsupported agent

To add a reader: measure real transcripts, write a class with the Reader shape,
add it to READERS, then add fixtures and sabotage entries to
tools/prism/context-stats-gate-test.sh (ADR-0020 lists the steps).
"""

import contextlib
import enum
import json
import os
import re
import stat
import statistics
import sys
from collections.abc import Iterator, Mapping, Sequence
from dataclasses import dataclass, replace
from datetime import UTC, datetime
from pathlib import Path
from typing import TYPE_CHECKING, BinaryIO, Protocol, TextIO

if TYPE_CHECKING:
    import sqlite3

EX_OK = 0
EX_FAULT = 1
EX_USAGE = 2
EX_UNTRUSTED = 3
EX_NO_DATA = 4
EX_UNSUPPORTED = 5

USAGE = "usage: context-stats.py [--agent NAME] [--trend]"

# No real request reaches this, so a larger value is damage, not a count.
MAX_COUNT = 10**12

# Claude Code's project folder is the path with every non-alphanumeric UTF-16 unit
# replaced by "-"; above this length it is cut here and given a hash suffix.
ENCODED_NAME_LIMIT = 200

UUID = re.compile(r"[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}")
LABEL = re.compile(r"[a-z_]{1,40}")
AGENT_NAME = re.compile(r"[A-Za-z0-9._-]{1,64}")
# Stricter than fromisoformat, whose accepted forms differ between Python versions.
TIMESTAMP = re.compile(
    r"[0-9]{4}-(0[1-9]|1[0-2])-(0[1-9]|[12][0-9]|3[01])"
    r"T([01][0-9]|2[0-3]):[0-5][0-9]:[0-5][0-9](\.[0-9]{1,9})?"
    r"(Z|[+-]([01][0-9]|2[0-3]):[0-5][0-9])"
)
YEAR_FOLDER = re.compile(r"[0-9]{4}")
DATE_FOLDER = re.compile(r"[0-9]{2}")
# An OpenCode session id, as measured: ses_, 12 hex digits, 14 base62 characters.
OPENCODE_ID = re.compile(r"ses_[0-9a-f]{12}[0-9A-Za-z]{14}")
# Another release channel's database, which may hold this checkout's sessions.
OPENCODE_CHANNEL_DB = re.compile(r"opencode-[A-Za-z0-9._-]+\.db")

CLAUDE_USAGE_FIELDS = (
    "input_tokens",
    "cache_creation_input_tokens",
    "cache_read_input_tokens",
)
SYNTHETIC_MODEL = "<synthetic>"
# A rollout with one of these sources is not a session a person started.
CODEX_INTERNAL_SOURCES = frozenset({"subagent", "internal"})

# Bytes 18 and 19 of a database's header hold these in WAL mode, the only format the
# open rule was measured on.
SQLITE_HEADER_SIZE = 20
SQLITE_WAL_FORMAT = b"\x02\x02"
# The two ways to open OpenCode's database; read_only_query picks one (ADR-0022).
IMMUTABLE = "mode=ro&immutable=1"
READ_ONLY_SHM = "mode=ro&readonly_shm=1"
OPENCODE_BUSY_SECONDS = 2
# Below this, a value is seconds and not milliseconds, so it is damage.
MIN_MILLISECONDS = 10**11
MAX_MILLISECONDS = 10**14
OPENCODE_COLUMNS = {
    "session": {"id", "directory", "parent_id", "time_created"},
    "message": {"id", "session_id", "time_created", "data"},
    "part": {"message_id", "data"},
    "session_message": {"session_id"},
}
OPENCODE_SESSIONS = "SELECT id, directory, parent_id, time_created FROM session"
OPENCODE_MESSAGES = (
    "SELECT id, data FROM message WHERE session_id = ? ORDER BY time_created, id"
)
# The filter runs in SQL, so the text in every other part never reaches Python.
OPENCODE_STEPS = (
    "SELECT data FROM part "
    "WHERE message_id = ? AND json_extract(data, '$.type') = 'step-finish'"
)
OPENCODE_V2_ROWS = "SELECT count(*) FROM session_message WHERE session_id = ?"

# Readers named here were designed from published sources, not real transcripts.
# None today; ADR-0020 section 11 says when a new reader joins.
UNMEASURED: frozenset[str] = frozenset()


class Malformed(Exception):
    """A transcript that cannot be trusted. It never carries input text."""


class Unattributable(Exception):
    """A rollout whose first line cannot say which checkout it belongs to."""


# What reading one transcript can raise. The handlers count the file and never
# format the exception, because these messages can hold input text and paths.
PER_FILE_ERRORS = (
    Malformed,
    ValueError,
    TypeError,
    OverflowError,
    RecursionError,
    OSError,
)


class Outcome(enum.Enum):
    SKIPPED = enum.auto()  # a real session with no first turn of its own
    IGNORED = enum.auto()  # another checkout's file, or nothing at all


@dataclass(frozen=True)
class FirstTurn:
    session_id: str
    started_at: datetime
    total: int
    parts: tuple[tuple[str, int], ...]  # labelled, per vendor


@dataclass(frozen=True)
class ScanResult:
    sessions: tuple[FirstTurn, ...] = ()
    skipped: int = 0
    malformed: int = 0
    unattributable: int = 0
    blocked: bool = False  # root unusable, or a newer rollout it cannot attribute


class Reader(Protocol):
    @property
    def name(self) -> str: ...

    def scan(
        self, environ: Mapping[str, str], home: Path, checkout: Path
    ) -> ScanResult: ...


class State(enum.Enum):
    FAULT = enum.auto()
    MALFORMED = enum.auto()
    UNKNOWN = enum.auto()
    OK = enum.auto()
    NO_DATA = enum.auto()


def parse_timestamp(value: object) -> datetime:
    if not isinstance(value, str) or TIMESTAMP.fullmatch(value) is None:
        raise Malformed
    return datetime.fromisoformat(value).astimezone(UTC)


def count_of(value: object) -> int:
    if type(value) is not int or not 0 <= value <= MAX_COUNT:
        raise Malformed
    return value


def same_checkout(cwd: object, checkout: Path) -> bool:
    """Whether a recorded working directory is this checkout, exactly.

    realpath("") is the process's own directory, so a relative value would match.
    """
    if not isinstance(cwd, str) or not os.path.isabs(cwd):
        raise Malformed
    return os.path.realpath(cwd) == str(checkout)


def agent_root(
    environ: Mapping[str, str], variable: str, home: Path, default: str
) -> Path | None:
    """The agent's data directory, or None when the configured value is unusable."""
    value = environ.get(variable)
    if value is not None:
        return Path(value) if os.path.isabs(value) else None
    return home / default if home.is_absolute() else None


def entries(directory: str) -> list[os.DirEntry[str]]:
    with os.scandir(directory) as listing:
        return list(listing)


def open_regular(path: str) -> BinaryIO:
    """Opens a regular file for reading. A FIFO cannot block and a symlink is refused."""
    descriptor = os.open(
        path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK | os.O_CLOEXEC
    )
    if not stat.S_ISREG(os.fstat(descriptor).st_mode):
        os.close(descriptor)
        raise Malformed
    return os.fdopen(descriptor, "rb")


def rows(lines: BinaryIO) -> Iterator[dict[str, object]]:
    """Each JSON object in turn.

    A bad line is malformed, because it may have been the first turn. The exception
    is a final line with no newline: a live session is still writing it.
    """
    for raw in lines:
        complete = raw.endswith(b"\n")
        try:
            row = json.loads(raw)
        except ValueError:
            if not complete:
                return
            raise Malformed from None
        if not isinstance(row, dict):
            if not complete:
                return
            raise Malformed
        yield row


def encoded_name(checkout: Path) -> str:
    text = os.fsencode(checkout).decode("utf-8", "replace")
    return "".join(
        ch if ch.isascii() and ch.isalnum() else "-" * (2 if ord(ch) > 0xFFFF else 1)
        for ch in text
    )


def claude_project_dirs(projects: Path, checkout: Path) -> list[str]:
    """The folders that can hold this checkout's sessions.

    The encoding is lossy, so these can hold other checkouts' sessions too: each
    transcript's cwd decides. Above the limit the name ends in a hash, which the
    cwd check makes unnecessary to reproduce.
    """
    name = encoded_name(checkout)
    if len(name) <= ENCODED_NAME_LIMIT:
        return [str(projects / name)]
    prefix = f"{name[:ENCODED_NAME_LIMIT]}-"
    return [
        entry.path
        for entry in entries(str(projects))
        if entry.name.startswith(prefix) and entry.is_dir(follow_symlinks=False)
    ]


def assistant_message(row: Mapping[str, object]) -> dict[str, object] | None:
    """The message of a main-session API response, or None for any other row."""
    if row.get("type") != "assistant" or row.get("isSidechain") is True:
        return None
    message = row.get("message")
    if not isinstance(message, dict):
        raise Malformed
    if message.get("model") == SYNTHETIC_MODEL:
        return None
    return message


def read_claude_transcript(
    lines: BinaryIO, stem: str, checkout: Path
) -> FirstTurn | Outcome:
    started: datetime | None = None
    saw_row = saw_session = saw_cwd = False
    for row in rows(lines):
        saw_row = True
        if not saw_session and "sessionId" in row:
            if row["sessionId"] != stem:
                raise Malformed
            saw_session = True
        if not saw_cwd and "cwd" in row:
            if not same_checkout(row["cwd"], checkout):
                return Outcome.IGNORED
            saw_cwd = True
        if "timestamp" in row:
            stamp = parse_timestamp(row["timestamp"])
            started = stamp if started is None else min(started, stamp)
        message = assistant_message(row)
        if message is None:
            continue
        # A shared folder can hold another checkout's file, so an unattributed first
        # turn must not be reported as this checkout's.
        if started is None or not saw_cwd or row.get("sessionId") != stem:
            raise Malformed
        # A fork starts with its parent's rows, so this is the parent's first turn.
        if "forkedFrom" in row:
            return Outcome.SKIPPED
        usage = message.get("usage")
        if not isinstance(usage, dict):
            raise Malformed
        parts = tuple(
            (field, count_of(usage.get(field))) for field in CLAUDE_USAGE_FIELDS
        )
        total = sum(value for _, value in parts)
        if total <= 0:
            raise Malformed
        return FirstTurn(stem, started, total, parts)
    if saw_row and not saw_session:
        raise Malformed
    return Outcome.SKIPPED


@dataclass(frozen=True)
class ClaudeCodeReader:
    """Measured on real transcripts (ADR-0020)."""

    name: str = "claude-code"

    def scan(
        self, environ: Mapping[str, str], home: Path, checkout: Path
    ) -> ScanResult:
        root = agent_root(environ, "CLAUDE_CONFIG_DIR", home, ".claude")
        if root is None:
            return ScanResult(blocked=True)
        sessions: list[FirstTurn] = []
        skipped = malformed = 0
        try:
            for directory in claude_project_dirs(root / "projects", checkout):
                try:
                    listing = entries(directory)
                except FileNotFoundError:
                    continue
                for entry in listing:
                    name = entry.name
                    if not name.endswith(".jsonl") or not UUID.fullmatch(name[:-6]):
                        continue
                    if not entry.is_file(follow_symlinks=False):
                        continue
                    try:
                        with open_regular(entry.path) as lines:
                            outcome = read_claude_transcript(lines, name[:-6], checkout)
                    except FileNotFoundError:
                        continue
                    except PER_FILE_ERRORS:
                        malformed += 1
                        continue
                    if isinstance(outcome, FirstTurn):
                        sessions.append(outcome)
                    elif outcome is Outcome.SKIPPED:
                        skipped += 1
        except FileNotFoundError:
            return ScanResult()
        except OSError:
            return ScanResult(blocked=True)
        return ScanResult(tuple(sessions), skipped, malformed)


def rollout_files(sessions: Path) -> list[os.DirEntry[str]]:
    """Every rollout under sessions/YYYY/MM/DD/."""
    folders = [str(sessions)]
    for pattern in (YEAR_FOLDER, DATE_FOLDER, DATE_FOLDER):
        folders = [
            entry.path
            for folder in folders
            for entry in entries(folder)
            if pattern.fullmatch(entry.name) and entry.is_dir(follow_symlinks=False)
        ]
    return [
        entry
        for folder in folders
        for entry in entries(folder)
        if entry.name.startswith("rollout-") and entry.is_file(follow_symlinks=False)
    ]


def rollout_identity(line: bytes) -> tuple[dict[str, object], object]:
    """The session_meta payload and timestamp from a rollout's first line."""
    try:
        row = json.loads(line)
    except (ValueError, RecursionError):
        raise Unattributable from None
    if not isinstance(row, dict) or row.get("type") != "session_meta":
        raise Unattributable
    payload = row.get("payload")
    if not isinstance(payload, dict):
        raise Unattributable
    return payload, row.get("timestamp")


def token_count_info(row: Mapping[str, object]) -> dict[str, object] | None:
    """The usage info of a token_count event, or None for any other row.

    info is null on an event that only carries rate limits.
    """
    if row.get("type") != "event_msg":
        return None
    payload = row.get("payload")
    if not isinstance(payload, dict):
        raise Malformed
    if payload.get("type") != "token_count":
        return None
    info = payload.get("info")
    if info is None:
        return None
    if not isinstance(info, dict):
        raise Malformed
    return info


def read_rollout(lines: BinaryIO, checkout: Path) -> FirstTurn | Outcome:
    first = lines.readline()
    if not first:
        return Outcome.IGNORED
    payload, stamp = rollout_identity(first)
    try:
        ours = same_checkout(payload.get("cwd"), checkout)
    except (Malformed, ValueError, OSError):
        raise Unattributable from None
    if not ours:
        return Outcome.IGNORED
    session_id = payload.get("id")
    if not isinstance(session_id, str) or UUID.fullmatch(session_id) is None:
        raise Malformed
    started = parse_timestamp(stamp)
    # A fork can start with its parent's history, so its first event is not its own.
    if payload.get("forked_from_id") is not None:
        return Outcome.SKIPPED
    source = payload.get("source")
    if isinstance(source, dict) and CODEX_INTERNAL_SOURCES & source.keys():
        return Outcome.SKIPPED
    for row in rows(lines):
        info = token_count_info(row)
        if info is None:
            continue
        last = info.get("last_token_usage")
        cumulative = info.get("total_token_usage")
        if not isinstance(last, dict) or not isinstance(cumulative, dict):
            raise Malformed
        prompt = count_of(last.get("input_tokens"))
        cached = count_of(last.get("cached_input_tokens"))
        # input_tokens already includes cached_input_tokens, so they are never added.
        # At a fresh session's first event the cumulative count is the same request.
        if (
            prompt <= 0
            or cached > prompt
            or count_of(cumulative.get("input_tokens")) != prompt
        ):
            raise Malformed
        parts = (("input_tokens", prompt), ("of_which_cached_input_tokens", cached))
        return FirstTurn(session_id, started, prompt, parts)
    return Outcome.SKIPPED


@dataclass(frozen=True)
class CodexReader:
    """Measured on one real session, Codex 0.166.0 (ADR-0020, ADR-0021)."""

    name: str = "codex"

    def scan(
        self, environ: Mapping[str, str], home: Path, checkout: Path
    ) -> ScanResult:
        root = agent_root(environ, "CODEX_HOME", home, ".codex")
        if root is None:
            return ScanResult(blocked=True)
        try:
            files = rollout_files(root / "sessions")
        except FileNotFoundError:
            return ScanResult()
        except OSError:
            return ScanResult(blocked=True)
        sessions: list[FirstTurn] = []
        skipped = malformed = unattributable = 0
        newest_unread = 0.0
        for entry in files:
            # A compressed rollout holds its cwd inside, and the stdlib cannot read it
            # on the Python this repo supports, so it might be this checkout's.
            if entry.name.endswith(".jsonl.zst"):
                unattributable += 1
                continue
            if not entry.name.endswith(".jsonl"):
                continue
            try:
                with open_regular(entry.path) as lines:
                    outcome = read_rollout(lines, checkout)
            except FileNotFoundError:
                continue
            except Unattributable:
                unattributable += 1
                newest_unread = max(
                    newest_unread, entry.stat(follow_symlinks=False).st_mtime
                )
                continue
            except PER_FILE_ERRORS:
                malformed += 1
                continue
            if isinstance(outcome, FirstTurn):
                sessions.append(outcome)
            elif outcome is Outcome.SKIPPED:
                skipped += 1
        latest = max((turn.started_at.timestamp() for turn in sessions), default=0.0)
        blocked = bool(sessions) and newest_unread > latest
        return ScanResult(tuple(sessions), skipped, malformed, unattributable, blocked)


def moment_of(value: object) -> datetime:
    """A time recorded as integer milliseconds since the epoch."""
    if type(value) is not int or not MIN_MILLISECONDS <= value <= MAX_MILLISECONDS:
        raise Malformed
    return datetime.fromtimestamp(value / 1000, UTC)


def opencode_database(environ: Mapping[str, str], home: Path) -> Path | None:
    """OpenCode's database, or None when the configured value is unusable."""
    value = environ.get("OPENCODE_DB")
    if value is not None:
        return Path(value) if os.path.isabs(value) else None
    root = agent_root(environ, "XDG_DATA_HOME", home, ".local/share")
    return None if root is None else root / "opencode" / "opencode.db"


def channel_databases(folder: Path) -> int:
    """How many other release channels' databases sit beside the default one."""
    try:
        listing = entries(str(folder))
    except FileNotFoundError:
        return 0
    return sum(
        1
        for entry in listing
        if OPENCODE_CHANNEL_DB.fullmatch(entry.name)
        and entry.is_file(follow_symlinks=False)
    )


def regular_size(path: str) -> int | None:
    """A file's size, or None when it is absent. Any other kind of file is refused."""
    try:
        status = os.lstat(path)
    except FileNotFoundError:
        return None
    if not stat.S_ISREG(status.st_mode):
        raise Malformed
    return status.st_size


def read_only_query(database: Path) -> str | None:
    """How to open the database so that committed WAL rows show and no file changes.

    No single mode does that in every state (ADR-0022). mode=ro writes read marks into
    -shm and creates what is missing, readonly_shm=1 creates an absent -wal, and
    immutable=1 cannot see the WAL. None means no mode can.
    """
    wal = regular_size(f"{database}-wal")
    shm = regular_size(f"{database}-shm")
    if wal is None or (wal == 0 and shm is None):
        return IMMUTABLE
    return None if shm is None else READ_ONLY_SHM


def immutable_state(database: Path) -> tuple[int, int, int | None]:
    """What must hold still during a read that takes no locks."""
    status = os.lstat(database)
    return status.st_mtime_ns, status.st_size, regular_size(f"{database}-wal")


def has_opencode_schema(connection: "sqlite3.Connection") -> bool:
    for table, wanted in OPENCODE_COLUMNS.items():
        columns = connection.execute(
            "SELECT name FROM pragma_table_info(?)", (table,)
        ).fetchall()
        if not wanted <= {name for (name,) in columns}:
            return False
    return True


def opencode_parts(tokens: Mapping[str, object]) -> tuple[tuple[str, int], ...]:
    """The prompt's counts. Cached tokens sit beside input, so all three add up."""
    cache = tokens.get("cache")
    if not isinstance(cache, dict):
        raise Malformed
    return (
        ("input_tokens", count_of(tokens.get("input"))),
        ("cache_read_tokens", count_of(cache.get("read"))),
        ("cache_write_tokens", count_of(cache.get("write"))),
    )


def first_opencode_reply(
    connection: "sqlite3.Connection", session_id: str
) -> tuple[str, dict[str, object]] | None:
    """The session's first assistant row: its first request that carries the agent's
    context. The title request that runs beside it is never stored (ADR-0022).
    """
    rows_found = connection.execute(OPENCODE_MESSAGES, (session_id,))
    for message_id, data in rows_found:
        row = json.loads(data)
        if not isinstance(row, dict):
            raise Malformed
        role = row.get("role")
        if role == "assistant":
            return message_id, row
        if role != "user":
            raise Malformed
    return None


def read_opencode_session(
    connection: "sqlite3.Connection",
    session_id: object,
    parent: object,
    created: object,
) -> FirstTurn | Outcome:
    if not isinstance(session_id, str) or OPENCODE_ID.fullmatch(session_id) is None:
        raise Malformed
    started = moment_of(created)
    # The V2 session path writes here instead, and its rows have never been measured.
    if connection.execute(OPENCODE_V2_ROWS, (session_id,)).fetchone()[0]:
        raise Malformed
    # A sub-agent's session is not one a person started.
    if parent is not None:
        return Outcome.SKIPPED
    reply = first_opencode_reply(connection, session_id)
    if reply is None:
        return Outcome.SKIPPED
    message_id, message = reply
    clock = message.get("time")
    tokens = message.get("tokens")
    if not isinstance(clock, dict) or not isinstance(tokens, dict):
        raise Malformed
    # A fork copies its parent's rows, which keep their times, and sets no parent.
    if moment_of(clock.get("created")) < started:
        return Outcome.SKIPPED
    parts = opencode_parts(tokens)
    load = sum(count for _, count in parts)
    # A row starts at zero, so one still running or one that failed has no first turn.
    if load == 0:
        if "completed" not in clock or "error" in message:
            return Outcome.SKIPPED
        raise Malformed
    # Counting cached tokens twice would lift the load above the provider's own total,
    # which is optional.
    if "total" in tokens and count_of(tokens["total"]) < load:
        raise Malformed
    steps = [
        json.loads(data)
        for (data,) in connection.execute(OPENCODE_STEPS, (message_id,))
    ]
    if len(steps) != 1 or not isinstance(steps[0], dict):
        raise Malformed
    step_tokens = steps[0].get("tokens")
    if not isinstance(step_tokens, dict) or opencode_parts(step_tokens) != parts:
        raise Malformed
    return FirstTurn(session_id, started, load, parts)


def read_opencode_sessions(
    connection: "sqlite3.Connection",
    checkout: Path,
    untrusted: tuple[type[Exception], ...],
) -> ScanResult:
    sessions: list[FirstTurn] = []
    skipped = malformed = unreadable = 0
    session_rows = connection.execute(OPENCODE_SESSIONS).fetchall()
    for session_id, directory, parent, created in session_rows:
        try:
            ours = same_checkout(directory, checkout)
        except (Malformed, ValueError, OSError):
            unreadable += 1
            continue
        if not ours:
            continue
        try:
            outcome = read_opencode_session(connection, session_id, parent, created)
        except untrusted:
            malformed += 1
            continue
        if isinstance(outcome, FirstTurn):
            sessions.append(outcome)
        else:
            skipped += 1
    return ScanResult(
        tuple(sessions), skipped, malformed, unreadable, blocked=bool(unreadable)
    )


@dataclass(frozen=True)
class OpenCodeReader:
    """Measured on one real session, OpenCode 1.19.5 (ADR-0022)."""

    name: str = "opencode"

    def scan(
        self, environ: Mapping[str, str], home: Path, checkout: Path
    ) -> ScanResult:
        # Imported here because Python can be built without _sqlite3. That must fail
        # this reader in constant text, not stop the others with a traceback.
        import sqlite3

        database = opencode_database(environ, home)
        if database is None:
            return ScanResult(blocked=True)
        try:
            channels = (
                0 if "OPENCODE_DB" in environ else channel_databases(database.parent)
            )
        except OSError:
            return ScanResult(blocked=True)
        try:
            with open_regular(str(database)) as file:
                header = file.read(SQLITE_HEADER_SIZE)
            query = read_only_query(database)
            state = immutable_state(database) if query == IMMUTABLE else None
        except FileNotFoundError:
            return ScanResult(unattributable=channels)
        except (Malformed, OSError):
            return ScanResult(unattributable=channels, blocked=True)
        # A zero-byte file holds nothing yet.
        if not header:
            return ScanResult(unattributable=channels)
        if header[18:] != SQLITE_WAL_FORMAT:
            return ScanResult(malformed=1, unattributable=channels)
        if query is None:
            return ScanResult(unattributable=channels, blocked=True)
        uri = f"{database.as_uri()}?{query}"
        try:
            with contextlib.closing(
                sqlite3.connect(
                    uri, uri=True, isolation_level=None, timeout=OPENCODE_BUSY_SECONDS
                )
            ) as connection:
                if not has_opencode_schema(connection):
                    return ScanResult(malformed=1, unattributable=channels)
                found = read_opencode_sessions(
                    connection, checkout, (*PER_FILE_ERRORS, sqlite3.Error)
                )
            if state is not None and immutable_state(database) != state:
                return ScanResult(unattributable=channels, blocked=True)
        except (sqlite3.OperationalError, Malformed, OSError):
            return ScanResult(unattributable=channels, blocked=True)
        except sqlite3.Error:
            return ScanResult(malformed=1, unattributable=channels)
        return replace(found, unattributable=found.unattributable + channels)


READERS: tuple[Reader, ...] = (ClaudeCodeReader(), CodexReader(), OpenCodeReader())


def state_of(result: ScanResult) -> State:
    if result.malformed:
        return State.MALFORMED
    if result.blocked or (result.unattributable and not result.sessions):
        return State.UNKNOWN
    if result.sessions:
        return State.OK
    return State.NO_DATA


def overall_exit(states: Sequence[State]) -> int:
    if State.FAULT in states:
        return EX_FAULT
    if State.MALFORMED in states:
        return EX_UNTRUSTED
    if State.OK in states:
        return EX_OK
    if State.UNKNOWN in states:
        return EX_UNTRUSTED
    return EX_NO_DATA


def require_printable(result: ScanResult) -> None:
    """The last check before output: only a UUID and a plain label may be printed."""
    for turn in result.sessions:
        if (
            UUID.fullmatch(turn.session_id) is None
            and OPENCODE_ID.fullmatch(turn.session_id) is None
        ):
            raise Malformed
        if not all(LABEL.fullmatch(label) for label, _ in turn.parts):
            raise Malformed


def utc(moment: datetime) -> str:
    return moment.astimezone(UTC).isoformat(timespec="seconds").replace("+00:00", "Z")


def title_of(name: str) -> str:
    return f"{name} (reader unmeasured, ADR-0020)" if name in UNMEASURED else name


def plural(count: int, noun: str) -> str:
    return f"{count} {noun}" if count == 1 else f"{count} {noun}s"


def counts_line(result: ScanResult) -> str:
    return (
        f"  skipped {result.skipped}, malformed {result.malformed}, "
        f"unreadable {result.unattributable}"
    )


def latest_report(title: str, result: ScanResult) -> list[str]:
    ordered = sorted(
        result.sessions, key=lambda turn: (turn.started_at, turn.session_id)
    )
    turn = ordered[-1]
    count = plural(len(ordered), "session")
    lines = [
        f"context-stats: {title} - latest of {count} started at this checkout's root",
        f"  session            {turn.session_id}",
        f"  started            {utc(turn.started_at)}",
        f"  first-turn load    {turn.total:,} tokens",
    ]
    label_width = max(len(label) for label, _ in turn.parts)
    value_width = max(len(f"{value:,}") for _, value in turn.parts)
    lines += [
        f"    {label:<{label_width}} {value:>{value_width},}"
        for label, value in turn.parts
    ]
    lines.append(counts_line(result))
    return lines


def short_id(session_id: str, width: int = 8) -> str:
    """The id cut to width characters. An OpenCode id starts with its clock, so its
    first eight stay nearly the same for weeks: it keeps its last characters.
    """
    return session_id[-width:] if session_id.startswith("ses_") else session_id[:width]


def short_ids(session_ids: Sequence[str]) -> dict[str, str]:
    """Each id cut to one width, never under eight, widened until the ids on screen
    differ (ROADMAP Session 1.45).
    """
    unique = set(session_ids)
    longest = max((len(session_id) for session_id in unique), default=0)
    width = 8
    while True:
        shown = {session_id: short_id(session_id, width) for session_id in unique}
        if len(set(shown.values())) == len(unique) or width >= longest:
            return shown
        width += 1


def trend_report(title: str, result: ScanResult) -> list[str]:
    ordered = sorted(
        result.sessions, key=lambda turn: (turn.started_at, turn.session_id)
    )
    loads = [turn.total for turn in ordered]
    shown = short_ids([turn.session_id for turn in ordered])
    lines = [
        f"context-stats: {title} - first-turn load per session, oldest first",
        "  started (UTC)         first-turn load  session",
    ]
    lines += [
        f"  {utc(turn.started_at)}  {turn.total:>15,}  {shown[turn.session_id]}"
        for turn in ordered
    ]
    lines.append(
        f"  min={min(loads):,} median={round(statistics.median(loads)):,} "
        f"mean={round(statistics.fmean(loads)):,} max={max(loads):,} "
        f"({plural(len(loads), 'session')})"
    )
    lines.append(counts_line(result))
    return lines


def say(line: str) -> None:
    print(line)


def warn(line: str) -> None:
    sys.stdout.flush()
    print(line, file=sys.stderr)


def report(name: str, result: ScanResult, state: State, trend: bool) -> None:
    title = title_of(name)
    if result.sessions:
        for line in (
            trend_report(title, result) if trend else latest_report(title, result)
        ):
            say(line)
    if state is State.MALFORMED:
        warn(
            f"context-stats: {title} - FAIL - {plural(result.malformed, 'malformed transcript')}: "
            "the format may have changed (ADR-0020)"
        )
    elif state is State.UNKNOWN and result.unattributable:
        warn(
            f"context-stats: {title} - FAIL - {plural(result.unattributable, 'transcript')} "
            "could not be read, so this report may miss sessions (ADR-0020)"
        )
    elif state is State.UNKNOWN:
        warn(
            f"context-stats: {title} - FAIL - the transcript location is unusable (ADR-0020)"
        )
    elif state is State.NO_DATA and result.skipped:
        say(
            f"context-stats: {title} - no first turn yet for this checkout "
            f"(skipped {result.skipped})"
        )
    elif state is State.NO_DATA:
        say(f"context-stats: {title} - no transcripts for this checkout")


def parse_flags(argv: Sequence[str]) -> tuple[str | None, bool] | None:
    """Hand-parsed, because argparse echoes raw arguments, control bytes included."""
    agent: str | None = None
    trend = False
    remaining = list(argv)
    while remaining:
        flag = remaining.pop(0)
        if flag == "--trend" and not trend:
            trend = True
        elif flag == "--agent" and agent is None and remaining:
            agent = remaining.pop(0)
        elif flag.startswith("--agent=") and agent is None:
            agent = flag.removeprefix("--agent=")
        else:
            return None
    return agent, trend


def run(argv: Sequence[str]) -> int:
    if list(argv) in (["-h"], ["--help"]):
        say(USAGE)
        return EX_OK
    flags = parse_flags(argv)
    if flags is None:
        warn(f"context-stats: FAIL - bad arguments. {USAGE}")
        return EX_USAGE
    agent, trend = flags
    readers = READERS if agent is None else tuple(r for r in READERS if r.name == agent)
    if not readers:
        names = ", ".join(reader.name for reader in READERS)
        shown = (
            f"'{agent}'"
            if agent and AGENT_NAME.fullmatch(agent)
            else "(name not shown)"
        )
        warn(
            f"context-stats: unsupported agent {shown}: readers exist for {names} (ADR-0020)"
        )
        return EX_UNSUPPORTED
    checkout = Path(os.path.realpath(Path(__file__).resolve().parents[2]))
    home = Path(os.path.expanduser("~"))
    states: list[State] = []
    for reader in readers:
        try:
            result = reader.scan(os.environ, home, checkout)
            require_printable(result)
        except Exception:
            warn(
                f"context-stats: {title_of(reader.name)} - FAIL - the reader failed (ADR-0020)"
            )
            states.append(State.FAULT)
            continue
        state = state_of(result)
        report(reader.name, result, state, trend)
        states.append(state)
    return overall_exit(states)


def silence(stream: TextIO) -> None:
    """Points a stream at /dev/null, so the interpreter's exit flush cannot fail."""
    with contextlib.suppress(OSError, ValueError):
        target = os.open(os.devnull, os.O_WRONLY)
        os.dup2(target, stream.fileno())
        os.close(target)


def main(argv: Sequence[str]) -> int:
    # A stream closed before start-up is None, and print() would discard everything.
    if getattr(sys, "stdout", None) is None or getattr(sys, "stderr", None) is None:
        return EX_FAULT
    try:
        code = run(argv)
        sys.stdout.flush()
    except Exception:
        silence(sys.stdout)
        with contextlib.suppress(OSError, ValueError):
            print(
                "context-stats: FAIL - the report could not be written", file=sys.stderr
            )
        return EX_FAULT
    return code


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
