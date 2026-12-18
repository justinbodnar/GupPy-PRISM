# Planner ledger

A record of which model produced which ROADMAP session plan, and how well that plan held up.

`ORCHESTRATOR.md` asks the Orchestrator to take each plan's model and effort from the runner's record and to remember which versions are better or worse. That memory dies with the session that formed it. This directory is where it gets written down instead, so the question of how the models have been performing is answered from records rather than recollection.

## One file per repository

A repository's ledger file is named for its origin remote, with the `.git` suffix dropped:

```sh
basename -s .git "$(git remote get-url origin)"
```

The file is `ledger/<that name>.md`. The first Orchestrator session on a clone creates it if it is missing, and it is the only file in this directory that clone ever writes to.

Every other `.md` file here belongs to a different repository. This repository is a template or a copy of one: a downstream project copies the base repo once, inheriting the base repo's ledger file along with everything else in the tree, and may take the base repo's later changes by git merge (`docs/DOWNSTREAM.md`). An inherited file is history — the record of how the template was built, useful to read and never to correct, extend, or prune from the inheriting repository. Each ledger file has exactly one writer: the inheriting repository never writes the inherited file, and a template merge extends it only with the template's own lines. A merge resolution that put two writers' lines in one file would fail rule H6 against one of the merge's parents (`docs/GATES.md`).

## When a line is written

One line per ROADMAP session, appended only after the human accepts the session as complete: since ADR-0030, by the runner's bookkeeping commit, which the human's signed accept covers. Not when a plan is chosen, not when the gate goes green, not when the commit lands — acceptance is the trigger, so a line exists only for work the human has signed off on.

Once appended, a line is never edited and never deleted, and the gate holds to that: the readme-sections stage refuses a commit that edits, truncates or deletes any file here but this README, and CI fails a push that brings a commit doing so (rule H6, `docs/GATES.md`). A mistaken entry stays as written. The ledger is only worth consulting if nothing in it has been tidied after the fact.

## Line format

```text
<YYYY-MM-DD> - Session <n> - <Model effort> (<tags>) - <Model effort> (<tags>) - ...
```

One `<Model effort> (<tags>)` entry per LLM that produced a plan for that session, in planner order. Tags inside the parentheses are separated by a comma and a space.

Illustration only, not a real entry:

```text
2026-09-06 - Session 1.05 - Opus 5 max (most in-depth, chosen, impl: clean) - Fable 5.1 high (errors: 2) - Sonnet 5 medium (cont)
```

## Tags

The vocabulary is closed. Nothing outside this table goes inside the parentheses.

| Tag | Written when |
|---|---|
| `errors: N` | N factual claims the plan made about this repository were shown wrong in review. Omitted when there were none. |
| `most in-depth` | This plan found the most things nobody asked about. At most one per session. |
| `chosen` | This plan is the one that got implemented. One per session. |
| `impl: clean` | The implementation ran the gate green on the first run, with no scope violation and no browser defect. |
| `impl: rework: N` | It did not, and N defects had to be fixed. |
| `cont` | The session that produced this plan was not fresh. Omitted when it was. |

`impl: clean` and `impl: rework: N` describe how the implementation went, so they sit on the `chosen` entry and nowhere else.

Two tags carry meaning by absence: no `errors` tag means the review found no false claims, and no `cont` tag means the session was fresh. Neither is ever written as a zero or as a negation.

## Where the model and effort come from

The runner records them, so nobody uploads or names a plan file. Each planner's agent, model and effort are in `.prism/sessions/<id>/state.json`: `requested` is what `agent-run draft --planner` was given, and `reported` is what the agent's own stream said it ran. Take each of the model and the effort from `reported` where the agent reports it, else from `requested`, and never from a model's account of itself in its plan (ORCHESTRATOR.md Step 8 and 10.2). A value neither names is unknown, and is never filled in from the other.

Each plan is `.prism/sessions/<id>/planners/<n>-<agent>/plan.md`, and `n` gives the order the entries appear on the line. A planner's `fresh` in `state.json` says whether its session was fresh, which is where the `cont` tag comes from.

| `state.json` | Field | Tag |
|---|---|---|
| `reported` model `claude-opus-5-5`, `requested` effort `xhigh`, `fresh: true` | `Opus 5.5 xhigh` | none |
| `requested` model `claude-sonnet-5-5` and effort `high`, nothing reported, `fresh: true` | `Sonnet 5.5 high` | none |
| as above, `fresh: false` | `Sonnet 5.5 high` | `cont` |

Write the model and effort the way they are normally written — capitalised, with the id's hyphens turned back into spaces. This format is history: since Session 1.40b, `ledger/<repo>.md` stays for rule 8i and gets no new line, and each session's record is the JSONL line below (ADR-0030).

## The runner's JSONL line (ADR-0030)

`ledger/<repo>.jsonl` holds one JSON object per accepted session, one per line, written only by the runner. After the judge scores the plans, `agent-run.py close-draft <id>` drafts the line, the human reads its exact bytes in the accept file and signs it, and `agent-run.py bookkeep <id>` appends exactly those bytes plus a newline in the bookkeeping commit, `Bookkeeping for session <id>`, with the signed ROADMAP change and any ADR flip. `push` refuses a bookkeeping commit whose tree is not exactly that.

The line is compact JSON with sorted keys and ASCII escapes. ADR-0030 fixes its fields: `v` (1), `date`, `session`, `repo`, `roadmap`, `task_type`, `topics`, `request_sha256`, `base`, `commit` and `outcome`; `planners`, each with its agent, versions, requested and reported model and effort, status (`cut_off` for one stopped once the others had ended with a plan usable, with its real seconds and cost, ADR-0041), enforcement, `fresh`, `chosen`, `usage`, cost, seconds and `judge` (the grounded counts `errors`, `unique_findings`, `adopted` and `dropped`, or null when no judge run scored); `choice`; `judge`, the judge's own identity, outcome, cost and run count; `developer`; `gates`; and `approvals`. ADR-0036 adds one top-level object, `review`, the independent review's result, shaped like `judge`: `outcome` (`passed`, `blocked`, `failed`, `switched_off` when the human typed the approval code with `-off` (ADR-0041), `not_declared` when the approved table is schema 5 and declares no reviewer, or `no_record` for a session an older supervisor wrote), `agent`, `agent_version`, `requested` (model and effort), `mode_used` (`builtin` or `prompt`), `rounds`, `runs`, `findings` (the counts `major`, `minor` and `dropped`), `fixed`, `declined`, `open_minor`, `minors` (each minor the reviewer rated minor, never sent back: its `id`, `category`, `path`, `line`, `state` and `category_major`, true where its category would make it major, ADR-0041), `cost_usd` and `seconds`. It holds counts and places only, never a finding's or a decline's text, which stay in the session's `review/review.json` and `report.md`. A line written before ADR-0036 has no `review`, and `recommend` reads both, refusing a line whose `review` is not an object. No key holds a word a secret scanner keys on (`token`, `secret`, `key` and the rest of gitleaks' generic keywords), and `close-draft` also runs the repo's gitleaks config over the line, so the bookkeeping commit's secrets stage cannot fail after the human has signed. `agent-run.py recommend` reads this file.

## Answering "how have the models been performing"

Read the file and count. Do not summarise from memory of the last session or two.

1. Group the entries by model, then by effort within each model. `Opus 5 max` and `Opus 5 medium` are separate groups; collapsing them hides what the question is usually really asking.
2. Count the tags in each group.
3. State the sample size behind every number reported. "2 errors across 9 plans" and "2 errors across 2 plans" are opposite findings, and because tags are omitted when zero, a raw tag count means nothing without its denominator.
4. Keep plan quality and implementation quality apart. `most in-depth` and `errors` measure the plan; `impl: clean` and `impl: rework: N` measure what happened after. They also have different denominators — every plan is reviewed, but only the `chosen` one is implemented, so a model's implementation sample is always smaller than its plan sample and is often still too small to carry a claim.

Report what the counts say and stop there. Where a group is too thin to support a conclusion, say so instead of ranking it.
