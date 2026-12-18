---
id: "0017"
title: "Dev-host bootstrap and the doctor check"
status: accepted
date: 2026-11-04
deciders: [Justin Bodnar]
governs: [all]
notes: "Extends ADR-0004 section 1 (a dev host installs uv from the checksum-verified release tarball; CI keeps pipx) and ADR-0012 section 5 (doctor joins the goals left unguarded, with its own refusals). Adds docs/SETUP.md to ADR-0016's rule 8j."
---

# ADR-0017: Dev-host bootstrap and the doctor check

- **Status:** Accepted
- **Date:** 2026-11-04
- **Deciders:** Justin Bodnar

## Context

`docs/ROADMAP.md` Session 1.18 (line 25) asks for `docs/SETUP.md`, the dev-host bootstrap, and `make doctor`, a read-only, fail-closed prerequisite check that names each missing or wrong-version tool and the exact command that fixes it. Line 5 requires a comparison against the ForgeKit counterpart (commit fce1c5f): `docs/SETUP.md`, `docs/SETUP-GAPS.md`, `.githooks/README.md` and its ROADMAP 1.3 and 1.5. Until now each stage failed closed on its own tool, one failure at a time, and ADRs 0003-0009 and 0015 deferred to a SETUP.md that did not exist.

**Measured on 2026-11-04 on the dev host** (Ubuntu 26.04.1, Python 3.14.4, Node 22.22.1, git 2.53.0), in throwaway clones whose HOME was empty.

A pristine `ubuntu-base-26.04.1` image has 87 packages. It lacks exactly git, make, python3, node, npm, curl, ripgrep, strace, bwrap, ssh, tmux and pipx, and has every other tool a stage or self-test runs. On it, `awk` is mawk.

**The apt step on that image, in a disposable rootfs.** SETUP.md's line, as fake root in a user namespace with one uid, installed 725 packages and exited 100. `dbus` and `openssh-client` stayed half-configured, because their install scripts `chown` and `chgrp` to system accounts, which that harness cannot do; their files are in place. So `sudo` on a real host is unmeasured. Then, as an unprivileged user on that rootfs, read-only, from an empty HOME: `make doctor` all OK, `make verify` green, `make deploy` OK, a graph query answering, and a real `git commit` through the hook.

Following the draft from an empty HOME on the dev host reached the same end. The fixes `make doctor` printed on a bare clone, 17 failed items, took another clone to all OK on their own, apart from the apt step and the identity. The walkthroughs also found:

- **A fresh HOME cannot commit.** `git commit` exits 128 (`unable to auto-detect email address`) before the hook runs, with `make verify` green.
- **`make dev` does not cure a moved folder.** It prints `dev: OK` and `Checked 49 packages` while `.venv/bin/mypy` still fails with `bad interpreter`. Only `rm -rf .venv .codegraph`, then `make dev`, cures it.
- **No `PATH` edit is needed.** Every stage found the tools in `~/.local/bin` and `~/.npm-global/bin`.

**Candidates for a read-only check, on a root with nothing writable and no network:**

| Candidate | Result |
|---|---|
| Each stage's version command, with `HOME=/dev/null`, `XDG_CACHE_HOME=/dev/null`, `TMPDIR=/dev/null`, `PYTHONDONTWRITEBYTECODE=1` | Answers. Under strace: 0 successful writes, 0 connects. bandit and npm try a `mkdir` under HOME, which fails harmlessly |
| `playwright install --dry-run --only-shell chromium`; `git rev-parse --git-path hooks` | Answers; 0 writes, 0 connects |
| `uv sync --check --locked --extra dev --no-install-project --no-python-downloads --python python3 --offline --no-cache` | Correct, but 46 writes in temp, and with an unwritable TMPDIR: `Not a directory (os error 20)` |
| `graph-query.py install-check`; `e2e-check.py digest` | Each creates a temp dir; the first made 98 writes in it, starting the tool |
| A stdlib comparison of `uv.lock` with `.venv`'s installed metadata | Answers with nothing writable. 49 expected, 49 installed; it gave uv's verdict on five states: unchanged, an extra package, a missing package, a missing package behind a true marker, another version |

**Install methods for uv:**

- `pipx install uv==0.13.1`, the command CI runs, is pinned but unhashed.
- `pipx install` of an already hash-checked local wheel still connects to PyPI, and its shared venv ends up with pip 26.3 while the OS bundles pip 25.1.1. So an unpinned, unhashed pip runs in the chain.
- The release tarball has an upstream `.sha256` and needs neither pipx nor pip.

**make's channels on a throwaway `doctor` target whose first recipe line is `+@$(if $(DOCTOR_REFUSED),$(error ...))`,** with `DOCTOR_REFUSED` the guard's own expression without `-k`, evaluated at recipe time: `-n`, `--just-print`, `-t`, `-q`, `-i`, `-e`, `MAKEFLAGS=i`, `MAKEFLAGS=n`, `GNUMAKEFLAGS=-n`, `UV_VERSION=9`, `HOME=/x`, `MAKEFLAGS=UV_VERSION=9`, `--eval=.IGNORE:`, `MAKEFILES=<file>` and `-f Makefile -f <file>` each stop make with exit 2 before anything runs. `SHELL=/bin/true` and `.SHELLFLAGS=-nc` are inert. `-o doctor` and `-W doctor` exit 0 with `Nothing to be done`.

**CI's image** (actions/runner-images Ubuntu 26.04 readme) lists neither strace nor bubblewrap. ADR-0015 section 4 keeps the 286 MB graph tool out of CI, and `core.hooksPath` is unset there.

## Decision

### 1. `docs/SETUP.md` owns the bootstrap

In execution order, ForgeKit's "suggested shape": system packages (the only sudo step), per-user tools, git identity and GitHub access, the clone and per-clone steps, the checks with their expected lines, the optional browser build, the agent, disclosures, where each pin lives, common issues. It uses role words and `project.toml` placeholders only, so it stays true in a copy. Rule 9 scans it automatically, and rule 8j's doc list gains it. `docs/DOWNSTREAM.md` keeps what differs for a rename or a move and points here for the rest.

### 2. Install methods

| Tool | Method | Verified by |
|---|---|---|
| gitleaks | Release tarball into `~/.local/bin` (ADR-0009 section 1) | The release's checksum, and the binary's hash |
| uv | Release tarball into `~/.local/bin` | Upstream's `.sha256` |
| markdownlint-cli2 | Registry tarball, `npm install --global --prefix "$HOME/.npm-global" --ignore-scripts` | The registry's `dist.integrity`, top package only |

CI keeps its pinned, unhashed uv and markdownlint-cli2 steps. So does the Makefile's `pipx install uv==` hint, which still works. Neither is a stage's behavior to change here.

### 3. `make doctor`

A short recipe plus `tools/prism/doctor-check.py` (stdlib only, mode 100644, no shebang). The Makefile alone cannot compare `.venv` with `uv.lock` or a browser build with its digest, and PRISM.md standing instruction 3's approval is the Session 1.18 plan.

- **It runs under the system `python3 -I -B`,** not `.venv/bin/python`, because it has to work when `.venv` is missing. If `env` or `python3` is missing, or `python3` has no `tomllib`, the recipe prints that one item with its fix and says nothing else was checked.
- **One line per item:** `OK`, or `MISSING`, `WRONG VERSION`, `WRONG VALUE` or `STALE` followed by `fix: <command>`. Then one verdict: `doctor: OK - <n> items; not checked: network, graph-index freshness, repo state (make structure)`, or `doctor: FAIL - <k> of <n> items need a fix`. Only platform has no command to print, and its line says so.
- **Versions come from the Makefile,** as arguments. The checker holds no version literal, and the set of names must be exact.
- **Fixes with a checksum come from `docs/SETUP.md`,** from the fenced block after a `<!-- doctor-fix: NAME -->` marker, its lines joined with semicolons. A block that is missing, or does not name its pin, is a failed item, so a pin bump that forgets SETUP.md shows up on the next run.
- **It repeats each stage's lookup order and version-line pattern,** because those recipes are inline. The self-test's agreement group fails if the two drift.
- **It reuses the wrapper's and the e2e checker's functions,** loaded with `importlib`: `pinned_version`, `launcher`, `read_stamp`, `load_declaration`, `installed_build`, `INSTALL_COMMAND`. Neither file changes. It never starts the graph tool, whose telemetry is on by default; it reads the installed `package.json`.

**What it checks:** the platform; git, node and python3 against floors (`DOCTOR_GIT_MIN` for `GIT_ATTR_SOURCE`, ADR-0009; `DOCTOR_NODE_MIN`, ADR-0003; `requires-python`); git in `/usr/bin:/bin`, the only place the graph targets look; make, npm, curl, ripgrep, strace, bwrap and ssh; the base utilities, by package; the CA store; `$TMPDIR`; the git identity; gitleaks, uv and markdownlint-cli2 at their pins, each looked up the stage's way; hooks, by effective value; `.venv/bin/python`; `.venv` against `uv.lock`; each `.venv` tool at its pin; the graph tool and its index stamp; and the browser build, only when `e2e.toml` says `ui = true`.

### 4. Read-only, literally

It installs nothing, writes nothing and reaches no network. Its children run under `env -i` with `HOME`, `XDG_CACHE_HOME` and `TMPDIR` set to `/dev/null`, so nothing can be created under them even by root, and with bytecode off. The real HOME and TMPDIR arrive as arguments, for tool lookups, two git reads and an `os.access` check. `PATH` is kept, because the stages look tools up on it.

### 5. On demand: not a stage, not CI, not a gate goal

- **Not a stage.** Each stage already fails closed on its own tool, so a stage would add nothing on the commit path, and it would need strace, bwrap, the graph tool and hooks wherever `make verify` runs.
- **Not in CI.** It would fail there, or need a mode that weakens it.
- **Not in `GATE_GOALS`.** Nothing trusts its verdict. Its first recipe line refuses the same channels, with no change to the guard or the self-test lines that pin it.

### 6. Residuals

| Channel | Behavior | Why it stays |
|---|---|---|
| `-o doctor`, `-W doctor` and their long forms | Exit 0, nothing run, no OK line | make hides them (ADR-0012) |
| A planted `GNUmakefile` or `makefile`; `-C <dir>`; a later `-f` that replaces the recipe | That code runs, with no OK line unless it prints one | Another makefile is arbitrary make code, like an edit of this one (ADR-0012) |
| The caller's shell | `PYTHONHOME`, `NODE_OPTIONS`, `GIT_DIR`, a user-level uv config and the like are scrubbed, so they cannot fake a verdict, but a stage that inherits them can still fail | Doctor reports the host, not one shell |
| Repo state | The folder's name, the origin remote, `.gitleaksignore`, `.git/info/attributes` | `make structure` and the stages own these, with their own messages |

So, as with `make deploy`, only a `doctor: OK` line proves a run, and that line names what it did not check.

### 7. Self-test

`tools/prism/doctor-gate-test.sh` (mode 100755) runs on demand and is not chained into `make verify`. It needs make, git, strace, bwrap, sha256sum, timeout, python3, the pinned uv and `.venv` from `make dev`, and never reaches the network. Fixtures hold copies of the real Makefile, SETUP.md and checkers, and stub tools written at run time. `PATH` is a directory of symlinks and stubs, so a real tool cannot leak in.

| Group | What it checks |
|---|---|
| 00 shape | Modes; `.PHONY`; shell pins; the refusal line; not in the chain or `GATE_GOALS`; every `*_VERSION` pin has a row in its tool table |
| 01 golden | A complete fixture: all OK, exit 0, the exact OK line; every tool stage's real recipe passes on the same stubs |
| 02 missing | Every tool, removed in turn: non-zero, MISSING, the exact fix, the others still OK. An item in the golden run with no case fails the test |
| 03 wrong version | Each pinned tool: missing, wrong version, empty output, wrong shape, not executable. A hang. Each floor |
| 04 agreement | Doctor and each stage's real recipe give one verdict on each stub. A good, wrong or absent copy across `PATH` and HOME for gitleaks, uv and markdownlint-cli2, with stubs logging `$0` to prove both picked one binary, and the shadow note |
| 05 hooks | Unset; another value; not executable; gone; set only in global config |
| 06 `.venv` | Each way it differs from the lock; markers true, false and unknown; a bad interpreter. The pinned `uv sync --check` agrees on the real lock |
| 07 graph | Launcher, version, pin, stamp; the wrapper's own `install-check` agrees |
| 08 browser | `ui = false`: never asked. `ui = true`, on a fake build: missing, another revision, partial, tampered, no digest for this machine, malformed |
| 09 the rest | Identity, temp dir, platform, CA store, git outside `/usr/bin:/bin`, and every golden item covered |
| 10 fix text | Each fix is valid shell and equals SETUP.md's block; a bare clone is told every step, in an order that works; a stale block fails |
| 11 read-only | Under strace: 0 successful writes, 0 connects. Sealed in `bwrap --ro-bind / / --unshare-net`: all OK with one empty writable TMPDIR that stays empty, and only the temp-dir item noticing with nothing writable. Fixture and HOME unchanged; no bytecode |
| 12 environment | The caller's `PYTHON*`, `UV_*`, `GIT_*`, `NODE_OPTIONS`, `npm_config_*` and `PIP_*` change nothing; a child's environment is exactly the listed one |
| 13 make channels | Each refusal, each inert setting, each residual; the existing guard unchanged |
| 14 docs | SETUP.md against the pins, `verify.yml` and the Makefile's targets; one sudo step; no pipe into a shell; the wiring in the other docs |
| 15 real tree | The real target under strace on real tools: no writes, no connects; snapshot unchanged; temp dir gone; no process left |

### 8. Mapping against ForgeKit

| ForgeKit (fce1c5f) | GupPy |
|---|---|
| SETUP: system packages, per-user installs, deploy key, per-repo setup, agent auth, verify | Adapted to Python, in execution order |
| SETUP: composer through `curl \| php` | Adapted: uv's tarball with its sha256. Stricter: no pipe into an interpreter |
| SETUP: gitleaks block | Kept (ADR-0009). Stricter: the binary's hash too |
| SETUP: npm prefix and `.bashrc` edits | Dropped: measured unnecessary |
| SETUP: Chrome, chromedriver, `apt-mark hold` | Adapted: the optional browser build (ADR-0013) |
| SETUP: per-gate subsections, alerting, forking | Dropped: `AGENTS.md`, ADRs, `docs/DOWNSTREAM.md` own these; no ops tooling here |
| SETUP: version checklist | Adapted: `make doctor`. Stricter: executable, fail-closed |
| SETUP-GAPS gap 1, semgrep installed by no document | Not this repo's gap: pinned and hashed in `uv.lock`; doctor names it |
| SETUP-GAPS gaps 2 and 3, `.env`; AppArmor for php-fpm; docroot; MySQL; the application table | Not this repo's gaps: no application. The AppArmor lesson carries over: nested `bwrap` is blocked, documented |
| SETUP-GAPS: git hooks | Closed: `make hooks`, and doctor names it |
| SETUP-GAPS: one fresh-clone section in execution order | Kept |
| ROADMAP 1.3 | Hooks path and semgrep closed; the other four are the application's |
| ROADMAP 1.5: a bootstrap script or checklist, proven on a throwaway project | Adapted: the checklist plus a read-only check, proven from an empty HOME. No installing script: `sudo` and downloads stay visible to the human |
| `.githooks/README.md`: enable after cloning; why tracked | Kept, in SETUP.md |
| `.githooks/README.md`: what runs; skip with a warning; `--no-verify` for emergencies | Adapted to `AGENTS.md`; the skip paths and the bypass stay dropped (ADR-0012) |

## Consequences

- **A new host has one document and one command.**
- **A pin bump also edits SETUP.md's block.** `make doctor` fails until it does. CI cannot see this, because doctor is not in CI.
- **A new tool needs a row in SETUP.md and an entry in `doctor-check.py`,** and a new `*_VERSION` pin needs a row in the self-test, which fails without one.
- **Doctor and the stages hold the lookups twice.** The agreement group catches drift only when it runs, on demand. Sharing macros would have changed the stages' recipes.
- **`doctor: OK` does not promise a green `make verify`.** It says the host has the tools. Network, repo state and the code under test are out of its reach, and the line says so.
- **Marked edges are evaluated by a small evaluator.** A marker it cannot read fails the item, so a downstream dependency with a parenthesized marker needs the evaluator extended.
- **CI still installs uv and markdownlint-cli2 unhashed,** and markdownlint-cli2's deeper npm dependencies still float. Both are recorded in SETUP.md.
- **linux-x64 only,** like the graph bundle. Elsewhere the platform item fails and no command is printed.
- **Reconsider if:**
  - `uv sync --check` gains a mode with no temp cache, which could replace the comparison;
  - a stage's lookups move into shared macros;
  - Ubuntu's `coreutils` split changes which package ships a tool.

## Alternatives considered

- **`uv sync --check` as the sync check:** the authority, and the self-test's cross-check, but it writes a temp cache, so "writes nothing" would be false.
- **A stamp written by `make dev`:** read-only to check, but it changes `make dev`, misses a `.venv` changed afterwards, and fails every existing clone until re-synced.
- **A Makefile-only recipe:** no custom code, but no clean way to read TOML or installed metadata, and nothing lints or type-checks a recipe.
- **`.venv/bin/python` as the interpreter:** matches the other checkers, but cannot report a missing `.venv`.
- **Calling `graph-query.py install-check` and `e2e-check.py digest`:** each creates a temp dir, and the first starts a tool whose telemetry defaults to on.
- **`pipx install uv==` with a verified wheel:** works, and keeps CI's tool, but runs an unpinned pip.
- **A stage, a CI step, or a `GATE_GOALS` entry:** see section 5.
- **An installing bootstrap script:** hides `sudo` and downloads from the human, and doctor's printed fixes already cover the per-user steps.
- **Keeping fix commands in the checker:** a further copy of each checksum, which is exactly what drifts.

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

- **ForgeKit-PRISM commit fce1c5f:** `docs/SETUP.md`, `docs/SETUP-GAPS.md`, `.githooks/README.md`, `docs/ROADMAP.md` lines 7 and 9.
- `docs/ROADMAP.md` lines 5 and 25 (Session 1.18).
- **gitleaks 8.30.1:** the release's `gitleaks_8.30.1_checksums.txt`.
- **uv 0.13.1:** the release's `uv-x86_64-unknown-linux-gnu.tar.gz.sha256`; the PyPI JSON API.
- **markdownlint-cli2 0.23.3:** the npm registry's `dist.integrity` and `engines`.
- **Ubuntu 26.04:** `ubuntu-base-26.04.1-base-amd64.tar.gz` and its `SHA256SUMS`; `apt-get -s` against that image's status file.
- **actions/runner-images:** the Ubuntu 26.04 readme.
- **Related ADRs:** [ADR-0003](0003-structure-and-markdown-gates.md), [ADR-0004](0004-ruff-code-style-gate-and-uv-dev-tools.md), [ADR-0009](0009-gitleaks-secret-scanning-gate.md), [ADR-0012](0012-gate-runner-hardening-against-make-environment.md), [ADR-0013](0013-browser-e2e-gate-and-no-ui-declaration.md), [ADR-0014](0014-deploy-hook-and-no-target-declaration.md), [ADR-0015](0015-code-graph-tool-and-fail-closed-query-wrapper.md), [ADR-0016](0016-project-identity-and-name-agreement.md).
- **This change's files:** `docs/SETUP.md`, `Makefile`, `tools/prism/doctor-check.py`, `tools/prism/doctor-gate-test.sh`, `docs/DOWNSTREAM.md`, `PRISM.md`, `AGENTS.md`, `tools/prism/check-structure.sh`, `tools/prism/structure-gate-test.sh`, `.github/workflows/verify.yml`, `docs/adr/README.md` and this ADR.
