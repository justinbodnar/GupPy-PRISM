---
id: "0047"
title: "Take template updates by merge"
status: accepted
notes: "Amends ADR-0023 section 6, whose history rules now judge a merge commit by the merge rule below and walk no history behind the one adoption; ADR-0046, whose declared migration may now be made in a merge; and ADR-0026, whose known hooks gain pre-merge-commit. Those ADRs are not edited."
date: 2026-11-27
deciders: [Justin Bodnar]
governs: [all]
---

# ADR-0047: Take template updates by merge

- **Status:** Accepted
- **Date:** 2026-11-27
- **Deciders:** Justin Bodnar

## Context

`docs/ROADMAP.md` Session 1.52 (line 63) asks that a copy adopt the template's history once and then take each template update with `git fetch template && git merge template/master`. A merge commit must be judged against all its parents, in CI's history step and in the local hook. The adoption push must pass CI, or its one-time failure must be documented. A merge with no conflicts must still run the gate.

What the repo and git showed:

- **A copy made the old way shares no history.** GitHub's "Use this template" makes one root commit holding the tree of one template commit. A real copy made that way has a root whose tree is template commit 484cfcd's. A trial merge of the template into it conflicted in 41 files with no common base, and in 12 with 484cfcd as the base. A plain `--allow-unrelated-histories` merge would also leave no base for later merges.
- **The history check already compared a merge with each parent, but no template merge could pass it.** Against the copy, the template's accepted ADRs look like new ADRs that are not proposed (rule H3). Against the template, the copy's own ADRs look the same.
- **The template's whole history cannot pass today's rules.** `readme-sections-check.py history` from this repo's root commit fails on exactly two commits, both rule H4 edits made before the rule existed on 2026-11-05: 77eacc2 against 80a4f6a, on ADR-0020, and 37f116a against 74c3e7a, on ADR-0010. From 484cfcd on, 42 commits pass.
- **Git's merge hook cannot see the second parent.** Measured on git 2.53.0 with `core.hooksPath` set: during `git merge --no-edit side`, a `pre-merge-commit` hook finds no file at `$(git rev-parse --git-path MERGE_HEAD)`. When that hook exits 1, git prints "Not committing merge; use 'git commit' to complete the merge.", exits 1, and keeps `MERGE_HEAD`, `MERGE_MSG`, `MERGE_MODE` and the merged index. The `git commit --no-edit` that follows runs `pre-commit` with `MERGE_HEAD` present, holding the merged branch's id, and makes a two-parent commit.
- **An old copy's own gate refuses its migration.** A copy made before ADR-0046 has a checker that knows no declared migration, so it cannot commit one. The template's checker reaches its worktree only with the merge.

## Decision

1. **Adopt once, then merge.** A copy made by `git clone` shares the template's history and only adds the remote. A copy made the old way adopts in two steps (`docs/DOWNSTREAM.md` § "Take template updates"):
   - **Step A** finds the template commit whose tree is the copy's root tree, its base, and records it as an ancestor: `git merge -s ours --allow-unrelated-histories --no-commit <base>`, then `git commit`. `-s ours` keeps the copy's tree, so the step changes no byte.
   - **Step B** is the first real merge, `git merge --no-commit template/master`, with the base as its merge base. A copy made before ADR-0046 makes its declared migration here, and the commit holds both.
   - Every later update is `git fetch template && git merge template/master`, then `git commit`.
2. **The adoption.** The checker takes a merge commit as the adoption only where all of these hold: it has two parents; they share no commit; the first parent's history has exactly one root; that root's tree is the second parent's tree; and the merge's own tree is the first parent's. Tree equality is the proof that the copy was made from the second parent, and since the adoption changes no byte, nothing can come in through it. A second adoption fails, since the first parent's history then has two roots. The adoption needs no key in any file.
3. **The walk.** CI's `history <before> <after>` walks `before..after` and judges each commit against every parent. It never enters the history behind an adoption's second parent: the copy holds that tree byte for byte, and that history cannot pass today's rules. Any other root commit in a range still fails, so an unrelated history that is not the one adoption is still refused.
4. **The merge rule.** A merge of more than two parents fails. Where the two parents have one merge base:
   - **Carried.** A path one parent's side never touched since the base, whose bytes in the merge are the other parent's, is not judged against the first. The merge's judgment against the other parent covers it, and that side's commits are walked.
   - **Carried under the migration.** Where the declared migration is judged against the other parent, and not against this one, an ADR file this side never touched is carried too. That judgment holds the merge's file to what the migration makes of the other parent's. A moved file is carried only where this side never touched its old path either.
   - **Judged.** Every other path is judged by rules H1-H6 against each parent. So a conflict's resolution, an edit both sides made, or a change one side made that the merge dropped fails against the parent it hides behind.

   With no merge base, or more than one, nothing is carried. A merge holds both sides' changes, so the migration's rule that its commit holds nothing else does not reach paths outside `docs/adr/`. Its rules for the Index and `tools/prism/project.toml` apply only where the other side left that file as at the base; where both sides changed it, its bytes resolve both, and the tree rules and the declared migration's own checks still hold. In the same way, an ADR file both sides changed, which neither moved, cannot be the migration's exact rewrite of one parent's: it is judged by rules H1-H6 against that parent's file as the migration leaves it. A commit with one parent is judged exactly as before.
5. **The local gate during a merge.** The readme-sections stage reads `HEAD` and every line of `$(git rev-parse --git-path MERGE_HEAD)`. An unreadable or empty file, an entry that is not a full commit id, or an id that is no commit here fails closed, and so does more than one id. It judges the staged index, which the merge commit holds, against both parents by the merge rule. Every protected path, the Index and `project.toml` must be staged as the worktree has them. It walks each commit `HEAD..MERGE_HEAD` as CI walks a push. A pending adoption is judged against `HEAD` alone, and its base's history is not walked. With no `MERGE_HEAD`, the stage behaves as it did; `history_against_head` is now `history_against_parents`.
6. **The merge hook.** `.githooks/pre-merge-commit` refuses every merge commit git would make by itself. It prints that `git commit` completes the merge, and exits 1. It runs no make, so it needs no scrub of make's environment. The gate then runs once, in `pre-commit`'s `make verify`, at that `git commit`. A conflicted merge reaches the same `git commit`. `--no-verify` is the only skip, of either hook, and AGENTS.md forbids it. A fast-forward makes no commit, so no hook runs, and CI walks its commits.
7. **The legacy exemption.** `LEGACY_EXEMPT` is a constant in `tools/prism/readme-sections-check.py`. It names the two violations in Context, each by its full commit id, parent id, path and rule H4. It drops exactly those two wherever a walk reaches them, in CI's history step and in the stage's walk of a merge's side commits. Nothing else is exempt: no other rule, path or parent in those commits, and nothing in any other commit. A copy made from a template commit older than 2026-11-05 walks them in step B, so without it such a copy could never merge. It is a constant, not a key, because a copy edits `project.toml`. The OK line counts what it dropped.
8. **Pushing the adoption.** CI runs the checker of the pushed tip. In a copy made the old way, step A's tip holds the copy's old checker, which knows no adoption and refuses the template's root commit. So steps A and B are pushed together, and CI runs the template's checker from step B's tip. A push of step A alone fails CI's history step once, as the push that creates master does.
9. **The migration in a merge.** `init-repo.py migrate-adrs` accepts a merge in progress only where the template is named `--template MERGE_HEAD`, `MERGE_HEAD` holds one commit, no index entry is unmerged, and the worktree is the index. Then its changes are all that is unstaged. It refuses any other `--template` during a merge, and `MERGE_HEAD` outside one. It reads the merged index for its check that no template ADR the copy never edited is rewritten.
10. **The runner and doctor.** The runner's known hooks gain `pre-merge-commit`. Without that, it would refuse every checkout that has the hook; it never merges, and it commits through its own `pre-commit`. `make doctor` reports a missing or non-executable `pre-merge-commit`, since git skips such a hook and the merge then commits itself.
11. **The ledger.** Each ledger file has one writer. The inherited file is the template's: a merge extends it with the template's lines, and the copy never writes it. A resolution that put both writers' lines in one file fails rule H6 against one parent (`ledger/README.md`).

## Consequences

- A copy can take every later template change as a merge with a base, judged path by path, instead of a re-copy that drops history.
- The local hook and CI apply one merge rule, from one function, and the hook's walk of the side commits catches a forbidden template commit before the merge lands.
- Every merge in a copy, and in the template, now stops for `git commit`, one extra command. `git pull` does too.
- The adoption is the one unrelated-history merge the gate takes. It exempts nothing, since it changes no byte.
- Two named violations of this template's own history are exempt forever. A third legacy violation would need its own entry and its own decision.
- A copy made the old way pushes its adoption with its first merge, or sees one CI failure.
- In a merge that makes the declared migration, every ADR file only the copy changed must still be the migration's exact rewrite, so an accept or another edit cannot hide in that merge. Only a file both sides changed has the ordinary rules' room, as any conflict's resolution has.
- Amending a merge commit keeps the against-`HEAD` judgment of an ordinary commit locally; CI judges the amended merge against its parents.
- Reconsider if git starts writing `MERGE_HEAD` before `pre-merge-commit` runs, which would let the hook run the gate itself.

## Alternatives considered

- **`git replace --graft` to give the copy's root a template parent:** rejected. A graft lives in `refs/replace/`, so CI's clone would need it pushed too, and CI would judge other parents than the commits record.
- **One `git merge-tree --merge-base` plus `commit-tree`:** rejected. It resolves conflicts outside the worktree, which is not a normal workflow.
- **A plain `--allow-unrelated-histories` merge:** rejected. It conflicts far more, 41 files against 12, and leaves no base for later merges.
- **A `pre-merge-commit` that runs `.githooks/pre-commit`, as git's sample hook does:** rejected. Git has not written `MERGE_HEAD` when it runs, so the gate could not learn the second parent.
- **Walking the template's history from its root:** rejected. It cannot pass, by the two violations above.
- **Rewriting those two commits:** rejected. It would rewrite published history, which every clone and copy holds.
- **Documenting a one-time failure for every adoption push:** rejected. The roadmap asks that each merge pass, and pushing the two steps together makes it pass.
- **An exemption key in `tools/prism/project.toml`:** rejected. A copy edits that file, so the exemption could be widened there.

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

- `docs/ROADMAP.md` Session 1.52, line 63.
- [ADR-0023](0023-orchestrator-cli-design.md) section 6, [ADR-0026](0026-implementation-phase.md) and [ADR-0046](0046-downstream-adr-namespace.md), which this ADR amends.
- `tools/prism/readme-sections-check.py` (`judge_merge`, `walk`, `adopts`, `history_against_parents`, `LEGACY_EXEMPT`), `.githooks/pre-merge-commit`, `tools/prism/init-repo.py` `migrate-adrs`, `docs/DOWNSTREAM.md` § "Take template updates", `docs/GATES.md` and `.githooks/README.md`.
- Git hooks, `pre-merge-commit`: <https://git-scm.com/docs/githooks#_pre_merge_commit>. `git merge` strategies, `ours`: <https://git-scm.com/docs/git-merge#_merge_strategies>.
