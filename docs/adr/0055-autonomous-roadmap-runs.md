---
id: "0055"
title: "Autonomous ROADMAP runs"
status: accepted
notes: "Amends ADR-0050, whose autonomous run never closes and ends at its first stop; ADR-0030 and ADR-0032, whose bookkeeping commit follows only a signed accept; and AGENTS.md rules 4 and 5. In an autonomous ROADMAP run the Orchestrator bookkeeps each green item with close SESSION --auto, parks a stopped one with park SESSION and goes on, and the human pushes the run by hand. Those ADRs are not edited."
date: 2026-12-01
deciders: [Justin Bodnar]
governs: [all]
---

# ADR-0055: Autonomous ROADMAP runs

- **Status:** Accepted
- **Date:** 2026-12-01
- **Deciders:** Justin Bodnar

## Context

ADR-0050 lets the Orchestrator approve its own Prompt #2 when the human makes a run autonomous. That covered one item only. Two things stopped a run from finishing several ROADMAP items:

- **`close` needs HEAD to be the item's commit.** `close`, `accept` and `push` refuse unless HEAD is the accepted commit, or that commit plus one bookkeeping commit (`bookkeeping_shape`, ADR-0030). Items run back to back stack their commits, so only the newest one could be closed. Closing it would push the earlier ones with no ROADMAP stamp or ledger line, and after that the earlier ones could never be closed.
- **The rules stopped after one item.** ORCHESTRATOR.md's autonomous run never ran `close` and ended at its first stop. AGENTS.md rules 4 and 5 say one feature per session.

ForgeKit-PRISM got around both with an outer loop. A separate session started a fresh Orchestrator for each item, pushed each green item to a local remote, stamped the ROADMAP once every part had shipped, and reset its branch after a stop. The human wants to say "read ORCHESTRATOR.md and finish the roadmap", with no flag, no file and no outer loop.

## Decision

**D1. What starts it.** A run is autonomous when the human's own words in the session say so: that it is autonomous, or that it finishes more than one ROADMAP item or the whole ROADMAP. Its items are the ones named, or every `Session` line with no `Completed` stamp, top to bottom. Each item is one full cycle from Step 1 in the same session, which AGENTS.md rules 4 and 5 now allow.

**D2. `close SESSION --auto` bookkeeps a green item.** It needs no terminal. It refuses unless all of these hold:

- the session was approved with `--auto`;
- it is `reported`, with no accept and no bookkeeping;
- every gate is green, and `accept`'s table and review checks pass, so no major is open;
- the tree is clean, and HEAD is the session's commit;
- the close draft accepts no ADR.

It then writes exactly the ROADMAP change and the ledger line `close-draft` drafted, with the same `bookkeeping_contents` that `bookkeep` uses. It commits them through the hook as `Bookkeeping for session SESSION`, checks the commit's tree against what was drafted, and records `bookkeeping` with `by: auto` in the state and a `bookkept` event. There is no accept, no signature and no push. A rerun is a no-op. `accept` and `close-draft` refuse a session bookkept this way and say the human pushes the run by hand.

**D3. `park SESSION` gets past an item that cannot ship.** It takes a `stopped` or `reported` session that was approved with `--auto` and is not bookkept. A session with no commit has nothing to park: park exits 0 and HEAD stays. Otherwise park needs a clean tree, HEAD at the session's commit, and that commit's parent at the HEAD the session started from. It creates branch `attempt/SESSION` at the commit, creation only, then moves the run's branch back with `git reset --keep`. It records `parked` in the state and a `parked` event. A rerun is a no-op, and a branch of that name that holds another commit is refused.

**D4. The Orchestrator's rules (ORCHESTRATOR.md "An autonomous run").**

- A green item: Steps 16 and 17 up to `close-draft --roadmap-stamp ITEM`, then `close --auto`.
- A stop on the item's own work is parked, and the run goes on: `review_blocked`, `red_gate`, a red self-test, `violated`, `no_changes`, no usable plan, a plan that says the line cannot be done, or a green item that Step 16 finds out of scope.
- A stop the host causes ends the run, because the next item would stop the same way: `preflight_red`, `review_failed`, a crash, a timeout, a lapsed login, a usage limit, a dirty tree or a branch behind its upstream.
- Items that depend on a parked item are skipped.
- No ADR is accepted, and nothing is pushed.
- The final message comes after `make secrets-history`. It has one line per item, then the Decisions and the findings. The human reviews the run and pushes it with `git push`.

**D5. Cases.** Group 76 of `agent-run-gate-test.sh`:

- 76a to 76e: `close --auto` commits the stamp and line with no accept or push, records itself, and is a no-op on a rerun. `accept` and `close-draft` refuse the item it bookkept. A second item stacks on the first as commit, bookkeeping, commit, bookkeeping.
- 76f and 76g: refusals for an ADR accept, a dirty tree and a moved HEAD.
- 76h to 76l: `park` on a green item and on one whose self-test stayed red after every attempt, its record and rerun, a session with no commit, and refusals for a session the human approved and for one already bookkept.
- 76m to 76p: controls, and sabotage of the approved_by check and of park's HEAD check.

Case 71e now expects `close` to take `--auto` once.

## Consequences

- The human can say "read ORCHESTRATOR.md and finish the roadmap" and come back to a local branch with:
  - a commit and a bookkeeping commit for each shipped item;
  - each parked item's commit on its `attempt/` branch;
  - every new ADR still proposed.
- An autonomous run's ROADMAP stamps and ledger lines are committed with no signature. ADR-0030's signed accept does not cover them; the human's review before `git push` does, and nothing leaves the machine before that push.
- Items stack: each later item is planned, reviewed and gated on top of the earlier items' code. Pushing only some of them means the human rebases.
- Park moves the branch, not a deploy. In a project whose deploy target is real, a parked item that deployed stays deployed. The base repo deploys nothing.
- A run is one long session, so the Orchestrator's context is compacted along the way. The ROADMAP stamps, `git log` and `agent-run status` say where the run is.

## Alternatives considered

- **A run-level close: one signed accept, one bookkeeping commit and one push for every item.** It keeps the signature, but it changes the accept's format, `bookkeeping_shape` and push for every cycle, and the human pushes by hand anyway.
- **ForgeKit-PRISM's outer loop:** it needs a second session and a local remote, which is the setup the human asked not to need.
- **End the run at its first stop:** one bad item would strand the rest of the ROADMAP.
- **The Orchestrator resets the branch itself after a stop:** a raw `git reset` from an agent's shell checks nothing. `park` checks the session, keeps the commit and refuses anything else.
