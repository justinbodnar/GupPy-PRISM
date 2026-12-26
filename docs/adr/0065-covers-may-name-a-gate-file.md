---
id: "0065"
title: "Covers may name a gate file"
status: proposed
notes: "Amends ADR-0029 section 4 (covers may name an exact file under tools/prism/) and ADR-0040 section 9 (a sabotage target is in the runner exactly once)."
date: 2026-12-26
deciders: [Justin Bodnar]
governs: [all]
---

# ADR-0065: Covers may name a gate file

- **Status:** Proposed
- **Date:** 2026-12-26
- **Deciders:** Justin Bodnar

## Context

`structure` and `security` declare `stage_reads = ["*"]`, because a case of each repeats its stage over the whole tree. ADR-0029 section 4 leaves a self-test out of a map row when its `stage_reads` name the file, or the two would sit in every row, and it forbids `covers` to name a path under `tools/prism/`. Together the two rules left a hole: a change to `structure-gate-test.sh`, `check-structure.sh`, `security-gate-test.sh`, `security-check.py` or any semgrep or bandit rule file ran neither self-test.

A second gap let a self-test prove less than it says. A sabotage replaced every occurrence of its target in the runner, and sixteen targets were there more than once, in different functions, so a case could go red for a place it does not test.

## Decision

1. **`covers` may name an exact file under `tools/prism/`.** It adds that self-test to what the file's map row selects. A folder or a pattern there is still refused, `stage_reads` may still name nothing there, and neither may name one of the four files that decide or measure selection, which run everything. The map's rows stay as the canary measures them, and the canary checks that a self-test opens each file its `covers` name.
2. **`structure` and `security` cover their own script, the checker each tests, and every rule file that checker loads.**
3. **A sabotage target is in the runner exactly once,** or, written `def NAME: text`, exactly once in that function. `mutate` refuses any other, and `--check-targets` names each repeated target and exits 1.

## Consequences

- A change to either stage's own files runs its self-test in the cycle that makes it. Case 00ag holds this for every self-test whose `stage_reads` is `["*"]`, in a copy too.
- A runner from before this ADR refuses a table that uses such an entry, so a clone that is behind is updated before its next cycle.
- A new rule file for the security stage needs its line in `covers`. 00ag cannot see a missing one.
- Reconsider if a third self-test needs `stage_reads = ["*"]`.

## Alternatives considered

- **The runner always selects a self-test by its own script:** covers the scripts, not the checkers or rule files.
- **Put both in every map row:** rejected by ADR-0029 for its cost, and still too dear.
- **A pattern such as `*.sh` in `covers`:** legal before this, and selects far more than these files.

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

- ADR-0027, ADR-0029, ADR-0040; `docs/GATES.md` "Self-test selection"
- `tools/prism/agent-run-gate-test.sh` 00ag, 00ah; `tools/prism/orchestrator-gate-test.sh` 13p, 13t to 13v
