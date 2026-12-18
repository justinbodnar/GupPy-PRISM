---
id: "0012"
title: "Gate runner hardening against make's environment"
status: accepted
date: 2026-11-03
deciders: [Justin Bodnar]
governs: [all]
---

# ADR-0012: Gate runner hardening against make's environment

- **Status:** Accepted
- **Date:** 2026-11-03
- **Deciders:** Justin Bodnar

## Context

`docs/ROADMAP.md` Session 1.25 (line 32) hardens the pre-commit hook and `make verify` so that make's own environment cannot empty the chain. ADR-0011's Consequences recorded the hole ("Known chain-wide limit"): `MAKEFLAGS=i` printed the green line over a failing chain, `MAKEFLAGS=n` ran nothing and exited 0, and `SHELL=/bin/true` passed every stage that did not pin its shell. Line 5 requires a comparison against the ForgeKit counterpart (commit 8ba48d5) and a CLI self-test.

**ForgeKit's counterpart:**

- **`.githooks/pre-commit`** (bash) runs a direct gitleaks scan, check-structure, markdownlint (falling back to `npx --yes markdownlint-cli2`), then `composer prism:verify --no-interaction`.
- It has a **warn-and-skip path**. A copy run in a scratch repo with no `vendor/` and a manifest whose `prism:verify` is `false` printed `Skipping prism:verify here` and exited 0, so the commit would land with no gate at all. The npx fallback fetched markdownlint-cli2 0.24.0 from npm during that run.
- It clears no environment.
- **Composer has the same kind of hole** (measured on a toy project, Composer 2.9.5, PHP 8.5.12):
  - `COMPOSER=alt.json` runs another manifest's `prism:verify`, which exits 0;
  - `PHP_BINARY=/bin/true` turns every `@php` script into `/bin/true`, which empties ForgeKit's secrets, readme-sections, test and e2e stages;
  - `COMPOSER_BIN_DIR=<dir>` is prepended to the scripts' `PATH`, so a bare `semgrep` (`prism:security`) resolves to a fake;
  - `COMPOSER_PROCESS_TIMEOUT=0` is inert.

  These are reported, not fixed.

**Measured on 2026-11-03 on the dev host:** GNU Make 4.4.1, `/bin/sh` = dash, `env` = uutils coreutils 0.10.0.

- **The method:** copies of the real Makefile and hook in a throwaway git repo whose tools are stubs that print the pinned versions. Every stage's real recipe runs, in 0.06 s for the chain, and any stage fails on demand.
- **The verdicts:** "FALSE OK" means exit 0 with `verify: OK - all 11 stages exited 0` printed; "FALSE PASS" means exit 0 without it. Each channel was run with `cs` failing, both directly and through a real `git commit`.

| Channel | Before: direct `make` | Before: the hook |
|---|---|---|
| `-i`/`--ignore-errors`, in the argv, `MAKEFLAGS` or `GNUMAKEFLAGS` | FALSE OK | FALSE OK |
| `-n`/`--just-print`/`--dry-run`/`--recon`; `-t`/`--touch` | FALSE PASS: nothing runs | FALSE PASS |
| `-q`/`--question`; `-k`/`--keep-going` | exit 1; exit 2 after running past the failure | blocked |
| `-e`/`--environment-overrides` with `RUFF_PIN_CHECK=: RUFF=/bin/true` in the environment | FALSE OK | FALSE OK |
| `--eval=.IGNORE:` / `-E` | FALSE OK | FALSE OK |
| `-o`, `--old-file`, `--assume-old`, `-W`, `--what-if`, `--new-file`, `--assume-new` (none of them shows in `$(MAKEFLAGS)`) | FALSE OK: the stage never ran | FALSE OK |
| `VAR=value` on the command line or in `MAKEFLAGS` (`RUFF_PIN_CHECK=: RUFF=/bin/true`, the `:=` forms; `HOME=<fake gitleaks>` with `secrets` failing) | FALSE OK | FALSE OK |
| `make -i verify MAKEFLAGS=` (blanks `$(MAKEFLAGS)` while `-i` stays active) | FALSE OK | — |
| `SHELL=/bin/true` or `.SHELLFLAGS=-nc` on the command line or in `MAKEFLAGS` | FALSE PASS: only the pinned `security-gate` runs | FALSE PASS |
| `.SHELLFLAGS=-nc` in the environment (make imports it) | FALSE PASS | blocked only because dash drops dotted names; bash passes them on |
| `MAKEFILES=<file with .IGNORE:>`, including one that `undefine`s or `override`s `MAKEFILES` | FALSE OK | FALSE OK |
| `MAKEFLAGS=-f <file>`: read before the Makefile | FALSE OK | FALSE OK: a file defining `verify` got a commit through |
| `MAKEFLAGS=-C <dir>` | FALSE OK: that dir's Makefile | FALSE OK |
| `MAKEFLAGS=-v` / `-h` | FALSE PASS: make exits before reading any makefile | FALSE PASS |
| a planted `GNUmakefile` or `makefile` | FALSE OK: plain `make` reads it first | FALSE OK |
| `.EXTRA_PREREQS=deploy` in the environment | injects `deploy` before every target | dash drops it |
| `MAKECMDGOALS` from the environment or the command line | no effect (but it makes `$(MAKECMDGOALS)` lie) | no effect |
| Inert: `SHELL` in the environment (even with `-e`), `MFLAGS`, `MAKELEVEL` (adds a `make[1]:` prefix), `MAKEOVERRIDES`, `MAKE`, `CURDIR`, `MAKE_RESTARTS`, `.RECIPEPREFIX`, `.DEFAULT_GOAL`, `VPATH`, variables named `-*-command-variables-*-` or `-*-eval-flags-*-`; flags `-B -j4 --shuffle -s -r -R -L -w -p -d --trace --warn-undefined-variables -Oline` | blocked | blocked |

**What make exposes at parse time** (measured):

- **Single-letter flags** appear as the first word of `$(MAKEFLAGS)`, whatever spelling was used and wherever they came from. The manual's idiom `$(firstword -$(MAKEFLAGS))` isolates them.
- **`--eval`** strings are in `$(-*-eval-flags-*-)`. Neither the command line nor an eval can blank that variable.
- **Command-line and `MAKEFLAGS` assignments** have origin `command line`; after an `override`, the origin is `override`. `.VARIABLES` lists every variable and cannot be faked.
- **`MAKEFILES` normally has origin `default`.** A file it names that `undefine`s or `override`s it changes that origin. `MAKEFILE_LIST` lists the preloaded files unless one of them resets it.
- **`-o`, `-W`, `-f` and `-C` are not visible at all.**

## Decision

### 1. The hook

`.githooks/pre-commit` is one command:

```sh
exec env -u MAKEFLAGS -u GNUMAKEFLAGS -u MFLAGS -u MAKEFILES -u MAKELEVEL \
  -u MAKECMDGOALS -u .SHELLFLAGS -u .EXTRA_PREREQS make -f Makefile verify
```

- **The cleared variables:**
  - `MAKEFLAGS` and `GNUMAKEFLAGS` carry flags, `-f`, `-C` and assignments;
  - `MAKEFILES` names makefiles read first;
  - `.SHELLFLAGS` and `.EXTRA_PREREQS` are imported from the environment. `env -u` clears them, because dash cannot `unset` a dotted name and bash passes them on;
  - `MAKECMDGOALS` would trip the guard (§4);
  - `MAKELEVEL` and `MFLAGS` are sub-make bookkeeping. make 4.4.1 ignores `MFLAGS`; ROADMAP line 32 asks for it to be cleared.
- **The argv is fixed.** `-f Makefile` stops a planted `GNUmakefile` or `makefile` from being read instead, and the Makefile refuses to run while one exists.
- **There is no skip path.** Without make, `env` exits 127 and the commit is blocked.
- The hook does not refuse when these variables are set; it clears them, as ROADMAP line 32 says. The chain then runs as written, so its verdict is the tree's.

### 2. Pinned for every goal

```make
override SHELL := /bin/sh
override .SHELLFLAGS := -c
override .EXTRA_PREREQS :=
```

These three lines near the top of the Makefile apply to every recipe, including each stage run on its own. A `SHELL` or `.SHELLFLAGS` value from the command line, `MAKEFLAGS` or the environment becomes inert, not refused. That is the behavior `security-gate-test.sh` case 07m expects, and `security-gate` and `security` keep their target-specific pins.

### 3. The stage counter

```make
override VERIFY_RAN :=
override VERIFY_MARK = $(eval override VERIFY_RAN += $@)
```

- **The mark.** Each of the 11 stages' first recipe line is `@$(VERIFY_MARK)`. It expands to nothing, so no shell runs (strace: four recipe lines spawned four shells). make expands a recipe only when it is about to run it, so the line records that the stage's recipe started.
- **`verify` fails, before its unchanged line `verify: OK - all 11 stages exited 0`,** if:
  - a prerequisite never recorded itself (`make skipped these stages without running them: …`). This catches `-o` and `-W` and their long forms, which the guard cannot see;
  - `$(words $^)` is not 11, so the green line's count cannot drift;
  - `$(MAKEFILE_LIST)` is more than this file, which catches a makefile named after it.
- **Seeding is inert.** A `VERIFY_RAN` set on the command line, through `MAKEFLAGS` or with `--eval` is beaten by the `override :=`.

### 4. The gate guard

At the end of the Makefile, once every definition has been read:

- **For every goal:** `$(origin MAKECMDGOALS)` must be `default` or `undefined`. A value from the environment, the command line or an eval would hide the goal from the guard.
- **For a gate goal** (§5), make stops with `<goal>: FAIL - refused: <channels>…` (exit 2, before any recipe runs) if any of these holds:
  - `n`, `i`, `k`, `q`, `t` or `e` is in `$(firstword -$(MAKEFLAGS))`;
  - `$(-*-eval-flags-*-)` is not empty;
  - a variable's origin is still `command line`;
  - `MAKEFILES` is non-empty, or its origin is not `default`;
  - `$(MAKEFILE_LIST)` is not exactly this file;
  - a `GNUmakefile` or `makefile` sits beside it.
- **The message** names each refused channel and points to `AGENTS.md` "Before committing".
- **Why a refusal, not `override` on every variable:** eight self-tests read pins with `sed 's/^RUFF_VERSION := //p'` and similar patterns, and the refusal gets the same effect with no change to those lines.
- **A `$(origin MAKEFLAGS)` check was prototyped and dropped.** Every case it caught is already caught by the flag letters, the eval check or the command-line scan, so no test could show it is needed.

### 5. Gate goals and the goals left unguarded

`GATE_GOALS := verify secrets-history`. No goal at all means the default goal, `verify`.

| Goal | Guarded | Reason |
|---|---|---|
| `verify` (and no goal) | yes | The hook's goal and CI's gate |
| `secrets-history` | yes | CI's full-history secret scan, and AGENTS.md's pre-handover check |
| each stage run alone (`secrets` … `e2e`) | no | Diagnostics, not the gate. `cs-gate-test.sh` dry-runs `make -n cs cs-fix`, `imports-gate-test.sh` defines a target with `--eval`, and `security-gate-test.sh` 07m expects command-line overrides on `security-gate` to be inert while the scan still runs. Their shells are still pinned (§2) |
| `security` | no | The advisory on-demand report (`ORCHESTRATOR.md` m.1), not a gate |
| `cs-fix` | no | A writer, not a check; `cs-gate-test.sh` dry-runs it |
| `dev` | no | Installs `.venv` from `uv.lock`; it checks nothing |
| `hooks` | no | Sets one git config key |
| `deploy` | no | A no-op stub until a downstream wires it (ORCHESTRATOR step n) |

### 6. Residuals

These cannot be closed inside the Makefile, because make never reads it or reads other make code with the same power. Each is closed through the hook, and none is set by CI. Each has a self-test companion (group 11) that fails if make's behavior changes.

| Channel (direct make only) | Behavior | Why it stays |
|---|---|---|
| `-v`, `-h` (argv or `MAKEFLAGS`) | exit 0, nothing runs, no green line | make exits before reading any makefile |
| `-C <dir>` | that directory's makefile runs | not this Makefile |
| plain `make verify` with a planted `GNUmakefile` or `makefile` | that file runs | not this Makefile; `make -f Makefile` and the hook refuse it, so it cannot be committed through the hook |
| a `-f` makefile ahead of this one (argv, or inside `MAKEFLAGS`/`GNUMAKEFLAGS`) that resets `MAKEFILE_LIST` and sets `.IGNORE:` | FALSE OK | arbitrary make code that hides itself, equivalent to editing the Makefile; only reading make's argv and environment from `/proc` could see it (rejected, see Alternatives) |
| `-f Makefile -f <file with .IGNORE:>` | exit 0, green line withheld | a later makefile can change anything; `verify` refuses to print the green line |

### 7. CI

`.github/workflows/verify.yml` is unchanged:

- the workflow sets no make variable and its argv is fixed;
- a flag a runner injected would be refused, which fails closed;
- a committed `GNUmakefile` cannot pass the hook. CI trusts committed files by design, as it trusts a committed Makefile edit, and review covers both;
- `secrets-gate-test.sh` case 02 pins the line `run: make secrets-history`.

### 8. Self-test

`tools/prism/hook-gate-test.sh` (mode 100755) runs on demand and is not chained into `make verify`. It needs make, git, env, sh and bash, never reaches the network, needs no `.venv`, and takes about 10 s on the dev host.

**The fixtures** are copies of the real Makefile and hook, with stub tools.

**The groups:**

| Group | What it checks |
|---|---|
| 01 shape | The hook's exact command and its mode 100755; the pins; the counter on all 11 stages; `GATE_GOALS`; the refused letters |
| 02 clean | Direct runs, plain `make`, the default goal, and the hook (a real commit) pass with all 11 stage lines in order and the green line |
| 03 each stage | Each failable stage blocks, directly and through the hook |
| 04 refusals | Every refused channel, on a failing and on a clean tree: refused before any recipe |
| 05 the counter | All 7 `-o`/`-W` forms, from the argv and the environment; a 12th stage; a second makefile |
| 06 pins | `SHELL` and `.SHELLFLAGS` from the command line, `MAKEFLAGS` and the environment, for `verify` and for each stage alone; `.EXTRA_PREREQS` |
| 07 harmless | The inert flags and variables |
| 08 the hook clears | Every environment channel through a real `git commit`: blocked when a stage fails, committed with the full chain when clean; a planted `GNUmakefile`/`makefile` blocks even a clean commit |
| 09 the hook alone | The real hook in front of a guard-less Makefile, also under bash. Companions: a hook without the scrub, and the pre-1.25 `exec make verify`, are both fooled |
| 10 scope | The non-gate goals keep `-n`, `--eval` and inert overrides |
| 11 residuals | Each row of §6 |
| 12 real tree | The real Makefile refuses (read-only, nothing runs); the worktree is unchanged; the temp dir is removed |

### 9. Mapping against ForgeKit

| ForgeKit (8ba48d5) | GupPy |
|---|---|
| A tracked pre-commit hook running the CI gate | Kept |
| bash, `cd "$(git rev-parse --show-toplevel)"` | Adapted: POSIX sh in git's documented hook working directory (Session 1.05) |
| A direct gitleaks scan before composer | Dropped (ADR-0009): `secrets` is stage 1 |
| check-structure and markdownlint run by the hook | Adapted (ADR-0003): chain stages |
| Warn-and-skip when gitleaks, npx, composer, php or `vendor/` is missing | Dropped. Stricter: no skip path; a missing make blocks, and every stage fails closed |
| The `npx --yes` markdownlint fallback | Dropped (Session 1.20): pinned binary only |
| `composer prism:verify --no-interaction` | Adapted: `make -f Makefile verify`, fixed argv |
| No environment clearing | Stricter: eight make variables cleared, each measured |
| `COMPOSER=<manifest>` picks another script set | Equivalent closed: `-f Makefile`; a `GNUmakefile`/`makefile`, `MAKEFILES` and extra makefiles are refused |
| `PHP_BINARY=/bin/true` empties the `@php` stages | Equivalent closed: `SHELL` and `.SHELLFLAGS` pinned; `.SHELLFLAGS` cleared in the hook |
| `COMPOSER_BIN_DIR` puts a directory in front of `PATH` | Equivalent partly closed: `PATH=`/`HOME=` on the command line are refused; `PATH` in the environment stays out of scope on both sides |
| No defense against runner flags | Stricter: the flag guard and the stage counter |
| `--no-verify` documented as an emergency bypass | Kept as forbidden (AGENTS.md rule 6) |
| `.githooks/post-commit` (Symfony cache refresh) | Dropped: no application |

## Consequences

- **This closes ADR-0011's known chain-wide limit.** Through the hook, no measured channel changes the verdict. Directly, every channel is refused or caught, except the residuals in §6.
- **The green line now proves completeness.** It prints only after all 11 recipes were started by this make, and, with `-i`, `-k`, `.IGNORE` sources and preloads refused, after each one exited 0. The exception is a residual that hides itself.
- **`AGENTS.md` "Before committing"** now says to run the gate exactly as written: no `MAKEFLAGS`, `GNUMAKEFLAGS` or `MAKEFILES`, no flags, no `VAR=value`, no `-f` or `-C`, and no `GNUmakefile` or `makefile`.
- **`make -n verify` no longer previews the chain.** Use `make -n <stage>`.
- **Adding a stage** means adding its `@$(VERIFY_MARK)` line and updating the 11 in the green line, or `verify` fails, naming the stage or the count.
- **The guard relies on GNU Make 4.4.1's measured origins** (`MAKEFILES` is `default`; a command-line assignment is `command line`). On a make upgrade, re-run the self-test. A changed origin fails closed: the guard refuses.
- **Cost:** no process is spawned. The self-test takes about 10 s.
- **Reconsider if:**
  - GNU make exposes `-o`, `-W` or `-f` (the counter or the residuals could then be simplified);
  - a downstream needs flags on `verify` (it writes a superseding ADR);
  - the hook moves off POSIX sh.

## Alternatives considered

- **`env -i` with an allow-list in the hook:** it changes what every stage sees (proxies, locale, `TMPDIR`, git's variables), which is a behavior change for every stage.
- **Refusing in the hook when a variable is set:** ROADMAP line 32 says to clear them; clearing gives the tree's real verdict.
- **A guard for every goal:** it breaks `cs-gate-test.sh` (`make -n`), `imports-gate-test.sh` (`--eval`) and `security-gate-test.sh` 07m.
- **`override` on every variable:** it breaks eight self-tests' `sed` pin readers, and it is a far larger diff than one refusal.
- **Stamp files written by each stage's success path:** they need a temp directory per run, writes in every recipe and cleanup. A preloaded makefile can still redirect them, so they add nothing over the counter.
- **Reading make's argv and environment from `/proc/$PPID`:** Linux-only, a novel build (PRISM.md standing instruction 3), and a process spawned on every parse. Recorded as a residual by the human's decision.
- **Re-running the chain as a scrubbed sub-make from the `verify` recipe:** `-i` still ignores the sub-make's failure, and the change is larger.
- **Counting the stages' OK lines in the hook:** the hook only, never direct make.
- **`make -f Makefile verify` in CI:** not required (§7), and it breaks `secrets-gate-test.sh` 02 if applied to both steps.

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

- **ForgeKit-PRISM commit 8ba48d5:** `.githooks/pre-commit`, `.githooks/README.md`, `.githooks/post-commit` and `composer.json` (`prism:verify` and its scripts).
- `docs/ROADMAP.md` lines 5 and 32 (Session 1.25).
- **GNU Make 4.4.1 manual:**
  - "Summary of Options";
  - "Communicating Options to a Sub-make" (`MAKEFLAGS`, `GNUMAKEFLAGS`, `MAKEOVERRIDES`; `-C`, `-f`, `-o` and `-W` are not put into `MAKEFLAGS`);
  - "The Variable `MAKEFILES`";
  - "Choosing the Shell" (`SHELL` is not taken from the environment);
  - "Other Special Variables" (`.VARIABLES`, `.SHELLFLAGS`, `.EXTRA_PREREQS`, `MAKECMDGOALS`, `MAKEFILE_LIST`);
  - "The `origin` Function";
  - "The `override` Directive";
  - "Instead of Executing Recipes" (`-n`, `-t`, `-q`, `-W`);
  - "Avoiding Recompilation" (`-o`);
  - "Errors in Recipes" (`-i`, `-k`, `.IGNORE`).
- Composer 2.9.5: `COMPOSER`, `PHP_BINARY` and `COMPOSER_BIN_DIR`, as measured.
- **Related ADRs:**
  - [ADR-0003](0003-structure-and-markdown-gates.md): Structure and Markdown gates;
  - [ADR-0006](0006-readme-sections-doc-structure-gate.md): Readme-sections doc-structure gate;
  - [ADR-0009](0009-gitleaks-secret-scanning-gate.md): Gitleaks secret-scanning gate;
  - [ADR-0011](0011-bandit-semgrep-security-gate.md): Bandit and semgrep security gate (its Consequences record the limit this ADR closes).
- **This change's files:** `.githooks/pre-commit`, `Makefile`, `tools/prism/hook-gate-test.sh`, `AGENTS.md`, [`src/MODULES-README.md`](../../src/MODULES-README.md) and this ADR.
