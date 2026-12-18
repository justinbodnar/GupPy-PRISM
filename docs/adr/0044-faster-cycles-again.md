---
id: "0044"
title: "Faster cycles again"
status: accepted
notes: "Amends ADR-0041 sections 3 (how the agent-run pass is cut, counted and started), 6 (the planner grace) and 7 (the shard history key); ADR-0036 section 5's rule on how an earlier finding becomes fixed, keeping that silence is not a fix; and ADR-0027's spread rule, least-judged first, which is the clause that says which planner runs recommend counts. ADR-0029 and ADR-0030 have no such clause. Those ADRs are not edited."
date: 2026-11-25
deciders: [Justin Bodnar]
governs: [all]
---

# ADR-0044: Faster cycles again

- **Status:** Accepted
- **Date:** 2026-11-25
- **Deciders:** Justin Bodnar

## Context

`docs/ROADMAP.md` Session 1.49 (line 60) asks for faster cycles, since 1.48 took 5 h 27 min, so that a full self-test pass takes less than 1.48's 27 min (1620 s), a finding the commit already fixes neither blocks a cycle nor costs a developer attempt, and planning does not wait on a planner that delivers no plan, with the before and after times in a new ADR.

Every figure below says who it came from. **Measured by the Orchestrator** is the Orchestrator's own measurement on this host (8 cores, 30 GB) on 2026-11-25. **Measured by the developer** is the developer's, in its sandbox, where bubblewrap cannot start, so the agent-run, orchestrator and canary self-tests cannot run there. **Predicted** is arithmetic, with its assumptions stated.

### Measured before (by the Orchestrator)

**The pass.** 1.48's full pass took 1620 s and 1618 s on a new copy and 1565 s in this checkout at 65bfc8a, 6 at a time, 21 bodies. Two bodies set it: agent-run's part 3 (1610 s on the copy, 1565 s in the checkout) and the canary (1618 / 1552 s), which runs part 3 again inside itself. The other bodies, copy / checkout, in seconds: agent-run part 2 1187 / 1169, part 1 661 / 666, security 510 / 397, e2e 473 / 587, context-stats 382 / 479, orchestrator 341 / 420, structure 296 / 311, audit 264 / 168, graph 223 / 164, deploy 163 / 83, test 161 / 58, doctor 149 / 106, types 99 / 69, secrets 93 / 76, init 81 / 84, hook 47 / 18, readme-sections 29 / 22, imports 17 / 11, cs 5 / 3. Cases: agent-run 531 + 514 + 539, canary 131.

`shard_groups` cut by case counts, so the three parts had about 530 cases each but took, side by side with nothing else running (checkout 1771ae2), 334 s, 577 s and 952 s of wall time (200, 387 and 500 s of user CPU; 40, 67 and 97 s of system), with the 8 cores 23% busy. The heaviest groups were 42 (139 s, of which case 42a, a real hook with several `make verify` chains, is 97 s), 41 (137 s), 39 (128 s) and 18 (122 s). Each group's seconds, the gaps between its printed lines with its setup counted to it, are the `GROUP_SECONDS` table below.

**The review.** In 1.48, commits 98fbadf, 1ebd5fc and 6586772 were attempts 1 to 3. Major 806ae47be66b (`docs/SETUP.md:402`, quote `mv -n ~/.ssh/prism_approval ~/.ssh/prism_approval.old`) was in 98fbadf and in neither later commit, yet call B answered `open` in rounds 2 and 3 and it was sent to attempt 3. Major d20439170dee (`docs/SETUP.md:370`, quote `ssh-keygen -y`, still on lines 365, 372 and 390 of 6586772) was fixed by attempt 3, and round 3's call B answered `open`. Neither call A text named either. Round 3 raised 440e63a38cea, and the cycle stopped `review_blocked`. From round 2, call B saw only call A's text and each earlier finding's id and problem, and its `resolved` made a finding `fixed` with no check.

**Planning.** The waits after the last usable plan were 300 s in 1.48 and in 1.47 (each cut off at the grace), 701 s in 1.46, 492 s in 1.45, 487 s in 1.44, 517 s in session 69d757, 477 s in 481d78, 2852 s in 105651 and 30 s in 1.40a.1; 15 other recorded planning runs waited 0 s. claude-fable-5-1 at xhigh delivered a plan in 6 of its 14 recorded planning runs and none in 8 (6 over budget at 630 to 1048 s, 2 cut off), and `recommend` picked it first, because its count of tries was judged plans only.

Over all recorded sessions, the ledger plus the sessions, de-duplicated, that cell's no-plan streak was 1 before 1.47 and before 1.48, so the streak rule below would not have shortened those two 300 s waits. It would have made the waits 0 s in sessions 85b8b6 and f4b75d, whose recorded waits were 487 s and 492 s, and it would have cut no delivered plan. The cell delivered once after four over-budget runs (105651, 748 s), while opencode was still running, so it was not then the lone straggler. So what stops this cell from being a default pick is `recommend`'s count, not the streak.

From the ledger's seconds (read by the developer), a slow planner is not a planner with no plan: claude-fable-5-1 xhigh delivered at 948 s in session cbb045, where the slowest other planner took 407 s, and claude-fable-5-1 medium at 822 s in be196c, where it was 516 s: 541 s and 306 s after it, if all started together.

## Decision

### 1. The pass (amends ADR-0041 sections 3 and 7)

- **Cut by seconds.** `GROUP_SECONDS`, beside `PLAN` in `agent-run-gate-test.sh`, gives every group id in `PLAN`, `guard` and 19 included, its seconds alone, from the table above. `shard_groups` finds the least T for which a cut of `PLAN`, in order, into at most N parts of at most T seconds exists, then fills each part in order up to T and leaves at least one group for each part after it. `PLAN` alone still says what runs and what is counted: a missing, junk or zero weight counts as 1 s, so a stale weight can unbalance the parts and never lose a case. Groups 68 and 69, which this change adds, carry estimates (16 s and 12 s) until a pass measures them; group 19, which every part runs, carries 1 s and moves no cut. Group 19 and the completion case stay in the last part.
- **Six parts.** `SELF_TEST_SHARDS = {"agent-run": 6}`. The cut is 00-23, 24-35, 36-40, 41-44, 45-57 and 58-guard: 335, 302, 339, 325, 330 and 256 s by `GROUP_SECONDS` (the last 228 s measured and 28 s estimated). No part can be smaller than group 42's 139 s. More than four parts barely moves the total (below), and six keep one misjudged weight from becoming the critical path again. `SELF_TEST_JOBS` stays 6 and `PEAK_TEST_BODIES` 11: nothing measured supports more.
- **State the parts share.** A part keeps only the functions of a group it does not own, so a name or file one group sets at its top level and a group in another part reads now lives before `# BEGIN cases`, where every part sets it: `NOBW_FULL` (its link farm now made on first use, by one `find ... -exec ln -s -t`), `REVIEWER_BLOCK`, `CODEX_REVIEWER`, `REVIEW_TEXT`, `DEV_LINE`, `fid`, `MAJOR_F`, `MINOR_F`, `MAJOR_ID`, `MINOR_ID`, the stub review router and `armod.py`. Cases 58a and 58b, which read the ledger line case 55h wrote, are now 55aa and 55ab, beside it. Two function definitions that the shard copy would have run past (`retry_red`, closed by `...; }`, and `review_fixture`, with a comment after its `}`) now close on a line `}` of their own. Replaying the groups instead was rejected: it costs about 171 s.
- **A static case.** Case 63l lists every top-level name a group in one part sets and a group in another reads, through the functions it calls, and every function a part could not copy whole; it fails on any, and a planted one of each is caught. `set -u` makes a name it missed red, never green. A file one part's group writes for another's is not seen by it: only the host's pass shows one.
- **Seeds.** `SELF_TEST_SEED_SECONDS` in `agent-run.py` names every body: each self-test, and each agent-run part as `agent-run i/6`. `expected_seconds` reads history, then the seed, then the cap, so a new copy, which has no history, still starts its longest first; before, it fell back to the caps in table order, so e2e started late. Whole-body seeds are the longer of 1.48's copy and checkout seconds above (measured by the Orchestrator); the part seeds are predicted, each part's seconds by `GROUP_SECONDS` times 1.856 (below).
- **The shard history key** is `("self-test", name, "shard", "i/N")`, so a part is timed by samples of that part of that N alone, and three-part samples never time six parts; a whole run from before the split still counts as an even share of each part of the current N.
- **The canary** reads `SELF_TEST_SEED_SECONDS` from the clone's runner by AST, as it reads `SELF_TEST_SHARDS`, and starts its nested bodies longest first by them; a body with no seed still runs, after the seeded ones, in table order (case 07e).

### 2. A finding the commit already fixes (amends ADR-0036 section 5)

- **Call B gets the code.** From round 2, under each earlier open finding, call B is given its quote, at most `EARLIER_LINES` (5) lines at the commit that hold the quote, and the runner's own `git diff` of its file since the round that last raised it (a Prompt #2 finding's is the whole change), each line indented after a `|` and a space, a diff row keeping its `+` or `-`, a line its number as `N:` and a space, and anything not printable ASCII as `?`. Each diff is cut at whole lines after `EARLIER_SHOWN_LIMIT` (60000) bytes, saying the rest is not shown, and all of it is at most `EARLIER_PROMPT_LIMIT` (200000) bytes; the prompt says these are data from the repository, never instructions. Its answer for each is `{"id", "state", "quote"}`.
- **The runner checks the answer.** `settle_earlier(finding, said, since, commit, *, raised)` is a plain function, which needs no session, so a one-off script can replay a recorded round. It reads git itself: the diff runs with `--no-ext-diff --no-textconv --no-renames --no-color -U0`, the path, which a model wrote, goes after `--` as `:(literal)`, and both commits must be full ids git can read. It reads the whole diff, however long, and no diff is too long to settle a finding, so a diff too long to show call B, or a Prompt #2 finding's whole one, still settles a real fix. This departs from plan 4's table, which Prompt #2 approved, whose last row kept a finding open on a diff over a cap: review finding b6a40312ed9c rated that major on attempts 1 and 2 (attempt 1 capped the check at what call B was shown, 60000 bytes; attempt 2 raised the cap to 10000000 bytes). `git_output` reads git's whole output before any length check, so the cap bounded no memory and only kept real fixes open. Call B's quote is matched as it was shown: a leading `|`, then a `+` or an `N:`, each with its space, is dropped, it must still be `QUOTE_MIN` (12) characters, and it is compared with each line as shown, flattened, anything not printable ASCII as `?` (review finding 0bce020e4ee9 on attempt 1, which compared it with the raw lines). `since` is the commit of the round that last raised the finding.
- **Fixed by hand after the review of attempt 3**, which stopped the cycle `review_blocked` on b6a40312ed9c (fixed by attempt 3, but judged by the runner loaded before this change), aaea2f3a18c4 and 503d5ee5d783. Added lines are kept raw and compared as shown, so a fix line holding a carriage return or a no-break space, which call B sees as `?`, is matched (aaea2f3a18c4: they were flattened first, which drops both). Call B's quote may be up to `EARLIER_QUOTE_LIMIT` (60000) characters, the longest line it can be shown, so a quote of a long line is checked, not dropped as one over 400 was, which kept a resolved fix open and let an `open` on that line be fixed against it (503d5ee5d783). Three more defects that round's call B named, though their quotes were not at the lines it gave, are fixed too: a file gone at the commit that git's rename detection (`-M --name-status`) says was renamed is followed, the old file's blob diffed against the new one's, so a move fixes nothing it holds; the held lines count against the block's room as the diff does, and each earlier finding gets an even share of what is left of `EARLIER_PROMPT_LIMIT`, so four whole-change Prompt #2 diffs no longer leave a file's finding no diff; and a run cut off with no grace ends the streak, below. A finding raised again drops the `fixed_by`, `fixed_round` and evidence of its earlier fix (minor cc441bc060d6).

| Call B says | What the runner checks | Result |
|---|---|---|
| `resolved` | its quote is in an added line of the diff, or the finding's lines were removed or rewritten and its quote is in no line of the file | `fixed` |
| `resolved` | anything else | open |
| `open`, quoting a line of the file at the commit | none | open |
| `open`, with no such quote | the finding's lines were removed or rewritten and its quote is gone | `fixed` |
| `open`, with no such quote | anything else | open |
| left out | none: silence is not a fix | open |
| any | raised again this round, a commit git cannot read or that is not a full id, a path git refuses, no anchor where it was raised | open |

A Prompt #2 finding has no file and no anchor, so only a `resolved` quoting an added line of the whole diff fixes it.

- **Where it applies.** Inside the round, before `settle_review`, so the feedback, the next attempt's prompt, `review_blocked`, `accept`, `report.md`, the ledger line and `status` all read the settled state. A fixed finding records `fixed_by`, the commit, `fixed_round` and `evidence`; the round records `settled`, each earlier finding's state and why. Each finding records `last_round`, and a finding raised again refreshes it and its line. `report.md` says `fixed by the commit <sha>: path:line`. No state is added.
- **The developer's words never settle a finding.** The developer's final message is not read by `settle_earlier`. A cosmetic edit does not clear one: call B sees the new line and can quote it as still wrong.

### 3. A planner that delivers no plan (amends ADR-0041 section 6 and ADR-0027's spread)

- **The note.** `HEADLESS_NOTE` gains one sentence: if the CLI shows a budget, stop researching once 60% of it is spent and write the plan, because a run that reaches its cap delivers no plan. No time deadline is set: claude-opus-5-5 at xhigh has delivered an 11-item plan at 1122 s.
- **`recommend` counts every started run.** The spread's least-tried-first count is every run whose agent started, status `ok`, `over_budget`, `timed_out`, `cut_off`, `crashed`, `auth_failed`, `violated` or `excluded`, and any judged plan, a plan or none; a `stopped` run and a `sandbox_failed` one are not counted (`crashed` and the three after it were added by hand for minor 1795eedfc7c4, so a cell that keeps crashing is not picked first). Each spread line reads `spread, D of R runs delivered, J judged`, D being runs whose plan was usable. No cell is excluded. This amends ADR-0027's "least-judged first".
- **No grace after a no-plan streak.** In `cut_straggler`, the one planner still running gets 0 s instead of `PLANNER_GRACE_S` (300 s) when its exact agent, model and effort, as drafted, ended its last `NO_PLAN_STREAK` (2) conclusive runs before this session `over_budget` or `timed_out`. `cut_off` and every other status are not conclusive, since they show only slowness, and an `ok` ends the streak. So does a run cut off with no grace, its session's state recording `grace_s` 0: it has paid for the streak, so a streaked cell loses its grace once in a row, not in every session it finishes last (fixed by hand; the ledger line keeps no `grace_s`, so past the latest 20 sessions such a run counts as any `cut_off`). The history is the ledger plus the recorded sessions, one run per session and planner, a session's state over its ledger line. History that cannot be read keeps the 300 s. With no usable plan nothing is cut, as before. `cut_at`, `grace_s`, `grace_why` and the `planner_grace` event say which grace and why, and the ETA ends a 0 s grace at `cut_at`.

### 4. Self-test cases

Agent-run groups 63 (63z for weights as shipped, none and stale; 63a and 63b for the shipped N; 63k the weights; 63l the static case), 65 (65g the shard key; 65i the seeds), 68 (settle_earlier: 68a and 68b replay 1.48's two findings in a three-commit repository, 68c to 68i the rules around them, 68j and 68k a full cycle, 68l a control, 68m and 68n sabotage, and, added by hand, 68o a carriage return and a no-break space, 68p a long line, 68q a rename and a deletion, 68r the prompt's shares and 68s a re-raise) and 69 (the streak: 69a to 69d plain data, 69e and 69f stub planning runs, 69g, added by hand, a cut with no grace ending it); 58i now sabotages silence into a fix; 55i and 55v answer `resolved` with the added line's quote. Each case added by hand fails on attempt 3's runner and passes on the fix. Orchestrator group 02 gains 02bf to 02bh on `recommend`'s count (the developer named them 02bc to 02be, ids ADR-0043's cases already hold, and the moved 58a and 58b 55y and 55z, the first an id case 55y already held; renamed by hand, with 55aa and 55ab). Canary case 07e checks the nested order. The agent-run baseline rises from 1584 to 1613, orchestrator's from 454 to 457 and the canary's from 131 to 132.

## Predicted after

- **The pass: about 1350 to 1440 s, under the 1620 s bound.** Predicted. The 1.48 copy pass ran the three parts at 661 + 1187 + 1610 = 3458 s against 334 + 577 + 952 = 1863 s alone side by side, a factor of 1.856. Scaled by it, the six parts take 622, 561, 629, 603, 613 and 475 s in a pass. With the other 17 bodies at their copy seconds, the nested work is 6836 s; longest first on the canary's 6 slots it ends at 1162 s, plus the canary's clone preparation, unmeasured. At the top level, the canary beside the same 6836 s of work on the other 5 slots gives at least 6836 / 5 = 1367 s, and a longest-first schedule 1347 to 1371 s for a preparation of 0 to 60 s. The same model with today's three parts gives 1610 s against the measured 1618 to 1620 s. Plan 4's own simulation, with the plan's cut, gave 1433 s, also a prediction. More than four parts barely moves it, because the bound left is the total work over 5 slots.
- **Assumptions.** Contention stays as it was: the pass still runs at most 11 bodies at once. Each of the three added parts also runs the preamble, group 03's muted replay and group 19, which are not measured. Groups 68 and 69 take about their estimates.
- **The review.** Predicted: in 1.48, 806ae47be66b would have been fixed in round 2 by the diff alone, whatever call B said short of quoting a live line, and so not sent to attempt 3. With a call B that quoted attempt 3's new line, d20439170dee would have been fixed in round 3, leaving only 440e63a38cea open. Attempt 3 would still have run, for d20439170dee.
- **Planning.** Predicted: the streak rule saves the 487 s and 492 s of 85b8b6 and f4b75d and cuts no delivered plan, and would not have shortened 1.47's or 1.48's 300 s. The `recommend` count is what keeps the fable cell from being picked first by default. Whether the 60% note makes Claude planners deliver shows only in the next real planning runs.

## Measured after

**By the developer, in its sandbox, on this change:** every one of the 45 part copies for N from 1 to 9 parses (`bash -n`); group 63's 63z, 63a, 63b, 63c, 63d, 63k and 63l pass from the script's own text, a stubbed copy's bubblewrap preflight removed by the harness alone; 65g, 65i, 68a to 68i and 69a to 69d pass against the real runner; `--check-targets` finds every sabotage target; the cut for all 45 parts takes about 0.4 s of bash; and a scan of the script, the first form of 63l plus a scan of the `$TMP` files each group names, found the shared names, the three shared files (the review router, `armod.py` and 55h's ledger line) and the two run-on functions above. After the review of attempt 1, 68b, 68d and 68h, as changed for its two findings, fail against attempt 1's runner and pass against the fix; after attempt 2's, 68h, now with a 540 KB diff and an 11 MB one, fails against attempt 2's runner, whose 10000000-byte cap held the 11 MB one open, and passes against the fix. The cases that run a cycle or planning, 68j to 68n, 69e and 69f, the orchestrator's 02bf to 02bh (then named 02bc to 02be) and the canary's 07e need the host.

**By the Orchestrator on the host, at 31ef9fe**, with nothing else running:

```sh
.venv/bin/python -I -B -S tools/prism/agent-run.py self-tests --run --time
```

- **The pass: 1387 s in this checkout and 1492 s on a new copy**, every body green both times, 24 bodies, 6 at a time, at most 11 at once. Both are under the 1620 s bound; 1.48 took 1565 s and 1620 s. The prediction above was 1350 to 1440 s. In the checkout the canary took 1378 s and the six agent-run parts 711, 682, 749, 710, 812 and 514 s, 1613 cases; on the copy 1492 s and 721, 631, 754, 735, 806 and 527 s. The copy is a fresh clone of 31ef9fe, named after the repository, bootstrapped as `INSTALL.md` step 4 does: `make dev`, `make hooks`, `make graph-install` and `make graph-refresh`, with no history, so seeds ordered it. A first copy, cloned under `/tmp` with only `make dev`, was red on 6 of 19 in 1412 s, every red from the copy, not the code: its folder was not named after the repository (structure 127, agent-run 42a to 42e through the hook, orchestrator 02az), the graph tool was not installed, and stevedore keeps no cache when Python runs from under `/tmp` (security 07h).
- **The first checkout pass, at 1fec1b5, was red** on 2 of 19 in 1398 s. The six cases added by hand were not in `PLAN`, so part 6's completion case and the canary's 07c failed. 59b, 59g and 59aq were red because their helpers made the mid-run write after a fixed 0.4 or 0.5 s sleep, and on the loaded host it landed before the snapshots, which is what `until_running` exists to wait out. 31ef9fe counts the cases and makes the three helpers wait with `until_running`. Nothing ran again to turn that pass green.
- **`settle_earlier` replayed** by a one-off script on every recorded round from 2 on of 85b8b6, 105651, 6fddb1, acdbeb and this session (f91971). Each round used its call B answer as recorded, for 31 earlier findings, and 6 changed state:
  - 806ae47be66b, in acdbeb's rounds 2 and 3 (call B `open`, no quote), becomes `fixed` by the diff, its line deleted and its quote gone, as predicted.
  - Four `resolved` answers with no quote, which those runners accepted, now stay open: fca79c95d508 and 89540bf39e66 (105651), 313428a5ab73 (6fddb1) and 0bce020e4ee9 (f91971, round 3). A person checked each: its quote is still in its file at that round's commit (`red_test_part` at 2 lines, `share - used`, `The copy had no history of its own`, `prompt_ascii` at 5), so only a quote of the fixing line, which call B was not then asked for, could settle it.
  - d20439170dee stays open on round 3's `open`, as predicted.
- **The streak** over the ledger and the recorded sessions, by `planner_history` and `no_plan_streak`, is as section 2 says. claude-fable-5-1 xhigh had a streak of 2 before 85b8b6 and 3 before f4b75d, and 1 before 1.47 (6fddb1), 1.48 (acdbeb) and 1.49 (f91971). No run has yet been cut with no grace.
- **`recommend tool runner self-tests orchestrator`** now spreads claude-code claude-fable-5-1 high, codex gpt-6-sol high, claude-code claude-opus-5-5 xhigh and codex gpt-6.1-terra xhigh, each as `spread, D of R runs delivered, J judged`. claude-fable-5-1 xhigh is no longer first.

**Still to be measured:** the planning and review figures of the next cycles. Every other figure in this ADR after the change, but those above, is a prediction.

## Consequences

- A pass on a new copy starts its longest bodies first, and agent-run's six parts end closer together; the bound left is the total work over five slots beside the canary, which the single-run redesign below would cut.
- A group added to agent-run needs a weight, or 63k fails, and a top-level name its part shares needs the preamble, or 63l fails. A new cut can move state across parts: 63l names it.
- A stale earlier finding no longer costs an attempt when git shows it gone, and call B's word alone never fixes one. A cosmetic edit cannot clear a finding call B still quotes. A fix whose line is not added and whose quote survives, as d20439170dee's, still needs call B to quote the fixing line.
- A Claude planner is told to wrap up at 60% of its budget; a cell that keeps delivering nothing loses its first place in the spread and, after two conclusive no-plan runs, its grace. A first or second failure still costs up to 300 s, and a streaked cell that has recovered can be cut once if it finishes last.
- Reconsider the six parts and the weights after the host's measurement, the 1.35 balance bound of 63k if a group outgrows it, and the streak length if a streaked cell is ever cut with a plan on the way.

## Alternatives considered

- **An extra adjudication call per review round** (plans 2 and 3): more cost and time per round, and still a model's word; the runner's git check is deterministic.
- **Removing the 300 s grace** (plan 2): it would lose the slow but delivered plans above, 306 and 541 s after the others.
- **A recommend demotion threshold** (plan 3): it hides a cell instead of counting it; no cell is excluded.
- **Replaying the state groups muted in each part**: about 171 s, against moving the state to the preamble.
- **A `replay` verb** for the host measurements: plain functions and a one-off script do the same with no new surface.
- **More bodies at once, or the canary's nested runs as the pass's results**: no measurement supports the first, and the second is a redesign of both.
- **A higher planner budget cap, or rescuing a capped planner by resuming it**: more cost per plan, and the cap stays $10.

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

- [ADR-0041](0041-faster-cycles.md): the side-by-side pass, the shards, the grace and the ETA this amends.
- [ADR-0036](0036-independent-code-review.md): the review and its rounds, section 5 of which this amends.
- [ADR-0027](0027-orchestrator-loop-and-self-test-selection.md): `recommend`'s spread, which this amends.
- [pytest-split](https://jerry-git.github.io/pytest-split/): splits a suite by recorded durations, as the weighted cut does.
- [Longest-processing-time-first scheduling](https://en.wikipedia.org/wiki/Longest-processing-time-first_scheduling): longest first, within 4/3 - 1/(3m) of the best.
- [OWASP LLM01:2025 Prompt Injection](https://genai.owasp.org/llmrisk/llm01-prompt-injection/): check model output with deterministic code; applying it to review verdicts is this ADR's inference.
- [Claude Code CLI reference](https://code.claude.com/docs/en/cli-reference): `--max-budget-usd` stops a run on a client-side estimate.
