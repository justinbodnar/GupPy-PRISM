---
id: "0002"
title: "Module conventions"
status: accepted
date: 2026-11-01
deciders: [Justin Bodnar]
governs: [all]
---

# ADR-0002: Module conventions

- **Status:** Accepted
- **Date:** 2026-11-01
- **Deciders:** Justin Bodnar

## Context

ForgeKit-PRISM keeps the rules that shape how its modules fit together in `src/MODULES-README.md`: module layout, the `tests/<Module>/` requirement and the new-module minimum, testing conventions, module boundaries and data ownership, plan requirements, approval scope, the smallest-wiring-change rule, and the ADR workflow. Its `AGENTS.md` adds the guardrails around the pre-commit gate (Context discipline rule 6) and the "When to stop and ask the developer" file list. GupPy-PRISM had no equivalent: its `README.md` and `AGENTS.md` say that modules are isolated, but none of the rules above were written down.

`docs/ROADMAP.md` requires every Block 1 session to be compared against its ForgeKit counterpart so no guardrail is lost (line 5), and Session 1.21 (line 28) ports these rules. The comparison was made against ForgeKit commit 8ba48d5.

Many of ForgeKit's rules are worded in Symfony, Twig, Doctrine, or PHPUnit terms. Three rules in ForgeKit's `src/MODULES-README.md` also contradict ForgeKit's own `AGENTS.md`, which bans curated contract sections from module READMEs:

- a module's public surface is "README-declared", while `AGENTS.md` forbids an `Allowed Module Interface` section;
- a subscriber declares its subscriptions in a `Subscribed Events` section, which `AGENTS.md` forbids;
- `docs/adr/README.md` and `template.md` are "the only files in `docs/adr/` that may be read without explicit developer approval", while `AGENTS.md` pre-approves reads under `docs/adr/` and requires reading the ADRs that govern the module being edited.

None of the GupPy gates that would enforce these rules are wired yet: import-linter (Session 1.07), mypy (1.08), pytest + coverage (1.09), gitleaks (1.10), readme-sections (1.13), and the structure check + markdownlint (1.20).

## Decision

`src/MODULES-README.md` is the canonical home of GupPy-PRISM's cross-cutting module conventions. It is ported rule by rule from ForgeKit's `src/MODULES-README.md` at 8ba48d5 and adapted to Python: pytest instead of PHPUnit, a src-layout package per module, and `tools/prism/importlinter.ini` instead of deptrac. Rules specific to Symfony, Twig, Doctrine, or PHPUnit's `final` handling are dropped; rules tied to ForgeKit's own modules (the Billing exception, Gatekeeper and Audit data ownership) are generalized rather than dropped. The three contradictions above are resolved in favour of `AGENTS.md`:

- a module's public surface is declared in code: the names its `__init__.py` exports and lists in `__all__`, with docstrings documenting inputs, outputs, side effects, and errors;
- a subscription to another module's events is a dependency declared in `tools/prism/importlinter.ini`, not a README section;
- an ADR author reads `docs/adr/README.md` and `template.md`, then only the ADRs whose `governs:` includes the module touched or `[all]`.

`AGENTS.md` keeps the stop-and-ask master list. Context discipline rule 6 additionally forbids adding entries to any gate baseline (mypy, gitleaks) and lowering the coverage floor. Stop-and-ask #2 adds `ORCHESTRATOR.md`, `src/MODULES-README.md`, `.githooks/`, `.github/`, and `ledger/`. `AGENTS.md` points to `src/MODULES-README.md` where it hands module rules off.

Until each gate's session wires it, the matching rules are enforced only by review; the "Enforcement" section of `src/MODULES-README.md` maps each rule to its session. The sample package `guppy` does not yet satisfy two of the rules: it has no `tests/guppy/` directory, and its README H1 is `# guppy`, not `# guppy Module`. Session 1.20 (`docs/ROADMAP.md` line 27) brings it into compliance; this ADR changes neither `src/guppy/` nor `tests/`.

## Consequences

- Agents and contributors find the cross-cutting module rules in one file, and module READMEs stay minimal.
- Sessions 1.07, 1.13, and 1.20 have a written specification of what their gates must enforce.
- Downstream projects inherit the conventions when they copy the repo.
- Until those sessions land, every rule is review-enforced, and `guppy` knowingly breaks two of them.
- `src/MODULES-README.md` is one more canonical doc to keep in sync; the same-commit canonical-doc rule and stop-and-ask #2 limit the drift.
- Requiring `__init__.py` rules out implicit namespace packages as modules.
- Reconsider when a downstream adopts a framework that imposes its own module layout (it records an ADR that extends or supersedes this one), or when the code-graph tool (Session 1.01) changes how public surfaces are discovered.

## Alternatives considered

- Keep the conventions in `AGENTS.md`: rejected, because `AGENTS.md` loads in every session and the extra rules would raise the orient-phase token floor.
- Port ForgeKit's file verbatim: rejected, because its Symfony, Twig, and Doctrine rules have no meaning in a Python base repo.
- Wait until Session 1.20 and land the rules with their enforcement: rejected, because the enforcing sessions need a written specification and plan reviews need the rules now.
- One ADR per convention: rejected, because they are one coherent commitment and `src/MODULES-README.md` requires bundling such decisions.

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
The `readme-sections` gate (run by `make verify` once Session 1.13 wires it)
fails the commit if any of the four headers above appear in a module README.

## References

- ForgeKit-PRISM `src/MODULES-README.md` and `AGENTS.md` (Context discipline rule 6; "When to stop and ask the developer"), commit 8ba48d5.
- ForgeKit-PRISM `.github/scripts/check-structure.sh` rules 4 and 5 (`tests/<Module>/` exists; module README H1 is `# <Module> Module`), commit 8ba48d5.
- `docs/ROADMAP.md` lines 5 and 28 (Session 1.21), and Sessions 1.07, 1.08, 1.09, 1.10, 1.13, and 1.20.
- [ADR-0001](0001-guppy-sample-package.md): guppy sample package.
- [`src/MODULES-README.md`](../../src/MODULES-README.md).
