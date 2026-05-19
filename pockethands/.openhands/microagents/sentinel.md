---
name: sentinel
type: knowledge
triggers: []
agent: CodeActAgent
---

# Sentinel — Second-Opinion Code Review

Sentinel is an independent code-review engine running on the WSL host. It uses a DIFFERENT model from yours and is designed to catch bugs you missed. Use it on any meaningful change.

## When to call

After any turn in which you produced code changes (modified source, added/removed files, ran migrations, generated config). Skip ONLY when: user only asked a question and no changes were made; diff is whitespace/comment/rename only; `sentinel_decide` returned `{run: false}`.

If the user explicitly asks for a review ("run sentinel on this", "have sentinel check it", "review this"), skip the `sentinel_decide` gate and call `sentinel_review` directly with `agentIntent: 'explicit_request'` AND `forceReview: true`.

## Standard review loop

1. `sentinel_ensure_project` — once per session. Idempotent. Pass `name=pockethands`, `repoPath=/Users/bigsms/src/Projects/OpenHandApp` (Mac path; if running inside the sandbox on WSL, use the cloned-repo path the agent is working in).
2. `sentinel_decide` — cheap pre-flight. Skip if user explicitly requested review.
3. `sentinel_review` — kick off. Pass FULL `gitDiff` (never abbreviated, never `// rest omitted`), verbatim `taskPrompt`, every MCP tool you called in `mcpToolSummaries`, last ~200 lines of `buildOutput` / `lintOutput` / `testOutput`, plus `agentSummary` and `agentReasoningSummary`.
4. `sentinel_wait_for_run` — long-polls. Loop until terminal. Never busy-poll `sentinel_get_run`.
5. Read the report. Triage findings by severity.
6. If you disagree with a finding: dismiss it programmatically via `sentinel_record_feedback` with `verdict: 'false_positive'` and a specific `reason`. Never silently suppress. Cap at ~5 dismissals per turn unprompted — if you want to dismiss most of a report, ask the user instead.

## Auto-mode is the default

Sentinel owns mode selection. Don't pin a mode unless the user explicitly asks. The run service picks the right strictness from diff size, file types, and trigger source.

## Findings are advisory

Sentinel is a junior reviewer who's sometimes wrong. When you disagree, say so specifically, quote the finding, and explain why. The user has final say.
