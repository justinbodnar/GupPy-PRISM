# PRISM

**PRISM** = Programmable Repo Intelligence & Safety Mesh.

The Python reference implementation of PRISM is a base repo that downstream Python projects copy to get a queryable, gated development workflow (code-graph navigation + ADR-as-data + enforced module boundaries + a pre-commit gate) instead of a README-driven one where architecture rules live in prose and agents must remember them. It is the Python sibling of ForgeKit-PRISM (PHP/Symfony).

**Branch:** master
**Status:** Block 1, the base repo, is built, and its sessions' decisions are the ADRs in docs/adr/. docs/ROADMAP.md is the live tracker.
**Maintainer:** `maintainer` in tools/prism/project.toml, which holds this project's names and hosts; `<key>` below stands for that key's value.

## Standing instructions (read every time you pick this up)

1. **Always research current best practices** before adding any new tool, library, or pattern. The AI tooling landscape moves fast; check first.
2. **Do not add paid dependencies.** No paid SaaS, no commercial services, no subscriptions. If a free OSS equivalent exists, use it. If only paid solutions exist, surface the trade-off and wait for explicit approval.
3. **Do not invent novel solutions** unless (a) no free tool exists for the job and (b) the maintainer has explicitly approved the custom build. Default to adoption over invention.
4. **Do not use paid CI minutes** or any service that requires the repo to be public. Every gate must work in a private repository. All gates run via the pre-commit hook + make verify locally; CI runs the same make verify inside free private-repo minutes.
5. **Commit to master; never run `git push`.** Work directly on master — no feature branches. The dev session commits to master and stops. The maintainer reviews, then pushes to origin by hand or signs an accept that `agent-run.py push` verifies (ADR-0026), gated on their test-and-approve.
6. **Keep the gate green.** Every commit must leave make verify green, and the sample package must keep working.
7. **When in doubt, re-read this file.** It is the source of truth for the paradigm and its constraints. docs/ROADMAP.md is the authoritative build plan. [docs/PROBLEMS-TO-TACKLE.md](docs/PROBLEMS-TO-TACKLE.md) is the failure-mode checklist.

## What PRISM is (and isn't)

PRISM is **a tooling-and-workflow layer, not an application**. The base repo ships a minimal sample package and the PRISM machinery around it; a downstream project copies the repo, replaces the sample package with its own code, and inherits the workflow:

- **Without PRISM:** the agent reads large amounts of README/prose before any task; architecture rules are advisory and must be remembered.
- **With PRISM:** the agent calls a code-graph tool for focused answers, reads only the governing ADRs, then reads the target file; architecture rules live in executable configs that fail the build when violated.

(ForgeKit measured an ~82% first-task token reduction from this shift — 29,901 → 5,256 tokens on one representative task. That figure is ForgeKit's, cited here as the rationale, not a measurement on this repo.)

## Block 1 scope (what's in / what's not)

**In Block 1:**

- A code-graph tool for navigation: `@colbymchenry/codegraph` behind `tools/prism/graph-query.py` (ADR-0015; gitnexus parses Python, but its license is not OSI open source) — Session 1.01
- ADR-as-data convention (MADR front-matter, governs:) — Session 1.03
- import-linter for module-boundary enforcement — Session 1.07
- A lean AGENTS.md for code-graph-driven navigation — Session 1.02
- The pre-commit hook + make verify chain (secrets, structure, markdown, readme-sections, cs, imports, types, test, audit, security-gate, e2e; the Makefile's `verify` target is the authority) — Sessions 1.05–1.14, 1.20, 1.25
- The ledger (which model/effort built what) — Session 1.04
- Shape rules for modules and test doubles in the semgrep stage; no PHPArkitect equivalent adopted (ADR-0019) — Session 1.23

**Deferred to later:**

- A real e2e gate (the base repo ships a no-op; a downstream with a UI wires it)
- Session-wide token and cost telemetry (first-turn token load is measured by `make context-stats`, ADR-0020)
- Richer ADR-querying tooling

Block 1's sessions, numbered from 1.00, built this scope; their decisions are the ADRs in docs/adr/.

## The build plan

Each ROADMAP Block 1 session is a separate commit (or small cluster); make verify stays green at every step. The phases:

1. **Scaffold** — repo skeleton (pyproject.toml, .gitignore, Makefile, the sample package, skeleton docs). [1.00]
2. **Governance docs** — README.md, AGENTS.md, PRISM.md; ADR system; ledger. [1.02–1.04]
3. **Gate runner** — make verify chain + pre-commit hook + CI. [1.05]
4. **Gates** — one per session: ruff, import-linter, mypy, pytest, gitleaks, pip-audit, bandit+semgrep, readme-sections, e2e. [1.06–1.14]
5. **Code-graph tool** — select, install on the dev host, wire context/impact/query + refresh; backfill ORCHESTRATOR.md and AGENTS.md. [1.01]
6. **Deploy hook + side-effect ritual** — base-repo stubs. [1.15]

The bracketed numbers are the Block 1 sessions that built each phase. This list is the shape, not the status: docs/ROADMAP.md tracks the work still to do.

## Architecture overview

PRISM is a code-graph tool plus a set of commit-time gates, usable by any agent with a shell (the graph runs through `tools/prism/graph-query.py`):

```text
┌─────────────────────────────────────────────────┐
│ Claude Code / Codex / OpenCode / any agent CLI  │
└────────────────┬────────────────────────────────┘
                 │ shell
         ┌───────┴────────┐
    ┌────▼─────┐   ┌───────▼──────┐
    │ code-    │   │ Filesystem   │   (read ADRs as data via
    │ graph    │   │ (or built-in)│    MADR front-matter)
    │ wrapper  │   └──────────────┘
    └──────────┘

Verification gates (NOT MCP — pre-commit / CI, chained by `make verify`, in order):
┌──────────────┐ ┌──────────────┐ ┌──────────────┐ ┌──────────────┐
│ 1 secrets    │ │ 2 structure  │ │ 3 markdown   │ │ 4 readme-    │
│ (gitleaks)   │ │ (check-      │ │ (markdown-   │ │ sections     │
│              │ │ structure)   │ │ lint-cli2)   │ │ (docs, ADRs) │
└──────────────┘ └──────────────┘ └──────────────┘ └──────────────┘
┌──────────────┐ ┌──────────────┐ ┌──────────────┐ ┌──────────────┐
│ 5 cs         │ │ 6 imports    │ │ 7 types      │ │ 8 test       │
│ (ruff:       │ │ (import-     │ │ (mypy)       │ │ (pytest +    │
│ format+lint) │ │ linter)      │ │              │ │ coverage)    │
└──────────────┘ └──────────────┘ └──────────────┘ └──────────────┘
┌──────────────┐ ┌──────────────┐ ┌──────────────┐
│ 9 audit      │ │ 10 security- │ │ 11 e2e       │
│ (pip-audit:  │ │ gate (bandit │ │ (playwright; │
│ dep CVEs)    │ │ + semgrep)   │ │ UI projects) │
└──────────────┘ └──────────────┘ └──────────────┘
```

**Multi-vendor by design.** The graph is a CLI, so the same command works from Claude Code, Codex, OpenCode, any other agent with a shell, or an SSH session.

## Eventual workflow

You SSH into the dev host and type the task into the agent: "Add function X to module Y."

1. **Boot.** The agent loads its config; nothing is spawned until a code-graph query.
2. **Orient.** Lean AGENTS.md: use the code-graph tool (or ripgrep for what it does not index); consult ADRs whose governs: mentions your module.
3. **Locate.** `.venv/bin/python -I -B tools/prism/graph-query.py context <Symbol> --repo <repo>` → definition, source, callers.
4. **Check governance.** Read docs/adr/ for ADRs with governs: <module> and status: accepted.
5. **Read target.** Read the target source file(s).
6. **Write.** Make the change.
7. **Local gates** on git commit: make verify (secrets, structure, markdown, readme-sections, cs, imports, types, test, audit, security-gate, e2e).
8. **Commit.** Green → commit to master (no push — the maintainer reviews, then pushes by hand or through a signed accept). Red → the agent iterates with gate output as context.

## Repo layout

```text
<repo>/
├── PRISM.md              ← this file: the paradigm and the plan
├── README.md             ← entry doc: prerequisites, quick start, where to read more
├── INSTALL.md            ← the first run of a new copy, which an agent follows
├── AGENTS.md             ← agent orientation (navigation, gate, rituals)
├── ORCHESTRATOR.md       ← the interactive multi-planner loop, driven through tools/prism/agent-run.py
├── pyproject.toml        ← project + build config (gate config lives in tools/prism/)
├── Makefile              ← the `make verify` gate runner
├── LICENSE               ← the license; rule 8 checks it (ADR-0018)
├── .gitignore
├── docs/
│   ├── ROADMAP.md        ← authoritative build plan (human-approved edits)
│   ├── DOWNSTREAM.md     ← checklist for renaming a copy or moving to a new machine
│   ├── SETUP.md          ← dev-host bootstrap: every tool, pinned and verified
│   ├── GATES.md          ← on-demand: what each `make verify` stage checks
│   ├── AGENT-REFERENCE.md ← on-demand: pre-approved operations, economics, starter prompt
│   ├── PROBLEMS-TO-TACKLE.md ← on-demand: failure-mode checklist and future-work list
│   ├── llm-dev-workflow.png   ← PRISM dev-loop diagram (PHP reference)
│   └── adr/              ← ADRs + MADR front-matter
├── src/
│   ├── MODULES-README.md ← module conventions (layout, tests, boundaries, ADRs)
│   └── <module>/         ← sample package (downstream replaces it)
│       ├── README.md
│       ├── __init__.py
│       └── __main__.py
├── tools/prism/          ← gate configs (ruff, mypy, import-linter, bandit, …) and project.toml
├── ledger/               ← session ledger
├── .githooks/
│   ├── README.md         ← what the hook runs and why
│   └── pre-commit        ← runs `make verify`
├── .github/
│   └── workflows/
│       └── verify.yml    ← CI: the same `make verify` chain
└── tests/                ← pytest suite
```

**Data storage model:** the repo is the source of truth. Source data (code, ADRs, configs) is committed. Derived data (the code-graph index, tool caches) is gitignored and regenerated locally. Delete derived data any time; it rebuilds from source.

## Where the dev environment runs

PRISM uses a **server-centric dev model**. The repo lives on one Linux machine with Python installed — `dev_host` in tools/prism/project.toml. Everything happens on that host:

- Files are edited there.
- The agent runs there, over an SSH terminal.
- The code-graph tool runs there, invoked locally.
- The pre-commit gate runs there.
- Commits happen there; the maintainer pushes to GitHub from there after review, by hand or through a signed accept (ADR-0026).

Any terminal that reaches that host will do, and `ORCHESTRATOR.md` runs in this same checkout, from whichever agent CLI you start there. The same setup works on any Linux host with Python.

## First-time setup

The full server-side bootstrap (system packages, per-user installs, GitHub deploy key, agent auth) is docs/SETUP.md. `make doctor` reports what a host still lacks and the command that fixes it. The dev host is `<dev_host>`, with the repo at `<dev_checkout>`.

The daily entry point, with whichever agent CLI you installed (docs/SETUP.md "The agent"):

```sh
ssh <dev_host>
cd <dev_checkout>
claude   # or codex, or opencode
```

### Verification

Confirm the code-graph tool in a fresh session by asking the agent a "what calls X" question about the sample package, answered via `tools/prism/graph-query.py` alone — no greps, no file reads beyond the response.

## Adoption stack (all OSS, no paid deps)

| Tool | Role |
|---|---|
| `@colbymchenry/codegraph` (MIT), behind `tools/prism/graph-query.py` | code-graph navigation |
| import-linter | module-boundary enforcement |
| ruff | format + lint |
| mypy | static type checking |
| pytest (+ coverage) | tests + coverage floor |
| gitleaks | secret scanning |
| pip-audit | dependency CVE scan |
| bandit | Python security lint |
| semgrep | pattern-based security scan and shape rules |
| markdownlint-cli2 | Markdown lint (the `markdown` stage) |
| Node.js (22 or newer) + npm | runtime for markdownlint-cli2; npm also installs the code-graph tool, which bundles its own Node |
| MADR | ADR front-matter convention |

License and pinned version for each are confirmed in that tool's gate session, per Standing instruction 1 (research before adopting). Node has a floor instead of a pin (`DOCTOR_NODE_MIN` in the Makefile). All must be OSS with no paid dependency.

## How to resume work on this repo

1. Read this file (PRISM.md) to remember the paradigm and the plan.
2. Read docs/ROADMAP.md and pick the next pending session.
3. Before touching anything new: research current best practices. Confirm no paid deps. Confirm no novel solutions without approval.
4. Make a commit per session (or small cluster). Keep make verify green.
5. Work on master; never run `git push`. The maintainer reviews, then pushes to origin by hand or through a signed accept, after the gate is green.
