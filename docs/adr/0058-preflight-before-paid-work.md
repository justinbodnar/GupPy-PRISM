---
id: "0058"
title: "Preflight before paid work"
status: proposed
notes: "Amends ADR-0026 (start no longer plans on a host where implement must refuse, without --plan-only), ADR-0033 (a self-test's requirement may be checked only when a change selects it), ADR-0017 (doctor refuses root) and ADR-0034 (the plain-clone and local-only install). Everything else they decide stands."
date: 2026-12-18
deciders: [Justin Bodnar]
governs: [all]
---

# ADR-0058: Preflight before paid work

- **Status:** Proposed
- **Date:** 2026-12-18
- **Deciders:** Justin Bodnar

## Context

The maintainers ran the published install in a fresh Docker container, from a plain clone, and found these gaps:

- **The install assumed a template copy.** `README.md` and `INSTALL.md` started from **Use this template**, listed no prerequisites, and gave no commands for a plain `git clone`, `cd` and agent start.
- **Tools failed late.** `INSTALL.md` ran `make doctor` at step 6, after `uv lock` and `make dev` had already needed uv, and step 4 ran `uv` by name, though `docs/SETUP.md` said `PATH` needed no edit.
- **Root and the regular user were mixed up.** A container starts as root, often with no `sudo`. Nothing said which steps are root's, and nothing refused a root session, which installs every per-user tool under `/root`.
- **No container settings were written down.** Docker Desktop required `--security-opt seccomp=unconfined`. Writable overlays worked with a disk-backed named volume mounted at `/tmp`, and a 2 GB tmpfs there filled up and caused cascading failures.
- **The sandbox was checked after the paid planners.** `start` ran planners at the `read-only` level (ADR-0026), where `implement` must refuse. It also never checked a self-test's `requires`, which approve and implement refuse without. So a host that could never implement paid for its plans first. `make agents-check` called `read-only` a warning.
- **A project with no UI needed a browser.** The e2e self-test's `requires = "~/pw-e2e"` blocked every approve and implement, though that self-test runs only when a change selects it (ADR-0027). Nothing proved that an installed build could launch: a container missing the browser's system libraries failed only in a spec.
- **A remote on GitHub was the only guided path.** `make init` already took a local path, but nothing offered it as a choice. Nothing said how a project with no approval key finishes a cycle either.
- **Other gaps:** nothing said to accept the module's ADR before the first feature, or what the guard and the per-run caps spend before paid work starts. `README.md` held reference material that other files own.

## Decision

1. **`start` refuses a host where `implement` must refuse, before any planner runs.** After it checks the binding and the level, `start` refuses at the `read-only` level and when a self-test requirement checked upfront is missing. It names the cause, `make agents-check` and `--plan-only`. Nothing is used, so the same session starts once the host is fixed. `start SESSION --plan-only` plans anyway, on purpose: it records a `plan_only` event and prints that implement will refuse. `detect-only` stays `prepare_session`'s, with its waiver (ADR-0026). Hooks and git identity stay approve's checks: neither costs a planner run.
2. **`make agents-check` reports what `start` will refuse.** `read-only` is a `FAIL`, naming `--plan-only`. Each self-test `requires` gets its own line: present is said, a missing one checked upfront is a `FAIL`, and a missing one checked only when selected is a `WARN`.
3. **A self-test's requirement may be checked only when a change selects it.** A `[[self_tests]]` entry may set `requires_upfront = false`, and only beside a `requires`. Then `start`, approve and implement do not check it. When a change selects that self-test and the requirement is missing, the self-test is recorded `not_run` with the reason. That blocks the accept and the judge (ADR-0033), and nothing goes back to the developer, because the developer cannot fix a host. `requires_upfront` is a fixed field: a commit cannot change it (ADR-0033). The e2e entry sets it, so a project with no UI needs no browser until a change selects the e2e self-test.
4. **`e2e-check.py launch PLAYWRIGHT BROWSERS` proves a build starts.** It finds the pinned build as the stage does. It launches it once, headless and offline, through the venv's Playwright, and has it render a page set from a string. It writes only its own temp dir: host validation is skipped, as in the stage's spec run, so nothing is written under BROWSERS. A failure names `playwright install-deps --dry-run`, which lists the system packages, for a root shell to install. `docs/SETUP.md` runs it after every browser install.
5. **`make doctor` refuses root.** Its first item fails when the effective uid is 0, and says only `docs/SETUP.md` Step 1 is root's.
6. **`make init` takes `remote = "local"`.** The remote is then `~/git/<repo>.git` under the HOME init is given, an absolute path that rule 8c names as `repo`. `visibility`, `fetch_key` and `push_key` may be left out, as `"private"`, `false` and `false`; a value given for them is still checked as before. Init still writes nothing outside the checkout. The human creates the bare repository in `INSTALL.md` step 7, before the first push.
7. **The install follows the trial's order.** `README.md` lists the prerequisites, says who runs what, and gives the clone, `cd`, agent start and "read INSTALL.md" commands, with the template button as the hosted option. `INSTALL.md` step 0 checks the host before any question: `id -u`, `make doctor`, the per-user tools with the human's yes, `uv` on `PATH`, `make dev` and `make agents-check`, whose level must be `overlay`. Step 8 covers accepting the module's ADR by hand, the four spending bounds, when a project needs the browser build, and finishing a cycle with no approval key. `docs/SETUP.md` gains the trial's `docker run` settings, recorded as tested with the previous release, the container's root steps, a `PATH` block and the launch check. `README.md` keeps only what a newcomer needs, with a table of where the rest lives, and the starter `docs/ROADMAP.md` keeps only its rule and format.

## Consequences

- A host that cannot implement spends nothing on plans unless the human asks for plans alone. The self-test's read-only cases now start with `--plan-only`, as a human would.
- A change that selects the e2e self-test on a host with no browser build is not accepted until the build is installed and the self-test runs. The cost moves from every cycle on such a host to only those cycles. The gate does not weaken: `not_run` is never green.
- A new `requires_upfront = false` entry is a table edit, approval-gated as any other (`AGENTS.md`).
- `make doctor` cannot run as root. Each root step is the human's own, in a root shell, and none runs doctor.
- A local-only project has no CI and no `ci` result: `agent-run ci` exits 6. Its history lives in one folder on one host. Backing that folder up is the human's choice.
- The container settings in `docs/SETUP.md` were tested with the previous release only, and this release's container run verifies them again. Until then they are a starting point, and `make agents-check` tells a container's owner where it stands. `seccomp=unconfined` turns off Docker's system-call filter for that container, so the container is less isolated from the machine that runs it.
- Reconsider decision 1 if a host is ever meant to plan only, and decision 3 if a requirement checked only when selected ever gates more than one optional self-test.

## Alternatives considered

- **Check the host in ORCHESTRATOR.md, by running `make agents-check` before `start`.** Rejected: a check in prose is skipped by an agent that misreads it, and `start` is where the money is spent.
- **Refuse at `draft`.** Rejected: drafting is free, and its binding already records the level that `start` compares.
- **Skip the e2e self-test when `ui = false`.** Rejected: that weakens a gate on the gate machinery itself. Recording it `not_run` keeps the accept blocked.
- **Have `make init` create the local remote.** Rejected: init writes nothing outside the checkout, and a write outside it is the human's, per request (`AGENTS.md`).
- **Check `PATH` in `make doctor`.** Rejected: the stages find the tools without it. Only a by-hand `uv` and an agent's own session need it, so `INSTALL.md` checks `uv` by name in the session that needs it.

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

- ADR-0017 (the doctor check), ADR-0026 (the implementation phase and its levels), ADR-0027 (self-test selection), ADR-0033 (self-tests a commit adds), ADR-0034 (onboarding), ADR-0056 (the guard).
- `INSTALL.md`, `README.md`, `docs/SETUP.md`.
- Playwright, "Browsers: install system dependencies" (`playwright install-deps`).
