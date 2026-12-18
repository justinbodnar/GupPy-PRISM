---
id: "0009"
title: "Gitleaks secret-scanning gate"
status: accepted
date: 2026-11-02
deciders: [Justin Bodnar]
governs: [all]
notes: "Partially superseded by ADR-0048: make secrets-history passes gitleaks its default log options plus -m, so a merge is diffed against each parent and the merge blind spot under Consequences is closed. A copy takes the template's updates by merge (ADR-0047), so working linearly on master no longer holds."
---

# ADR-0009: Gitleaks secret-scanning gate

- **Status:** Accepted
- **Date:** 2026-11-02
- **Deciders:** Justin Bodnar

## Context

`docs/ROADMAP.md` Session 1.10 (line 17) wires the `secrets` stage of `make verify` with gitleaks:

- a staged-diff scan in the chain;
- a full-history scan on demand;
- a rule for credentials written into docs, because ForgeKit's gate let a user and password through in its `ORCHESTRATOR.md`.

Line 5 requires a comparison against the ForgeKit counterpart (commit 8ba48d5) so no guardrail is lost, and a CLI self-test proving the gate blocks bad input. `AGENTS.md` rule 6 forbids adding entries to a gitleaks baseline.

ForgeKit's counterpart:

- **`tools/prism/gitleaks-check.php`:**
  - pins gitleaks to 8.30.1;
  - has `--staged` (`protect --staged`) and `--history` (`detect`) modes;
  - always passes `--redact`, and never writes a report;
  - warns and exits 0 when the binary is missing, and fails on any other version;
  - passes the config and the baseline only when they exist.
- **`tools/prism/gitleaks.toml`:** the default ruleset plus two rules:
  - `basic-auth-prose`, a quoted pair after the words "basic auth";
  - `resend-api-key`, dormant in ForgeKit.

  It also allowlists the baseline, the ruleset, two placeholder env files and a regenerated Symfony file.
- **`tools/prism/gitleaks-baseline.json`:** 8 redacted fingerprints, regenerated only on a human-approved pin or ruleset bump, each entry reviewed by the developer.
- **`tools/prism/gitleaks-gate-test.php`:** 6 cases:
  - staged scan blocks, redacted;
  - history scan blocks, redacted;
  - a baseline suppresses the history scan;
  - the real repo is clean and untouched;
  - a missing binary is skipped;
  - a wrong version fails.
- **`.githooks/pre-commit`:** runs the staged scan directly, before Composer, so a missing PHP toolchain cannot skip it.
- **`docs/SETUP.md`:** the pinned, sha256-checked tarball install into `~/.local/bin`.
- **ADR-0053:**
  - secrets run first in the chain;
  - the history scan stays off the commit path;
  - the exact pin;
  - the baseline policy.
- **CI:** ForgeKit's CI never runs gitleaks.

Measured on 2026-11-02 (values never printed; every scan used `--redact`):

- **How ForgeKit missed the credential.**
  - The pair sits at ForgeKit `ORCHESTRATOR.md:72` (step ab), double-quoted after the words "HTTP Basic Auth".
  - It entered history in `6481f7f` (line 60) and `d74679b` (line 62) in May 2026, months before the gate commit `b39e1da` (2026-09-03).
  - gitleaks with ForgeKit's own config finds both commits under `basic-auth-prose`, so the rule worked.
  - ADR-0053 then baselined both fingerprints as an accepted risk. With that baseline the history scan prints `no leaks found` and exits 0.
  - The staged scan never sees an unchanged line.
  - The miss came from three things, not from the regex: a gate that did not exist yet, warn-and-skip, and a baseline that accepted a live credential.
- **The pin.**
  - gitleaks 8.30.1 (2026-03-21, MIT) is the newest release and the newest tag; the repository is not archived.
  - The sha256 of `gitleaks_8.30.1_linux_x64.tar.gz` is `551f6fc83ea457d62a0d98237cbad105af8d557003051f41f3e7ca7b3f2470eb`. It is the same in the release's `gitleaks_8.30.1_checksums.txt`, in GitHub's server-side asset digest, in the bytes actually downloaded, and in ForgeKit's `docs/SETUP.md`.
  - The `gitleaks` binary inside the tarball has sha256 `88f91962aa2f93ac6ab281d553b9e125f5197bbbce38f9f2437f7299c32e5509`.
  - `gitleaks version` prints exactly `8.30.1`.
- **Commands** (README, `cmd/git.go`, `sources/git.go` at the tag):
  - `protect` and `detect` are deprecated, hidden aliases.
  - `gitleaks git --staged` runs `git diff -U0 --no-ext-diff --staged .`, which is added lines only and honors the `GIT_INDEX_FILE` git sets for a hook.
  - `gitleaks git` runs `git log -p -U0 --full-history --all --diff-filter=tuxdb`.
- **Output.**
  - `--redact` replaces the secret with `REDACTED` in the finding's line, match and secret.
  - With `-v`, gitleaks also prints the surrounding line, so an unflagged secret on the same line would show.
  - Without `-v` it prints only `leaks found: N`: ForgeKit's flags give no rule, file or line, so its "see redacted findings above" hint points at nothing.
  - `--report-path -` writes the report to stdout. A Go-template report (`--report-template /dev/stdin`) can print chosen fields only.
- **Inline channels** (`cmd/root.go`, `detect/detect.go`):
  - `gitleaks:allow` comments are honored unless `--ignore-gitleaks-allow` is passed.
  - `<target>/.gitleaksignore` is loaded on every run, whatever `--gitleaks-ignore-path` says; no flag disables it.
  - A baseline applies only through `--baseline-path`.
  - `--config` beats `GITLEAKS_CONFIG`, `GITLEAKS_CONFIG_TOML` and `<target>/.gitleaks.toml`, which are the only environment and file inputs gitleaks reads.
  - The code's `--max-decode-depth` default is 5, while the README says 0.
- **Silent passes.**
  - Outside a git work tree, gitleaks logs the git error and still exits 0, in both modes.
  - With a corrupt index it also logs `ERR` and exits 0.
  - Findings exit with `--exit-code`, and only a config or report error exits 1.
- **Decoys** (findings that bare gitleaks reports, against a planted fake or ForgeKit's two known commits):
  - `color.ui=always` or `color.diff=always`, in any git config or through `git -c`, hides every finding (2 → 0). A `git -c` value (`GIT_CONFIG_PARAMETERS`) beats a `GIT_CONFIG_COUNT` override.
  - A `.gitattributes` with `-diff` or `binary`, a `core.attributesFile`, or `.git/info/attributes` hides the file's content in both modes.
  - Reading attributes from the empty tree (`GIT_ATTR_SOURCE`, git 2.42 and later; the host has 2.53.0 and CI 2.56.0) together with `core.attributesFile=/dev/null` restores every finding except the one hidden by `.git/info/attributes`, which nothing overrides.
  - Nine other diff and log settings (`diff.noprefix`, `diff.mnemonicPrefix`, `diff.srcPrefix`, `format.pretty`, `log.showSignature`, `diff.relative`, `core.quotePath`, `log.abbrevCommit`, `diff.renames`), `GIT_EXTERNAL_DIFF` and `GIT_DIFF_OPTS` change nothing.
- **The default ruleset** has 222 rules, and none of them is a basic-auth, URL-userinfo, DSN or Resend rule. Its global allowlist skips any path matching `gitleaks\.toml`, images including `*.svg`, some lock files (not `uv.lock`), `node_modules` and Python `site-packages`.
- **GupPy's tree and history** (48 tracked files, 38 commits on all refs) have zero findings under the default ruleset and under the configuration below, at decode depth 5, `uv.lock` included. A staged scan takes about 0.5 s, and the full history about 0.5 s.
- **The new rules on ForgeKit:**
  - `credential-pair-in-prose` finds exactly step ab: `ORCHESTRATOR.md:60` at `6481f7f`, `:62` at `d74679b`, and line 72 in the tree.
  - Without the placeholder allowlist, five more hits appear, all placeholders: ForgeKit ADR-0053 line 42, `config/reference.php` and three `.env.example` lines.
  - `url-credential-pair` has no hit there.
- **CI.**
  - Nothing is staged in CI.
  - The pinned `actions/checkout` (v7.0.1) fetches one commit by default, and `fetch-depth: 0` fetches all history for all branches and tags.
  - ADR-0008's coverage-floor ratchet "compares the tree with itself" at depth 1.

## Decision

### 1. Tool, pin and install

- gitleaks **8.30.1**, an exact pin: `GITLEAKS_VERSION` in the `Makefile`.
- Every host installs it once, without sudo, into `~/.local/bin`. The block stops on any checksum mismatch and removes its temp dir. `docs/SETUP.md` (Session 1.18) copies it.

  ```sh
  ( set -eu; d="$(mktemp -d)"; trap 'rm -rf -- "$d"' EXIT; cd "$d"
    curl -sSfLO https://github.com/gitleaks/gitleaks/releases/download/v8.30.1/gitleaks_8.30.1_linux_x64.tar.gz
    echo "551f6fc83ea457d62a0d98237cbad105af8d557003051f41f3e7ca7b3f2470eb  gitleaks_8.30.1_linux_x64.tar.gz" | sha256sum -c -
    tar -xzf gitleaks_8.30.1_linux_x64.tar.gz gitleaks
    echo "88f91962aa2f93ac6ab281d553b9e125f5197bbbce38f9f2437f7299c32e5509  gitleaks" | sha256sum -c -
    mkdir -p "$HOME/.local/bin"; install -m 0755 gitleaks "$HOME/.local/bin/gitleaks"
    "$HOME/.local/bin/gitleaks" version )
  ```

- CI installs the same tarball with the same tarball check (§7).
- gitleaks is not a Python package, so `pyproject.toml`, `uv.lock` and `make dev` are unchanged.

### 2. The stage and the history target

- **`make secrets`** (chain position 1 of 11, unchanged) scans the staged diff with `gitleaks git --staged`. **`make secrets-history`** (on demand, not in the chain) runs the same recipe over every commit on every ref with `gitleaks git`. Both need only gitleaks, git and `sh`, not `.venv`.
- **Lookup:** `$(HOME)/.local/bin/gitleaks` first, then `PATH`, as in ForgeKit.
- **Fail-closed.** The scan fails in any of these cases:
  - no binary (the message names this ADR's install commands);
  - any version but the pin;
  - a missing config;
  - a directory outside a git work tree;
  - a `.gitleaksignore` file;
  - a non-empty `.git/info/attributes`;
  - any non-zero gitleaks exit (findings exit 3, so they are told apart from a run that did not finish);
  - any `ERR` or `FTL` line that gitleaks logs while exiting 0.
- **The flags:** `--config tools/prism/gitleaks.toml --no-banner --no-color --redact --ignore-gitleaks-allow --max-decode-depth 5 --log-level warn --exit-code 3 --report-format template --report-template /dev/stdin --report-path - .`, with the template on stdin.
- **`secrets-history`** also fails on a shallow clone (`git rev-parse --is-shallow-repository`), which would silently scan only part of the history.
- **The hook:** `.githooks/pre-commit` already runs `make verify`, whose first stage is `secrets`, and nothing skips it. ForgeKit's separate direct scan has no job left, so the hook is unchanged.

### 3. Ruleset (`tools/prism/gitleaks.toml`)

- **`[extend] useDefault = true`:** the 8.30.1 default ruleset, with no `disabledRules` and no global allowlist.
- **`credential-pair-in-prose`.** The secret is the whole pair, so both halves are redacted. It matches:
  - a credential word: `basic auth`, `auth`, `authentication`, `authorization`, `credential(s)`, `creds`, login or log in, sign in, `password`/`passwd`, `passphrase`, `pwd`, `user`/`username` or `account`;
  - then, on the same line within 60 characters, a user and password joined by a colon, double-quoted, single-quoted, backticked or bare;
  - with a password of 6 to 128 characters that does not start with a colon, `<` or `/`. That excludes `Class::method` references, angle-bracket placeholders and URLs.
  - In the bare form, sentence punctuation right after the pair (`.`, `,`, `;`, `:`, `)`) is not part of it. Otherwise a placeholder ending a clause would carry the comma and escape the placeholder allowlist; the self-test's own-files case found exactly that.
- **`url-credential-pair`:** a password in URL userinfo (`scheme://user:password@host`), 3 to 128 characters, not starting with `<`.
- **One rule-scoped allowlist each:** a password part made only of letters, hyphens and underscores is a placeholder (`user:password`, `CHANGE_ME:CHANGE_ME`), not a credential.
- **Dropped from ForgeKit:**
  - `resend-api-key`: GupPy sends no mail, and the default set has no Resend rule. A downstream that adopts a provider whose key shape the default set misses adds its rule in the same change (ADR-0053's own trigger d).
  - ForgeKit's path allowlist: GupPy has no baseline, no env files and no Symfony files. The config trips no rule even when scanned under another name.

### 4. No baseline, and no inline exemptions

- **No baseline.** The tree and history have zero findings, and the stage never passes `--baseline-path`. A finding is removed, and rotated if real. One already in history goes to the human (a history rewrite, or a superseding ADR); it is never baselined. A downstream with pre-existing findings adopts a baseline only through an ADR that supersedes this section.
- **Inline channels are inert:**
  - `gitleaks:allow` comments are ignored;
  - a `.gitleaksignore` fails the scan;
  - `GITLEAKS_CONFIG` and `GITLEAKS_CONFIG_TOML` are unset (`--config` wins anyway).
- **The only exemption channel** is `tools/prism/gitleaks.toml`, an approval-gated file (`AGENTS.md` "When to stop and ask the developer" #4). This matches the inert `# noqa` (ADR-0004), the blocked `# type: ignore` (ADR-0007) and the inert `# pragma: no cover` (ADR-0008).

### 5. Redacted output

- The only per-finding output is the report template, one line per finding: rule, `file:line`, the commit for a history finding, and `secret redacted`.
- If `--redact` were ever dropped, the line would say `secret NOT REDACTED`, and the value would still not be printed.
- No matched line and no commit message, author or email reaches a terminal or an agent's context. No report is written to disk.

### 6. Decoys

Before each scan the recipe neutralizes what the measurements showed:

- it unsets `GIT_CONFIG_PARAMETERS`;
- it sets `GIT_CONFIG_COUNT` overrides `color.ui=never`, `color.diff=never` and `core.attributesFile=/dev/null`;
- it exports `GIT_ATTR_SOURCE` as the empty tree (`git hash-object -t tree /dev/null`), so in-tree `.gitattributes` files cannot hide content.

`.git/info/attributes` must be empty, because nothing overrides it.

### 7. CI

`.github/workflows/verify.yml`:

- checks out with `fetch-depth: 0`;
- installs gitleaks 8.30.1 from the official tarball, checked against its sha256 (a mismatch fails the step), into `$HOME/.local/bin`;
- runs `make secrets-history` before `make verify`.

In CI the chain's staged scan is vacuous, though it still proves the pin and the config. The history step is CI's real scan: every commit on every ref, on every push and pull request. The full history also gives ADR-0008's floor ratchet the whole of HEAD's history in CI. No GitHub Action is added.

### 8. Self-test

`tools/prism/secrets-gate-test.sh` (mode 100755) runs on demand and is not chained into `make verify`. It runs the real recipe against throwaway fixture repos holding a copy of the real config.

- **Fakes.** Every fake is built at run time: a Stripe test-mode-shaped key, and credential pairs with random parts. No secret-shaped literal exists in the repository.
- **Companions.** Each trick it blocks is first shown to hide a finding from bare gitleaks.

Its cases:

- **Config and pins:**
  - the config's exact shape;
  - CI's pin, `fetch-depth: 0` and history step.
- **Blocking:**
  - a staged fake key blocks with its rule and `file:line`;
  - the value and a same-line marker never appear, and every finding says `secret redacted`;
  - each docs form blocks: quoted, backticked, bare, URL userinfo and ForgeKit's step-ab shape;
  - placeholders pass, with a companion showing the allowlist is load-bearing;
  - a clean change passes;
  - the staged scan ignores an old committed secret, while the history scan finds it with its commit, redacted;
  - a clean history passes;
  - a shallow clone fails, with a companion.
- **Inert channels:**
  - `gitleaks:allow` is inert;
  - `.gitleaksignore` fails;
  - a planted baseline is inert;
  - the three config decoys.
- **Git-output decoys:** local color, `git -c` color, `.gitattributes` `-diff`, a nested `binary`, `core.attributesFile`, `.git/info/attributes`, and color and attributes in history mode.
- **Fail-closed:**
  - no binary;
  - a wrong version, and an empty version;
  - the `PATH` lookup;
  - a missing config;
  - a malformed config;
  - outside a git work tree;
  - a git failure that gitleaks only logs.
- **Own files:** this session's files, and the config under another name, scan clean.
- **No writes:** the stage never writes.
- **Real tree:** the real-tree pass, the real worktree unchanged, and cleanup.

### 9. Mapping against ForgeKit

| ForgeKit (8ba48d5) | GupPy |
|---|---|
| Exact pin 8.30.1 | Kept |
| `--staged` / `--history` modes; `protect --staged` / `detect` | `make secrets` / `make secrets-history`; `gitleaks git --staged` / `gitleaks git` (the 8.19+ forms) |
| Lookup `~/.local/bin`, then `PATH` | Kept |
| Missing binary: warn, exit 0 | Stricter: fails |
| Wrong version fails | Kept |
| `--redact`, no report file | Kept; stricter: a template that never prints the matched line |
| Findings and errors both exit 1 | Findings exit 3; errors, and errors logged at exit 0, fail with their own message |
| Config and baseline passed only if present | Stricter: the config is required; a baseline is never passed |
| `basic-auth-prose` | Broader: `credential-pair-in-prose` and `url-credential-pair` |
| `resend-api-key` | Dropped (no Resend in GupPy) |
| Path allowlist (baseline, ruleset, env files, Symfony file) | Dropped; placeholders handled by the rules' own allowlist |
| 8-entry baseline, human-reviewed | Stricter: no baseline |
| Self-test cases 1, 2, 4 and 6 | Kept |
| Self-test case 3 (a baseline suppresses) | Inverted: a baseline is inert |
| Self-test case 5 (a missing binary is skipped) | Inverted: it fails |
| Runtime-built fakes, shutdown cleanup | Kept |
| The hook's direct staged scan | Dropped: `make verify` runs `secrets` first and nothing skips it |
| `docs/SETUP.md` pinned, checksum-checked install | Kept (§1); stricter: the binary's hash too, and CI installs the same way |
| Secrets first in the chain; history off the commit path | Kept; stricter: CI scans the full history on every run |
| CI does not run gitleaks | Stricter: CI runs both scans |
| `gitleaks:allow` and `.gitleaksignore` honored | Stricter: inert, or fail |
| Git color and attribute decoys unhandled | Stricter: neutralized, or fail |
| Outside a repo or on a git error, exit 0 | Stricter: fails |

GupPy is deliberately stricter than ForgeKit:

- it fails closed;
- it has no baseline;
- inline exemptions are inert;
- it is blind to neither git color nor attributes;
- a git error fails the scan;
- its output never shows a matched line;
- the docs rule is broader;
- CI installs the same verified binary and scans the full history;
- it has a wider self-test.

## Consequences

- **Every commit scans what it adds**, redacted, in about half a second. A potential secret blocks it, even inside a comment that says `gitleaks:allow`.
- **Every host and CI run needs gitleaks 8.30.1** in `~/.local/bin` or on `PATH`. A clone without it cannot commit, deliberately. `docs/SETUP.md` (Session 1.18) must document the install block in §1.
- **Changing the pin** means editing `GITLEAKS_VERSION` in the `Makefile` and the version and sha256 in `verify.yml`, both approval-gated; a mismatch fails CI. Re-run the self-test after a bump: its expected rule IDs and messages are 8.30.1's.
- **Run `make secrets-history`** before handing work to the human for a push and after any commit that skipped the hook. CI runs it on every push and pull request. A secret already in history needs a human decision.
- **The exemption channel is `gitleaks.toml`.**
  - A false positive is fixed by rewording, or by an approved rule-scoped allowlist.
  - Its own words are a known false negative: a password made only of letters, hyphens and underscores is treated as a placeholder.
  - The rule is a heuristic: a pair written without a credential word on the line is not caught.
- **Inherited from the default config:** its global allowlist skips any path matching `gitleaks\.toml`, `*.svg` and the other listed paths. Tightening it needs a superseding ADR.
- **`git log -p` shows no diff for merge commits**, so a secret introduced only in a conflict resolution is not seen by the history scan. GupPy works linearly on master.
- **A non-empty `.git/info/attributes` blocks commits** until it is emptied. A downstream that needs `.gitattributes` keeps them: they no longer affect the scan.
- **The stage changes the scan's git environment only:** a caller's `GIT_CONFIG_COUNT` settings and `git -c` options do not reach gitleaks' git.
- **CI fetches the full history**, so ADR-0008's floor ratchet now also bites in CI.
- **Measured cost on the dev host:** `make secrets` and `make secrets-history` take about 0.5 s each over the current tree; the self-test takes about 32 s.
- **Reconsider if:**
  - gitleaks gains flags that disable `.gitleaksignore` and fail on git errors (the recipe could shrink);
  - the exact pin becomes a burden;
  - the history grows enough that a CI range scan pays off;
  - a downstream adopts a key provider that the default set misses.

## Alternatives considered

- **Warn and skip when gitleaks is missing (ForgeKit):** it let the step-ab credential in, unscanned, for months.
- **A baseline:** there is nothing to record, and ForgeKit's baseline accepted a live credential.
- **`-v` output:** it prints the matched line's surroundings; with no `-v` gitleaks prints only a count.
- **A JSON report filtered by `jq`:** another tool on the commit path, where the built-in template does the job.
- **The deprecated `protect` and `detect` commands:** hidden since 8.19.0.
- **Keeping `basic-auth-prose` as is:** it needs the words "basic auth" and a quoted pair.
- **Scanning only the pushed range in CI:** it needs the event's `before` SHA and breaks on new branches and force pushes. The full history costs half a second.
- **Detecting CI inside `make secrets`:** the chain would behave differently in CI than in the hook.
- **A run-time sha256 check of the binary:** the other stages trust installed tools by version; the install itself is hash-checked.
- **A Python checker for attributes and git config:** the measured decoys are handled by git's own environment variables and two shell tests.
- **Keeping the hook's direct scan (ForgeKit):** `make verify` already runs `secrets` first and nothing skips it.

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

- ForgeKit-PRISM commit 8ba48d5: `tools/prism/gitleaks-check.php`, `tools/prism/gitleaks.toml`, `tools/prism/gitleaks-baseline.json`, `tools/prism/gitleaks-gate-test.php`, `.githooks/pre-commit`, `docs/SETUP.md` (gitleaks install, "Secrets gate"), `docs/adr/0053-secret-scanning-and-code-style-gates.md`, `composer.json` (`prism:secrets`, `prism:secrets:history`), `.github/workflows/`; commits `6481f7f`, `d74679b` and `b39e1da`.
- `docs/ROADMAP.md` lines 5 and 17 (Session 1.10); Sessions 1.18 and 1.24.
- gitleaks 8.30.1: the release page and `gitleaks_8.30.1_checksums.txt` (<https://github.com/gitleaks/gitleaks/releases/tag/v8.30.1>), the README in the release tarball, `cmd/root.go`, `cmd/git.go`, `sources/git.go`, `detect/detect.go`, `detect/utils.go`, `report/finding.go`, `report/report.go`, `report/template.go` and `config/gitleaks.toml` at the tag.
- `actions/checkout` v7.0.1 (`3d3c42e5aac5ba805825da76410c181273ba90b1`): `action.yml` (`fetch-depth`).
- git 2.53.0: `GIT_ATTR_SOURCE`, `GIT_CONFIG_COUNT`, `GIT_CONFIG_PARAMETERS`; actions/runner-images Ubuntu 26.04 readme (git 2.56.0).
- [ADR-0003](0003-structure-and-markdown-gates.md): Structure and Markdown gates.
- [ADR-0004](0004-ruff-code-style-gate-and-uv-dev-tools.md): Ruff code-style gate and uv dev-tool install model.
- [ADR-0006](0006-readme-sections-doc-structure-gate.md): Readme-sections doc-structure gate.
- [ADR-0007](0007-mypy-type-check-gate.md): Mypy type-check gate.
- [ADR-0008](0008-pytest-test-gate-and-coverage-floor-ratchet.md): Pytest test gate and coverage-floor ratchet.
- `tools/prism/gitleaks.toml`, `tools/prism/secrets-gate-test.sh`, `Makefile` (`secrets`, `secrets-history`), `.github/workflows/verify.yml`, [`src/MODULES-README.md`](../../src/MODULES-README.md), `AGENTS.md`.
