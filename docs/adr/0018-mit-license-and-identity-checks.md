---
id: "0018"
title: "MIT license and license identity checks"
status: accepted
date: 2026-11-04
deciders: [Justin Bodnar]
governs: [all]
notes: "Extends ADR-0003 (LICENSE joins rule 6, as that ADR promised) and ADR-0016 (rule 8 gains clauses 8k and 8l, rule 9 gains the holder's name and one credit-line allowance, and project.toml gains copyright_holder)."
---

# ADR-0018: MIT license and license identity checks

- **Status:** Accepted
- **Date:** 2026-11-04
- **Deciders:** Justin Bodnar

## Context

`docs/ROADMAP.md` Session 1.19 (line 26) asks for a `LICENSE`, and line 5 requires a comparison against the ForgeKit counterpart (commit fce1c5f). The human chose the MIT License, held by Red Square Studios LLC, with a `README.md` credit naming the creator.

ForgeKit's `LICENSE` is proprietary: it grants nothing, and allows use only under "a separate written agreement signed by the copyright holder". GupPy differs on purpose, for two reasons:

- GupPy exists to be copied (`README.md` line 5). Under ForgeKit's terms every downstream copy would need its own signed agreement.
- The project is released openly and permissively to maximize adoption. Any value is expected from expertise, not license sales.

**Measured on 2026-11-04 on the dev host.**

The text comes from SPDX `license-list-data` v3.29.0, `text/MIT.txt`, sha256 `b05785f9f18e6716bab63424b11454513b9943a222595b70411009202fc592b5`. SPDX lists `MIT` as OSI-approved and not deprecated, and its template marks the notice line as a variable. GitHub's own template has the same words wrapped differently, so it is a different byte stream.

GitHub identifies a license with the Licensee gem. Licensee 10.1.0's matchers gave:

| `LICENSE` | Result |
|---|---|
| The SPDX text with the holder's notice | MIT, exact, confidence 100 |
| The same with a second notice line | MIT, exact, confidence 100 |
| One phrase changed (`free of charge` to `for a fee`) | MIT, dice, confidence 98.38 |
| No copyright line | MIT, exact, confidence 100 |
| CRLF line ends | MIT, exact, confidence 100 |
| The notice-retention condition removed | NOASSERTION |
| ForgeKit's license | NOASSERTION |

So detection cannot be the check: a reworded license still reports MIT, and so does one with no notice. This was measured with the gem locally. The repository is private, so GitHub's own display is untested until a push.

`license = "MIT"` in `pyproject.toml` (PEP 639) leaves `uv.lock` unchanged: `uv lock --check` passes online and offline, and `uv lock` gives a 0-line diff. It does break the declared build floor:

| Build of the root package | Result |
|---|---|
| With the field, setuptools 68.0.0 | Fails: `project.license must be valid exactly by one definition` |
| With the field, setuptools 77.0.2 | Fails |
| With the field, setuptools 77.0.3 | Builds: `License-Expression: MIT`, `License-File: LICENSE`, one file under `dist-info/licenses/` |
| Without the field, setuptools 68.0.0 | Builds |

No gate builds the root package (`make dev` passes `--no-install-project`), so no gate would have caught this.

**Third-party notices: none needed.** Of the 85 tracked files, none has a vendored shape (`vendor`, `third_party`, `node_modules`, `.min.js`, archives, binaries, another `LICENSE`, `NOTICE` or `COPYING`). Outside history and lockfiles, copyright or license wording appeared only in one comment in `check-structure.sh`. `uv.lock` and `tools/prism/graph-tool/package-lock.json` hold names and hashes, and `.venv` and `node_modules` are gitignored, so dev tools are not redistributed.

## Decision

### 1. The license

`LICENSE` is the SPDX file with line 3 replaced by the notice, sha256 `152787e78236d5d61388f558028f769e5119696e6e0588476eeaf278db99e5ac`. The year is the commit's. `[build-system] requires` rises to `setuptools>=77.0.3`, the lowest version measured to build the field.

### 2. Where each fact lives

| Fact | Home | Checked by |
|---|---|---|
| Which license | `pyproject.toml` `[project] license` | 8k against `LICENSE`, 8l against `README.md` |
| Who holds it | `tools/prism/project.toml` `copyright_holder` | 8k against `LICENSE`, rule 9 everywhere else |
| The text | `LICENSE` | 8k, by sha256 when the field says MIT |

### 3. The checks

`LICENSE` joins rule 6's required files. `tools/prism/check-structure.sh` gains:

| Clause | What must hold |
|---|---|
| 8a | `copyright_holder` is a required key, like the others |
| 8j | A `<copyright_*>` placeholder in the docs is a real key |
| 8k | `pyproject.toml` has `[project] license = "<expression>"`. `LICENSE` has a line `Copyright (c) YYYY[-YYYY] <holder>`, compared as a fixed string. With the notice block removed (the run of notice lines from line 3, and only that run), a field of `MIT` requires the SPDX text's hash and a final newline, and any other field requires a different hash |
| 8l | `README.md` has the line ``License: <field>. See [`LICENSE`](LICENSE).`` and has the line `Created by <maintainer>.` exactly once |
| 9 | The holder's full name is scanned, with no allowance. `Created by <maintainer>.`, as a whole line in `README.md`, is the only position allowed for a person's name. `LICENSE` stays unscanned, as ADR-0016 set out |

### 4. Downstream

A copy keeps MIT and the existing notice by default, because MIT requires the notice "in all copies or substantial portions". `docs/DOWNSTREAM.md` gives three paths: change nothing; add its own notice under the existing one and set `copyright_holder`; or change the license, keeping the base's notice and text below its own terms. The checks follow the field and the key, and all three paths were rehearsed.

### 5. Mapping against ForgeKit

| ForgeKit (fce1c5f) | GupPy | Note |
|---|---|---|
| `LICENSE` at the root | Kept | Same place and name |
| Rule 6 requires `LICENSE` | Kept | ADR-0003 deferred this to here |
| Proprietary terms and the signed-agreement clause | Dropped | Deliberate; see Context |
| Warranty disclaimer | Adapted | MIT's own wording |
| `Copyright (c) 2026` and the holder's name | Adapted | Holder is Red Square Studios LLC; the "All rights reserved" sentence is dropped |
| `composer.json` `"license": "proprietary"` | Adapted | `pyproject.toml` `license = "MIT"` |
| No identity check | Added | Stricter: ForgeKit checks only that the file exists |

## Consequences

- **A reworded license, a wrong holder or a mismatched field blocks the commit,** and `make structure` lists each one.
- **ForgeKit-derived material sits under a different holder.** `check-structure.sh` and others were ported from ForgeKit, whose `LICENSE` names the maintainer personally, while this `LICENSE` names the LLC. The human handles the ForgeKit-to-LLC rights separately, and ForgeKit is planned to be relicensed MIT under the same LLC. Nothing in this repository depends on that.
- **No check can judge a holder change.** A copy that edits both the key and the notice passes, whether or not it had the right to. The same goes for dropping the base's text after a relicense. `docs/DOWNSTREAM.md` says so.
- **Under another license the text is not pinned.** The check only refuses MIT text under another field, and still requires the holder's notice. A copy that wants its own text pinned adds a rule through an ADR.
- **A license change edits three files:** `LICENSE`, `pyproject.toml` and the `README.md` line. The check names any it misses.
- **The holder's name cannot appear in prose.** Whole string only, so a shortened form of the name is not caught.
- **The credit follows `maintainer`.** In a copy the line names the new maintainer, and the base's creator is credited only by what a copy chooses to keep; MIT requires the notice, not a credit.
- **`structure` now needs `sha256sum`,** which `docs/SETUP.md` lists among the base utilities.
- **Images are not third-party code, but MIT covers them as documentation files.** MIT grants no trademark rights. `docs/guppy-prism-logo.png` carries C2PA metadata naming a generative tool, recorded here as a fact.
- **Reconsider if:**
  - `maintainer` passes to someone who did not create the project, since 8l would then demand a line that is not true; a `creator` key is the likely cure;
  - SPDX changes its text, which would change the hash;
  - GitHub's detection, once the repository is public, disagrees with Licensee's local result.

## Alternatives considered

- **ForgeKit's proprietary terms:** a template that cannot be copied without a signed agreement defeats its purpose.
- **GitHub's wrapped template:** the same words, but SPDX is the canonical identifier's source and has a citable hash.
- **Relying on Licensee as the check:** it reports MIT for a reworded text, and it is a Ruby dependency the repository does not otherwise need.
- **A `license` key in `project.toml`:** a third statement of a fact `pyproject.toml` already holds.
- **A hash key in `project.toml`:** rewording the license and updating the hash would both be routine edits to one file; the constant in the check is a separate, reviewed edit.
- **Exempting `README.md` from rule 9:** it would let any name into the repository's most-read file.
- **Tying the credit to a new `creator` key:** one more key for a case that has not happened.
- **Tracking the inherited notice in `inherited_names`:** a check cannot tell a lawful holder change from a wrongful one.
- **Keeping `setuptools>=68`:** it declares a floor measured not to build.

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

- **ForgeKit-PRISM commit fce1c5f:** `LICENSE`, `composer.json`, `.github/scripts/check-structure.sh` rule 6.
- `docs/ROADMAP.md` lines 5 and 26 (Session 1.19).
- [SPDX `license-list-data` v3.29.0, `text/MIT.txt`](https://raw.githubusercontent.com/spdx/license-list-data/v3.29.0/text/MIT.txt).
- [OSI: The MIT License](https://opensource.org/license/mit).
- [GitHub: Licensing a repository](https://docs.github.com/en/repositories/managing-your-repositorys-settings-and-features/customizing-your-repository/licensing-a-repository), which names Licensee.
- [PEP 639](https://peps.python.org/pep-0639/): license expressions in project metadata.
- [setuptools history](https://setuptools.pypa.io/en/latest/history.html): v77.0.0 added initial PEP 639 support.
- **Related ADRs:** [ADR-0003](0003-structure-and-markdown-gates.md), [ADR-0016](0016-project-identity-and-name-agreement.md).
- **This change's files:** `LICENSE`, `README.md`, `pyproject.toml`, `tools/prism/project.toml`, `tools/prism/check-structure.sh`, `tools/prism/structure-gate-test.sh`, `docs/DOWNSTREAM.md`, `AGENTS.md`, `PRISM.md`, `docs/adr/README.md`.
