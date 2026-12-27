---
id: "0066"
title: "Who approved is asked of every record"
status: accepted
notes: "Amends ADR-0055 D2 and D3 (close --auto and park), ADR-0056 (the --auto landing limits after a human approval) and ADR-0064 decision 2 (what a ROADMAP change may write)."
date: 2026-12-26
deciders: [Justin Bodnar]
governs: [all]
---

# ADR-0066: Who approved is asked of every record

- **Status:** Accepted
- **Date:** 2026-12-26
- **Deciders:** Justin Bodnar

## Context

ADR-0064 stamps a session as autonomous when any one of three records says `--auto`: the receipt, `state.json` or the guard journal. That is the safe side for a label. It is the wrong side for permission: `close --auto` and `park` act without the human, and a receipt and a `state.json` both rewritten to say `auto` passed them, because the journal was never asked.

The landing limits had the opposite fault. They applied to any session the journal had ever recorded an `--auto` approval for, so an item the human then approved at their terminal was still refused past them.

The check of a ROADMAP change judged only lines that looked like a stamp in a few shapes, and did not see a change that took a stamp away.

## Decision

1. **`close --auto` and `park` need all three records.** The receipt, `state.json` and a journal whose latest approval record for the session is an `auto` must each say so. A journal that is missing, broken or restarted by a signed `resume` since the approval refuses, and the human closes that session.
2. **The landing limits follow the latest approval.** They apply when the receipt, `state.json` or the journal's latest approval record says `--auto`, or the receipt cannot be read. A human approval at the terminal after an `--auto` one is recorded in the journal, and from then the list the human approved bounds the landing. The session still counts as an item of its run.
3. **More shapes read as a completion stamp:** a linked or HTML-tagged `Session`, prefixes in any order, `is completed` and its like, and `completed` with a date right after it anywhere later in the line. Each is refused unless it is the stamp the runner writes.
4. **A change cannot remove a stamp.** A `replace` of a stamped line must carry that line's stamp.

## Consequences

- Nothing acts for the human on files the Orchestrator can edit alone.
- The journal has no key, so a process that appends a well-formed record can still pass for either approval. Such a process could equally have written a human receipt from the start, so decision 2 opens nothing new. ADR-0056's root layer is what closes it.
- A line whose description says "completed 12/25/2026" is refused in a change file and must be reworded.
- Removing a completed line is the human's edit, by hand.
- Reconsider if approvals gain a signature.

## Alternatives considered

- **Keep the landing limits after a human approval:** refuses what the human just approved, and stops no forger, for the reason above.
- **Sign Prompt #2's approval:** closes the forgery, and costs the human a passphrase in every cycle.
- **Ban the word "completed" from change files:** catches every shape, and refuses ordinary prose.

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

- ADR-0050, ADR-0055, ADR-0056, ADR-0064
- `tools/prism/agent-run-gate-test.sh` 45ab, 45ah, 76n to 76af, 77ae, 77af
