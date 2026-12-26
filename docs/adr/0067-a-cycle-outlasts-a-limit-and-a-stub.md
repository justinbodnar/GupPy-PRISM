---
id: "0067"
title: "A cycle outlasts a limit and a stub"
status: proposed
notes: "Amends ADR-0025 (which text is the plan), ADR-0036 section 5 (a review that did not run) and ADR-0063 section 4 (the early check)."
date: 2026-12-26
deciders: [Justin Bodnar]
governs: [all]
---

# ADR-0067: A cycle outlasts a limit and a stub

- **Status:** Proposed
- **Date:** 2026-12-26
- **Deciders:** Justin Bodnar

## Context

Three faults cost the cycle for ROADMAP 1.03 its time or its result.

- Its third review met the account's 5-hour usage limit. The CLI printed the reset time, one hour away, and the runner ended the cycle as `review_failed` within seconds.
- Its early check ran 81 of the runner self-test's 83 groups in one body, 37 minutes for each attempt, while the pass runs the same groups as six parts side by side.
- One planner's `plan.md` was a 158-byte note that its plan was in its final message of 23,697 bytes. The plan file wins over the message, so the best-researched plan could not be chosen.

## Decision

1. **A review that meets the usage limit waits for the reset.** When Claude Code's answer is its own usage-limit line with a time of day and a zone, the runner waits until that time plus a minute, polling the guard, and runs the review again. The refused run is not counted. It waits at most twice in a round, and never past 5 hours 15 minutes or for a reset given as a date; then the review fails as before, and its detail names the limit. `review.json` keeps each wait under `limit_waits`.
2. **A wide early check runs as parts.** When the changed groups' `GROUP_SECONDS` sum past 240 s, the early check runs the `--shard` parts that own them side by side, each counted against its exact `PLAN` share, and the canary with the same `--parts`. A narrower change still runs one `--groups` body.
3. **A stub plan file gives way to the final message.** When the plan file is under 1024 bytes and the final message is at least 1024 bytes and four times its size, the message is the plan and the file is listed beside it. agy keeps ADR-0060's rule: only its `implementation_plan.md` is its plan.

## Consequences

- A cycle can stand still for hours, on record: `status` says why and until when. The guard's wall hours still bound it.
- Only the reviewer waits. A planner, developer or judge at the limit ends as before, since a planner has siblings and a judge never blocks a close.
- Only Claude Code's line is known. Another vendor's limit ends the review as before.
- The early check runs whole parts, so it also runs unchanged groups in them. That costs CPU and saves wall time.
- Reconsider the line's pattern when the pinned CLI changes; case 56v holds the wording it reads.

## Alternatives considered

- **Retry on a fixed schedule:** spends runs against a limit whose end is printed.
- **Switch to another reviewer at the limit:** changes who reviews without the human's word.
- **Refuse a stub plan:** loses a plan the runner already holds.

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

- ADR-0025, ADR-0036, ADR-0038 (the login wait this follows), ADR-0060, ADR-0063
- `tools/prism/agent-run-gate-test.sh` 28ab, 28ac, 56t to 56w, 81p
