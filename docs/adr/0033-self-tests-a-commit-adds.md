---
id: "0033"
title: "Self-tests a commit adds"
status: accepted
date: 2026-11-16
deciders: [Justin Bodnar]
governs: [all]
notes: "Departs from ADR-0030 section 8 and ADR-0027 section 4 (deviations D68 and D69). Each of those ADRs gains a dated Corrections entry pointing here; their bodies are unchanged."
---

# ADR-0033: Self-tests a commit adds

- **Status:** Accepted
- **Date:** 2026-11-16
- **Deciders:** Justin Bodnar

## Context

Session 1.41 adds a self-test, `init-gate-test.sh`, with its `[[self_tests]]` entry. The runner could not land it. `run_implementation` read `tools/prism/agents.toml` once, before the developer ran, and `run_gates` ran that table's entries only, so an entry the commit added was never run or recorded. `accept` then compared the worktree table's names with the recorded ones and refused with a bare `[[self_tests]] changed since`. ADR-0030 section 8 states that limit as a condition of its own close ("no `[[self_tests]]` entry is added or renamed"), and ADR-0027 section 4 says the gate stage's set "can only be a subset" of what Prompt #2 selects.

So this runner cycle comes before 1.41. A self-test a commit adds must run at the gate stage, be recorded in the session's gates, be shown to the human, and stop being refused by `accept`, without letting a commit weaken the self-tests the human approved.

## Decision

The gate stage runs the approved table and each entry the commit adds, both read from git, and records what the commit did to the table. `accept` refuses a removed or weakened entry and names each difference.

### 1. Both tables from git

`run_gates` reads `tools/prism/agents.toml` at `head_start`, the approved HEAD, and at the feature commit with `git show`, never from the worktree, and checks each with the same validator as the file (`parse_table`, split from `load_table`). If the approved copy cannot be read, the table the runner loaded at `implement` stands in and the record is red.

### 2. What a commit may do to `[[self_tests]]`

| Change | Verdict | This run |
|---|---|---|
| A new entry | Allowed | It runs, as committed |
| A higher `baseline` | Allowed | The higher one governs |
| Another `covers` or `stage_reads` | Allowed | The approved value governs; the new one is in force once the human signs |
| Another `timeout_s` | Allowed | The approved value governs; a tighter one can only turn a test red later, never hide one |
| A removed or renamed entry | Problem | The approved entry still runs |
| A lower `baseline` | Problem | The approved one governs |
| Another `argv`, `profile`, `env` or `requires` | Problem | The entry runs as approved |
| A committed table that cannot be read or does not parse | Problem | The approved entries run |

A rename is a removed entry and an added one. A table that cannot be read never makes an added entry be skipped quietly: the record is red, and says why. In the overlay, a table that is not TOML at all never reaches the commit: apply cannot show `[developer]` unchanged, so the attempt is `violated` and nothing lands (ADR-0026). One that is TOML but fails the table's own checks, such as an unknown key, is committed and is this problem.

### 3. What runs

Each approved entry runs in approved order, at the higher of its approved and committed baselines, then each added entry in committed order with its committed fields. Selection runs over that set. An added entry is always chosen, with the reason `added by the commit`: a table edit already runs every self-test, because `agents.toml` decides selection, and the reason keeps that true if the list ever changes. Each log, an added entry's included, exists before the first gate starts (ADR-0023 finding 8). An added entry is treated as an approved one is for `requires` and `profile`: one whose `requires` is missing on this host is recorded `not_run` with why, which blocks the accept, as `implement` refuses an approved one, and a `profile = "gate"` entry runs in the gate profile when there is one.

### 4. The record

`gates.table` is `{status, added, raised, changed, problems}`: the added names, each raised baseline as `from` and `to`, each allowed edit to `covers`, `stage_reads` or `timeout_s` as `from` and `to`, and the problems. Any problem makes it red, and `gates_red` names `table`, so `make deploy` is skipped and `accept` refuses. A session with no `gates.table` is not red for it, because an older supervisor wrote none. `STATE_SCHEMA` stays 2, and `prism-accept 2` is unchanged: its `gates_sha256` already binds the record and every added self-test's result, and the ledger line the human signs carries each `[name, count]` pair.

### 5. A red added self-test, or a red table

A red added self-test is a red self-test like any other (ADR-0030 section 6). A red table record goes back the same way, with its problems in place of a log, and before any red self-test, since it is what the commit did to the gates. Both share `MAX_ATTEMPTS`; there is no new counter. When the attempts are used up, the developer's status is `red_gate`.

### 6. `accept`

`accept` reads the approved table at `head_start` from git again and compares it with the worktree's. A problem refuses, naming each one: `[[self_tests]] differs from the approved table: removed: stub`. A red `table` record's refusal names its problems too: `a gate is not green: table (baseline lowered: stub, 5 to 3)`. When the worktree's names differ from those the gates ran, it refuses with `[[self_tests]] changed since the gates ran: added X; removed Y`.

### 7. What the human sees

`report.md`'s "Self-test selection" section and `status` print the record: `Table: green`, `Added by the commit: init (baseline 97)`, `Baseline raised: name, old to new`, `Edited by the commit, in force once signed: name covers, ...`, each `Table problem:`, and any added entry that did not run, with why. "Gates" lists the added self-test's result as it lists every other: `- self-test init: green, exit 0, N s, host, 97 cases, baseline 97`.

### 8. The limit

An entry with `profile = "host"` that a commit adds is code the developer wrote, running on the host before the human signs. That is the exposure ADR-0026 accepts for the approved host self-tests, whose scripts the developer may also edit when Prompt #2 lists them: "A session that lists gate paths runs developer-written tools on the host at the self-tests and `make deploy`, before review" (its Consequences). An added script lands only if the human approved Prompt #2 listing `tools/prism/agents.toml` and the script's path, `approve` warns, and the accept names each changed gate path. It is not a sandbox boundary. What the design keeps is the control the sources below give for untrusted pipeline changes: what runs, and where, comes from the reviewed ref, and nothing unreviewed is trusted to decide it.

### 9. How this cycle closes

This cycle's developer and gates run on the runner at its `head_start`, which writes no `gates.table`, and this runner closes it. That holds because a missing record is not red, `agents.toml` is not edited, so the recomputed change is empty and the names match, 18 to 18, and `STATE_SCHEMA` and `prism-accept 2` are unchanged.

### 10. Deviations

| # | Was | Now | Why |
|---|---|---|---|
| D68 | ADR-0030 section 8: no `[[self_tests]]` entry is added or renamed, and `accept` refuses any change with a bare `[[self_tests]] changed since` | An entry may be added: the gate stage runs and records it, and `accept` refuses only a removed or weakened entry, naming each difference | The request: 1.41 adds a self-test |
| D69 | ADR-0027 section 4: the gate stage's set can only be a subset of Prompt #2's | That subset, plus each entry the commit adds | An added entry has no approved selection to be a subset of; a table edit already selects every self-test |

ADR-0026 section 8 stays true: a self-test is green at or above its `baseline` in `[[self_tests]]`, now the higher of the approved and committed ones.

## Consequences

- 1.41 can add `init-gate-test.sh` and its entry in one commit, and the gate stage runs and records it before the human signs.
- A commit cannot weaken an approved self-test at the gate stage: a lower baseline, another command, profile, environment or requirement, or a removed entry turns the table red, and the approved entry still runs as approved.
- An edit to `covers`, `stage_reads` or `timeout_s` reaches the next cycle once the human signs. The canary measures `covers` and `stage_reads`.
- `self-tests --range` still answers from the worktree's table alone, and is read-only; the gate record is what the accept binds.
- An added host self-test runs developer code on the host before the human signs (section 8). Reconsider this if a self-test ever needs a secret, or if host self-tests move into the gate profile.

## Alternatives considered

- **A separate command, run after the commit, for the added self-test.** Rejected: it sits outside the attempt loop, so a red added test would get no fix round, and the Orchestrator would carry a manual step.
- **Protecting the approved self-test scripts byte for byte, and refusing every field edit in a cycle that adds an entry.** Rejected: a raised baseline and new cases are what a self-test's own change looks like, and the approved table already decides what runs.
- **Raising `agent-run`'s baseline in `agents.toml` to this cycle's count.** Not done: no gate fails without it, and `agents.toml` stays unedited, so this cycle closes as section 9 says.
- **A `prism-accept 3` line naming the added self-tests.** Not needed: `gates_sha256` and the ledger line already bind them.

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

Sources 1 to 4 are cited as the plan gave them; this cycle's developer ran in a sandbox and did not fetch them again. The OWASP page for CICD-SEC-4 (Poisoned Pipeline Execution) could not be reached when the plan was written, so that risk is cited through sources 3 and 4.

1. GitHub Docs, [Securely using `pull_request_target`](https://docs.github.com/en/actions/reference/security/securely-using-pull_request_target): the workflow definition comes from the base ref, and untrusted head code must not be checked out and run with secrets.
2. GitHub Security Lab, [Keeping your GitHub Actions and workflows secure: Preventing pwn requests](https://securitylab.github.com/research/github-actions-preventing-pwn-requests).
3. MITRE ATT&CK, [T1677, Poisoned Pipeline Execution](https://attack.mitre.org/techniques/T1677): do not let a pipeline run unreviewed configuration.
4. Palo Alto Networks, [Poisoned Pipeline Execution (CICD-SEC-4)](https://www.paloaltonetworks.com/cyberpedia/poisoned-pipeline-execution-cicd-sec4).
5. [ADR-0026](0026-implementation-phase.md) sections 6 to 8 and its Consequences, the gate stage and the host self-tests; [ADR-0027](0027-orchestrator-loop-and-self-test-selection.md) section 4; [ADR-0030](0030-hands-off-loop-part-2.md) sections 6 and 8; [ADR-0023](0023-orchestrator-cli-design.md) finding 8.
6. **This change's files:** `tools/prism/agent-run.py`, `tools/prism/agent-run-gate-test.sh` (group 52, and case 34aa's table edit, a raised baseline the stub cannot meet, is now a timeout), `docs/GATES.md`, `docs/AGENT-REFERENCE.md`, `docs/adr/README.md`, the Corrections entries in ADR-0027 and ADR-0030, and this ADR.
