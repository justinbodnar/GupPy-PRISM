---
id: "0048"
title: "Self-tests on a namespaced multi-module copy"
status: accepted
notes: "Partially supersedes ADR-0009, whose Consequences accept that make secrets-history never sees a merge's diff. Amends ADR-0029, whose map row for tools/prism/project.toml gains readme-sections and orchestrator; ADR-0043 section 1, whose template_shape now chooses its module as below and removes a copy's other modules; and structure case 126, which ADR-0023 keeps literal and which now branches as rule 8m does. ADR-0009 and ADR-0029 gain a notes: key; no other ADR is edited."
date: 2026-11-27
deciders: [Justin Bodnar]
governs: [all]
---

# ADR-0048: Self-tests on a namespaced multi-module copy

- **Status:** Accepted
- **Date:** 2026-11-27
- **Deciders:** Justin Bodnar

## Context

ROADMAP Session 1.53 asks that every self-test pass on a copy that has its own ADR namespace and more than one module, while the template's own guarantees stay pinned. A downstream copy's master, 5c8cd27, is such a copy: two modules, `llm` and `<copy>`, `adr_namespace = "<copy>"` and a declared migration in `adr_migrated`. After it merged the template (ADR-0047), three of its 19 self-tests were red, and two more passed only because the human had hand-patched them.

What the trees showed:

- **Structure case 126 pinned the template.** It required `adr_namespace` and `adr_migrated` to be empty on the real `project.toml`, whatever the tree. Rule 8m already tells the template from a copy by whether `repo` is one of `inherited_names`.
- **Init's `template_shape` required one module.** It puts a copy back in the template's shape before any fixture is made (ADR-0043), and it refused a tree with two packages under `src/`. `make init` needs one module, so shaping must reduce a copy to one. `OLD_MODULE` kept the last package in sorted order.
- **The canary's map row for `tools/prism/project.toml` depended on history.** The canary watches HEAD's blob of each `tools/prism/` file. In that copy the blob was born in merge `1baa514`. `make secrets-history` runs gitleaks over `git log -p`, which shows no diff for a merge (ADR-0009, Consequences), so secrets never opened it. Readme-sections' case lg03 read it at that merge, where only a copy's history goes. So the row the canary measured held on one tree and not the other.
- **Two self-tests named the template's module.** Agent-run's group 42 wrote and checked `tests/guppy/` files, and orchestrator's case 08h selected on `src/guppy/` paths. Rule 9 refuses that name in a copy, so the human patched agent-run lines 6927, 6961, 6962 and 6971 and orchestrator line 2584 to the copy's module name, and those lines would conflict at every merge.
- **The obvious module rule picks the wrong module.** In that copy only `<copy>` has `__main__.py`, `test_init.py` and `test_main.py`. `llm`, first in sorted order, has none of them, and it has a `tests/llm/` directory too.

## Decision

1. **One module choice, everywhere.** `template_shape` and `OLD_MODULE` in `init-gate-test.sh`, agent-run's group 42 and orchestrator's case 08h choose one module M the same way:
   - in the template, whose `repo` is one of its `inherited_names`, its one module, and a template with two fails ("the one module under src/ is there 2 times");
   - in a copy, the module of ADR-0001's successor: the `<ns>-NNNN-<module>-module.md` file that ADR-0001's `superseded_by` names, which init wrote for the module it renamed (a bare `NNNN` from before ADR-0046 is accepted too).

   A copy whose successor has no file or two, or whose file is not the module ADR of exactly one `src/<module>/__init__.py`, fails closed and names what it could not find. Agent-run and orchestrator each carry the same `module_of` helper. Each reads `project.toml` as TOML, as `template_shape` does, so a value may be single-quoted as the file's header allows. Case 08h fails itself when `module_of` finds no module, rather than naming a stand-in. `template_shape <dir> module` prints init's choice and writes nothing. Each reads the tree its self-test already reads, never another worktree file: init its template copy before shaping, agent-run its clone of HEAD, and orchestrator `git archive HEAD` of `project.toml`, `docs/adr`, `src` and `tests`. So in a copy, whose choice reads ADR-0001, the canary sees no open its `covers` do not explain.
2. **Case 126 branches as rule 8m does.** It keeps the literal key set (ADR-0023), the all-strings check and the seven non-empty names. In the template both namespace keys are empty and ADR-0001 is `accepted`. In a copy `adr_namespace` matches `[a-z][a-z0-9]{1,15}`, `adr_migrated` may be anything (rule 8m and case 127 check its pairs), and ADR-0001 is `superseded`. A status that disagrees with the branch fails.
3. **`template_shape` removes a copy's other modules.** Each module but M goes by anchors, each found exactly once or nothing is written: `src/<m>/` and `tests/<m>/`, its `root_packages` and `layers` lines and its `[importlinter:contract:<m>]` section (the file's header names these three places), and its bullet in `AGENTS.md`'s Module index. The section is its header, its keys and values with any comments between them, up to a blank line, another section or the comments that open one, and the comment paragraph just above it if that paragraph opens with the module's name; with it goes one blank line, the one before it or, where comments run straight into it, the one after. Its own module ADR, `<id>-<m>-module.md`, goes with its Index row, whether the copy numbers its own ADRs in its namespace or still bare. Shaping fails closed where the bounds are not clear: a comment after the keys that opens no section, a line still naming the module after (another contract's importer, or a comment outside that paragraph), or any other section whose keys and values `configparser` reads differently. It also fails closed, naming the line, where M imports the module: M listed in the module's `allowed_importers`, or an import of it in M's own `src/` or `tests/`, which `importlinter.ini` does not see. The same goes for an ADR outside the copy's namespace that governs the module but is not its `<id>-<m>-module.md`. This step cannot be left out, unlike the six edits of ADR-0043, since a one-module copy has nothing for it to do.
4. **`make secrets-history` scans merges.** The `secrets-history` target passes gitleaks `--log-opts="--full-history --all --diff-filter=tuxdb -m"`: its own default options, measured below, plus `-m`, which diffs a merge against each parent. The staged `secrets` stage is unchanged. ADR-0009 accepted the blind spot because this repo works linearly on master; since ADR-0047 a copy takes every template update by merge, so a secret that only a conflict's resolution adds would be in no commit's diff.
5. **The map row holds on any tree.** With merges diffed, secrets reads every blob of every `tools/prism/` file in a copy too. Readme-sections' new case 37a reads the real `project.toml` on every tree: in the template `adr_namespace` is empty and the ADR Index has no `<ns>-NNNN` row; in a copy every namespaced row is in `adr_namespace`. Orchestrator's module choice reads `project.toml`'s blob on every tree. The row is `"tools/prism/project.toml" = ["readme-sections", "secrets", "agent-run", "orchestrator", "init"]`: the plan's row, which predates orchestrator's read, plus orchestrator. The canary measures it after the commit. The checker still never reads `project.toml` (ADR-0046).
6. **The proof.** Each fix carries copy-shaped fixture cases, so they run on the template and on a copy alike:
   - structure 126a-126g: a copy passes, a template passes, and a copy with an empty namespace, a template with one set, a copy whose ADR-0001 is still accepted, a bad namespace and an extra key each fail;
   - init 12k-12t: a copy with an added module that sorts first and has neither `__main__.py` nor `test_init.py` shapes byte for byte as the same copy without it; with two added modules, one sorting after M, the choice is M; a missing anchor fails, names it and writes nothing; the template with two modules fails; `make init` exits 0 on the shaped tree and 12b's first-init checks hold there; a lost, doubled or moduleless successor fails closed; an added module's contract straight under the Declared dependencies comments, with no blank line before it, shapes as the copy without it too, and so does one whose own ADRs are still bare `NNNN`, its module ADR and Index row going with it; a contract with a two-line comment and a note between its keys, running straight into the next module's comment, shapes as the plain layout; and a comment after its keys that opens no section, or its name on the second line of the paragraph above it, fails closed;
   - init 12u-12w: a copy whose `project.toml` single-quotes its values chooses M and shapes as the same copy double-quoted; M importing an added module, declared in `importlinter.ini` or written in its code or tests, fails closed by the line; and an ADR outside the namespace that governs an added module fails closed, while one inside the namespace goes with the sweep;
   - init 13u: a copy with a declared migration naming its module ADR, an added module and another ADR, whose `importlinter.ini` still cites the module ADR by the bare number the migration left, as that copy's does, gives 12b's results;
   - agent-run 42f and orchestrator 08m: two modules, the first lacking `__main__.py` and `test_init.py`, give M; the template gives its one module; a lost successor fails closed; and HEAD's module has the files the group names. Agent-run 42g and orchestrator 08n read a single-quoted `project.toml`, a copy's and the template's;
   - agent-run 29ag and canary 05i, for two other kinds of copy the Orchestrator's run on a built copy found. A copy whose `make init` chose another developer or reviewer has a fixture table that keeps the template's, which the agent-run cases pin, while 29y takes the copy's own choice if its table allows it. A copy made with `roadmap = []` has no `docs/ROADMAP.md`, and the canary passes over structure's `covers` entry for it, while in the template a missing `covers` path is still a stale entry;
   - secrets 08f-08i: a secret that only a conflicted merge's resolution adds is found with the merge's commit, bare gitleaks with its default log misses it, and a clean history with a merge passes;
   - readme-sections 37a, above.

   No full self-test pass on a built copy is added (the human's answer at planning). The Orchestrator runs all 19 self-tests once on such a copy after this commit, built by the recipe below.

## The measurements

**Gitleaks and merges.** A scratch repository: `app.cfg` committed, changed on two branches, merged with a conflict, and the conflict resolved to a line holding a Stripe test-mode-shaped key built at run time, so no commit but the merge adds it. With the pinned gitleaks 8.30.1 and `tools/prism/gitleaks.toml`, under `strace -f -e trace=execve`:

```text
gitleaks git --config gitleaks.toml --redact --exit-code 7 .
  runs: git -C . log -p -U0 --full-history --all --diff-filter=tuxdb
  exit=0, no finding
gitleaks git "--log-opts=--full-history --all --diff-filter=tuxdb -m" --config gitleaks.toml --redact --exit-code 7 .
  runs: git -C . log -p -U0 --full-history --all --diff-filter=tuxdb -m
  WRN leaks found: 2
  stripe-access-token, commit d64d98ef4bf7 (the merge), app.cfg:1, twice (once per parent)
  exit=7
```

`--log-opts` replaces gitleaks' default options rather than adding to them, so the target repeats them. Secrets cases 08f-08i hold the same result through the Makefile.

**The copy proof.** The copy, `Copyfix`, is built the old way from this change's tree (tracked and untracked files, as the commit holds them), in a scratch directory, with hooks off for its own commits:

1. The root commit is the tree with ADRs 0036 on and their Index rows taken out: the template at ADR-0035, as init-gate-test's `old_way` makes it. Branch `template` adds those ADRs as `proposed`, then restores them as they are, so its history passes rules H1-H6 as the template's own does.
2. `make init` renames it, with no `.venv` there and no agent run (init only looks for one): repo `Copyfix`, maintainer `Copy Fixture`, `roadmap = []`, no approval key. `uv.lock`'s root package is set by hand, as init-gate-test's stand-in for `uv lock`.
3. The old way: init's module ADR becomes the copy's own bare `0036-copyfix-module.md`, every citation of it `ADR-0036`, and `adr_namespace` and `adr_migrated` leave `project.toml`. A second module, `alpha`, which sorts before `copyfix` and has neither `__main__.py` nor `test_init.py`, joins `src/`, `tests/`, `importlinter.ini`'s three places, the Module index and `0037-alpha-module.md`. Committed.
4. `git merge --no-commit template`, the Index resolved, then `init-repo.py migrate-adrs . --template MERGE_HEAD --first 0036`, which moved 0036 and 0037 to `copyfix-0001` and `copyfix-0002` and wrote `adr_migrated = "0036:copyfix-0001 0037:copyfix-0002"`. So `project.toml`'s HEAD blob is born in the merge, as that copy's is. Committed.
5. As in that copy, the modules' own files cite their ADRs by the new ids, and `importlinter.ini` keeps `copyfix (ADR-0036)`. A `.venv` links the real one's parts into an ignored directory.

Results, on 2026-11-27, in the developer's sandbox: `make verify` green (all 11 stages, 2 modules, ADRs 0001-0048 and copyfix-0001-0002), `make secrets-history` green, and the readme-sections CI check passes the copy's whole history from its root (5 commits). The nine self-tests that need no bubblewrap passed, 412 s in all:

| Self-test | Cases | Seconds |
|---|---|---|
| structure | 290/290 | 92 |
| readme-sections | 230/230 | 26 |
| cs | 46/46 | 1 |
| imports | 39/39 | 8 |
| types | 106/106 | 44 |
| test | 100/100 | 37 |
| secrets | 83/83 | 39 |
| audit | 114/114 | 112 |
| hook | 334/334 | 13 |

The other ten, agent-run, orchestrator, init, canary, security, deploy, graph, doctor, context-stats and e2e, need bubblewrap, which that sandbox cannot start, so they were not run there. As a development check only, init ran in the same copy with a stand-in for bubblewrap that drops its isolation: 212/212 in 69 s. After the review's fix for a contract straight under the Declared dependencies comments (case 12q), it ran 213/213 on this tree under the same stand-in, and 12q alone went red with the old removal put back. After the second review's fixes, a bare-numbered copy's module ADR (12r) and the contract's bounds (12s, 12t), it ran 216/216, and with the previous `template_shape` put back exactly 12r, 12s and 12t went red. Agent-run's and orchestrator's new cases ran outside their scripts, as the extracted text, on this tree and on that copy's 5c8cd27, choosing `guppy` and `<copy>`. That is no substitute for the real runs: after this commit the Orchestrator runs all 19 self-tests on a copy built by this recipe, on the host.

An earlier build whose `template` branch added the twelve ADRs already `accepted` failed readme-sections' case lg03 there (rule H3 on that fake commit). The template never made such a commit, so step 1 now makes each ADR proposed first.

## Consequences

- A copy's self-test files are the template's byte for byte again: the human's patches to agent-run and orchestrator are not needed, and a merge brings no conflict there. `rg -n 'guppy' tools/prism/agent-run-gate-test.sh tools/prism/orchestrator-gate-test.sh` finds nothing.
- The map's rows no longer depend on how a tree's history was made, so the canary never asks a copy to diverge from the template's map.
- `make secrets-history` reports a secret carried through a clean merge more than once, by the merge and by the commit that added it. That is noise on a real finding, never a missed one.
- Selection: agent-run and orchestrator read M's `src/` and `tests/` files, ADR-0001 and its successor through their clone or archive, as init reads the whole tree. A read through git is not one `covers` can name, because the canary sees no such open. A change to M's files, or to ADR-0001 alone, selects neither self-test. A change to ADR-0001's status or its successor's file moves its Index row, and `docs/adr/README.md` selects agent-run and init. The rest shows on the next full pass, with `module_of`'s message naming the file.
- The full self-test pass grows by the new cases only: seconds each, and two more init round trips (12o, 13u).
- The Orchestrator's run on a built copy, 2026-11-27. The copy had that downstream copy's shape: the template's developer, a ROADMAP, a real `.venv` from `make dev`, the graph tool installed, and a checkout outside `/tmp`. All 19 self-tests were green on it. Stevedore turns its cache off when the interpreter's path starts with `/tmp`, so under `/tmp` security's companion case 07h cannot plant its poisoned cache. Before 29ag and 05i, a copy with another developer had about ten agent-run cases red, and a copy with no ROADMAP had a red canary.
- Not covered: a copy that turns `target` or `ui` on (deploy 16a/b, e2e 20a/b assume both off), a copy whose added module imports M or is imported by it (shaping then fails closed, naming the line), and `importlinter.ini`, `pyproject.toml` and the coverage floor, which differ per copy by design.
- Reconsider when `make init` learns to rename a multi-module copy, or when a self-test needs a second module of its own.

## Alternatives considered

- **The first sorted package with a `tests/<m>/` directory**, the first plan's rule: it picks `llm` in that copy, which has neither `__main__.py` nor `test_init.py`.
- **A permanent full self-test pass on a built copy:** about 27 minutes on every full pass (ADR-0044), reversing ADR-0044's cut; the human chose the per-fix cases.
- **A conditional map row** (a "may open" entry, schema 2): it drops half of ADR-0029's both-ways check, and with both opens unconditional it is not needed.
- **`git log -c` or `--cc` for the history scan:** the combined forms drop hunks that did not conflict, so they would hide a secret carried through a clean merge. `-m` shows every parent's diff.
- **Teaching `init-repo.py` to rename a multi-module copy:** its one-module refusal is right for `make init`, and shaping, not init, is what a copy's self-test needs.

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

- [ADR-0009](0009-gitleaks-secret-scanning-gate.md), the secrets gate and the merge blind spot this closes.
- [ADR-0029](0029-hands-off-loop-part-1.md), the self-test map and the canary that measures it.
- [ADR-0043](0043-release-proof-fixes.md), `template_shape` and its six edits.
- [ADR-0046](0046-downstream-adr-namespace.md) and [ADR-0047](0047-take-template-updates-by-merge.md), the namespace, the migration and the merge.
- `docs/GATES.md` § "Self-test selection", the copy rule in one bullet.
- git-log(1): with `-p`, a merge shows no diff unless `-m`, `-c` or `--cc` is given.
