# Git hooks

This directory holds the repository's tracked git hooks. There are three: `pre-commit`, which runs the gate, `pre-merge-commit`, which sends a merge to it, and `pre-push`, which checks a push for secrets and private terms before it leaves the machine.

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

## Before a push

`pre-push` is the human's own safety net before objects leave the machine ([ADR-0061](../docs/adr/0061-check-a-push-before-it-leaves-the-machine.md)). It scrubs make's environment the same way `pre-commit` does, passes `$1` and `$2` as `PRISM_PUSH_REMOTE` and `PRISM_PUSH_URL` and git's stdin unchanged to `make -f Makefile push-check`, and aborts the push on any non-zero exit. It does not replace ADR-0023/ADR-0026 push authorization (`agent-run.py push` still requires a signed accept and still runs through this hook; only the runner's private `prism-local` checkpoints inside `.git` pass `--no-verify`).

`make push-check` checks three things:

1. **Secrets in content** through the same hardened full-history scan as `make secrets-history` (redacted, no baseline, merge diffs with `-m`, shallow-clone refusal), with its output filtered through `tools/prism/push-check.py` so any file path matching a private term is reported as `a file name` and home directory paths are replaced with `~`.
2. **Secrets in messages** for the pushed commits and pushed annotated tags only, piping commit messages, mergetag headers, taggers and tag messages to `gitleaks stdin` with the same version pin, config and flags.
3. **Private terms in pushed changes** only (found with `git rev-list <local> --not <remote sha if present locally> --remotes=<remote>`, or full history on a first push to an empty remote): author and committer names and emails, commit messages, added or modified file names, added lines (including merges via `-m` and ASCII inside binaries via `--text`, with git config, attributes and replace refs neutralized), mergetag headers, and annotated taggers, tag names and tag messages, for every tag in a chain of tags. A pushed ref or tag that ends at a tree or blob is refused, since it has no commits to scan.

The private-terms list lives outside every checkout at `~/.config/prism/private-terms`. Create it yourself with mode `0600` (`install -m 600 /dev/null ~/.config/prism/private-terms`) and edit it by hand: one literal term per line, at least 4 characters each (`#` comment lines and blank lines are ignored; matching is NFKC case-insensitive). Agents never create or read it. Your home directory path is always checked as a derived term even when the list has 0 terms. Missing or unsafe files (wrong mode, symlink, non-regular file, wrong owner, short term), missing or wrong-version `gitleaks`, or missing `python3` fail closed with a fix. Output never prints a term, matched line, secret, email or path that contains a term.

Run `make push-check` by hand before pushing to check the full history for secrets in content and to check unpushed commits on the current branch (`@{upstream}..HEAD`) for private terms and message secrets. After a `git push --no-verify`, the remote-tracking ref already equals `HEAD`, so `make push-check` still runs the full-history content secret scan, while its unpushed private-term and message-secret range is empty. It refuses make's environment and flag channels (`DOCTOR_REFUSED` plus `-k`). `git push --no-verify` skips `pre-push` as git documents. The self-test is `tools/prism/push-gate-test.sh`.

## Why it scrubs make's environment

make takes flags and variable assignments from its environment, and several of them let a failing chain exit 0 or print the green line over stages that never ran ([ADR-0012](../docs/adr/0012-gate-runner-hardening-against-make-environment.md)). The hook therefore does two things:

- It unsets `MAKEFLAGS`, `GNUMAKEFLAGS`, `MFLAGS`, `MAKEFILES`, `MAKELEVEL`, `MAKECMDGOALS`, `.SHELLFLAGS` and `.EXTRA_PREREQS`.
- It passes `-f Makefile`, so a `GNUmakefile` or `makefile` beside the `Makefile` is not read instead.

When `make verify` is run by hand, the guard at the end of the `Makefile` refuses every channel it can see, so run it exactly as written. The self-test is `tools/prism/hook-gate-test.sh`.

## Bypassing is forbidden

Never run `git commit --no-verify`, nor `git merge --no-verify`, which skips `pre-merge-commit` so the merge commits itself past the gate. `--no-verify` is the only skip of either hook. If a stage fails, read its diagnostic, fix the cause, re-stage and commit again. `AGENTS.md` rule 6 says what to do when the fix is not clear.

## Why the hooks are tracked

Git's default `.git/hooks/` directory is per-clone and untracked, so a hook there cannot be shared or reviewed. A committed directory named by `core.hooksPath` can be both.
