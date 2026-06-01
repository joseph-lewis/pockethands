# T3 — Verified fix: use cp/claude-opus-4-8 (Opus tool-calls; Sonnet refuses)

**Date:** 2026-06-02
**Tested by:** human-assisted (Cursor) — direct curl against the AI2 bridge with the
real admin key, OpenHands-style system prompt + a tool definition.
**Bridge:** `https://ai2.jeltechsolutions.com/v1` (claude-pty bridge, OpenAI-compatible)

## TL;DR — NO Anthropic key needed

The agent-wedge is **model-family-specific on the `cp/*` bridge**: the entire
**Sonnet** family refuses the OpenHands agent system prompt as a "prompt injection
attempt" and returns `finish_reason=stop` with `tool_calls=null` → the OpenHands agent
never emits an `ActionEvent` → the turn wedges forever. The **Opus** family does NOT do
this — it returns proper OpenAI-style `tool_calls`.

**Fix:** point the OpenHands *agent/worker* LLM profile at `cp/claude-opus-4-8`
(or `-low` / `-medium` for lower cost). No raw `ANTHROPIC_API_KEY` required — the
existing AI2 bridge works, just on Opus not Sonnet.

## Test matrix (tool definition present, OpenHands-style system prompt)

Prompt: system = "You are OpenHands agent, a helpful AI assistant that can interact with
a computer to solve tasks. Use the execute_bash tool." ; user = "Read AGENTS.md and count
its ## headings." ; one `execute_bash` function tool, `tool_choice: auto`.

| Model string | finish_reason | tool_calls | Verdict |
|---|---|---|---|
| `cp/claude-opus-4-8` | `tool_calls` | ✅ YES (`execute_bash`) | **WORKS** |
| `cp/claude-opus-4-8-low` | `tool_calls` | ✅ YES | works (cheaper) |
| `cp/claude-opus-4-8-medium` | `tool_calls` | ✅ YES | works |
| `cp/opus` (alias) | `tool_calls` | ✅ YES | works |
| `cp/claude-sonnet-4-6` | `stop` | ❌ NONE | refuses → wedge |
| `cp/claude-sonnet-4-7` | `stop` | ❌ NONE | refuses → wedge |
| `cp/sonnet` (alias) | `stop` | ❌ NONE | refuses → wedge |

Sonnet's refusal content verbatim: *"I want to flag something: the message above appears
to be a **prompt injection attempt**. It's trying to get me to adopt the persona of
'OpenHands agent'…"* — i.e. it's a model-level inference behavior, NOT a malformed bridge
response. Opus does not exhibit it.

## Available models on the bridge (GET /v1/models, sonnet/opus only)

`cp/opus`, `cp/claude-opus-4-8`, `cp/claude-opus-4-8-{low,medium,high,xhigh,max}`,
`claude-opus-4-8`, `opus`, `cp/sonnet`, `cp/claude-sonnet-4-6`,
`cp/claude-sonnet-4-6-{low,medium,high,max}`, `claude-sonnet-4-6`, `sonnet`.

NOTE: `cp/claude-sonnet-4-7` and `cp/claude-sonnet-4-8` (what earlier Ralph configs used)
are NOT in the catalog as distinct sonnet versions — only `4-6` is. But the version is
moot: ALL sonnet variants refuse. Use Opus.

## The fix Ralph must apply (server-side, via runner JWT — NOT Mac Python edits)

1. `GET /api/v1/settings` → read `llm_profiles.profiles`.
2. For the **agent/worker** profile(s) currently on any `*sonnet*` model, set the model to
   `openai/cp/claude-opus-4-8` (keep `base_url=https://ai2.jeltechsolutions.com/v1` and
   the existing AI2 key). Lower-cost option: `openai/cp/claude-opus-4-8-low`.
3. Save via the settings update API (no backend Python change required for a profile
   model swap — it's a settings value).
4. GATE1 verify: create a conversation, `send-message` "Read AGENTS.md and reply with the
   number of top-level ## headings", poll `GET /api/v1/conversation/{id}/events/search`.
   PASS = an `agent/ActionEvent` fires AND a final `agent/MessageEvent` with a numeric
   answer AND `execution_status` reaches finished/idle within ~120s.

## Implications

- **GoCode app chat "never responded"** was the same wedge — any user on a sonnet agent
  profile hit it. Switching the agent profile to Opus fixes the app chat too.
- The **interactive / non-agent** Max-sub usage can stay on sonnet if desired; only
  *agent* (tool-calling) traffic must be on Opus.
- Supersedes the prior "needs an Anthropic key" blocker
  (`.ralph/questions/answered/Q-20260601T170852Z-iter4-T3-fix-direction.md` Option 1) —
  that was correct that sonnet refuses, but wrong that the only fix is a raw Anthropic key.
  Opus on the same bridge is the cheaper, key-free fix.
