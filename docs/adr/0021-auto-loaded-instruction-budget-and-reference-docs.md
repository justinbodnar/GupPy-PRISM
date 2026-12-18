---
id: "0021"
title: "Auto-loaded instruction budget and on-demand reference docs"
status: accepted
date: 2026-11-04
deciders: [Justin Bodnar]
governs: [all]
notes: "Extends ADR-0003: the structure gate gains rule 10. Uses the measurement from ADR-0020."
---

# ADR-0021: Auto-loaded instruction budget and on-demand reference docs

- **Status:** Accepted
- **Date:** 2026-11-04
- **Deciders:** Justin Bodnar

## Context

`docs/ROADMAP.md` Session 1.32 (line 39) traces where first-turn and orient-phase tokens come from, per agent, then trims what the repo controls. Line 5 requires a comparison against the ForgeKit counterpart. `make context-stats TREND=1` (ADR-0020) showed first-turn load rising from about 50K to 62K tokens in three days.

All figures below were measured on 2026-11-04 on the dev host, with Claude Code 2.1.318 and Codex CLI 0.166.0. Transcript scripts printed only key names, lengths and integers.

### Where one first turn's tokens come from (Claude Code, 62,443 tokens)

| Source | Chars | Tokens | Controlled by |
|---|---|---|---|
| API system blocks | 9,003 | about 3.0K | Host |
| 16 eager tool schemas (`Artifact` alone 38,390 chars) | 78,481 | about 26.4K | Host |
| **Cached prefix: the two rows above** | 87,484 | **29,502 exact** | Host |
| `AGENTS.md` | 30,794 | about 11.7K (`/context`: 11.5K) | **Repo** |
| Skill listing | 29,289 | about 11.1K (`/context`: 9.7K) | Host |
| Deferred tools, agent types, MCP instructions, plan mode, environment, date | 16,100 | about 6.1K | Host and session |
| Prompt #1 | 6,417 | about 2.4K | Orchestrator |
| git status, attribution, local command records, `MEMORY.md`, wrappers | 4,143 | about 1.6K | Host and session |
| **Written to cache: the five rows above** | 86,743 | **32,939 exact** | |

Only the bold totals are exact API counts. The other token figures apply each group's own ratio, 2.97 and 2.63 chars per token. `/context` reported 40.5K before any message, against 62.4K here, so the two numbers must not be compared with each other. About 10K of that gap is tool schemas that `/context` reports as 16.1K and the recorded request sizes at about 26.4K; the reason was not found.

`AGENTS.md` grew 17,144 bytes across 23 commits, about 758 bytes per commit, while first-turn load rose 11.9K tokens. The growth accounts for 6.4K tokens at `/context`'s ratio and 7.8K at a regression slope of 0.457 tokens per byte (R² 0.934, n=26). The slope is an upper bound, because host changes in the same days inflate it. The host prefix alone flips between about 27.5K and 29.5K with no repo change.

### What auto-loads, per agent

| Agent | Auto-loads `AGENTS.md`? | Evidence | First-turn load |
|---|---|---|---|
| Claude Code, main session | Yes, whole, when no `CLAUDE.md` exists | An `attachment:instructions` row; the setting `claude-md-or-agents-md` is in the 2.1.318 binary | 50,495 to 63,166 over 26 sessions |
| Claude Code, Explore and Plan subagents | No | 0 of 17 transcripts hold the text | Median 19,570 and 20,278 |
| Codex CLI, main session | Yes, whole | A 30,883-char rollout block holds the file verbatim once | 22,372, with a 123-char prompt, one session |
| Codex CLI, forked sub-agent | Yes, inherited | The same text, in a rollout that also holds the parent's history | 30,004, one sample |
| Gemini CLI, Cursor | Unmeasured | No transcripts on this host | Unmeasured |

`AGENTS.md` costs Codex about 7.7K tokens, or 34% of its first turn. This is inferred, not counted: 10,340 uncached tokens over 41,665 chars gives 4.03 chars per token, assuming the 12,032 cached tokens are the base instructions and tools.

### No double load

`ORCHESTRATOR.md` step 4a tells a session to read `AGENTS.md`, so a second load was suspected. On Claude Code it does not happen:

- The recorded first request holds the text exactly once in 26 of 26 sessions.
- 27 sessions hold 0 whole-file re-reads through any tool. All 19 re-reads are partial, at turn 13 or later, and total 79,537 chars. They read as sessions preparing edits to `AGENTS.md`.

Step 4a therefore stays as it is. Codex is unmeasured here: its one rollout had a 123-char prompt, not Prompt #1.

### Codex's silent cap

OpenAI's guide says Codex stops adding instruction files once their combined size reaches `project_doc_max_bytes`, 32 KiB by default. A third-party guide says no warning is shown. `AGENTS.md` had reached 30,875 bytes, 94% of the cap and about 2.5 commits away at the growth rate above. The last sections of the file were the first at risk, and "When to stop and ask the developer" was among them.

## Decision

### 1. `AGENTS.md` holds rules and pointers

A section stays in `AGENTS.md` if an agent needs it on every turn, or if a gate or self-test pins it there. Anything else moves, verbatim, to one of two on-demand docs, and leaves a pointer of the form `` `docs/X.md` § "Heading" `` in the section an agent would look in. Nothing is deleted without a home.

| Doc | Sections |
|---|---|
| `docs/GATES.md` | Gate catalogue; Running the gate as written; Deploy declaration |
| `docs/AGENT-REFERENCE.md` | Pre-approved operations; Session economics; Code-graph refresh notes; Module README discipline; Starter prompt template |

A pointer names a plain path. An import would load the doc on every turn and defeat the budget.

### 2. The budget: 16,384 bytes

Rule 10a of `tools/prism/check-structure.sh` sums the size of every auto-loaded instruction file in the checkout and fails above 16,384 bytes.

**Why bytes:**

- **Lines would have missed this.** The file had 193 lines, under the 200 that vendor guidance suggests, yet 12 lines exceeded 500 chars and the longest was 2,504.
- **Tokens are not vendor-neutral.** The same file measures 2.63 chars per token on Claude Code and about 4.03 on Codex, and an offline Bash stage has no tokenizer.
- **Bytes are deterministic,** need no dependency, and are Codex's own unit.

**Why 16,384:**

- It is half of Codex's 32 KiB cap, which leaves room for a global or nested file in the same chain.
- It sits 1,836 bytes above the trimmed file (14,548 bytes), room for about 30 one-line module bullets.
- It equals about 6.1K tokens at the Claude Code ratio.
- The pre-trim file fails it, and the first committed version (13,432 bytes) would have passed.

**What counts,** at any depth: `AGENTS.md`, `AGENTS.override.md`, `CLAUDE.md`, `CLAUDE.local.md`, `GEMINI.md`, `.cursorrules`, `.claude/rules/*`, `.cursor/rules/*` and `.github/copilot-instructions.md`. Symlinks count at their target's size. `.git`, `.venv`, `node_modules`, `.codegraph` and `__pycache__` are pruned. Only `AGENTS.md` is measured on both agents here; the other names come from vendor documentation.

**Gitignored local files count, deliberately.** A developer's `CLAUDE.local.md` can fail the structure gate on their host even though the repo's own files are within budget. This is on purpose, because that file is auto-loaded all the same, and the cost it adds is real.

**A `CLAUDE.md` is not refused.** A downstream may add one, and it counts toward the budget. This repo does not ship one, because its presence stops Claude Code auto-loading `AGENTS.md`, and slimming `AGENTS.md` serves every agent. A very small `CLAUDE.md` passes the budget while hiding `AGENTS.md`'s rules from Claude Code, so a downstream that adds one takes on carrying those rules itself.

### 3. Rule 10

| Clause | What must hold |
|---|---|
| 10a | The total size above stays within budget. An unreadable file, a dangling symlink or a directory the search cannot read fails |
| 10b | No auto-loaded file holds a word starting with an at-sign, the form Claude Code's import syntax takes in memory files. Whether it expands one in `AGENTS.md` is unmeasured, so the rule fails closed |
| 10c | Each manifest entry holds: the named `AGENTS.md` H2 exists, its body holds the literal pointer, and the doc has that exact `## Heading`. A pointer in another section does not count |
| 10d | Every `docs/….md` path `AGENTS.md` names exists. A glob is not a path |

The manifest lives in `check-structure.sh`:

| `AGENTS.md` section | Doc | Heading |
|---|---|---|
| Before committing | `docs/GATES.md` | Gate catalogue |
| Before committing | `docs/GATES.md` | Running the gate as written |
| After the commit: `make deploy` | `docs/GATES.md` | Deploy declaration |
| Context discipline (mandatory) | `docs/AGENT-REFERENCE.md` | Session economics |
| Refreshing the code-graph index | `docs/AGENT-REFERENCE.md` | Code-graph refresh notes |
| Session economics | `docs/AGENT-REFERENCE.md` | Session economics |
| Tool-permission preamble | `docs/AGENT-REFERENCE.md` | Pre-approved operations |
| Module README discipline | `docs/AGENT-REFERENCE.md` | Module README discipline |
| Starter prompt template | `docs/AGENT-REFERENCE.md` | Starter prompt template |

Rule 10 runs outside the identity block, so a broken `project.toml` cannot hide it. Raising the budget or changing the manifest is an edit under `tools/prism/`, so it stops for approval (`AGENTS.md` "When to stop and ask the developer" #4).

### 4. What stays in `AGENTS.md` because something pins it

| Pin | What it needs |
|---|---|
| Structure rule 2 | `## Module index` and its bullets |
| Structure rule 7, `docs/DOWNSTREAM.md` step 4 | The literal `--repo` in "How to navigate the codebase" |
| Graph self-test 00k | The wrapper command with `<verb> <arg>` |
| Deploy self-test 00f | Ritual 2's five bold items, the base repo's N/A, and the deploy heading |
| Doctor self-test 14o | `` `make doctor` ``, `` `tools/prism/doctor-gate-test.sh` ``, `` `docs/SETUP.md` `` |
| Context-stats self-test 00k | `` `make context-stats TREND=1` `` |
| Context-stats self-test 00l | The preamble section names `` `tools/prism/context-stats-gate-test.sh` `` and not `make context-stats`, which reads private transcripts |
| `Makefile`, `README.md`, `.githooks/README.md`, `docs/SETUP.md`, `ORCHESTRATOR.md` | The section names they cite, and the numbering of rule 6 and stop-and-ask #4 and #5 |

### 5. Mapping against ForgeKit

| ForgeKit item | GupPy location | Status | Reason |
|---|---|---|---|
| `CLAUDE.md` (43 lines, 1.1K, a gitnexus-managed block) | None | Not ported | The human rejected it. A tool writes it, and its presence is what stops `AGENTS.md` auto-loading |
| Always-loaded `CLAUDE.md`, with `AGENTS.md` read because Prompt #1 says so | `AGENTS.md` auto-loaded and trimmed; step 4a unchanged | Adapted | ForgeKit's 31.6K defers the file rather than removing it: its Read costs 21,149 chars at orientation |
| `AGENTS.md` "Before committing", one bullet per stage | One-line stage list, plus `docs/GATES.md` | Adapted | GupPy's bullets are about three times longer |
| "Session economics" framing and first three bullets | `docs/AGENT-REFERENCE.md` | Ported | Moved, wording as GupPy already adapted it |
| "Session economics" dollar figures, 150K note, Haiku saving | None | Not ported | ForgeKit's figures, unmeasured here (ADR-0020) |
| "Watch the orient-phase floor" | `AGENTS.md` "Session economics" | Adapted | Stays auto-loaded, no fixed numbers |
| `~28K` and `~35K` floor numbers | None | Not ported | ADR-0020 sets no target |
| "Tool-permission preamble" | Short form in `AGENTS.md`, full list in `docs/AGENT-REFERENCE.md` | Adapted | GupPy's list is about three times longer; the approval list stays |
| "Effort level" | `docs/AGENT-REFERENCE.md` | Adapted | A human's session setting, not a per-turn rule |
| "Refreshing the gitnexus index" history | `docs/AGENT-REFERENCE.md` | Adapted | The rule stays, the history moves |
| "Module README discipline" | `AGENTS.md` rule, `docs/AGENT-REFERENCE.md` detail | Adapted | The gate prints the hint |
| "Operational runbooks" pointer list | `AGENTS.md` "Operational runbooks" | Ported | Already GupPy's on-demand pattern |
| `.claude/skills/gitnexus/*`, named from `CLAUDE.md` | `docs/` pointers | Not ported | Single-vendor; plain docs serve every agent |
| `PROBLEMS-TO-TACKLE.md` "Slim AGENTS.md (~200 tokens)" | None | Not ported | Session 1.28. ForgeKit's own file contradicts the figure |
| No size budget | Rule 10 | Addition | ForgeKit has no equivalent |

## Consequences

- **`AGENTS.md` falls from 30,875 to 14,548 bytes,** about 6.1K to 7.5K fewer tokens on every Claude Code request and about 4.1K on Codex. It is back under Codex's cap with room to spare.
- **Growth now has a cost at commit time.** A new rule either fits or displaces something, and reference material goes to a doc.
- **A gate detail is one hop away.** An agent reads `docs/GATES.md` when a stage fails, and pays for it only then. `README.md`, `.githooks/README.md` and `docs/SETUP.md` still cite `AGENTS.md` "Before committing", which holds the stage list and the pointer.
- **The gate enforces while this ADR is proposed.** Rule 10 runs from this commit, and the human flips the status.
- **A developer's local file can block their commits,** as section 2 says. The error names each file and its size.
- **The budget stops at the checkout.** A host-level file such as `~/.claude/CLAUDE.md` or `~/.codex/AGENTS.md` is invisible to it, though Codex's cap still counts one.
- **Most of the first turn is outside the repo's reach.** About 19% is `AGENTS.md`. Plugins, connectors and tool schemas are host settings, listed for the human and not changed here.
- **Explore and Plan subagents do not see `AGENTS.md`,** so its rules do not bind them by auto-load, and this trim does not change their load.
- **The manifest is a second list to keep.** Moving another section means adding an entry, or the move has no check behind it.
- **Reconsider if:**
  - a vendor documents a different cap or stops auto-loading `AGENTS.md`;
  - a Codex session given Prompt #1 re-reads `AGENTS.md`, which would reopen step 4a;
  - a downstream's rules cannot fit, which needs its own decision and evidence rather than a quiet raise.

## Alternatives considered

- **A `CLAUDE.md` to suppress the auto-load:** rejected by the human. It serves one vendor, and it hides the rules rather than shortening them.
- **A line cap:** the file already passed one at its worst.
- **A token cap:** it differs per vendor and needs a tokenizer in an offline stage.
- **One large on-demand doc:** an agent debugging a gate would pay for the tool list and the starter prompt too.
- **Moving the rituals out:** deploy self-test 00f pins them in `AGENTS.md`, and `ORCHESTRATOR.md` t.2 cites them there.
- **Editing `ORCHESTRATOR.md` step 4a:** the double load it would prevent was not measured.
- **The manifest in a separate file:** a new artifact and a new thing to parse, for a list only this script reads.
- **A verify-stage threshold on token load:** ADR-0020 rejected it, since a vendor's release could then block every commit.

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

- `docs/ROADMAP.md` lines 5 and 39 (Session 1.32); line 35 (Session 1.28).
- **ForgeKit-PRISM, read-only:** `CLAUDE.md`, `AGENTS.md` ("Before committing", "Session economics", "Tool-permission preamble"), `ORCHESTRATOR.md` step 4a, `PROBLEMS-TO-TACKLE.md` section 1.
- **OpenAI:** [Custom instructions with AGENTS.md](https://developers.openai.com/codex/guides/agents-md) (`project_doc_max_bytes`; read as a search excerpt, because the page could not be fetched).
- **Third-party, on Codex's silent cap:** [Bootstrapping AGENTS.md](https://codex.danielvaughan.com/2026/04/08/bootstrapping-agents-md/).
- **Claude Code:** [v2.1.277 notes, secondary](https://dev.classmethod.jp/en/articles/20260919-cc-updates-v2-1-278/) (reading `AGENTS.md` when there is no `CLAUDE.md`), [memory docs](https://docs.claude.com/zh-CN/docs/claude-code/memory) (imports, loading), [secondary guide](https://dannywillems.github.io/2026/01/16/claude-code-memory-system.html) (the 200-line target). The behaviour itself was measured from this host's transcripts and binary.
- **Related ADRs:** [ADR-0003](0003-structure-and-markdown-gates.md), [ADR-0012](0012-gate-runner-hardening-against-make-environment.md), [ADR-0014](0014-deploy-hook-and-no-target-declaration.md), [ADR-0015](0015-code-graph-tool-and-fail-closed-query-wrapper.md), [ADR-0016](0016-project-identity-and-name-agreement.md), [ADR-0020](0020-context-stats-and-per-agent-transcript-readers.md).
- **This change's files:** `AGENTS.md`, `docs/GATES.md`, `docs/AGENT-REFERENCE.md`, `tools/prism/check-structure.sh`, `tools/prism/structure-gate-test.sh`, `README.md` (Layout table), `PRISM.md` (repo-layout tree), `docs/adr/README.md` and this ADR.
