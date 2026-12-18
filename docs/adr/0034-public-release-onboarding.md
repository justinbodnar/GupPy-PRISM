---
id: "0034"
title: "Public release onboarding"
status: accepted
date: 2026-11-17
deciders: [Justin Bodnar]
governs: [all]
notes: "Departs from ADR-0016's rejected alternative 'A one-time rename script', from ADR-0028 section 5 items 2-4 and 6, which become the human's own terminal steps, and from ROADMAP Session 1.41 in two places (D70 to D73). ADR-0028 gains a Corrections entry pointing here; ADR-0016's body is unchanged."
---

# ADR-0034: Public release onboarding

- **Status:** Accepted
- **Date:** 2026-11-17
- **Deciders:** Justin Bodnar

## Context

`docs/ROADMAP.md` Session 1.41 (line 51) asks for a public release: an `INSTALL.md` that any agent reads and runs after `git clone`, a `make init` that renames the copy and sets it up, a self-test proving a fresh copy passes, a README "Quick start" and the GitHub template-repository setting [1]. Until now a copy was made by hand from `docs/DOWNSTREAM.md` "Rename a copy", and the four credentials the loop uses were each added by hand over Sessions 1.38 to 1.40b, with no single text saying what each buys or what is lost without it.

The request adds two things. Every credential is optional, and the install says what is lost without each one. And when its fetch failed, `agent-run fetch` still said the push would fetch again, which stopped being true when ADR-0032 made the close one command whose push does not fetch.

The human's standing rule shapes all of it: an agent never creates, reads, lists or probes a key, `~/.ssh` or a token file, and never asks for, holds or types a passphrase. ADR-0028 section 5, written before that rule, had `make init` create the read-only fetch key and its `Host` block itself.

## Decision

### 1. `INSTALL.md` and the answers file

`INSTALL.md`, at the root, is the prompt. It has the agent ask the human the ROADMAP's questions in chat (the project's name, the new remote, the fixed developer, whether to start a ROADMAP and what goes in it, and the approval key), plus three that nothing else can answer: whether the repository is public, and whether to make the read-only fetch key and a push key of its own. A fourth, the maintainer's name, is asked only when the host has no `git config user.name`.

The agent writes the answers to `.prism/init-answers.toml`, which is gitignored, because agents run commands without a terminal. TOML's basic strings take any answer the human gives [6]. `make init` with no file prints the template and fails.

Every other value is derived, from the answers (the module name and the description from the project's name) or from the host (`git config user.name`, the host name, the checkout path), and each can be overridden in the file. `make init` prints every value with its source before it writes anything. With `confirmed = false`, the template's default, it writes nothing and fails, so the human sees the derived values before any write.

The agent never runs `ssh`, `ssh-keygen` or `git push` itself. The one exception is `agent-run.py fetch`, which is pre-approved and runs git's `ssh` with the read-only key, as `ORCHESTRATOR.md` Step 2 does. `INSTALL.md` step 7, "After the first push", has the human push, then the agent fetch once (exit 0, or exit 5: say so and go on), then the human run the refused dry-run push through the fetch alias.

### 2. `make init`

`tools/prism/init-repo.py`, stdlib only, behind a thin `init` target shaped like `doctor`: the system `python3` with the `tomllib` guard, `env -i`, no `.venv` needed, the same refusal of make's channels on its first recipe line, and not in the verify chain or a gate goal. `HOME` stays, so git can read `user.name`. With `.venv` present it ends with `make agents-check`; without it, it names `uv lock`, `make dev` and `make agents-check` as the next commands.

It does, in this order, each step idempotent: `tools/prism/project.toml` (`inherited_names` kept, so rule 9 still finds what is missed); every `--repo` and the `AGENTS.md` Module index; `README.md`'s title, logo (`git mv`) and credit line; `pyproject.toml`'s name and description; the module (`git mv` of `src/` and `tests/`, its name in them and in `importlinter.ini`, and its `src/` and `tests/` paths in any other file rule 9 scans); the module's ADR, proposed, superseding ADR-0001, with both Index rows; `ledger/<repo>.md` with a one-line title; `docs/ROADMAP.md`, drafted or removed, under the rule below; `[developer]`; `tools/prism/approvers` rewritten to its header and the human's line; and the origin remote, `remote.origin.pushurl` first, then `url` [11].

- **The template's approval key is always removed,** so the base repo's maintainer cannot sign a copy's accepts. The human's key comes only through the answers, so a re-run cannot drop it.
- **The approval key's whole blob is checked,** not only its type. An `ssh-ed25519` key's blob is the type and exactly 32 key bytes [2], [3]; an `sk-ssh-ed25519@openssh.com` key's adds a non-empty printable-ASCII application [4]. Each part is a uint32 length and its bytes, the type must equal the text type, and nothing may follow [3]. The line written must still match `agent-run.py`'s `APPROVER_LINE_RE`. Init is stricter than `ssh-keygen -l` [5] in one place, and on purpose: `ssh-keygen` takes an empty application, and init refuses it.
- **The maintainer goes into `deciders` as a YAML double-quoted scalar,** `deciders: ["<name>"]`, the one style that takes any printable string [7]. The two characters it would escape, `"` and `\`, are refused, and so is anything `str.isprintable()` rejects: C0 and C1 controls and the Unicode line and paragraph separators, which YAML would read as a line break. A name holding a comma, a `#` after a space, or a `]` stays one item.
- **`docs/ROADMAP.md` is init's only while it is absent; or, on the first run (`project.toml`'s `repo` still an inherited name), while it is the template's committed text; or while it is init's own unedited draft, byte for byte what init renders from its title and its own `Session 1.NN - <item>` lines, and not committed.** Any other text is the human's (ADR-0030): init prints `docs/ROADMAP.md: kept - <reason>` and leaves it. It never uses `git rm -f`: it unstages with `git rm --cached`, which git refuses unless the staged blob is HEAD's or the file's, and then unlinks.
- **Each write is atomic and stays in the checkout.** It makes a unique temp file in the target's directory with `tempfile.mkstemp`, gives it the target's mode, syncs it, and moves it onto the target with `os.replace`, which is atomic on POSIX [12]. It refuses a target that is a symlink or lies under one, and checks the files it writes before its first write. That `mkstemp` opens with `O_EXCL`, and what `O_NOFOLLOW` would add, are from memory: the tempfile documentation and the `open(2)` page were not fetched for this ADR.
- **It refuses with a named reason and writes nothing more** for a missing, unknown or mistyped answer, a reserved or inherited name, a folder that is not the repository's name, a remote on another host or naming another repository, a malformed approval key, a symlinked target, or a module change once the module's ADR is committed, because an ADR file is never renamed.
- **It never runs `uv lock`,** which needs the network once the root package is renamed (`docs/DOWNSTREAM.md` step 5), and it never fetches, pushes, or runs `ssh`, `ssh-keygen` or any other OpenSSH program. `INSTALL.md` runs `uv lock` after it.
- **The old names come from the checkout,** `project.toml` and `src/`, so the script and its self-test name none of them, and rule 9 scans both in a renamed copy.

### 3. Who does what per credential

The agent does no key, `~/.ssh`, token or passphrase work. `make init` prints a pointer per credential, to its `docs/SETUP.md` section, with the values filled in.

| Credential | The human, in their own terminal | `make init` and the agent | Without it |
|---|---|---|---|
| Approval key | `ssh-keygen` with a passphrase; pastes the public half | Checks it as an `ssh-ed25519` or `sk-ssh-ed25519@openssh.com` public key and writes the `approvers` line; the first push carries it | No accept can be signed: the human pushes by hand and stamps the ROADMAP and the ledger by hand; `agents-check` warns |
| Read-only fetch key | The key, the read-only deploy key [8], the `Host` block, and after the first push the refused dry-run push | Sets `pushurl`, then `url` through the alias; a public repository gets https and no key; after the first push, the agent runs `agent-run fetch` once | A private repository's fetch fails without a terminal and the loop goes on, because the push inside `agent-run close` has a lease that refuses a moved upstream |
| Push key | The key with a passphrase, the write deploy key [8], the `Host` block | Sets `pushurl` to the alias | Pushes go through the human's own GitHub key from `docs/SETUP.md` Step 3, given its passphrase there [9] |
| Read-only CI token | A fine-grained token [10], this repository, Actions read-only, an expiry, mode 600 | Nothing | `ci` exits 3, and the human reads the result on GitHub |

`docs/SETUP.md` Step 3 now says to give its key a passphrase when `ssh-keygen` asks, because that key can push [9]. A token or key file stays out of the repository and out of any agent's reach [13].

### 4. The self-test

`tools/prism/init-gate-test.sh` follows `doctor-gate-test.sh`: a PLAN ledger, guard cases and a snapshot of the real tree. Its fixture is template-shaped, as GitHub makes one [1]: the real worktree as `git add -A` would commit it, whatever is staged or not, in a new repository with one commit and no remote. That lets it prove a change before its commit; in a clean clone it is HEAD's tree. `make init` runs there with a fake HOME whose `.ssh` is empty, a stub `ssh` that records its argv and exits 255, and a git that logs each call.

It proves, offline:

- the refusals, each malformed key blob among them, and a symlinked target refused before any write;
- that its key check agrees with `ssh-keygen -l` on eleven synthetic public halves, the only place `ssh-keygen` runs, with a fixture HOME that must stay empty;
- the preview;
- a first init traced with `%file,%network,execve`: no `AF_INET` connect, no path under a `.ssh`, no `ssh`, `ssh-keygen`, `ssh-add`, `ssh-agent`, `scp` or `sftp` run, no git command that reaches a remote, and `pushurl` set before `url`;
- each file's result; the copy's structure check left with only `uv.lock`'s errors, and `structure: OK` once the root package's name line reads as `uv lock` writes it; the copy's `readme-sections` and `markdown` stages under bwrap with no network and `.venv` read-only;
- a second, sealed and traced init that changes nothing;
- a re-rename, with a maintainer YAML would misread unquoted, and a security key;
- the ROADMAP rule, each case on its own fixture;
- and the docs naming what it ran.

Four guards run it against a sabotaged copy of `init-repo.py`: one that lists `~/.ssh`, one that checks only the key's type, one that writes `deciders` unquoted, and one that writes the ROADMAP whatever its text. Each must turn its case red. It has no network case (D73).

### 5. The fetch message

`agent-run fetch` now says "Say so and go on, because the push inside `agent-run close` has a lease that refuses a moved upstream", the reason `ORCHESTRATOR.md` and `docs/SETUP.md` already give. Case 11t of `orchestrator-gate-test.sh` pins it.

### 6. Deviations

| # | From | To | Why |
|---|---|---|---|
| D70 | ADR-0016, Alternatives: "A one-time rename script" rejected, because it would hide the list of edits instead of checking them | `make init` is that script | Rule 9 and the rest of the structure check still check every edit, in the copy and in the self-test, so nothing is hidden; and a public release makes the rename run once per user, not once per project owner |
| D71 | ADR-0028 section 5 items 2 to 4 and 6: `make init` creates the fetch key and its `Host` block, prints the public key and runs the proof | The human's own terminal steps, from `docs/SETUP.md`, but for item 6's `agent-run fetch`, which the agent runs after the first push (`INSTALL.md` step 7); `make init` keeps items 1, 5 and 7 | The human's standing rule: no agent creates, reads or probes a key or `~/.ssh` |
| D72 | ROADMAP Session 1.41: `make init` sets "the approval key", and only the read-only fetch credential is offered as optional | The approval key is optional and the human's own, made in their own terminal and pasted as its public half; `INSTALL.md` walks the human through all four credentials, each optional, with what is lost without it | request.md lines 1 and 4: every credential optional, and the human's standing rule on keys |
| D73 | ROADMAP Session 1.41: "a self-test proving a fresh copy passes" | The offline self-test proves `make init` and the copy's structure, `readme-sections` and `markdown` stages; a full `make verify` of a renamed copy, which needs `uv lock` and the network, is proved once, by hand, in Session 1.41 | request.md lines 8 and 9: the human kept the self-test offline |

## Consequences

- A copy starts with one instruction, "read INSTALL.md", and the by-hand list in `docs/DOWNSTREAM.md` stays for a copy on another git host or with more than one module.
- `make init` is custom code that must follow the base repo: a new file that names the sample module, or a new place a name must agree, needs init to handle it. Its self-test turns red when the renamed copy's structure check finds a name left behind.
- Only GitHub remotes are scripted.
- The self-test selects on its docs and, through the map, on every `tools/prism/` file. A change elsewhere that leaves an inherited name in a copy turns it red only when it next runs; the canary cannot see what the template builder reads outside `tools/prism/`.
- **Residual:** `confirmed = true` is not bound to a hash of the values shown. The preview and the write are seconds apart in one session, and the write prints the values again.
- **Residual:** a maintainer's name is written as given into the README credit line and the module ADR's body, with no Markdown escaping. It is the human's own answer, shown before any write, and cannot break a parser there.
- Reconsider when a second git host is needed, or when Session 1.42's end-to-end cycle shows a step the install misses.

## Alternatives considered

- **A Makefile-only `init`:** the rename needs TOML parsing and many idempotent edits, which the gates lint and type-check only in Python.
- **Interactive prompts in `make init`:** agents run commands without a terminal.
- **Run `ssh-keygen -l` from `make init` to check the pasted key:** rejected by the human. Init checks the blob's structure itself, and its self-test proves it runs no OpenSSH program.
- **An init state file under `.prism/`, to tell init's own ROADMAP from the human's:** rejected by the human. Init renders its draft again from the file instead.
- **A network case in the self-test running `uv lock`, `make dev` and `make verify`:** minutes and a network dependency in a self-test that never skips; the human chose a one-off proof instead (D73).
- **Have `make init` create the keys, as ADR-0028 section 5 said:** ruled out by the human's standing rule (D71).
- **Keep the template's approval key:** the template's owner could sign every copy's accepts.
- **An `AGENTS.md` pointer to `INSTALL.md`:** rejected by the human. `INSTALL.md` is reached by the human's instruction.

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

- `docs/ROADMAP.md` line 51 (Session 1.41) and line 52 (Session 1.42).
- [ADR-0016](0016-project-identity-and-name-agreement.md), rules 8 and 9; [ADR-0017](0017-dev-host-bootstrap-and-doctor-check.md), the `doctor` target this one is shaped like; [ADR-0028](0028-loop-fixes-and-read-only-fetch.md) sections 4 and 5; [ADR-0032](0032-the-close-in-one-command.md), the close.
- **This change's files:** `INSTALL.md`, `Makefile`, `tools/prism/init-repo.py`, `tools/prism/init-gate-test.sh`, `tools/prism/agents.toml`, `tools/prism/self-test-map.toml`, `tools/prism/agent-run.py`, `tools/prism/orchestrator-gate-test.sh`, `tools/prism/agent-run-gate-test.sh`, `README.md`, `docs/SETUP.md`, `docs/DOWNSTREAM.md`, `docs/AGENT-REFERENCE.md`, `docs/adr/README.md`, ADR-0028's Corrections and this ADR.

The sources below were fetched for this ADR, through text extraction; where one did not settle a point, its entry says so.

1. GitHub, [Creating a template repository](https://docs.github.com/en/repositories/creating-and-managing-repositories/creating-a-template-repository) and [Creating a repository from a template](https://docs.github.com/en/repositories/creating-and-managing-repositories/creating-a-repository-from-a-template): a copy starts with a single commit. Who may tick the setting was not on the fetched page.
2. IETF, [RFC 8709](https://www.rfc-editor.org/rfc/rfc8709) section 4: an `ssh-ed25519` public key is the type and a 32-byte key, each an SSH string.
3. IETF, [RFC 4253](https://www.rfc-editor.org/rfc/rfc4253) section 6.6: a public key blob names its own type first.
4. OpenSSH, [PROTOCOL.u2f](https://raw.githubusercontent.com/openssh/openssh-portable/master/PROTOCOL.u2f): an `sk-ssh-ed25519@openssh.com` public key is the type, the 32-byte key and an application string.
5. OpenBSD, [ssh-keygen(1)](https://man.openbsd.org/ssh-keygen): `-l`, the public key format, and `-Y sign` and `-Y verify` with an allowed-signers file. Whether `-Y sign` supports security keys was not confirmed there; `agent-run.py` already accepts the type.
6. [TOML v1.0.0](https://toml.io/en/v1.0.0), strings.
7. [YAML 1.2.2](https://yaml.org/spec/1.2.2/) sections 7.3.1, double-quoted style, and 7.3.3, plain style.
8. GitHub, [Managing deploy keys](https://docs.github.com/en/authentication/connecting-to-github-with-ssh/managing-deploy-keys).
9. GitHub, [Generating a new SSH key and adding it to the ssh-agent](https://docs.github.com/en/authentication/connecting-to-github-with-ssh/generating-a-new-ssh-key-and-adding-it-to-the-ssh-agent): use a passphrase.
10. GitHub, [Managing your personal access tokens](https://docs.github.com/en/authentication/keeping-your-account-and-data-secure/managing-your-personal-access-tokens).
11. [git-config(1)](https://git-scm.com/docs/git-config), `remote.<name>.pushurl`.
12. Python, [`os.replace`](https://docs.python.org/3/library/os.html#os.replace) and [`base64`](https://docs.python.org/3/library/base64.html). Not fetched: the [`tempfile`](https://docs.python.org/3/library/tempfile.html) documentation and the semantics of `O_NOFOLLOW`.
13. OWASP, [Secrets Management Cheat Sheet](https://cheatsheetseries.owasp.org/cheatsheets/Secrets_Management_Cheat_Sheet.html).
