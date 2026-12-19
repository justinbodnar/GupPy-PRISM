# Install

The first run of a new copy of this base repo. `README.md` "Before you start" lists what the host needs first. Then, as a regular user, clone this repository into a folder with your project's name, start an agent in that folder, and tell it: read INSTALL.md.

The agent checks the host, asks you a few questions in chat, writes your answers to a file, runs `make init`, and walks you through the rest. Each step that needs root, and every key, token and passphrase step, is yours, in your own terminal: the agent never reads, lists or writes `~/.ssh`, and never holds a passphrase or a token. ADR-0034 records why.

## For the agent

Follow this file in order, from the checkout's root. Run each command exactly as written.

- **You never read, list or write `~/.ssh`,** never run `ssh-keygen`, `ssh` or `git push` yourself, never ask for, hold or type a passphrase, never run ssh-add, and never read a token file. Each such step is the human's: show them the command, with `<repo>` and `<owner>` filled in, and wait until they say it is done.
- **You never run anything as root or with `sudo`.** A step that needs root is the human's, in a root shell of their own: show them the command and wait.
- **Ask before you write outside this checkout.** Step 0's per-user installs write under the home directory: name each one, and run it only after the human says yes.
- **`agent-run.py fetch` is the one exception, and it is pre-approved.** It runs git's `ssh` with the read-only fetch key, never prompts and never pushes, as `ORCHESTRATOR.md` Step 2 does. You run it once, in step 7.
- **Ask only the questions in step 1.** `make init` derives every other value, shows it with its source before it writes anything, and writes nothing until the human agrees.
- **Do not edit `docs/ROADMAP.md`.** `make init` drafts it from the human's own words, and after that only the human edits it (ADR-0030).
- **Nothing in this file starts a paid agent run.** Paid work starts with `ORCHESTRATOR.md`, after step 8, which explains the spending limits first.

## 0. Check the host

Fix everything this step names before step 1, so nothing fails halfway through.

```sh
id -u
make doctor
```

- **`id -u` prints `0`, or `make doctor` says `running as root`:** stop. Every step here runs as a regular user. The human makes one and starts again as it (`docs/SETUP.md` Step 1).
- **A line whose fix starts `sudo apt-get`** is a system package, so it is the human's. Show them the line. In a container where they are root and have no `sudo`, they run it without `sudo` (`docs/SETUP.md` Step 1).
- **A line for `gitleaks`, `uv` or `markdownlint-cli2`** prints the fix from `docs/SETUP.md` Step 2: a pinned, checksum-checked block that installs under the home directory and needs no root. Ask the human, then run that block exactly as SETUP.md gives it.
- **A line for the hooks, `.venv` or the graph tool** is expected in a fresh clone. Steps 0 and 4 fix it.

Then check that this shell finds the per-user tools by name, because step 4 runs `uv` by name:

```sh
command -v uv
```

If it prints nothing, `~/.local/bin` is not on `PATH`. The human runs the PATH block in `docs/SETUP.md` Step 2 in their own terminal, ends this session, logs in again so the new `PATH` applies, starts the agent from the checkout again, and tells it to read INSTALL.md from the start.

Then install this checkout's tools and check the sandbox:

```sh
make dev
make agents-check
```

- **The first `agents-check` line must say `enforcement overlay`.** At any other level, implement refuses on this host, and `agent-run start` refuses before any planner is paid for (ADR-0058). Stop and show the human `docs/SETUP.md` "The agent runner", which says what each level needs, a container included.
- **A `FAIL` line** names what to fix: an agent that is not installed or not logged in, a self-test requirement that is missing, or an open agent server. Logging in is the human's, in their own terminal.
- **A `WARN` line about the approval key** is expected now: step 5 covers it.
- **A `WARN` line about `~/pw-e2e`** is the browser build the e2e self-test needs. Step 8 says when a project needs it.

## 1. Ask the questions

Ask these in one message, with the defaults shown, and wait for the answers. Each answer's key in the answers file is in brackets.

1. **The project's name** (`repo`): letters, digits, `.`, `_` and `-`. The folder must have the same name, or `make init` says how to rename it.
2. **Local-only or hosted** (`remote`):
   - **Local-only:** `remote = "local"`. The project's remote is a bare repository on this host, `~/git/<repo>.git`, which the human creates in step 7. It needs no GitHub account and has no CI. `visibility`, `fetch_key` and `push_key` can be left out: `make init` uses `"private"`, `false` and `false`.
   - **Hosted on GitHub:** a repository on GitHub named `<repo>`: the copy made with **Use this template**, or a new, empty one, with no README, license or `.gitignore`. Its address as GitHub shows it, `git@github.com:<owner>/<repo>.git` or `https://github.com/<owner>/<repo>`, and whether it is public or private (`visibility`).
   - **On another host:** `[user@]host:path`, `ssh://`, `https://`, `file://` or an absolute path, ending in the repository's name and holding no password or token. For one, `fetch_key` and `push_key` must be `false`, init sets it as given with no `pushurl`, and `agent-run ci` reports "no CI to read" (exit 6), so it needs no CI token (`docs/DOWNSTREAM.md`).
3. **The fixed developer** (`developer_agent`, `developer_model`, `developer_effort`): the installed agent, model and effort that writes the code. The default is the template's `[developer]` in `tools/prism/agents.toml`. Only the human chooses it. **And the fixed reviewer** (`reviewer_agent`, with `reviewer_model` and `reviewer_effort` if the human wants other than the agent's first in `tools/prism/agents.toml`): the installed agent that reviews every commit before its self-tests and `make deploy` (ADR-0036, ADR-0041). The default is `claude-code` when it is installed, else one drawn at random from the installed agents that can review; the template `make init` prints already holds it, so the answer never changes between runs. `none` is refused, because the review is on by default in every cycle: only the human, typing the approval code with `-off`, switches it off, for that one session. Claude Code reviews with its `/code-review` and Codex with `codex exec review`. A Codex reviewer has no dollar cap, only its 1800-second limit, and `codex exec review` has not been measured against a real Codex.
4. **The ROADMAP** (`roadmap`): what to build, one line per session, in order. Write each line as the outcome wanted, not how to build it, and without a `Session <n> -` prefix, which init adds. `[]` means no ROADMAP: each session's scope is then the human's request in chat (ADR-0027).
5. **The credentials**, each optional ([Credentials](#5-credentials) says what each buys and what is lost without it):
   - the approval key's public half (`approval_key`), or none for now;
   - for a private repository on GitHub, whether to make the read-only fetch key (`fetch_key`);
   - for a repository on GitHub, whether pushes get a key of their own (`push_key`), or use the human's own GitHub key.

   A local-only project asks only about the approval key.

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

`make init` with no answers file prints the template and fails. Copy the template into `.prism/init-answers.toml` (create `.prism/` first; it is gitignored) and fill it in from the answers. A local-only project, for example:

```toml
repo = "<repo>"
remote = "local"
developer_agent = "claude-code"
developer_model = "claude-opus-5-5"
developer_effort = "xhigh"
reviewer_agent = "claude-code"
roadmap = ["Model the data", "Add a command line"]
approval_key = ""
confirmed = false
```

A hosted one names its remote and the three keys a local-only one leaves out:

```toml
remote = "git@github.com:<owner>/<repo>.git"
visibility = "private"
fetch_key = true
push_key = false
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
5. Writes the module's ADR, `proposed`, which supersedes ADR-0001, and both Index rows. Step 8 has the human accept it.
6. Starts `ledger/<repo>.md` with a one-line title. The inherited ledger file stays as it is.
7. Drafts `docs/ROADMAP.md` from `roadmap`, or removes it for `[]`. Once a draft is committed, it never touches the file again.
8. Sets `[developer]` and `[reviewer]` in `tools/prism/agents.toml`. The reviewer gets `timeout_s = 1800` and `max_budget_usd = 10.0`, or `0.0`, which means no dollar cap, for an agent with no cost cap of its own. It warns when the named reviewer is not installed here, and refuses when no agent that can review is.
9. Rewrites `tools/prism/approvers` to its header and the human's line. The template ships with no key, and any key already in the file is removed, so only this copy's owner can sign its accepts. Add the approval key through `approval_key`: a line added any other way is removed the next time `make init` runs.
10. Sets the origin remote: `remote.origin.pushurl` first, then `remote.origin.url`. A public repository fetches over https, and a private one with `fetch_key = true` through `Host prism-fetch-<repo>`. A local-only or other-host remote is set as `remote.origin.url` alone, and a `pushurl` left from before is removed.

It never runs `uv lock`, fetches, pushes or touches `~/.ssh`, it reaches no network, and it writes nothing outside the checkout: the local-only remote is the human's to create, in step 7.

## 4. Lock and install

```sh
uv lock
make dev
make hooks
make agents-check
make graph-install
make graph-refresh
```

`uv lock` re-locks the renamed project, and it needs the network. `make dev` syncs `.venv`, `make hooks` makes every commit run the gate, and `make agents-check` shows which agents are installed and logged in, and the sandbox level again. The graph tool is what `AGENTS.md` navigates with. `docs/SETUP.md` step 4 says more about each.

## 5. Credentials

Each one is optional, and each is the human's, in their own terminal. Show the human the section of `docs/SETUP.md` named below, with `<repo>`, `<owner>` and `<dev_host>` filled in, and wait. Only a public half or a yes comes back to you. A local-only project needs only the approval key, and can do without it.

### The approval key

- **What it buys:** a signed accept. `tools/prism/agent-run close <id>` signs with it, in the human's terminal, then pushes.
- **The human's terminal:** `docs/SETUP.md` "The approval key", its first block, which makes the key, with a passphrase, only if `~/.ssh/prism_approval` is not there yet. If it already exists, the block keeps it: the human skips making one, checks the pair with that section's check, runs the check again on `NOT checked` (a mistyped passphrase gives it), and stops there, changing nothing, if it says stop. A key that may be exposed is replaced first, as that section says, never reused. Then `cut -d' ' -f1,2 ~/.ssh/prism_approval.pub` prints the public half, one line, which the human pastes to you. You never check whether the key exists: the human runs the block, and one key serves every copy on the host.
- **Yours:** put that line in `approval_key`, set `confirmed = false`, and run `make init` again to show it, then with `confirmed = true`. The first push carries it, and the runner reads it only from the upstream ref.
- **Without it,** no accept can be signed: `make agents-check` warns that a push refuses. Each cycle still finishes, as step 8 "Without an approval key" says: an autonomous run commits its own ROADMAP stamp and ledger line, or the human reviews, pushes and stamps `docs/ROADMAP.md` by hand, and that cycle gets no ledger line, which only the runner writes.

### The read-only fetch key

- **What it buys:** `ORCHESTRATOR.md` Step 2's fetch, from an agent's shell where nobody can type a passphrase. A public repository needs none: it fetches over https. Neither does a local-only one, whose fetch reads a folder on this host.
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
- **Without it,** `agent-run.py ci` exits 3, no read-only CI token, and the human reads the workflow's result on GitHub. A remote not on GitHub, a local-only one included, needs none: `ci` exits 6, no CI to read, before it looks for a token.

## 6. Check and commit

```sh
make doctor
git add -A
make verify
```

`make doctor` must end `doctor: OK`. `make verify` must end with `verify: OK - all 11 stages exited 0`. If a stage fails, fix the cause; never bypass it. Then commit, which runs the gate again through the hook, and run the two after-commit commands:

```sh
git commit -m "Start the project from the PRISM base repo"
make deploy
make graph-refresh
```

## 7. After the first push

A local-only project's remote does not exist yet. The human creates it first, in their own terminal, with the path `make init` showed for `remote`:

```sh
git init --bare ~/git/<repo>.git
```

The first push is the human's, in their own terminal:

```sh
git push -u origin HEAD
```

It carries `tools/prism/approvers`, so a signed accept can verify only after it. Once the human says it is done, run the fetch, from your shell:

```sh
.venv/bin/python -I -B -S tools/prism/agent-run.py fetch
```

Exit 0 means the fetch works with no terminal. Exit 5 means it did not finish: say so, with the reason it prints, and go on. A local-only project fetches from its folder, and a public repository over https; a private one needs the read-only fetch key from step 5. With `fetch_key = true`, the human then runs the dry-run push through the fetch alias in their own terminal, and it must be **refused**, which proves the key cannot write:

```sh
git push --dry-run git@prism-fetch-<repo>:<owner>/<repo>.git HEAD:refs/heads/prism-read-only-check
```

## 8. Next

The install is done. Three things come before the first feature; tell the human each one.

### Accept the module ADR

`make init` wrote the module's ADR, the one `docs/adr/<adr_namespace>-0001-*-module.md` file, as `proposed`. Until the human accepts it, no accepted ADR governs the module, so a feature cycle's planners must propose one again, and an autonomous run never accepts an ADR. The human reads it, and if they agree, accepts it by hand: in that file, `status: proposed` becomes `status: accepted` and `- **Status:** Proposed` becomes `- **Status:** Accepted`, and its row in `docs/adr/README.md` ends `| Accepted |` instead of `| Proposed |`. Nothing else in it may change, then or later (`docs/adr/README.md` "Approval"). Then:

```sh
git add -A
make verify
git commit -m "Accept the module ADR"
```

The human pushes it, as in step 7. With an approval key, the first cycle can accept it instead, through `close-draft --adr-accept <adr_namespace>-0001` and the human's signed close.

### Spending

Paid work starts with `ORCHESTRATOR.md`. Four bounds apply, and the human should know them before the first cycle:

- **Each agent run** has a time limit and, for an agent with a cost cap of its own, a dollar cap: `max_budget_usd` in `tools/prism/agents.toml`. In the template that is $10 a planner, $50 a developer attempt, $10 a review and $5 for the judge. Codex and OpenCode have no cost cap, so only their time limits bound them.
- **Each cycle:** the approval screen prints the cycle's worst case before the human approves implementing it: $700 with the template's table (5 developer attempts and their reviews), plus the planners, which run before it.
- **All runs together** (the guard, ADR-0056): `tools/prism/guard.toml` stops new agent runs past $150 or 40 runs in one session, $400 or 8 items in one autonomous run, and $300 or 150 runs in any 24 hours on this host, across every copy here. An agent with no cost cap counts at an assumed cost per run. `tools/prism/agent-run guard status` prints the limits and the day's use.
- **This session:** none of these bounds the agent the human talks to, which runs the loop. Only a spend limit at the model vendor does. The human should set one before the first cycle (`docs/SETUP.md` "Optional hardening").

### The browser build

A project with no browser UI (`tools/prism/e2e.toml` says `ui = false`, as a new copy does) needs no browser for `make verify`. One self-test still does: the e2e one, which runs only when a change selects it, such as one that edits the `Makefile`, `pyproject.toml` or `uv.lock`; adding a dependency does. Without the build, such a change's self-test is recorded as not run, and its accept waits until it runs. Install it before that cycle, with the human's approval, as `docs/SETUP.md` "Optional: the e2e browser build" says, and its launch check must print `OK`. A project with `ui = true` needs it for every commit.

### Without an approval key

A cycle closes with `tools/prism/agent-run close <id>`, which needs the approval key. Without one, the human chooses either:

- **An autonomous run:** they ask for one in their own words, such as "finish ROADMAP item 1.01 on your own". Its plan is approved, and its ROADMAP stamp and ledger line committed, with no key (`ORCHESTRATOR.md` "An autonomous run"). The human reviews the commits and pushes them with `git push`.
- **A cycle closed by hand:** the human reviews the commit, pushes it, and stamps its `docs/ROADMAP.md` line `Completed <M/D/YYYY>` by hand. It gets no ledger line, which only the runner writes.

### Start

Tell the human to start a fresh agent session and say: read ORCHESTRATOR.md.

The by-hand rename, for a copy that cannot run `make init`, is `docs/DOWNSTREAM.md` "Rename a copy".
