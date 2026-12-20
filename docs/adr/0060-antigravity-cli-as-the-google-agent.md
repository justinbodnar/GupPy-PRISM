---
id: "0060"
title: "Antigravity CLI as the Google agent"
status: accepted
notes: "Amends ADR-0023's Gemini CLI entry, which it replaces; ADR-0022's OpenCode entry, which it turns off; ADR-0024's start and ADR-0026's implement, which refuse a planner or developer whose login is not ok; and ADR-0045's built-in replacement lists, which give agy none. Those ADRs are not edited."
date: 2026-12-19
deciders: [Justin Bodnar]
governs: [all]
---

# ADR-0060: Antigravity CLI as the Google agent

- **Status:** Accepted
- **Date:** 2026-12-19
- **Deciders:** Justin Bodnar

## Context

The human asked for the planners and the developer to be able to use Gemini when signed in, with frontier models and no pay-per-use. Gemini CLI no longer serves the human's Google AI Pro plan, so the CLI is Google's Antigravity CLI, `agy`. Version 1.6.1 is installed at `~/.local/bin/agy` on the dev host and signed in with the human's own Google account.

`tools/prism/agents.toml` held only `[agents.gemini]`, a disabled and unmeasured Gemini CLI entry (ADR-0023). Its read-write root, `~/.gemini`, overlapped every agy root, and `check_shared_tables` compares the roots of disabled agents too. The runner had no parser, stdin encoding or login check that agy could use.

The gate parses the committed table with the runner from the session's `head_start` (ADR-0033). That runner refuses an unknown `output_parser`, even in a disabled entry, so one commit cannot both add a parser and name it in the table.

On 2026-12-19 the human also turned off OpenCode's only provider, the local `llama-server`, and asked for the entry to be off. The human settled three planners from now on.

The Orchestrator measured agy 1.6.1 on the dev host on 2026-12-19, with `AGY_CLI_DISABLE_AUTO_UPDATE=true`, each run from an empty scratch directory:

- **M1:** `agy login --status` under bubblewrap with no network, a tmpfs home and agy's two roots read-only exits 1. It says it "could not verify saved credentials", because it posts to Google's token endpoint. With the network and signed in, it exits 0 and names the account. Signed out, it exits 1 with "not signed in".
- **M2:** `agy --version` prints `1.6.1` and exits 0.
- **M3:** signed out (an empty HOME), a run exits 1. Its one stdout line is a `result` row with status `ERROR` and error "authentication failed or timed out".
- **M4:** a model slug whose suffix conflicts with `--effort` exits 1 with status `ERROR` and that conflict in `error`. A matching pair runs.
- **M5:** under `--mode plan` alone a shell command is auto-denied. The run exits 0 with status `SUCCESS`, an empty `response` and `denied_actions` naming the command. With `--dangerously-skip-permissions` added, the command ran.
- **M6:** plan mode with the skip flag wrote no file in the working directory. It wrote `~/.gemini/antigravity-cli/brain/<conversation id>/implementation_plan.md` and a `.metadata.json` beside it, and answered with a pointer to the plan.
- **M7:** `--conversation <id>` resumed a run, with the same id and its context. Whether its usage counts that run alone or the whole conversation is not settled.
- **M8:** a 156 KB prompt on one stdin line succeeded.
- **M9:** after nine runs, the token files and `settings.json` were byte-identical. `bin/agentapi` was rewritten during a run. `builtin/` holds skills and plugins. A first run in an empty HOME also wrote `~/.gemini/config`.

## Decision

1. **The entry.** `[agents.antigravity]` replaces `[agents.gemini]` on `[endpoints.google]` (max_parallel 1). The name follows the product-name precedent of `claude-code`, `codex` and `opencode`, and the binary stays `agy`. It lands with `enabled = false` and `output_parser = "none"`, `tested_version = "unmeasured"` and `models = []`, as a disabled and unmeasured entry has. A later commit that changes only this entry turns it on: `enabled = true`, `output_parser = "agy-stream-json"`, the measured `tested_version`, and the human's models, with ADR-0040 section 7's proof.
2. **The argv.** `agy --input-format stream-json --output-format stream-json --no-server --disable-slash-commands {args}`. Resume puts `--conversation {session_id}` first. agy's headless docs say stream-json input reads prompts on stdin. `-p` is left out, because it takes the prompt as its value, and the prompt never goes in argv. `--no-server` keeps agy from attaching to a server outside the sandbox. The enabling commit's runner-driven run confirms the argv, and only the table changes if it does not.
3. **The parser, `agy-stream-json`,** in both `PARSERS` tuples (`agent-run.py`, `init-repo.py`):
   - The rows are named by `event`. `init` carries the conversation id, with the model under `init`. `step_update` rows carry `text_delta`. The last `result` row is authoritative.
   - The conversation id is the session, read from the result and else from init.
   - Status `SUCCESS` with no `denied_actions` is the only success. Any other status, or no result row, fails. The failure is `auth` when the result's error reads as a sign-in failure (M3's "authentication failed", "authentication required" or "not signed in"), and `error` otherwise (M4).
   - A `SUCCESS` that lists `denied_actions` fails too, as `crashed`, with a detail naming how many actions agy auto-denied. Headless, agy cannot ask, so it denied what it tried (M5), as it would at `detect-only` without the skip flag. A planner's plan and a developer's attempt are then not usable.
   - The text is the result's `response`. The streamed text deltas are used only when there is no response.
   - Usage is the result's five fields, each null where it is absent or bad. agy reports no cost.
   - On resume, usage is recorded unknown, never summed, because M7 did not settle it.
   - No refusal shape is documented or measured, so none is detected.
4. **The prompt goes on stdin as one line,** keyed on the parser as ADR-0040 keys OpenCode's login. The line is `json.dumps({"event": "user", "message": {"content": <prompt>}})`, ASCII, written beside the run's own files. The same goes for a planner, the developer and the judge.
5. **Plan mode and the sandbox.**
   - Planners at `overlay` and `read-only` get `--mode plan --dangerously-skip-permissions`, and at `detect-only` `--mode plan`.
   - The developer gets `--mode accept-edits --dangerously-skip-permissions` at `overlay`, and `--mode accept-edits` at `detect-only`.
   - Without the skip flag, headless agy denies every shell command (M5), so a planner could not run `graph-query.py` or `rg`, and the developer could not run `make verify`. The outer sandbox is the enforcement, as with Codex's `danger-full-access`, and an agent's own flag never counts. `dangerous()` already refuses the skip flag below the outer sandbox.
   - `--sandbox` is left out: agy's docs say it has no effect where its own sandbox is unavailable, and nesting it inside bubblewrap is undocumented.
6. **The plan.** `plan_paths = ["~/.gemini/antigravity-cli/brain"]`, so each run gets a private empty `brain/`, and no planner reads another's. The plan is the run's own conversation's `implementation_plan.md` there (M6), never the newer metadata file beside it, and else the newest such file. Below the sandboxed levels there is no private `brain/`, so the plan is read from the run's own conversation's folder in the real one, and only that folder, whose real path must stay inside `brain/`. With no plan file, it is the response.
7. **The login gate, for every agent.**
   - `start` refuses a planner whose agent's login is not `ok`, before any planner runs and before the binding is used, so `start` runs again once the host is fixed. Each agent is asked once.
   - `implement` refuses the developer the same way, before any paid run. `start` checks the developer too, with the host and the judge, so a cycle whose developer `implement` would refuse spends nothing on plans unless the human asks for plans alone with `--plan-only` (ADR-0058).
   - `unknown` never counts as ok, as the judge and the reviewer already are. `recommend` is unchanged.
8. **agy's login check runs with the network.** Sealed, it reads signed out while signed in (M1). It is hard-coded on the parser, as ADR-0040 hard-codes OpenCode's provider check, because the table can take no new key.
   - Only the network changes. The state roots stay read-only, the home a tmpfs, and there is no checkout.
   - Exit 0 is `ok`. Exit 1 whose output says "not signed in" is `no`. Anything else is `unknown`, M1's offline answer included.
   - The output names the account. It is searched and never logged, stored or shown.
9. **No pay-per-use, enforced by the runner.**
   - The runner adds `--settings '{"useG1Credits":false}'` to every agy model run, fresh and resumed, at the end of `{args}`. `--settings` is "Settings for this session only, never saved: a JSON object of settings.json keys, inline or as a file path".
   - The table may hold no `--settings` of its own in an agy entry: a load rule refuses one, so a later flag cannot replace the runner's.
   - A planner or developer run is refused when `~/.gemini/antigravity-cli/settings.json` exists and sets `useG1Credits` to anything but `false`, or cannot be parsed.
   - The table refuses `[sandbox]` `env_pass` or `env_set` naming `GEMINI_API_KEY`, `GOOGLE_API_KEY`, `AGY_ADC_AUTH`, `GOOGLE_APPLICATION_CREDENTIALS` or `GOOGLE_CLOUD_QUOTA_PROJECT`. Those are the API-key and Application Default Credentials sign-ins, which Google bills outside the subscription.
   - agy gets no built-in replacement list and has no native cost cap, so a refused or failed agy run is never rerun on a paid agent.
10. **State paths.**
    - `install_paths = ["~/.local/bin/agy"]`, bound read-only, so the kernel stops a self-update.
    - `ro = ["~/.gemini/config"]`: `config.json`, `.migrated`, `mcp_config.json` and `projects/` are all read-only. An MCP config a run could write would add tools to later runs.
    - `rw = ["~/.gemini/antigravity-cli"]`.
    - `volatile`: `cli.log`, `log/`, `conversation_summaries.db*`, `conversations/`, `brain/`, `presence/`, `implicit/`, `crashes/`, `cache/`, `media_cas/`, `installation_id`, `jetski_state.pbtxt` and the one file `bin/agentapi`.
    - `guard`: `settings.json` and the two `antigravity-oauth-token-unified*` files (ADR-0038 rejects writable credentials), `updater`, `plugins` and `builtin`.
    - `transcript_paths`: `brain`, `conversations`, `conversation_summaries.db`, `cache/last_conversations.json`, `log` and `cli.log`.
11. **`builtin/` is guard; in `bin/`, only `agentapi` is volatile.** Both hold code agy runs or loads: `bin/agentapi` is a script, and `builtin/` holds skills and plugins. A run that changes an existing file in either must never pass silently, and code a run adds there must never be copied back to run outside the sandbox later.
    - **`builtin/` is guard.** No run was measured writing it. An existing file is bound read-only, so a change fails at the kernel. A new name there is a violation, and below the overlay level so is any change, because a guard match is always scanned.
    - **`bin/agentapi` is volatile, one exact file.** M9 saw agy rewrite it during a run. As guard, the rewrite would fail at the kernel at the overlay level and make every run violated below it. A rewrite with the same bytes is no change at any level.
    - **At the overlay level** a changed copy is dropped, listed in the run's `state_dropped` and never reaches the real file.
    - **Below the overlay level** the rewrite lands in the real file, and a volatile path is left out of the scan. So the runner, keyed on agy's parser, compares `bin/agentapi` before and after each planner and developer run. It lists a change in `state_dropped` as `rewritten`, with a `state_rewritten` event: a record, never a violation.
    - **Any other new file in `bin/`** is not volatile, so it is a violation at every level and is never copied back.
12. **The version.** `[sandbox].env_set` gains `AGY_CLI_DISABLE_AUTO_UPDATE = "true"` for every agent, as `OPENCODE_DISABLE_MODELS_FETCH` is set, and `version_argv = ["agy", "--version"]` (M2). With no bubblewrap the install is writable, so a version, help or login check there gets `[sandbox]`'s `env_set` and `env_pass` too, as a sealed check and every model run already do.
13. **Review is `none`.** Reviewing is not requested and unmeasured, so agy is never the reviewer.
14. **OpenCode is off.** `[agents.opencode]` gets `enabled = false`, with a `disabled_reason` naming the human's decision of 2026-12-19. Its only provider, the local `llama-server`, is off. The rest of the entry and all of OpenCode's code stay for a host that serves one. The self-tests' fixtures turn it back on, because their cases pin its stub.

## Consequences

- agy cannot plan or implement until the enabling commit. That commit changes only `[agents.antigravity]`, and the runner from this one checks it.
- A planner or developer whose login reads `unknown` now stops `start` or `implement` before any spend. Before, it ran and failed as `auth_failed`. An agent whose sign-in sits where its sandboxed check cannot reach it, such as a keyring, reads `unknown` or `no` and is refused, so it fails closed.
- Every agy run carries the runner's `--settings`, and no table edit can remove or override it. The settings file check and the `[sandbox]` rule are a second and third layer.
- `recommend` still says an agent with an unknown login can be added by hand with `--planner`, and `start` now refuses it. This ADR leaves `recommend` unchanged.
- The judge could be agy once it is enabled, because it has transcript paths and a parser. It would get its prompt as stream-json too.
- With OpenCode off, `recommend` never counts it, and `draft` refuses it. Turning it back on is a one-line table change.
- Reconsider:
  - `builtin/` if agy cannot run with it read-only, and the `bin/agentapi` watch if agy rewrites other files there.
  - The argv if the enabling commit's run shows a flag is wrong.
  - Usage on resume once a measurement settles it.

## Alternatives considered

- **Keep `[agents.gemini]` beside the new entry:** its `~/.gemini` root overlaps every agy root, and Gemini CLI no longer serves the plan.
- **An inline `--settings '{...}'` in `argv` and `resume_argv`, and a load rule requiring it:** the table refuses any `{...}` there as an unknown placeholder, and the runner adding it reaches every run.
- **agy's login check sealed, like every other:** it reads signed out while signed in (M1), so agy would always be refused.
- **A rule that a model slug's effort suffix must match `--effort`:** agy refuses a mismatch itself (M4).
- **agy's own `--sandbox`:** it does nothing where its sandbox cannot start, and nesting it is undocumented.
- **`bin/` and `builtin/` volatile as whole folders:** a run could add code or a skill that later runs outside the sandbox.
- **`bin/` guard:** agy rewrites `bin/agentapi` each run (M9), so the rewrite would fail at the overlay level and make every run violated below it.
- **A `SUCCESS` with denied actions as a success:** a planner or developer whose commands agy auto-denied did not do what it tried, so its plan or attempt would be recorded as done when it was not.
- **Deleting the OpenCode entry:** the human turned off its provider, not OpenCode, and the entry keeps its measured setup for a host that serves one.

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

- `tools/prism/agent-run.py`: `parse_agy`, `agy_input`, `stdin_file`, `agy_login`, `agy_credits_problem`, `run_problem`, `planners_run_problem`, `collect_plan`, `agy_shared_plan`, `denied_detail`, `rewrite_signatures` and `landed_rewrites`.
- `tools/prism/agents.toml`: `[agents.antigravity]`, `[agents.opencode]` and `[sandbox]`.
- `tools/prism/agent-run-gate-test.sh`, group 79.
- `docs/AGENT-REFERENCE.md` "Antigravity CLI (Gemini)".
- ADR-0022, ADR-0023, ADR-0024, ADR-0026, ADR-0033, ADR-0038, ADR-0040, ADR-0045.
- Antigravity CLI docs, read 2026-12-19:
  - <https://antigravity.google/docs/cli/headless/>
  - <https://antigravity.google/docs/cli/modes/>
  - <https://antigravity.google/docs/sandbox/>
  - <https://antigravity.google/docs/install/>
  - <https://antigravity.google/docs/settings?tab=cli>
