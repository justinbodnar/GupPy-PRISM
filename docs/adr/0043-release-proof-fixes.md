---
id: "0043"
title: "Release proof fixes"
status: accepted
notes: "Amends ADR-0039 Decision 8, the ETA's lines, as Decision 5 below says. ADR-0039 is not edited."
date: 2026-11-25
deciders: [Justin Bodnar]
governs: [all]
---

# ADR-0043: Release proof fixes

- **Status:** Accepted
- **Date:** 2026-11-25
- **Deciders:** Justin Bodnar

## Context

`docs/ROADMAP.md` Session 1.48 (line 59) asks to fix the release proof's defects, [ADR-0042](0042-release-proof.md) "Defects found" R1 to R6, so that every self-test passes on a new copy, the ETA never contradicts itself, and INSTALL.md works on a host that already has an approval key. ADR-0042's full pass on the copy ran 1591 s with 5 of 19 self-tests red: init (R1), orchestrator (R2), agent-run case 51u (R3), and the worktree checks of structure, agent-run and canary (R4). R5 is in `agent-run status`, and R6 is in the text of INSTALL.md and `docs/SETUP.md`.

The causes, from the code:

| Defect | Cause |
|---|---|
| R1 | The init self-test's fixture is the live checkout's tree (`template_of`). On a copy that tree holds the copy's own committed module ADR, so each confirmed `make init` reaches `module_plan` and refuses, rightly: "is committed, and an ADR file is never renamed". 02f and 02g fail because the copy's names are not in its `inherited_names`. |
| R2 | Case 02az needs at least one dated ledger line, and a new copy's ledger is its title alone. |
| R3 | Case 51u pins `stat -c %a` to 755. Git keeps only the execute bit, so the rest of the mode is the clone's umask. |
| R4 | `test-gate-test.sh`'s version probes ran the real `.venv` with bytecode on, before its own snapshot, so on a cold `.venv` they wrote `.pyc` files that the self-tests running beside it counted as a changed worktree. Two more runs had bytecode on: its `coverage json`, which adds nothing after the probes, and the init self-test's `-I` run, which `PYTHONDONTWRITEBYTECODE` cannot reach, and which wrote once R1 let it run. |
| R5 | `eta_elapsed` rounds down and `eta_duration` rounds up, so 102 s past a figure of 68 s printed "has run 1m, past the longest seen, 2m". |
| R6 | SETUP.md's `ssh-keygen` line runs whatever is there, and INSTALL.md step 5 points at it. |

## Decision

### 1. The init self-test on a copy (R1)

`template_shape` in `tools/prism/init-gate-test.sh` puts a copy's tree back in the template's shape before any fixture is made. It acts only when the tree's `repo` is not one of its own `inherited_names`, so in the template it changes nothing. It reverses what the copy's own `make init` recorded, in six edits:

1. **names:** the copy's repo, its PEP 503 form and its module join `inherited_names`.
2. **sample:** ADR-0001 is accepted again, in its front matter, its Status line and its Index row.
3. **module-adr:** the module ADR that ADR-0001's `superseded_by` names, and its Index row, are removed.
4. **roadmap:** a stand-in `docs/ROADMAP.md`, where the copy has none.
5. **approver:** a synthetic approver key, where the copy's approvers file has none.
6. **reviewer:** `[reviewer]` is init's claude-code default again.

Each edit finds its anchor exactly once, or the shaping writes nothing, names the anchor and the self-test exits red. Case 04h now compares `inherited_names` with the shaped template, as 04p, 04q and 10l already compared their tables.

Plan 4 also named `[developer]`. The round trip below proves that edit unnecessary: its copy has a codex developer, and the round trip is green without it, so it is not made.

**Group 12** proves the shaping in the template and on a copy alike. 12a: shaping acts only on a copy, and a shaped tree shaped again is unchanged. 12b: a fixture copy that init made with every answer that leaves the most to undo (another repo, a codex developer and reviewer, no ROADMAP, no approval key), committed and shaped again, gives the first init's results (02f, 04a, 04m, 04p, 04q, 04s, 04u, 08d). 12c to 12h: with each edit left out, at least one of them is red. 12i: a missing anchor is refused by its name, after the edits before it were worked out, and nothing is written.

A pass on a copy means: the copy's own `init-repo.py` still installs a template-shaped tree.

### 2. Case 02az on an empty ledger (R2)

02az needs a number printed, then equality with every line of the ledger that starts with a date, with no `> 0`. The real ledger is still read, so `ledger/` stays a true `covers` entry. 02bc: a ledger that is its title alone gives 0 sessions, which equals its 0 dated lines. 02bd: a mixed ledger counts its three dated lines exactly. 02be: a dated line the runner does not count as a session turns the comparison red.

### 3. Case 51u on any umask (R3)

`wrapper_ok` checks that the wrapper is tracked 100755 and that its owner can run it, with the three text checks 51u had. 51aa: checked out 755, 775 or 700, it passes. 51ab: checked out 644, it fails. 51ac: tracked 100644, it fails.

### 4. Bytecode (R4)

The writers are fixed and the checks stay as strict as they were. `test-gate-test.sh` exports `PYTHONDONTWRITEBYTECODE=1` after its scrub and takes its snapshot before its version probes. The init self-test runs the real `.venv` only through `venv_py`, with `-I -B`. Detectors that work on a warm `.venv` too, where a snapshot sees nothing: test cases 15d and 15e run the probes again with bytecode sent to an empty `PYTHONPYCACHEPREFIX`, and the control without the variable must write some; init case 00j does the same for `venv_py` with `-X pycache_prefix`. Canary case 04 prints the snapshot diff when it is red. `docs/SETUP.md` "Self-tests on their first run" says that `-I` needs `-B`.

### 5. The ETA's lines (R5; amends ADR-0039 Decision 8)

- **Past a figure, in whole seconds.** A running step is past its figure only when its time run, rounded down to the second, is more than the figure, rounded up to the second. Otherwise what is left is at least 0, and its duration is at least 1m.
- **The exceeded line.** It prints the time run rounded down and the figure rounded up, in minutes where those still show the time run as the larger, and otherwise both in seconds: "has run 102s, past the longest seen, 68s of 1 sample(s)". It names the figure for what set it: "its cut-off of X" for a planner its grace will cut, "its estimate of X" for a step of parts, such as a self-test pass, "the longest seen, X of N sample(s)" or "its cap of X".
- **Each duration and its clock time.** The clock time is now, rounded up to the minute, plus the minutes the duration prints, so every pair a status prints implies the same now.
- **Kept:** the head's "running X", rounded down; the two figures, by history and by budget, which may differ; and no rework part on an exceeded line.

Rounding both sides the same way is not enough: 102 s against 68 s would give "1m, past 1m" or "2m, past 2m".

Cases: 62ay, R5's own sample through `status`; 62az, a planner at its figure to the second, through status's own `eta_text` at a clock the case fixes, because a real clock cannot hold a running step there; 62ba, the cut-off; 62bb, a self-test pass's estimate; 62bc, the property, over a grid of times run, figures and clocks for a single step, a step of parts and a planner with and without a cut-off, by history and by caps; 62bd to 62bf, each old rule restored on a copy of the runner turns 62bc red.

### 6. An existing approval key (R6)

The key stays where `close` looks for it, `~/.ssh/prism_approval`, and one key serves every copy on a host. Each copy trusts only the keys its own approvers file lists, and an accept names the repository it was signed for; a key that is exposed must be replaced in every copy that lists it.

`docs/SETUP.md` "The approval key" has five blocks. The first runs `ssh-keygen` only when neither half exists and neither is a symlink, and otherwise says to keep the key or to stop. The second checks that the public half the private key holds, through `ssh-keygen -y`, is the `.pub`'s, and on a mismatch or a missing half says to stop and change nothing. A private half that `ssh-keygen` cannot read is neither: it says `NOT checked`, to run again, because a mistyped passphrase gives it. The first version took that for a mismatch, and the text called a mismatch a key to replace, so one typing error could retire a good key (review finding d20439170dee). The text now says that a stop is not by itself a reason to replace a key, and which reasons are. The third makes a missing `.pub` from the private half, only where no `.pub` or link is there, and says `NOT made` when the private half cannot be read. The fourth replaces a key: it moves what is there to a new name, by the time, refuses a name that is taken, and then looks whether the old key is gone, saying `NOT moved` when it is not. The first version of this section had two `mv -n` lines to a fixed `.old` name and no such look; on a second rotation `mv -n` skips both and exits 0, and the first two blocks then say to keep and reuse the exposed key (review finding 806ae47be66b). A copy trusts the old key until the commit that deletes its line is pushed, and the by-hand block only adds a line, so the fifth, run in each copy after the push, names each public half set aside that the upstream's approvers file, the one the runner reads, still lists. No block overwrites a file, and none relies on `ssh-keygen`'s own overwrite question. INSTALL.md step 5 says to keep an existing key, check the pair and print its public half; the human runs the block, and the agent never checks.

Init cases 07k to 07y run the five blocks from SETUP.md with `sh`, under fixture HOMEs whose `ssh-keygen` is a stub that logs its calls: a fresh host calls it once; an existing pair, a `.pub` alone, a private half alone and a symlink call it never and stay byte for byte; with its guard removed the first block turns 07l red; the check says reuse only for a matching pair; the third block never writes over a `.pub` or a link; the fourth moves a pair, one half or a link aside whole, also beside an earlier rotation's `.old` files, and says `NOT moved` where its name is taken or `mv` does nothing (07t, 07u); 07v restores the first version, which turns 07t red; 07w and its sabotage 07x cover a private half that cannot be read; and 07y finds an old key that the upstream still lists, kept or deleted and not pushed. None names the real `~/.ssh`.

### 7. What proves it

Measured on 2026-11-25 in the developer's sandbox. `bwrap` cannot start there, so the agent-run and orchestrator self-tests cannot start. The full pass on a new copy is the Orchestrator's, on the host, after this commit, and is not recorded here.

- **In this repo:** init has 183 cases, 177 green; the six red, 04v, 04w, 05a, 05c, 05d and 06c, run under `bwrap`, and are the six that were red before the change, of 158 (30 s before, 46 s now). test: 100 of 100 (38 s). Canary `--only init`: 21 of 21 (49 s), so init's map rows hold; the other rows were not measured. agent-run `--check-targets`: 265 helper calls, 0 stale.
- **The rehearsal copies,** not committed: clones made under umask 0002, each laid out as "Use this template" lays out a copy, with one "Initial commit", then `make init` with INSTALL.md's example answers and a maintainer, `uv.lock`'s root package name line set as `uv lock` would set it (there is no network), and the real `.venv` copied with every `__pycache__` removed, all committed. The wrapper's mode there is 775. Two names: `Rehearsal-Copy`, and `Example-Project`, INSTALL.md's own.
- **R1:** of ADR-0042's 48 red checks, a copy of the old code has 47 red; 06e is green there only because that copy's approvers file has no key. With this change, `Rehearsal-Copy` has 46 green, and 05a and 06c red, which run under `bwrap`. `Example-Project` has 42 green, and red 04s, 04t, 06i and 11i, the known limit under Consequences, besides 05a and 06c. Group 12 is green in this repo and on `Rehearsal-Copy`; on `Example-Project`, 12b is red on 04s. The six `bwrap` cases were also tried on `Rehearsal-Copy` in two scratch runs of an edited self-test with the seal removed, which is weaker evidence: in the first, 04w, 05a, 05c and 05d passed, and 04v and 06c failed for want of the `.venv` the seal binds; in the second, with a link to it left in the fixture, 04v and 06c passed, and the link itself broke seven other checks, 05a among them.
- **R4:** on a cold `.venv`, the old version probes alone wrote 103 `.pyc` files, as many as ADR-0042 counted: 61 after `pytest --version` and 103 after `coverage --version` (coverage 42, _pytest 23, pygments 21, pluggy 13, iniconfig 3 and one at the top of site-packages). `coverage json` added none after them, and 42 when run alone on a cold `.venv`. The old `test-gate-test.sh` still passed its own worktree check. The old init self-test wrote none on a copy, because every confirmed init refused before its `-I` run. With this change, on a cold `.venv`, every self-test that starts in the sandbox, run one at a time with the `.venv` listed before and after, wrote nothing there: structure, readme-sections, cs, imports, types, test, secrets, audit, security, hook, deploy, doctor, context-stats and init. graph and e2e do not start there: the graph tool and the browser build each need the network.
- **Reds in four self-tests this change does not edit:** in a clone of the commit before this change and a clone with it, both under `/tmp`, doctor (5), context-stats (3), deploy (3) and security (36, 07h among them, which `docs/SETUP.md` says fails under `/tmp`) fail on the same cases, compared by full name, so none comes from this change. 15 of them name `bwrap` in their own output. Most of security's others are bare-semgrep companions, and why they are red in the sandbox was not traced.
- **R2 and R3,** whose self-tests cannot start there: on the copy's own one-line ledger, `legacy_lines`, the code that prints `recommend`'s ledger line, says 0 sessions, and 02az's new comparison holds, where the old one fails. `wrapper_ok` passes the copy's 775 wrapper, where the old `stat` check fails it, and 51aa to 51ac's fixtures give what Decision 3 says.
- **R5:** through the real `status`, on a fixture built as group 62 builds one, 62ay printed "has run 103s, past the longest seen, 68s of 1 sample(s)", and 62ba and 62bb printed the lines they check; `status` started no program but its interpreter (strace). 62az's lines came from `eta_text`, as its case takes them. The property held over 8708 exceeded lines and 10528 duration and clock pairs, and each of the three old rules, restored, broke it.
- **R6:** 07k to 07y are green in this repo and on both copies. Against the section as first committed, 07t, 07u and 07v are red; against it as committed after the first review round, 07q, 07u, 07v, 07w and 07y are. With the real `ssh-keygen`, a throwaway key in a temp dir and a terminal, a mistyped passphrase gave `NOT checked` and `NOT made`, the right one then answered, and `bad permissions` gave `NOT checked`; under strace no path of the real `~/.ssh` was touched. `zsh` was not tried.

### 8. After the review

The reviewer left three majors and seven minors open in the runner's record of the cycle that wrote this ADR. Two majors were already fixed in the commit it last read (d20439170dee, 806ae47be66b): the reviewer did not name them again, so they stayed open in the record. The rest were handled by hand in the same session, as a second commit:

- **440e63a38cea (major):** every `"$PY" -I` call in `test-gate-test.sh` now has `-B`. The four calls read only the standard library, so on this host none wrote into the `.venv`, but `-I` ignores `PYTHONDONTWRITEBYTECODE` and nothing else would stop a later import.
- **f9a2bb84b321:** `stage()` runs without the `PYTHONDONTWRITEBYTECODE` this file exports, so 15a and 15b see the Makefile's own pin.
- **cb76b961039c:** `docs/SETUP.md` says that a check that answers without asking for a passphrase means the key has none, and to replace it. No block calls `ssh-keygen` again to find this out, because that would need a second read of the key.
- **baafb43bfd91:** the check and public-half blocks refuse a symlinked half, as the make block does (07q, 07r).
- **245785142a3b:** when the `.pub`'s move does nothing after the private half has moved, the set-aside block puts the private half back (07u).
- **69df55fd81d3:** 62ay allows a run time of up to 180 s, the most the line is right for.
- **5878f739ef17:** a missing agent, approvers file or `src/` ends in `template_shape`'s message, not a traceback (12j).
- **62y, found by the full pass on a new copy:** the failing run's log did not show the two outputs, so the cause is inferred. `wait` and `status` read the clock at two moments, so a pair of figures can cross a minute between them. In a simulation, section 5's clock rule makes that likelier: over a 3 s gap, the old formatting differed in 5% of phases and the new in 10%. 62y now compares the first pair that did not cross a minute, up to five tries; a `wait` that prints something else differs every time.
- **6f3477ed6dc3:** not changed. `snapshot_diff` is a copy in two self-tests, like others in the repo, and a shared file would be a new dependency between them.

## Consequences

- A copy's full pass can be green. The init self-test on a copy proves its own `init-repo.py` against a template-shaped tree, not the template's commit, which GitHub's "Use this template" and a clone record differently.
- The six edits are this repo's init's record of a rename. A change to what init writes needs the same change to `template_shape`, and group 12 turns red until it has one.
- **A known limit.** A copy whose name appears in the template's own text, outside what init writes, fails four init cases (04s, 04t, 06i and 11i) and 12b on that copy, because rule 9 then finds the copy's name there. INSTALL.md's example answers named `Example-Project`, so a copy that took them verbatim was one; they now say `<repo>`, which init refuses. A copy named after another word in the text still is one. Not fixed here.
- Bytecode in the real `.venv` is now prevented where it was written, and detected in the two self-tests that wrote it. The worktree checks still miss the content, mode and time of existing ignored files, `.git` internals, anything outside the tree and anything before a snapshot; none caused R1 to R6.
- An ETA clock time can be up to a minute later than before: it is now rounded up first, then the duration added.
- Reconsider the shaping when init records what it renamed, and the copy pass when one is wanted on every full pass.

## Alternatives considered

- **Run the init self-test only in the template.** Its baseline is a minimum, so a skip on a copy would be red or need a lowered baseline.
- **Shape from the git root commit.** It differs between "Use this template" and a clone, and would test an old `init-repo.py`.
- **Test the copy as it is.** The rename refusal is right, and 06j tests it, so 46 expectations would need a second version.
- **Exclude `.venv` from the worktree checks.** It would hide what they exist to catch.
- **Set the bytecode variable in the runner's `tool_env`.** The `test` stage strips it, and a change for every body could alter other cases.
- **Round both sides of the exceeded line alike.** See Decision 5.
- **A separate or configurable approval-key path per copy.** `close` fixes the path, so a second name would break signing (Prompt #2 rejects it).
- **A permanent copy self-test.** It would roughly double the full pass, past ADR-0041's 35-minute target. The pass on a new copy is the Orchestrator's, once, after this commit.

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

- `docs/ROADMAP.md` line 59 (Session 1.48); [ADR-0042](0042-release-proof.md) "Defects found", R1 to R6.
- [ADR-0039](0039-runner-eta.md) Decision 8, which section 5 amends; [ADR-0041](0041-faster-cycles.md), the full pass's time target; [ADR-0034](0034-public-release-onboarding.md), `make init`.
- Python's command line: `-I` implies `-E`, so it ignores every `PYTHON*` variable, `PYTHONDONTWRITEBYTECODE` included, and `-B` stops bytecode. Checked here: `.venv/bin/python -I -X pycache_prefix=<dir> -c 'import yaml'` writes `.pyc` files there, and with `-B` none (case 00j).
- No external source was fetched for this ADR.
