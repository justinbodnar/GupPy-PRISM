---
id: "0059"
title: "Simple installation and optional hosting"
status: proposed
notes: "Amends ADR-0017 and ADR-0034's installation authority, ADR-0058's onboarding, and ADR-0026, ADR-0055 and ADR-0056's local workflow authority. Their other gate, approval, sandbox and spending rules remain in force."
date: 2026-12-19
deciders: [Justin Bodnar]
governs: [all]
---

# ADR-0059: Simple installation and optional hosting

- **Status:** Proposed
- **Date:** 2026-12-19
- **Deciders:** Justin Bodnar

## Context

The install trial exposed genuine prerequisite failures, but its Docker and remote-host
arrangements became public onboarding requirements. The maintainer requires a shorter flow
and optional hosting. Reverting the trial alone would leave required remotes and split setup.

## Decision

1. **Use the maintainer's install sequence.** Run the listed apt-get commands; clone the
   repository; open an installed Claude Code or Codex in the clone; say "Run INSTALL.md";
   answer its questions; exit; start a fresh agent; say "Read ORCHESTRATOR.md and do X".
   Actual platform and installed-agent prerequisites remain explicit. Docker, SSH dev
   hosts, container users and machine-management recipes are not product onboarding.
2. **INSTALL.md owns installation.** Move the checksum-verified `doctor-fix` blocks and
   applicable setup instructions into that file. Doctor and its tests read it directly.
   Remove the separate setup guide and migrate live references atomically. Preserve
   frozen historical ADRs as records; they do not direct the current install.
3. **Check prerequisites before paid work.** Check shared tools and PATH early, then the
   selected developer, reviewer and judge after configuring the human's choices. The
   judge defaults to the chosen developer backend, model and effort; an explicit judge
   choice can remain independent. Do not require the template's default agent when the
   human chose another. Missing user tools are
   installed with permission; PATH changes take effect in the current shell. Keep the
   sandbox preflight and selected-only browser requirement from ADR-0058.
4. **Hosting is optional.** Default to local-only; no hosted repository, origin, SSH key,
   signing key, CI token, manual bare repository or first push is required. Local Git
   remains required for commits, history and the runner's bindings. Hosted destinations
   and credentials are explicit choices, with their existing verification rules.
5. **Local authority is a managed checkpoint.** The runner uses an owned canonical Git
   checkpoint in this checkout's Git metadata and the reserved `prism-local` alias. It
   validates that state rather than accepting an arbitrary replacement remote. Seed it
   with `init-local` after setup commits. Keep the existing policy, upstream, ancestry,
   gate, review and receipt checks against that checkpoint; local mode is not a waiver.
6. **A human finishes the local cycle.** `finish-local SESSION` acknowledges a completed
   manual result or the final result of an explicitly requested autonomous run. It checks
   the bound report, gates, review, commit ancestry and bookkeeping before advancing the
   checkpoint. Repeating a completed finish is idempotent, not a second ledger append.
   Hosted signed acceptance and local unsigned acknowledgement remain distinct paths.
7. **Preserve autonomous limits.** Do not advance the local checkpoint between autonomous
   items: that could reset counters anchored to it. The human finishes the run afterward.
   A halt requires explicit human recovery; changing local mode does not reset its state.
8. **Keep the public entry short.** README presents the sequence above and a short account
   of the workflow. The roadmap and hosted features are optional. Explain plan approval,
   completion and spending limits within the guided installation rather than exposing
   internal Git administration as mandatory user steps.

## Consequences

- One installation procedure serves local and hosted projects, and beginners can reach
  the agent without navigating a separate host-setup manual.
- The local checkpoint is on the same machine and is not a backup. Its acknowledgement
  is not a cryptographic signature and does not claim the hosted signature guarantees.
- Local-only does not mean offline: hosted models and dependency auditing need network
  access. Optional hosted CI is absent from a local-only project.
- Local completion refuses in-cycle ADR acceptance before making changes. The human's
  architecture decisions use separate status-only commits; the initial module decision
  is accepted during setup before the checkpoint is seeded. Hosted signed acceptance
  keeps its existing ADR support.
- Host-wide halt and tamper recovery keeps the existing signed operator procedure.
  Keyless normal installation and completion do not waive those recovery checks.
- Reconsider if another platform is supported or local storage cannot preserve the
  runner's checked authority, counters and failure states.

## Alternatives considered

- Reset to the cleaned release: rejected because it still required a remote and the
  separate setup guide, and would discard useful prerequisite checks.
- Hide a user-managed bare repository behind "local": rejected as extra setup work.
- Skip upstream or approval checks locally: rejected; a checked checkpoint replaces the
  hosting dependency without removing the runner's binding checks.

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

- `INSTALL.md`, `README.md`, and the maintainer's explicit onboarding requirements.
- `tools/prism/doctor-check.py`, `tools/prism/init-repo.py`, `tools/prism/agent-run.py`.
- ADR-0017, ADR-0026, ADR-0034, ADR-0055, ADR-0056 and ADR-0058.
