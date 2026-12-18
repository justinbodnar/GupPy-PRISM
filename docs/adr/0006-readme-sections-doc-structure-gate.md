---
id: "0006"
title: "Readme-sections doc-structure gate"
status: accepted
date: 2026-11-02
deciders: [Justin Bodnar]
governs: [all]
---

# ADR-0006: Readme-sections doc-structure gate

- **Status:** Accepted
- **Date:** 2026-11-02
- **Deciders:** Justin Bodnar

## Context

`docs/ROADMAP.md` Session 1.13 (line 20) wires the `readme-sections` stage of `make verify` as a custom doc-structure check. It covers two areas:

- **Module READMEs.** The four H2 sections that `AGENTS.md` "Module README discipline" and the template's AI assistant note forbid in a module README: `Allowed Module Interface`, `Allowed Dependencies`, `Known Callers`, `Subscribed Events`.
- **`docs/adr/`.**
  - Every ADR's front-matter status matches its body Status line and its `docs/adr/README.md` Index row.
  - Every ADR file has exactly one Index row, and every row points to a real file.
  - The numbering is sequential, with no gaps or reuse.

Line 5 requires a comparison against the ForgeKit counterpart (commit 8ba48d5) and a CLI self-test proving the gate blocks bad input.

ADR status drift has already slipped past every gate twice. A read-only replay of every commit that touched `docs/adr/` found both slips:

- **`baaba43`:** ADR-0001's Index row said `Proposed` while its front-matter said `accepted` and its body said `Accepted`. Fixed in `f6ea9a0`.
- **`abc4ab6`:** ADR-0005's Index row said `Aed`. Fixed in `410ee3a`.

ForgeKit's counterpart is three files:

- **`tools/prism/readme-sections-check.php`:**
  - an exact `rtrim` line match for the four headers in `src/*/README.md`;
  - an actionable hint per header;
  - it fails when no README is found, and silently skips unreadable files;
  - it is the first stage of `prism:verify`.
- **`tests/Docs/ReadmeSectionsCheckTest.php`:** four PHPUnit cases — one header flagged with its line and hint, a clean pass, all four headers in order, and the live READMEs clean.
- **`tests/Docs/AdrIndexCoverageTest.php`,** a PHPUnit meta-test that runs only in the test stage:
  - **File → row:** an ADR file counts as listed if its `(filename)` appears anywhere in the README.
  - **Status:** the first word of the Index status (up to a space or `(`) is compared case-insensitively with the front-matter status, so qualifier suffixes such as `Accepted (§4 partially superseded by ADR-0009)` pass.
  - **Orphans:** any `(NNNN-*.md)` link in the README must exist.
  - **Unparsable statuses** are skipped.
  - **Explicitly not checked:** content quality, Index titles, and whether the body status matches the front-matter.

Its Status vocabulary (`docs/adr/README.md` line 30: `Proposed`, `Accepted`, `Deprecated`, `Superseded by ADR-NNNN`) is identical to GupPy's.

PRISM.md standing instruction 3 forbids custom code unless no free tool exists and Justin has approved the custom build. The research, done on 2026-11-02:

- **adrs-core 0.13.0** (MIT OR Apache-2.0; the library behind the Rust `adrs` CLI) lints broken links, duplicate numbers, numbering gaps and missing fields. It compares no Index table with the files and no body Status line with the front-matter.
- **mdbook-lint's ADR007** checks only that a status is a recognised value, case-insensitively. It runs inside mdbook-lint.
- **docuchango** validates Docusaurus documentation.
- **markdownlint-cli2** accepts JavaScript `customRules`, which would still be custom code. They lint one file at a time and would change the `markdown` stage's configuration (ADR-0003).

No free tool performs the cross-file checks. The approval is ROADMAP line 20 ("custom doc-structure check", a human-edited line) and the approved Session 1.13 plan.

## Decision

### 1. The stage

- `make readme-sections` (chain position 4 of 11, unchanged) runs `tools/prism/readme-sections-check.py` with `.venv/bin/python -I -B`.
- **The checker:**
  - is stdlib-only Python, mode 100644, with no shebang;
  - is run from the repository root, with no flags;
  - reports every violation in one run and exits 1 if there is any.
- **Python rather than Bash:**
  - the check is a cross-file join plus number arithmetic;
  - the `cs` stage lints and formats Python, and nothing lints Bash;
  - the `imports` stage already runs stdlib Python with `.venv/bin/python -I` (ADR-0005).
- **Isolation and no writes:**
  - `-I` keeps the working directory, `PYTHONPATH` and the user site off `sys.path`, so nothing planted next to the checker can shadow the standard library;
  - `-B` writes no bytecode, so the stage never writes;
  - the checker lives outside `src/` and its hyphenated name is not importable.
- **Fail-closed:** a missing `.venv/bin/python` (installed by `make dev`) or a missing checker fails the stage. The checker's exit status is the stage's, so a crash fails it too. This is the same prerequisite as `cs` and `imports`, and CI already runs `make dev` before `make verify`.

### 2. Module READMEs

For every `src/*/README.md`:

- **What counts as an H2:** an ATX H2 (up to three leading spaces, optional closing `#`s) or a Setext H2 (text underlined with `-`).
- **Matching:** titles are compared case-insensitively with whitespace collapsed.
- **What fails:** a forbidden title, or no module README at all. An unreadable or non-UTF-8 README is also a violation.
- **Code fences:** the check does not track them, so ForgeKit's reach is kept.
- **Each violation prints:**
  - the file and line;
  - the canonical header, plus the text as written when it differs;
  - the ForgeKit hint, adapted:
    - `__all__` in `src/<module>/__init__.py`;
    - `tools/prism/importlinter.ini` and the `imports` stage;
    - the code-graph tool once Session 1.01 wires it (ripgrep until then);
    - `## Emitted Events` and the event ADR;
  - a fix line pointing load-bearing invariants to `## Hard Rules`.

### 3. ADR files, the Index, and numbering

An ADR file is any `docs/adr/*.md` except `README.md` and `template.md`. Each rule is one function in the checker's `RULES` tuple:

| Rule | Check |
|---|---|
| A1 | The file name matches `NNNN-kebab-case-title.md` (`^[0-9]{4}-[a-z0-9]+(-[a-z0-9]+)*\.md$`). A misnamed file fails rather than escaping every other rule. |
| A2 | Line 1 is `---`, and a closing `---` follows. Each top-level line is `key: value`; quotes and trailing `# comments` are stripped. `id` and `status` each appear exactly once. |
| A3 | The front-matter status is one of `proposed`, `accepted`, `deprecated`, `superseded`. The body and Index statuses match `Proposed`, `Accepted`, `Deprecated` or `Superseded by ADR-NNNN`, optionally followed by one parenthesised qualifier, `(…)`. |
| A4 | Exactly one body Status line, written `- **Status:** <value>` as in `template.md`. |
| A5 | The three statuses agree: the front-matter word, the body status and the Index status name one status, and `Superseded by ADR-NNNN` names the same NNNN in the body and the Index. That NNNN is another existing ADR. `superseded_by`, if present, equals that NNNN and appears only with `status: superseded`. Qualifier texts are free and need not match. |
| I1 | `docs/adr/README.md` has a `## Index` section whose table has the header `\| Number \| Title \| Status \|` and a separator. Every later row has three cells, the first being `[NNNN](NNNN-….md)`, with the link text equal to the target's number. |
| I2 | Every ADR file has an Index row. |
| I3 | Every Index row points to an ADR file. |
| I4 | No ADR file has more than one Index row. |
| N1 | The numbers run 0001 to N with no gap; 0000 is invalid. |
| N2 | No number is used by two files, and the front-matter `id` equals the file's number. |

When exactly one of the three status sources disagrees with the other two, the violation is reported at that source's file and line, and the fix names the value that would make it agree. For `abc4ab6` this is `docs/adr/README.md:57`, and the fix is to set the Index row to `Accepted`. Otherwise all three values are listed, with their locations.

### 4. Status vocabulary

| Front-matter `status:` | Body Status line and Index row |
|---|---|
| `proposed` | `Proposed` |
| `accepted` | `Accepted` |
| `deprecated` | `Deprecated` |
| `superseded` (`superseded_by: "NNNN"` optional) | `Superseded by ADR-NNNN` |

Either Title-case form may carry a qualifier: `Accepted (§3 superseded by ADR-0012)`. The words are matched exactly. A lowercase Index status fails, and so does a qualifier without parentheses, such as `Accepted but partial`.

### 5. Deliberately not checked

- ADR content and section quality.
- Titles: the Index title, the H1 and the front-matter `title`. ForgeKit's stance: Index titles are abridged.
- The number in the H1.
- The `governs`, `date` and `deciders` fields.
- The order of Index rows.
- `supersedes:` back-links.
- Qualifier texts.
- A number reused across git history. The check sees only the tree, but the gap rule already blocks deleting an ADR.
- Forbidden titles at H3 or below, or outside module READMEs.
- Markdown style, which belongs to the `markdown` stage.

### 6. Self-test

`tools/prism/readme-sections-gate-test.sh` runs on demand and is not chained into `make verify`. It runs the real recipe against throwaway fixtures, each holding a copy of the real checker and the real `template.md`. Every blocking case requires its rule's own `file:line` message.

**Cases that must block:**

- each forbidden H2, with its hint; all four in one run, in order;
- the lowercase, spaced, indented and Setext forms;
- a second module;
- each disagreement pair, including the `baaba43` and `abc4ab6` shapes;
- missing, orphan and duplicate rows, and a link-text mismatch;
- a gap, a reused number, and a mismatched `id`;
- six malformed front-matter forms;
- four unknown status values, including the unparenthesised qualifier that ForgeKit's first-word rule passes;
- a missing or duplicated body Status line;
- three misnamed files;
- four Index-structure faults;
- a `Superseded by` pointing at a missing ADR or at itself, and a mismatched `superseded_by`;
- no module README;
- fail-closed: no interpreter, no checker, a crashing checker.

**Cases that must pass:**

- a clean tree;
- H3s, and the forbidden titles outside module READMEs;
- qualifiers, `Superseded by ADR-NNNN`, `Deprecated`;
- `template.md` excluded (non-vacuous: it would be invalid if scanned).

**Also checked:**

- the stage never writes;
- the real-tree pass;
- the real worktree is unchanged;
- cleanup.

### 7. Mapping against ForgeKit

| ForgeKit (8ba48d5) | GupPy |
|---|---|
| Four forbidden headers with hints | Kept; hints adapted from gitnexus and deptrac to `__all__`, `importlinter.ini`, the code-graph tool (Session 1.01) and `## Emitted Events` |
| Exact `rtrim` match | Stricter: ATX and Setext H2, case, whitespace and closing-`#` variants |
| `src/*/README.md`; no README found fails | Kept |
| Unreadable README skipped | Stricter: a violation |
| First stage of `prism:verify` | Position 4 of 11, after secrets, structure and markdown (ADR-0003) |
| `ReadmeSectionsCheckTest` (4 cases) | Kept as self-test cases 01–06 and 37 |
| File → row: `(filename)` anywhere in the README | Stricter: a row of the `## Index` table, exactly one (duplicates fail) |
| Status: first word, case-insensitive | Stricter: exact vocabulary plus an optional parenthesised qualifier; the Superseded NNNN must match and exist |
| Qualifier suffixes allowed | Kept, in body and Index |
| Orphans: any `(NNNN-*.md)` link | Index rows only; the link text must equal the target's number |
| Unparsable status skipped | Stricter: malformed or unknown values fail |
| Glob `[0-9]{4}-*.md` | Stricter: any other `.md` in `docs/adr/` but README.md and template.md fails |
| Not checked: content, titles | Kept |
| Not checked: body vs front-matter | Stricter: checked |
| — | Added: numbering gaps and reuse, `id` = file number, `superseded_by` consistency |
| A PHPUnit test in the test stage | A `make verify` stage; it does not wait for the `test` stage (Session 1.09) |

## Consequences

- Every commit and CI run checks every module README and the whole ADR index.
- **ADR workflow:**
  - A new ADR ships its Index row in the same commit.
  - Changing a status (only the human flips `proposed` to `accepted`) means editing the front-matter, the body Status line and the Index row together; a partial flip fails the commit.
  - A deleted ADR leaves a gap and fails, which enforces "deprecate or supersede, never delete".
- The stage needs `.venv/bin/python`, so it needs `make dev`, as `cs` and `imports` do; `docs/SETUP.md` (Session 1.18) must say so. It needs neither uv nor the network.
- The forbidden-header list and hints live in the checker, an approval-gated file under `tools/prism/` (`AGENTS.md` "When to stop and ask the developer" #4). Changing the Status vocabulary means changing `docs/adr/README.md`, `template.md`, this ADR and the checker together.
- **Not covered by other gates:** `tools/prism/*.py` is outside the `types` (mypy) scope `AGENTS.md` names (`src/` and `tests/`). Sessions 1.08 and 1.12 decide whether their gates cover `tools/`.
- Measured cost on the dev host: `make readme-sections` takes about 0.04 s over the current tree.
- Reconsider if a maintained OSS tool gains Index-table and body-status checks, or if the ADR format moves away from MADR front-matter.

## Alternatives considered

- **Bash and awk:** a three-way cross-file join in awk is hard to review, and no gate lints Bash.
- **A pytest meta-test, as ForgeKit does:** the `test` stage is unwired until Session 1.09, `tests/` holds module tests, and a doc check would wait behind the slower stages.
- **markdownlint-cli2 `customRules`:** custom JavaScript all the same, per-file only, and it would change the `markdown` stage's configuration.
- **adrs/adrs-core, mdbook-lint ADR007, docuchango:** each checks part of the problem (numbering or status values) but none checks the Index table or the body Status line, and each adds a toolchain.
- **System `python3`:** a second interpreter path next to the locked `.venv/bin/python` that `imports` already uses.
- **Folding the check into `tools/prism/check-structure.sh`:** Bash, and a different concern (repo layout, ADR-0003).
- **Fence-aware heading parsing:** wrapping a section in a code fence would then slip past; ForgeKit is not fence-aware either.
- **ForgeKit's case-insensitive first-word status compare:** it passes `Accepted but partial` and `accepted` in the Index.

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

- ForgeKit-PRISM commit 8ba48d5: `tools/prism/readme-sections-check.php`, `tests/Docs/ReadmeSectionsCheckTest.php`, `tests/Docs/AdrIndexCoverageTest.php`, `docs/adr/README.md`, `composer.json` (`prism:readme-sections`, `prism:verify`).
- `docs/ROADMAP.md` lines 5 and 20 (Session 1.13); Sessions 1.01, 1.08, 1.09, 1.12 and 1.18.
- GupPy commits `baaba43`, `f6ea9a0`, `abc4ab6` and `410ee3a` (the two status slips and their fixes).
- [adrs-core](https://docs.rs/adrs-core) 0.13.0; [mdbook-lint ADR007](https://docs.rs/crate/mdbook-lint-rulesets/0.16.1/source/src/adr/adr007.rs); [docuchango](https://github.com/jrepp/docuchango); markdownlint `customRules`.
- [ADR-0002](0002-module-conventions.md): Module conventions.
- [ADR-0003](0003-structure-and-markdown-gates.md): Structure and Markdown gates.
- [ADR-0004](0004-ruff-code-style-gate-and-uv-dev-tools.md): Ruff code-style gate and uv dev-tool install model.
- [ADR-0005](0005-import-linter-module-boundary-gate.md): Import-linter module-boundary gate.
- `tools/prism/readme-sections-check.py`, `tools/prism/readme-sections-gate-test.sh`, `Makefile` (`readme-sections`), [`src/MODULES-README.md`](../../src/MODULES-README.md), `AGENTS.md`.
