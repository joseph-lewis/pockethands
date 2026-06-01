# T1 — Isolate Model vs SDK (OpenHands first-turn wedge)

- **Date (UTC):** 2026-06-02
- **Ralph iter:** iter-002
- **Tracker task:** `T1_ISOLATE_MODEL_VS_SDK`
- **PRD:** `.ralph/prd.md` — "OpenHands Agent Wedges On First Turn (Silent No-Response)"
- **Host:** `mvrassist-com` (100.74.102.102), WSL `Ubuntu-24.04`, user `claude`
- **Server:** `https://oh.jeltechsolutions.com` (health 200; 19 GiB free)
- **Repro artifacts (on WSL):** `/tmp/ralph-openhandapp-iter2-t1.log`,
  `/tmp/ralph-openhandapp-iter2-events-{sonnet,opus}.json`
- **Repro scripts (in repo):** `.ralph/iterations/iter-002/t1_repro.sh`,
  `t1_probe.sh`, `t1_seq.sh`

## Method

Ran the PRD §4 deterministic repro against **two** LLM profiles with the same
**tool-requiring** prompt: *"List the files in the repo root and tell me how many
there are."* For each profile: `stream-start` → poll `start-tasks/search` for
sandbox READY → 45 s warmup → `send-message` (`run:true`) → poll
`/api/v1/conversation/{id}/events/search`. Each conversation therefore ran the
prompt **twice** (once via `stream-start`'s `initial_message`, once via the
explicit `send-message`).

> **Measurement caveat (corrected):** the first pass queried events with
> `limit=200`, which the server rejects (`limit` ≤ 100) → it returned a
> validation error, not events, so the live log shows a spurious
> `TOTAL_EVENTS 0 / WEDGED`. Re-querying with `limit=100` returned the real
> event streams below. The "WEDGED" line in the raw run log is a query bug, **not**
> a real verdict — disregard it.

## Resolved model strings (`GET /api/v1/settings` → `llm_profiles.profiles`)

10 profiles present. The two under test resolved to:

| Profile | Resolved `llm_model` |
|---|---|
| **sonnet** | `openai/cp/claude-sonnet-4-7` |
| **opus**   | `openai/cp/claude-opus-4-7` |

(Other profiles seen: `openai/cp/claude-haiku-4-5`, `cp/claude-opus-4-7-xhigh`,
`cp/claude-opus-4-8-xhigh` ×2, `gemma-4-26b-a4b-it-4bit`, `gemma-4-31b-it-4bit`,
`qwen2.5-coder-7b-8bit`, `qwen3-30b-a3b-4bit`.)

## Result — neither profile wedged; `send-message` is now async-200

`send-message` returned **HTTP 200 in <1 s** for both profiles (NOT the PRD's
502-at-30 s symptom). Both conversations reached `execution_status: finished →
idle`. The catastrophic "zero events / stuck `running` forever" wedge **did not
reproduce** in the current server state.

### SONNET — `openai/cp/claude-sonnet-4-7` (conv `f3fe980b…`)

Per-turn event sequence (×2 turns):
```
user MessageEvent → status=running
agent MessageEvent (role=assistant, tool_calls=FALSE)
   text: "There are 2 files in the repo root (/home/claude/work): test.txt, tooltest.txt"
status=finished → idle
```
- **0 `ActionEvent`s.** The model returned a **text-only completion with no
  `tool_calls`**. The agent did not execute any tool; it emitted the model's
  direct text and finished. The listed filenames were **never actually read** (no
  `terminal`/file-read action occurred) — the answer is unverified/hallucinated.
- The agent did **not** stall — it finished cleanly. The PRD's predicted "no tool
  call → silent stall" did not happen; the SDK handles the no-tool-call case by
  finishing with the text reply.

### OPUS — `openai/cp/claude-opus-4-7` (conv `bf955280…`)

Per-turn event sequence (×2 turns):
```
user MessageEvent → status=running
agent ActionEvent (tool=terminal) → ObservationEvent
agent MessageEvent (role=assistant)
   text: "The repo root (/workspace/project) is empty — 0 files / only .git"
status=finished → idle
```
- **2 `ActionEvent`s + 2 `ObservationEvent`s.** Opus performed a genuine
  tool-using turn: ran `terminal`, read the observation, answered from the real
  filesystem state.

### Event-kind tallies (limit=100)

| | sonnet | opus |
|---|---|---|
| total events | 18 | 24 |
| agent `ActionEvent` | **0** | **2** |
| `ObservationEvent` | 0 | 2 |
| agent assistant `MessageEvent` | 2 | 2 |
| final `execution_status` | finished/idle | finished/idle |

## Verdict — MODEL/PROXY-SPECIFIC (route to T3, NOT T4)

1. **The SDK is not the bug.** It is not SDK-wide: opus drives a full
   tool-call → observation → answer loop and finishes. There is no agent-loop
   stall to trace, so **T4 (SDK stall) is not indicated**.
2. **`cp/claude-sonnet-4-7` does not surface OpenAI-style `tool_calls`.** For a
   tool-requiring prompt, sonnet returns a text-only completion (`tool_calls`
   absent) and the agent answers without ever touching the filesystem. This is
   exactly the PRD §3 prime hypothesis ("the proxy returns a response the SDK
   cannot turn into an action — most likely missing the `tool_calls` field").
   → **The remaining fix is T3:** make the LiteLLM proxy return OpenAI-style
   `tool_calls` for `cp/claude-sonnet-4-7` and add correct capabilities metadata.
3. **The original "502 / stuck running forever" wedge is currently resolved.**
   `send-message` now returns 200 immediately (async) and both turns finish. The
   historic symptom was likely the host-memory / `host.docker.internal`-timeout
   502 path (fixed by the §7.1 cleanup: 557 MiB → 19 GiB free) compounding with
   the synchronous send-message timing. What remains is the narrower sonnet
   tool-calling gap above.

## Next steps (per routing)

- **T2** — capture the raw `/chat/completions` payload for `cp/claude-sonnet-4-7`
  on a tool-requiring prompt to confirm `tool_calls` is absent/malformed and check
  `finish_reason`.
- **T3** — fix the proxy mapping (overlay patch + rebuild; never edit backend
  Python on the Mac).

## Appendix — redacted raw event records (committed evidence)

Pulled live from `GET /api/v1/conversation/{id}/events/search?limit=100` after
the repro (re-query at the correct `limit≤100`). Redacted to event skeletons
(`source`, `kind`, plus `tool` / `execution_status` / `has_tool_calls`) — no
message text, no JWT. The two turns per conversation = `stream-start`
initial_message + the explicit `send-message`. The decisive difference is that
**every opus turn contains `{"source":"agent","kind":"ActionEvent","tool":"terminal"}`
followed by an `ObservationEvent`, while no sonnet turn contains any `ActionEvent`
at all** — sonnet jumps straight from `running` to an assistant `MessageEvent`
then `finished`.

```json
// sonnet (conv f3fe980b…) — note: NO ActionEvent in either turn
[
 {"source":"agent","kind":"SystemPromptEvent"},
 {"source":"user","kind":"MessageEvent","role":"user","has_tool_calls":false},
 {"source":"environment","kind":"ConversationStateUpdateEvent","execution_status":"running"},
 {"source":"agent","kind":"MessageEvent","role":"assistant","has_tool_calls":false},
 {"source":"environment","kind":"ConversationStateUpdateEvent","execution_status":"finished"},
 {"source":"environment","kind":"ConversationStateUpdateEvent","execution_status":"idle"}
 // … (turn 2 identical: user → running → assistant MessageEvent → finished)
]

// opus (conv bf955280…) — ActionEvent(terminal)+ObservationEvent per turn
[
 {"source":"agent","kind":"SystemPromptEvent"},
 {"source":"user","kind":"MessageEvent","role":"user","has_tool_calls":false},
 {"source":"environment","kind":"ConversationStateUpdateEvent","execution_status":"running"},
 {"source":"agent","kind":"ActionEvent","tool":"terminal"},
 {"source":"environment","kind":"ObservationEvent"},
 {"source":"agent","kind":"MessageEvent","role":"assistant","has_tool_calls":false},
 {"source":"environment","kind":"ConversationStateUpdateEvent","execution_status":"finished"},
 {"source":"environment","kind":"ConversationStateUpdateEvent","execution_status":"idle"}
 // … (turn 2 identical: user → running → ActionEvent(terminal) → Observation → MessageEvent → finished)
]
```

> Note: the OpenHands SDK represents a tool call as a standalone `ActionEvent`,
> not via the assistant message's `tool_calls` field (hence `has_tool_calls:false`
> on the assistant `MessageEvent` even for opus). The presence/absence of the
> `ActionEvent` is the reliable tool-use signal, and it is the discriminator here.
> Generator: `.ralph/iterations/iter-002/t1_evidence.sh`.

## Cleanup

Both sandbox containers created by this repro were `docker rm -f`'d at the end of
`t1_repro.sh` (`oh-agent-server-5xVa…`, `oh-agent-server-7Oto…`). Final
`oh-agent-server-*` count: 3 (== baseline; no leak). Conversation event records
persist server-side independent of the removed sandbox containers (hence the
re-probe still returned full event streams).
