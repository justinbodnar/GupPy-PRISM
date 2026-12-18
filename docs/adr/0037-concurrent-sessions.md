---
id: "0037"
title: "Concurrent sessions"
status: accepted
date: 2026-11-19
deciders: [Justin Bodnar]
governs: [all]
notes: "Extends ADR-0024 (the overlay location's in-use check and the server refusal's text), ADR-0025 (state-root attribution, the real-tree snapshot and the sharing notes at the overlay level) and ADR-0026 (the developer's state roots). Their bodies are unchanged; this ADR alone records the extensions."
---

# ADR-0037: Concurrent sessions

- **Status:** Accepted
- **Date:** 2026-11-19
- **Deciders:** Justin Bodnar

## Context

On 2026-11-19 three developer attempts ended `violated`, each on one added `~/.claude/projects/*/memory` folder. One was made by a Claude Code session in another repo, outside the sandbox. Two were made by the developer's own `claude -p` inside it. The runner could not tell them apart. It bound each `rw` state root as the real directory and compared that directory before and after (ADR-0024 D3, ADR-0025 section 4). A planner's change was pinned by time, so an outside write while one planner was alive was pinned on it, and the developer had no attribution at all.

ADR-0025 had measured the fix and named its trigger. Its M27 (line 30) put a second overlay on a state root and found a plant only in that planner's upper layer. Its "Reconsider if: a real run shows a parallel false positive" (line 227) is met: session 20261119-200506-71d910 was voided by another repo's session. ADR-0025 rejected the overlay for two reasons (line 231): transcripts would need copying back for `make context-stats` (ADR-0020), and Codex's SQLite files cannot be merged back.

The human's request: no planner or developer run may be stopped, voided or refused by another session on the host, whether another repo's Orchestrator, runner, planners or developer, or the human's own sessions. A sandboxed agent's own writes to its guard paths must still count, for every agent's guards.

### Measured on this host, 2026-11-19

The Orchestrator measured these with bubblewrap 0.11.1 on kernel 7.0.0-42, with `/tmp` on tmpfs and the home directory on ext4. bubblewrap cannot start inside the developer's sandbox, so the developer used them as given.

| # | Measured | Result |
|---|---|---|
| P4, P5 | `--ro-bind ~/.claude ~/.claude`, then `--overlay-src <projects> --overlay <upper> <work> <projects>`, then `--ro-bind` over a guard match, in that order | Inside, a write to the guard match and one to `~/.claude/settings.json` both fail with EROFS. Upper and work on tmpfs work, and so do `user.*` xattrs there |
| P2 | Copy-up | An `O_RDWR` open with no write copies a file up, and so does `touch`, so an upper entry can be byte-identical to its lower |
| P3 | Deletes | A deleted file is a character device 0:0, mode 0o20000, in the upper |
| P3 | Opaque directories | `rm -rf` of a lower directory, then `mkdir`, leaves a directory with `user.overlay.opaque=y` |
| P3 | Other xattrs | A copied-up parent carries `user.overlay.origin` and `user.overlay.impure=y`, and a renamed lower file `user.overlay.origin`. No `trusted.` xattr appeared |
| P3 | Directory renames | Renaming a lower directory left the whole tree, copied, under the new name in the upper, a whiteout at the old name, and no redirect xattr. Renaming `slug-a`, whose `memory` child was not ro-bound, made a new `slug-a2/memory` in the upper: a new guard match, which must be a violation |
| P1 | A host process writing the lower while it is mounted | The sandbox saw the directory and the file it created, with no error. A file the sandbox had already copied up kept the sandbox's copy. Nothing the outsider wrote appeared in the upper |
| P6 | Reuse | A second bwrap mounted the same upper and work after the first had exited, and saw the first one's entries. After use the work directory holds `work/` at mode 000, so `rm -rf` on it fails with EACCES until it is made writable |

## Decision

**A private state layer for each run.** At the overlay level each non-sealed `rw` root of the run's agent is an overlay. Its lower layer is the real directory, and its upper and work directories are private folders of the run. The `rw`, `volatile` and `guard` keys keep their meaning, and there is no new key and no schema bump.

1. **The verdict comes from the upper.** Only the sandbox writes it, and the sandbox cannot write the real root, so the upper is exactly the run's own writes, and an outside write is never the run's. Each entry is a violation unless it is `volatile`, and a guard match, or anything under one, always is. Guard globs are matched segment by segment as strings, because a path the sandbox made need not exist in the real tree. A copy-up whose `file_signature` equals the real file's, now or in the scan before the run started, is no change (P2). A whiteout is `deleted` (P3). These violations carry `attribution: exact`, and an upper that cannot be read is one.
2. **Existing guard matches stay read-only binds over the overlay** (P4, P5), so Codex's `auth.json` and `config.toml` stay readable and unwritable.
3. **Each planner has its own layer,** under its own folder. Siblings of one agent share no writable state root, which closes ADR-0025's residual that they could read each other's live transcripts. The real roots are now lower layers, so the scan of them (ADR-0025 section 4) finds only outside changes. Those are recorded as `external` and never stop a run. The suspects, pins and exclusions act only at the `read-only` and `detect-only` levels, where nothing private exists.
4. **The developer has one layer for its whole run,** `<keep>/<sid>/state-<i>`, which each attempt's new sandbox mounts again (P6), so `resume_argv` finds the developer's own transcript (ADR-0026 R3). Each attempt reads the whole layer. Cleanup makes the work directory writable first (P6).

**Copy-back, the answer to ADR-0025 line 231.** After each planner run and each developer attempt, whatever the verdict:

- An upper entry that matches `volatile` and no guard, is a regular file, and is absent from the real root is created there with `O_CREAT|O_EXCL`, and skipped on `EEXIST`. A missing parent is made only where it is volatile itself. The copy keeps the file's modification time and its mode less group and other write.
- Nothing follows, copies or creates a symlink, a device or any other special file. The real parent is walked from the root with `O_NOFOLLOW`, so nothing is written outside the root.
- A guard match or a non-volatile entry is never copied.
- A volatile entry that modifies or deletes a real file is dropped and listed in the run's record as `state_dropped`, and so is a special file or a copy that could not be made. A copy-up identical to the real file is neither copied nor dropped.
- What was copied is listed as `state_copied`, and every line goes to the run's `state.txt`.

So a transcript still reaches `~/.claude/projects` for `make context-stats`, and a modified file such as Codex's SQLite is never merged.

**Every other check another session could trip.**

| Check | Decision |
|---|---|
| The overlay root's "already in use" refusal | A live overlay is compared with this checkout's own key folder, which now also holds the level probe, and not with the root every repo of this user shares. Overlap still counts both ways, so a root inside a live upper layer is still refused (case 11f) |
| The real-tree snapshot, for planners, the developer and the reviewer | At the overlay level only, an untracked or ignored path at any depth under `.codegraph/`, `.ruff_cache/`, `.mypy_cache/`, `.pytest_cache/` or `__pycache__/`, or named `.coverage` or `.coverage.*`, is left out. A tracked file never is, and `.coveragerc` is not coverage data. Tracked and untracked files, `.git`'s control files and `.venv` stay. The lower levels keep the full snapshot, their only detector |
| The server probe | Unchanged, by the human's decision. A sandbox shares the host's network, so it could drive any session's unprotected `codex app-server` or `opencode serve`. The refusal now names the pid and the fix |
| The warning about other agents in the checkout | Still a warning. Its text now says what stops the run at each level |
| `draft`'s notes | At the overlay level siblings share no state root, so that note goes. Below it, `draft` and `start` say that no private layer exists |
| `max_parallel` and endpoint limits, the session lock, version drift, the reviewer's login, the overlay root's mode check, the receipt's tree hash, timeouts, the judge | Unchanged |

**The human's two decisions** on the plan's questions: the server probe stays, and network isolation is out of scope; and a change to this checkout's sources, HEAD, refs, hooks or `.venv` during a run still stops it, while regenerable derived data no longer does, at the overlay level.

## Consequences

- At the overlay level another repo's runner, planners or developer, and the human's own agent sessions, can no longer void, stop or refuse a run through a state root, the overlay root or a cache. The human's edit to this checkout still stops a run, and an unprotected local agent server still refuses a start.
- A plant is pinned exactly, for every agent and every guard, with no process tracking. Time-window attribution, with its exclusions and cancellations, stays only below the overlay level, which `draft` and `start` say.
- A planner's record and a developer attempt's record gain `state_copied` and `state_dropped`. `meta.json` gains `state_layers` and both totals.
- **Copy-back's limits:**
  - A file is copied once, when it first appears. The developer's layer outlives its attempts, so a resumed attempt's appends to a transcript the first copy-back wrote are dropped and listed. The real copy keeps the first attempt's part, which holds the first turn `make context-stats` measures.
  - A volatile file that already existed, such as Codex's SQLite or `history.jsonl`, keeps none of the run's changes. They stay in the layer and go with the session's folder.
  - A name an outside session creates first wins, and the run's version is dropped.
  - Files are copied after the run, not during it, so a reader of the real root sees them only then.
  - A run whose supervisor dies is never judged or copied back: its layer stays in this checkout's overlay folder until the next `start` or `implement` removes it.
- **Known limits:**
  - The kernel calls a change to a lower layer while it is mounted undefined, though it does not crash or deadlock, and the commit documenting the caveats narrows the failure modes to metadata-only copy-up, the inode index and `redirect_dir`. An outside session writing a real root may give the sandbox a stale listing of it (P1). It cannot make a violation of a file, because the scan at the run's start stands in for the lower. A non-volatile directory the sandbox copied up, which an outside session then removes or changes the mode of, can still read as one.
  - The guarantee holds at the overlay level only.
  - The upper has no size cap, and on tmpfs it uses memory.
  - No real agent has run this way. A measured proof with the human's approval, as in Session 1.42, is the real-agent check.
- **The self-test.** The plan named its group 38, which is the signature's group, so the new cases are group 59 of `tools/prism/agent-run-gate-test.sh`, with sabotage mutants for the bind, the shared root, the derived-path filter, the copy-up compare, the guard and copy-back's overwrite. The time-window cases of group 25 and of group 18's sabotage move to the read-only level, and the developer's attempt counter is read from one marker per attempt, because copy-back never overwrites.
- **Reconsider if:** a vendor writes a state root through a path outside its `rw` roots; a real run lists a transcript it needs in `state_dropped`; or a network namespace becomes available, which would let the server probe go.

## Alternatives considered

- **Scoping each guard to what the run's own agent can reach.** Claude's folder name encodes the working directory, so it could work for Claude alone. It fails for an agent that changes directory, and has no equivalent for Codex, OpenCode or Gemini.
- **Naming the writer with inotify, fanotify or `/proc`.** inotify has no pid, unprivileged fanotify names none (ADR-0025 M26), and a `/proc` scan races.
- **An empty private bind with no lower layer.** It hides Codex's and OpenCode's `auth.json` and configuration, so they cannot log in.
- **Keeping the time window.** That is the bug: a lone suspect was pinned for a write that was never its own.
- **Keeping runner transcripts only in the run's folder,** the plan's default for its third question. The human rejected it: `make context-stats` reads `~/.claude/projects/<checkout slug>`, so it would lose its input.
- **Merging a modified volatile file back.** That is ADR-0025's second objection, and copy-back never does it.
- **Network isolation to let the server probe go, a host-wide endpoint limit, a frozen checkout baseline, a split session lock.** Out of scope, by the human's decision.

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

- The human's request for session 20261119-215127-481d78, and its approved Prompt #2, which carries the measurements above and the two decisions.
- [ADR-0020](0020-context-stats-and-per-agent-transcript-readers.md), the transcript readers; [ADR-0024](0024-agent-runner.md), the runner and D3; [ADR-0025](0025-planning-phase.md) M26, M27, lines 227 and 231; [ADR-0026](0026-implementation-phase.md) R3.
- bubblewrap's man page, `--overlay` and `--overlay-src`: <https://manpages.debian.org/unstable/bubblewrap/bwrap.1.en.html>. The plan read it through search summaries.
- The kernel's overlayfs document, on changing a lower layer: <https://www.kernel.org/doc/Documentation/filesystems/overlayfs.rst>, and the Linux commit "ovl: document lower modification caveats" (linux-unionfs list, August 2020). The plan read older copies and did not confirm the current text.
- fanotify(7): <https://www.man7.org/linux/man-pages/man7/fanotify.7.html>.
