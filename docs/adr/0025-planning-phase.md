---
id: "0025"
title: "Planning phase"
status: accepted
date: 2026-11-05
deciders: [Justin Bodnar]
governs: [all]
notes: "Implements ROADMAP L44 on the ADR-0024 runner, and records where it departs from ADR-0023 and ADR-0024. Both stay as written."
---

# ADR-0025: Planning phase

- **Status:** Accepted
- **Date:** 2026-11-05
- **Deciders:** Justin Bodnar

## Context

`docs/ROADMAP.md` Session 1.37 (line 44) builds the planning phase on the 1.36 runner: a Prompt #1 approved by a hash-bound receipt goes to N chosen agents in parallel, plans are collected, and `state.json` records the session as ADR-0023 lists it. L44 is the human's explicit approval of this custom build (`PRISM.md` standing instruction 3). ForgeKit has no counterpart (ADR-0023 section 9), so there is nothing to map.

**How this was measured.** On 2026-11-05 on the dev host: bubblewrap 0.11.1, kernel 7.0.0, `/tmp` on tmpfs, Claude Code 2.1.318, Codex 0.166.0. All scratch lived in a session scratchpad. M24-M30 started no agent and called no model. The real runs the human approved are reported separately below.

### Measurements

| # | Measured | Result | What it changes |
|---|---|---|---|
| M24 | Opening `/dev/tty` | ENXIO in Claude Code's shell tool (`tty_nr` 0), under `setsid`, and inside `bwrap --new-session`. **It opens under `script -qec`, and a stdlib `pty` driver read a shown code and typed it back** | The check stops a shortcut, not a hostile process. Codex's and OpenCode's shell tools are unmeasured |
| M25 | Three live overlays on one lower layer | Each saw only its own edits, the lower layer was unchanged, each had its own status pipe on fd 200, and all three `upperdir`s showed in mountinfo | One lower layer is safe to share, with one upper per planner |
| M26 | Can the kernel name a writer? | Unprivileged fanotify reported `pid=0` for a writer at another pid, and `FAN_REPORT_PIDFD` gave EPERM. `inotify_event` has no pid field, from its man page | A write to a shared root cannot be pinned when it happens |
| M27 | A second overlay on a state root, in the same sandbox | A planted `memory/MEMORY.md` landed only in that planner's upper layer, and the real root stayed empty | An exact-pin alternative exists; see "Alternatives considered" |
| M28 | A prototype single-threaded supervisor over three planners | `kill -9`: 12 processes to 0. After a planner was reaped, its daemon's file stayed at 137,682 bytes across 200 ms while a sibling ran. TERM to three TERM-ignoring trees: 0.010 s, 0 survivors | A scan right after a reap is sound, and one loop suffices |
| M29 | Cost and false positives of a poll | `real_tree_snapshot` median 0.034 s (102 files, 6,252 status lines). `scan_state`: Claude 0.116 s, Codex 0.249 s, OpenCode 0.218 s. **A graph query in the real checkout briefly shows `.codegraph/codegraph.db-shm` and `-wal`.** `git status` and `agent-run status` show nothing | A 2 s poll is cheap, and it needs the rule in section 4 |
| M30 | Sessions on disk | Two real schema-1 sessions from the 1.36 smoke runs | The backward-read fixture's shape |

**Nothing else had shown what a planner does when told to ask a question and wait.** ADR-0023 M4's prompt asked for writes, and the 1.36 smoke prompt asked for one word. So the human approved one more run per agent, R1 below, before any of this was built.

### R1: a question and a stop, headless

Run on the committed 1.36 runner, one at a time, each with `--effort low` and `--timeout 300`. The prompt told the agent to read `README.md` only, plan one sentence's addition, ask whether it goes first or last, and stop.

| Cell | Claude Code 2.1.318, `--model sonnet` | Codex 0.166.0 |
|---|---|---|
| Status, enforcement | `ok`, `overlay` | `ok`, `overlay` |
| Exit, time | 0, 15 s | 0, 20 s |
| Cost | Reported, `client-estimate` | Unknown: Codex reports none |
| Ended with | `result`, `subtype` success, `is_error` false, `permission_denials` empty | `turn.completed` |
| Tools used | `Read` | One `command_execution` |
| Plan came from | The stream; no plan file | The last of two `agent_message`s |
| The question | In the final message, as prose | In the final message, as prose |
| Violations, external, `writes.txt` | 0, 0, empty | 0, 0, empty |
| stderr | Empty | The known `failed to refresh available models` lines |

**What this proves:** both agents end cleanly on a prompt that says to wait, and neither reaches for a question tool. Claude Code's plan mode did not report an error. So "stop" needs no special handling, and only the wording of the note in section 5 had to be decided.

**What it does not prove:** neither agent wrote a plan file here, so that path stays stub-proven in this session (ADR-0023 M4 saw one). Sonnet at low effort on a small prompt may not behave as a stronger model does on a large one.

### R2: two real planners of one agent, side by side

The human approved this run after every self-test had passed and before the commit, and typed the `approve` code in their own terminal. It used the new commands with R1's prompt plus the note, on two `claude-code,model=sonnet,effort=low` planners and one `codex,effort=low`.

| Cell | Planner 1, Claude Code | Planner 2, Claude Code | Planner 3, Codex |
|---|---|---|---|
| Status, enforcement | `ok`, `overlay` | `ok`, `overlay` | `ok`, `overlay` |
| Exit, time | 0, 15 s | 0, 15 s | 0, 22 s |
| Started, ended (UTC) | 00:09:30, 00:09:45 | 00:09:30, 00:09:45 | 00:09:30, 00:09:52 |
| Cost | Reported, `client-estimate` | Reported, `client-estimate` | Unknown: Codex reports none |
| Reported model | `claude-sonnet-5-5` | `claude-sonnet-5-5` | None in the stream |
| Plan came from | The stream | The stream | The stream |
| Questions | 2, from the plan | 2, from the plan | 1, from the plan |
| Violations, external, `writes.txt` | 0, 0, empty | 0, 0, empty | 0, 0, empty |
| Denied tools | None | None | Not reported |
| stderr | Empty | Empty | The known `failed to refresh available models` lines |

The phase was `plans_ready`, `exclusions` was empty, and the overlays were gone afterwards. All three planners' transcripts landed in their agents' own stores, where `make context-stats` reads them.

**What this proves:** two real planners of one agent run side by side under the binds, beside a third of another agent, and wrote no path the table does not call volatile on this run. The real tree's poll did not trip while a live Orchestrator waited with `wait`. Every planner followed the note, and each plan ended with the section it asks for.

**What it does not prove:** no planner tried to write or plant anything, so the stop-and-exclude path has only met stubs. No planner wrote a plan file. A 15 s run on a small prompt at low effort exercises little of an agent, so a longer real run could still write a path the table does not list. OpenCode was not run.

## Decision

### 1. Three commands replace `start --agent`

`draft` records the prompt and planners and runs nothing. `approve` is the human's. `start <SESSION>` checks the receipt and launches the supervisor. `start --agent` now exits 2, because otherwise it would stay as a way round the receipt. `docs/AGENT-REFERENCE.md` "Agent runner" has the commands, exit codes and statuses.

### 2. Receipts

**`approve` needs a terminal and a typed code.** It opens `/dev/tty` before anything else, so a pipe, a shell tool with no terminal and a planner's sandbox all refuse (M24). Everything it shows goes to that terminal, with control and invisible characters written out, so a prompt cannot hide text from the human. The code is random, there is no `--yes`, and `yes | approve` answers nothing.

**The receipt** is `.prism/sessions/<id>/approvals/prompt1.txt`, mode 0600, strict and ordered ASCII:

```text
prism-receipt 1
session 20261105-120000-abcdef
gate prompt1
repo GupPy-PRISM
head <40 hex>
tree <sha256 of the real tree's file and .git lines>
prompt_sha256 <64 hex>
table_sha256 <64 hex>
level overlay
nonce <32 hex>
planner 1 agent=claude-code model=sonnet effort=high timeout_s=1800 budget_usd=10.0
planner 2 agent=codex model=- effort=high timeout_s=900 budget=no-cost-cap
approved_at 2026-11-05T12:00:00Z
```

**`tree` closes a gap in L44's list.** HEAD alone misses an uncommitted edit to an instruction file made after approval, which every planner would then plan against. Its hash leaves out the `status` lines, so a new cache file does not invalidate a receipt.

**Refusals,** in order. Each exits 3, names its reason and appends a `start_refused` event. It leaves the phase unchanged, holds no lock afterwards, creates no overlay and never runs the agent.

| Reason | Detected by |
|---|---|
| Already used | The phase is past `prompt1_approved`, or the session is schema 1 |
| Missing | No file |
| Tampered | A symlink, another owner, another mode; its sha256 differs from `state.json`; any strict-parse failure |
| Wrong gate | `gate` is not `prompt1` |
| Wrong session or repo | A receipt copied from elsewhere |
| Changed prompt | `prompt1.md`'s sha256 differs from the receipt or `state.json` |
| Stale HEAD | `git rev-parse HEAD` differs |
| Changed scope | The planners or caps in `state.json`, `agents.toml`'s hash, or the enforcement level differ |
| Stale tree | The tree hash differs |

`agents.toml` is tracked, so the scope check comes before the tree check, or the more useful message would never show.

**This is not tamper-proof,** as ADR-0023 section 3 says. A same-user process can write both files, or make a pty and answer `approve`, and a self-test case states that limit. A planner cannot do either, because `.prism/` is masked and it has no terminal. The aim is that faking an approval takes an openly hostile act.

### 3. N parallel planners

**One lock and one supervisor.** `.prism/lock` still means one session per checkout. `draft` takes no lock, `approve` holds it briefly, and the supervisor holds it for the session. Planners do not inherit it, because `Popen` closes every fd not in `pass_fds`.

**One thread,** because `PR_SET_PDEATHSIG` belongs to the spawning thread (ADR-0024). `run_session` is a poll loop over `PlannerRun`s, and a stop request is served before anything else. A stop is one pass of TERM to every group, one shared 5 s grace, then KILL (M28), so stopping N costs no more than stopping one.

**Overlays:** `<root>/<checkout key>/<sid>/<n>-<agent>/`, one per planner over one shared lower layer (M25). Location and in-use checks run once in `start`, before any planner exists. Each planner's folder goes when it ends, and the session's when the session ends.

**Limits.** An agent's `max_parallel` is unchanged. Each agent now also names an `endpoint`, and `[endpoints.<name>] max_parallel` limits it: `anthropic` 2, `openai` 2, `self-hosted` 1, `google` 1. OpenCode counts as `self-hosted` because its one configured provider is on loopback (ADR-0022). A planner over either limit waits as `queued`, in ascending `n`, and its timeout counts from its own start. N is 1 to 16, refused at `draft`. `load_table` refuses two agents whose state roots overlap, so a scan group is always one agent.

**Budgets.** A draft may lower an agent's native budget cap, never raise it. An agent with no native cap must have null, shown as "no cost cap". `caps` is per planner.

### 4. Attribution and the real tree

**A write to the overlay or a private plan directory is always pinned,** because each planner has its own.

**A write to a shared state root cannot be pinned between two live planners.** Both write through the same bind, the kernel will not name the writer without root (M26), mtimes cannot separate concurrent writers, and a planner writes its own stream, so the stream is not evidence.

**So the runner narrows it by time, then fails closed.** It scans an agent's state roots at each start and each end of that agent's planners. A change first seen in a scan can only come from the planners alive since the previous scan, the suspects: a reaped planner has stopped writing, its daemons with it (M28).

| Suspects | What the runner does |
|---|---|
| None | An event; no planner is blamed |
| One | `violated`, with `attribution: pinned` and that planner in `suspects` |
| Several | **Stop every live suspect at once, exclude every suspect, live or finished, and cancel queued planners of that agent.** Independent agents continue, because their roots cannot overlap this one |

**What an exclusion records,** in `state.json`'s `exclusions[]`, each planner's `exclusion` and its `meta.json`: the triggering `path`, every changed path, the `candidates`, the `excluded`, the `cancelled`, and `why` attribution failed. Partial plans and logs are kept. `status` shows `excluded` or `cancelled`, never a missing planner, and neither counts as a violation, because nothing shows which planner it was. A suspect with its own proven write shows `violated`.

**"At once" means once seen.** A change is seen at the next scan of that agent, not when it is written. State roots are not polled, because a poll would also catch an agent's own transient non-volatile files, and with two planners alive that would stop both. So a plant early in a long run is found when the next of that agent's planners starts or ends. The human accepted this limit, with no polling.

**The real tree is polled.** One snapshot is taken before any planner starts. The loop compares every `max(2 s, 20 × the last snapshot's duration)`, about 1.7% of a core here (M29), and again at each planner's end, so a change in the last interval is caught. A difference stops every planner, and every planner becomes `stopped`, including finished ones, as ADR-0023 section 4 says. Each keeps what it was in `status_before_stop`. `stop_reason` names the first differing path. Nothing is restored.

**So during a run, an Orchestrator calls only `status` and `wait`.** A graph query in the real checkout would stop the session (M29). The human chose to keep this strict, because the kernel docs call a lower-layer change undefined.

### 5. Headless planning

**"STOP" already works.** Finishing its final message ends the process (R1), and since planners are never resumed (L45), an answer can only reach the developer through Prompt #2.

**Questions reach the human in the plan output.** `draft` appends a fixed note to the prompt, so `prompt1.md` is exactly what is hashed, shown, approved and sent. It tells a planner not to wait or use a question tool, to print its whole plan as its final message, and to end with a section headed exactly `## Questions for the human`.

**Collection.** The 1.36 rule stands: the newest plan file wins over the stream. Two files are added. `final.md` is the stream's final text, because a plan file may lack what the final message says. `questions.md` is the section, from `plan.md` or else `final.md`, and a heading inside a code fence does not count. `planners[].questions` is `{count, source}`, or null. It never affects a status or `usable`.

**`ok` now also needs a plan.** Exit 0 with a success event and no text is `crashed`.

### 6. `state.json`

**Schema 2** carries every field in ADR-0023 section 4. `comparison_sha256`, `choice`, `prompt2_sha256`, `adr_accept`, `implementation`, `gates`, `push`, `ledger_written` and `stamped` are present and empty for later sessions. `requested` comes from `draft` and `reported` from the stream, and `status` prints both. They are not auto-compared, because `sonnet` against `claude-sonnet-5-5` is an alias, not a mismatch.

**Backward reading.** `status` and `wait` read schemas 1 and 2 through one per-planner path, and an unstarted session reports `drafted`, not `orphaned`. `start` refuses schema 1. Any other schema is unreadable, exit 3. `wait` exits 0 for phase `plans_ready`, 5 for `stopped` or orphaned, and 3 for a session that has not started.

### 7. Interfaces left for later sessions

| Session | What this leaves |
|---|---|
| 1.38 | `GATES`, `verify_receipt` and `receipt_path` keyed by gate; `approve <SESSION> <gate>`; the phase list; `plan.md` kept for a violated or excluded planner, so a Prompt #2 receipt can override; `approvals{}` with `sig_sha256` and `signer`; `DETECT_ONLY_ALLOWED` untouched. `resume_argv` is unchanged, for 1.38 to remove |
| 1.39 | `draft`'s planner list; per-planner `status` lines; `plan.md`, `final.md`, `questions.md`, `usable`; `task_type`, `roadmap_item`, `request.md`. Topic tags are not added here |
| 1.40 | `tokens`, `cost_usd`, `cost_source`, `requested`, `reported` and the approval hashes |

### 8. Deviations from ADR-0023 and ADR-0024

| # | They say | This ADR | Why |
|---|---|---|---|
| D10 | `start` takes the prompt | `draft` takes it, and `start` takes a session | A receipt must exist between the two |
| D11 | A state-root change makes the planner `violated` | With several suspects, each is `excluded` and stopped | M26 |
| D12 | A receipt holds session, gate, repo, HEAD, sha256, nonce and the gate's fields | Adds `tree`, `table_sha256` and `level` | An uncommitted edit, a changed cap or a weaker sandbox would otherwise pass |
| D13 | The prompt reaches the agent byte for byte | Still true, of the bytes approved, which now end with the note | Questions have nowhere else to go |
| D14 | `ok` needs exit 0 and a success event | Also a plan | A plan phase with no plan is no success |
| D15 | `caps` is one object | Per planner, with null for no cost cap | N planners, and 0.0 is not a cap |
| D16 | The 15 table keys, plus ADR-0024's | Adds `endpoint` and `[endpoints]`; table schema 2 | ADR-0023 section 4 asks for an endpoint limit and names no key for it |
| D17 | The session layout | Adds `final.md` and `questions.md` | Section 5 |
| D18 | The statuses | Adds `drafted`, `queued`, `excluded` and `cancelled`, and `usable`, `status_before_stop`, `stop_reason` and `exclusions` | Sections 3 and 4 |
| D19 | `wait` 0 means ended `ok` | At least one usable plan | N planners |

### 9. Self-test

`tools/prism/agent-run-gate-test.sh`, the same file, as ADR-0023 section 8 says. No real agent, no skips. `start_run` now drafts, approves and starts through a stdlib `pty` driver written to its temp directory, so no new tool and no hidden flag. All 346 cases stay, the count moves to 607, and per-planner stub behaviour keys off the requested model. It needs `flock`, from util-linux, beside `setsid`.

| Group | What it adds |
|---|---|
| 01, more | `endpoint`, `[endpoints]`, overlapping state roots, table schema, the real limits |
| 18, more | Sabotage on a copy: each receipt check, the terminal, the code, the nonce, escapes, the poll, the end-of-planner compare, attribution, stopping suspects, cancelling, an independent agent, the window, `usable`, the note, each limit, each budget rule, unstarted status, schema, overlap, no plan, a fenced heading |
| 20 draft | The planner grammar, 16 and 17 planners, each bad value, `start --agent` gone, budgets, no lock, nothing run |
| 21 approve | No terminal, wrong code, end of input, piped `yes`, each thing shown, escapes, receipt fields and modes, a new nonce, refused while running, the `prompt2` gate, a planner trying from inside, and the pty limit stated |
| 22 refusals | Every reason, each proving the agent never ran, no overlay remains, the lock is free, and recovery by approving again |
| 23 parallel | Same-agent and cross-agent overlap, queueing, order, a timeout from start, each limit, identical bytes, separate uppers, the lock |
| 24 one of each | L44's cases in one session: edits, times out, crashes, leaves a daemon, ok. All failing gives `stopped` |
| 25 attribution | Stop and exclude, cancelled, an independent agent, pinned by the window, a lone planner, queued planners told apart, siblings' reach, and the sibling-transcript residual stated |
| 26 real tree | An edit, a new ignored file and a moved HEAD stop all within the poll; finished and queued planners; `.prism` writes do not trip it; the end-of-planner compare alone |
| 27 state | Exact key sets, requested and reported apart, event order, schema-1 reading, schema 3, unstarted sessions, the supervisor killed with N planners |
| 28 headless | The note; each collection path; questions in the plan, the final text, absent, `None`, in a fence; `ok` with no text |

## Consequences

- **A human approves one exact prompt once,** and N sandboxed planners run it in parallel, with each plan and its questions on record.
- **Two real planners of one agent run side by side,** as R2 shows. Nothing here has run with OpenCode, whose runs take about 14 minutes on CPU. L49's Session 1.42 remains its proof.
- **Stubs prove the attribution paths.** No real agent has planted anything under a state root.
- **A false positive costs more now.** One unknown non-volatile path written by a real agent excludes every live sibling, where 1.36 marked one planner. R2 saw none in a short run. A longer real run or a vendor update could add one.
- **Residuals, beside ADR-0023's and ADR-0024's:** same-agent siblings can read each other's live transcripts through the shared root, so their plans are not guaranteed independent. A state-root change is seen only at that agent's next planner start or end. A real-tree change made and reverted between two polls is not seen. Codex's and OpenCode's shell tools may allocate a pty, so the terminal check may not stop an Orchestrator running in them (M24).
- **`make context-stats` still sees every real run,** because state roots stay shared.
- **Reconsider if:** a real run shows a parallel false positive, which would argue for the state-root overlay below; a vendor documents a way to name a writer; polling state roots proves cheap and free of false positives, which would make "at once" literal.

## Alternatives considered

- **An overlay on each state root (M27).** It pins exactly and even prevents a plant reaching the real root. But transcripts would need copying back for `make context-stats` (ADR-0020), Codex's SQLite files cannot be merged back, and no real agent has run that way. Rejected for now; see "Reconsider if".
- **Letting a suspect run on** so its plan could be overridden in Prompt #2. The human chose to stop it at once: a suspect's run costs money and its plan is excluded anyway. Its partial plan and logs are still kept.
- **Polling state roots,** to find a plant sooner. It would also catch an agent's own transient files, and with siblings alive one such file stops them all. The human accepted the later detection instead.
- **fanotify or inotify to name a writer.** M26 rules out the first without root, and the second has no pid field.
- **inotify for the real tree.** The stdlib has no wrapper, it needs recursion and overflow handling, and the snapshot already exists and is tested.
- **Exempting `.codegraph` from the poll.** The human chose to keep it strict, because a change under a live overlay is undefined whichever path it is.
- **`make approve`.** A Makefile wrapper adds nothing a direct command lacks.
- **A `--yes` flag or a mutant-free test mode for `approve`.** A back door in the shipped script, as ADR-0024 said of `detect-only`. The self-test drives the real prompt.
- **Auto-comparing requested and reported identity.** A model alias is not a mismatch, and judging that belongs to 1.39's comparison.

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

- `docs/ROADMAP.md` lines 44 and 45 (Sessions 1.37 and 1.38).
- [ADR-0023](0023-orchestrator-cli-design.md), the design, and [ADR-0024](0024-agent-runner.md), the runner this builds on. Both stay as written.
- **Related ADRs:** [ADR-0015](0015-code-graph-tool-and-fail-closed-query-wrapper.md), [ADR-0020](0020-context-stats-and-per-agent-transcript-readers.md), [ADR-0022](0022-opencode-reader-and-self-hosted-models.md).
- **This change's files:** `tools/prism/agents.toml`, `tools/prism/agent-run.py`, `tools/prism/agent-run-gate-test.sh`, `docs/AGENT-REFERENCE.md`, `docs/adr/README.md` and this ADR.
