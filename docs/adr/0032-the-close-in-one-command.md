---
id: "0032"
title: "The close in one command"
status: accepted
date: 2026-11-16
deciders: [Justin Bodnar]
governs: [all]
notes: "Departs from ADR-0029 section 5 and ADR-0030 section 5, D60, its push-credential residual and its rejected `finish` verb (deviations D63 to D67). Those ADRs' bodies are unchanged; ADR-0030 gains a notes: pointer here."
---

# ADR-0032: The close in one command

- **Status:** Accepted
- **Date:** 2026-11-16
- **Deciders:** Justin Bodnar

## Context

ADR-0030 ends each cycle with one pasted `&&` chain: `accept`, `/bin/cat`, `ssh-keygen -Y sign`, `bookkeep` and `push`. Its `git push` must authenticate with no prompt, and `accept` checks that first with a dry-run push in a new session with every prompt off. docs/SETUP.md "The push credential" found that only a touch-only FIDO2 key meets both that rule and "never unlocked on the host".

On this host it never worked. The human's push key has a passphrase, so every dry run failed with `Permission denied (publickey)`, and every cycle since ADR-0030 closed by hand (ADR-0031). The block's lines ran to 165 characters, a terminal wrapped them, and the backslash continuations broke the first paste.

The request for this change sets six constraints:

- the human closes a cycle with one short command, typed in their own terminal;
- no command handed to the human is 80 characters or more, and none is joined with `&&` or continued with a backslash;
- the push may ask for the push key's passphrase on that terminal, which drops the no-prompt rule and the FIDO2-only path;
- ssh-agent is never used, and no key is without a passphrase;
- the read-only fetch key, `fetch_env`, `agent-run fetch` and ADR-0028 are unchanged;
- the close uses only the approval key and the push key, each with its own passphrase.

## Decision

### 1. The wrapper

`tools/prism/agent-run` is a POSIX sh file, mode 0755. It refuses with exit 3 unless `tools/prism/agent-run.py` exists relative to the current directory, then runs `exec .venv/bin/python -I -B -S tools/prism/agent-run.py "$@"`. That is the long form's own relative-path trust, so it trusts nothing new. With it, `tools/prism/agent-run close <id>` is 50 characters with a 22-character id.

### 2. `close <id>`

`close` is the human's. It refuses unless stdin is a terminal, which keeps it out of an agent's shell tool: a guard, not a boundary (ADR-0023 section 3). It takes the session lock once and runs four steps, each skipped once done:

| Step | Skipped when | Otherwise |
|---|---|---|
| accept | the accept on record is what `accept` wrote, names the ADRs in `close/adr-accept.txt`, passes push's checks short of the bookkeeping commit, and the tracking ref is at its signed upstream or at HEAD | `accept`, with the ADRs that file names |
| sign | its signature verifies against the approvers at the signed upstream | `/bin/cat` on the accept, then `ssh-keygen -Y sign -f ~/.ssh/prism_approval -n prism-approval` at its fixed path, both on the terminal |
| bookkeep | HEAD is the signed bookkeeping commit | `bookkeep` |
| push | the phase is `pushed`: it prints "already pushed" and exits 0 | `push` |

A stop prints two lines, `close stopped at <step>: <reason>. Nothing after it ran.` and then the same command on a line of its own. A wrong approval passphrase leaves nothing signed; a failed push leaves the signature and the bookkeeping commit; each rerun goes on where the last one stopped. `close-draft` writes `close/adr-accept.txt` from its `--adr-accept` flags, and `close` reads it back through `accept`'s own ADR checks, so the human types no flag.

### 3. The push may ask, on the human's terminal only

`push` runs `git push` in the caller's own session, so `ssh` can open the human's terminal; with no terminal it cannot ask at all. The environment is built from nothing, with no `SSH_AUTH_SOCK`, empty `GIT_ASKPASS` and `SSH_ASKPASS`, `SSH_ASKPASS_REQUIRE=never` and `GIT_TERMINAL_PROMPT=0`. `GIT_SSH_COMMAND` is the human's `core.sshCommand`, or `ssh`, followed by `-o IdentityAgent=none -o BatchMode=no -o AddKeysToAgent=no`. Command-line options outrank `~/.ssh/config` [1], and `IdentityAgent none` disables the agent [1]. ssh takes the first value of an option, so `accept` refuses a `core.sshCommand` that sets one of the three itself, or that is not one plain command.

The signature runs the same way: `/bin/cat` and `ssh-keygen` with `PATH` set to the default, no `SSH_AUTH_SOCK` and no askpass. `ssh-keygen` signs with a key an agent holds and asks nothing (docs/SETUP.md "The approval key"), so without the socket only the typed passphrase signs.

### 4. No fetch, a lease

The fetch before the push goes, so the push key asks once, not twice. `push` reads the approvers at the upstream the accept signed, checks that it is an ancestor of HEAD, and pushes with `--force-with-lease=refs/heads/<branch>:<signed upstream>` [2], with no `+` refspec and no bare `--force`. The remote then refuses the update unless its branch is exactly the commit whose approvers verified the signature, so a forged tracking ref still cannot get a push through, which is what the fetch was for. Ancestry plus the lease makes every update a fast-forward. A lease refusal voids the signature: the next `close` writes a new accept, and after a fetch, `accept` refuses one that would need a force. A push that already landed is up to date with the lease, so `close` records it with no second update.

### 5. The offline check

`accept` keeps every check it made except the dry run. In its place `push_ready` checks, with no network, that the push URL holds no password, the tracking ref exists, that upstream is an ancestor of the commit, and `core.sshCommand` is one the push's options can follow. Each refusal comes before anything is written to sign.

### 6. Every line handed to the human

Every command the runner prints for the human is in the wrapper's form, on a line of its own, at most 79 characters with a 22-character id, with no `&&` and no trailing backslash: `start`, `screen` and `approve` after `draft` and `draft-prompt2`, `implement`, `wait` after `judge`, the end block and report.md's close section, `close` after `accept`, `ci` after `push`, and `sign <id> detect-only` after `waive`. That new verb shows the waiver and signs it by the same code as `close`'s sign step. ORCHESTRATOR.md hands over only such lines.

### 7. What the runner does not do

It never reads, loads, tests or creates a private key, and never runs `ssh-add` or makes a key with an empty passphrase. So it cannot tell whether the push key has a passphrase; docs/SETUP.md "The push credential" states the rule, and keeping it is the human's.

### 8. Deviations

| # | From | To | Why |
|---|---|---|---|
| D63 | ADR-0029 section 5: the end block is a pasted `&&` chain with the human's own `cat` and `ssh-keygen` | One command, `close`, which runs `/bin/cat` and `ssh-keygen` on the human's terminal | The request: one short command, no `&&`, under 80 characters |
| D64 | ADR-0030 section 5: `accept` runs a no-prompt `git push --dry-run` before anything is signed | `push_ready`, offline: no password in the URL, a tracking ref, a fast-forward, ssh options that hold | A dry run could never pass with a passphrase key, and would cost a prompt |
| D65 | ADR-0030 D60: push's fetch and push never prompt | The push may ask for the push key's passphrase on the human's terminal; the fetch is gone, and a lease on the signed upstream does its work | The request |
| D66 | ADR-0030 Consequences: a touch-only FIDO2 key is the one push credential that meets every constraint | Any push key with a passphrase, never in ssh-agent, typed at `close` | The request |
| D67 | ADR-0030 Alternatives: "A single `finish` verb that signs inside runner code", rejected | `close` signs inside runner code | `accept`, `bookkeep` and `push` already run the worktree's own runner |

## Consequences

- The human's whole close is one command of 50 characters and two passphrases, the approval key's and then the push key's, each typed on their own terminal.
- A stop at any step is resumed by the same command; nothing is signed twice for the same accept, and no second ledger line or bookkeeping commit is made.
- No cycle needs a FIDO2 key or a hand close any more. ADR-0031's path for a hand-closed session stays for sessions closed that way.
- A remote branch that moved after the signature stops the push, with nothing forced; the session then needs a fetch, and a rebase is out of scope.

Residuals, stated plainly:

- **`close` signs inside runner code.** The receipt lists each `gate_path_changed`, and `/bin/cat` still shows every byte before the passphrase prompt, but a hostile runner in the worktree could show one file and sign another. It could already skip the signature, because `accept`, `bookkeep` and `push` run the worktree's runner too. The defence is still the human's review of the diff before they close.
- **The terminal check is a guard, not a boundary.** A process that makes its own pty can run `close`, as it can `approve` (ADR-0023 section 3). It still needs both passphrases.
- **A passphrase on the push key is the human's to keep.** The runner cannot check it without inspecting the key, and it never does.
- **Only the three options are fixed.** They outrank a Host block in `~/.ssh/config` [1], but every option the runner does not set, such as a `ProxyCommand` or another `IdentityFile`, still applies as the human configured it.

## Alternatives considered

- **Keep a network preflight.** Rejected: one that may ask costs a passphrase prompt, and one that may not can never pass with a passphrase key.
- **Print the long `.venv/bin/python -I -B -S` form.** Rejected: `close <id>` would be 79 characters, with no margin, and `approve <id> prompt2` 89.
- **A `make close` target.** Rejected: it edits the Makefile, root scaffolding, and adds make's own flags to the human's command.
- **Fold the decision into ADR-0031.** Rejected: that ADR is about CI, and its file can no longer be renamed (rule H1).
- **One key to sign and push.** Rejected: it merges two credentials, which docs/SETUP.md forbids.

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

1. OpenBSD manual page [ssh_config(5)](https://man.openbsd.org/ssh_config): command-line options come first and the first value obtained is used; `IdentityAgent none` disables the authentication agent; `BatchMode`; `AddKeysToAgent`.
2. [git-push(1)](https://git-scm.com/docs/git-push): `--force-with-lease=<refname>:<expect>` fails unless the remote ref is the expected value; `--porcelain`.
3. [git(1)](https://git-scm.com/docs/git): `GIT_SSH_COMMAND`, `GIT_ASKPASS`, `GIT_TERMINAL_PROMPT`.
4. OpenBSD manual page [ssh-agent(1)](https://man.openbsd.org/ssh-agent): the agent's socket "is easily abused by root or another instance of the same user".
5. GitHub, [Working with SSH key passphrases](https://docs.github.com/en/authentication/connecting-to-github-with-ssh/working-with-ssh-key-passphrases).
6. ADR-0023 section 3, ADR-0029 section 5, ADR-0030 sections 5 and 10 and its Consequences and Alternatives, ADR-0031; `tools/prism/agent-run.py` (`cmd_close`, `push_ready`, `push_env`, `sign_on_tty`); `tools/prism/agent-run-gate-test.sh` group 51.
