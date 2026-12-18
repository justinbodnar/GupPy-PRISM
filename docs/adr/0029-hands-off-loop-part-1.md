---
id: "0029"
title: "Hands-off loop, part 1"
status: accepted
date: 2026-11-12
deciders: [Justin Bodnar]
governs: [all]
notes: "Implements ROADMAP L49 (Session 1.40a.1). It records where this departs from ADR-0004, ADR-0023, ADR-0025, ADR-0026, ADR-0027 and ADR-0028 (deviations D46 to D53, among them D52 and D53 on the human's part and on planner questions), which stay as written. Since ADR-0048 the map's rows hold on any tree: make secrets-history diffs a merge against each parent, so secrets opens every tools/prism/ blob in a copy too, and the project.toml row adds readme-sections and orchestrator, which read it on every tree."
---

# ADR-0029: Hands-off loop, part 1

- **Status:** Accepted
- **Date:** 2026-11-12
- **Deciders:** Justin Bodnar

## Context

Each cycle asked the human for two approvals, Prompt #1 and Prompt #2, a review of request.md, the choice of planners and every plan question, and then three commands to accept, sign and push. ROADMAP L49 cuts that to four things: say "read ORCHESTRATOR.md", give the request, approve the chosen plan once, and paste one block that accepts, signs and pushes. The Orchestrator decides the rest and asks the human only about requirements, scope a plan dropped, or a stop it cannot recover from. Until Session 1.40b the human still commits the ledger line and the ROADMAP stamp.

Two runner faults belong to the same line. Session 1.40a's runner commit failed: the hook runs in the gate profile, which binds every ignored path read-only, `.ruff_cache` included, and ruff's format leg then failed to write its cache. And every change under `tools/prism/` ran all self-tests, about 47 minutes, whatever it touched.

### Measurements

Measured on this host with `.venv/bin/ruff` 0.17.1, `RUFF_NO_CACHE` and `RUFF_CACHE_DIR` unset, on scratch copies of `tools/prism/ruff.toml` and `src/`. Bubblewrap cannot create a namespace here, so nothing below ran in the runner's gate profile itself; `cs-gate-test.sh` group 16 and `agent-run-gate-test.sh` group 42 measure that on the host.

| # | Measured | Result |
|---|---|---|
| M66 | A warmed `.ruff_cache` made read-only, then one new file | `format --check` exits 2, "Failed to create temporary file"; `check --no-fix --ignore-noqa` exits 0 |
| M67 | The same with `--no-cache` on both legs | Both exit 0 |
| M68 | No `.ruff_cache` present, both legs with `--no-cache` | None is left behind |
| M69 | A warmed cache, then a file's content changed and its mtime put back | Cached `format --check` passes a misformatted file (exit 0), `--no-cache` exits 1. Plain `check` trusts it too (exit 0, against 1 with 2 errors). `check --ignore-noqa`, the stage's leg, reads and writes no entry, but creates `.ruff_cache/` with two marker files |
| M70 | `make cs` over this repo's 15 Python files, 3 runs each | 0.06 s with `--no-cache`, 0.04 s with the old recipe and a warm cache |
| M71 | What a watch on `.git/objects` sees of a read through git | A directory watch sees nothing of a hard-linking `git clone` or `cp -al` (0 opens, 0 IN_ATTRIB), and `git status`, `rev-parse` and `log` open the pack's index. With the one pack unpacked and an inode watch on each of the 51 `tools/prism/` blobs: a hard-linking clone gives 51 IN_ATTRIB, a read through the hard link an IN_OPEN on the same inode, `git show HEAD:tools/prism/ruff.toml` that blob alone, and `git status`, `log --oneline` and `diff --stat` no blob. Not measurable here: a read through an overlay's backing file, which worktree reads share |
| M72 | The first map, from `canary-gate-test.sh --only` over the 8 host self-tests that run here | `structure` and `secrets` open every `tools/prism/` file, `cs` and `types` every `.py` there. `structure`'s `stage_reads = ["*"]` and the `*.py` covers explain theirs; `secrets` stays in every row. `agent-run` clones HEAD for group 42, so it opens every file. The 8 that need bubblewrap (context-stats, deploy, doctor, e2e, graph, security, agent-run, orchestrator) have rows read from their scripts, and the host's full canary checks them |
| M73 | A one-gate change, `tools/prism/cs-gate-test.sh`, by `agent-run.py self-tests --paths` | `cs`, `secrets`, `agent-run`, `test` and the canary `--only cs,secrets,agent-run`: not the 2 minutes plan 1 estimated, because `agent-run` now runs the real hook |
| M74 | The screen at its largest inputs: 16 planners, 256 artifacts of 160 characters, a 3-line summary | 15 lines, widest 75 columns; planners fold to 4 named and "+12 more", files to 1 and "+255 more" |

## Decision

### 1. The ruff cache

Every ruff call in `cs` and `cs-fix` passes `--no-cache`. No run, on the host, in the hook's gate profile or in CI, reads or writes a ruff cache, so none is trusted (M69) and none needs to be writable (M66, M67). It costs about 0.02 s (M70). `ruff.toml`'s `cache-dir` stays, for editors. The other four stages already share no cache.

### 2. Prompt #1 takes no approval

- `approve <id> prompt1` exits 2, "Prompt #1 needs no approval (ADR-0029): run start", writes nothing and takes no lock. `GATES` is `("prompt2",)`.
- `draft` refuses, with exit 3 and no session, a Prompt #1 that lacks any mandatory text of `ORCHESTRATOR.md` Step 4, naming its label: no human reads it now, so this check is its gate. The 8 KB context limit stays a warning.
- `draft` writes `.prism/sessions/<id>/prompt1-binding.txt`, mode 0600, strict ASCII, `prism-binding 1`: every field the old receipt held but the nonce and the approval, ending `drafted_at`. Its sha256 is `bindings.prompt1` in `state.json`. It lives outside `approvals/`, because it is not one.
- `start` checks the binding with the old receipt's refusals, worded for a draft, and still re-validates each planner. A session an older runner left at `prompt1_approved` is refused: draft it again. The caps, the audit and the read-only profile are unchanged, and the Prompt #2 receipt binds the binding, so the one approval also covers what the planners were sent (OWASP LLM06, reference 2).

### 3. The approval screen

- `draft-prompt2` takes a required `--summary FILE`: 1 to 3 lines of printable ASCII, each at most 74 characters, or exit 3. prompt2.md carries it under `## Summary shown at approval`, and the implementer note tells the developer to stop and report if the plan contradicts it.
- `approve <id> prompt2` shows one screen from `prompt2_screen_lines()`: the session and repo; HEAD, branch, a clean tree and the sandbox, or `NO SANDBOX` and the waiver's hash; which planners ran and how each ended; the chosen plan, `OVERRIDE` first when it is one; the summary; the files, gate paths first; the self-tests; the developer, its timeout and its cap for each of its three attempts; and prompt2.md by path and sha256. Then the code line. Lists fold into "+k more" naming where the rest is, and a flag never sits where clipping could cut it.
- `screen_problem()` refuses more than 15 lines, a line over 80 columns, or a character outside printable ASCII, and `approve` then writes no receipt. The inputs are bounded first, so it is a backstop; a raised fold limit proves it fires.
- The receipt is `prism-receipt 2` and adds `screen_sha256`, the hash of every line above the code, `comparison_sha256` and `prompt1_binding_sha256`. `implement` renders the screen again and refuses "changed screen", and refuses a changed comparison or binding on record or on disk. This follows OWASP's transaction-authorization rules: show the significant data, bind the approval to it, and reset the approval on any change (reference 1).
- `screen <id> prompt2` prints that screen with `XXXXXX` for the code. It needs no terminal, takes no lock, writes nothing to the session or the checkout, and cannot approve. The Orchestrator runs it before it hands over `approve`. Like `approve`, its level probe makes and removes a directory under the overlay root.

### 4. Selection for `tools/prism/`

- `tools/prism/` leaves `RUN_ALL_PATHS`. `tools/prism/self-test-map.toml`, schema 1, has one `[opens]` row per tracked file there, naming in table order the host self-tests measured opening it. A changed file selects its row, every gate-profile self-test, which the canary cannot watch, and the canary `--only` the host self-tests chosen.
- Everything runs, saying why, for a change to `agent-run.py`, `agents.toml`, `self-test-map.toml` or `canary-gate-test.sh`, which decide or measure selection and have no row; for a `tools/prism/` file with no row or a row with no file; and for a map that is not TOML or schema 1, or holds a row outside `tools/prism/`, a name that is not a host self-test, or names repeated or out of order. The other run-all paths still run everything. `covers` and `stage_reads` may not name a path under `tools/prism/`.
- A row leaves out a self-test whose `covers` already select it for that file, or whose `stage_reads` name it: those open it only to repeat a stage `make verify` has just run, which ADR-0027 section 4 already lets select nothing. Without this, `structure` and `security`, with `stage_reads = ["*"]`, would sit in every row (M72).
- The full canary checks the map both ways (an open its row leaves out, a row naming a self-test that never opened the file) and that its keys are exactly the tracked files but the four, and prints the corrected rows. The scoped canary runs in the same gate stage: it is green only on exit 0 and a last line naming exactly that set, `canary-gate-test: OK - N/N checks passed, only: <names>`, and it has no baseline.
- Reads through git count (M71). Each canary clone unpacks its packs so every object is loose, turns automatic gc off, and watches each `tools/prism/` blob's inode for IN_OPEN and IN_ATTRIB; an open of a pack counts as reading every file there. Plan 1 proposed directory watches with an IN_ATTRIB link-count signal, and the measurement showed a directory watch misses a hard-linking clone, so the watch is per inode. The one channel not measured, an overlay's backing file, is the residual worktree reads already carry.

### 5. The loop's text, and the end block

- `ORCHESTRATOR.md` opens with three fixed blocks, "The human's part" (four items, the 1.40b interim and the `waive` exception), "When you ask the human" (three cases) and "Your final message" (at most five lines), and the human-only list is `approve <id> prompt2`, the end block and `waive`. Steps keep their numbers, and texts a to h and g.1 are unchanged.
- `write_report` ends a reported, all-green session's report.md with `## Accept and push`: one fenced `&&` chain, accept, then `cat` and `ssh-keygen -Y sign`, then push, under a comment line naming any ADR the commit proposes and how to add `--adr-accept NNNN`. The shell reads the whole chain before it runs any of it, so the passphrase prompt reads the terminal, not the rest of the paste. The Orchestrator copies it verbatim, after handing the human the ledger line and the ROADMAP stamp to commit as one `Bookkeeping for session <id>` commit on top, which `accept` and `push` already allow.

### 6. Deviations

| # | From | To | Why |
|---|---|---|---|
| D46 | ADR-0004: `cs` uses ruff's cache | `--no-cache` on every ruff call | M66, M69 |
| D47 | ADR-0023 section 3: two human approvals per cycle | One, at Prompt #2; Prompt #1 is bound, not approved | L49 |
| D48 | ADR-0025 sections 1, 2 and 9: `approve prompt1` writes the receipt `start` checks | `draft` writes the binding `start` checks; `approve prompt1` exits 2 | L49 |
| D49 | ADR-0026: `approve prompt2` shows the whole prompt; receipt version 1 | A 15-line screen naming the prompt by path and sha256; receipt version 2 binds the screen, comparison and binding | L49 |
| D50 | ADR-0027 sections 4 and 5, and D35: `tools/prism/` runs every self-test | The map, the scoped canary and reads through git | L49 |
| D51 | ADR-0028: the prompt audit never refuses | A missing Prompt #1 text is refused | L49 |
| D52 | ADR-0028 Context (L23): additive, and only Step 2's clarifying questions narrow | The human's part narrows to four items. request.md, Prompt #1, the planners and the plan choice become the Orchestrator's, and one-off questions are limited to three cases | L49 |
| D53 | ADR-0028 section 2 (L55): Steps 6-12 are not narrowed, and a planner's own question is relayed in its words | Only a planner question that falls in the three cases reaches the human, in the plan's words. The Orchestrator decides every other one between the plans and says why (ORCHESTRATOR.md:63) | L49 |

### 7. Self-test

`cs-gate-test.sh` pins `--no-cache` on all six ruff calls and proves a stale read-only cache, a poisoned cache and a clean tree, each with a sabotage. `agent-run-gate-test.sh` covers the binding and its refusals (groups 20 to 22), the screen and `screen` (group 21), the real hook through the runner's commit (group 42) and the end block pasted on a pty with a passphrase key (group 43). `orchestrator-gate-test.sh` pins the three blocks and the loop's verbs, walks the loop with exactly one approval and the pasted block, and selection by the map (group 13). `canary-gate-test.sh` adds the map's checks, `--only` and controls for each.

## Consequences

- A cycle asks the human for one typed code and one paste, plus the bookkeeping commit until 1.40b.
- The planners now run on the Orchestrator's say-so. They stay read-only, capped and audited, and the one approval binds what they were sent.
- A change to one `tools/prism/` gate runs that gate's self-test, `secrets` and `agent-run`, which open every file there, `test`, and the scoped canary. That is less than all 18, but `agent-run` runs twice (M73).
- The map can go stale only by a change the scoped canary or the full canary measures at once, and every doubt still runs everything.
- Rows for the 8 self-tests that need bubblewrap were not measured on the host that wrote this ADR; the first full canary on the host checks them and prints any correction.

## Alternatives considered

- **A sandbox-owned throwaway cache** (a tmpfs over `.ruff_cache` in the gate profile). It fixes only the bubblewrap path: a detect-only host would still let the developer's process write the cache the host then trusts, and the runner would depend on ruff's cache path.
- **Keeping Prompt #1's approval.** The planners cannot write and are capped; the binding and the receipt's link to it keep what ran on record.
- **Per-test lists in `agents.toml` instead of a map.** They cannot say "never measured", which is what makes a new file run everything.
- **Treating any read through `.git` as unmeasurable.** Every self-test runs `git status`, which opens the pack's index, so every self-test would run on every `tools/prism/` change; M71 showed the reads can be attributed.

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

- `docs/ROADMAP.md` line 49 (Session 1.40a.1).
- [ADR-0004](0004-ruff-code-style-gate-and-uv-dev-tools.md), [ADR-0023](0023-orchestrator-cli-design.md), [ADR-0025](0025-planning-phase.md), [ADR-0026](0026-implementation-phase.md), [ADR-0027](0027-orchestrator-loop-and-self-test-selection.md) and [ADR-0028](0028-loop-fixes-and-read-only-fetch.md), the last also in D51, D52 and D53. All stay as written.
- **This change's files:** `ORCHESTRATOR.md`, `AGENTS.md`, `Makefile`, `docs/GATES.md`, `docs/AGENT-REFERENCE.md`, `docs/SETUP.md`, `ledger/README.md`, `docs/adr/README.md`, this ADR, and under `tools/prism/`: `agent-run.py`, `agents.toml`, `self-test-map.toml`, `canary-gate-test.sh`, `agent-run-gate-test.sh`, `orchestrator-gate-test.sh` and `cs-gate-test.sh`.

1. OWASP, [Transaction Authorization Cheat Sheet](https://cheatsheetseries.owasp.org/cheatsheets/Transaction_Authorization_Cheat_Sheet.html), sections 1.1, 1.5, 2.3 and 2.6.
2. OWASP, [LLM06:2025 Excessive Agency](https://genai.owasp.org/llmrisk/llm062025-excessive-agency/).
3. Ruff, [settings: cache-dir](https://docs.astral.sh/ruff/settings/), and the source at <https://github.com/astral-sh/ruff>.
4. Gligoric, Eloussi and Marinov, "Practical Regression Test Selection with Dynamic File Dependencies", ISSTA 2015; Celik et al. on missed dependencies in file-level test selection. Both as plan 1 cites them, from search summaries.
5. Linux man-pages, [inotify(7)](https://man7.org/linux/man-pages/man7/inotify.7.html): what this ADR uses of it is measured in M71.
