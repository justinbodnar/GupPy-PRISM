---
id: "0019"
title: "Shape rules in the security gate"
status: accepted
notes: "Extends ADR-0011 section 5: tools/prism/semgrep-boundaries.yaml gains three rules under the same AST-only rule. Records why no PHPArkitect equivalent is adopted."
date: 2026-11-04
deciders: [Justin Bodnar]
governs: [all]
---

# ADR-0019: Shape rules in the security gate

- **Status:** Accepted
- **Date:** 2026-11-04
- **Deciders:** Justin Bodnar

## Context

`docs/ROADMAP.md` Session 1.23 (line 30) asks for research into a Python equivalent of ForgeKit's PHPArkitect, which `PRISM.md` had deferred. Line 5 requires a comparison against the ForgeKit counterpart, here commit fce1c5f, and a CLI self-test. The session's brief adds that any rule ships at zero findings with no baseline, and that a rule extends an existing stage unless there is evidence against that.

**ForgeKit's counterpart.** `tools/prism/phparkitect.php` scans `src/` with PHPArkitect (`^1.0`, locked at 1.1.0) and holds three rules:

| # | Source | Selects | Must |
| --- | --- | --- | --- |
| 1 | ForgeKit ADR-0019 | Classes in `App\*\Service`, except names matching `*Result`, `*Outcome`, `*View`, `*Status`, `*Type`, `*Config`, `HttpSecurityHeaderPolicy` | Not be `final` |
| 2 | ForgeKit ADR-0031 | Classes in `App\*\Message\*` | Implement `App\Jobs\Contract\IdempotentMessage` |
| 3 | ForgeKit ADR-0039 §6 | Classes in `App\Payments\*`, except `StripeGateway` | Not depend on the `Stripe` namespace |

**ForgeKit ADR-0019** ("Drop `final` on constructor-injected service classes") exists because PHPUnit cannot double a `final` class. Injected services and repositories drop `final`. DTOs and value objects, sealed-constants classes, event subscribers, voters, configuration-shape classes and authenticators keep it. A class may re-add `final` with a README note, and the rule is written into ForgeKit's `src/MODULES-README.md`, whose line 41 adds that Doctrine entities are typically not `final`.

**The baseline.** `tools/prism/phparkitect-baseline.json` is `{"violations": []}` at fce1c5f. It held 19 entries at bf5c785, 16 at 12affbc, 13 at 41d47e1, and 0 from 1ca479b on. ForgeKit's `PRISM.md:69` still says 19; its `AGENTS.md:54` says it is empty. All 19 were the same finding, "should not be final because ADR-0019":

- **Auth:** `PasswordChanger`, `PasswordResetter`, `ReauthChallenge`
- **Credentials:** `PasswordPolicy`
- **Gatekeeper:** `AccessControl`, `Entitlement`, `HttpSecurityHeaderPolicy`, `RegistrationValidator`
- **Notifications:** `PasswordChangeMailer`, `PasswordResetMailer`, `ProfileMailer`, `RegistrationMailer`
- **PasswordReset:** `PasswordResetRedeemHandler`, `PasswordResetRequestHandler`
- **Registration:** `EmailVerifier`, `ProfileUpdater`, `RegistrationFormHandler`, `UserCreator`, `VerificationTokenIssuer`

**Measured on 2026-11-04 on the dev host.** The tree has no `class` statement in `src/` or `tests/`, and no mock in `tests/`.

`typing.final` does not do in Python what `final` does in PHP. With `@typing.final` on a class, `create_autospec` and `Mock(spec=)` both worked, a spec still rejected an unknown attribute, and a runtime subclass was allowed. An unspecced `MagicMock()` accepted `definitely_not_a_method()`.

**What each convention does today.** Each was planted in a scratch clone:

| Planted | Result |
| --- | --- |
| A fully declared, tested `src/beta/` whose root has no `__all__` | Passes `structure`, `markdown`, `cs`, `imports`, `types`, `test`, `security-gate` |
| A fully declared `src/Billing/` | Passes `structure`, `markdown`, `cs`, `imports`, `types`, `security-gate` |
| `MagicMock()` in a test | Passes `cs`, `types`, `test`, `security-gate` |
| `import src.<module>` or `from src import <module>` | Blocked by `types` (mypy: "Source file found twice under different module names"); a test doing it also fails `test` |

**Candidates.** The cooldown cutoff was 2026-10-21. "Release" is the newest one at least 14 days old. PEP 792 status is `active` for each. Capabilities of the tools not already pinned come from reading their wheels' source and docs, not from running them.

| Candidate | Release | Licence | Naming | Location | Inheritance | Decorators | Dependencies | Inline suppression | Stage impact |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| semgrep (pinned) | 1.181.0, 2026-10-14 | LGPL-2.1-or-later | Paths only | Yes | Yes | Yes | Yes | Inert (`--disable-nosem`) | Extends `security-gate` |
| import-linter (pinned) | 2.15, 2026-09-04 | BSD-2-Clause | No | Yes | No | No | Imports only | None | Extends `imports` |
| ruff (pinned) | 0.17.1, 2026-10-15 | MIT | `N801`, `N999` | Via config | No | No | `TID251` | Inert | Changes `cs` |
| PyTestArch | 5.0.0, 2026-10-11 | Apache-2.0 | Module names | Yes | No | No | Imports | n/a | pytest code; adds networkx |
| pytest-archon | 0.0.7, 2025-09-19 | Apache-2.0 | No | Yes | No | No | Imports | n/a | pytest code; last push 2025-09-19 |
| archunitpython | 1.8.1, 2026-10-06 | MIT | Files, paths | Yes | No | No | Yes | n/a | Test code; Alpha, first release 2026-04-02 |
| deply | 1.2.2, 2026-10-16 | BSD-3-Clause | Yes (regex) | Yes | Yes | Yes | Yes | `# deply:ignore`, `# deply:ignore-file`; no off switch | New pin, new stage |
| tach | 0.35.3, 2026-10-06 | MIT | No | Yes | No | No | Yes, plus name-level interfaces | Not checked | New pin, new stage, 8 dependencies; `tach/show.py` opens URLs |
| ast-grep-cli | 0.51.0, 2026-10-15 | MIT | Yes | Yes | Yes | Yes | Syntax | `ast-grep-ignore`; no documented off switch | New pin, new stage; a second AST engine |
| pylint | 4.1.3, 2026-10-11 | GPL-2.0-or-later | Built-in names | Config | Plugin code | Plugin code | Plugin code | Not re-checked | New pin, new stage; rules need custom plugins |

Ruled out on sight: `archunit` (0.0.0 placeholder, 2023), `pyarch` (2016, not architecture testing), `arch-lint` (requires `grimp<3`; 3.17 is locked).

**semgrep 1.181.0 under the stage's flags:**

- It expresses each of ForgeKit's rule kinds with AST patterns (see "Recipes" below). Each shape hit exactly the planted lines and none of the clean twins.
- It cannot compare a defined name against the strings in `__all__`. Unifying `$N` with `"$N"` flagged a correctly exported name.
- It finds nothing to match in an empty, comment-only or `pass`-only `__init__.py`.
- A rule has no way to compare a file's path with an imported module's name, so it cannot tell a same-module `_x` import from a cross-module one.
- `metavariable-regex` fired on an identifier in a PEP 695 file in one test, so ADR-0011's measured failure may be limited to quoted strings. It stays banned here: lifting the ban would loosen self-test case 01a, and no ADR-0002 convention needs it.

ruff 0.17.1 does not close the name-level gap either. Its `PLC2701` (import of a private name) is preview-only, and selecting it reports "has no effect because preview is not enabled".

**What a 12th stage would touch** (measured with ripgrep):

| File | Lines | In the session's approved scope |
| --- | --- | --- |
| `Makefile` | 1, 10, 37, 39, 42, 44, a new recipe; 464 if it lands before `security-gate` | Yes |
| `tools/prism/hook-gate-test.sh` | 88-91, 150, 290, 377, and the stub table at 237-241 | Yes |
| `tools/prism/doctor-gate-test.sh` | 351; 360, 378, 481 with a new tool | Yes |
| `AGENTS.md` | 60, and a new stage bullet | Yes |
| `ORCHESTRATOR.md` | 44 | Yes |
| `src/MODULES-README.md` | 149 | Yes |
| `PRISM.md` | 38, 79-92, 107 | Yes |
| `tools/prism/security-gate-test.sh` | 3, if it lands before `security-gate` | Yes |
| `tools/prism/graph-gate-test.sh` | 393 | No |
| `docs/SETUP.md` | 149; 31, 132 with a new tool | No |
| `docs/ROADMAP.md` | 31 | No, human-only |
| ADRs 0004-0014 | Every "N of 11" line | No; they would go stale |

## Decision

### 1. No class-shape tool

GupPy adopts no PHPArkitect equivalent. ADR-0002 states no class-level convention and the base repo has no classes, so a class-shape tool would have nothing to check. All three ForgeKit rules are Symfony or ForgeKit specific. deply is the closest Python equivalent, and §8 records when to reconsider it.

### 2. Three rules in `tools/prism/semgrep-boundaries.yaml`

Each encodes a convention ADR-0002 adopts, cites its ADR in its `message`, and uses AST patterns and path globs only, as ADR-0011 §5 requires:

| Rule | Convention | Scope |
| --- | --- | --- |
| `prism-public-surface-undeclared` | ADR-0002 Decision, first bullet: the public surface is "the names its `__init__.py` exports and lists in `__all__`"; `src/MODULES-README.md` New-module minimum, item 2 | `src/*/__init__.py` |
| `prism-module-name-invalid` | `src/MODULES-README.md` Module Layout: "Module names are lowercase PEP 8 package names" | `src/*[A-Z]*/`, `src/*-*/`, `src/*.*/`, `src/[0-9]*/` |
| `prism-unspecced-mock` | `src/MODULES-README.md` Testing Conventions, Mocking: "build mocks with `spec=` or `autospec=True`"; the purpose of ForgeKit's rule 1 | `tests/` |

Three measured details shape the rule text:

- **`go_deeper_stmt: false`.** Without it, a statement ellipsis reaches into nested blocks, and `if x: __all__ = []` satisfies the rule.
- **The second arm of the root rule.** Even with that option, the first arm misses `__all__` assigned in `def f():`, `async def f():` or `class C:`. (It flags `def f() -> None:` and `class C(object):`.) So any assignment inside a `def` or `class` blocks through the second arm.
- **The name globs list bad characters.** A negated class such as `src/*[!a-z0-9_]*/` also matches `/` and flagged every subpackage.
- **The two annotated patterns are guards, not load-bearing.** On semgrep 1.181.0, `__all__ = ...` also matches an annotated assignment, so removing `__all__: $T = ...` changes no result (measured on ten roots). They are kept so that a semgrep change cannot silently break annotated roots. Case 01c pins them, and a companion in 04n fails if they ever start to matter.

No `src.<module>` rule is added, because `types` and `test` already block it. A bare `import src` reaches no module, passes `types`, and is left alone.

### 3. Placement: the existing `security-gate` stage

The rules extend an existing stage because it expresses them with no loss and gives them what they need: explicit file targets, inert `# nosemgrep`, no baseline, an emptied environment and no network. `prism-dynamic-import` is the precedent for a non-security rule in this file.

- **Unchanged:** the chain stays at 11 stages, with no change to the `Makefile`, `tools/prism/security-check.py`, `tools/prism/hook-gate-test.sh`, `make doctor`, `ORCHESTRATOR.md`, `pyproject.toml`, `uv.lock` or CI.
- **A 12th stage is rejected.** It adds nothing these rules need, and it cannot be done inside the session's approved scope (see the table in Context).

### 4. No baseline, no suppression

Any finding fails the stage. There is no baseline to shrink, and the rules ship at zero findings. `# nosemgrep` in all five forms, `.semgrepignore` and `SEMGREP_BASELINE_COMMIT` are inert, as in ADR-0011. The only exemption channel is an approved edit of `paths` in this approval-gated rule file, and no per-class exception exists.

### 5. Known limits

- An empty, comment-only or `pass`-only root is not flagged. It binds no name, so it exports nothing.
- A misnamed module directory with no statement yet is not flagged until code lands.
- The mock rule checks that a spec is named, not that it is meaningful: `spec=None` and `spec=object` pass.
- `patch.multiple`, `PropertyMock` and `mock_open` are not flagged.
- A statement-anchored rule reports one finding per statement, so a misnamed module can print many lines.
- "Mock the abstraction, not a concrete class" needs type information and stays a review rule.

### 6. The name-level public surface stays a review rule

A root name missing from `__all__`, and a `_`-prefixed name imported across modules, stay review rules, as in ADR-0005 and ADR-0007. semgrep cannot express them. **Closing this needs a separately approved session:** a custom stdlib checker, which `PRISM.md` standing instruction 3 reserves for maintainer approval, or tach, which ADR-0005 rejected for boundary checks and named as the option if name-level enforcement becomes worth another tool.

### 7. Recipes for a downstream

A downstream that gains such a convention adds a rule to this file through an ADR. Each shape below was measured on semgrep 1.181.0.

**A decorator forbidden in a path** (ForgeKit rule 1's kind):

```yaml
paths:
  include:
    - "src/billing/"
pattern-either:
  - pattern: |
      @typing.final
      class $C(...):
        ...
```

**A base class required in a path** (ForgeKit rule 2's kind). It passes `class C(Other, IdempotentMessage)` and a fully qualified base:

```yaml
paths:
  include:
    - "src/*/messages/"
patterns:
  - pattern: |
      class $C(...):
        ...
  - pattern-not: |
      class $C(..., jobs.IdempotentMessage, ...):
        ...
  - pattern-not: |
      class $C(..., jobs.contract.IdempotentMessage, ...):
        ...
```

**Only one file may import an SDK** (ForgeKit rule 3's kind):

```yaml
paths:
  include:
    - "src/payments/"
  exclude:
    - "src/payments/gateway.py"
pattern-either:
  - pattern: import stripe
  - pattern: import stripe.$X
  - pattern: from stripe import $X
  - pattern: from stripe.$X import $Y
```

### 8. When to reconsider

- A downstream states a class-naming convention semgrep cannot express. Then weigh deply, including its suppression comments and its `--baseline`, or ruff's `N` rules in `cs`.
- The name-level public surface becomes worth another tool (§6).
- A semgrep bump changes `go_deeper_stmt` or how an ellipsis matches. Self-test cases 04m and 04n fail if it does.
- A downstream adopts `pytest-mock` or another double library: extend `prism-unspecced-mock`.

### 9. Self-test

`tools/prism/security-gate-test.sh` gains these cases; it stays on demand and out of `make verify`. It goes from 139 to 157 checks, and takes about 2.3 minutes.

| Case | What it proves |
| --- | --- |
| 01a, 02a, 11d (edited) | The new ids; one `paths:` per rule, still an exact count; `Ran 7 rules` |
| 01c | Each boundaries rule has exactly its approved globs and no `exclude`; only the root rule sets `go_deeper_stmt: false`; it keeps both annotated patterns |
| 04k | The root rule blocks a docstring or binding with no `__all__`, `__all__` only in a docstring, only augmented, only through `globals()`, only annotated with no value, or nested (plain or annotated) in `def`, `async def`, `class`, `if`, `else`, `try`, `with`, `for`, `while` or `match` |
| 04l | Clean twin: list, annotated, quoted annotation, tuple, after an `if TYPE_CHECKING` block, with a conditional `+=`, in modern syntax, a subpackage root, a non-root file, `src/__init__.py`, `tests/**/__init__.py` |
| 04m | The limit is pinned: empty, comment-only and `pass`-only roots pass, and one binding blocks |
| 04n | Companions: a copy without the option misses the `if` form; a copy without the second arm misses the `def` form; a copy without the annotated patterns behaves the same, which records that they are guards |
| 04o, 04p | The name rule blocks an uppercase letter, hyphen, dot or leading digit; lowercase names and subdirectories of a good module pass |
| 04q, 04r, 04s | The mock rule blocks all five classes with no spec, each with a `**` expansion, and `patch` and `patch.object` as a call, in a `with` and as a decorator, in every import spelling; every specced form passes; it does not apply outside `tests/` |
| 04t | Each new rule blocks in a file using PEP 695 generics, `type` and `match` |
| 06x1-06x4 | The five `nosemgrep` forms are inert on each new rule; a companion shows bare semgrep honors them |

### 10. Mapping against ForgeKit

GupPy is stricter wherever it has no baseline, no inline exception and an exact, hashed pin.

| ForgeKit item (fce1c5f) | Kept / Adapted / Dropped | GupPy location | Reason |
| --- | --- | --- | --- |
| Scope: `ClassSet::fromDir(src)` | Adapted, stricter | `security-check.py`: every worktree `.py`; `paths` per rule | Every file must be scanned or the stage fails |
| Rule 1: `App\*\Service` must not be `final` | Dropped as written; purpose Adapted | `prism-unspecced-mock` | `final` blocks no double or subclass in Python (measured); no DI container |
| Rule 1's seven name exclusions | Dropped | None | They only separated DTOs inside `Service/` |
| Rule 2: `App\*\Message\*` implements `IdempotentMessage` | Dropped | Recipe in §7 | No bus or message classes |
| Rule 3: `App\Payments\*` except `StripeGateway` avoids `Stripe` | Dropped | Recipe in §7 | No SDK |
| `tests/Payments/StripeSdkChokepointTest` | Dropped | None | No SDK |
| Each rule cites its ADR (`->because()`) | Kept | Each rule's `message:` | Same discipline |
| "Add new rules here as accepted via ADRs" | Kept | `semgrep-boundaries.yaml` header | Same discipline |
| `composer prism:phparkitect`, after deptrac | Adapted | `security-gate`, position 10 of 11 | No new stage (§3) |
| `phparkitect/phparkitect ^1.0`, locked 1.1.0 | Adapted, stricter | semgrep 1.181.0: exact, hashed, checked at run time | No new pin |
| `phparkitect-baseline.json` (empty at HEAD) | Dropped, stricter | None | No baseline; ships at zero findings |
| Baseline policy: new violations fail, no new entries | Kept, stricter | `AGENTS.md` rule 6; the self-test proves `SEMGREP_BASELINE_COMMIT` inert | Nothing can be recorded |
| The 19 historic entries | Dropped | None | ForgeKit classes, drained at 1ca479b |
| ForgeKit ADR-0019: drop `final` on injected services | Dropped | None | No DI container |
| ForgeKit ADR-0019: drop `final` on repositories | Dropped | None | No repository layer |
| ForgeKit ADR-0019: keep `final` on DTOs and value objects | Dropped | None | `typing.final` has no runtime effect; ADR-0002 has no such rule |
| ForgeKit ADR-0019: keep `final` on sealed-constants classes | Dropped | None | PHP idiom; ADR-0002 has no such rule |
| ForgeKit ADR-0019: keep `final` on event subscribers | Dropped | None | Symfony; the base repo has no events |
| ForgeKit ADR-0019: keep `final` on voters | Dropped | None | Symfony |
| ForgeKit ADR-0019: keep `final` on configuration-shape classes | Dropped | None | ForgeKit class role; ADR-0002 has no such rule |
| ForgeKit ADR-0019: keep `final` on authenticators | Dropped | None | Symfony |
| ForgeKit `MODULES-README:41`: entities typically not `final` | Dropped | None | Doctrine |
| ForgeKit ADR-0019's ten-class migration table | Dropped | None | ForgeKit classes |
| ForgeKit ADR-0019: a class may re-add `final` with a README note | Dropped, stricter | `paths` in the approval-gated rule file | No per-class exception mechanism |
| ForgeKit ADR-0019's purpose: collaborators can be doubled safely | Adapted | `prism-unspecced-mock`, `src/MODULES-README.md` Mocking | Syntax half enforced; "mock the abstraction" stays review |
| ForgeKit ADR-0019: written into `MODULES-README` | Kept | `src/MODULES-README.md` Enforcement rows | Same-commit canonical doc |

## Consequences

- **A new module needs a module-level `__all__`** and a lowercase PEP 8 name, and its tests need specced doubles. `make security-gate` fails otherwise; `src/MODULES-README.md` says so. A copied project inherits this.
- **The rules live in the "security" stage,** though they are not security rules, as `prism-dynamic-import` already is not. A failure names the rule and points at this ADR.
- **`make security` also reports them,** as advisories that exit 0, like every other finding (ADR-0011 §8). Its semgrep line now reads `Ran 7 rules`.
- **The self-test pins the rule list.** A new rule in this file edits cases 01a, 01c, 02a and 11d.
- **Cost:** no measurable change to `make security-gate` (1358 ms with the rules, 1405 ms without, on one run each).
- **Forecloses:** no class-name rule can live in this file while the `metavariable-regex` ban stands.
- **The limits in §5 stay review matters.**

## Alternatives considered

- **deply as a 12th stage:** the closest PHPArkitect equivalent, but it expresses none of the three rules, its suppression comments have no off switch, and it needs a new pin and stage with no class convention to apply it to.
- **PyTestArch, pytest-archon, archunitpython:** no class, decorator or inheritance rule API, and rules are test code, so they would land in `tests/`.
- **tach:** no class rules. ADR-0005 already rejected it for the boundaries, and it is the option in §6 if name-level enforcement is wanted.
- **ast-grep:** a second AST engine beside semgrep, with a suppression comment that has no documented off switch, for naming rules no convention needs.
- **pylint:** class rules need custom plugin code.
- **import-linter custom contracts:** it sees only imports, so a custom contract is a custom checker in disguise, and ADR-0005 bans the `ignore_imports` a chokepoint would need.
- **ruff `N801`, `N999`, `D1`, `D104`:** they would change the `cs` stage's scanning, and `N801` encodes no ADR-0002 convention. `N999` and `D104` could replace the name rule and close the empty-root limit in a later session.
- **A stdlib `ast` checker:** it could express everything, but standing instruction 3 needs "no free tool" and maintainer approval, and tach exists for the name-level half.
- **A `src.<module>` import rule:** `types` and `test` already block it (measured).
- **`metavariable-regex` for class names or `_` imports:** forbidden by ADR-0011 §5 and pinned by case 01a, and it still could not separate a same-module `_x` from a cross-module one.
- **A separate `semgrep-shape.yaml`:** it would edit `security-check.py` and more self-test pins for no gain.
- **Deferring entirely:** three written conventions pass every relevant gate today (measured), and semgrep closes them with nothing new installed.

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

- **ForgeKit-PRISM commit fce1c5f:**
  - `tools/prism/phparkitect.php` and `tools/prism/phparkitect-baseline.json`, with its revisions at bf5c785, 12affbc, 41d47e1 and 1ca479b;
  - `composer.json` and `composer.lock`;
  - `docs/adr/0019-drop-final-on-di-injected-service-classes.md`, `0031-background-jobs-foundation.md` and `0039-create-payments-module.md`;
  - `AGENTS.md` lines 18, 34 and 54, `PRISM.md` line 69, and `src/MODULES-README.md` line 41.
- `docs/ROADMAP.md` lines 5 and 30 (Session 1.23), and line 31 (Session 1.24).
- **semgrep 1.181.0:** the PyPI release; rule `options` and `paths`, as measured under `tools/prism/security-check.py`'s flags.
- **Wheels read, sha256 checked against PyPI:** deply 1.2.2 (`deply/rules/`, `deply/collectors/`, `deply/deply_runner.py`, `deply/utils/ignore_parser.py`, `deply/main.py`), PyTestArch 5.0.0, archunitpython 1.8.1, pytest-archon 0.0.7, tach 0.35.3.
- **PyPI JSON and Simple APIs, and GitHub repository metadata:** every candidate in the table.
- ast-grep: <https://ast-grep.github.io/guide/project/severity.html>.
- ruff 0.17.1: rules `N801`, `N818`, `N999`, `D104` and `PLC2701`, as measured.
- **Related ADRs:**
  - [ADR-0002](0002-module-conventions.md): Module conventions;
  - [ADR-0004](0004-ruff-code-style-gate-and-uv-dev-tools.md): Ruff code-style gate and uv dev-tool install model;
  - [ADR-0005](0005-import-linter-module-boundary-gate.md): Import-linter module-boundary gate;
  - [ADR-0007](0007-mypy-type-check-gate.md): Mypy type-check gate;
  - [ADR-0008](0008-pytest-test-gate-and-coverage-floor-ratchet.md): Pytest test gate and coverage-floor ratchet;
  - [ADR-0011](0011-bandit-semgrep-security-gate.md): Bandit and semgrep security gate;
  - [ADR-0012](0012-gate-runner-hardening-against-make-environment.md): Gate runner hardening against make's environment;
  - [ADR-0017](0017-dev-host-bootstrap-and-doctor-check.md): Dev-host bootstrap and the doctor check.
- **This change's files:** `tools/prism/semgrep-boundaries.yaml`, `tools/prism/security-gate-test.sh`, `AGENTS.md`, `PRISM.md`, [`src/MODULES-README.md`](../../src/MODULES-README.md), `docs/adr/README.md` and this ADR.
