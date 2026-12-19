# Dev-host setup

How to take a machine from nothing to a working dev host for this repository: `make doctor` all OK, `make verify` green, `make deploy` OK and a graph query answering. Follow it top to bottom. At any point, `make doctor` says what is still missing and prints the command that fixes it.

Use this for a new dev host, for a copy of this repo on a new machine, or to recover after a wipe. Add a fix here when you hit a problem it does not cover.

- `PRISM.md` "Where the dev environment runs" explains the model: one Linux host, reached over SSH.
- `docs/DOWNSTREAM.md` covers renaming a copy and what changes when a project moves. This file covers what any host needs.
- `<repo>`, `<dev_host>` and `<dev_checkout>` stand for the keys of those names in `tools/prism/project.toml`. Replace them before you run a command.

**Supported platform:** Ubuntu 26.04 LTS on x86_64, which is where every command here was measured. The install blocks and the graph bundle are linux-x64 only (ADR-0015). On another distro, install the same tools with its package manager. On another architecture there is no ready path yet.

**Root and the regular user.** Step 1 is the only step that needs root. Everything after it runs as one regular user, who owns the checkout and starts the agent. `make doctor` fails under root: root would install every per-user tool under `/root`, the sandbox's read-only binds do not hold against it, and it voids the guard's root layer (ADR-0058).

## What a host needs

"Repo" means this repository pins the version and a stage or target rejects any other. "OS" means whatever the OS ships, with a floor where one exists.

| Tool | Needed by | Version and where the pin lives | Pinned by | Installed by |
|---|---|---|---|---|
| git | Most stages, the hook, the graph wrapper, every self-test | At least `DOCTOR_GIT_MIN` in the `Makefile`, for `GIT_ATTR_SOURCE` (ADR-0009) | OS, floor | Step 1 |
| GNU make | Every target | ADR-0012 measured 4.4.1 | OS | Step 1 |
| python3 | `make dev`, `make doctor` | At least `requires-python` in `pyproject.toml` | OS, floor | Step 1 |
| node | markdownlint-cli2, npm | At least `DOCTOR_NODE_MIN` in the `Makefile` | OS, floor | Step 1 |
| npm | `make graph-install`, the markdownlint-cli2 install | None | OS | Step 1 |
| curl, ca-certificates | The install blocks; the CA store also serves the `audit` stage | None | OS | Step 1 |
| strace, bwrap | The security, e2e, deploy, graph, doctor and agent-run self-tests; bwrap also enforces `tools/prism/agent-run.py` | None | OS | Step 1 |
| ripgrep | Agents and the full-repo grep ritual; no target runs it | None | OS | Step 1 |
| ssh | Cloning and pushing; no target runs it | None | OS | Step 1 |
| gitleaks | `secrets`, `secrets-history` | `GITLEAKS_VERSION` in the `Makefile` | Repo, with checksum | Step 2 |
| uv | `make dev`, `audit` | `UV_VERSION` in the `Makefile` | Repo, with checksum | Step 2 |
| markdownlint-cli2 | `markdown` | `MARKDOWNLINT_VERSION` in the `Makefile` | Repo, with checksum on the top package | Step 2 |
| ruff, import-linter, mypy, pytest, coverage.py, pip-audit, bandit, semgrep, playwright | `cs`, `imports`, `types`, `test`, `audit`, `security-gate`, `e2e` | `*_VERSION` in the `Makefile`, the `dev` extra in `pyproject.toml`, hashes in `uv.lock` | Repo, with hashes | `make dev` |
| The code-graph bundle | Graph queries, the graph self-test | `tools/prism/graph-tool/package.json`, sha512 in its lock | Repo, with hash | `make graph-install` |
| Chromium headless shell | The `e2e` stage when `tools/prism/e2e.toml` says `ui = true`; the e2e self-test | The locked playwright wheel's revision; a sha256 in `e2e.toml` once activated | Repo; the first download is unhashed | [Optional](#optional-the-e2e-browser-build) |
| Base utilities: sed, grep, awk, find, sort, tar, gzip, sha256sum, sha512sum, timeout, setsid, flock, base64, od, cmp, ps and the rest of coreutils | Stages, self-tests, the install blocks | None | OS | Any Ubuntu image |
| tmux, openssh-server | Optional: persistent sessions, inbound SSH | None | OS | Step 1, optional |
| An agent CLI | Dev sessions; no gate | None: vendor-current | Nobody | [The agent](#the-agent) |

## Step 1: system packages

This is the only step that needs root. On a host where you log in as a regular user with sudo:

```sh
sudo apt-get update
sudo apt-get install -y git make python3 nodejs npm curl ca-certificates ripgrep strace bubblewrap openssh-client
```

Optional: `tmux` for sessions that survive a dropped connection, and `openssh-server` if the host does not already accept SSH.

### In a container

The maintainers' Docker Desktop trial of the previous release reached the runner's `overlay` level with two `docker run` settings. They are still to be verified with this release, so treat them as a starting point and let `make agents-check` decide. The commands below come in three numbered blocks, one for each place they run, and name the container `devbox` and the regular user `dev`; any names work if you change them everywhere.

- **`--security-opt seccomp=unconfined`:** Docker Desktop required it. It turns off Docker's system-call filter for this container, so the container is less isolated from the machine that runs it.
- **A named volume at `/tmp`:** the runner's overlays and the gates' temp folders live in `/tmp`, and an overlay has no size cap of its own. In that trial, writable overlays worked on a named volume, while a 2 GB `--tmpfs /tmp` filled up and caused cascading failures. A named volume is not unlimited either: it uses the disk space Docker has available, which on Docker Desktop is its virtual disk.
- **Both are fixed when the container is created.** Restarting it, with `docker restart` or a stop and a start, keeps the settings it was created with and applies no new one. To change either, remove the container with `docker rm -f devbox` in PowerShell, then run block 1's `docker run` line again with the new settings. That discards everything in the container outside the volume: the regular user, the clone and the per-user tools.

**1. In Windows PowerShell, on your machine,** with Docker Desktop running. Use a PowerShell window, not the PowerShell ISE, which cannot run an interactive shell. Each command is one line with nothing PowerShell 5.1 treats as special, so it pastes as is, and the same lines work in a Linux or macOS shell. `ubuntu:26.04` is the platform `README.md` names, on an x86_64 machine:

```powershell
docker volume create devbox-tmp
docker run -it --name devbox --security-opt seccomp=unconfined -v devbox-tmp:/tmp ubuntu:26.04 bash
```

**2. As root, inside the new container.** `docker run` leaves you in a root shell, where `sudo` is usually not installed, so the system packages go in without it. Then make the regular user and switch to it with a login shell, which reads `~/.profile`:

```sh
apt-get update
apt-get install -y git make python3 nodejs npm curl ca-certificates ripgrep strace bubblewrap openssh-client
useradd --create-home --shell /bin/bash dev
su - dev
```

**3. As the regular user, `dev`.** Everything after this step runs as `dev`, never as root, and the repository is cloned under `/home/dev`. To open this shell again later, run these in PowerShell:

```powershell
docker start devbox
docker exec -it -u dev -w /home/dev devbox bash -l
```

`docker start` brings back a stopped container, for example after you leave its first shell, and does nothing to a running one. The user needs no sudo: a later root step, such as the browser's system libraries, runs in a root shell of its own, which `docker exec -it -u root devbox bash` opens from PowerShell.

## Step 2: per-user tools

No sudo. Each block pins a version, stops on a checksum mismatch and removes its temp dir. If a checksum does not match, do not install the file: fetch it again, and tell a human if it still fails.

**`PATH`.** The stages find these tools without it: each also looks in `~/.local/bin` and `~/.npm-global/bin`. You need both on `PATH` to run a tool by name, as `INSTALL.md` runs `uv lock`, and to start an agent CLI installed there. Ubuntu's `~/.profile` adds `~/.local/bin` only if it exists when you log in, so make both now, and add them for every login:

```sh
mkdir -p "$HOME/.local/bin" "$HOME/.npm-global/bin"
line='export PATH="$HOME/.local/bin:$HOME/.npm-global/bin:$PATH"'
grep -qxF "$line" "$HOME/.profile" 2>/dev/null || printf '%s\n' "$line" >>"$HOME/.profile"
```

Then log in again, or run `. ~/.profile`, and start the agent from that shell: an agent keeps the `PATH` it started with.

**gitleaks.** The tarball's hash is the one in the release's `checksums.txt`; the second is the binary inside it (ADR-0009).

<!-- doctor-fix: gitleaks -->

```sh
( set -eu; d="$(mktemp -d)"; trap 'rm -rf -- "$d"' EXIT; cd "$d"
  curl -sSfLO https://github.com/gitleaks/gitleaks/releases/download/v8.30.1/gitleaks_8.30.1_linux_x64.tar.gz
  echo "551f6fc83ea457d62a0d98237cbad105af8d557003051f41f3e7ca7b3f2470eb  gitleaks_8.30.1_linux_x64.tar.gz" | sha256sum -c -
  tar -xzf gitleaks_8.30.1_linux_x64.tar.gz gitleaks
  echo "88f91962aa2f93ac6ab281d553b9e125f5197bbbce38f9f2437f7299c32e5509  gitleaks" | sha256sum -c -
  mkdir -p "$HOME/.local/bin"; install -m 0755 gitleaks "$HOME/.local/bin/gitleaks"
  "$HOME/.local/bin/gitleaks" version )
```

**uv.** The hash is upstream's `uv-x86_64-unknown-linux-gnu.tar.gz.sha256`. CI installs the same version with `pipx install uv==`, which is pinned but unhashed; `pipx` also fetches an unpinned pip, even when given a hash-checked wheel, so this block does not use it (ADR-0017).

<!-- doctor-fix: uv -->

```sh
( set -eu; d="$(mktemp -d)"; trap 'rm -rf -- "$d"' EXIT; cd "$d"
  curl -sSfLO https://github.com/astral-sh/uv/releases/download/0.13.1/uv-x86_64-unknown-linux-gnu.tar.gz
  echo "eadd9d27c134ab5ac1ffd4473b97a741407f3ea238288f03121fc4deddf90220  uv-x86_64-unknown-linux-gnu.tar.gz" | sha256sum -c -
  tar -xzf uv-x86_64-unknown-linux-gnu.tar.gz --strip-components=1 uv-x86_64-unknown-linux-gnu/uv
  mkdir -p "$HOME/.local/bin"; install -m 0755 uv "$HOME/.local/bin/uv"
  "$HOME/.local/bin/uv" --version )
```

**markdownlint-cli2.** The hash is the registry's `dist.integrity`, in hex. It covers the top package only: its deeper npm dependencies float (ADR-0003).

<!-- doctor-fix: markdownlint-cli2 -->

```sh
( set -eu; d="$(mktemp -d)"; trap 'rm -rf -- "$d"' EXIT; cd "$d"
  curl -sSfLO https://registry.npmjs.org/markdownlint-cli2/-/markdownlint-cli2-0.23.3.tgz
  echo "c40af9a3f4c6a42defea513a70a216e1be5e38546b457e6eed5b6369ef62c774402eff2734e77de173240ffd4e5d706da4c709e2e4066e94a8de1bf952a4b8b9  markdownlint-cli2-0.23.3.tgz" | sha512sum -c -
  npm install --global --prefix "$HOME/.npm-global" --ignore-scripts --no-audit --no-fund ./markdownlint-cli2-0.23.3.tgz
  "$HOME/.npm-global/bin/markdownlint-cli2" --help 2>/dev/null | sed -n 1p )
```

## Step 3: git identity and GitHub access

`git commit` exits 128 before the hook runs until an identity is set.

```sh
git config --global user.name "<your name>"
git config --global user.email "<your email>"
```

If the host has no GitHub-authorized SSH key, create one and add its public half to the repository as a deploy key with write access (Settings, Deploy keys):

```sh
ssh-keygen -t ed25519 -f ~/.ssh/github_<repo>_key -C "<repo>@<dev_host>"
cat ~/.ssh/github_<repo>_key.pub
```

Give it a passphrase when `ssh-keygen` asks: this key can push, and without a passphrase any process running as you could push with it, so GitHub's own guidance is to use one ([Generating a new SSH key](https://docs.github.com/en/authentication/connecting-to-github-with-ssh/generating-a-new-ssh-key-and-adding-it-to-the-ssh-agent)).

Then add this to `~/.ssh/config`, and check it with `ssh -T git@github.com`:

```text
Host github.com
  IdentityFile ~/.ssh/github_<repo>_key
  IdentitiesOnly yes
```

## Step 4: clone and per-clone setup

The clone lives at `<dev_checkout>`. Keep the folder's name: it must equal `repo` in `tools/prism/project.toml`, or `make structure` fails. A new copy of the base repo runs [`INSTALL.md`](../INSTALL.md) first: its `make init` renames the copy, and it then runs these commands itself.

```sh
git clone git@github.com:<owner>/<repo>.git <dev_checkout>
cd <dev_checkout>
make hooks
make dev
make graph-install
make graph-refresh
```

- **`make hooks`** points `core.hooksPath` at `.githooks`, so every commit runs `make verify`. Git does not discover hooks in a tracked directory by itself, and `.git/hooks` cannot be committed. The setting is per clone.
- **`make dev`** syncs `.venv` from the hashed `uv.lock`: ruff, import-linter, mypy, pytest, coverage.py, pip-audit, bandit, semgrep and playwright. Most stages also need its `.venv/bin/python`. About 525 MB.
- **`make graph-install`** runs `npm ci` from the sha512 lock in `tools/prism/graph-tool/`. It needs `.venv/bin/python`, so it comes after `make dev`. About 286 MB. Nothing in `make verify` reads the graph.
- **`make graph-refresh`** builds the gitignored `.codegraph/` index. Run it again after a commit that changes Python or YAML.

## Step 5: check it

```sh
make doctor
make verify
make deploy
.venv/bin/python -I -B tools/prism/graph-query.py query greeting --repo <repo>
```

Each should end like this:

```text
doctor: OK - <n> items; not checked: network, graph-index freshness, repo state (make structure)
verify: OK - all 11 stages exited 0
deploy: OK - tools/prism/deploy.toml holds (ADR-0014)
graph: current - <repo>, HEAD <commit> (worktree clean), index built at <commit>, codegraph <version>, <n> nodes
```

For the graph query, only exit 0 is an answer, and that `graph:` line is its first line of output. Query a symbol that exists in your own module if `greeting` is gone.

`make doctor` is read-only: it installs nothing, writes nothing and reaches no network. It prints one line per item, either `OK` or a problem with the exact fix: `MISSING`, `WRONG VERSION`, `WRONG VALUE` or `STALE`. It is on demand, not a `make verify` stage (ADR-0017). Only the `doctor: OK` line proves it ran. Run it as written: it refuses make's flags and `VAR=value`.

## Optional hardening: the guard's root layer

The guard (ADR-0056) bounds an Orchestrator that uses the runner, and detects one that does not. Nothing below is installed by the runner, and each step needs root, so each is the human's choice:

- `sudo chattr +i tools/prism/guard.py tools/prism/guard.toml` makes them immutable to this user, and `sudo chattr +a ~/.local/state/prism-guard/journal.jsonl` makes the journal append-only. Only root or `CAP_LINUX_IMMUTABLE` clears either, so the human clears them before editing or pulling a change to those files.
- A vendor's managed settings, such as Claude Code's `/etc/claude-code/managed-settings.json`, which user and project settings cannot override.
- A workspace spend limit at the vendor, which is the only bound on the Orchestrator's own model spend.
- Branch protection on the remote's default branch.

`.venv/bin/python -I -B -S tools/prism/agent-run.py guard status` reports the posture. It prints `lxd: yes` for a member of the `lxd` group and `passwordless sudo: yes` when `sudo -n true` succeeds: either one lets this user become root, which voids every root-owned layer above, so the guard stays tamper-evident only.

## Optional: the e2e browser build

Two things launch a browser, each from its own build:

- **The `e2e` stage,** on every commit, once `tools/prism/e2e.toml` says `ui = true`. Its build lives in `.venv/ms-playwright`.
- **The e2e self-test,** only when a change selects it, such as one that edits the `Makefile`, `pyproject.toml` or `uv.lock`, as adding a dependency does. Its build lives in `~/pw-e2e`. Without it, `make agents-check` warns, and a change that selects the self-test records it as not run, which blocks that change's accept until it runs (ADR-0058).

The base repo says `ui = false`, so `make doctor` and `make verify` do not ask for a build. Each is an unhashed download from Playwright's CDN, about 120 MiB, so `AGENTS.md` requires a human's approval each time.

For the stage:

```sh
PLAYWRIGHT_BROWSERS_PATH="$PWD/.venv/ms-playwright" .venv/bin/playwright install --only-shell chromium
.venv/bin/python -I -B tools/prism/e2e-check.py launch .venv/bin/playwright .venv/ms-playwright
.venv/bin/python -I -B tools/prism/e2e-check.py digest .venv/bin/playwright .venv/ms-playwright
```

For the self-test:

```sh
PLAYWRIGHT_BROWSERS_PATH="$HOME/pw-e2e" .venv/bin/playwright install --only-shell chromium
.venv/bin/python -I -B tools/prism/e2e-check.py launch .venv/bin/playwright "$HOME/pw-e2e"
```

`launch` starts the build once, headless and offline, and has it render a page. It must print `e2e-check: OK`. `digest` prints the `x86_64 = "<sha256>"` line to record under `[e2e.browser_sha256]`. ADR-0013 lists the other steps of activating the stage. To run the self-test against a build elsewhere: `tools/prism/e2e-gate-test.sh <browsers-dir>`.

**The system libraries.** A minimal host or container lacks some that the browser needs, so `launch` fails and prints what the browser said. `.venv/bin/playwright install-deps --dry-run chromium-headless-shell` prints the `apt-get` command that installs them. Run it in a root shell, then `launch` again.

## The agent

No gate runs an agent and `make doctor` does not check one, so install whichever you use. A dev session needs an agent with a shell and file tools. The figures below for these three come from the copies on the dev host on 2026-11-05. Each is vendor-current and unpinned, unlike the tools in Step 2. This file never pipes a download into a shell (ADR-0017), so a vendor's install script is linked here, not copied: read it before you run it.

**Claude Code.** [Anthropic's setup page](https://code.claude.com/docs/en/setup) recommends the native installer, which updates itself in the background. Use the install command on that page. On the dev host its binary takes 323 MB.

The alternative is npm. It runs a postinstall script and took about 632 MB when measured in Session 1.18.

```sh
npm install --global --prefix "$HOME/.npm-global" --no-audit --no-fund @anthropic-ai/claude-code
```

**Codex.** [OpenAI's CLI page](https://learn.chatgpt.com/docs/codex/cli) gives the standalone installer's command, which was not run here. That page also lists npm, which is what the dev host runs: 436 MB, with no install script in its `package.json`.

```sh
npm install --global --prefix "$HOME/.npm-global" --no-audit --no-fund @openai/codex
```

**OpenCode.** [OpenCode's docs](https://opencode.ai/docs/) call the install script the easiest way, and give its command. The dev host's copy lives under `~/.opencode`, which takes 268 MB. Those docs also list npm. The [registry entry](https://registry.npmjs.org/opencode-ai/latest) shows a postinstall script. This form was not run here.

```sh
npm install --global --prefix "$HOME/.npm-global" --no-audit --no-fund opencode-ai
```

Where they differ, with how each fact is known. "Measured" means on the dev host. "Binary strings, not run" means found in the installed binary without starting a session. The Claude Code column was measured on 2.1.318 and stays as that record. `tested_version` is now 2.1.330, measured for the planner and developer roles only (ADR-0040).

| Fact | Claude Code 2.1.318 | Codex 0.166.0 | OpenCode 1.19.5 |
|---|---|---|---|
| Auto-loads `AGENTS.md` | Yes, whole, when no `CLAUDE.md` exists. Measured (ADR-0021) | Yes, whole. Measured (ADR-0021). OpenAI's guide caps combined instruction files at 32 KiB (`project_doc_max_bytes`; read from a search excerpt, page not fetched, ADR-0021) | Yes, and it wins over `CLAUDE.md` when both exist. [OpenCode's docs](https://opencode.ai/docs/rules/) and binary strings, not run |
| Read-only sub-agent for the locate phase | `Explore`, which does not load `AGENTS.md`. Measured (ADR-0021) | `explorer`, a "read-heavy codebase exploration agent". [OpenAI's docs](https://learn.chatgpt.com/docs/agent-configuration/subagents) and binary strings, not run | `explore`, which "cannot modify files". [OpenCode's docs](https://opencode.ai/docs/agents/) and binary strings, not run |
| New conversation in a session | `/clear`. [Anthropic's docs](https://code.claude.com/docs/en/commands) | `/clear`, or `/new` to keep the terminal view. [OpenAI's docs](https://learn.chatgpt.com/docs/cli/slash-commands) | `/new`, alias `/clear`. [OpenCode's docs](https://opencode.ai/docs/tui/) |
| First sign-in | The first run prompts you. Anthropic's setup page | The first run prompts you (OpenAI's CLI page); `codex login` also exists (`codex --help`) | `/connect` in the TUI (OpenCode's docs); `opencode providers` also exists (`opencode --help`) |
| `make context-stats` | A reader, measured (ADR-0020) | A reader, measured on one session (ADR-0020) | A reader, measured on one session (ADR-0022) |

A `CLAUDE.md` in a checkout hides `AGENTS.md` from Claude Code (ADR-0021), but OpenCode ignores it while `AGENTS.md` exists (its docs), so this repo ships none. Without `~/.config/opencode/AGENTS.md`, OpenCode also reads a host's `~/.claude/CLAUDE.md` (its docs).

**The reviewer.** Every commit is reviewed before its self-tests and `make deploy` by the project's fixed `[reviewer]` in `tools/prism/agents.toml` (ADR-0036, ADR-0041), unless the human typed the approval code with `-off` for that one session, which `make init` sets from `reviewer_agent`: `claude-code` when it is installed, else one drawn at random from the installed agents that can review, and never none. Install it where `implement` runs, inside its `install_paths`, and log it in: otherwise `make agents-check` fails and `implement` refuses before any paid run. Claude Code and Codex can review. Claude Code runs its own `/code-review` under `claude -p`, and Codex runs `codex exec review` on the commit. A Codex reviewer has no dollar cap, because Codex has no cost cap of its own, so only its 1800-second limit bounds it, and `codex exec review` has not been measured against a real Codex. OpenCode and Gemini cannot review here: neither has a transcript path to mask, nor a login check that says anything.

`PRISM.md` "First-time setup" has the daily entry point.

## A self-hosted model

An agent that accepts an OpenAI-compatible endpoint can use a model server you run yourself, so no vendor hosts the model. It needs three values: a base URL ending in `/v1`, the model's name as the server knows it, and an API key if the server requires one. The model must support tool calls, because a dev session runs tools. No gate depends on which model an agent uses.

The example below was measured on the dev host on 2026-11-05, with OpenCode 1.19.5 and llama.cpp's `llama-server` (build 11963), in one session (ADR-0022). No other agent has been run this way, so check its own docs for where the three values go.

**OpenCode.** In `~/.config/opencode/opencode.json`, where `<provider>` is a provider id you choose and `<model>` is the server's name for the model:

```json
{
  "$schema": "https://opencode.ai/config.json",
  "model": "<provider>/<model>",
  "provider": {
    "<provider>": {
      "npm": "@ai-sdk/openai-compatible",
      "name": "<display name>",
      "options": { "baseURL": "http://127.0.0.1:8080/v1" },
      "models": {
        "<model>": {
          "name": "<display name>",
          "tool_call": true,
          "limit": { "context": 32768, "output": 8192 }
        }
      }
    }
  }
}
```

Set `limit.context` to the context size the server gives the model (`--ctx-size`). Then run a session from the checkout:

```sh
opencode run -m <provider>/<model> "Read README.md and reply in one sentence."
```

`make context-stats AGENT=opencode` then reports that session's first-turn load: 13,282 tokens when measured.

**OpenCode's login.** `make agents-check` and `recommend` take it from the providers in that file, not from a CLI (ADR-0040). Every provider's `options.baseURL` must be plain `http` on `127.0.0.1`, `[::1]` or `localhost`, and none may be OpenCode's own server. Then one `GET <baseURL>/models`, with no credential, a 3 s timeout and no redirect followed, is `login ok` on a 200 with a non-empty `data` list, and `login no` when refused or answered 401 or 403. Anything else is `login unknown`, which never counts, including a provider off loopback, which is never asked. Only `baseURL` is read: never `apiKey` or an `{env:...}` value.

**Who can reach the server.** A server bound to 127.0.0.1 serves only that host, and other machines on the LAN cannot reach it. To serve a LAN:

1. Add access control first, because the endpoint otherwise answers anyone who can reach it. `--api-key` or `--api-key-file` requires a key, and a firewall rule limits it to known hosts.
2. Bind an address the LAN can reach, with `llama-server --host <LAN address> --port <port>`.
3. Point each agent's base URL at `http://<LAN address>:<port>/v1`.
4. Protect the traffic, because prompts hold your code and they cross the network in clear over HTTP. Use `--ssl-key-file` and `--ssl-cert-file`, or an SSH tunnel to a server still bound to 127.0.0.1.

Those flags come from `llama-server --help`. They were not run, and no LAN setup has been proven here.

**What to expect,** measured on CPU only:

- **Speed:** the first request took 12 min 20 s, including loading the model. The next two took 35 s and 1 min 45 s, because the server reused its cache.
- **A title request:** OpenCode also asks the same model for a session title, with about 600 prompt tokens, alongside the first request. `make context-stats` does not count it, because OpenCode does not store it.
- **Traffic that still leaves the host:** model requests stay on the host, but OpenCode fetches a model catalog from `models.dev` every 60 minutes. The runner sets `OPENCODE_DISABLE_MODELS_FETCH=1` for every agent it starts, under bubblewrap or not, from `[sandbox] env_set` in `tools/prism/agents.toml` (ADR-0040). The variable comes from the 1.19.5 bundle, not run, and whether OpenCode then skips the fetch is unmeasured.

## The agent runner

`tools/prism/agent-run.py` runs an agent headlessly in a sandbox (ADR-0023, ADR-0024). Run this first. It starts no model session:

```sh
make agents-check
```

- **Bubblewrap.** Step 1 installs it. The runner finds out what it can do by trying, so the level it prints is the one you have: `overlay` with an overlay-capable bubblewrap (0.11.0 or newer; 0.11.1 was measured here), `read-only` without one, and `detect-only` with none or inside another sandbox.
- **`read-only`** cannot implement, because a developer needs an overlay to write to. So `make agents-check` calls it a FAIL, and `start` refuses before any planner runs, unless given `--plan-only` to plan anyway (ADR-0058).
- **In a container,** bubblewrap needs user namespaces, and the overlay level needs an overlay mount inside one. A container's default seccomp and AppArmor profiles can refuse either, and on an Ubuntu host, `kernel.apparmor_restrict_unprivileged_userns = 1` limits user namespaces as well. [In a container](#in-a-container) gives the `docker run` settings that reached `overlay` in the trial of the previous release, still to be verified with this one, and why changing one takes a new container. Run `make agents-check` in each new container: only `enforcement overlay` lets a cycle run.
- **Each self-test's `requires`** gets a line. A missing one that is checked upfront, such as `/usr/bin/ssh-keygen`, is a FAIL, and `start`, approve and implement refuse. The e2e self-test's `~/pw-e2e` is checked only when a change selects that self-test, so it is a WARN ([The e2e browser build](#optional-the-e2e-browser-build)).
- **`detect-only`** refuses every start, unless bubblewrap is truly absent and you sign a waiver with [the approval key](#the-approval-key). A bubblewrap that is present but cannot start gets no waiver. Under one, the developer's writes are detected, not prevented, and its tests and the hook run unsandboxed.
- **An open agent server blocks every start,** because a sandboxed planner can reach loopback and such a server runs tools outside the sandbox. If the check names one, set its password (for OpenCode, `OPENCODE_SERVER_PASSWORD`) or stop it. The runner does neither for you.
- **An agent installed somewhere else** shows as a FAIL. Add its paths to `install_paths` in `tools/prism/agents.toml`.
- **The reviewer** gets its own line: its agent, model and effort, review mode, fallback, level, caps and login. A reviewer that is not installed is a FAIL, because the review is on by default in every cycle ([The agent](#the-agent)).
- **A `.venv` interpreter outside `/usr`,** such as one uv manages, shows as a WARN, because a planner could not run the graph wrapper. Add it to `toolchain` in the same table.
- **Overlays** live under `$TMPDIR/prism-overlay-<uid>/`, or the system temp directory, and each run removes its own. The upper layer has no size cap, so give that directory room. Overlays were measured on tmpfs on the dev host. In the previous release's container trial they worked on a disk-backed named volume at `/tmp`, and a 2 GB tmpfs there filled up ([In a container](#in-a-container)). If another filesystem refuses the overlay, the runner falls back to `read-only` by itself.
- **A login that needs refreshing** can fail inside the sandbox, because each agent's credential file is read-only there, and the run ends `auth_failed`. Refresh it by running the agent outside the sandbox. This was not provoked, so treat it as expected rather than measured.

- **Keep the checkout quiet during a real run.** That includes an editor's swap file: a file appearing or vanishing stops a session, and fails a self-test.

`docs/AGENT-REFERENCE.md` "Agent runner" has the commands, exit codes and statuses. Starting the planners needs no approval: they are read-only and capped, and `start` checks what `draft` bound (ADR-0029). Implementing needs the human's one approval, at `approve SESSION prompt2`, and pushing needs their signature, which `tools/prism/agent-run close <id>` asks for in their own terminal (ADR-0032), as it says there.

## The read-only fetch key

`ORCHESTRATOR.md` Step 2 fetches from an agent's shell, where nobody can type a passphrase. This gives that fetch its own key, which can only read. Pushing still goes through your own key and its passphrase (ADR-0028). Nothing here happens until you run it. On a new copy, `make init` sets the two URLs below from `INSTALL.md`'s answers, push URL first; the key, the deploy key, the `Host` block and the checks stay yours, in your own terminal (ADR-0034).

**A public repository needs no key.** Fetch anonymously, and keep pushing with your own:

```sh
git remote set-url --push origin git@github.com:<owner>/<repo>.git
git remote set-url origin https://github.com/<owner>/<repo>.git
```

**A private repository needs one deploy key per repository and host.** Create it with no passphrase, because nothing could type one:

```sh
ssh-keygen -t ed25519 -N '' -f ~/.ssh/prism_fetch_<repo> -C "<repo>-fetch@<dev_host>"
cat ~/.ssh/prism_fetch_<repo>.pub
```

Add the public half to the repository (Settings, Deploy keys), and leave **Allow write access** unticked. Then add this to `~/.ssh/config`. It adds no host key, so GitHub's must already be known, as [Step 3](#step-3-git-identity-and-github-access)'s `ssh -T git@github.com` leaves it:

```text
Host prism-fetch-<repo>
  HostName github.com
  User git
  IdentityFile ~/.ssh/prism_fetch_<repo>
  IdentitiesOnly yes
  BatchMode yes
  ConnectTimeout 10
  ServerAliveInterval 5
  ServerAliveCountMax 3
  StrictHostKeyChecking yes
```

Set the push URL first, then the fetch URL:

```sh
git remote set-url --push origin git@github.com:<owner>/<repo>.git
git remote set-url origin git@prism-fetch-<repo>:<owner>/<repo>.git
```

Check it. The fetch must exit 0, the push URL must be your own, and the dry run must be **refused**, which is what proves the key cannot write:

```sh
.venv/bin/python -I -B -S tools/prism/agent-run.py fetch
git remote get-url --push origin
git push --dry-run git@prism-fetch-<repo>:<owner>/<repo>.git HEAD:refs/heads/prism-read-only-check
```

- **What it can do if misused:** read this one repository, including later commits, from any machine, until you delete the key. The Orchestrator has no sandbox, so it could copy the key off this host. Sandboxed planners, the developer and the gates have no `~/.ssh`.
- **What it cannot do:** push, reach another repository, or approve anything. The approval key below is separate.
- **To revoke it,** delete it in Settings, Deploy keys. A deploy key never expires, so delete the key of any host you retire. To replace one, repeat these steps with a new file.
- **Without it,** `agent-run.py fetch` stops at its time limit at the latest and says why, and the loop goes on, because the push inside `close` has a lease that refuses a moved upstream.
- **On another git host,** look for its read-only deploy key. The URL split and the checks are the same.

## The approval key

The push happens only after an accept signed with this key (ADR-0026). `tools/prism/agent-run close <id>` shows you the accept with `/bin/cat`, then asks for this key's passphrase (ADR-0032). `close` always signs with `~/.ssh/prism_approval`, so one key on a host serves every copy there. Make it once, in your own terminal, and keep it: on a host that already has it, the block below keeps it. `ssh-keygen` comes with `openssh-client`. The agent never runs any of this.

<!-- approval-key: make -->
```sh
k=~/.ssh/prism_approval
if [ -L "$k" ] || [ -L "$k.pub" ]; then
  echo "$k or $k.pub is a symlink: stop, and change nothing"
elif [ -e "$k" ] && [ -e "$k.pub" ]; then
  echo "$k already exists: keep it, and check the pair below"
elif [ -e "$k" ]; then
  echo "$k already exists, with no public half: keep it, and make the half below"
elif [ -e "$k.pub" ]; then
  echo "$k.pub exists with no private half: stop, and change nothing"
else
  ssh-keygen -t ed25519 -a 100 -f "$k" -C prism-approval
fi
```

It runs `ssh-keygen` only when neither half exists and neither is a symlink, so it never overwrites a key and never relies on `ssh-keygen`'s own question before it does.

**Before you reuse a key that already exists, check the pair.** `ssh-keygen -y` asks for the key's passphrase and prints the public half the private key holds, and this compares it with the key fields of the `.pub`:

<!-- approval-key: check -->
```sh
k=~/.ssh/prism_approval
if [ -L "$k" ] || [ -L "$k.pub" ]; then
  echo "$k or $k.pub is a symlink: stop, and change nothing"
elif [ ! -f "$k" ] || [ ! -f "$k.pub" ]; then
  echo "a half is missing: stop, and change nothing"
elif ! pub="$(ssh-keygen -y -f "$k")" || [ -z "$pub" ]; then
  echo "NOT checked: ssh-keygen could not read $k, so run this check again"
elif [ "$(printf '%s\n' "$pub" | cut -d' ' -f1,2)" = "$(cut -d' ' -f1,2 "$k.pub")" ]; then
  echo "the pair matches: reuse it"
else
  echo "the halves differ: stop, and change nothing"
fi
```

The passphrase is the only barrier, so watch for the prompt: `ssh-keygen -y` must ask for the key's passphrase. If the check answers without asking, the key has no passphrase, and any process that can read the file can sign: replace it, never reuse it.

`NOT checked` says nothing about the pair. A mistyped passphrase gives it, so run the check again. If it comes back, read the line `ssh-keygen` printed above it: `bad permissions` needs `chmod 600 ~/.ssh/prism_approval`, and then the check again.

**With only the private half,** this makes the `.pub` from it, only if no `.pub` is there, and then you run the check:

<!-- approval-key: public-half -->
```sh
k=~/.ssh/prism_approval
if [ -e "$k.pub" ] || [ -L "$k.pub" ]; then
  echo "$k.pub is there already: change nothing"
elif [ -L "$k" ]; then
  echo "$k is a symlink: stop, and change nothing"
elif pub="$(ssh-keygen -y -f "$k")" && [ -n "$pub" ]; then
  printf '%s\n' "$pub" >"$k.pub"
else
  echo "NOT made: ssh-keygen could not read $k, so run this again"
fi
```

On a stop, change nothing, and find out why first. A stop is not by itself a reason to replace a key: behind a symlink, or with halves that differ, the private half can still be the good one, and the line in `tools/prism/approvers` shows which public half is yours. Replace a key when it is exposed, when its private half is gone, or when `ssh-keygen` still cannot read it with the passphrase you know is right. A pair that matches can still be exposed, and an exposed key is replaced, never reused. Never overwrite either half.

**To replace a lost or exposed key,** move what is there aside first. This moves it to a name nothing has, so a key set aside earlier is never in the way, and then looks whether the old key is really gone:

<!-- approval-key: set-aside -->
```sh
k=~/.ssh/prism_approval
old="$k.old-$(date +%Y%m%d-%H%M%S)"
if [ -e "$old" ] || [ -L "$old" ] || [ -e "$old.pub" ] || [ -L "$old.pub" ]; then
  echo "NOT moved: $old is there already, so run this again"
else
  if [ -e "$k" ] || [ -L "$k" ]; then mv -n "$k" "$old"; fi
  if [ -e "$k.pub" ] || [ -L "$k.pub" ]; then mv -n "$k.pub" "$old.pub"; fi
  if [ -e "$k" ] || [ -L "$k" ]; then
    echo "NOT moved: $k is still in place, and close still signs with it: stop"
  elif [ -e "$k.pub" ] || [ -L "$k.pub" ]; then
    if [ -e "$old" ] || [ -L "$old" ]; then mv -n "$old" "$k"; fi
    echo "NOT moved: $k.pub is still in place: stop"
  elif [ -e "$old" ] || [ -L "$old" ] || [ -e "$old.pub" ] || [ -L "$old.pub" ]; then
    echo "moved aside to $old: now make the new key with the first block"
  else
    echo "no key was there: make the new key with the first block"
  fi
fi
```

On `NOT moved`, go no further: an old key still in place is the one `close` signs with, and the check above would still say to reuse it. Otherwise the first block makes the new key. Then, in every copy whose `tools/prism/approvers` lists the old key, delete the old key's line and add the new one's as below. Until that commit is pushed, the copy still trusts the old key, so look, after the push, with the last block here.

To add the key to a copy's approvers by hand:

```sh
printf 'prism-approver namespaces="prism-approval" %s\n' "$(cut -d' ' -f1,2 ~/.ssh/prism_approval.pub)" >> tools/prism/approvers
git add tools/prism/approvers
git commit -m "Add the approval key"
git push
```

After a replacement, run this in each such copy. It looks for every public half set aside above in the approvers file of the upstream, which is the one the runner trusts:

<!-- approval-key: untrusted -->
```sh
if listed="$(git show '@{upstream}:tools/prism/approvers')"; then
  find ~/.ssh -maxdepth 1 -name 'prism_approval.old-*.pub' | while IFS= read -r p; do
    key="$(cut -d' ' -f2 "$p")"
    if [ -z "$key" ]; then
      echo "NOT checked: $p holds no key"
    elif printf '%s\n' "$listed" | grep -F -e "$key" >/dev/null; then
      echo "STILL TRUSTED here: $p, so delete its line and push"
    else
      echo "not trusted here: $p"
    fi
  done
else
  echo "NOT checked: the upstream's approvers file could not be read"
fi
```

`STILL TRUSTED` means an accept signed with the old key still verifies in that copy. With no line at all, no public half was set aside, so compare the file's lines with the new key by eye.

- **Give it a passphrase, and never run `ssh-add` on it.** `ssh-keygen` signs with a key an agent holds, with no prompt, so a key in `ssh-agent` proves nothing. Only the passphrase is a barrier. `close` signs with `SSH_AUTH_SOCK` removed, so it always asks.
- **Push that commit by hand.** The runner reads `tools/prism/approvers` from the upstream ref, never the worktree, so a change cannot approve itself, and it refuses a range that edits the file.
- **One key, every copy that lists it.** Each copy trusts only the keys its own `tools/prism/approvers` lists, and an accept names the repository it was signed for, so a copy refuses one signed for another name. But a key that is exposed can sign for every copy that lists it, so replace it in each of them.
- **It is not your push key.** [The push credential](#the-push-credential) below has its own passphrase, which `close` asks for after this one, once, to push. With the [read-only fetch key](#the-read-only-fetch-key), the Orchestrator's fetch never asks at all.
- **On a new copy,** give `INSTALL.md`'s `approval_key` answer the public half instead of running the `printf`: `make init` rewrites the file from its answers.
- **Without it,** no accept can be signed, and `make agents-check` warns that a push refuses. An autonomous run still commits each item's ROADMAP stamp and ledger line with no key (`ORCHESTRATOR.md`). Otherwise you review and push by hand, and stamp `docs/ROADMAP.md` by hand, and the cycle gets no ledger line, which only the runner writes (`INSTALL.md` step 8).

## The push credential

You close each cycle with one command in your own terminal, `tools/prism/agent-run close <id>` (ADR-0032). It asks for two passphrases there, in turn: the approval key's, to sign, and then the push key's, when `git push` asks for it. Nothing here happens until you do it.

**Never ssh-agent, and never a key without a passphrase.** The Orchestrator and every agent process run as your Unix user on this host. [ssh-agent(1)](https://man.openbsd.org/ssh-agent) warns that its socket "is easily abused by root or another instance of the same user". So a key loaded in `ssh-agent`, or a key file with no passphrase, would let any of them push. The passphrase you type at `close` is the barrier.

What `close` does about it:

- **It pushes in your terminal's own session,** so `ssh` asks you there and nowhere else, and with no terminal it cannot ask at all. `close` refuses to run without one.
- **It shuts out the agent.** It removes `SSH_AUTH_SOCK`, sets `SSH_ASKPASS` and `GIT_ASKPASS` empty and `SSH_ASKPASS_REQUIRE=never`, and runs your `core.sshCommand`, or `ssh`, with `-o IdentityAgent=none -o BatchMode=no -o AddKeysToAgent=no` after it. Options on ssh's command line outrank `~/.ssh/config` ([ssh_config(5)](https://man.openbsd.org/ssh_config)), so a `BatchMode` setting there cannot stop the prompt, and no key is added to an agent. `accept` refuses a `core.sshCommand` that sets one of those three options itself, or that is not one plain command, because the first value of an option wins.
- **It checks offline, before you sign,** that the push URL holds no password, the tracking ref exists and the push is a fast-forward of it. It does not fetch. The push carries `--force-with-lease` on the upstream you signed, so the remote refuses it if its branch has moved since, and nothing is forced.
- **It cannot check that a key has a passphrase.** It never reads, loads or tests a private key: that part is yours.

**The push key.** Push with the GitHub key from [Step 3](#step-3-git-identity-and-github-access) if it has a passphrase, or give pushes a key of their own, which can reach only this repository. Create it in your own terminal, and give it a passphrase when `ssh-keygen` asks:

```sh
ssh-keygen -t ed25519 -a 100 -f ~/.ssh/prism_push_<repo> -C "<repo>-push@<dev_host>"
cat ~/.ssh/prism_push_<repo>.pub
```

- **Never run `ssh-add` on it,** and never remove its passphrase.
- **Never the approval key.** The push key must not be `~/.ssh/prism_approval` or share its passphrase.
- **Add the public half** to the repository (Settings, Deploy keys) and tick **Allow write access**. [GitHub's page](https://docs.github.com/en/authentication/connecting-to-github-with-ssh/managing-deploy-keys) says such a key can do what a collaborator can, and that a deploy key never expires.
- **Route pushes through it** with a `Host` alias in `~/.ssh/config`, then set only the push URL:

```text
Host prism-push-<repo>
  HostName github.com
  User git
  IdentityFile ~/.ssh/prism_push_<repo>
  IdentitiesOnly yes
  IdentityAgent none
  ConnectTimeout 10
  StrictHostKeyChecking yes
```

```sh
git config remote.origin.pushurl git@prism-push-<repo>:<owner>/<repo>.git
```

- **A wrong passphrase** stops `close` at push. The signature and the bookkeeping commit stand, and the same command again asks only for the push key's passphrase.
- **A branch that moved** since you signed stops `close` at push with nothing forced, and the signature is void. After a fetch, `close` refuses to write a new accept for a push that would need a force.
- **To revoke it,** delete the key in Settings, Deploy keys, then its file.
- **Without it,** pushes go through your GitHub key from [Step 3](#step-3-git-identity-and-github-access), given its passphrase there. With no write credential on this host at all, `close` stops at its push, and you push from wherever you hold one.

## The read-only CI token

`agent-run.py ci <id>` asks GitHub whether the verify workflow passed for the pushed commit. It needs a token that can only read Actions, and it reads that token from a file you create. Nothing here happens until you run it.

1. In GitHub, Settings, Developer settings, Fine-grained personal access tokens, create a token. Set **Repository access** to **Only select repositories** and choose this one. Under Repository permissions set **Actions** to **Read-only**, and nothing else. Give it an expiry.
2. Save it as one line in `~/.config/prism/<repo>-ci-read`, where `<repo>` is this checkout's directory name. Create the file with its mode first, then paste the token into it with an editor:

   ```sh
   mkdir -p ~/.config/prism
   install -m 600 /dev/null ~/.config/prism/<repo>-ci-read
   ```

   (`umask 077` before creating it does the same.) `ci` refuses any other mode and any other owner.

- **Where the token goes:** only into the `Authorization` header of one request, `GET https://api.github.com/repos/<owner>/<repo>/actions/runs?head_sha=<sha>`, never into argv, the environment, a log or the session. The [endpoint](https://docs.github.com/en/rest/actions/workflow-runs) takes `head_sha`, and GitHub's [permission table](https://docs.github.com/en/rest/authentication/permissions-required-for-fine-grained-personal-access-tokens) lists it under Actions, read.
- **Never in a sandbox.** `HOME` is a tmpfs there, so the file is not bound in.
- **What counts:** only runs of `.github/workflows/verify.yml` for the exact pushed tip SHA. For a session you closed and pushed by hand, that is its `Bookkeeping for session <id>` commit, which `ci` finds at your remote-tracking ref with no fetch; push it as the tip, or it may get no run and stay pending (ADR-0031). For a session you pushed by hand with no bookkeeping commit, `ci` asks for its commit, then each later commit to the tip, at most 50, and reads the first that has a run, saying `(pushed by hand, contains <commit>)` (ADR-0040).
- **Exit codes:** `0` green, `3` no token or a token file it cannot use, `4` pending (including no run yet for that SHA), `5` red, `6` no CI to read (a push URL that is not GitHub, so no token is needed), `7` not tied to a pushed commit, or a GitHub push URL in a form ci does not read, `8` the CI API could not be read, `9` the session cannot be opened (ADR-0040).
- **To revoke it,** delete the token in GitHub. It stops working at its expiry, so make a new one then.
- **Without it,** `ci` exits 3, no credential, and you read the workflow's result on GitHub.

## What to expect

**Network.** Only these reach it:

| Step | Hosts |
|---|---|
| Step 1 | The apt mirrors |
| Step 2: gitleaks, uv | github.com, release-assets.githubusercontent.com |
| Step 2: markdownlint-cli2; `make graph-install` | registry.npmjs.org |
| `make dev` | pypi.org, files.pythonhosted.org |
| The `audit` stage, so every `make verify` and every commit | api.osv.dev, pypi.org |

An offline host cannot commit, because `audit` fails closed.

**Disk outside the clone.** uv's cache in `~/.cache/uv` and npm's in `~/.npm`. The stages write nothing outside the worktree except temp dirs they remove, under `$TMPDIR`.

**Self-tests on their first run.** `tools/prism/*-gate-test.sh` are on demand. They pass on a fresh clone's first run. Their snapshots count every ignored file, so a tool run inside a self-test that writes bytecode under `.venv` fails it with "the real worktree changed during the test" on the next fresh clone; give that run `PYTHONDONTWRITEBYTECODE=1`, as imports, types and security do. Python's `-I` ignores that variable, so a run with `-I` needs `-B` as well (ADR-0043). In a clone under `/tmp`, the security self-test's case 07h fails, every time, because stevedore turns its cache off for an interpreter under `/tmp`. The e2e self-test needs the browser build.

**Self-tests under a sandbox.** Their `bwrap` cases cannot pass inside another `bwrap`: Ubuntu's AppArmor blocks nested namespaces (`bwrap: No permissions to create a new namespace`). Run them directly.

## Where each pin lives

| To change | Edit | Then |
|---|---|---|
| A tool from `make dev` | `*_VERSION` in the `Makefile`, the `dev` extra in `pyproject.toml` | `uv lock`, `make dev` |
| gitleaks | `GITLEAKS_VERSION` in the `Makefile`, the version and sha256 in `.github/workflows/verify.yml`, its block above | Reinstall from the block |
| uv | `UV_VERSION` in the `Makefile`, the version in `verify.yml`, its block above | Reinstall from the block |
| markdownlint-cli2 | `MARKDOWNLINT_VERSION` in the `Makefile`, the version in `verify.yml`, its block above | Reinstall from the block |
| The graph tool | `tools/prism/graph-tool/package.json` and its lock | `make graph-install`, `make graph-refresh` |
| The browser build | Follows the playwright pin | The commands above, then record the new sha256 |

`make doctor` reads the three blocks above and fails if one is gone or does not name its pin, so a bump that forgets this file shows up there. Editing any of these needs approval (`AGENTS.md`). Pick a release at least two weeks old (ADR-0010).

## Common issues

**A tool stopped working after a cleanup or an upgrade.** Run `make doctor`. It names what changed and prints the fix.

**`bad interpreter` after moving or renaming the folder.** `make dev` prints OK but does not cure it. Run `rm -rf .venv .codegraph`, then `make dev`; `make doctor` prints the same fix. `docs/DOWNSTREAM.md` covers the rest of a rename.

**`make doctor` says a wrong copy shadows the install.** `make dev`, `audit` and `markdown` search `PATH` first, so the block's install location loses to a copy found earlier. Remove that copy, as the line says, then run the block.

**`make verify` fails at `audit` with a network error.** See "Network" above. Nothing but the network cures it, and there is no ignore list.

**The pre-commit hook blocks on Markdown.** Run `make markdown` to see every finding, fix them, re-stage and commit again. Never use `--no-verify`.

**An SSH login lands you as root.** The fix is in the client's `~/.ssh/config`: add a `User` line to that host's block.

**`make doctor` says `running as root`.** Make the regular user, as [In a container](#in-a-container) says, log in as it, and run everything from there.

**In a container, `/tmp` fills up and unrelated steps start failing.** The runner's overlays and the gates' temp folders live there. In the trial of the previous release, a 2 GB `--tmpfs /tmp` filled up and caused cascading failures, and a disk-backed named volume at `/tmp` worked. `df -h /tmp` shows the space left. A named volume uses the disk space Docker has available, so it can fill as well. To put `/tmp` on a volume, recreate the container as [In a container](#in-a-container) says: restarting it keeps the old mounts.

**`uv: command not found`, or an agent that is not found by name.** `~/.local/bin` or `~/.npm-global/bin` is not on `PATH` in this shell. Run Step 2's `PATH` block, log in again, and start the agent from that shell.

**`agent-run start` refuses: implement would refuse.** The host cannot implement, so no planner ran and nothing was spent. `make agents-check` names the cause: a sandbox level below `overlay`, or a missing self-test requirement. Fix it, then run the same `start` again: the refusal used nothing.

## What this does not cover

- Renaming a copy, and the names a move edits: `docs/DOWNSTREAM.md`.
- A downstream's own tools, credentials and deploy target: ADR-0014 and that project's copy of this file.
- What each gate does: `AGENTS.md` "Before committing" and the ADRs.
