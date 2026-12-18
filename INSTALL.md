# Install

The first run of a new copy of this base repo. Make the copy on GitHub with **Use this template**, clone it into a folder with the new repository's name, start an agent in that folder, and tell it: read INSTALL.md.

The agent asks you a few questions in chat, writes your answers to a file, runs `make init`, and walks you through the rest. You do every key, token and passphrase step yourself, in your own terminal: the agent never reads, lists or writes `~/.ssh`, and never holds a passphrase or a token. ADR-0034 records why.

## For the agent

Follow this file in order, from the checkout's root. Run each command exactly as written.

- **You never read, list or write `~/.ssh`,** never run `ssh-keygen`, `ssh` or `git push` yourself, never ask for, hold or type a passphrase, never run ssh-add, and never read a token file. Each such step is the human's: show them the command, with `<repo>` and `<owner>` filled in, and wait until they say it is done.
- **`agent-run.py fetch` is the one exception, and it is pre-approved.** It runs git's `ssh` with the read-only fetch key, never prompts and never pushes, as `ORCHESTRATOR.md` Step 2 does. You run it once, in step 7.
- **Ask only the questions in step 1.** `make init` derives every other value, shows it with its source before it writes anything, and writes nothing until the human agrees.
- **Do not edit `docs/ROADMAP.md`.** `make init` drafts it from the human's own words, and after that only the human edits it (ADR-0030).
- **If `make doctor` names a missing tool,** `docs/SETUP.md` has the fix. Installing system packages is the human's step.

## 1. Ask the questions

Ask these in one message, with the defaults shown, and wait for the answers. Each answer's key in the answers file is in brackets.

1. **The project's name** (`repo`): the new repository's name. The folder must have the same name, or `make init` says how to rename it.
2. **The new remote** (`remote`): its address as GitHub shows it, `git@github.com:<owner>/<repo>.git` or `https://github.com/<owner>/<repo>`, and whether the repository is public or private (`visibility`). A remote on another host is accepted too: `[user@]host:path`, `ssh://`, `https://`, `file://` or an absolute path, ending in the repository's name and holding no password or token. For one, `fetch_key` and `push_key` must be `false`, init sets it as given with no `pushurl`, and `agent-run ci` reports "no CI to read" (exit 6), so it needs no CI token (`docs/DOWNSTREAM.md`).
3. **The fixed developer** (`developer_agent`, `developer_model`, `developer_effort`): the installed agent, model and effort that writes the code. The default is the template's `[developer]` in `tools/prism/agents.toml`. Only the human chooses it. **And the fixed reviewer** (`reviewer_agent`, with `reviewer_model` and `reviewer_effort` if the human wants other than the agent's first in `tools/prism/agents.toml`): the installed agent that reviews every commit before its self-tests and `make deploy` (ADR-0036, ADR-0041). The default is `claude-code` when it is installed, else one drawn at random from the installed agents that can review; the template `make init` prints already holds it, so the answer never changes between runs. `none` is refused, because the review is on by default in every cycle: only the human, typing the approval code with `-off`, switches it off, for that one session. Claude Code reviews with its `/code-review` and Codex with `codex exec review`. A Codex reviewer has no dollar cap, only its 1800-second limit, and `codex exec review` has not been measured against a real Codex.
4. **The ROADMAP** (`roadmap`): whether to start one and what goes in it, one line per session, in order. Write each line without a `Session <n> -` prefix, because init numbers the sessions itself: it strips one such prefix from an answer that has it, and refuses a line that is empty once the prefix is gone. `[]` means none, and `request.md` is then each session's scope (ADR-0027).
5. **The credentials**, each optional ([Credentials](#5-credentials) says what each buys and what is lost without it):
   - the approval key's public half (`approval_key`), or none for now;
   - for a private repository, whether to make the read-only fetch key (`fetch_key`);
   - whether pushes get a key of their own (`push_key`), or use the human's own GitHub key.

Questions 1 to 4 and the approval key are the ROADMAP's. Three are added here, because nothing else can answer them: `visibility`, `fetch_key` and `push_key`. A fourth is asked only when this host has no `git config user.name`: the maintainer's name (`maintainer`).

Everything else is derived, and `make init` shows each value with its source:

| Key | Derived from |
|---|---|
| `module` | `repo`, lowercase, each run of other characters a `_` |
| `description` | `repo` |
| `maintainer` | `git config user.name` |
| `dev_host` | this host's name |
| `dev_checkout` | this checkout's path, `~/` for one under the home directory |
| `chrome_profile` | kept from `tools/prism/project.toml` |

Set one in the answers only if the human wants another value.

## 2. Write the answers

`make init` with no answers file prints the template and fails. Copy the template into `.prism/init-answers.toml` (create `.prism/` first; it is gitignored) and fill it in from the answers. For example:

```toml
repo = "<repo>"
remote = "git@github.com:<owner>/<repo>.git"
visibility = "private"
developer_agent = "claude-code"
developer_model = "claude-opus-5-5"
developer_effort = "xhigh"
reviewer_agent = "claude-code"
roadmap = ["Model the data", "Add a command line"]
approval_key = ""
fetch_key = true
push_key = false
confirmed = false
```

## 3. Run `make init`

```sh
make init
```

The last key, `confirmed`, is the human's yes. With `confirmed = false` it prints every value and where it came from, and writes nothing. Show the human those values. If they change an answer, edit the file and run it again. When they agree, set `confirmed = true` and run `make init` again. It prints each change, then `init: OK`.

A line `init: FAIL - <reason>` names the answer or file to fix. Every step is idempotent, so fix it and run `make init` again. A run with nothing left to do says `init: OK - nothing to change`. After changing an answer, set `confirmed = false` and show the human the values again.

What it does, in order:

1. Sets `repo`, `maintainer`, `dev_host` and `dev_checkout` in `tools/prism/project.toml`. `inherited_names` stays, so the structure check finds anything missed.
2. Sets every `--repo` in `AGENTS.md`, `ORCHESTRATOR.md` and `PRISM.md`, and the `AGENTS.md` "Module index".
3. Sets `README.md`'s title, logo and credit line, and `pyproject.toml`'s `name` and `description`.
4. Renames the sample module to `module`, in `src/`, `tests/`, `tools/prism/importlinter.ini` and the paths that name it.
5. Writes the module's ADR, `proposed`, which supersedes ADR-0001, and both Index rows.
6. Starts `ledger/<repo>.md` with a one-line title. The inherited ledger file stays as it is.
7. Drafts `docs/ROADMAP.md` from `roadmap`, or removes it for `[]`. Once a draft is committed, it never touches the file again.
8. Sets `[developer]` and `[reviewer]` in `tools/prism/agents.toml`. The reviewer gets `timeout_s = 1800` and `max_budget_usd = 10.0`, or `0.0`, which means no dollar cap, for an agent with no cost cap of its own. It warns when the named reviewer is not installed here, and refuses when no agent that can review is.
9. Rewrites `tools/prism/approvers` to its header and the human's line. The template ships with no key, and any key already in the file is removed, so only this copy's owner can sign its accepts. Add the approval key through `approval_key`: a line added any other way is removed the next time `make init` runs.
10. Sets the origin remote: `remote.origin.pushurl` first, then `remote.origin.url`. A public repository fetches over https, and a private one with `fetch_key = true` through `Host prism-fetch-<repo>`. A remote on another host is set as `remote.origin.url` alone, as given, and a `pushurl` left from before is removed.

It never runs `uv lock`, fetches, pushes or touches `~/.ssh`, and it reaches no network.

## 4. Lock and install

```sh
uv lock
make dev
make hooks
make agents-check
make graph-install
make graph-refresh
```

`uv lock` re-locks the renamed project, and it needs the network. `make dev` syncs `.venv`, `make hooks` makes every commit run the gate, and `make agents-check` shows which agents are installed and logged in. The graph tool is what `AGENTS.md` navigates with. `docs/SETUP.md` step 4 says more about each.

## 5. Credentials

Each one is optional, and each is the human's, in their own terminal. Show the human the section of `docs/SETUP.md` named below, with `<repo>`, `<owner>` and `<dev_host>` filled in, and wait. Only a public half or a yes comes back to you.

### The approval key

- **What it buys:** a signed accept. `tools/prism/agent-run close <id>` signs with it, in the human's terminal, then pushes.
- **The human's terminal:** `docs/SETUP.md` "The approval key", its first block, which makes the key, with a passphrase, only if `~/.ssh/prism_approval` is not there yet. If it already exists, the block keeps it: the human skips making one, checks the pair with that section's check, runs the check again on `NOT checked` (a mistyped passphrase gives it), and stops there, changing nothing, if it says stop. A key that may be exposed is replaced first, as that section says, never reused. Then `cut -d' ' -f1,2 ~/.ssh/prism_approval.pub` prints the public half, one line, which the human pastes to you. You never check whether the key exists: the human runs the block, and one key serves every copy on the host.
- **Yours:** put that line in `approval_key`, set `confirmed = false`, and run `make init` again to show it, then with `confirmed = true`. The first push carries it, and the runner reads it only from the upstream ref.
- **Without it,** no accept can be signed: `make agents-check` warns that a push refuses, so the human reviews and pushes by hand and stamps `docs/ROADMAP.md` and the ledger by hand.

### The read-only fetch key

- **What it buys:** `ORCHESTRATOR.md` Step 2's fetch, from an agent's shell where nobody can type a passphrase. A public repository needs none: it fetches over https.
- **The human's terminal:** `docs/SETUP.md` "The read-only fetch key": the key with no passphrase, its public half as a deploy key with **Allow write access** unticked, and the `Host prism-fetch-<repo>` block. Its checks wait for step 7, after the first push.
- **Yours:** with `fetch_key = true`, `make init` has set the URLs. In step 7, after the first push, you run `agent-run.py fetch` once.
- **Without it,** a private repository's fetch fails without a terminal: `agent-run.py fetch` says so, and the loop goes on, because the push inside `agent-run close` has a lease that refuses a moved upstream. The human fetches by hand.

### The push key

- **What it buys:** pushes through a key that reaches only this repository.
- **The human's terminal:** `docs/SETUP.md` "The push credential": the key with a passphrase, its public half as a deploy key with **Allow write access** ticked, and the `Host prism-push-<repo>` block.
- **Yours:** with `push_key = true`, `make init` has set the push URL to that alias.
- **Without it,** pushes go through the human's own GitHub key, the one from `docs/SETUP.md` step 3, given its passphrase there. With no write credential on this host at all, `close` stops at its push, and the human pushes from wherever they hold one.

### The read-only CI token

- **What it buys:** `agent-run.py ci <id>` reads whether the verify workflow passed for a pushed commit.
- **The human's terminal:** `docs/SETUP.md` "The read-only CI token": a fine-grained token for this repository only, Actions read-only, with an expiry, saved with mode 600 in `~/.config/prism/<repo>-ci-read`.
- **Yours:** nothing. You never read that file.
- **Without it,** `agent-run.py ci` exits 3, no read-only CI token, and the human reads the workflow's result on GitHub. A remote not on GitHub needs none: `ci` exits 6, no CI to read, before it looks for a token.

## 6. Check and commit

```sh
make doctor
git add -A
make verify
```

`make doctor` names any tool still missing. `make verify` must end with `verify: OK - all 11 stages exited 0`. If a stage fails, fix the cause; never bypass it. Then commit, which runs the gate again through the hook, and run the two after-commit commands:

```sh
git commit -m "Start the project from the PRISM base repo"
make deploy
make graph-refresh
```

## 7. After the first push

The first push is the human's, in their own terminal:

```sh
git push -u origin HEAD
```

It carries `tools/prism/approvers`, so a signed accept can verify only after it. Once the human says it is done, run the fetch, from your shell:

```sh
.venv/bin/python -I -B -S tools/prism/agent-run.py fetch
```

Exit 0 means the fetch works with no terminal. Exit 5 means it did not finish: say so, with the reason it prints, and go on. A public repository fetches over https; a private one needs the read-only fetch key from step 5. With `fetch_key = true`, the human then runs the dry-run push through the fetch alias in their own terminal, and it must be **refused**, which proves the key cannot write:

```sh
git push --dry-run git@prism-fetch-<repo>:<owner>/<repo>.git HEAD:refs/heads/prism-read-only-check
```

## 8. Next

Tell the human that the install is done, and to start a fresh agent session and say: read ORCHESTRATOR.md.

The by-hand rename, for a copy that cannot run `make init`, is `docs/DOWNSTREAM.md` "Rename a copy".
