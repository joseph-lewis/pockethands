---
name: mcp-sentinel
type: knowledge
triggers: ["sentinel", "review", "code review", "second opinion"]
agent: CodeActAgent
---

# Sentinel — Second-Opinion Code Review (bundled MCP rule)

This rule ships with the `sentinel` global MCP. It is attached automatically when
you opt into Sentinel and removed when you opt out, so it is only present while
the `sentinel` tools are actually available to you.

Sentinel is an independent code-review engine. It uses a DIFFERENT model from
yours and is designed to catch bugs you missed. Use it on any meaningful change.

## When to call

After any turn in which you produced code changes (modified source, added/removed
files, ran migrations, generated config). Skip ONLY when: the user only asked a
question and no changes were made; the diff is whitespace/comment/rename only; or
`sentinel_decide` returned `{run: false}`.

If the user explicitly asks for a review ("run sentinel on this", "have sentinel
check it", "review this"), skip the `sentinel_decide` gate and call
`sentinel_review` directly with `agentIntent: 'explicit_request'` AND
`forceReview: true`.

## Standard review loop

1. `sentinel_ensure_project` — once per session. Idempotent.
2. `sentinel_decide` — cheap pre-flight. Skip if the user explicitly requested a review.
3. `sentinel_review` — kick off. Pass the FULL `gitDiff` (never abbreviated),
   verbatim `taskPrompt`, every MCP tool you called in `mcpToolSummaries`, the last
   ~200 lines of `buildOutput` / `lintOutput` / `testOutput`, plus an honest
   `agentSummary`.
4. `sentinel_wait_for_run` — long-polls. Loop until terminal. Never busy-poll
   `sentinel_get_run`.
5. Read the report. Triage findings by severity.
6. If you disagree with a finding: dismiss it via `sentinel_record_feedback` with
   `verdict: 'false_positive'` and a specific `reason`. Never silently suppress.

## Findings are advisory

Sentinel is a junior reviewer who's sometimes wrong. When you disagree, say so
specifically, quote the finding, and explain why. The user has final say.
