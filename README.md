# GupPy-PRISM

![GupPy-PRISM](docs/guppy-prism-logo.png)

This repository is the Python base repo of **PRISM** (Programmable Repo Intelligence & Safety Mesh): a template that downstream Python projects copy to inherit an AI-friendly, gated development workflow.

AI agents: start at [`AGENTS.md`](AGENTS.md).

This is a base repo, not a product. It has no application domain of its own. A downstream project copies it once, and may then take this repo's later changes by git merge (`docs/DOWNSTREAM.md` § "Take template updates"); nothing a copy changes flows back here. `docs/DOWNSTREAM.md` is the rename checklist.

## Quick start

1. On this repository's GitHub page, click **Use this template**, then **Create a new repository**. The copy starts with a single commit and shares no history with this one until it adopts this repo's history once, to take its updates by merge (`docs/DOWNSTREAM.md`).
2. Clone the copy into a folder with the new repository's name, and start an agent there: Claude Code, Codex, OpenCode or any agent with a shell.
3. Tell the agent: read INSTALL.md. It asks you a few questions, runs `make init`, and gives you the key and token steps to run in your own terminal.

**Video walk-through:** not recorded yet; its link goes here.

The button appears only while the maintainer has ticked **Template repository** under the repository's Settings, General. Without it, clone this repository and follow `docs/DOWNSTREAM.md` "Rename a copy", or set the new origin in the answers and run INSTALL.md all the same.

## Dev Workflow

The PRISM development loop, originally built for the ForgeKit (PHP/Symfony) project. This repo keeps the same loop and swaps the gates to Python equivalents.

![PRISM dev workflow — PHP reference](docs/llm-dev-workflow.png)

## Mission

These docs exist for one reason: to let AI agents and humans confidently add, modify, or remove features in a system without breaking unrelated parts. Every rule, every approval gate, and every module boundary serves that goal. If a rule does not serve it, the rule is wrong and should be revised.

## Language

Python 3.12+ (confirm against `python3 --version` on the dev host). No web or application framework is mandated; a downstream project picks its own (FastAPI, Flask, Django, CLI-only, etc.) and records the choice as an ADR. Prefer established, well-maintained libraries over custom code; record any deviation in an ADR under `docs/adr/`.

## Layout

| Path | Role |
|---|---|
| `src/<package>/` | application / library code (`AGENTS.md` "Module index" lists the packages) |
| `src/MODULES-README.md` | cross-cutting module conventions: layout, tests, boundaries, plan requirements, ADR workflow |
| `tests/` | pytest suite |
| `tools/prism/` | gate configuration (ruff, mypy, import-linter, bandit, etc.), and `project.toml`, this project's names and hosts |
| `docs/adr/` | architecture decision records (MADR front-matter, `governs:`) |
| `docs/ROADMAP.md` | scope ledger (human-approved edits only, ADR-0030) |
| `INSTALL.md` | the first run of a new copy, which an agent reads after the clone (`make init`) |
| `docs/DOWNSTREAM.md` | checklist for renaming a copy or moving to a new machine |
| `docs/GATES.md` | on-demand reference: what each `make verify` stage checks |
| `docs/AGENT-REFERENCE.md` | on-demand reference: pre-approved operations, session economics, starter prompt |
| `docs/PROBLEMS-TO-TACKLE.md` | on-demand reference: failure modes rated against this repo's gates, and the future-work list |
| `ledger/` | session ledger (which model/effort built what) |
| `Makefile` | the `make verify` gate runner |

## Core Architecture

A module owns one responsibility and defines its rules in its own `README.md`. Modules do not import one another's internals; functionality needed across a boundary is exposed as a documented public API first. Module boundaries are enforced by **import-linter** (`tools/prism/importlinter.ini`), not by convention. A fresh copy ships with a single sample package; downstream projects add modules under the same rules.

## Security Baseline

The base repo mandates the automated security gates only: **gitleaks** (secrets), **pip-audit** (dependency CVEs), and **bandit + semgrep** (Python code scan). A downstream project sets its own application security standard (for example OWASP ASVS) and cites it in ADRs.

## Hard Rules

- Work on one module at a time unless an accepted ADR permits cross-module work.
- Do not import another module's internal files; expose a documented public API first.
- Update a module's `README.md` when its public API, callers, dependencies, or data usage change.
- Prefer established best-practice libraries over custom code; do not reinvent security-sensitive systems without a documented reason.
- Security-related decisions must be researched against current best practice and documented in the relevant module README before being written as code.
- `docs/ROADMAP.md` is edited only by the human, by hand or through a signed accept's bookkeeping commit (ADR-0030).
- Never bypass the pre-commit gate (`make verify`).

## Gates

Every commit runs `make verify` through the pre-commit hook in `.githooks/`; a fresh clone enables the hook once with `make hooks`. See [`AGENTS.md`](AGENTS.md) § "Before committing" for the full chain.

## License

License: MIT. See [`LICENSE`](LICENSE).

Created by Justin Bodnar.
