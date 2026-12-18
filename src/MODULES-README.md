# PRISM Module Conventions

This document defines the cross-cutting structure, ownership boundaries, and testing conventions every module in `src/` follows. Per-module READMEs are the contract for individual modules; [`AGENTS.md`](../AGENTS.md) is the agent-orientation doc and owns the approval-gate master list ("When to stop and ask the developer"). If a rule belongs to one module, it lives in that module's README. If it tells agents how to work, it lives in `AGENTS.md`. If it shapes how modules fit together, it lives here.

These conventions are adopted by [ADR-0002](../docs/adr/0002-module-conventions.md) and were ported rule by rule from ForgeKit's `src/MODULES-README.md` (commit 8ba48d5), adapted to Python. A rule is enforced only by review until the session named in [Enforcement](#enforcement) wires a tool for it.

## Module Layout

Each module is a regular Python package at `src/<module>/`, using the src layout (`[tool.setuptools.packages.find]` with `where = ["src"]` in `pyproject.toml`). It is imported by its package name, `<module>`, never as `src.<module>`. Module names are lowercase PEP 8 package names (for example, `billing`). Standard layout:

```text
src/<module>/
├── README.md       # the module's contract; required
├── __init__.py     # package marker and public surface (__all__); required
└── ...             # submodules and subpackages as the module needs
```

Only `README.md` and `__init__.py` are required. The base repo mandates no framework (root `README.md` "Language"); a downstream project that adopts one records any layout additions (for example, a `migrations/` or `templates/` subdirectory) in an ADR and updates this section in the same commit (see [ADR Workflow](#adr-workflow)).

### Module README title

The first line of every module README is the H1 `# <module> Module`, where `<module>` is the module's directory name exactly — for example, `# billing Module`. The `structure` gate enforces this.

### Tests directory

Module tests live at `tests/<module>/`, mirroring the layout of `src/<module>/`. **A `tests/<module>/` directory must exist for every `src/<module>/`**, even if empty — in which case it contains a `.gitkeep`. The `structure` gate (run by the pre-commit hook and CI) enforces this.

### New-module minimum

Creating a module is an approval-gated change (`AGENTS.md` "When to stop and ask the developer" #5). A new module ships, in one commit, with at least:

1. `src/<module>/README.md`, titled `# <module> Module`;
2. `src/<module>/__init__.py`, declaring the module's public surface in a module-level `__all__` (the `security-gate` stage fails without it);
3. `tests/<module>/`, containing a `.gitkeep` if there are no tests yet;
4. an entry in the `AGENTS.md` "Module index";
5. a module-existence ADR (see [ADR Workflow](#adr-workflow); ADR-0001 is the reference example);
6. its declaration in `tools/prism/importlinter.ini`: a `root_packages` entry, a `no-cycles` layer, and its own `[importlinter:contract:<module>]` protected contract (the `imports` gate fails without them).

## Testing Conventions

Framework: **pytest**. Runner: `pytest`, with coverage.py. The `test` stage of `make verify` runs the suite once under coverage against the floor in `tools/prism/coverage-floor` (Session 1.09, ADR-0008). The pytest and coverage configuration lives in `tools/prism/`, so a bare `pytest` does not find it. Useful invocations, from the repo root:

- `make test` — the gate itself: full suite, coverage and the floor.
- `.venv/bin/pytest -c tools/prism/pytest.ini --rootdir=.` — full suite, without coverage.
- Add `-v` for one line per test.
- Add `-k '<expr>'` to run only the tests whose names match an expression.
- Add `tests/<module>/` to run one module.

**When to write a test.** Every new public function, class, or method (anything a module adds to its public surface; see **Public surface** under [Module Boundaries](#module-boundaries)) needs unit coverage. Bug fixes need a regression test that fails before the fix and passes after. Security primitives (gates, credential validators, audit writers, policy enforcers) need tests against documented threats from the owning module's README — not just happy-path coverage.

**Mocking.** Prefer the test double an HTTP client library ships (its mock transport or response fixture) over hand-rolled HTTP mocks; a downstream records its HTTP client choice in an ADR. Mock the abstraction a collaborator is typed against (a `typing.Protocol` or an abstract base class), not a concrete class, and build mocks with `spec=` or `autospec=True` so a mock rejects calls the real object would reject. Assert log output with pytest's `caplog` fixture rather than by mocking a logger. Assert call shape (arguments, count) when the call carries security or correctness load — for example, asserting an audit-failure log line does not contain PII.

**Speed and isolation.** Unit tests must not hit a real database or network. Tests that need a real database or network service are integration tests; the base repo has no integration tier, and a downstream adds one, with its own conventions recorded in an ADR, when first needed.

## Module Boundaries

Modules are isolated by default. Cross-module access is allowed only through a module's public surface and only along dependencies declared in `tools/prism/importlinter.ini`.

**Public surface is declared in code.** A module's public surface is the set of names its `src/<module>/__init__.py` exports and lists in `__all__`. Everything else is internal — any `_`-prefixed name, and any submodule or name the package does not re-export — and other modules must not import or use it. Each public name's docstring documents its inputs, outputs, side effects, and errors. The surface is not curated in the module README: `AGENTS.md` "Module README discipline" forbids an `Allowed Module Interface` section. How much of this rule import-linter can enforce was decided in Session 1.07 (ADR-0005).

**Declared dependencies are exhaustive.** `tools/prism/importlinter.ini` is the authoritative declaration of which modules each module may depend on; anything not declared there is forbidden. Since Session 1.07, which created that file and wired the `imports` gate, any cross-module import not declared there fails the commit. If module X starts depending on module Y as part of a change — by importing Y, calling Y's public API, or subscribing to Y's events — the X → Y declaration ships in the same commit. Changing anything under `tools/prism/` is itself approval-gated (`AGENTS.md` "When to stop and ask the developer" #4). Dependencies are not listed in module READMEs (`AGENTS.md` forbids an `Allowed Dependencies` section).

**Data is module-private.** Each module owns the persistent data it defines — database tables, ORM models, files, caches, and other on-disk state. Other modules must not query, read, write, or reference another module's data — not through an ORM, not through raw SQL, not by file path, not through any other channel. Cross-module data access goes through the owning module's public surface only. Data that several modules might claim (for example, security-operational logs or audit events) has exactly one owning module, named in that module's README `## Hard Rules`. No tool enforces the non-import channels; import-linter (Session 1.07) sees only Python imports, so this is a review rule.

**Events are part of the public surface.** Events — whatever mechanism a downstream adopts (signals, an in-process bus, hooks) — are a cross-module channel subject to the same rules as direct calls. An emitter documents its events in its README's `## Emitted Events` section. A subscriber declares the emitter as a dependency in `tools/prism/importlinter.ini`; it does not add a `Subscribed Events` section, which `AGENTS.md` forbids. Event naming and the payload envelope are fixed by an ADR when a downstream first adds events; the base repo has none.

**Circular dependencies are forbidden.** If module A may depend on module B, B may not depend on A. The `imports` gate (Session 1.07) enforces this.

**Product-specific features are new modules.** Functionality that does not fit an existing module's purpose is added as a new module (subject to the approval gate in `AGENTS.md`), not pasted into an adjacent one.

## Single-Interpreter Rules

When a value stored in one module's data encodes a concept that another module exists to enforce, only the enforcing module may interpret it; every other module asks the enforcing module through its public surface. (ForgeKit's example: only Billing may interpret `users.subscription_plan_code`, a column on a table Registration owns.) Such a rule constrains modules other than the data's owner, so it is global: each one is listed in this section with the ADR that establishes it. The base repo has none.

## Approval Gates and Plan Requirements

The canonical list of "stop and ask the developer" triggers lives in `AGENTS.md` → "When to stop and ask the developer." That list covers cross-module work, edits to project-level docs (including this file), dependency additions, import-linter / mypy / gate-rule changes, module create / rename / remove / deprecate, unclear-module situations, and stale-doc discoveries.

When one of those gates fires, the plan presented for approval must name **every README section it changes** — every section that gains, loses, or changes content — by name. Generic phrases like "update X's README" are not sufficient. For each module touched, the plan names:

- each new or changed dependency declaration in `tools/prism/importlinter.ini` — one line per dependency;
- new or changed rows in the module README's data-ownership section;
- new or changed entries in **Emitted Events**;
- changes to **Hard Rules**;
- changes to **Implementation Defaults** — adding, removing, or modifying a default is itself an approval-gated change because other modules may rely on these commitments.

Module READMEs have no `Allowed Dependencies`, `Known Callers`, or `Subscribed Events` sections (`AGENTS.md` "Module README discipline"): dependencies and subscriptions appear in the plan as `importlinter.ini` lines, and callers come from the code-graph tool (Session 1.01).

If module X gains a new dependency on module Y, "declare X → Y in `tools/prism/importlinter.ini`" must appear in the plan as its own line, not lumped under "update X's README." A plan that introduces cross-module calls without enumerating the specific additions is incomplete and must be revised before approval.

**Scope of approval.** Approval covers only the plan as presented. Any deviation requires a new plan.

**Smallest wiring change.** Once approved, cross-module work may touch the primary module plus minimal wiring updates in adjacent modules. The change must be the smallest edit that makes the primary work, must not introduce business logic in the secondary module, must not bypass any module's documented public surface, and must be called out in the commit message. Anything beyond minimal wiring is a separate change requiring its own approved plan.

## ADR Workflow

An Architecture Decision Record is required when a change introduces a decision that future contributors (human or AI) might question or reverse:

- Creating a new module (the module-existence ADR).
- Removing, renaming, or deprecating a module.
- Changing the standard Module Layout.
- Choosing a dependency (runtime or dev, in `pyproject.toml`) where multiple defensible options exist.
- Overriding a module's Implementation Defaults.
- Establishing a new convention that future modules will be expected to follow.

Routine implementation choices (variable names, internal algorithms, single-function API additions, bug fixes) do not require ADRs.

**Before writing the ADR**, two reads are mandatory:

1. `docs/adr/README.md` — find the next free ADR number. Numbers are sequential and never reused, even for deprecated or superseded ADRs. The plan must state the next free number explicitly (for example, "ADR-0003 — title here") and list the existing ADRs consulted. A plan that proposes a new ADR file without having read the index is invalid.
2. `docs/adr/template.md` — copy its exact format: YAML front-matter, then the Status / Date / Deciders lines, Context, Decision, Consequences, Alternatives considered, the AI assistant note, and References.

Beyond those two, read only the ADRs whose `governs:` front-matter includes the module(s) you are touching, or `[all]` (`AGENTS.md` "How to navigate the codebase").

New ADRs start with `status: proposed`. Only the human developer approves the flip to `status: accepted`, made by hand or through a signed accept's bookkeeping commit (ADR-0030).

**Bundle related decisions.** If a single change introduces multiple architectural decisions that are part of the same coherent commitment (for example, "adopt a database library" plus "add `migrations/` to the Module Layout" plus "name the module that owns the connection settings"), they go in one ADR — not three near-identical ones.

**Canonical-doc updates ship with the ADR.** If an ADR changes content also documented in a canonical file (for example, the ADR says "the standard Module Layout now includes `migrations/`," and that layout is documented in this file's Module Layout section), the canonical-doc edit must appear in the same commit. An ADR by itself does not override the canonical doc; both stay in sync. The plan must list the canonical-doc edit explicitly — for example, "Update `src/MODULES-README.md` Module Layout to add `migrations/` to the standard layout."

## Enforcement

The structure check, markdownlint (Session 1.20), gitleaks (Session 1.10), ruff (Session 1.06), import-linter (Session 1.07), mypy (Session 1.08), pytest with the coverage floor (Session 1.09), pip-audit with the PEP 792 project-status check (Session 1.11), bandit and semgrep (Session 1.12), the semgrep shape rules (Session 1.23), the readme-sections check (Session 1.13), the e2e gate (Session 1.14), and the gate guard and hardened pre-commit hook (Session 1.25) are wired; no tool enforces the other rules in this file yet. The table maps each rule here, plus the related `AGENTS.md` Context discipline rule 6 guardrails, to the tool and session that will enforce it; until that session lands, the rule is enforced by review. Rules with no planned tool stay review-only.

| Rule | Enforced by | Wired in |
| --- | --- | --- |
| Every directory under `src/` is a module package with `__init__.py` and `README.md` | `structure` gate (`tools/prism/check-structure.sh`; pre-commit hook + CI) | Session 1.20 (wired) |
| `tests/<module>/` exists and is non-empty for every `src/<module>/` | `structure` gate | Session 1.20 (wired) |
| Module README H1 is `# <module> Module` | `structure` gate | Session 1.20 (wired) |
| `AGENTS.md` Module index matches `src/` | `structure` gate | Session 1.20 (wired) |
| Names agree with `tools/prism/project.toml`, and none appears outside history unchecked (`docs/DOWNSTREAM.md`) | `structure` gate, rules 8 and 9 | Session 1.16 (wired) |
| Markdown style | `markdown` gate (markdownlint-cli2 0.23.3, `tools/prism/.markdownlint-cli2.jsonc`) | Session 1.20 (wired) |
| Python code style (format + lint) | `cs` gate (ruff 0.17.1, `tools/prism/ruff.toml`) | Session 1.06 (wired) |
| Cross-module imports are declared (a `protected` contract per module) | `imports` gate (import-linter 2.15, `tools/prism/importlinter.ini`) | Session 1.07 (wired) |
| No circular dependencies between modules (the `no-cycles` layers contract) | `imports` gate (import-linter 2.15, `tools/prism/importlinter.ini`) | Session 1.07 (wired) |
| Public surface, submodule half: another module imports only `<module>`, never `<module>.<submodule>` | `imports` gate (import-linter 2.15, `tools/prism/importlinter.ini`) | Session 1.07 (wired) |
| Every module under `src/` is declared in `tools/prism/importlinter.ini` | `imports` gate (import-linter 2.15, `tools/prism/importlinter.ini`) | Session 1.07 (wired) |
| No forbidden H2 section (`Allowed Module Interface`, `Allowed Dependencies`, `Known Callers`, `Subscribed Events`) in a module README | `readme-sections` gate (`tools/prism/readme-sections-check.py`) | Session 1.13 (wired) |
| ADR index consistency: front-matter status, body Status line and `docs/adr/README.md` Index row agree; exactly one Index row per ADR file and none without a file; numbering sequential with no gaps or reuse | `readme-sections` gate (`tools/prism/readme-sections-check.py`) | Session 1.13 (wired) |
| No type-check findings, and nothing that silences or skips code: `# type: ignore`, `# mypy:` lines, `no_type_check`, a `.pyi` beside its `.py`, a negated or `else`'d `TYPE_CHECKING`, a module-level platform or version `assert`, or a committed Python file mypy cannot see. There is no mypy baseline | `types` gate (mypy 2.4.0, `tools/prism/mypy.ini`, `tools/prism/types-suppressions-check.py`) | Session 1.08 (wired) |
| Public surface, name half (re-exports): a name a package root imports from elsewhere is importable from it only if the root re-exports it (`__all__` or `import X as X`) | `types` gate (mypy `no_implicit_reexport`) | Session 1.08 (wired) |
| Tests pass, and coverage (statements and branches over `src/`, a file no test imports counting as 0%) is at least the floor in `tools/prism/coverage-floor`; `# pragma: no cover` and `# pragma: no branch` are inert | `test` gate (pytest 9.1.1, coverage.py 7.16.2, `tools/prism/pytest.ini`, `tools/prism/coverage.ini`, `tools/prism/coverage-floor-check.py`) | Session 1.09 (wired) |
| Coverage floor only rises: the worktree and staged floor are never below any floor committed in HEAD's history | `test` gate (`tools/prism/coverage-floor-check.py`) | Session 1.09 (wired) |
| No secret in a staged change, and none in history (`make secrets-history`, on demand and in CI). There is no gitleaks baseline (one can only come from a superseding ADR); `gitleaks:allow` comments, a `.gitleaksignore` file and git color or attribute settings cannot hide a finding | `secrets` gate (gitleaks 8.30.1, `tools/prism/gitleaks.toml`) | Session 1.10 (wired) |
| Every locked dependency (`uv.lock`: all extras and groups, every platform marker) has no known OSV advisory and is PEP 792 `active` on PyPI, and `uv.lock` is fresh against `pyproject.toml`. There is no ignore list and no baseline; new dependencies must be at least two weeks old (`[tool.uv] exclude-newer`) | `audit` gate (pip-audit 2.10.1, `tools/prism/audit-check.py`; needs the network) | Session 1.11 (wired) |
| No dynamic import or import-system change in `src/` (`importlib.import_module`, `__import__`, `importlib.util` and `importlib.machinery` loaders, `zipimport`, `runpy`, `sys.path`, `sys.meta_path`, `sys.path_hooks` and `sys.modules` changes, `site.addsitedir`): the import channel import-linter cannot see | `security-gate` (semgrep 1.181.0, `tools/prism/semgrep-boundaries.yaml`) | Session 1.12 (wired) |
| A module's package root assigns a module-level `__all__`. An empty, comment-only or `pass`-only root binds no name and is not flagged | `security-gate` (semgrep 1.181.0, `tools/prism/semgrep-boundaries.yaml`, rule `prism-public-surface-undeclared`; ADR-0019) | Session 1.23 (wired) |
| A module's directory under `src/` is a lowercase PEP 8 name: no uppercase letter, hyphen or dot, and no leading digit. A directory with no statement yet is not flagged until code lands | `security-gate` (semgrep 1.181.0, `tools/prism/semgrep-boundaries.yaml`, rule `prism-module-name-invalid`; ADR-0019) | Session 1.23 (wired) |
| A test double in `tests/` names a spec (`spec=`, `spec_set=`, a positional spec, `autospec=True`, `create_autospec`), or `patch` replaces the target outright (`new=`, `new_callable=`). The rule sees that a spec is named, not that it is meaningful | `security-gate` (semgrep 1.181.0, `tools/prism/semgrep-boundaries.yaml`, rule `prism-unspecced-mock`; ADR-0019) | Session 1.23 (wired) |
| No insecure Python pattern in any Python file in the worktree: every bandit 1.9.4 test at every severity and confidence, with path-scoped exemptions only in `tools/prism/bandit*.toml`, plus the repo-owned rules in `tools/prism/semgrep-security.yaml`; both tools must scan every file; `# nosec` and `# nosemgrep` are inert, and there is no baseline | `security-gate` (bandit 1.9.4, semgrep 1.181.0, `tools/prism/security-check.py`) | Session 1.12 (wired) |
| A project with a browser UI passes its golden-path and error-path specs (`tests/e2e/e2e_*.py`) against the pinned chromium-headless-shell build, with none failed, skipped, xfailed or left unrun; a project without one says so in `tools/prism/e2e.toml` (`ui = false`), and the stage fails if the tree shows a UI anyway (any path under `tests/e2e/`, a file under `src/` a browser renders or runs, or a web-serving import under `src/`) | `e2e` gate (playwright 1.64.0, `tools/prism/e2e.toml`, `tools/prism/e2e-check.py`, `tools/prism/e2e-pytest.ini`) | Session 1.14 (wired) |
| The gate runs as written (`AGENTS.md` "Before committing", a rule 6 guardrail): for `verify`, `secrets-history` and `deploy` the Makefile refuses `-n`/`-i`/`-k`/`-q`/`-t`/`-e`, `--eval`, a command-line or `MAKEFLAGS` assignment no `override` pins, a makefile read before it, and a `GNUmakefile` or `makefile` beside it; every recipe's shell is pinned; `verify` prints its green line only when all 11 stages' recipes ran; the pre-commit hook clears make's variables and runs `make -f Makefile verify` | `Makefile` gate guard and stage counter, `.githooks/pre-commit` (ADR-0012, ADR-0014; self-tests `tools/prism/hook-gate-test.sh`, `tools/prism/deploy-gate-test.sh`) | Session 1.25 (wired); `deploy` added in Session 1.15 |
| Data access through non-import channels; public-surface names the `types` gate cannot see (`_`-prefixed names; names defined in a package root but missing from `__all__`); `sys.version_info` / `sys.platform` branches mypy skips; plan and approval rules; smallest wiring change; when to write a test; ADR bundling and same-commit canonical-doc edits | review (the plan-review loop in `ORCHESTRATOR.md`) | — |
