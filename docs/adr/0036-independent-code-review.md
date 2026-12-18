---
id: "0036"
title: "Independent code review"
status: accepted
date: 2026-11-19
deciders: [Justin Bodnar]
governs: [all]
notes: "Extends ADR-0024 (the table's schema), ADR-0026 (a new gate and two developer statuses), ADR-0030 (the ledger line's field set) and ADR-0033 (the table record under schema 6). Their bodies are unchanged; this ADR alone records the extensions. Amended in place by 1.43b while proposed: schema 5 dropped but for one bounded read, the two vendors' review tables, a reviewer with no dollar cap, and make init's reviewer."
---

# ADR-0036: Independent code review

- **Status:** Accepted
- **Date:** 2026-11-19
- **Deciders:** Justin Bodnar

## Context

`docs/ROADMAP.md` Session 1.43 (line 53) asks for an independent code review: after the developer finishes and before the Orchestrator's review of the session report, a fresh, read-only reviewer reviews the developer's diff against the approved Prompt #2, using that agent's built-in review mode, declared per agent in `agents.toml`. The human decided on 2026-11-19 that the review is part of every run, not optional, and a blocking gate: every finding goes back to the developer, a minor may be declined with a stated reason and a major may not, and a major still open stops the cycle like a red gate. The caps are $10 and 1800 s per review run, with one retry per round, and review fixes share the developer's three attempts.

The human split 1.43 in two. The supervisor that runs a cycle is HEAD's code, and before this session its `parse_table` accepted only `schema = 5`, with closed key sets. A commit that moved this repo's table to a new schema would therefore turn the ADR-0033 table record red in its own cycle. So 1.43a, this ADR's session, adds the review and schema 6 parsing beside schema 5, and this repo's table stays at schema 5. 1.43b moves this repo's table to schema 6 with its `[reviewer]` (claude-code, claude-opus-5-5, xhigh, 1800 s, $10) and each agent's review table, brings `make init`, `INSTALL.md`, `docs/SETUP.md` and `docs/DOWNSTREAM.md`, and drops schema 5. The human decided for 1.43b that Claude Code's and Codex's own reviews are both reviewer options, that a Codex reviewer works now, with no dollar cap and only its 1800 s limit, and is never run against a real Codex, and that 1.43b's own cycle is not reviewed after the fact.

Three facts about Codex were measured on this host for 1.43b with codex-cli 0.166.0, from `--help` only and with no model call, and reached 1.43b in its approved Prompt #2. The top-level `codex review` takes `-c`, `--commit`, `--base`, `--uncommitted`, `--title` and a prompt, and has no `-m`, `--json` or `--ephemeral`. `codex exec review` takes `-m`, `-c`, `--ephemeral`, `--ignore-user-config`, `--ignore-rules`, `--json`, `-o`, `--commit` and `--dangerously-bypass-approvals-and-sandbox`, among others, and has no `-s`. `codex exec` takes `-s`, `--ephemeral`, `--ignore-user-config`, `--ignore-rules`, `--json` and `-o`.

Two facts were measured on this host on 2026-11-19, outside the developer's sandbox, and reached this session in its approved Prompt #2. `/code-review low HEAD~1..HEAD` on stdin ran under `claude -p --output-format stream-json --verbose --permission-mode plan --permission-prompts none --no-session-persistence` and exited 0, and `--json-schema` did not apply to it. A second call with `--tools=` and `--json-schema`, given the review's text, returned structured output. `claude --help` on 2.1.328 lists `--setting-sources`, `--tools`, `--json-schema`, `--bare` and `--disable-slash-commands`. OpenAI's CLI reference lists `codex review`'s `--commit`, `--base`, `--uncommitted` and a custom prompt as mutually exclusive, so Prompt #2 cannot ride along with `codex review --commit`. Codex is not installed in the developer's sandbox, so nothing about `codex review` was measured.

## Decision

### 1. Where the review runs

The review is a recorded gate, `gates.review`, inside the gate stage: after the self-tests and `make secrets-history`, and before `make deploy`. It runs only on a commit every earlier gate passed, so no paid review is spent on a commit `make verify` already refuses, and `make deploy` never runs on an unreviewed or blocked commit, because deploy is skipped after any red. A red table record or a red self-test still goes back first; the review then runs on the fixed commit. A fix amends the one feature commit, so what is reviewed is always the commit that would be pushed, and `reviewed_commit` names it.

### 2. What the reviewer gets

A throwaway repository outside the checkout with two commits: `git archive` of `head_start`, then `git archive` of the feature commit with its real message, so `HEAD~1..HEAD` is exactly the developer's diff. It has no remote, no real history, no `.prism` and no ledger. The runner compares both trees with git's own and fails the run closed on a difference, which an `export-ignore` or `export-subst` attribute causes. `.review/prompt2.md` (the approved Prompt #2) and `.review/commit-message.txt` sit in the copy, excluded from its status.

### 3. One review run is two calls

Call A is the review: the vendor's built-in where the agent's table says `mode = "builtin"`, from `builtin_stdin` on the agent's own argv (`/code-review {level} {base}..{head}`, the measured form, with the copy's own commits; anything else the table writes after it goes too, so a table can point the built-in at `.review/prompt2.md`) or from `builtin_argv`; or the runner's fixed review prompt, which names `.review/prompt2.md`. Call B has the agent's tools off (`extract_args`, `--tools=` for claude-code), is given A's text, and answers with one JSON object, `{"schema": 1, "findings": [...], "earlier": [...]}`, which the runner validates itself. `--json-schema` is not used: it did not apply to the built-in, a run without valid structured output has no such field, and `codex review` has no output flag, so validation in the runner is the one check that works for every vendor. Both calls share one deadline (the reviewer's `timeout_s`) and one cap (its `max_budget_usd`; B's cap is what A left).

A round has `REVIEW_RUNS = 2` runs. A built-in that exits non-zero, ends with no success, or gives under 80 characters of text is `builtin_failed`, and where `fallback = "prompt"` the second run is the runner's prompt; any other failure retries the same mode. A `violated` run is never retried. If neither run answers, the review is `failed`, the session is reported with the developer's status `review_failed`, and nothing is fed back, because there is nothing to fix. The worst case is 3 rounds of 2 runs at $10, $60 a cycle beyond the developer's own caps.

### 4. Severity is the runner's, and can only be raised

A finding counts only when it is anchored where it says. A code anchor is a `path`, a `line` and a `quote` of at least 12 characters that is in that line and the four after it, read from git at the reviewed commit, never from the reviewer's copy. A plan anchor, for something Prompt #2 asks for that the diff misses, has no path or line and its quote is in Prompt #2. Problem and quote text is printable ASCII of at most 400 characters. Anything else is `dropped`: counted, and shown with why in `report.md` and `status`, never blocking and never erased. At most 40 findings are kept, majors first, and the surplus is counted as dropped.

A finding's severity is the higher of its category's and the severity the reviewer states:

| Category | Severity |
|---|---|
| `correctness`, `security`, `contract`, `gate_bypass` | major |
| `maintainability`, `tests`, `docs`, `style` | minor |
| any other, or none, when anchored | major |

A stated `minor`, `low`, `nit`, `info`, `trivial` or `suggestion` raises nothing, and any other stated word raises a finding to major, so an unknown word fails closed. A finding's id is the first 12 hex digits of sha256 of its category, path and flattened quote, so a later round can name it.

### 5. Rounds, declines and the three attempts

A review feedback is one of the developer's three attempts, shared with a red hook, a red self-test and a red table. Every open finding goes back, majors first, with its id, severity, category, place and problem. From round 2 on, call B is given every earlier finding still open, by id, and marks each `resolved` or `open`; one it leaves out stays open, and only `resolved` makes it `fixed`. A declined minor raised again stays declined.

A minor may be declined with one line in the developer's final message: `decline <id> <reason>`, the reason 8 to 200 printable ASCII characters with no AI attribution. A decline of a major, of an id that is no finding of the round fed back, or with a bad reason is recorded with `accepted: false` and why, and the finding stays open. An attempt that changes nothing settles the review: with no major open it is green, open minors are recorded as `open_minor`, and `make deploy` then runs; with a major open the session is `review_blocked`. On the last attempt the review is green with no major open, and red otherwise, which reports the session as `review_blocked`. A fix that needs a file outside Prompt #2 is `violated`, as ADR-0026 has it, and a review fix never widens the approved list: the human plans again with a new Prompt #2. There is no human override of a single finding.

### 6. The reviewer is read-only, by layers

None of these counts alone. In the overlay and read-only levels the copy is bound read-only in the judge's profile, with no checkout, and each of the reviewer agent's `transcript_paths` gets a private empty directory, so a reviewer of the developer's own vendor cannot read the developer's session. The agent's read-only flags apply, and never count as enforcement. After each run the runner hashes the copy and compares the real checkout's snapshot, and any difference is `violated`, at every level. `isolate_args` keeps repository-supplied settings out, `--setting-sources user` for claude-code, because the diff is the developer's and a headless run otherwise loads a repository's hooks and servers without a trust dialog. With no bubblewrap the reviewer runs only under the session's signed waiver, and a `builtin_argv` review is refused there, because its only read-only guard would be its own flag.

The extraction call gets only `extract_args`, so every agent's `extract_args` repeats its `isolate_args`, plus its tools-off flag where it has one: `--setting-sources user --tools=` for claude-code. Codex's `isolate_args` and `extract_args` are `--ignore-rules`, which skips user and project execpolicy rules files, as OpenAI's non-interactive guide says it is for. Its user `config.toml` stays loaded, so `--ignore-user-config` is not used. The copy is a fresh path no one has trusted, and OpenAI's advanced configuration page says project `.codex/` layers (config, hooks and rules) load only for a trusted project; that was not measured. Codex's `transcript_paths` are `~/.codex/sessions`, `history.jsonl`, `session_index.jsonl` and `shell_snapshots`, the transcripts its `volatile` list already names; `auth.json` and `config.toml` stay readable, because Codex reads them to start and to log in. Its `*.sqlite*` files are not masked: OpenAI's configuration reference says they hold "the SQLite-backed state DB used by agent jobs and other resumable runtime state", which Codex opens and writes as it starts, their names carry a version number that a fixed path cannot name, and an empty read-only file over one would likely stop it from starting. Every planner's and the developer's binds are unchanged, because only `tree_argv`, the judge's and the reviewer's profile, reads `transcript_paths`, and the judge's are claude-code's, as before.

Before any paid developer run, `implement` refuses a declared reviewer that is not installed, is installed outside its `install_paths`, or is not logged in, so a missing reviewer costs nothing.

### 7. Schema 6; schema 5 dropped by 1.43b

`agents.toml` is schema 6. 1.43b dropped schema 5: `load_table`, `parse_table` and so every live read refuse it, saying it was dropped and pointing to `docs/DOWNSTREAM.md`, and a committed table is read the same way, so a schema-5 commit is a red table record. One separate legacy parse keeps schema 5's exact closed key sets, so a schema-5 file holding `[reviewer]` or a `review` table is refused there too. Only `table_at` reaches it, and only for the table approved at a session's `head_start`, in the table record's comparison and in accept's two checks; section 8 bounds what accept may conclude from it. Schema 6 requires a top-level `[reviewer]` with the keys of `[developer]` and `[judge]`, whose agent is enabled, has model and effort flags, `transcript_paths`, a known output parser and a review mode other than `none`, and an `[agents.<name>.review]` table for every agent, every key required: `mode` (`builtin`, `prompt` or `none`), `fallback` (`prompt` or `none`, `prompt` only for `builtin`), `level` (`low`, `medium`, `high` or `xhigh`; `max` and `ultra` are a human's explicit ask, never the table's), `builtin_stdin` or `builtin_argv` (exactly one for `builtin`, neither otherwise, with only the placeholders `{level}`, `{base}`, `{head}`, `{model}`, `{effort}` and `{usd}`, never `{args}`), `isolate_args` and `extract_args`, none holding a flag that turns a sandbox off. A committed schema-6 table parses, so the ADR-0033 table record stays green when a commit moves the table from 5 to 6. `make agents-check` prints the reviewer's line, fails when it is not installed, and counts its review flags, `builtin_argv`'s words included, in flag drift.

1.43b declares both vendors' reviews, each `mode = "builtin"`, `fallback = "prompt"` and `level = "high"`. Claude Code's is `/code-review {level} {base}..{head}` on stdin with `--setting-sources user`. Codex's `builtin_argv` is `codex exec review -c sandbox_mode="danger-full-access" --ignore-rules -m {model} -c model_reasoning_effort="{effort}" --ephemeral --commit {head}`. The top-level `codex review` has no `-m`, so it could not run as the reviewer's model. A raw command gets nothing from the agent's argv, so its model and effort ride in it. Codex's own sandbox is bubblewrap, which cannot nest, so inside the runner's it must be off, as `readonly_args` turns it off with `-s danger-full-access`. `exec review` has no `-s`, and `--dangerously-bypass-approvals-and-sandbox` is a flag no review list may hold. The config override is the equivalent: OpenAI's configuration reference lists `sandbox_mode` as `read-only`, `workspace-write` or `danger-full-access`, and its advanced page says a `--config` value is parsed as TOML and overrides `config.toml` for that run. That token is one the sandbox-off check does not name, and it is acceptable only because a `builtin_argv` review never runs outside the outer sandbox (section 6); `help_skip` names it, because no help page lists a config value. Its stdout is read as the review's text, with no `--json`: OpenAI's non-interactive guide says `codex exec` prints only the final agent message to stdout and streams progress to stderr, while `--json` would make stdout an event stream that the raw path does not parse, in a shape `exec review` was never measured in. Either way it reports no cost. The fallback is the runner's prompt through `codex exec --json`, and the findings call is `codex exec --json`.

The reviewer's caps are its own. An agent with no `budget_flag` has no native cost cap, so its reviewer's `max_budget_usd = 0.0` means no dollar cap: the review and findings calls skip the runner's numeric cap checks, the shared `timeout_s` deadline still holds, and a budget failure the vendor reports still counts as `over_budget`. A positive cap is checked as before. A Codex reviewer is such a reviewer.

`make init` sets `[reviewer]` from `reviewer_agent` (INSTALL.md), stdlib only, as it sets `[developer]`. An agent can review when the runner would take it as `[reviewer]` and `reviewer_problem` could pass for it: enabled, a review mode other than `none`, model and effort flags, `transcript_paths`, a known output parser, a non-empty `models` list and a login check that runs something; here that is claude-code and codex. It is installed by the runner's own rule, `shutil.which` on the `PATH` make passes, inside its `install_paths`. The default is claude-code when it can review and is installed, else `secrets.choice` over the sorted ones that are, drawn once into the answers template, so the preview and the confirmed run read the same answer and a rerun never draws again. `none`, an unknown agent and one that cannot review are refused, and with none installed init refuses before it writes anything; a named one that is not installed here is a warning. The model and effort are the agent's first `models` and `efforts` unless the answers say, `timeout_s` is 1800, and `max_budget_usd` is 10.0 for an agent with a `budget_flag`, else 0.0.

### 8. What a session records, and what accept requires

`gates.review` holds the record, and `review/review.json` holds the same, whose sha256 the record names; per-run evidence is under `review/<round>-<run>/`. `gates_sha256` hashes the whole `gates` object, so the signed accept binds every finding, decline and reason. A supervisor before the drop recorded `not_declared` under a schema-5 table, which is not red; this runner never writes it, and a table with no `[reviewer]`, which only the legacy read can yield, is a table error, recorded as a failed review. `not_declared` stays as vocabulary that `report.md`, `status` and the ledger line read and report. A session an older supervisor wrote has no record, and `report.md` and `status` say `no record`, never passed. `accept` requires a review, failing closed, with one exception: the cycle that moved its table from 5 to 6, which is 1.43b's. All of these must hold: the table approved at `head_start` is schema 5 and holds no `[reviewer]` and no review table, the session's record says `not_declared`, and the committed table is schema 6 and declares a `[reviewer]`. A schema-5 approval with no record or any other record, an approved table that cannot be read, and a schema-6 approval recorded `not_declared` all need a review. A required review must be green, of the very commit accepted, with `review.json` matching the record. The bound is the record and git, not a list of hashes, so a copy of this repo with none of its history closes the same way. This departs on purpose from ADR-0033's rule that a missing table record is not red: there, a missing record cannot hide a skipped paid gate, and here it could.

### 9. The ledger line

ADR-0030 fixes the line's fields, and `v` stays 1. The line gains one optional top-level object, `review`, shaped like `judge`: `outcome` (`passed`, `blocked`, `failed`, `not_declared` or `no_record`), `agent`, `agent_version`, `requested`, `mode_used`, `rounds`, `runs`, `findings` (`major`, `minor`, `dropped`), `fixed`, `declined`, `open_minor`, `cost_usd` and `seconds`. It holds counts, never a reason's text, and no key holds a secret scanner's keyword. A line written before this ADR has none, and `recommend` reads both and refuses a line whose `review` is not an object.

### 10. 1.43a's and 1.43b's own cycles

The supervisor that runs 1.43a's cycle is HEAD's, from before this ADR: it writes no `gates.review`, and the table at that `head_start` is schema 5. 1.43a's session therefore closes with `no record` in `status` and `no_record` in its ledger line. 1.43b's cycle runs on 1.43a's supervisor under the schema-5 table it starts with, records `not_declared`, and closes through section 8's exception, with `not_declared` in its ledger line. It is not reviewed after the fact, and no runner command exists for that. The first cycle after it is the first one a review gates. The legacy read and its exception can go in a later session, once no session approved under schema 5 is left to close.

## Consequences

- The review gates every cycle from the one after 1.43b's, here and in every copy: the table is schema 6, and no table can declare no reviewer. A copy whose table is still schema 5 refuses every start until it moves (`docs/DOWNSTREAM.md`).
- A Codex reviewer has no dollar cap, only its time limit, so one review's cost is bounded by 1800 s per run, not by dollars.
- ADR-0026 gains a gate, `review`, and two developer statuses, `review_blocked` and `review_failed`; ADR-0024's table gains schema 6; ADR-0030's ledger line gains `review`; and ADR-0033's table record parses schema 6. Each extension is recorded here and nowhere else.
- A reviewer outage after a good developer run means a whole new cycle: there is no verb that runs only the review again. A false-positive major also means a new cycle, with a new Prompt #2.
- A minors-only round still spends a developer attempt and a review, unless it is the last attempt, because every finding goes back.
- The category is a model's judgement. Grounding bounds what a reviewer can invent, not what it misclassifies, and a reviewer that misses a bug passes it. The review replaces no gate.
- A reviewer of the developer's vendor shares that vendor's state roots, which are not scanned for its run, as for the judge's. Whether a fresh-directory `claude -p` creates a project memory directory there is unmeasured.
- A `builtin_argv` command reports no cost, so its run's cap cannot be checked; its findings call still runs under the agent's own cap. Whether `/code-review` honours anything beyond its arguments is unmeasured until the first real run.
- Unmeasured against a real Codex, which no self-test runs: `codex exec review` itself, its exit codes, whether `-c sandbox_mode` turns its sandbox off inside bubblewrap as `-s` does, that its stdout holds only the final message, whether Codex starts and logs in with an empty read-only `history.jsonl` and `session_index.jsonl` over the real ones, and what its unmasked `*.sqlite*` state holds of a session's text.
- Reconsider when a vendor's review mode can return structured findings by itself, when one finding needs a signed human waiver, or when no session approved under schema 5 is left to close, which retires the legacy read.

## Alternatives considered

- **Dropping an anchored finding of an unknown category.** Rejected: it fails open, so a reviewer's new word could silently erase a real problem.
- **Ignoring the reviewer's stated severity.** Rejected: the reviewer may only raise a finding, never lower one below its category.
- **Treating an earlier finding a later round leaves out as resolved.** Rejected: silence is not a fix, so it stays open.
- **`--json-schema` for the findings.** Rejected: it did not apply to the built-in, an invalid run has no structured field, and Codex's review has no such flag.
- **The review before the self-tests, or after deploy.** Rejected: a paid review of a commit `make verify` refuses is wasted, and deploy must never run on an unreviewed commit.
- **Review fixes with their own attempts.** Rejected: the human chose to share the three.
- **A human override of one false-positive major, and a verb that reruns only the review.** Not requested, so out of scope.
- **Moving this repo's table to schema 6 in 1.43a.** Rejected: HEAD's supervisor would read it as a red table record in this very cycle; 1.43b does it.
- **A pinned list of schema-5 table hashes for the legacy read.** Rejected: a copy of this repo has none of its commits, so no self-test could exercise it. The record and git bound it instead (section 8).
- **The top-level `codex review` as Codex's built-in.** Rejected: it has no `-m`, so it would not run as the reviewer's model.
- **A seeded, repeatable pick for init's default reviewer.** Rejected: it is not random. The pick is drawn once, into the answers template.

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

- `docs/ROADMAP.md` line 53 (Session 1.43) and the human's split into 1.43a and 1.43b.
- [ADR-0024](0024-agent-runner.md), the table; [ADR-0026](0026-implementation-phase.md), the implementation phase and its gates; [ADR-0030](0030-hands-off-loop-part-2.md), the judge, the ledger line and its keys; [ADR-0033](0033-self-tests-a-commit-adds.md), the table record.
- OWASP GenAI, LLM01 Prompt Injection, <https://genai.owasp.org/llmrisk/llm01-prompt-injection/>: untrusted content and deterministic output validation.
- Claude Code, "Run Claude Code programmatically", <https://code.claude.com/docs/en/headless>, and "Configure permissions", <https://code.claude.com/docs/en/permissions.md>, section "What runs before you trust a folder": `--setting-sources user`.
- OpenAI Codex CLI reference, <https://developers.openai.com/codex/cli/reference>: `codex review`'s target options.
- OpenAI Codex configuration reference, <https://developers.openai.com/codex/config-reference>: `sandbox_mode`'s three values and `sqlite_home`'s state DB; and advanced configuration, <https://developers.openai.com/codex/config-advanced>: `--config` values parsed as TOML, `history.jsonl`, and project layers loaded only for a trusted project.
- OpenAI Codex non-interactive mode, <https://developers.openai.com/codex/noninteractive>: `codex exec` prints only the final agent message to stdout, `--json` makes stdout an event stream, and what `--ephemeral`, `--ignore-user-config` and `--ignore-rules` do. The three OpenAI pages were read on 2026-11-20.
- **The measurements:** made on this host on 2026-11-19, outside the developer's sandbox, and carried in the approved Prompt #2 for session 20261119-135736-bb306a; the Codex help pages were read on this host for 1.43b and carried in its approved Prompt #2.
