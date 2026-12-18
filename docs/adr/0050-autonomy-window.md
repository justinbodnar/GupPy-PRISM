---
id: "0050"
title: "Autonomous approval"
status: accepted
notes: "Amends ADR-0029 and ADR-0041, whose one approval is typed by the human at the terminal: in a run the human makes autonomous, the Orchestrator approves with `approve SESSION prompt2 --auto`. The receipt goes to version 4. Those ADRs are not edited."
date: 2026-11-30
deciders: [Justin Bodnar]
governs: [all]
---

# ADR-0050: Autonomous approval

- **Status:** Accepted
- **Date:** 2026-11-30
- **Deciders:** Justin Bodnar

## Context

Every cycle stops at `approve SESSION prompt2` until the human types a random code on `/dev/tty` (ADR-0029, ADR-0041). The human asked for ROADMAP runs that can go on without them, while the close, the waiver and its signature stay theirs.

The sibling template ForgeKit-PRISM did this in its ADR-0071 and an autorun brief, and ran a series of sessions autonomously with them. It gated `--auto` with an autonomy window: a gitignored `.prism/autonomy` file holding `until <time>`. This repo first copied that window in c0fab7a. The human then asked for no extra file: their word that a run is autonomous is the gate.

What holds without a window:

- **No sandbox can reach a session.** Planners, the developer and the gate see `.prism` as an empty tmpfs (`checkout_args`, `protected_args`), so `approve --auto` inside one finds no session (case 71g). The reviewer and the judge run in a tree outside the checkout with no `.prism` at all.
- **Nothing leaves the machine without the human.** `close` needs a terminal and the approval key's passphrase, and `push` runs only inside it.
- **`waive` and `sign`** take exactly their own arguments.

## Decision

**D1. `approve SESSION prompt2 --auto`.** The flag comes once, after the gate, and nothing may follow it. It approves with no terminal and no typed code, on the same screen and the same checks as the human's approval. The screen must fit the same 15 lines with the two code lines counted, and is printed to stdout. It always approves with the review on, and no argv switches the review off. No file is needed or read.

**D2. Who uses it.** The Orchestrator, and only when the human's own words in the session make the run autonomous. ORCHESTRATOR.md "An autonomous run" holds the rules for such a run, taken from ForgeKit's autorun brief:

- approve with `--auto` once the screen looks right;
- ask the human nothing: take the plans' recommended option, and record each choice as a Decision;
- only a legal position no plan can avoid stops the run, and no ADR is accepted;
- copy settled decisions into Prompt #2, so a dispute of one is `scope`;
- prefer the smallest diff that ships the item;
- a minor, scope, capped or out-of-diff finding never needs the human;
- write nothing in the checkout while a cycle runs;
- a stop ends the run with nothing changed;
- no push and no close.

**D3. Who approved is recorded three times.**

- **The receipt** goes to `prism-receipt 4`, with an `approved_by human|auto` line after `review`. Versions 3 and 2 read as `approved_by human`, and version 2 also reads as review on. Any other value is `tampered`.
- **The state** records `approvals.prompt2.approved_by`.
- **The `prompt2_approved` event's detail** ends `approved_by human` or `approved_by auto`.

**D4. What does not change.** `implement` checks an auto receipt exactly as it checks the human's. `close`, `waive` and `sign` take no `--auto`, and `close` still needs the human's terminal and both passphrases. Nothing is pushed until the human closes.

**D5. Cases.** Group 71 of `agent-run-gate-test.sh`:

- 71a to 71c: `--auto` approves with no terminal, no code and no file; the receipt, the state and the event say `approved_by auto`; the screen it prints is bound by its hash;
- 71d: implement on an auto receipt, with the review run;
- 71e and 71f: the flags `close`, `waive`, `sign` and `approve` refuse, `--auto-off` among them;
- 71g and 71h: a planner's `--auto` fails in its sandbox, and the real session stays unapproved;
- 71i: the receipt versions;
- 71j to 71l: a control, and sabotages that switch the review off or record the approval as the human's.

## Consequences

- In an autonomous run a cycle goes from Step 1 to the self-tests and `make deploy`, and to `close-draft`, with no human step. It stops at the close, which stays the human's.
- An approval no longer always means a human read the screen. The receipt, the state and the event say which it was.
- **The approval is now only as strong as the Orchestrator's discipline.** Without a window, any process outside the sandboxes, the Orchestrator included, can approve at any time. ORCHESTRATOR.md limits `--auto` to a run the human made autonomous in their own words. In a copy whose `tools/prism/deploy.toml` declares a real target, an auto-approved green commit is deployed before any human reads it. Such a copy should start an autonomous run only where that is acceptable.
- Reconsider if an auto-approved session ships a defect a human approval would plausibly have caught, or if the Orchestrator ever approves outside an autonomous run.

## Alternatives considered

- **ForgeKit's autonomy window, a `.prism/autonomy` file with an expiry:** this repo had it in c0fab7a. The human asked for no extra file.
- **An environment variable or a flag the human passes:** an agent could set either, so neither would be stronger than the human's word in the session, and each is one more thing to set.
- **Writing the receipt by hand, or faking a terminal:** this forges the human's approval and leaves no trace of it.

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

- ForgeKit-PRISM ADR-0071 and its autorun brief, `.prism/autorun-brief-template.md`.
- `tools/prism/agent-run.py` `cmd_approve`, `approve_auto` and `record_approval`, and `tools/prism/agent-run-gate-test.sh` group 71.
