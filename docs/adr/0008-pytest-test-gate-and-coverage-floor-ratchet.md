---
id: "0008"
title: "Pytest test gate and coverage-floor ratchet"
status: accepted
date: 2026-11-02
deciders: [Justin Bodnar]
governs: [all]
---

# ADR-0008: Pytest test gate and coverage-floor ratchet

- **Status:** Accepted
- **Date:** 2026-11-02
- **Deciders:** Justin Bodnar

## Context

`docs/ROADMAP.md` Session 1.09 (line 16) wires the `test` stage of `make verify`: pytest plus a coverage floor. The floor only rises and is raised by a human. Line 5 requires a comparison against the ForgeKit counterpart (commit 8ba48d5) so no guardrail is lost, and a CLI self-test proving the gate blocks bad input. `AGENTS.md` rule 6 forbids lowering the coverage floor. Until this session `tests/guppy/` held only a `.gitkeep`, so nothing tested `guppy`.

ForgeKit's counterpart:

- **`tools/prism/coverage-check.php`:**
  - runs the PHPUnit suite once, under pcov line coverage and `--order-by=default`;
  - validates `coverage-floor.json` before the run (absent or garbled fails closed; `floor_pct` within 0..100);
  - exits on a test failure before any floor math;
  - parses a clover report from a temp file it deletes;
  - fails closed on implausible metrics (fewer than 1 statement, more covered than measured);
  - compares `pct + 1e-7 < floor`;
  - prints the floor to set (`measured - 0.3`, rounded down to 0.1) once coverage clears the floor by 1.0 point.
- **Arguments.** It refuses any argument but its two fixture flags. Without pcov it warns, runs the plain suite and skips the floor.
- **`coverage-floor.json`:** `floor_pct` 78.3 (ratcheted once, from 74.9), plus informational `metric`, `measured_pct`, `measured_on` and `policy` strings.
- **`coverage-gate-test.php`:** 11 cases plus temp hygiene and cleanup.
- **ADR-0045:**
  - floor = measured − 0.3;
  - ratcheting is a human decision; the gate never mutates the floor;
  - a regression guard, not a target;
  - mutation testing deferred, one global floor;
  - auto-ratchet, a delta gate, an imported floor and a wide margin rejected.
- **`phpunit.xml.dist`:**
  - testsuite `tests` minus `tests/E2e`;
  - `executionOrder="random"`, `failOnWarning`, `failOnRisky`, `displayDetailsOn*`;
  - `includeUncoveredFiles="true"`;
  - `<source>` `src/` minus Doctrine Migrations.
- **"Never lower" is only documented.** The JSON's `policy`, `docs/SETUP.md` and `AGENTS.md` say it, but `coverage-check.php` never compares against an earlier floor. PHPUnit honors `@codeCoverageIgnore`, which ForgeKit's `src/` and `tests/` do not use.

Measured on 2026-11-02, with pytest 9.1.1 and coverage.py 7.16.2 on a scratch copy of the tree:

- **Pins.**
  - pytest 9.1.1 (2026-06-19, MIT) and coverage.py 7.16.2 (2026-09-27, Apache-2.0) are the newest releases at least two weeks old. pytest 9.2.0 (2026-10-27) and coverage 7.17.0 (2026-10-22) are not.
  - The sdist sha256s (`1088fbde…`, `ca64d9f1…`) match PyPI and `uv.lock`.
  - pytest-cov 7.1.0 signals a fail-under by `session.testsfailed += 1` (`plugin.py`), the same exit status as a failing test.
- **pytest.**
  - The `pythonpath` ini option is `type="paths"`, resolved against the ini file's directory and inserted at `sys.path[0]` before conftests and collection (`_pytest/config/__init__.py`).
  - With `-c`, the rootdir is the config file's directory unless `--rootdir` is given (`customize.rst`). Without `--rootdir`, `testpaths` is ignored.
  - pytest recommends `importlib` import mode for new projects (`goodpractices.rst`). Test modules are then named `tests.<module>.test_x`.
  - `strict = true` (pytest 9) turns on `strict_config`, `strict_markers`, `strict_xfail` and `strict_parametrization_ids`. An unknown ini key is a usage error.
  - A misspelled `[pytest]` header leaves `pytest.ini` read as an empty config: every option is lost, and a cache is written unless `-p no:cacheprovider` is on the command line.
  - The assertion rewriter writes bytecode unless `sys.dont_write_bytecode` is set.
  - pytest reads `PYTEST_ADDOPTS`, `PYTEST_PLUGINS`, `PYTEST_DISABLE_PLUGIN_AUTOLOAD` and `PYTEST_DEBUG_TEMPROOT`. An ambient `PYTEST_ADDOPTS="-k nothing_matches"` deselected the whole suite (exit 5).
  - Under the configuration below, a warning, an unknown marker, an unexpected pass under `xfail` and a test that returns a value each fail. The last is only a `PytestReturnNotNoneWarning` in pytest 9.1.1, which `filterwarnings = error` turns into a failure.
  - The console script imports `_pytest.config`, so a fake `_pytest` package on `PYTHONPATH` can answer `--version`.
- **coverage.py.**
  - `coverage run -m pytest` returns pytest's exit status. Under `PYTHONSAFEPATH` it leaves `sys.path` alone (`execfile.py`).
  - With `branch = True` the total is (covered statements + covered branches) / (statements + branches).
  - With `source = src`, a never-imported file counts as 0%. A file in a directory without `__init__.py` counts only with `include_namespace_packages = True`; otherwise it is silently dropped.
  - coverage.py reports 0 of 0 statements as 100% and exits 0.
  - An unrecognized option is a `CoverageWarning` and the run continues without it. `PYTHONWARNINGS=error::coverage.exceptions.CoverageWarning` is ignored ("Invalid -W option ignored: invalid module name").
  - coverage.py reads 17 `COVERAGE_*` environment variables, among them `COVERAGE_FILE`, `COVERAGE_RCFILE`, `COVERAGE_PROCESS_START`, `COVERAGE_DEBUG_FILE` and `COVERAGE_CORE`.
- **coverage.py's default exclusions are suppression channels.** They are `# pragma: no cover`, a `...`-only line and an unanchored `if TYPE_CHECKING:` for lines, `# pragma: no branch` for branches, and an unanchored `while/if True|1|False|0:` as always-partial. Each of these hid uncovered code at 100%:
  - `# pragma: no cover`;
  - `# pragma: no branch`;
  - a trailing `# while True:` comment;
  - a trailing `# if TYPE_CHECKING:` comment.
- **An empty-list trap.** coverage.py joins `partial_branches` and `partial_branches_always` into one regex (`python.py`). When both are empty, the regex is `""` (`misc.py`), which matches every line, so every missed branch is silently forgiven.
- **The tree.** The new tests measure 100.00%: 8 of 8 statements and 2 of 2 branches, 5 tests. The whole stage takes about 0.8 s.

## Decision

### 1. Tools, pins and install

- coverage.py is used directly, not pytest-cov. This answers the "pytest, pytest-cov" placeholder: `coverage run` keeps a test failure (pytest's exit status) separate from the floor verdict (a second step), as ForgeKit's two-step wrapper does, and it adds one package fewer.
- Both are installed by the ADR-0004 pattern. `pyproject.toml`'s `dev` extra pins `pytest==9.1.1` and `coverage==7.16.2`. `uv lock` adds exactly six packages and changes none:

  | Package | Version | Released | License |
  |---|---|---|---|
  | pytest | 9.1.1 | 2026-06-19 | MIT |
  | coverage | 7.16.2 | 2026-09-27 | Apache-2.0 |
  | pluggy | 1.7.0 | 2026-10-15 | MIT |
  | iniconfig | 2.3.1 | 2026-10-06 | MIT |
  | packaging | 26.3 | 2026-08-04 | Apache-2.0 OR BSD-2-Clause |
  | colorama | 0.4.6 | 2022-10-25 | BSD; locked for `sys_platform == 'win32'` only, not installed on Linux |

  pygments 2.21.0 was already locked; exceptiongroup and tomli are excluded by their `python_version < "3.11"` markers. Every package is at least two weeks old and OSS.
- **`make test`** stays at chain position 8 of 11. It fails closed if:
  - `.venv/bin/pytest` or `.venv/bin/coverage` is missing, or reports any version but `PYTEST_VERSION` / `COVERAGE_VERSION`;
  - `.venv/bin/python` is missing;
  - either config, the checker or the floor file is missing.
- The project stays uninstalled (`--no-install-project`).

### 2. The suite and `src/`

`tools/prism/pytest.ini` (`[pytest]`, full-line comments only):

- `testpaths = tests`
- `pythonpath = ../../src` — absolute once pytest resolves it, the same shape as `mypy.ini`'s `mypy_path`
- `addopts = --import-mode=importlib -ra`
- `strict = true`
- `filterwarnings = error`

The stage runs `pytest -c tools/prism/pytest.ini --rootdir=$(CURDIR) -p no:cacheprovider --basetemp=<temp>`. The two options that keep it from writing are on the command line, not in the ini, so a broken ini cannot make it write.

**Public surface.** Tests import a module only through its package root, as another module would. `guppy`'s tests drive `python -m guppy` through `runpy.run_module("guppy", run_name=…)`, which has `-m` semantics, rather than importing `guppy.__main__`. import-linter does not analyse `tests/` (ADR-0005), so this is a review rule. mypy's `no_implicit_reexport` checks tests too (ADR-0007).

### 3. What is measured

`tools/prism/coverage.ini`:

- `[run] branch = True` and `source = src`.
- `[report] include_namespace_packages = True`. Every Python file under `src/` counts, and a file no test imports counts as 0%. `tests/` and `tools/` are not measured, and there is no `omit`.
- **Line exclusions** are coverage.py's two structural defaults, anchored to the whole line, so no trailing comment can trigger them:
  - `^[ \t]*if (typing\.)?TYPE_CHECKING:[ \t]*$`
  - `^[ \t]*\.\.\.[ \t]*$`
- **`partial_branches`** is empty.
- **`partial_branches_always`** is the constant-condition default, anchored: `^[ \t]*(while|if) (True|1|False|0):[ \t]*$`. It must never be empty (Context: the empty-list trap).
- `# pragma: no cover` and `# pragma: no branch` are therefore inert, like `# noqa` (ADR-0004) and `# type: ignore` (ADR-0007). The only exemption channel is this approval-gated file.
- **Config diagnostics fail.** The stage fails if `coverage json -q` exits non-zero or prints anything on stderr, because coverage.py re-reads the config on every command.

### 4. The floor file, the ratchet and the advisory

- **The file.** `tools/prism/coverage-floor` holds `#` comment lines and exactly one value line: a percentage from 0 to 100 with at most one decimal and no leading zero. The comments carry what ForgeKit's JSON strings carried: the metric, the measured value and date, the formula and the policy.
- **The initial floor is `99.7`:** measured 100.00% (10 of 10 statements and branches) minus 0.3, rounded down to 0.1 (ADR-0045's formula). With fewer than 333 statements and branches, any single miss trips it.
- **The floor only rises, enforced.** Before the suite runs, the worktree value and every staged value (`git ls-files -s`, honoring the `GIT_INDEX_FILE` that git sets for the pre-commit hook) must each be at least the highest floor in any commit of HEAD's history that touches the file.
  - A historical version that does not parse is skipped: it defines no floor, so skipping it cannot lower the maximum.
  - No history imposes no constraint.
  - A directory that is not a git worktree fails closed.
  - Comparing against the whole history, not just HEAD, also catches a lower floor that was committed by bypassing the hook.
- **Human ratchet.** Once coverage clears the floor by 1.0 point, the stage prints the value to set (measured − 0.3, rounded down to 0.1, computed exactly). A human edits the value line and the "Measured" comment and commits the change, which is approval-gated (`AGENTS.md` "When to stop and ask the developer" #4). The stage is deterministic (§6), so ForgeKit's "measure twice" rule is not needed.
- **Nothing writes the floor file.** It is a regression guard, not a target (ADR-0045 Decision 3), and stays one global floor (Decision 5).

### 5. The checker

`tools/prism/coverage-floor-check.py` is stdlib-only, mode 100644, with no shebang. It is run by `.venv/bin/python -I -B` and is a custom build, approved under PRISM.md standing instruction 3: no tool reads a floor file, enforces a ratchet against git history or prints the advisory. It has two phases (anything else exits 2):

- **`floor`:** validates the floor file and the ratchet, before the suite.
- **`verdict REPORT`:** reads coverage.py's JSON report. It fails closed when:
  - `meta.branch_coverage` is not true;
  - the totals are missing or not non-negative integers;
  - there are zero statements;
  - more is covered than measured;
  - its exact `Fraction` total disagrees with coverage.py's `percent_covered`.

  It then compares the total with the floor exactly, with no epsilon, and prints the advisory.

### 6. The stage, determinism and no writes

The recipe:

1. Scrubs every `PYTHON*`, `PYTEST_*` and `COVERAGE_*` variable.
2. Exports `PYTHONHASHSEED=0`, `PYTHONDONTWRITEBYTECODE=1`, `PYTHONSAFEPATH=1` and `PYTEST_DISABLE_PLUGIN_AUTOLOAD=1`.
3. Checks the pins and files.
4. Runs the checker's `floor` phase.
5. Creates one `mktemp -d` directory, which an `EXIT` trap removes (INT, TERM and HUP exit through it).
6. Runs `coverage run … -m pytest …` once, with `COVERAGE_FILE` in that directory. **Any pytest failure fails the stage here, before any floor math.** Exit 5 (no tests collected) also fails.
7. Writes the JSON report there (§3).
8. Runs the checker's `verdict` phase; on failure it also prints `coverage report --skip-covered`.

How this is deterministic and write-free:

- **Scrubbing, not `-I`.** `-I` implies `-E`, which would drop `PYTHONHASHSEED`.
- **Order.** Files are collected in name order and tests in definition order. No random-order plugin is locked, and plugin autoload is off.
- **Nothing to warm.** No cache is read or written, so ForgeKit's warm-container rule has no counterpart.
- **Never writes the worktree.** There is no `.pytest_cache`, no bytecode and no `.coverage`; `tmp_path` directories go under `--basetemp`.
- **Git is not scrubbed**, so the hook's index is honored.

### 7. Self-test

`tools/prism/test-gate-test.sh` (mode 100755) runs on demand and is not chained into `make verify`. It runs the real recipe against throwaway fixture git worktrees with copies of the configs and checker and symlinks to the real `.venv` tools. A fixture can commit; global and system git config are ignored there. Non-vacuous companions run the bare tools.

Its cases:

- the real configs' shape;
- the pins agree across the Makefile, `pyproject.toml` and `uv.lock`;
- the real floor parses;
- clean pass, and a floor trip;
- test failures at floor 0 and at floor 100, with no floor verdict;
- no tests collected, and a collection error;
- a missing floor and eight garbled floors, all rejected before the suite;
- the ratchet: lowered, staged lower, history maximum, a raise, a garbled history entry, no git;
- the advisory: fires with the exact value, silent within 1.0 point, the floor file untouched;
- zero statements; branch coverage on, plus the empty-list trap companion; branch coverage off; never-imported files;
- each of the four inline tricks, with the defaults companion;
- structural exclusions;
- five pytest strictness cases;
- a coverage config typo;
- eight fail-closed cases;
- five environment decoys;
- determinism;
- checker usage errors;
- no writes, and an empty stage TMPDIR;
- the real-tree pass, the real worktree unchanged, and cleanup.

### 8. Mapping against ForgeKit

| ForgeKit (8ba48d5) | GupPy |
|---|---|
| One suite run serves both gates; a test failure exits before floor math | Kept |
| Floor validated before the run; absent or garbled fails closed; 0..100 | Kept; stricter format (one value line, at most one decimal) |
| `--config` / `--floor-file` fixture flags; other arguments refused | The self-test runs the real recipe on fixtures; `make test` takes no arguments; `PYTEST_ADDOPTS` is scrubbed; the checker refuses unknown arguments |
| pcov only; without it, warn and skip the floor | Stricter: exact pins, fail closed |
| `--order-by=default` | pytest's default order; plugin autoload off; stricter: the hash seed is pinned |
| Clover in a temp file, deleted | JSON and data in one temp dir, removed; stricter: no cache or bytecode either |
| Implausible, non-numeric or missing metrics fail closed | Kept; plus branch data required and the total cross-checked |
| `pct + 1e-7 < floor` | Exact rational compare |
| Advisory at +1.0, floor = measured − 0.3 rounded down to 0.1, never blocks, never writes | Kept |
| `coverage-floor.json` fields | `coverage-floor`: one value line, the rest as comments |
| Gate tests 1–5, 7–11, temp hygiene, cleanup | Kept, several widened |
| Gate tests 6a/6b (degrade without a driver) | Inverted: missing or wrong-version tools block |
| ADR-0045 Decisions 1–5 and rejected alternatives | Kept; ratchets are recorded in the floor file and git history, since GupPy ADRs change only their Status |
| Warm test container; Migrations excluded | Dropped: Symfony and Doctrine specific |
| "Never lower" documented only | Stricter: enforced against HEAD's history and the index |
| Line coverage | Stricter: statements and branches |
| `includeUncoveredFiles="true"` | Kept; stricter: files in a directory without `__init__.py` count too |
| `failOnWarning`, `error_reporting=-1`, `displayDetailsOn*` | `filterwarnings = error`, `-ra` |
| `failOnRisky` | Partial: a test that returns a value fails (its warning is an error), and xfail is strict; "no assertions" stays a review rule |
| `@codeCoverageIgnore` honored | Stricter: `# pragma: no cover` / `no branch` inert; exclusions anchored |
| testsuite `tests` minus `tests/E2e` | `testpaths = tests`; the e2e split belongs to Session 1.14 |
| `executionOrder="random"` for normal runs; bootstrap; Symfony env | Dropped |
| `^11.3`, unhashed lock; the hook skips without `vendor/`; CI does not run tests | Exact hash-locked pins checked at run time; fail closed; CI runs `make dev` and `make verify` |

GupPy is deliberately stricter than ForgeKit:

- branch coverage;
- the floor ratchet is enforced, against history and the index;
- fail-closed instead of degrade;
- inline exclusions are inert and the structural ones anchored;
- config typos fail;
- the environment is scrubbed and the hash seed pinned;
- the compare is exact;
- files in directories without `__init__.py` are counted;
- nothing is written;
- exact pins are checked at run time;
- CI runs the stage.

## Consequences

- Every commit and CI run executes the whole suite once under coverage. A failing test, coverage below the floor, a floor below a committed one, or a broken config blocks the commit.
- Like `cs` and `types`, the stage checks the worktree, not the index, except for the floor's staged value.
- New public code needs tests in the same commit, or coverage falls below the floor. The floor enforces "when to write a test" only in aggregate; per-function coverage stays a review rule.
- **These stay review rules:**
  - tests that execute without asserting (the floor measures execution, not assertions);
  - a test that imports a submodule;
  - a `TYPE_CHECKING` or `...` line with a trailing comment, which then counts as uncovered — reword it.
- **The ratchet in CI.** On a depth-1 checkout HEAD's history is one commit, so the ratchet compares the tree with itself there. The pre-commit hook enforces it. `fetch-depth: 0` in CI would make it bite there too.
- **A downstream copy.** A downstream that keeps this history inherits floor 99.7: replacing `guppy` with less-covered code needs tests, or a superseding ADR and a checker change to reset the floor. A downstream that starts a fresh history sets its own first floor (measured − 0.3).
- **Ad-hoc runs.** Bare `pytest` from the repo root no longer finds `guppy`. Ad-hoc runs use `.venv/bin/pytest -c tools/prism/pytest.ini --rootdir=.` and may write the gitignored `.pytest_cache/` and `__pycache__/`.
- **Changing a pin** means editing `pyproject.toml`, re-running `uv lock` and editing `PYTEST_VERSION` / `COVERAGE_VERSION`, all approval-gated. Re-run the self-test after a bump: its expected messages are pytest 9.1.1's and coverage.py 7.16.2's.
- **The checker depends on git.** A tree that is not a git worktree fails the stage.
- **Setup.** `make dev` now also installs pytest and coverage.py, and `docs/SETUP.md` (Session 1.18) must say so.
- **Measured cost on the dev host:** `make test` takes about 0.8 s over the current tree; the self-test takes about 40 s.
- **Reconsider if:**
  - coverage.py gains a strict-config mode, or exclusion lists that cannot match comments;
  - the suite needs xdist or subprocess measurement;
  - diff coverage or a mutation-testing gate is adopted (ADR-0045's deferred directions; mutation testing belongs off the commit path);
  - the denominator grows so that a 0.3-point margin no longer spans a legitimate commit.

## Alternatives considered

- **pytest-cov:** its fail-under shares exit status 1 with a test failure, and it adds a package.
- **An absolute `PYTHONPATH` (ADR-0005):** it needs the environment, which the stage scrubs; `pythonpath` in the ini also serves ad-hoc runs.
- **Installing the project into `.venv`:** ADR-0004 and ADR-0005 keep it uninstalled.
- **`python -I` for the suite:** it drops `PYTHONHASHSEED`.
- **Comparing the floor only with HEAD:** a floor lowered in a commit that bypassed the hook would stick.
- **A JSON floor file (ForgeKit):** one number with free-text strings; plain text gives a one-line diff per ratchet.
- **Floor 100.0:** ADR-0045's formula gives 99.7, which is equivalent until the tree passes 333 units and leaves room afterwards.
- **coverage.py's `fail_under`:** a second floor location, rounded to `precision`, with no ratchet or advisory.
- **Empty exclusion lists:** the empty-list trap switches branch coverage off.
- **coverage.py's default exclusions:** four measured comment tricks hide code.
- **`PYTHONWARNINGS=error::coverage.exceptions.CoverageWarning`:** Python ignores it.
- **ADR-0045's rejected alternatives** stay rejected: auto-ratchet, a zero-tolerance delta gate, an imported floor, a wider margin, random order with a wider floor.
- **Per-module floors:** a separate decision.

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

- ForgeKit-PRISM commit 8ba48d5: `tools/prism/coverage-check.php`, `tools/prism/coverage-floor.json`, `tools/prism/coverage-gate-test.php`, `docs/adr/0045-coverage-floor-ratchet-policy.md`, `composer.json` (`prism:test`, `prism:verify`), `phpunit.xml.dist`, `docs/SETUP.md` ("Coverage floor (prism:test)"), `AGENTS.md` (line 56), `.githooks/pre-commit`, `.github/workflows/checks.yml`.
- `docs/ROADMAP.md` lines 5 and 16 (Session 1.09); Sessions 1.12, 1.14, 1.18 and 1.24.
- pytest 9.1.1: `_pytest/config/__init__.py`, `_pytest/config/findpaths.py`, `_pytest/assertion/rewrite.py`, `_pytest/main.py`, `doc/en/reference/customize.rst`, `doc/en/explanation/goodpractices.rst`.
- coverage.py 7.16.2: `coverage/config.py`, `coverage/control.py`, `coverage/execfile.py`, `coverage/python.py`, `coverage/misc.py`.
- pytest-cov 7.1.0: `pytest_cov/plugin.py`.
- PyPI release pages for pytest, coverage, pytest-cov, pluggy, iniconfig, packaging, pygments, colorama, exceptiongroup and tomli.
- [ADR-0002](0002-module-conventions.md): Module conventions.
- [ADR-0004](0004-ruff-code-style-gate-and-uv-dev-tools.md): Ruff code-style gate and uv dev-tool install model.
- [ADR-0005](0005-import-linter-module-boundary-gate.md): Import-linter module-boundary gate.
- [ADR-0006](0006-readme-sections-doc-structure-gate.md): Readme-sections doc-structure gate.
- [ADR-0007](0007-mypy-type-check-gate.md): Mypy type-check gate.
- `tools/prism/pytest.ini`, `tools/prism/coverage.ini`, `tools/prism/coverage-floor`, `tools/prism/coverage-floor-check.py`, `tools/prism/test-gate-test.sh`, `Makefile` (`test`, `dev`), `pyproject.toml`, `uv.lock`, [`src/MODULES-README.md`](../../src/MODULES-README.md), `AGENTS.md`.
