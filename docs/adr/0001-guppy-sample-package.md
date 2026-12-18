---
id: "0001"
title: "guppy sample package"
status: accepted
date: 2026-11-01
deciders: [Justin Bodnar]
governs: [guppy]
---

# ADR-0001: guppy sample package

- **Status:** Accepted
- **Date:** 2026-11-01
- **Deciders:** Justin Bodnar

## Context

GupPy-PRISM is a base repo with no application domain, but its gates (ruff, import-linter, mypy, pytest + coverage, bandit + semgrep, readme-sections) need real code to run against. The Session 1.00 skeleton shipped that code as a flat `src/guppy.py` containing a single `print("hello world!")`. That file printed on import, had no directory to hold a module `README.md`, and wasn't discovered by `[tool.setuptools.packages.find]` (the package list came out empty).

ORCHESTRATOR Step 3 requires a module-existence ADR from any session that writes code into a module that isn't yet declared in `tools/prism/importlinter.ini` and isn't established by an accepted ADR. Session 1.17 writes code into `guppy`. The matching import-linter contract is deferred to Session 1.07, which creates `importlinter.ini`.

## Decision

`guppy` is a module of GupPy-PRISM: a regular package (with `__init__.py`) at `src/guppy/`, in the src layout. Its only job is to be the sample code that proves the gates.

- Public API: `guppy.greeting() -> str`, which returns the sample greeting.
- `python -m guppy` prints the greeting (`src/guppy/__main__.py`).
- Importing `guppy` has no side effects.
- Standard library only; it imports no other first-party module.

Its module-boundary contract is added to `tools/prism/importlinter.ini` in Session 1.07.

## Consequences

- The gate sessions (1.06–1.14) get a concrete, typed target with no import-time side effects.
- `packages.find` (`where = ["src"]`) discovers `guppy` with no `pyproject.toml` change.
- AGENTS.md's module README discipline and the readme-sections gate (1.13) have a real module README to act on.
- Until Session 1.07 lands, guppy's boundary is declared here but not enforced by any tool.
- ORCHESTRATOR Step 3 is satisfied for guppy only once this ADR is accepted.
- Downstream projects inherit the name `guppy`. When they replace or extend the package, they deprecate or supersede this ADR. ROADMAP Session 1.16 (generalizing static names) may revisit the name.

## Alternatives considered

- **Keep the flat `src/guppy.py`:** rejected. It has no home for a module README, prints on import, and isn't discovered by the current packaging config.
- **Implicit namespace package (no `__init__.py`):** rejected. It is less explicit for packaging, mypy and import-linter, and gains nothing for a single-package sample.
- **No sample package:** rejected. The type, test, coverage and security gates would have nothing to check.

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

- docs/ROADMAP.md: Session 1.17 (L22); Session 1.07 (L12, deferred contract)
- ORCHESTRATOR.md: Step 3
- AGENTS.md: "Module README discipline"
- docs/adr/template.md
