---
id: "0030"
title: "Hands-off loop, part 2"
status: accepted
date: 2026-11-13
deciders: [Justin Bodnar]
governs: [all]
notes: "Implements ROADMAP L50 (Session 1.40b). It changes the ledger line ADR-0023 section 5 drafted, and records where it departs from ADR-0006, ADR-0019, ADR-0023, ADR-0024, ADR-0026, ADR-0027, ADR-0028 and ADR-0029 (deviations D54 to D62). Those ADRs' bodies are unchanged. ADR-0032 replaces section 5's no-prompt push preflight and pasted block, D60, the FIDO2 push-credential residual and the rejected `finish` verb with one `close` command (D63 to D67)."
---

# ADR-0030: Hands-off loop, part 2

- **Status:** Accepted
- **Date:** 2026-11-13
- **Deciders:** Justin Bodnar

## Context

After ADR-0029 a verified cycle still ended with the human writing the ledger line and the ROADMAP Completed stamp by hand, in one bookkeeping commit. No plan was ever scored: the draft line carried `"judge": null`, `ledger/<repo>.jsonl` did not exist, and `recommend` had no history to rank on. ROADMAP L50 moves all of that to the runner, under the human's one signature, and adds three more things: a red self-test after the commit goes back to the developer, push transport needs no second prompt, and the Orchestrator reports the pushed commit's CI result.

Four constraints shape the design:

- The human signs once per cycle, with the approval key, after `cat` shows every byte. Whatever the runner writes after that signature must be exactly what was signed.
- The judge is another model. Its output is untrusted, it may favour its own family or the first plan it reads [2] [3], and it must not learn which planner wrote which plan from the runner's own files.
- The bookkeeping commit runs the pre-commit hook like any other. A ledger line its `secrets` stage refuses would fail after the human has signed.
- This cycle is drafted and implemented by the 1.40a.1 runner and closed by this one, so nothing before `reported` may change shape.

## Decision

### 1. The judge

`agent-run.py judge <id>` is the Orchestrator's. It needs phase `reported`, every gate green and a commit, and runs on the detached supervisor, as `start` does, so `wait` and `status` work. The judge is fixed in `[judge]` in `tools/prism/agents.toml`: claude-code, `claude-sonnet-5-5`, effort `high`, 1800 s, a $5 cap. Only the human changes it. A second run is allowed only after a failed first one, so a cycle spends at most $10 on judging.

Its working directory is `git archive` of `head_start`, the tree the planners saw, extracted outside the checkout under the overlay root and bound read-only. It has no `.git`. A `.judge/` directory in it holds `request.md`, `prompt1.md`, the plans as `plans/A.md`, `plans/B.md` and so on in an order drawn from `secrets.SystemRandom`, and `prompt2.md`. In `request.md`, `prompt1.md` and `prompt2.md`, each line naming an agent in the table or a model a planner asked for or reported is replaced. The letter map stays in `judge/<n>/map.json` in the session. comparison.md is left out, because it names models.

The judge reuses the planner profile of `[judge].agent` with the checkout not bound at all, so `.prism/` and the real `.git` are absent, `$HOME` a tmpfs, and each path in the agent's new `transcript_paths` covered by a private empty directory or an empty file. On a host with no bubblewrap it runs only with the session's verified waiver, as a planner does, and its record says `detect-only`.

### 2. Grounding, not voting

The judge answers with one JSON object, scores schema 1: for each letter, `errors[]` as `{plan_quote, path, line, repo_text}`, `unique[]` as `{plan_quote}` and `adopted[]` as `{plan_quote, prompt2_quote}`. The runner checks every item and drops the rest as `dropped`:

- each quote, whitespace-normalized and at least 12 characters, is a substring of that plan or of the `prompt2.md` the judge saw;
- an error's path is one file at `head_start`, read through git and never through the judge's copy, which a detect-only judge could edit, and `repo_text` (at least 6 characters) is on that line;
- a unique quote appears in no other plan;
- an item counts once.

The planner's counts are `errors`, `unique_findings`, `adopted` and `dropped`, the shape `judge_of` and `judge_score` read. No check runs code. A run that fails (`malformed`, `timeout`, `over_budget`, `failed`, `crashed`, `sandbox_failed`) never blocks the close: with no scored run, the line records `judge.outcome` and every planner's `judge` is null.

### 3. The ledger line (supersedes ADR-0023 section 5's draft)

`close-draft` writes the line; `v` stays 1, because no row existed and `read_ledger_rows` needs it. The fields are:

- top level: `v`, `date`, `session`, `repo`, `roadmap`, `task_type`, `topics`, `request_sha256`, `base`, `commit`, `outcome` (`accepted`);
- `planners[]`: `n`, `agent`, `agent_version`, `requested`, `reported`, `status`, `usable`, `enforcement`, `fresh`, `chosen`, `usage`, `cost_usd`, `cost_src`, `seconds`, `seconds_src`, and `judge` as above or null;
- `choice`: `planner`, `why` (printable ASCII, at most 400 characters), `override`;
- `judge`: `agent`, `agent_version`, `requested`, `reported`, `outcome`, `enforcement`, `usage`, `cost_usd`, `cost_src`, `seconds`, `runs`;
- `developer`: `agent`, `model`, `effort`, `version`, `attempts`, `outcome`, `rework`, `usage`, `cost_usd`, `seconds`;
- `gates`: `verify`, `history_scan`, `deploy`, `self_tests` as `[name, count]` pairs, `selection`;
- `approvals`: `prompt1`, `prompt2`, `screen`, `comparison`.

gitleaks' default `generic-api-key` rule keys on access, api, auth, key, credential, creds, passwd, password, secret and token, and this repo's config extends the default ruleset [4]. So no key holds one: `tokens` became `usage` with its counts renamed (`input`, `output`, `cache_read_input`, `cache_creation_input`, `src`), `secrets_history` became `history_scan`, and self-test names, one of which is `secrets`, are values. `close-draft` refuses any key that holds a keyword, then runs the repo's gitleaks config over the candidate line and refuses any finding. The line is compact, `sort_keys` and `ensure_ascii`, and `bookkeep` appends exactly those bytes and a newline. `ledger/<repo>.md` stays for rule 8i and gets no new line.

### 4. The ROADMAP change

`close-draft` writes a `prism-roadmap-change 1` file: operations `replace N <sha256 of line N>` and `insert-after N <sha256>`, each followed by `+text` lines and `end`. `--roadmap-stamp ITEM` builds one replace of the one line that starts "Session ITEM - " (the trailing dash and space keep `1.40a` apart from `1.40a.1`), inserting "Completed M/D/YYYY - " after it, with no zero padding, and refuses an item with no line or two, a stamped line, or a line that is not printable ASCII. `--roadmap-change FILE` takes a split or a new line as written. `--no-roadmap` is allowed only for a session with no ROADMAP item. A target line and every new line are printable ASCII, because the accept file is strict ASCII. Operations apply bottom-up, and each anchor is checked against the accepted commit's ROADMAP at `close-draft`, `accept`, `bookkeep` and `push`.

### 5. The signed accept, bookkeeping and push

`accept` writes `prism-accept 2`. It adds `judge_sha256`, `roadmap_change_sha256` and the change's lines verbatim to version 1's fields, and keeps `adr_accept` and the exact `ledger_line`. It refuses with no judge record or no close draft, so a stale block fails before anything is signed. Before it writes anything it runs `git push --dry-run` with every prompt off (empty `GIT_ASKPASS` and `SSH_ASKPASS`, `SSH_ASKPASS_REQUIRE=never`, `GIT_TERMINAL_PROMPT=0`, a new session with no controlling terminal); a push that would need its own passphrase or host-key answer fails there, naming docs/SETUP.md "The push credential". A ref line in the answer proves authentication, so a non-fast-forward is left for push to refuse. The human reads all of it at `cat`, before the one passphrase prompt, which is what OWASP's transaction-authorization guidance asks: show the significant data and bind the signature to it [5].

`bookkeep <id>` is the human's and sits in the block. It verifies the signature through push's own path (approvers from the upstream ref), needs HEAD on the accepted commit, a clean tree and an upstream that has not moved, writes the signed ledger line, ROADMAP change and the flip of each ADR in `adr_accept` (front matter, body Status line and index row, each pattern matched exactly once, or refused), and commits them as `Bookkeeping for session <id>` through the same hook wrapper and gate profile as the runner's commit; the nonce marker proves the hook ran. A red hook restores the three kinds of file and exits 5. On a HEAD that is already exactly the signed bookkeeping commit on the accepted one it does nothing and exits 0, so the block can be pasted again after a failure at `bookkeep` or `push`, appending no second line and making no second commit.

`push` refuses HEAD equal to the accepted commit. On top of the shape check it rebuilds the expected tree in a temporary index (`read-tree` of the commit, the signed contents as blobs, `write-tree`) and requires it to equal `HEAD^{tree}`. Its fetch and push run with every prompt off. The block `close-draft` prints is one `&&` chain: `accept`, `/bin/cat`, `/usr/bin/ssh-keygen -Y sign`, `bookkeep`, `push`.

### 6. A red self-test goes back to the developer

A selected self-test that is red after the runner's commit, with attempts left, is fed back like a red hook: a fixed note naming it and the last 64 KiB of its log, to the developer's own session or a fresh one. The fix lands through the same artifact check, so a path outside Prompt #2 stops the cycle with "the fix needs a file outside Prompt #2: <path>". It is committed with `--amend` through the hook, so the one feature commit's parent stays `head_start`, and every gate runs again with the selection rebuilt for the new commit. The red hook and the red self-test share `MAX_ATTEMPTS = 3`. When they are used up on a red self-test, the session is reported with the developer's status `red_gate`.

### 7. CI

`ci <id>`, after `pushed`, sends `GET /repos/<owner>/<repo>/actions/runs?head_sha=<sha>` to api.github.com over the standard library's HTTPS with default certificate verification [1]. Only runs of `.github/workflows/verify.yml` for exactly the pushed tip count, and a missing run is pending, never green. It exits 0 green, 4 pending, 5 red, 3 with no credential or an unreadable answer. The credential is a fine-grained token restricted to this repository with only Actions read and an expiry [6], in `~/.config/prism/<repo>-ci-read`, mode 0600 and owned by the user, or `ci` refuses. It goes only into the Authorization header. The self-test's one override, `PRISM_CI_API`, is accepted only as `http://127.0.0.1:<port>`.

### 8. How this cycle closes

The 1.40a.1 runner drafts and implements this cycle, and this runner closes it, with no legacy path. That holds because `STATE_SCHEMA` stays 2, no verb before `reported` writes a new state field, no `[[self_tests]]` entry is added or renamed, and the judge record, the ROADMAP change, the final ledger line and the end block are new session files created after `reported`. The old supervisor read `agents.toml` once before the developer ran, so the table's `schema` moving from 4 to 5 does not reach it.

### 9. Rule prose

"Only the human edits docs/ROADMAP.md", "only the human writes the ledger" and "only the human switches an ADR to accepted" become human-approved: by hand, or through a signed accept's bookkeeping commit. AGENTS.md, README.md, PRISM.md, ORCHESTRATOR.md, src/MODULES-README.md, ledger/README.md, docs/adr/README.md, docs/DOWNSTREAM.md, docs/PROBLEMS-TO-TACKLE.md and the readme-sections messages say so. Accepted ADRs keep their bodies, and the departures are below.

### 10. Deviations

| # | From | To | Why |
|---|---|---|---|
| D54 | ADR-0023 section 5: the draft ledger line (`tokens`, `impl`, judge null, filled later) | The field set in section 3, with no key a secret scanner keys on | L50 |
| D55 | ADR-0006 L201, ADR-0019 L94, ADR-0023 L425, L453 and L472, ADR-0027 L47: only the human edits ROADMAP, writes the ledger or accepts an ADR | Human-approved: by hand or through a signed accept's bookkeeping commit | L50 |
| D56 | ADR-0026 and ADR-0029: push allows HEAD equal to the accepted commit, and checks a bookkeeping commit's shape only | Push refuses without the bookkeeping commit and requires its exact signed tree | L50 |
| D57 | ADR-0026: nothing after the commit is fed back to the developer | A red selected self-test is, within `MAX_ATTEMPTS`, by amending the one commit | L50 |
| D58 | ADR-0029: report.md ends with the block, accept then sign then push | report.md says to close; `close-draft` prints the block, with `bookkeep` before `push` | L50 |
| D59 | ADR-0026: `prism-accept 1` | `prism-accept 2`, binding the judge record and the ROADMAP change | L50 |
| D60 | ADR-0026: push's fetch and push may ask for a deploy key's passphrase in the human's terminal | They never prompt, and `accept` preflights the push before anything is signed | Prompt #2 change 1 |
| D61 | ADR-0028 and ledger/README.md: a session's line goes in ledger/<repo>.md | ledger/<repo>.md is frozen; the line is ledger/<repo>.jsonl's | L50 |
| D62 | ADR-0024: `agents.toml` schema 4 | Schema 5, with `[judge]` and the optional per-agent `transcript_paths` | L50 |

## Consequences

- `recommend` finally has history: each accepted cycle adds one judged line, and a grounded count replaces any preference vote.
- The human's whole close is still one paste and one passphrase, and every byte the runner then writes is in what they signed. A rerun after a failure is safe.
- A self-test that goes red after the commit no longer ends the cycle; the developer gets two more tries in all, inside the same cap.
- The CI result reaches the human without them opening GitHub.
- Changing the judge, its caps or the transcript list is a human edit under `tools/prism/`.

Residuals, stated plainly:

- A Sonnet judge scoring Claude planners may still favour its own family [3]. Counting quoted items in a random order narrows that but does not remove it, and a planner's identity can still be guessed from its plan's text, which ROADMAP accepts.
- A quote match proves the words exist, not that the judge's reading of them is right: an "error" whose quote and repository line are both real counts even if the judge misread them.
- On a detect-only host the judge can read anything this user can, as a detect-only planner can.
- The push preflight proves only that a push can authenticate with no prompt. docs/SETUP.md "The push credential" finds no software-only preparation that meets every constraint, because ssh-agent and a key file are usable by any process of the same user, the Orchestrator included; a touch-only FIDO2 key is the one that does, and it is untested on this host.
- The CI token is readable by the Orchestrator, which runs as the same user. It can read this repository's Actions runs and logs, and nothing else.
- gitleaks scans the candidate line as a file, while the bookkeeping commit's `secrets` stage scans the staged diff; the same config and rule apply to both.

## Alternatives considered

- **A single `finish` verb that signs inside runner code.** Rejected: the human's visible `cat` and `ssh-keygen` stay in the pasted `&&` chain (ADR-0029 section 5).
- **Judge checks that run code,** even sandboxed. Rejected: only quote, path and line checks count.
- **A blocking judge.** Rejected: a failed judge records why, and the close goes on.
- **A follow-up repair commit for a red self-test.** Rejected: one feature commit, amended, stays.
- **The CI token or any credential inside the checkout,** `.prism/` included. Rejected.
- **A legacy path for sessions the old runner drafted.** Not needed: section 8's constraints make them indistinguishable.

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

1. GitHub REST API, [List workflow runs for a repository](https://docs.github.com/en/rest/actions/workflow-runs) (`head_sha` filter).
2. Zheng et al., [Judging LLM-as-a-Judge with MT-Bench and Chatbot Arena](https://arxiv.org/abs/2306.05685): position and self-enhancement bias.
3. Panickssery, Bowman and Feng, [LLM Evaluators Recognize and Favor Their Own Generations](https://arxiv.org/abs/2404.13076).
4. gitleaks, [default config](https://raw.githubusercontent.com/gitleaks/gitleaks/master/config/gitleaks.toml), rule `generic-api-key`; `tools/prism/gitleaks.toml` (`useDefault = true`).
5. OWASP, [Transaction Authorization Cheat Sheet](https://cheatsheetseries.owasp.org/cheatsheets/Transaction_Authorization_Cheat_Sheet.html), as cited by ADR-0029.
6. GitHub, [Permissions required for fine-grained personal access tokens](https://docs.github.com/en/rest/authentication/permissions-required-for-fine-grained-personal-access-tokens): Actions read covers `GET /repos/{owner}/{repo}/actions/runs`.
7. OpenBSD manual pages [ssh-agent(1)](https://man.openbsd.org/ssh-agent), [ssh-add(1)](https://man.openbsd.org/ssh-add) and [ssh-keygen(1)](https://man.openbsd.org/ssh-keygen), for docs/SETUP.md "The push credential".
8. ADR-0023, ADR-0026, ADR-0028 and ADR-0029; ROADMAP L50.

## Corrections

**2026-11-16, [ADR-0033](0033-self-tests-a-commit-adds.md) (deviation D68).** A commit may now add a `[[self_tests]]` entry. What that changes above:

- **Section 8:** "no `[[self_tests]]` entry is added or renamed" was a condition of this ADR's own close, and of every close since, because `accept` refused any change to the table's names with a bare `[[self_tests]] changed since`. The gate stage now runs and records each entry a commit adds, and `accept` refuses only a removed or weakened entry, naming each difference, or a table that names other entries than the gates ran: `[[self_tests]] changed since the gates ran: added X; removed Y`. A rename is still refused, as a removed entry and an added one.
- **Section 6:** a red added self-test goes back to the developer as any red self-test does, and a red `gates.table` record goes back the same way, with its problems in place of a log, within the same `MAX_ATTEMPTS`.
