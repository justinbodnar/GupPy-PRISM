---
id: "0042"
title: "Release proof on a template copy"
status: accepted
date: 2026-11-25
deciders: [Justin Bodnar]
governs: [all]
---

# ADR-0042: Release proof on a template copy

- **Status:** Accepted
- **Date:** 2026-11-25
- **Deciders:** Justin Bodnar

## Context

`docs/ROADMAP.md` Session 1.47 (line 58) asks to "install the pushed template on a fresh clone through INSTALL.md alone, and run one full cycle from "read ORCHESTRATOR.md" to a pushed, CI-green commit on a real GitHub remote", so that six things built since Session 1.42 run on a copy for the first time: the review gate, the private state layer, the login wait, the push alias, the ETA and the faster cycle. It asks for the timings and every defect found in a new ADR, and for each defect to become its own ROADMAP line. This is that ADR.

[ADR-0035](0035-end-to-end-proof.md) records the earlier proof, Session 1.42's, on a throwaway copy. This one differs from it in five ways:

- **A real GitHub remote.** The copy is a private GitHub repository, made from the template.
- **A push key alias.** Origin's push URL goes through `prism-push-PrismProof147`, the ssh alias `make init` writes with `push_key = true` (Session 1.44, line 55).
- **A CI token.** `agent-run ci` read the pushed commit's CI with the token file the human made. ADR-0035's ci exited 3.
- **The review gate on.** The review ([ADR-0036](0036-independent-code-review.md), amended by [ADR-0041](0041-faster-cycles.md)) ran in the cycle.
- **No local bare remote.** ADR-0035's copy pushed to ~/prism-proof/PrismProof142.git; this copy's remote is GitHub.

The human answered two requirement questions on 2026-11-25. The GitHub repository is a private `PrismProof147` made from the template, which the human deletes afterwards. The login wait is not forced: if it is not reached, this ADR says so, and Session 1.47 is still stamped complete.

## Decision

**Outcome: pushed and CI-green, with six defects recorded.**

Session 1.47's proof is the one cycle recorded below: session 20261125-135936-0fe2f3 in the copy ~/PrismProof147. The defects it found are R1 to R6 in "Defects found". None is fixed in this commit. Each is a candidate for its own ROADMAP line, and those lines reach `docs/ROADMAP.md` only through the human's signed close ([ADR-0030](0030-hands-off-loop-part-2.md), [ADR-0032](0032-the-close-in-one-command.md)).

**The login wait was not reached.** The developer's login did not lapse during the cycle, and the human decided on 2026-11-25 that the wait is not forced. Session 1.47 is stamped complete, with the login wait recorded as not reached. The stamp, like the defect lines, arrives through the signed close, not through this commit.

The evidence was collected on 2026-11-25 by this repo's Orchestrator, with read-only commands run on the host outside any sandbox, after the copy's planners, developer, reviewer and judge had finished. It reached this session only as text in the approved Prompt #2 for session 20261125-130204-6fddb1, which the human's approval binds. Every number below quotes that evidence and names its source field or command. The runner's records stay in the copy, and this ADR cites them by the names the evidence gives. Paths are in `~` form, as the evidence gives them. No transcript's contents were read.

### The six mechanisms

| Mechanism | Result | Evidence |
|---|---|---|
| The review gate ([ADR-0036](0036-independent-code-review.md), amended by ADR-0041) | ran | report.md: green, round 1, builtin mode, 1 run, 0 findings, 0 declined, 0 open, reviewed commit 9aae1b5; 28 s (state.json `gates.review.seconds`) |
| The private state layer ([ADR-0037](0037-concurrent-sessions.md)) | ran | meta.json: planner 1's and planner 3's `state_layers` name a private overlay for `~/.claude/projects` under the run's own folder; planner 1 records violations 0 and external_total 13, planner 3 external_total 6 |
| The login wait ([ADR-0038](0038-login-wait.md)) | not reached | the developer's login did not lapse; the human decided the wait is not forced |
| The push alias (Session 1.44) | ran | `git config`: pushurl `git@prism-push-PrismProof147:...`; state.json `push`: range a60425c..2d4c9bf, remote origin, branch master, at 14:14:58Z; `agent-run status`: `phase pushed` |
| The ETA ([ADR-0039](0039-runner-eta.md), amended by ADR-0041) | ran, with a defect (R5) | `agent-run status`, once a minute: 18 samples during the cycle, below |
| The faster cycle ([ADR-0041](0041-faster-cycles.md)) | ran, with a defect (R1 to R4) | report.md: the selection ran cs and types, 41 s wall time, 2 bodies; events.jsonl: `planner_grace` armed the 300 s cut-off; the full pass on the copy: 1591 s, 5 of 19 self-tests red |

The review found nothing and the developer needed one attempt (report.md), so no rework attempt ran, and ADR-0041's rework selection did not run either. Planner 1 finished 58 s after the `planner_grace` event, so no planner was cut (events.jsonl).

### The copy, the remote and the install

- **Template:** GupPy-PRISM HEAD f764d85bf1e295d7a151328eb89145623d21593b, equal to origin/master (`git ls-remote`).
- **The copy:** made by the human with GitHub's "Use this template", private, at github.com:<owner>/PrismProof147, and cloned to ~/PrismProof147. Its "Initial commit" 18dbc88 is dated 13:39:25Z (git log), and the clone is at 13:39:54Z (git reflog).
- **The remote** (`git config`): url `git@prism-fetch-PrismProof147:<owner>/PrismProof147.git`, pushurl `git@prism-push-PrismProof147:<owner>/PrismProof147.git`.
- **The install sessions:** two Claude Code sessions ran in the copy before the init commit, at 13:40:25Z (about one minute) and 13:42:00Z, by `make context-stats TREND=1`. Asked whether a step was skipped or done differently, the human said "no, i don't think i skipped anything". Asked why two sessions ran, they did not say. Neither transcript was read.
- **The answers,** the human's, in `.prism/init-answers.toml` (written 13:44:53Z): repo PrismProof147, a private GitHub remote, the template-default developer (claude-code, claude-opus-5-5, xhigh) and reviewer (claude-code), one ROADMAP line, an approval key, `fetch_key = true`, `push_key = true`, confirmed.
- **After the answers:** `.venv` was built at 13:45:05Z. The init commit a60425c "Start the project from the PRISM base repo" is at 13:55:02Z, through the hook, so `make verify` was green on it. The first push is at 13:56:30Z (git reflog of origin/master). The copy's Orchestrator session started at 13:58:09Z (`make context-stats`).
- **Not through INSTALL.md alone, in the strict sense.** This repo's Orchestrator gave the human a table of the INSTALL answers (name, private remote, template-default developer and reviewer, the ROADMAP line, existing approval key, fetch key, push key and CI token: yes) and one hint: skip the `ssh-keygen` line for the approval key if `~/.ssh/prism_approval` exists, and paste its existing public half. It wrote no commands for the install session. The copy's approver is the same public key as this repo's (compared from `tools/prism/approvers`), so no new key was made. R6 records the gap the hint covered.

### The cycle's commits

`git log --format='%H %ci %s'` in the copy (times -0500):

```text
2d4c9bf48d6a46b2171a247405583120db127fb3 09:14:10 Bookkeeping for session 20261125-135936-0fe2f3
9aae1b526f0713815b76059db318d6cbc15a028e 09:09:34 Change the sample greeting to 'hello release proof!' (ROADMAP 1.01)
a60425c3d73cc2042e3f40f0e64bddac539cab7b 08:55:02 Start the project from the PRISM base repo
18dbc88a08d76e26226165efc3f7a0bdc3493427 08:39:25 Initial commit
```

`git ls-remote origin` shows master and HEAD at 2d4c9bf, equal to the copy's HEAD. The feature commit changed `src/prismproof147/README.md`, `src/prismproof147/__init__.py`, `tests/prismproof147/test_init.py` and `tests/prismproof147/test_main.py`: `greeting()` now returns `hello release proof!`.

### Agents and enforcement

`make agents-check` in the copy exited 0: enforcement overlay (bubblewrap 0.11.1), developer login ok, reviewer claude-code claude-opus-5-5 xhigh builtin level high, login ok, claude-code 2.1.332 (untested, tested is 2.1.330) login ok, codex 0.166.0 login ok, opencode 1.19.5 login no, approver key at origin/master, OK with 3 of 4 entries usable. Its only warning is the claude-code version.

The runs, from the copy's session records as the evidence gives them. The seconds are state.json's, in the fields the Timings table names.

| Role | Agent, version | Requested model / effort | Reported | Seconds | Enforcement |
|---|---|---|---|---|---|
| Planner 1 (chosen) | claude-code 2.1.332 | claude-opus-5-5 / xhigh | claude-opus-5-5 | 290 | overlay |
| Planner 2 | codex 0.166.0 | gpt-6.1-sol / xhigh | none | 231 | overlay |
| Planner 3 | claude-code 2.1.332 | claude-sonnet-5-5 / high | claude-sonnet-5-5 | 60 | overlay |
| Planner 4 | codex 0.166.0 | gpt-6.1-terra / high | none | 68 | overlay |
| Developer | claude-code 2.1.332 | claude-opus-5-5 / xhigh | claude-opus-5-5 | 121 | overlay |
| Reviewer | claude-code 2.1.332 | claude-opus-5-5 / xhigh | claude-opus-5-5 | 28 | overlay |
| Judge | claude-code 2.1.332 | claude-sonnet-5-5 / high | claude-sonnet-5-5 | 55 | overlay |

The five claude-code runs reported a cost; codex reported none. The judge's scores, as the evidence gives them:

| Plan | Adopted | Unique | Errors |
|---|---|---|---|
| 1 | 5 | 5 | 0 |
| 2 | 0 | 2 | 0 |
| 3 | 1 | 2 | 0 |
| 4 | 0 | 2 | 0 |

Planner 1 had one question, the other three none (`state.json`).

### Gates

From report.md, every gate green:

| Gate | Seconds | Detail |
|---|---|---|
| preflight | 31 | |
| verify | 25 | |
| security | 4 | 0 findings |
| self-test cs | 2 | 46 cases |
| self-test types | 41 | 103 cases |
| secrets_history | 1 | |
| deploy | 0 | `target = false` |
| graph_refresh | 1 | |

The self-test pass took 41 s wall time, 2 bodies. Self-test selection ran cs and types, because `src/prismproof147/__init__.py` matches `*.py`; the other 17 self-tests were not selected. The review is in the mechanisms table above.

### Timings

UTC, from events.jsonl, state.json or the source named. Every event comes from the runner's clock.

| Step | Start | End | Seconds | Source |
|---|---|---|---|---|
| Copy's Initial commit | 13:39:25 | | | git log |
| Clone | 13:39:54 | | | git reflog |
| Init commit | 13:55:02 | | | git log |
| First push (init commit) | 13:56:30 | | | git reflog, origin/master |
| Copy's Orchestrator session | 13:58:09 | | | context-stats row |
| Drafted | 13:59:36 | | | events.jsonl |
| Planning | 13:59:45 | 14:04:35 | 290 | events.jsonl; planner 1 was the slowest |
| Planner 1, planner 2, planner 3, planner 4 | 13:59:45-13:59:46 | 14:04:35, 14:03:37, 14:00:46, 14:00:55 | 290, 231, 60, 68 | state.json `planners[].seconds` |
| planner_grace: "planner 1: cut off in 300 s" | 14:03:37 | | | events.jsonl; it finished 58 s later, so it was not cut |
| Compared | 14:06:01 | | | events.jsonl |
| Prompt #2 approved | 14:06:56 | | | events.jsonl |
| Implementing to verifying | 14:07:02 | 14:09:59 | 177 | events.jsonl |
| Developer, attempt 1 | 14:07:33 | 14:09:34 | 121 | state.json attempts[0] |
| Reviewing | 14:10:29 | 14:10:56 | 28 | events.jsonl, state.json `gates.review.seconds` |
| Reported | 14:11:40 | | | events.jsonl |
| Judge, run 1 | 14:11:53 | 14:12:48 | 55 | events.jsonl, state.json judge.runs[0] |
| Close drafted | 14:12:57 | | | events.jsonl |
| Accept written, accepted | 14:14:02 | 14:14:10 | | events.jsonl; `accepted` appears again at 14:14:40 |
| Bookkept | 14:14:40 | | | events.jsonl |
| Pushed and closed | 14:14:58 | | | events.jsonl |
| CI green, first reported by `agent-run ci` | 14:16:42 | | | events.jsonl `ci` row; `pending` at 14:15:16, 14:15:26 and 14:16:02 |

From the rows above:

| Span | Seconds |
|---|---|
| Drafted to pushed | 922 (15 min 22 s) |
| Clone to pushed | 2,104 (35 min 4 s) |
| Clone to CI green | 2,208 (36 min 48 s) |
| Push to `agent-run ci`'s first green answer | 104 |

The last span is when `agent-run ci` first answered green, not the workflow run's own duration.

Not recorded:

- The human's own steps, such as the key setup between 13:45 and 13:55: they are in no record.
- The CI workflow run's own start and end times: the evidence has only `agent-run ci`'s answers.
- The second install session's length, and the context-stats token load of any session in the copy.

### ETA samples

`agent-run status` in the copy, run once a minute by this repo's Orchestrator: 45 samples, 14:00:27Z to 14:44:46Z. The first 18 cover the cycle, up to 14:17:31Z; the rest are after it. From those 18:

```text
14:00:27Z eta by history: unavailable, no history for planner 1 claude-code, planner 2 codex, planner 3 claude-code and 1 more
14:00:27Z eta by timeout budget: every planner 30m, at 2026-11-25T14:30Z
14:01:27Z eta by history: exceeded: planner 1 claude-code has run 1m, past the longest seen, 2m of 2 sample(s)
14:08:29Z eta: attempt 1 of 3: the developer, running 0m; 2 more rework rounds allowed
14:08:29Z eta by history: unavailable, no history for the developer, make security, the review and 5 more
14:08:29Z eta by timeout budget: this pass 11h30m, at 2026-11-26T01:38Z; with 2 more rework rounds 34h30m, at 2026-11-27T00:38Z
14:17:31Z eta: none, pushed: CI is GitHub's, and ci reports it
```

These are the figures `status` printed, not measured durations. Planning took 290 s (events.jsonl) against the printed "every planner 30m". The developer took 121 s (state.json attempts[0]) against the printed 11h30m for the pass. The ETA by history read "unavailable" at 14:00:27Z and in all six implementation samples from 14:07:29Z to 14:12:30Z, and "exceeded" in the four planning samples from 14:01:27Z to 14:04:28Z. The copy had no history of its own.

### The push and CI

- The push went through `git@prism-push-PrismProof147:...` (`git config`). state.json's `push` is range a60425c..2d4c9bf, remote origin, branch master, at 14:14:58Z, and `agent-run status` prints `phase pushed`.
- `tools/prism/agent-run ci 20261125-135936-0fe2f3`, run in the copy on the host, exited 0: "CI for session 20261125-135936-0fe2f3, 2d4c9bf48d6a46b2171a247405583120db127fb3: green". `agent-run ci` reads with the token file the human made.

### Other sessions on the host

Two Claude sessions were alive on the host during the cycle: this repo's Orchestrator (pid 2717) and the copy's (pid 14810). Planner 1's meta.json `external` lists `~/.claude/sessions/2717.json` and `~/.claude/sessions/14810.json` as modified by other processes, along with `~/.claude.json`, its backups and `~/.claude/history.jsonl`, and records violations 0 and external_total 13. Planner 3 has external_total 6.

### The full self-test pass on the copy

The full self-test pass was run on the idle copy at 14:18:11Z, as ADR-0041's "The measurement" gives it:

```sh
.venv/bin/python -I -B -S tools/prism/agent-run.py self-tests --run --time
```

The load average at the start was 0.17. During the run, this repo's Orchestrator's sampler ran `agent-run status` in the copy once a minute, so the copy was not fully idle; the sampler only reads. The result: wall time 1591 s, 21 bodies, 6 at a time, 19 self-tests, 5 red: structure, agent-run, orchestrator, init and canary. ADR-0041's figure on this repo is 1570 s. The run wrote to no session, and its logs are in /tmp/prism-self-tests-run.98zbq8g4.

## Defects found

None is fixed here. The labels are the evidence's own. Each candidate follow-up is one sentence and a candidate for its own ROADMAP line, not the line itself. R1 to R4 come from the full pass above, where every self-test was expected green.

### R1. The init self-test is red on an installed copy: 48 of 158 checks failed

- **Command:** the full pass above; its init self-test.
- **Expected:** green on the copy. **Actual:** 48 of 158 checks failed. The self-test reads the real tree, and after `make init` the real tree is a copy, not the template. First examples: 02f and 02g fail because `make init` answers "the folder is 'Acme-Widgets', but repo is 'PrismProof147'" (rule 8b). 04a fails because "docs/adr/0042-prismproof147-module.md is committed, and an ADR file is never renamed", a message the log carries 25 times; that file is the copy's own module ADR. The other cases were not traced one by one.
- **Source:** the pass's logs in /tmp/prism-self-tests-run.98zbq8g4.
- **Impact:** a change in a copy that selects the init self-test, or a full pass, is always red.
- **Candidate follow-up:** make the init self-test run on an installed copy, or say that it runs only in the template.
- Not fixed here.

### R2. The orchestrator self-test is red on a new copy, 1 of 451 cases

- **Command:** the full pass above; its orchestrator self-test.
- **Expected:** green on a new copy. **Actual:** case 02az, "every one of its dated lines counts as a session", needs at least one dated line, and `ledger/PrismProof147.md` holds only its one-line title.
- **Source:** the pass's logs in /tmp/prism-self-tests-run.98zbq8g4, and `ledger/PrismProof147.md` in the copy.
- **Impact:** the orchestrator self-test, and so a full pass, is red on a new copy.
- **Candidate follow-up:** let that case pass on an empty ledger.
- Not fixed here.

### R3. The agent-run self-test is red on a clone made with umask 0002

- **Command:** the full pass above; agent-run case 51u.
- **Expected:** green on any clone. **Actual:** 51u checks that `stat -c %a tools/prism/agent-run` is 755, among five checks. The other four (first line `#!/bin/sh`, one `exec` line, the exact exec line, tracked mode 100755) pass in the copy. In the copy the mode is 775 (`umask` 0002); in this repo's checkout it is 755.
- **Source:** the pass's logs, `stat -c %a` and `umask` in the copy.
- **Impact:** the agent-run self-test, and so a full pass, is red on a clone made with umask 0002.
- **Candidate follow-up:** check the mode git tracks (100755) and not the checkout's.
- Not fixed here.

### R4. A fresh copy's first full pass is red on checks that the worktree is unchanged

- **Command:** the full pass above; structure case 27, agent-run case 19a in all three shards, and canary case 04.
- **Expected:** green. **Actual:** the structure case and the three 19a cases list new `.pyc` files in the copy's `.venv`: 103 of them under site-packages (coverage, pluggy, pygments, _pytest and py). They were written at 09:18 local time, the first 39 s after the pass began. In this repo pytest's bytecode files date from 2026-11-02. Canary case 04 prints no detail. Run alone on the same copy afterwards, with those files present, `bash tools/prism/structure-gate-test.sh` exited 0 with 269 of 269 cases green. Which self-test wrote the files was not traced, and agent-run and canary were not re-run.
- **Source:** the pass's logs in /tmp/prism-self-tests-run.98zbq8g4, the files' times in the copy's `.venv`, and the structure re-run.
- **Impact:** a fresh copy's first full pass is red.
- **Candidate follow-up:** the self-tests must not write bytecode into the real `.venv`, or the checks must not count it.
- Not fixed here.

### R5. The ETA's "exceeded" line contradicts itself

- **Command:** `agent-run status` in the copy, at 14:01:27Z.
- **Expected:** a planner said to be past the longest seen shows a time run larger than that longest. **Actual:** "has run 1m, past the longest seen, 2m". Planner 1 had run about 102 s, and the longest seen was 68 s: the elapsed time is rounded down and the other is rounded up (`eta_elapsed` and `eta_duration`, `tools/prism/agent-run.py`).
- **Source:** the ETA sample above.
- **Impact:** the line says a planner is past a figure larger than the time it has run.
- **Candidate follow-up:** round both the same way.
- Not fixed here.

### R6. INSTALL.md and docs/SETUP.md "The approval key" have no step for a host that already has the key

- **Command:** none was run; the defect is in the text. INSTALL.md step 5's `ssh-keygen -f ~/.ssh/prism_approval` line is unconditional, and SETUP.md says "Create it once".
- **Expected:** a step for a host that already has `~/.ssh/prism_approval`. **Actual:** none. On such a host the line would overwrite the key only if the human answered yes to `ssh-keygen`'s prompt; that was not measured. Nothing was overwritten in this proof, because the human had a hint from outside INSTALL.md.
- **Source:** INSTALL.md step 5, docs/SETUP.md "The approval key", and the install's account above.
- **Impact:** on this host the install needed help from outside INSTALL.md.
- **Candidate follow-up:** say to reuse an existing key.
- Not fixed here.

## Observations, not defects

- On a new copy the ETA by history had no earlier cycle to draw on. It read "unavailable" at 14:00:27Z and in the implementation samples, as ADR-0039 says a step with no sample does, and "exceeded" in the four planning samples ("ETA samples"). That left the timeout budget figure; the largest in the samples quoted there is 34h30m, with 2 more rework rounds, at 14:08:29Z.
- claude-code 2.1.332 is not the tested 2.1.330. It only warns, and every claude-code run in the cycle was ok.
- opencode is not logged in on this host, so `recommend` excludes it.
- The `accepted` event appears twice in events.jsonl, at 14:14:10Z and 14:14:40Z.
- The login wait ([ADR-0038](0038-login-wait.md)) was not reached, because the developer's login did not lapse. Its self-test is group 60 in `tools/prism/agent-run-gate-test.sh`. The human decided it is not forced.
- A rework attempt, a review finding and the slow-planner cut-off did not happen. The `planner_grace` event shows that the 300 s cut-off was armed.

## Consequences

- **Session 1.47's proof is on record:** pushed and CI-green, with six defects recorded. One cycle on a private GitHub copy of f764d85 ran from the copy's Orchestrator session to a push through the push alias, and `agent-run ci` read that commit's CI as green.
- **What the proof shows:** the review gate, the private state layer and the push alias ran on a copy; the ETA ran, with a defect (R5); the faster cycle ran, with defects (R1 to R4). Every planner, the developer, the reviewer and the judge ran with enforcement overlay.
- **What it does not show:** the login wait, a rework attempt and an ETA from history have not run on a copy, and neither has a review finding or a planner cut off. The login wait was not reached, and Session 1.47 is stamped complete by the human's decision, with that recorded.
- **A copy's full self-test pass is red until R1 to R4 are fixed.** On this copy 5 of 19 self-tests were red, in 1591 s. The cycle's own selected self-tests, cs and types, were green, and the structure self-test was green when run alone afterwards (R4). A red pass does not show Session 1.46's 35-minute full pass on a copy.
- **The install had help from outside INSTALL.md:** a table of the answers and the approval-key hint. "Through INSTALL.md alone" holds only loosely, and R6 is the gap the hint covered.
- **A fix for any defect lands in this template first,** and a new copy made from the new HEAD proves it again. ~/PrismProof147 never receives it, and it and the private GitHub repository are the human's to delete.
- **Reconsider** when R1 to R4 are fixed, by running the full pass on a new copy of the new HEAD, and when the login wait, a rework attempt or an ETA from history first runs on a copy.

## Alternatives considered

- **Forcing the login wait,** by making the developer's login lapse during the cycle: rejected by the human on 2026-11-25. It is recorded as not reached.
- **Leaving Session 1.47 pending until the login wait runs:** rejected by the human.
- **A local bare remote, as ADR-0035 used:** ROADMAP line 58 asks for a real GitHub remote, which the push alias and `agent-run ci` need.
- **Fixing the defects in this commit:** each becomes its own ROADMAP line through the signed close, and a copy made from the fixed HEAD proves it.
- **A script that collects the evidence, with its own self-test:** not named in ROADMAP line 58. The evidence is the Orchestrator's read-only commands, carried in the approved Prompt #2.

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

- `docs/ROADMAP.md` line 58 (Session 1.47) and line 55 (Session 1.44, the push alias).
- [ADR-0035](0035-end-to-end-proof.md), the earlier proof; [ADR-0036](0036-independent-code-review.md), [ADR-0037](0037-concurrent-sessions.md), [ADR-0038](0038-login-wait.md), [ADR-0039](0039-runner-eta.md) and [ADR-0041](0041-faster-cycles.md), the mechanisms; [ADR-0030](0030-hands-off-loop-part-2.md) and [ADR-0032](0032-the-close-in-one-command.md), the signed close.
- **The evidence:** collected on 2026-11-25 by this repo's Orchestrator and carried in the approved Prompt #2 for session 20261125-130204-6fddb1. Its sources in the copy are state.json, events.jsonl, report.md, the planners' meta.json, `.prism/init-answers.toml`, `ledger/PrismProof147.md`, `make agents-check`, `make context-stats TREND=1`, `tools/prism/agent-run status` and `ci`, `git log`, `git reflog`, `git config` and `git ls-remote`, and the full pass's logs in /tmp/prism-self-tests-run.98zbq8g4.
- No external source was fetched for this ADR.
