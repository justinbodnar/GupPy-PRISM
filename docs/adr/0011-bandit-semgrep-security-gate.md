---
id: "0011"
title: "Bandit and semgrep security gate"
status: accepted
notes: "Extends ADR-0004 §1 for semgrep only: uv.lock records semgrep with no dependencies (a [[tool.uv.dependency-metadata]] entry), because its declared ones carry advisories (ADR-0010) and its OCaml scan path imports none of them."
date: 2026-11-03
deciders: [Justin Bodnar]
governs: [all]
---

# ADR-0011: Bandit and semgrep security gate

- **Status:** Accepted
- **Date:** 2026-11-03
- **Deciders:** Justin Bodnar

## Context

`docs/ROADMAP.md` Session 1.12 (line 19) wires two things:

- the blocking `security-gate` stage of `make verify`, with bandit and semgrep (Python rules);
- the on-demand advisory `make security` that `ORCHESTRATOR.md` step m.1 runs. Its findings are advisory, and its clean report reads "Ran N rules on M files: 0 findings".

Line 5 requires a comparison against ForgeKit (commit 8ba48d5), so that no guardrail is lost, and a CLI self-test proving the gate blocks bad input.

ForgeKit's counterpart:

- **`composer.json`:** `"prism:security": "semgrep --config=p/php --config=tools/prism/billing-entitlement-reads.yaml --config=tools/prism/base-path-literals.yaml --error src/ tests/"`. It is the 9th of the 11 steps of `prism:verify`, after `prism:audit` and before `prism:lint-symfony`.
- **`p/php`:** a Semgrep Registry pack, fetched over the network on every run.
- **`tools/prism/billing-entitlement-reads.yaml`** (ADR-0044, `status: proposed`): three AST rules. Only the Billing module may read three Billing-owned columns. The rules close "the raw-SQL-string / value-access side-channel that Deptrac (which sees only PHP imports) cannot". String content is matched with the decoded string-literal operator `"=~/regex/"`, never with a raw-text `pattern-regex`. The allow-list is `paths.exclude`.
- **`tools/prism/base-path-literals.yaml`** (ADR-0036): five rules. No browser-visible absolute path (cookie path, redirect target, raw `Location` header, raw `setcookie`) may be hardcoded, because a subdirectory mount breaks it.
- **Each file's `*-gate-test.php` self-test:**
  - runs only its own rules with `--error --json --quiet --disable-version-check --no-rewrite-rule-ids`;
  - asserts the exit code and the rule id;
  - checks that the real tree is clean and `git status --porcelain` is unchanged;
  - exits 1 when semgrep is missing.

  It does not check the version, does not disable metrics, and does not test `nosemgrep`.
- **ADR-0044:** "Semgrep is currently unpinned (1.163.0 on the dev host); pinning it … is a recommended follow-up". `docs/SETUP.md` installs no semgrep (SETUP-GAPS gap 1).
- **The hook and CI:** the hook skips `prism:verify` without `vendor/`, and CI never runs semgrep.
- **`ORCHESTRATOR.md:48`** calls `prism:security` advisory, while `--error` inside `prism:verify` makes it blocking.

Measured on 2026-11-03 on the dev host: Ubuntu 26.04.1, CPython 3.14.4, uv 0.13.1. Scratch copies and venvs only.

- **The pins.**
  - bandit 1.9.4 (2026-02-25, Apache-2.0 per its wheel METADATA and `licenses/LICENSE`) is the newest release.
  - semgrep 1.181.0 (2026-10-14, `License-Expression: LGPL-2.1-or-later`) is the newest release at least two weeks old. 1.182.0, 1.181.1, 1.182.1 and 1.183.0 were younger.
  - Neither is yanked, and neither repository is archived.
  - semgrep's `manylinux_2_34_x86_64` wheel carries `cp314`/`py314` tags. It installs and runs under CPython 3.14.4.
- **semgrep's declared dependencies.**
  - Every release up to 1.183.0 pins `mcp==1.29.0`, `opentelemetry-api~=1.37.0` (and the matching sdk, exporter and instrumentation), `click~=8.4.2` and `tomli~=2.4.0`.
  - Locked as declared, they took `uv.lock` from 44 to 100 packages, downgraded click 8.5.0 → 8.4.2 and tomli 2.5.0 → 2.4.1, and turned `make audit` red with 5 OSV advisories:
    - mcp 1.29.0: CVE-2026-116684, CVE-2026-116685 and CVE-2026-116686 (fixed in 1.30.0), and CVE-2026-59951 (fixed in 2.2.0);
    - opentelemetry-api 1.37.0: CVE-2026-114603 (fixed in 1.45.1).
  - uv `override-dependencies` forcing fixed versions turned the audit green, but semgrep's Python CLI then crashed: `No module named 'mcp.server.fastmcp'`.
- **semgrep's two engines** (strace execve traces):
  - The `semgrep` launcher execs `semgrep-core` as `osemgrep`. By default, osemgrep execs `pysemgrep`, the Python CLI that imports every one of those dependencies at load.
  - `scan --experimental` keeps the scan in the OCaml engine, with no Python process at all.
  - With no Python dependencies installed, every other path dies with `ModuleNotFoundError` and prints no report.
  - On a 31-finding fixture, both engines reported identical findings.
- **Registry rules.**
  - The Semgrep Rules License v1.0 says: "You may use the rules only for your own internal business purposes. This license does not allow you to distribute the rules, or to make them available to others as a service."
  - `--config p/python` made 5 inet connections. `--metrics auto` sends metrics whenever a config pulls from the registry. `--validate` runs the registry's `p/semgrep-rule-lints`.
- **The tree.** It has 8 Python files. bandit 1.9.4 loads 75 tests. Run with every test at every level and `--ignore-nosec`, it finds 11 issues, none in `src/`:
  - B101 at `tests/guppy/test_init.py:14`, `:18`, `:24` and `tests/guppy/test_main.py:17`, `:26`;
  - B310 at `tools/prism/audit-check.py:235`;
  - B404 at `tools/prism/coverage-floor-check.py:33` and `tools/prism/types-suppressions-check.py:37`;
  - B603 at `tools/prism/coverage-floor-check.py:111` and `tools/prism/types-suppressions-check.py:58`;
  - B607 at `tools/prism/coverage-floor-check.py:111`.
- **What bandit 1.9.4 misses** (all 75 tests on, a planted fixture):
  - a shell given a script through an argument vector (`subprocess.run(["sh", "-c", cmd])` gets only the inventory tests B603/B607; `os.execv("/bin/sh", ["sh", "-c", cmd])` gets only B606);
  - `asyncio.create_subprocess_shell` and `loop.subprocess_shell`;
  - `shell=True` passed through `**{…}` or `**opts`, because B602 matches the keyword by name;
  - `ctx.check_hostname = False` and `ssl.CERT_NONE`, and `ssl._create_unverified_context` when it is referenced rather than called;
  - `yaml.unsafe_load`;
  - every dynamic import and `sys.path` change. import-linter cannot see these either.
- **What makes the bare tools pass when they should not.** The self-test's companions record each of these:
  - `# nosec`, a `.bandit` file (with directory targets), `# nosemgrep` in five spellings, `.semgrepignore` files, and semgrep's built-in ignore list. The ignore list silently drops `tests/` with directory targets: on this tree, `semgrep … src tests tools/prism` scanned 6 of 8 files and exited 0.
  - bandit's default excludes, which match as substrings unless a directory of that name exists. An explicit `src/pkg/CVS_tools.py` was dropped with exit 0.
  - A syntax error. bandit lists it and exits 0; semgrep scans the file with no error, even with `--strict`.
  - An empty target set (both tools exit 0).
  - A file over 1,000,000 bytes, which semgrep skips silently.
  - A semgrep timeout, which exits 0 without `--strict` and loses the finding (a 40,000-line file took 13.9 s).
  - A rule-level `paths` filter outside git, which matches nothing.
  - `metavariable-regex` over quoted source text, which finds nothing in a file that uses PEP 695 generics, a `type` alias or a `match` statement. The decoded `"=~/…/"` operator finds everything there.
  - `SEMGREP_BASELINE_COMMIT=HEAD`, which hides committed findings, and `SEMGREP_RULES`.
  - A fake `bandit` or `semgrep` package on `PYTHONPATH`. It forged both version lines.
  - A poisoned stevedore entry-point cache (`$XDG_CACHE_HOME/python-entrypoints`, written for any interpreter outside `/tmp`). It dropped B602.
  - An unknown test id in a skip list, which only warns on stderr.
- **Network and writes.**
  - Bare osemgrep with `--metrics on`, or with `SEMGREP_SEND_METRICS=on`, attempted 4 inet connections; a registry config attempted 8.
  - With `--metrics off --disable-version-check` and an emptied environment, a full scan made none, and `--metrics off` beats the variable.
  - osemgrep made no version-check call even when one was enabled.
  - pysemgrep writes `~/.semgrep/settings.yml`, `~/.semgrep/semgrep.log` and `~/.cache/semgrep_version`. osemgrep with the stage's flags writes nothing.
- **make.**
  - A command-line or `MAKEFLAGS` assignment beats a target-specific `:=`. `override` holds, and so do target-specific `override SHELL := /bin/sh` and `.SHELLFLAGS`.
  - Chain-wide, `MAKEFLAGS=i` makes a failing chain print OK with exit 0, `MAKEFLAGS=n` runs nothing with exit 0, and `SHELL=/bin/true` passes any target that does not pin its shell.

## Decision

### 1. Tools, pins and install

- bandit **1.9.4** and semgrep **1.181.0**, exact pins in the `pyproject.toml` `dev` extra, locked in `uv.lock` and installed by `make dev` (ADR-0004). `BANDIT_VERSION` and `SEMGREP_VERSION` in the `Makefile` are the run-time pins.
- semgrep is locked with **no Python dependencies**, through a `[[tool.uv.dependency-metadata]]` entry (`name = "semgrep"`, `version = "1.181.0"`, `requires-dist = []`):
  - This entry exists because semgrep pins `mcp==1.29.0` and `opentelemetry-api~=1.37.0`, which carry open OSV advisories that would fail the audit stage (ADR-0010). The engine this gate runs imports none of them.
  - **On every semgrep bump**, re-check that the new release still needs the entry, make its version match the pin, and re-run `make audit` and the self-test.
- The real `uv lock` ran at 2026-11-03T16:25:18Z: 44 → 48 packages, none removed or changed, resolution markers unchanged. Each new package's age, from its earliest file:

| Package | Version | Age (days) |
|---|---|---|
| bandit | 1.9.4 | 251.4 |
| pyyaml | 6.0.3 | 403.8 |
| semgrep | 1.181.0 | 19.8 |
| stevedore | 5.9.1 | 75.0 |

### 2. Engine: semgrep's OCaml engine only

- Every semgrep invocation is `semgrep scan --experimental` or `semgrep --version --experimental`. Because the lock holds no Python dependencies for semgrep, any path that reaches its Python CLI crashes and fails the stage. The self-test proves this for a dropped `--experimental`, an injected `--legacy`, an injected `--pro` and the version check.
- **Fallback.** If `--experimental` changes meaning, or semgrep drops the OCaml scan path, the fallback is Opengrep. Opengrep is the LGPL-2.1 fork of Semgrep CE, published as standalone sigstore-signed binaries; v1.31.0 (2026-10-15) was the newest release at least two weeks old. It would be installed like gitleaks (ADR-0009), through a superseding ADR.

### 3. Scope

- Every Python file in the worktree: `git ls-files` with tracked and untracked files, minus ignored ones, and with the `GIT_INDEX_FILE` a commit hook passes. The files are passed to both tools as explicit targets. This is stricter than ForgeKit's `src/ tests/`, and it answers ADR-0006's open question (`:205`): `tools/prism/*.py` is covered.
- These fail the stage, because neither scanner would see them:
  - a listed `*.py` missing from the worktree, whose index copy would be committed unscanned;
  - a `*.pyw` or an `*.ipynb`;
  - a file without a `.py` suffix whose first line is a `python` shebang.
- `*.pyi` stubs carry no runtime code and are not scanned.
- A file directly in a directory listed in `bandit-tools.toml` `[tool.prism.security] dirs` (`tools/prism`) is in the **tools scope**. Every other file is in the **code scope**.

### 4. bandit profiles: path-scoped exemptions in committed TOML

Every leg runs every test at every severity and confidence, with `--ignore-nosec` and `-x ''` (no default excludes), and with explicit targets, so a `.bandit` file is never read. There is no threshold and no baseline. The profiles are TOML, so the stdlib checker can read them. The checker rejects any key not shown here. bandit's legacy "profiles" print a deprecation warning, so they are not used.

| File | Used by | Exemptions, with their paths | Tests run |
|---|---|---|---|
| `tools/prism/bandit.toml` | gate, code scope | B404, B603, B607: the whole scope. B101: `./tests/*` only | 72 |
| `tools/prism/bandit-tools.toml` | gate and advisory, tools scope | B310, B404, B603, B607: the tools scope | 71 |
| `tools/prism/bandit-advisory.toml` | advisory, code scope | B101: `./tests/*` only | 75 |

- **B404/B603/B607** inventory subprocess use, and are advisory. The dangerous forms still block: B602, B605, B604, B609 and `prism-shell-command-injection`.
- **B101:** asserts are how pytest asserts. bandit names explicit targets with a leading `./`, so the pattern is `./tests/*`.
- **B310:** `audit-check.py` queries the PyPI Simple API, and its `INDEX_URL` admits only `https?://` URLs.
- **The advisory keeps the tools scope's exemptions.** That was the human's decision: `make security` adds B404/B603/B607 back on all non-tools code.

### 5. semgrep rules: repo-owned only

The Semgrep Rules License forbids distributing registry rules, and a base repo is copied downstream. Fetching them at run time puts the network, unpinned content and metrics on the commit path. So there are **no registry rules, no login and no token**. bandit supplies the generic ruleset. Every rule is an AST pattern, with no `pattern-regex` and no `metavariable-regex`; string contents use the decoded `"=~/…/"` operator, as ForgeKit's rules do. Each rule has `severity: ERROR`.

- **`tools/prism/semgrep-security.yaml`** closes the bandit gaps measured above, on every path:
  - `prism-shell-command-injection`:
    - any list or tuple whose first item is a shell (`sh`, `bash`, `dash`, `zsh`, `ksh`, `mksh`, `ash`, `busybox`, in any directory or behind `env`) and that holds a `-…c…` flag;
    - the varargs forms (`asyncio.create_subprocess_exec`, `loop.subprocess_exec`, `os.exec*`);
    - any `**kwargs` expansion into `subprocess.*`;
    - `asyncio.create_subprocess_shell` and `loop.subprocess_shell`.

    A literal script blocks too, as B602 blocks a literal `shell=True` in this all-severity gate.
  - `prism-tls-verification-disabled`: `check_hostname = False`, `ssl.CERT_NONE`, `ssl._create_unverified_context`, and a reassigned `ssl._create_default_https_context`.
  - `prism-yaml-unsafe-load`: `yaml.unsafe_load` and `yaml.unsafe_load_all`. PyYAML 6.0.3 documents them as resolving "all tags, even those known to be unsafe on untrusted input". `full_load` is not flagged; it resolves "all tags except those known to be unsafe".
- **`tools/prism/semgrep-boundaries.yaml`:**
  - `prism-dynamic-import`, scoped to `src/`, flags:
    - `importlib.import_module`, `__import__` and `importlib.__import__`;
    - `spec_from_file_location`, `module_from_spec`, `importlib.machinery` loaders and `zipimporter`;
    - `runpy.run_path` and `run_module`;
    - every `sys.path` change, `sys.meta_path`, `sys.path_hooks`, `sys.modules[…] =` and `site.addsitedir`.
  - This is ADR-0044's principle carried over to Python. import-linter (ADR-0005) sees only import statements, so this is the side channel it cannot see. `tests/` legitimately uses `runpy` and `importlib.reload`.
- ForgeKit's two rule files do not apply: GupPy has no billing or database, and no HTTP, cookies or mounts. A downstream adds its own invariant rules under `tools/prism/`.

### 6. The stage and the checker

- **One recipe, `SECURITY_SCAN`,** serves `security-gate` (chain position 10 of 11) and `security`, with the mode as a literal `$(call)` argument.
  - Every variable is `override`, and both targets pin `SHELL` and `.SHELLFLAGS`. So the command line, `MAKEFLAGS` and `make -e` cannot swap a tool, the checker, the mode or the shell.
  - The recipe creates one `mktemp -d` directory (`home/`, `tmp/`) behind an `EXIT` trap.
  - The pin checks run under `env -i`:
    - `.venv/bin/bandit --version` must print `bandit 1.9.4`;
    - `.venv/bin/semgrep --version --experimental` must print exactly `1.181.0`;
    - the interpreter and the checker must exist, and `git` must be on `PATH`.
  - It then runs the checker under `env -i`, passing `GIT_INDEX_FILE` through when it is set.
- **`tools/prism/security-check.py`** is stdlib-only, mode 100644, with no shebang, and is run by `.venv/bin/python -I -B`. It is a custom build approved under PRISM.md standing instruction 3. No tool lists the worktree, runs both scanners on exactly that list and verifies the result, and both scanners exit 0 on skipped files. Exit status: 0 pass, 1 fail, 2 usage. It runs the scanners itself, so exit codes are exact and file lists are NUL-safe. Each child gets exactly nine variables:
  - `PATH` (the venv's `bin`, then `/usr/bin:/bin`);
  - `HOME`, `XDG_CACHE_HOME` and `TMPDIR`, all inside the temp dir;
  - `LANG` and `LC_ALL` (`C.UTF-8`);
  - `PYTHONDONTWRITEBYTECODE`, `PYTHONNOUSERSITE` and `NO_COLOR`.

  A child that runs longer than 300 s fails. The checker requires:
  - the three profiles have their shape, and every skip is a loaded test;
  - bandit loads exactly the pinned 75 tests;
  - the rule ids are unique;
  - **bandit, per scope** (`bandit -q -f json -o <report> -x '' --ignore-nosec --severity-level all --confidence-level all -c <profile> -- <files>`): an empty stderr, no `errors`, a scanned set equal to the scope's files, and an exit status that agrees with the report;
  - **semgrep, once** (`semgrep scan --experimental --config tools/prism/semgrep-security.yaml --config tools/prism/semgrep-boundaries.yaml --metrics off --disable-version-check --disable-nosem --no-rewrite-rule-ids --project-root . --no-git-ignore --max-target-bytes 0 --timeout 5 --timeout-threshold 3 --strict --error --time --json --quiet -- <files>`):
    - an empty stderr and the pinned `version`;
    - no `errors` and no `skipped_rules`;
    - `paths.scanned` equal to the files, and `time.rules` equal to the declared ids;
    - an exit status that agrees with the report.
  - **Output.** It prints each finding as `rule file:line` only, and one line per scan in the m.1 shape: `Ran N rules on M files: K findings.`. All three scans always run.
- `--project-root .`, `--no-git-ignore` and `--disable-version-check` are defense in depth. With explicit targets, inside git, semgrep was measured to exec no git and make no version call without them.

### 7. Channels: neutralized or proven inert

| Channel | Bare tool (measured) | Stage |
|---|---|---|
| `# nosec`, `# nosec B602` | honored | `--ignore-nosec` |
| `.bandit` | honored with directory targets | explicit file targets |
| bandit default excludes | substring match drops files | `-x ''` |
| `# nosemgrep` (five spellings) | honored | `--disable-nosem` |
| `.semgrepignore`, built-in ignore list | drop files, `tests/` included | explicit file targets, and the scanned-set check |
| oversize file | skipped silently | `--max-target-bytes 0` |
| timeout | exit 0, finding lost | `--strict`, and errors fail |
| rule-file error | exit 7 | exit code, and errors fail |
| syntax error | bandit exit 0; semgrep no error | bandit `errors` fail |
| no files | exit 0 | an empty scope or a set mismatch fails |
| unknown skip id, SyntaxWarning | stderr warning, exit 0 | stderr must be empty |
| `SEMGREP_BASELINE_COMMIT`, `SEMGREP_RULES`, `SEMGREP_*_FILE`, `SEMGREP_SEND_METRICS`, `SEMGREP_APP_TOKEN` | change results, writes or network use | children get nine fixed variables |
| `PYTHONPATH` fake packages | imported; versions forged | `env -i`, and `-I` |
| poisoned stevedore cache | drops tests | `HOME` and `XDG_CACHE_HOME` in the temp dir; the pinned test set |
| proxies, CA bundles | n/a | dropped; nothing connects |
| metrics, registry | network | `--metrics off`; repo rule files only |
| Python CLI (`--legacy`, `--pro`, no `--experimental`) | needs the absent dependencies | crashes, and the stage fails |
| make variables, `MAKEFLAGS`, `make -e`, `SHELL`, `.SHELLFLAGS` | override target-specific `:=` | `override` and pinned shells |

### 8. The advisory scan (m.1)

`make security` runs the same engine, rules, scope and checks as the gate. The code scope uses `bandit-advisory.toml`. It prints three lines in the m.1 shape. It exits 0 on findings and fails only when the scan cannot be trusted. On the current tree it reports 0 findings; the measured lines are in the session report.

### 9. CI

`.github/workflows/verify.yml` is unchanged:

- `make dev` installs the lock, including the `manylinux_2_34_x86_64` semgrep wheel, which fits the ubuntu-26.04 runner;
- the stage needs no network, no new system tool and no secret;
- it adds about 1.4 s, plus a 70 MB wheel download, against `timeout-minutes: 10`.

### 10. Self-test

`tools/prism/security-gate-test.sh` (mode 100755) runs on demand and is not chained into `make verify`. It needs strace and bwrap, and it never skips. It runs the real recipe against throwaway git fixtures. Every bare-tool companion that could reach the network runs sealed in `bwrap --unshare-net`. Its cases:

- **Shape:** the pins agree; semgrep is locked with no dependencies; the exact TOML and rule-file shapes; the recipe's `override`s, literal modes and env scrub.
- **Blocking by scope:**
  - `shell=True`, `os.system` and `sh -c` block in `src/`, `tests/` and `tools/prism/`;
  - B101 blocks in `src/` and `tools/prism/`;
  - B310 blocks in `src/` and `tests/`;
  - LOW, MEDIUM and HIGH tests all block;
  - default excludes are cleared.
- **The four rules:** blocked and passing shapes, and the `src/` scope. Every rule also blocks in a file that uses PEP 695, `type`, `match`, `except*` and PEP 701; the companion shows `metavariable-regex` failing there.
- **Advisory:** B404/B603/B607 are reported with exit 0; a B602 is reported with exit 0; a broken scan fails.
- **Inert channels, each with a companion:** `# nosec`, `.bandit`, the nosemgrep forms, `.semgrepignore`, the built-in ignore list, `SEMGREP_BASELINE_COMMIT`, `SEMGREP_RULES`, `PYTHONPATH` fakes, a poisoned stevedore cache, `SEMGREP_SETTINGS_FILE`, and make overrides. A recording wrapper proves the exact argv and the nine-variable environment, both through the stage and with the checker run directly, with no Makefile `env -i` in front of it.
- **Network:**
  - closed-port proxies;
  - strace: no AF_INET or AF_INET6 traffic from either target;
  - both targets pass with no network at all;
  - sealed companions: metrics and registry configs attempt the network;
  - measured-inert: osemgrep's version check, and git.
- **Fail-closed:**
  - missing or wrong-version tools;
  - the Python CLI paths;
  - a missing interpreter, checker or config;
  - malformed or widened configs;
  - a different bandit test set;
  - rule-file errors;
  - a syntax error;
  - no files;
  - an oversize file;
  - a timeout;
  - the `src/` scope outside git;
  - dropped targets;
  - a deleted-but-indexed file, and `GIT_INDEX_FILE`;
  - `.pyw`, `.ipynb` and shebang scripts;
  - outside a work tree;
  - stderr diagnostics.
- **No writes; real tree:**
  - nothing is written under HOME, in TMPDIR or in the fixture;
  - the real tree passes both targets, one of them under bwrap with a read-only worktree;
  - the worktree is unchanged.

### 11. Mapping against ForgeKit

| ForgeKit (8ba48d5) | GupPy |
|---|---|
| semgrep unpinned (1.163.0 on the dev host) | Stricter: `semgrep==1.181.0` in a hashed lock, plus a run-time version check |
| `--config=p/php` (registry, network) | Dropped: the Rules License, the network, metrics, unpinned content; bandit supplies the generic ruleset |
| `billing-entitlement-reads.yaml` | Dropped (no billing). Principle kept: `prism-dynamic-import` closes the channel import-linter cannot see |
| `base-path-literals.yaml` | Dropped: no HTTP or mount in a base repo with no UI |
| `"=~/…/"` string arms; never `pattern-regex` | Kept. Stricter: no `metavariable-regex` either (measured to fail open) |
| Allow-list by rule `paths` | Kept |
| `--error` | Kept |
| `src/ tests/` directory targets | Stricter: every worktree `.py` as explicit files; unscannable Python files fail |
| No `.semgrepignore`; `nosemgrep` honored | Stricter: ignore files cannot drop a file; `--disable-nosem` |
| No metrics flag, no env handling | Stricter: `--metrics off`, `--disable-version-check`, an emptied environment, a temp HOME |
| 9th of 11, after audit, before lint-symfony | Kept: 10th of 11, after `audit`, before `e2e` |
| `*-gate-test.php` self-tests | Kept and broader: `tools/prism/security-gate-test.sh` |
| `semgrep --validate` | Dropped: it runs registry lints. Rule errors fail the stage instead |
| Hook skips without `vendor/`; CI never runs it | Stricter: `make verify` always, and in CI |
| `ORCHESTRATOR.md:48` advisory vs a blocking `--error` | Resolved: `security-gate` blocks; `make security` is the m.1 report |
| No bandit | Added: bandit 1.9.4, all tests at all levels |

GupPy is deliberately stricter than ForgeKit: it pins and hashes the engine, uses no registry, scans every Python file, makes ignore files and inline exemptions inert, verifies that every file was scanned, scrubs the environment, never reaches the network, and adds bandit and a wider self-test.

## Consequences

- **Every commit scans every Python file in the worktree,** in about 1.4 s on the dev host. Like `cs`, `types` and `test`, it scans the worktree, not the index, so a partially staged file is scanned as it is on disk. A deleted-but-indexed file fails. A file over 5 s per rule fails as a timeout; split it.
- **A downstream that needs subprocess, a dynamic import, TLS changes or another exempted pattern** in its code changes `tools/prism/` in an approved, path-scoped edit, or writes a superseding ADR.
- **A future Python that emits a new SyntaxWarning** fails the stage through bandit's stderr. ruff (W605, F632, B012) catches the known ones first.
- **A semgrep bump:**
  - edit the pin, the `dependency-metadata` version and `SEMGREP_VERSION`;
  - re-check whether the new release still pins vulnerable dependencies and still runs under `--experimental`;
  - re-run `make audit` and the self-test.

  **A bandit bump** also updates `BANDIT_TESTS` in the checker.
- **The semgrep wheel still ships its Python CLI** (`pysemgrep`). It is unusable by design.
- **Known chain-wide limit.** make's own environment can still empty the chain: `MAKEFLAGS=i` or `MAKEFLAGS=n` makes `make verify` exit 0 without enforcing anything, and `SHELL=/bin/true` passes every stage that does not pin its shell. This stage pins its shell and variables. The hook and the other stages are ROADMAP Session 1.25.
- **Measured cost on the dev host:** `make security-gate` takes about 1.4 s, and the self-test about 2.6 min.
- **Reconsider if:**
  - semgrep stops pinning vulnerable dependencies (drop the `dependency-metadata` entry);
  - osemgrep becomes the default scan path (drop `--experimental`);
  - `--experimental` changes (switch to Opengrep);
  - bandit closes a gap that a rule covers (drop the rule).

## Alternatives considered

- **semgrep with its declared dependencies:** it fails the audit with 5 advisories (measured).
- **uv `override-dependencies`:** 100 packages, two downgrades, and a Python CLI that crashes.
- **Opengrep now:** it is not the tool ROADMAP names, and its bundled runtime is invisible to pip-audit. It is the recorded fallback.
- **Deferring semgrep:** ROADMAP 1.12 would stay half-done.
- **Registry rules, fetched or vendored:** the license, the network, metrics and unpinned content.
- **bandit YAML configs or its legacy profiles:** the stdlib checker cannot read YAML, and profiles print a deprecation warning.
- **Skip lists in the Makefile, or a severity threshold:** rejected by the human. Exemptions are path-scoped in config, never by threshold.
- **Directory targets:** they drop `tests/` (measured).
- **`--x-ignore-semgrepignore-files`:** an internal flag that prints a warning. Explicit files make it unnecessary.
- **`metavariable-regex`:** it fails open on PEP 695 and `match` files.
- **`--timeout 0`:** a hang instead of a failure (a 1.8 MB file took 147 s).
- **xargs or jq in the Makefile:** inexact exit codes, argv limits, another tool.
- **ForgeKit's scope (`src/` and `tests/` only):** it leaves the gate's own checkers unscanned.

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

- **ForgeKit-PRISM commit 8ba48d5:**
  - `composer.json` (`prism:security`, `prism:verify`);
  - `tools/prism/billing-entitlement-reads.yaml` and `billing-entitlement-reads-gate-test.php`;
  - `tools/prism/base-path-literals.yaml` and `base-path-gate-test.php`;
  - `docs/adr/0044-billing-entitlement-read-semgrep-invariant.md` and `docs/adr/0036-subdirectory-mount-parity-gates.md`;
  - `docs/SETUP.md`, `docs/SETUP-GAPS.md`, `ORCHESTRATOR.md`, `.githooks/pre-commit`.
- `docs/ROADMAP.md` lines 5 and 19 (Session 1.12), and Session 1.25.
- **bandit 1.9.4:**
  - the PyPI release, its wheel METADATA and `licenses/LICENSE`, and `bandit -h`;
  - in the wheel: `bandit/cli/main.py`, `bandit/core/config.py`, `bandit/core/manager.py`, `bandit/core/blacklisting.py`, `bandit/plugins/`;
  - stevedore 5.9.1's `stevedore/_cache.py`.
- **semgrep 1.181.0:**
  - the PyPI release files and requires-dist for 1.181.0 to 1.183.0;
  - `semgrep scan --help`;
  - `semgrep/console_scripts/entrypoint.py`, `semgrep/cli.py`, `semgrep/telemetry.py`;
  - the GitHub repository `semgrep/semgrep`.
- **The Semgrep Rules License v1.0:** <https://semgrep.dev/legal/rules-license>, and `semgrep/semgrep-rules` `LICENSE`.
- **Opengrep:** the GitHub releases of `opengrep/opengrep`.
- **PyYAML 6.0.3:** the `yaml/__init__.py` docstrings.
- **OSV advisories:** CVE-2026-116684, CVE-2026-116685, CVE-2026-116686, CVE-2026-59951 (mcp) and CVE-2026-114603 (opentelemetry-api), as reported by `make audit` (ADR-0010).
- GNU Make 4.4.1: `override`, target-specific variables, `MAKEFLAGS`.
- **Related ADRs:**
  - [ADR-0004](0004-ruff-code-style-gate-and-uv-dev-tools.md): Ruff code-style gate and uv dev-tool install model;
  - [ADR-0005](0005-import-linter-module-boundary-gate.md): Import-linter module-boundary gate;
  - [ADR-0006](0006-readme-sections-doc-structure-gate.md): Readme-sections doc-structure gate;
  - [ADR-0007](0007-mypy-type-check-gate.md): Mypy type-check gate;
  - [ADR-0008](0008-pytest-test-gate-and-coverage-floor-ratchet.md): Pytest test gate and coverage-floor ratchet;
  - [ADR-0009](0009-gitleaks-secret-scanning-gate.md): Gitleaks secret-scanning gate;
  - [ADR-0010](0010-pip-audit-dependency-audit-gate.md): Pip-audit dependency-audit gate.
- **This change's files:**
  - `tools/prism/bandit.toml`, `bandit-tools.toml` and `bandit-advisory.toml`;
  - `tools/prism/semgrep-security.yaml` and `semgrep-boundaries.yaml`;
  - `tools/prism/security-check.py` and `tools/prism/security-gate-test.sh`;
  - `Makefile` (`security-gate`, `security`, `dev`), `pyproject.toml`, `uv.lock`;
  - [`src/MODULES-README.md`](../../src/MODULES-README.md) and `AGENTS.md`.
