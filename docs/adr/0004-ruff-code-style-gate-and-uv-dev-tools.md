---
id: "0004"
title: "Ruff code-style gate and uv dev-tool install model"
status: accepted
date: 2026-11-02
deciders: [Justin Bodnar]
governs: [all]
---

# ADR-0004: Ruff code-style gate and uv dev-tool install model

- **Status:** Accepted
- **Date:** 2026-11-02
- **Deciders:** Justin Bodnar

## Context

`docs/ROADMAP.md` Session 1.06 (line 13) wires the `cs` stage of `make verify` with ruff (format + lint). Line 5 requires a comparison against the ForgeKit counterpart (commit 8ba48d5) so no guardrail is lost, and a CLI self-test proving the gate blocks bad input. ForgeKit's counterpart is `tools/prism/php-cs-fixer.php` (`@PSR12` + `@Symfony`, `setRiskyAllowed(false)`, three overrides), `tools/prism/cs-gate-test.php`, the `prism:cs` and `prism:cs:fix` Composer scripts, and the code-style half of its ADR-0053 (worktree-wide check, one-time tree-wide reformat). ForgeKit pins the fixer through `composer.lock` (v3.95.24 plus a git commit reference; the lock's `dist.shasum` is empty).

ruff is GupPy's first Python dev tool, so the way it is installed becomes the pattern for import-linter, mypy, pytest, pip-audit, bandit and semgrep (Sessions 1.07–1.12). Measured on 2026-11-02:

- Dev host: Ubuntu 26.04.1 LTS; `/usr/bin/python3` 3.14.4 with `python3-venv` and `ensurepip`, but no system pip; pipx 1.8.0 (apt); no uv, no ruff.
- CI image (actions/runner-images Ubuntu 26.04 readme, image 20261026.180.1): Python 3.14.4, pip 25.1.1, pipx 1.17.10; no uv, no ruff.
- PyPI: ruff 0.17.1 (2026-10-15, MIT) and uv 0.13.1 (2026-10-14, MIT OR Apache-2.0) are the newest releases at least two weeks old; neither is yanked.

Three ruff behaviors shaped the configuration:

- With `--config <file>`, ruff reads no other configuration and resolves relative paths against the working directory. It does not infer the target version from `requires-python`, and since 0.17.0 its fallback is Python 3.11.
- Since 0.16.0, `ruff format` also formats Python code blocks in Markdown files by default.
- `# noqa` comments (line-level and file-level) suppress findings unless `--ignore-noqa` is passed. PHP-CS-Fixer's equivalent, `@php-cs-fixer-ignore`, accepts only names of enabled rules; ForgeKit uses none.

## Decision

### 1. Install model: uv with a committed `uv.lock`

- Dev tools are exact pins in `pyproject.toml` `[project.optional-dependencies] dev` (here `ruff==0.17.1`). `uv lock` writes `uv.lock`, which is committed and never edited by hand: every package, direct and transitive, with a sha256 for every sdist and wheel.
- `make dev` is the per-clone bootstrap (ForgeKit's `composer install`). It uses the uv found on `PATH` or at `~/.local/bin/uv` and fails if uv is missing or reports any version but `UV_VERSION` (0.13.1). It then runs `uv sync --locked --extra dev --no-install-project --no-python-downloads --python python3`, which fails if `uv.lock` is stale against `pyproject.toml`, removes anything not locked, verifies hashes, installs no project code and downloads no interpreter. Hosts install uv once with `pipx install uv==0.13.1` (no sudo).
- Gate stages run their tools from `.venv/bin/` directly. uv and the network are never on the commit path.
- CI (`.github/workflows/verify.yml`) runs the same `pipx install uv==0.13.1`, `make dev`, `make verify`. No GitHub Action is added.
- Sessions 1.07–1.12 follow the pattern: add `tool==X` to the `dev` extra, re-run `uv lock`, and have the stage run `.venv/bin/<tool>` behind a fail-closed `<TOOL>_VERSION` check.

### 2. The `cs` stage and `cs-fix`

- `make cs` (chain position 5 of 11, unchanged) runs `.venv/bin/ruff` only. It fails if the binary is missing or reports any version but `RUFF_VERSION` (0.17.1), a hard pin like ADR-0003's. It then runs `ruff format --check --diff` and `ruff check --no-fix --ignore-noqa`, both with `--config tools/prism/ruff.toml` over `.` (the whole worktree), and fails if either finds anything. Both legs always run, so one pass reports every finding. The stage never writes.
- `make cs-fix` (ForgeKit's `prism:cs:fix`) applies safe lint fixes (`check --fix-only --no-unsafe-fixes --ignore-noqa`), formats, then re-runs both checks. It exits non-zero while a finding with no safe fix remains.
- `# noqa` comments are inert. The only exemption mechanisms are `per-file-ignores` and `extend-exclude` in `tools/prism/ruff.toml`, an approval-gated file (`AGENTS.md` "When to stop and ask the developer" #4).

### 3. Rules and format settings (`tools/prism/ruff.toml`)

- `target-version = "py312"`, matching `requires-python = ">=3.12"`; `preview = false`; `unsafe-fixes = false` (ForgeKit's `setRiskyAllowed(false)`); `cache-dir = ".ruff_cache"` (gitignored).
- Scope: every file ruff selects under the worktree, minus `.gitignore` matches, ruff's built-in excludes, and `*.md` (`extend-exclude`). Markdown belongs to markdownlint (ADR-0003), and `cs-fix` must not rewrite docs such as the human-edit-only `docs/ROADMAP.md`.
- Format: ruff's Black-compatible style with `line-length = 88`, 4-space indent, double quotes, and `line-ending = "lf"` (PSR-12's LF rule; ruff's default is `auto`).
- Lint: `select = ["E", "W", "F", "I", "UP", "B", "SIM"]`, the selection ruff's own documentation gives as its example plus `W`. `E501` is ignored (PSR-12 has no hard line limit; the formatter owns the soft one) and so is `W191` (redundant with the formatter, per ruff's "Conflicting lint rules").

Mapping against ForgeKit:

| ForgeKit | GupPy |
|---|---|
| `@PSR12` | `ruff format` + pycodestyle `E`/`W`; LF endings, 4-space indent, no trailing whitespace and a newline at EOF are kept |
| `@Symfony` | Pyflakes `F` (`no_unused_imports`), isort `I` (`ordered_imports`), pyupgrade `UP` (modernization), flake8-simplify `SIM` (simplification) |
| `yoda_style` (enforces Yoda) | Inverted: `SIM300` forbids Yoda conditions, the Python norm |
| `single_quote`, `concat_space`, `global_namespace_import`, the phpdoc_* family | Dropped: PHP-specific |
| `setRiskyAllowed(false)` | `unsafe-fixes = false`, `--no-unsafe-fixes`, no `lint.extend-safe-fixes` |
| `phpdoc_to_comment` and `phpdoc_no_alias_tag` overrides | Dropped: PHPStan and PHPDoc interop with no Python counterpart |
| `php_unit_method_casing => false` | Kept as a principle: no rule renames tests (ruff has no renaming fixes; pep8-naming `N` is not selected) |
| Finder over `src tests config public tools`, minus `config/reference.php` | The whole worktree; ruff honors `.gitignore` |

### 4. The one-time reformat

ruff 0.17.1 with this configuration changes 0 of the 2 Python files in the tree (`src/guppy/__init__.py`, `src/guppy/__main__.py`), so there is no reformat.

### 5. Self-test

`tools/prism/cs-gate-test.sh` (on demand, not chained into `make verify`) runs the real Makefile recipes against throwaway fixture trees. Its cases are block-format, block-lint, clean-pass, fix-converges (including a byte-identical second run), unsafe-fixes-off (behavior and resolved settings), inert `# noqa`, fail-closed on a missing or wrong-version ruff, target-version equal to `requires-python`, no formatter-conflict warning, scope (every tracked or unignored Python file is checked and Markdown is not), real-tree pass, real worktree unchanged, and cleanup. It sets `RUFF_NO_CACHE=true` and never writes to the worktree.

GupPy is deliberately stricter than ForgeKit:

- The exact pin is enforced at run time and by a sha256-hashed lock; ForgeKit pins a range in `composer.json`, and its lock carries no content hash.
- A stale lock fails rather than warns, and uv itself is version-pinned (composer is not).
- A missing or wrong-version tool fails the commit; ForgeKit's hook skips `prism:verify` when `vendor/` is missing.
- CI runs the cs gate; ForgeKit's CI does not.
- flake8-bugbear `B` adds bug-pattern rules that ForgeKit leaves to PHPStan.
- Inline suppressions are disabled.
- The self-test adds the fail-closed, noqa, target-version, compatibility and scope cases.

## Consequences

- Every commit and CI run checks the style of every Python file in the worktree. Like ForgeKit's `prism:cs`, it checks the worktree, not the index, so unrelated unstaged work must also be clean. `make cs-fix` is the remedy, never `--no-verify`.
- Every dev host needs uv 0.13.1 (`pipx install uv==0.13.1`) and every clone needs `make dev`. A clone without `.venv/bin/ruff` cannot commit, deliberately. `docs/SETUP.md` (Session 1.18) must document both.
- `make dev` reaches PyPI and writes uv's download cache (`~/.cache/uv` by default) outside the worktree; `make verify` does neither. `AGENTS.md` pre-approves `make dev` with that note.
- Changing the ruff pin means editing `pyproject.toml`, re-running `uv lock`, and editing `RUFF_VERSION` in the `Makefile`, all approval-gated files; a mismatch fails the stage on the host and in CI. Changing the uv pin means `UV_VERSION` in the `Makefile` and the install step in `verify.yml`; a mismatch fails `make dev` in CI. Run `make cs-fix` in the same commit as a ruff bump.
- uv itself is pinned by version, not by hash (pipx checks no hashes); everything uv installs is hash-verified. `uv.lock` is uv-specific, so other tools need `uv export`; Session 1.11 decides how pip-audit reads the locked set.
- Unsafe-fixable findings fail the gate until fixed by hand; ruff prints the suggested fix.
- A file outside ruff's scope is never checked: `*.md`, anything matching `.gitignore` (including a tracked file that matches a pattern, since ruff matches patterns, not the index), and ruff's built-in excludes. Self-test case 12 catches a tracked Python file falling out of scope.
- `# fmt: off` and `# fmt: skip` are still honored by the formatter; ruff has no switch to disable them.
- Measured cost on the dev host: `make cs` takes about 0.02 s, cold (`RUFF_NO_CACHE=true`) or warm, over two Python files.
- The project itself is not installed into `.venv` (`--no-install-project`); Sessions 1.08 and 1.09 decide whether mypy and pytest need it.
- Reconsider if uv stops being free OSS, if pip's standard lockfile (PEP 751 `pylock.toml`) covers locked, hashed installs and auditing without uv, or if checking Python blocks in Markdown is wanted (remove the `*.md` exclusion and accept that `cs-fix` edits docs).

## Alternatives considered

- **`.venv` + pip + exact pins only:** no hashes (`[project.optional-dependencies]` cannot carry them) and floating transitive dependencies once mypy, pytest or semgrep land.
- **pip-tools (`requirements-dev.txt` with `--generate-hashes`):** a second tool and a second source of truth beside `pyproject.toml`.
- **`pipx install ruff==0.17.1` globally (the markdownlint pattern):** no lock or hashes, and mypy and pytest must run inside the project's environment, so it does not carry into Sessions 1.08 and 1.09.
- **`uv run` on the commit path:** can re-lock, sync and reach the network at commit time.
- **`astral-sh/setup-uv` in CI:** a second code path and a third-party Action, the drift ADR-0003 avoided.
- **ruff `required-version` in `ruff.toml`:** a fourth copy of the pin; the Makefile check already covers every invocation the repo defines.
- **Warn and skip when ruff is missing (ForgeKit):** lets a host without the tools commit unchecked code.
- **Honor `# noqa` with `PGH004` + `RUF100`:** parity with `@php-cs-fixer-ignore`, but it lets an agent grant itself an exemption without touching an approval-gated file.
- **Ruff's default rule set only (`E4`, `E7`, `E9`, `F`):** drops the import ordering and modernization ForgeKit enforced.
- **`line-length = 120` (PSR-12's soft limit):** a PHP number; 88 is the ruff and Black default.
- **Let ruff format Python blocks in Markdown (ruff's default):** two gates would own `.md` files, and `cs-fix` could rewrite `docs/ROADMAP.md`.
- **A separate reformat commit before the gate (ForgeKit):** moot; the reformat changes no files.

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
The `readme-sections` gate (run by `make verify` once Session 1.13 wires it)
fails the commit if any of the four headers above appear in a module README.

## References

- ForgeKit-PRISM commit 8ba48d5: `tools/prism/php-cs-fixer.php`, `tools/prism/cs-gate-test.php`, `composer.json` (`prism:cs`, `prism:cs:fix`), `composer.lock`, `docs/adr/0053-secret-scanning-and-code-style-gates.md`, `docs/SETUP.md` ("Code-style gate"), `.githooks/pre-commit`, `.github/workflows/checks.yml`.
- `docs/ROADMAP.md` lines 5 and 13 (Session 1.06); Sessions 1.07–1.12 and 1.18.
- ruff 0.17.1: `docs/configuration.md` (`--config` path resolution), `docs/formatter.md` ("Conflicting lint rules", "Markdown code formatting"), `docs/linter.md` (rule-selection example), `ruff.schema.json`, `crates/ruff/src/args.rs`; changelogs for 0.16.0 (Markdown formatting by default) and 0.17.0 (default target version 3.11).
- uv 0.13.1: `crates/uv-cli` (`uv sync` options), `docs/concepts/projects/layout.md` (`uv.lock`).
- actions/runner-images, Ubuntu 26.04 image readme (image 20261026.180.1).
- PyPI release pages for ruff 0.17.1 and uv 0.13.1.
- [ADR-0003](0003-structure-and-markdown-gates.md): Structure and Markdown gates.
- `tools/prism/ruff.toml`, `tools/prism/cs-gate-test.sh`, `Makefile` (`cs`, `cs-fix`, `dev`), `.github/workflows/verify.yml`, `uv.lock`.
