# PRISM: Problems to Tackle

Reference checklist of failure modes PRISM defends against, ported from ForgeKit's `PROBLEMS-TO-TACKLE.md` (commit fce1c5f) and rated against this repo's gates at commit 9288d3f, on 2026-11-04. It is an on-demand doc, not auto-loaded (ADR-0021). Update a row in the commit that changes its coverage, and update the **Added** column as mitigations land.

## How to read the ratings

| Coverage | Meaning |
|---|---|
| ✓ strong | A `make verify` stage or fail-closed tool blocks the mode's known forms, and a self-test case proves it. Remaining gaps are named |
| ◐ partial | Enforcement blocks only some known forms, or a mandatory step with reported evidence covers the mode and nothing blocks it |
| ✗ weak | Only a written rule or an unenforced practice |
| none | Nothing in this repo can be cited |
| N/A | The mode has no surface in the base repo; a downstream that adds one rates it again |

When two ratings fit, the row takes the lower. **Added** is Y when the mitigation doing the main work has landed here. A ForgeKit rating is its own claim, unverified here. ForgeKit's `—` had no definition in its scale.

In **Evidence**, `<name> NN` is a case in `tools/prism/<name>-gate-test.sh`, and "rule N" is a rule of `tools/prism/check-structure.sh`. Self-tests run on demand, not in `make verify`. ForgeKit's token and dollar figures are not this repo's and are not carried over. `docs/GATES.md` says what each stage checks.

## 1. Input / Context

| Mode | Mitigation | Coverage | Added | Evidence | Against ForgeKit |
|---|---|---|---|---|---|
| Context bloat / rot | A byte budget fails the commit for auto-loaded files; `make context-stats` reports first-turn load. Before the trim, the repo's own file was about 19% of that load | ◐ | Y | rule 10a (`structure` 166, 167); ADR-0020; ADR-0021 "Consequences" | ✓ → ◐. Stronger: ForgeKit has no budget. The rating is lower because most of the load, a median of 59,684 tokens, is host-controlled |
| Doc-code drift | A stale index cannot answer. Names, pointers and the ADR index are checked; prose is not, and nothing rebuilds the index at commit | ◐ | Y | `graph` 00h, 09b-09d, 09m; rules 2, 7, 8, 9, 10c, 10d; `readme-sections` 15, 18, 19; `docs/DOWNSTREAM.md` ("No check reads prose") | ✓ → ◐. Stronger: a stale answer is refused. Weaker: ForgeKit rebuilds on every commit, and here the refresh is manual |
| Hallucinated APIs | The graph answers only from the index; strict mypy and ruff reject unknown symbols in Python. Bash and the Makefile have no such check | ✓ | Y | `graph` 03a-03c, 03g; `types` 05q, 06a; `cs` 02; `tools/prism/ruff.toml` (`F`); `AGENTS.md` "How to navigate the codebase" | ✓ → ✓. Same. `types` has no baseline |
| Prompt injection (direct) | No control in this repo. Any agent vendor's defenses are outside it | none | N | None: a search of the tracked files finds no rule for it | ◐ → none. Weaker: ForgeKit cites Claude Code's defenses, and this repo cites no vendor's |
| Prompt injection (indirect, via context) | A human reviews each diff before it is pushed. Nothing inspects what an agent reads | ✗ | Y | `PRISM.md` standing instruction 5; `ORCHESTRATOR.md` step 16 x; `AGENTS.md` "How to navigate the codebase" (`context` returns source) | ◐ → ✗. Weaker: ForgeKit's "graph data is structural" does not hold here, because the graph returns source text |
| MCP tool poisoning | No MCP server: the graph is a CLI. A host's own MCP servers are outside the repo | N/A | — | ADR-0015 section 5; `graph` 00j | ◐ → N/A. Stronger: the surface is gone. No stage refuses a later `.mcp.json`; `graph` 00j runs on demand |
| Instruction attenuation | `AGENTS.md` is 14,820 bytes against a 16,384-byte budget, and moved material keeps a checked pointer. Claude Code's Explore and Plan subagents do not load it | ✓ | Y | rules 10a, 10c, 10d (`structure` 166, 167); ADR-0021 "What auto-loads, per agent" | ✓ → ✓. Stronger: the budget blocks a commit. ForgeKit's `~200 tokens` is not carried (ADR-0021 section 5) |
| Cascading hallucinations | A failing stage stops the chain, and only exit 0 from the graph is an answer. Nothing interrupts a chain of bad reasoning before a commit | ◐ | Y | `hook` 01d; `graph` 03g, 03h; ADR-0003 "Consequences" | ◐ → ◐. Stronger: the graph fails closed on a near miss |

## 2. Tool / Action

| Mode | Mitigation | Coverage | Added | Evidence | Against ForgeKit |
|---|---|---|---|---|---|
| Incorrect tool invocation | The wrapper rejects a bad verb, flag or repo with exit 2; the gate targets refuse make's flags | ✓ | Y | `graph` 03k, 04a-04g, 04k-04m; `hook` 08; ADR-0012 | ✓ → ✓. Same rating; argument checks replace MCP's JSON schema |
| Excessive agency (OWASP LLM06) | The wrapper maps only three query verbs, `make deploy` deploys nothing, and writes go through git and the gate. The agent still has a shell, and the approval list is a written rule | ◐ | Y | `graph` 03o; `tools/prism/deploy.toml`; ADR-0014; `AGENTS.md` "Tool-permission preamble" | ✓ → ◐. ForgeKit rated only its read-only MCP tools. The same reading gives ✓ here, but the mode is wider than that boundary |
| Cross-module sprawl | import-linter blocks undeclared edges, reach-ins, cycles and undeclared modules; semgrep blocks dynamic imports; `impact` shows blast radius. One module exists today, so the proof is in fixtures | ✓ | Y | `imports` 00, 02, 03, 04, 05a, 06; `security` 04g; `AGENTS.md` "When to stop and ask the developer" #1 | ✓ → ✓. Stronger: the dynamic-import rule closes the path an import graph cannot see |
| Untracked side effects | A required ritual reads the real store after two saves, and its report is mandatory. The base repo reports N/A, and no stage runs it | ◐ | Y | `AGENTS.md` "Pre-merge verification" ritual 2; `deploy` 00f; `ORCHESTRATOR.md` step t.2; `src/MODULES-README.md` "Speed and isolation" | ◐ → ◐. Stronger: ForgeKit's row says not added. The ritual has five required items |
| Destructive ops (`rm -rf`, force-push) | A vendor-neutral list requires human approval. Through the runner, an autonomous landing is capped in size and kept off protected paths, and `halt` stops runner-started agents; a raw `rm` or `git` outside the runner is still bounded by nothing in the repo | ◐ | Y | `AGENTS.md` "Tool-permission preamble"; ADR-0056; `guard` 08a-08c; `agent-run` 77j, 77m | — → ◐. ForgeKit left it to one vendor's permission model, unrated |
| MCP supply chain compromise | The equivalent surface is the graph tool: one exact-pinned package with a sha512 lock and no scripts, checked on every call, with no network. It sits outside `audit` | ✓ | Y | `graph` 00c, 00d, 05c, 06a-06f, 13c; ADR-0015 | ◐ → ✓. Stronger: a lock with a hash and a per-call version check, against ForgeKit's locked versions and review |
| Schema mismatches | The wrapper refuses empty or unrecognised output, and `context-stats` readers fail on an unknown format. There is no typed schema | ◐ | Y | `graph` 03l-03n, 05d; ADR-0020; ADR-0015 section 5 | ✓ → ◐. Weaker: the check recognises an answer's shape, without MCP's `outputSchema` |

## 3. Reasoning / Planning

| Mode | Mitigation | Coverage | Added | Evidence | Against ForgeKit |
|---|---|---|---|---|---|
| Sycophancy | Several LLMs plan independently, the Orchestrator compares them and tags false claims, and only the human accepts an ADR, by hand or through a signed accept's bookkeeping commit (ADR-0030). Nothing blocks a flattering plan | ◐ | Y | `ORCHESTRATOR.md` steps 5-10.1; `ledger/README.md` (`errors: N`); `AGENTS.md` "When to stop and ask the developer" | ✗ → ◐. Stronger: independent plans are compared in every session |
| Goal drift (in-task) | Every artifact must be named in the ROADMAP, plans carry an Artifact Table, and the diff is reviewed for scope. No stage checks scope | ◐ | Y | `ORCHESTRATOR.md` steps 3, 4e, 14, 16 x; `AGENTS.md` "Context discipline" 4, 5 | ◐ → ◐. Stronger: the steps are mandatory |
| Mode collapse | Semgrep shape rules bind a module root's surface, its name and test doubles; several planners add variety | ◐ | Y | `security` 04k, 04o, 04q; ADR-0019; `ORCHESTRATOR.md` step 5 | ◐ → ◐. Weaker on class shape: no PHPArkitect equivalent, because the base repo has no classes (ADR-0019) |
| Reward hacking / spec gaming | Suppressions are inert, the coverage floor only rises, make's flags cannot pass a failing chain, and CI runs the chain again. A skipped or deleted test passes unless coverage falls | ◐ | Y | `AGENTS.md` "Context discipline" 6; `test` 05a-05c, 08; `types` 07; `cs` 07; `security` 06a, 06e; `hook` 08, 09; `.github/workflows/verify.yml`; `tools/prism/pytest.ini` (no skip rule) | ◐ → ◐. Stronger on suppressions. Missing: ForgeKit's review trigger on deleted or skipped tests has no gate here |
| Positional bias | The instruction budget limits what precedes a task, and sessions stay short and single-feature. Nothing measures the bias | ◐ | Y | rule 10a; `AGENTS.md` "Context discipline" 3-5; ADR-0021 "Codex's silent cap" | ◐ → ◐. Stronger: the budget blocks a commit |

## 4. Verification / Output

| Mode | Mitigation | Coverage | Added | Evidence | Against ForgeKit |
|---|---|---|---|---|---|
| Silent regression | Pre-commit pytest with warnings as errors and a coverage floor of 99.7% on 5 tests. Semantic bugs pass, so the rituals exist | ◐ | Y | `test` 02, 03a-03d; `tools/prism/coverage-floor`; `AGENTS.md` "Pre-merge verification" | ◐ → ◐. No measured difference |
| Test gaming | Specced test doubles, inert coverage pragmas and strict xfail. No mutation testing (section 8) | ◐ | Y | `security` 04q; `test` 08, 09; ADR-0019 | ◐ → ◐. Landed here, where ForgeKit's row says not added. Weaker: no equivalent of Infection's planned MSI of 70% |
| Security regressions | bandit (75 tests, with path-scoped exemptions only) and semgrep block known patterns with no baseline and inert inline suppressions; gitleaks and pip-audit block secrets and advisories. Logic flaws pass, and the application standard is a downstream's choice | ◐ | Y | `security` 03a-03c, 03f, 04a, 04c, 04e, 06a, 06e, 06i; `secrets` 04a-04f; `docs/GATES.md`; `README.md` "Security Baseline" | ◐ → ◐. Stronger: every stage has landed, with no baseline or inline suppression. The rating stays partial because logic flaws still pass. Not carried: ForgeKit's ASVS L2 tests |
| Info leakage in errors | Gate output is redacted or masked. No rule covers an application's error output | ✗ | N | `docs/GATES.md` (`secrets`); `deploy` 10a; `tools/prism/semgrep-security.yaml` (three rules, none on this) | ◐ → ✗. Weaker: ForgeKit names a PHPStan rule. A downstream that serves errors needs its own |
| Buggy validators | 15 self-tests with non-vacuous companions, on every stage but `markdown`. They run on demand, and a load-related flake is open (ROADMAP Session 1.30) | ◐ | Y | `docs/GATES.md` "Gate catalogue"; `security` 04j, 06x4; `imports` 05b; `test` 05a | ◐ → ◐. Stronger: landed, where ForgeKit's row says not added |
| Improper output handling (OWASP LLM05) | No UI, and the `e2e` stage fails if one appears. bandit's template checks and the shell rule apply if a downstream adds output | ◐ | Y | `e2e` 17a; `tools/prism/e2e.toml`; `tools/prism/security-check.py` (B701-B704); `security` 04a | ◐ → ◐. Landed here. Twig's autoescape and ForgeKit's ADR-0020 have no counterpart |

## 5. Long-horizon / Coherence

| Mode | Mitigation | Coverage | Added | Evidence | Against ForgeKit |
|---|---|---|---|---|---|
| Iterative code rot (SlopCodeBench) | Strict types, lint and a mandatory diff review. No complexity metric or mutation score | ◐ | Y | `tools/prism/mypy.ini`; `tools/prism/ruff.toml`; `ORCHESTRATOR.md` step 16 | ◐ → ◐. Landed here. Weaker: no Infection equivalent |
| Cross-session amnesia | ADRs as plain files with `governs:`; status, index and numbering are gated, and an accepted ADR must govern a real module | ✓ | Y | `readme-sections` 15, 18, 19, 22a; rule 8h (`structure` 71); `AGENTS.md` "How to navigate the codebase" | ✓ → ✓. Adapted: no ADR MCP. Stronger: rule 8h and the numbering checks are additions |
| Behavioral drift | No runtime telemetry. `make context-stats` measures only first-turn load | none | N | None: `PRISM.md` "Deferred to later" lists session-wide telemetry as not built | ✗ → none. Same gap; ForgeKit also left it out of scope |
| Loss of historical context | 249 lines across the tools, `src/` and `tests/` cite an ADR, though nothing requires one. An ADR cannot be deleted without failing the numbering check | ◐ | Y | `readme-sections` 18, 19; rule 9 (exempts ADRs and the ledger) | ◐ → ◐. Stronger: deleting an ADR blocks |
| Version drift | Every stage fails on a wrong tool version, a stale lock blocks, and new dependencies must be two weeks old. Node has only a floor, deep npm dependencies float, and nothing reports staleness | ◐ | Y | `test` 11b; `imports` 08; `graph` 05c; `docs/GATES.md` (`audit`); `pyproject.toml` (`exclude-newer`); ADR-0003 "Consequences"; ADR-0017 | — → ◐. Stronger: ForgeKit left it unrated |

## 6. Domain (Python / sample package / security)

| Mode | Mitigation | Coverage | Added | Evidence | Against ForgeKit |
|---|---|---|---|---|---|
| Framework misuse | N/A: the base repo mandates no framework; a downstream records its choice in an ADR | N/A | — | `README.md` "Language" | ◐ → N/A. Symfony has no counterpart here |
| Migration safety | N/A: the base repo has no database or migrations | N/A | — | `AGENTS.md` "Pre-merge verification" ritual 2 (the base repo's N/A) | ◐ → N/A |
| Authz regressions | N/A: the base repo has no authorization code | N/A | — | `README.md` opening ("no application domain"); ADR-0001 | ◐ → N/A |
| Audit log drift | N/A: the base repo writes no audit log | N/A | — | `AGENTS.md` "Pre-merge verification" ritual 2 (the base repo's N/A) | ◐ → N/A |
| ASVS L2 baseline drift | N/A: the base repo mandates only the automated gates, and a downstream sets its own standard | N/A | — | `README.md` "Security Baseline" | ◐ → N/A. ForgeKit's ADR-0014 has no counterpart |
| Password / credential handling | Credentials in code and prose block, and a deploy step's values are masked. The base repo has no password code, so no boundary binds password operations | ◐ | Y | `secrets` 04a-04f; `tools/prism/security-check.py` (B105-B107, B324); `deploy` 10a; `docs/GATES.md` "Deploy declaration" | ✓ → ◐. Stronger on credentials in prose (ROADMAP Session 1.10). Weaker: ForgeKit's Deptrac boundary has no module to bind here |
| Output encoding bypass | N/A: the base repo renders no templates, and the `e2e` stage fails if a template appears | N/A | — | `e2e` 17a; `tools/prism/security-check.py` (B701-B704) | ◐ → N/A. Twig's `raw` filter has no counterpart |

## 7. Operational / Supply-chain / Compliance

| Mode | Mitigation | Coverage | Added | Evidence | Against ForgeKit |
|---|---|---|---|---|---|
| MCP server supply chain | Read here as the whole tool stack: Python is locked and audited, and tools are pinned. Deep npm dependencies float and sit outside `audit`, and no periodic audit exists | ◐ | Y | `docs/GATES.md` (`audit`); `INSTALL.md`; ADR-0009; `graph` 00d; ADR-0003 "Consequences" | ◐ → ◐. Stronger for Python. Missing: ForgeKit's quarterly audit |
| Unbounded consumption (OWASP LLM10) | First-turn load is reported with no target or alert. The runner's guard caps agents and wall time per session, autonomous run and rolling day, from a host-wide journal outside the checkout, with a kill switch and signed resume. It caps no spend (ADR-0064): how much usage an account has left is the human's to watch, and the Orchestrator's own model use is bounded only by its vendor | ◐ | Y | ADR-0020 section "Decision"; rule 10a; ADR-0056; ADR-0064; `guard` 04a-04g, 09a-09c; `agent-run` 77e, 77g | ◐ → ◐. Level: ForgeKit lists per-session budgets and alerts; the guard has agent and time limits and refusals, no dollar budget and no alerts |
| AI-generated code copyright/IP | No control. Rule 8k checks only this repo's own license | none | N | None for this mode | ✗ → none. Same gap |
| License contamination | Each tool's license is confirmed at adoption, which ruled out GitNexus. No dependency license scan runs | ✗ | Y | `PRISM.md` "Adoption stack"; ADR-0015 "Context" | ✗ → ✗. Stronger: one real rejection on record. Still missing: a periodic audit |
| Vendor lock-in / model deprecation | The graph is a CLI, `context-stats` has per-agent readers, and several LLMs plan each session. `ORCHESTRATOR.md` names its tools by capability, with examples. OpenCode has no `context-stats` reader, and Gemini CLI and Cursor are unmeasured | ◐ | Y | `PRISM.md` "Multi-vendor by design"; `INSTALL.md` "The agent"; `context-stats` 14c; ADR-0021 "What auto-loads, per agent"; `ORCHESTRATOR.md` step 5 | ◐ → ◐. Stronger: step 5 acts as the alternate-model test ForgeKit lists as periodic |
| No observability on agent decisions | The ledger format records model, effort and tags, but the committed ledger holds only its title. Nothing records graph queries | ✗ | N | `ledger/README.md`; `ledger/<repo>.md`; ADR-0020 | ◐ → ✗. Weaker: no equivalent of ForgeKit's planned `var/prism-trace/` |
| Regulatory compliance (EU AI Act) | No control, and a search of the tracked files finds no mention | none | N | None | ✗ → none. Same gap; a downstream distributing in the EU takes it up |

## 8. Scaling past ForgeKit's ~50K LoC estimate (future structure work)

This section and the next are the list of future work. ForgeKit expected these structures to start to hurt past about 50K LoC, from a codebase of about 5K. Its thresholds are estimates and are kept here as such. This repo holds 20 lines of Python under `src/`, 50 under `tests/` and 20,318 lines of gate tooling under `tools/prism/`, so line counts say little until a downstream adds code. Track the metrics in the next section to know when each becomes necessary, and don't pre-build them.

| Future structure | Triggered by | One-line description |
|---|---|---|
| Multi-agent orchestration | Plan-iteration count rises past 4-5 per feature (not tracked yet) | Separate agents for planner, implementer, reviewer and tester, with cheaper models for read-heavy phases. `ORCHESTRATOR.md` already separates planners and reviewer by hand |
| Hierarchical AGENTS.md | Module count past 20 (now 1) | Per-domain `AGENTS.md` files, so agents load only their area's governance. This needs a decision first: rule 10a counts every `AGENTS.md` at any depth against one budget |
| Test parallelization | pytest runtime past 30s (now 0.02s) | A parallel runner such as pytest-xdist, and CI jobs for module subsets. A new dependency, so it stops for approval |
| ADR taxonomy / tagged index | ADR count past 100 (now 21) | Indexed lookup ("show me all active auth ADRs") plus an obsolete-ADR detector, built on `governs:` |
| Cost-weighted impact analysis | Cross-module changes become a weekly occurrence (one module today) | A cost estimate and a cheaper split before code is written. It needs session-cost data this repo does not collect |
| Behavioral test harness (mutation testing) | Test count past 1000 (now 5) | A Python counterpart to Infection, to catch vacuous tests. The tool is not chosen, so research comes first (`PRISM.md` standing instruction 1) |
| Production observability tie-in | First post-deploy incident the gates didn't catch (the base repo deploys nothing) | Error tracking that feeds a postmortem cadence, so the agent learns from production. Free tools only (`PRISM.md` standing instruction 2) |
| Dependency upgrade automation | More than 5 stale `uv.lock` dependencies at any one time (not measured) | Renovate or Dependabot. `audit` blocks advisories, but nothing reports staleness |

## 9. Health metrics (leading indicators, future work)

Don't wait for failures. A one-shot report of these metrics is future work: ForgeKit's `composer prism:health` has no equivalent here, and no `make health` target exists. ForgeKit rates such a report useful past 10K LoC and mandatory past 25K. Until one exists, read each source by hand after every 3-4 features or weekly. When two trends move together (for example, orient-phase load and plan-iteration count both climbing), the wall is approaching, so investigate before failures happen.

**Healthy now** was measured on 2026-11-04. Wall signs are ForgeKit's estimates unless the row says otherwise.

| Metric | Source today | Healthy now | Wall sign |
|---|---|---|---|
| Cost per feature | Not collected (`PRISM.md` "Deferred to later") | Not measured | None chosen; ForgeKit's dollar figures are not carried |
| Orient-phase tokens | `make context-stats TREND=1`, which measures first-turn load | Claude Code: median 59,684, range 50,495-63,166, 27 sessions. Codex: 22,372, one session | None chosen (ADR-0020); ForgeKit's figures are not carried (ADR-0021 section 5) |
| Test runtime | pytest output in `make test` | 0.02s for 5 tests | Past 30s (gate friction starts) |
| Plan-iteration count per feature | Not tracked | Not measured | 4-5 rounds (agent plans getting fuzzy) |
| Postmortem findings per feature | Not tracked; the ledger's `errors: N` tag is the nearest record | Not measured | 2-3 (gates missing categories) |
| Module count | `ls src/*/__init__.py \| wc -l` | 1 | At 20, split `AGENTS.md`; at 30, mandatory |
| ADR count | `ls docs/adr/[0-9]*.md \| wc -l` | 21 | At 50, grep-based lookup slows; at 100, a tagged index is needed |
| AGENTS.md size | `wc -c AGENTS.md` | 14,820 bytes (140 lines) | Rule 10a fails above 16,384 bytes in total. This one is enforced (ADR-0021) |
| PHPArkitect baseline size | N/A: no PHPArkitect equivalent and no baseline (ADR-0019) | N/A | N/A |
