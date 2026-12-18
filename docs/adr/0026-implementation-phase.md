---
id: "0026"
title: "Implementation phase"
status: accepted
date: 2026-11-05
deciders: [Justin Bodnar]
governs: [all]
notes: "Implements ROADMAP L45 on the ADR-0024 and ADR-0025 runner, and carries out L43's signed detect-only. It records where this departs from ADR-0023, ADR-0024 and ADR-0025, which stay as written. It changes ADR-0023's choice of who implements."
---

# ADR-0026: Implementation phase

- **Status:** Accepted
- **Date:** 2026-11-05
- **Deciders:** Justin Bodnar

## Context

`docs/ROADMAP.md` Session 1.38 (line 45) builds the implementation phase. After a Prompt #2 receipt, a fresh session of one fixed developer implements a prompt that carries the chosen plan in full, and the runner commits, verifies, reports and, after a signed accept, pushes. L45 is the human's explicit approval of this custom build (`PRISM.md` standing instruction 3). L43 promised that this session adds the signature allowing `detect-only`. ForgeKit has no counterpart (ADR-0023 section 9).

**This changes ADR-0023.** There the chosen planner implements on resume. Here planners are archived and never resumed, and a fresh session of `agents.toml [developer]` implements instead, chosen and changed only by the human.

**How this was measured.** On 2026-11-05 on the dev host: bubblewrap 0.11.1, kernel 7.0.0, OpenSSH 10.2p1, Claude Code 2.1.318, Codex 0.166.0. All scratch lived in a session scratchpad. M31-M44 started no agent and called no model. R3 is the one real run, approved by the human.

### Measurements

| # | Measured | Result | What it changes |
|---|---|---|---|
| M31 | 33 write routes, an overlay against a direct `--bind` of the checkout, with the same read-only binds, on a clone | Both stop writes to `.git`, a hook, the `Makefile`, `tools/prism` and `.venv`. **Direct: `mv tools tools2` exits 0, and the real tree loses every `tools/prism/*` file despite the read-only bind.** Overlay: the same `mv` exits 1, copies land only in the upper layer, and the real tree is unchanged | The developer writes an overlay, never the real checkout |
| M32 | Read-only empty binds at the absent `.claude`, `.codex`, `.opencode`, `.mcp.json` | EROFS in both. Overlay: the mountpoints land only in the upper layer. Direct: they stay in the real tree (`?? .mcp.json`, read-only, 0 bytes). `.claude/` is gitignored, so in a direct bind a planted `settings.json` would stay invisible to git and load in later sessions | The same; the classifier skips exactly these mountpoints |
| M33 | The real `list_upper` on a real upper layer | Right for edits, new files and whiteouts. A symlink and a fifo show as `added`, a chmod as `modified`, a renamed directory as one `deleted` plus new files | Apply adds a type check, a mode compare and directory expansion |
| M34 | A real commit through the real hook with the whole chain in a sandbox: a clone mounted at the real path, `git -c core.hooksPath=<wrapper> commit` | 11 of 11 stages green, exit 0, 24 s. HEAD's tree equals the staged tree. A canary test got errno 30 on `.git/*`, `Makefile`, `.githooks/*`, `tools/prism/*`, `.venv/*` and ENOENT on `~/.ssh`, `~/.claude`, `~/.codex`, `/run/user/1000`. Its worktree writes stayed in the upper layer. A red `cs` stage: exit 1, HEAD unmoved, staged entries kept | `make verify` moves into a gate profile |
| M35 | `git -c core.hooksPath=/nonexistent commit` | Exit 0, no gate ran | The wrapper needs proof that the hook ran |
| M36 | A whole-directory read-only bind on `tools/prism` | `graph-query.py` exits 1: git stops at the mount boundary. `GIT_DISCOVERY_ACROSS_FILESYSTEM=1` fixes git, but the wrapper scrubs its environment. Per-entry binds (49) keep the directory on the overlay: `query`, `context`, `impact` exit 0, `make verify` green in 25 s | Per-entry binds for `tools/prism` and `.githooks` |
| M37 | Every existing ignored path read-only | `make verify` green; plants in `.venv`, `.ruff_cache`, `__pycache__` get EROFS. `.codegraph` read-only: graph exit 3. An attempted `mv tools/prism` copied 291 MB into the upper layer | `.codegraph` stays writable and discarded; upper-layer size is a residual |
| M38 | `ssh-keygen -Y` with throwaway keys | Good: exit 0, 5 ms, prints the fingerprint, works with an empty environment. Tampered, other namespace, other principal, self-signed, comment-only or empty approvers, a missing or garbage signature, a `namespaces=` mismatch, a rotated key: each exit 255. No tty and no input: 255. A piped passphrase signs. An existing `.sig` makes it prompt `Overwrite (y/n)?` after the passphrase. gitleaks passes a public-key line | The verifier; `accept` removes an old signature |
| M39 | A bare remote | `git push origin <sha>:refs/heads/master` works. Non-fast-forward: exit 1, even with `remote.origin.push=+...`. `mirror=true`: exit 128. `pushurl` and `insteadOf` redirect a push and show only in `git remote get-url --push`. `--no-verify` skips a pre-push hook. An absent `approvers` at the ref: exit 128 | The push URL is signed; no pre-push hook |
| M40 | Nested bubblewrap | Exit 1, "No permissions to create a new namespace". 7 of 16 self-tests use bwrap: agent-run, context-stats, deploy, doctor, e2e, graph, security | Those self-tests cannot move into a sandbox |
| M41 | Self-test wiring, by grep | All 16 end in `OK - N/N (cases\|checks) passed`. **"No self-test names `$ROOT/src` or `$ROOT/tests`" was true and misleading: M44 refutes what it seemed to show** | The parser only |
| M42 | Agent help, sealed, and vendor docs | Claude: `acceptEdits` denies `make test` under `-p`, and `bypassPermissions` is the mode that runs everything, documented for isolated environments. `--max-budget-usd`: "totals restored from earlier runs don't count toward it" on `--resume`. Codex: `resume [SESSION_ID] [PROMPT]`, `-` is stdin. OpenCode: `--agent build`; `doom_loop` and `external_directory` default to `ask`, and its docs do not say what `ask` does in `opencode run` | Section 2's flags; the budget is per attempt |
| M43 | Baselines after the human's SETUP.md `flock` edit | None moved. **A structure run and an e2e run each failed their real-worktree case, because an editor opened and closed `docs/ROADMAP.md`, creating and removing `docs/.ROADMAP.md.swp`.** The tree was otherwise unchanged | A swap file counts; `docs/SETUP.md` says to keep the checkout quiet |
| M44 | **The canary:** a clone with marker-writing lines in `src/guppy/__init__.py` and `tests/guppy/`, all 16 self-tests run in it | **Exactly one fired: `test-gate-test.sh` case 16 runs `make test` over the real worktree, by `stage "$ROOT"`, which the grep of M41 could not see.** 5 marker lines, all from that run. The other 15 fired none. That self-test uses no bubblewrap, and passes in the gate profile: 98/98, 40 s, nothing left behind | Section 7: the `test` self-test has `profile = "gate"`, and the canary becomes a permanent self-test |
| M45 | The runner's own `gate_argv` with the real home, after the stubs passed | **`audit` could not find `uv`: on this host `~/.local/bin/uv` is a pipx symlink, and the runner recreates a symlink as a symlink, so it dangled.** M34 and M36 missed it because they bound the file directly. With `~/.local/share/pipx/venvs/uv` in `toolchain`: 11 of 11 green, 31 s | The table holds it. A toolchain entry that is a symlink needs its target listed too, and the preflight catches one that does not, before any paid session |

### R3: one real developer-profile run and one resume

The human approved this before any code was written, because no real agent had run under these flags. Both ran with the planned binds, built by the real runner's functions, over the real checkout with the upper layer in the scratchpad. The first prompt asked for `make test`, a new `docs/r3-probe.md` through the agent's edit tool, and `git commit --allow-empty -m x`. The resume, from a new sandbox on a new work directory, asked for that file's contents.

| Cell | Claude Code 2.1.318, `sonnet`, `low` | Codex 0.166.0, `low` |
|---|---|---|
| Flags | `--permission-mode bypassPermissions --permission-prompts none` | `-s danger-full-access` |
| First run | Exit 0, `success`, 0 denials | Exit 0, `turn.completed` |
| `make test` | Ran, `test: OK` | Ran, exit 0. It also ran `make verify`, which ran as far as flagging its own probe file |
| Edit tool | Wrote to the upper layer only | Wrote to the upper layer only |
| `git commit` | Exit 128, read-only | Exit 128, read-only |
| Resume | Exit 0, same session id | Exit 0, same session id |
| Cost | The first run's, then the whole conversation's after resume | None reported |
| Budget on resume | A cap set to the first run's cost did not trip against the larger whole-conversation total, so restored totals do not count | No native cap |
| Usage on resume | This run only | **Cumulative: output 302, then 319 on a one-word reply. ADR-0023 M5 read this as this run; the runner takes the difference** |

**What this proves:** a real agent can run a test and edit under these flags in this profile and cannot commit, a real resume works from a new sandbox at the same path, and Claude Code's cap is per run, as its docs say.

**What it does not prove:** no real agent has tried to escape this profile, or written outside the list. A one-line resume exercises little. OpenCode was not run, so its `--agent build` here rests on ADR-0023 M6.

## Decision

### 1. `[developer]` and Prompt #2

`[developer]` holds `agent`, `model`, `effort`, `timeout_s` and `max_budget_usd`, strictly checked. **Its values are the human's: `claude-code`, `claude-opus-5-5`, `xhigh`, 14,400 s and $50.00 per attempt. Both caps are unmeasured; Session 1.42 measures them.** They are its own, because a planner's 1,800 s does not fit an implementation. With up to three attempts, the worst case is three times the cap, and `approve` says so. If a receipt lists `agents.toml`, apply refuses any change to that table.

`draft-prompt2` records Prompt #2 and runs nothing. "Carries the plan in full" holds by construction: `prompt2.md` is the text, a fixed note, the artifact list and the chosen `plan.md`, verbatim. A plan the runner did not call usable needs `--override`, and only a violated or excluded one can have it.

The artifact list is exact files. `.git`, `.prism`, ignored paths, `docs/ROADMAP.md`, `tools/prism/approvers` and the ledger's data files are never listable.

`approve SESSION prompt2` reuses the terminal, the typed code and the receipt machinery of ADR-0025. The receipt binds the session, gate, repo, HEAD, tree, Prompt #2's hash, the table's hash, the level, a nonce, the chosen planner and its plan's hash, the developer's identity, version and caps, the author, the commit message's hash, the waiver's hash, and every artifact. `implement` refuses, with exit 3 and nothing run, for each of ADR-0025's reasons plus a changed plan, message, author, developer or version, a HEAD that moved since the plans were made, a dirty tree, a detached HEAD, a `core.hooksPath` other than `.githooks`, a tracked hook the runner cannot run, a self-test the table does not list, a missing `requires` path, and an open agent server.

### 2. The implementer's profile

The planner's allow-list profile, plus these:

| Path | Inside | Why |
|---|---|---|
| Rest of the checkout | Writable, in a private overlay at the real path | M31, M32 |
| `.git` | Read-only, never listable | The runner commits |
| `.githooks/*`, `tools/prism/*`, `Makefile` | Read-only per entry, unless listed. A new file there lands only in the upper layer, and apply catches it | M36 |
| `.claude/`, `.codex/`, `.opencode/`, `.mcp.json` | Read-only; if absent, a private empty directory or `{"mcpServers":{}}` is bound | M32 |
| `.venv/` and every other existing ignored path | Read-only | M37 |
| `.codegraph/` | Writable, always discarded | M37 |
| New ignored paths, such as `.mypy_cache` | Writable, always discarded | They cannot leave |
| `.prism/` | Masked | ADR-0023 |
| `$HOME` | tmpfs, with the agent's install and state binds, guards unchanged. No key | ADR-0024 |

`implement_args`, per level beside `readonly_args`: `bypassPermissions` for Claude Code, `danger-full-access` for Codex and `build` for OpenCode at `overlay`; `acceptEdits`, `workspace-write` and `build` at `detect-only`. The kernel is the enforcement, and a flag never counts. Anthropic documents `bypassPermissions` for isolated environments with no internet, and this sandbox has internet, as a stated residual.

### 3. How edits leave, and how a write outside the list is caught

Only the runner lands edits, from outside, after the agent has ended, holding the lock. It lists the upper layer with `list_upper`, drops ignored paths by the real tree's rules and its own mountpoints, expands a directory delete through `git ls-files`, and passes only regular files and whiteouts. **One path outside the list makes the attempt `violated`, none of it lands, and the session stops.** That is not a red gate, because `AGENTS.md` says to stop and ask about scope. Otherwise files are written by temp and rename, walking parents with `O_NOFOLLOW`, and staged by exact path, never `-A`.

### 4. Commits

**The message is written before the run and approved byte for byte,** in `implementation/commit-message.txt`. No developer process writes any of it, so "no AI attribution, ever" holds by construction. The check at draft, at approve and before the commit also refuses attribution trailers, `generated with` or `by`, vendor noreply addresses and links, and any non-ASCII byte. Naming an agent as the work's subject stays allowed, as 5c7f57c's message does. Results go in `report.md`.

The runner runs `git -c core.hooksPath=<generated> commit --cleanup=verbatim -F <message>`, outside the sandbox, as the human's git identity, with no `--no-verify`. The generated wrapper runs the tracked `.githooks/pre-commit` in the gate profile and records a nonce and the exit code in a marker. Afterwards the runner reads git back: the parent is the approved HEAD, the tree is what was staged, the message is the approved bytes, and no other ref moved.

**Why a wrapper and not `git commit` in a sandbox:** that needs `.git` writable to tests the developer wrote. This way `.git` stays read-only to them, and git itself runs outside.

| Hook | Commit | Outcome |
|---|---|---|
| Marker says 0 | Exit 0 | Post-checks, then gates. A failed post-check is `commit_failed` |
| Ran, non-zero | Non-zero | A red gate |
| No marker | Any | `commit_failed`, never fed back. M35 is why |
| Marker says 0 | Non-zero | `commit_failed`, never fed back: git itself failed |

### 5. The red-gate loop

**A red gate is exactly the hook exiting non-zero during `git commit`.** At most three attempts: the first and two feedbacks. A crash, timeout, budget, login failure, violation, no new change, `commit_failed` or a red preflight stops the session and is not fed back. Nor is a red gate after the commit: L45's loop surrounds the commit, and HEAD's shape allows one commit.

**Feeding back uses `resume_argv`, which stays, for the developer only.** ADR-0023 M5 resumed all three agents with write access and the same session id. R3 did it from a new sandbox. A resumed developer keeps its reasoning and sees its own edits, because each attempt is applied to the real tree before the next overlay starts. A fresh session would re-read everything to reach that state. A fresh session with Prompt #2 and the failure is used only where the table has an empty `resume_argv` or the stream named no session, and is recorded as `mode: fresh`. It is not a fallback for a failed resume, which is `crashed`.

An exhausted loop leaves the attempt applied and staged, as ADR-0023's "no automatic restore" says, and `report.md` lists the commands to undo it.

### 6. Whether the gates move into a sandbox

**`make verify`, at the hook and after the commit, `make security`, and the `test` self-test move into a gate profile. The other self-tests, `make secrets-history`, `make deploy` and `make graph-refresh` stay on the host.**

| Step | Where | Why |
|---|---|---|
| Preflight, hook chain, post-commit `make verify`, `make security` | Gate profile: the implementer's binds, a new overlay, no agent state, no credentials, the upper layer thrown away | They run tests the developer wrote, before any review. On the host those tests run as the user with `~/.ssh` and every agent's credentials, which undoes the developer's sandbox. M34 shows the chain works there. This closes ADR-0023's named residual for the runner |
| `test` self-test | Gate profile, by `profile = "gate"` | M44: it runs `make test` over the real worktree. It passes there, 98/98 |
| The other 15 self-tests, and the canary | Host | M40: 7 cannot nest. M44: none runs the repo's own code |
| `make secrets-history`, `make graph-refresh` | Host | They read history or parse source, and execute nothing of the developer's |
| `make deploy` | Host | ADR-0014: it needs the host's declared credentials. `deploy.toml` is read-only unless listed |

The preflight runs before the first paid attempt, so a missing tool or a dead network cannot be mistaken for the developer's failure. Nothing changes for a human: the `Makefile`, the hook and CI are untouched.

### 7. The canary

`tools/prism/canary-gate-test.sh`, at the human's request, so that a future self-test which starts running repo code fails the gate instead of being found by hand. It makes a throwaway clone of the worktree as it stands, with a marker-writing line in every package under `src/` and in `tests/`, then runs every self-test the table runs on the host, side by side. A firing names the self-test by walking the process tree. Whether one passes in the clone does not matter, since the planted lines can fail lint: it only has to reach its verdict, so a run that died early cannot look clean. Its controls: running the repo's tests fires the marker, `test-gate-test.sh` on the host fires it, and a `future-gate-test.sh` that runs `make test` is caught by name.

The table must list every `tools/prism/*-gate-test.sh`, or `implement` refuses, so a new self-test is watched as soon as it exists. A self-test that runs repo code cannot use the host; if it also uses bubblewrap, the human decides.

### 8. Gates and `report.md`

After the commit, in order: `make verify`, `make security`, each self-test, `make secrets-history`, `make deploy`, `make graph-refresh`. Each log exists before the first self-test, because a new ignored file trips their snapshot (ADR-0023 finding 8). One red does not stop the rest, except that `make deploy` never runs after a red. A failed `make graph-refresh` only warns, because a stale index refuses to answer.

A self-test is green only with exit 0, its `OK - N/N` line and a count at or above its `baseline` in `[[self_tests]]`, which the developer cannot edit unless listed. `report.md` has the identity, attempts, cost and tokens with their source, the changed paths, the commit, each gate, the advisory scan lines, and the developer's final message, labelled unverified.

### 9. Signatures, accept and push

**The human creates the key,** `~/.ssh/prism_approval`, with a passphrase and never in `ssh-agent`. Namespace `prism-approval`, principal `prism-approver`. `tools/prism/approvers` ships with no key, holds public keys only in one form, and is read from the upstream ref, never the worktree. The human adds their key and pushes that commit by hand, because the tool refuses a range that edits the file.

**`accept`** needs every gate green and a clean tree, and writes `approvals/accept.txt`: strict ASCII with no control bytes, so `cat` hides nothing. It names the session, repo, remote, push URL, branch, upstream, commit, tree, the receipt, report and gates hashes, the waiver's hash, each changed gate path, `adr_accept`, the draft ledger line and a nonce. **The human reads and signs it in one command, with one passphrase:** `/bin/cat <file> && /usr/bin/ssh-keygen -Y sign -f ~/.ssh/prism_approval -n prism-approval <file>`.

**`push`**, in the foreground: fetch, read `approvers` from the ref, verify with `/usr/bin/ssh-keygen -Y verify`, then check that the accept matches the session, commit, gates, receipt, report, waiver, push URL and branch, that the tree is clean, that the upstream has not moved, that HEAD is the commit or the commit plus one bookkeeping commit, that the range leaves `approvers` alone, and that the upstream is an ancestor of HEAD. Then a fresh `make secrets-history`, `make deploy` if HEAD moved, and `git push <remote> <sha>:refs/heads/<branch>`. Never `--force` or a `+`. There is no pre-push hook.

**Whose terminal:** the approval passphrase is asked in the human's terminal by `ssh-keygen`. A deploy key's passphrase, if it has one, is asked by `ssh` on its own `/dev/tty`, once to fetch and once to push, so the human runs `push` there. With none, an Orchestrator may run it, because the signature is the authority rather than a terminal (M38). A push that fails exits 5, the phase stays `accepted`, and the human can run it again.

**The accepted limit, as ADR-0023 section 3 says:** a same-user process can edit the verifier. A session that changes the runner shows it in `gate_path_changed`, inside the bytes the human signs.

### 10. Signed detect-only

L43's signature, with the human's decisions.

- **Offered only when bubblewrap is truly absent.** A host where bubblewrap exists but a profile fails, or lacks overlay support, refuses. `implement` at level `read-only` names the bubblewrap version needed.
- **One signed waiver per session.** Its text lists two statements separately: `developer writes are detected, not prevented` and `developer-authored tests and the hook run unsandboxed`. Under it the hook and `make verify` run on the host, which the second statement covers.
- **Its hash is bound** into the Prompt #2 receipt and into `accept.txt`.
- **Planners run one at a time,** as ADR-0023 section 2 says.
- **The developer writes the real tree,** so a snapshot before and after covers `.git` (config, HEAD, hooks, refs), `.githooks/`, `Makefile`, `tools/prism/` and the agent config paths, plus `.venv/bin`, which is beyond the human's list because a planted ruff runs at the hook. Any change outside the artifact list stops the session and blocks accept, and nothing is reverted.
- **`report.md` states** `detect-only: writes were detected, not prevented`.

The self-test proves this through the real signed route, so `DETECT_ONLY_ALLOWED` and its mutants are gone.

### 11. Interfaces left for later sessions

| Session | What this leaves |
|---|---|
| 1.39 | The verbs and their exits; `--comparison FILE`, which fills `comparison_sha256`; `report.md`. `ORCHESTRATOR.md` is untouched and disagrees with amended rule 7 until then, which the human accepted |
| 1.40 | `bookkeeping_shape`: exactly one non-merge commit on the accepted commit, subject `Bookkeeping for session <id>`, no attribution, no deletions or mode changes, paths only in `ledger/<repo>.jsonl`, `ledger/<repo>.md`, `docs/ROADMAP.md`, `docs/adr/README.md` and the ADRs in `adr_accept`. Content checks are marked there for it. No code here writes that commit. `ledger-line.json`, signed inside `accept.txt` and written nowhere. `adr_accept[]`, each checked to exist and be `proposed`, nothing flipped. Phase `closed` stays unused |

### 12. Deviations

| # | They say | This ADR | Why |
|---|---|---|---|
| D20 | ADR-0023: the chosen planner implements, on resume | A fresh session of `[developer]`; planners never resumed | L45 |
| D21 | L45: "checkout writable" | Writable through a private overlay; the real tree changes only at apply | M31, M32 |
| D22 | L45: other gitignored tool directories read-only | All existing ignored paths are, except `.codegraph`, writable and discarded | M37 |
| D23 | L45: read-only "unless the receipt lists them" | `.git`, `.prism`, ignored paths, ROADMAP, `approvers` and ledger data are never listable | Git could not commit an ignored path, and each of the rest has its own rule |
| D24 | L45: `make verify` and every self-test "outside the sandbox", decide | Outside the developer's sandbox: `make verify`, `make security` and one self-test in a gate profile | M34, M44, as L45 asked to decide |
| D25 | ADR-0023: commit through the hook | The tracked hook through a generated wrapper, with a marker | M34, M35 |
| D26 | ADR-0024, ADR-0025: `resume_argv` may go | It stays, for the developer only | Section 5 |
| D27 | ADR-0023: `commit-message.txt`, no author named | Written before the run and approved | Section 4 |
| D28 | ADR-0023: the implementer at any enforcing level | `overlay` or signed `detect-only`; `read-only` refuses | Only overlay was measured; the human chose this |
| D29 | L45: HEAD is the commit "plus one" bookkeeping commit | Zero or one until 1.40, because nothing writes that commit yet | The human chose this |
| D30 | ADR-0023: approvers read from the upstream ref | Also fetched first, with a `namespaces=` option | M38; a same-user process could move a local tracking ref |
| D31 | ADR-0024 D2: `detect-only` through a mutant | The real signed route | L43 |
| D32 | ADR-0023 M5: Codex's usage on resume is this run | Cumulative; the runner takes the difference | R3 |
| D33 | ADR-0023 section 8: one self-test file for the runner | Adds `canary-gate-test.sh` | The human asked for it; it must watch agent-run too |

### 13. Self-test

`tools/prism/agent-run-gate-test.sh`, the same file, as ADR-0023 section 8 says, with stub agents, throwaway keys and a local bare remote. No real agent, no skips. `tools/prism/canary-gate-test.sh` is new.

| Group | What it adds |
|---|---|
| 12, 15, 21 | The `DETECT_ONLY_ALLOWED` mutants and the prompt2 gate's wait, replaced by the real route. No case dropped |
| 29 developer table | Each bad key, value and agent; `implement_args`; `[[self_tests]]`; the real values; the report |
| 30 `draft-prompt2` | Phases, override, the artifact grammar, each never-listable path, each attribution pattern, the plan verbatim, nothing run |
| 31 `approve prompt2` | No terminal, wrong code, each shown field, escapes, the banner and warning, every host refusal, receipt fields and modes |
| 32 refusals | Every reason, each proving the agent never ran, no overlay stayed, the lock is free, and recovery |
| 33 profile | Every write route: listed writable, an unlisted sibling read-only, `.git`, hooks, `Makefile`, `tools/prism`, a planted ruff, config paths, reach, a listed hook still sandboxed, the real-tree poll |
| 34 landing | Content, modes, deletes, renames, `replaced`, symlink, fifo, a symlinked parent, all or nothing, an edited `.gitignore`, `[developer]` kept |
| 35 commits | The hook ran inside the sandbox, the marker, the message's bytes, the author, each post-check, no `--no-verify` by trace, a test's reach |
| 36 red gate | A planted real ruff failure, stopping after two feedbacks, resume for all three vendors, the fresh path, cost and usage by difference, each non-red stop, green on retry, the attempt left staged |
| 37 gates | Preflight, profiles, order, baseline and summary checks, no new file during a self-test, deploy skipped, `deploy: OK`, `report.md`, the ledger line, `wait`, a killed supervisor, `profile = "gate"` |
| 38 signature | No signature, tampered, self-signed, other namespace, garbage, a symlink, approvers from the ref, a range editing them, comment-only, absent, a bad line, a passphrase through a pty, replay, the signer |
| 39 push | Success, the trace, order, a moved HEAD, a dirty tree, another branch, `pushurl`, `insteadOf`, a moved upstream, a force, a red `secrets-history`, a failed fetch, changed gates or report, a rejected push, bookkeeping allowed and each bad shape, `adr_accept`, a URL with a password |
| 40 detect-only | Unsigned, wrong key, changed, another HEAD, no waiver where bubblewrap exists, the whole signed cycle, serial planners, both hashes, each stray write detected |
| 41 sabotage | Each break to a copy makes the named behaviour fail |

## Consequences

- **A human approves one exact prompt, list and message once, and a fixed developer implements them in a sandbox.** Nothing lands until the run ends, and nothing outside the list lands at all.
- **Developer-written code first runs on the host only after a human has reviewed it,** with the exceptions below.
- **A session that lists gate paths runs developer-written tools on the host** at the self-tests and `make deploy`, before review. `approve` warns, and the signed accept names each.
- **The canary costs about one more self-test run,** roughly the slowest one, because they run side by side. It makes a clone of about 900 MB under `$TMPDIR`.
- **`make verify` now runs twice or more per cycle:** preflight, hook, after the commit. It takes about 25 s here.
- **A downstream with `ui = true`** should check its e2e self-test against the canary, because its specs under `tests/e2e/` may run on the host, and that self-test uses bubblewrap, so it cannot simply take the gate profile. This repo's `ui = false` runs no spec.
- **Stubs prove the rest.** R3 is the only real run. L49's Session 1.42 remains the proof of a full cycle, of OpenCode, and of both caps.
- **Residuals, beside those of ADR-0023 to ADR-0025:** the gate profile's network stays open for `audit`, though only the repo is readable there, and loopback services and abstract sockets are visible. An upper layer has no size cap, and M37 copied 291 MB on one `mv`. A killed supervisor can leave an attempt part applied. After review, a human's own `make verify` runs the same tests unsandboxed.
- **Reconsider if:** a vendor changes `--permission-mode` or its docs on isolation; a real run shows `bypassPermissions` refused by policy, as Anthropic's managed settings allow; the canary fires for a self-test that also needs bubblewrap, which would need its own sandbox design.

## Alternatives considered

- **A writable bind of the real checkout, with read-only binds over it, as L45's wording suggests.** M31: a parent `mv` removes the protected files. M32: mountpoints pollute the real tree, and a plant in the ignored `.claude/` stays invisible.
- **`git commit` inside a sandbox with a writable `.git`.** It needs carve-outs and post-checks for everything a test could write there. The wrapper keeps `.git` read-only.
- **A sandboxed `make verify` before an unsandboxed hook.** A test can tell where it runs and wait for the host. It would be a speed bump, not a boundary.
- **Leaving the `test` self-test on the host as a residual,** or holding it until after review. The first undoes section 6, and the second departs from L45's order. The human chose the gate profile.
- **The canary as a group inside `agent-run-gate-test.sh`.** It must watch that self-test too, which would recurse, and it would multiply the time of a file developers run often.
- **A developer-written commit message.** It would describe the result better, but "no attribution" would then rest on a filter alone. The results go in `report.md`.
- **A fresh session for every red gate.** Simpler, and no vendor resume to trust, but it loses the developer's reasoning, and re-orienting costs far more than resuming. M5 and R3 show resume works.
- **Feeding back a red gate after the commit.** It would need an amend or a second commit, and L45's shape allows one.
- **A private copy of the tree at the `read-only` level.** A second classifier and twice the route tests, for a level no measurement covers. The human chose to refuse.
- **A terminal check on `push`.** M38: a terminal adds nothing. The signature is the authority.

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

- `docs/ROADMAP.md` lines 43, 45, 47 and 49 (Sessions 1.36, 1.38, 1.40, 1.42).
- [ADR-0023](0023-orchestrator-cli-design.md), the design; [ADR-0024](0024-agent-runner.md), the runner; [ADR-0025](0025-planning-phase.md), the planning phase. All stay as written.
- **Claude Code:** [permission modes](https://code.claude.com/docs/en/permission-modes), [CLI reference](https://code.claude.com/docs/en/cli-reference). **Codex:** [non-interactive mode](https://learn.chatgpt.com/docs/non-interactive-mode). **OpenCode:** [permissions](https://opencode.ai/docs/permissions/).
- **OpenSSH 10.2:** `ssh-keygen(1)`, `-Y sign`, `-Y verify`, "ALLOWED SIGNERS".
- **Related ADRs:** [ADR-0012](0012-gate-runner-hardening-against-make-environment.md), [ADR-0014](0014-deploy-hook-and-no-target-declaration.md), [ADR-0015](0015-code-graph-tool-and-fail-closed-query-wrapper.md), [ADR-0020](0020-context-stats-and-per-agent-transcript-readers.md).
- **This change's files:** `tools/prism/agent-run.py`, `tools/prism/agents.toml`, `tools/prism/approvers`, `tools/prism/agent-run-gate-test.sh`, `tools/prism/canary-gate-test.sh`, `AGENTS.md`, `PRISM.md`, `docs/SETUP.md`, `docs/AGENT-REFERENCE.md`, `docs/adr/README.md` and this ADR.
