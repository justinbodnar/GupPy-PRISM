---
id: "0056"
title: "Hard-block a runaway orchestrator"
status: accepted
notes: "Amends ADR-0050 and ADR-0055: approve --auto and close --auto gain the guard's refusals, and a guard stop is classed as an item stop or a host stop. Adds the semgrep shape rule prism-unguarded-agent-spawn to ADR-0019's set. The human's four steps in ORCHESTRATOR.md do not change; resume is a new human command, needed only after a halt or a tamper trip."
date: 2026-12-08
deciders: [Justin Bodnar]
governs: [all]
---

# ADR-0056: Hard-block a runaway orchestrator

- **Status:** Accepted
- **Date:** 2026-12-08
- **Deciders:** Justin Bodnar

## Context

ROADMAP line 69 asks for hard backstops at the runner that bound any Orchestrator, whatever its instructions or cooperation. Until now every limit relied on its goodwill:

- **No single spawn point.** Four `subprocess.Popen` sites started agents (`spawn`, `run_attempt`, `review_call`, `judge_attempt`), and three more started git, gates and the supervisor. Nothing counted them across a session, a run or a day.
- **No runtime spend.** Cost was parsed only after an agent exited. Only claude-code has a dollar flag; codex, opencode and gemini report no cost.
- **No stop.** The runner had no halt verb and no kill switch.
- **ADR-0023 says the Orchestrator can edit the runner**, `state.json` or call an agent CLI directly, so `state.json` is not evidence. ADR-0030 says the push key and agent socket are usable by any same-user process.
- **On 2026-12-07** `id -nG` for this user printed `<user> adm cdrom sudo dip plugdev users lxd`, and `sudo -n true` asked for a password. Membership of `lxd` lets this user become root, so no root-owned layer is a boundary on this host today.
- **Measured** from 16 ledger lines: a session ran 4-5 planners and up to 3 developer attempts, each under its own per-agent cap. No commit of the last 25 touched more than 19 files, 1522 added or 206 removed lines. The longest cycle took about 6 h.

The human settled four questions: the backstops are runner-bound; the values are D6's; the journal lives at `~/.local/state/prism-guard/`, shared by every copy on the host; and `resume` needs the human's signature.

## Decision

"Hard" means hard against an Orchestrator that uses the runner, confused or hostile. Against a process that skips or rewrites the runner, the guard is tamper-evident: it is detected, not prevented.

- **D1 One spawn path.** Every agent starts through `guarded_popen(ticket, argv, ...)`, which takes a `GuardTicket` only `guard_admit` issues. Its keywords are spelled out, so no `shell=True` can ride in. The semgrep shape rule `prism-unguarded-agent-spawn` fails a bare `subprocess.Popen` in `tools/prism/agent-run.py` outside `guarded_popen` and the allow-listed `capture`, `run_logged` and `launch_supervisor`.
- **D2 `tools/prism/guard.py`.** A stdlib file the runner loads, which holds every limit, the journal and the checks, and is its own CLI for the self-tests (`policy`, `register`, `admit`, `settle`, `poll`, `auto`, `artifacts`, `land-check`, `drift`, `halt`, `verify`, `status`).
- **D3 Reservations.** An agent is admitted only if, at every scope, what is settled plus what live agents reserve plus its own reservation stays within the limit. It reserves its own dollar cap (a review call the reviewer's cap, or what the review left of it), or `[assume_usd]` (planner 10, developer 50, reviewer 10, judge 5) when it has none. Its reported cost settles it, a resumed developer attempt at its own share of the conversation's cost; an unreported cost settles at the reservation. A source may only raise an assumption.
- **D4 Tighten-only limits.** Each limit is the least of guard.py's `CEILINGS`, `tools/prism/guard.toml` at `refs/remotes/origin/<branch>` and the worktree's copy. The upstream copy counts once `git ls-remote` shows the tracking ref is the remote's own tip, which closes a `git update-ref` forgery. That check runs at most once per runner command, every prompt off and a 20 s limit, as `fetch` does; the supervisor reads the copy its launch verified. Offline or on a forged ref, the last verified copy stands, never a higher value. While the upstream has no guard.toml, as in this cycle, the ceilings and the worktree copy decide. A raise takes effect once pushed.
- **D5 The journal.** `~/.local/state/prism-guard/journal.jsonl`, from the passwd entry and never `$HOME` or `XDG_*`, mode 0700, hash-chained and `flock`ed only around a read and an append; a reader that appends nothing takes the lock shared, so a poll never sees half of another process's line and latches a healthy journal. An empty file is an empty chain. Deleting `.prism/` resets no counter. `PRISM_GUARD_DIR` moves it for the self-tests, and only for a checkout under `/tmp/` (D12).
- **D6 Values.** Session: $150, 40 agents, 12 h from its latest supervisor's launch (planning, the implementation, the judge), so the human's wait to approve Prompt #2 never counts against it. Autonomous run: $400, 8 items, 24 commits ahead of upstream, 48 h, over every `--auto` approval in the checkout on the same upstream tip, so the human's push starts a new run. Day: $300 and 150 agents, rolling 24 h, host-wide. One autonomous landing: 40 files, 6000 added lines, 1000 removed lines, 5 removed files. The ceilings are about 7× each.
- **D7 Kill switch.** `agent-run halt [--host]` writes the latch in the journal (and a `halt` file with `--host`), then sends SIGTERM to each live agent's process group the journal names for this checkout (every copy's with `--host`), and SIGKILL after `KILL_GRACE_S`. It never signals a supervisor: each reads the latch at its next poll, or once more as its agent ends, and stops its session on the guard's reason itself, so a halt never cuts a landing, a commit or a gate in half, and every reservation still settles. A pid whose boot or start time differs is left alone. Deleting the `halt` file resumes nothing; `touch <guard dir>/halt` halts from any shell. The Orchestrator may run `halt`. `agent-run resume` is the human's: it writes a request naming the latch as it stands, signs it by close's sign step (`sign_on_tty`) and verifies it with `verify_signature` against `tools/prism/approvers` at the tracking ref, only once `git ls-remote` shows that ref is the remote's own tip, so `git update-ref` cannot point it at a commit that names another key; offline, resume waits. The request is bound to this checkout's resume count and the halt records in force, never the journal's head, which other copies' admits move while the human signs. An old signature cannot clear a later latch.
- **D8 Guard trust at the --auto verbs.** `approve --auto` and `close --auto` need an upstream that `git ls-remote` verified in that command: offline, on a forged or stale tracking ref, or with no upstream ref at all, they refuse, so a patched guard.py cannot pass as unchanged. They refuse guard drift, a worktree guard.py or guard.toml that differs from the copy at the verified tip; nothing counts as drift while that tip has no copy. The guard counts the commits ahead of the verified tip itself (`guard.commits_ahead`), so no caller can pass none, and a count against an unverified tip, or one git cannot give, refuses, never reads as none ahead. `close --auto` also refuses a range that edits either file. `approve --auto` refuses a Prompt #2 that names a protected path: guard.py, guard.toml, `tools/prism/approvers`, `.githooks/` or `.github/` (union only). Both stay listable, so a human-approved Prompt #2 may change them. `push` and the human's signed `close` add no refusal; `close` names the guard files its range edits, then goes on.
- **D9 The root layer is documented, never installed.** `docs/SETUP.md` "Optional hardening" lists `chattr +i` and `+a`, vendor managed settings, vendor spend limits and branch protection. `agent-run guard status` reports `lxd` membership and passwordless sudo, either of which voids that layer.
- **D10 A trip.** A refusal starts no process. A planner refusal stops the session; a developer or reviewer refusal stops the implementation (`guard_stopped`, never a failed review); a mid-run wall limit or halt stops the agent, which never lands, and stops a running reviewer or judge the same way. A guard that cannot answer a poll is a `guard_fault`, never a pass. The `--auto` refusals carry codes too: `guard_host_unverified`, `guard_host_drift` and `guard_host_seam` end an autonomous run, and `guard_landing` (a protected path or a list past the limits) parks its item. A judge refusal drops that run, so it spends none of `JUDGE_RUNS`, and `judge` runs it again after the signed resume; `state.json`'s judge keeps it as `guard_refused`. `stop_reason` starts `guard_<scope>_<limit>`, and the guard block's `stop` keeps the code and whether it is a host stop; the events are `guard_admitted`, `guard_refused`, `guard_tripped` and `guard_seam`; `state.json` has a `guard` block; `report.md` has a Guard section. In an autonomous run, a stop on the item (`guard_session_*`, `guard_landing`, a protected path) is parked; a stop on the run, the day, a halt, a tampered journal or drift (`guard_run_*`, `guard_day_*`, `guard_host_*`) ends the run.
- **D11 Interaction.** The guard is the outer envelope: per-agent `timeout_s`, `max_budget_usd`, `max_parallel`, `[developer] max_attempts` and the receipt hashes are unchanged. The landing limits and the protected set bind sessions approved with `--auto`, as `state.json` or the journal's own `--auto` record says, since the Orchestrator can edit `state.json`; a human-approved session is bounded by the list the human approved. The spend, agent and wall caps bind every session, because `draft` and `start` need no approval. Hand fixes and bookkeeping are commits, not agents, and count nothing.
- **D12 First run, other copies and the seam.** The first guard-aware run in a checkout records the sessions already in `.prism/sessions/` as its baseline, so the 36 sessions older than the journal here do not latch. A session is guard-aware when its `state.json` `guard` block names this journal and its own id; reconciliation is per checkout, so another copy's sessions never trip this one. Once one exists, a missing or broken journal, or a guard-aware session the journal never registered, latches `tampered` until a signed `resume`, which sets a broken journal aside and starts a new chain with a baseline for every checkout the old lines or the policy cache name, so one signature restarts the host. `PRISM_GUARD_DIR` moves the journal only for a checkout in the platform's temp directory (`/tmp/` here, as tempfile finds it with `TMPDIR`, `TEMP` and `TMP` set aside), where the self-tests build their copies; set for any other checkout it is a `guard_fault`, so no agent starts and one environment variable cannot escape the host's journal, its halt and its day caps. A session that ran on it says so in `state.json`, a `guard_seam` event and `report.md`. **Which verbs refuse it:** `approve --auto` and `close --auto` refuse a session whose agents counted against another journal than the command's own. A self-test's fixtures run every command on one seam journal, so every existing group that closes, parks or auto-approves a throwaway session still passes; an Orchestrator that runs agents on a seam and approves or closes on the real journal is refused. `park`, `accept`, `push` and the human's `close` refuse nothing new: the human's close prints the seam.

## Consequences

- **Every agent spawn now reads and appends the journal,** a few milliseconds, and each supervisor launch runs one `git ls-remote`. A malformed guard.toml, or a missing guard.py, refuses every agent: the guard fails closed.
- **The approval screen is unchanged.** Its line count varies by session, and a caps line could push a screen past 15 lines, which refuses the approval; `agent-run guard status` shows the caps instead.
- **Fixtures** in `agent-run-gate-test.sh` and `orchestrator-gate-test.sh` carry guard.py and a guard.toml at the ceilings, and each names its own journal, so no existing case trips a cap or touches the real journal.
- **Codex, opencode and gemini report no cost,** so for them the dollar caps are agent-count caps at the assumed price.
- **Reconsider** when a vendor offers a host-enforced spend cap for subscription logins, or when this user leaves `lxd`, which would let the root layer hold.

**Residual risk, stated plainly:**

| Behaviour | Bounded by | Residual |
|---|---|---|
| Over-spawning through the runner | Admission at `guarded_popen`, count and wall caps | A patched runner skips it: detected at `--auto` (drift) and the human's close, not prevented |
| Spend through the runner | Reservations, plus the CLI's own `--max-budget-usd` | Unreported costs are assumed, not measured |
| A runaway autonomous run | Run caps over `--auto` items on one upstream tip | The same patched-runner caveat |
| Out-of-scope autonomous landings | Landing limits and the protected set, at approval and at landing | A raw `git commit` passes only the editable hook |
| The Orchestrator's own model spend | Nothing on the host | Vendor limits only |
| A direct `claude -p`, `codex`, `git push` or `rm` | Nothing in the runner | Remote branch protection, vendor caps and the D9 layer |
| Editing guard files, the journal or `.prism/` | Drift refusal, the chain, reconciliation | Deleting the journal and every guard-aware session together looks like a fresh host; a forged chain is recomputable by a same-user process |
| Forging the tracking ref | `git ls-remote` against the real remote | Offline, the last verified copy |

**Self-test wall time.** Before: the last measured parallel pass was 1387-1570 s (ADR-0041, Session 1.46). After: the developer sandbox has no bubblewrap, so the whole pass could not run there; the parts this change adds were measured there on 2026-12-08: `guard-gate-test.sh` 15 s for 57 cases, agent-run group 77 76 s for 26 cases (28 since two more sabotage twins prove each review call reserves the reviewer's cap and settles at its reported cost) (detect-only, so it runs without bubblewrap), and the two security cases a few seconds. Group 77's `GROUP_SECONDS` weight is 4, not 76, so the six agent-run shard cuts stay where they were (`00-29 | 30-38 | 39-41 | 42-52 | 53-69 | 70-19`); its 76 s land in the last shard, so `SELF_TEST_SEED_SECONDS` raises `agent-run 6/6` from 474 to 550 s and seeds `guard` at 13 s. In the same sandbox, every agent-run, orchestrator and doc self-test case that passes at HEAD also passes with this change, bubblewrap's own cases aside. The runner's post-commit pass records the measured after time in `report.md`.

**Review findings fixed by hand (2026-12-08).** The cycle stopped `review_blocked` with one major open, and the review listed more majors outside its diff. The Orchestrator fixed them in a commit of its own, each with a self-test case: halt no longer signals supervisors (D7, `agent-run` 77j); the seam works only under `/tmp/` (D12, `guard` 13a); readers take the shared lock (D5, `guard` 13b, 13h); resume needs a verified upstream and is bound to the halt records (D7, `guard` 13c, 13g); an empty journal is an empty chain (`guard` 13d); drift fails closed when git cannot read the upstream (D8, `guard` 13e); wall hours run per launch (D6, `guard` 13f, 13i); a planner reserves its own cap (D3, `agent-run` 77ac); the landing limits also follow the journal's `--auto` record (D11, `agent-run` 77ad); and reviewers and judges are polled while they run (D10). With it, `guard-gate-test.sh` has 66 cases, measured at 20 s, and group 77 has 30; group 77's shard, 6 of 6, ran 192 cases green in about 7 min alone on this host.

## Alternatives considered

- **Sign the policy with the approval key.** It adds a human signing step per limit change and still trusts the same `approvers` ref.
- **A root service, a separate Unix user or a launcher.** Rejected in planning, under the human's delegation: it adds steps to the human's part, and `lxd` voids it here.
- **A watchdog that scans for agent processes the runner did not start.** It would flag other copies and the human's own interactive sessions.
- **A spend gateway with per-key budgets.** It needs API-key billing, which subscription logins cannot use, and a service to run.
- **Refuse `push` on guard drift or a range that edits the guard files.** Rejected in planning, under the human's delegation: the human reviews that range at close, and this cycle's own range creates the files.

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

- `tools/prism/guard.py`, `tools/prism/guard.toml`, `tools/prism/guard-gate-test.sh`; `tools/prism/agent-run-gate-test.sh` group 77; `tools/prism/security-gate-test.sh` 04u-04v.
- ADR-0019 (shape rules), ADR-0023 section 3 (a guard, not a boundary), ADR-0030 (signed accept, approvers from upstream), ADR-0041 (self-test cycle time), ADR-0050 and ADR-0055 (autonomous runs).
- [OWASP LLM06:2025 Excessive Agency](https://genai.owasp.org/llmrisk/llm062025-excessive-agency/); [chattr(1)](https://www.man7.org/linux/man-pages/man1/chattr.1.html); [Claude Code managed settings](https://code.claude.com/docs/en/managed-settings).

## Corrections

**2026-12-26, [ADR-0066](0066-who-approved-is-asked-of-every-record.md).** `docs/SETUP.md`, which D9 cites, was removed when `INSTALL.md` replaced it. Its "Optional hardening" text is now `docs/DOWNSTREAM.md` "Optional hardening: the guard's root layer".
