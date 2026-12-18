---
id: "0028"
title: "Loop fixes and the read-only fetch key"
status: accepted
date: 2026-11-06
deciders: [Justin Bodnar]
governs: [all]
notes: "Implements ROADMAP L47 on the ADR-0027 loop. It records where this departs from ADR-0023, ADR-0025 and ADR-0027, which stay as written."
---

# ADR-0028: Loop fixes and the read-only fetch key

- **Status:** Accepted
- **Date:** 2026-11-06
- **Deciders:** Justin Bodnar

## Context

`docs/ROADMAP.md` Session 1.39a (line 47) follows the first real run of the loop, Session 1.40, now paused. That run produced far too much output for the human, asked the human implementation questions and recommended answers, and could not `git fetch` because the only key needs a passphrase. L47 is the human's explicit approval of this custom build (`PRISM.md` standing instruction 3).

This is a new ADR, not a Corrections section on ADR-0027. Corrections fix what an ADR got wrong, and ADR-0027 is still right. These are new decisions, the reason ADR-0027 line 21 gave for existing.

The change is additive. `ORCHESTRATOR.md`'s steps, Prompt #1's texts a-h and Prompt #2's labels all stay. The one thing that narrows is the Orchestrator's clarifying questions in Step 2, which become requirement-level only.

**How this was measured.** On 2026-11-06 on the dev host. No agent was started and no model was called. The GitHub side was not exercised, because the session changed no remote and no file under `~/.ssh`.

### Measurements

| # | Measured | Result | What it changes |
|---|---|---|---|
| M57 | One agent CLI's shell tool | `/dev/tty` gives ENXIO, and its bash has its own session. Other CLIs were not measured, which needs a real agent run | The prompt must be blocked in code, not assumed absent |
| M58 | `ssh -G github.com`, local `man ssh_config` | `batchmode no`, `connecttimeout none`. `BatchMode` sets `ServerAliveInterval` to 300 s on this host (Debian-specific) | Set all of them, or a stalled fetch can take minutes |
| M59 | Live processes with a working directory in the checkout | `bash`, `nano`, `git push` and its `ssh`, `python3`, and one agent, which was the scanner's own ancestor. That agent's executable name is a version number, while its comm and argv0 name it | Match comm and argv0. `process_words` takes every argv word, so `nano codex` would match |
| M60 | A `bwrap` process in another mount namespace, with tmpfs over the checkout | `/proc/<pid>/cwd` still reads the real checkout path | A sandboxed stray is seen |
| M61 | Scan cost | 229 pids, 20 readable, 1.4 ms | No cost concern |
| M62 | The alias through `ssh -F /dev/stdin -G` | `hostname github.com`, `identitiesonly yes`, `batchmode yes`, and only the fetch key as identity. A mixed-case alias matches | The alias works as designed, offline |
| M63 | Mandatory text size | 8 texts, 1,627 bytes. Prompts on disk are 31-936 bytes, so no long real sample exists | The size limit is a judgement |
| M64 | `HEADLESS_NOTE` | It told every planner to list "each decision you need with your recommended default" | A sentence narrows that list to requirements |
| M65 | Step 2's order | `git status -sb` runs before the fetch, so its behind count is stale | `fetch` prints the count afterwards |

## Decision

### 1. Concision

A message to the human is at most five lines, plus one fenced command block or one comparison table. Five is a reading of L47's "a few lines", a judgement rather than a measurement. Content a step names, such as `recommend`'s output, does not count. What goes to a planner or the developer is, beyond the mandatory texts, only the task, where its scope source says it, the human's requirements, facts the session cannot find for itself, and open questions. Anthropic's guidance is the same: "the smallest possible set of high-signal tokens" [1].

**Chat messages are not enforced when sent.** They never pass through the runner, and no hook works across every agent CLI. The self-test pins the rule's text and nothing more, so the human judges this half by reading.

**Prompts are checked.** `draft` and `approve` report the mandatory texts a Prompt #1 lacks, parsed from `ORCHESTRATOR.md` so there is one source, and the bytes beyond them, warning over 8,192. That is about 2,000 tokens, the top of the 1,000-2,000 tokens Anthropic cites for a condensed sub-agent summary [1], and it is a judgement. Prompt #2's items are not literal texts, so its check looks for the words they must name. **Each check warns and never refuses,** because L47's additive scope allows narrowing only the clarifying questions. The human reads the result at `approve`, before typing the code.

### 2. Requirements and implementation

The boundary sits in `ORCHESTRATOR.md` before "Only the human does these", as one test question with no vendor name: would a different answer change what is delivered, its priority or its cost? A neutral question states what must be decided and what binds it, with no preference, default, ranking or lone candidate, and names candidates only as two or more, leaving room for others. A user suggesting an incorrect answer reduced accuracy by up to 27% (LLaMA 2), even as a weak opinion [2].

**Steps 6-12 are not narrowed.** Choosing, combining, rejecting and changing plans judges decisions planners made and justified. A planner's own question is relayed in its words, with no answer of the Orchestrator's.

A phrase-list check for neutrality was left out. It would be easy to evade and would false-positive on the human's own words.

### 3. The new text

The new mandatory text is `g.1`. `i` is already Prompt #2's first label, and `m.1`, `3.1` and `10.1` set the sub-label precedent. `g.1` keeps `h`, "STOP WHEN DONE", last in both the document and the prompt. `HEADLESS_NOTE` gains a sentence with the same effect on a plan's questions (M64).

### 4. The read-only fetch credential

**A dedicated read-only deploy key per repository and host, through an SSH alias. A public repository needs no credential.**

| Option | Verdict | Why |
|---|---|---|
| Anonymous HTTPS, public repository | Chosen where it applies | No secret exists |
| Read-only deploy key | Chosen for a private repository | Read-only by default, one repository, not linked to a user [3]. "The minimum necessary" [4] |
| Fine-grained token | Rejected | Token-shaped, kept in "a plain text file" or a helper, and tied to an account. "Infinite lifetimes are allowed", so expiry is not guaranteed anyway [5] |
| GitHub App | Rejected | GitHub recommends it for finer control, but its tokens expire hourly and "need to be re-generated" with code [3]. That means signing code in a stdlib-only runner, and a long-lived App key on the host anyway |
| The human's key in `ssh-agent` | Rejected | It gives agents push, and ADR-0023 section 3 item 5 rules it out |

**Fetch and push are kept apart by `remote.origin.url` and `remote.origin.pushurl`.** The URL goes through the alias, and `pushurl`, which git uses "instead of `remote.<name>.url`" for pushing, stays the human's. Aliases in `~/.ssh/config` are GitHub's documented pattern for several deploy keys [3]. It fails closed: an unset or rewritten `pushurl` sends a push through the alias, which GitHub refuses. `push_url` already reads `--push`, so a signed accept keeps naming the human's URL, and rule 8c reads only the basename.

**`agent-run fetch` makes Step 2 fail fast,** because Step 2 must not depend on what a shell tool happens to do (M57). It runs `git fetch origin` with `BatchMode=yes`, `ConnectTimeout=10`, `ServerAliveInterval=5`, `ServerAliveCountMax=3`, `StrictHostKeyChecking=yes`, `GIT_TERMINAL_PROMPT=0`, an empty `GIT_ASKPASS`, a 120 s limit and a new session, so `/dev/tty` cannot open. `StrictHostKeyChecking=yes` means it never adds a host key [6]. It takes the session lock, which enforces "while planners run, only status and wait". The alias block carries the same limits, so a raw `git fetch origin` and the fetch inside `agent-run push` never ask either.

**What an agent could do with it if misused:**

| It can | It cannot |
|---|---|
| Read this one repository, including later commits, from any machine until the key is deleted. This is the real increase: the checkout is already readable and the network already open, but access now outlives the session. Deploy keys have no expiry [3], while OWASP advises expiry "where possible" [7]. The mitigation is one key per host, revoked on GitHub | Push; reach another repository; approve anything, since the signing key is separate; be read from a planner, developer or gate sandbox, where `.ssh` does not exist |

**Not widened:** a same-user agent changing `remote.origin.url` to forge the upstream `approvers`. It can already do that with `git update-ref`, which ADR-0023 section 3 item 1 accepts. Binding the fetch URL in the accept would not help either, because a forged accept would name whatever URL it liked.

**What is not proven here:** a real read-only key against GitHub. The refusal message is known only from secondary reports [9], and the dry run in `docs/SETUP.md` is what proves it on a real key.

### 5. What 1.41's `make init` needs

1. Ask whether the repository is public or private.
2. Create the key only if absent, and never overwrite one.
3. Add the `Host` block only if absent, with `docs/SETUP.md`'s block as the source.
4. Print the public key and wait for the human to add it on GitHub, with write access unticked.
5. Set `pushurl` first, then `url`.
6. Prove it: `agent-run fetch` exits 0, and a `git push --dry-run` through the alias is refused.
7. Be idempotent.

Writes under `~/.ssh` need the human's approval, per `AGENTS.md`.

### 6. Other agents in the checkout

A process counts when it has this user's uid, a `/proc/<pid>/cwd` at or under the checkout, and an agent's name from the table in its comm, its argv0's base name, or its argv1's base name when argv0 is `node`, `bun`, `deno` or `python*`. A leading dot and `.js`, `.mjs` or `.cjs` are stripped.

**Not flagged:** this process's ancestors and every descendant of the outermost agent ancestor, which are the Orchestrator and its helpers. Run from the human's own terminal there is no agent ancestor, so the Orchestrator is named, which is correct.

**"Did not start":** the scan runs under the session lock, so no agent of the runner's own is alive then. A survivor of an earlier run is named, which is useful.

**It warns and never refuses,** as L47 says. An idle paused session is harmless, and the snapshot comparison already stops a run on any real write. It prints a pid and a table name only, because a command line can hold a prompt or a token. The warning goes to stdout and `events`, and for `implement` to `report.md`.

**Limits:** same uid only. A process whose main thread has exited has no readable working directory [8]. It sees only the working directory, only at that moment, and only agents the table names. A helper the Orchestrator detached from itself is named. Live Codex and OpenCode process shapes are stubbed, not measured.

### 7. Deviations

| # | They say | This ADR | Why |
|---|---|---|---|
| D42 | ADR-0023 section 3 item 4: one deploy key | A second, read-only key for fetching | L47 |
| D43 | ADR-0027 section 1: the verbs the Orchestrator runs | Adds `fetch` | Section 4 |
| D44 | ADR-0025: the fixed note's text | Adds a sentence | M64 |
| D45 | ADR-0024: `start` is silent about other agents | `start` and `implement` warn | L47 |

### 8. Self-test

`tools/prism/orchestrator-gate-test.sh` gains the text pins, the audit, `fetch`, the URL split through the whole loop, and the warning, each with sabotage. `tools/prism/agent-run-gate-test.sh` proves the key is hidden from the sandboxes and that `docs/SETUP.md`'s real `Host` block resolves. `tools/prism/structure-gate-test.sh` proves rule 8c passes an alias origin.

## Consequences

- **Step 2 cannot hang,** and it reports a behind count that is current.
- **A private repository holds a passphrase-less key on the host,** readable by the unsandboxed Orchestrator. Section 4 says what that gives it.
- **The concision rule for chat is unenforced.** A check would need a per-agent reader in `context-stats`.
- **A plan's questions shrink by instruction only.** Step 6 still relays any that a planner asks.
- **Reconsider if:** a real run shows planners still bringing implementation questions, the warning proves noisy, or GitHub changes what a read-only deploy key can do.

## Alternatives considered

- **Refusing a Prompt #1 with a missing text.** Stronger, but it narrows `draft`, against the additive scope.
- **Refusing to start beside another agent.** It would block an idle paused session, and L47 says warn.
- **The fail-fast flags as a long command in Step 2.** It leaves the guarantee in prose, and no self-test could cover what an agent actually types.
- **`GIT_SSH_COMMAND` with a key path and no alias.** It leaves `git fetch origin` itself on the human's key, so the fetch inside `agent-run push` still asks.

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

- `docs/ROADMAP.md` lines 47 and 49 (Sessions 1.39a and 1.41).
- [ADR-0023](0023-orchestrator-cli-design.md), the design; [ADR-0025](0025-planning-phase.md), the planning phase; [ADR-0027](0027-orchestrator-loop-and-self-test-selection.md), the loop. All stay as written.
- **This change's files:** `ORCHESTRATOR.md`, `tools/prism/agent-run.py`, `tools/prism/agents.toml`, `tools/prism/orchestrator-gate-test.sh`, `tools/prism/agent-run-gate-test.sh`, `tools/prism/structure-gate-test.sh`, `docs/SETUP.md`, `docs/AGENT-REFERENCE.md`, `docs/adr/README.md` and this ADR.

1. Anthropic, [Effective context engineering for AI agents](https://www.anthropic.com/engineering/effective-context-engineering-for-ai-agents).
2. Sharma et al., [Towards Understanding Sycophancy in Language Models](https://arxiv.org/html/2310.13548), section 3.3.
3. GitHub, [Managing deploy keys](https://docs.github.com/en/authentication/connecting-to-github-with-ssh/managing-deploy-keys).
4. OWASP, [LLM06:2025 Excessive Agency](https://genai.owasp.org/llmrisk/llm062025-excessive-agency/).
5. GitHub, [Managing your personal access tokens](https://docs.github.com/en/authentication/keeping-your-account-and-data-secure/managing-your-personal-access-tokens).
6. OpenBSD, [ssh_config(5)](https://man.openbsd.org/ssh_config); [git(1)](https://git-scm.com/docs/git); the local `man ssh_config` and `man git-config`.
7. OWASP, [Secrets Management Cheat Sheet](https://cheatsheetseries.owasp.org/cheatsheets/Secrets_Management_Cheat_Sheet.html), section 2.7.4.
8. Linux man-pages, [proc_pid_cwd(5)](https://man7.org/linux/man-pages/man5/proc_pid_cwd.5.html).
9. Secondary only: a [Bitrise forum report](https://discuss.bitrise.io/t/error-the-key-you-are-authenticating-with-has-been-marked-as-read-only/5380) of GitHub's read-only key error.

## Corrections

**2026-11-17, Session 1.41 (`docs/ROADMAP.md` L51, [ADR-0034](0034-public-release-onboarding.md), deviation D71).** What that changes in section 5:

- **Items 2 to 4 are the human's own terminal steps,** from `docs/SETUP.md` "The read-only fetch key": creating the key, adding the `Host` block, and adding the public half on GitHub with write access unticked. No agent creates, reads, lists or probes a key or `~/.ssh`.
- **Item 6 is split.** Its `agent-run fetch` is the agent's, run once after the first push (`INSTALL.md` step 7); its refused dry-run push through the fetch alias is the human's, in their own terminal.
- **Items 1, 5 and 7 are `make init`'s:** it takes public or private from `INSTALL.md`'s answers, sets `pushurl` first, then `url`, and is idempotent.
- **The sentence after the list** no longer arises: `make init` writes nothing under `~/.ssh`.
