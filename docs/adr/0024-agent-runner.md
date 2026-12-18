---
id: "0024"
title: "Agent runner"
status: accepted
date: 2026-11-05
deciders: [Justin Bodnar]
governs: [all]
notes: "Implements ADR-0023 sections 1, 2 and 4 as far as Session 1.36 reaches, and records where it departs from them. ADR-0023 is unchanged."
---

# ADR-0024: Agent runner

- **Status:** Accepted
- **Date:** 2026-11-05
- **Deciders:** Justin Bodnar

## Context

`docs/ROADMAP.md` Session 1.36 (line 43) builds the agent runner that ADR-0023 designed: `tools/prism/agents.toml`, `tools/prism/agent-run.py`, `make agents-check`, the `.prism/` wiring and a self-test. L43 is the human's explicit approval of this custom build (`PRISM.md` standing instruction 3). L5 asks for a ForgeKit comparison: ForgeKit has no agent runner (ADR-0023 section 9), so there is nothing to map, and no guardrail can be lost.

**How this was measured.** On 2026-11-05 on the dev host: bubblewrap 0.11.1, kernel 7.0.0, `/tmp` on tmpfs, the checkout on ext4, Claude Code 2.1.318, Codex 0.166.0, OpenCode 1.19.5. All scratch lived in a session scratchpad. M7-M23 started no agent session and called no model. Stream shapes come from Session 1.35's real runs, printing key names only. The two real smoke runs the human asked for are reported separately below.

### Measurements

| # | Measured | Result | What it changes |
|---|---|---|---|
| M7 | `--version`, `--help`, login in a sealed profile: `--unshare-net`, state read-only | Claude 0.02 s, Codex 0.14 s, OpenCode 0.48 s. Login exit 0 for Claude and Codex with no network | `agents-check` runs them all sealed |
| M8 | The same for `opencode providers list` | Exit 1, sealed. It says nothing anyway (ADR-0023 M2) | Not run; login is `unknown` |
| M9 | Each planned flag and value against `--help` | Present, with these exceptions. `-s` is absent from `codex exec resume --help`, as ADR-0023 says. `--max-turns` is absent from `claude --help`, though the docs name it. **OpenCode prints its help on stderr,** and **`plan`, its agent's name, is in no help page,** while `opencode agent list` exits 1 sealed | Check against a union of named help pages, merging stderr. `help_skip` names the one exemption |
| M10 | A stub trying 26 write routes in the overlay, with `.git` read-only, `.prism` tmpfs and state binds | Each route failed or was classified. `git commit`, `update-ref`, `config` and a planted hook exit 128, 128, 255, 2 | The classifier below |
| M11 | The upper layer, listed from outside | A whiteout is char dev 0:0. `rm -rf d && mkdir d` leaves `user.overlay.opaque` and **no child whiteouts**. Ancestors of a change carry `user.overlay.origin`. A rename is a whiteout plus a new directory (`redirect_dir=nofollow`) | It must read the opaque mark, and must not report plain ancestors |
| M12 | `/proc/<pid>/mountinfo` from outside the sandbox | Readable: 0 denied of 32 own processes. Shows `upperdir=/oldroot<path>` | The in-use check scans own processes and strips `/oldroot` |
| M13 | Cleanup | `work/work` is mode 000, so `rm -rf` fails until chmod | Cleanup chmods first |
| M14 | `.venv/bin/python` resolves to `/usr/bin/python3.14` | The graph wrapper exits 0 in the overlay allow-list; `ruff`, `mypy` and `make` run; one query copies 2.36 MB up; ruff's cache lands only in the upper layer | Works here. A uv-managed interpreter would need a `toolchain` entry, and `agents-check` warns |
| M15 | A read-only checkout at the real path | No private index: exit 3. **A private copy of `.codegraph` by `--bind`, no `--overlay` used: exit 0.** `touch` still EROFS | D1 |
| M16 | A prototype supervisor | `start` returned in 0.001 s. TERM to bwrap removed a TERM-ignoring tree and a `setsid` daemon in 0.02 s, 4 → 0. SIGKILL to the supervisor, 4 → 0. A flock passed to the child is released by the kernel when it dies | The lifecycle |
| M17 | `--json-status-fd` | `child-pid` then `exit-code`. `--` and `--ro-bind-try` accepted | Proof the outer sandbox started |
| M18 | Listeners from `/proc/net/tcp{,6}`, mapped through `/proc/<pid>/fd` | 0.017 s. `opencode web` is on a port set by flag; its default is 0, random. A live `codex` also listened on a loopback port | D9 |
| M19 | A credential-free GET, nothing else sent | OpenCode's `/global/health`, `/session`, `/config`, `/doc` and `/`: all 401 with `WWW-Authenticate: Basic`. The live Codex listener: all 401 | Both protected |
| M20 | The classifier against stub servers | 200, 204 open. 401, 403 protected. 404, 500, 302 and a silent listener: other | D9 |
| M21 | State roots | `~/.codex` holds `packages` (436 MB, a release binary) and control symlinks. `~/.cache/opencode/bin` holds executables. `~/.claude/projects/*/memory` exists (3 here). Hashing all of `.codex` minus `sessions`: 4.4 s. `.claude` minus `projects` and `plans`: 0.37 s | D4 |
| M22 | Session 1.35's real streams, key names only | Claude: `system/init.model`, `result.{subtype,is_error,session_id,usage,total_cost_usd,api_error_status,result}`. Codex: `thread.started.thread_id`, `item.completed.item`, `turn.completed.usage`. OpenCode: `sessionID`, `text.part.{messageID,text}`, `step_finish.part.{reason,cost,tokens}` | The parsers and the stubs |
| M23 | `strace -f -e trace=execve,connect` through bwrap | Sees every exec inside; 0 connects under `--unshare-net` | Proves "no model call" |

**A gap this found in ADR-0023.** Its M6 profile makes `~/.claude/projects` writable and leaves it out of the scan. Claude Code auto-loads `projects/<slug>/memory/MEMORY.md` in later unsandboxed sessions, so a planner could have planted instructions there unseen, the same class as ADR-0023 finding 17. With the guard below, editing an existing memory or adding to its folder fails with EROFS, and a new memory folder for another project is caught by the scan.

### Smoke runs

The human approved two real runs after every self-test had passed and before the commit, one at a time, with the prompt "Reply with the single word ok." and `wait --timeout 540`. They were the first agents inside the overlay at the real checkout path. ROADMAP L49 expects that first at 1.42, which remains the proof of a full cycle.

| Cell | Claude Code 2.1.318 | Codex 0.166.0 |
|---|---|---|
| Flags given | `--model sonnet --effort low` | `--effort low` |
| Agent's argv | `claude -p --output-format stream-json --verbose --permission-mode plan --permission-prompts none --model sonnet --effort low --max-budget-usd 10.0` | `codex exec -s danger-full-access -c model_reasoning_effort="low" --json -` |
| Status, enforcement | `ok`, `overlay` | `ok`, `overlay` |
| Exit, time | 0, 6 s | 0, 14 s |
| Cost | Reported, `client-estimate` | Unknown: Codex reports none |
| Usage | 2 input, 4 output, 11,383 cache read, 21,477 cache creation | 17,775 input with 12,288 cached, 5 output, 0 reasoning |
| Reported model | `claude-sonnet-5-5` | None in the stream |
| Plan | `ok`, from the stream | `ok`, from the stream |
| Violations, external records | 0, 0 | 0, 0 |
| `writes.txt`, real tree | Empty; unchanged | Empty; unchanged |
| stderr | Empty | Two lines: `failed to refresh available models: request timed out`. The turn still completed, and the cause was not traced |

**What these prove:** a real Claude Code runs with `~/.claude` read-only except `projects/`, a read-only memory guard and a private `plans/`. A real Codex runs with `config.toml`, `rules`, `skills`, `plugins`, `packages`, `app-server-*` and `auth.json` read-only. Both parsers read a real stream, and `~/.codex/config.toml` and `auth.json` were unchanged.

**What they do not prove:** neither agent tried to write, so no real agent has met a guard or an overlay write. Neither wrote a plan file, so the private `plans/` bind has only carried a stub's file. No external record occurred, so D3 is proven only with stubs. A token refresh did not come up.

**OpenCode was not run,** so it is unmeasured in the runner: a run takes about 14 minutes on CPU, and the human chose to skip it.

## Decision

### 1. The table

`tools/prism/agents.toml`, read strictly: an unknown key at any level, a missing key or a wrong type refuses, following `security-check.py`. The table is the reference for its own keys. It adds to ADR-0023's: `enabled`, `disabled_reason`, `version_argv`, `help_argv`, `help_skip`, `budget_flag`, a `[sandbox]` table, and sub-keys in `login_check`, `server_probe` and `state_paths` (D6).

**The prompt cannot be named.** The only placeholders are `{args}`, `{session_id}`, `{model}`, `{effort}` and `{usd}`, each where its key allows it, so `{prompt}` is refused, and stdin-only holds by construction. `--attach` is refused anywhere. `danger-full-access`, `bypassPermissions`, `--yolo` and `--dangerously-*` are refused under `detect-only`, and a second check refuses them at run time.

`max_budget_usd` is 10.0 for Claude Code, the human's choice, with no measurement of a real plan behind it.

### 2. The runner

`tools/prism/agent-run.py`, mode 100644, no shebang, run as `.venv/bin/python -I -B -S` (ADR-0020 section 10). `docs/AGENT-REFERENCE.md` "Agent runner" has its commands, exit codes and statuses.

**Lifecycle.** `start` validates, takes `.prism/lock` with `flock`, detects the level, checks the overlay location, runs every entry's server probe, writes the session, and spawns the supervisor in its own session, with an environment built from nothing and the lock passed on. It records the supervisor's identity before a go byte lets it begin, so `state.json` always names it. The supervisor is single-threaded on purpose, because `PR_SET_PDEATHSIG` belongs to the thread that spawned the child.

**Identity is boot id, pid and start ticks.** Pids are reused, and ticks restart at each boot, so all three must match. `status` and `wait` report `orphaned` otherwise, and write nothing. The kernel frees a dead supervisor's lock, and the next `start` removes that checkout's stale overlay directories.

**`--timeout` may only lower an entry's `timeout_s`,** never raise it, at the human's request.

**Status, first match wins:** `stopped`, `sandbox_failed`, `violated`, `timed_out`, `over_budget`, `auth_failed`, `crashed`, `ok`. `ok` needs exit 0 and a success event.

**On disk in 1.36,** a subset of ADR-0023 section 4; directories 0700, files 0600:

```text
.prism/lock
.prism/sessions/<YYYYMMDD-HHMMSS-6hex>/
  state.json  events.jsonl  prompt1.md  supervisor.log
  planners/1-<agent>/
    argv.json  stdout.jsonl  stderr.log  plan.md  meta.json
    snapshot-before.txt  snapshot-after.txt  writes.txt
```

### 3. The sandbox

The argv is built from the table in this order: base binds, tmpfs, namespaces, the cleared environment, install paths, toolchain, state binds, private plan binds, the checkout, `--chdir`, `--json-status-fd`, `--`, the agent. `argv.json` records it.

**The level comes from trying, not from a version.** A throwaway overlay of the checkout running `true` gives `overlay`, a read-only bind gives `read-only`, and otherwise it is `detect-only`, which includes a nested sandbox. So a kernel or filesystem that refuses falls back on its own, and an ext4 upper layer fails closed. `DETECT_ONLY_ALLOWED = False` refuses that level in 1.36.

**The upper layer is checked by the runner,** because the kernel refuses neither case (ADR-0023 finding 13). The root must be a real directory, this user's, mode 0700. By `realpath`, it must not overlap the checkout. By the mountinfo of each own process (M12), it must not overlap any live overlay's `upperdir` or `workdir`. `.git` must be a directory, because a linked worktree's file is not isolation.

**Classifying the upper layer, after exit, from outside.** A whiteout is `deleted`. A directory in lower with the opaque mark is `replaced`. One with another mode is `chmod`. A plain ancestor is skipped. Anything else is `added` or `modified`. Each goes through `git check-ignore` against the real tree, with a trailing slash on directories so `.ruff_cache/` can match one the real tree does not have, and with no global or system git config. So a planner's edited `.gitignore` clears nothing. Any git failure leaves every path a violation. `writes.txt` quotes each path as JSON, so a newline in a name cannot forge a line.

**Layer 3.** The real tree: the self-tests' two commands, excluding `.prism`, plus `.git`'s `HEAD`, `config`, `packed-refs`, `refs/` and `hooks/`. `.git/index` is left out, because a human's `git status` rewrites it. State roots: this agent's only, by path, type and sha256 up to 8 MiB, else size and time.

### 4. `server_probe` and `make agents-check`

**Open means a 2xx with no credentials.** Protected means no 2xx and a 401 or 403. Connection refused means none. Anything else is unknown, and refuses, because the listener belongs to a known agent and nothing shows it is safe. The request is a GET with no credentials, through `http.client` so no proxy variable applies, and never a POST, because OpenCode's shell route would run a command outside the sandbox. OpenCode's probed paths are `/session` and `/config`; `/global/health` is left out, because a health route exempted from a password would read as open. Every entry's probe runs, not only the chosen agent's.

**`make agents-check`** is not a verify stage, not a gate goal and not in CI, and a start never reads its verdict. Every vendor command runs sealed with `--unshare-net`, so it makes no model call, and login keeps only the exit code, because the output can hold the account's email.

### 5. Deviations from ADR-0023

| # | ADR-0023 says | This ADR | Why |
|---|---|---|---|
| D1 | The fallback uses a private overlay on `.codegraph` | A private **copy**, bound writable | No `--overlay` means no overlay. M15 |
| D2 | Section 8: the snapshot catches a write in `detect-only` | Tested through a mutant copy with `DETECT_ONLY_ALLOWED = True`, unreachable in the shipped script | L43 refuses until 1.38 |
| D3 | A new or changed state-root path is `violated` | A change under a path bound read-only is `external`: recorded, not `violated` | A live Orchestrator writes `~/.claude.json`, `history.jsonl` and `shell-snapshots`. The kernel already stopped the planner, so `violated` would fire on every Claude-driven run |
| D4 | Codex read-only: `config.toml`, `rules`, `skills`, `plugins` | Adds `packages`, `app-server-*`, `auth.json`, and absent `AGENTS*.md`; `projects/*/memory`; `~/.cache/opencode/bin` | Each runs or loads outside the sandbox later. M21 |
| D5 | `~/.claude/plans` writable and shared | A private directory bound over it, collected after exit | The Orchestrator's own plan lands there too |
| D6 | The 15 keys | Adds the keys in section 1 | Needed by `--version`, drift, the disabled entry and "built from data" |
| D7 | Copy `pump` | Children write straight to pre-created files | No drain logic, nothing lost if the supervisor dies, and it is what "creates each log first and only appends" needs |
| D8 | OpenCode login `unknown`, unless the base URL answers | Always `unknown` in 1.36 | 1.39's cold start is the first consumer |
| D9 | `server_probe` undetailed | By process name; `unknown` refuses; every entry probed | M18: the port is random by default |

### 6. Self-test

`tools/prism/agent-run-gate-test.sh` is on demand and not chained into `make verify`. Every agent is a POSIX sh stub at its real install path under a fake HOME, printing that vendor's measured shape. Its bubblewrap cases cannot nest, so a preflight exits 1 inside another sandbox, and no case skips.

| Group | What it proves |
|---|---|
| 00 shape | Modes, stdlib only, not in the chain, gate goals or CI, the wiring, the real table's entries |
| 01 table | Each bad key, type, placeholder and flag |
| 02 `agents-check` | The report, drift for every flag of every agent, login, no model call by `strace`, `--unshare-net` on every sealed command, the real recipe |
| 03 enforcement | Each level, and refusal with no bubblewrap |
| 04 CLI | Bad flags, prompts, lock, `--timeout` |
| 05 lifecycle | Detach, group death, supervisor death counted before and after, orphan by ticks and by boot id, stale overlay |
| 06 capture | The prompt byte-exact on stdin and in no `/proc/*/cmdline`; environment canaries; layout and modes; append-only logs; atomic state |
| 07 caps | Timeout, TERM-ignoring tree, `setsid` daemon, 0 survivors |
| 08 write routes | Every route fails or is caught, the real tree unchanged, caches cleared, an edited `.gitignore` clears nothing, the plan path, a newline in a name |
| 09 read-only level | The same routes fail; the private index |
| 10 reach | `.ssh`, the user bus, `.prism`, other agents' state, the temp dir; the symlink launcher |
| 11 layout | Inside the checkout, a symlink, an open mode, containing the checkout, in use by a live overlay, a linked worktree |
| 12 Codex gate | `danger-full-access` refused without the outer sandbox, by table and at run time; a sandbox that dies before its child |
| 13 server probe | Each code; by name and by port; another agent's server; GET only, no credentials |
| 14 state roots | The guards; a created file; a parent session's write is `external`; the private plan bind |
| 15 snapshots | An outside write stops a session; `.prism` does not; `detect-only` through a mutant |
| 16 parsers | Each vendor's golden and failures; usage null, never zero; no agent output in `status` |
| 17 wiring | The real markdown config and `.gitignore`, with sabotage |
| 18 sabotage | Each break to a copy makes the named behaviour fail |
| guard, 19 | The harness's own breaks; the real tree; no process left |

`tools/prism/structure-gate-test.sh` gains three cases: 177.5, the prune; 177.6, `.prism-lookalike/AGENTS.md` still counts; 177.7, without the prune the tree 177.5 passes blocks. Its baseline moves from 252 to 255.

### 7. `AGENTS.md`

One pointer line, at the human's request, because that file is auto-loaded. The details are in `docs/AGENT-REFERENCE.md`.

## Consequences

- **A prompt can run in a sandbox at the real checkout path, detached, with the run on record,** which 1.37 and 1.38 build on. `planners[]` and the `<n>-<agent>` folders are ready for several planners.
- **`resume_argv` is validated and drift-checked but nothing runs it.** L43 lists it. L45, as the human edited it on 2026-11-05 while this session ran, now says planners are never resumed, so 1.38 may remove it.
- **D3, D4 and D5 were exercised mostly against stubs.** The smoke runs show real agents start and finish under those binds, and not what happens when one tries to write through them.
- **OpenCode is unmeasured in the runner,** because a run takes about 14 minutes on CPU. Its stream shape comes from Session 1.35, and 1.42 is its proof.
- **Each real run adds to that agent's own session store,** as ADR-0023 says, so the two smoke runs now count in `make context-stats` for this checkout.
- **The failure mapping is from binary strings and was not provoked:** `error_max_budget_usd`, `authentication_failed`, `ProviderAuthError`, and Codex's error text. A wrong guess there gives `crashed` rather than `auth_failed`, so the plan is still not used.
- **A token refresh under a read-only credential is unmeasured.** The expected failure is `auth_failed`.
- **An upper layer on ext4 is unmeasured.** A refusal falls back to `read-only`.
- **New residuals, beside ADR-0023's:** a planner can poison its own `volatile` stores, such as `memories_1.sqlite` and transcripts; a server started after the probe is not seen; the upper layer has no size cap, and on tmpfs it uses memory.
- **1.36 compares the real tree when its one planner ends.** Killing other planners on a mid-run change belongs to 1.37.
- **Reconsider if:** a vendor documents a stable login check or stream, which removes a mapping guess; a real run shows a guard breaks an agent; L45's change removes the last use of `resume_argv`.

## Alternatives considered

- **A pump over pipes, as `deploy-check.py` does:** it needs drain logic, and a dead supervisor loses what was buffered. Nothing here redacts or inspects a stream live.
- **`--global/health` in OpenCode's probe:** a health route exempted from a password would read as open, and it would refuse a protected server.
- **A port list for the probe:** OpenCode's default port is random (M18).
- **Treating 404 or 5xx from a known agent's listener as safe:** nothing shows it is, so it fails closed.
- **Marking a read-only-bound state change `violated`,** as ADR-0023 says: every Claude-driven run would be `violated` (D3).
- **Binding `~/.claude/projects/<slug>` alone instead of all of `projects`:** tighter, but it needs Claude Code's slug and its over-200-character hash (ADR-0020 section 5), and only `projects/` was measured with a real run (ADR-0023 M6).
- **A hidden flag for `detect-only`:** a back door in the shipped script. A mutant copy proves the path instead (D2).
- **Reading `opencode agent list` for `plan`:** it exits 1 sealed, so `help_skip` states the exemption openly.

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

- `docs/ROADMAP.md` lines 5 and 43 (Session 1.36), and line 45 as edited on 2026-11-05.
- [ADR-0023](0023-orchestrator-cli-design.md), the design this implements.
- **Patterns copied:** `tools/prism/deploy-check.py` `exited`, `stop`; `tools/prism/security-check.py` `table`, `strings`, `load_profile`; `tools/prism/graph-query.py` atomic write; `tools/prism/readme-sections-gate-test.sh` snapshot and completion ledger; `tools/prism/structure-gate-test.sh` guard cases.
- **Related ADRs:** [ADR-0012](0012-gate-runner-hardening-against-make-environment.md), [ADR-0015](0015-code-graph-tool-and-fail-closed-query-wrapper.md), [ADR-0020](0020-context-stats-and-per-agent-transcript-readers.md), [ADR-0021](0021-auto-loaded-instruction-budget-and-reference-docs.md), [ADR-0022](0022-opencode-reader-and-self-hosted-models.md).
- **This change's files:** `tools/prism/agents.toml`, `tools/prism/agent-run.py`, `tools/prism/agent-run-gate-test.sh`, `tools/prism/check-structure.sh`, `tools/prism/structure-gate-test.sh`, `tools/prism/.markdownlint-cli2.jsonc`, `.gitignore`, `Makefile`, `AGENTS.md`, `docs/AGENT-REFERENCE.md`, `docs/SETUP.md`, `docs/adr/README.md` and this ADR.
