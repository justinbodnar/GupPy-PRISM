---
id: "0064"
title: "Remove money limits and stamp ROADMAP provenance"
status: proposed
notes: "Amends ADR-0023, ADR-0024, ADR-0025, ADR-0026, ADR-0029, ADR-0030, ADR-0034, ADR-0036, ADR-0044, ADR-0045, ADR-0050, ADR-0051, ADR-0055, ADR-0056, ADR-0058, ADR-0059, ADR-0060, and ADR-0062 without editing their frozen bodies."
date: 2026-12-25
deciders: [Justin Bodnar]
governs: [all]
---

# ADR-0064: Remove money limits and stamp ROADMAP provenance

- **Status:** Proposed
- **Date:** 2026-12-25
- **Deciders:** Justin Bodnar

## Context

Two operational realities motivated Session 1.03 of `docs/ROADMAP.md`:

1. **Money limits do not match subscription-backed usage.** The runner and guard accumulated per-agent `max_budget_usd` and `budget_flag` settings, CLI `,budget=` and `--budget` overrides, `{usd}` template expansion, approval-screen worst-case dollar figures, `over_budget` stop handling, dollar-based refusal-replacement ceilings, and `[session]/[run]/[day].usd` plus `[assume_usd]` guard caps. In practice, agent accounts run on subscriptions whose remaining usage only the human watches; synthetic dollar caps and assumed prices add maintenance surface and false stops without protecting real account usage.
2. **ROADMAP completion lines lacked provenance.** Previously `close-draft --roadmap-stamp` wrote a single `Completed M/D/YYYY -` prefix regardless of whether a human, a human-approved Orchestrator cycle, or an autonomous multi-item run completed the work. Distinguishing human work from human-approved LLM cycles and autonomous LLM runs requires three explicit stamps derived from tamper-evident session records rather than an Orchestrator-chosen flag.

## Decision

1. **Remove every money limit from the runner, guard, and initializer.**
   - **`tools/prism/agents.toml` schema 7:** Remove `budget_flag` and `max_budget_usd` from `[agents.*]` and `max_budget_usd` from `[developer]`, `[judge]`, and `[reviewer]`, and remove `{usd}` from review placeholders. Retain `schema = 6` as a backward-compatible reader whose retired money keys are type-checked and ignored, so existing checkouts, this cycle's transition table, and downstream copies continue working unchanged until migrated by hand to `schema = 7`. `make agents-check` reports once which retired money keys are ignored. A review command (`builtin_stdin` or `builtin_argv`) that still holds `{usd}` is refused under either schema, with a message that says money limits were removed and to take `{usd}` out, because no dollar figure reaches an agent any more.
   - **`tools/prism/guard.toml` schema 2:** Remove `usd` from `[session]`, `[run]`, and `[day]`, and remove `[assume_usd]`. Retain `schema = 1` as a backward-compatible reader whose retired money keys are type-checked and ignored (covering upstream refs, `policy-cache.json`, and unmigrated downstream copies). Remove `--reserve`, `--cost`, `ASSUME_FLOOR`, `guard_session_usd`, `guard_run_usd`, and `guard_day_usd`. All non-money guard limits (`spawns`, `wall_hours`, `items`, `commits_ahead`, `[landing]`, `[protected]`, halt/resume, tamper detection) remain in force.
   - **Shared host journal compatibility:** `guard.py` verifies hash chains over historical and peer-checkout lines, ignores `reserve_usd`/`cost_usd`/`settled_usd` values on read, and marks any `kind == "settle"` spawn settled. New `admit` entries omit `reserve_usd` (older checkouts default it to `0.0`), and new `settle` entries write `"settled_usd": 0.0` (no `cost_usd`) solely so older checkouts sharing `~/.local/state/prism-guard/journal.jsonl` recognize our finished spawns as settled rather than live.
   - **CLI, argv, prompt, screen, receipts, and statuses:** Refuse `,budget=` on `draft --planner` and `--budget` on `draft-prompt2` with an explicit message saying money limits were removed and to omit the option. Never pass `--max-budget-usd` or check it in `make agents-check`. Remove the 60%-budget sentence from `HEADLESS_NOTE` and remove `worst_case_line()` from the Prompt #2 approval screen. New `prism-binding 1` and `prism-receipt 4` lines omit budget tokens, while `parse_receipt()` and `parse_binding()` continue accepting optional legacy `budget_usd=...` and `budget=no-cost-cap` tokens so pre-1.03 receipts pass `close-draft`, `accept`, `bookkeep`, `push`, `close`, and `finish-local`. Remove runtime `over_budget` generation; retain `"over_budget"` only in read-only historical sets (`STARTED_STATUSES`, `NO_PLAN_STATUSES`). Keep `init-repo.py` free of dollar computations and `max_budget_usd` rewrites so it works on both schema 6 and schema 7 tables.
   - **Time-only refusal replacement:** Remove `budget_flag` eligibility and dollar ceilings from refusal replacement (ADR-0045); keep candidate eligibility on enabled agents with `model_flag` and keep the 2x timeout ceiling (`SLOT_SPEND_FACTOR = 2`, `SLOT_FLOOR_FRACTION = 0.1`). Keep Antigravity's subscription-only billing guards (`useG1Credits: false` and `BILLING_ENV` bans, ADR-0060) intact.
   - **Purely observational reported cost:** Retain ADR-0030's `v: 1` ledger `cost_usd`/`cost_src` fields and observational `Cost:`/`cost` reporting for CLIs that emit cost telemetry, recording `null` whenever none is reported and never substituting an assumed price.

2. **Derive and bind ROADMAP provenance stamps from tamper-evident records.**
   - `close-draft --roadmap-stamp ITEM` stamps `Session ITEM - <label> M/D/YYYY - <outcome>` using:
     - `Completed by LLM` for a human-approved Orchestrator session;
     - `Completed with autonomous LLM` for a session of an autonomous run;
     - plain `Completed` is reserved exclusively for work a human did and is never written by the runner.
   - Provenance is derived automatically by `session_approved_auto()` from three sources: the hash-checked `approvals/prompt2.txt` receipt (`approved_by`), `state.json` (`approvals.prompt2.approved_by`), and the external hash-chained guard journal, which counts by its latest approval record for `(checkout, session)`: `approve --auto` appends an `auto` record, and the human's `approve` at their terminal appends a `human` record when the session's latest one is an `auto` (`auto_stands()` and `Guard.human()` in `guard.py`). If the receipt or the state says `"auto"`, or the journal's latest approval record for the session is an `auto`, the stamp is `Completed with autonomous LLM`; otherwise `Completed by LLM`. So a session approved with `--auto` and later approved again by the human is stamped `Completed by LLM`, while one whose receipt and state were only rewritten to say `"human"` keeps the autonomous stamp, as the runner writes the `human` record only from the approval at the terminal. The journal's chain shows a line that was edited or removed, not who appended a well-formed one, so the stamp stays a label the human reads before signing, not a control. The guard's limits still read every `auto` record: that session stays an item of its run and inside the landing limits. An approval the journal cannot record (the guard does not load, or the journal cannot be read, verified or written) still approves, with a note that a session once approved with `--auto` would still be stamped as autonomous. No CLI flag lets the Orchestrator choose the stamp. `close --auto` likewise verifies receipt and state agreement alongside `session_approved_auto()`. When neither the receipt nor the state says `"auto"` and the journal cannot be read or verified, or is missing for a guard-aware session, nothing is stamped: the refusal names the guard journal as the cause, not the receipt, and says what to do (the human's signed `resume` for a broken or missing journal).
   - Already-stamped detection (`ROADMAP_STAMP_RE`) takes any of the three labels followed by a date, whatever comes after the date: `Completed(?: by LLM| with autonomous LLM)? [0-9]{1,4}[/-][0-9]{1,2}[/-][0-9]{2,4}`. A stamp a human wrote as `Completed 12/05/2026 -`, `Completed 2026-12-25 -` or `Completed 12/5/2026:` is therefore refused as stamped already and never stamped a second time, while an unstamped line whose description starts with the word `Completed` is still stamped.
   - A `close-draft --roadmap-change` file cannot choose a stamp either. `check_roadmap_stamps()` reads `docs/ROADMAP.md` as it is at the session's commit and judges every line of the change that reads as a completion stamp. The reading is loose: markdown emphasis (`*`, `_`, backticks, `~`) and letter case are ignored; before `Session` there may be whitespace, quote (`>`) and heading (`#`) markers, table pipes, a list marker, a task-list box and an opening bracket; after `Session` comes the item, which may be bracketed, then any of spaces, `-`, `:`, table pipes, brackets and parentheses, then the whole word `completed`. The word must be the first one after the item, so `Session 1.05 - Mark completed items` is prose and is not judged. A line that reads as a stamp is allowed in two cases only. (a) A stamped line rewritten where it stands: it is exactly `Session <item> - <label> <date>`, with nothing or " - " after the date, and it is in a `replace` whose target line, in the ROADMAP at that commit, stamps that item with the same label and the same date; one line of that `replace` may carry the stamp. So a change may reword a stamped line's description or add other lines beside it, whichever of the three labels it carries, but it cannot carry that stamp into an `insert-after` or onto another line, such as the session's own. (b) This session's own new stamp: the same exact shape, for an item not stamped at that commit, with the label `session_approved_auto()` derives. Every other such line is refused, and the refusal says what to do: a new stamp with plain `Completed` or with the other LLM label, where the refusal names `close-draft SESSION --roadmap-stamp ITEM`, which writes the derived stamp; another label or date for an item stamped already; a stamped item's own stamp written anywhere but on its line, where the refusal says that a stamped line can only be rewritten where it stands; and a line that only reads as a stamp, such as `Session 1.05 - Completed on 12/25/2026`, `**Session 1.05** - Completed 12/25/2026`, `- [x] Session 1.05 - Completed 12/25/2026`, `Session 1.05 (Completed 12/25/2026)`, a lowercase `completed`, a numbered, bulleted, quoted or heading line, a table row, or a new line whose description begins with the word `Completed`, which is to be reworded. `close-draft`, `accept`, `close --auto` and `finish-local` apply this check, and `close` applies it to an accept on record that nobody has signed. `bookkeep` and `push` do not apply it again: they run only on an accept whose signature verifies, so what the human signed stands.

### Amended accepted ADRs

The frozen bodies of prior accepted ADRs are not edited (history rules H1-H5). This ADR amends the following 18 accepted ADRs:

| ADR | Title | Scope amended by ADR-0064 |
|---|---|---|
| ADR-0023 | Orchestrator CLI design | §1, §4 money caps removed; §6 ROADMAP stamp split into three provenance forms |
| ADR-0024 | Agent runner | §1 `{usd}`, `budget_flag`, `max_budget_usd` retired in schema 7; §2/Consequences `over_budget` retired |
| ADR-0025 | Planning phase | §2 receipt budget tokens optional on read and omitted on write; §3/D15 planner budgets removed |
| ADR-0026 | Implementation phase | §1 `[developer].max_budget_usd` and receipt budget retired; §5 budget stop removed |
| ADR-0029 | Hands-off loop, part 1 | §2 binding budget tokens removed; §3 approval screen drops dollar cap and worst-case line |
| ADR-0030 | Hands-off loop, part 2 | §1 `[judge].max_budget_usd` retired; §2 judge `over_budget` removed; §4 `--roadmap-stamp` emits provenance stamps (§3 ledger `cost_usd`/`cost_src` kept observational) |
| ADR-0034 | Public release onboarding | §1, §2 `INSTALL.md` and `make init` stop computing, printing, or rewriting dollar caps |
| ADR-0036 | Independent code review | §3, §7 review dollar caps and `{usd}` removed in schema 7 (§9 ledger `cost_usd` kept observational) |
| ADR-0044 | Faster cycles again | §3 60%-budget sentence removed from `HEADLESS_NOTE`; `over_budget` kept read-only for historical records |
| ADR-0045 | Refusal replacement | D3, D4, D5, D8 native-cap requirement and dollar slot ceiling removed; 2x timeout ceiling retained |
| ADR-0050 | Autonomous approval | D1, D2 approval screen drops dollar worst-case line; autonomous sessions stamp `Completed with autonomous LLM` |
| ADR-0051 | The developer's attempt cap | D2, D3 approval screen keeps `Developer:` timeout and attempt cap without `$` or worst-case line |
| ADR-0055 | Autonomous ROADMAP runs | D1 open-item scan recognizes all three stamps; D2, D4 `close --auto` commits `Completed with autonomous LLM` |
| ADR-0056 | Hard-block a runaway orchestrator | D3, D6, D11 dollar reservations, `session/run/day.usd`, and `[assume_usd]` removed in `guard.toml` schema 2; all non-money bounds kept |
| ADR-0058 | Preflight before paid work | Context and D7 drop spending-bound prose; preflight checks remain unchanged |
| ADR-0059 | Simple installation and optional hosting | D8 guided installation explains timeouts and guard bounds without dollar caps |
| ADR-0060 | Antigravity CLI as the Google agent | `max_budget_usd = 0.0` retired; `useG1Credits: false`, `BILLING_ENV` bans, and empty replacement list kept |
| ADR-0062 | Autonomous-run resilience and copy self-tests | D1 `guard-gate-test.sh` seeds fixtures from non-money `DEFAULTS` without `ASSUME_FLOOR` |

## Consequences

- **Positive:** Removes dollar-cap configuration, CLI flags, assumed pricing, and false budget stops across `agent-run.py`, `guard.py`, `init-repo.py`, and `guard.toml`, while preserving all non-money safety bounds (timeouts, attempt caps, agent-count/wall-hour/landing/protected-path guard limits, and subscription-only billing guards). Gives every `docs/ROADMAP.md` completion line tamper-hardened provenance (`Completed`, `Completed by LLM`, or `Completed with autonomous LLM`).
- **Migration:** Existing checkouts and downstream copies with schema-6 `agents.toml` and schema-1 `guard.toml` keep working immediately after merge; `make agents-check` reports once which retired money keys are ignored until they are removed by hand. Pre-1.03 Prompt #2 receipts continue passing `close-draft`, `accept`, `bookkeep`, `push`, `close`, and `finish-local`. A close that the older runner drafted stamps plain `Completed`. If the human has signed its accept, it is bookkept and pushed as signed: `bookkeep` and `push` verify the signature and do not judge the stamp again. Any other open close is drafted again: `accept`, `close`, `close --auto` and `finish-local` refuse the plain stamp, and the refusal names the `close-draft --roadmap-stamp` command that writes the derived one (`docs/DOWNSTREAM.md`). A clone that is behind is fast-forwarded before its next cycle: its older `guard.py` refuses the schema-2 policy it reads from the fetched upstream (`schema must be 1`) and starts no agent until then, which fails closed and needs no other step.
- **Negative / tradeoffs:** The runner no longer imposes a dollar backstop on metered API accounts; humans watch account usage directly and rely on vendor limits plus the runner's non-money bounds. Older checkouts sharing `~/.local/state/prism-guard/journal.jsonl` still see `"settled_usd": 0.0` on new `settle` lines until every checkout on the host upgrades.
- **Reconsideration:** Revisit only if a future workflow requires metered per-call billing limits inside the runner rather than vendor-side account limits.

## Alternatives considered

- **Pass a CLI flag to `close-draft` to pick the ROADMAP stamp:** Rejected because an Orchestrator could downgrade an autonomous run's stamp or write plain `Completed`; deriving provenance from the receipt, state, and external guard journal is non-forgeable.
- **Replace the 60%-budget sentence in `HEADLESS_NOTE` with a time-based instruction or add account usage tracking:** Rejected as scope creep outside Session 1.03; account usage remaining is the human's to watch.
- **Drop `schema = 6` and `schema = 1` readers immediately in one commit:** Rejected because the supervisor running this cycle parses `agents.toml` at `schema = 6`, upstream refs and `policy-cache.json` still carry `guard.toml` at `schema = 1`, and downstream copies should not break on merge.

## AI assistant note (do not delete)

This ADR governs behavior; it is not where you add new module-API documentation,
and the module's `README.md` is not where it goes either. Do not add any of these
H2 sections to `src/<module>/README.md`:

- `## Allowed Module Interface` — query the code-graph tool instead.
- `## Allowed Dependencies` — encoded in `tools/prism/importlinter.ini`.
- `## Known Callers` — query the code-graph tool for the live answer.
- `## Subscribed Events` — graph-discoverable; the event envelope contract lives in an ADR.

Load-bearing semantic invariants (write-only, append-only, never-throws, no-PII,
idempotency, ordering) belong in the module README's `## Hard Rules` section.
The `readme-sections` gate (run by `make verify`) fails the commit if any of the
four headers above appear in a module README.

## References

- `docs/ROADMAP.md` (Session 1.03 and ROADMAP stamp convention)
- `tools/prism/agent-run.py`, `tools/prism/guard.py`, `tools/prism/guard.toml`, `tools/prism/agents.toml`, `tools/prism/init-repo.py`
- `docs/DOWNSTREAM.md`, `docs/AGENT-REFERENCE.md`, `ORCHESTRATOR.md`, `INSTALL.md`
