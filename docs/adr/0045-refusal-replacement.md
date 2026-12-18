---
id: "0045"
title: "Refusal replacement"
status: accepted
notes: "Amends ADR-0023's rule of no automatic retries and no provider fallback, for a run a safeguard refused only; ADR-0024's planner status order, with model_refused; ADR-0026's worst case of three times the developer's cap; ADR-0036's $60 review worst case; and ADR-0039's by-timeout figure, which counts a round to come at its slot's ceiling. Those ADRs are not edited."
date: 2026-11-26
deciders: [Justin Bodnar]
governs: [all]
---

# ADR-0045: Refusal replacement

- **Status:** Accepted
- **Date:** 2026-11-26
- **Deciders:** Justin Bodnar

## Context

`docs/ROADMAP.md` Session 1.50 (line 61) asks the runner to tell a model's safeguard refusal apart from a crash, a timeout and a lapsed login; to stop a flagged run and rerun it as a fresh session on another enabled model instead of dropping it, for planners, the developer and the reviewer; to keep a replacement planner inside the 1.46 and 1.49 planning cut-off; to keep a developer replacement out of the round count, with a true ETA; to decide whether `MAX_ATTEMPTS` changes from 3; to refuse a `.` or `..` owner or repository in a GitHub URL; and to run the `imports` and `types` stages with `-I -B`.

Before this ADR, `tools/prism/agent-run.py` knew only `budget`, `auth` and `error` failures, so a refused run ended `crashed` and was dropped. A downstream copy hit this in session 20261119-135348-a96410 and fixed it in its commit 0b89785 (its ADR-0039; the number 0039 is this repo's runner ETA). This ADR ports that design onto this repo's schema-6 runner, which also has a reviewer, with the changes below.

What is measured and what is not:

- **Measured by that copy** on Claude Code 2.1.328: a refusal arrives as a `system` event whose subtype starts `model_refusal`, with `api_refusal_category`, and as `stop_reason: "refusal"` on the result. Its refused run took 31 s and still reported a cost.
- **Not measured here:** this host runs 2.1.332, and the developer may not run an agent. Planner 1 found that the claude-code CHANGELOG (<https://raw.githubusercontent.com/anthropics/claude-code/refs/heads/main/CHANGELOG.md>) adds, in 2.1.332, a footer line that stays on while a flagged message has the session on a different model. That supports counting `model_refusal_fallback` as a refusal. The `model_refusal*` subtype is still recorded as measured on 2.1.328 only.
- **Measured on this host, for this session:** the whole `stdout.jsonl` a Codex planner wrote when its login token had been revoked (planners 2 and 4, exit 1 after 12 s) is a `thread.started`, a `turn.started`, an `error` and a `turn.failed` whose message says the refresh token was revoked. It is no refusal: `classify` exits 5 on it and says `crashed` (case 70b). Classing it `auth_failed` is out of scope.
- **Unmeasured:** the Codex and OpenCode refusal shapes. They are pinned from that copy's reading of the vendors' sources, and `classify` is the tool that checks a captured stream later.

## Decision

**D1. Recognising a refusal.** `refusal_of` reads only a stream row's top-level fields, never message text or tool output, so nothing a model or a tool prints can pass for one. Claude: a `system` event with a `model_refusal*` subtype, or `stop_reason: "refusal"` on a `result` or `assistant` event. Codex: an `error` or `turn.failed` whose message is exactly one of three pinned default texts (`CODEX_REFUSALS`). OpenCode: a `step_finish` that ended on `content-filter`. A Claude row with a `parent_tool_use_id` is a Task subagent's: its parent agent sees that refusal as a tool result and may go on, so it never stops the run (case 70bi). The CLI's own `model_refusal_fallback` counts too, though the CLI then goes on with a model it picked: letting that run go on would put on record a model nobody requested, a silent substitution (ADR-0023), so the run is stopped and replaced from the human's list, at the cost of what it did before the swap. The review of the first commit asked for the opposite (finding 8396bbc36fa8), and the approved plan's D1 stands. The record keeps only the category (one of Anthropic's five, else `unknown`), the source, the event name, a request id of the documented shape and whether output came first. No explanation text is kept, and a refused run's text is never a plan, an answer or findings.

**D2. Stopping a flagged run.** `RefusalWatch` reads at most 256 KiB of the run's `stdout.jsonl` a tick, keeps a partial last line for the next tick and skips a line over 1 MiB. It hooks the planner loop (`reap_ended`), the developer's (`run_attempt`) and the reviewer's (`review_call`). A run that has refused gets `REFUSAL_EXIT_WAIT_S` (5 s) to end by itself, so its own result keeps its real cost, and is then stopped through the existing `stop()` and `stop_runs`. The parse after exit decides.

**D3. The status order.** `model_refused` comes after `timed_out` and before `over_budget` for planners, the developer and the reviewer. The planner order is: stopped, sandbox_failed, violated, excluded, cut_off, timed_out, model_refused, over_budget, auth_failed, crashed, ok. What the runner saw outranks the stream, and a refusal outranks the CLI's own budget, login or error report, so a refused run is never `auth_failed` and never enters the ADR-0038 login wait.

**D4. The candidates.** The seed, `DEFAULT_REPLACEMENT`, lives in agent-run.py: on claude-code a cyber refusal goes to `claude-opus-4-8` and a bio one to `claude-opus-5`, and any other category has none; codex and opencode, which have no native cost cap, get the same two on claude-code plus `default` → claude-code `claude-opus-5-5`. The ids follow the vendor mapping on <https://code.claude.com/docs/en/model-config> ("Automatic model fallback"). The strict table reader also learns an optional `[agents.<name>.replacement]` table, schema 6 only, whose keys are the five categories and `default`, each a list of at most 4 `{ model, effort?, agent? }` tables. It wins over the seed for its agent. `check_replacements` refuses a candidate on an unknown or disabled agent, one with no native cost cap or no model flag, an effort outside that agent's `efforts`, and a repeated candidate. The schema stays 6. The seed lives in code because the approved runner reads the table strictly, so a commit that added the key could not pass its own table check (ADR-0033). An enabled model is any model on an enabled agent with a native cost cap, a model flag and an output parser, whose binary is found, so `claude-opus-4-8` and `claude-opus-5` count though agents.toml's `models` does not list them. A candidate that fails this when picked ends the slot as `no_agent`. `--fallback-model` is rejected: the CLI documents it for an overloaded or unavailable model, not a refusal.

**D5. Spend.** A slot is one planner position, one developer round or one review run. Its refused run and every replacement together may spend at most `SLOT_SPEND_FACTOR` (2) times the slot's normal cap, in dollars and in seconds. Each replacement is capped at the smaller of its own normal cap and what the slot has left, never starts on less than `SLOT_FLOOR_FRACTION` (0.1) of its cap (`cap_spent`), and a slot has at most 4 candidates. A developer round or a review run keeps its role's timeout, and its cap where it has one, when it is replaced on another agent, and so does a later round of the replacement's session; a planner there takes that agent's own (case 70bm). A role with no native cost cap that is replaced on claude-code is capped at claude-code's `max_budget_usd`, which is sized for a planner, because the table holds no other figure for it. A later session may give the role a replacement cap of its own. A run with no reported cost is booked at its own cap, or at the candidate agent's where it had none: a refused Codex planner is booked at $10, so its replacement gets `--max-budget-usd 10.0` of a $20 slot. Ceilings: a planner slot $20 and 3600 s; a developer round twice `[developer]`; a review run $20 and 3600 s, so the review's worst case is $120 where ADR-0036 says $60. The human sees the worst case before approving: the Prompt #2 screen adds `Worst case: 3 x 2 x $50.0 developer + 6 x 2 x $10.0 review = $420.0`, and the receipt's developer line gains `slot_factor=2`, so the approved ceiling is hashed. A developer or reviewer with no native cost cap has no ceiling at all, with its refused runs' capped replacements on top, so the line names it `uncapped` and gives no total: `Worst case: 3 x 2 x $50.0 developer + review uncapped` (case 70bk). The screen stays within `SCREEN_LINES` (15) lines of 80 columns: where the line would push the code off, the file list folds to one line and then the planner list gives up the one line the worst case takes (case 21ae, the longest form). Each step is taken once, so a layout constant raised past the limit still overflows and `approve` refuses it before asking (case 21ag). A receipt approved before this ADR, with no `slot_factor`, still parses for `accept`, `push` and `close-draft` (case 70ba); `implement` refuses it as a changed scope, since it never approved a slot at twice its cap (case 70bb). Prompt #1 has no approval screen (ADR-0029), so nothing is added for it.

**D6. Planner replacement and the cut-off.** `replace_planner` writes a new record beside the refused one, with `slot`, `replaces` and status `queued`, and the refused one gets `replaced_by`. It is prepared as `start` prepares any planner, in its own overlay, on the same Prompt #1, and admitted under the same limits. A queued replacement counts as queued, so `cut_straggler` does not cut while it waits, and a grace counted for another straggler is reset, so once the replacement is the last one running it gets `PLANNER_GRACE_S`, or none after a no-plan streak, as any straggler does. `model_refused` neither extends nor ends a no-plan streak, and `recommend` counts it as a run started. A slot with nothing left (`no_candidate`, `cap_spent`, `no_agent`; `record_limit` when a candidate is left but the session already holds `MAX_PLANNER_RECORDS` records, case 70bq; `sandbox_failed` when the replacement's record is written but it cannot be prepared, which ends that record `sandbox_failed`, case 70br; `stopped` when the session is stopping) keeps its refused record, `exhausted` and unusable, and the session goes on under ADR-0025 D19: `plans_ready` when another plan is usable, else `stopped`, and `wait` exits 5. That copy's D77, where an exhausted slot stops the whole session, is not ported: line 61 does not ask for it, and 1.46 and 1.49 stopped waiting for planners that deliver nothing.

**D7. The developer.** A refusal loop beside `wait_for_login` keeps the round number. The refused run's folder moves to `implementation/refused/<n>-<k>`, its overlay is removed, and `implementation.replacements` records `{n, k, agent, model, effort, category, cost_usd, seconds, mode, changed, writes, deletes}` and what replaced it; the counts come from `plan_apply`'s landing, and nothing of the refused run lands. The pick runs as a fresh session in a new overlay: Prompt #2 in round 1, Prompt #2 and the round's feedback after it. A later round resumes the replacement's own session through its agent's `resume_argv`. A replacement on another agent gets that agent's own state layers. A replacement refused at login before it changed anything still gets the login wait, and its tries are numbered after the highest kept `login-waits/<n>-<try>` folder, never counted from `login_waits`, which keeps only its last `LIST_LIMIT` entries (case 70bn). Below the overlay level a refused run may have written the real checkout, so nothing runs over it: the slot is `exhausted: not_overlay`. An exhausted slot sets the implementation's status to `model_refused` and stops, and report.md lists every refused run under `## Replacements`. The refused runs' cost, tokens and seconds count in the implementation's totals. `attempts` still counts rounds, in state.json, the report and the ledger, and the ledger's developer identity is the run's that made the commit. A run on another agent than `[developer]`'s records that agent's version as it runs, and the ledger takes it, so a line never pairs one agent's name with another's version (case 70bp). The ETA head stays `attempt n of 3`. While a round runs, its by-timeout figure is the rest of its slot from the running run's start: twice the developer's timeout less the seconds its refused runs took, never less than the run's own cap, since the run may be refused and replaced in turn (case 70bo). The figure counts each round to come, and the first round during the preflight, at its slot's ceiling, twice the developer's timeout, so it stays an upper bound; the history figure already skips a run that did not end `ok`.

**D8. The reviewer.** A refused review run is replaced inside the same run index: it reviews the same `reviewed_commit` against the same Prompt #2, in the candidate agent's own review mode with the runner's prompt as its fallback. It uses no `REVIEW_RUNS` retry, costs no developer attempt and no self-test pass, and its findings feed the same attempt; a later run of that round keeps what replaced it, and a built-in review that fails falls back as the agent that ran it says, never as the refused one's. With `REVIEW_RUNS` at 2 no run follows a replacement's run index that could show the difference, so no case can show it either. Each run in `rounds[].runs[]` gains `agent`, `model`, `effort`, `refusal`, `replaces`, `replaced_by` and `exhausted`, and the review's status set is unchanged. A slot with nothing left fails the review, with a why such as `the review did not run: model_refused [cyber]; no replacement left (no_candidate)`, which ends the cycle `review_failed` as ADR-0036 says. It is never fed back. The ledger's review fields are unchanged: `runs` counts the replacements and `cost_usd` includes them.

**D9. `MAX_ATTEMPTS` stays 3.** That copy raised it to 5 because its human asked. Here a replacement is no round, so a refusal can never use up an attempt. The last five ledger lines used 3, 3, 2, 3 and 3 attempts, and 1.48 and 1.49 still needed hand fixes; 5 would add up to two rounds a cycle, each up to twice the developer's cap, $40 of review and a self-test pass, against the faster cycles of 1.46 and 1.49, and would make ORCHESTRATOR.md's "at most twice" false.

**D10. `classify`.** `agent-run classify AGENT STREAM_FILE` prints a captured stream's event count, its last 8 event types and its verdict, and exits 0 with `model_refused [cat] from <source> [<event>]` or 5 with `no refusal: <verdict>`. It is read-only, takes no lock, needs no session and prints no content.

**D11. GitHub URLs.** `ci_repository` refuses, with exit 7, an owner or repository of `.` or `..` after the `.git` suffix is stripped, so `o/..git` is repository `.`; the init alias and https fetch forms are refused the same way. The values went unescaped into `/repos/{owner}/{repo}/actions/runs`, where a dot segment could retarget the API path. `o/a..b` and `o/.github` are still read.

**D12. `-I -B`.** The `imports` and `types` stages run lint-imports and mypy, both Python scripts, through `.venv/bin/python -I -B`, for the version probe and the run, never through their own shebangs: no `PYTHON*` variable steers them and they write no bytecode. `imports` puts `src/` on the path by argv, through `runpy`, since `-I` ignores `PYTHONPATH`, and its config reader gains `-B`. The `-x` checks stay, and `.venv/bin/python` is checked in both stages, so each still fails closed. A tool whose shebang names no python is no Python script, has no interpreter to take the flags, and runs as it is, as before: `hook-gate-test.sh` runs copies of the real Makefile with `#!/bin/sh` tool stubs and a stub interpreter, and that self-test was not in this session's approved files.

### Deviations from accepted ADRs

| From | To |
| --- | --- |
| ADR-0023: no automatic retries and no provider fallback | A run a safeguard refused is replaced; nothing else is |
| ADR-0023: no silent substitution | Kept: a replacement is a new record with `replaces`, and every refused run stays on record |
| ADR-0024: the planner status order | `model_refused` added after `timed_out` |
| ADR-0026: the worst case is 3 times the developer's cap | 3 rounds at twice the cap |
| ADR-0036: the review's worst case is $60 | $120 |
| ADR-0039: the by-timeout figure counts a round at the developer's timeout | At its slot's ceiling, twice that |

## Consequences

- A refusal no longer ends a planner, the developer or a review as a crash: the slot reruns on another model, within twice its cap, and stops on record when nothing is left.
- The human approves a higher ceiling, shown on the screen and bound in the receipt; a session approved before this commit cannot be implemented without approving again.
- A refusal never spends a developer attempt, so `MAX_ATTEMPTS` and ORCHESTRATOR.md stay true.
- The Codex and OpenCode shapes and the 2.1.332 Claude subtype stay unmeasured; a wrong pin is a refusal read as a crash, as before this ADR, and `classify` is how a captured stream corrects it.
- The judge's refusal handling is not changed.
- Reconsider the factor of 2 once refusals have been seen in the ledger, and move the seed into agents.toml in a later session, now that the reader takes the table.

## Alternatives considered

- **`--fallback-model`:** the CLI documents it for an overloaded or unavailable model; it does not fire on a refusal.
- **The seed in agents.toml now:** the approved runner refuses an unknown key, so the commit that adds it could not pass its own table check (ADR-0033, ADR-0036).
- **A fixed dollar cap per slot, or a factor of 1.5:** a factor of 2 allows exactly one full-cap replacement after a refusal, and Anthropic says a cyber or general_harms refusal before any output is not billed.
- **`MAX_ATTEMPTS` of 5, as that copy chose:** a replacement is no round here, so it buys nothing and costs up to two rounds a cycle.
- **An exhausted planner slot stops the session (that copy's D77):** planning already stops waiting for planners that deliver nothing.
- **Every tool run through the interpreter, a shell stub included:** it would break hook-gate-test's stub verify chain, which this session could not edit.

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

- The downstream copy's commit 0b89785 and its ADR-0039, fetched into this repo's `.git`.
- Anthropic, *Refusals and fallback*: <https://platform.claude.com/docs/en/build-with-claude/refusals-and-fallback> ("A refusal is a successful HTTP 200 response with `stop_reason: "refusal"`"; the categories; how refusals are billed).
- Anthropic, *Handle streaming refusals*: re-sending a refused request to the same model usually refuses again, and the conversation context must be reset, so a replacement is a fresh session and never a model the slot tried.
- Claude Code, *Model configuration*, "Automatic model fallback": <https://code.claude.com/docs/en/model-config>, read as an extracted summary.
- Claude Code CHANGELOG, 2.1.332, as planner 1 found it: <https://raw.githubusercontent.com/anthropics/claude-code/refs/heads/main/CHANGELOG.md>.
- Python, *Command line and environment*: `-I` implies `-E`, `-P` and `-s`; `-B` writes no `.pyc` files.
- GitHub, repository names: ASCII letters, digits, `.`, `-` and `_`.
- Cases: `tools/prism/agent-run-gate-test.sh` groups 70 (70a to 70bl), 49 (49bf to 49bl), 62 (62bg, 62bh), 21ae and 31p; `tools/prism/imports-gate-test.sh` 08, 08b, 11b and 11c; `tools/prism/types-gate-test.sh` 10b, 10g, 13c and 13d.
