---
id: "0051"
title: "The developer's attempt cap"
status: accepted
notes: "Amends ADR-0026, ADR-0030 F1 and ADR-0045 D9, which fix three attempts in all: the cap is now the table's [developer] max_attempts, 1 to 5, default 3, bound at draft-prompt2; this repo sets 5. Those ADRs are not edited."
date: 2026-11-30
deciders: [Justin Bodnar]
governs: [all]
---

# ADR-0051: The developer's attempt cap

- **Status:** Accepted
- **Date:** 2026-11-30
- **Deciders:** Justin Bodnar

## Context

A cycle gives the developer `MAX_ATTEMPTS` (3) rounds in all: the first run plus two feedbacks of a red hook, a red gate after the commit or an open major from the review (ADR-0026, ADR-0030 F1, ADR-0041). ADR-0045 D9 kept it at 3. Several cycles since, 1.46, 1.48 to 1.51 and 1.53, stopped `red_gate` or `review_blocked` with their rounds spent, and each stop cost a hand fix in the Orchestrator's session. The human asked for the cap to be the table's to set, bound per session and shown before approval, and set to 5 here. ForgeKit-PRISM built the same thing in PHP; this is the design in this repo's runner.

## Decision

**D1. The key.** `[developer]` in `tools/prism/agents.toml` takes an optional `max_attempts`, an integer from 1 to 5. A missing key means 3, `MAX_ATTEMPTS`, so a copy's table without it behaves as before. A float, a boolean, a string or a value outside 1 to 5 is refused by the strict reader, as any bad key is. `[judge]` and `[reviewer]` refuse it as an unsupported key. This repo sets `max_attempts = 5`.

**D2. Bound at draft-prompt2.** `draft-prompt2` records it in `implementation.developer.max_attempts`, beside the agent, model, effort and caps. `approve` refuses, as `changed scope: [developer] differs from the draft`, a table whose value has changed since. Everything after reads the bound value, never the table:

- the approval screen's `Developer:` line names it (`5 attempts`), and so does its worst case (`5 x 2 x $50.0 developer + 10 x 2 x $10.0 review = $700.0`);
- the receipt's developer line carries it as `attempts=N`, which `implement` compares with the session's, so the approved cap is hashed;
- the loop, the review's last round, the feedback's `attempt n of N`, the `red_gate` detail and the ETA.

A session drafted before this ADR has no bound value and reads 3, which its receipt already says.

**D3. The worst case grows.** At 5 rounds each round's slot may spend twice the developer's cap (ADR-0045 D5), and each review round two runs. The screen shows the higher ceiling, and the receipt binds it, before the human approves.

**D4. Cases.** Group 72 of `agent-run-gate-test.sh`:

- 72a to 72e: the reader refuses 0, 6, a float and the key in `[reviewer]`, and loads 1 and 5;
- 72f to 72h: the draft binds it, the screen shows it and its worst case, a table changed after the draft is refused at approval, and the receipt records it;
- 72i to 72k: a hook that stays red stops after exactly four rounds at 4, each fed back as `attempt n of 4`, and after the one round at 1;
- 72l: a session drafted before this ADR, or holding a value outside 1 to 5, reads 3;
- 72m and 72n: a control, and a sabotage that binds the constant instead of the table's value.

The fixture table drops the real table's `max_attempts`, so every older case keeps its three rounds. 29y checks the real table's value.

## Consequences

- ORCHESTRATOR.md Step 13 and `docs/AGENT-REFERENCE.md` no longer say "at most twice": a red item goes back `max_attempts` less one times.
- A cycle at 5 may run two more developer rounds, each with a review round, before it stops, and each self-test pass a red fix needs. The worst case on the screen says what that can cost.
- Reconsider the default and this repo's 5 once the ledger shows how many rounds cycles use.

## Alternatives considered

- **Raise `MAX_ATTEMPTS` to 5:** every copy would change at once, with no choice of its own, and the cap would not be on the human's screen as theirs.
- **A `draft-prompt2` flag:** the Orchestrator would choose it, while the cap is the human's, like the rest of `[developer]`.
- **A cap above 5:** each round may spend twice the developer's cap; the human asked for at most 5.
