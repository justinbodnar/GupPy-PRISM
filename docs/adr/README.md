# Architecture Decision Records (ADRs)

This directory holds Architecture Decision Records — short documents that capture a single architectural decision, the context around it, and its consequences.

This repository uses ADRs to record decisions that override a module's default behavior, deviate from a library or language default, or otherwise establish a binding precedent the rest of the codebase must respect.

## When to write an ADR

Write an ADR when:

- A module's default behavior is being changed and the change has cross-module implications.
- The design intentionally deviates from a library or industry default in a way an outsider would notice (layout, dependency, or security tradeoffs).
- A non-obvious tradeoff is being locked in (e.g., events vs. direct calls, sync vs. async).

You do NOT need an ADR for routine module work that stays within the module's documented contract.

## Format

Each ADR is a single Markdown file in this directory, named:

```text
NNNN-kebab-case-title.md
```

Where `NNNN` is a four-digit sequential number, never reused, starting from `0001`.

A copy of this template names its own ADRs `<ns>-NNNN-kebab-case-title.md`, where `<ns>` is `adr_namespace` in `tools/prism/project.toml`: a lowercase letter, then 1 to 15 lowercase letters or digits (ADR-0046). Its id is `<ns>-NNNN`, its heading `# ADR-<ns>-NNNN: Title`, and it is cited as `ADR-<ns>-NNNN`. The template's bare numbers can never reach that run.

The format follows the MADR convention (Markdown ADR with YAML front-matter; see `template.md` in this directory). Each ADR has:

- **Title** — short noun phrase
- **Status** — one of: `Proposed`, `Accepted`, `Deprecated`, `Superseded by ADR-NNNN`
- **Context** — what situation forces a decision
- **Decision** — the choice being made
- **Consequences** — what this makes easier, harder, or impossible

Use the template (`docs/adr/template.md`) when starting a new ADR.

## Numbering

- ADR numbers are assigned in commit order, sequentially, within each namespace: the template's bare `NNNN`, and a copy's own `<ns>-NNNN`, each from `0001`. A copy's new ADR takes the next free number in its namespace.
- Numbers are never reused, even if an ADR is later deprecated or superseded.
- Superseding ADRs reference the older ADR in their Status line and update the older ADR's Status to `Superseded by ADR-NNNN` (or `ADR-<ns>-NNNN`).
- A copy made before ADR-0046 moves its own ADRs into its namespace once, by `tools/prism/init-repo.py migrate-adrs`, in a commit of its own or in the merge that brings it the template's gate (`docs/DOWNSTREAM.md`, ADR-0047). That declared migration is the one rename the history rules accept.

## Approval

Creating an ADR is a project-level documentation edit. Per AGENTS.md "When to stop and ask the developer", the agent must propose the ADR (title, decision, status) and wait for developer approval before creating the file. New ADRs start with `status: proposed`, and the readme-sections stage refuses a new ADR with any other status; only the human switches a status to `accepted`, in a later commit, by hand or through a signed accept's bookkeeping commit (ADR-0030).

A status only moves forward: Proposed, Accepted, Deprecated, Superseded (it may stay the same). While an ADR is proposed, its text may change. Once it is not, it is frozen. Only these may change: its status (the front-matter `status:`, the body Status line and its Index row), its `superseded_by:` and `notes:` front-matter keys, and one `## Corrections` section appended at the end. Each append to that section opens with a dated entry, `**YYYY-MM-DD`, as ADR-0016's does, and no other H1 or H2 follows it. An ADR file is never deleted or renamed, except by a copy's one declared migration (ADR-0046). To change a decision, write a new ADR that supersedes the old one. The readme-sections stage checks these rules against `HEAD`, and CI checks them for every pushed commit (`docs/GATES.md`, rules H1-H6: H1 no ADR deleted or renamed, but for that migration; H2 a status only moves forward; H3 a new ADR is proposed, and in a copy's namespace where the copy has one; H4 a frozen ADR changes only as above; H5 an appended correction opens with a dated entry; H6 the ledger is append-only).

## Index

| Number | Title | Status |
|---|---|---|
| [0001](0001-guppy-sample-package.md) | guppy sample package | Accepted |
| [0002](0002-module-conventions.md) | Module conventions | Accepted |
| [0003](0003-structure-and-markdown-gates.md) | Structure and Markdown gates | Accepted |
| [0004](0004-ruff-code-style-gate-and-uv-dev-tools.md) | Ruff code-style gate and uv dev-tool install model | Accepted |
| [0005](0005-import-linter-module-boundary-gate.md) | Import-linter module-boundary gate | Accepted |
| [0006](0006-readme-sections-doc-structure-gate.md) | Readme-sections doc-structure gate | Accepted |
| [0007](0007-mypy-type-check-gate.md) | Mypy type-check gate | Accepted |
| [0008](0008-pytest-test-gate-and-coverage-floor-ratchet.md) | Pytest test gate and coverage-floor ratchet | Accepted |
| [0009](0009-gitleaks-secret-scanning-gate.md) | Gitleaks secret-scanning gate | Accepted |
| [0010](0010-pip-audit-dependency-audit-gate.md) | Pip-audit dependency-audit gate | Accepted |
| [0011](0011-bandit-semgrep-security-gate.md) | Bandit and semgrep security gate | Accepted |
| [0012](0012-gate-runner-hardening-against-make-environment.md) | Gate runner hardening against make's environment | Accepted |
| [0013](0013-browser-e2e-gate-and-no-ui-declaration.md) | Browser end-to-end gate and the no-UI declaration | Accepted |
| [0014](0014-deploy-hook-and-no-target-declaration.md) | Deploy hook and the no-target declaration | Accepted |
| [0015](0015-code-graph-tool-and-fail-closed-query-wrapper.md) | Code-graph tool and fail-closed query wrapper | Accepted |
| [0016](0016-project-identity-and-name-agreement.md) | Project identity and name agreement | Accepted |
| [0017](0017-dev-host-bootstrap-and-doctor-check.md) | Dev-host bootstrap and the doctor check | Accepted |
| [0018](0018-mit-license-and-identity-checks.md) | MIT license and license identity checks | Accepted |
| [0019](0019-shape-rules-in-the-security-gate.md) | Shape rules in the security gate | Accepted |
| [0020](0020-context-stats-and-per-agent-transcript-readers.md) | Context stats and per-agent transcript readers | Accepted |
| [0021](0021-auto-loaded-instruction-budget-and-reference-docs.md) | Auto-loaded instruction budget and on-demand reference docs | Accepted |
| [0022](0022-opencode-reader-and-self-hosted-models.md) | OpenCode reader and self-hosted models | Accepted |
| [0023](0023-orchestrator-cli-design.md) | Orchestrator CLI design | Accepted |
| [0024](0024-agent-runner.md) | Agent runner | Accepted |
| [0025](0025-planning-phase.md) | Planning phase | Accepted |
| [0026](0026-implementation-phase.md) | Implementation phase | Accepted |
| [0027](0027-orchestrator-loop-and-self-test-selection.md) | Orchestrator loop and self-test selection | Accepted |
| [0028](0028-loop-fixes-and-read-only-fetch.md) | Loop fixes and the read-only fetch key | Accepted |
| [0029](0029-hands-off-loop-part-1.md) | Hands-off loop, part 1 | Accepted |
| [0030](0030-hands-off-loop-part-2.md) | Hands-off loop, part 2 | Accepted |
| [0031](0031-ci-for-a-hand-closed-session.md) | CI for a hand-closed session | Accepted |
| [0032](0032-the-close-in-one-command.md) | The close in one command | Accepted |
| [0033](0033-self-tests-a-commit-adds.md) | Self-tests a commit adds | Accepted |
| [0034](0034-public-release-onboarding.md) | Public release onboarding | Accepted |
| [0035](0035-end-to-end-proof.md) | End-to-end proof on a throwaway copy | Accepted |
| [0036](0036-independent-code-review.md) | Independent code review | Accepted |
| [0037](0037-concurrent-sessions.md) | Concurrent sessions | Accepted |
| [0038](0038-login-wait.md) | A lapsed login waits instead of stopping | Accepted |
| [0039](0039-runner-eta.md) | The runner's ETA in status and wait | Accepted |
| [0040](0040-known-defect-fixes.md) | Known defect fixes | Accepted |
| [0041](0041-faster-cycles.md) | Faster cycles | Accepted |
| [0042](0042-release-proof.md) | Release proof on a template copy | Accepted |
| [0043](0043-release-proof-fixes.md) | Release proof fixes | Accepted |
| [0044](0044-faster-cycles-again.md) | Faster cycles again | Accepted |
| [0045](0045-refusal-replacement.md) | Refusal replacement | Accepted |
| [0046](0046-downstream-adr-namespace.md) | Downstream ADR namespace | Accepted |
| [0047](0047-take-template-updates-by-merge.md) | Take template updates by merge | Accepted |
| [0048](0048-self-tests-on-a-namespaced-multi-module-copy.md) | Self-tests on a namespaced multi-module copy | Accepted |
| [0049](0049-a-copys-own-name-in-the-init-round-trip.md) | A copy's own name in the init round trip | Accepted |
| [0050](0050-autonomy-window.md) | Autonomous approval | Accepted |
| [0051](0051-developer-attempt-cap.md) | The developer's attempt cap | Accepted |
| [0052](0052-review-convergence.md) | Review convergence | Accepted |
| [0053](0053-unanchored-majors.md) | Unanchored majors stay open | Accepted |
| [0054](0054-synthetic-answers.md) | Synthetic answers | Accepted |
| [0055](0055-autonomous-roadmap-runs.md) | Autonomous ROADMAP runs | Accepted |
| [0056](0056-hard-block-a-runaway-orchestrator.md) | Hard-block a runaway orchestrator | Accepted |
| [0057](0057-check-a-new-branch-from-its-root.md) | Check a new branch from its root | Accepted |
| [0058](0058-preflight-before-paid-work.md) | Preflight before paid work | Accepted |
| [0059](0059-simple-installation-and-optional-hosting.md) | Simple installation and optional hosting | Accepted |
| [0060](0060-antigravity-cli-as-the-google-agent.md) | Antigravity CLI as the Google agent | Accepted |
| [0061](0061-check-a-push-before-it-leaves-the-machine.md) | Check a push before it leaves the machine | Accepted |
| [0062](0062-autonomous-run-resilience-and-copy-self-tests.md) | Autonomous-run resilience and copy self-tests | Accepted |
| [0063](0063-shorter-self-test-wait.md) | Shorter self-test wait | Accepted |
| [0064](0064-remove-money-limits-and-stamp-roadmap-provenance.md) | Remove money limits and stamp ROADMAP provenance | Accepted |
| [0065](0065-covers-may-name-a-gate-file.md) | Covers may name a gate file | Accepted |
| [0066](0066-who-approved-is-asked-of-every-record.md) | Who approved is asked of every record | Accepted |
| [0067](0067-a-cycle-outlasts-a-limit-and-a-stub.md) | A cycle outlasts a limit and a stub | Accepted |
