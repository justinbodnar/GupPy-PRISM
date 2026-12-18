---
id: "0016"
title: "Project identity and name agreement"
status: accepted
date: 2026-11-03
deciders: [Justin Bodnar]
governs: [all]
notes: "Extends ADR-0003 (the structure gate gains rules 8 and 9) and ADR-0015 (rule 7 and the wrapper's --repo check are unchanged; rule 8 ties the folder they read to the origin remote and to project.toml)."
---

# ADR-0016: Project identity and name agreement

- **Status:** Accepted
- **Date:** 2026-11-03
- **Deciders:** Justin Bodnar

## Context

`docs/ROADMAP.md` Session 1.16 (line 23) asks whether names in the starter files can be general or variable, so that a downstream project or another dev machine needs fewer edits. Line 5 requires a comparison against the ForgeKit counterpart (commit 8ba48d5): `check-structure.sh` rule 7 and the ledger's origin-basename rule.

**Measured on 2026-11-03**, by `git grep` at 292b760 across the 78 tracked files: 366 occurrences of a repo, package, host, path, account or profile name, in 50 files.

| Class | Occurrences | What it is |
|---|---|---|
| Derivable, or needing no value | 70 | Prose, first-line comments, temp prefixes, `--repo`, fixtures |
| Per-machine or per-person | 38 | Hosts, checkouts, the maintainer, the Chrome profile |
| The sample module's name | 42 | `src/guppy/`, `tests/guppy/`, its contract, examples |
| History | 208 | ADR files, the ROADMAP, the ledger file |
| Out of the session's first scope | 8 | `docs/adr/README.md`, `ledger/README.md` |

Email addresses and the GitHub account had 0 occurrences. `ForgeKit` (237 lines in 33 files) is provenance, not this project's identity, and is not counted.

**No script reads a host.** All 38 per-machine occurrences are in docs, comments or a fixture.

**A rename rehearsal on that tree, in an in-memory sandbox,** showed what the existing gates see:

- A new clone with a new folder and origin and no edits fails only `structure`, on rule 7. The other 10 stages pass.
- A blanket `sed` of the repo name touches 21 files.
- With the module fully renamed and stale names left in 15 files, every stage passes except `audit`, which fails on the lock.
- ADR-0001, still `accepted` and `governs: [guppy]` with `src/guppy` gone, fails nothing.

So a half-done rename of names was invisible.

Other measurements from the rehearsal:

- `uv lock --offline` fails after a root package rename (`bandit was not found in the cache`). Online `uv lock` exits 0, moves no pinned package's version, and changes 32 lines as the root block takes its sorted place. A one-line `sed` of `uv.lock` passes `uv lock --check --offline` but leaves the root out of order.
- In a moved folder, `.venv/bin/mypy` fails with `bad interpreter`, while `ruff`, an ELF binary, still runs.
- The wrapper exits 2 on the old `--repo`, exits 3 on the new one with a copied index, and answers after `make graph-refresh`.
- `actions/checkout` at the SHA `verify.yml` pins runs `git.remoteAdd('origin', repositoryUrl)` whatever `persist-credentials` says (`git-source-provider.ts` line 131).

## Decision

### 1. One file holds the names and hosts

`tools/prism/project.toml` holds `repo`, `maintainer`, `dev_host`, `dev_checkout`, `orchestrator_host`, `orchestrator_checkout`, `chrome_profile` and `inherited_names`. It is committed, so nothing secret goes in it.

It is a flat subset of TOML, full-line comments and `key = "value"` or `key = 'value'` lines, so `tools/prism/check-structure.sh` reads it without a parser. The structure self-test also loads the real file with `tomllib`.

| Value | Committed | Why |
|---|---|---|
| `repo`, hosts, checkouts | Yes | The Orchestrator's `ssh` and `git -C` commands need them, and `repo` is the check's source of truth |
| `maintainer` | Yes | The role that reviews and pushes, and `deciders:` on a new ADR. The name is already in every ADR |
| `chrome_profile` | Yes | `ORCHESTRATOR.md` step aa needs the label |
| Chrome device id | No | A per-machine UUID, useless elsewhere. Step z is N/A here. It stays in git history |
| Email, GitHub account | No | 0 occurrences; the account derives from `origin` |
| `ssh.exe`, `git.exe` paths | Literal in `ORCHESTRATOR.md` | Stock Windows paths that identify no person or machine |

Docs use role words ("the dev host"), and `<key>` placeholders in commands: `ORCHESTRATOR.md`, `PRISM.md` and `docs/DOWNSTREAM.md`. There is no render step, because the Orchestrator's laptop has no toolchain and a substitution by the reader needs none. A prompt never carries a placeholder (`ORCHESTRATOR.md` step 4), and one pasted verbatim is a bash syntax error, exit 2, never an answer.

### 2. Two literals stay on purpose

- **`--repo` in `AGENTS.md`.** The flag is an independent statement of which repository the caller means. Deriving it with `$(basename "$(git rev-parse --show-toplevel)")` passes the wrapper's first check by construction, so the check would test nothing. Rule 7 requires this literal, so a rename edits it once and the edit is checked. Rule 7 and the wrapper are unchanged.
- **The checkout path on `ORCHESTRATOR.md` line 7.** The Orchestrator needs it to find `project.toml` at all, and the file may reach it as pasted text. Rule 8g checks it against `project.toml`.

### 3. Rule 8: every name agrees

`tools/prism/check-structure.sh` lists every error in one run:

| Clause | What must hold |
|---|---|
| 8a | `project.toml` exists, every line parses, the key set is exact, with no duplicates or empty values; `repo` and the hosts use rule 7's character class |
| 8b | `repo` equals the folder's name |
| 8c | `repo` equals the origin remote's basename. No git root or no origin fails |
| 8d | `README.md` line 1 is `# <repo>` |
| 8e | `pyproject.toml` `[project] name` has the PEP 503 form of `repo` |
| 8f | `uv.lock`'s editable root package has that name |
| 8g | Both checkouts end in `repo`, and `ORCHESTRATOR.md` line 7 holds `orchestrator_checkout` |
| 8h | An accepted ADR governs only `all` or an existing module |
| 8i | `ledger/<repo>.md` exists |
| 8j | Every `<repo>`, `<maintainer>`, `<dev_*>`, `<orchestrator_*>` or `<chrome_*>` placeholder in `ORCHESTRATOR.md`, `PRISM.md` and `docs/DOWNSTREAM.md` is a real key |

The folder stays the identity, as in ADR-0015. Rule 8c closes the hole ADR-0015 named against origin alone: a copy still pointing at its template now blocks, and the ledger's origin-basename rule now has a check behind it.

### 4. Rule 9: no stray or stale name

Rule 9 scans `git ls-files -co --exclude-standard`, text files only.

- **The names:** `repo` and its PEP 503 form, both hosts, both checkouts, `chrome_profile`, each word of `maintainer`, and each `inherited_names` entry that is no longer true here (not a current value, not a module under `src/`). So when `src/guppy` goes, `guppy` becomes stale everywhere. A name that is also a module under `src/` is not scanned, because it cannot be told from the module: a project named for its package, as Session 2.01 plans, would otherwise flag its own module everywhere.
- **Matching:** whole word, fixed string, any case. A name of 3 characters or fewer matches its exact case only, because a short name matched in any case hits common words, such as Python's `io` module.
- **Not scanned:** ADR files, ledger files other than `ledger/README.md`, `docs/ROADMAP.md`, `LICENSE`, `project.toml` itself, and `src/` and `tests/` of a module named in `inherited_names` (the sample package).
- **Allowed, for the current repo name only, because rule 7 or 8 verifies each:** `README.md` line 1; the exact line `![<repo>](docs/<dist>-logo.png)` when that file exists; `pyproject.toml` `name` and `description`; the `uv.lock` root; `--repo <repo>` in the three rule-7 docs; the checkout path on `ORCHESTRATOR.md` line 7; and an ADR Index row, which is the ADR's own title. A stale name gets no allowance.

### 5. The rest

- Temp prefixes become `prism-*`, so no copy has to touch them.
- `docs/DOWNSTREAM.md` is the rename and new-machine checklist. It holds no real names, so it stays true in a copy.
- `.github/workflows/verify.yml` is unchanged. It names nothing, and the pinned checkout action sets the origin remote.
- `ORCHESTRATOR.md` L11 now names Windows OpenSSH's `ssh.exe`. Git for Windows' build cannot use the Windows ssh-agent (measured by the Orchestrator from its laptop).

### 6. Mapping against ForgeKit

| ForgeKit (8ba48d5) | GupPy | Note |
|---|---|---|
| `check-structure.sh` rule 7 | Adapted in ADR-0015; unchanged here | Stricter already: required in `AGENTS.md`, checked in 3 docs |
| Rule 7's identity, the folder's basename | Kept (rule 7, 8b) | |
| Rule 7's fix hint, `gitnexus analyze .` | Dropped | The docs are human-owned; no tool writes them |
| Ledger: `basename -s .git "$(git remote get-url origin)"` | Kept | Same derivation |
| The same rule, enforced | Added (rule 8c, 8i) | Stricter: ForgeKit never checks it |
| Ledger: inherited files are history | Kept | Rule 9 skips them |
| Host and path literals in `ORCHESTRATOR.md` | Dropped as literals, except line 7 | Stricter: ForgeKit hardcodes them unchecked |

## Consequences

- **A move edits one file, and a rename a short, checked list.** The rehearsal for this decision changed 19 paths through `docs/DOWNSTREAM.md`, 7 of them the moved module and its tests and one the regenerated `uv.lock`. Before this decision a blanket `sed` touched 21 files, and no check saw what it missed.
- **A half-done rename blocks the commit,** and `make structure` is its worklist.
- **Every doc must use role words or placeholders.** A host name typed into any non-history file fails the commit, including `docs/SETUP.md` (Session 1.18).
- **`LICENSE` is skipped in advance,** because Session 1.19's copyright line will hold the holder's name.
- **A copy with no origin remote cannot commit.** `git remote add origin` cures it. So does using a clone, which the coverage floor's ratchet needs anyway.
- **`inherited_names` is trusted.** Deleting the key fails rule 8a, but emptying a name out of it silently stops that name being stale. It is reviewed as an edit under `tools/prism/`.
- **Prose is unchecked.** `README.md` lines 5-9 describe the base repo and name nothing, so a copy can leave them stale. The checklist lists them.
- **A project whose name differs from its modules cannot use that name in prose,** outside the allowed positions: rule 9 reads it as a stray name. A project named for its package, as Session 2.01 plans, can. A downstream that wants otherwise changes the rule through an ADR.
- **A name that is a common word would false-positive.** A repo called `make` would flag every `make`. The rule fails closed, and the cure is a better name or a reviewed edit.
- **`ORCHESTRATOR.md` line numbers are now load-bearing for line 7,** in addition to the citations of L11.
- **CI's origin is read from the action's source, not a run log.** `gh` is not installed on the dev host, so the first push is the first real test of rule 8c in CI.
- **More Bash in a stage nothing lints.** ADR-0006 prefers Python for a cross-file join. The joins here stay small, `structure` has no `.venv` prerequisite today, and the self-test covers each clause.
- **Reconsider if:**
  - a script ever needs a host at run time, which would want a real reader;
  - a downstream needs a package name that is not the repo's PEP 503 form;
  - rule 9's false positives start costing more than the stale names they catch.

## Alternatives considered

- **Derive `--repo` in the documented command:** it makes the wrapper's first check pass by construction, and from a subdirectory it names the wrong folder.
- **Placeholders for every `--repo`, including `AGENTS.md`:** rule 7 requires a literal there, and removing that would weaken it.
- **A placeholder on `ORCHESTRATOR.md` line 7:** the Orchestrator could not find `project.toml` from pasted text without asking the human each session.
- **Keep the literals and rely on rule 7:** it reads one flag, so it passed with stale names in 15 files.
- **Have the wrapper read `project.toml`:** a second path to a question the folder already answers.
- **A gitignored per-machine file:** the Orchestrator's checkout would not have the dev host's copy, and a clone would start with none.
- **A render step:** it needs a toolchain on a laptop that has none.
- **A Python checker:** a new artifact and a `.venv` prerequisite for a stage that has none.
- **Keep the Chrome device id in `project.toml`:** the loop does not use it here, and it means nothing on another machine.
- **A one-time rename script:** it would hide the list of edits instead of checking them, and it would be custom code for an operation run once per project.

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

- **ForgeKit-PRISM commit 8ba48d5:** `.github/scripts/check-structure.sh` rule 7, `ledger/README.md`, `ORCHESTRATOR.md`.
- `docs/ROADMAP.md` lines 5 and 23 (Session 1.16); line 37 (Session 2.01, the first user of the checklist).
- **actions/checkout** at 3d3c42e5aac5ba805825da76410c181273ba90b1: `src/git-source-provider.ts`, `src/url-helper.ts`.
- [PEP 503](https://peps.python.org/pep-0503/): name normalization.
- **Related ADRs:** [ADR-0001](0001-guppy-sample-package.md), [ADR-0003](0003-structure-and-markdown-gates.md), [ADR-0006](0006-readme-sections-doc-structure-gate.md), [ADR-0015](0015-code-graph-tool-and-fail-closed-query-wrapper.md).
- **This change's files:** `tools/prism/project.toml`, `tools/prism/check-structure.sh`, `tools/prism/structure-gate-test.sh`, `docs/DOWNSTREAM.md`, and the naming edits in `ORCHESTRATOR.md`, `AGENTS.md`, `README.md`, `PRISM.md`, `Makefile`, `.githooks/pre-commit`, `pyproject.toml`, `src/MODULES-README.md`, `docs/adr/README.md`, `ledger/README.md` and `tools/prism/`.

## Corrections

**2026-11-06, Session 1.39 (`docs/ROADMAP.md` L46, [ADR-0027](0027-orchestrator-loop-and-self-test-selection.md)).** The Orchestrator now runs in the checkout on the dev host, so `orchestrator_host` and `orchestrator_checkout` left `tools/prism/project.toml`. What that changes above:

- **Section 1:** those two keys are gone. "The Orchestrator's `ssh` and `git -C` commands need them" no longer holds, and no doc holds a `ssh.exe` or `git.exe` path. "There is no render step, because the Orchestrator's laptop has no toolchain" no longer gives the reason, though there is still no render step.
- **Section 2:** one literal stays, `--repo` in `AGENTS.md`. The checkout path on `ORCHESTRATOR.md` line 7 is gone, and that file's lines are no longer cited by number.
- **Section 3:** rule 8a checks seven keys. Rule 8g is `dev_checkout` ends in `repo`. Rule 8j is unchanged, so a stale `<orchestrator_host>` now blocks as no key. Rule 6 now requires `ORCHESTRATOR.md`, because 8g was what blocked a copy without one.
- **Section 4:** rule 9 scans one host and one checkout, and the allowance for line 7 is gone. The laptop's name stays in `inherited_names`, so rule 9 keeps scanning for it.
- **Section 5:** `ORCHESTRATOR.md` L11's `ssh.exe` note is gone with the step.
- **Rule 10d** of ADR-0021, which this ADR's rule 8 sits beside, now exempts `docs/ROADMAP.md`, which is optional: `request.md` is the scope source where no item applies.
