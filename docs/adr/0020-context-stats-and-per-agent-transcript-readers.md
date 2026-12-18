---
id: "0020"
title: "Context stats and per-agent transcript readers"
status: accepted
date: 2026-11-04
deciders: [Justin Bodnar]
governs: [all]
notes: "Session 1.31 corrected the Codex statements after Session 1.32 measured the reader. The decisions are unchanged."
---

# ADR-0020: Context stats and per-agent transcript readers

- **Status:** Accepted
- **Date:** 2026-11-04
- **Deciders:** Justin Bodnar

## Context

`docs/ROADMAP.md` Session 1.27 (line 34) ports ForgeKit's `tools/prism/context-stats.php` and `composer prism:context-stats` as `make context-stats`, so that `AGENTS.md`'s "Watch the orient-phase floor" has a measurement. Line 5 requires a comparison against the ForgeKit counterpart (commit fce1c5f). ForgeKit has no self-test and no ADR for it.

GupPy-PRISM must not be usable with only one AI vendor, so transcripts are read through one interface with one reader per agent. **Both transcript formats are undocumented and may break at any release of either agent.** That fact drives most of this decision: a change must surface as a failure, not as a plausible wrong number.

**First-turn load** is the prompt size of a session's first API request: what the agent had loaded before it did anything. It includes the first user message, so a long pasted brief raises it. It measures context size, not cost.

### Measured: Claude Code

Measured on 2026-11-04 on the dev host: Claude Code 2.1.318, 25 transcripts, 81 MB, one project directory. Only key names and numbers were printed.

| Fact | Measured |
|---|---|
| Location | `<config>/projects/<encoded checkout>/<session uuid>.jsonl` |
| Row types | 18. The first row is `mode`, with no timestamp |
| Repeated rows | One API response is written as several rows: 4,205 rows for 1,414 responses. All 2,791 repeats carry identical input and cache fields |
| Usage fields | `input_tokens`, `cache_creation_input_tokens` and `cache_read_input_tokens` are integers on every assistant row |
| Identity | The file stem equals `sessionId` in 25 of 25, with one id per file |
| `cwd` | The first `cwd` equals the checkout in 25 of 25. Three files later change it, because it follows the session's directory |
| Timestamps | Every one has the form `YYYY-MM-DDTHH:MM:SS.mmmZ`, but 638 steps run backwards |
| Early stop | The first assistant row comes after 40-52 rows. Stopping there read 1,165 lines in 37 ms for all 25 files |
| `<synthetic>`, sidechain and fork rows | None in these files. The binary holds a `<synthetic>` model marker, and copies a parent's rows into a fork with a new `sessionId` and a `forkedFrom` key. Subagent transcripts live in `<session>/subagents/` |

A session with rows but no assistant reply first appeared during this session's own real run: a 26th transcript with 6 rows, counted as skipped.

**Baseline on that host:** min 50,495, median 59,684, mean 59,035, max 63,166 tokens over 25 sessions, with daily medians rising from 56,402 to 59,684 to 62,448 between 11-02 and 11-04. ForgeKit's own figures disagree with each other (`~5K` in the script, `~15K` in its trend, `~28K` in its `AGENTS.md`), and none is a measurement of this repo.

Claude Code deletes transcripts after `cleanupPeriodDays`, 30 by default, so that is the trend's horizon.

### Measured once: Codex CLI

**Session 1.32 measured this reader on the dev host:** Codex CLI 0.166.0, one main session, first real run correct, 22,372 first-turn tokens with a 123-char prompt (ADR-0021). Its report header no longer carries a label. That is one sample, so the table below stays as the design's sources rather than as measured facts. The reader was designed, before Codex was on the host, from OpenAI's source (the `main` branch, fetched 2026-11-04) and two third-party parsers:

| Fact | Source |
|---|---|
| `$CODEX_HOME` or `~/.codex`, then `sessions/YYYY/MM/DD/rollout-<ts>-<id>.jsonl` | `recorder.rs` (`codex_home()`, date folders, name format). The variable's name and default come from third-party guides |
| The first line is session meta, and every line has a top-level `timestamp` | `recorder.rs` (`RolloutLineRef`) |
| `payload.id`, `.cwd`, `.source`, `.forked_from_id` | `protocol.rs` (`SessionMeta`) |
| `type` and `payload` line tags, `event_msg` with `payload.type == "token_count"` | **Third-party only** (agent-top-core, verified on Codex 0.149; llm-tokei). `RolloutItem`'s definition was not found in OpenAI's source. The real run read both tags on 0.166.0 |
| `payload.info` is null on rate-limit-only events | agent-top-core; `TokenCountEvent.info` is an `Option` in `protocol.rs` |
| `info.last_token_usage` is one response; `info.total_token_usage` is cumulative | `protocol.rs`, agent-top-core, llm-tokei |
| `input_tokens` includes `cached_input_tokens` | `protocol.rs` (`non_cached_input = input_tokens - cached_input`) |
| Rollouts at least 7 days old may become `.jsonl.zst`, and the plain file is removed | `compression.rs`. Whether this is on by default could not be determined |
| Forks can copy history into a new file; sub-agents have their own `source` | `recorder.rs`, `protocol.rs` (`SessionSource`, `SubAgentSource`) |

### Matching a session to a checkout

ForgeKit encodes the working directory by replacing `/` with `-`. The only project directory on the dev host contains no dot or underscore, so both formulas give the same name there and the real directory cannot tell them apart. Two other sources can:

- **The installed binary:** `e.replace(/[^a-zA-Z0-9]/g,"-")`, and above 200 characters, the first 200 plus `-` plus a hash. The regex has no `u` flag, so it works on UTF-16 units.
- **Claude Code's docs:** "every character other than letters and digits replaced by `-`" (stated for the scratchpad's `<project>`), and `claude purge` shows the same slug shape under `projects/`.

So ForgeKit's formula misses any checkout with a dot, underscore or space, and exits 0. The encoding also loses information: `/srv/a-b`, `/srv/a_b` and `/srv/a.b` all become `-srv-a-b`, so one directory can hold several checkouts' sessions.

Codex groups rollouts by date, not by directory, and records the working directory in `payload.cwd` on the first line.

## Decision

### 1. The tool

`tools/prism/context-stats.py`, stdlib only, mode 100644, no shebang. `make context-stats` reports the latest session; `TREND=1` reports across sessions; `AGENT=<name>` picks one reader. It targets the repository it lives in (ADR-0015 section 2).

It is advisory: not a verify stage, not a gate goal, not in CI. It reports a number and sets no target, threshold or alert. `AGENTS.md` watches the trend, and no floor is chosen until someone has a reason to choose one.

### 2. The reader interface

```python
@dataclass(frozen=True)
class FirstTurn:
    session_id: str
    started_at: datetime
    total: int
    parts: tuple[tuple[str, int], ...]   # labelled, per vendor

@dataclass(frozen=True)
class ScanResult:
    sessions: tuple[FirstTurn, ...] = ()
    skipped: int = 0
    malformed: int = 0
    unattributable: int = 0
    blocked: bool = False                # root unusable, or a newer rollout it cannot attribute

class Reader(Protocol):
    @property
    def name(self) -> str: ...
    def scan(self, environ: Mapping[str, str], home: Path, checkout: Path) -> ScanResult: ...
```

Readers never print. The core orders sessions, computes statistics, prints and picks the exit code. `name` is a property because a plain `name: str` Protocol member rejects frozen dataclass implementers under mypy strict.

### 3. The Claude Code reader (measured)

- **Root:** `$CLAUDE_CONFIG_DIR` when it is set and absolute, otherwise `$HOME/.claude`.
- **Sessions:** regular files named exactly `<uuid>.jsonl` in the project folder, not recursively. `<session>.orphaned-*.jsonl` and `subagents/*.jsonl` are not sessions.
- **First turn:** the first row with `type == "assistant"`, `isSidechain` not true and `message.model` not `<synthetic>`.
- **Load:** `message.usage.input_tokens + cache_creation_input_tokens + cache_read_input_tokens`.
- **Started:** the earliest `timestamp` among the rows read.
- **Forks:** a first turn carrying `forkedFrom` is skipped, because it is the parent's.

### 4. The Codex reader (measured once)

- **Root:** `$CODEX_HOME` when it is set and absolute, otherwise `$HOME/.codex`.
- **Attribution:** the first line must be `type == "session_meta"` with an absolute `payload.cwd`. A rollout from another directory is closed after that one line, and later `turn_context` values are ignored.
- **First turn:** the first `event_msg` with `payload.type == "token_count"` and a non-null `payload.info`.
- **Load:** `payload.info.last_token_usage.input_tokens`. Cached tokens are printed as a subset and never added: using Claude Code's sum here would double-count them.
- **Started:** the first line's top-level `timestamp`.
- **Skipped:** a non-null `forked_from_id`, a `source` object with a `subagent` or `internal` key, or no `token_count` yet.
- **Check:** at the first event, `total_token_usage.input_tokens` must equal `last_token_usage.input_tokens`. This began as a guess at a format nobody here could measure. It held on the one real run, and it stays so that a format change fails loudly rather than printing a bad number.

### 5. Matching

The directory comes from the encoding (a prefix scan above 200 characters, so the hash is never reimplemented), and each transcript's first `cwd` then decides. The `cwd` must be an absolute string and must equal the checkout after `realpath`. `realpath("")` returns the process's own directory, so a relative value would otherwise match.

The match is exact, so a session started in a subdirectory is not counted, and the report says "started at this checkout's root".

**Residual:** the binary has a second project-directory branch behind two internal conditions, which was not traced. A path that takes it gives "no data", not a wrong number.

### 6. Agent selection

`--agent NAME` (make: `AGENT=NAME`), and with no flag every reader reports in its own section. Names are exact: `claude-code` and `codex`. An agent with no reader gets "unsupported" and exit 5, never a fallback.

- **No auto-detect:** `AI_AGENT` and `CLAUDECODE` are set inside a Claude Code session, but an agent's variables would not reach a human's plain shell, and Codex's markers are not a documented interface.
- **No `project.toml` key:** one checkout can have sessions from both agents, and a key would tie the repo to one vendor.
- **No cross-agent statistics:** the tokenizers and prompts differ.

### 7. Exit codes

| Exit | Meaning | Reason |
|---|---|---|
| 0 | Report printed | ADR-0015: only exit 0 is an answer. A high load never fails |
| 1 | Tool fault: a reader failed, or the output could not be written | Constant text only, and the other readers still print |
| 2 | Bad flag | As in ADR-0015 |
| 3 | Malformed: the data exists but cannot be trusted | As ADR-0015's exit 3. This is how a format break announces itself |
| 4 | No data for this checkout | As ADR-0015's exit 4. ForgeKit exits 0 here, which reads as a measurement |
| 5 | Unsupported agent | Never falls back to another reader |

Reader states, first match wins:

| State | When |
|---|---|
| `FAULT` | The reader raised something unexpected |
| `MALFORMED` | Any transcript attributed to this checkout is malformed |
| `UNKNOWN` | The root variable is set but not absolute; the root exists but cannot be listed; there are no sessions but some files it cannot attribute; or a plain rollout it cannot attribute is newer than the session it would report |
| `OK` | It has sessions |
| `NO-DATA` | None of the above |

Overall: any `FAULT` gives 1; otherwise any `MALFORMED` gives 3; otherwise any `OK` gives 0; otherwise any `UNKNOWN` gives 3; otherwise 4. Good results print first, and the counts always print.

**Through make, any non-zero exit becomes make's 2** (measured). The distinct codes exist only when the script runs directly, so the message line carries the meaning.

### 8. Strictness

A wrong number is worse than no number, so ForgeKit's silent paths become failures:

- A garbled or non-object line before the first turn is malformed, because it may have been the first turn. The exception is a final line with no newline, which is a live session mid-write.
- A missing, string, bool, float or negative usage field is malformed, not zero. So is a zero total, or a value above 10^12.
- A missing, bad or naive timestamp, a `sessionId` that differs from the stem, a non-UUID id, or a first turn reached with no `cwd` seen is malformed. Timestamps must pass a strict ASCII pattern before `fromisoformat`, because Python versions accept different forms.
- A per-file `ValueError`, `TypeError`, `OverflowError`, `RecursionError` or `OSError` counts that file and is never formatted.
- One opener uses `O_NOFOLLOW|O_NONBLOCK` and checks for a regular file, so a FIFO cannot hang a reader.

An empty file, or a session with no first turn yet, is skipped and counted. A zero-byte rollout is ignored.

### 9. Privacy

Transcripts hold conversation text and possibly secrets. On both streams the script prints only constant text, integers, UTC timestamps and validated UUIDs: no path, `cwd`, model name or transcript text.

- Readers stop at the first turn, so later rows are never parsed.
- Flags are parsed by hand with constant errors, because argparse echoes raw arguments, control bytes included.
- Ids and labels are checked with `re.fullmatch` and ASCII classes, because `uuid.UUID` accepts braces and non-ASCII digits.
- `main()` ends in a constant-text catch-all, so no traceback can show a path.
- Fixtures are synthetic. No real transcript enters the repository.

### 10. Interpreter and recipe

`.venv/bin/python -I -B -S`. ADR-0006 rejected a second interpreter path, and ADR-0017's system `python3` exists only because doctor must report a missing `.venv`. `-S` adds to the house `-I -B`: `.venv` holds `a1_coverage.pth`, which `site` processes even under `-I`, and with `-S` a third-party import fails at run time, so "stdlib only" is enforced. The script spawns no child, so there is no `env -i`.

The recipe pins its shell and uses `override` paths. `TREND` and `AGENT` count only when their origin is `command line`, so an ambient `AGENT` variable cannot narrow the report. `MAKEFLAGS='AGENT=x'` reports that same origin, and the recipe cannot tell. `TREND` must be exactly `1`. It is not a gate goal: make's flags can change the exit status but not the numbers, and nothing trusts a verdict.

### 11. Adding a reader for another agent

1. **Measure.** Inspect real transcripts read-only, printing only key names and numbers. Record the location, the fields, how a session records its working directory, and what "first request" means there. If none exist on the host, mark the reader unmeasured in `UNMEASURED` and in this ADR's successor, and design from cited sources.
2. **Define the load** as the prompt size of the first request. Check whether cached tokens are inside or beside the input count: Claude Code and Codex differ.
3. **Write the class** with the `Reader` shape: `name` and `scan`, returning a `ScanResult`. Use `open_regular` and `rows`, count anything untrustworthy, and never print.
4. **Register it** in `READERS`.
5. **Add fixtures and sabotage** to `tools/prism/context-stats-gate-test.sh`: golden, matching, malformed, empty and missing groups, a cross-format case, and a sabotage entry for each field it reads.
6. **Record it** in a new ADR that extends this one.

When an existing reader starts failing with exit 3 after an agent upgrade, re-measure its format the same way before changing it.

### 12. Self-test

`tools/prism/context-stats-gate-test.sh` (mode 100755) runs on demand and is not chained into `make verify`. It needs make, git, timeout, strace, bwrap, mkfifo, realpath, sha256sum and `.venv`, never reaches the network, and never skips. Every transcript is hand-written synthetic JSONL built at run time, with a canary in each content field.

| Group | What it checks |
|---|---|
| 00 shape | Modes, stdlib-only imports, only the core prints; not in the chain, `GATE_GOALS` or CI; the docs' wiring |
| 01 Claude golden | Exact output; values chosen so every sum decomposes uniquely |
| 02 Claude trend | Order, median (odd and even), mean, min, max, integers only |
| 03 Claude selection | `.orphaned-`, `subagents/`, other names, a directory, a FIFO, a symlink |
| 04 Claude first turn | Repeated rows, `<synthetic>`, sidechain, fork, earliest timestamp, reversed file times |
| 05 Claude matching | Dots, underscores, spaces, a non-BMP character; a shared folder; over 200 characters; a subdirectory; symlinks; a relative or missing `cwd` |
| 06 Claude malformed | Each bad line, field and timestamp; deep nesting; an unreadable file; truncated lines |
| 07 Claude empty and missing | No root, no folder, empty folder, empty file, no reply, no `sessionId`, an unlistable folder |
| 08 Codex golden and trend | No double count, null `info`, later events ignored, date folders |
| 09 Codex matching | Another directory, a prefix lookalike, later `turn_context`, dots and underscores, an empty `cwd` |
| 10 Codex skipped | Fork, sub-agent, internal, no `token_count`; `exec` counts |
| 11 Codex malformed | Legacy and garbled first lines, bad counts, `.zst`, a FIFO, newer and older unreadable rollouts |
| 12 Codex empty and missing | No root, empty tree, zero-byte rollout, wrong depth |
| 13 cross-format | Each reader reads only its own format, and neither prints a number for the other's |
| 14 agent selection | Default, each name, unsupported and hostile names, both root variables, relative roots, ambient agent markers |
| 15 exit matrix | Each code, every state combination, a reader fault, `/dev/full`, a closed stdout, a closed pipe |
| 16 privacy | No canary, `cwd`, path or `HOME` on either stream; canaries in id and timestamp fields and in bad flags |
| 17 read-only | Under strace: no write, no socket, no child, an unrelated project never opened. Sealed under bwrap. Byte-identical transcripts |
| 18 recipe | The real target: `TREND`, `AGENT`, refusals, ambient variables, a missing interpreter or script, inert overrides, quoting |
| 19 sabotage | Each deliberate break to a copy of the script must pass the named case on the clean copy, fail it on the mutant, and reach the group's end marker |
| 20 real tree | Every group ran to its end; snapshot unchanged; no process left; temp dir gone |

### 13. Mapping against ForgeKit

| ForgeKit (fce1c5f) | GupPy | Status | Reason |
|---|---|---|---|
| `tools/prism/context-stats.php` | `tools/prism/context-stats.py` | Adapted | Python, stdlib only, behind a reader interface |
| `composer prism:context-stats` | `make context-stats` | Adapted | Make is this repo's runner |
| `--trend` | `--trend`, `TREND=1` | Ported | Same report, per agent |
| First-turn sum of the three usage fields | Claude Code reader | Ported | Measured correct |
| Claude Code only | Reader interface, Codex reader, unsupported message | Adapted | ROADMAP line 34 |
| `HOME` root with a hard-coded host fallback | `$CLAUDE_CONFIG_DIR` or `$HOME/.claude` | Adapted | The docs say the variable moves session history; rule 9 forbids the host name |
| Encoding `/` to `-` | Every non-alphanumeric to `-`, then a `cwd` check | Adapted | Wrong for `.`, `_` and spaces, and lossy |
| `getcwd()` as the checkout | The script's own repository root | Adapted | ADR-0015 section 2 |
| `glob *.jsonl` | Exactly `<uuid>.jsonl` | Adapted | The glob also matches `<session>.orphaned-*.jsonl` |
| Latest by `filemtime` | Latest by earliest transcript timestamp | Adapted | Testable, and the trend already sorts by start |
| Bad JSON line skipped | Malformed | Adapted | Skipping can report the second turn as the first |
| Missing usage field read as 0 | Malformed | Adapted | Gives a wrong number silently |
| Median `[count/2]` of an unsorted list | `statistics.median` | Adapted | A ForgeKit bug: measured 59,424 against a true 59,684 |
| Trend `turns` column, `Assistant turns` | None | Not ported | The human rejected turn counts. They count rows, not responses: 4,205 against 1,414 (x2.97) |
| Session-wide cumulative totals, cost figures | None | Not ported | The human rejected them. They overcount x2.87 here, line 34 asks for the first turn, and they need a whole-file read |
| `~5K` target, `~15K` floor, `STATUS` line | None | Not ported | ForgeKit's own numbers disagree, and this repo measures 50-63K |
| Session id and file name printed | Session id only | Adapted | Privacy |
| Error text with `cwd` and paths | Constant text | Adapted | Privacy |
| Exit 0 on no data, 1 on an unreadable file | Section 7 | Adapted | Exit 0 reads as a measurement |
| `AGENTS.md` L96 cost figures and 150K note | None | Not ported | ForgeKit's dollar figures; `AGENTS.md` already labels its inherited figures |
| `AGENTS.md` L98-100 | `AGENTS.md` "Session economics" | Ported | Already present, unchanged |
| `AGENTS.md` L101 `--trend` line and ~28K/~35K | `AGENTS.md` "Watch the orient-phase floor" | Adapted | Names the command, with no fixed numbers |
| `PROBLEMS-TO-TACKLE.md` section 1 "Context bloat / rot" | None | Not ported | ROADMAP line 35 (Session 1.28) |
| No self-test, no ADR | `context-stats-gate-test.sh`, this ADR | Adapted | ROADMAP lines 5 and 34 |

## Consequences

- **`AGENTS.md` has a measurement.** Any agent or human can see whether startup is growing, without a vendor's own dashboard.
- **Both readers can break without warning.** The strict rules turn a format change into exit 3 and a message rather than a wrong number. An upgrade can therefore make the command fail until a reader is re-measured.
- **The Codex reader has seen one real session.** It read Codex 0.166.0 correctly. Another release may exit 3, most likely at the `total == last` check or the third-party line tags, so treat other versions as unverified until re-measured.
- **`.jsonl.zst` rollouts are counted, not read.** Their `cwd` is inside the compressed data, so the count is host-wide, and `AGENT=codex` alone can exit 3 because of another project's rollouts. If compression is on by default, the Codex trend sees about 7 days. The human rejected reading them for now. `compression.zstd` works on Python 3.14, but this repo's floor is 3.12, so results would vary by host.
- **Archived Codex sessions are not read,** only live ones.
- **A session started in a subdirectory is not counted,** because the match is exact.
- **The latest session can be older than the newest transcript:** one with no first turn yet is skipped, and the skipped count says so.
- **The trend's horizon is the agent's retention,** 30 days by default for Claude Code.
- **`make context-stats` reads private transcripts,** so it is deliberately not in `AGENTS.md`'s pre-approved list. The self-test reads only synthetic ones, and it is.
- **Python 3.12 was not run.** The dev host has 3.14 only. mypy targets 3.12, and the strict timestamp pattern removes the one version gap found.
- **Reconsider if:**
  - a Codex rollout on a host reaches 7 days: that is the trigger to see whether it becomes `.jsonl.zst` and to revisit reading it. The earlier trigger, a host with real rollouts, fired in Session 1.32, and the "unmeasured" label is gone;
  - `requires-python` reaches 3.14, which makes `compression.zstd` available everywhere;
  - either vendor documents its format or ships its own first-turn report;
  - a floor is chosen, which would need its own decision and evidence.

## Alternatives considered

- **Porting session-wide totals and turn counts, deduplicated by `message.id`:** rejected by the human. Line 34 asks for the first turn, and Codex would need its own definitions.
- **Auto-detecting the agent from the environment:** a guess, and it fails from a plain shell.
- **A `project.toml` key for the agent:** ties the repo to one vendor.
- **A verify stage or a threshold:** nothing here has a floor to enforce, and a vendor's release could then block every commit.
- **`argparse`:** echoes raw arguments, control bytes included, to stderr, and adds color under `FORCE_COLOR` on 3.14.
- **System `python3`:** a second interpreter path, with no need to work without `.venv`.
- **Scanning every project directory for a matching `cwd`:** robust, but it opens other projects' transcripts for no gain.
- **Reproducing the over-200-character hash:** a private function of an agent's bundle; the prefix scan and `cwd` check make it unnecessary.
- **Treating `.jsonl.zst` as absent:** it would claim "no data" about files that may hold this checkout's sessions.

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

- **ForgeKit-PRISM commit fce1c5f:** `tools/prism/context-stats.php`, `composer.json` (`prism:context-stats`), `AGENTS.md` lines 96-101, `PROBLEMS-TO-TACKLE.md` section 1.
- `docs/ROADMAP.md` lines 5 and 34 (Session 1.27); line 38 (Session 1.31).
- **OpenAI Codex source, `main`, fetched 2026-11-04:** [`protocol.rs`](https://raw.githubusercontent.com/openai/codex/main/codex-rs/protocol/src/protocol.rs), [`recorder.rs`](https://raw.githubusercontent.com/openai/codex/main/codex-rs/rollout/src/recorder.rs), [`compression.rs`](https://raw.githubusercontent.com/openai/codex/main/codex-rs/rollout/src/compression.rs).
- **Third-party Codex parsers:** [agent-top-core](https://docs.rs/crate/agent-top-core/latest/source/src/harness/codex.rs), [llm-tokei](https://docs.rs/crate/llm-tokei/latest/source/src/sources/codex.rs).
- **`CODEX_HOME` and layout, third-party:** [codex-session](https://github.com/shonenada/codex-session), [exploring-codex-sessions](https://www.skills.sh/jlreyes/agent-history-skills/exploring-codex-sessions).
- **Claude Code docs:** [.claude directory](https://code.claude.com/docs/en/claude-directory) (encoding, retention, set-aside files, subagents, plaintext storage), [settings](https://code.claude.com/docs/en/settings) (`CLAUDE_CONFIG_DIR`).
- **Encoding, third-party:** [csift `path.rs`](https://docs.rs/crate/csift/0.10.2/source/src/path.rs), [issue 7009](https://claudeissues.com/issue/7009-path-encoding-collision-directories-with-dashes-conflict-with-path-separators).
- **Related ADRs:** [ADR-0006](0006-readme-sections-doc-structure-gate.md), [ADR-0007](0007-mypy-type-check-gate.md), [ADR-0011](0011-bandit-semgrep-security-gate.md), [ADR-0012](0012-gate-runner-hardening-against-make-environment.md), [ADR-0015](0015-code-graph-tool-and-fail-closed-query-wrapper.md), [ADR-0017](0017-dev-host-bootstrap-and-doctor-check.md), [ADR-0021](0021-auto-loaded-instruction-budget-and-reference-docs.md).
- **This change's files:** `tools/prism/context-stats.py`, `tools/prism/context-stats-gate-test.sh`, `Makefile`, `AGENTS.md` (the orient-phase line and the self-test list), `PRISM.md` line 45, `docs/adr/README.md` and this ADR.
