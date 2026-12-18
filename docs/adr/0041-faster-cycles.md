---
id: "0041"
title: "Faster cycles"
status: accepted
date: 2026-11-22
deciders: [Justin Bodnar]
governs: [all]
notes: "Amends ADR-0025 (planning waits for every planner), ADR-0027 (a rework attempt's selection), ADR-0036 (severity, the review's place after every other gate, and a review that is never optional) and ADR-0039 (the ETA's model), and ADR-0040 section 10's red items, which now include a red make verify or make security after the commit, as Decision says. Those ADRs are not edited."
---

# ADR-0041: Faster cycles

- **Status:** Accepted
- **Date:** 2026-11-22
- **Deciders:** Justin Bodnar

## Context

`docs/ROADMAP.md` Session 1.46 (line 57) asks for a full self-test pass under 35 minutes on this host (8 cores, 30 GB), with no case lost and no baseline missed; a rework attempt that re-runs only what its own change selects plus what was red; a review round that never costs a full pass; only the reviewer's own majors sent back; a review the human can switch off for one session at approval; planning that stops waiting for a slow planner; and `status` and the ETA on the new times.

The times before, from Session 1.45's runner pass on commit 584505c, as Prompt #1 of this session gave them: the serial pass took 4726 s. The canary took 1752 s and agent-run 1624 s; the other 17 self-tests took the remaining 1350 s between them. Prompt #1 names that session's id and each of the other 17 rows. The developer's sandbox holds no session, so this ADR quotes only the figures above; the human copies the full table from Prompt #1 before accepting it.

| Self-test | Before (s) | Source |
|---|---|---|
| canary | 1752 | Session 1.45, commit 584505c |
| agent-run | 1624 | Session 1.45, commit 584505c |
| the other 17, together | 1350 | 4726 less the two above |
| the pass, serial | 4726 | Session 1.45, commit 584505c |

Three facts shaped the design. The canary already ran every host self-test side by side in its own clones, so a full pass ran each of them twice and the canary tracked its slowest nested run, agent-run. Each review round was another attempt, which re-ran every selected self-test. And `agent-run-gate-test.sh` is about 1500 cases in 63 groups, whose later groups call functions and read state that earlier groups set.

## Decision

### 1. The order after a commit (supersedes ADR-0036's "after every other gate" clause)

After each commit the runner runs the table's check, `make verify` and `make security`, then the review. A review fix amends the commit and re-runs the hook, verify and security, never a self-test. Once no major is open, or the review is switched off, one self-test pass runs everything still outstanding. Then `make secrets-history`, `make deploy` and graph refresh. A red self-test's fix amends the commit; the amended commit gets one review round of its own, then runs only its own change's self-tests plus the red ones. The fixes share the existing three attempts. Every red item of one pass still goes back together (ADR-0040 section 10), so a red table and red self-tests go back in one attempt, and a red table keeps the review from running on that commit, as before.

`report.md` states whether the invariant holds: the final commit was reviewed with no major open, or the review was switched off; and every self-test the whole change selects is green on the final commit, or was green on an earlier attempt and no later attempt's change selected it.

### 2. A rework attempt's own change (amends ADR-0027)

Each committed attempt records its commit in `state.json`, and each pass records `gates.self_tested_commit`. The first pass runs what the whole change, `head_start..commit`, selects. A later pass compares the commit the last pass ran on with the new amended commit, which an amend leaves no ancestor of, plus `git diff HEAD` and untracked files, and runs what that selects plus every self-test the whole change selects that is not yet green. One green earlier that nothing later selects keeps its record, marked `carried_from` the commit it ran on. A run-all path, an unmapped file, a map error, `commit_table_change`'s table edit and an empty diff still run everything. A previous commit or a diff that cannot be read runs everything too: missing data never selects nothing. The canary runs `--only` a set on such a pass only when every selection that chose it chose it scoped, and then over what runs now and each set that chose it; one that chose it unscoped, as a run-all whole change does, needs a full run, and a green `--only` run never counts as green where the whole change needs more than the set it named (case 65f). `agent-run self-tests --rework PREV..CUR --green NAMES` prints what such a pass runs.

### 3. The pass runs side by side

`run_self_test_pass` runs the selected self-tests at most `SELF_TEST_JOBS` (6) at once, never more than the host's cores less one, the longest first by `eta_history`, each through `run_self_test` on a worker thread. The green rule is unchanged: exit 0, the OK line and a count at or above the baseline. Only the supervising thread writes `state.json`. A red result stays red: nothing is run again to turn it green.

`agent-run-gate-test.sh --shard i/N` runs the groups part i of N owns: PLAN cut, in order, into N runs of about equal case counts. Its copy keeps only the function definitions of a group before its own, replays muted the groups in `SHARD_STATE` (03, whose stub bubblewrap paths later groups read; a FAIL there still fails the shard), runs group 19, the real-tree proof, in every shard, and counts the completion case only in the last part, so the parts' counts sum to a full run's. `SELF_TEST_SHARDS = {"agent-run": 3}` makes the runner run it as three parts and compare their summed count with its one baseline. Case 63z proves, for every N from 1 to 9, that the parts partition PLAN exactly, and 63a and 63b that each copy keeps every function it needs and that the counts sum. The canary reads `SELF_TEST_SHARDS` from the clone's runner and runs the same parts, each in its own clone with its own watcher, their reads merged, and case 07c checks that their counts sum to a full run's.

The paths a running self-test writes outside its own temp folder, and what was done with each:

| Path | Before | Now |
|---|---|---|
| `TMPDIR` | the host's one, from `tool_env`, for every self-test | each body gets its own `mkdtemp` under it, removed when it ends |
| `.prism/sessions/<id>/gates/self-test-<name>.log` | one per self-test | one per body: a shard writes `self-test-<name>-shard-<i>.log` |
| `state.json` | written after each self-test | written only by the supervising thread |
| `~/pw-e2e` | shared by e2e and the canary's nested e2e | unchanged: e2e only reads it, and its own case 18e compares its digest and mtimes, so no serial tail is needed |
| the canary's `$TMP/unpack.pack` | one file for every clone's preparation | one beside each clone |
| an agent-run shard's copy | none | its own `mktemp -d` under `TMPDIR` |
| caches under `HOME` (pip, npm, semgrep) | shared by the canary's side-by-side nested runs since ADR-0026 | unchanged |
| the host's loopback listeners, which the runner's agent-server probe reads for this user | every agent-run run's stub servers were named `opencode` or `codex`, so a sibling run's probe found them and refused to start | each run's fixtures' table probes for `<agent>-RUNTAG`, its own pid at a fixed width, and its stub servers carry that name, so no sibling's server and no real agent's can answer its probe |
| the host's process table, which `pgrep -f` and `pkill -f` read | the `sleep N.SEQ` markers were the same in every run, so one run counted, and killed, another's | each marker holds RUNTAG |
| when a run's snapshots are taken | a fixed `sleep 0.3`-`0.6` before a mid-run change assumed them taken; on a loaded host the change could land first and join the baseline | `until_running` waits until the planners are on record as running |

A network and pid namespace per self-test would hide the loopback and process rows instead, but this host cannot nest one: `kernel.apparmor_restrict_unprivileged_userns = 1`, and bubblewrap inside bubblewrap fails with "No permissions to create a new namespace". So the names are the isolation, and the canary's nested runs get it too, since they run the same scripts. The canary's verdict check also took only a red shard's last line as a verdict, since a green shard's `OK - N/N cases passed, shard i/k: ...` line ends with its groups: case 07d now holds both.

No self-test sits in a serial tail. The canary takes `--jobs N` and runs its nested bodies at most N at once, longest first; the runner passes `PEAK_TEST_BODIES - (width - 1)`. So at most `PEAK_TEST_BODIES` (11) self-test bodies run at once on this host: five top-level ones beside the canary, and the canary's six nested ones. Case 07a checks the canary's bound from its own start and end times.

### 4. The reviewer's own rating (amends ADR-0036)

A finding's severity is the reviewer's own rating. A word for minor (`minor`, `low`, `nit`, `info`, `trivial`, `suggestion`, in any case) is minor; no rating, a rating that is not text, or any other word is major, so it fails closed. A minor whose category `SEVERITY` derives major, or whose category is unknown, is marked `category_major`. Only open majors go back to the developer. Every minor is listed in report.md's `## Review`, with its marker, and in the ledger line's `review.minors` by id, category, path, line, state and marker, never its text. ADR-0036's rule that the reviewer's word can only raise a severity is replaced. Step 17 names every marked minor.

### 5. The review switched off at approval (amends ADR-0036)

`approve <id> prompt2` shows one random code and one added line, `Review ON. To approve with the review OFF type <code>-off`. The code alone approves with the review on, and the code with `-off` approves with it off. The screen stays at most 15 lines: where the added line would push it over, the file list folds to one line, and case 21ae holds that with 16 planners, 256 files and a 3-line summary. It is typed at the terminal only, never a flag: the Orchestrator composes the command the human runs, and an agent can compose an argv but cannot type at the human's terminal. The receipt gains a `review on|off` field under the same protection as its other fields, `RECEIPT_MAGIC` becomes `prism-receipt 3`, and a version 2 receipt reads as on. With it off, `implement` does not need the reviewer able to run, the record says `switched_off` with "review switched off by the human at approval", and `switched_off` is its own outcome, apart from `passed` and every other, in report.md, `status`, the ledger and Step 17. `accept` holds a `switched_off` record to the receipt approve recorded. The switch has the approval's own trust boundary: a process that can forge the approval's terminal can forge the switch, and no more (ADR-0023 section 3). This adds no new authentication. A reviewer is still required: `make init` still refuses `reviewer_agent "none"`.

### 6. Planning stops waiting for a slow planner (amends ADR-0025)

Once every other planner has ended, none is queued and at least one plan is usable, the one planner still running gets `PLANNER_GRACE_S` (300 s) more and is then stopped through `stop_runs`. Its status is `cut_off`, with `usable = false`, its real pid, times, exit, cost and partial stream kept, `cut_at` in `state.json`, `cut_off: true` in `meta.json`, and `cut_off` in the ledger. With no usable plan nothing is cut.

### 7. `status` and the ETA (amends ADR-0039)

The ETA counts a pass in the new order, the review before the self-tests, and counts the self-tests as one step whose parts, each shard one, run `SELF_TEST_JOBS` at a time, longest first. Several self-tests running at once are one step. A pass in progress counts the selection it recorded, which on a later attempt is the rework selection; a rework round still to come counts the whole change's, since its own change is not known until it commits. A review switched off is left out. A planner in its grace never shows its full timeout: its figure ends at `cut_at`.

A shard is timed by its own history key, each shard's seconds a sample, and a whole run from before the split counts as an even share of it; the start order and the ETA read that key for a shard and never a whole run's (case 65g).

### 8. A red make verify or make security after the commit goes back

The rule that a red `make verify` or `make security` after the commit is not fed back is replaced. Each is a red item like a red table or a red self-test: it goes back in the same attempt, with why its record is red and the end of its log, and if it is still red after the last attempt the cycle ends `red_gate`, never `ok`. Every part of that feedback that carries a log, each red shard and each red check its own, gets an even share of the one bound (ADR-0040 section 10, cases 65d and 65e). A red history scan or deploy is still not fed back.

### 9. The times after

The developer's sandbox cannot start the agent-run, orchestrator or canary self-tests, because bubblewrap does not nest there, and this cycle's own post-commit pass runs on the runner `implement` loaded, which is the old serial code. So the after below was measured by the Orchestrator on the host, with the command this section names, once the commit had landed.

**A prediction, not a measurement.** From the figures above, three agent-run parts of about 1624 / 3 = 541 s each, if time follows case counts, and the canary's nested set at six at a time, which its slowest part bounds, the pass at width 6 would take about 15 minutes uncontended: the canary's nested parts and clones take about 800 to 900 s, while the other five slots take the three top-level parts and the other 17. Eleven bodies on eight cores contend, and the third part holds the groups that run whole cycles, so its time is likely more than its share of cases. A contention factor of 2 would give about 30 minutes.

**The measurement.** Once the commit lands, the Orchestrator runs this on the host, from the repo root, and reports its last lines:

```sh
.venv/bin/python -I -B -S tools/prism/agent-run.py self-tests --run --time
```

It runs every self-test through the scheduler the gate stage uses, writes nothing to any session or the checkout, prints each body's seconds and `self-tests: wall time N s, B bodies, 6 at a time`, and keeps the logs in the folder it names on its first line, `${TMPDIR:-/tmp}/prism-self-tests-run.<random>`. If the wall time misses 35 minutes, the work is not done.

**The measured after,** on 2026-11-23, on this host (`nproc` 8, load average 0.69 at the start), with the session's commit plus the fix to the shared names, the waits and the canary's verdict check (section 3):

| | Before (session 20261121-224621-105651, commit 8f5a0b0) | After |
|---|---|---|
| A full pass | 4726 s, one at a time | 1570 s wall time, 6 at a time, at most 11 bodies at once |
| Longest bodies | canary 1752 s, agent-run 1624 s | agent-run part 3 1570 s, canary 1555 s, agent-run part 2 1180 s, part 1 682 s, e2e 612 s |
| Result | 19 green | 19 green: agent-run 531 + 514 + 528 = 1573 cases, canary 131 |

The three passes before that one took 1567 s, 1561 s and 1565 s, and each was red on one of the defects section 3's last three rows name, which this fix closes. agent-run's third part is the longest body, so a fourth part, or a better split of the second and third, is the next cut. The runner's later pass is recorded as usual in `state.json` and the ledger, and report.md gives its wall time, which Step 17 quotes. If the two differ by more than 20%, this ADR is not accepted; it is fixed in a follow-up commit.

## Consequences

- A review fix costs a hook, `make verify` and `make security`, never a self-test pass, and a self-test fix costs what its own change selects plus the red ones.
- The review runs on every commit before its self-tests, so a commit whose self-tests are red is still reviewed, and a red self-test's fix is reviewed again.
- A minor never goes back, so a declined minor no longer exists; a `decline` line is recorded and refused. A reviewer that leaves out its rating makes every finding major.
- The shard split is by case counts, not time; `SHARD_STATE` must name any group whose top-level state a later group reads, or a shard fails red, never green. A new group that does so must join it.
- The canary's cost now follows its slowest part, and its nested runs are bounded.
- A human can switch the review off for one session, and the record, the ledger and Step 17 say so; it never reads as passed.
- Reconsider the width and `PEAK_TEST_BODIES` on a host with other cores, and the shard count once the measured after is in.

## Alternatives considered

- Re-running a red self-test to turn it green: rejected, a red result is a real failure.
- A `--no-review` flag on approve: rejected, an agent can compose an argv but cannot type at the terminal.
- A cut with no grace, or a 600 s grace: rejected for 300 s, from the measured planner finishes.
- A full pass after every review round, marked `escalated` when a fix touches a run-all path: dropped once the review runs before the self-tests.
- A benchmark mode inside `agent-run-gate-test.sh`, or a case that asserts a wall time on the host: rejected, the measurement is the `--run` command above.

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

- `docs/ROADMAP.md` Session 1.46 (line 57); ADR-0023, ADR-0025, ADR-0026, ADR-0027, ADR-0029, ADR-0036, ADR-0039, ADR-0040.
- `tools/prism/agent-run.py`: `run_self_test_pass`, `schedule`, `test_runs`, `shard_record`, `selection_since`, `rework_selection`, `ground_finding`, `settle_review`, `switched_off_review`, `receipt_review`, `cut_straggler`, `pass_running`.
- `tools/prism/agent-run-gate-test.sh` groups 63 to 67, and `--shard`; `tools/prism/canary-gate-test.sh` cases 07a to 07c.
