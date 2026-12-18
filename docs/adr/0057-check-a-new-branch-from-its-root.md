---
id: "0057"
title: "Check a new branch from its root"
status: accepted
notes: "Amends ADR-0023 section 6 and ADR-0047: the CI history check failed every push that creates a branch, and now checks it from its root. Everything else they decide stands."
date: 2026-12-18
deciders: [Justin Bodnar]
governs: [all]
---

# ADR-0057: Check a new branch from its root

- **Status:** Accepted
- **Date:** 2026-12-18
- **Deciders:** Justin Bodnar

## Context

- CI's history step (ADR-0023 section 6, ADR-0047) runs `readme-sections-check.py history "$BEFORE" "$AFTER"` on every push to master. The push that creates master has an all-zeroes `before`, so the checker could not tell which commits it brought, and failed it. `docs/GATES.md` said so: "the push that creates master fails it once".
- The public release's first push failed exactly that way on 2026-12-18. The workflow's later steps ran only after green ones, so `make secrets-history` and `make verify` were skipped, and the repository's first commit had no CI proof of either.
- Every new repository makes that push once: the template's own release, and a copy's first push after `make init` (`INSTALL.md` step 7). A repository made with "Use this template" starts with a single commit (GitHub Docs, "Creating a repository from a template"); whether GitHub runs its push workflows on that commit was not measured.

## Decision

1. **A new branch is checked from its root.** When `before` is all zeroes, the push brought at most every commit `after` holds, so the checker walks all of them, each against every parent, as it walks any range. The history behind an adoption's base is still not walked (ADR-0047).
2. **Its one root commit is checked on its own.** It has no parent for rules H1-H5 to compare against, so it gets what applies to a tree with no history:
   - the stage's tree rules (module READMEs, ADR file names, front-matter, the Status vocabulary and agreement, the Index, numbering and namespaces), applied to the tree the commit holds, read from git rather than the worktree;
   - rule H6 on each ledger file, as on a new file: it ends with a newline, and each line of a `.jsonl` file is one JSON object.

   Rule H3 does not apply. The root is the baseline that the history rules protect from then on, so its ADRs may already be accepted.
3. **Everything else still fails.** These fail as before: a history with a second root (except the one adoption), a deleted branch (`after` all zeroes), a force-push, an id that is not a commit in the clone, a shallow clone and an empty range. A root commit in the range of a push that did not create the branch also still fails.
4. **The gates run whatever the history step found.** In `.github/workflows/verify.yml`, `make secrets-history` and `make verify` run once `make dev` has succeeded (`if: ${{ !cancelled() && steps.dev.outcome == 'success' }}`), so a red history step no longer hides them. The job still fails when any step fails. The history step itself is unchanged.

## Consequences

- A new repository's first push can be green, and it is checked as fully as any later push: every commit against its parents, the root by the tree rules and rule H6, and the tip by `make verify`. `make secrets-history` scans every commit.
- A branch that is deleted and then created again is checked the same way, as a new history. GitHub does not let a repository's default branch be deleted while it is the default. Deletions and force-pushes of master are restricted only where branch protection or a ruleset is configured (`docs/SETUP.md` "Optional hardening"); nothing in this repository configures one. A force-push without a deletion still fails the check, because `before` is not an ancestor of `after`.
- Of the root commit's own tree, only the readme-sections rules are checked. `make verify` runs on the tip, so a root that is not the tip is never run through the other stages, although every later commit is judged against it.
- `docs/GATES.md` and `docs/DOWNSTREAM.md` no longer describe a one-time failure on the push that creates master. ADR-0047 keeps its sentence comparing a lone adoption push with that push, and this ADR amends it.
- Reconsider this if GitHub's push payload comes to name the commits a branch-creating push brought, or if CI comes to check a branch other than master.

## Alternatives considered

- **Keep failing once.** Rejected: every new repository's first commit would get no CI proof of `make verify` or `make secrets-history`, and would start red.
- **Only let the later steps run after a red history step.** Rejected on its own: the gates would run, but the history step would still fail every new repository without checking its root.
- **Pass a new branch without checking it.** Rejected: a push the checker cannot judge fails closed, and never passes by checking nothing (`docs/GATES.md`).
- **Accept only a single-commit history.** Rejected: a copy's first push after `make init` brings the template's history plus its own commit, and walking every commit from the one root checks it completely.
- **Judge the root against the empty tree with H1-H6.** Rejected: rule H3 would refuse every accepted ADR in it.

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

- `tools/prism/readme-sections-check.py`: `history_range`, `walk`, `judge_root` and `tree_in`.
- `tools/prism/readme-sections-gate-test.sh`:
  - group r: r04 and r04a-r04e (a new branch walked from its root; one root commit; a bad later commit; a root that breaks a tree rule; a root with a bad ledger line), r07b (a second root), and the sabotage cases r17s and r18s (with the root's tree rules or rule H6 switched off, the bad root passes);
  - group w: w4 (the two gates run whatever the history step found), and w5 and w6 (the workflow's own run line passes a first push and fails a force-push).
- `.github/workflows/verify.yml` and `docs/GATES.md`, the `readme-sections` entry.
- GitHub Docs, "Evaluate expressions in workflows and actions", read 2026-12-18: "A default status check of `success()` is applied unless you include one of these functions", and "If you want to run a job or step regardless of its success or failure, use the recommended alternative: `if: ${{ !cancelled() }}`". <https://docs.github.com/en/actions/reference/workflows-and-actions/expressions>
- GitHub Docs, contexts reference, `steps.<step_id>.outcome`: "The result of a completed step before `continue-on-error` is applied", one of `success`, `failure`, `cancelled` or `skipped`. <https://docs.github.com/en/actions/reference/workflows-and-actions/contexts>
