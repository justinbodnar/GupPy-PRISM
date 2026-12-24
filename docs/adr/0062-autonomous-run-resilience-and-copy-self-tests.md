---
id: "0062"
title: "Autonomous-run resilience and copy self-tests"
status: proposed
notes: "Partially amends ADR-0026, ADR-0029, ADR-0037, ADR-0041, ADR-0048, and ADR-0049 for ROADMAP Session 1.01."
date: 2026-12-24
deciders: [Project maintainer]
governs: [all]
---

# ADR-0062: Autonomous-run resilience and copy self-tests

- **Status:** Proposed
- **Date:** 2026-12-24
- **Deciders:** Project maintainer

## Context

The first autonomous ROADMAP run in a downstream copy created by `make init` with its default answers uncovered nine defects across the runner and the self-test suite:

1. `structure-gate-test.sh` case `126` rejected `workflow_mode` in `tools/prism/project.toml`, and `127a`'s `real_copy()` unconditionally added an `origin` remote even in local-only copies (`workflow_mode = "local"`).
2. `agent-run-gate-test.sh` did not normalize `[judge]` in `fixture_table()` or `new_real_fixture()`, pinned `[judge]` unconditionally in `44o`, and required `effort in agent["efforts"]` in `developer_choice()` even for agents with `efforts = []`.
3. `SELF_TEST_SEED_SECONDS` in `tools/prism/agent-run.py` omitted `"push"`, failing `agent-run-gate-test.sh` case `65i`.
4. `parse_codex()` treated transient mid-turn `{"type":"error","message":"Reconnecting... n/m (...)"}` notices emitted by Codex 0.17x as terminal failures even when the turn recovered and ended in `turn.completed` with exit 0.
5. `guard-gate-test.sh` pinned exact ADR-0056 D6 cap numbers in `01a`/`01b` and inherited the repository's `tools/prism/guard.toml` in behavioral fixtures `02`–`13`, breaking copies that raised caps within `CEILINGS`.
6. `deploy-gate-test.sh` case `00f` required the base-repo `N/A` sentence in `AGENTS.md` ritual 2 even in copies that name real stores.
7. `init-gate-test.sh`'s `template_shape()` left `src/<M>/`, `tests/<M>/`, and `tools/prism/importlinter.ini` untouched during its `"own"` step, so copy self-names inside code or non-init files failed rule 9 on the round trip.
8. Self-test runs interrupted by timeout, signal (`SIGTERM`/`SIGINT`/`SIGHUP`), or `SIGKILL` could leave multi-GB scratch directories (`prism-self-test-*`, `ar-shard.*`, nested canary temp dirs, or mode-000 subtrees) behind under `${TMPDIR:-/tmp}`.
9. Host `git push`/`git fetch` updates to `.git/refs/remotes/**` or remote-tracking entries in `.git/packed-refs` stopped overlay runs mid-attempt, and once an uncommitted `implement` session stopped, its single-use receipt blocked retry while `draft-prompt2` refused to redraft it and its overlay edits were discarded.

## Decision

Fix all nine defects in the runner and self-tests so every check holds both in the template and in a copy created by `make init` with its default answers:

1. **Copy-safe self-tests (partially amending ADR-0048 and ADR-0049):**
   - `structure-gate-test.sh` `id_check()` allows optional `workflow_mode` (`"local"` or `"hosted"`), `real_copy()` skips adding `origin` when `workflow_mode == "local"`, and `rule10` guards missing `docs/ROADMAP.md`.
   - `agent-run-gate-test.sh` resets `[judge]` (and `[reviewer]`) alongside `[developer]` in `fixture_table()` and `new_real_fixture()`, handles empty `agent["efforts"]` in `developer_choice()` and `judge_choice()`, and branches `44o` on template vs copy.
   - `SELF_TEST_SEED_SECONDS` seeds `"push"` from a host measurement.
   - `guard-gate-test.sh` checks that the real `guard.toml` parses, comes from verified upstream, meets `ASSUME_FLOOR`, and stays within `CEILINGS`, while seeding behavioral fixtures `02`–`13` from a synthetic `guard.DEFAULTS` + `guard.ASSUME_FLOOR` baseline.
   - `deploy-gate-test.sh` `00f` branches on `tools/prism/project.toml` (`self-test-map.toml` adds `"deploy"` to its `"tools/prism/project.toml"` row), requiring the base-repo `N/A` sentence only in the template.
   - `init-gate-test.sh`'s `template_shape()` scrubs non-exact-case self-names and namespaced ADR IDs inside `src/<M>/`, `tests/<M>/`, and `importlinter.ini` (preserving exact-case `module` and `04u` starter anchors) and scrubs non-`TEXT_SUFFIXES` files there via `plain()`, and adds group `15` exercising copy-sensitive self-tests inside a default-answers copy.
2. **Codex reconnect parsing:**
   - `parse_codex()` treats `kind == "error"` rows matching `^Reconnecting\.\.\.\s+[1-9]\d*/[1-9]\d*(?:$|[:\s(])` as non-fatal mid-turn notices while still requiring a terminal `turn.completed` row, exit 0, and no non-reconnect `error` or `turn.failed` row; auth wording inside reconnect notices still classifies as `auth_failed` if the stream fails to complete.
3. **Temp-directory cleanup and post-`SIGKILL` reaping (partially amending ADR-0029 and ADR-0041):**
   - `stop()` sends `SIGKILL` to the child's process group only while its leader is unreaped, then reaps by polling, with the process lock free between polls; `remove_tree()` handles symlinks safely, relaxes directory modes without following links, retries only `os.rmdir` and `os.unlink` after a permission error, and retries boundedly on `ENOTEMPTY`/`EBUSY`.
   - `run_logged()`, `run_body()`, `schedule()`, `self_tests_run()`, `cmd_supervise()`, `run_in_gate_profile()`, and `commit_attempt()` tear down active child groups, overlays, and scratches on exit, timeout, and `SIGTERM`/`SIGINT`/`SIGHUP`. `cmd_supervise()` removes a session's layers only for an implementation, whose processes it stopped: a planning or judging supervisor that fails or is signalled leaves them, because its agents may still be running. A failure after the implementation stopped or reported changes nothing in its record.
   - Each host self-test scratch puts an `flock`-held `scratch/lock` (recording `pid`/`pgid` and inherited via `pass_fds`) beside an empty `scratch/tmp` (`TMPDIR`), removes `scratch` before closing `lock`, and `reap_stale_scratches()` safely removes only orphaned `prism-self-test-*` directories owned by the caller at mode `0700` whose `lock` passes `lstat`/`fstat` checks, yields `LOCK_EX | LOCK_NB`, and names a dead `pgid` (sparing live and lockless directories).
   - `canary-gate-test.sh` terminates background jobs in `on_exit()`, tears down nested self-test process groups in `one.py`, and places nested `TMPDIR`s inside `$TMP/t/`; `agent-run-gate-test.sh` traps `INT TERM HUP` in `--shard` and cleans child processes in `cleanup()`; `cs`, `structure`, and `doctor` self-tests `chmod -R u+rwx` before removing `$TMP`.
4. **Remote-tracking refs and stopped uncommitted `implement` recovery (partially amending ADR-0026 and ADR-0037):**
   - Because `.git` is overmounted read-only via `--ro-bind` in every overlay sandbox, overlay `real_tree_snapshot()`, `git_control_lines()`, and `tree_hash()` exclude `.git/refs/remotes/**` and remote-tracking lines in `.git/packed-refs` (including peeled `^` lines), while still hashing `HEAD`, local branches, tags, hooks, `config`, and every other `packed-refs` entry. `detect-only` keeps full snapshots.
   - Before `stop_implementation()` removes an unlanded overlay, `salvage_upper()` filters out all violations and builds a unified binary patch of strictly in-scope regular-file writes and deletes into `.prism/sessions/<sid>/implementation/<n>/unlanded.patch` using a temporary index and object directory (writing nothing to `.git` or the worktree). The patch is made against the commit the attempt started from (the session's commit, or `head_start` before one), so a `HEAD` that moved on the host is never reverted by it; it leaves out an edit the real tree already holds, as after a landing that failed once its edits were applied; and it is built under the runner's own git environment, with fixed diff options and a time limit on every call.
   - `draft-prompt2` accepts a stopped uncommitted implementation (never one with a landed commit), archives the prior attempt, `refused/`, `gates/`, `review/`, `login-waits/`, `prompt2.md`, `report.md`, and consumed receipt under `implementation/prior/<k>/`, clears `stop_reason`/`gates`/`guard.stop` while preserving `state["guard"]` seam metadata, and (unless `--no-salvage`) embeds the digest-verified salvaged patch notice before `## The chosen plan`. Single-use receipt enforcement stays unchanged; a fresh approval is required, `implement_checks()` re-verifies the patch's path and SHA-256, and `developer_argv()` mounts only that file read-only via `--ro-bind` after `--tmpfs .prism`.

## Consequences

- Downstream copies made with `make init` default answers can run the full self-test suite unmodified while raising `guard.toml` caps within `CEILINGS`, naming real stores in `AGENTS.md`, and using copy-named code.
- Host `git fetch`/`git push` and transient Codex WebSocket reconnects no longer waste long autonomous runs.
- A stopped uncommitted `implement` remains recoverable without weakening single-use receipt replay protection or leaking unapproved overlay writes.
- `deploy-gate-test.sh` now reads `tools/prism/project.toml`, recorded in `tools/prism/self-test-map.toml`.
- Revisit if Bubblewrap mount ordering or Codex JSONL reconnect event schemas change in a future release.

## Alternatives considered

- **Reusing a consumed Prompt #2 receipt on retry:** rejected because single-use receipts prevent replay (ADR-0025, ADR-0026, CWE-294); redrafting with a fresh approval preserves the boundary.
- **Ignoring all `.git/refs/**` in overlay snapshots:** rejected because local branch and tag moves alter what `HEAD` and commits rest on; only remote-tracking caches under `refs/remotes/**` are excluded.
- **Judging Codex success solely from the last `turn.completed` row:** rejected because it would fail open on non-reconnect error events followed by a trailing completion row.
- **Pruning canary clones lazily per worker slot:** deferred because full passes fit comfortably on the host tmpfs and the defect was leaked directories after exit or signal.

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

- `docs/ROADMAP.md` (Session 1.01)
- `docs/adr/0026-implementation-phase.md`
- `docs/adr/0029-hands-off-loop-part-1.md`
- `docs/adr/0037-concurrent-sessions.md`
- `docs/adr/0041-faster-cycles.md`
- `docs/adr/0048-self-tests-on-a-namespaced-multi-module-copy.md`
- `docs/adr/0049-a-copys-own-name-in-the-init-round-trip.md`
- `docs/adr/0059-simple-installation-and-optional-hosting.md`
