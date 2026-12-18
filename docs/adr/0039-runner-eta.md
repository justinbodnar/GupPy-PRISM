---
id: "0039"
title: "The runner's ETA in status and wait"
status: accepted
date: 2026-11-20
deciders: [Justin Bodnar]
governs: [all]
---

# ADR-0039: The runner's ETA in status and wait

- **Status:** Accepted
- **Date:** 2026-11-20
- **Deciders:** Justin Bodnar

## Context

`agent-run status` and `wait` named a session's phase and each step's result, and gave no figure for when the work would end. The Orchestrator's ETAs were its own guesses, and one allowed a single rework round when two happened.

The runner has the measurements. Each planner, developer attempt, gate, self-test, review run and judge run records its seconds when it ends, in the session's `state.json`, and the ledger keeps some of them per session. A running step's start was not always recorded: a developer attempt, a gate, a self-test and a review round wrote their record only once they ended.

The caps bound every step: a planner's `timeout_s`, the developer's `timeout_s`, `GATE_TIMEOUT_S` (3600 s) for each gate and for the commit's hook, each self-test's `timeout_s`, `REVIEW_RUNS` (2) review runs per round, each under the reviewer's `timeout_s`, and the judge's `timeout_s`. `MAX_ATTEMPTS` (3) bounds the rework: the first attempt and two feedbacks.

## Decision

`status` and `wait` print the ETA last, through the shared `print_session`, so both show the same lines. `wait` prints it only in the output it already prints when it returns, and nothing while it polls. The ETA reads and never writes, and no failure in it changes an exit code: a step it cannot compute says the ETA is unavailable.

1. **Two figures.** By history, each step takes the longest matching duration seen. By timeout budget, each step takes its cap. Each figure gives this pass, and, while a rework round is still allowed, the end with every one of them run in full: each developer attempt left of `MAX_ATTEMPTS`, with its commit, every gate, the selected self-tests and both of its review's runs. Status computes it again at each call, so each attempt and each review moves it.
2. **The longest seen, not the median.** A median repeats the underestimate a typical run gives. The sample count is printed beside the figure: the samples behind every step it adds up.
3. **Matching.** A planner matches by agent, model and effort where such samples exist, else by role. The developer, the commit's hook, each gate and self-test, the review and the judge match by role or name, because the table fixes them. The preflight, the verify gate and the commit's hook all run `make verify`, so they share its samples. A review sample is one round, its runs added up.
4. **The history.** The runner reads it at each call, read-only: the latest 20 sessions under `.prism/sessions/` whose `state.json` reads, this one included, then the ledger's latest 20 lines for any key those sessions give no sample of. A session is read only when its id names a real folder in a real sessions folder, and its `state.json` is a regular file of at most 8 MB, opened with no link followed and without blocking. The ledger's compatible figures are a planner's seconds, the developer's when it had one attempt, the review's when it had one round, and the judge's when one run scored; its self-test numbers are case counts, so they are not used. No sample comes from a planner or an attempt that did not end `ok`, a gate or self-test with no exit code (a timeout, a skip or a failure to start), a review round with a timed-out run, or a judge run still running, crashed or timed out, and no duration counts unless it is a finite number from 0 to the longest a cap allows.
5. **Start times.** Where the state did not record when a running step began, the supervisor now records that alone, through the state writer it already has. A gate's or a self-test's record is `{"status": "running", "started_at": ...}` until its own record replaces it, the review record holds `started_at` while a round runs, and the implementation holds `attempt_started_at` while a developer attempt runs. The landing begins as the attempt ends, so the state is saved with the attempt's record, `ended_at` and no outcome yet, before the landing starts. Planners and judge runs already recorded `started_at`. A state an older supervisor wrote has no start, and the ETA says it is unavailable.
6. **What each phase counts.**

   | Phase | The ETA |
   |---|---|
   | `planning` | Every running and queued planner to `plans_ready`, the queue run as the supervisor admits it: ascending `n`, each agent's and endpoint's `max_parallel`, and one at a time below a sandbox |
   | `implementing` | The preflight, a developer attempt or the commit's hook, naming the attempt, then the rest of its pass |
   | `verifying` | The gate, self-test or review round running, then the rest of the pass in `run_gates`' order |
   | `judging` | This run alone: a second run after a failed one is another `judge` command |
   | `drafted`, `plans_ready`, `compared`, `prompt2_approved`, `reported`, `accepted`, `pushed` | No ETA: what is awaited |
   | A login wait (`awaiting_login`) | No ETA: the login on this host |
   | `stopped`, or a supervisor that is gone | No ETA, and why |

7. **The rework rounds left.** They are `MAX_ATTEMPTS` less the attempt's number. Once a pass's review has settled, at deploy or graph-refresh, none is left unless the table or a self-test is red or a finding is open, as `run_implementation` decides, and deploy and graph-refresh run after a review that settled with no new commit end the cycle. The self-tests a pass runs are the recorded selection, else the one Prompt #2 showed, from the approved artifacts; a self-test this pass has run already is not counted again.
8. **The lines.** A duration is rounded up to the minute, and a clock time is UTC, rounded up to the minute:

   ```text
   agent-run: eta: attempt 2 of 3: self-test stub, running 10m; 1 more rework round allowed
   agent-run: eta by history: this pass 23m, at 2026-11-21T00:50Z; with 1 more rework round 1h28m, at 2026-11-21T01:54Z (longest seen per step, 28 samples)
   agent-run: eta by timeout budget: this pass 4h20m, at 2026-11-21T04:46Z; with 1 more rework round 12h50m, at 2026-11-21T13:16Z
   ```

   The scope is `this pass`, `every planner` while planning, or `this run` for the judge. With no rework round left, a figure is the pass alone. A figure whose running step has run past its value says `exceeded: <step> has run <time>, past the longest seen, <time> of <n> sample(s)`, or `past its cap of <time>`, never a past or zero time. A figure with a step that has no sample or no known cap says `unavailable, no history for ...` or `unavailable, no known cap for ...`. With no ETA the one line is `agent-run: eta: none, ...`, saying what is awaited or why.

## Consequences

- The Orchestrator can quote a measured figure and the worst case the caps allow, each with every rework round still allowed counted.
- `status` and `wait` read up to 20 `state.json` files, each capped at 8 MB, and the whole lines in the ledger's last 8 MB at each call, so a ledger that has grown past 8 MB still gives its latest lines.
- A gate's record reads `running` while it runs. That is not green, so a session whose supervisor dies mid-gate is red for it, as it was when the record was missing.
- The caps figure needs `agents.toml` for the self-tests', the reviewer's and the judge's caps and for the planners' limits. When it cannot be read, the figure says what it lacks.
- Both figures lean late: the longest seen, rounded up, and the caps, which a step rarely reaches. Neither predicts the human, whose checkpoints have no ETA.
- Reconsider this when the ledger records each step's duration, when 20 sessions hold too few samples for a new agent or model, or when a rework round can be shown to need less than a whole pass.

## Alternatives considered

- The median of the matching durations: it repeats the underestimate that a typical run gives.
- Matching the developer, the reviewer and the judge by agent, model and effort too: the table fixes them, so it would only split their samples.
- Printing the ETA while `wait` polls, at its start and on each change: `wait` prints when it returns, as `status` does.
- A record of the running step with its kind, number and cap: the start timestamp alone is new, and the rest is read from the state the supervisor already writes.
- A timing store or new ledger fields: neither is needed for an advisory figure.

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

- ADR-0024 (the runner), ADR-0025 (planning and its queue), ADR-0026 (the implementation and its gates), ADR-0030 (the judge and the ledger), ADR-0036 (the review), ADR-0038 (the login wait).
- `tools/prism/agent-run.py`, `eta_lines` and the functions after it; `tools/prism/agent-run-gate-test.sh` group 62.
