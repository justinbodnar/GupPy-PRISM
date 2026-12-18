---
id: "NNNN"   # in a copy, its own "<ns>-NNNN", ns its adr_namespace (ADR-0046)
title: "Title (short noun phrase, same as the H1 below)"
status: proposed   # proposed | accepted | deprecated | superseded
# superseded_by: "NNNN"   # only set when status: superseded
# supersedes: ["NNNN"]    # full supersession; for partial, put a notes: field instead
# notes: "Free-text supersession or scope qualification."
date: YYYY-MM-DD
deciders: [developer name]
governs: [module]   # module/package names from src/<module>/; use [all] for foundational rules
---

# ADR-NNNN: Title (short noun phrase)

- **Status:** Proposed | Accepted | Deprecated | Superseded by ADR-NNNN
- **Date:** YYYY-MM-DD
- **Deciders:** developer name(s)

## Context

What is the situation that forces a decision? Describe the forces at play (technical, business, social, AI-safety) and any relevant constraints. Keep this section factual.

## Decision

What is being decided. State the choice clearly in one or two sentences, then expand with detail if needed.

## Consequences

What does this decision make easier, harder, or impossible? List both positive and negative consequences honestly. Cover:

- What other parts of the system this affects
- What conventions or rules it locks in
- What it forecloses (options we are giving up)
- When this decision should be reconsidered, if ever

## Alternatives considered

Briefly list the options that were on the table and why each was rejected. One sentence per alternative is fine.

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

Links to source material, prior discussion, library documentation, etc.
