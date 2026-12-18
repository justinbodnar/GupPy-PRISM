---
id: "0007"
title: "Mypy type-check gate"
status: accepted
date: 2026-11-02
deciders: [Justin Bodnar]
governs: [all]
---

# ADR-0007: Mypy type-check gate

- **Status:** Accepted
- **Date:** 2026-11-02
- **Deciders:** Justin Bodnar

## Context

`docs/ROADMAP.md` Session 1.08 (line 15) wires the `types` stage of `make verify` with mypy. Its ForgeKit counterpart is `tools/prism/phpstan.neon` plus `tools/prism/phpstan-baseline.neon`, and ROADMAP adds that the baseline may only shrink. Line 5 requires a comparison against ForgeKit (commit 8ba48d5) so no guardrail is lost, and a CLI self-test proving the gate blocks bad input. `AGENTS.md` rule 6 forbids adding entries to a mypy baseline.

ForgeKit's counterpart:

- **`phpstan.neon`:** `level: 6`, `paths: [../../src, ../../tests]`, and an `includes:` of the baseline. PHPStan is `^2.2` in `composer.json`, locked at 2.2.2 with no content hash.
- **Extensions:** phpstan-doctrine 2.0.25, phpstan-phpunit 2.0.16 and phpstan-symfony 2.0.19. Each adds its `extension.neon` and `rules.neon` through phpstan/extension-installer 1.4.3, which also pulls in composer/pcre's extension.
- **The baseline:** 62 entries covering 143 occurrences, 53 of them in `tests/`. It was added in one commit (b950c7e) and has never changed. The largest groups are `argument.named` (26) and phpstan-phpunit's `staticMethod.alreadyNarrowedType` (18).
- **The policy:** "pre-existing findings are recorded … new findings fail the build" (ForgeKit `AGENTS.md` line 55). Two PHPStan behaviors help it along: `reportUnmatchedIgnoredErrors: true` (the default) fails a run when an entry no longer matches, and each entry carries a `count:`. Nothing stops `--generate-baseline` from growing the file, and ForgeKit's rule 6 covers only the PHPArkitect baseline. No ForgeKit document defines the level or a shrink-only rule.
- **`composer prism:stan`:** runs `vendor/bin/phpstan analyse --configuration=tools/prism/phpstan.neon --no-progress`, stage 6 of 11 in `prism:verify`.
  - CI (`checks.yml`) does not run it.
  - The pre-commit hook skips `prism:verify` when `vendor/` is missing.
  - There is no PHPStan self-test.
  - ForgeKit's ADR-0053 notes that no fitness function covers `tools/prism/`.

Measured on 2026-11-02:

- **The pin.** mypy 2.4.0 (2026-10-01, MIT, not yanked) is the newest release at least two weeks old; 2.4.1 was 5 days old. The sdist sha256 `77bdaebd…ec00d6e` matches PyPI and `uv.lock`. 2.4 parses with a new native, Ruff-based parser by default; that is what its new ast-serialize and librt dependencies are for.
- **What `--strict` enables in 2.4.0** (`mypy --help`): `disallow_any_generics`, `disallow_subclassing_any`, `disallow_untyped_calls`, `disallow_untyped_defs`, `disallow_incomplete_defs`, `check_untyped_defs`, `disallow_untyped_decorators`, `warn_redundant_casts`, `warn_unused_ignores`, `warn_return_any`, `no_implicit_reexport`, `strict_equality` and `extra_checks`. It includes neither `warn_unreachable` (`command_line.rst`) nor `warn_unused_configs`.
- **The tree is clean.** The configuration below reports `Success: no issues found` over the worktree's three Python files (`src/guppy/__init__.py`, `src/guppy/__main__.py`, `tools/prism/readme-sections-check.py`) in about 0.85 s cold. There is nothing to record in a baseline.
- **Ways to hide a finding without a config edit.** mypy has no switch that disables any of these. A spike confirmed each one silences a real error:
  - `# type: ignore` in bare, `[code]`, no-space and tab forms. On the first line it silences the whole file, and it also works inside a multi-line statement.
  - A column-0 `# mypy: ignore-errors` anywhere in the file.
  - `@no_type_check`, including under an alias.
  - A `.pyi` beside a `.py` of the same name: mypy checks the stub and silently drops the `.py`.
  - Code mypy deems unreachable is skipped with no `warn_unreachable` warning: `if not TYPE_CHECKING:`, the `else` of `if TYPE_CHECKING:`, `MYPY = False; if not MYPY:`, and a module-level `assert sys.platform == "win32"`, which skips the rest of the file (`common_issues.rst`).

  ruff 0.17.1 can flag only blanket ignores (`PGH003`).
- **Config failures are silent.** mypy exits 0 on an unrecognized or invalid option and runs without it: with `strictt = True` or `strict = Tru`, strict mode is silently off. A per-module section that matches nothing is only a note. A `[DEFAULT]` section is inherited into `[mypy]` (`RawConfigParser`) and is not listed as a section.
- **Scope.** With `files = <dir>`, mypy exits 2 if a listed directory holds no Python file ("There are no .py[i] files in directory 'tests'"). `tests/guppy/` holds only `.gitkeep`. Crawling a directory skips dot-directories, `__pycache__`, `site-packages` and `node_modules` (`find_sources.py`). `exclude_gitignore` matches `.gitignore` files and `.git/info/exclude`, not the index and not the global excludes file (`modulefinder.py`).
- **Environment.**
  - `MYPY_CACHE_DIR` overrides the config's `cache_dir`; a spike wrote a cache that way.
  - `MYPYPATH` is searched first and also defines package bases.
  - `MYPY_NUM_WORKERS` with a `/dev/null` cache fails ("Cache must be enabled in parallel mode").
  - A fake `mypy` package on `PYTHONPATH` can answer `.venv/bin/mypy --version`.
  - With no `platform` option, mypy uses the host's `sys.platform`, or `emscripten` when `PYODIDE` is set.
  - With `--config-file`, no other config file is read.
- **Cache.** The cache is written even without incremental mode unless `cache_dir` is `/dev/null` (`config_file.rst`, `command_line.rst`). With `/dev/null`, a run wrote nothing.
- **Alternatives on PyPI.**
  - pyright 1.1.414 is a wrapper that needs Node.js (nodeenv or nodejs-wheel-binaries), and basedpyright 1.40.2 needs nodejs-wheel-binaries.
  - ty's newest release at least two weeks old is 0.0.89, still beta.
  - pyrefly 1.4.0 is not the tool ROADMAP names.
  - basedmypy, a mypy fork with a native baseline, last released on 2025-03-09.
  - mypy-baseline 0.7.4 (MIT) filters mypy output against a file.

## Decision

### 1. Tool, pin and install

- mypy is installed by the ADR-0004 pattern. `pyproject.toml`'s `dev` extra pins `mypy==2.4.0`. `uv lock` locks it and four new dependencies with sha256 hashes: ast-serialize 0.13.1 (2026-10-17, MIT), librt 0.16.0 (2026-09-29, MIT), mypy-extensions 1.1.0 (2025-04-22, MIT) and pathspec 1.1.1 (2026-04-27, MPL-2.0). typing-extensions 4.16.0 was already locked, and tomli is excluded by its `python_version < "3.11"` marker. Every package is at least two weeks old.
- `uv.lock` gains a `resolution-markers` header (`>= '3.15'` and `< '3.15'`) from mypy's two `typing_extensions` markers. No existing package changes.
- `make types` (chain position 7 of 11, unchanged) fails in four cases:
  - `.venv/bin/mypy` is missing;
  - `--version` reports anything but `MYPY_VERSION` (2.4.0);
  - `.venv/bin/python` is missing;
  - the config or the checker (§5) is missing.
- The project stays uninstalled (`--no-install-project`). That answers ADR-0004's open question for mypy.

### 2. Scope and module names

`tools/prism/mypy.ini`:

- **Scope.** `files = .` and `exclude_gitignore = True`. mypy checks every Python file in the worktree except `.gitignore` matches and its own skips. That covers `src/`, `tests/` and `tools/prism/*.py`, which answers ADR-0006's question about `tools/`. Rule T7 (§5) fails on any committed Python file this scope misses.
- **Module names.** `mypy_path = $MYPY_CONFIG_FILE_DIR/../../src` (absolute once mypy expands it) and `explicit_package_bases = True`. As a result:
  - first-party modules are named `<module>` from `src/`;
  - every other file is named from the repo root (`tests.<module>.test_x`, `tools.prism.readme-sections-check`), so a `tests/<module>/` directory needs no `__init__.py`;
  - `import <module>` in a test resolves to `src/`.
- **Target.** `python_version = 3.12` (the floor of `requires-python`) and `platform = linux` (the dev host and CI). Without the pin, the host decides which branches mypy skips.
- **Writes.** `cache_dir = /dev/null`, so mypy never writes.

### 3. Strictness

`strict = True`, plus the checks it leaves out that ForgeKit's level 6 includes:

| PHPStan level 6 (ForgeKit) | mypy |
|---|---|
| Levels 0–5: unknown symbols, argument count and types, return and property types | Default error codes; `check_untyped_defs` (strict), because PHPStan checks every body |
| L1 `checkMaybeUndefinedVariables` | `enable_error_code = possibly-undefined` |
| L4 always-true conditions, already-narrowed types, never-null `?->`, unreachable code | `warn_unreachable`, `strict_equality` (strict), `strict_equality_for_none`, `redundant-expr`, `truthy-bool`, `truthy-iterable`; §5 rule T6 for code mypy skips silently |
| L6 `checkMissingTypehints`, including iterable value types | `disallow_untyped_defs`, `disallow_incomplete_defs`, `disallow_any_generics`, `disallow_untyped_calls`, `disallow_untyped_decorators` (strict) |
| L6 `checkMissingVarTagTypehint` | Default `var-annotated`; locals are inferred |
| Typed properties are invariant in PHP | `mutable-override` |
| `reportUnmatchedIgnoredErrors` | `warn_unused_ignores` (strict), `warn_unused_configs`; §4 |
| L4 `return.unusedType` | No mypy 2.4.0 code; a review rule |
| PHPDoc rules, class-name case, magic `__get`/`__call`, `isset`/`??`, by-reference parameters, `@throws` | Not applicable to Python |

`no_implicit_reexport` (part of strict) enforces part of ADR-0002's public surface. A name that a package root imports from elsewhere can be imported from the root, or read as `root.name`, only if the root re-exports it (`__all__` or `import X as X`). Measured: without `__all__` the import fails with `[attr-defined] … does not explicitly export`, and with `__all__` it passes. The following are not flagged and stay review rules:

- names defined in the root but missing from `__all__`;
- `_`-prefixed names;
- attribute access to a submodule.

Not enabled:

- `disallow_any_explicit` and `disallow_any_expr` (PHPStan levels 9–10; ForgeKit stops at 6);
- `deprecated`, `explicit-override` and `exhaustive-match` (no ForgeKit counterpart);
- `ignore-without-code` (moot: §5 blocks every ignore).

### 4. Baseline policy

There is no baseline: the tree has zero findings, and any finding fails the stage. "The baseline may only shrink" is enforced as "nothing may hide a finding". There are three parts:

- **Inline suppressions and skipped code fail** (§5).
- **Config diagnostics fail.** Any diagnostic mypy prints about `tools/prism/mypy.ini` (a line starting with that path) fails the stage. This catches a misspelled or invalid option. With `warn_unused_configs`, it also catches a per-module section that matches nothing, so a stale exemption fails as PHPStan's `reportUnmatchedIgnoredErrors` does.
- **The only exemption channel is `tools/prism/mypy.ini`.** It is approval-gated (`AGENTS.md` "When to stop and ask the developer" #4), and the self-test pins its exact shape. A downstream with pre-existing findings adopts a baseline only through an ADR that supersedes this section.

### 5. Inline suppressions and skipped code

`tools/prism/types-suppressions-check.py` is the stage's first leg. It is stdlib-only, mode 100644, with no shebang, and is run by `.venv/bin/python -I -B`, like ADR-0006's checker. It is a custom build, approved under PRISM.md standing instruction 3: mypy has no switch for any of this, and ruff can flag only blanket ignores.

The checker lists files with `git -c core.excludesFile=/dev/null ls-files --cached --others --exclude-standard -- '*.py' '*.pyi'`. That is a superset of mypy's sources, because git then ignores exactly what mypy ignores. The rules:

| Rule | Fails on |
|---|---|
| T1 | A comment token matching `#\s*type\s*:\s*ignore`, in any case. Text inside strings is not a suppression (measured) |
| T2 | A physical line whose first non-blank text is `# mypy:`, in any spacing or case, also inside a string |
| T3 | A name token `no_type_check` or `no_type_check_decorator` |
| T4 | A `.pyi` beside a `.py` of the same name |
| T5 | A file that cannot be read, tokenized or parsed |
| T6 | A negated `TYPE_CHECKING` or `MYPY` test; an `if` (with `else`/`elif`) or conditional expression on one; a module-level `assert` on `sys.platform`, `sys.version_info`, `TYPE_CHECKING` or `MYPY` |
| T7 | A listed file that mypy never checks: one under a dot-directory, `__pycache__`, `site-packages` or `node_modules`, or a tracked file that matches an ignore pattern |

The checker reports every violation as `path:line: [Tn] …` in one run, then a fix line pointing to `mypy.ini`. Its exit status feeds the stage, and both legs always run.

### 6. Never writes; the environment

The recipe's first statement is `unset MYPYPATH PYTHONPATH MYPY_CACHE_DIR MYPY_NUM_WORKERS`, so the caller's environment cannot:

- add a search path;
- fake the version check;
- re-enable the cache;
- break the run with parallel workers.

With `cache_dir = /dev/null` and the checker at `-B`, the stage writes nothing.

### 7. Self-test

`tools/prism/types-gate-test.sh` runs on demand and is not chained into `make verify`. It runs the real recipe against throwaway fixture git worktrees. Each one holds copies of the real `mypy.ini` and checker and symlinks to the real `.venv` binaries. Where a case blocks a trick, a bare-mypy companion run shows the trick really hides an error, so no case passes vacuously. Its cases:

- the real config's shape: only `[mypy]`, no `[DEFAULT]`, exactly the approved options;
- `python_version` equal to `requires-python`;
- a clean pass, and a mistyped function blocking;
- each strictness option producing its error code, and the platform pin under `PYODIDE`;
- the re-export rule, with an `__all__` companion;
- each of 12 honored suppression forms;
- strings not flagged, and a `# mypy:` line inside a docstring flagged;
- a shadowing stub;
- the four skipped-code forms;
- two out-of-scope committed files;
- four config problems;
- six fail-closed cases;
- four environment decoys;
- scope, including the real tree's sources against git's file list;
- no writes;
- the real-tree pass, the real worktree unchanged, and cleanup.

Mapping against ForgeKit:

| ForgeKit (8ba48d5) | GupPy |
|---|---|
| `level: 6` | `strict = True` plus the level-1 and level-4 checks above |
| `paths: ../../src, ../../tests` | Stricter: the whole worktree (`files = .`), including `tools/prism/`, and T7 |
| A 62-entry baseline, never shrunk | No baseline; zero findings |
| "New findings fail" | Kept; and nothing can hide one (§4, §5) |
| `reportUnmatchedIgnoredErrors`, per-entry `count` | `warn_unused_ignores`, `warn_unused_configs` and the config-diagnostic failure; every occurrence fails |
| Inline `@phpstan-ignore` allowed (unused) | Stricter: blocked, like ADR-0004's inert `# noqa` |
| phpstan-phpunit, phpstan-symfony, phpstan-doctrine, composer/pcre, extension-installer | Dropped: PHPUnit, Symfony, Doctrine, PHP `preg_*` and Composer specific; mypy plugins are explicit and none is needed |
| `prism:stan --no-progress` | `make types` (mypy prints no progress) |
| `^2.2`, unhashed lock | Exact pin, hash-locked, checked at run time |
| Hook skips without `vendor/`; CI does not run it | Fail-closed; CI runs `make dev` and `make verify` |
| No self-test | `tools/prism/types-gate-test.sh` |
| Cache in PHPStan's temp dir | Never writes |

GupPy is deliberately stricter than ForgeKit:

- it has no baseline;
- it blocks inline suppressions and the skipped-code tricks;
- it fails on config typos;
- it checks the whole worktree, including `tools/prism/`;
- it checks `None` and every union member, as PHPStan does only from level 7;
- it uses an exact, hash-locked pin checked at run time;
- it fails closed;
- CI runs it, and it has a self-test.

## Consequences

- Every commit and CI run type-checks every Python file in the worktree under strict mypy. Like `cs`, the stage checks the worktree, not the index, so unrelated unstaged Python must also be clean.
- A new module's code must be fully annotated from its first commit. Session 1.09's tests are checked the moment they land.
- Part of the name-level public surface is now enforced (§3). The rest stays a review rule.
- **These stay review rules:**
  - explicit `Any` and `cast`;
  - `if sys.version_info …` and `if sys.platform …` branches mypy skips. These are legitimate compatibility guards, but a branch for Python 3.13 or later runs unchecked on the 3.14 dev host and CI;
  - a module-level `__getattr__`, which makes every missing attribute `Any`;
  - defined-but-unexported names.
- T2 and T3 are deliberately broad. A comment or name that merely mentions them fails; reword it.
- **Changing the pin** means editing `pyproject.toml`, re-running `uv lock` and editing `MYPY_VERSION`, all approval-gated. Re-run the self-test after a bump: its expected messages and the `-v` log format in its scope case are mypy 2.4.0's.
- **The checker depends on git.** A tree that is not a git worktree fails the stage.
- **Setup.** `make dev` now also installs mypy, and `docs/SETUP.md` (Session 1.18) must say so. The stage needs neither uv nor the network.
- **Measured cost on the dev host:** `make types` takes about 1 s over the current tree; the self-test takes about 33 s.
- **Reconsider if:**
  - mypy gains a native baseline, or a switch that disables inline configuration and ignores (the checker could then shrink);
  - a downstream needs `if TYPE_CHECKING: … else:` (amend T6 by a superseding ADR);
  - the tree grows enough that a warm cache matters.

## Alternatives considered

- **pyright or basedpyright:** they add a Node.js runtime to a Python toolchain, and ROADMAP line 15 and PRISM.md name mypy.
- **ty (beta, 0.0.x) or pyrefly:** not the tool ROADMAP names; ty is pre-release.
- **basedmypy (native baseline):** a fork whose last release is 20 months old.
- **mypy-baseline or a checked-in baseline file:** there are no findings to record. It would add a tool and a file that could only grow.
- **`--strict` alone:** it drops PHPStan's level-1 and level-4 checks.
- **`disallow_any_explicit`:** beyond ForgeKit's level 6, and impractical with untyped third-party code.
- **`files = src, tests, tools/prism`:** fails today on the empty `tests/`, and leaving `tests` out would skip Session 1.09's first test silently.
- **Allowing `# type: ignore[code]` (with `ignore-without-code`):** it lets an agent grant itself an exemption without touching an approval-gated file, which is what ADR-0004 rejected for `# noqa`.
- **A grep in the Makefile instead of a checker:** it cannot tell comments from strings, and nothing lints shell inside a Makefile.
- **A warm `.mypy_cache`:** saves under a second and makes the stage write to the worktree.
- **Installing the project into `.venv`:** `mypy_path` resolves `src/` without it (ADR-0005's reasoning).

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

- ForgeKit-PRISM commit 8ba48d5: `tools/prism/phpstan.neon`, `tools/prism/phpstan-baseline.neon`, `composer.json` (`prism:stan`, `prism:verify`, PHPStan packages), `composer.lock`, `AGENTS.md` (lines 34 and 55), `docs/adr/0053-secret-scanning-and-code-style-gates.md`, `.githooks/pre-commit`, `.github/workflows/checks.yml`, PHPStan 2.2.2 `conf/config.level0.neon` to `config.level10.neon` and `conf/config.neon`.
- `docs/ROADMAP.md` lines 5 and 15 (Session 1.08); Sessions 1.09, 1.12, 1.18 and 1.24.
- mypy 2.4.0 sdist: `CHANGELOG.md`, `docs/source/command_line.rst`, `config_file.rst`, `error_code_list.rst`, `error_code_list2.rst`, `inline_config.rst`, `common_issues.rst`, `mypy/main.py`, `mypy/options.py`, `mypy/config_parser.py`, `mypy/find_sources.py`, `mypy/modulefinder.py`, `mypy/build.py`, `mypy/util.py`.
- PyPI release pages for mypy, ast-serialize, librt, mypy-extensions, pathspec, typing-extensions, tomli, mypy-baseline, basedmypy, pyright, basedpyright, ty and pyrefly.
- ruff 0.17.1 rule `PGH003`.
- [ADR-0002](0002-module-conventions.md): Module conventions.
- [ADR-0004](0004-ruff-code-style-gate-and-uv-dev-tools.md): Ruff code-style gate and uv dev-tool install model.
- [ADR-0005](0005-import-linter-module-boundary-gate.md): Import-linter module-boundary gate.
- [ADR-0006](0006-readme-sections-doc-structure-gate.md): Readme-sections doc-structure gate.
- `tools/prism/mypy.ini`, `tools/prism/types-suppressions-check.py`, `tools/prism/types-gate-test.sh`, `Makefile` (`types`, `dev`), `pyproject.toml`, `uv.lock`, [`src/MODULES-README.md`](../../src/MODULES-README.md), `AGENTS.md`.
