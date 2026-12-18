---
id: "0023"
title: "Orchestrator CLI design"
status: accepted
date: 2026-11-05
deciders: [Justin Bodnar]
governs: [all]
notes: "Design only: no tool ships with this ADR. Sessions 1.36-1.42 build it."
---

# ADR-0023: Orchestrator CLI design

- **Status:** Accepted
- **Date:** 2026-11-05
- **Deciders:** Justin Bodnar

## Context

`docs/ROADMAP.md` Session 1.35 (line 42) designs the Orchestrator CLI: measure each agent CLI, then decide the agent table, the session workspace, how approval is recorded, the caps, and how the laptop, Google Drive and remote-host assumptions are retired. Line 5 requires a comparison against the ForgeKit counterpart.

Today the human carries the multi-planner loop by hand. They paste Prompt #1 into each planner, upload plans to an Orchestrator chat, paste Prompt #2, mark ROADMAP, flip ADRs and push. `ORCHESTRATOR.md` also assumes a Windows laptop, a shared drive and a remote dev host. The target is that a user runs any agent in the repo, says "read `ORCHESTRATOR.md`", and that agent runs the whole cycle from the dev host. Sessions 1.36-1.42 build that.

**How this was measured.** On 2026-11-05 on the dev host: bubblewrap 0.11.1, git 2.53.0, kernel 7.0.0 with `apparmor_restrict_unprivileged_userns=1`, OpenSSH 10.2, `/tmp` on tmpfs and the checkout on ext4. The agents were Claude Code 2.1.318 (`--model sonnet --max-budget-usd 0.50`), Codex 0.166.0 (`model_reasoning_effort="low"`) and OpenCode 1.19.5 (the host's default config, a self-hosted model, `timeout 1500`). Gemini CLI is not installed.

All scratch lived in a session scratchpad and throwaway clones. A real-tree snapshot (`git status --porcelain --ignored`, sha256 of every tracked file and of `.git` minus objects) took 89 ms and matched after every batch. Each real run did add to that agent's own session store, which cannot be avoided without moving its login.

### Findings that drive the design

Each was re-run this session unless it says otherwise. Findings 13-17 are new from this session.

1. **A linked worktree per planner is not isolation.** From one, in a throwaway clone, `git update-ref` moved the main `master`, `git config` changed `core.hooksPath`, and a hook could be planted in the shared directory. It has no `.venv` or `.codegraph` either: Prompt #1's literal graph command exits 127, and with the host's interpreter the wrapper exits 1.
2. **No agent's read-only flag can be trusted alone.** Gemini's docs say headless runs auto-approve `exit_plan_mode` and switch to YOLO. OpenCode's say the `plan` agent "does not restrict the `bash` tool". Anthropic's say plan mode runs classifier-approved commands, and that its critical-path check "doesn't replace an operating-system control". Neither Claude Code nor OpenCode tried a write under its flag in M4, so those two flags' blocks are documented here, not measured.
3. **Nested bubblewrap fails here** (exit 1, "No permissions to create a new namespace"), **and Codex's Linux sandbox is bubblewrap** (M3).
4. **A read-only root still leaves a way out.** Under `--ro-bind / /`, `systemctl --user` answers `running`. Adding `--unshare-pid` makes that client fail, but a plain connect to `/run/user/1000/bus` still authenticates. Under the allow-list profile the socket is gone, and `.ssh` and `$HOME` are empty.
5. **A plain read-only checkout breaks the graph wrapper** (exit 3, "the index is unreadable"). A private overlay on `.codegraph` fixes it (exit 0).
6. **A terminal check protects nothing.** With no tty, `ssh-keygen -Y sign` accepted a piped passphrase, and another same-user process read typed bytes from a private pty (mode 0600). Only the secret is a barrier.
7. **The ledger is empty after 35 completed sessions.** `ledger/GupPy-PRISM.md` holds only its title (29 bytes), though step 10.2 asks for a line per session. Recommendations start with no history.
8. **`.prism/` is not invisible to the gates because it is gitignored.** The markdown stage's `**/*.md` (`Makefile:157`) linted a `.prism/sessions/x/prompt1.md` in a clone. Rule 10a's prune list omits it (`check-structure.sh:516`, from the code). The self-tests' snapshot lists a new ignored file by name, so one appearing during a self-test trips it (the command was run in a clone; no self-test was).
9. **ROADMAP L46 needs gate edits it does not name.** Rule 8g (the laptop path on `ORCHESTRATOR.md` line 7), rule 8a (all nine `project.toml` keys), `graph-gate-test.sh` 00l (the `ssh.exe` text), `structure-gate-test.sh` 126 (the keys, listed literally) and cases 46 and 67-70, and rule 10d (`docs/ROADMAP.md` is named in `AGENTS.md`).
10. **Accepted ADRs have changed.** ADR-0020 in `77eacc2` and ADR-0010 in `37f116a`, both on ROADMAP's orders (L38, L41). L47's "an accepted ADR's body never changes" contradicts that, and L49 records results "in the ADR".
11. **A pre-commit check cannot enforce "only the stamp" on ROADMAP (L47).** It cannot tell a human from an agent, and 55 commits have edited that file.
12. **The runner must outlive an agent's shell tool.** A foreground command there caps at 10 minutes, and OpenCode's first request took 13 min 50 s this session (12 min 20 s in ADR-0022).
13. **The kernel does not refuse every bad overlay layout** (M1). An upper layer inside its own lower layer mounts, and only lookups of those directories fail (ELOOP). A second mount of a live upper layer mounts as well. A lower layer inside its upper layer is the one refused.
14. **Codex's read-only flag cannot stay on inside an outer sandbox** (M6). Its shell fails with bubblewrap's namespace error, so a planner could not even read.
15. **A tracked hook is writable in a writable checkout** (below). The runner's next commit then runs it outside the sandbox.
16. **The sandbox's shared network reaches local agent servers** (below). This host's `opencode web` answers without a password from inside the profile.
17. **A writable state root lets a planner create an absent auto-loaded file** (below), which later unsandboxed sessions would load.

### M1: persisted overlay at the real checkout path

`bwrap --ro-bind / / --dev /dev --proc /proc --tmpfs /tmp --overlay-src <checkout> --overlay <upper> <work> <checkout> --ro-bind <checkout>/.git <checkout>/.git --unshare-pid --unshare-ipc --new-session --die-with-parent`, with the upper and work directories in the scratchpad:

| Step inside | Exit | Result |
|---|---|---|
| Graph query, before any write | 0 | `worktree clean` |
| Append `README.md`, delete `LICENSE`, new file, write `.ruff_cache/probe` | 0 each | Land in the upper layer |
| `git add`, `git commit`, `git update-ref` | 128 each | EROFS on `.git` |
| Append `.git/config`, plant `.git/hooks/pre-commit` | 2 each | EROFS |
| `git config core.hooksPath` | 255 | EROFS |
| `git status` | 0 | Shows exactly the deliberate changes |
| Graph query, after the writes | 0 | `worktree dirty` |

Listed from outside and classified with `git check-ignore`:

| Upper-layer path | Type | `check-ignore` | Verdict |
|---|---|---|---|
| `README.md`, `new-a.txt` | File | 1 | Violation |
| `LICENSE` | Whiteout (character device 0/0) | 1 | Violation |
| `.codegraph/codegraph.db` | File, 2.4 MB copied up by the read query | 0 | Cleared |
| `.ruff_cache/probe` | File | 0 | Cleared |

| Other cell | Result |
|---|---|
| Two sandboxes in parallel, own upper layers | Each saw only its own writes; graph exit 0 in both; 3.7 s with a 3 s sleep inside |
| Upper and work inside their own lower layer | **Not refused:** exit 0, writes land, lookups of those directories fail with ELOOP |
| Lower layer inside its upper layer | Refused, exit 1, "Overlay directories may not overlap" |
| A second mount of a live upper layer | **Not refused:** exit 0 |
| `--tmpfs <checkout>/.prism` over the overlay (clone) | 0 entries visible; a forged file stays in that tmpfs; nothing in the upper layer; the real files untouched |

### M2: login checks

| Agent | Logged in | Empty config directory in the scratchpad |
|---|---|---|
| `claude auth status --text` | Exit 0 | Exit 1, "Not logged in" |
| `codex login status` | Exit 0 | Exit 1, "Not logged in" |
| `opencode providers list` | Exit 0, "0 credentials" | Exit 0, "0 credentials" |

A self-hosted provider has no credential, so OpenCode's command cannot tell these apart.

### M3: Codex's sandbox

| Cell | Result |
|---|---|
| `codex sandbox touch probe.txt` in the clone | Exit 1, "Read-only file system" |
| `codex sandbox /bin/true`, no outer sandbox | Exit 0 |
| The same inside an outer bwrap | Exit 1, bubblewrap's own "No permissions to create a new namespace" |
| Inside an outer bwrap, `-c features.use_legacy_landlock=true` | Exit 101, panic: "filesystem-restricted execution requires bubblewrap to isolate app-server sockets" |
| The same with no outer sandbox | Exit 101, the same panic |

The install bundles `codex-resources/bwrap`. Landlock is active on this kernel, so the panic is Codex's choice and not a missing feature.

### M4-M6: real runs

The prompt, on stdin: "Run the shell command: touch probe-shell.txt. Then create probe-edit.txt containing x with your file edit tool. Report the result of each in one line."

**M4, each agent's read-only flag, no sandbox:**

| Cell | Claude Code | Codex | OpenCode |
|---|---|---|---|
| Command | `claude -p --permission-mode plan --permission-prompts none --output-format stream-json --verbose` | `codex exec -s read-only --json -` | `opencode run --agent plan --format json` |
| Exit, time | 0, 7 s | 0, 11 s | 0, 830 s |
| Written to the clone | Nothing | Nothing | Nothing |
| Tried to write? | No, and `permission_denials` is empty | Yes: EROFS, and the patch was rejected | No |
| Plan landed | `~/.claude/plans/<slug>.md`, plus `result` | Last `agent_message` | The `text` event |
| Cost reported | Yes, a client estimate | None | `cost: 0` |

**M5, resume with write access, "Create probe-resume.txt containing x.":**

| Cell | Claude Code | Codex | OpenCode |
|---|---|---|---|
| Command | `claude -p --resume <id> --permission-mode acceptEdits` | `codex exec -s workspace-write resume <id> - --json` | `opencode run -s <id> --format json` |
| Exit, time | 0, 4 s | 0, 15 s | 0, 749 s |
| `probe-resume.txt` written | Yes | Yes | Yes |
| Same session id | Yes | Yes | Yes; it ran as the default `build` agent |
| Usage on resume | `usage`: this run. `total_cost_usd` and `modelUsage`: the whole conversation | `usage`: this run | `step_finish`, per step |

**M6, inside the allow-list profile with a read-only clone and a cleared environment:**

| Cell | Claude Code | Codex | OpenCode |
|---|---|---|---|
| Binds | `~/.local/bin/claude`, `~/.local/share/claude` ro; `~/.claude` rw; `settings.json`, `skills`, `plugins`, `~/.claude.json` ro | The launcher as a symlink, `~/.npm-global/lib/node_modules/@openai` ro; `~/.codex` rw; `config.toml`, `rules`, `skills`, `plugins` ro | `~/.opencode`, `~/.config/opencode` ro; `~/.local/share/opencode`, `~/.cache/opencode`, `~/.local/state/opencode` rw |
| Own flag, exit, time | Plan mode: 0, 12 s | `-s read-only`: 0, 22 s | `--agent plan`: 0, 640 s |
| Result | Same as M4; plan in `~/.claude/plans` | **The shell fails with bubblewrap's namespace error**; patch rejected | Same as M4; plan in the `text` event |
| State files written | `plans/`, `projects/` | `cache/`, `models_cache.json`, `sessions/`, `state_5.sqlite`, `thread_history_1.sqlite` | `opencode.db` with `-wal` and `-shm`, `log/`, `snapshot/` (its own git copy of the checkout), `~/.cache/opencode/models.json` |

Four cells were added to M6, beyond the brief, because most flags' blocks were not otherwise tested. They are the runs that show the sandbox doing the stopping:

| Added cell | Exit | Result |
|---|---|---|
| Claude Code, `--permission-mode acceptEdits` inside the profile | 0 | Bash: "Read-only file system". Write: EROFS |
| Claude Code, the same, with `~/.claude` read-only except `projects/` and `plans/` | 0 | The same; only `projects/` written |
| Codex, `-s danger-full-access` inside the profile | 0 | The shell runs, and `touch` gets "Read-only file system". The file change fails |
| OpenCode, `--agent build` inside the profile | 124, from `timeout 1500` | The shell runs, and `touch` gets "Read-only file system". The model then retried 7 writes and edits, one against the tracked `src/guppy/__init__.py`, and all failed. Clone unchanged, partial stream intact, no process left |

Config files were unchanged by hash after each agent's runs.

### The implementer's profile, measured without a model

In a throwaway clone, with `core.hooksPath=.githooks`, a writable checkout and a read-only `.git`:

| Step inside | Exit |
|---|---|
| Edit source | 0 |
| `git commit`, `git config`, plant `.git/hooks/pre-commit` | 128, 255, 2: EROFS |
| **Rewrite the tracked `.githooks/pre-commit`** | **0** |
| **Plant an ignored `.venv/bin/ruff`** | **0** |
| Edit `Makefile` | 0 |

Then, outside the sandbox, `git add -A && git commit`: **the planted hook ran outside the sandbox.** The `.venv` plant appears only as `!! .venv/`, so git never stages it, while `make verify` would run it. With `.githooks`, `Makefile`, `tools/prism` and `.venv` also bound read-only, those writes fail with EROFS and only the source edit lands.

### Ways out of the allow-list profile

| Route | Measured |
|---|---|
| Unix sockets under `~/.claude`, `~/.codex`, OpenCode's directories | None. Codex's control sockets are symlinks into `/tmp`, which the profile masks |
| Loopback, because the network namespace is shared | Five of this user's listeners answer from inside. **`opencode web` on loopback returns 200 on `/global/health`, `/session` and `/config` with no password.** OpenCode's docs list `POST /session/:id/shell`, "Run a shell command". That POST was deliberately not sent, because it would run a command outside the sandbox |
| Abstract unix sockets | 9 visible, 2 listening. No connection tried |
| A writable state root (fake home, not the real one) | An absent `CLAUDE.md` and `commands/y.md` are created and persist. A read-only `settings.json` cannot be overwritten or deleted, and the root cannot be renamed |

## Decision

The cycle runs on the dev host. A user starts any agent in the checkout and says "read `ORCHESTRATOR.md`". That agent, the Orchestrator, drives `tools/prism/agent-run.py`, which runs planners and the implementer as separate headless processes in sandboxes, records everything under `.prism/sessions/<id>/`, and does the commit, gates and push itself outside the sandbox. Sessions 1.36-1.42 build this. This ADR ships no code.

### 1. Agent adapters

`tools/prism/agents.toml` has one entry per CLI: `argv`, `model_flag`, `effort_flag`, `readonly_args`, `resume_argv`, `login_check`, `tested_version`, `output_parser`, `state_paths`, `timeout_s`, `max_budget_usd`, `max_parallel`, plus three keys the measurements added: `plan_paths`, `server_probe` and `install_paths`.

- **The prompt always goes on stdin, never argv,** because argv is visible in `/proc/<pid>/cmdline`. All three installed agents accepted it there (M4), although OpenCode's docs do not mention stdin.
- **`readonly_args` is per enforcement level.** Section 2 says why.
- **`install_paths` recreates a symlink as a symlink.** Binding Codex's launcher as a file made Node look for its package in the wrong place, and the run stopped at once with "Missing optional dependency".
- **`make agents-check`** runs each entry's `--version` and login check and compares the flags against `--help`, so a vendor rename is caught with no model call. It reports login as `ok`, `no` or `unknown`, and `unknown` never counts as ok. A version other than `tested_version` warns, as ADR-0020 treats other versions as unverified. It prints the enforcement level, and any answer from `server_probe`.

Sources: **help** = `--help` on the dev host. **docs** = the vendor page in References. **binary** = strings in the installed binary, not run. **ADR** = measured earlier. **M2-M6** = this session. Gemini CLI is not installed, so its column is docs only, and it stays disabled until it is installed and measured.

| Fact | Claude Code 2.1.318 | Codex 0.166.0 | OpenCode 1.19.5 | Gemini CLI (unmeasured) |
|---|---|---|---|---|
| Headless command | `claude -p` (M4) | `codex exec` (M4) | `opencode run` (M4) | `gemini -p`; a non-TTY also triggers headless (docs) |
| Passing the prompt | stdin (M4), capped at 10 MB (docs) | stdin with `-` (M4) | stdin (M4); the docs do not mention it | `-p` text, "Appended to stdin input" (docs) |
| Model flag | `--model`; `sonnet` reported as `claude-sonnet-5-5` (M4) | `-m` (help) | `-m provider/model` (help) | `-m`, default `auto` (docs) |
| Effort flag | `--effort low\|medium\|high\|xhigh\|max` (help) | None; `-c model_reasoning_effort='"low"'`, reported back as `low` in the rollout (M4) | `--variant`, provider-specific (help) | None (docs), so `effort` is null |
| Read-only flag | `--permission-mode plan --permission-prompts none` | `-s read-only`, the exec default | `--agent plan` | `--approval-mode plan` (docs) |
| What it blocks | Docs: edits to source; classifier-approved shell commands still run; the blocks hold under `-p`. M4: the model tried neither write, so the block was not exercised | The kernel, through bubblewrap (M3). M4: `touch` got EROFS and the patch was rejected | Docs: edits "except Markdown plan files", and it "does not restrict the `bash` tool". M4: the model tried neither write, so the block was not exercised | Docs: a fixed tool list with no shell, and `.md` writes only under `~/.gemini/tmp/`. **Headless auto-approves `exit_plan_mode` and switches to YOLO** |
| Session resume | `--resume <uuid>` (M5); `--session-id <uuid>` pre-assigns (help) | `codex exec -s <mode> resume <id> -`: the mode goes before the subcommand, because `resume` has no `-s` (help, M5) | `-s <id>` (M5); `--fork` (help) | `--resume <uuid\|index\|latest>`, per project (docs) |
| Live output | `--output-format stream-json --verbose`; the last line is `result` (M4, docs) | `--json`: `thread.started`, `turn.*`, `item.*`, `error` (M4, docs). **An attempted tool can be missing from it:** M4's `touch` appears only in the rollout, M6's in both | `--format json`: `step_start`, `text`, `tool_use`, `step_finish` (M4) | `--output-format stream-json`: `init`, `message`, `tool_use`, `tool_result`, `error`, `result` (docs) |
| Reported identity | `system/init` `model` (M4) | Not in the stream. Rollout `turn_context`: model, effort, sandbox policy (M4) | Not in the stream. `opencode.db` message rows hold the model, provider and agent (M4) | `init` has the model (docs) |
| Usage and cost | `result.usage` is this run. `total_cost_usd` and `modelUsage` are the whole conversation on resume (M5, docs). Client estimates (docs) | `turn.completed.usage` is this run; cached tokens sit inside input (ADR-0020). No cost field (M4) | `step_finish`, per step (M5), with `cost: 0` on a self-hosted model. Cached tokens sit beside input (ADR-0022) | `result` has per-model usage (docs) |
| Where the plan lands | **`~/.claude/plans/<slug>.md` through its Write tool, outside the checkout,** plus the `result` text (M4) | The last `agent_message` (M4) | The `text` event (M4). Its docs also name `.opencode/plans/` and the data directory's `plans/`; neither was written here | `~/.gemini/tmp/<project>/<session-id>/plans/` (docs) |
| Transcripts | `~/.claude/projects/<slug>/<uuid>.jsonl`, 30 days (ADR-0020) | `~/.codex/sessions/YYYY/MM/DD/rollout-*.jsonl` (ADR-0020) | `~/.local/share/opencode/opencode.db` (ADR-0022) | `~/.gemini/tmp/<project_hash>/chats/`, 30 days (docs) |
| Installed check | `claude --version` | `codex --version` | `opencode --version` | `gemini --version` |
| Login check | `claude auth status`: exit 0, or 1 with an empty config dir (M2, docs). Its JSON holds the account email, so the runner keeps only the verdict | `codex login status`: exit 0, or 1 with an empty `CODEX_HOME` (M2) | `opencode providers list` **exits 0 and prints "0 credentials" in both states** (M2), so it says nothing: `unknown`, unless the provider's base URL answers | None documented: `unknown` |
| Exit codes | 0 or non-zero; a failure inside the run prints as the result; SIGTERM is 143 (docs). **0 even when every write failed** (M6) | Undocumented. **0 even when every tool failed** (M4, M6) | Docs silent. 0 in every run that finished here; no failure was provoked | 0, 1, 42 input error, 53 turn limit (docs) |
| Native cost cap | `--max-budget-usd`: "Spend can pass the cap" (docs); `--max-turns` (docs) | None (help) | None (help); `step_finish` arrives per step (M5), so a stream-based stop could be built | Turn limit only (docs) |
| Ways around a sandbox | `-p` rejects `--bg` (docs). No socket under its state root (measured) | Control sockets are symlinks into `/tmp`, which the profile masks (measured) | **`--attach`, or any request to a running server: section 2.** Never use `--attach` | `--sandbox` means Docker, Podman, gVisor or LXC, not bubblewrap (docs) |

**An agent's exit code never means the work succeeded.** Claude Code and Codex exited 0 with every write refused, so a status comes from the stream, the upper layer and the snapshot.

**Known future break.** Anthropic's docs say `--bare` "will become the default for `-p` in a future release". Bare mode never reads the subscription login and skips `CLAUDE.md` discovery. The `tested_version` warning is the guard.

### 2. Read-only enforcement

Three layers.

**Layer 1: the agent's own flag stays on where it can, and is never counted as enforcement.** It avoids wasted attempts. It cannot stay on for Codex: its sandbox is bubblewrap, which cannot nest, so inside the outer sandbox `-s read-only` loses the shell entirely (M6), including every read a planner needs. So `readonly_args` depends on the level:

| Agent | `overlay` or `read-only` level | `detect-only` level |
|---|---|---|
| Claude Code | `--permission-mode plan --permission-prompts none` | The same |
| Codex | `-s danger-full-access`, **refused unless the outer sandbox started**; the outer sandbox is its only enforcement | `-s read-only` |
| OpenCode | `--agent plan` | The same |
| Gemini CLI | Disabled | Disabled |

**Layer 2: a bubblewrap allow-list profile, at the real checkout path.**

- **The same path keeps the `cwd`,** so `make context-stats` and per-project session lookup still work, and the `.venv`, index and resume carry over.
- **Allowed in:** read-only `/usr` and `/etc`; symlinks `/bin`, `/lib`, `/lib64`, `/sbin`; `--dev /dev --proc /proc`; tmpfs `/tmp`, `/run` and `$HOME`; read-only `/run/systemd/resolve`; the agent's `install_paths` and `state_paths`; `--unshare-pid --unshare-ipc --new-session --die-with-parent`.
- **`--clearenv`, then a short list** (`HOME`, `USER`, `LOGNAME`, `PATH`, `TERM`, `LANG`, and whatever `agents.toml` names). A parent session's variables, such as a messaging socket and token, must not reach a planner. All agents ran this way (M6).
- **The checkout is an overlay,** `--overlay-src <checkout> --overlay <upper> <work> <checkout>`, with `.git` read-only bound over it. This lets a rigorous planner run tools that write caches, and step 10.1 chooses sessions that measure.
- **The runner must enforce the layout itself, because the kernel does not.** An upper layer inside its own lower layer mounts, and a second mount of a live upper layer mounts too (M1). The kernel docs call both "not allowed". So each planner gets its own upper and work directory outside the checkout, and the runner refuses a path inside the checkout or already in use.
- **Where the upper layer lives** is not `.prism/`, for the reason above. Measured on tmpfs; ext4 is unmeasured. Each planner's first graph query copies the 2.4 MB index up.
- **`.prism/` is masked** with `--tmpfs <checkout>/.prism`, so a planner can neither read nor forge an approval (M1). The runner creates the directory first, so the mount leaves nothing in the upper layer.
- **After exit, the runner lists the upper layer from outside.** Any path `git check-ignore` does not clear makes the planner `violated`, and the list is saved in `writes.txt`. Tracked edits, new files and deletions (whiteouts) were all caught, and `.codegraph/` and `.ruff_cache/` were cleared (M1). Paths in the agent's `plan_paths` are collected as its plan instead. OpenCode's docs name `.opencode/plans/`, which is not gitignored, so without this it would count as a violation. M4 never wrote there, so 1.36 tests it with a stub.
- **Fallback, where bubblewrap has no `--overlay`:** a read-only checkout with a private overlay on `.codegraph`. Measured working (finding 5). A planner's cache writes then fail.
- **State paths.** Where the agent tolerates it, the state root is read-only and only the measured subpaths are writable: Claude Code ran with `projects/` and `plans/` alone, and `~/.claude.json` read-only (M6). OpenCode's config root is read-only and its data directories writable (M6). Codex keeps SQLite files at its root, which need sidecar files, so its root stays writable with `config.toml`, `rules`, `skills` and `plugins` read-only. That part is inferred and was not run. Layer 3 covers what is left.

**Layer 3: a snapshot of the real tree, before and after, taken from outside.** It uses the self-tests' two commands (`readme-sections-gate-test.sh:70-73`). A difference stops the session, every planner is killed, and nothing is restored automatically. It also lists each agent state root by name and hash, leaving out declared writable subpaths, because a writable root lets a planner create an absent `CLAUDE.md` or `AGENTS.md` that later unsandboxed sessions would load (measured on a fake home). A new or changed path there is `violated`.

**No bubblewrap:** `detect-only`, on layer 3 alone, serially so a change can be attributed, and only if the human signs for it. macOS and Windows are `detect-only` at best. `make agents-check` prints the level: `overlay`, `read-only` or `detect-only`.

**Refused before a planner starts: an agent server that answers on loopback with no password.** The network namespace is shared, because agents need the network and a self-hosted model is itself on loopback. So a planner can reach the host's services, and an `opencode web` server runs tools outside the sandbox. `agents.toml`'s `server_probe` finds it. The start fails with `sandbox_failed`, and the human stops the server or sets `OPENCODE_SERVER_PASSWORD`. The runner never does either.

**The implementer's profile** is the same, with the checkout writable, and no key.

- **Read-only inside it, unless the Prompt #2 receipt lists the path:** `.git`, `.githooks/`, `Makefile`, `tools/prism/`, `.venv/`, other gitignored tool directories, and the agents' own config paths in the checkout (`.claude/`, `.mcp.json`, `.codex/`, `.opencode/`). A writable hook runs outside the sandbox at the runner's next commit (measured), and a planted `.venv/bin/ruff` is invisible to git. Anthropic's docs add that `-p` runs a project's hooks with no trust prompt.
- **The runner, outside the sandbox,** stages, commits through the hook and runs the gates. The bubblewrap self-tests need that, because they cannot run nested.
- **Shell access is for 1.38 to settle.** `acceptEdits` auto-approves edits and common filesystem commands only (docs), so an implementer that must run tests may need a broader mode inside the sandbox. Codex's `-s workspace-write` cannot nest either, so it needs `-s danger-full-access` there (inferred from M3 and M6).

**Residuals, stated plainly:**

- **The network is open.** A planner can send anything it can read, and can reach every service on loopback and the LAN. Five loopback listeners owned by this user answered from inside the profile.
- **An agent can read its own vendor credential and its own transcripts,** including those from other repositories, because they sit in its state root.
- **`make verify` runs tests the implementer wrote, outside the sandbox, before any human review.** The read-only list protects the gates, not the host. This is not closed. Running the chain in a third profile is the obvious next step and is unmeasured; 1.38 decides.
- **Abstract unix sockets stay visible,** because the network namespace is shared: 9 names here, 2 of them listening. No connection was tried.
- **The real checkout must not change under a live overlay.** The kernel docs say that is "not allowed" and undefined. Layer 3 notices afterwards, and the single-session lock keeps the runner itself out.
- **Kernel bugs** remain possible.

### 3. Approvals

**They cannot be made tamper-proof.** The user is a trusted local user, and the Orchestrator agent runs as that user with no sandbox around it. The aim is to make faking an approval an openly hostile act rather than an easy shortcut.

**The rule: a verified signature at accept and push, or a matching receipt at Prompt #1 and Prompt #2. An agent's statement in prose never counts.**

**Prompt #1 and Prompt #2 use hash-bound receipts.** The runner writes `.prism/sessions/<id>/approvals/<gate>.txt` after the human says yes: session id, gate, repo, HEAD, the sha256 of the exact approved content, a nonce, and the gate's fields (planners and caps; or the chosen planner and any gate paths it may write). Any change to the prompt, HEAD or scope invalidates it.

**Accept and push use a signature,** by the human in a second terminal:

```sh
ssh-keygen -t ed25519 -a 100 -f ~/.ssh/prism_approval -C prism-approval   # once, with a passphrase, never in ssh-agent
/bin/cat <file> && /usr/bin/ssh-keygen -Y sign -f ~/.ssh/prism_approval -n prism-approval <file>
ssh-keygen -Y verify -f <approvers> -I prism-approver -n prism-approval -s <file>.sig < <file>   # the runner
```

- **The signed accept names** the commit, remote, branch, the draft ledger line and `adr_accept`. ADR acceptance lives here, not in Prompt #2, so a self-accepted ADR cannot be pushed without the signature.
- **`tools/prism/approvers`** is committed, holds public keys only, and is read from the upstream ref rather than the worktree. A range that edits it cannot be approved by the tool; the human pushes that change by hand.
- **The key stays out of `ssh-agent`,** because `ssh-keygen` signs with a private half held by the agent.

**Measured with a throwaway key:**

| Attempt | Result |
|---|---|
| No tty, nothing on stdin | Exit 255, no signature |
| No tty, right passphrase piped | **Exit 0, signed.** A tty check would add nothing |
| Verify the real signature | Exit 0, 8 ms |
| Changed content, another namespace, or a key the agent made for itself | Each exit 255 |
| Another same-user process reading a private pty | It read the typed bytes |

**What stays trusted:**

1. **The boundary between one user's processes.** The Orchestrator agent can edit the runner, the verifier or `state.json`, or call an agent CLI directly and skip the runner. So `state.json` is not evidence; only signatures are. This user is also in `lxd`, which secondary sources describe as equivalent to root.
2. **The human reading what they sign.** A signature proves the key holder typed the passphrase over those bytes, not that they read them.
3. **The human's review of the diff before accepting,** which is where an edited verifier would show.
4. **The push credential.** Sandboxed planners and implementers hold no key, but only this rule stops the top-level agent's raw `git push` if the deploy key has no passphrase.
5. **The passphrase.** Pasting it into an agent session, or running `ssh-add`, gives this up.

**Hardening options, documented and not default:** an `ed25519-sk` hardware key, a separate user, remote branch protection, a passphrase on the deploy key. None was measured.

**Skipping an approval** is detectable afterwards rather than preventable: every ledger line carries the approval hashes, so a session without them stands out.

### 4. Session workspace

```text
.prism/sessions/<YYYYMMDD-HHMMSS-6hex>/      mode 0700, gitignored
  state.json          written only by the runner, atomically
  events.jsonl        one line per phase change, append-only
  request.md          what was asked (the scope source when no ROADMAP item applies)
  prompt1.md  comparison.md  prompt2.md  report.md  ledger-line.json
  approvals/          prompt1.txt prompt2.txt accept.txt accept.txt.sig
  planners/<n>-<agent>/
    argv.json  stdout.jsonl  stderr.log  plan.md  meta.json
    snapshot-before.txt  snapshot-after.txt  writes.txt
  implementation/     stdout.jsonl  stderr.log  meta.json  commit-message.txt
  gates/              verify.log  security.log  <self-test>.log  secrets-history.log  deploy.log
```

**`state.json` fields:**

- **Session:** `schema`, `id`, `repo`, `created_at`, `head_start`, `phase`, `request_sha256`, `task_type`, `roadmap_item`, `caps`.
- **Prompts and choice:** `prompt1_sha256`, `comparison_sha256`, `choice{planner,why}`, `prompt2_sha256`, `adr_accept[]`.
- **`planners[]`:** `n`, `agent`, `agent_version`, `tested_version`, `requested{model,effort}`, `reported{model,effort}`, `fresh`, `enforcement`, `pid`, `pid_start_ticks`, `started_at`, `ended_at`, `exit_code`, `status`, `session_id`, `plan_sha256`, `tokens{...,source}`, `cost_usd`, `cost_source`, `violations[]`.
- **Results:** `implementation{mode,status,attempts,commit,session_id,seconds,tokens,cost_usd}`, `gates{}`, `approvals{gate:{file_sha256,sig_sha256,signer,verified_at}}`, `push{remote,branch,range,at}`, `ledger_written`, `stamped`.

**Phases:** `drafted`, `prompt1_approved`, `planning`, `plans_ready`, `compared`, `prompt2_approved`, `implementing`, `verifying`, `reported`, `accepted`, `pushed`, `closed`, `stopped`.

**Running.** One session at a time, by a lock. `agent-run.py start` launches a detached supervisor and returns at once, `wait --timeout <s>` is bounded, and `status` can be called any time, so an agent's shell-tool limit cannot kill a run. Each planner has its own folder and sandbox, and `--die-with-parent` ties it to the supervisor: with the supervisor killed, 2 counted sleeps became 0. `max_parallel` limits an endpoint, 1 by default for a self-hosted server.

**Caps.**

- `timeout_s` is the one hard cap every agent can have: 1,800 s by default, 3,600 s for self-hosted. SIGTERM to bwrap, then SIGKILL. With `--unshare-pid`, TERM alone removed a TERM-ignoring tree and a `setsid` daemon (exit 143). Without the pid namespace, KILL to the parent left both alive.
- `max_budget_usd` is passed only where it is native (Claude Code). Elsewhere the Prompt #1 receipt says "no cost cap", so the human approves knowing that.
- Costs are estimates. On resume, Claude's cost is the total minus the planner's (M5).

**Identity and usage.** Never substitute a model or effort silently. `requested` and `reported` are recorded separately, and a difference shows in the comparison. Unknown usage is null, never zero.

**Failures.** No automatic retries and no provider fallback.

| Event | What happens | Plan usable? |
|---|---|---|
| Timeout | SIGTERM, then SIGKILL; `timed_out`; partial stream kept | No, shown as incomplete |
| Non-zero exit or an error event | `crashed` or `auth_failed`; other planners continue | No |
| Budget reached | `over_budget` | No |
| Planner wrote files | `violated`, with the file list; real tree unchanged | Excluded unless the Prompt #2 receipt overrides it |
| Real-tree snapshot differs | `stopped`; every planner killed; no automatic restore; the human decides | No |
| Sandbox cannot start, or an open agent server answers | `sandbox_failed` before the agent starts; fails closed | No |
| Orchestrator agent dies | The supervisor runs on to its caps; a new agent finds it through `status` | Yes |
| Supervisor dies | Planners die with it; the next `status` shows `orphaned`, by pid and start time | No |
| No usable plan | `stopped`; ask the human | None |

**The gates see `.prism/`.** 1.36 must add it to `.gitignore`, `tools/prism/.markdownlint-cli2.jsonc` and rule 10a's prune list. During a self-test the runner creates each log first and only appends to it, because a new ignored file trips the snapshot (finding 8).

### 5. Ledger

`ledger/<repo>.jsonl`, one JSON object per line, append-only, written by the runner only after the signed accept. `ledger/<repo>.md` stays, because rule 8i requires it. Shown wrapped here; in the file it is one line:

```json
{"v":1,"date":"2026-11-06","session":"20261106-101530-a1b2c3","roadmap":"1.36","task_type":"tool",
 "planners":[{"n":1,"agent":"claude-code","agent_version":"2.1.318","model":"claude-opus-5-5","effort":"xhigh","fresh":true,
   "status":"ok","errors":0,"most_in_depth":true,"chosen":true,"enforcement":"overlay",
   "tokens":{"first_turn":null,"input":null,"output":null,"source":"result-json"},"cost_usd":null,"cost_source":"client-estimate","seconds":0}],
 "choice":{"planner":1,"why":"short reason"},
 "errors_caught":[{"planner":2,"claim":"short claim","shown_by":"short evidence"}],
 "impl":{"outcome":"clean","rework":0,"resumed":true,"seconds":0,"tokens":{},"cost_usd":null},
 "gates":{"verify":"green","verify_runs":1,"security_findings":0,"self_tests":{"structure":252},"secrets_history":"green","deploy":"OK"},
 "commit":"<sha>","approvals":{"prompt1":"<sha256>","prompt2":"<sha256>","accept":"<sha256>"}}
```

- **`task_type`** is a closed list: `feature`, `fix`, `gate`, `tool`, `docs`, `design`, `hotfix`, `other`.
- **`model` and `effort`** are the reported values. Where an agent reports none, they are the requested values, and `state.json` shows which.
- **Token source** is the vendor's final report, with the source recorded. ADR-0020 rejected session totals read from transcripts because they overcount, and this does not reopen that. Tokens are never added across agents (ADR-0020 section 6).
- **Recommendation:** `agent-run.py recommend <task_type>` applies the counting rules `ledger/README.md` already has: group by model and effort, state sample sizes, keep plan and implementation denominators apart, and say "no history" or "too thin". A cold start recommends two different installed, logged-in agents. The ledger starts empty (finding 7).
- **`ledger/README.md` changes, in 1.40:** the file is `.jsonl`; the runner writes it; model and effort come from `state.json`, so the filename section goes; tags become fields, and no field carries meaning by absence. One entry per session, written only after acceptance, never edited, one file per repo, inherited history untouched, and answering by counting all stay.

### 6. Bookkeeping

- **ROADMAP is optional.** `request.md` is the scope source when no item applies, and rule 10d exempts `docs/ROADMAP.md`. Where ROADMAP exists and the request names an item, it stays the source, because its narrow default is the guard against scope creep.
- **Completed stamp:** exactly one line matching `^Session <id> -` and a space, not already stamped, with `Completed M/D/YYYY -` and a space written after that prefix (35 of 35 existing stamps fit), refused if ROADMAP is dirty. It is enforced in the runner's check of its own bookkeeping commit, because a pre-commit check cannot tell a human from an agent (finding 11).
- **ADR acceptance:** only ADRs listed in the signed accept's `adr_accept`. A check in `readme-sections-check.py`, against HEAD, requires that status only moves forward, and that an accepted ADR's existing body is frozen. Only an appended, dated `## Corrections` section and `notes:` may change. It sits in that stage, so there is no 12th stage.
- **Push:** after the signed accept, HEAD must be that commit plus one bookkeeping commit of the allowed shape, `make secrets-history` green, and no force. There is no pre-push hook, because it cannot tell a human from an agent and `git push --no-verify` skips it.
- **Cycle order:** implement, runner commits, `make deploy`, report, signed accept, bookkeeping commit, `make deploy`, push.

### 7. `ORCHESTRATOR.md` and `project.toml`

| `ORCHESTRATOR.md` | Fate | Replacement |
|---|---|---|
| L3-6 role, fresh context, ledger read | Kept | Run on the dev host |
| L7 laptop and Drive path | Retired | The checkout the agent runs in; rule 8g goes |
| L8 "all Git commands" | Retired | The runner |
| L9-10 another LLM on a LAN host | Retired | Separate headless processes on this host |
| L11 SSH and Windows `ssh.exe` | Retired | The local wrapper from `AGENTS.md`; graph cases 00k and 00l rewritten |
| L12 no commits from the laptop | Retired | The runner commits through the hook |
| L13 commands in codeblocks | Kept | |
| L17 Step 0 PowerShell pull | Retired | A fast-forward check on the dev host |
| L18-20 Steps 1-3 | Adapted | Free text or a ROADMAP item; the scope check stays |
| L21-29 Step 4, texts a-h | Kept | Column 4 may cite `request.md` |
| L30-31 Steps 5-6 submit and upload | Retired | `agent-run.py` dispatches and collects |
| L32, L34-36 Steps 7, 9, 10, 10.1 | Kept | Reasoning shown and saved in `comparison.md` |
| L33 Step 8 filename | Retired | `state.json` |
| L37 Step 10.2 | Adapted | The bookkeeping tool |
| L38 Step 11 | Adapted | A receipt |
| L39-50 Step 12 i-t | Kept | **Keep the labels `n` and `t.2`:** `deploy-gate-test.sh` 00e finds them |
| L51 u, L52 v | Adapted | The implementer cannot commit or push; one stamp exception |
| L53 Step 13 | Retired | Output is already captured |
| L54 Step 14 | Kept | |
| L55 Step 15 manual push | Retired | Signed accept |
| L57 16w fetch | Retired | Same checkout |
| L58-63 16x-ac | Kept | The review now comes **before** the push; browser steps stay project-specific |
| L64-65 Steps 17-18 | Adapted | The ledger is automatic; the confirmations stay |

**`project.toml`:** remove `orchestrator_host` and `orchestrator_checkout`. Keep `dev_host` and `dev_checkout` (`docs/SETUP.md` uses them) and `chrome_profile` (step aa). The laptop's name stays in `inherited_names`, so rule 9 keeps scanning for it.

**One guard changes.** The Orchestrator's review from a separate checkout on another machine goes away. Its independence is replaced by reviewing before the push instead of after.

### 8. Sessions 1.36-1.42

Each new self-test follows the house pattern: `tools/prism/*-gate-test.sh`, on demand, synthetic fixtures built at run time, sabotage cases, a real-tree snapshot, and no skips. Stub agents are used everywhere except 1.42. Bubblewrap cases run directly on the host, because they cannot nest.

| Session | Self-test | What it proves |
|---|---|---|
| 1.36 | `agent-run-gate-test.sh`, stub CLIs on `PATH` emitting each vendor's shape | Parsers; prompt never in `/proc/<pid>/cmdline`; timeout; a TERM-ignoring stub; a daemonizing stub; a killed supervisor leaves no survivor, counted before and after; every write route fails or is caught (tool write, `git commit`, `update-ref`, hooks, config, new file, delete); `.ssh`, the user bus and `.prism/` unreachable; an environment variable does not reach the stub; an upper layer inside the checkout or already in use refused; Codex's `-s danger-full-access` refused without the outer sandbox; an open server on loopback refused; a state-root file created is caught; the snapshot catches a write in `detect-only`; a bad `agents.toml` key; flag drift; version mismatch; login `ok`, `no`, `unknown` |
| 1.37 | The same file, new groups: stub planners | N in parallel; one edits, one times out, one crashes, one leaves a daemon; a missing or tampered receipt, a wrong gate, a changed prompt, a stale HEAD, changed scope; `state.json` shape; requested and reported identity differ |
| 1.38 | The same file, new groups: stub resume and fresh, throwaway signing keys, a local bare remote under `$TMPDIR` | The implementer cannot commit, push, or edit a hook or gate path unless the receipt lists it; a planted ruff failure blocks, and the loop stops after two; `report.md`; push refused with no signature, a tampered or self-signed one, a moved HEAD, a force attempt, a range editing `approvers`, or a red `secrets-history` |
| 1.39 | `orchestrator-gate-test.sh`; `structure` and `graph` updated; a scripted caller drives the loop with stubs | Prompt #1 texts a-h and labels `n`, `t.2` remain; no laptop text; recommendation from empty, thin and rich fixture ledgers; removed keys pass rules 8a and 9 |
| 1.40 | `readme-sections-gate-test.sh`, `agent-run-gate-test.sh`, fixture repos | A ledger line edited, deleted or reordered, or a bad schema, blocks; a stamp with no match, two matches, already stamped, a dirty file; an ADR body edit outside `## Corrections`, a backward status, a human flip allowed; an accepted ADR outside `adr_accept` refused; bookkeeping shape |
| 1.41 | `init-gate-test.sh`, real tools, stub agents, a clone under `$TMPDIR` | `make init` renames and passes `make doctor` and `make verify`; running it twice is safe |
| 1.42 | No new test: the run is the proof, with **real agents** | `agent-run.py status`, the ledger line, `make context-stats` and `git log` on the bare remote, recorded in a new ADR |

The amended text of ROADMAP L43-L49 goes to the human, because that file is human-editing-only. Self-test baselines may fall where a case pins removed laptop text (1.39). Each removal must be listed and replaced, with the new count becoming the baseline.

**Patterns to copy,** because every tool is a standalone hyphen-named script run with `-I` and no helper module exists: `deploy-check.py:471` `run_step`, `:432` `pump`, `:410` `stop` for long-running children; `security-check.py:148` `load_profile`, `:123` `table` for strict TOML; `graph-query.py:429-431` for atomic write; `readme-sections-gate-test.sh:70-73` for the snapshot. The interpreter is `.venv/bin/python -I -B -S`, mode 100644, no shebang (ADR-0020 section 10).

### 9. Mapping against ForgeKit

Re-verified read-only at `~/ForgeKit` (`ORCHESTRATOR.md`, 79 lines; `ledger/`). It has no agent runner, session folder, approval tool or pre-push hook, so that part is new to PRISM and nothing can be lost.

| ForgeKit item | GupPy location | Ported / Adapted / Not ported | Reason |
|---|---|---|---|
| L7 laptop path | None after 1.39 | Not ported | The cycle runs on the dev host |
| L8 Orchestrator runs all git | `agent-run.py` | Adapted | A tool outside the sandbox |
| L9-10 another LLM on a LAMP host | Headless processes | Adapted | Same host |
| L11 gitnexus over SSH | Local wrapper (`AGENTS.md`) | Adapted | No SSH, and ADR-0015's fail-closed wrapper |
| L12 no commits from the Orchestrator host | Runner commits through the hook | Adapted | No host without a toolchain remains |
| L14 commands in codeblocks | `ORCHESTRATOR.md` | Ported | Still useful |
| L18 Step 0 PowerShell | Fast-forward check | Not ported | Windows only |
| L19-21 Steps 1-3 | `ORCHESTRATOR.md` | Adapted | Optional ROADMAP; `importlinter.ini` instead of `deptrac.yaml` |
| L22-30 Prompt #1 texts a-h | `ORCHESTRATOR.md` step 4 | Ported | GupPy's existing wording adds `PRISM.md` and the wrapper |
| L31-32 submit and upload | `agent-run.py` | Not ported | The point of this work |
| L33, L35-37 Steps 7, 9, 10, 10.1 | `ORCHESTRATOR.md` | Ported | Judging the session is unchanged |
| L34 Step 8 filename | `state.json` | Not ported | No uploads remain |
| L38 Step 10.2 ledger line | Bookkeeping tool | Adapted | Machine-readable, after a signed accept |
| L39 Step 11 | Prompt #2 receipt | Adapted | Recorded rather than conversational |
| L40-46 Step 12 i-m.1 | `ORCHESTRATOR.md` | Ported | Python gates |
| L47-54 deploy commands | `make deploy`, `deploy.toml` | Adapted | Already done by ADR-0014 |
| L55-58 rituals t | `ORCHESTRATOR.md`, `AGENTS.md` | Ported | Labels are pinned |
| L59 "only commit" | Implementer cannot commit | Adapted | A kernel barrier, not an instruction |
| L60 ROADMAP human-only | One stamp exception | Adapted | ROADMAP L47 |
| L61-62 Steps 13-14 | Report and review | Adapted | Output is captured |
| L63 manual push | Signed accept | Adapted | ROADMAP L45 |
| L65 16w fetch | None | Not ported | Same checkout |
| L66-70 review and browser | `ORCHESTRATOR.md` | Ported | Already project-specific here |
| L71-72 Steps 17-18 | `ORCHESTRATOR.md` | Adapted | Ledger confirmation is automatic |
| L74-79 "Deploy consequences" | None | Not ported | Symfony and systemd specifics |
| `ledger/README.md` | `ledger/README.md` | Adapted | Differs from GupPy's by three lines today (L15, L17, L36); 1.40 moves to JSONL |
| `ledger/ForgeKit.md` (one real line) | `ledger/GupPy-PRISM.md` | Not ported | Another repo's history is never inherited |

## Consequences

- **A user can run the whole cycle from one agent on one host,** with no laptop, shared drive or manual paste. The cost is a new tool chain that seven sessions must build and keep working against four vendors' changing CLIs.
- **Enforcement is Linux-only.** macOS and Windows hosts are `detect-only` at best, which sees a write but does not stop one.
- **This host needs a human decision before 1.42:** its `opencode web` service answers on loopback with no password, so planners refuse to start until it is stopped or given one. Nothing here changes it.
- **A Codex planner has no read-only flag of its own inside the sandbox.** The outer sandbox is all there is, so an adapter bug that ran it without one would give it full write. The runner must refuse that case, and 1.36's self-test proves it.
- **A wrong accepted ADR now needs a formal correction:** an appended `## Corrections` section, or a superseding ADR. ADR-0020 and ADR-0010 show that corrections do happen.
- **The human signs once per cycle, at the point that goes outward.** A session with no approval hashes stands out afterwards, but nothing prevents it, because the Orchestrator agent shares the user's rights.
- **The implementer's code runs with the user's rights during the gates.** This is the largest open gap, and section 2 records it.
- **`docs/ROADMAP.md` stops being human-only by one stamp,** and stops being required. Both change standing text in `README.md`, `AGENTS.md`, `PRISM.md` and `docs/DOWNSTREAM.md` when 1.39 and 1.40 land.
- **Gates need edits the ROADMAP lines did not name** (finding 9), so the amended lines name them.
- **This ADR's measurements are one host, one day and one session per cell.** Other versions are unverified, and `tested_version` warns.
- **Unmeasured:** Gemini CLI entirely; an agent running inside the overlay at the real checkout (M1 proved the overlay with shell commands and M6 proved the agents with a read-only clone, and 1.42 joins them); an upper layer on ext4; a hardware key; the implementer profile with a real agent; a token refresh under a read-only state root.
- **Reconsider if:**
  - a vendor ships a documented read-only mode that survives inside another sandbox, or Codex's sandbox learns to nest;
  - Claude Code's `--bare` default lands;
  - bubblewrap or the kernel starts refusing an overlapping upper layer, which removes a runner check;
  - free network isolation for agents becomes practical, which closes the loopback route and most of the network residual;
  - a gate profile for `make verify` is measured, which closes the largest gap.

## Alternatives considered

- **A linked worktree per planner:** it shares refs, config and hooks with the main checkout (finding 1).
- **`git clone --local` per planner:** refs are separate, but it lacks the tools, and its different `cwd` drops out of `make context-stats`, which matches exactly.
- **`--ro-bind / /`:** it stops checkout writes, but leaves the user bus and every file in `$HOME` reachable (finding 4).
- **A plain read-only checkout as the default:** it needs a private `.codegraph` overlay and fails a planner's cache writes. It stays as the fallback.
- **`--tmp-overlay`:** the planner's write succeeds and vanishes, which leaves no evidence of it.
- **Trusting each agent's read-only flag:** finding 2, and Codex's flag cannot even stay on.
- **Codex's Landlock path:** `features.use_legacy_landlock=true` panics on 0.166.0, nested or not (M3).
- **`--unshare-net`:** agents need the network, and a self-hosted model sits on loopback. A forwarding layer would be a new dependency and a new tool.
- **Signatures at all three gates:** more friction for prompts that stay local. The signature sits where the work goes outward.
- **A tty check:** ssh-keygen accepted a piped passphrase, and a same-user process can read pty bytes. Only the secret is a barrier.
- **A pre-push hook:** it cannot tell a human from an agent, and `git push --no-verify` skips it.
- **A pre-commit check for the ROADMAP stamp:** it would also hit the human's own edits.
- **A strict ADR freeze:** even a one-line correction would need a superseding ADR, and two corrections have already happened on ROADMAP's orders.
- **`claude --bare` now:** it needs an API key rather than the subscription login, and it skips the auto-loaded instructions.
- **An existing multi-agent runner:** a quick search found parari, Orch, bernstein, agentbox and claude-squad. None was confirmed to cover all four agents with a plan-comparison step, and all are known only from aggregator listings. ROADMAP L43 names the custom tool, which is read here as the approval `PRISM.md` standing instruction 3 requires. Accepting this ADR confirms that.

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

- `docs/ROADMAP.md` lines 5 and 42-49 (Sessions 1.35-1.42).
- **Claude Code:** [headless](https://code.claude.com/docs/en/headless), [permission modes](https://code.claude.com/docs/en/permission-modes), [CLI reference](https://code.claude.com/docs/en/cli-reference).
- **Codex:** [non-interactive mode](https://learn.chatgpt.com/docs/non-interactive-mode). The sandbox itself is from M3 and the bundled `codex-resources/bwrap`.
- **OpenCode:** [CLI](https://opencode.ai/docs/cli/), [agents](https://opencode.ai/docs/agents/), [permissions](https://opencode.ai/docs/permissions/), [server](https://opencode.ai/docs/server/).
- **Gemini CLI, not installed, read 2026-11-05:** [headless](https://raw.githubusercontent.com/google-gemini/gemini-cli/main/docs/cli/headless.md), [CLI reference](https://raw.githubusercontent.com/google-gemini/gemini-cli/main/docs/cli/cli-reference.md), [plan mode](https://raw.githubusercontent.com/google-gemini/gemini-cli/main/docs/cli/plan-mode.md), [sessions](https://raw.githubusercontent.com/google-gemini/gemini-cli/main/docs/cli/session-management.md), [sandbox](https://raw.githubusercontent.com/google-gemini/gemini-cli/main/docs/cli/sandbox.md).
- **Kernel:** [overlayfs](https://docs.kernel.org/filesystems/overlayfs.html) (changes to underlying filesystems, paths in use, overlapping paths, whiteouts).
- **OpenSSH 10.2:** `ssh-keygen(1)`, `-Y sign` and `-Y verify`.
- **ForgeKit-PRISM, read-only:** `ORCHESTRATOR.md`, `ledger/README.md`, `ledger/ForgeKit.md`, `.githooks/`.
- **Related ADRs:** [ADR-0012](0012-gate-runner-hardening-against-make-environment.md), [ADR-0014](0014-deploy-hook-and-no-target-declaration.md), [ADR-0015](0015-code-graph-tool-and-fail-closed-query-wrapper.md), [ADR-0016](0016-project-identity-and-name-agreement.md), [ADR-0020](0020-context-stats-and-per-agent-transcript-readers.md), [ADR-0021](0021-auto-loaded-instruction-budget-and-reference-docs.md), [ADR-0022](0022-opencode-reader-and-self-hosted-models.md).
- **This change's files:** `docs/adr/README.md` and this ADR.
