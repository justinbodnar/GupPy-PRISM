# AGENTS.md

Orientation for AI assistants (Claude Code, Codex, OpenCode or any agent with a shell) and human contributors editing this repository. Its names and hosts live in `tools/prism/project.toml`; a downstream copy or a new dev machine follows `docs/DOWNSTREAM.md`. `docs/SETUP.md` bootstraps a dev host, and `make doctor` reports what one still lacks.

**Goal:** make changes to a narrow part of the system without breaking unrelated parts. When in doubt about scope, stop and ask.

This file is auto-loaded, so it holds rules and pointers within a byte budget (ADR-0021). Reference material is in `docs/GATES.md` and `docs/AGENT-REFERENCE.md`: read a section when you need it. Name them as plain paths; an import would load them on every turn.

## How to navigate the codebase

This repo is built for code-intelligence-driven navigation instead of doc-grep. Before reading source files or per-module READMEs:

1. **Find code, callers, and impact:** call the code-graph tool from the repo root: `.venv/bin/python -I -B tools/prism/graph-query.py <verb> <arg> --repo GupPy-PRISM` (ADR-0015; each clone installs it once with `make graph-install`). Before editing a symbol, run `impact` on it and report its blast radius. The verbs:
   - `context <Symbol> [--file F]` — the definition, its source, and its callers and callees
   - `impact <Symbol> [--file F] [--depth N]` — blast radius of a change
   - `query <concept> [--limit N]` — symbols matching a phrase

   Only exit 0 is an answer, and its first line names HEAD, the commit the index was built at, and the worktree state. Exit 1 means the tool is missing or wrong (`make graph-install`), 2 a bad flag, 3 a missing, stale, foreign or rebuilding index (`make graph-refresh`), 4 no match. A name shared by several definitions returns them all, so narrow it with `--file`. The graph covers Python and YAML, not Bash, the Makefile, TOML or Markdown, and it does not report a decorator use as a caller. For those, and whenever a call does not exit 0, do the locate phase in a read-only sub-agent ("Context discipline" rule 1; it may `ripgrep`), not the main session, and read only the files named in the task; do not read the whole tree. Never run the bare `codegraph` binary: its telemetry is on by default, its `install` command rewrites agent configs and this file, and its `upgrade` command replaces the pinned version.
2. **Find applicable ADRs:** read `docs/adr/*.md` files whose YAML front-matter `governs:` field includes the module you are editing (or `[all]` for foundational rules). Only act on ADRs with `status: accepted` or `status: superseded` (the latter for context; apply the superseding ADR's rules instead). See `docs/adr/template.md` for the front-matter schema.
3. **Read only the target source file(s).** Do not read other modules' READMEs unless an ADR or the code-graph tool points you there.

The conventions every module follows (layout, tests, boundaries, data ownership, plan requirements, ADR workflow) live in [`src/MODULES-README.md`](src/MODULES-README.md).

Module-boundary rules are encoded in `tools/prism/importlinter.ini` and enforced at commit time by the `imports` stage of `make verify`. Shape rules are semgrep rules in the `security-gate` stage (ADR-0019).

## Context discipline (mandatory)

The pre-commit gate catches incorrect code post-hoc. These rules keep per-task context small enough that the gate rarely fires and the agent stays coherent across long sessions.

1. **Use a read-only sub-agent for the locate phase.** Any "where is X / what calls X / what depends on Y / which files implement Z" question goes to a read-only sub-agent (Claude Code, measured in ADR-0021: Agent tool with `subagent_type: Explore`; other agents: `docs/SETUP.md` "The agent"). Its context is throwaway; you receive only a focused summary. An agent with no such sub-agent uses the code-graph tool and reads only the files the task names. Do not grep, read, or list directories in the main session for navigation purposes.
2. **Single-turn locate rule.** All navigation queries, ADR front-matter parsing, and source-file inventory happen in your first response turn. After that, the only file reads allowed are the specific target source file(s) you will edit.
3. **File-read budget.** In the main session, read no more than 3 source files (excluding the target file being edited). For anything beyond that, use that sub-agent or the code-graph tool.
4. **One feature = one session.** After a commit lands, exit and start a new session for the next feature. Do not pile multiple features into one conversation. An autonomous ROADMAP run is the one exception to this rule and rule 5: it runs its items in one session (ORCHESTRATOR.md, ADR-0055).
5. **Reset the conversation between sub-tasks.** If you must keep a session open across small sub-tasks within a single feature, start a new conversation after each commit to drop conversation history (`/clear` per Claude Code's and Codex's docs, `/new` per OpenCode's). The system prompt, tools, and servers stay loaded; only the conversation drops.
6. **Never bypass the pre-commit gate.** Do not use `git commit --no-verify`. If a gate fails, read the diagnostic, fix the cause, re-stage, and re-commit. If you cannot determine the fix after two attempts, stop and ask the developer — do not delete failing tests, do not loosen an import-linter contract, do not disable a gate, do not add entries to any gate baseline (mypy, gitleaks), and do not lower the coverage floor.
7. **Work directly on master.** Commit to master — no feature branches. Never run `git push`. The maintainer reviews, then pushes by hand or signs an accept that `agent-run.py push` verifies (`docs/AGENT-REFERENCE.md` § "Agent runner").

Rule 6 is the reward-hacking defense — the gate is non-negotiable. Why the rules matter: `docs/AGENT-REFERENCE.md` § "Session economics".

## Before committing

Run the local gate:

```sh
make verify
```

It runs 11 stages in this order: `secrets` (gitleaks), `structure` (layout, names, this file's budget), `markdown` (markdownlint-cli2), `readme-sections` (module READMEs, ADR index), `cs` (ruff), `imports` (import-linter), `types` (mypy), `test` (pytest, coverage floor), `audit` (pip-audit), `security-gate` (bandit, semgrep), `e2e` (playwright; no UI here, so no spec runs). `docs/GATES.md` § "Gate catalogue" says what each stage checks, what fails it and which self-test proves it: read it when a stage fails or before you change a gate. Before handing work over for a push, run `make secrets-history`.

Run `make verify`, `make secrets-history` and `make deploy` exactly as written: nothing in `MAKEFLAGS`, `GNUMAKEFLAGS` or `MAKEFILES`, no flags, no `VAR=value`, and no `GNUmakefile` or `makefile` beside the `Makefile`. Each was measured to let a failing chain exit 0 (ADR-0012); `docs/GATES.md` § "Running the gate as written" has the detail.

If a gate fails, fix the root cause. Do not use `git commit --no-verify`.

The self-tests are on demand. A change under `.githooks/`, the `Makefile`, `pyproject.toml`, `uv.lock` or `.gitignore` needs all of them; any other change, `tools/prism/` included, needs what `agent-run.py self-tests` names: `docs/GATES.md` § "Self-test selection".

## Pre-merge verification (mandatory)

The pre-commit gate catches type errors, broken tests, and module-boundary violations. It does not catch semantic bugs: the right shape with wrong contents, fields that look correct in unit tests but fail under real persistence, or symbol replacements that missed some call sites. Run all three rituals below before declaring a feature done:

1. **Full-repo grep.** If you replaced a symbol, string, or template variable anywhere, search the entire `src/` and `tests/` tree for any remaining references — not only the modules you enumerated in your plan. Example: after replacing `old_name` with `new_name`, `rg -n 'old_name' src/ tests/` must return zero hits.
2. **Side-effect inspection (ORCHESTRATOR.md t.2).** For any feature with a write path (DB rows, emitted events, files written, messages sent), exercise the save twice with different inputs and inspect the resulting state directly against the real store, not a mock — mocked unit tests can silently report "no change" where a real session mutates in place. A downstream names its stores here, with the command that reads each. Every run must show:
   - **The store:** the same engine and schema production uses, on a non-production instance unless an ADR says otherwise.
   - **Two saves:** through the feature's real write path, with different inputs. No test double and no direct write.
   - **A direct read after each save:** a command that bypasses the code under test (a SQL client, the file itself, the broker's own reader).
   - **The comparison:** each result matches the ADR contract, the second reflects the second input, and the first is what the contract says it should be by then (a before and after value can alias).
   - **The evidence:** report "completed — <the commands and their output>", with credentials and personal data removed.

   Report "N/A because <one sentence>" for a feature with no such side effect. The base repo reports: "N/A because the base repo writes to no store: the sample package only returns a string and `make deploy` deploys nothing."
3. **Browser smoke-test.** For UI-touching features, open the actual page in a real browser and click through the golden path plus one error path. Type checks and unit tests verify code correctness, not feature correctness. N/A for the base repo (no UI); say so explicitly.

A ritual failure is a real bug. Fix it in a follow-up commit; do not absorb it into the original feature claiming done.

(ORCHESTRATOR.md step t requires two of these reported by name: `make verify` green and the side-effect inspection. The full-repo grep and browser smoke-test are your own checks, not reported rituals.)

## After the commit: `make deploy`

ORCHESTRATOR.md step n has the runner run `make deploy` after every commit, exactly as written; outside the runner you run it. `tools/prism/deploy.toml` decides what it does (ADR-0014); the base repo says `target = false`, so it deploys nothing and says so. Only a `deploy: OK` line proves it ran. Never edit the declaration to get past a failure, and credentials never go in the repo, the declaration or an argv. The rest: `docs/GATES.md` § "Deploy declaration".

## Refreshing the code-graph index

After editing Python or YAML source, and after each commit that changes it, run this from the repo root:

```sh
make graph-refresh
```

It syncs the gitignored `.codegraph/`, or builds it when it is missing or unusable; `rm -rf .codegraph && make graph-refresh` forces a full rebuild. A doc-only commit does not make the index stale, so it needs no refresh. No verify stage checks the index: a stale one cannot answer, because every query checks first (ADR-0015).

History and the self-test: `docs/AGENT-REFERENCE.md` § "Code-graph refresh notes".

## Session economics

Effort level and cost patterns: `docs/AGENT-REFERENCE.md` § "Session economics". **Watch the orient-phase floor.** `make context-stats TREND=1` reports first-turn token load across sessions, per agent (ADR-0020). If the floor creeps up, investigate before adding more rules to `AGENTS.md`.

## Tool-permission preamble

Pre-approved as low-risk, without interrupting the human: `ripgrep`, `grep`, `find` and `ls` against the working tree; reads under `docs/adr/*`, `src/<single-module>/*`, `tests/*` and `tools/prism/*`; the code-graph wrapper; the gate targets; `make dev` and `make doctor`; and the self-tests, such as `tools/prism/context-stats-gate-test.sh` and `tools/prism/doctor-gate-test.sh`. `docs/AGENT-REFERENCE.md` § "Pre-approved operations" is the full list: read it before you run a gate's own tool directly or `make deploy`, because each is pre-approved only under the conditions it names.

These require explicit human approval per request:

- Destructive git operations (`reset --hard`, `push --force`, branch deletion).
- Adding a top-level dependency (runtime or dev).
- Anything that writes outside the working tree.
- Downloading a browser build (`playwright install`): an unhashed download from Playwright's CDN, needed only to activate the e2e stage or to run its self-test (ADR-0013).
- Running `make deploy` in a project whose `tools/prism/deploy.toml` says `target = true`, outside ORCHESTRATOR.md step n.
- Anything matching the "When to stop and ask the developer" section below.

Agent runner and `make agents-check`: `docs/AGENT-REFERENCE.md` § "Agent runner".

## Module index

One-line orientation only. Use the code-graph tool or read the module's README for detail.

- `guppy` — sample package that proves the gates; downstream projects replace or extend it and list their own modules here.

## Module README discipline

Each `src/<module>/README.md` is intentionally minimal; its required title and the conventions it sits within are in [`src/MODULES-README.md`](src/MODULES-README.md). The `readme-sections` stage fails the commit if one has the H2 `Allowed Module Interface`, `Allowed Dependencies`, `Known Callers` or `Subscribed Events`; `docs/AGENT-REFERENCE.md` § "Module README discipline" says where each belongs instead. Load-bearing semantic invariants the tooling cannot derive (write-only, append-only, never-throws, no-PII, idempotency, ordering) belong in the module README's **Hard Rules** section, not in a re-added contract table.

## Operational runbooks

Operator-installed, inert by default — the base repo ships no operational tooling. A downstream project adds its own runbooks here (backups, alerting, health checks), documented and tested but switched on only after an operator installs them on a host, so a fresh copy inherits every capability switched off. Edits under an ops tooling directory need the same approval as `tools/prism/`.

## When to stop and ask the developer

Before any of the following, stop, prepare a concise plan, and wait for developer approval:

1. **Cross-module work** — touching more than one module in one change.
2. **Editing project-level docs or root scaffolding** — `README.md`, `AGENTS.md`, `PRISM.md`, `ORCHESTRATOR.md`, `src/MODULES-README.md`, `docs/ROADMAP.md`, `pyproject.toml`, `Makefile`, `.gitignore`, `LICENSE`, and anything under `.githooks/`, `.github/`, or `ledger/`.
3. **Adding a top-level dependency** (runtime or dev).
4. **Adding, removing, or modifying an import-linter / mypy / gate rule**, or changing anything under `tools/prism/`.
5. **Creating, renaming, removing, or deprecating a module.**
6. **When the right module for a request is unclear**, or no documented module fits.
7. **When ADRs, README content, or tool configs appear stale or inconsistent with code.**

Architecture decisions (overrides of defaults, deviations from framework or industry norms) are recorded as ADRs in `docs/adr/`. When proposing a new ADR, follow this checklist:

1. read `docs/adr/README.md` to identify the next free number (sequential, never reused);
2. read `docs/adr/template.md` for the format (front-matter + standard sections);
3. new ADRs start `status: proposed`; only the human accepts one, by hand or through a signed accept (ADR-0030).

## Starter prompt template

For the human starting a session: `docs/AGENT-REFERENCE.md` § "Starter prompt template".
