---
id: "0038"
title: "A lapsed login waits instead of stopping"
status: accepted
date: 2026-11-20
deciders: [Justin Bodnar]
governs: [all]
notes: "Narrows ADR-0026's rule that a login failure stops the session: one that changed nothing waits and is tried again. ADR-0026's body is unchanged; this ADR alone records the change."
---

# ADR-0038: A lapsed login waits instead of stopping

- **Status:** Accepted
- **Date:** 2026-11-20
- **Deciders:** Justin Bodnar

## Context

Session 20261119-215127-481d78 committed its feature on attempt 1. The post-commit agent-run self-test then went red, and attempt 2 resumed the developer to fix it, about three hours after the developer started. That attempt ended in 8 s: the stream's result was `api_error_status` 401, "OAuth access token has expired". ADR-0026 says a login failure stops the session and is not fed back, so the cycle stopped, and the red gate was never fixed in the run.

The sandbox binds `~/.claude` read-only (ADR-0024), so a sandboxed agent cannot renew its own access token. Only a process on the host, such as the human's own `claude`, renews it. A cycle with one fresh attempt, about 70 minutes of self-tests and a feedback attempt can outlive the token. A token that lapses is not the developer's fault, and the red gate it interrupts is exactly what the feedback loop exists to fix.

## Decision

An attempt that ends `auth_failed` having changed nothing in the checkout does not stop the session. "Changed nothing" means its upper layer, read as the landing reads it, would land no write and no delete and holds no violation. An upper layer is never quite empty: it holds the runner's own mount points (`.claude/`, `.mcp.json` and the like, when the checkout has none), and an agent that opens a file read-write before it is refused leaves an unchanged copy. The runner:

1. moves that attempt's folder to `login-waits/<n>-<try>/` in the session folder, so the evidence stays and `implementation/<n>` is free;
2. sets the developer's status to `awaiting_login`, with a detail that tells the human to log the agent in on the host. It records the wait in `implementation.login_waits` and appends a `login_wait` event;
3. waits `LOGIN_POLL_S` (60 s), then runs the same attempt again: the same number, prompt and session to resume. A retry does not count against `MAX_ATTEMPTS`;
4. gives up after `LOGIN_WAIT_S` (3600 s) from the first failure. The last attempt then stops the session as `auth_failed`, as before.

An attempt that ends `auth_failed` after it changed something still stops at once, as does every attempt below the overlay level, where no upper layer shows what it changed. Retrying either could lose or repeat edits.

## Consequences

- A login that lapses mid-cycle costs a wait, not the cycle: once the human logs in on the host, the read-only bind shows the renewed token and the next try goes on.
- While it waits, `agent-run status` and `wait` show `awaiting_login` and the detail, and the session stays in its implementing phase.
- Each try starts the sandbox and the agent once. On this host a refused login took 8 s and cost nothing.
- The developer's own credentials stay read-only. The runner never renews a login itself and never runs an agent outside the sandbox.
- Reconsider this if an agent's login failure can arrive after it has spent a turn's work, or if a vendor documents a token-renewal path that is safe for a read-only home.

## Alternatives considered

- **Bind the credentials file writable.** The sandbox could then renew its own token. But a renewal rotates the refresh token, which would let a sandboxed agent rewrite or break the human's own login. ADR-0024 keeps `~/.claude` read-only for that reason.
- **The runner renews the login on the host.** That means running an agent CLI outside the sandbox, which no part of the runner does.
- **A command that resumes a stopped session.** It needs the receipt, HEAD and loop state carried across the stop, which is a larger change to the approval path. Waiting in place keeps the loop's state in one process.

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

- ADR-0024, the sandbox and its read-only state roots.
- ADR-0026, the implementation phase and its attempt loop.
- ADR-0037, the private state layer that each attempt of one run reuses.
- `tools/prism/agent-run-gate-test.sh` group 60.
