# Install

This is the complete guided installation after the system packages in README.md
are installed, the repository is cloned into its project folder, and an
installed, signed-in Claude Code or Codex session is open there. The human
says **Run INSTALL.md**, answers questions, and stays in that session until
setup is complete. Then they exit, start their agent again, and say
**Read ORCHESTRATOR.md and do X**.

Local-only is the default. Git records local history, but no GitHub account,
external remote, signing key or ROADMAP is required. Hosting/signing sections
below are conditional reference for the agent, not extra default setup steps.

## For the agent

- Read AGENTS.md and work from the checkout root. Follow these steps in order.
- Keep human-facing messages short and plain. Ask only missing inputs, show
  detected defaults, and obtain one concise configuration confirmation.
  Do not print large derived-value tables or dump installation commands when
  you can perform the approved user-level installs yourself.
- Nothing here starts a paid planner, developer, reviewer or judge. Those
  start in the fresh ORCHESTRATOR.md session, after installation.
- Name missing or wrong pinned tools and their home-folder destinations. Ask
  permission once, then install only those tools using the exact pinned blocks
  in "Pinned user tools" below. Never change a pin or skip a checksum.
- **You never run anything as root or with sudo.** Only a genuinely missing
  system package needs a human-run apt command. Do not introduce another host
  or development environment as an installation step.
- **You never read, list or write `~/.ssh`,** never run `ssh-keygen`, `ssh` or
  `git push` yourself, never run ssh-add, and never ask for or hold a passphrase
  or token. Optional credential commands are the human's. Only public keys or
  confirmation come back to you. The runner's `fetch` is the approved exception.
- `init-local` is agent-safe installation bookkeeping. `finish-local` is the
  human's terminal confirmation, never an agent's.
- Use full tool paths or explicit PATH in every shell call. Never require a
  mid-install logout, new login, or restart from the beginning for PATH changes.
- `make init` alone drafts a chosen ROADMAP. After that only the human edits
  it, directly or through approved bookkeeping. A ROADMAP is optional.

## 0. Check prerequisites

Run `id -u` and `make doctor`. A uid of 0 means ask the human to continue as
their regular account; project installation and coding do not run as root.
The human should already have run the system-package commands in README.md.
Start each shell call with
`export PATH="$HOME/.local/bin:$HOME/.npm-global/bin:$PATH"`.

The system-package commands are repeated here only as a human repair reference:

```sh
sudo apt-get update
sudo apt-get install -y git make python3 nodejs npm curl ca-certificates ripgrep strace bubblewrap openssh-client
```

Report an exact missing system package only if this check finds one; the human
installs system packages. Missing or wrong uv, gitleaks and markdownlint-cli2
are handled here instead: name the tools and destinations, ask permission once,
and run only their approved blocks under "Pinned user tools" below. These
install under the regular user's home and never use sudo. If permission is
refused or an install fails, stop and report the cause.

A missing hook, virtual environment, project Python dependency, graph tool or
graph index is expected before the later project setup steps; those items alone
are not a prerequisite failure. Missing Git identity is collected in step 1.
`make doctor` installs nothing itself.

The installed Claude Code or Codex that the human opened is the agent
prerequisite; do not require Claude when they use Codex. Installing and signing
into that client is the human's prerequisite, not part of this procedure.

Check host capabilities before paid work, but do not run the template's
role-specific `make agents-check` before configuring the chosen roles. Its
template developer/reviewer may differ from the installed CLI.

## 1. Ask the questions

Ask a short group of questions with defaults; do not require a tutorial:

1. **Project and Git identity:** `repo` defaults to this folder's name. Ask
   for `maintainer`/Git name and email only if Git has none. Set the chosen
   identity with `git config --local user.name` and `git config --local
   user.email`; no GitHub account is needed.
2. **Agents and costs:** confirm the installed Claude Code or Codex for
   `developer_agent`, `reviewer_agent`, and plan judge. The judge defaults to the
   chosen developer, so a Codex-only install needs no Claude. Read its supported
   `developer_model`,
   `developer_effort`, `reviewer_model` and `reviewer_effort` from agents.toml;
   let the human choose alternatives. Review remains enabled. Explain the
   configured per-run and aggregate limits briefly, and offer lower limits.
   A Codex backend may provide only time limits, not dollar caps. If the human
   wants a different judge, optional `judge_agent`, `judge_model`, and
   `judge_effort` answers preserve that independent choice; confirm it in this
   same question, without another setup step.
3. **Optional choices:** default `remote = "local"`, `roadmap = []`,
   `approval_key = ""`, `fetch_key = false`, `push_key = false`. Ask whether
   they want hosting, a ROADMAP, or signing instead. Ask URLs, `visibility`,
   keys/tokens and ROADMAP items only for features they choose.

For a ROADMAP, take short outcome lines and let init number them. Without
one, the human can tell ORCHESTRATOR.md what to build in plain chat.
`module`, `description`, `adr_namespace`, `dev_host`, `dev_checkout`, and
`chrome_profile` are derived metadata, not new setup requirements.

## 2. Write the answers

Run `make init` without an answers file to read its template. Write the
human's choices to gitignored `.prism/init-answers.toml` with
`confirmed = false`. Replace `<repo>` with the confirmed folder name. For
example, for a human who chose installed Claude:

```toml
repo = "<repo>"
remote = "local"
developer_agent = "claude-code"
developer_model = "claude-opus-5-5"
developer_effort = "xhigh"
reviewer_agent = "claude-code"
roadmap = []
approval_key = ""
confirmed = false
```

Use Codex/model choices instead when applicable; never replace them with
this example. A hosted choice adds its real URL and `visibility`; only
selected credentials add public halves/true flags. Never embed a token or
password in a URL. Explicit non-GitHub/local-path remotes are supported with
`fetch_key = false`, `push_key = false` and no GitHub CI token.

## 3. Preview and initialize

Run `make init`. While `confirmed = false` it reports a preview refusal and
does not apply project changes. Show a brief summary: project structure/rules,
mode, chosen agents and limits. Include the initial module decision in that
one confirmation, asking explicitly whether its structure/rules are approved.
With the human's confirmation, set
`confirmed = true` and rerun. Use a fresh preview if an answer changes.

Init renames the sample package/tests, updates metadata and credit, writes
the module decision as proposed, initializes the ledger, and creates a
ROADMAP only when requested. It preserves the license and removes the
template owner's approval key. Local mode requires no external bare
repository and no user push. Repeated init is idempotent.

## 4. Install project tools and check readiness

Set PATH inside each shell call, so newly installed tools work in this
existing agent session:

```sh
export PATH="$HOME/.local/bin:$HOME/.npm-global/bin:$PATH"
uv lock
make dev
make hooks
make graph-install
make graph-refresh
```

`uv lock` re-locks the renamed project. `make dev` syncs locked tools and
`make hooks` enables the commit, merge, and pre-push hooks. The graph tool uses
its npm lock. Report package-network errors precisely, preserving versions and
checksums.

For hosted projects (any remote other than `prism-local`), tell the human to
create and fill `~/.config/prism/private-terms` themselves in their own
terminal before the first push: run
`install -m 600 /dev/null ~/.config/prism/private-terms`, then edit the file by
hand with one private term per line (emails, host names, local paths, or other
strings that must not leave the machine; at least 4 characters each, `#`
comment lines and blank lines ignored). The home directory path is always
checked even when the list is empty, and `make doctor` reports readiness for
the file without ever printing its contents. Do not create, read, or ask for
the contents of `~/.config/prism/private-terms`. Local-only projects do not
need this file.

Locate each chosen CLI with `command -v claude` or `command -v codex`, and
resolve its launcher with `readlink -f`. A standalone `~/.local/bin/codex`
is supported. For a custom npm/nvm prefix outside the configured profile,
inspect only that installation, then add its exact launcher and resolved
program/package location to that chosen agent's `install_paths` in
`tools/prism/agents.toml`. A symlink needs both its launcher entry and the
program it resolves to; keep the symlink intact. Include the exact interpreter
executable if it is outside the existing system bindings, and keep its bin
directory on the explicit PATH for checks. Use only installed program files
and containing directories owned by the current user or root, with no
group/other write access; refuse
dangling, unexpected or untrusted link targets. Never add all of HOME, an npm
prefix, `.ssh`, an authentication/state directory, or all of `.local/bin`.
Show any additional read-only program locations in the configuration summary;
do not reinstall a working CLI or change its login. Rerun the profile checks
after this narrow configuration adjustment.

The final `make agents-check` in step 7 tests the selected roles, not template
defaults. It requires `enforcement overlay`, installed/authenticated CLIs,
and no failures. Report version warnings honestly. If namespaces or writable
overlays are unavailable, explain that actual platform limitation; do not
disable the sandbox. Missing optional browsers matter only when selected,
as the browser section below explains. No paid planning begins here.

## 5. Optional credentials

Skip this step for default local-only, unsigned work. Only chosen hosting
or signing uses the complete conditional sections below: "Hosted Git
access", "The approval key", "The read-only fetch key", "The push
credential", and "The read-only CI token". Their commands are the human's
in their own terminal, never the agent's. Put only a supplied approval
public half in `approval_key`, preview, and rerun init. No private key or
token is read, written or pasted into chat by the agent.

## 6. Verify and commit setup

With the tool PATH above, and no make flags or overrides, run each command
directly and stop on any nonzero exit. Do not pipe checks through `tail` or
another command that can hide their exit status.

```sh
make doctor
git add -A
make verify
git commit -m "Start the project from the PRISM base repo"
make deploy
make graph-refresh
make secrets-history
```

Require `doctor: OK`, all 11 verify stages green, `deploy: OK`, a clean
history scan, and a current code-graph query that exits 0:

```sh
.venv/bin/python -I -B tools/prism/graph-query.py query greeting --repo '<repo>'
```

Substitute the actual `repo`. The base has no deployment target and deploy
does nothing. Never bypass a failed gate.

Before coding, ensure the initial project-structure rules were explicitly
approved in the concise preview. Ask only if that decision is still missing.
The confirmation is the human's decision on the proposed
`docs/adr/<adr_namespace>-0001-*-module.md` record. If approved, change only
its status to `accepted` in front matter, `Accepted` in the body and index,
then make a separate status-only commit through the gate. It was committed
proposed first so acceptance follows history rules. Never accept without
the human's decision, and do not make them edit the three files themselves.

## 7. Finish local setup or connect hosting

For local-only mode, after setup and approved structure-rule commits, run:

```sh
tools/prism/agent-run init-local
```

This seeds private Git checkpoint state inside `.git`. It needs no
external repository, key or human push. A later manual cycle finishes with
the human's `tools/prism/agent-run finish-local <id>` terminal confirmation,
which validates evidence and commits generated bookkeeping through the gate.
It does not sign or push. It also does not accept ADR status changes: a draft
carrying ADR acceptance is refused. Prepare a close draft without ADR flips
and obtain those human decisions and status-only commits separately. The
initial module decision was already accepted before this checkpoint.

For hosted mode only, the human's first push is:

```sh
git push -u origin HEAD
```

Then the agent checks the no-prompt fetch once:

```sh
.venv/bin/python -I -B -S tools/prism/agent-run.py fetch
```

That push carries the public approval key if selected. A chosen read-only
fetch key also needs the human's refused dry-run push from its section
below, proving it cannot write. No hosting or CI steps run for local mode.

After the local checkpoint or hosted first-push step, run `make agents-check`.
Require the ready result described in step 4 before completing installation.
The checkpoint must exist before this role/guard preflight in local mode.

## 8. Start work

Report project/mode, configured agents and successful checks in a few lines.
Then tell the human to exit the agent, start `claude` or `codex` again in
this folder, and say **Read ORCHESTRATOR.md and do X**. That is the handoff;
there is no further installation guide to follow.

A manual cycle uses plan approval and the final local confirmation. Only an
explicit human request enables autonomous execution. An autonomous local
run commits each item's generated bookkeeping, then the human reviews and
runs `finish-local` for its final session. Hosted mode retains signed close
when selected, or its documented human-review/push route without a key.

Explain actual configured costs before paid work: each agent call has its
own limit, the approval screen reports developer/review worst case, and
the guard caps session/run/daily runner usage. The template may show $700
per cycle; that is not a quoted charge or a vendor spending limit. Only a
vendor limit also bounds the conversational agent. Do not claim a backend
has a dollar cap when it supports only time limits.

## Pinned user tools

Install only missing or wrong tools, after the single permission question in
step 0. Each block verifies pinned checksums before installing under the
regular user's home. The same blocks are the checksum source read by
`make doctor`; preserve the markers and fences.

Run each approved block separately as a standalone Bash command and stop on
any nonzero exit. Do not place a block inside an `if`, `&&` or `||` condition,
which can suppress its error handling. Keep PATH explicit as step 4 shows;
no mid-install logout or restart is needed.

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

Claude Code or Codex must already be installed, on PATH and signed in before
this procedure starts. The human manages that client; this guide does not
install or sign into it. Both CLIs can develop and review; other planner
agents are optional.

## Hosted Git access

Skip this and the following key/token sections for default local-only use.
They configure optional Git transport, not a development server or remote
login workflow. An existing authorized GitHub key with a passphrase can be
used if the human chooses it. A new dedicated key is human-run:

```sh
ssh-keygen -t ed25519 -f ~/.ssh/github_<repo>_key -C "<repo>@<dev_host>"
cat ~/.ssh/github_<repo>_key.pub
```

Give it a passphrase when `ssh-keygen` asks. Register the public half with
the host, keep the private half outside the checkout, and configure only
the human's own `~/.ssh/config`:

```text
Host github.com
  IdentityFile ~/.ssh/github_<repo>_key
  IdentitiesOnly yes
```

The human verifies GitHub's host key and connection with `ssh -T git@github.com`.
Never place a credential in a remote URL. The following sections cover
optional read-only fetch, limited push, signing, and read-only CI credentials.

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

Add the public half to the repository (Settings, Deploy keys), and leave **Allow write access** unticked. Then add this to `~/.ssh/config`. It adds no host key, so GitHub's must already be known, as [Hosted Git access](#hosted-git-access)'s `ssh -T git@github.com` leaves it:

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
- **On a new copy,** give the `approval_key` answer the public half instead of running the `printf`: `make init` rewrites the file from its answers.
- **Without it,** no accept can be signed, and `make agents-check` warns that a push refuses. Local work completes with the human's `finish-local`, with no key or push. Hosted projects without a key use human review, a hand-pushed commit and a manual ROADMAP stamp; they never claim signed acceptance.

## The push credential

You close each cycle with one command in your own terminal, `tools/prism/agent-run close <id>` (ADR-0032). It asks for two passphrases there, in turn: the approval key's, to sign, and then the push key's, when `git push` asks for it. Nothing here happens until you do it.

**Never ssh-agent, and never a key without a passphrase.** The Orchestrator and every agent process run as your Unix user on this host. [ssh-agent(1)](https://man.openbsd.org/ssh-agent) warns that its socket "is easily abused by root or another instance of the same user". So a key loaded in `ssh-agent`, or a key file with no passphrase, would let any of them push. The passphrase you type at `close` is the barrier.

What `close` does about it:

- **It pushes in your terminal's own session,** so `ssh` asks you there and nowhere else, and with no terminal it cannot ask at all. `close` refuses to run without one.
- **It shuts out the agent.** It removes `SSH_AUTH_SOCK`, sets `SSH_ASKPASS` and `GIT_ASKPASS` empty and `SSH_ASKPASS_REQUIRE=never`, and runs your `core.sshCommand`, or `ssh`, with `-o IdentityAgent=none -o BatchMode=no -o AddKeysToAgent=no` after it. Options on ssh's command line outrank `~/.ssh/config` ([ssh_config(5)](https://man.openbsd.org/ssh_config)), so a `BatchMode` setting there cannot stop the prompt, and no key is added to an agent. `accept` refuses a `core.sshCommand` that sets one of those three options itself, or that is not one plain command, because the first value of an option wins.
- **It checks offline, before you sign,** that the push URL holds no password, the tracking ref exists and the push is a fast-forward of it. It does not fetch. The push carries `--force-with-lease` on the upstream you signed, so the remote refuses it if its branch has moved since, and nothing is forced.
- **It cannot check that a key has a passphrase.** It never reads, loads or tests a private key: that part is yours.

**The push key.** Push with the GitHub key from [Hosted Git access](#hosted-git-access) if it has a passphrase, or give pushes a key of their own, which can reach only this repository. Create it in your own terminal, and give it a passphrase when `ssh-keygen` asks:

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
- **Without it,** pushes go through your GitHub key from [Hosted Git access](#hosted-git-access), given its passphrase there. With no write credential on this host at all, `close` stops at its push, and you push from wherever you hold one.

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

## Network and disk

Local-only hosting is not offline operation. Installs use public GitHub
release assets, npm and PyPI. Dependency auditing reaches OSV/PyPI and fails
closed when it cannot audit the lock. A hosted coding model still uses its
vendor. Git credentials never reach agent sandboxes.

The virtual environment and graph index are ignored caches rebuilt locally.
uv/npm also cache under the user's home. Gates and overlays use temporary
disk space that must support writable overlays and have sufficient capacity.
Report a failed requirement; never skip a gate or weaken its sandbox.
