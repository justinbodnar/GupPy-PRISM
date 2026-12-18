---
id: "0003"
title: "Structure and Markdown gates"
status: accepted
date: 2026-11-02
deciders: [Justin Bodnar]
governs: [all]
---

# ADR-0003: Structure and Markdown gates

- **Status:** Accepted
- **Date:** 2026-11-02
- **Deciders:** Justin Bodnar

## Context

`src/MODULES-README.md` (ADR-0002) requires every module to have a `README.md` titled `# <module> Module` and a `tests/<module>/` directory, and requires the `AGENTS.md` "Module index" to match `src/`. Until now these rules were enforced only by review, Markdown style was not checked at all, and the sample package `guppy` broke two of the rules.

ForgeKit-PRISM enforces the same rules with `.github/scripts/check-structure.sh` and lints Markdown with markdownlint-cli2 (`.markdownlint.json`, `.markdownlintignore`). Both run in its pre-commit hook (steps 2 and 3) and in CI (`.github/workflows/checks.yml`). Locally, ForgeKit's hook warns and skips when the structure script or the linter is missing, falls back to an unpinned `npx` fetch, and pins no linter version. CI uses `DavidAnson/markdownlint-cli2-action`, whose exclusion globs are mirrored by hand from the hook.

`docs/ROADMAP.md` Session 1.20 (line 27) ports both gates and brings `guppy` into compliance; line 5 requires a comparison against the ForgeKit counterpart (commit 8ba48d5) so no guardrail is lost. Three facts shaped the port:

- markdownlint-cli2 does not read `.markdownlintignore` (its README, "Compatibility"). ForgeKit's file was inert; its real exclusions were the inline hook globs and the action's `globs:` input.
- `--config <file>` loads a configuration file from any path as the base configuration for the directory the tool runs from, including its `ignores`.
- GupPy's gate runner is one `make verify` chain, run by both the pre-commit hook and CI; there are no separate hook steps.

## Decision

Two new `make verify` stages, `structure` and `markdown`, run after `secrets` and before `readme-sections`, in ForgeKit's hook order (secrets, structure, Markdown lint, then everything else). The chain is now `secrets structure markdown readme-sections cs imports types test audit security-gate e2e`. The pre-commit hook and CI reach both through `make verify`.

**`structure`** runs `tools/prism/check-structure.sh`, a Bash port of ForgeKit's script. A module is a directory directly under `src/` that holds `__init__.py`; `*.egg-info/` and `__pycache__/` are skipped. The script reports every error in one run and exits 1 if there is any. ForgeKit's rule numbers are kept:

- **Rule 1:** every module has `src/<module>/README.md`.
- **Rule 1a:** every other directory under `src/` is an error; it must be a module package. This is a GupPy addition that keeps the every-directory reach of ForgeKit's rule 1.
- **Rule 2:** the bullets (`` - `<module>` — … ``) inside the `AGENTS.md` "## Module index" section match the modules; a missing section is an error.
- **Rule 4:** `tests/<module>/` exists for every module and is not empty. Git cannot commit an empty directory, so an empty one would pass locally and fail in CI.
- **Rule 5:** line 1 of each module README is exactly `# <module> Module`.
- **Rule 6:** `README.md`, `AGENTS.md`, `.gitignore`, and `src/MODULES-README.md` exist.

Not ported: rule 3 (references to ForgeKit's removed `src/Config` and `src/Database` modules; GupPy's one removed path, `src/guppy.py`, is cited legitimately as history in ADR-0001), rule 7 (the CLAUDE.md code-graph index name, owned by Session 1.01), and `public/README.md` from rule 6 (a Symfony web root). `LICENSE` is not required yet: Session 1.19 adds the file and adds it to rule 6 in the same change. `tools/prism/structure-gate-test.sh` is the CLI self-test, with fixtures only in throwaway temp dirs; it runs on demand and is not chained into `make verify`.

**`markdown`** runs markdownlint-cli2 **0.23.3** (markdownlint 0.41.1; MIT; Node.js 22 or later) over every Markdown file in the worktree (`"**/*.md"`), not only staged files, as ForgeKit does:

- The binary is looked up on `PATH`, then at `$(HOME)/.npm-global/bin/markdownlint-cli2`. The stage fails if neither exists, or if the binary reports any version other than 0.23.3 (a hard pin, like ForgeKit's gitleaks pin). A missing or malformed configuration file also fails it (the tool exits 2).
- The configuration is `tools/prism/.markdownlint-cli2.jsonc`, passed with `--config`. Its `config` is ForgeKit's `.markdownlint.json` verbatim: every default rule on except MD013 (line length), MD033 (inline HTML), and MD060 (table column style), and MD025 with `front_matter_title: ""` so an ADR's front-matter `title:` does not count as a second H1. Its `ignores` port ForgeKit's exclusions to Python paths: every directory `.gitignore` excludes (virtualenvs, build output, tool caches, the code-graph index, editor directories, `.claude/`), plus `node_modules/`. There is no `.markdownlintignore`.
- CI installs the same pin before `make verify`, with `npm install --global --prefix "$HOME/.npm-global" --ignore-scripts markdownlint-cli2@0.23.3` on the Node.js the ubuntu-26.04 image already provides, and runs the same stage. No markdownlint GitHub Action is used. CI also gains the `pull_request` trigger.

GupPy is deliberately stricter than ForgeKit: a missing script, binary, or configuration fails the commit instead of printing a warning and skipping; the linter version is pinned; there is no `npx` fallback; and rule 1a and the non-empty `tests/<module>/` check are additions.

## Consequences

- The structure rules in `src/MODULES-README.md` and Markdown style are enforced on every commit and in CI; `guppy` complies (`tests/guppy/.gitkeep`, README H1 `# guppy Module`).
- Every dev host and CI needs Node.js 22 or later and markdownlint-cli2 0.23.3. A clone without them cannot commit, deliberately. `docs/SETUP.md` (Session 1.18) must document the install.
- Changing the pin means editing `MARKDOWNLINT_VERSION` in the `Makefile` and the install step in `.github/workflows/verify.yml`. Both are approval-gated files, and a mismatch between them fails CI, so they cannot drift silently.
- Only markdownlint-cli2 itself is pinned. The package exact-pins its direct dependencies, but deeper npm dependencies float, and npm packages are outside the `audit` gate (pip-audit, Session 1.11).
- `ignores` must be kept in step with the directory entries in `.gitignore` by hand. A Markdown file in an ignored directory is never linted.
- Inline `<!-- markdownlint-disable -->` comments are still honored, as in ForgeKit.
- The `make verify` chain stops at the first failing stage, so a structure failure hides Markdown findings until it is fixed; the structure check itself lists all of its errors at once.
- Session 1.19 adds `LICENSE` to rule 6; Session 1.01 decides whether ForgeKit's rule 7 has a GupPy counterpart.
- Reconsider if a Python-native linter reaches parity with markdownlint's rules, or if Node.js stops being acceptable on the dev host.

## Alternatives considered

- **PyMarkdown (`pymarkdownlnt`, MIT):** a Python linter that pip-audit would cover, but roughly 44 of its 46 built-in rules are rewritten versions of markdownlint's, so ForgeKit's configuration and results would not carry over 1:1, and editor results (vscode-markdownlint) would differ from the gate's.
- **markdownlint-cli (v1):** reads `.markdownlintignore`, but it is the older CLI and not the one ForgeKit ran.
- **`DavidAnson/markdownlint-cli2-action` in CI:** a second code path with its own bundled linter version and hand-mirrored globs, the drift ForgeKit had.
- **An `npx` fallback:** fetches an unpinned latest version from the network at commit time.
- **Warn and skip when the tool is missing (ForgeKit):** lets a host without Node.js commit unlinted Markdown, relying on a CI run that may not happen before review.
- **A separate `.markdownlintignore`:** inert under markdownlint-cli2.
- **Keep the script in `.github/scripts/`:** GupPy keeps gate tooling in `tools/prism/`.
- **Require `LICENSE` now:** the gate would be red until Session 1.19.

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

- ForgeKit-PRISM commit 8ba48d5: `.github/scripts/check-structure.sh`, `.githooks/pre-commit` (steps 2 and 3), `.githooks/README.md`, `.github/workflows/checks.yml`, `.markdownlint.json`, `.markdownlintignore`, `.gitignore`.
- `docs/ROADMAP.md` lines 5 and 27 (Session 1.20); Sessions 1.01, 1.11, 1.18, and 1.19.
- markdownlint-cli2 0.23.3 README: "Compatibility" (`.markdownlintignore` is not supported), `--config`, and the `ignores` option.
- actions/runner-images, Ubuntu 26.04 image readme (Node.js 24.22.1, npm 11.19.1).
- [ADR-0002](0002-module-conventions.md): Module conventions.
- [`src/MODULES-README.md`](../../src/MODULES-README.md).
- `tools/prism/check-structure.sh`, `tools/prism/structure-gate-test.sh`, `tools/prism/.markdownlint-cli2.jsonc`.
