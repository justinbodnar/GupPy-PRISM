# Git hooks

This directory holds the repository's tracked git hooks. There are two: `pre-commit`, which runs the gate, and `pre-merge-commit`, which sends a merge to it.

## Enable after cloning

Git does not discover hooks in a tracked directory by itself. Run this once per clone:

```sh
make hooks
```

It sets `core.hooksPath` to `.githooks` in the clone's local git config, which is not committed. `make doctor` reports a clone where the setting is missing.

## What runs

`pre-commit` runs one command, `make -f Makefile verify`, with make's environment cleared. Any non-zero exit blocks the commit. The stages, in the order of the `verify` target in the `Makefile`:

1. `secrets`
2. `structure`
3. `markdown`
4. `readme-sections`
5. `cs`
6. `imports`
7. `types`
8. `test`
9. `audit`
10. `security-gate`
11. `e2e`

The chain passed only if it prints `verify: OK - all 11 stages exited 0`. [`AGENTS.md`](../AGENTS.md) § "Before committing" says what each stage checks.

There is no skip path. A missing tool fails its stage, and without `make` the hook exits 127, so the commit is blocked either way.

## Merges

`pre-merge-commit` refuses every merge commit git would make by itself, as it does for a merge with no conflicts ([ADR-0047](../docs/adr/0047-take-template-updates-by-merge.md)). It prints a line saying to run `git commit`, then exits 1, and git answers "Not committing merge; use 'git commit' to complete the merge." The merge stays in progress: `MERGE_HEAD`, `MERGE_MSG` and the merged index are kept. The `git commit` that completes it runs `pre-commit`, so the gate runs once, with `MERGE_HEAD` present, and the readme-sections stage judges the merge against `HEAD` and every id in `MERGE_HEAD` and walks each commit `HEAD..MERGE_HEAD`. A conflicted merge stops before this hook and reaches the same `git commit`.

The hook cannot run the gate itself: git has not written `MERGE_HEAD` when it runs, so the merge's second parent is unknown there. It runs no `make`, so it needs none of the scrub below. A fast-forward makes no commit, so no hook runs; CI's history step walks its commits.

A template update in a copy is therefore two commands, then the commit:

```sh
git fetch template && git merge template/master
git commit
```

`docs/DOWNSTREAM.md` § "Take template updates" has the first merge, which adopts the template's history.

## Why it scrubs make's environment

make takes flags and variable assignments from its environment, and several of them let a failing chain exit 0 or print the green line over stages that never ran ([ADR-0012](../docs/adr/0012-gate-runner-hardening-against-make-environment.md)). The hook therefore does two things:

- It unsets `MAKEFLAGS`, `GNUMAKEFLAGS`, `MFLAGS`, `MAKEFILES`, `MAKELEVEL`, `MAKECMDGOALS`, `.SHELLFLAGS` and `.EXTRA_PREREQS`.
- It passes `-f Makefile`, so a `GNUmakefile` or `makefile` beside the `Makefile` is not read instead.

When `make verify` is run by hand, the guard at the end of the `Makefile` refuses every channel it can see, so run it exactly as written. The self-test is `tools/prism/hook-gate-test.sh`.

## Bypassing is forbidden

Never run `git commit --no-verify`, nor `git merge --no-verify`, which skips `pre-merge-commit` so the merge commits itself past the gate. `--no-verify` is the only skip of either hook. If a stage fails, read its diagnostic, fix the cause, re-stage and commit again. `AGENTS.md` rule 6 says what to do when the fix is not clear.

## Why the hooks are tracked

Git's default `.git/hooks/` directory is per-clone and untracked, so a hook there cannot be shared or reviewed. A committed directory named by `core.hooksPath` can be both.
