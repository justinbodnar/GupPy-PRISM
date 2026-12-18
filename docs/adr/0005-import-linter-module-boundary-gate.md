---
id: "0005"
title: "Import-linter module-boundary gate"
status: accepted
date: 2026-11-02
deciders: [Justin Bodnar]
governs: [all]
---

# ADR-0005: Import-linter module-boundary gate

- **Status:** Accepted
- **Date:** 2026-11-02
- **Deciders:** Justin Bodnar

## Context

`docs/ROADMAP.md` Session 1.07 (line 14) wires the `imports` stage of `make verify` with import-linter and `tools/prism/importlinter.ini`. It includes the `guppy` contract that ADR-0001 deferred, and line 5 requires a comparison against the ForgeKit counterpart (commit 8ba48d5) and a CLI self-test. `src/MODULES-README.md` (ADR-0002) already names the file as the authoritative declaration of module boundaries and lists the rules it must encode: modules are isolated by default, declared dependencies are exhaustive, only a module's public surface may be used, events count as dependencies, and circular dependencies are forbidden. ORCHESTRATOR Step 3 says "the pre-commit gate's import-linter stage fails on undeclared modules".

ForgeKit's counterpart is `tools/prism/deptrac.yaml`:

- 18 layers, each with a `directory` collector `src/<Module>/.*` (plus a `classLike '^App\\Kernel$'` collector that matches nothing);
- a per-source `ruleset` ("layer X may depend on these layers; anything not listed is forbidden");
- `exclude_files` for Doctrine migrations, and `ignore_uncovered_internal_classes: false`;
- no `skip_violations` and no baseline.

`composer prism:deptrac` runs `deptrac analyse --config-file=tools/prism/deptrac.yaml --no-progress`; deptrac is pinned as `^4.6`. Four things ForgeKit's documents promise are not enforced:

- **No cycle check.** The ruleset declares four two-way pairs (Audit↔Jobs, Auth↔Gatekeeper, Auth↔Mfa, Auth↔Registration), and ADR-0032 notes that "Deptrac tolerates the bidirectional shape", although ForgeKit's `src/MODULES-README.md` forbids circular dependencies.
- **New modules pass.** Without `--fail-on-uncovered`, a new `src/<Module>/` with no layer is reported as uncovered and passes, so its ORCHESTRATOR claim that the stage "fails on undeclared layers" is unbacked.
- **Skipped locally.** The pre-commit hook skips the gate when `vendor/` is missing.
- **No CI run and no self-test.** CI does not run deptrac, and there is no deptrac self-test.

Measured on 2026-11-02:

- **import-linter 2.15** (2026-09-04, BSD-2-Clause, not yanked) is the newest release at least two weeks old; the sdist sha256 `1da912be…81590` matches PyPI and `uv.lock`. It depends on click, grimp (`>=3.17`), rich and typing-extensions. grimp 3.18 (2026-10-26) was a week old; grimp 3.17 (2026-09-04, BSD-2-Clause) shipped with import-linter 2.15.
- **Only listed packages are analysed.** import-linter builds its graph only from `root_packages` (`application/use_cases.py`). Non-root packages "are not statically analyzed" (`docs/get_started/configure.md`).
- **No contract type can require top-level coverage.** The `layers` option `exhaustive` is rejected without `containers` (`contracts/layers.py`), and `acyclic_siblings` checks only children of `ancestors`. GupPy modules are top-level packages in the src layout, with no parent package.
- **`protected`** checks direct imports only, and a protected package's own descendants may import it.
- **`forbidden`** resolves wildcard source and forbidden modules against the graph and skips overlapping pairs (since 2.12). `allow_indirect_imports = True` restricts it to direct imports.
- **`layers`** works across root packages and follows indirect chains.
- **Wildcards** (grimp 3.17, `rust/src/module_expressions.rs`): `*` matches one module name, so a bare `*` matches every top-level package and `*.*` every direct child. `*.**` is rejected as invalid.
- **Config parsing.** The INI file is read with stdlib `configparser`; multi-line values are split by line (`adapters/user_options.py`).
- **CLI.** `lint-imports` writes `.import_linter_cache/` in the working directory unless given `--no-cache` (that path is not in `.gitignore`). It puts the working directory first on `sys.path` but not `src/`.
- **Empirical check.** A spike on scratch trees confirmed each behavior above; in particular, an undeclared `src/delta/` that imports another module's internals passes `lint-imports` with every contract kept.

## Decision

### 1. Tool, pin and install

- import-linter is installed by the ADR-0004 pattern. `pyproject.toml`'s `dev` extra pins `import-linter==2.15`. `uv lock` locks it and its seven dependencies with sha256 hashes: click 8.5.0, grimp 3.17, markdown-it-py 4.2.0, mdurl 0.1.2, pygments 2.21.0, rich 15.0.0, typing-extensions 4.16.0. `make dev` installs them, and the stage runs `.venv/bin/lint-imports`.
- Transitive packages are held to the same two-week rule as the pin. grimp is locked at 3.17 with `uv lock --upgrade-package 'grimp==3.17'`; that choice lives only in `uv.lock`, which keeps it until someone upgrades it, and `pyproject.toml` gains no grimp entry. Every locked package is OSS (licenses checked on PyPI).
- `make imports` (chain position 6 of 11, unchanged) fails if `.venv/bin/lint-imports` is missing or `--version` reports anything but `IMPORTLINTER_VERSION` (2.15), or if the config is missing or unparsable.

### 2. How the gate finds `src/`

The stage runs `PYTHONPATH="$(CURDIR)/src" .venv/bin/lint-imports --config tools/prism/importlinter.ini --no-cache --no-logo`. The project stays uninstalled (`--no-install-project`, ADR-0004), so `make dev` is unchanged and writes no `src/*.egg-info`. Because the stage sets `PYTHONPATH` rather than appending to it, it analyses exactly the worktree's `src/`, whatever is installed and whatever the caller's `PYTHONPATH` holds. grimp only locates packages; it never imports them. `--no-cache` means the stage never writes.

### 3. The contracts (`tools/prism/importlinter.ini`)

- **`[importlinter]`**: `root_packages` lists every module under `src/`, one per line. `exclude_type_checking_imports = False`, so an import under `if TYPE_CHECKING:` is a dependency, as type references are for deptrac. External packages are not added to the graph.
- **`public-surface`** (`forbidden`): `source_modules = *`, `forbidden_modules = *.*`, `allow_indirect_imports = True`.
  - Another module may import `<module>` but never `<module>.<submodule>`, at any depth, because `as_packages` (default `True`) covers each child's descendants.
  - A module and its own submodules overlap and are skipped, and only direct imports count, so a package root may re-export its own submodules.
  - The wildcards cover every root package without per-module entries.
- **`no-cycles`** (`layers`): every module on its own line, dependents above their dependencies. It is the only built-in contract that can order top-level packages. A cycle needs an upward import, so it always breaks the contract. Multi-item lines are not allowed: `:` siblings may import each other, which is a cycle.
- **`<module>`** (`protected`): `protected_modules = <module>`, and `allowed_importers` lists the only modules that may import it.
  - This is deny-by-default for importers, so a new module can import nothing that is not declared.
  - A module nothing may import lists itself, because the field is required.
  - To declare X → Y, add X to Y's `allowed_importers` with a comment line giving the reason or ADR, and keep X above Y in `no-cycles`.
  - `guppy` lists only itself (ADR-0001: it imports no other first-party module, and nothing imports it).
- **No exemptions**: there is no `ignore_imports` and no baseline anywhere; AGENTS.md rule 6 forbids loosening a contract.

### 4. Undeclared modules

import-linter cannot fail on a top-level module that the config does not mention (see Context), so the stage checks first. For every module under `src/` (a directory holding `__init__.py`, the structure gate's definition), the config must contain:

1. the module in `root_packages`;
2. the module as a layer of `no-cycles`;
3. a `[importlinter:contract:<module>]` section with `type = protected` and `protected_modules = <module>`.

The stage reads the config with the same `configparser` reading import-linter uses, run by the pinned `.venv/bin/python`, so the check and the linter cannot read the file differently. It reports every missing declaration in one run. The opposite direction is native: a root package or layer with no module fails `lint-imports`. This makes ORCHESTRATOR Step 3 true as written.

The check lives in the `imports` stage rather than `tools/prism/check-structure.sh` for three reasons:

- it shares import-linter's parser without adding Python to the Bash-only structure gate;
- the import-linter stage is the one that fails, as ORCHESTRATOR says;
- one self-test covers the whole boundary gate.

### 5. Self-test

`tools/prism/imports-gate-test.sh` (on demand, not chained into `make verify`) runs the real recipe against throwaway three-module fixtures. Their configs are derived from the real file: the `public-surface` section is copied verbatim, and the `[importlinter]` and `no-cycles` sections keep everything except their module lists. Its cases:

- the real config's shape;
- clean pass;
- undeclared dependency;
- cycle;
- three reach-in forms;
- undeclared module, with a non-vacuous companion showing `lint-imports` alone passes it;
- partial and wrong declarations, and a root package with no module;
- a `TYPE_CHECKING` import;
- fail-closed on a missing or wrong-version binary, and a missing config;
- an ambient `PYTHONPATH` decoy;
- never writing;
- real-tree pass;
- the real worktree unchanged, and cleanup.

Mapping against ForgeKit:

| ForgeKit | GupPy |
|---|---|
| `paths: [../../src]` | Kept: `root_packages` are the modules under `src/`; `tests/` is not analysed |
| `directory` collector per module | One `root_packages` line and one `protected` contract per module |
| Per-source `ruleset`, unlisted is forbidden | Per-target `allowed_importers`; the same edges, still deny-by-default |
| Comment per ruleset edge | Kept: one comment per `allowed_importers` edge |
| `exclude_files` (Doctrine migrations), `classLike` Kernel collector, Admin's any-module exception, `--formatter` | Dropped: Symfony/Doctrine or ForgeKit-module specific |
| `ignore_uncovered_internal_classes: false` | External packages stay out of the graph (dependency approval is AGENTS.md #3); uncovered first-party code fails the stage |
| No `skip_violations`, no baseline | Kept: no `ignore_imports`, no baseline |
| Type-reference dependencies | Kept: `exclude_type_checking_imports = False` |
| Twig usage invisible to deptrac | Dynamic imports invisible to import-linter; a review rule |
| `--no-progress`; cache file gitignored | `--no-logo`; `--no-cache`, so nothing is written |

GupPy is deliberately stricter than ForgeKit:

- circular dependencies fail (ForgeKit tolerates four two-way pairs);
- a module the config does not declare fails (ForgeKit runs without `--fail-on-uncovered`);
- a module's submodules are closed to other modules even along a declared dependency (deptrac's layers are whole directories);
- the version is an exact, hash-locked pin checked at run time (`^4.6` in ForgeKit);
- a missing or mismatched binary fails the commit (ForgeKit's hook skips);
- CI runs the gate, and the gate has a self-test (neither exists in ForgeKit);
- the stage never writes a cache.

## Consequences

- Every commit and CI run checks every module's imports. A new module, or a new edge, needs its declaration in the same commit: three entries for a module, and an `allowed_importers` line, plus the right `no-cycles` order, for an edge. `tools/prism/importlinter.ini` is approval-gated (AGENTS.md "When to stop and ask the developer" #4).
- import-linter sees only static imports, at module level. These stay review rules:
  - a `_`-prefixed name, or a name missing from `__all__`, imported from a package root (`from pkg import name` resolves to `pkg`);
  - dynamic imports (`importlib.import_module`, `__import__`);
  - string-keyed event subscriptions;
  - data access through non-import channels.
- `no-cycles` forces an order on unrelated modules; the order between them is arbitrary. `allowed_importers` can declare a two-way pair that `no-cycles` then refuses to let code use; review keeps the two in step.
- A module named after one of lint-imports' own dependencies (`click`, `grimp`, `rich`, `pygments`, `markdown_it`, `mdurl`, `typing_extensions`, `importlinter`) would shadow it on `PYTHONPATH` and crash the stage. A regular package directly under the repo root with a module's name would shadow `src/<module>/`, because lint-imports puts its working directory first on `sys.path`. Both fail closed.
- Changing the pin means editing `pyproject.toml`, re-running `uv lock` and editing `IMPORTLINTER_VERSION`, all approval-gated; a mismatch fails the stage on the host and in CI. Re-run the self-test after a bump; its output strings are pinned to 2.15's messages.
- `make dev` now also installs import-linter; `docs/SETUP.md` (Session 1.18) must say so. The stage itself needs neither uv nor the network.
- Measured cost on the dev host: `make imports` takes about 0.27 s over the one-module tree.
- Reconsider if import-linter gains exhaustiveness or cycle checks for root packages (the stage's pre-check could then go); if name-level interface enforcement becomes worth another tool (tach); or if a downstream adopts namespace packages.

## Alternatives considered

- **tach (0.35.3, MIT):** enforces name-level interfaces as well as dependencies and cycles. Rejected: it is pre-1.0 ("Beta"), has eight runtime dependencies (including gitpython, networkx and pydot), uses its own `tach.toml`, and ROADMAP and ADR-0002 already chose import-linter and `importlinter.ini`.
- **PyTestArch (5.1.0, Apache-2.0):** rules are pytest test code, so the gate would depend on the unwired `test` stage (Session 1.09). Its newest release was nine days old.
- **Per-module `protected` contracts for the public surface:** a second section per module, where the wildcard `forbidden` contract covers new modules automatically.
- **Per-source `forbidden` lists (deptrac's direction):** every module's list must change whenever a module is added, or the new module is open to it.
- **`ignore_imports` as the allow-list of edges:** an exemption mechanism used as a declaration, and AGENTS.md rule 6 forbids exemptions.
- **`acyclic_siblings` for cycles:** it needs a common ancestor package, which top-level modules lack.
- **Install the project into `.venv` (drop `--no-install-project`):** the stage would depend on install state, and `make dev` would build the project and write `src/*.egg-info`.
- **The undeclared-module check in `tools/prism/check-structure.sh`:** it would need a second INI parser (or Python in a Bash gate), and the failing stage would no longer be the one ORCHESTRATOR names.
- **Accept grimp 3.18:** it was a week old, short of the two-week rule.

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

- ForgeKit-PRISM commit 8ba48d5: `tools/prism/deptrac.yaml`, `composer.json` (`prism:deptrac`, `prism:verify`), `composer.lock`, `src/MODULES-README.md` "Module Boundaries", `docs/adr/0032-scheduled-audit-prune-via-messenger.md`, `.githooks/pre-commit`, `.github/workflows/checks.yml`, `ORCHESTRATOR.md`.
- `docs/ROADMAP.md` lines 5 and 14 (Session 1.07); Sessions 1.09, 1.13, 1.16 and 1.18.
- import-linter 2.15 sdist: `src/importlinter/cli.py`, `application/use_cases.py`, `adapters/user_options.py`, `contracts/protected.py`, `contracts/forbidden.py`, `contracts/layers.py`, `docs/get_started/configure.md`, `docs/get_started/run.md`, `docs/caching.md`, `docs/contract_types/*.md`, `docs/release_notes.md`.
- grimp 3.17 sdist: `rust/src/module_expressions.rs`.
- PyPI release pages for import-linter, grimp, click, rich, markdown-it-py, mdurl, Pygments, typing-extensions, tach and PyTestArch.
- [ADR-0001](0001-guppy-sample-package.md): guppy sample package.
- [ADR-0002](0002-module-conventions.md): Module conventions.
- [ADR-0003](0003-structure-and-markdown-gates.md): Structure and Markdown gates.
- [ADR-0004](0004-ruff-code-style-gate-and-uv-dev-tools.md): Ruff code-style gate and uv dev-tool install model.
- `tools/prism/importlinter.ini`, `tools/prism/imports-gate-test.sh`, `Makefile` (`imports`, `dev`), `pyproject.toml`, `uv.lock`, [`src/MODULES-README.md`](../../src/MODULES-README.md).
