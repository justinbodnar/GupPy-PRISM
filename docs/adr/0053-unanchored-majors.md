---
id: "0053"
title: "Unanchored majors stay open"
status: accepted
notes: "Amends ADR-0036 and ADR-0041, under which a finding the runner cannot anchor is dropped: a major one is now kept open as unverified, and blocks. Those ADRs are not edited."
date: 2026-11-30
deciders: [Justin Bodnar]
governs: [all]
---

# ADR-0053: Unanchored majors stay open

- **Status:** Accepted
- **Date:** 2026-11-30
- **Deciders:** Justin Bodnar

## Context

A finding counts only when its quote is at the path and line it names at the commit, or in Prompt #2 (ADR-0036). Anything else is dropped and counted. That is fail-open for a major. A real bug is lost when call B quotes a line with a non-ASCII character, misnumbers a line, or gives no quote, and the review can go green with a major the reviewer raised. ForgeKit-PRISM keeps such a major open instead; this is that design in this repo's runner. This runner synthesizes no finding: every finding comes from call B's list. So "a synthesized finding is never promoted" holds by construction, and nothing here creates one.

## Decision

**D1. Kept as unverified.**

- **Which findings.** A finding with a readable problem and category is kept open and blocks as a major when two things hold:
  - its severity is major after ADR-0052's caps;
  - the runner cannot anchor it, because its quote is missing, not printable ASCII or the wrong length, or is not at the path and line it names, or, with no path, not in Prompt #2, or because its path or line is not a file and a line.
- **What it records.** It records `unverified` with the reason, keeps the cited path and line as given, and its quote as printable ASCII. A cited path the runner cannot use (absolute, with `..` or an empty part, or under `.git` or `.review`) is never kept or echoed: the finding records `path_unusable` and reads `(no usable path)`. It is fed back like any open major, marked `unverified`. A finding that is not an object, or whose problem or category cannot be read, is still dropped, and so is an unanchored minor. Each is counted, as before.
- **One problem is one major.** A new unverified finding within 5 lines (`REVIEW_WINDOW`) of an open major in the same cited file is that major's problem. It is dropped and counted as `one problem, one major: the open major <id> is there`, so a misquoted copy of an anchored major never costs a second fix.

**D2. ADR-0052's exemptions follow the cited file.**

- **The caps.** The test-suite cap and the scope category apply as for an anchored finding, by the path the finding cites. A capped unanchored finding is minor, so it is dropped as before.
- **The change.** From a session's second completed review on, an unverified finding new to the session is `out_of_diff` only when its cited path is a file at the commit, unchanged since the last reviewed commit. Its cited line never counts. One with no usable file stays open and blocks, as it fails closed.

**D3. Settling one.** It was never anchored, so no line of git can hold it open, and the "line changed and quote gone" evidence of ADR-0044 cannot fix it.

- **Raised again, or held open by call B:** it stays open.
- **A later review no longer raises it:** it is `fixed`, with `a later review no longer raises it, and it was never anchored`. This holds when call B leaves it out or marks it resolved.
- **Call B quotes an added line of its cited file's diff:** it is `fixed` with that line as its evidence.
- **The developer changes nothing:** no later review runs, so it stays open, and the cycle stops `review_blocked`.

This is ForgeKit-PRISM's ADR-0074 rule, and it keeps a made-up major from blocking every later round.

**D4. Synthesized findings are never promoted.** Only an item of call B's `findings` list can become a finding, unverified or not.

**D5. Cases.** Group 74 of `agent-run-gate-test.sh`:

- 74a: each way a major cannot be anchored keeps it open as unverified;
- 74b: an unanchored minor, one capped by the file it cites, and one capped as scope are still dropped; a gate bypass in a test file is kept; a malformed one is dropped;
- 74c and 74d: in a cycle an unverified major goes back, says so, and blocks, and `report.md` says why;
- 74e: one settled by an added line of its file;
- 74f: later in a cycle, one on the changed file or with no file goes back, and one on an unchanged file is `out_of_diff`;
- 74g and 74h: a control, and a sabotage that drops it again;
- 74i and 74j: one that a later review no longer raises is resolved; raised again or held open by call B, it stays open;
- 74k: a path the runner cannot use reads `(no usable path)`, never the path;
- 74l to 74n: a control for one problem, one major, and sabotages that count a twin twice and hold a dropped one open.

Older cases 54c, 54i and 58h now expect the unanchored twins of an open major dropped as one problem, and 54i counts what is still dropped.

## Consequences

- A reviewer's major is never lost to a bad quote. The cost is a block on a major the runner could not check, which the developer is sent and the human reads, marked `unverified`, in `report.md`.
- A made-up major costs the developer one attempt. If the next review no longer raises it, it is resolved; if the developer changes nothing, it stops the cycle `review_blocked`. ADR-0052's change rule keeps one raised later, in an unchanged file, from blocking at all.
- A real major whose quote stays wrong, and which a later review does not raise again, is resolved without proof. This is the price of convergence the human chose, as in ForgeKit-PRISM.

## Alternatives considered

- **Keep dropping, and only count:** the review would stay fail-open for a major.
- **Keep unanchored minors too:** a minor never blocks, so keeping it adds noise and no safety.
