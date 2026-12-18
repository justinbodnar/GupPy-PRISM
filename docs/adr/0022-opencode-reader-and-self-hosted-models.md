---
id: "0022"
title: "OpenCode reader and self-hosted models"
status: accepted
date: 2026-11-05
deciders: [Justin Bodnar]
governs: [all]
notes: "Extends ADR-0020: a third reader, and validated OpenCode ids beside UUIDs in the report."
---

# ADR-0022: OpenCode reader and self-hosted models

- **Status:** Accepted
- **Date:** 2026-11-05
- **Deciders:** Justin Bodnar

## Context

`docs/ROADMAP.md` Session 1.34 (line 41) adds an OpenCode reader to `make context-stats`, measures OpenCode's first-turn load in this repo, and documents how to point an agent at a self-hosted model server, so PRISM is proven with a model no vendor hosts. Line 5 requires a comparison against the ForgeKit counterpart.

Line 41 says "on the LAN". The dev host's server binds 127.0.0.1 only, so this session proves one host and documents what a LAN needs.

Everything below was measured on 2026-11-05 on the dev host: OpenCode 1.19.5, one session, one provider id, served by llama.cpp's `llama-server` (build 11963), read with SQLite 3.46.1 in Python 3.14.4. Scripts printed only names, types, counts, integers, ids and booleans. "The bundle" means the JavaScript inside the installed 1.19.5 binary, searched with `rg` and not run.

### Measured: storage

| Fact | Measured |
|---|---|
| Location | `$XDG_DATA_HOME/opencode/opencode.db` or `$HOME/.local/share/opencode/opencode.db`, with `-wal` and `-shm`. The bundle's `r8()` also honours `OPENCODE_DB`, and gives a channel other than `latest`, `beta` or `prod` its own `opencode-<channel>.db` |
| Size | 20 tables, 38 migrations, 1 session, 4 messages, 12 parts |
| Holder | A long-running `opencode web` service holds the database open, so `-shm` is live. `-wal` was 0 bytes when measured |
| Session id | `ses_` plus 12 hex digits and 14 base62 characters, 1 of 1 |
| Working directory | `session.directory`, absolute, equal to this checkout. `message.data.path.cwd` agrees and is not read |
| Start | `session.time_created`, integer milliseconds |
| Sub-agent | `session.parent_id`, null here. The bundle sets it for a child session |
| First request | The first `message` row with `data.role == "assistant"`, by `time_created, id`. In the session, ids and times agree |
| Counts | `message.data.tokens`: `input`, `output`, `reasoning`, `total`, `cache.read`, `cache.write`. Each assistant message has exactly one `step-finish` part holding the same counts |
| Text | `part.data` holds conversation text and tool input. `message.data` holds none in the session |
| V2 tables | `session_message` and `session_input` are written by a separate V2 session path in the bundle. Both have 0 rows here |

### Measured: the session and its load

The schema stores OpenCode's normalised counts, not the provider's raw report, so they were compared with the server's journal.

| Request | input | cache.read | cache.write | output | total | Server `prompt eval` | Server final `n_tokens` |
|---|---|---|---|---|---|---|---|
| 1 | 13,282 | 0 | 0 | 39 | 13,321 | 13,282 | 13,320 |
| 2 | 109 | 13,299 | 0 | 51 | 13,459 | 109 | 13,458 |
| 3 | 1,313 | 13,419 | 0 | 38 | 14,770 | 1,313 | 14,769 |

**Cached tokens sit beside input, not inside it.** Three things agree:

- The server's uncached `prompt eval` equals `input` on all three requests.
- `input + cache.read + output - 1` equals the server's final `n_tokens` on all three.
- The bundle computes `input = max(0, inputTokens - cacheRead - cacheWrite)` for every provider.

`session.tokens_input` and `session.tokens_cache_read` equal the sums of the three rows. `tokens.total` is the provider's own `totalTokens`, so it can be absent.

**A reading taken mid-request is not the load.** `/slots` showed 12,766 during the first request. The journal shows that value at `progress = 0.96`, before `prompt eval ... / 13282 tokens`.

**There is a fourth request.** OpenCode's log has four `stream` lines for the session, and the first, 0.6 s before the agent's own, has `small=true` and `agent=title`. It asks the same model for a title, with about 600 prompt tokens, and the server cancelled it when the run ended. It is not stored in `message`, so no reader of this database can see it.

### Measured: opening the database with no change to any file

Each cell is one read of a synthetic database, comparing SHA-256, mtime and size of all three files before and after. `mode=ro&nolock=1` failed with `SQLITE_CANTOPEN` in the states tried. `mode=ro&immutable=1` behaved like `immutable=1` on rows and files, but bare `immutable=1` opens the database `O_RDWR|O_CREAT` under `strace`, so the reader always passes `mode=ro` with it.

| State | `mode=ro` | `mode=ro&readonly_shm=1` | `immutable=1` |
|---|---|---|---|
| Live writer, frames in `-wal` | Sees rows, **changes `-shm`** | Sees rows, no change | **Misses the rows** |
| Live writer, empty `-wal` | No change | No change | No change, no locks |
| Writer killed, frames, both files left | Sees rows, **changes `-shm`** | Sees rows, no change | **Misses the rows** |
| Writer killed, frames, `-shm` gone | Sees rows, **creates `-shm`** | `CANTOPEN`, no change | **Misses the rows** |
| Clean close, neither file | Sees rows, **creates both** | `CANTOPEN`, **creates `-wal`** | Sees rows, no change |
| Empty `-wal`, `-shm`, no writer | **Changes `-shm`** | No change | No change |
| Empty `-wal`, no `-shm` | **Creates `-shm`** | `CANTOPEN`, no change | No change |
| Frames, every file and the folder read-only | Sees rows, no change | Sees rows, no change | **Misses the rows** |
| Clean close, file and folder read-only | `READONLY_DIRECTORY` | `READONLY_DIRECTORY` | Sees rows, no change |

`mode=ro`, the obvious choice, breaks "never change the files", because it writes read marks into `-shm`. No one mode is right in every state.

Under `strace`, with `mode=ro&readonly_shm=1`: the database and `-shm` open `O_RDONLY`, `-shm` is mapped `PROT_READ`, and no call writes, truncates or removes anything. SQLite still opens `-wal` with `O_RDWR|O_CREAT`, and no URI parameter changes that.

### Measured: a model no vendor hosts

| Evidence | Finding |
|---|---|
| OpenCode's config | One provider id, `baseURL` `http://127.0.0.1:8080/v1`, no API key, no `small_model` |
| The listener | `ss`: 127.0.0.1:8080 only |
| OpenCode's records | 3 of 3 assistant rows name that provider and its model |
| OpenCode's log | 4 of 4 `stream` lines name that provider. `models.dev`, `anthropic`, `openai.com` and `opencode.ai` have 0 hits in the whole log |
| The server's journal | 4 `proxying request` lines at the same times, and the same counts as the stored rows on all three |

**Limits.** OpenCode's log records no URL, so the URL comes from the config, and no packet capture was taken. This proves where model requests went, not all traffic. OpenCode also refreshes a catalog from `models.dev` every 60 minutes (the bundle; the cache file `~/.cache/opencode/models.json` changed after the run). That is not a model request, but it does leave the host. The bundle has `OPENCODE_DISABLE_MODELS_FETCH`, which was not run.

## Decision

### 1. The reader

`OpenCodeReader`, name `opencode`, registered in `READERS` in `tools/prism/context-stats.py`, follows ADR-0020 section 11. It departs from step 3 in one way: a database is not rows of a file, so `rows` does not apply. `open_regular` still does the first read.

`import sqlite3` sits inside `scan`. Python can be built without `_sqlite3`, and a top-level import would stop all three readers with a traceback that shows paths.

### 2. Location

- `$OPENCODE_DB` when it is set and absolute. Any other set value is unusable, so exit 3. OpenCode itself treats an empty value as unset and resolves a relative one under its data folder, so both refusals are stricter than OpenCode, and neither gives a number.
- Otherwise `$XDG_DATA_HOME/opencode/opencode.db`, then `$HOME/.local/share/opencode/opencode.db`, through ADR-0020's `agent_root`.
- A sibling `opencode-<channel>.db` counts as unreadable, as a `.jsonl.zst` does, because it may hold this checkout's sessions. An absolute `$OPENCODE_DB` turns that count off.

### 3. The open rule

| `-wal` | `-shm` | Open with |
|---|---|---|
| Absent | Either | `mode=ro&immutable=1` |
| Present | Present | `mode=ro&readonly_shm=1` |
| Empty | Absent | `mode=ro&immutable=1` |
| Has frames | Absent | Refuse: exit 3, location unusable |

Before opening, `open_regular` reads the first 20 bytes, so a FIFO cannot hang the reader and a symlink is refused. A file whose bytes 18 and 19 are not WAL format is malformed, which also covers a file that is not a database, because the rule was measured only on WAL. A zero-byte file is no data.

`immutable=1` takes no locks, so after that read the database's mtime and size and `-wal`'s size are compared again. Any change means the answer is not trusted, so exit 3.

### 4. First turn and load

**First turn:** the first assistant `message` row, the first request that carries the agent's context. The title request is excluded: it is never stored and is not what the agent loaded. So ADR-0020's "first API request" means the agent's first here, not the first the server receives.

**Load:** `tokens.input + tokens.cache.read + tokens.cache.write`, printed as `input_tokens`, `cache_read_tokens` and `cache_write_tokens`. This is Claude Code's shape, not Codex's.

**Started:** `session.time_created`. A value outside 10^11 to 10^14 is damage, which rejects a time in seconds.

### 5. Skipped and malformed

| Case | Result | Known from |
|---|---|---|
| `parent_id` set | Skipped | The bundle |
| The first reply's `time.created` before the session row | Skipped | The bundle: `Session.fork` copies rows, keeps their times and sets no parent |
| No reply, or a zero row not yet completed, or one with `error` | Skipped | The bundle: a row starts at zero |
| A completed row with zero load | Malformed | Not expected in any state |
| A count that is missing, a string, a bool, a float, negative or above 10^12 | Malformed | ADR-0020 section 8 |
| `total` present and below the load | Malformed | Counting cached tokens twice would do this |
| Not exactly one `step-finish` part, or one that differs from the message | Malformed | 3 of 3 measured |
| A row before the first reply with a role other than `user` | Malformed | It may have been the first turn |
| Any `session_message` row for the session | Malformed | That path has never been measured |
| Bad JSON, a bad id, a bad time, a missing table or column | Malformed | ADR-0020 section 8 |
| A `directory` that is relative or empty | Unreadable, and the report is not an answer | ADR-0020 section 5 |

The match on `directory` is exact, so a session started in a subdirectory is not counted, as in ADR-0020 section 5.

### 6. Privacy

`part` rows are filtered in SQL with `json_extract(data, '$.type') = 'step-finish'`, so conversation text never reaches Python. `title`, `slug`, `summary_diffs` and tool input are never selected. ADR-0020 section 9 otherwise holds, with one extension: the report may print a validated OpenCode id as well as a validated UUID.

### 7. Changes to the core

- `require_printable` accepts `ses_[0-9a-f]{12}[0-9A-Za-z]{14}`.
- The trend prints an OpenCode id's last 8 characters, because its first 8 stay nearly the same for weeks.
- The "readers exist for" list joins with commas.

ADR-0020 sections 6 and 9 keep their text. This ADR adds `opencode` to section 6's exact names and the id above to section 9.

### 8. Self-test

`tools/prism/context-stats-gate-test.sh` builds each database at run time, from hand-written table definitions with the measured column names and a canary in every content field. No real row is copied.

| Group | What it checks |
|---|---|
| 21 golden and trend | Exact report and trend; a later turn, user rows, ties, an absent `total`; another session's V2 row |
| 22 matching | Another directory, a prefix lookalike, dots and spaces, a symlink, two checkouts, a relative or empty `directory`, a subdirectory |
| 23 skipped | Child, fork, no reply, no messages, running, failed; an archived session counts |
| 24 malformed | Each bad count, `total`, each step-finish failure, garbled rows, a bad id and time, V2 rows, missing tables and columns, a non-database, a non-WAL database |
| 25 empty and missing | No folder, empty folder, zero bytes, symlink, FIFO, directory, unreadable file, another channel, an unlistable folder |
| 26 read-only | Every state in section 3 with hash, time and size compared; rows only in `-wal`; `bwrap`; `strace`; a path holding `?`, `#`, `%` and a space; a change during a read with no locks |

Groups 00, 01, 13 to 19 are extended: cross-format cases, the location variables, exits, privacy, the recipe, and one sabotage for each field read and each wrong open mode.

### 9. Documentation

`docs/SETUP.md` "A self-hosted model" gives what any agent needs, OpenCode's provider config as the measured example, what a LAN changes, and what to expect. Its LAN flags come from `llama-server --help` and were not run.

### 10. Mapping against ForgeKit

| ForgeKit item | GupPy location | Status | Reason |
|---|---|---|---|
| `tools/prism/context-stats.php`, first-turn sum of usage fields | `OpenCodeReader` | Adapted | Same beside-input sum, on a different store |
| `composer prism:context-stats` | `make context-stats AGENT=opencode` | Adapted | ADR-0020's runner |
| `docs/SETUP.md`, one agent | `docs/SETUP.md` "A self-hosted model" | Not ported | ForgeKit has no OpenCode, llama or OpenAI-compatible text, so there is nothing to port |
| ADR-0006 and ADR-0048, "self-hosted" alternatives | None | Not ported | They are about SMTP and alerting, not model hosting |
| No pip-audit item | ADR-0010 lines 46 and 259 | Not ported | ForgeKit's audit uses Composer, so this correction is GupPy's own |

## Consequences

- **This repo's OpenCode first-turn load is on record:** 13,282 tokens, one session.
- **One session is the whole sample.** Other providers, TUI sessions, forks, sub-agents, compaction, failed requests and the V2 path are designed from the 1.19.5 bundle and were not measured. Another release may exit 3, so treat other versions as unverified until re-measured.
- **The reader can leave an empty `-wal` in one narrow case.** If OpenCode's last process exits between the reader's `lstat` and SQLite's open, SQLite's `O_CREAT` makes an empty file. SQLite treats that as no WAL. While a service holds the database, as on the dev host, it cannot happen.
- **The reader takes byte-range locks,** which change no bytes. A writer that needs them waits, and OpenCode's `busy_timeout` is 5,000 ms.
- **A crash that loses `-shm` while `-wal` has frames exits 3** until OpenCode next opens the database. No mode can read that state without creating a file.
- **The title request's cost is invisible** to this report. On a slow self-hosted server it runs beside the first request and competes for the same CPU.
- **An imported session counts,** if its `directory` matches, because nothing in the row marks it.
- **A self-hosted model is proven on one host, not on a LAN.** The server is not reachable from other hosts.
- **OpenCode still reaches `models.dev`** with a self-hosted model. `docs/SETUP.md` names the switch.
- **Python 3.12 was not run,** as in ADR-0020. `readonly_shm` needs a SQLite that can read WAL read-only, which the dev host's has. A failure there is `CANTOPEN`, so exit 3, not a wrong number.
- **Reconsider if:**
  - `session_message` gains rows on a host, which is the trigger to measure the V2 path;
  - a second provider or release gives a session, which is the trigger to re-measure the counts;
  - OpenCode documents its database or ships its own first-turn report;
  - a LAN server exists, which can then be proven rather than described.

## Alternatives considered

- **`mode=ro` alone:** it changes `-shm` and creates missing files (measured).
- **`immutable=1` alone, refusing any `-wal` with frames:** it never opens `-wal`, but it fails "still sees committed WAL data", exits 3 during any live session, and takes no locks.
- **`mode=ro&readonly_shm=1` alone:** it creates an absent `-wal` (measured).
- **Copying the three files first:** a temp write, a race across three files, and a copy of private text on disk.
- **`opencode export` or another agent command:** it spawns a child and starts the agent's own code, and ADR-0020 forbids both here.
- **`session.tokens_*`:** those are session totals, not a first request.
- **`step-finish` parts as the only source:** the message row is what is ordered and read, and the part serves better as its check.
- **Requiring `total == input + cache.read + cache.write + output`:** it holds on all three requests, but `total` is the provider's own number, and reasoning was 0 throughout, so a provider that adds it would fail for no reason.
- **Checking the SQLite magic bytes separately:** the WAL bytes and SQLite's own `NOTADB` already make such a file malformed, so no test could tell the check was there.
- **Counting the title request:** it is not stored, and it is not what the agent loaded.

## AI assistant note (do not delete)

This ADR governs behavior; it is not where you add new module-API documentation,
and the module's `README.md` is not where it goes either. Do not add any of these
H2 sections to `src/<module>/README.md`:

- `## Allowed Module Interface` — query the code-graph tool instead.
- `## Allowed Dependencies` — encoded in `tools/prism/importlinter.ini`.
- `## Known Callers` — query the code-graph tool instead.
- `## Subscribed Events` — graph-discoverable; the event envelope contract lives in an ADR.

Load-bearing semantic invariants (write-only, append-only, never-throws, no-PII,
idempotency, ordering) belong in the module README's `## Hard Rules` section.
The `readme-sections` gate (run by `make verify`) fails the commit if any of the
four headers above appear in a module README.

## References

- `docs/ROADMAP.md` lines 5 and 41 (Session 1.34).
- **OpenCode 1.19.5, the installed binary, read-only:** `r8()` (location), the usage function (`input`, `total`), `Session.fork`, the `session_message` projector, the `models.dev` refresh.
- **llama.cpp `llama-server`, build 11963:** `--help` (`--host`, `--api-key`, `--api-key-file`, `--ssl-key-file`, `--ssl-cert-file`) and the service's journal.
- **ForgeKit-PRISM, read-only:** `tools/prism/context-stats.php`, `composer.json` (`prism:context-stats`), `docs/SETUP.md`, ADR-0006, ADR-0048.
- **Related ADRs:** [ADR-0010](0010-pip-audit-dependency-audit-gate.md), [ADR-0020](0020-context-stats-and-per-agent-transcript-readers.md), [ADR-0021](0021-auto-loaded-instruction-budget-and-reference-docs.md).
- **This change's files:** `tools/prism/context-stats.py`, `tools/prism/context-stats-gate-test.sh`, `docs/SETUP.md`, `Makefile` (a comment), `docs/adr/0010-pip-audit-dependency-audit-gate.md`, `docs/adr/README.md` and this ADR.
