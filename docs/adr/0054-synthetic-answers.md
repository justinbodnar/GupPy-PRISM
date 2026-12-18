---
id: "0054"
title: "Synthetic answers"
status: accepted
notes: "Amends ADR-0036's built-in review and its fallback, and the claude-stream-json parser of ADR-0023: a claude call whose final top-level answer is a <synthetic> message that reads as a client error fails, so the built-in review falls back to the plain prompt and the review fails closed. Those ADRs are not edited."
date: 2026-11-30
deciders: [Justin Bodnar]
governs: [all]
---

# ADR-0054: Synthetic answers

- **Status:** Accepted
- **Date:** 2026-11-30
- **Deciders:** Justin Bodnar

## Context

Claude Code writes some assistant messages itself rather than from the model. Their `message.model` is `"<synthetic>"`. Two kinds are on record in this checkout's own sessions, measured with a read of `.prism/sessions/*/**/stdout.jsonl`:

- **A `/code-review` answer.** Every built-in review's final top-level answer is synthetic. That holds in all 24 claude-code review runs on record, from 2026-11-20 to 2026-11-27, such as session 20261126-220118-4bd170's `review/1-1/a-stdout.jsonl`. Its text is the real review, and its result row is `success` with `is_error: false`.
- **A client error.** One developer attempt, session 20261119-215127-481d78's `implementation/2/stdout.jsonl`, ended on a synthetic `Failed to authenticate. API Error: 401 OAuth access token has expired. Re-authenticate to continue.`. Its row carried `error: authentication_failed` and `api_error_status: 401`, and its result `is_error: true`.

The runner's `parse_claude` never looked at the model or the text. It counts a call as successful when its result row says `success` and `is_error: false`. A client error whose result row says that too would be read as an answer. In a review, a long enough error text is then a built-in review with no findings, which call B turns into an empty list and a green review. That is fail-open.

The human's brief, from ForgeKit-PRISM's port of this design, says a `/code-review` answer is synthetic too, so the model field alone must not fail a call, and the 24 runs above confirm it. This ADR keys on the text.

## Decision

**D1. When a synthetic answer fails a call.** `parse_claude` reads the last top-level assistant message, one with no `parent_tool_use_id`. Two things must hold for it to fail the call:

- its `message.model` is `<synthetic>`;
- its text reads as a client error: its first line starts with `API Error`, `Failed to authenticate`, `OAuth token`, `Invalid API key`, `Not logged in`, `Please run /login`, `Credit balance`, `Claude AI usage limit`, `Request timed out` or `Prompt is too long`, or names a rate limit within its first 40 characters. These are ForgeKit-PRISM's `SYNTHETIC_ERROR_RE` phrases, plus `Not logged in`.

The call then fails, whatever the result row says. Authentication words (`authenticate`, `OAuth`, `API key`, `logged in`, `/login`, `401`, `403`) make it `auth`, which keeps ADR-0038's login wait for the developer; anything else makes it `error`. A synthetic answer with any other text, such as a `/code-review` review, is no failure: the model field alone never fails a call. `Parsed.synthetic_error` keeps the first line, at most 200 characters, for the record. Every claude call reads its stream through this parser: planners, the developer, the reviewer's two calls and the judge.

**D2. The built-in review falls back, then fails closed.** In a review run, a built-in call that ended this way is `builtin_failed`, whatever the failure's kind, with the detail `the built-in review's final answer is a client error: <first line>`. So the next run takes the runner's plain prompt, as `fallback = "prompt"` says (ADR-0036). A prompt-mode or findings call that ends this way fails the run: `auth_failed` for authentication, else `failed`. When every run of the round fails, the review is `failed` and the cycle stops `review_failed`. It never reads as passed.

**D3. Cases.** Group 75 of `agent-run-gate-test.sh`:

- 75a: the parser, on the measured shapes, each client-error text, `Please run /login` as auth, a rate limit named past the first 40 characters, a model's own answer and a subagent's synthetic error;
- 75b: a `/code-review` answer that is synthetic is still the review;
- 75c and 75d: a built-in run whose final answer is a synthetic `API Error`, with a result row that says success, is `builtin_failed`, names the error, and falls back to the prompt;
- 75e: the review fails closed when the prompt run ends the same way;
- 75f: a synthetic usage-limit error in the findings call fails each run;
- 75g: a planner's synthetic `Failed to authenticate` is `auth_failed`;
- 75h to 75k: controls, a sabotage that reads a synthetic error as an answer, and one that fails a call on the model alone.

All 24 recorded review runs still parse as answers, and the recorded auth failure as `auth`, after this change.

## Consequences

- A lapsed login, a rate limit or an API error can no longer pass a review as a clean one.
- A model answer that happens to start with one of those words would fail its call. A model's own answer is never synthetic, and a `/code-review` answer starts with its findings, so only a review whose first line is such a phrase would be hit. That review falls back to the plain prompt and is not lost.
- Reconsider the phrase list when Claude Code changes its error texts; `classify` and the session logs show what a stream held.

## Alternatives considered

- **Fail every synthetic answer:** it breaks `/code-review`, whose real answer is synthetic in every recorded run.
- **Trust the result row's `is_error`:** the measured auth error set it, but a row that says success with an error text is the case this ADR closes.
- **Match the phrases anywhere in the text:** a review of rate-limit code would fail its call; the first line is where Claude Code puts its own error.
