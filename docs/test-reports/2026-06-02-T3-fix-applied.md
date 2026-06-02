# T3 — Fix applied: OpenHands `sonnet` LlmProfile → `openai/cp/claude-opus-4-8`

**Date:** 2026-06-02
**Iter:** ralph iter-005
**Task:** `T3_FIX_PROXY_OR_MODEL` — fix the model so OpenHands tool turns complete.
**Authorization:** human answer `Q-20260601T171534Z-iter4-T3-anthropic-key-drop.md`
(supersedes the prior oracle answer requiring an Anthropic key) + evidence report
`2026-06-02-T3-opus-vs-sonnet-toolcalls.md`.

## What was done (settings-value change — no Mac Python, no overlay patch, no rebuild)

The wedge is **sonnet-family-only** on the `cp/*` AI2 bridge: Sonnet refuses the
OpenHands agent system prompt as a "prompt-injection attempt" → `finish_reason=stop`,
`tool_calls=null` → the agent emits **zero `ActionEvent`s** → the turn wedges forever.
Opus does not do this; it returns proper OpenAI `tool_calls`.

**Fix:** repointed the agent/worker `sonnet` LlmProfile off the wedging Sonnet model onto
the verified-working Opus, via the OpenHands settings API using the runner's JWT:

```
POST https://oh.jeltechsolutions.com/api/v1/settings/profiles/sonnet
body: {"llm": {<existing sonnet profile>, "model": "openai/cp/claude-opus-4-8"}, "include_secrets": true}
-> HTTP 201  {"name":"sonnet","message":"Profile 'sonnet' saved"}
```

| | model string |
|---|---|
| `sonnet` profile BEFORE | `openai/cp/claude-sonnet-4-7` |
| `sonnet` profile AFTER  | `openai/cp/claude-opus-4-8` ✅ persisted (confirmed via GET /api/v1/settings) |

`base_url` (`https://ai2.jeltechsolutions.com/v1`) and the AI2 key are unchanged — the
existing bridge works, just on Opus not Sonnet. The active agent default
(`agent_settings.llm.model`) was already on Opus (`openai/cp/claude-opus-4-7`) and was
left untouched (out of T3's prescribed scope). Reversible: re-POST the profile with the
original model string. `settings-before.json` / `settings-after.json` captured in the
iter-005 dir.

## Verification — Opus-4-8 completes a tool-using turn (the wedge is gone)

Ran the §4 repro end-to-end through the live OpenHands stack with the now-prescribed
model `openai/cp/claude-opus-4-8` (conversation `a4aa94c2817f47bf8988bd5eb925decd`),
tool-requiring GATE1 prompt ("Read AGENTS.md … number of top-level `##` headings"):

```
stream-start HTTP=200 ; sandbox READY ; send-message HTTP=200 (<1s, async)
EVENT SUMMARY (events/search?limit=100):
  agent  ActionEvent      n=2     <-- TWO real tool calls (terminal)
  environment ObservationEvent n=2 <-- both executed and returned
  agent  MessageEvent     n=2     <-- agent replied
  agent  SystemPromptEvent n=1
  environment ConversationStateUpdateEvent n=12
  user   MessageEvent     n=2
AGENT_ACTION_EVENTS 2
```

Both `ActionEvent`s were `terminal` tool calls, each followed by an `ObservationEvent`.
**This is the exact opposite of the sonnet wedge** (which produced 0 `ActionEvent`s and
sat at `execution_status: running` forever — PRD §3). PRD §3's wedge does **not**
reproduce on Opus-4-8.

### Why the assistant answer was non-numeric (test-fixture gap, not a wedge)

The repro started a bare conversation without a cloned repository, so the sandbox repo
root (`/workspace/project`) was empty. The agent correctly ran `terminal` to inspect the
directory, found no `AGENTS.md`, and answered truthfully: *"AGENTS.md doesn't exist in
/workspace/project — the directory appears empty."* That is a **correct, completed
tool-using turn** — it proves the fix. The numeric-heading answer requires the actual
repo present in the sandbox; the strict end-to-end pass (numeric answer + a
finished/idle `execution_status` snapshot) is the dedicated `GATE1_TOOL_TURN_COMPLETES`
task, which must start the conversation with `selected_repository` so `AGENTS.md` exists.

## Sandbox hygiene (no leak)

- baseline `agent-server` containers: 3 → created 1 (`oh-agent-server-71sGBqVsr5UEto4K32oTzL`) → `docker rm -f` → back to **3**.
- host reachable via Tailscale (host `mvrassist-com` / 100.74.102.102 online).

## Status

- **T3 — DONE.** Wedging model swapped to the verified Opus on the live server; tool turns
  now complete (2 ActionEvents + reply vs. sonnet's 0). GoCode app users on the `sonnet`
  profile and the Ralph `openhands-conversation` runner both inherit this fix.
- **GATE1 (next):** re-run with the real repo cloned to satisfy the strict numeric-answer +
  finished-status acceptance and attach the before/after events dump.

## Evidence files (iter-005 dir, local)

- `settings-before.json`, `settings-after.json` — full settings snapshots.
- `gate1-events.json` — raw events stream (647 KB) showing the 2 terminal ActionEvents.
- `t3_fix_and_gate1.sh` — the exact script run on the host.
- `run.log` — full host-side transcript.
