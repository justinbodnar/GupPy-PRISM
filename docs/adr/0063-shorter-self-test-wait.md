---
id: "0063"
title: "Shorter self-test wait"
status: proposed
notes: "Amends ADR-0027 (part-level selection for agent-run), ADR-0029 (scoped canary --parts and --groups), ADR-0041 (section 1 early check before review, section 3 canary borrowing allowance, section 9 --limit), and ADR-0044 (section 1 updated seeds and simulated pass-time bound)."
date: 2026-12-25
deciders: [Justin Bodnar]
governs: [all]
---

# ADR-0063: Shorter self-test wait

- **Status:** Proposed
- **Date:** 2026-12-25
- **Deciders:** Justin Bodnar

## Context

On 2026-12-24, an idle full self-test pass on commit `26aee5d` took 2404 s (about 40 minutes). On 2026-12-25, three passes beside another project's runner cycle took 2295 s, about 2340 s, and 2365 s. ROADMAP Session 1.02 requires three improvements without dropping any case or loosening any check:

1. Cut a full self-test pass on an idle host to at most half the 2404 s baseline (`PASS_LIMIT_S = 1202` s).
2. Run only the self-tests a change can turn red, narrowing `tools/prism/agent-run-gate-test.sh` below the whole-file level.
3. Catch a red new or changed self-test case before spending an independent review round.

Measurements on the 8-core, 31 GB host (16 GB tmpfs `/tmp`) showed three structural bottlenecks:

- **Repeated compilation of `tools/prism/agent-run.py`.** The six `agent-run` parts accounted for roughly 62% of pass work (7170 body-seconds in the pass, 2560 s alone). Running the 20,230-line script as `__main__` with `-B` recompiled from source on every start (~0.30 s per start vs ~0.004 s loading marshalled bytecode), across roughly 988 runner invocations per full run plus two `_supervise` spawns per cycle.
- **Two rigid job pools.** The canary ran in its own pool capped at `--jobs = PEAK_TEST_BODIES - (width - 1)` (6), while the top-level pool ended around 1476 s and left its five slots idle until the canary finished at 2404 s.
- **Whole-file selection and late self-test feedback.** A one-line edit inside one case group of `agent-run-gate-test.sh` (such as `26aee5d`, changing case `16aj`) selected all 6 `agent-run` parts and all 6 nested canary parts. Furthermore, because bubblewrap cannot nest in the developer's sandbox, red cases and undeclared reads were only discovered after the independent review ran.

## Decision

We amend ADR-0027, ADR-0029, ADR-0041 and ADR-0044 (leaving those accepted ADRs unedited) with four coordinated changes:

### 1. Cached runner bytecode in `agent-run-gate-test.sh`

The preamble of `tools/prism/agent-run-gate-test.sh` writes a launcher into the run's private mode-0700 `$TMP` directory and routes its `ar*` helpers through `"$PY" -I -B -S "$LAUNCH" "$CACHE" "$SCRIPT_UNDER" ...`.

- The launcher compiles the script's exact bytes once with the real script path as filename and stores marshalled code under a key of `sha256(bytes)`, `sys.version` and `importlib.util.MAGIC_NUMBER`, with a header carrying the source hash, version key hash and payload checksum.
- A cached entry is loaded only if the cache directory is owned by the current user with mode `0700`, the entry is a user-owned regular file with no group/other bits, the source and version hashes match, and the payload checksum verifies. Any failure recompiles and never loads.
- It executes the code in a fresh `__main__` module with the real `__file__` and `sys.argv = [script, ...]`.
- `tools/prism/agent-run.py` makes one narrow accommodation: in `launch_supervisor`, if the global `__prism_code_cache__` is a 2-tuple of non-empty strings, the `_supervise` child starts through the same launcher and cache; otherwise production `argv` is unchanged.
- Direct invocation remains exercised by group 19 and case `81a`, and the script prints `runner startups: N, compiled: M` before its verdict line.

### 2. Borrowing pool and pass resource measurement

- Both `run_self_test_pass` and `self-tests --run` write an `allow` file inside a private temp directory and pass `--allow-file F` alongside `--jobs` to `canary-gate-test.sh`.
- While any top-level body remains queued, `allow` stays at `max(1, PEAK_TEST_BODIES - (width - 1))`. Once the top-level queue empties, each ending non-canary body raises `allow` to `PEAK_TEST_BODIES - top_running`, capping total concurrent bodies at `PEAK_TEST_BODIES` (11). The runner never waits on the canary's slots, so a killed canary cannot hang the pass.
- Each body's user+sys CPU time across its reaped process tree is collected via `os.wait4(pid, WNOHANG)` without altering `stop()`. A 5 s sampler records 1-minute load average at start and end, peak `/tmp` usage (`os.statvfs`), minimum `MemAvailable` (`/proc/meminfo`), total CPU and core utilization (`CPU / (wall * cores)`) in `state.json` (`gates.self_test_pass`), `report.md` and `self-tests --run --time`.
- `PASS_LIMIT_S = 1202` is recorded with `over_limit` in `gates.self_test_pass` (informational, never red on wall time alone because host load varies). `self-tests --run --limit S` exits 1 with `FAIL - wall time W s over S s` when exceeded. Case `81h` enforces a load-independent static bound: longest-first simulation of `SELF_TEST_SEED_SECONDS` on `SELF_TEST_JOBS` slots must stay at or under `PASS_LIMIT_S`, and each `agent-run` part's seed must be at least the sum of its `GROUP_SECONDS`.

### 3. Part-level selection for `agent-run-gate-test.sh`

- `agent-run-gate-test.sh --print-cut N [FILE]` prints each group's part (`p/N`), case count and line range, each top-level function's line range (preamble and case-body, heredoc-aware), and the shared groups (`03 19`), reusing `shard_groups` without requiring bubblewrap.
- `agent-run.py` computes the identical cut purely in Python (`compute_script_cut`, verified against `--print-cut N` for `N` from 1 to 9 by case `63m`) and never executes developer-editable `agent-run-gate-test.sh` on the host during selection or early-check planning.
- When `tools/prism/agent-run-gate-test.sh` is the sole reason `agent-run` was selected and every `git diff -U0` hunk lies inside non-shared group bodies outside function definitions, preamble, `PLAN` and `GROUP_SECONDS` (with pure deletions counting against both neighboring lines), `select_self_tests` narrows `agent-run` to the `--shard k/6` parts owning those groups, plus the part owning group 00, whose cases check the whole file (`00ac` counts every sabotage target and helper call in it). A hunk on a here-document line that `shard_copy` and `groups_copy` copy into later parts as a function definition counts as one. Any other hunk or unreadable diff/cut fails closed to all parts.
- On a part subset, each part is green only when its count equals its exact `PLAN` share (from `--print-cut N`, plus 1 on the last part for the completion case).
- `canary-gate-test.sh` gains `--parts NAME=i[,j...]` (and `--groups G[,G...]`). On part- or group-scoped `agent-run` runs alone, the `dead` covers and `tools-dead` map checks are logged as `not checked on parts` (because unrun parts open nothing) and still run on every full canary; verdict, marker, `undeclared`, `tools-undeclared` and exact `PLAN`-share checks always run. A run with no `--only` prints the full verdict, so it refuses `--parts` and `--groups` with exit 2.

### 4. Early check before the review

- In `run_implementation`, immediately after `run_gates` (when `table`, `verify` and `security` are green) and before `review_gate`, the runner runs an early host check covering each self-test script touched since the previous attempt (plus any item red in the previous early check): `--groups` of changed groups and groups naming changed functions for `agent-run-gate-test.sh`, the whole script for any other non-canary self-test (in the gate profile if `profile = "gate"`), and a scoped canary `--only` those host scripts (with `--groups` for `agent-run`).
- A red early check returns to the developer like a red verify, consuming an attempt, skipping the review for that round, and including FAIL lines and log tails in feedback.
- A `--groups` run cuts every group it was not asked for down to its function definitions, so each group must stand alone, and state that groups share is set before the cases. On 2026-12-25 every group was run alone: groups 18, 57 and 67 leaned on an earlier group, and the guard group read only a full run's verdict lines. All four were fixed, and case `81o` pins the guard group. From here the early check keeps it so: a change that makes its group lean on another is red before the review.
- An early check still red on the last attempt ends the cycle `red_gate` with no review of that commit. The review record says `not_run` and keeps the rounds and findings it already holds, as it does after a red `make verify` (case `81n`).
- A whole non-sharded script that passed early on the same commit is carried into the self-test pass marked `early` so it is not run twice. The early check only adds coverage; the pass still runs its full selection.
- `selection_block` in Prompt #2 informs the developer that changed scripts and `agent-run` groups run before the review.

## Consequences

- **Before (measured):** 2404 s idle full pass (`26aee5d`, 2026-12-24); 2295–2365 s loaded passes (2026-12-25); `agent-run` 6 parts = 7170 s in pass / 2560 s alone; canary ended at 2404 s; last non-canary body ~1476 s.
- **After (predicted):** code cache removes ~45–50% of `agent-run` CPU (counted twice: top-level and canary), and slot borrowing eliminates the canary's 6-slot tail; predicted `SELF_TEST_SEED_SECONDS` simulate to 1150 s (<= 1202 s). The Orchestrator records the measured idle host run (`self-tests --run --time --limit 1202`) after landing; if it misses 1202 s, the pass's resource breakdown shows where time went.
- **After (measured):** on 2026-12-25, `self-tests --run --time --limit 1202` on `e051079`, with nothing else running on the host, took 1879 s. That is 22% under 2404 s and 677 s over the 1202 s target, so Session 1.02's first outcome is not met. The pass used 11130 CPU-seconds, 74% of the host's 8 hardware threads on 4 cores, and the canary, which runs every host self-test a second time under its watch, used 5736 of them. The six `agent-run` parts took 604 to 885 s each beside it, against seeds of 294 to 317 s, so the simulated bound of case `81h` holds for the predicted seeds only. 11130 CPU-seconds on 8 threads is 1391 s at best, so no schedule reaches 1202 s on this host: that takes less work, and the largest single share is the second run of every self-test.
- A one-case edit in `agent-run-gate-test.sh` runs 1 or 2 `agent-run` parts, its group's and group 00's where that is another, and as many nested canary parts, instead of 6 + 6. `26aee5d`, in group 16, runs 1 + 1.
- **Trust:** the early check runs self-test scripts the developer changed on the host, outside the sandbox, before any reviewer has read the commit. Until this change a commit reached the host self-tests only after a review with no major open, or with the review switched off by the human. The developer can still change only the files Prompt #2 lists.
- Red new/changed cases and undeclared reads fail before incurring a review round.
- No case is dropped, `PEAK_TEST_BODIES` (11), `SELF_TEST_JOBS` (6), the shard count (6), and `self-test-map.toml` schema (1) stay unchanged.

## Alternatives considered

- **Reusing canary nested runs as pass verdicts (single-run pass):** rejected in ADR-0044 because planted markers can fail lint and `stat` snapshot swaps trip `guard-i`.
- **Caching canary read sets across passes:** rejected because stale read sets would silently hide newly introduced undeclared reads.
- **Changing `PEAK_TEST_BODIES`, `SELF_TEST_JOBS`, or shard count without measurement:** deferred until the new pass resource metrics provide real CPU, memory and `/tmp` evidence.
- **Group- or part-level selection for other self-tests:** out of scope; `agent-run` is the sole sharded self-test and ~62% of pass work.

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

- ADR-0027 (`docs/adr/0027-orchestrator-loop-and-self-test-selection.md`)
- ADR-0029 (`docs/adr/0029-hands-off-loop-part-1.md`)
- ADR-0041 (`docs/adr/0041-faster-cycles.md`)
- ADR-0044 (`docs/adr/0044-faster-cycles-again.md`)
- Python `marshal` documentation: <https://docs.python.org/3.13/library/marshal.html>
- Celik et al., Ekstazi / safe regression test selection: <https://par.nsf.gov/servlets/purl/10055460>
- Gligoric et al., file-dependency test selection: <https://typeset.io/pdf/practical-regression-test-selection-with-dynamic-file-28si4g2dlc.pdf>
