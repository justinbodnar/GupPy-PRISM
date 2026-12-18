---
id: "0014"
title: "Deploy hook and the no-target declaration"
status: accepted
notes: "Amends ADR-0012 §5: deploy joins GATE_GOALS, so §5's row for deploy no longer applies. Amends the ADR-0012 self-test (hook-gate-test.sh: the GATE_GOALS line and the injected-deploy needles), as the human approved."
date: 2026-11-03
deciders: [Justin Bodnar]
governs: [all]
---

# ADR-0014: Deploy hook and the no-target declaration

- **Status:** Accepted
- **Date:** 2026-11-03
- **Deciders:** Justin Bodnar

## Context

`docs/ROADMAP.md` Session 1.15 (line 22) wires `make deploy` into ORCHESTRATOR step n and documents the project-specific side-effect ritual that step t.2 references. It is project-specific: the base repo deploys nothing, but a downstream must be able to activate it without inventing the structure. Line 5 requires a comparison against ForgeKit (commit 8ba48d5).

Before this session `deploy` was one `echo`, unguarded (ADR-0012 §5), and step n told a downstream to override it and list its own steps in `ORCHESTRATOR.md`.

**ForgeKit's counterpart** (read, not run):

- **`composer prism:deploy`:** `@putenv APP_ENV=prod`, `env-diff.php`, `doctrine:migrations:status`, `migrate --no-interaction`, `cache:clear`, `cache:warmup`, `sudo systemctl reload php8.4-fpm apache2`, `deploy-done.php`.
- **`tools/prism/env-diff.php`:** every key in `.env.example` must be in `.env` or `.env.local`. It prints key names, never values. It fails open: for a missing `.env.example`, `extractKeys` returns `[]` and the script prints `OK (0 keys declared, all present)` and exits 0.
- **`tools/prism/deploy-done.php`:** 18 lines of `echo` that always exit 0. It checks nothing, so ForgeKit has no post-deploy check; its smoke test is manual.
- **Three descriptions of a deploy:** the composer chain; ORCHESTRATOR n.1 to s.1, which stops the workers first and restarts them last and has no env-diff; and `docs/deploy-checklist.md`, which says three steps with `--no-warmup`. Its ROADMAP line 8 records an ordering bug in the chain.
- **No test** names either script.
- **AGENTS.md ritual 3 (multi-save audit inspection):** for a feature that emits an `AuditEventType`, save twice with different inputs and inspect the `audit_events` rows directly, because Doctrine's identity map can alias the before and after values. Step t.2 names it, against the real EntityManager.

**Measured on 2026-11-03 on the dev host** (GNU Make 4.4.1, dash, uutils coreutils 0.10.0, CPython 3.14.4, gitleaks 8.30.1):

- **make, with the recipe made to fail:** see §5. `-i`, `MAKEFLAGS=i`, `--eval=.IGNORE:` and `MAKEFILES` exit 0 over the failure; `-n` and `-t` exit 0 with nothing run.
- **`-o` and `-W` naming the goal** (all 7 forms, and through `MAKEFLAGS`) exit 0 with nothing run. This also holds for `make -o verify verify` and `make -o secrets-history secrets-history`, which ADR-0012 §6 does not list.
- **`run-parts --exit-on-error` (Debian 5.23.1)** silently skips a non-executable file and a dotted name that would have failed, and exits 0 on an empty directory and on a missing one.
- **`timeout(1)`:** without `-k`, a 1 s limit on a SIGTERM-ignoring step returned only when the step ended by itself, at 3.26 s. With `-k` it left the grandchild running.
- **The checklist's `comm` pipeline,** retyped, exits 0 with empty output on a missing example, which that document calls no drift.
- **`gitleaks stdin`, our config, on decoys:** flagged URL userinfo, `--token=<GitHub shape>`, `--token=<hex>`, `API_KEY=<hex>`, `secret = <hex>` and `SECRET_KEY=<hex>`. Missed `--password=<short mixed>`, `--password <value>` and `DB_PASSWORD=<short mixed>`, in an argv and in a dotenv line.
- **Argv is readable by everyone here:** `/proc/<pid>/cmdline` is 0444 with no `hidepid`; `/proc/<pid>/environ` is 0400.
- **`env -0 | env -i …`:** a value reaches the reader's stdin, not its argv or environ. A reader that exits first does not change the pipeline's status or hang it, even over 64 KiB of environment (0.02 s).
- **`tomllib` errors** carry no text from the document (five malformed documents).

PRISM.md standing instruction 3 forbids custom code unless no free tool does the job and the human approved the build. `run-parts`, `timeout(1)` and the `comm` pipeline fail as measured above. `just`, go-task, `dotenv-linter compare`, envcompare and envdiff (from their documentation, not run) are each a new dependency, I found no per-command time limit in go-task, and none validates this schema, refuses credential-shaped argv, keeps a name allowlist or masks output. The approval is the human's approved plan for this session.

## Decision

### 1. The declaration

`tools/prism/deploy.toml` is the committed, approval-gated statement of whether the project has a deploy target. It is the only way `make deploy` succeeds without deploying.

- **Schema.** Exactly one table, `[deploy]`, and `target` is a TOML boolean. With `target = false` no other key is allowed.
- **`target = false`** prints this and runs no step:

  ```text
  deploy-check: no deploy target declared (tools/prism/deploy.toml: target = false): no step ran, nothing was deployed
  deploy: OK - tools/prism/deploy.toml holds (ADR-0014)
  ```

- **A missing, empty or malformed declaration fails,** every problem is listed, and no message echoes a value from the file.
- **An activated project leaves the deploy path only through a commit.** If HEAD's copy says `target = true` and the worktree copy says `target = false`, the target fails, staged or not. Otherwise the declaration would be the easiest way past a failing deploy. A committed flip passes, and it reaches human review. When HEAD has no declaration, or a malformed one, this rule does not fire.
- **There is no tree tripwire,** unlike ADR-0013's U1 to U3. A `.env.example` or a `Dockerfile` does not prove a deployment exists, and a false positive would block step n. The declaration is the human's attestation.

### 2. The target

`deploy` is not a chain stage, so `make verify` still has 11 stages and `deploy` has no `VERIFY_MARK`.

- **Pins.** `DEPLOY_PYTHON` and `DEPLOY_CHECK` are `override`, and the target pins `SHELL` and `.SHELLFLAGS`, as `security-gate` and `e2e` do.
- **The first check** is `$(words $(MAKEFILE_LIST))`, so a makefile named after this one stops the recipe before anything else.
- **The environment.** The checker runs under `env -i` with a temp `HOME`, `XDG_CACHE_HOME` and `TMPDIR`. The caller's environment reaches it only through `env -0 |` on stdin, so no value is ever on an argv, and the pipeline's status is the checker's.
- **Prerequisites.** It requires git on `PATH`, `.venv/bin/python` and the checker. One `mktemp -d` directory holds `home/` and `tmp/`, and an `EXIT` trap removes it.

### 3. The checker

`tools/prism/deploy-check.py` is stdlib-only, mode 100644, with no shebang, and is run by `.venv/bin/python -I -B`, like `tools/prism/e2e-check.py`.

- **Modes:** `run TMP GIT` and `env-diff EXAMPLE LIVE [LIVE ...]`.
- **Exit status:** 0 pass, 1 fail, 2 usage.
- **git** runs with `--no-optional-locks`, no user or system config, and `core.excludesFile=/dev/null`, so it never rewrites the index and never trusts a personal ignore file.
- **`env-diff`:**
  - every key the example declares must have a non-empty value in a live file; `export KEY=` is read on both sides;
  - a missing example, or one with no keys, fails;
  - at least one live file must exist, and one inside the worktree must be ignored by git (`git check-ignore`, which also rejects a tracked file);
  - it prints names, never values, and keeps no value.

### 4. Activated mode: the downstream contract

A downstream sets `target = true` and declares its steps:

```toml
[deploy]
target = true
pass_env = ["DATABASE_URL"]

[[deploy.preflight]]
name = "env-diff"
argv = ["python", "-I", "-B", "tools/prism/deploy-check.py", "env-diff", ".env.example", ".env", ".env.local"]
timeout = 30

[[deploy.step]]
name = "migrate"
argv = [".venv/bin/alembic", "upgrade", "head"]
timeout = 300

[[deploy.step]]
name = "reload"
argv = ["sudo", "-n", "systemctl", "reload", "myapp.service"]
timeout = 60

[[deploy.postflight]]
name = "health"
argv = ["curl", "-fsS", "--retry", "5", "--retry-connrefused", "http://127.0.0.1:8000/healthz"]
timeout = 60
```

**The rules:**

- **Keys.** `target = true` requires exactly `pass_env`, `preflight`, `step` and `postflight`. `pass_env` may be empty but cannot be left out.
- **Phases.** Each phase has 1 to 32 entries, each with exactly `name`, `argv` and `timeout`. The order is always preflight, step, postflight, and top to bottom within each.
- **`name`:** `^[a-z0-9][a-z0-9-]{0,63}$`, unique across phases.
- **`timeout`:** an integer from 1 to 3600 seconds, never a boolean.
- **`argv`:** 1 to 64 non-empty strings, run with no shell. `argv[0]` is an absolute path, a path from the repo root, or a bare name found on a fixed `PATH` (`.venv/bin`, `/usr/bin`, `/bin`). A shell followed by a `-c` flag is refused anywhere in the argv, behind `env` or `sudo` too, so a `|| true` cannot hide in a one-liner; a committed script is fine.
- **Before the first step** a commit must exist and `git status` must show no changes, so what deploys is what was committed. A gitignored file does not count.
- **Re-running.** Steps must be safe to re-run. There is no rollback: as in ForgeKit's checklist, fix the cause and re-run from the top.
- **Services.** A step's leftover processes are killed when it exits, so a service is started through its supervisor, not as a step's child.

**How it fails closed** (each row is a self-test case; times measured):

| What goes wrong | Result |
|---|---|
| A step exits non-zero, in any phase | Blocks. Later steps never start, and the output names them: `NOT run: two, health` |
| Exit 77 or 5 (skip conventions elsewhere); killed by a signal | Blocks |
| Hangs | Stopped at the limit, about 1.2 s for a 1 s limit; no process left |
| Hangs and ignores SIGTERM | SIGKILL after a 5 s grace, about 6 s; no process left |
| Closes its output and hangs | The limit still applies |
| Waits on stdin | stdin is `/dev/null`, so it sees end of file at once |
| A background child holds the pipe | Killed with the group; the step's own status stands |
| A `setsid` child holds the pipe | Cannot wedge the run (about 1.2 s), but it survives: a residual |
| Executable missing, not executable, a directory, or a bad interpreter | Blocks: `could not start`. It is never skipped |
| A phase left out or empty | Blocks before any step: `no phase can be left out` |
| Uncommitted change, staged or not | Blocks before any step, listing the paths |
| `pass_env` variable unset or empty | Blocks before any step, naming it only |
| The reader of the output goes away (`make deploy \| head`) | Blocks; the running step is killed |
| SIGTERM during a step | Blocks and names what did not run; the step is stopped and the temp dir removed |

Only postflight can prove the deploy worked, and it is required. What it actually checks is a review rule.

### 5. The gate guard

`GATE_GOALS := verify secrets-history deploy`, which amends ADR-0012 §5. Nothing relied on `deploy` being unguarded: no self-test drives it.

Measured with a failing chain:

| Channel | Unguarded | Guarded |
|---|---|---|
| `-i`, `--ignore-errors`, `MAKEFLAGS=i`, `GNUMAKEFLAGS=-i`, `--eval=.IGNORE:`, `MAKEFILES=<.IGNORE file>`, `-f <.IGNORE file> -f Makefile` | exit 0 over a failure | refused, exit 2, no recipe |
| `-n`, `--dry-run`, `MAKEFLAGS=n`, `-t` | exit 0, nothing runs | refused |
| `-q`, `-k`, `-e`, `FOO=bar`, a planted `GNUmakefile` or `makefile` with `-f Makefile` | various | refused |
| `SHELL=`, `.SHELLFLAGS=` | recipe still runs (pinned) | inert: the real chain runs and still fails |
| `DEPLOY_CHECK=/bin/true` on the command line or in the environment | no such variable | inert (`override`): the real chain runs and still fails |
| `-j4`, `-s`, `-B` and other harmless flags | harmless | harmless |

**Residuals,** each pinned by a self-test case:

| Channel | Behavior | Why it stays |
|---|---|---|
| `-o deploy`, `-W deploy`, their long forms, the same in `MAKEFLAGS` or `GNUMAKEFLAGS` | exit 0, no step, no OK line | make hides them from the guard. Only the `deploy: OK` line proves a run, and step n requires it |
| `-o verify`, `-o secrets-history` | exit 0, nothing run, no green line | The same channel on the existing gate goals, recorded here because ADR-0012 cannot be edited. Through the hook the argv is fixed and `MAKEFLAGS` is cleared |
| `-f Makefile -f <file with .IGNORE:>` | exit 0, no step, no OK line | The recipe's first check stops it; `.IGNORE` hides the exit |
| A `-f` makefile ahead of this one that resets `MAKEFILE_LIST` and sets `.IGNORE:` | exit 0 over a failing chain, no OK line | Arbitrary make code, like an edit of the Makefile (ADR-0012 §6) |
| `-v`, `-h`, `-C <dir>`, a planted `GNUmakefile` with plain `make` | As ADR-0012 §6 | make never reads this file |
| A `setsid` child of a step | Survives; cannot wedge the run | How a daemon escapes a process group |
| SIGKILL of the checker | The step group is left running | Nothing can catch it (reasoned, not measured) |
| A `/bin/true` health check; a step that does nothing | Passes | Review, as with ADR-0013's specs |
| A transformed value, a value under 4 bytes, a value a step writes to a file | Not masked | Masking matches exact strings (§7) |

`deploy` has no hook in front of it, so a run from a shell that already has `MAKEFLAGS=-o deploy` reaches the residual, and a wrapper that clears make's variables was left out of scope. The `deploy: OK` rule in step n covers it.

### 6. The side-effect ritual (step t.2)

`AGENTS.md` "Pre-merge verification" ritual 2 holds the generic form, and a downstream names its stores there, with the command that reads each. Every run must show:

- **The store:** the same engine and schema production uses, on a non-production instance unless an ADR says otherwise.
- **Two saves:** through the feature's real write path, with different inputs. No test double and no direct write.
- **A direct read after each save:** a command that bypasses the code under test.
- **The comparison:** each result matches the ADR contract, the second reflects the second input, and the first is what the contract says it should be by then.
- **The evidence:** "completed — <the commands and their output>", with credentials and personal data removed.

The base repo reports: "N/A because the base repo writes to no store: `guppy` only returns a string and `make deploy` deploys nothing."

**No checker.** Deciding that a feature has a write path needs the code-graph tool (Session 1.01) or a heuristic that would be wrong, and the evidence lives in a report outside the repo. The self-test only greps that step t.2 points at ritual 2 and that the five items are there.

### 7. Secrets

| Where | What keeps a value out |
|---|---|
| The repo | The `secrets` stage scans every commit, with no baseline. `env-diff` refuses a live env file inside the worktree that git does not ignore: `.gitignore` covers `.env`, `.env.local` and `.env.*.local`, not `.env.prod` |
| The declaration | No field can hold a value: `pass_env` holds variable names. An argv item is refused when it holds URL userinfo, a credential-named `X=value`, or a credential-named flag followed by another item. A flag that names where the value is (`--password-file`, `--token-env`, `--password-stdin`) is allowed. There is no exemption list; the way out is a committed script and `pass_env` |
| Process listings | Values never go on an argv (§2). Tested by tracing every `execve` from make down |
| Logs | Step output goes through the checker, which replaces each `pass_env` value, and each line of a multi-line one, with `[redacted:NAME]`. Messages use names only. Nothing is written to a log file |
| What a step sees | An environment built from nothing: `PATH`, `HOME`, `XDG_CACHE_HOME`, `TMPDIR`, `LANG`, `LC_ALL`, `PYTHONDONTWRITEBYTECODE`, `PYTHONNOUSERSITE`, `NO_COLOR`, plus `pass_env`. `pass_env` cannot name the variables the runner sets, `LD_*`, `PYTHON*`, `GIT_*`, `MAKE*`, `BASH_ENV`, `ENV` or `IFS`. It may name `HOME` |

**Where values live:** the caller's environment for `make deploy`, a host file outside the worktree that a step reads, a sudoers rule, or an ssh agent (`SSH_AUTH_SOCK` in `pass_env`). None is ever in the repo.

**Masking is a last line of defense.** It matches exact strings of at least 4 bytes, so a transformed value (base64, URL-encoded) passes through, and step scripts must not print credentials.

**gitleaks stays green with no baseline.** The self-test's decoys are random, built at run time and masked in anything it shows, and a URL with userinfo is assembled with `printf`, as `tools/prism/secrets-gate-test.sh` does.

### 8. CI

`.github/workflows/verify.yml` is unchanged. CI never calls `make deploy`, `deploy` is not a stage, the checker adds no tool to install, CI holds no credentials (`contents: read`), and step n runs on the dev host.

### 9. Self-test

`tools/prism/deploy-gate-test.sh` (mode 100755) runs on demand and is not chained into `make verify`. It needs make, git, timeout, setsid, strace, bwrap, sha256sum, base64 and `.venv/bin/python`. It never reaches the network and never skips. Fixtures are throwaway git worktrees with copies of the real checker and declaration and fake local steps written at run time, and each case runs the real target with a watchdog. Sabotaged copies of the target, the declaration and the checker were run against it, 30 faults one at a time, and each made it fail. One miss in the first round (git's optional index lock, which a same-second `touch` did not expose) became cases 14c and 14c2.

**Measured cost:** 497 checks in about 37 s on the dev host.

**The groups:**

| Group | What it checks |
|---|---|
| 00 shape | `GATE_GOALS`; the recipe's pins, `override`s and `env -i`; the real declaration is exactly `target = false`; file modes; steps n and t.2 and ritual 2 point at each other |
| 01 no target | The pass and its explicit line; strace: only the expected programs and no network; a missing declaration |
| 02 declaration | Empty, not TOML, wrong types, extra keys and tables, every activated key's bad values, names used twice; bounds accepted; no value echoed |
| 03 tools | No interpreter, checker, git or temp dir; not a work tree |
| 04 activated | The ordered chain; a file proves the order; each step's output and status; the `argv[0]` forms |
| 05 failing | Each phase's failure blocks; later steps do not run; `NOT run` is right, including a failing postflight |
| 06 hanging | Limit, SIGTERM-ignoring step, closed output, background holder, `setsid` holder, stdin, a closed reader, SIGTERM to the run; no survivors except the documented one |
| 07 skipped | Left-out and empty phases; missing, non-executable, directory and bad-interpreter steps; skip exit codes; a killed step |
| 08 committed | Untracked, modified and staged files; ignored files; the flip, uncommitted, staged and committed; no commit yet; a malformed HEAD copy |
| 09 environment | The exact names a step sees; decoys inert; the checker itself starts with an emptied environment (`strace -v`); a value reaches the step intact; unset or empty `pass_env` blocks before any step; `pass_env` `HOME` |
| 10 secrets | Masking in every form; no value on any argv or in any file; the residuals; 16 refused argv forms with no echo; 6 refused shell forms; 13 accepted forms, none of them run |
| 11 env-diff | Missing or empty example, no live file, a missing key by name, empty values, not ignored, tracked, outside the worktree, no value printed; as a real preflight step |
| 12 make | Every refusal and inert channel, on a failing and a clean chain; harmless flags; each residual; companions without the guard |
| 13 network | strace on both paths; both pass under `bwrap --unshare-net` |
| 14 no writes | Fixture byte-identical; the index not rewritten, with stale stat data, and its lock never tried (strace); empty temp dir; caller's `HOME` untouched; no bytecode |
| 15 usage | Wrong arguments exit 2 |
| 16 real tree | The no-target pass, also sealed read-only; refusals; the worktree unchanged; the temp dir removed |

### 10. The ADR-0012 self-test

`tools/prism/hook-gate-test.sh` changes in 5 lines, and no check is removed or loosened: 307 checks before and after.

- Its header comment names `deploy`.
- Check 01c pins the new `GATE_GOALS` line; without that, 1 of 307 fails.
- The three needles for an injected `deploy` change from the removed string `No deploy step` to the `deploy:` line prefix. With the old needle the sabotage where `.EXTRA_PREREQS` is unpinned still failed, but only because the injected recipe breaks the chain; with the new one the case reports `deploy was injected`.

### 11. Mapping against ForgeKit

| ForgeKit (8ba48d5) | Kept / Adapted / Dropped | GupPy | Reason |
|---|---|---|---|
| `prism:deploy`: `@putenv APP_ENV=prod` | Adapted, stricter | A step's environment is built from nothing; `["env", "APP_ENV=prod", "tool"]` in argv | No chain-wide variables; a step states what it needs |
| `prism:deploy`: `env-diff.php` first | Adapted | A preflight step calling `deploy-check.py env-diff` | Same guardrail, with the fail-open closed |
| `prism:deploy`: `doctrine:migrations:status` | Dropped from the base | A downstream's step | No database here |
| `prism:deploy`: `migrate --no-interaction` | Adapted | A downstream's `[[deploy.step]]` | stdin is `/dev/null` for every step, so nothing can prompt |
| `prism:deploy`: `cache:clear`, `cache:warmup` | Dropped from the base | A downstream's step | Framework-specific |
| `prism:deploy`: `sudo systemctl reload …` | Adapted | A downstream's step using `sudo -n` | A password prompt fails at once instead of hanging; the sudoers rule stays on the host |
| `prism:deploy`: `deploy-done.php` last | Adapted, stricter | Required `[[deploy.postflight]]` | ForgeKit's only reminds; this can fail |
| Composer stops at the first non-zero | Kept | `run` mode | Plus the list of what did not run |
| Composer's process timeout (documented default, not measured here) | Stricter | Required `timeout` per step, process-group kill | Every wait is bounded |
| Chain order fixed in `composer.json`, with a recorded ordering bug | Kept | Order in the declaration | A review matter; a gate cannot know the right order |
| ORCHESTRATOR n.1 to s.1, a second sequence | Adapted, stricter | Step n names only `make deploy` | One source, so no drift |
| `deploy-checklist.md` appendix, a third description | Dropped | | Same reason |
| Checklist: fix the cause, re-run from the top | Kept | §4 | No rollback in either |
| No self-test for any of it | Stricter | `deploy-gate-test.sh` | Line 5 |
| Composer's channels (`COMPOSER`, `PHP_BINARY`, ADR-0012) | Stricter | `GATE_GOALS`, pinned shell, `env -i` | §5 |
| `env-diff.php`: example keys must be in `.env` + `.env.local` | Kept | `env-diff EXAMPLE LIVE...` | The files are arguments |
| `env-diff.php`: key regex `^[A-Z_][A-Z0-9_]*=` | Adapted | Also reads `export KEY=` | An `export` line is invisible to ForgeKit's regex on either side |
| `env-diff.php`: a missing example means no keys, OK | Stricter | Fails; so does an example with no keys | The fail-open |
| `env-diff.php`: a missing live file counts as empty | Adapted | Allowed per file, but at least one must exist | `.env.local` stays optional |
| `env-diff.php`: `KEY=` counts as present | Stricter | Counts as not set | An empty value is what breaks production; comment out an optional key in the example |
| `env-diff.php`: extra live keys ignored | Kept | | One-way diff |
| `env-diff.php`: prints names, never values | Kept | | Tested |
| `env-diff.php`: `GENERATOR_HINTS` per key | Dropped | The message points to the example or the ADR | Project-specific; ForgeKit's own fallthrough text is kept |
| `env-diff.php`: says what did not run | Kept | The runner's `NOT run` list | |
| (none) A live env file must not be committable | New, stricter | `env-diff` | §7 |
| `deploy-done.php`: prints a smoke-test reminder | Adapted | `AGENTS.md` ritual 3 and ORCHESTRATOR step ac stay the browser check | It checks nothing itself |
| `deploy-done.php`: route list (`/login`, …) | Dropped | | App-specific |
| Ritual 3: "any feature … that emits an `AuditEventType`" | Adapted | `AGENTS.md` ritual 2: any write path to a named store | Generic form |
| Ritual 3: exercise the save twice with different inputs | Kept | Ritual 2 | |
| Ritual 3: inspect `audit_events` rows directly | Adapted | A direct read that bypasses the code under test | Any store |
| Ritual 3: Doctrine identity map aliasing as the reason | Adapted | A real session mutates in place; a before and after value can alias | No ORM here |
| Ritual 3: row shape matches the ADR on every save | Kept | Ritual 2 | |
| Ritual 3: a failure is a real bug, follow-up commit | Kept | Already in `AGENTS.md` | |
| t.2: "run against the real EntityManager" | Adapted | Against the real store | Generic form |
| (none) The base repo's N/A wording; the evidence item | New, stricter | Ritual 2 | Silence is not an option in step t |

## Consequences

- **Step n is real.** `make deploy` runs after every commit, in about 0.06 s on the no-target path. Only a `deploy: OK` line proves a run.
- **`make deploy` needs `.venv/bin/python` and git.** A fresh clone fails until `make dev`, with that instruction. The commit hook already needs both.
- **A malformed `deploy.toml` is caught at step n,** right after the commit, not at the commit: catching it earlier would need a 12th stage.
- **`make -n deploy` no longer previews the recipe.** Read the Makefile instead.
- **A downstream activates by editing the declaration:**
  1. set `target = true` and list `pass_env`;
  2. write its preflight, step and postflight entries, with committed scripts for anything beyond one command;
  3. keep values outside the repo;
  4. name its stores in `AGENTS.md` ritual 2.
- **Activating does not touch CI.** A downstream that wants CI to deploy writes a superseding ADR.
- **Not provided:** automatic rollback, a lock against concurrent runs, a built-in health check (`curl -fsS` does the job), and a wrapper that clears make's variables for step n.
- **False positives are possible and fail closed.** `--tokenizer=x` looks like a credential and `sh script.sh -config` looks like a one-liner. The way out is a committed script.
- **`PRISM.md` lines 8 and 59 are stale,** and `docs/ROADMAP.md` line 22 still says "no-op". Neither was in scope.
- **Reconsider if:**
  - a downstream needs concurrent deploys, a rollback step or more than 3600 s for a step;
  - GNU make exposes `-o` or `-W` (the residual could then be refused);
  - a code-graph tool can tell which features have a write path (ritual 2 could then gain a check).

## Alternatives considered

- **No declaration, the target stays a no-op:** it passes silently on a project that does deploy.
- **A recipe with no checker:** make has no TOML reader, and the name allowlist and masking are not recipe work.
- **`run-parts`, or `timeout(1)` around each step:** both fail as measured in Context.
- **An included `deploy.mk`:** a downstream would be writing make code, which is the structure this session exists to avoid, and it still has no allowlist or masking.
- **`just` or go-task:** a new dependency, with no gain on the jobs above.
- **A tree tripwire for `target = false`:** no file shape proves a deployment exists.
- **A built-in health check:** `curl -fsS` does the job.
- **Validating the declaration as a 12th stage:** it changes the chain, and every gate's scanning behavior was out of bounds.
- **Reading the caller's environment in the checker without `env -i`:** `LD_*` and locale variables would still reach the interpreter's start, unlike every other stage.
- **Passing declared values as `env -i NAME=value` arguments:** they would be on an argv, readable by every user here.
- **An `unset` loop in the recipe, as `test` and `audit` do:** dash cannot unset a dotted name, and it needs the declared names before the checker runs.
- **Allowing `sh -c` steps:** a `|| true` could hide in a one-liner.
- **An empty live value counting as present, as in ForgeKit:** an empty value breaks production the same way a missing one does.
- **A new Enforcement row in `src/MODULES-README.md`:** the table covers that file's rules and the rule 6 guardrails, and the deploy hook is neither. The existing guard row changes.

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

- **ForgeKit-PRISM commit 8ba48d5:** `composer.json` (`prism:deploy`), `tools/prism/env-diff.php`, `tools/prism/deploy-done.php`, `AGENTS.md` ritual 3, `ORCHESTRATOR.md` steps n and t, `docs/deploy-checklist.md`, `docs/deploy-<host>.md`, `docs/ROADMAP.md` line 8, `docs/adr/0052-chronological-migration-ordering.md`.
- `docs/ROADMAP.md` lines 5 and 22 (Session 1.15).
- **GNU Make 4.4.1 manual:** the sections ADR-0012 lists.
- **Consulted through search results on 2026-11-03, for background only; nothing here quotes them:**
  - [OWASP Secrets Management Cheat Sheet](https://cheatsheetseries.owasp.org/cheatsheets/Secrets_Management_Cheat_Sheet.html);
  - [OWASP CI/CD Security Cheat Sheet](https://cheatsheetseries.owasp.org/cheatsheets/CI_CD_Security_Cheat_Sheet.html);
  - [GitHub Actions secure-use reference](https://docs.github.com/en/actions/reference/security/secure-use);
  - [proc(5)](https://man7.org/linux/man-pages/man5/proc.5.html);
  - [go-task issue 1569](https://github.com/go-task/task/issues/1569);
  - [dotenv-linter](https://github.com/mgrachev/dotenv-linter), [envcompare](https://pypi.org/project/envcompare/), [envdiff](https://github.com/0xProgress/envdiff).
- **Related ADRs:**
  - [ADR-0006](0006-readme-sections-doc-structure-gate.md): Readme-sections doc-structure gate;
  - [ADR-0009](0009-gitleaks-secret-scanning-gate.md): Gitleaks secret-scanning gate;
  - [ADR-0011](0011-bandit-semgrep-security-gate.md): Bandit and semgrep security gate;
  - [ADR-0012](0012-gate-runner-hardening-against-make-environment.md): Gate runner hardening against make's environment (§5 is amended here);
  - [ADR-0013](0013-browser-e2e-gate-and-no-ui-declaration.md): Browser end-to-end gate and the no-UI declaration.
- **This change's files:**
  - `tools/prism/deploy.toml`, `tools/prism/deploy-check.py`, `tools/prism/deploy-gate-test.sh`;
  - `tools/prism/hook-gate-test.sh`;
  - `Makefile` (`deploy`, `GATE_GOALS`, the comments that named the old state);
  - `ORCHESTRATOR.md` (steps n and t.2), `AGENTS.md`, [`src/MODULES-README.md`](../../src/MODULES-README.md), [`docs/adr/README.md`](README.md) and this ADR.
