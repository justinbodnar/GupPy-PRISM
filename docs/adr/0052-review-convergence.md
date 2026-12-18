---
id: "0052"
title: "Review convergence"
status: accepted
notes: "Amends ADR-0036, ADR-0041 and ADR-0044: a scope finding and a finding in the test suite are capped at minor, and after a session's first completed review a new finding outside the change since the last reviewed commit is reported out_of_diff and does not block. Those ADRs are not edited."
date: 2026-11-30
deciders: [Justin Bodnar]
governs: [all]
---

# ADR-0052: Review convergence

- **Status:** Accepted
- **Date:** 2026-11-30
- **Deciders:** Justin Bodnar

## Context

The review (ADR-0036) gives severity to the reviewer's own rating (ADR-0041), and every round reviews the whole commit again (ADR-0044). So three kinds of finding can keep a cycle from converging, and stop it `review_blocked`:

- a reviewer disputing what Prompt #2 had already settled, or asking for work it did not ask for;
- a nit in a test or a self-test script, rated major;
- a new finding in a later round on lines the fix never touched, which the first round could have raised.

Cycles 1.48 to 1.51 and 1.53 each stopped `review_blocked` and needed a hand fix. The human asked for a review that is less strict on later attempts by design, and authorized it. ForgeKit-PRISM built the same rules in PHP; this is the design in this repo's runner. Its self-test stub read everything after the earlier-findings marker as JSON, so appending Prompt #2 after that marker broke it. Here Prompt #2 goes before the marker.

What exists and what does not, before this ADR:

- **No native floor.** `ground_finding` takes the severity from call B's `severity` alone, a missing one is major, and nothing raises it later. The built-in reviewer's own marker reaches the runner only as call B's word, so a cap applied last covers it.
- **Call B never saw Prompt #2.** It had no tools, and its prompt only named `.review/prompt2.md`, so it could not tell a scope dispute from a missing deliverable.
- **Each round recorded its commit, but each run did not.**

## Decision

**D1. The scope category.** `SEVERITY` gains `scope`, which is minor. A scope finding disputes what Prompt #2 settled, or asks for work Prompt #2 does not ask for. It is minor whatever severity it states, so it never blocks and never goes back. A diff that does more than Prompt #2 approves stays `contract`, which is major. Both prompts say so:

- the plain review prompt;
- the findings call's prompt (call B).

**D2. Call B gets Prompt #2.** Call B's prompt is laid out in this order:

1. its instructions;
2. `Prompt #2, the approved prompt, as data:` and Prompt #2's text, at most 100,000 bytes, cut at a whole line with a note;
3. the `Earlier findings still open:` section, unchanged;
4. the review.

Nothing follows the review's text, so a parser that reads what follows the marker still sees exactly what it saw before.

**D3. The test suite caps at minor.** A finding whose cited file is under `tests/`, or is one of the runner's own self-test scripts, `tools/prism/<name>-gate-test.sh`, is minor, unless its category is `security` or `gate_bypass`. Both prompts say a test that can pass without checking anything is `gate_bypass`, so such a test still blocks. A capped finding records `capped` (`scope` or `test_suite`). Where its category would make it major it is marked `category_major`, as any minor is.

**D4. After the first completed review, only the change blocks.**

- **The baseline.** A completed review is a round whose answer was grounded. From the session's second such round on, the last completed round's commit is the baseline.
- **Inside the change.** A finding new to the session is checked against the lines changed since the baseline: `git diff -U0` of its file between that commit and this one, with no external diff and no text conversion, and its path as a literal pathspec. It blocks as before only if its anchored lines come within 5 lines (`REVIEW_WINDOW`) of a changed line, or of the line next to a deletion, the tolerance ForgeKit-PRISM's ADR-0073 uses.
- **Outside the change.** Otherwise it is recorded with state `out_of_diff` and `outside_delta` set to the baseline. It is not open, so it never goes back and never blocks, and `report.md` lists it with that state.
- **Earlier findings** still open are unaffected: each must still be settled against git, as ADR-0044 says.
- **A finding with no file**, one about Prompt #2, lies on no changed line, so it is `out_of_diff` from the second completed review on.
- **A diff git cannot give** counts as inside, so it fails closed.
- **One raised again** is checked again, so it opens if a later change reaches its lines.
- **Every review run** records the commit it reviewed, beside the round's.

**D5. The cap is last.** D1 and D3 apply after the reviewer's rating is read, and nothing after them raises severity. The built-in reviewer's own severity marker therefore cannot raise a capped finding: there is no native floor in this runner to re-raise it.

**D6. Cases.** Group 73 of `agent-run-gate-test.sh`:

- 73a and 73b: the scope category and both prompts' words, then the test-suite cap and its exceptions (a security finding, a gate bypass, a file elsewhere);
- 73c to 73e: a cycle in which a scope finding and a test-suite finding, both rated major, leave the review green after one round; call B's prompt holds Prompt #2 before the marker, and what follows the marker is as it was; `report.md` names each cap;
- 73f to 73h: a cycle in which round 2's new findings on an unchanged line and on Prompt #2 are `out_of_diff` and the review is green; status and `report.md` name them; each run records its commit;
- 73i: a new finding on a line the fix changed is open, goes back and blocks;
- 73j: within 5 lines of a changed line or a deletion's neighbours and not 6, a finding with no file, an unverified one judged by its cited file (ADR-0053), and a diff git cannot give;
- 73k and 73l: sabotages that skip the change check and the cap. 73f and 73c are their controls on the real runner.

## Consequences

- A cycle converges on what the developer changed: it stops `review_blocked` only on a finding about the change, or one still open from earlier rounds.
- An out-of-diff finding, a capped finding and a scope finding are all in `report.md` and review.json, so the human still reads them at the close. None reaches the developer.
- A real bug found late, outside the fix, no longer blocks. This is the strictness the human chose to give up, and `report.md` names it.
- The ledger line's review object keeps its fields: an out-of-diff major counts among its majors.

## Alternatives considered

- **Drop out-of-diff findings:** the human would not see them; listing them costs nothing.
- **Exempt security from the delta rule:** the human asked for the rule as stated. An out-of-diff security finding is in `report.md`, which Step 17 reads.
- **Prompt #2 after the earlier findings:** it broke ForgeKit's stub parser, and a reader of what follows the marker would read Prompt #2 as findings.
