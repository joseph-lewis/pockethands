# GATE1 — Tool-using turn completes end-to-end (strict pass)

**Date:** 2026-06-02
**Iter:** ralph iter-003 (this run)
**Task:** `GATE1_TOOL_TURN_COMPLETES` — via `send-message`, prompt *"Read the file
AGENTS.md in the repo root and reply with the number of top-level `##` headings in
it."* Within 120s the events stream MUST show an agent `ActionEvent` (file read) AND a
final agent `MessageEvent` with a numeric answer AND `execution_status` transitions to
finished/idle (NOT stuck `running`).
**Depends on:** T3 fix (the wedging `sonnet` LlmProfile → `openai/cp/claude-opus-4-8`,
applied + verified iter-005, checked iter-006).

## Result: ✅ PASS — `GATE1_RESULT=COMPLETED`

| Acceptance criterion | Required | Observed | Verdict |
|---|---|---|---|
| Agent `ActionEvent` that reads AGENTS.md | ≥1 | **2** `terminal` ActionEvents, each `grep -c '^## ' /workspace/project/pockethands/AGENTS.md` | ✅ |
| Final agent `MessageEvent` with a numeric answer | yes | *"AGENTS.md has **9** top-level `##` headings."* (numeric `9`) | ✅ |
| Numeric answer is plausible/correct | plausible | **9** == actual `grep -c '^## ' AGENTS.md` in the repo | ✅ |
| `execution_status` finished/idle (not stuck `running`) | finished | `LAST_EXECUTION_STATUS = finished` | ✅ |
| Completes within 120s | ≤120s | ActionEvent appeared on the first 8s poll after send; full turn well under window | ✅ |
| `send-message` HTTP | 2xx | **200** in ~1s (async) | ✅ |

## What was different from iter-005's GATE1 attempt (why it now strictly passes)

iter-005 ran the same tool prompt but started a **bare** conversation (no repo) — the
sandbox repo root was empty, so the agent correctly read the empty dir and truthfully
said "AGENTS.md doesn't exist." That proved the wedge was gone but could not satisfy the
*numeric-answer* clause. This run starts the conversation **with the repository cloned**
(`selected_repository: "joseph-lewis/pockethands"`), so `AGENTS.md` is present at
`/workspace/project/pockethands/AGENTS.md` and the agent returns the real count.

## Exact reproduction (run on the WSL host as the `claude` user)

- `stream-start` payload (model = the T3-fixed `openai/cp/claude-opus-4-8`):
  ```json
  {
    "selected_repository": "joseph-lewis/pockethands",
    "git_provider": "github",
    "llm_model": "openai/cp/claude-opus-4-8",
    "title": "GATE1 opus-4-8 tool turn (repo cloned)",
    "initial_message": {"role":"user","content":[{"type":"text","text":"Read the file AGENTS.md in the repo root and reply with the number of top-level ## headings in it."}]},
    "trigger": "openhands_api"
  }
  ```
- `stream-start` → HTTP 200, `task_id=09cf1e934eb94f1886eb97baab73ece3`.
- Poll `start-tasks/search` → READY, `conv_id=def1da22711044249065ce0f14f2c2ae`.
- 45s warmup (sandbox events handler + repo clone), then `send-message` (`run:true`,
  same prompt) → **HTTP 200 in ~1s**.
- Poll `events/search?sort_order=TIMESTAMP&limit=100` (limit capped at 100 per the
  iter-002 guardrail) until an agent `ActionEvent` appears, settle 10s, final dump.

Full script: `.ralph/iterations/iter-003/gate1_tool_turn.sh` (iter dir is gitignored —
artifacts stay local). Host transcript: `gate1-run.log`. Raw event dumps:
`gate1-events-before.json` (pre-turn baseline, 13 events) and `gate1-events-after.json`
(post-turn, 23 events).

## Events dump — before vs after (the turn happened)

**Before** the tool turn (post-clone baseline, 13 events): only init/setup events
(SystemPromptEvent, ConversationStateUpdateEvent ×N, the initial user MessageEvent) — no
agent ActionEvent yet.

**After** the tool turn (23 events):
```
TOTAL_EVENTS 23
  EVT source=agent       kind=ActionEvent                n=2   <-- real tool calls (terminal)
  EVT source=agent       kind=MessageEvent               n=2   <-- agent replied
  EVT source=agent       kind=SystemPromptEvent          n=1
  EVT source=environment kind=ConversationStateUpdateEvent n=14
  EVT source=environment kind=ObservationEvent           n=2   <-- both tool calls executed + returned
  EVT source=user        kind=MessageEvent               n=2
AGENT_ACTION_EVENTS 2
AGENT_ASSISTANT_MESSAGES 2
LAST_EXECUTION_STATUS finished
ASSISTANT_TEXT_SNIPPET  AGENTS.md has **9** top-level `##` headings.
NUMERIC_TOKENS_IN_ANSWER ['9', '9']
GATE1_RESULT=COMPLETED
```

Key event excerpts (from `gate1-events-after.json`):
```
ACTION  (agent, terminal):  grep -c '^## ' /workspace/project/pockethands/AGENTS.md
OBS     (environment):      {"content":[{"type":"text","text":"9"}], "is_error": false, ...}
AGENT_MSG (assistant):      "AGENTS.md has **9** top-level `##` headings."
```

The `ActionEvent` is the file read (a `terminal` `grep` over the cloned `AGENTS.md` — the
standard OpenHands file-read path on this stack), the `ObservationEvent` is the executed
result (`9`), and the final `MessageEvent` reports the numeric answer. This is the exact
opposite of the PRD §3 wedge (0 ActionEvents, stuck `running` forever).

## Sandbox hygiene (no leak — GATE5 precondition)

- Baseline `agent-server` containers: **3**.
- Created **1** this run (`oh-agent-server-44uaDCl80y4zcs7FBPU3ik`) → `docker rm -f` →
  back to **3**. Net zero.
- Host `mvrassist-com` (100.74.102.102) reachable via Tailscale (restored `Tailscale up`
  on this Mac first); public health 200; 19 GiB free.

## Status

- **GATE1 — DONE.** A tool-requiring turn completes end-to-end on the live OpenHands
  server with the T3-fixed model: real file-read ActionEvent, correct numeric answer (9),
  `execution_status: finished`, `send-message` 200. The first-turn wedge does not
  reproduce.
- **Next:** `GATE2_SEND_MESSAGE_200` — already corroborated here (`send-message` returned
  HTTP 200 in ~1s, async fire-and-forget; agent ran and finished), to be formally checked
  in its own iter.
