---
id: "0015"
title: "Code-graph tool and fail-closed query wrapper"
status: accepted
date: 2026-11-03
deciders: [Justin Bodnar]
governs: [all]
---

# ADR-0015: Code-graph tool and fail-closed query wrapper

- **Status:** Accepted
- **Date:** 2026-11-03
- **Deciders:** Justin Bodnar

## Context

`docs/ROADMAP.md` Session 1.01 (line 8) gives agents a queryable code graph, with `context`, `impact` and `query` verbs and an index-refresh command, so sessions read the graph instead of the codebase. Line 5 requires a comparison against the ForgeKit counterpart (commit 8ba48d5): `.mcp.json`, `CLAUDE.md`, `prism:graph-refresh` and `check-structure.sh` rule 7.

ForgeKit's tool, GitNexus, parses Python, but its license is PolyForm Noncommercial 1.0.0, which is not OSI open source. That holds for ForgeKit's pin, 1.6.4, as well as the latest release, although ForgeKit's `PRISM.md` line 192 says MIT. `PRISM.md` standing instruction 2 and its "All must be OSS" line rule it out, because a downstream may be commercial. It was not installed or run.

**Measured on 2026-11-03 on the dev host** (Python 3.14.4, Node 22.22.1, npm 9.2.0), on scratch clones.

Recall means known call edges found, of 11, on a fixture of the call forms ADR-0002's boundary rules produce: package-root attribute call, alias, re-export, a reference passed to `map`, method, classmethod, staticmethod, decorator, test call, and a call inside a hyphenated checker.

| Tool | License | Recall | Index build, size | Notes |
|---|---|---|---|---|
| `@colbymchenry/codegraph` 1.6.2 | MIT | 10 | 1.2-1.7 s, 1.7 MB | Symbol-level `impact`. Telemetry on by default |
| `code-review-graph` 2.3.9 | MIT | 7 | 1.35 s, 13 MB | `impact` takes files only. 76 packages; passes the `audit` stage. MCP schemas 39 KB |
| `@optave/codegraph` 3.17.0 | Apache-2.0 | 7 | 1.83 s, 4.1 MB | 103 packages, 379 MB. Concept search needs embeddings |
| `codebase-memory-mcp` 0.12.1 | MIT | 7 | 6.5 s, 13 MB | 4.8 s per query. Embedding data in a 331 MB binary. The best release signing |
| `roam-code` 14.1.0 | Apache-2.0 | 5 | 24 s first run, 0.9 MB | First index downloads 21 MB of native parsers from GitHub, outside `uv.lock`'s hashes |
| `code2flow` 2.5.1 | MIT | 4 | None | No release since 2023-01. No verbs |
| `pyan3` 2.9.0 | GPL-2.0-or-later | 3 | None | `--function` returned nothing, exit 0, for nodes that exist |
| `grimp` 3.17 | BSD-2-Clause | 0 | None | Modules only; cannot load a hyphenated checker |
| `jedi` 0.20.1 | MIT | 10 | None | A library with no verbs, so it would be a custom build |

Under ADR-0002 a module calls another through its package root, usually re-exported (`alpha.compute()`). `code-review-graph`, `optave` and `roam-code` all missed that form, and an `impact` that misses it fails at the job it exists for.

**What codegraph 1.6.2 does on its own**, each of which the wrapper below exists to stop:

1. `node normalise` answers about `normalize`, and `node Engine` answers about the file `security-check.py`, with exit 0.
2. From a nested repo with no index, it walks up and answers from the parent's index with exit 0. `-p` does not stop it.
3. During a rebuild, `callers` said "not found", then returned 5 of 8 definitions, then 8, all with exit 0.
4. A miss exits 0 in `impact`, `node`, `callers` and `query`.
5. A query gives no staleness warning; only `status --json` reports pending changes.
6. It has no repo flag and no version pin.
7. `impact` defaults to depth 2, which dropped 2 of 7 true symbols on the fixture. Depth 3 and up found all 7.
8. Telemetry and an update check are on by default. Unset, it wrote a telemetry queue under `HOME`.

PRISM.md standing instruction 3 forbids custom code unless no free tool does the job and the human approved the build. No tool does these checks, and the approval is the Session 1.01 plan.

## Decision

### 1. The tool and its install

- **The package.** `@colbymchenry/codegraph-linux-x64` 1.6.2, the self-contained Linux bundle (Node 24.16.0, a Rust kernel, WASM grammars; 286 MB). `tools/prism/graph-tool/package.json` pins it exactly, and `package-lock.json` carries its sha512.
- **Directly, not through `@colbymchenry/codegraph`.** There the bundle is an `optionalDependency`: a tampered hash made `npm ci` exit 0 and skip it, and that package's launcher would then download the bundle from GitHub. Directly, the same tamper exits 1 with `EINTEGRITY`. The launcher is gone too, so the tool runs with no host Node.
- **`make graph-install`** runs `npm ci --ignore-scripts` with `HOME`, npm's cache and its configs in a temp dir, then checks the installed version. `make dev` and CI do not install it, because nothing in `verify` reads the graph.
- **Cooldown.** ADR-0010's mechanism covers uv only, so a bump picks a release at least two weeks old by hand. 1.6.2 was published 2026-10-03.

### 2. The wrapper

`tools/prism/graph-query.py` is stdlib-only, mode 100644, with no shebang, and is run by `.venv/bin/python -I -B`. It always targets the repository it lives in.

| Verb | Tool command | Why |
|---|---|---|
| `context <symbol> [--file F]` | `node` | Source plus caller and callee trail |
| `impact <symbol> [--file F] [--depth N]` | `impact --depth 5` | Depth 3 found everything on the fixture; 5 adds margin |
| `query <phrase> [--limit N]` | `query --limit 10` | 9 of 10 test phrases hit the right file at under 1 KB. `explore` returned 14 KB |

A verb runs these checks in order, and the first that fails ends the run:

1. `--repo` names this repository's folder (exit 2).
2. `package.json` pins one exact version, and the launcher exists (exit 1).
3. A shared `flock` on `.codegraph/prism.lock`, which `refresh` holds exclusively (exit 3). A status check alone leaves the mid-build race open.
4. `status --json`: `version` is the pin (exit 1). The index is initialized, `indexPath` is this repository's, `worktreeMismatch` is null, `index.state` is `complete`, `builtWithVersion` is the pin, `reindexRecommended` is false, `nodeCount` is above 0, and `pendingChanges` are all 0 (exit 3).
5. `.codegraph/prism-stamp.json` names this repository, this root and the pin (exit 3). Only the stamp catches an index copied from an identical tree.
6. `--file`, if given, is a real file in the repository (exit 2).
7. The verb runs with `--` before its argument, under a time limit, and must exit 0 (exit 1).
8. The answer names what was asked. `context` requires the exact symbol in its first line, and with `--file` every location must be that file. `impact` and `query` require their header. No-match text exits 4, and anything else, including empty output, exits 1.

Exit 0 prints a first line, then the tool's answer:

```text
graph: current - GupPy-PRISM, HEAD 20c50df2ce8a (worktree clean), index built at 20c50df2ce8a, codegraph 1.6.2, 464 nodes
```

The tool's environment is built from nothing: `PATH=/usr/bin:/bin`, a temp `HOME` and `TMPDIR` removed on exit, a fixed locale, `DO_NOT_TRACK=1`, `CODEGRAPH_TELEMETRY=0`, `CODEGRAPH_NO_UPDATE_CHECK=1` and `CODEGRAPH_NO_DOWNLOAD=1`. The caller cannot re-enable telemetry.

### 3. Refresh and the index

`make graph-refresh` checks the version first, so a wrong tool cannot cost a good index. It takes the exclusive lock, deletes the stamp, then runs `sync` if the index is healthy or merely stale, and otherwise deletes the database and runs `init`. It re-checks the result and writes the stamp last, by atomic replace, so a crash leaves queries failing closed. A sync after edits matched a fresh build on counts and callers.

The index is `.codegraph/`: gitignored, never committed, 1.7 MB here and 206 MB at 3,722 Python files (75 s to build, 5.5 s to sync one file). Delete it any time; it rebuilds. `.gitignore` is load-bearing: the tool's own `.codegraph/.gitignore` un-ignores itself, so without the repository's entry `git add -A` commits that file.

### 4. What stale means, and no verify stage

An index is stale when an indexed source differs from it, not when HEAD moves. A doc-only commit leaves it current, and 3 of the 5 commits before this session were doc-only. An agent or the Orchestrator knows the index matches from exit 0 and the first line.

There is no new verify stage:

- A stale index cannot answer, so a stage adds no safety at query time.
- Any code change makes the index stale at commit time, so the stage would have to refresh inside the hook: a write in a chain whose stages never write.
- CI would need a 286 MB tool for nothing.

### 5. No MCP server

The agent-side setup is the `AGENTS.md` instruction and its Tool-permission preamble. No `.mcp.json` is committed:

- `ORCHESTRATOR.md` L11 needs the CLI anyway.
- `serve --mcp` started a daemon still running 268 s after its client exited, and it wrote to `$HOME/.codegraph/daemons/`.
- Its file watcher writes the index outside the wrapper's lock, version pin and repo check.
- It costs 8.5 KB (about 2.1k tokens) per session in instructions and schemas, used or not.

Every agent has a shell, so this stays multi-vendor.

### 6. Rule 7

`tools/prism/check-structure.sh` fails if `AGENTS.md` names no `--repo <name>`, or if any `--repo <name>` in `AGENTS.md`, `ORCHESTRATOR.md` or `PRISM.md` differs from the repository folder's name. A project copied from this template inherits those docs, so the stale name fails at the first commit instead of at the first query. The folder is the identity, as in ForgeKit. GitHub documents the checkout path as `/home/runner/work/my-repo-name/my-repo-name`, so CI needs no change.

### 7. Self-test

`tools/prism/graph-gate-test.sh [NODE_MODULES_DIR]` (mode 100755) runs on demand and is not chained into `make verify`. It needs git, make, strace, bwrap and the installed tool, never reaches the network, and fails rather than skips without the tool. Fixtures are throwaway git repos holding copies of the real wrapper and pin files and a link to the real tool. It never writes the real index.

| Group | What it checks |
|---|---|
| 00 shape | Modes, the pin and lock, `.gitignore`, the shell pins, the unchanged verify chain and gate goals, the docs' wiring |
| 01 golden | Refresh, then each verb, on known symbols, including a hyphenated checker |
| 02 recall | The 10 edges measured here, so a tool bump that loses cross-module edges fails |
| 03 answers | No match, fuzzy names, empty and unrecognised output, a failing tool, `--` before the argument |
| 04 flags | `--repo` missing, wrong or wrong case; bad `--file`, `--depth` and `--limit` |
| 05 tool | Missing, not executable, wrong version, garbled status, a hang |
| 06 pin | Non-exact, other package, missing, differing from the installed tool |
| 07 index | Every stamp and status field; damaged databases; a foreign index, and a copy from an identical tree |
| 08 walk-up | A nested repo never gets its parent's answer; a nested refresh leaves the parent alone |
| 09 stale | Edit, add, delete, YAML, code commit, older checkout, same-size edit with the mtime restored |
| 10 not stale | Doc-only commit, `touch`, and edits to files the graph does not index |
| 11 races | Each lock held; a real refresh on a larger tree while querying |
| 12 refresh failure | A failing or killed build leaves no stamp; a wrong tool leaves the stamp alone |
| 13 environment | The exact child environment; 0 connects under strace; nothing written to `HOME` |
| 14 no network | The golden flow inside `bwrap --unshare-net` |
| 15 docs safe | Docs, `.git/config` and hooks byte-identical after refresh and verbs; no `.md` in the index |
| 16 recipes | The real targets, with a stubbed npm for the install |
| 17 real tree | Snapshot unchanged, temp dir gone, no process left |

### 8. Mapping against ForgeKit

| ForgeKit (8ba48d5) | GupPy |
|---|---|
| `.mcp.json` (`forgekit-graph`, `gitnexus mcp`) | Dropped (§5). Stricter: every call checks version, repository and staleness |
| `CLAUDE.md`: impact before editing, `query` to explore, `context` for a symbol | Adapted: `AGENTS.md` navigation. GupPy has no `CLAUDE.md` |
| `CLAUDE.md`: `detect_changes`, `rename`, HIGH/CRITICAL rules | Dropped: no risk levels here, and line 8 names three verbs |
| `CLAUDE.md`: resources, skill tables, the upstream-managed block | Dropped: GitNexus-specific. GupPy docs stay human-owned |
| `composer prism:graph-refresh` | Adapted: `make graph-refresh`. Stricter: scrubbed environment, lock, stamp, re-verified before success |
| `--skip-agents-md` | Dropped: `init`, `sync` and `status` leave tracked files alone, and nothing runs `install`. Stricter: self-test group 15 asserts it |
| `check-structure.sh` rule 7 | Adapted (§6). Stricter: required in `AGENTS.md` and checked in three docs, where ForgeKit passes when the line is absent; plus the run-time `--repo` and stamp checks |
| SETUP `npm install -g gitnexus@1.6.4` | Adapted: `make graph-install`. Stricter: a sha512 lock instead of a bare global version pin. `docs/SETUP.md` is Session 1.18 |
| SETUP `gitnexus analyze .`, and re-indexing after a fork | Adapted: `make graph-refresh`; rule 7 turns the rename into a gate failure |
| `.gitignore` `/.gitnexus/` | Adapted: `.codegraph/` and `node_modules/` |
| `ORCHESTRATOR.md` L11, Step 2, 4b | Adapted, same places. The `--repo` flag is kept, and now enforced |
| `AGENTS.md`: any `npx gitnexus` pre-approved | Adapted. Stricter: only the wrapper and targets are pre-approved, never the bare tool |
| `checks.yml` `!.gitnexus` | Dropped: GupPy's CI has no step that needs it |
| ADRs citing GitNexus | Nothing to port: only the boilerplate AI-assistant note mentions it |

## Consequences

- **Agents and the Orchestrator get focused answers.** On one checker a graph answer is 78% to 97% smaller than reading the file. On the two-file sample package it costs slightly more than reading it, so the payoff is on larger files and on a downstream. A query takes about 0.6 s.
- **Telemetry is on by default in the bare tool.** The wrapper forces it off (0 connects measured, nothing written to `HOME`), so `AGENTS.md` forbids running the bare binary, and its `install` and `upgrade` commands.
- **Outside the `audit` gate.** pip-audit reads only `uv.lock`. The tool has a verified hash and is never on the commit path, but it bundles Node and 12 npm packages that no gate scans. OSV showed 0 advisories for it on 2026-11-03, a one-off check.
- **One dominant maintainer:** 1,644 commits against 30 for the next contributor, a bot. The pin, the recall self-test and the reconsider list below are the mitigation.
- **286 MB per dev host,** gitignored, and linux-x64 only. Another architecture fails loudly at `npm ci`; a downstream on one edits the pin and re-locks.
- **Not every edge is right.** 4 of 304 edges between checkers were false, from name matching (`.strip()` resolved to a `strip` function in another file), so `impact` can over-report. A decorator use is not reported as a caller.
- **Python and YAML only.** Bash, the Makefile, TOML and Markdown stay ripgrep territory, and an edit to them does not make the index stale.
- **A clone in a differently named folder fails `structure`** and the `--repo` check until it is renamed, as in ForgeKit.
- **Someone must refresh.** After a code commit, a query exits 3 until `make graph-refresh` runs. `AGENTS.md` tells sessions to run it, and `ORCHESTRATOR.md` L11 tells the Orchestrator to ask the human.
- **Self-test snapshots list ignored files individually,** so a refresh during another self-test fails that test's "worktree unchanged" case.
- **`docs/SETUP.md` (Session 1.18) must document `make graph-install`.** Session 1.16 inherits the literal `GupPy-PRISM` in the docs; rule 7 flags it.
- **Reconsider if:**
  - an OSI-licensed Python-native tool reaches this recall, which would bring the tool under `audit`;
  - telemetry stops honoring its opt-out, or the license changes;
  - the maintainer stops, or a self-test group breaks on a bump;
  - MCP clients gain a way to fail per call, or the daemon stops outliving its client.

## Alternatives considered

- **GitNexus:** ForgeKit's tool, ruled out by its license.
- **`code-review-graph`:** Python-native, MIT, inside `uv.lock` and passing `audit`, but it missed package-root calls (recall 7), its `impact` takes files only, and it adds 76 packages.
- **`roam-code`:** the closest verb names, but its native parsers download at run time from outside the hash chain, and its recall was 5.
- **`codebase-memory-mcp`:** the best release signing, but recall 7, 4.8 s per query, and embedding data in the binary.
- **`@optave/codegraph`:** exact verb names, but recall 7, and 103 packages outside any gate.
- **`jedi` behind a wrapper, or `grimp`, `pyan3`, `code2flow`:** a custom query engine, or too little of the graph.
- **`.mcp.json`, optionally launched through the wrapper:** it would check only at startup, with the daemon and watcher running outside the lock.
- **A verify stage for staleness:** see §4.
- **Failing whenever HEAD moves:** forces a refresh after every doc-only commit, though the graph is still right.
- **A wrapper fingerprint of the sources:** duplicates `pendingChanges`, which already caught a same-size edit with the mtime restored.
- **The origin remote's basename as the repository's identity:** a fresh copy still pointing at this origin would pass rule 7.
- **A post-commit hook that refreshes:** `.githooks/` was out of bounds, and it would slow every commit for sessions that never query.
- **`make graph-query`:** direct invocation is simpler, and no argument has make's quoting to survive.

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

- **ForgeKit-PRISM commit 8ba48d5:** `.mcp.json`, `CLAUDE.md`, `composer.json` (`prism:graph-refresh`), `.github/scripts/check-structure.sh` rule 7, `docs/SETUP.md`, `ORCHESTRATOR.md`, `AGENTS.md`, `PRISM.md` line 192.
- `docs/ROADMAP.md` lines 5 and 8 (Session 1.01); Sessions 1.16 and 1.18.
- **codegraph 1.6.2:** repository LICENSE at tag `v1.6.2`, `README.md`, `TELEMETRY.md`, the published bundle's `lib/dist/sync/worktree.d.ts`, and the npm package metadata.
- **GitNexus:** repository `LICENSE` and `README.md`; npm metadata for 1.6.4 and 1.6.12.
- GitHub Actions documentation, "Variables": `GITHUB_WORKSPACE`.
- **Related ADRs:** [ADR-0002](0002-module-conventions.md), [ADR-0003](0003-structure-and-markdown-gates.md), [ADR-0004](0004-ruff-code-style-gate-and-uv-dev-tools.md), [ADR-0010](0010-pip-audit-dependency-audit-gate.md), [ADR-0012](0012-gate-runner-hardening-against-make-environment.md).
- **This change's files:** `tools/prism/graph-query.py`, `tools/prism/graph-gate-test.sh`, `tools/prism/graph-tool/`, `tools/prism/check-structure.sh`, `tools/prism/structure-gate-test.sh`, `tools/prism/.markdownlint-cli2.jsonc`, `tools/prism/readme-sections-check.py`, `Makefile`, `.gitignore`, `ORCHESTRATOR.md`, `AGENTS.md`, `PRISM.md`.
