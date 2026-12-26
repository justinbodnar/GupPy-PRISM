# Advanced project maintenance

Advanced reference for maintaining an existing project: template updates, ADR migration, manual multi-module renames and moving a checkout. `tools/prism/project.toml` holds its identity metadata (ADR-0016). Ordinary installation is handled entirely by INSTALL.md; none of this maintenance checklist is an extra quickstart step.

`make structure` checks the result and lists every remaining error in one run, so use it as your worklist.

In this file, `<new-repo>` is the new repository and folder name, and `<new-dist>` is its PEP 503 form (lowercase, with each run of `-`, `_` and `.` a single `-`). `<new_module>` is the new package name. `<old_module>` and `<old-dist>` are the names being replaced: the `AGENTS.md` "Module index" entry and the `pyproject.toml` `name`.

## Rename a copy

**Scripted:** a new copy runs [`INSTALL.md`](../INSTALL.md), which contains the complete guided setup. Its agent asks the human the questions, and `make init` does steps 2 to 8 below from the answers, all but step 4's rewrite of the prose: the names, the module and its ADR, the ledger, plus the ROADMAP, `[developer]`, `[reviewer]`, `tools/prism/approvers` and the origin remote. Each step is idempotent, and it shows every value before it writes. It does not run `uv lock`, which needs the network, so step 5's `uv lock` and `make dev` come after it. The list below is what it does, and stays the way to do it by hand, for a copy with more than one module.

**A remote not on GitHub** (ADR-0040). `make init` also takes the scp-like `[user@]host:path`, `ssh://`, `https://`, `file://` and absolute-path forms, when the last path segment without `.git` is the repository's name, and it writes the remote as given, as `remote.origin.url` with no `pushurl`. It still refuses an `ext::` or other `<transport>::` form, a leading `-`, a password or token in the URL, and control characters. The push and fetch key aliases are GitHub's, so `push_key` and `fetch_key = true` are refused for such a remote, and so is CI: `agent-run ci` reports "no CI to read" (exit 6), so init's last steps leave out the CI token.

1. **Copy it.** Clone rather than `git init`: the coverage floor's ratchet reads the history.

   ```sh
   git clone <template-url> <new-repo>
   cd <new-repo>
   # Choose local-only or a hosted URL in INSTALL.md.
   ```

   Then let the agent run [`INSTALL.md`](../INSTALL.md) through its preview and verification. Its default local mode needs no external remote or user push; choose hosting only if wanted.

   If you move an existing folder instead, run `rm -rf .venv .codegraph` first, then `make dev`. The scripts in a moved `.venv` hold the old absolute path and fail with `bad interpreter`.

2. **`tools/prism/project.toml`.** Set `repo` and `dev_checkout`, plus `dev_host`, `maintainer` and `chrome_profile` if they differ. Leave `inherited_names` alone: rule 9 uses it to find what you missed. Leave `copyright_holder` alone too, unless you have read [The license](#the-license).

3. **`AGENTS.md`.** Set `--repo <new-repo>` in "How to navigate the codebase", step 1. Do not derive it: the flag is an independent statement of which repository you mean.

4. **`README.md`.**
   - Set line 1 to `# <new-repo>`.
   - For the logo on line 3, either `git mv docs/<old-dist>-logo.png docs/<new-dist>-logo.png` and write `![<new-repo>](docs/<new-dist>-logo.png)`, or delete the line, the blank line after it and the image.
   - Rewrite lines 5-9, which describe the base repo. No check reads this prose.
   - Set the credit line in the "License" section to `Created by <maintainer>.`, with the value of `maintainer`. Rule 8l requires exactly that line, once, and it is the only place rule 9 allows a person's name.

5. **`pyproject.toml`.** Set `name` to `<new-dist>` and rewrite `description`. Then re-lock and sync:

   ```sh
   uv lock
   make dev
   ```

   `uv lock` needs the network here: `uv lock --offline` fails once the root package is renamed. Do not edit `uv.lock` by hand: a one-line edit passes `uv lock --check` but leaves the root package out of sort order.

6. **The module.**

   ```sh
   git mv src/<old_module> src/<new_module>
   git mv tests/<old_module> tests/<new_module>
   sed -i 's/<old_module>/<new_module>/g' src/<new_module>/*.py src/<new_module>/README.md tests/<new_module>/*.py tools/prism/importlinter.ini
   ```

   - Update the bullet in the `AGENTS.md` "Module index".
   - The module's `README.md` and `__init__.py` name the base repo. Rewrite those lines.

7. **The ADR.** ADR-0001 governs the sample module, so it must be superseded. The copy's own ADRs go in its namespace, where the template's numbers never reach (ADR-0046).
   - In `tools/prism/project.toml`, set `adr_namespace` once to `<ns>`: a lowercase letter, then 1 to 15 lowercase letters or digits. `make init` takes the answer `adr_namespace` if given, else the new repo's PEP 503 name with only its letters and digits. Rule 8m holds every `<ns>-NNNN` ADR to it, so it never changes once one exists. Leave `adr_migrated` empty.
   - Add `docs/adr/<ns>-0001-<new_module>-module.md`, the first of the copy's own run. Use `id: "<ns>-0001"`, the heading `# ADR-<ns>-0001: <new_module> module`, `status: proposed`, `supersedes: ["0001"]` and `governs: [<new_module>]`. Only the human accepts it, by hand or through a signed accept's bookkeeping commit (ADR-0030), with `--adr-accept <ns>-0001`.
   - In ADR-0001, set `status: superseded`, add `superseded_by: "<ns>-0001"`, and set the body's Status line to `Superseded by ADR-<ns>-0001`.
   - In `docs/adr/README.md`, update ADR-0001's row and add `| [<ns>-0001](<ns>-0001-<new_module>-module.md) | <new_module> module | Proposed |`.
   - Each later ADR of the copy's own is `<ns>-NNNN` with the next free number in that run. A new bare `NNNN` ADR is refused (rule H3).

8. **The ledger.** Create `ledger/<new-repo>.md` with a one-line title. The inherited ledger file stays and is never edited by the copy; only a template merge extends it (`ledger/README.md`).

9. **Check, commit and refresh.**

    ```sh
    make structure
    git add -A
    make verify
    git commit
    make deploy
    make graph-refresh
    .venv/bin/python -I -B tools/prism/graph-query.py query greeting --repo <new-repo>
    ```

    Only exit 0 from the last command is an answer.

## Migrate an older copy's ADRs

A copy made before ADR-0046 numbered its own ADRs in the template's run, so the template's next ADR can take the same number. It moves them into its namespace once, in a commit that holds nothing else (ADR-0046):

1. **Fetch the template.** The migration tells the copy's own ADRs from the template's by the template's own tree, since a number alone cannot. A template ADR numbered past the copy's first, such as ADR-0046, comes with this change. A merge of the template's history can also leave a template ADR and one of the copy's on one number. Fetch the template, from the copy's root:

   ```sh
   git fetch <template-url> master
   ```

   `FETCH_HEAD` is then the template's commit. A copy that has merged the template's history can name that commit instead.
2. **Find the first of its own.** `<first>` is the lowest bare number the copy wrote itself. Its own ADRs are the bare ADR files the template's commit does not have, and the first of them must be ADR-`<first>`.
3. **Run the migration** from the copy's root, on a clean worktree:

   ```sh
   python3 -I -B tools/prism/init-repo.py migrate-adrs . --template FETCH_HEAD --first <first>
   ```

   It moves the copy's own ADRs to `<ns>-0001` on, in order, and leaves every template ADR where it is, even one of the same number. It prints which template ADRs from `<first>` on it kept. `<ns>` is `adr_namespace` if set, else `--namespace <ns>`, else derived from `repo` as `make init` does.

   What it rewrites:
   - **In each moved ADR:** the id, the heading, a `Superseded by ADR-<old>` Status line, the link targets to moved files, and `supersedes` and `superseded_by`. Each other `ADR-<old>` of a moved number is a citation, which may name the copy's moved ADR, the template's of that number, or another project's. It renumbers one unless another's possessive comes just before it ("ForgeKit's ADR-0036"); a possessive of the copy itself ("this copy's", its repo name) counts as its own. It prints each with its file and line, kept or renumbered. Check every one, and set any taken wrongly to the other form, `ADR-<old>` or `ADR-<new>`, before you commit: the gate takes either there, and nothing else.
   - **In any other ADR:** only a moved number in `supersedes` or `superseded_by`, a `Superseded by ADR-<old>` Status line, and a link target to a moved file. A template ADR's citation of another project's ADR, or of its own of that number, stays as it is.
   - **In the Index:** the moved rows, found by file name, and the Status cells naming a moved number.

   It sets `adr_migrated` to the pairs, and `adr_namespace` if unset. It reads and checks everything before its first write.

   It refuses:
   - the template, and a commit that is not this copy's template;
   - a copy that has migrated or already has an ADR in a namespace;
   - a namespace that holds one of `inherited_names`;
   - a template ADR the copy never edited, as any template commit up to the one named had it, that it would rewrite;
   - uncommitted changes anywhere in the worktree.
4. **Check and commit it alone:**

   ```sh
   git add -A
   make verify
   git commit
   ```

   The readme-sections stage, and CI's history check, accept the renames only where every ADR file, the Index and `tools/prism/project.toml` are byte for byte what the migration leaves, but for each citation in a moved ADR, in either form. Any other edit in that commit, an accept or a file outside `docs/adr/` too, is refused. The migration runs once: after it, rule H1 refuses every rename again.
5. **Then update the rest.** A file outside `docs/adr/` that names a moved ADR by its old number, such as the module's README, is not changed by the migration. Update it in a later commit.

A copy whose checker predates ADR-0046 cannot commit the migration on its own: its gate refuses the renames. It migrates in step B of "Take template updates" below instead, where the template's gate is in the worktree, with `--template MERGE_HEAD` in place of `FETCH_HEAD`. There `migrate-adrs` takes the merge in progress only when `MERGE_HEAD` holds the one template commit, no index entry is unmerged, and the worktree is the index, so its changes are all that is unstaged. It refuses any other `--template` while a merge is in progress. The changes are then committed with the merge, not alone.

## Take template updates

A copy takes the template's later changes by git merge (ADR-0047). It adopts the template's history once. After that, every update is:

```sh
git fetch template && git merge template/master
git commit
```

`.githooks/pre-merge-commit` stops every merge before its commit, so `git commit` completes it through the gate. The readme-sections stage judges the merge against both parents and walks each template commit it brings, and CI's history step judges the same on the push. A conflicted merge stops at its conflicts: resolve them, `git add` them, then `git commit`.

**A copy made by `git clone`**, as "Rename a copy" step 1 makes one, shares the template's history already. It adds the remote once, then merges:

```sh
git remote add template <template-url>
```

**A copy made the old way**, by GitHub's "Use this template", has a root commit of its own holding the tree of one template commit, and shares no history with the template. It adopts that history once, in two steps. Its hooks may predate the merge hook, so both steps stop the merge with `--no-commit` and finish it with `git commit`, which runs the gate either way.

1. **Step A: record the base.** Find the template commit whose tree is the copy's root tree, and make it an ancestor without changing a byte:

   ```sh
   git remote add template <template-url> && git fetch template
   root=$(git rev-list --max-parents=0 HEAD)
   base=$(git log --format='%H %T' template/master | awk -v t="$(git rev-parse "$root^{tree}")" '$2 == t { print $1; exit }')
   git merge -s ours --allow-unrelated-histories --no-commit "$base"
   git commit -m "Adopt the template's history at $base"
   ```

   If `base` is empty, no template commit has that tree: stop and ask. `-s ours` keeps the copy's tree as it is. The gate takes this commit as the adoption, and only this: two parents that share no commit, a first parent whose history has one root, whose tree is the second parent's, and a tree that is the first parent's. The template's history behind the base is never walked, since the copy holds that tree byte for byte. A second adoption, or one that changes a file, is refused like any other unrelated history.

2. **Step B: the first real merge**, with the base as its merge base:

   ```sh
   git merge --no-commit template/master
   ```

   Resolve each conflict and `git add` it. A copy made before ADR-0046 migrates its own ADRs here, with `--template MERGE_HEAD` ("Migrate an older copy's ADRs" step 3), and checks each citation it prints. Then:

   ```sh
   git add -A
   make verify
   git commit
   ```

3. **Push steps A and B together.** CI runs the checker of the pushed tip. Step A's tip holds the copy's own tree and its old checker, which knows no adoption and refuses the template's root commit. Step B's tip holds the template's checker, which passes both. A push of step A alone fails CI's history step once: push step B after it.

**What a merge is judged by** (`docs/GATES.md`). Where only one side changed a path since the merge base, the merge takes that side's bytes and passes, and that side's commits are walked one by one. Everything else is judged by rules H1-H6 against each parent, so a conflict's resolution, an edit both sides made, or a template change the merge dropped fails against the parent it hides behind. The inherited ledger file is the template's alone (`ledger/README.md`): a merge extends it with the template's lines, and the copy never writes it.

**A copy made before 2026-11-05.** The template's own history holds two commits that rule H4 refuses, made before the rule existed: `77eacc2`, against its parent `80a4f6a`, on ADR-0020, and `37f116a`, against `74c3e7a`, on ADR-0010. A copy made from an older template commit walks them in step B. The checker exempts exactly those two violations, each named by its commit, parent, path and rule, and nothing else: `LEGACY_EXEMPT`, a constant in `tools/prism/readme-sections-check.py` that no file a copy edits can widen (ADR-0047).

## The reviewer and the table's schema

`tools/prism/agents.toml` is schema 7 (ADR-0064), and `tools/prism/guard.toml` is schema 2. Both drop all money limits: `agents.toml` schema 6 (with `budget_flag` and `max_budget_usd`) and `guard.toml` schema 1 (with `[session]/[run]/[day].usd` and `[assume_usd]`) are still read so copies keep working after a merge, and `make agents-check` prints once which retired money keys are ignored. Schema 5 of `agents.toml` remains dropped (`make agents-check`, `draft`, `start` and `implement` refuse it; only a session approved before the drop still reads its own schema-5 table at accept).

To drop a copy's retired money keys by hand after merging:

1. In `tools/prism/agents.toml`, set `schema = 7`, remove every `budget_flag` line from `[agents.*]`, and remove every `max_budget_usd` line from `[agents.*]`, `[developer]`, `[judge]`, and `[reviewer]`. Take `{usd}` out of any `builtin_stdin` or `builtin_argv` in an `[agents.*.review]` table as well: the runner refuses a review command that holds it, under schema 6 too, and says so.
2. In `tools/prism/guard.toml`, set `schema = 2`, remove `usd` from `[session]`, `[run]`, and `[day]`, and remove the `[assume_usd]` table.
3. Run `make agents-check` (the ignored-key notice disappears) and `make verify`.

A session whose accept you have signed needs nothing done before you merge: the merged runner bookkeeps and pushes it as signed, because `bookkeep` and `push` verify your signature and do not judge the stamp again. Draft the close of any other open session again after the merge. A close drafted by the older runner stamps plain `Completed`, which the merged runner refuses at `accept`, `close`, `close --auto` and `finish-local`; the refusal names the command that drafts it again, `close-draft SESSION --roadmap-stamp ITEM`, which derives the stamp.

Fast-forward every other clone of the project before its next cycle. An older `guard.py` reads the policy from the upstream it fetched, refuses that file's `schema = 2` with `schema must be 1`, and starts no agent until the clone is updated; it needs nothing else.

`make init` sets `[reviewer]` from `reviewer_agent` (`INSTALL.md` question 2). To change it by hand, edit its keys: an enabled agent that can review (here `claude-code` or `codex`), its model and effort, and `timeout_s = 1800`. Then run `make agents-check`: it names the reviewer, and fails while the reviewer is not installed. Only the human changes it. The review stays on by default in every cycle; the human can switch it off for one session only, by typing the approval code with `-off` (ADR-0041).

## What blocks a half-done rename

| If you skip | What blocks |
|---|---|
| The folder name | Rules 7 and 8b; the wrapper exits 2 |
| The origin remote | Rule 8c |
| `project.toml` `repo` | Rule 8b |
| `dev_checkout` | Rule 8g |
| `--repo` in `AGENTS.md` | Rule 7; the wrapper exits 2 |
| `README.md` line 1 | Rule 8d |
| The `README.md` credit line, after changing `maintainer` | Rule 8l |
| A `LICENSE` notice naming `copyright_holder` | Rule 8k |
| Changing the license in only some of `LICENSE`, `pyproject.toml` `license` and the `README.md` line | Rules 8k and 8l |
| `pyproject.toml` `name` | Rule 8e |
| `uv.lock` | Rule 8f and the `audit` stage |
| Any part of the module rename | Rules 2, 4, 5 and 9, and the `imports`, `types` and `test` stages |
| ADR-0001 | Rule 8h |
| `adr_namespace`, or an own ADR outside it | Rule 8m; a new bare ADR, rule H3 of the `readme-sections` stage |
| The ledger file | Rule 8i |
| An old name anywhere else outside history | Rule 9 |
| `make graph-refresh` | The wrapper exits 3 |

**How rule 9 matches the maintainer** (ADR-0040). The maintainer's full name always blocks as a phrase, in any case. Each word of it also blocks on its own, in its exact case as written in `project.toml`, unless the scanned files use that word in lowercase as a whole word: a word the project's prose uses in lowercase is vocabulary, not a name. So a name made of common words passes in a fresh copy, and the whole name still blocks wherever it appears. Words of 3 characters or fewer keep their exact-case match. The cost: a maintainer word that appears in lowercase anywhere in the scanned files is no longer matched alone.

No check reads prose, so a sentence that describes the base repo without naming it can survive. `README.md` lines 5-9 are the known case. `docs/ROADMAP.md` is edited by the human, by hand or through a signed accept's bookkeeping commit (ADR-0030).

## The license

A copy keeps MIT and the existing notice unless it chooses otherwise. MIT requires the notice "in all copies or substantial portions", so while a substantial part of this base repo remains, removing the notice is not a rename step. This table is what the checks accept, not legal advice.

| You want | Edit | What the checks then require |
|---|---|---|
| To keep MIT and the holder (the default) | Nothing | Rule 8k holds as it is |
| Your own name too | In `LICENSE`, add `Copyright (c) <year> <your name>` directly below the existing notice. Set `copyright_holder` to your name | Rule 8k requires a line naming the new holder, and its text check ignores the notice lines. Rule 9 now blocks your name in prose |
| Another license | Set `pyproject.toml` `license` to an SPDX expression or `LicenseRef-<name>`. Update the `License:` line in `README.md`. Put your terms in `LICENSE`, with `Copyright (c) <year> <copyright_holder>` on a line of its own and the existing notice and MIT text below them | Rule 8k no longer pins the text, still requires the holder's line, and blocks the MIT text under any other field. Rule 8l requires the `README.md` line. `uv.lock` does not change |

**What no check can do:** tell a lawful change from a wrongful one. A copy that edits both `copyright_holder` and the notice passes, and so does a new license that drops the existing MIT text. Both are decisions for a person who holds the rights, or has advice.

## Optional hardening: the guard's root layer

The guard (ADR-0056) bounds an Orchestrator that uses the runner, and detects one that does not. The runner installs nothing below. The first two steps need root, and each one is the human's choice:

- `sudo chattr +i tools/prism/guard.py tools/prism/guard.toml` makes them immutable to this user, and `sudo chattr +a ~/.local/state/prism-guard/journal.jsonl` makes the journal append-only. Only root clears either, so clear them before you edit those files or pull a change to them.
- A vendor's managed settings, such as Claude Code's `/etc/claude-code/managed-settings.json`, which user and project settings cannot override.
- A spend limit at the vendor. The runner has none (ADR-0064).
- Branch protection on the remote's default branch.

`.venv/bin/python -I -B -S tools/prism/agent-run.py guard status` reports the posture. A member of the `lxd` group, or a user for whom `sudo -n true` succeeds, can become root, which voids every root-owned layer above.

## Move to a new dev machine

1. Set `dev_host` and `dev_checkout` in `tools/prism/project.toml`, and `chrome_profile` if the browser's profile differs there. The last segment of `dev_checkout` must stay the repository's name.
2. Follow [`INSTALL.md`](../INSTALL.md) from the top. It checks the tools and existing project configuration. Do not reinitialize a finished project with new answers merely because it moved.

Nothing else outside history names the dev host, and rule 9 keeps it that way.

## What a project adds on a new machine

`INSTALL.md` names no project, so a copy inherits it unchanged. On top of it, a project:

- **Adds its own tools:** a row and a step in INSTALL.md, and an entry in the tables in `tools/prism/doctor-check.py`. Both need approval.
- **Keeps its own pins:** a bump edits the `Makefile`, `.github/workflows/verify.yml` and INSTALL.md's block for that tool. `make doctor` reports a block left behind.
- **With `ui = true`, installs the browser build** and records its sha256 for that machine's architecture (ADR-0013).
- **With `target = true`, sets the `pass_env` variables** in that machine's environment, never in the repo (ADR-0014). `make doctor` does not check them.
