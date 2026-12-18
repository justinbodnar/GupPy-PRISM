---
id: "0027"
title: "Orchestrator loop and self-test selection"
status: accepted
date: 2026-11-06
deciders: [Justin Bodnar]
governs: [all]
notes: "Implements ROADMAP L46 on the ADR-0024 to ADR-0026 runner. It records where this departs from ADR-0023 and ADR-0026, which stay as written, and from ADR-0016, which has a dated Corrections section."
---

# ADR-0027: Orchestrator loop and self-test selection

- **Status:** Accepted
- **Date:** 2026-11-06
- **Deciders:** Justin Bodnar

## Context

`docs/ROADMAP.md` Session 1.39 (line 46) makes `ORCHESTRATOR.md` an interactive loop on one host, adds `agent-run.py recommend`, retires the laptop, Google Drive, PowerShell, SSH, upload and manual-push steps, and adds self-test selection. L46 is the human's explicit approval of this custom build (`PRISM.md` standing instruction 3). Its counterpart for selection is ForgeKit's `.githooks/pre-commit` L63-65.

L46 names only ADR-0016's Corrections. The human asked for this ADR as well, because the decisions below belong to no existing ADR, and ADR-0023 and ADR-0026 are frozen.

**How this was measured.** On 2026-11-06 on the dev host. All scratch lived in a session scratchpad, in clones of the checkout. No agent was started and no model was called. The network was used only by the audit stage and `audit-gate-test.sh`.

### Measurements

| # | Measured | Result | What it changes |
|---|---|---|---|
| M46 | Each self-test's time, serially | 16 self-tests 1,819 s. The canary 850 s. `make verify` 25.5 s, `make security` 2.4 s, `make secrets-history` 1.0 s, `make deploy` 0.1 s, `make graph-refresh` 2.7 s. **Total 2,701 s, 45.0 min** | The "before" |
| M47 | Which tracked files each self-test opens: inotify on a clone, one self-test at a time, so no pid is needed (ADR-0025 M26) | **All 16 open `.gitignore`,** because git does. A separate static survey agrees on the pinned paths of `secrets`, `deploy`, `graph`, `doctor`, `context-stats` and `agent-run` | `covers`; a sixth run-all path |
| M48 | What fakes a read | **Hash snapshots:** 15 self-tests hash every tracked file, so in a clone those lines use `stat`, which trips exactly one case, `guard-i`, in 14 of them. **Racy index:** a fresh clone's first `git status` re-reads files, so `structure` showed 51 of 51 until the index was refreshed, then 46. The 5 it skips are exactly what ADR-0016 section 4 exempts, which independently shows the watcher works. **A dead run:** a first neutered pass used `cp -al` across filesystems, so self-tests died in 0.0 s with empty read sets. An empty read set must never count without a verdict | The read guard's design |
| M49 | The same watcher, with each "the gate passes over the worktree" case pointed at a nonexistent path | `cs`, `imports`, `types`, `test`, `security`, `e2e` and `audit` then read **only `.gitignore`**. `structure` falls from 46 files to 8. `secrets` keeps its 5 pins | Pins apart from stage repeats |
| M50 | Reading each such case | **Literal repeats of a stage `make verify` has just run:** `structure` 127, `readme-sections` 37, `cs` 13, `imports` 12, `types` 14, `test` 16, `secrets` 17a and 17b, `security` 11d and 11f, `e2e` 20a and 20b, `audit` 32a. **Not repeats: `cs` 12 and `types` 12f compare git's file list with the tool's,** so a new Python file in a path the tool skips goes green at the stage and red there | `*.py` in `covers` |
| M51 | **The safety proof.** A clone with a real, `make verify`-green change to 32 files no `covers` pin selects, other than `*.py`, then all 16 self-tests unpatched. Then a green edit to a covered path | `make verify` green, and **all 16 pass at exactly their baselines.** Dropping `deploy: OK` from step `n`: `make verify` green, `deploy` red at exactly 00e. Renaming `make agents-check` in `docs/SETUP.md`: `make verify` green, `agent-run` red at exactly 00o | The rule in section 4 |
| M52 | A whole stub cycle, from a timestamped `agent-run` | 3.3 s. A `draft` case 0.17 s. An `approve` or refusal case 0.39 s | The new self-test's cost |
| M53 | `make agents-check` | 2.9 s. Login ok for Claude Code and Codex, **unknown for OpenCode**, as ADR-0023 M2 says it always is. So "installed, logged-in" is two agents today | The spread |
| M54 | Where a spread's models and efforts could come from | `agents.toml` had neither. OpenCode's model id names the host, which rule 9 blocks in a tracked file | New table keys |
| M55 | **The gate stage for real, after selection,** on a clone: commit a change, ask `self-tests`, run exactly that plus the five other steps | An unpinned doc: none, **32.1 s**. A `src/` file and its test: `cs` and `types`, **65.9 s**. `AGENTS.md`: 7 self-tests, **1,213.7 s, 20.2 min**. Each green at its baseline. A `tools/prism/` change runs all 18: **47.1 min** | The "after" |
| M56 | The new and changed self-tests | `orchestrator`: 266 cases, 69 s. `structure`: 258 cases, 71-84 s. `canary`: 80 cases, about 910 s, up about 60 s from one more self-test and the clones | Their cost |

## Decision

### 1. The loop

`ORCHESTRATOR.md` keeps its role, Prompt #1's texts a-h byte for byte, and its step numbers and labels, because `docs/PROBLEMS-TO-TACKLE.md` and several tools cite them. Steps that L46 retires reuse their number for what replaced them. The Orchestrator runs `recommend`, `draft`, `start`, `wait`, `status`, `draft-prompt2` and `implement`, and `push` only when told to. **Only the human runs `approve`, `accept` and `waive`, signs, and holds the passphrase, in their own terminal.**

An agent could run `accept` before this, since it writes only an unsigned file. It is now human-only, in `ORCHESTRATOR.md` and `docs/AGENT-REFERENCE.md`, with no terminal check added: the signature is the authority (ADR-0026 section 9). What stops an agent is already there, and the new self-test walks it.

### 2. `request.md`, and what a receipt binds

`request.md` holds the human's request and their answers, in their words. Where a ROADMAP item applies, ROADMAP stays the scope, as ADR-0023 section 6 says. A planner cannot read `.prism/`, so `draft` appends the request to `prompt1.md`, numbered and fenced, by construction, as Prompt #2 carries the plan. Texts d and e name `request.md` in such a session. `--roadmap-item` must match exactly one `Session <item> -` line, so a typo cannot reach the stamp of Session 1.40.

**The Prompt #1 receipt binds `request.md`'s sha256, `task_type`, topics and `roadmap_item`,** in a `classification` line, at the human's request. `request.md` sits under `.prism/`, which the tree hash leaves out, and the others are in `state.json`, which is not evidence (ADR-0023 section 3). `start` reads the file itself, and refuses a changed, deleted or planted `request.md` as `changed request`, and any other difference from the receipt as `changed classification`, even where `state.json` was edited to agree. `approve` refuses a changed `request.md` too, because a receipt written then could never start.

### 3. `recommend`

**Only 1.40's blind judge scores rank.** `planners[].judge = {adopted, unique_findings, errors}`, and the score is adopted + unique_findings - errors, in one function 1.40 may change. `ledger/<repo>.md` is shown with its denominators and never ranked: it has no task type or topic, and a reviewer who knew the model wrote its tags. One bad line in `ledger/<repo>.jsonl` refuses the whole answer, naming the line.

**`task_type` is closed,** as ADR-0023 section 5 lists it, and `draft` now enforces it. **Topic tags are closed per project,** in `[recommend] topics`, because open tags fragment samples. The Orchestrator proposes both and the human corrects them.

**"No history"** is no judged plan in the group. **"Too thin"** is fewer than `min_ranked_cells` (2) cells at `min_cell_plans` (5) plans. At n=5 one outlier moves a mean 20%, and at n=3 33%: a judgement, not statistics, so both are table keys. For each topic the group is `task_type + topic`, then that topic across task types, stated when widened, then `task_type` alone.

**The spread** uses only agents enabled, installed, with flags and profile ok, and login `ok`. It covers each agent, then each model, then each effort, least-judged first, ties in table order. Nothing ranked: as many planners as run without queueing, per endpoint. Something ranked: its leaders plus one spread planner, at least 2. So **OpenCode, whose login is always unknown, never enters a spread by itself,** and `recommend` prints why and how to add it. The human accepted this.

### 4. Self-test selection

**A self-test runs when a change can turn it red while `make verify` stays green.** That is what a self-test adds at this stage: it proves a gate's machinery, and the machinery lives under the run-all paths. Outside them, what can still bite is a pin: a case that reads a real file and asserts something `make verify` does not. A case that re-runs a stage `make verify` has just run over the same tree cannot go red alone, so the paths only it reads do not select (M49-M51).

`covers` is required, and selects. `stage_reads` is optional, documents the other measured reads, and never selects. Each entry is an exact path, `dir/`, `*.ext` or `*`, and one under a run-all path is refused as dead config. `.gitignore` joins L46's five run-all paths (M47). They are a constant in the runner, not a table key.

The changed paths are the union of the commit range with `--no-renames`, uncommitted tracked edits and untracked files. **It fails closed:** a git failure, a revision that does not resolve, a start that is no ancestor, or an empty list runs them all, saying why. Prompt #2 takes the same function over the artifact list, so the human approves it, and the gate stage's set can only be a subset, because apply refuses a path outside the list.

`gates_red` counted an empty record or any non-green status as red, so a change selecting nothing could never have been accepted. Each entry now records `not_selected`, which counts as not red only where `gates.selection` names it, and `gates_digest` covers that, so the signed accept binds what ran.

| Self-test | `covers` | `stage_reads` |
|---|---|---|
| `structure` | `AGENTS.md` and 7 docs its `real_copy` reads | `*` (127) |
| `readme-sections` | `docs/adr/template.md` | `docs/adr/`, `src/` (37) |
| `cs` | `*.py`, `*.pyi`, `*.ipynb` (12) | |
| `imports` | | `src/` (12) |
| `types` | `*.py`, `*.pyi` (12f) | |
| `test` | | `src/`, `tests/` (16) |
| `secrets` | `.github/workflows/verify.yml`, `AGENTS.md`, `docs/adr/0009-*`, `docs/adr/README.md`, `src/MODULES-README.md` | |
| `audit`, `hook` | | |
| `security` | | `*` (11d, 11f) |
| `deploy` | `AGENTS.md`, `ORCHESTRATOR.md` | |
| `graph` | `.github/workflows/verify.yml`, `AGENTS.md`, `ORCHESTRATOR.md`, `PRISM.md` | |
| `doctor` | `.github/workflows/verify.yml`, `AGENTS.md`, `PRISM.md`, `docs/DOWNSTREAM.md`, `docs/SETUP.md`, `docs/adr/README.md` | |
| `context-stats` | `.github/workflows/verify.yml`, `AGENTS.md`, `PRISM.md`, `docs/SETUP.md`, `docs/adr/README.md` | |
| `agent-run` | `.github/workflows/verify.yml`, `AGENTS.md`, `docs/AGENT-REFERENCE.md`, `docs/SETUP.md`, `docs/adr/README.md` | |
| `e2e` | | `src/` (20a, 20b) |
| `orchestrator` | `ORCHESTRATOR.md`, `ledger/` | |
| `canary` | | |

`canary` has empty `covers`, because what it proves can only change when a self-test or a tool does, and those are run-all paths.

### 5. The canary's read guard

Selection adds a hazard the runner did not have: **a stale `covers` is silent.** A self-test that starts pinning a new doc would not run when that doc changes, and an innocent later session would take the red. ForgeKit's answer is CI on every push, which this repo does not have. So the measurement became permanent: each host-run self-test runs in its own clone with an inotify watcher, and two cases per self-test fail if it opens a tracked path outside its lists and the run-all paths, or never opens a `covers` entry. A read set counts only with a verdict.

### 6. Mapping against ForgeKit

| ForgeKit item (469dbd6) | GupPy location | Ported / Adapted / Not ported | Reason |
|---|---|---|---|
| L63 `git diff --cached --name-only -- <paths>` | `selection_for_range`: the range, plus uncommitted and untracked | Adapted | The stage runs after the commit, so nothing is staged |
| L63 inputs, inline in the hook | `covers` in `agents.toml` | Adapted | 18 self-tests, not one, and the canary reads the same table |
| L63 inputs `check-structure.sh`, `project.toml`, the self-test | Under the run-all path `tools/prism/` | Adapted | L46 |
| L64 the `echo` | `report.md` "Self-test selection" | Adapted | Stricter: why, and what did not run |
| L65 `bash <self-test>`, then `EXIT=1` | `run_self_test`: exit 0, the OK line, count at or above baseline | Adapted | Stricter (ADR-0026 section 8) |
| The hook as the place it runs | The gate stage; the hook stays `make verify` | Not ported | One self-test takes 13 s there. Here the set takes 45 min, and the hook must stay about 25 s |
| L59-62 "CI runs it on every push" | None | Not ported | The canary's read guard covers that risk |
| L63 failing open: a `git diff` error gives empty output, so it skips | Fails closed | Not ported | Stricter |

### 7. Interfaces left for Session 1.40

| Interface | Left as |
|---|---|
| `ledger/<repo>.jsonl` | `recommend` reads `v`, `task_type`, `topics` and `planners[].{agent,requested,reported,judge}`, and ignores other keys |
| `judge` | `{adopted, unique_findings, errors}`, read by `judge_of` and scored by `judge_score` |
| `draft_ledger_line` | Gains `topics` and `gates.selection`. A not-selected self-test's count is `null` |
| `state.json` | `topics`, with the schema still 2, since an absent key reads as none |
| `ORCHESTRATOR.md` | Steps 10.2, 17 and 18 hold the by-hand ledger line, for 1.40 to replace |
| `ledger/README.md` | Describes an upload filename until 1.40 rewrites it. The human accepted this, and Step 10.2 carries the interim rule |

### 8. Deviations

| # | They say | This ADR | Why |
|---|---|---|---|
| D34 | ADR-0023 section 5: a cold start recommends two agents | A spread as wide as runs without queueing | L46 |
| D35 | ADR-0026 section 8: every self-test runs after the commit | Only those a change selects | L46 |
| D36 | ADR-0026 section 9, `AGENT-REFERENCE`: an agent may run `accept` and `waive` | Human-only | The human's instruction |
| D37 | ADR-0023 section 1: the table's keys | `models`, `efforts`, `[recommend]`, `covers`, `stage_reads`; table schema 4 | Sections 3, 4 |
| D38 | ADR-0023 section 4: `request.md` is only in the session folder | Also carried in Prompt #1 | A planner cannot read `.prism/` |
| D39 | ADR-0025 section 2: a Prompt #1 receipt's fields | Adds `classification` | Section 2 |
| D40 | L46: five run-all paths | Adds `.gitignore` | M47 |
| D41 | ADR-0023 section 7: a self-test baseline may fall in 1.39 | Every removed case is replaced, so none falls | The human's instruction |

### 9. Self-test

`tools/prism/orchestrator-gate-test.sh` is new, with stub agents, throwaway keys and a bare remote. Its groups: the real `ORCHESTRATOR.md`; `recommend`; the whole loop from a ROADMAP item; the whole loop from `request.md` with no ROADMAP; a thin spread into a real run; each refusal with a sabotage, including the receipt binding; selection; the real table. `structure-gate-test.sh` rewrites each case that pinned the old keys, and `canary-gate-test.sh` gains the read guard.

## Consequences

- **The whole loop runs from one agent on one host,** with no laptop, shared drive, upload or manual push.
- **The gate stage falls from 45.0 min** to 0.5 min for an unpinned doc, 1.1 min for a `src/` change and 20.2 min for `AGENTS.md`, each measured (M55), and about 18 min for an ADR and its index row, from those parts. **A `tools/prism/` change gets about 2 min slower, 47.1 min measured,** by the new self-test and the canary's guard, because L46 runs all of them.
- **A few cheap doc pins select all 12 minutes of `agent-run`.** Moving them to a fast self-test would cut the last two to about 6-8 min, but it lowers that self-test's count.
- **Residuals:** `structure` and `security` declare `stage_reads = ["*"]`, so the guard cannot see a new pin in those two. inotify does not see a read through an overlay's lower layer, which no self-test does over the real tree. A `stage_reads` argument rests on `make verify` having run in the same stage, in the gate profile, while the repeat runs on the host.
- **Reconsider if:** a self-test goes red on a path the table says it does not cover, or the judge's rubric in 1.40 needs other fields.

## Alternatives considered

- **Every measured read selects.** Simpler, with no `stage_reads`. But `security` reads every tracked file, so nothing would ever select none, against L46's "an uncovered change selects none", and an unpinned doc would cost 4.8 min and a `src/` change 9.2 min. The human chose the rule in section 4.
- **Open topic tags.** No table edit needed, but `sandbox`, `sandboxing` and `bwrap` would each stay thin for good.
- **A terminal check on `accept`.** The signature is the authority, and ADR-0026 section 9 rejected the same check on `push`.
- **Ranking on `ledger/<repo>.md`.** Its tags are not blind, and it has no task type.
- **Counting a login of `unknown`.** ADR-0023 says it never counts, and the human kept that.
- **Run-all paths as a table key.** A table edit is itself a run-all change, but a constant keeps the list out of a file downstream projects edit for other reasons.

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

- `docs/ROADMAP.md` lines 46 and 47 (Sessions 1.39 and 1.40).
- [ADR-0016](0016-project-identity-and-name-agreement.md), with its Corrections; [ADR-0023](0023-orchestrator-cli-design.md), the design; [ADR-0024](0024-agent-runner.md), the runner; [ADR-0025](0025-planning-phase.md), the planning phase; [ADR-0026](0026-implementation-phase.md), the implementation phase. All but ADR-0016's Corrections stay as written.
- **ForgeKit-PRISM commit 469dbd6:** `.githooks/pre-commit` L59-L65, `.github/workflows/checks.yml` L34.
- **This change's files:** `ORCHESTRATOR.md`, `tools/prism/agent-run.py`, `tools/prism/agents.toml`, `tools/prism/project.toml`, `tools/prism/check-structure.sh`, `tools/prism/orchestrator-gate-test.sh`, `tools/prism/structure-gate-test.sh`, `tools/prism/graph-gate-test.sh`, `tools/prism/agent-run-gate-test.sh`, `tools/prism/canary-gate-test.sh`, `PRISM.md`, `AGENTS.md`, `docs/DOWNSTREAM.md`, `docs/GATES.md`, `docs/AGENT-REFERENCE.md`, `docs/SETUP.md`, `docs/adr/README.md`, ADR-0016 and this ADR.

## Corrections

**2026-11-16, [ADR-0033](0033-self-tests-a-commit-adds.md) (deviation D69).** A commit may now add a `[[self_tests]]` entry, and the gate stage runs it. What that changes above:

- **Section 4:** "the gate stage's set can only be a subset" of Prompt #2's selection now reads: that subset, plus each entry the commit adds, which always runs with the reason `added by the commit`. The gate stage reads the approved table at `head_start` and the committed one from git, runs each approved entry at the higher of its two baselines, and records what the commit did to the table in `gates.table`. The rest of section 4 stays as written.
