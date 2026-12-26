# Agent reference

On-demand reference for agents and humans: read a section when you need it. `AGENTS.md` keeps the rules and points here (ADR-0021).

## Pre-approved operations

The following operations are pre-approved as low-risk and should run without interrupting the human for permission:

- `ripgrep` / `grep` / `find` / `ls` against the working tree (no destructive flags).
- Reads under `docs/adr/*`, `src/<single-module>/*`, `tests/*`, `tools/prism/*`.
- `make verify`, `make security`, `make security-gate`, `make secrets`, `make secrets-history`, `make structure`, `make markdown`, `make readme-sections`, `make cs`, `make cs-fix`, `make imports`, `make types`, `make test`, `make audit` (read-only; queries api.osv.dev and pypi.org), `make e2e`, `make deploy` while `tools/prism/deploy.toml` says `target = false` (it deploys nothing and writes only a temp dir it removes), `make dev` (syncs the gitignored `.venv/` from `uv.lock`; also writes uv's download cache under `~/.cache/uv`), `make doctor` (read-only: installs nothing, writes nothing, reaches no network), `make init` only while running `INSTALL.md` on a fresh copy (it writes that copy's own files and git config from `.prism/init-answers.toml` and nothing until the human has seen every value; it reaches no network, runs no OpenSSH program, and never reads, lists or writes `~/.ssh`), `tools/prism/structure-gate-test.sh`, `tools/prism/readme-sections-gate-test.sh`, `tools/prism/cs-gate-test.sh`, `tools/prism/imports-gate-test.sh`, `tools/prism/types-gate-test.sh`, `tools/prism/test-gate-test.sh`, `tools/prism/secrets-gate-test.sh`, `tools/prism/audit-gate-test.sh` (needs the network), `tools/prism/security-gate-test.sh` (needs strace and bwrap; never reaches the network), `tools/prism/hook-gate-test.sh` (makes git commits only in its temp fixtures; never reaches the network), `tools/prism/e2e-gate-test.sh [BROWSERS_DIR]` (needs the pinned chromium-headless-shell build in `BROWSERS_DIR`, default `.venv/ms-playwright`, plus strace and bwrap; never downloads a browser and never reaches the network), `tools/prism/deploy-gate-test.sh` (needs strace and bwrap; never reaches the network), `tools/prism/doctor-gate-test.sh` (needs strace, bwrap, the pinned uv and `make dev`; never reaches the network), `tools/prism/init-gate-test.sh` (needs strace, bwrap, ssh-keygen, node, markdownlint-cli2 and `make dev`; runs `make init` only in template-shaped copies in its temp dir, with a fake HOME and synthetic public keys; runs `ssh-keygen -l` only on those keys, with a fixture HOME; never reaches the network), `tools/prism/context-stats-gate-test.sh` (needs strace, bwrap and `make dev`; reads only synthetic transcripts; never reaches the network), `make agents-check` (runs each agent's `--version`, `--help` and login check sealed, with no network and its state read-only, so no model call; sends a credential-free GET to any agent server on loopback; writes only a temp dir it removes), `.venv/bin/python -I -B -S tools/prism/agent-run.py wait|status …` (read-only), `.venv/bin/python -I -B -S tools/prism/agent-run.py recommend …` and `self-tests …` (read-only; `recommend` runs each agent's `--version`, `--help` and login check sealed, so no model call), `.venv/bin/python -I -B -S tools/prism/agent-run.py fetch` (writes only `.git`'s fetch state and the gitignored `.prism/lock`; reaches only the origin remote; never prompts and never pushes), `.venv/bin/python -I -B -S tools/prism/agent-run.py draft …` (writes only under `.prism/` and runs nothing), `.venv/bin/python -I -B -S tools/prism/agent-run.py draft-prompt2 …` (writes only under `.prism/` and runs nothing), `tools/prism/agent-run-gate-test.sh` (needs strace, bwrap, ssh-keygen, ssh, markdownlint-cli2 and `make dev`; stub agents only; throwaway keys; a bare remote in its temp dir; loopback only), `tools/prism/agent-run-gate-test.sh --check-targets` and `tools/prism/orchestrator-gate-test.sh --check-targets` (read-only, and `make dev` only: each checks that every sabotage target in its script is in the file it edits and runs nothing else, so it needs no bubblewrap and runs inside a sandbox; exit 0 when every target is present, 1 otherwise), `tools/prism/orchestrator-gate-test.sh` (needs ssh, strace, bwrap, ssh-keygen and `make dev`; stub agents only; loopback only; throwaway keys; a bare remote in its temp dir), `tools/prism/canary-gate-test.sh` (runs every host-run self-test in a throwaway clone it makes under `$TMPDIR`, about 900 MB; reaches the network only through the audit self-test), `.venv/bin/python -I -B tools/prism/e2e-check.py digest …` (read-only), `.venv/bin/python -I -B tools/prism/deploy-check.py env-diff …` (read-only), and the individual gate commands (`gitleaks` — always with `--redact`, never with `--report-path` to a file; `ruff`, `mypy`, `pytest`, `coverage`, `import-linter` / `lint-imports`, `pip-audit`; `bandit`, which writes stevedore's entry-point cache under `$XDG_CACHE_HOME`, by default `~/.cache/python-entrypoints`; `semgrep` — only `scan --experimental` or `--version --experimental`, with `--metrics off --disable-version-check` and repo-owned `--config tools/prism/…` files, never a registry, `auto` or URL config, and never `login`, `ci`, `mcp`, `publish`, `install-semgrep-pro` or `--legacy`; `playwright` — only `--version`, `install --help` and `install --dry-run`).
- Code-graph queries through the wrapper: `.venv/bin/python -I -B tools/prism/graph-query.py context|impact|query …` (they write only SQLite's temporary files inside the gitignored `.codegraph/`), `make graph-refresh` (writes only `.codegraph/`), `make graph-install` (queries registry.npmjs.org; writes only the gitignored `tools/prism/graph-tool/node_modules/` and a temp dir it removes), and `tools/prism/graph-gate-test.sh` (needs the installed tool, strace and bwrap; never reaches the network).

The operations that need explicit human approval stay in `AGENTS.md` "Tool-permission preamble".

## Session economics

Why these matter: each rule keeps per-turn context closer to its irreducible floor. Without them, a multi-turn implementation task can balloon into hundreds of thousands of tokens of cumulative cache, which costs time and degrades model coherence on the actual edit. Rule 6 is the reward-hacking defense — the gate is non-negotiable. (That session-wide figure is inherited from ForgeKit's experience and not re-measured here. This repo measures first-turn load instead: ADR-0020 and ADR-0021.)

Where your agent has an effort or reasoning setting, default to **medium**. Escalate to **high** only for cross-module work or when proposing a new ADR. Higher effort levels are generally not justified here — the bottleneck on a feature is design clarity (handled in the plan-review step) rather than reasoning depth.

These are not hard rules — they are observed cost patterns from ForgeKit. This repo's own first-turn baseline is in ADR-0020 and ADR-0021, and `make context-stats TREND=1` reports the current one:

- **One feature = one session.** Restated from Context discipline because cost evidence confirms it: a focused single-feature session is far cheaper than a multi-feature marathon that crosses the long-prompt-premium threshold.
- **Hygiene sweeps split across sessions.** If multiple unrelated drift items need fixing, each goes in its own focused session rather than being bundled.
- **Use a cheaper model for the locate phase if possible.** A read-only sub-agent ("Agent capabilities" below) and read-heavy reconnaissance do not need the top model; configure a cheaper model for those sub-agents if your agent supports choosing one per sub-agent.

The orient-phase floor stays in `AGENTS.md` "Session economics".

## Code-graph refresh notes

ForgeKit's tool (gitnexus) appended a governance-doc H1 block to `AGENTS.md` / `CLAUDE.md` on every run, so its refresh was routed through a wrapper with a skip flag to leave docs untouched. This tool's `init`, `sync` and `status` leave tracked files alone, and only its `install` command, which nothing here runs, writes to those docs, so no flag is needed. Self-test, run on demand: `tools/prism/graph-gate-test.sh` (needs the installed tool, strace and bwrap; never reaches the network).

## Local project completion

Default local mode uses a private Git checkpoint inside `.git`, created by
`tools/prism/agent-run init-local` after installation's commits. No external
repository, hosting account, keys or user push is needed. Scope receipts,
reviews, commit history and security/quality gates still apply.

The human approves a manual plan in their terminal. After a green report
and close draft, they run `tools/prism/agent-run finish-local <id>` to
validate the session, commit only generated bookkeeping through the hook,
and advance the checkpoint. It does not sign or push, and agents never run
this human-only command. It refuses a close draft containing ADR acceptance;
redraft without ADR flips and handle human ADR decisions/status-only commits
separately. The initial module decision is accepted during installation before
the checkpoint. In an explicitly requested autonomous run,
`close --auto` commits each item without advancing that checkpoint; the
human reviews and confirms the run with `finish-local` on its last session.

The hosted `close`, `accept`, `bookkeep` and `push` details below apply only
to signed hosting. Hosted CI can also report a manual push as described below.
These are optional, and their signature checks are unchanged.

## Optional unsigned hosted completion

Use this existing manual Git route only when the human explicitly chose
hosting without signing. Do not run or retry the close draft's printed
`close` command. A missing or failing credential in signed mode is a stop,
never a reason to switch to this route.

The human reviews `report.md`, the gate/review results and the close draft.
They append `.prism/sessions/<id>/close/ledger-line.json` exactly once to
`ledger/<repo>.jsonl`, apply the requested edits listed in
`close/roadmap-change.txt`, and commit through the enabled pre-commit hook.
Any ADR acceptance needs its own explicit human decision and status-only
commit. Use an ordinary commit subject such as `Record manual completion`;
never use the reserved `Bookkeeping for session <id>` subject, which claims
the runner's verified close shape. After bookkeeping, run `make verify`,
`make secrets-history` and `make deploy` without overrides. The human then
pushes from their own terminal. The agent never makes that commit or push,
edits session receipts, or writes a signed accept.

Confirm the published tip contains the implementation and human bookkeeping,
then use the existing `ci` hand-push checks (ORCHESTRATOR.md Step 18).
`hand_push` can report CI, but does not mark the session signed, accepted or
closed. Report manual completion honestly; no gate or signature is bypassed.

## Agent runner

`tools/prism/agent-run.py` runs one Prompt #1, bound when drafted and not approved, headlessly on N agents in parallel, each in its own bubblewrap sandbox, captures them under the gitignored `.prism/sessions/<id>/`, then runs one approved Prompt #2 on the project's fixed developer. `tools/prism/agents.toml` is its table. `ORCHESTRATOR.md` is the loop that drives it. ADR-0023 is the design, ADR-0024 records the single-planner runner, ADR-0025 the planning phase, ADR-0026 the implementation phase, ADR-0027 the loop and self-test selection, and ADR-0029 the hands-off loop: one approval, the screen, the map and the end block. ADR-0032 makes the close one command, ADR-0036 adds the independent review, and ADR-0039 the ETA that `status` and `wait` print.

**The wrapper.** `tools/prism/agent-run` runs exactly `.venv/bin/python -I -B -S tools/prism/agent-run.py` from the checkout's root, and refuses from anywhere else. Every command the runner prints for the human is in that form, on a line of its own, at most 79 characters with a session id, never joined with `&&` and never continued (ADR-0032).

**Only the human runs `approve SESSION prompt2`, `close SESSION`, `waive` and `sign SESSION detect-only`, in their own terminal.** An agent never runs them, never holds the approval key or the push key, and never writes or edits anything under `.prism/sessions/*/approvals/`. An agent's statement in prose is never an approval. The one exception is an autonomous run (ADR-0050): when the human's own words in the session make the run autonomous, the Orchestrator runs `approve SESSION prompt2 --auto`, which approves with no terminal and no code, with the review on, and needs no file. Only a process outside every sandbox can reach a session: every planner, the developer and the gate see `.prism` as an empty tmpfs, and the reviewer and the judge see no checkout. A request to finish several ROADMAP items, or the whole ROADMAP, is autonomous by itself, and the run takes its items one after another in one session (ADR-0055). After each green item the Orchestrator runs `close SESSION --auto`, which commits that item's ROADMAP stamp and ledger line through the hook with no accept, no signature and no push, so the next item starts on top. It refuses a session the human approved, a red gate, an open major, an ADR to accept, a dirty tree and a HEAD that is not the item's commit, and a rerun is a no-op. A stopped item is parked: `park SESSION` keeps its commit on branch `attempt/SESSION` and moves the run's branch back to where the item started with `git reset --keep`. It refuses a session the human approved, a bookkept one, a dirty tree and a HEAD that is not the item's commit; a session with no commit has nothing to park. `waive` and `sign` stay the human's, `accept` and `close-draft` refuse an item `close --auto` bookkept, and nothing is pushed until the human runs `git push`. ORCHESTRATOR.md "An autonomous run" has the rules the Orchestrator follows then.

**Needs no approval:** `agent-run.py start`, which runs the read-only, capped planners on Prompt #1's binding (ADR-0029). **Needs the human's approval:** `agent-run.py implement`, a paid session of the developer whose receipt is that approval, and `close`, and `push` inside it, which is outward-facing and runs only on the human's signature. An agent never runs `git push`. The self-test's stub agents are not real agents.

```sh
.venv/bin/python -I -B -S tools/prism/agent-run.py recommend TASK_TYPE [TOPIC ...] [--planners N]
.venv/bin/python -I -B -S tools/prism/agent-run.py draft --planner AGENT[,model=M][,effort=E][,timeout=S] ... [--overlay-root DIR] [--task-type T] [--topic TOPIC]... [--roadmap-item I] [--request FILE] < prompt
.venv/bin/python -I -B -S tools/prism/agent-run.py start SESSION
.venv/bin/python -I -B -S tools/prism/agent-run.py wait --timeout 540 [SESSION]
.venv/bin/python -I -B -S tools/prism/agent-run.py status [SESSION]
.venv/bin/python -I -B -S tools/prism/agent-run.py draft-prompt2 SESSION --choose N --why TEXT --summary FILE --artifacts FILE --commit-message FILE [--override] [--comparison FILE] [--timeout S] < prompt
.venv/bin/python -I -B -S tools/prism/agent-run.py screen SESSION prompt2
.venv/bin/python -I -B -S tools/prism/agent-run.py approve SESSION prompt2 [--auto]
.venv/bin/python -I -B -S tools/prism/agent-run.py implement SESSION
.venv/bin/python -I -B -S tools/prism/agent-run.py judge SESSION
.venv/bin/python -I -B -S tools/prism/agent-run.py close-draft SESSION (--roadmap-stamp ITEM | --roadmap-change FILE | --no-roadmap) [--adr-accept NNNN|<ns>-NNNN]...
.venv/bin/python -I -B -S tools/prism/agent-run.py close SESSION [--auto]
.venv/bin/python -I -B -S tools/prism/agent-run.py park SESSION
.venv/bin/python -I -B -S tools/prism/agent-run.py accept SESSION [--adr-accept NNNN|<ns>-NNNN]... [--remote R] [--branch B]
.venv/bin/python -I -B -S tools/prism/agent-run.py bookkeep SESSION
.venv/bin/python -I -B -S tools/prism/agent-run.py push SESSION
.venv/bin/python -I -B -S tools/prism/agent-run.py ci SESSION
.venv/bin/python -I -B -S tools/prism/agent-run.py waive SESSION
.venv/bin/python -I -B -S tools/prism/agent-run.py sign SESSION detect-only
.venv/bin/python -I -B -S tools/prism/agent-run.py self-tests [--range A..B | --paths FILE]
.venv/bin/python -I -B -S tools/prism/agent-run.py self-tests --rework PREV..CUR --green NAME[,NAME...]
.venv/bin/python -I -B -S tools/prism/agent-run.py self-tests --run [--jobs N] [--shard i/N] [--time] [--limit S]
.venv/bin/python -I -B -S tools/prism/agent-run.py fetch
.venv/bin/python -I -B -S tools/prism/agent-run.py classify AGENT STREAM_FILE
make agents-check
```

- **`recommend`** says how many planners, and which agents, models and efforts, from the ledger's blind judge scores, with the sample size behind each. Only `ledger/<repo>.jsonl` ranks. `ledger/<repo>.md` is shown and never ranked, because it has no task type or topic and a reviewer who knew the model wrote its tags. A group with no judged plan says "no history", and one with fewer than `min_ranked_cells` agent/model/effort cells at `min_cell_plans` plans says "too thin"; both spread as widely as what runs without queueing, each agent, then each model, then each effort, least-tried first: every run whose agent started counts, `ok`, historical `over_budget`, `timed_out`, `cut_off`, `crashed`, `auth_failed`, `violated` or `excluded`, a plan or none, and a `stopped` or `sandbox_failed` one does not, and each spread line says `D of R runs delivered, J judged` (ADR-0044). Only an agent with login `ok` counts, and the rest are printed with why. One bad ledger line refuses the whole answer, naming the line.
- **`task_type`** is closed: `feature`, `fix`, `gate`, `tool`, `docs`, `design`, `hotfix`, `other`. **Topic tags** are closed per project, in `[recommend] topics` in `agents.toml`.
- **`draft`** records the prompt and planners and runs nothing. It appends a fixed note to the prompt telling a headless planner to put its questions in its final message, and, with `--request`, the request itself, numbered, because a planner cannot read `.prism/`. So `prompt1.md` is exactly what is hashed, bound and sent. `--roadmap-item` must match exactly one `Session <item> -` line. It refuses, with exit 3 and no session, a Prompt #1 that lacks one of `ORCHESTRATOR.md`'s mandatory texts, naming its label, because no human reads it, and it reports how many bytes the prompt carries beyond them, warning over 8,192 (ADR-0028, ADR-0029). It writes `prompt1-binding.txt` (mode 0600, ASCII, `prism-binding 1`): the session, repo, HEAD, tree, prompt, table and level hashes, the classification and each planner's caps, with no nonce and no approval, and records its sha256 as `bindings.prompt1` in `state.json`. It prints the `start` command, the enforcement level, the scope source and which planners queue, and, below the overlay level, that no private layer guards the state roots, which `start` repeats (ADR-0037).
- **`approve SESSION prompt2`** is the one approval. It shows at most 15 lines of at most 80 printable ASCII columns: the session and repo, HEAD and branch with the sandbox or `NO SANDBOX` and the waiver's hash, which planners ran and how each ended, the chosen plan with `OVERRIDE` first when it is one, the Orchestrator's 1-to-3-line summary, the files with gate paths first, the self-tests, the developer and its caps, and the full Prompt #2 by path and sha256, then asks for a random code on `/dev/tty`. A list too long folds into `+k more` naming where the rest is. A screen over the limits is refused with no receipt. The receipt (`prism-receipt 4`) binds the screen's own sha256, the comparison and Prompt #1's binding, whether the review is on (ADR-0041) and who approved, `approved_by human` or `auto` (ADR-0050); an older receipt reads as the human's. It has no `--yes` flag. With `--auto` it prints the same screen and writes the same receipt with no terminal and no code, the review on, after the same checks; no argv can switch the review off. `approve SESSION prompt1` exits 2, writes nothing and takes no lock: there is no such gate.
- **`screen SESSION prompt2`** prints exactly that screen with `XXXXXX` for the code, so the Orchestrator can check it first. It needs no terminal, takes no lock, writes nothing to the session or the checkout, and cannot approve. It exits 0 with the screen, 2 on a bad flag (`prompt1` included) and 3 when `approve` would refuse.
- **`start`** checks the binding, then refuses, with exit 3 and nothing run or used, a host where `implement` must refuse: the `read-only` level, a self-test requirement checked upfront that is missing, or a developer whose login is not `ok` or whose agy settings would allow AI credits (ADR-0060). `start SESSION --plan-only` plans there anyway and records a `plan_only` event (ADR-0058). It refuses the same way a planner whose agent's login is not `ok`, `unknown` included, asking each agent once, and an agy planner whose own `settings.json` would allow AI credits (ADR-0060). Then it returns at once with a detached supervisor running, so an agent's shell-tool limit cannot kill a run. `wait` is capped at 540 s for the same reason. Call it again on exit 4. Just before it returns, it warns about any agent process of this user that it did not start and whose working directory is in the checkout, then goes on (ADR-0028).
- **`fetch`** is `ORCHESTRATOR.md` Step 2's `git fetch origin` with every prompt off and a 120 s limit, in a new session with no terminal. It prints how far behind and ahead the branch is, and notes when origin fetches and pushes through one URL, which means no read-only key is in use (`INSTALL.md` "The read-only fetch key"). It takes the session lock, so it refuses while a session runs. It ignores `core.sshCommand`, so a custom command belongs in `~/.ssh/config`.
- **The prompt goes on stdin only,** because argv is visible in `/proc/<pid>/cmdline`. No table key can name it. agy reads it as one stream-json line, which the runner writes from it (ADR-0060).
- **A timeout may only lower** an entry's `timeout_s`, never raise it. Money limits were removed (ADR-0064): passing `budget=` to `draft --planner` or `--budget` to `draft-prompt2` is refused, and any cost an agent CLI reports is recorded only observationally in the ledger (`null` when unreported, never assumed).
- **One session at a time,** by a lock the kernel frees when its holder dies. Planners over an agent's or an endpoint's `max_parallel` wait as `queued`, in ascending order, and each timeout counts from that planner's start.

**A binding is refused** by `start`, with exit 3 and nothing run, when it is missing, already used, tampered with, for another gate, session or repo, or when the prompt, HEAD, tree, planners, caps, `agents.toml` or enforcement level changed since the draft. It also binds `request.md`'s sha256, `task_type`, topics and `roadmap_item`, because `request.md` sits under `.prism/`, which the tree hash leaves out. A new draft recovers from any of them. A session an older runner approved (`prompt1_approved`) is refused the same way. **A Prompt #2 receipt is refused** by `implement` on the same grounds, and when the screen it would show now, the comparison or Prompt #1's binding differs from what was approved. Neither is tamper-proof: the same user could forge one, and a process that makes its own pty could answer `approve` (ADR-0023 section 3). The aim is that faking one takes an openly hostile act.

| Exit | `recommend` | `draft` | `approve` | `start` | `wait` | `status` | `check` (`make agents-check`) |
|---|---|---|---|---|---|---|---|
| 0 | Answered, even "no history" | Drafted | Approved | Supervisor started | At least one usable plan | Printed, any state | No FAIL line |
| 1 | Tool fault | Tool fault | Tool fault | Tool fault | Tool fault | Tool fault | A FAIL line |
| 2 | Bad flag, task type or topic | Bad flag, task type or topic | Bad flag, or `prompt1` | Bad flag | Bad flag or `--timeout` out of range | Bad flag | Bad flag |
| 3 | Bad table, unreadable ledger or no usable agent | Refused, a mandatory text missing | Refused, no terminal, wrong code or a screen over its limits | Refused | No readable session, or not started | No readable session | Bad table |
| 4 | | | | | Still running | | |
| 5 | | | | | Ended with no usable plan | | |

`self-tests` exits 0 with its answer, including a run-all when it cannot read the changes, 1 when `--run` has a red body or exceeds `--limit S`, 2 on a bad flag and 3 on a bad table (`docs/GATES.md` § "Self-test selection"). `fetch` exits 0 when fetched, 1 on a tool fault, 2 on a bad flag, 3 when refused (no origin remote, a password in its URL, a session running), and 5 when the fetch itself did not finish.

Through make, any non-zero exit becomes 2, so read the message line.

**A planner's status,** first match wins:

| Status | Meaning | Plan usable? |
|---|---|---|
| `stopped` | The real tree changed during the run, and every planner stopped. `status_before_stop` keeps what a finished one was. Nothing is restored; the human decides | No |
| `sandbox_failed` | The sandbox could not start, or `start` refused: no enforcement, a bad overlay location, an agent server not shown to be protected | No |
| `violated` | The planner wrote outside what it may, pinned to it. `writes.txt` or `violations[]` lists it; the real tree is unchanged | No |
| `excluded` | Below the overlay level only: a state-root change could not be pinned between planners of one agent, so each was stopped and excluded. `exclusions[]` names the path, and its plan and logs are kept | No |
| `cancelled` | It was queued behind such a change, and never ran | No |
| `timed_out` | Past its timeout; the partial stream is kept | No |
| `cut_off` | Every other planner had ended with a plan usable, none was queued, and it ran `PLANNER_GRACE_S` (300 s) more, so `stop_runs` stopped it. It gets no grace, 0 s, when its exact agent, model and effort ended their last two conclusive runs in historical `over_budget` or `timed_out`, in the ledger and the recorded sessions; a `cut_off` run is not conclusive, an `ok` one ends the streak, and so does one cut off with no grace, so a streaked cell loses its grace once in a row, and history that cannot be read keeps the 300 s. `cut_at`, `grace_s` and the `planner_grace` event say which. Its pid, times, cost and partial stream are kept, and `meta.json` says `cut_off` (ADR-0041, ADR-0044) | No |
| `model_refused` | A model's safeguard refused the task, as the stream's top-level fields say, never its text. The run is stopped 5 s after the refusal if it has not ended, and its slot reruns on another enabled model as a new record with `replaces`, spending at most twice the slot's timeout; with nothing left it is `exhausted` (`no_candidate`, `cap_spent`, `no_agent`, `record_limit`, `sandbox_failed` or `stopped`). It never waits for a login (ADR-0045, ADR-0064) | No |
| `over_budget` | Historical pre-ADR-0064 status; no new run produces it | No |
| `auth_failed` | The agent reported a login failure | No |
| `crashed` | A non-zero exit, no success event in the stream, or no plan text | No |
| `ok` | Exit 0, a success event and a plan. An agent's exit code alone never means success | Yes |
| `orphaned` | Reported by `status` when the supervisor is gone, by boot id, pid and start time | No |

Before a planner ends it is `drafted`, `queued` or `running`. One planner's failure does not stop the others, and a session with no usable plan ends in phase `stopped`.

**While a session runs, an Orchestrator calls only `status` and `wait`.** The runner compares the real tree about every 2 s and stops every planner on a difference. At the overlay level an untracked or ignored cache, graph index or coverage file and remote-tracking ref updates (`.git/refs/remotes/**` and matching `packed-refs` entries) do not count, so a graph query's `.codegraph/codegraph.db-wal` or a host fetch/push no longer stops a run, and an edit to a source file, HEAD, a local branch or tag ref, a hook or `.venv` still does. Below the overlay level every difference counts (ADR-0037, ADR-0062).

**At the overlay level each run gets a private layer over its agent's state roots** (ADR-0037). Its writes there are judged from that layer alone, so another session's write to the real root is never pinned on it. After the run, each added volatile regular file is copied back to the real root, never over one that exists; a volatile write that changes or deletes a real file is dropped and listed in the record's `state_dropped`, and `state.txt` lists every line. A developer's layer lasts its whole run, so a resume finds its own transcript.

**Questions from a planner** cannot be asked during a run. Each plan ends with a `## Questions for the human` section. `plan.md` is the plan, `final.md` the stream's final message (which is also the plan when the plan file only points at it, ADR-0067), and `questions.md` that section. `status` prints how many there are, or `missing`.

**`make agents-check`** prints the enforcement level (`overlay`, `read-only` or `detect-only`), then each agent's version, flag drift against its help pages, login (`ok`, `no` or `unknown`, and `unknown` never counts as ok) and whether it launches in its profile, then any agent server. A version other than `tested_version` warns. Flag drift, a profile failure, an open or unknown server, `detect-only` or `read-only`, a missing self-test requirement checked upfront, or no enabled agent installed is a FAIL. A requirement checked only when a change selects its self-test (`requires_upfront = false`) warns while it is missing (ADR-0058). The table is schema 7 (schema 6 is still read, ignoring retired money keys, and `agents-check` prints once which keys are ignored; schema 5 is refused as dropped). Its `[reviewer]` gets its own line (agent, model, effort, mode, fallback, level, timeout and login), a reviewer that is not installed is a FAIL, and its review flags, `builtin_argv`'s words included, count in flag drift. A schema-1 `guard.toml` is also still read, and `agents-check` prints once which retired money keys it ignores (ADR-0064).

**The implementation phase** (ADR-0026):

- **`draft-prompt2`** records Prompt #2, the chosen plan, the exact files the developer may write, the commit message and the summary, and runs nothing. `--summary FILE` is required: 1 to 3 lines of printable ASCII, each at most 74 characters, saying what the plan does, or exit 3. `prompt2.md` is the text, a fixed note, the summary under `## Summary shown at approval`, the list, the self-tests that list selects, any salvaged-edits notice from a prior stopped uncommitted implementation (omitted with `--no-salvage`, bound read-only under `implementation/prior/`), and the whole plan, verbatim, so the developer reads the claim the human approved, and stops if the plan contradicts it. A plan the runner did not call usable needs `--override`, and only a violated or excluded one can have it. On a stopped uncommitted implementation it archives the prior attempt, logs, gates, review and consumed receipt under `implementation/prior/<k>/` so a fresh approval can restart it (ADR-0062). It reports, and never refuses, which of Prompt #2's required words its text lacks (`make verify`, `make security`, `make deploy`, `deploy: OK`, `side-effect`, `docs/ROADMAP.md`) and its size, for the Orchestrator: the approval screen leaves it out.
- **Never listable:** `.git`, `.prism`, ignored paths, `docs/ROADMAP.md`, `tools/prism/approvers` and the ledger's data files.
- **The commit message is written before the run and approved byte for byte,** so no developer process writes any of it. No AI attribution, ever: a trailer, a `generated with` line, a vendor link or a non-ASCII byte is refused at each step.
- **`implement`** checks the receipt, refuses a developer whose login is not `ok` or whose agy settings would allow AI credits, as `start` does (ADR-0060), runs `make verify` in the gate profile as a preflight, then runs a fresh session of `[developer]` in an overlay. The real tree does not change during that session. The developer has `.git`, the gate paths, `.venv` and the agents' config paths read-only unless the receipt lists them, and no key. It gives the same warning as `start` about other agents, and `report.md` lists whom it named.
- **Only the runner lands edits,** from outside, after the agent has ended. A path outside the list, a symlink or a fifo makes the attempt `violated`, and none of it lands. Ignored paths never leave the overlay.
- **A red gate** is the hook exiting non-zero during `git commit`, a red early check on changed self-test scripts or `agent-run` groups before the review (ADR-0063), or a selected self-test that is red after the commit (ADR-0030 F1). Either is fed back to the same developer while the session's bound attempts last: `[developer]`'s optional `max_attempts`, 1 to 5 and 3 when absent, the first run included, which `draft-prompt2` binds, the screen shows and the receipt's `attempts=` carries, so a table changed after the draft is refused at approval (ADR-0051). It goes back on its own session through `resume_argv`, or a fresh one where the table has none or the stream named none. A red hook goes back with the end of its output. After the commit, every red item of that gate run goes back together, in one attempt (ADR-0040 section 10): a red `table` record (ADR-0033) first, with its problems, then a red `make verify` or `make security`, with why its record is red and the end of its log (ADR-0041), then each red self-test, with why its record is red (exit, count and baseline, or for a shard its own OK line and the summed baseline), this run's FAIL lines and its own verdict line, and then the end of the rest of this run's output, read from the `log_offset` its record keeps. Each part that carries a log, each red shard and each red check its own, has an even share of 64 KiB, never under 8 KiB. A self-test's fix amends the one feature commit, whose parent stays the approved HEAD; the amended commit gets a review round of its own, then its pass runs only what the change since the last pass selects plus the self-tests not yet green (ADR-0041, `docs/GATES.md` § "Self-test selection"). A fix that needs a file outside Prompt #2 stops the cycle as `violated`. A red history scan or deploy after the commit is not fed back. When the attempts are used up on a red self-test, table, `make verify` or `make security`, the session is reported with the developer's status `red_gate`, and `accept` refuses it.
- **The review** (ADR-0036) is on by default in every cycle, and the human can switch it off for one session only by typing the approval code with `-off`; the receipt binds it, the record says `switched_off`, and it never reads as passed (ADR-0041). The schema-6/7 table declares `[reviewer]` and an `[agents.<name>.review]` table for every agent. Schema 5 was dropped, and this runner never records `not_declared`; only a session a supervisor before the drop approved under the schema-5 table carries it. Claude Code reviews with `/code-review` on stdin, and Codex with `codex exec review` from `builtin_argv`, whose model, effort and sandbox override ride in it, and whose findings call is `codex exec --json`. Review calls have no dollar cap: only the shared deadline holds (ADR-0064). Codex's `codex exec review` has not been measured against a real Codex. It runs only on a commit the table, `make verify`, `make security` and the early check on changed self-test scripts and `agent-run` groups passed, before the self-test pass and before `make deploy`, so deploy never runs on an unreviewed or blocked commit, and a review fix costs no self-test pass (ADR-0041, ADR-0063). The reviewer works in a throwaway two-commit copy outside the checkout, `HEAD~1..HEAD` being exactly the developer's diff, with `.review/prompt2.md` and the commit message, no remote, no `.prism` and its agent's transcripts masked; a copy whose trees differ from git's fails closed. It runs read-only, with `isolate_args` keeping repository settings out, then a second call with its tools off (`extract_args`) turns the review into findings JSON, both under one deadline, per run. A run whose built-in review gives no usable text falls back to the runner's own prompt where `fallback = "prompt"`, and a failed run gets one more (`REVIEW_RUNS = 2`). A run that meets Claude Code's usage limit waits for the reset time the CLI printed and runs again, uncounted, at most twice a round and never past 5 hours 15 minutes (ADR-0067). A claude call whose final top-level answer is a `<synthetic>` message, one Claude Code wrote itself, fails only when that answer's first line reads as a client error (`API Error`, `Failed to authenticate`, `OAuth token`, `Invalid API key`, `Not logged in`, `Please run /login`, a usage limit, a rate limit within its first 40 characters and the like), whatever its result row says, as `auth` where it names authentication, else `error`; a `/code-review` answer is synthetic too, so the model alone never fails a call. A built-in review that ends so is `builtin_failed` and falls back to the prompt, and a prompt or findings call that ends so fails its run, so the review fails closed (ADR-0054). After each run the copy and the real checkout are compared, and a change is `violated`. A finding counts only when its quote is at the path and line it names at the commit, or, for something Prompt #2 asks for, in Prompt #2. A major the runner cannot anchor so, its quote missing, not printable ASCII, not at its line or not in Prompt #2, or its line no line, stays open as `unverified`, with why, its cited file and line kept, and blocks like any major. A path the runner cannot use is never kept and reads `(no usable path)`. One within 5 lines of an open major in the same file is that problem, dropped as one problem, one major. ADR-0052's caps judge it by the file it cites, and after the first completed review it is `out_of_diff` only when that file is at the commit and unchanged since. A later review that no longer raises it, and in which call B does not hold it open, resolves it (ADR-0053). Anything else, a minor among them, is dropped and counted; the runner synthesizes no finding. Its severity is the reviewer's own rating (ADR-0041): a word for minor (`minor`, `low`, `nit`, `info`, `trivial`, `suggestion`) is minor, and no rating or any other is major. A minor whose category is `correctness`, `security`, `contract`, `gate_bypass` or unknown is marked `category_major`. Review convergence (ADR-0052): a `scope` finding, one that disputes what Prompt #2 settled or asks for work it does not ask for, is minor whatever it states, and so is a finding in `tests/` or a `tools/prism/*-gate-test.sh` script that is not `security` or `gate_bypass`, where a test that can pass without checking anything is `gate_bypass`; each records `capped`, and nothing after the cap raises it, as this runner has no native severity floor. Call B is given Prompt #2, at most 100000 bytes cut at a whole line, before the earlier-findings section, so what follows that marker is as it was. From a session's second completed review on, a finding new to the session blocks only if its anchored lines come within 5 lines of the lines changed since the last completed review's commit, a deletion's neighbours included, by the runner's own `git diff -U0`; otherwise it is `out_of_diff`, with `outside_delta` that commit, listed and never sent back, and one with no file is `out_of_diff` too. Earlier open findings must still be settled, and each review run records the commit it reviewed. Only the open majors go back to the developer inside the same bound attempts; every minor is listed in `report.md`'s `## Review` and the ledger line's `review.minors`, and never goes back. From round 2 the findings call is given each earlier open finding by id, with its quote, the lines at the commit that hold it and the runner's own `git diff` of its file since the round that last raised it, as data, and marks it `resolved` or `open`, each with a quote, matched as it was shown: a leading `|`, then a `+` or an `N:`, each with its space, dropped, still 12 characters at least, against each line flattened with anything not printable ASCII as `?`. The runner settles each against git (`settle_earlier`, ADR-0044): `resolved` is `fixed` only when its quote is in an added line of that diff, or the finding's lines were removed or rewritten and its quote is gone from the file; an `open` with no quote of a line at the commit is `fixed` on that same second evidence; anything else stays open, and so does one left out, one raised again, and one whose diff git cannot give. No diff is too long to settle one: a diff too long to show call B, which is cut at whole lines after 60000 bytes, still settles a fix. A file git's rename detection says was renamed is followed to its new path, so a move fixes nothing; added lines are matched raw, as shown, so a carriage return or a no-break space is a `?`; and a quote may be as long as the longest line call B can be shown. What call B is shown under the findings is 200000 bytes in all, held lines included, each finding given an even share of what is left. A finding raised again keeps none of its earlier fix. A fixed finding records `fixed_by`, the commit, and its evidence, and `report.md` says `fixed by the commit <sha>: path:line`. The developer's words never settle one. A `decline <id> <reason>` line in the developer's final message is recorded, and since only majors go back, every decline is refused. A major still open after the last attempt reports the session as `review_blocked`; a review that never answers reports it as `review_failed`, which is not fed back. `review/review.json` holds the record, which `report.md`'s `## Review`, `status` and the ledger line's `review` object show.
- **The hook and `make verify` run in the gate profile,** with `.git` read-only and no credentials, because they run tests the developer wrote. So does the `test` self-test, which has `profile = "gate"`. The other self-tests, `make secrets-history`, `make deploy` and `make graph-refresh` run on the host. The canary self-test fails if any host-run self-test starts to run the repo's own `src/` or `tests/`.
- **The gate stage runs only the self-tests the change selects,** and `report.md` lists what ran and why (`docs/GATES.md` § "Self-test selection"). A change touching only non-shared group bodies of `tools/prism/agent-run-gate-test.sh` runs only the `agent-run` parts owning those groups and the part owning group 00, each checked against its exact `PLAN` share (ADR-0063). A change the map decides also runs the canary `--only` the host self-tests chosen (and `--parts` when `agent-run` is narrowed to parts), green only on an OK line naming exactly that set. `not_selected` counts as not red only where the recorded decision names it.
- **A `[[self_tests]]` entry the commit adds is run by the gate stage and recorded** (ADR-0033). Both tables are read from git, the one approved at `head_start` and the committed one. Each added entry runs, with the reason `added by the commit`, after the approved ones, each of which runs as approved at the higher of its two baselines. `gates.table` holds `status`, `added`, `raised`, `changed` and `problems`; a removed or renamed entry, a lowered baseline, another `argv`, `profile`, `env`, `requires` or `requires_upfront`, or a committed table that does not parse is a problem, and makes it red. A selected entry whose requirement is missing is recorded `not_run`, which blocks the accept and goes back to no developer: only an added one, or one with `requires_upfront = false`, gets that far (ADR-0058). `report.md`'s "Self-test selection" and `status` list what was added, raised and edited, and each problem. A session with no `gates.table`, which an older supervisor wrote, is not red for it. An added `profile = "host"` entry is code the developer wrote, running on the host before the human signs, as ADR-0026 accepts for the approved ones.
- **`judge`** is the Orchestrator's, after `reported` with every gate green (ADR-0030). It runs `[judge]` in `agents.toml` on the detached supervisor, so `wait` and `status` work, in the planner profile with no checkout at all: its working directory is `git archive` of the planners' HEAD, read-only, with `.judge/` holding `request.md`, `prompt1.md`, the plans as `plans/A.md`, `B.md`... in a random order, and `prompt2.md`, each line naming an agent or a model removed. The letter map stays in the session. Each agent's `transcript_paths` gets a private empty directory, so no planner's transcript is visible. Its answer is counted, never voted: an error counts only with a plan quote, a path and line at the planners' HEAD and the text on that line; a unique finding only if no other plan has its quote; an adopted item only if its quote is in Prompt #2. The rest are `dropped`. A failed run (`malformed`, `timeout`, `failed`, `crashed`, `sandbox_failed`) may run once more; with no scored run the ledger line says why and carries no scores, and the close goes on. With no bubblewrap it runs only with the session's signed waiver, and says `detect-only`.
- **`close-draft`** writes `close/ledger-line.json`, `close/roadmap-change.txt`, `close/adr-accept.txt` (one ADR per `--adr-accept`) and `close/end-block.md`, and prints the block: the one `close` command, the ADRs it accepts and any other ADR the commit proposes, which stays proposed. It needs a judge record. `--roadmap-stamp ITEM` stamps the one line that starts "Session ITEM - " with "Completed by LLM M/D/YYYY - " for a human-approved session or "Completed with autonomous LLM M/D/YYYY - " when the receipt or state says the session was approved with `--auto`, or the guard journal's latest approval record for it is an `--auto` one: the human's `approve` at their terminal after an `--auto` approval is recorded there, so the stamp follows the later approval (plain "Completed" is reserved for human work and never written by the runner), and refuses an item with no line or two, a line already carrying any of the three dated stamps, or one that is not printable ASCII; `--roadmap-change FILE` takes a `prism-roadmap-change 1` file of `replace N <sha256>` and `insert-after N <sha256>` operations, each `+text` lines then `end`, and a `+text` line that reads as a completion stamp must be either the stamped line its `replace` targets, written again with its label and date kept, or a new stamp in that shape with the derived label (ADR-0064), and a `replace` of a stamped line must keep its stamp (ADR-0066); `--no-roadmap` is for a session with no ROADMAP item. It refuses a ledger key holding a secret scanner's keyword, and any gitleaks finding in the line.
- **`close`** is the human's one command at the end, in their own terminal (ADR-0032): accept, sign, bookkeep and push under one lock, each skipped once done, so a rerun goes on where the last one stopped. It refuses with no terminal on stdin. Accept is skipped while the accept on record still binds the close draft, `close/adr-accept.txt`'s ADRs and what push checks. Sign is skipped while its signature verifies; otherwise it runs `/bin/cat` on the accept, then `ssh-keygen -Y sign` at its fixed path with `~/.ssh/prism_approval`, both on the terminal, with the default `PATH` and no `SSH_AUTH_SOCK` or askpass. A stop prints `close stopped at <step>: <reason>. Nothing after it ran.` and then the same command on a line of its own. It never reads, loads or tests a private key, so it cannot tell whether one has a passphrase (INSTALL.md "The push credential").
- **`accept`** is the human's, and `close` runs it. It needs every gate green, a judge record and a close draft. It needs a green review whose `reviewed_commit` is the commit and whose `review/review.json` is the one recorded, and a table approved at `head_start` that cannot be read needs one too (ADR-0036). The one exception is the cycle that moved its table from schema 5 to 6: approved at a schema-5 `head_start`, read from git with schema 5's closed key sets and holding no `[reviewer]` and no review table, recorded `not_declared` by the supervisor before the drop, and committing a schema-6 table with a `[reviewer]`. It reads the table approved at `head_start` from git again and refuses, naming each problem, when the worktree's `[[self_tests]]` removes or weakens an approved entry, and refuses with `[[self_tests]] changed since the gates ran: added X; removed Y` when it names other entries than the gates ran (ADR-0033). It checks offline first that the push URL holds no password, the tracking ref exists, the push is a fast-forward of it, and `core.sshCommand` sets none of the push's own ssh options, so nothing is written to sign when the push could not go through. It writes `approvals/accept.txt`, `prism-accept 2`: the commit, remote, push URL, branch, upstream, report, gate, judge and ROADMAP-change hashes, changed gate paths, `adr_accept`, the ROADMAP change's lines and the exact ledger line. A wrong approval passphrase stops `close` at sign with nothing committed or pushed.
- **`bookkeep`** is the human's, and `close` runs it. It verifies the signature as `push` does, needs HEAD on the accepted commit, a clean tree and an upstream that has not moved, and commits exactly the signed ledger line, ROADMAP change and ADR flips (front matter, body Status line and index row, each matched exactly once) as `Bookkeeping for session <id>`, through the same hook wrapper as the runner's commit. A red hook restores every file and exits 5. On HEAD already that exact commit it does nothing and exits 0, so `close` can run again after a failure.
- **`push`** reads `tools/prism/approvers` at the upstream the accept signed, verifies the signature, checks that nothing changed, refuses a range that edits `approvers`, runs `make secrets-history`, and pushes with `--force-with-lease` on that upstream and no other force. It does not fetch: the lease makes the remote refuse unless its branch is still exactly the signed upstream, and a lease refusal voids the signature. HEAD must be the commit plus the one bookkeeping commit, whose tree is rebuilt from the signed content and must match exactly. The push runs in the caller's own session with `SSH_AUTH_SOCK` removed, every askpass off and ssh given `-o IdentityAgent=none -o BatchMode=no -o AddKeysToAgent=no`, so the push key may ask for its passphrase on the human's terminal and cannot ask without one. It exits 5 if the push itself fails, and the signature stands. A push that already landed is up to date, so it is recorded with no second update.
- **`ci`** is the Orchestrator's, after `pushed`, or after the human closes and pushes a `reported` or `accepted` session by hand, when it takes from git the one `Bookkeeping for session <id>` commit on the accepted commit at the upstream's remote-tracking ref, with no fetch (ADR-0031). A commit past the session's own that carries that subject claims a close, so it must pass push's shape check and the ledger check, or ci refuses. With no such commit, a session whose commit is an ancestor of that ref was pushed by hand without a close (ADR-0040): ci asks for the session's commit, then each commit past it on `git rev-list --reverse --ancestry-path`, at most 50, and reads the first that has a `verify.yml` run, or the tip as pending. It prints `(pushed by hand, contains <commit>)`, records `"mode": "hand_push"` in `state.json`'s `ci`, and never sets `pushed`, writes `push` or says closed. It asks GitHub's API for the runs of `.github/workflows/verify.yml` on exactly the pushed SHA, with the read-only token in `~/.config/prism/<repo>-ci-read` (INSTALL.md "The read-only CI token"), only in a request header. A missing run is pending, never green. The push URL names the repository: a `github.com` form, or exactly the push alias `make init` writes, `git@prism-push-<repo>:<owner>/<repo>.git`, with both `<repo>` this checkout's name. The alias passes only when the fetch URL names the same owner and repository, compared without case as GitHub does, in one of the three forms init writes: `https://github.com/<owner>/<repo>.git`, `git@prism-fetch-<repo>:<owner>/<repo>.git`, or the push alias itself. Any other push URL, or none, is no CI to read, exit 6, `no CI to read: a local path` (or `another host`, or `no push URL`), which names the kind and never the URL, before the token is read or any request made. An alias the fetch URL does not bear out is exit 7. Nothing resolves the alias: no ssh runs, no ssh config is read, and the API host stays `api.github.com`. Its exits, which ORCHESTRATOR.md step 18 reads one by one (ADR-0040): 0 green, 4 pending, 5 red, 3 no read-only CI token or a token file it cannot use, 6 no CI to read, 7 not tied to a pushed commit, 8 the CI API cannot be read or answered unreadably (a `PRISM_CI_API` that is not loopback included), 9 the session cannot be opened.

| Exit | `draft-prompt2` | `implement` | `judge` | `close-draft` | `accept` | `bookkeep` | `push` | `ci` | `waive` |
|---|---|---|---|---|---|---|---|---|---|
| 0 | Drafted | Supervisor started | Supervisor started | Drafted | Written | Committed, or HEAD already is | Pushed | Green | Written |
| 1 | Tool fault | Tool fault | Tool fault | Tool fault | Tool fault | Tool fault | Tool fault | Tool fault | Tool fault |
| 2 | Bad flag | Bad flag | Bad flag | Bad flag | Bad flag | Bad flag | Bad flag | Bad flag | Bad flag |
| 3 | Refused | Refused, nothing ran | Refused | Refused | Refused | Refused, nothing committed | Refused, nothing pushed | No read-only CI token, or a token file it cannot use | Refused |
| 4 | | | | | | | | Pending, or no run for that SHA | |
| 5 | | | | | | A red hook, files restored | The push itself failed | Red | |
| 6 | | | | | | | | No CI to read: the push URL is a local path, another host or missing | |
| 7 | | | | | | | | Not tied to a pushed commit, the push alias does not match the fetch URL, or a GitHub push URL in a form ci does not read | |
| 8 | | | | | | | | The CI API cannot be read, or its answer is unreadable | |
| 9 | | | | | | | | The session cannot be opened | |

`close` exits 0 once pushed, or when the session was pushed already, 1 on a tool fault, 2 on a bad flag, 3 with no terminal or when it stopped at a step, and 5 when the bookkeeping hook was red or the push itself failed. `sign` exits 0 once the waiver is signed and verifies, 2 on a bad flag, and 3 when refused or not signed.

After `judge`, `wait` exits 0 once the session is reported again, whatever the judge's outcome.

After `implement`, `wait` exits 0 once reported with every gate green, 4 while running, and 5 if stopped or a gate is red.

**The ETA** (ADR-0039) is the last lines `status` prints, and `wait` prints the same in the output it prints when it returns, never while it polls. It reads and never writes, and no failure in it changes an exit code. A running session gets three lines: what runs now, for how long, and how many rework rounds are still allowed; then two figures. By history, each step takes the longest matching duration seen, with the sample count; by timeout budget, each step takes its cap. Each gives this pass and, while a round is allowed, the end with every one of them run in full: each developer attempt left of the three, its commit, every gate, the selected self-tests and both review runs. A planner matches by agent, model and effort, else by role; every other step by its role or name. The samples are the latest 20 sessions' `state.json` under `.prism/sessions/`, this one included, read without following a link, then the ledger's latest 20 lines for a step those sessions have none of; a timed-out, crashed, stopped or running step, and a duration that is not a finite number in range, is no sample. Durations are rounded up to the minute and clock times are UTC:

```text
agent-run: eta: attempt 2 of 3: self-test stub, running 10m; 1 more rework round allowed
agent-run: eta by history: this pass 23m, at 2026-11-21T00:50Z; with 1 more rework round 1h28m, at 2026-11-21T01:54Z (longest seen per step, 28 samples)
agent-run: eta by timeout budget: this pass 4h20m, at 2026-11-21T04:46Z; with 1 more rework round 12h50m, at 2026-11-21T13:16Z
```

A step that has run past a figure prints `exceeded`, never a past or zero time, and a step with no sample or no known cap makes that figure `unavailable`, naming it. A human checkpoint, a login wait, a stopped session and one whose supervisor is gone print one line, `agent-run: eta: none, ...`, saying what is awaited or why. A state an older supervisor wrote has no recorded start, and its ETA is unavailable. While a step runs, the supervisor records its start: a gate's or self-test's record is `{"status": "running", "started_at": ...}` until its own record replaces it, the review record holds `started_at` for a round, and the implementation holds `attempt_started_at` for a developer attempt.

**The developer's status:** `ok`, `violated`, `red_gate`, `review_blocked`, `review_failed`, `no_changes`, `preflight_red`, `commit_failed`, `stopped`, `sandbox_failed`, `timed_out`, `auth_failed`, `crashed`, `model_refused`. A refused attempt is replaced inside the same attempt, which it never spends, and `model_refused` means no replacement was left (ADR-0045). After `red_gate` the last attempt stays applied and staged, nothing is restored automatically, and `report.md` says how to undo it. While it is `awaiting_login`, an attempt was refused at login before it changed anything: log the agent in on the host, for example by running it once in a terminal, and the same attempt goes on. After an hour with no login it stops as `auth_failed` (ADR-0038).

**A host with no bubblewrap** can run only with a waiver the human signs: `waive` writes it, one per session, and `sign SESSION detect-only` shows and signs it, and it lists two statements separately, that the developer's writes are detected rather than prevented, and that its tests and the hook run unsandboxed. Planners then run one at a time, the waiver's hash is bound into the Prompt #2 receipt and the accept, and `report.md` says so. A bubblewrap that is present but cannot start gets no waiver, and one with no overlay can plan but not implement.

**Before a real run,** nothing else may write to the checkout: the kernel leaves changes under a live overlay undefined, and a difference stops the session, bar the derived data and remote-tracking ref updates above at the overlay level. `start` and `implement` warn about other agents there by pid and table name, and never print a command line.

**The guard (ADR-0056).** Hard backstops at the runner, which bound any Orchestrator that uses it, whatever its instructions. `tools/prism/guard.py` holds the limits and a host-wide, hash-chained journal at `~/.local/state/prism-guard/journal.jsonl`, the passwd entry's home and never `$HOME`, so deleting `.prism/` resets no counter. Every copy of PRISM on the host that has merged it shares that journal.

- **Caps:** a session's agent count and wall time, the hours counted from its latest supervisor's launch; an autonomous run's items, commits ahead of upstream and wall time; and a rolling day's agents, host-wide. Money limits and `[assume_usd]` were removed in `guard.toml` schema 2 (schema 1 files are still read with their money keys ignored; ADR-0064).
- **One spawn path:** every planner, developer, reviewer and judge starts through `guarded_popen`, which takes the guard's admission. A refusal starts nothing; a planner refusal stops the session, a developer or reviewer refusal stops the implementation, a judge refusal spends no judge run, and a mid-run wall limit or halt stops the agent's group, which never lands. `state.json`'s `stop_reason` starts with `guard_<scope>_<limit>`, and the events are `guard_admitted`, `guard_refused`, `guard_tripped` and `guard_seam`. The semgrep rule `prism-unguarded-agent-spawn` fails a bare `subprocess.Popen` anywhere else in `agent-run.py` but `capture`, `run_logged` and `launch_supervisor`.
- **Limits:** the least of guard.py's `CEILINGS`, `tools/prism/guard.toml` at the upstream ref, checked once per runner command with `git ls-remote` (prompts off, 20 s), and the worktree's copy. A worktree edit only tightens; a raise takes effect once pushed; offline, the last verified copy stands.
- **Autonomous sessions only:** `approve --auto` and `close --auto` need an upstream `git ls-remote` just verified, and refuse offline or on a forged or missing tracking ref. `approve --auto` refuses guard drift (a worktree guard.py or guard.toml that differs from the copy at the verified tip), a Prompt #2 past the landing limits or naming a protected path (guard.py, guard.toml, `tools/prism/approvers`, `.githooks/`, `.github/`), a session whose agents counted against another journal, and a full run. Landing checks the diff again, and `close --auto` refuses drift and a range that edits a guard file. `close --auto` and `park` need the receipt, `state.json` and the guard journal each to say `--auto`. A human-approved session is bounded by the list the human approved, also when an `--auto` approval came first (ADR-0066); the human's `close` names the guard files its range edits and goes on, and `push` adds no refusal.
- **Verbs:** `agent-run halt [--host]` latches the journal, then stops each live agent's process group this checkout's runner started (every copy's with `--host`), checked by boot and start time so a recycled pid is left alone; it never signals a supervisor, which reads the latch at its next poll and stops its session itself. The Orchestrator may run it. `agent-run resume` is the human's: it signs a request naming the latch, by close's sign step, and verifies it against the approvers at a tracking ref `git ls-remote` just showed is the remote's tip; offline, it waits. `touch ~/.local/state/prism-guard/halt` halts from any shell. `agent-run guard status` prints the caps, their sources, the latch, the day's use, drift and the host's posture.
- **Tampering:** a journal that is missing or broken while a guard-aware session exists, or a guard-aware session it never registered, latches `tampered` until a signed `resume`, which re-baselines every copy the old journal named. The first guard-aware run in a checkout records the sessions already there as its baseline, and reconciliation is per checkout.
- **The seam:** `PRISM_GUARD_DIR` moves the journal for the self-tests, and only for a checkout under `/tmp/`; set for any other checkout it is a guard fault, and no agent starts. A session that used it says so in `state.json`'s `guard` block, a `guard_seam` event and `report.md`'s Guard section, and only the human approves or closes it from a command on another journal.

**Stated plainly, what it does not stop:**

- The network is open, so a planner can send anything it can read and reach every service on loopback and the LAN.
- A planner can read its own vendor credential and transcripts, and can write to what the table calls `volatile`, such as Codex's `memories_1.sqlite`.
- Below the overlay level, planners of one agent share that agent's state roots, so a planner can read a sibling's live transcript, their plans are not guaranteed independent, and another session's write there can be pinned on a planner alive then or exclude it.
- A state-root change is seen when one of that agent's planners starts or ends, not when it is made.
- Copy-back never overwrites: a resumed developer's appends to a transcript already copied back stay in its layer, and what a run wrote to an existing volatile file, such as Codex's SQLite, is dropped.
- A real-tree change made and reverted between two comparisons is not seen.
- A server started after the probe is not seen.
- The overlay's upper layer has no size cap, and on tmpfs it uses memory.
- In the gate profile the network stays open, because `audit` needs it. Only the repo is readable there, but loopback services and abstract sockets are visible.
- A receipt that lists a gate path runs tools the developer wrote on the host, at the self-tests and `make deploy`. The approval screen lists gate paths first, and the signed accept names each one changed.
- After review, a human's own `make verify` runs the same tests unsandboxed.
- The independent review's category is a model's judgement: grounding bounds what it can invent, not what it misclassifies, and a reviewer that misses a bug passes it. It replaces no gate. A reviewer of the developer's vendor shares that vendor's state roots, which are not scanned for its run, as for the judge's.
- The warning about other agents sees only this user's processes, at that moment, by working directory and by the names in `agents.toml`. A process whose main thread has exited, an agent that writes here from elsewhere, and an agent the table does not name are not seen. A helper the Orchestrator detached from itself is named.
- The guard is tamper-evident, not tamper-proof: a process that skips or rewrites the runner, edits guard.py, forges the journal's chain or calls an agent CLI directly is detected at the next `--auto` verb or the human's close, not prevented. Deleting the journal and every guard-aware session together looks like a fresh host. Money limits are not enforced by the runner; account usage remaining is the human's to watch (ADR-0064).
- The Orchestrator has no sandbox, so it can read the read-only fetch key and copy it off this host. That gives read access to this one repository until the human deletes the key. `fetch` cannot tell whether a key can write: `INSTALL.md`'s dry run is what proves it.

## Module README discipline

Each `src/<module>/README.md` is intentionally minimal; its required title and the conventions it sits within are in [`src/MODULES-README.md`](../src/MODULES-README.md). The following H2 sections MUST NOT be added to any module README — the `readme-sections` stage of `make verify` fails the commit if they appear:

- `## Allowed Module Interface` — module public APIs are code-graph-discoverable; query the graph instead of curating a table.
- `## Allowed Dependencies` — module-boundary rules live in `tools/prism/importlinter.ini` and are enforced at commit time by the `imports` stage.
- `## Known Callers` — query the code-graph tool for the live answer.
- `## Subscribed Events` — graph-discoverable; the event contract lives in an ADR.

Load-bearing semantic invariants the tooling cannot derive (write-only, append-only, never-throws, no-PII, idempotency, ordering) belong in the module README's **Hard Rules** section, not in a re-added contract table.

## Starter prompt template

Paste this at the start of any feature session, filling in `<one-sentence description>`. The Context discipline rules in `AGENTS.md` are auto-loaded from that file; the template's job is to frame the specific task within them.

```text
Task: <one-sentence description of the feature to add>

Constraints:
* Navigate via the code graph (AGENTS.md "How to navigate the codebase") + the ADR
  governs: front-matter; ripgrep where the graph has no answer.
* Consult docs/adr/*.md whose governs: includes the module(s) you are editing;
  respect ADRs with status: accepted.
* Stay inside the module's import-linter boundaries (enforced at commit).
* Don't bypass the pre-commit gate (make verify). If a gate fails, fix the cause,
  not the gate.
* Keep changes scoped: one module per commit when possible.
* Don't create new ADRs without explicit approval — see "When to stop and ask".

Propose your plan first. Wait for my approval before editing.
```

## Agent capabilities

Use a read-only locate sub-agent for reconnaissance. Claude Code's measured
name is `Explore`; it does not load AGENTS.md, so provide the narrow task and
read-only restriction. Codex calls its read-heavy exploration agent
`explorer`. OpenCode's corresponding agent is `explore`. A session without
such a tool uses the code-graph wrapper and only the named source files.

## A self-hosted model

An agent that accepts an OpenAI-compatible endpoint can use a model server you run yourself, so no vendor hosts the model. It needs three values: a base URL ending in `/v1`, the model's name as the server knows it, and an API key if the server requires one. The model must support tool calls, because a dev session runs tools. No gate depends on which model an agent uses.

The example below was measured on the dev host on 2026-11-05, with OpenCode 1.19.5 and llama.cpp's `llama-server` (build 11963), in one session (ADR-0022). No other agent has been run this way, so check its own docs for where the three values go.

**OpenCode is off in this repo's table.** On 2026-12-19 the human turned off its only provider, the local `llama-server`, and `[agents.opencode]` has `enabled = false` since (ADR-0060). The entry stays whole, so a host that serves a model turns it back on by setting `enabled = true` and removing `disabled_reason`, an approval-gated table change. Until then `draft` refuses it and `recommend` lists it as disabled.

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

OpenCode context statistics: A reader, measured on one session (ADR-0022).

## Antigravity CLI (Gemini)

Antigravity CLI, `agy`, runs Gemini on your own Google subscription, as a planner or as the developer (ADR-0060). Its table entry, `[agents.antigravity]`, landed off and is now on, as the step at the end says. Measured on agy 1.6.1.

**Install it** by the steps at <https://antigravity.google/docs/install/>. The binary must end up at `~/.local/bin/agy`, the one path the entry's `install_paths` binds. Bound read-only, it cannot update itself inside a run. Turn its self-update off in your own shell too, so the version you measured is the one that runs:

```sh
export AGY_CLI_DISABLE_AUTO_UPDATE=true
agy --version
```

The runner sets the same variable for every agent it starts or checks, under bubblewrap or not, from `[sandbox] env_set`.

**Sign in** with the Google account that holds the subscription, then check it:

```sh
agy login --no-browser
agy login --status
```

`--no-browser` signs in without opening a browser on this host. `--status` exits 0 and names the account when you are signed in, and exits 1 saying "not signed in" when you are not. `make agents-check` runs the same check, sandboxed with the network it needs to verify the sign-in with Google. It reads `login ok`, `no` (exit 1 saying "not signed in"), or `unknown` for anything else, an offline answer included. It never prints, logs or keeps the account. `start` refuses a planner, and `implement` the developer, whose login is not `ok`. A sign-in kept where that sandboxed check cannot reach it, such as a desktop keyring, reads as not `ok`, so it is refused, never run.

**Credits stay off.** AI credits are Google's pay-per-use top-up beyond the plan. The runner adds `--settings '{"useG1Credits":false}'` to every agy run, fresh or resumed, and the table may hold no `--settings` of its own. `--settings` is "Settings for this session only, never saved: a JSON object of settings.json keys, inline or as a file path". `start` and `implement` also refuse while `~/.gemini/antigravity-cli/settings.json` sets `useG1Credits` to anything but `false`, or cannot be parsed. Leave the key out, or set it to `false`. Never sign agy in with an API key or Application Default Credentials: Google bills those outside the subscription, and `agents.toml` refuses `GEMINI_API_KEY`, `GOOGLE_API_KEY`, `AGY_ADC_AUTH`, `GOOGLE_APPLICATION_CREDENTIALS` and `GOOGLE_CLOUD_QUOTA_PROJECT` in `[sandbox]`.

**Check the quota** before and after a cycle:

```sh
agy usage --json
```

A run spends the plan's quota. Credits used should not move. A run that finds the quota spent fails, and nothing reruns it on a paid agent: agy has no replacement list.

**Turning it on** was a later commit that changed only `[agents.antigravity]`. The runner that checks a commit reads the table with its own reader, so this entry could not name the new parser in the commit that added it. That commit set:

- `enabled = true`, with `disabled_reason` removed
- `output_parser = "agy-stream-json"`
- `tested_version` to what `agy --version` printed, `1.6.1`
- `models` to the human's choice: `gemini-4-neon-xhigh`, `gemini-4-neon-high` and `gemini-4-carbon-high`. Each is agy's full slug with its effort in it, so `efforts` stays empty and the runner sends no `--effort`.

`make agents-check` then showed `antigravity: installed 1.6.1 (tested), flags ok, login ok, profile ok`. A runner-driven planner run proved the planner role: `gemini-4-neon-xhigh` requested and reported, enforcement overlay, exit 0, no violation, and only the plan's Gemini quota spent. A developer run with its resume proves the developer role (ADR-0040 section 7), and none has run yet. Then:

- A planner is `--planner antigravity[,model=M]`.
- To make it the developer, the human sets `[developer]` to `agent = "antigravity"`.
- Its review mode is `none`, so it is never the reviewer.
