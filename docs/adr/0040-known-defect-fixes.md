---
id: "0040"
title: "Known defect fixes"
status: accepted
date: 2026-11-21
deciders: [Justin Bodnar]
governs: [all]
notes: "Amends ADR-0016 section 4, ADR-0022 section 9, ADR-0023 section 1 and its M2 table, ADR-0031's Decision items 2 and 3, ADR-0034 section 2, ADR-0024 section 6, ADR-0030 section 6 and ADR-0033 section 5, as Decision says. Those ADRs are not edited."
---

# ADR-0040: Known defect fixes

- **Status:** Accepted
- **Date:** 2026-11-21
- **Deciders:** Justin Bodnar

## Context

`docs/ROADMAP.md` Session 1.45 (line 56) asks for the defects ADR-0035 "Defects found" lists, and those found since, to be fixed, each with self-test cases. They are:

1. **Rule 9 and a maintainer named in common words.** `check-structure.sh` made each word of `maintainer` a forbidden name, matched without case (ADR-0016 section 4). A fresh copy whose maintainer's name is two common words, such as the words "mark" and "test", failed `make structure` with 970 errors. Measured in the tracked tree on 2026-11-21: "mark" in lowercase as a whole word on 41 lines and "test" on 1351, "Mark" in exact case on 0 lines and "Test" on 18. An exact-case rule alone still hit 12 lines.
2. **D1.** `make init` refused any remote not on GitHub (ADR-0034 section 2).
3. **F4.** A ROADMAP answer that already began with a `Session <n> -` prefix got a second one.
4. **F1 and D2.** `agent-run ci` exited 3 for every refusal: no token, a remote not on GitHub, not pushed, an alias mismatch and an unreadable answer. ORCHESTRATOR.md step 18 reads 3 as "no read-only CI token" alone.
5. **Fact 2.** Session 20261120-233853-85b8b6 was pushed by hand with no bookkeeping commit. Its `state.json` has phase `reported`, no `accept`, no `push`, and `implementation.commit` d59eddc69bc34bda3c801a2a6a49109a2f490583. Its child on the remote, e951d87, and the later b371152 carry other subjects, so `ci` refused it, as case 49p required (ADR-0031).
6. **D3.** OpenCode's login was always `unknown`, because `opencode providers list` prints "0 credentials" logged in or not (ADR-0023 M2). So `recommend` could never count it.
7. **F3.** Nothing set `OPENCODE_DISABLE_MODELS_FETCH`, which docs/SETUP.md told the human to set. Measured: it is unset in the environment the runner starts from. And an agent outside bubblewrap got only `PATH` and `HOME`, so `[sandbox] env_set` never reached it.
8. **D4.** claude-code 2.1.330 is installed, and `tested_version` still said 2.1.318.
9. **F5.** A planner's "None. All implementation decisions are fully specified…" counted as one question, because only the exact text "none" counted as zero.
10. **F6.** `os.makedirs(judge/<n>, mode=0o700)` gives its mode to the leaf alone, so a session's `judge/` took the umask, 775 under the host's 0002.
11. **F7.** context-stats cut every session id to 8 characters, so two ids with the same first 8 looked alike.
12. **The ETA reason** read "no step is recorded as running: it is between two", cut off.
13. **18a and 31p, after 7c70ae0.** This cycle's first commit, 7c70ae0, ended `red_gate` on the agent-run self-test, and a follow-up on top of it fixes items 13 and 14. Case 18a's second mutation named the planner's environment at its old call site, which 7c70ae0 moved into `agent_env`, so it no longer applied. Case 31p still expected the developer's version as `2\.1\.318`, escaped, which the sweep to 2.1.330 missed. Each was found only when its case ran, late in a self-test that cannot start inside the developer's sandbox.
14. **One red item per attempt.** The runner ran every selected self-test, then sent the developer the table's problems, or else the first red self-test alone. Measured in session 20261121-165937-f4b75d: the gate logs are appended, never cleared, and every self-test log there holds exactly two runs, one after attempt 2 and one after attempt 3. Both agent-run runs ended "agent-run-gate-test: FAILED - 2 of 1515 cases failed", with the same 18a and 31p FAIL lines. So attempt 2's gate run already had both cases red, and attempt 3 was sent only the table's problem. An earlier note that the runner keeps only the last gate run's logs was wrong, and the appended log also means the end of a log can hold an earlier attempt's output.
15. **The follow-up's review.** The follow-up, session 20261121-224621-105651, committed 8f5a0b0 with every gate green and stopped `review_blocked`. Its two open majors had been stated minor by the reviewer. One, the last attempt's events, was already fixed and tested in 48i. The other asked for a targets check that ends the run early, which Prompt #2 change 1 ruled out. The reviewer also reported, at a line where its quote was not, so the runner dropped it, that `run_self_test` read its verdict from the last 4 KiB of the whole log, and two minors: the verdict's program and a tail cut inside a line. Three minors stayed open: the targets check's nested commands, its cross-check grep, and an earlier edit counted across copies, which 00ad already shows fixed. A second read of 7c70ae0, which no reviewer had seen, found no major and six minors: a password holding `/` printed by init, a GitHub push URL with a user or a port read as no CI, the final message after `ci` exits 6, `- None.` and "None of …", a "Session 1.40a - " prefix, and `git@host:REPO.git`. Section 11 fixes them all, by hand, in the Orchestrator's session.

## Decision

### 1. Rule 9 (amends ADR-0016 section 4)

The maintainer's full name always blocks as a phrase, in any case, as a fixed string. Each word of the name blocks on its own only in its exact case as written in `project.toml`, and only when the scanned files nowhere use the word in lowercase as a whole word. A word the project's prose uses in lowercase is vocabulary, not a name. Words of 3 characters or fewer keep their exact-case match, and "Fxfirst" (cases 95 and 96) still blocks. No word list ships: the tree's own lowercase use decides. The scanned set is unchanged.

### 2. `make init` and a remote on another host (amends ADR-0034 section 2)

- **Accepted:** the scp-like `[user@]host:path`, `ssh://[user@]host[:port]/path`, `https://host[:port]/path`, `file:///path` and absolute-path forms, when the last path segment without `.git` is the repository's name (rule 8c). A github.com remote keeps its three forms and its refusals.
- **Still refused:** an `ext::` or any other `<transport>::` form (CVE-2015-7545), a leading `-`, a password in the URL, and a space or control character. Also refused, beyond the plan: an https URL with a user name alone, where a token would sit, and `http://`, `git://`, relative paths and `file://host/`.
- **For such a remote:** the owner is the parent path segment when it fits the owner rule, else none, and it is only shown. `push_key` and `fetch_key = true` are refused, because the aliases are GitHub's. The remote is written as given, as `remote.origin.url` alone with no `pushurl`, and a `pushurl` left from before is removed. The terminal steps leave out the CI token step and the fetch-key pointer, and say `agent-run ci` reports "no CI to read" (exit 6).
- **F4:** one leading `Session <n> -` prefix, with the space after it, is stripped from a ROADMAP answer, and an answer that is empty once it is stripped is refused.

### 3. `ci`'s exit codes (amends ADR-0031 item 3)

| Exit | Meaning |
|---|---|
| 0, 4, 5 | Green, pending, red, unchanged |
| 1, 2 | A tool fault, a bad flag, unchanged |
| 3 | No read-only CI token, or a token file it cannot use, only |
| 6 | No CI to read: the push URL is a local path, another host or missing. It prints `no CI to read: <kind>` (`a local path`, `another host` or `no push URL`), never the URL, before the token is read (case 49am) |
| 7 | The session cannot be tied to a pushed commit: every "it is not pushed (…)" refusal, a phase that is not pushed, a push that names no commit, and init's push alias that the fetch URL does not bear out, or a URL holding a password. Also a push URL on GitHub's host (`github.com`, `www.github.com` or `ssh.github.com`, in any case) in a spelling ci does not read, such as one with a user or a port: GitHub runs its CI, so it is never "no CI to read" (section 11) |
| 8 | The CI API cannot be read or its answer is unreadable: a request error, an HTTP error, bad JSON, and a `PRISM_CI_API` override that is not loopback |
| 9 | The session cannot be opened: no such session, a held lock, a `.prism` symlink or an unreadable state |

`ci_locked`'s docstring, the usage text, ORCHESTRATOR.md step 18 and docs/AGENT-REFERENCE.md give each code. Nothing else reads `ci`'s exit.

### 4. `ci` for a hand push (amends ADR-0031 item 2)

- **A claim must prove a close.** A commit past the session's commit on the upstream's remote-tracking ref that carries this session's `Bookkeeping for session <id>` subject claims a close. It must be the one such commit, whose only parent is the session's commit, with push's shape and a ledger ending in this session's line, or `ci` refuses with exit 7, as cases 49q, 49r and 49s refuse it. A proven close is read as before, `(closed and pushed by hand)`.
- **No claim:** when the session has `implementation.commit`, no `push`, and the commit is an ancestor of `refs/remotes/<remote>/<branch>` (`git merge-base --is-ancestor`, no fetch), it was pushed by hand without a close. `ci` asks `actions/runs?head_sha=` for the session's commit, then for each commit of `git rev-list --reverse --ancestry-path <commit>..<tip>`, at most 50, until one has a `verify.yml` run, and reads that run. With none, the tip is pending.
- **Its output and record:** `CI for session <sid>, <sha> (pushed by hand, contains <commit>): <verdict>`, and `state["ci"]` keeps `sha`, `verdict` and `at`, and gains `"mode": "hand_push"`.
- **Unchanged:** it is a read-only `GET`. It never sets `pushed`, never writes `state["push"]` and never says closed. The signed accept, the push lease, `push_locked`, `verify_signature` and `accept_signed` are untouched. Green still needs a completed successful `verify.yml` run for exactly that SHA, and a missing run is pending.
- **Cases 49p and 49t.** 49p, a child whose subject names another session, is fact 2's case: it claims no close of this session, so it is now read as pushed by hand, exit 0 for the run on that child. 49t, a later commit on top of a proven close, still asks for the close itself and never walks: the close is proven, and reading CI for a later tip only is out of scope.

### 5. OpenCode's login (amends ADR-0023 section 1 and M2)

An agent whose `login_check.argv` is empty and whose `output_parser` is `opencode-json`, which is OpenCode's entry alone, gets the provider check, which runs no CLI. `agent-run.py` fixes its config (`~/.config/opencode/opencode.json`), its probe path (`/models`) and its timeout (3 s). Any other agent with an empty `argv` stays `unknown`, and a non-empty `argv` runs sealed as before. `login_check` itself is unchanged, with no schema bump.

**A deviation from the approved design.** Prompt #2 asked for a data-driven `kind` on `login_check`, with optional keys for the config, the probe path and the timeout, validated in `load_login`. That table did not get past the runner. The runner checks a commit's `[[self_tests]]` table by parsing the committed `agents.toml` with its own `agent-run.py`, from before this change. That reader takes only `argv`, `ok_exit` and `no_exit` in `login_check`, so it refused the commit: "agents.opencode.login_check has unsupported key(s): 'config', 'kind', 'probe_path', 'timeout_s'". The choice and the three values therefore live in code, and the table stays readable by both versions. Moving them into the table is a later change, once every runner reads the keys.

- **The config** is untrusted: capped at 256 KiB, strict JSON with no comment stripping, `RecursionError` handled. Missing, unreadable, oversized or not JSON is `unknown`. Only each provider's `options.baseURL` is read, never `options.apiKey` or an `{env:...}` value.
- **Who is asked:** every provider's `baseURL` must be plain `http` on a literal loopback name, `127.0.0.1`, `[::1]` or `localhost`, by the same `loopback_url` rule `ci_connection` uses for `PRISM_CI_API`, which narrows it to `127.0.0.1` with a port and no path. A port this user's `opencode` process listens on is never asked, so the `opencode web` server is never contacted. Otherwise nothing is asked, and the answer is `unknown`.
- **The request:** one `GET <baseURL>/models` per provider, with no credential and no header but the Host line HTTP/1.1 requires, no proxy from the environment, no redirect followed, a 3 s timeout and a 1 MiB answer cap.
- **Verdicts:** `ok` when at least one answers 200 with a non-empty JSON `data` list; `no` when none is `ok` and one refused the connection or answered 401 or 403; `unknown` for anything else, which never counts.
- **Not done:** it never runs `opencode providers list` and adds no model id to `[agents.opencode].models`, because OpenCode's model id names the host, which rule 9 keeps out of a tracked file.
- **Measured on this host on 2026-11-21:** the config is strict JSON with top-level keys `$schema`, `model` and `provider`, and one provider whose `baseURL` is `http`, `127.0.0.1`, path `/v1`, with no `apiKey`. `GET http://127.0.0.1:8080/v1/models` answered 200, `application/json`, keys `data` and `object`, 5 entries in `data`. The down state was not measured on the host: the self-tests cover it.

### 6. The agent environment (amends ADR-0022 section 9)

`[sandbox] env_set` sets `OPENCODE_DISABLE_MODELS_FETCH = "1"`, fixed in the file, and `env_pass` stays empty, because the variable is unset where the runner starts. One `agent_env` helper builds the environment of a planner, the developer, the reviewer and the judge: `PATH`, `HOME`, then `env_set` and `env_pass` in `base_args`' order. So an agent outside bubblewrap gets them too, and under it `--clearenv` drops that environment and `base_args` sets the same. Whether OpenCode then skips its models fetch is unmeasured.

### 7. claude-code 2.1.330 (amends ADR-0023 section 1)

"Tested" means: flags ok, login ok, and an ok runner-driven run per role measured, with the reported identity equal to the requested one. `tested_version` is 2.1.330, for the planner and developer roles. The evidence, read off the host on 2026-11-21:

- **`make agents-check`:** "agents-check: claude-code: installed 2.1.330 (untested), flags ok, login ok, profile ok".
- **Session 20261121-165937-f4b75d, planner 1:** claude-code 2.1.330, requested claude-sonnet-5-5/medium, reported claude-sonnet-5-5; read-only arguments, enforcement overlay; status ok, exit 0, 285 s, violations 0.
- **The same session, planner 3:** claude-code 2.1.330, requested claude-fable-5-1/xhigh; status over_budget, a little past its $10 cap, exit 1, violations 0. It is no ok run, and it shows the cap stopping a run just after it is crossed.
- **Session 20261120-233853-85b8b6, the developer:** claude-code 2.1.330, claude-opus-5-5/xhigh; attempt 1 in mode fresh, attempts 2 and 3 in mode resume of the same agent session id; each status ok, outcome committed, reported_model claude-opus-5-5, no violations.

Against ADR-0023's cells: M2's logged-in cell is covered by `login ok`, and its empty-config cell was not re-run. M5, a resume with write access, is covered by the developer's attempts 2 and 3. M6, a run inside the profile, is covered by planner 1 under the overlay. M4, a read-only run with no sandbox, was not re-run on 2.1.330. No reviewer or judge record on 2.1.330 was read, so those roles are not measured. The 2.1.318 cells in ADR-0023 and docs/SETUP.md stay as that record. Self-test stubs that stand for the real table's version say 2.1.330, and the deliberate mismatch cases keep 2.1.999.

### 8. The rest

- **F5:** the first word of the questions section's first non-empty line, with `` ` ``, `*` and `_` and trailing punctuation stripped, is "none" in any case: that line never counts, and only list items below it do, with no fallback to 1. "Nonetheless, …" is not "none".
- **F6:** `judge/` is made with `os.mkdir` at 0700, and an existing one is set to 0700 with `os.chmod`, with no `os.umask`.
- **F7:** context-stats' trend column cuts every session id to one width, never under 8 characters, from the same end as before (the start, or the end for an OpenCode `ses_` id), and widens it until no two ids on screen look alike, up to the whole id.
- **The ETA reason** reads "no step is recorded as running: it is between two steps".

### 9. Sabotage targets and the claude stub's version (amends ADR-0024 section 6)

- **The targets check.** `agent-run-gate-test.sh` and `orchestrator-gate-test.sh` each hold the same check. It reads the script as bash parses it, skipping comments and here-document bodies, and finds every call of that script's own mutation helpers: `mutate`, `mutate_more`, `sabotage`, `sabotage2`, `ci_sabotage`, `eta_sabotage`, `login_fixture`, `table_edit` and `bad_table` in the first, and `mutate`, `sabotage`, `sabotage_impl` and `bad_table` in the second. Each call's from-text must be in the file that helper edits: `agent-run.py`, or `agents.toml` for the table helpers. A from-text held in a variable counts when one plain assignment sets it. A helper that edits the copy an earlier call made, `mutate_more` or `table_edit`, may also find its from-text in the to-text of the nearest earlier call on that file, unless a fixture was made between them; a helper that starts from a fresh copy never does. One that only its case can know is dynamic, and `mutate` still refuses it when that case runs. The check prints each stale target with its line and its case, then its counts.
- **A full run never ends early on it.** It runs the check before the tool and bubblewrap preflight, so every stale target is named at the start, even where bubblewrap cannot start, and then goes on. Its first case, 00ac in the agent-run self-test and 00g in the orchestrator's, counts the result, and every other case still runs. A stale target fails that case, which PLAN counts. The same case greps the script for each helper name where a command starts, and needs as many calls as the check saw.
- **`--check-targets`** runs the check alone and exits 0 when every target is present and 1 otherwise. It is read before the tool and bubblewrap preflight, takes no other argument, and never reaches the guard copies. It needs no bubblewrap, so the developer can run it inside its sandbox, where neither self-test can start. Cases 00ad and 00h run it on a copy, with one and then two targets taken out of the runner.
- **18a** keeps its two mutations, its message and its count. Its second now removes `agent_env`'s one body line, which every role starts with (section 6).
- **The claude stub's version** is read once, from the claude-code `tested_version` in `agents.toml`, and a value that is not a dotted version stops either self-test before its first case. The stub's default and every case that expects that version use it, in both scripts, in place of the literal section 7 names. The 2.1.999 mismatch cases keep their own literal, and 02j also needs the pin to differ from it. Case 31p has the stub print 9.31.1, which is not the pin, so the receipt must carry what the binary printed, and its pattern escapes that value with `re.escape`. Case 00ae checks that the stub's default is the table's value.

### 10. Every red item in one attempt (amends ADR-0030 section 6 and ADR-0033 section 5)

- **What goes back.** After the commit, the runner sends the developer every red item of that gate run in one attempt: a note naming each and the attempt, then the table's problems, then one section per red self-test, in table order. Unchanged: the red hook's feedback, the review's findings, `MAX_ATTEMPTS = 3` shared by all of them with no new counter, a fix that needs a file outside Prompt #2 stopping the cycle, and a red `make verify`, `make security`, history scan or deploy after the commit not being fed back.
- **A self-test's section** names it and says why its record is red: the exit status, or a timeout, the count its OK line gave, if any, and the baseline or, for the scoped canary, the self-tests its last line must name, with what green needs. Then it holds this run's FAIL lines and its own verdict line, then the end of the rest of this run's output: every line but those already sent, so the tail repeats none of them. The verdict line is this run's last that starts with the self-test's program name and a colon, as `agent-run-gate-test:` for `tools/prism/agent-run-gate-test.sh`, then a space and `OK -` or `FAILED -`, so another tool's OK line in its output, such as `make deploy`'s, is never taken for it. A run that died before its own verdict says it has none.
- **This run only.** Every gate log is only appended to, so `run_self_test` records `log_offset`, the log's size before the run, in the self-test's record, and the feedback reads from there. A record from before this change has none, and is read from 0.
- **The bound.** Each red self-test gets an even share of 64 KiB (`FEEDBACK_LIMIT_BYTES`), never under 8 KiB (`FEEDBACK_MIN_BYTES`), for its FAIL lines, summary line and tail together. So the log in one feedback is at most the larger of 64 KiB and 8 KiB times the number of red self-tests, which is over 64 KiB once more than 8 are red. When a test's FAIL lines alone are over its share, those that fit go back, the section says how many were left out, and it still names the test. A line longer than the share is cut to it. Case 48f pins the bound through the runner's own functions, for 1 to 12 red self-tests.
- **Events and the last detail.** Each attempt records `red_table` with the table's problems and `red_self_test` naming every red self-test, the last attempt too. A cycle that ends `red_gate` names every item still red in its detail. `status` already listed every self-test, so it is unchanged.
- **Cases** 48f to 48i are new, 48c, 48d, 48e, 52g, 52l and 55w stand unchanged, and 37g's record gains `log_offset`. 48f also checks each stated cause, a count under the baseline, a timeout and a scoped canary, and a tail that repeats no line sent above it, through the runner's own functions. 48i checks a self-test that dies before its verdict after `make deploy`'s OK line, and the last attempt's events.

### 11. Fixes after the review (amends sections 2, 3, 8, 9 and 10)

Context item 15 names where each came from. Each has a case.

- **A record is decided on this run's output alone.** `run_self_test` reads its count and its verdict from `log_offset` on, never from before it, so a run that exits 0 with no OK line of its own is red although the log still ends with an earlier run's (48j). The scoped canary's last line is read the same way.
- **The verdict's program** is the first `argv` word named `<x>-gate-test`, with or without `.sh`, so a self-test started through `env`, `bash` or another interpreter is named by its script. With none, it is `<name>-gate-test`.
- **A tail starts at a whole line.** When the cut for a section's tail falls inside a line, the tail starts at the next one, so it may be up to one line short of its share, and it is empty when no whole line fits (48k; 48f's lower bound allows one 7-byte line for each section).
- **`ci` and GitHub's host.** A push URL on `github.com`, `www.github.com` or `ssh.github.com`, in any case and with any user or port, that is none of the three forms ci reads, exits 7 with a message naming those forms and never the URL. It is no longer reported as "no CI to read" (49be).
- **The final message** may end `Task done. What next?` after `ci` exits 6, as it does for every remote with no CI to read (ORCHESTRATOR.md "Your final message").
- **F5:** a list marker before "None" is skipped, so `- None.` counts as no questions. "None" counts only alone, followed by punctuation or formatting, or followed by a dash. So "None of the options is decided: …?" is prose that may hold a question, and it counts 1 (28aa).
- **init's user part.** Before any refusal that prints the remote, init takes the user part as everything before the last `@`, after any `scheme://`. A `:` there is a password, refused without printing the remote. Any `@` in an `http://` or `https://` remote is the user-name refusal. So a password holding a `/` is refused and never printed, in all three forms (02ai).
- **Rule 8c and init's name** read the scp-like `[user@]host:path`'s name from what follows the first colon, so `git@host:REPO.git` names `REPO`, as gitolite's form does (11j, and structure case 54g).
- **F4:** a session label may carry letters and further parts, such as `1.40a` or `2.3b.1` (08i).
- **The targets check** keeps the commands inside `$(...)`, `` `...` `` and `<(...)`, so a helper called there is checked. The cross-check greps the script with its comments and here-document bodies left out, and counts a helper after a backtick too (00af and 00i).

## Consequences

- ORCHESTRATOR.md step 18 can tell a missing token from a remote with no CI, a session that is not pushed, an API that cannot be read and a session that cannot be opened.
- A session the human pushed by hand gets a CI verdict, labelled as not closed, and a stale remote-tracking ref cannot give a false green: green still needs a completed successful run for exactly the SHA it names.
- `recommend` can count OpenCode on a host whose model server answers on loopback.
- **Residual risks:**
  - A maintainer word that appears in lowercase anywhere in the scanned files is no longer matched alone, so a lone use of it passes. The phrase matches only with one space between the words on one line, so a name split across a line break is caught only through a word that is not vocabulary. A word that is not vocabulary matches its exact case only, so "FXFIRST" passes where "Fxfirst" blocks. A maintainer name written in lowercase in `project.toml` exempts its own words once they appear anywhere.
  - The hand-push walk reads CI for the first commit past the session's own that has a run, which may hold later work: that commit "contains" the session's commit, and its verdict is that commit's, not the session's alone. Past 50 commits it reports the tip as pending.
  - The provider check proves a loopback server lists models, not that OpenCode can use them, and a 3 s timeout is per socket operation, not a whole deadline. A provider off loopback leaves the login `unknown`.
  - `OPENCODE_DISABLE_MODELS_FETCH` is passed, not proven to stop the fetch, and other agents get it too, unused.
  - claude-code 2.1.330 is tested for the planner and developer roles only. The reviewer and judge on 2.1.330 are unmeasured.
  - The provider check is tied to the `opencode-json` parser, not declared in the table. A second agent with that parser and no login `argv` would get OpenCode's config path. The config, probe path and timeout change only with the code.
  - A non-GitHub owner is only shown, and the path's parent segment can be meaningless on a self-hosted path. A twice-prefixed ROADMAP answer keeps its second prefix.
  - The targets check knows only the helpers each script lists, so a new mutation helper is checked once it is added to that list. A table target is checked against the real table, which every fixture's table starts from; a target only a fixture's own entries hold would read as stale. A dynamic target is still found only when its case runs. A fixture is seen only as a command whose name ends in `fixture`, so one a function makes inside itself does not stop a chained target counting.
  - A self-test whose verdict line names a program other than its script's, or whose `argv` names no `<x>-gate-test` word, is shown with no verdict line, though its output holds one.
  - A run with more than 8 red self-tests sends more than 64 KiB of log, 8 KiB for each.
  - The cross-check's comment and here-document stripping reads each line apart, so a quote that spans lines, or a `<<TAG` inside a quoted string, can make it count differently from the check. That fails case 00af or 00i rather than passing silently.
  - init now refuses a rare valid remote whose path holds an `@` after a `:`, as one that holds a password.

## Alternatives considered

- **A checked-in common-word list for rule 9** was rejected: the tree's own lowercase use decides, with no list to keep current or license.
- **Reading CI for the remote-tracking tip alone** on a hand push was rejected: the walk asks for the session's own commit first and names the commit whose run it read.
- **Keeping one refusal exit for `ci`** was rejected: step 18 must tell its causes apart, and new codes leave 0 to 5 as they were.
- **`opencode providers list`, or reading the provider's key,** was rejected: the first says nothing (M2), and the second would put a credential in a request.
- **Passing `OPENCODE_DISABLE_MODELS_FETCH` through `env_pass`** was rejected: it is unset where the runner starts, so it would deliver nothing.
- **Stopping the model server to measure the down state on the host** was rejected: the self-tests cover it with a stub.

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

- `docs/ROADMAP.md` Session 1.45 (line 56), and ADR-0035 "Defects found".
- ADR-0016 section 4, ADR-0022 section 9, ADR-0023 section 1 and M2, M4-M6, ADR-0031, ADR-0034 section 2.
- [NVD CVE-2015-7545](https://nvd.nist.gov/vuln/detail/CVE-2015-7545), why `ext::` stays refused.
- [OpenCode's providers](https://opencode.ai/docs/providers/), for `provider.<id>.options.baseURL`.
- [OWASP SSRF Prevention Cheat Sheet](https://cheatsheetseries.owasp.org/cheatsheets/Server_Side_Request_Forgery_Prevention_Cheat_Sheet.html), for the loopback allow-list, no redirects and no credentials.
- Self-tests: `structure-gate-test.sh` (rule 9), `init-gate-test.sh` (groups 02, 08 and 11), `agent-run-gate-test.sh` (groups 02, 15, 18, 28, 44, 49 and 62; for sections 9 and 10, 00ac-00ae, 18a, 31p, 37g and 48f-48i), `orchestrator-gate-test.sh` (02ba, 02bb; for section 9, 00g and 00h), `context-stats-gate-test.sh` (02g-02i, 21j, 19cj-19cm).
- ADR-0024 section 6, ADR-0030 section 6 and ADR-0033 section 5, which sections 9 and 10 amend.
