---
id: "0061"
title: "Check a push before it leaves the machine"
status: accepted
notes: "Amends only the rejected-alternative lines of ADR-0023 and ADR-0026 that say there is no pre-push hook. The hook is the human's own safety net, not a push-authorization control; ADR-0023 and ADR-0026's signed-accept and push-authorization rules remain in force. Those ADRs are not edited."
date: 2026-12-20
deciders: [Justin Bodnar]
governs: [all]
---

# ADR-0061: Check a push before it leaves the machine

- **Status:** Accepted
- **Date:** 2026-12-20
- **Deciders:** Justin Bodnar

## Context

`make verify` runs gitleaks on the staged diff at commit time (ADR-0009), and `make secrets-history` plus CI scan the full repository history with `-m` for merges (ADR-0048). Two gaps remain before commits reach a public remote:

1. **Nothing checks a plain `git push` before it leaves the machine.** CI runs only after objects are already uploaded, and gitleaks' `git` mode scans patches (`git log -p`), not commit messages or annotated tagger and tag messages.
2. **Nothing checks for personal information** (emails, host names, local paths, or other private terms) that does not match a secret-scanner rule.

ADR-0023 and ADR-0026 rejected a `pre-push` hook as a push-authorization control, because a hook cannot tell a human from an agent and `git push --no-verify` skips it. That reasoning does not apply to a safety net for the human's own pushes, where the human wants a local check before objects leave the machine.

## Decision

1. **Both `.githooks/pre-push` and `make push-check`.**
   - `.githooks/pre-push` (tracked, mode `100755`, enabled by `make hooks`) scrubs the same eight make environment variables as `.githooks/pre-commit` (ADR-0012), passes `$1` and `$2` as `PRISM_PUSH_REMOTE` and `PRISM_PUSH_URL` and git's stdin unchanged to `make -f Makefile push-check`. Any non-zero exit aborts the push.
   - `make push-check` is also the by-hand pre-push check, running the full-history content secret scan and scanning unpushed commits on the current branch against `@{upstream}` for private terms and message secrets when invoked outside the hook. (After a `git push --no-verify`, the remote-tracking ref already equals `HEAD`, so `make push-check` still scans the full history for content secrets while its unpushed private-term and message-secret range is empty.)
   - `make push-check` stays out of `GATE_GOALS` and out of `verify` (preserving the pinned `GATE_GOALS` contract across self-tests). Its first recipe line refuses every channel in `DOCTOR_REFUSED` (ADR-0017) plus `-k`, with an error naming ADR-0061.
   - This amends only the rejected-alternative lines of ADR-0023 and ADR-0026 that say there is no pre-push hook. Signed-accept and push-authorization rules for `agent-run.py push` are unchanged.

2. **What `make push-check` scans.**
   - **Secrets in content:** shares the exact hardened full-history scan (`GITLEAKS_SCAN`, `--log-opts="--full-history --all --diff-filter=tuxdb -m"`, redaction, `.gitleaksignore` and `.git/info/attributes` refusals, and shallow-clone refusal) with `make secrets-history`, never a second copy. In `push-check`, the full-history scan's output is filtered through `tools/prism/push-check.py --filter-history` so any finding whose file path matches a private term (or any finding when the list cannot be trusted) prints `a file name:<line>` instead of the path, and home directory paths are redacted to `~`.
   - **Secrets in messages:** for the pushed commits and pushed annotated tags only, `tools/prism/push-check.py` pipes commit messages, mergetag headers, tagger lines, and tag messages into `gitleaks stdin` using the same pinned version, `tools/prism/gitleaks.toml` config, and flags (`--no-banner --no-color --redact --ignore-gitleaks-allow --max-decode-depth 5 --log-level warn --exit-code 3`), with the version pin and config path passed from the `Makefile` (ADR-0017).
   - **Private terms in pushed changes:** for each non-deletion stdin ref update, commits are enumerated with `git rev-list <local> --not <remote sha if present locally> --remotes=<remote>` (a first push to an empty remote scans the whole history; a branch deletion passes). For each commit, the checker scans author and committer names and emails, the full commit message, every added/modified file path, and every added line of `git log -1 -p -m --diff-merges=separate --root --text --no-ext-diff --no-textconv --no-color`, with replace refs disabled (`--no-replace-objects`, `GIT_NO_REPLACE_OBJECTS=1`), repository `.git/config` diff/log display overrides neutralized via `GIT_CONFIG_COUNT` (`log.diffMerges=separate`, `log.showRoot=true`, `diff.suppressBlankEmpty=false`, `diff.noprefix=false`, `diff.mnemonicPrefix=false`, `diff.relative=false`, etc.), `GIT_CONFIG_NOSYSTEM=1`, `core.attributesFile=/dev/null`, and `GIT_ATTR_SOURCE` set to the empty tree (ADR-0009 §6). It also scans each commit's mergetag headers. For each pushed annotated tag, and each tag it points at in turn, it scans the tagger, tag name, and tag message. A pushed ref or tag chain that ends at a tree or blob is refused (fail closed), since it has no commit range to scan.

3. **Private-terms list and derived term.**
   - Listed terms live outside every checkout in `~/.config/prism/private-terms` (one file per machine, following `~/.config/prism/<repo>-ci-read`). It must be a regular file opened with `O_NOFOLLOW`, owned by the user, with mode exactly `0600`.
   - Format: UTF-8 text, one literal term per line; blank lines and `#` comment lines are ignored. Matching is case-insensitive after Unicode NFKC normalization, as literal substrings. Any term shorter than 4 characters is an error.
   - One derived term always applies, even when the list has 0 terms: the user's home directory path. No host name and no `git config user.email` is derived; the human's own email is checked when, and only when, the human lists it.
   - The human creates and edits the file by hand. No agent creates it or reads its contents; self-tests use a fake `HOME` in a temporary directory.

4. **Fail closed and never leak in output.**
   - A missing or unsafe private-terms file (bad mode, symlink, non-regular file, wrong owner, short term, invalid UTF-8), a missing or wrong-version `gitleaks`, a missing config, `.gitleaksignore`, non-empty `.git/info/attributes`, or a missing `python3` blocks the push and prints the fix. A valid file with 0 terms passes and notes that only the derived home directory term was checked.
   - Output never prints a private term, a matched line, a secret, an email, or a file path that itself matches any term (ADR-0009 §5). Findings name only the term number (`term N`) or derived kind (`derived: home directory`), the field, the first 12 characters of the commit or tag id, and `path:line` — or `a file name` when any term appears in the path.

5. **Runner integration, doctor, and implementation.**
   - `tools/prism/push-check.py` uses the Python standard library only, runs under system `python3 -I -B` inside `env -i` (as `make doctor` does), and invokes every subprocess from an argument list, never a shell.
   - `tools/prism/agent-run.py` adds `pre-push` to `KNOWN_HOOKS`. Its two `prism-local` checkpoint pushes (which run under `git_env` with `HOME=/dev/null` and never leave `.git`) pass `--no-verify`; no other push passes `--no-verify`, and hosted pushes through `push_on_tty` still run the hook.
   - `tools/prism/doctor-check.py` requires `.githooks/pre-push` to be executable in `check_hooks` and adds `check_push_guard`, which runs `push-check.py <HOME> --status` and prints one line without ever printing a term: `OK ... not needed - no remote to push to` when there is no remote besides `prism-local`, `MISSING` with the hand-edit fix, `WRONG VALUE` for an unsafe file or short term, and `OK` otherwise.

## Consequences

- Every plain `git push` (and `agent-run.py push` to a hosted remote) checks both secrets (history and pushed messages/tags) and personal terms in new commits before git sends objects.
- Existing commits already on the remote are not re-flagged for private terms, so published history does not need rewriting.
- `git push --no-verify`, pushes from a clone where `make hooks` was not run, and web-UI edits bypass the hook; `make push-check` and GitHub's server-side push protection remain complementary backstops.
- Self-test coverage lives in `tools/prism/push-gate-test.sh`, registered in `tools/prism/agents.toml` and mapped in `tools/prism/self-test-map.toml`.
- Reconsider if git adds native pre-push hook coverage for `--no-verify` or if gitleaks `git` mode starts scanning commit and tag messages directly.

## Alternatives considered

- **Adding `push-check` to `GATE_GOALS`:** rejected because five existing self-tests pin the exact `override GATE_GOALS := verify secrets-history deploy` line; reusing `DOCTOR_REFUSED` plus `-k` in `push-check` gives the same flag refusal without disturbing those contracts.
- **Deriving `git config user.email` and host names automatically:** rejected because automatically deriving `user.email` would block pushes on repositories whose commits intentionally carry a configured address or cause unexpected failures before the human opts in; only the home directory path is derived, and everything else is explicitly listed by the human.
- **Committing a hashed or encrypted private-terms list in the repository:** rejected because personal terms belong to the person across all checkouts and even hashed lists invite dictionary guessing if committed.
- **Scanning private terms in `make verify` on every commit:** rejected because `make verify` runs in CI and in agent sandboxes where `HOME` has no personal list, and local-only work never leaves the machine.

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

- [ADR-0009: Gitleaks secret scanning gate](0009-gitleaks-secret-scanning-gate.md)
- [ADR-0012: Gate runner hardening against make environment](0012-gate-runner-hardening-against-make-environment.md)
- [ADR-0017: Dev-host bootstrap and doctor check](0017-dev-host-bootstrap-and-doctor-check.md)
- [ADR-0023: Orchestrator CLI design](0023-orchestrator-cli-design.md)
- [ADR-0026: Implementation phase](0026-implementation-phase.md)
- [ADR-0047: Take template updates by merge](0047-take-template-updates-by-merge.md)
- [ADR-0048: Self-tests on a namespaced multi-module copy](0048-self-tests-on-a-namespaced-multi-module-copy.md)
