---
id: "0049"
title: "A copy's own name in the init round trip"
status: accepted
notes: "Amends ADR-0043 section 1 and ADR-0048, whose template_shape now also takes a copy's own name out of the text init does not write. No other ADR is edited."
date: 2026-11-28
deciders: [Justin Bodnar]
governs: [all]
---

# ADR-0049: A copy's own name in the init round trip

- **Status:** Accepted
- **Date:** 2026-11-28
- **Deciders:** Justin Bodnar

## Context

A downstream copy took the template at `aca934d` by merge (ADR-0047), as its `2705056`. 18 of its 19 self-tests passed. Init failed 7 of 219 checks: 04s, 04t, 06i and 11i, and the round trips 12b, 12o and 13u, which repeat 04s. Each failure was rule 9 finding one of that copy's names in the renamed fixture:

- **Its own text:**
  - `docs/legacy-reference.md`, on lines 3, 8 and 13;
  - line 36 of `src/MODULES-README.md`, which cites its module ADR.
- **The template's text:**
  - two comments in `tools/prism/agent-run.py`;
  - one comment in `tools/prism/agent-run-gate-test.sh`.

  All three name the downstream copy that measured something.

`template_shape` adds a copy's names to `inherited_names` (ADR-0043), so rule 9 checks them everywhere in the round trip. That matches the template: it names itself only where `make init` writes its name, and 04t proves that. A copy is different. Rule 9 checks a copy only for the names it inherited, so the copy may name itself in any text it writes, and init never rewrites that text.

ADR-0048's built copies had no such text, so they passed.

## Decision

1. **In a copy, `template_shape` takes the copy's own name out of the text init does not write.**
   - **What changes:** each whole word of the copy's repo, dist or module name, as rule 9 matches it, becomes `copy`, in every file rule 9 scans.
   - **What keeps the name:** every place where init writes it:
     - `src/<M>/`, `tests/<M>/` and `importlinter.ini`;
     - the `src/<M>/` and `tests/<M>/` paths in any file;
     - `--repo` in `AGENTS.md`, `ORCHESTRATOR.md` and `PRISM.md`;
     - the module name in M's Module index bullet;
     - `README.md`'s first line, logo line and credit line;
     - `pyproject.toml`'s name and description;
     - the ADR Index rows, which rule 9 already allows.

   So 04t still proves that init renames each of those places. `template_shape <dir> own` leaves this step out, as a control.
2. **The template names no downstream copy.** Its three comments that named that copy now say "a downstream copy" or "a copy".
3. **Case 12x proves decision 1.**
   - **The fixture:** a copy that names itself in four places init does not write: a doc of its own, `src/MODULES-README.md`, `README.md` after line 1, and its Module index bullet.
   - **What it checks:**
     - shaping changes exactly those 4 files, and each name there becomes `copy`;
     - init's places keep the name;
     - the round trip is green;
     - with `own` left out, the round trip is red at 04s.

## Consequences

- **A copy can name itself.** It may use its own name in its docs, and in template files it edits, and the init self-test stays green. In the files init edits, only init's own places keep the name.
- **Only the fixture changes.** Shaping writes only fixture copies, and 12a proves the template's tree is unchanged by it.
- **Nothing checks that the template names no downstream copy.** A copy's round trip now replaces the copy's own name in template files too. Decision 2 fixed the three cases that exist; a new one would go unseen.
- **The proof:**
  - **GupPy:** init passes 220 of 220.
  - **That copy:** on a clone of `2705056` with these files, init passes 220 of 220.

## Alternatives considered

- **That copy stops naming itself in its docs.** Rule 9 does not ask a copy to, and every later doc that names the copy would turn init red.
- **Filter rule 9's output in the round trip down to init's files.** A path that init failed to rewrite in another file would be filtered out too.
- **Drop the copy's names from `inherited_names` in the round trip.** Then 04t would no longer prove that init renames the copy's names where it writes them.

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

- [ADR-0016](0016-project-identity-and-name-agreement.md), rule 9 and `inherited_names`.
- [ADR-0043](0043-release-proof-fixes.md), `template_shape` and its edits.
- [ADR-0048](0048-self-tests-on-a-namespaced-multi-module-copy.md), the copy's self-tests this completes.
- `docs/GATES.md` § "Self-test selection", the copy rule in one bullet.
