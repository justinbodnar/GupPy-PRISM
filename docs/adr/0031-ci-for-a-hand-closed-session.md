---
id: "0031"
title: "CI for a hand-closed session"
status: accepted
date: 2026-11-16
deciders: [Justin Bodnar]
governs: [all]
notes: "Amends ADR-0030 section 7 (L81) for `ci` only: `ci` also reports the CI result of a session the human closed and pushed by hand. ADR-0030's body is unchanged."
---

# ADR-0031: CI for a hand-closed session

- **Status:** Accepted
- **Date:** 2026-11-16
- **Deciders:** Justin Bodnar

## Context

ADR-0030 section 7 has `ci <id>` run after `pushed`. It takes the commit from the right side of `state.json`'s `push.range`, and only the runner's `push` writes that field.

Before ADR-0032, `accept` refused wherever the push could not authenticate with no prompt, and the human closed the cycle by hand, which ADR-0030 D55 allows. Since ADR-0032 the human's `close` command pushes with a prompt on their terminal, and D55 still allows a close by hand. Either way, a hand close is one `Bookkeeping for session <id>` commit that appends the drafted ledger line, then `git push`. Session 20261114-173443-74046c closed that way on 2026-11-15. Its phase stayed `reported` and its `push` stayed null, so `ci` refused it with "it is not pushed", and its CI result went unverified.

Two constraints shape the fix:

- `state.json` is not evidence (ADR-0023 section 3). Nothing in it may stand for the claim that a commit was pushed, or that the commit closes this session.
- A hand close writes nothing to the session, and no verb before `reported` writes a new state field (ADR-0030 section 8). So `ci` has no new field to read.

## Decision

`ci <id>` takes one of three paths, on the session's phase:

1. **`pushed`:** unchanged. The commit is the right side of `push.range` and the remote is `push.remote`. A `pushed` session whose push names no commit is refused as before, and never falls through to git.
2. **`reported` or `accepted`, with `push` empty:** the session was closed and pushed by hand, and `ci` derives the commit from git. From `state.json` it reads only the accepted commit, `implementation.commit`.
   - The remote and branch are the current branch's upstream, as `push` takes them. The tip is that upstream's remote-tracking ref, `refs/remotes/<remote>/<branch>`. `ci` fetches nothing: `git push` itself updates that ref, and the runner's `push` trusts its own push's exit code with no fetch after it.
   - The candidates are the commits after the accepted commit, up to that tip, whose only parent is the accepted commit.
   - A candidate must pass `push`'s own bookkeeping-shape check. Its subject is exactly `Bookkeeping for session <id>`, and its message is one the runner's commit-message check accepts. Each path it touches is the ledger, `docs/ROADMAP.md`, the ADR index or an ADR the accepted commit holds, and each is only added or edited. The ADRs allowed are the ones its own diff touches.
   - The last line of its `ledger/<repo>.jsonl` must name this session and the accepted commit, so a forged subject alone does not pass.
   - Exactly one candidate must pass. None, or more than one, is refused.
3. **Any other phase:** refused with "it is not pushed", as before.

Each refusal on the second path exits 3 with "it is not pushed (<the check that failed>)", before any request is sent. The request, the token, the verdict and the write are the same on both paths. `state.ci` keeps its shape (`sha`, `verdict`, `at`), and the phase and `push` are not changed. The output line adds "(closed and pushed by hand)" after the commit.

## Consequences

- A cycle closed by hand gets its CI result from `ci`, as a runner push does, without the human opening GitHub.
- The runner-push path keeps every check it had, and its output is the same, byte for byte.
- A wrong or stale remote-tracking ref cannot give a false green. Green still needs a completed, successful run of `.github/workflows/verify.yml` for exactly that commit, and a missing run is pending.
- `ci` checks the hand close's shape and its ledger line, not the rest of its content: the ROADMAP stamp, the ADR flips and any signature. The human approved that content by hand (ADR-0030 D55).
- `ci` needs the worktree on the session's branch with that branch's upstream configured, as `push` does.
- **Known limit:** GitHub's `push` event runs on the tip commit of a push. A bookkeeping commit pushed together with later commits on top of it may get no run of its own, and `ci` then reports pending, never green. Push the bookkeeping commit as the tip.

## Alternatives considered

- **`ci <id> <sha>`, with the caller naming the commit.** Rejected: it adds an argument, and its binding to the session is weaker than one derived from git.
- **A `git fetch` inside `ci` before reading the tip.** Rejected: it adds a network and key failure that the runner-push path does not have, and a stale ref cannot give a green anyway.
- **Moving a hand-closed session to `pushed`, or recording the hand close in a new state field.** Rejected: no verb before `reported` writes a new state field (ADR-0030 section 8), and `state.json` would still not be evidence.
- **Checking that the hand close's tree equals the close draft exactly.** Rejected: the hand close is human-approved, and its ledger line already binds it to the session.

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

- ADR-0030 section 7 (CI), section 8 (how a cycle closes) and D55 (the human's bookkeeping, by hand or signed); ADR-0023 section 3 (`state.json` is not evidence).
- GitHub REST API, [List workflow runs for a repository](https://docs.github.com/en/rest/actions/workflow-runs?apiVersion=2022-11-28#list-workflow-runs-for-a-repository): `head_sha` filters the runs, and `per_page` is at most 100.
- GitHub Actions, [Events that trigger workflows](https://docs.github.com/en/actions/reference/workflows-and-actions/events-that-trigger-workflows): for `push`, `GITHUB_SHA` is the "Tip commit pushed to the ref".
- `tools/prism/agent-run.py`: `ci_locked`, `hand_pushed_commit`, `hand_close_problem` and `ci_report`. `tools/prism/agent-run-gate-test.sh`: cases 49j to 49w.
