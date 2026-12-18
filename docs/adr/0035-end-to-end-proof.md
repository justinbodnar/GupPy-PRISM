---
id: "0035"
title: "End-to-end proof on a throwaway copy"
status: accepted
date: 2026-11-17
deciders: [Justin Bodnar]
governs: [all]
---

# ADR-0035: End-to-end proof on a throwaway copy

- **Status:** Accepted
- **Date:** 2026-11-17
- **Deciders:** Justin Bodnar

## Context

`docs/ROADMAP.md` Session 1.42 (line 52) asks for "one full cycle on a throwaway copy made by 1.41, with at least two different agents", from "read ORCHESTRATOR.md" to an approved push to a local bare remote, "with an agent running inside the overlay at the real checkout path for the first time". It also asks for the transcript paths, timings, enforcement levels and context-stats numbers to go into a new ADR. This is that ADR.

ADR-0023 section 8 (line 423) decides that 1.42 adds "No new test: the run is the proof, with **real agents**", and names its sources: `agent-run.py status`, the ledger line, `make context-stats` and `git log` on the bare remote. Three ADRs leave OpenCode in the runner to 1.42: ADR-0024 line 174, ADR-0025 line 222 and ADR-0026 line 228. ADR-0026 line 228 also leaves it the developer's caps, which line 69 sets at 14,400 s and $50.00 per attempt, both unmeasured.

**What "for the first time" means here.** ADR-0023 line 475 lists "an agent running inside the overlay at the real checkout" as unmeasured. In this repo's ledger, `ledger/GupPy-PRISM.jsonl`, every line from session 20261114-173443-74046c through Session 1.41's 20261117-081417-1d01ec shows `enforcement` overlay for every planner and for the judge, so agents inside the overlay at the real checkout have run here since before 1.42. None of those lines has an OpenCode planner. What runs for the first time in 1.42 is OpenCode in the runner, and this ADR reads the clause that way.

## Decision

Session 1.42's proof is the one cycle recorded below. It ran on a throwaway copy of this repo, and that copy's session is 20261117-183430-69ecd9. Each clause of ROADMAP line 52 is matched to its evidence in "What ran" and "Measurements". The defects the cycle found are recorded in "Defects found", and none is fixed in this commit. A copy never receives later fixes to this template, so a fix lands here first, and a new copy made from the new HEAD proves it again.

The evidence was collected on 2026-11-17 by this repo's Orchestrator, with read-only commands run on the host outside any sandbox, while nothing in this repo or the copy was running. It reached this session only as text in the approved Prompt #2 for session 20261117-175656-be196c, which the human's approval binds. Every number below quotes that evidence and names its source field or command, or quotes an ADR line named beside it. Paths are in `~` form as the evidence gives them. The transcripts' contents were not read.

### What ran

The copy and its remote:

- **Source:** GupPy-PRISM HEAD 03089bf.
- **The copy:** made by this repo's Orchestrator, with the human's explicit yes. It ran `git archive HEAD | tar -x` into ~/prism-proof/PrismProof142, then `git init -b master`, `git add -A` and one commit, "Initial commit" (be03c33).
- **The bare remote:** ~/prism-proof/PrismProof142.git, made with `git init --bare -b master`. Before INSTALL ran, `git remote` in the copy listed 0 remotes.

The steps, with the human's own steps marked **human**:

1. **INSTALL.** A separate Claude Code session in the copy (04211f93, started 18:19:40Z) ran `INSTALL.md`. The **human** gave its answers:
   - repo: PrismProof142
   - remote: a GitHub-shaped placeholder, because `make init` takes only GitHub (D1)
   - read-only fetch credential: skipped
   - developer: the default
   - ROADMAP: one line
   - approval key: the human's existing one
2. **`make init`** committed 678ee4e, "Start the project from the PRISM base repo", at 2026-11-17T18:26:35Z.
3. **The remote, by hand.** Before the first push, the INSTALL session set origin's fetch and push URLs to the bare path. At collection, `git -C <copy> remote -v` showed only ~/prism-proof/PrismProof142.git, for both fetch and push.
4. **The copy's Orchestrator**, a fresh Claude Code session in the copy (6b31ddd4, started 18:32:52Z), drove the cycle. The words of its opening instruction are not in the evidence, which does not read transcripts.
5. **Draft and plans.** The session was drafted at 18:34:30Z. Five planners ran: four that `recommend` chose, and OpenCode, which the copy's Orchestrator added by hand with `--planner opencode,model=<provider>/gpt-oss-20b-heretic` (D3).
6. **Prompt #2.** The plans were ready at 19:01:44Z and compared at 19:03:46Z, and planner 1's plan was chosen. The **human** approved Prompt #2 (`prompt2_approved`, 19:16:55Z).
7. **Implementation.** The developer's first attempt, a fresh one, committed 667e995, "Add farewell() to prismproof142 (ROADMAP Session 1.01)".
8. **Gates, then the judge.** The gates ran (`verifying` to `reported`, 19:19:37Z to 19:20:49Z), and then the judge scored the plans.
9. **The close.** The close was drafted at 19:22:58Z. The **human** accepted, typing the code and the passphrase (`accept_written` and `accepted`, 19:27:14Z to 19:27:20Z). The bookkeeping commit followed (d39065b, "Bookkeeping for session 20261117-183430-69ecd9", `bookkept` at 19:27:48Z), and then the push to the bare remote (`pushed` at 19:27:50Z).
10. **ci.** `tools/prism/agent-run ci 20261117-183430-69ecd9` was run in the copy after the push and exited 3 (D2).

How each clause of ROADMAP line 52 was met:

| Clause | Evidence |
|---|---|
| a throwaway copy made by 1.41 | `git archive` copy of 03089bf, then `INSTALL.md` and `make init` (678ee4e), with origin set by hand (D1) |
| from "read ORCHESTRATOR.md" | the copy's Orchestrator session drove the cycle; its opening words are not in the evidence |
| at least two different agents | claude-code 2.1.326, codex 0.166.0 and opencode 1.19.5 (`make agents-check`, state.json) |
| an approved push to a local bare remote | the bare remote's master is d39065b, equal to the copy's HEAD; `agent-run status` prints `phase pushed` |
| an agent inside the overlay at the real checkout path | every planner, the developer and the judge at `overlay`, run at the copy's checkout, which context-stats matches its sessions by |
| OpenCode in the runner for the first time | planner 5: `status` ok, `level` overlay, `sandbox_started` true |

## Measurements

### Agents and enforcement

`make agents-check` in the copy, run after the cycle, exited 0:

```text
agents-check: enforcement overlay (bubblewrap 0.11.1, overlay probe ok)
agents-check: developer claude-code claude-opus-5-5/xhigh, login ok
agents-check: approvers: a key is at origin/master
agents-check: claude-code: installed 2.1.326 (untested), flags ok, login ok, profile ok
agents-check: codex: installed 0.166.0 (tested), flags ok, login ok, profile ok
agents-check: opencode: installed 1.19.5 (tested), flags ok, login unknown, profile ok
agents-check: gemini: disabled (not installed or measured; ADR-0023)
agents-check: server: opencode on 127.0.0.1:7000 protected (401)
agents-check: WARN claude-code: version 2.1.326 differs from tested_version 2.1.318, which is unverified (ADR-0023)
agents-check: OK - 3 of 4 entries usable
```

Each role's values come from the copy's state.json. The ledger column is the copy's one line of `ledger/PrismProof142.jsonl`.

| Role | Agent, version | Requested model / effort | Reported model / effort | Enforcement (state.json) | Enforcement (ledger) |
|---|---|---|---|---|---|
| Planner 1 (chosen) | claude-code 2.1.326 | claude-opus-5-5 / xhigh | claude-opus-5-5 / none | overlay | overlay |
| Planner 2 | codex 0.166.0 | gpt-6.1-sol / xhigh | none / none | overlay | overlay |
| Planner 3 | claude-code 2.1.326 | claude-sonnet-5-5 / high | claude-sonnet-5-5 / none | overlay | overlay |
| Planner 4 | codex 0.166.0 | gpt-6.1-terra / high | none / none | overlay | overlay |
| Planner 5 | opencode 1.19.5, self-hosted | <provider>/gpt-oss-20b-heretic / none | none / none | overlay | overlay |
| Developer | claude-code 2.1.326 | claude-opus-5-5 / xhigh | claude-opus-5-5 | overlay | no field |
| Judge | claude-code 2.1.326 | claude-sonnet-5-5 / high | claude-sonnet-5-5 / none | overlay | overlay |

- **Planner 5:** its endpoint is self-hosted, and it has no efforts, so none was requested.
- **The developer:** its reported model is `attempts[0].reported_model`. Its level comes from state.json and report.md: `implementation.level` is overlay, `implementation.found` is "bubblewrap 0.11.1, overlay probe ok", and report.md has the line `- Enforcement: overlay`. The ledger's developer block has no enforcement field.
- **The judge:** state.json's `judge.runs[0].enforcement` and the ledger's `judge.enforcement` are both overlay.
- **Violations:** every planner shows violations 0. Planner 1 shows external 1, and the other planners show external 0.
- **OpenCode's meta.json:** `level` overlay, `sandbox_started` true, `timed_out` false and `real_tree_changed` false.
- **The real checkout path:** the agents ran at the copy's own checkout. context-stats in the copy matches sessions by that checkout. The Claude transcripts are under the copy's encoded path, and the OpenCode session row's `directory` is ~/prism-proof/PrismProof142.

### Timings

UTC, from the copy's state.json and events.jsonl on the runner's clock, except where the Source column names git log or a context-stats row:

| Step | Start | End | Seconds | Source |
|---|---|---|---|---|
| Copy's Initial commit | 18:15:14 | | | git log %ci |
| INSTALL session start | 18:19:40 | | | context-stats row 04211f93 |
| `make init` commit | 18:26:35 | | | git log %ci |
| Copy Orchestrator session start | 18:32:52 | | | context-stats row 6b31ddd4 |
| drafted | 18:34:30 | | | state.json `created_at` |
| Planner 1, claude-code opus xhigh | 18:34:36 | 18:42:00 | 444 | `planners[0]` |
| Planner 2, codex sol xhigh | 18:34:36 | 18:40:50 | 374 | `planners[1]` |
| Planner 3, claude-code sonnet high | 18:34:36 | 18:35:39 | 63 | `planners[2]` |
| Planner 4, codex terra high | 18:34:37 | 18:35:35 | 58 | `planners[3]` |
| Planner 5, opencode | 18:34:37 | 19:01:44 | 1627 | `planners[4]` |
| plans_ready | 19:01:44 | | | events.jsonl |
| compared | 19:03:46 | | | events.jsonl |
| prompt2_approved | 19:16:55 | | | events.jsonl |
| Developer attempt 1 (fresh, committed) | 19:17:38 | 19:19:11 | 93 | `implementation.attempts[0]` |
| verifying, then reported | 19:19:37 | 19:20:49 | | events.jsonl |
| Judge run 1 (scored) | 19:21:07 | 19:22:40 | 93 | `judge.runs[0]` |
| close_drafted | 19:22:58 | | | events.jsonl |
| accept_written, accepted | 19:27:14 | 19:27:20 | | events.jsonl |
| bookkept | 19:27:48 | | | events.jsonl |
| pushed, closed | 19:27:50 | | | events.jsonl |

- **End to end:** from drafted to pushed took 3,200 s (53 min 20 s). From the copy's Initial commit to pushed took 4,356 s (72 min 36 s). Both are differences of the stamps above.
- **The human's own steps:** the runner does not time them (reading the approval screen, typing the code and the passphrase), so they are not recorded, apart from the stamps around them above.
- **Planner caps** (state.json `caps`): planners 1 to 4 had 1,800 s each, and planner 5 had 3,600 s. Planners 1 and 3 had a $10 budget cap, and the others had none. Planner 5 used 1,627 s of its 3,600 s.
- **Developer caps:** 14,400 s and $50. The developer used 93 s and a small fraction of its dollar cap, against the caps ADR-0026 line 69 left unmeasured.

Gate seconds, from state.json `gates` and report.md, every gate green:

| Gate | Seconds | Detail |
|---|---|---|
| preflight | 29 | |
| verify | 23 | |
| security | 4 | |
| self-test cs | 2 | 46 cases, baseline 46 |
| self-test types | 40 | 103 cases, baseline 103 |
| secrets_history | 1 | |
| deploy | 0 | |
| graph_refresh | 1 | |

Self-test selection ran cs and types, because `src/prismproof142/__init__.py` matches their covers `*.py`. Every other self-test reported "no changed path matches its covers or its map rows".

### Tokens, and whether a cost was reported

| Role | Cost reported (source) | Tokens (source) |
|---|---|---|
| Planner 1 | yes (client-estimate) | input 6, cache_creation 26,776, cache_read 209,944, output 23,162 (result-json) |
| Planner 2 | not reported | input 676,480, cached_input 615,040, output 9,250, reasoning 6,213 (turn-completed) |
| Planner 3 | yes (client-estimate) | input 10, cache_creation 52,046, cache_read 203,413, output 7,033 (result-json) |
| Planner 4 | not reported | input 89,190, cached_input 61,184, output 2,061, reasoning 104 (turn-completed) |
| Planner 5 | zero (step-finish) | input 12,864, cache_read 106,476, cache_write 0, output 1,864, reasoning 0 (step-finish) |
| Developer | yes (client-estimate) | input 18, cache_creation 38,761, cache_read 390,573, output 5,318 (result-json) |
| Judge | yes (client-estimate) | input 16, cache_creation 64,630, cache_read 389,651, output 11,125 (result-json) |

Codex reported no cost.

### Judge scores and the ledger line

From judge/1/grounded.json, with map.json's A=4 B=1 C=2 D=3 E=5:

| Planner | Adopted | Unique | Errors | Dropped |
|---|---|---|---|---|
| 1 | 7 | 3 | 0 | 0 |
| 2 | 0 | 0 | 0 | 5 |
| 3 | 0 | 0 | 0 | 3 |
| 4 | 1 | 1 | 0 | 0 |
| 5 | 0 | 1 | 2 | 0 |

- **OpenCode's two errors,** as the judge grounded them: "the module only contains two functions" against `src/prismproof142/__init__.py:6`, and a ROADMAP citation of lines 13-18 against `docs/ROADMAP.md:7`.
- **The copy's ledger line** has outcome accepted and task_type feature, with no topics. Its developer block has outcome clean, attempts 1 and rework 0.

### context-stats

`make context-stats TREND=1` in the copy. `AGENT=claude-code`, `AGENT=codex` and `AGENT=opencode` gave the same rows:

```text
context-stats: claude-code - first-turn load per session, oldest first
  2026-11-17T18:19:40Z           53,215  ########   (INSTALL session)
  2026-11-17T18:32:52Z           48,776  ########   (copy Orchestrator)
  2026-11-17T18:34:36Z           33,382  ########   (planner 1)
  2026-11-17T18:34:37Z           33,429  ########   (planner 3)
  2026-11-17T19:17:38Z           39,066  ########   (developer)
  min=33,382 median=39,066 mean=41,574 max=53,215 (5 sessions)
  skipped 0, malformed 0, unreadable 0
context-stats: codex - first-turn load per session, oldest first
  2026-11-17T18:34:43Z           19,148  ########
  2026-11-17T18:34:43Z           18,532  ########
  min=18,532 median=18,840 mean=18,840 max=19,148 (2 sessions)
  skipped 1, malformed 0, unreadable 0
context-stats: opencode - first-turn load per session, oldest first
  2026-11-17T18:34:38Z           10,841  ########   (planner 5)
  min=10,841 median=10,841 mean=10,841 max=10,841 (1 session)
  skipped 0, malformed 0, unreadable 0
```

- **Labels:** the role labels in parentheses are the Orchestrator's. Each one matches the session's start stamp and its session_id in state.json.
- **Codex:** the two codex rows are planners 2 and 4. Their full session_ids (redacted here) share their first 8 characters, so the 8-character column prints them the same (F7). Which codex session was skipped was not measured.
- **The judge** has no row.

`make context-stats TREND=1 AGENT=claude-code` in this repo:

- **This 1.42 Orchestrator session,** ddadb9e9, started 2026-11-17T17:46:56Z with a first-turn load of 49,856.
- **This cycle's two claude-code planners:** 527bef9f (36,333) and 3e14820b (34,514).
- **All sessions here:** min=30,942 median=51,361 mean=48,087 max=63,166 (88 sessions), skipped 3, malformed 0, unreadable 0.

Against the baselines on record:

| Agent | Copy | Baseline | Baseline's source |
|---|---|---|---|
| claude-code | median 39,066 (5 sessions) | median 59,684 (25 sessions) | ADR-0020 line 43 |
| codex | median 18,840 (2 sessions) | 22,372 (one session) | ADR-0020 line 49 |
| opencode | 10,841 (1 session) | 13,282 (one session, request 1 input) | ADR-0022 line 47 |

Each copy value is below its baseline. The baselines were measured on other sessions with other prompts, and ADR-0020 line 49 names a 123-char prompt for Codex's, so the difference is a sample, not a trend.

### Transcript paths

Each was confirmed to exist with `ls`. Their contents were not read.

| Role | Path |
|---|---|
| INSTALL | ~/.claude/projects/<copy's project folder>/<session id>.jsonl |
| Copy Orchestrator | ~/.claude/projects/<copy's project folder>/<session id>.jsonl |
| Planner 1 | ~/.claude/projects/<copy's project folder>/<session id>.jsonl |
| Planner 3 | ~/.claude/projects/<copy's project folder>/<session id>.jsonl |
| Developer | ~/.claude/projects/<copy's project folder>/<session id>.jsonl |
| Planner 2 | ~/.codex/sessions/2026/11/17/rollout-2026-11-17T13-34-42-<session id>.jsonl |
| Planner 4 | ~/.codex/sessions/2026/11/17/rollout-2026-11-17T13-34-42-<session id>.jsonl |
| Planner 5 | the row with its session id in ~/.local/share/opencode/opencode.db |

- **OpenCode:** that row's `directory` is ~/prism-proof/PrismProof142. It was read with Python's sqlite3 in mode=ro, because the sqlite3 command is not installed.
- **The runner's own captures:** ~/prism-proof/PrismProof142/.prism/sessions/20261117-183430-69ecd9/ holds state.json, events.jsonl and report.md, plus `planners/<n>-<agent>/`, `implementation/`, `judge/1/`, `close/` and `approvals/`.
- **The judge:** no transcript file was found. It has no context-stats row and no agent transcript, only the runner's `judge/1/stdout.jsonl`.

### The push

`git --git-dir=~/prism-proof/PrismProof142.git log --format='%H %ci %s' master`, read straight from the bare remote:

```text
d39065b7577a0b5803827acded4f9645c6b181d2 2026-11-17 14:27:20 -0500 Bookkeeping for session 20261117-183430-69ecd9
667e995256773d145ee6ec004b84498217bad24c 2026-11-17 14:19:11 -0500 Add farewell() to prismproof142 (ROADMAP Session 1.01)
678ee4e4988e28a665415be7cf7c09c986eb1bb9 2026-11-17 13:26:35 -0500 Start the project from the PRISM base repo
be03c331a7422aa227424d0ad667814cc7f2a77d 2026-11-17 13:15:14 -0500 Initial commit
```

- **The copy's HEAD:** `git -C <copy> rev-parse HEAD` is d39065b7577a0b5803827acded4f9645c6b181d2, equal to the bare remote's master.
- **state.json:** `push.range` is 678ee4e..d39065b, `push.remote` origin, `push.branch` master and `push.at` 2026-11-17T19:27:50Z.
- **status:** `tools/prism/agent-run status 20261117-183430-69ecd9` in the copy prints `phase pushed`, and exits 0.

### ci

`tools/prism/agent-run ci 20261117-183430-69ecd9` in the copy exited 3:

```text
agent-run: FAIL - the push URL is not a GitHub repository
```

## Defects found

None is fixed here. The labels are the evidence's own, which has no F2. The follow-up sentence under each is a candidate only, not a ROADMAP line.

- **D1. `make init` accepts only GitHub remotes** (`tools/prism/init-repo.py:96-98`). The copy used a GitHub-shaped placeholder, then set origin's URLs to the bare path by hand before the first push. Not fixed here. Candidate follow-up: let `make init` take a local or non-GitHub remote.
- **D2. `agent-run ci` refuses a push URL that is not GitHub, and exits 3.** Its output was `agent-run: FAIL - the push URL is not a GitHub repository`. Not fixed here. Candidate follow-up: have ci report a non-GitHub remote as having no CI to read, with its own exit code.
- **F1. One exit code has two causes.** ORCHESTRATOR.md step 18 reads ci exit 3 as "no read-only CI token". Here exit 3 meant the push URL is not GitHub. Not fixed here. Candidate follow-up: give each cause its own code or its own step-18 reading.
- **D3. OpenCode's login is always "unknown"** (`make agents-check`: `opencode: installed 1.19.5 (tested), flags ok, login unknown, profile ok`), so `recommend` leaves it out, and it ran only because it was added by hand. Not fixed here. Candidate follow-up: give OpenCode a login check `recommend` can trust.
- **D4. claude-code 2.1.326 differs from tested_version 2.1.318.** This only warns (`agents-check: WARN claude-code: version 2.1.326 differs from tested_version 2.1.318, which is unverified (ADR-0023)`), and every claude-code run in the cycle has status ok. Not fixed here. Candidate follow-up: measure 2.1.326 and record it as tested.
- **F3. `OPENCODE_DISABLE_MODELS_FETCH` does not reach a sandboxed OpenCode planner.** The agent environment carries only PATH and HOME (`env_pass = []`), so the variable from `docs/SETUP.md` is dropped. It did not block the run: planner 5's stderr.log is 0 bytes, and its status is ok. Whether OpenCode tried a models fetch was not measured. Not fixed here. Candidate follow-up: pass that one variable to OpenCode, or say in SETUP.md that the runner drops it.
- **F4. The copy's ROADMAP line carried its prefix twice.** As `make init` drafted it, before the stamp, it read "Session 1.01 - Session 1.01 - Add farewell() ...". The steps file this repo's Orchestrator gave the human told them to answer with the line including its "Session 1.01 -" prefix, and `make init` added that prefix again. The copy's developer noticed it at `docs/ROADMAP.md:7`, and the judge cites that line in OpenCode's second error. Not fixed here. Candidate follow-up: have `make init` refuse or strip an answer that already starts with the prefix.
- **F5. A planner's "None." counted as one question.** Planner 5's questions.md reads "None. All implementation decisions are fully specified by the task and the existing repository conventions.", yet state.json has `questions.count` 1. The other four planners wrote "None." or "None" and count 0. Not fixed here. Candidate follow-up: count a questions.md that opens with "None" as zero questions.
- **F6. The session's `judge/` directory has mode 775.** Every other directory in the session is 700, and the files under `judge/` are 700 and 600 (`stat -c %a`). Not fixed here. Candidate follow-up: create `judge/` with mode 700 like the rest.
- **F7. context-stats cannot tell two sessions apart.** It prints 8 characters of each session id, and two Codex sessions that start in the same second share that prefix (the context-stats block above). Not fixed here. Candidate follow-up: widen the id column until the ids on screen differ.

**Observation, not a defect:** the copy's developer reported "an untracked .mcp.json" at the start of its session. That file is the runner's own empty `{"mcpServers":{}}`, bound read-only into the sandbox (`tools/prism/agent-run.py:254, 5529, 7239`). `ls` in the copy afterward finds no `.mcp.json`.

## Consequences

- **Session 1.42's proof is on record.** One cycle on a copy of 03089bf ran from the copy's Orchestrator to an approved push on a local bare remote, with three agents, and every planner, the developer and the judge ran inside the overlay at the copy's checkout path.
- **OpenCode has run in the runner once.** That answers the open item in ADR-0024 line 174, ADR-0025 line 222 and ADR-0026 line 228 with one sample. Planner 5 took 1,627 s of its 3,600 s cap. The judge adopted none of its plan (0 adopted, 1 unique, 2 errors), and `recommend` still leaves OpenCode out (D3).
- **The developer's caps have one measurement.** It used 93 s of 14,400 s and a small fraction of its $50 cap on a small change. One sample does not justify changing either cap, and this ADR changes neither.
- **ADR-0034's reconsider trigger is met.** ADR-0034 line 104 says to reconsider "when Session 1.42's end-to-end cycle shows a step the install misses". D1 is such a step: the install could not take a local bare remote, so origin's URLs were set by hand. This ADR does not change ADR-0034; it records the trigger.
- **ci on a non-GitHub remote is unproven.** The cycle ends at the approved push, which is where ROADMAP line 52 ends, and ci exited 3 there (D2, F1).
- **Still unmeasured:** OpenCode as the developer, a judge transcript (none was found), and which codex session context-stats skipped.
- **A fix for any defect above lands in this template first,** and a new copy made from the new HEAD runs the proof again. The copy at ~/prism-proof/PrismProof142 never receives it.
- **Reconsider** when a fix for D1 or D2 lands, so a fresh copy can prove the install and ci on a local remote, or when OpenCode runs as the developer.

## Alternatives considered

- **A real downstream project instead of a throwaway copy:** rejected by the human. A copy never receives later fixes to this template, so a defect found by the proof is fixed here first, and the proof runs again on a new copy.
- **A `git clone` copy:** it would carry this repo's history and its real origin. The `git archive` copy has one commit and no remote until INSTALL, so no push in the proof could reach this repo.
- **A GitHub throwaway repository:** ROADMAP line 52 asks for a local bare remote, and GitHub would need a push key and the network.
- **One agent:** ROADMAP line 52 asks for at least two.
- **Patch the copy to get past a defect:** that would prove a different system. Every defect above had a workaround that weakened no rule and edited no gated file in the copy, or did not block the run.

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

- `docs/ROADMAP.md` line 52 (Session 1.42).
- [ADR-0020](0020-context-stats-and-per-agent-transcript-readers.md) lines 43 and 49, the Claude Code and Codex baselines; [ADR-0022](0022-opencode-reader-and-self-hosted-models.md) line 47, the OpenCode baseline.
- [ADR-0023](0023-orchestrator-cli-design.md) section 8 (line 423) and line 475; [ADR-0024](0024-agent-runner.md) line 174; [ADR-0025](0025-planning-phase.md) line 222; [ADR-0026](0026-implementation-phase.md) lines 69 and 228; [ADR-0034](0034-public-release-onboarding.md) line 104.
- `ledger/GupPy-PRISM.jsonl`, this repo's ledger, for the "first time" reading.
- **The evidence:** collected on 2026-11-17 by this repo's Orchestrator and carried in the approved Prompt #2 for session 20261117-175656-be196c. Its sources in the copy are state.json, events.jsonl, report.md, OpenCode's meta.json, `judge/1/grounded.json`, map.json, `ledger/PrismProof142.jsonl`, `make agents-check`, `make context-stats`, `tools/prism/agent-run status` and `ci`, and `git log` on the bare remote.
- No external source was fetched for this ADR.
