---
id: "0046"
title: "Downstream ADR namespace"
status: accepted
notes: "Amends ADR-0006's numbering rules N1 and N2, which now hold within each namespace; ADR-0016's tools/prism/project.toml, which gains adr_namespace and adr_migrated and rule 8m; ADR-0023 section 6's rule H1, which accepts the one declared migration, and rule H3, which keeps a copy's new ADR in its namespace; and ADR-0034's make init, which writes the module's ADR as <ns>-0001. Those ADRs are not edited."
date: 2026-11-26
deciders: [Justin Bodnar]
governs: [all]
---

# ADR-0046: Downstream ADR namespace

- **Status:** Accepted
- **Date:** 2026-11-26
- **Deciders:** Justin Bodnar

## Context

`docs/ROADMAP.md` Session 1.51 (line 62) asks that a copy's own ADRs live where the template's numbers can never reach. Until now a copy numbered its own ADRs in the template's run, so the two collided as soon as the template added one. A copy made at ADR-0035 wrote its own 0036 to 0039 while this repo wrote different ones under the same numbers. The 1.47 proof copy's `0042-prismproof147-module.md` met this repo's ADR-0042 (defect R1 in ADR-0042). Session 1.52 will merge the template's history into a copy, and that needs a copy whose own ADRs never share a path or a number with the template's.

What constrains the form:

- The `governs:` lookup (AGENTS.md step 2), `readme-sections-check.py` and rule H1's `protected()` all read `docs/adr/*.md` flat. A subdirectory would escape rules H1 to H5.
- A reserved range, say a copy's ADRs from 1000, does not keep the template out: the template's run has no end, and rule N1 forbids the gap the range would need.
- MADR says only that `NNNN` is "the next number in sequence", and that numbering per folder makes numbers unique "locally within a category only" (<https://adr.github.io/madr/>). Neither MADR nor the Citadel strategy, which keeps one global sequence (<https://citadel-739b83.gitlab.io/architecture/adrs/adr-management-strategy>), covers a fork. So the form is this repo's decision.
- Copies made before this ADR exist and number their own ADRs in the template's run. They need one way to move them, which rule H1 otherwise refuses, and nothing else may pass through that way.
- Some template ADRs cite another project's ADR by its number. ADR-0011 and ADR-0013 cite ForgeKit's ADR-0036, which is not this repo's 0036 and not a copy's. A migration that rewrote every `ADR-0036` token would turn those into citations of the copy's own ADR.

## Decision

1. **The form.** A copy's own ADR is `docs/adr/<ns>-NNNN-kebab-case-title.md`, in the same directory. Its id is `<ns>-NNNN`, its heading is `# ADR-<ns>-NNNN: Title`, its Index link is `[<ns>-NNNN](<ns>-NNNN-kebab-case-title.md)`, and other files cite it as `ADR-<ns>-NNNN`. `<ns>` matches `^[a-z][a-z0-9]{1,15}$`. Its leading letter means no bare number can ever be read as one. The template's ADRs keep their bare `NNNN`. Within each namespace the numbers run from 0001 with no gap and are never reused (rules N1 and N2, per namespace). A tree's own ADRs use one namespace (rule N3).
2. **The key.** `tools/prism/project.toml` gains `adr_namespace`, empty in the template. A copy is a tree whose `repo` is not one of its `inherited_names`. Structure rule 8m requires that a copy's value be a well-formed namespace and the template's be empty, and that every namespaced ADR be in it. Rule H1 keeps every ADR file forever, so once an ADR is in the namespace the key can never change. Rule 8a lets this key and `adr_migrated` be empty.
3. **`make init`** sets `adr_namespace` once, from the answer `adr_namespace` if given, else from the new repo's PEP 503 name with only its letters and digits, from its first letter, cut to 16 characters. It refuses, naming the answer, where that leaves fewer than two. A later run keeps the value. The module's ADR is `<ns>-0001-<module>-module.md`, superseding ADR-0001, and the template's bare count does not change.
4. **New ADRs in a copy.** Where a tree has its own ADRs in a namespace, an ADR file that is new against `HEAD`, or against a parent in CI, must be in that namespace (rule H3).
5. **The one declared migration.** `tools/prism/init-repo.py migrate-adrs ROOT --template REV --first NNNN [--namespace NS]` runs on a copy's clean tree.
   - **Which ADRs are the copy's own.** They are the bare ADR files the template's commit `REV` does not have, so a template ADR always stays where it is. That covers one numbered past `<first>`, such as ADR-0046, which comes with this change. It also covers one that shares a number with the copy's, as a merge of the template's history leaves them: the template's `0036-independent-code-review.md` beside a copy's own `0036-<its-module>-module.md`. Numbers alone cannot tell them apart, and only the template's own tree can.
   - **Checks on `REV`.** Its `project.toml` must name a repo that is one of its own `inherited_names`, so it is a template, and one of the copy's, so it is this copy's template. The first own ADR must be ADR-`<first>`, as the human states.
   - **What it writes.** It moves the copy's own ADRs to `<ns>-0001` on, in order, and leaves the index as `HEAD` has it. It rewrites what `renumbered()`, `renumbered_index()` and `migrated_project()` in `readme-sections-check.py` say, loading the gate's own functions. It sets `adr_migrated` to `NNNN:<ns>-NNNN` pairs, and `adr_namespace` if unset. It reads and checks everything before its first write, so a refusal or an unreadable file leaves the tree as it was. The human commits those changes alone.
   - **What it refuses.** A dirty worktree, anywhere, so the commit holds the migration alone. A namespace that holds one of `inherited_names`, which rule 9 would then stop finding. And a template ADR that the copy never edited, which would be rewritten. Never edited means byte for byte as any template commit up to `REV` had it, since a copy may have been made from, or merged, an older commit than `REV`. Such a file names the template's ADR of that number, not the copy's.

   `renumbered(text, mapping, moves, moved, cited)` is pure. It is told which file moved, because two files can share a number. It changes exactly these:
   - in each moved ADR: its `id`, its heading's `ADR-<old>`, its body Status line's `Superseded by ADR-<old>`, its link targets to moved files, and the listed ids in `supersedes` and `superseded_by`. Each other `ADR-<old>` token for a listed number is a citation. No text says whether it names the copy's moved ADR, the template's ADR of that number, or another project's, as ForgeKit's ADR-0036. So `cited` chooses, and the human may change the choice in the migration's commit. `migrate-adrs` renumbers a citation unless another's possessive comes just before it ("ForgeKit's ADR-0036", "the template's ADR-0036"). A possessive of the copy itself ("this copy's", "the module's", its repo name) counts as its own. It prints every citation with its file and line, kept or renumbered, for the human to check;
   - in any other ADR, the template's of a listed number too: only a listed id in `supersedes` or `superseded_by`, a body Status line's `Superseded by ADR-<old>`, and a link target to a moved file, which names that file by its whole name, so whose it is is never in doubt. No `ADR-NNNN` token in its body changes, so ADR-0011's and ADR-0013's citations of ForgeKit's ADR-0036, and the template's later citations of its own ADR-0036, stay byte for byte;
   - in the Index (`renumbered_index()`): each moved ADR's row, found by its file name, and a Status cell's `Superseded by ADR-<old>`;
   - in `tools/prism/project.toml` (`migrated_project()`): the `adr_namespace` and `adr_migrated` lines, each appended after a blank line where the file lacks it.

   A `supersedes` or `superseded_by` list goes on over indented lines and over items that start with a dash at column 0.
6. **What the gate accepts.** Rule H1, in the local `check` and in CI's `history <before> <after>`, accepts a deletion or rename in exactly one kind of comparison:
   - the new side sets `adr_migrated`, and the old side does not;
   - the new side is a copy with a well-formed namespace, and every pair moves into it;
   - the old side has no ADR in any namespace;
   - each listed id has exactly one file on the old side that is gone, and its new file is there. Another file of that number, the template's, stays.

   Then every ADR file on the new side must be byte for byte `renumbered()` of its old file, with one allowance: in a moved ADR, each citation may be `ADR-<old>` or `ADR-<new>`, and nothing else. That holds for an ADR whose bytes did not change too, so one the migration must rewrite cannot be left as it was. `docs/adr/README.md` must be `renumbered_index()` of its old file, and `tools/prism/project.toml` must be `migrated_project()` of its old file. No other ADR may be added, deleted or renamed. No path outside `docs/adr/` and `tools/prism/project.toml` may change, in the staged commit and in CI's range. Every other rename or delete stays an H1 failure.
7. **Once, and only in a copy.** The migration's old side has no namespaced ADR. Once one exists, rule H1 keeps it forever, so no second migration can follow. A changed `adr_migrated` that comes with a rename is refused. Rule 8m requires that every pair name the one file it moved to. The template's `adr_migrated` stays empty (rule 8m), and the gate refuses a migration where `repo` is one of `inherited_names`.
8. **What history reads.** `readme-sections-check.py` reads `tools/prism/project.toml`, `docs/adr/README.md` and the commit's whole list of changed paths only for a comparison where an ADR path vanished, the one change a migration can be. The self-test map (ADR-0029) does not list `readme-sections` as opening that file, and a check of any other change still opens nothing outside `docs/adr/` and `ledger/`. That is why rule N3 asks only for one namespace, and why holding it to `adr_namespace` is structure rule 8m's job. It is also why a changed `adr_migrated` with no rename is not refused by history: it moves nothing, and point 7 already rules out a second migration.
9. **The runner.** `tools/prism/agent-run.py` takes an ADR id of either form wherever it reads one. That covers `--adr-accept` on `accept` and `close-draft`, the receipt's `adr_accept` lines, `close`'s draft, the proposed-ADR scan, the bookkeeping flip of the front matter, Status line and Index row, and the hand-close check. Every id and ADR file name pattern is ASCII `[0-9]` with `fullmatch`. Python's `\d` takes other scripts' digits, and `$` matches before a trailing newline.
10. **Rule 9.** Namespaced ADR files are history and are not scanned, like bare ones. A namespaced Index row is exempt, and a `<adr_namespace>-NNNN` id is allowed anywhere, since rule 8m verifies it.

## Consequences

- A copy's own ADRs and the template's can no longer meet in a path or a number, which Session 1.52's merge of the template's history needs. That merge's own rules for merge commits are 1.52's.
- `make init` copies start their own run at `<ns>-0001`. An old copy runs `migrate-adrs` once and commits it alone. A file outside `docs/adr/` that names a moved ADR by its old number is not changed by the migration's commit, so the human updates it in a later one.
- The migration's commit can carry nothing else, in `docs/adr/` or anywhere, not even an accept. That is deliberate: the gate's proof is byte equality.
- `adr_namespace` follows the first `make init` run's repo name. A copy renamed later keeps it, as an ADR file keeps its name.
- `readme-sections` stays out of `tools/prism/project.toml` except during a migration, so no self-test map row changes.
- Reconsider if a copy ever needs a second migration, which this ADR forbids, or if MADR adopts a convention for forks.

## Alternatives considered

- **A subdirectory per copy (`docs/adr/<ns>/`):** rejected. Rules H1 to H5 and the `governs:` lookup read the directory flat, so a subdirectory escapes them.
- **A reserved range (a copy's ADRs from 1000):** rejected. The template's run has no end, and rule N1 forbids the gap.
- **The namespace derived from `repo` every time:** rejected. A rename would invalidate every ADR file name, and an ADR file is never renamed.
- **Rewriting every `ADR-<old>` token in every ADR in the migration:** rejected. It would turn a template ADR's citation of ForgeKit's ADR-0036 into a citation of the copy's own ADR.
- **Rule H3's namespace check and rule N3 read from `project.toml` on every check:** rejected. The readme-sections self-test would then open a file its self-test map row does not list, and the canary would fail.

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

- `docs/ROADMAP.md` Session 1.51, line 62.
- [ADR-0006](0006-readme-sections-doc-structure-gate.md), [ADR-0016](0016-project-identity-and-name-agreement.md), [ADR-0023](0023-orchestrator-cli-design.md) section 6, [ADR-0029](0029-hands-off-loop-part-1.md) and [ADR-0034](0034-public-release-onboarding.md), which this ADR amends or relies on.
- [ADR-0042](0042-release-proof.md), defect R1.
- `tools/prism/readme-sections-check.py`, `tools/prism/check-structure.sh` rule 8m, `tools/prism/init-repo.py` and `docs/DOWNSTREAM.md` "Rename a copy" step 7 and "Migrate an older copy's ADRs".
- MADR: <https://adr.github.io/madr/>. Citadel ADR management strategy: <https://citadel-739b83.gitlab.io/architecture/adrs/adr-management-strategy>.
