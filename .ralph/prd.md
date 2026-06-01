---
tags: [project-doc, pockethands, openhands, bug, agent, llm, sandbox]
date: 2026-06-01
status: planned
priority: P0-blocker
---

# PRD — OpenHands Agent Wedges On First Turn (Silent No-Response)

> **P0 BLOCKER.** This is the bug behind BOTH (a) the Flutter app symptom where a
> chat loads, you send a message with a known-working model, and **nothing ever
> comes back**, and (b) the Ralph `openhands-conversation` runner getting
> `HTTP 502 Failed to reach agent server` on every iteration.
>
> They are the **same underlying defect**: the sandbox agent receives the user
> message, fully initializes, calls the LLM, gets a response — and then **emits
> zero action/message events**. The conversation sits at
> `execution_status: running` indefinitely. The 502 is only a *symptom*
> (synchronous `send-message` blocks until the agent's first turn completes; it
> never completes → app-server's 30s httpx timeout fires → 502).

## 1. Symptom (what the human sees)

- **In the Flutter app:** open a chat, pick a working model, send "hello" → the
  message appears as sent, the agent never replies. No error shown. Spinner /
  silence forever.
- **In Ralph (`openhands-conversation` runner):** every iter logs
  `send-message -> 502` repeatedly, then `RALPH_API_OFFLINE`, and the loop
  makes no progress.

## 2. What is NOT the cause (already ruled out / fixed)

These were investigated and eliminated during a ~3-hour diagnosis session on
2026-06-01. Do NOT re-chase them:

1. **Host memory exhaustion — FIXED, but was a real secondary issue.**
   The WSL host had **40 orphaned `oh-agent-server-*` containers** (one per
   conversation; OpenHands has NO idle-sandbox reaper — idle sandboxes get
   Docker-`pause`d but never `rm`d, so they accumulate for days). Memory was at
   **557 MiB free of 30 GiB**. Cleaning all 40 recovered **19 GiB free**. Under
   that memory pressure the `host.docker.internal` routing was ALSO timing out,
   which is a separate 502 path — but even with 19 GiB free the agent-wedge
   persists. So memory was a red herring for the PRIMARY bug.
   **Side task (see §7):** add an idle-sandbox reaper — this is also a
   multi-user-scaling blocker.

2. **Network / `host.docker.internal` reachability — RULED OUT.**
   From inside the `openhands-app` container: `GET /health` and authorized
   `GET /api/conversations/{id}` to `http://host.docker.internal:PORT` return
   **200 in ~4ms**. An UNauthorized `POST .../events` returns **401 instantly**.
   So TCP connects, routing works, auth check works. Only the AUTHORIZED
   `POST .../events` (which actually runs the agent) hangs.

3. **Ralph runner logic — FIXED (5 bugs), now correct.**
   `.cursor/skills/ralph/scripts/ralph_runner_openhands.sh` was rewritten this
   session to: use `stream-start`, poll `start-tasks/search` for READY, resolve
   the LLM profile NAME → full LiteLLM model string via `GET /api/v1/settings`,
   parse events from the `.items` key, 45s sandbox warmup, and non-overlapping
   sequential `send-message` retries. The runner is NOT the problem anymore.

4. **Sandbox initialization — RULED OUT (it works).**
   Sandbox logs show full init: `Loaded 43 skills`, `Loaded 22 tools from spec`,
   FileEditor, TaskTracker, browser (chromium), `Created 5 MCP tools`, tmux pool.
   All green. The agent is fully built before it wedges.

## 3. The actual defect (prime hypothesis)

The agent receives the message, calls the LLM, the LLM **responds** — proven by
this sandbox log line that ONLY fires after a successful LLM round-trip:

```
openhands/sdk/llm/utils/telemetry.py:285: UserWarning: Cost calculation failed:
This model isn't mapped yet. model=cp/claude-sonnet-4-7,
custom_llm_provider=openai. Add it here - https://github.com/BerriAI/litellm/...
```

…but then the agent emits **no `ActionEvent` / `MessageEvent`**. Events stay at
exactly 5 (`ConversationStateUpdateEvent` x3, `SystemPromptEvent` x1,
`user/MessageEvent` x1) for 15+ minutes.

**Prime hypothesis:** the `sonnet` profile resolves to
`openai/cp/claude-sonnet-4-7` through the user's LiteLLM proxy, and the proxy
returns a response the OpenHands SDK **cannot turn into an action** — most
likely an OpenAI-compat response that is MISSING the `tool_calls` field (or
returns tools in a non-OpenAI shape). With no actionable tool call and no
finish, the agent loop silently stalls instead of erroring.

**Key tell:** a TRIVIAL prompt ("Reply with exactly: CLEAN_PATH_OK") DID work —
agent replied in <1s, `send-message` returned 200. A trivial prompt needs no
tool call (just a text reply), so it doesn't hit the broken path. The REAL
11 KB Ralph prompt requires the agent to USE TOOLS (read files, edit, run bash),
and THAT is where it wedges. **This is why the bug masks itself under simple
tests — always test with a tool-requiring prompt.**

## 4. Reproduction (deterministic)

1. Ensure host has memory headroom (`free -h` → >5 GiB available; if not, run
   the cleanup in §7.1 first).
2. `stream-start` a conversation with `llm_model: openai/cp/claude-sonnet-4-7`.
3. Poll `GET /api/v1/app-conversations/start-tasks/search?limit=50` until the
   task's `app_conversation_id` is set (sandbox READY).
4. Wait ~45s for the sandbox events handler to accept POSTs.
5. `POST /api/v1/app-conversations/{id}/send-message` with a prompt that
   REQUIRES a tool call, e.g. "List the files in the repo root and tell me how
   many there are." with `run:true`.
6. Observe: `send-message` returns 502 at ~30s; poll
   `GET /api/v1/conversation/{id}/events/search` → stuck at the init events,
   never an agent action. `execution_status` stays `running`.

## 5. Investigation plan (ordered — cheapest/most-likely first)

### T1 — Isolate model vs SDK (do this FIRST — 15 min, no code)
Run the §4 repro with a DIFFERENT model to see if the wedge is model-specific:
- **`opus` profile (e.g. Opus 4.8 / `openai/cp/claude-opus-...`)** — the user
  explicitly suggested this. If Opus WORKS and Sonnet WEDGES → it's the
  `cp/claude-sonnet-4-7` model/proxy mapping, not the SDK. Fix moves to T3.
- If BOTH wedge → it's an SDK / agent-loop bug independent of model. Fix moves
  to T4.
- Record the exact model string each profile resolves to (`GET /api/v1/settings`
  → `llm_profiles.profiles`).

### T2 — Capture the raw LLM response the agent fails to act on
Enable DEBUG logging in the sandbox to see the actual completion payload:
- The sandbox is an `oh-agent-server-*` container. Set the agent SDK / litellm
  log level to DEBUG (env `LITELLM_LOG=DEBUG` or `LOG_LEVEL=DEBUG` on the
  sandbox spec, or via the sandbox's startup config).
- Re-run §4 repro. Capture the raw `/chat/completions` response from the proxy.
- **Look for:** is `tool_calls` present and well-formed? Is `finish_reason`
  `tool_calls` or `stop`? Is the response OpenAI-schema-compliant? Does litellm
  raise/swallow an exception turning the response into an action?

### T3 — If model/proxy-specific: fix the LiteLLM proxy mapping
- The `This model isn't mapped yet` warning means litellm has no price entry for
  `cp/claude-sonnet-4-7`. That warning itself is benign, BUT it signals the
  model is a custom/proxy alias. Verify the proxy advertises tool-calling
  support for this alias and returns OpenAI-style `tool_calls`.
- If the proxy strips/renames tool calls, fix the proxy config OR switch the
  profile's `model` to one that round-trips tool calls correctly.
- Add the model to litellm's `model_prices_and_context_window.json` (or set
  `model_info` in the proxy) so the cost warning stops AND so the SDK has
  correct capabilities metadata (some SDKs gate tool-calling on this metadata —
  if litellm thinks the model has no tool support, it may drop tool_calls).

### T4 — If SDK-level: trace the agent loop stall
- In the sandbox, find where `run:true` drives the agent step loop
  (`openhands/sdk/agent/base.py` around the `Loaded N tools from spec` log).
- Add trace logging around: LLM call return → response parsing → action
  extraction → event emission. Find the exact line where execution stops after
  the LLM returns.
- Likely a swallowed exception or an `await` that never resolves when the
  response has no actionable content.

## 6. Fix acceptance — STRICT TEST GATES (Ralph MUST satisfy ALL before "done")

> **Do NOT mark this PRD complete on a trivial-prompt success.** The bug HIDES
> behind trivial prompts. Every gate below uses a TOOL-REQUIRING prompt.

**GATE 1 — Tool-using turn completes end-to-end.**
Send (via the real API path, `send-message`): *"Read the file `AGENTS.md` in the
repo root and reply with the number of top-level `##` headings in it."* Then poll
`GET /api/v1/conversation/{id}/events/search`. PASS requires, within 120s:
- at least one `agent/ActionEvent` whose tool is a file read, AND
- a final `agent/MessageEvent` containing a plausible numeric answer, AND
- `execution_status` transitions to a finished/idle state (NOT stuck `running`).

**GATE 2 — `send-message` returns 200 (not 502) for a real turn.**
After the fix, a single `send-message` with a tool-requiring prompt must return
HTTP 200 within the app-server timeout. If the synchronous-blocking design is
inherent, the fix may instead make `send-message` return 202/200 IMMEDIATELY
(fire-and-forget) and the agent runs async — EITHER is acceptable as long as
GATE 1 passes. Document which behavior was chosen.

**GATE 3 — End-to-end through the Flutter app (human-verifiable).**
A real chat in the GoCode app, with the user's normal model, sending a message
that requires the agent to read/edit a file, receives a real response in the
chat UI. (Ralph should script the API-equivalent of this and ALSO leave clear
instructions for the human to confirm in-app.)

**GATE 4 — Ralph self-host loop runs ≥3 clean iters.**
Restart the `openhands-conversation` runner against the live server. It must
complete **at least 3 consecutive iterations** that each produce real agent
output (file reads/edits/commits visible in events), with NO `RALPH_API_OFFLINE`
/ persistent-502. Capture the `runner.log` + one iter's `agent.log` as evidence.

**GATE 5 — No sandbox leak.**
After the 3 clean iters, the host must have ≤ (baseline + 1) `oh-agent-server-*`
containers (i.e. the runner reuses ONE conversation/sandbox across iters, or
cleans up). Verify with `docker ps --filter name=agent-server | wc -l`.

**Evidence to attach to the completion report (docs/test-reports/):**
- The model string each tested profile resolved to.
- The raw LLM completion payload from T2 (redact secrets).
- Before/after events dump for GATE 1.
- `runner.log` excerpt for GATE 4.
- Container count for GATE 5.

## 7. Side task — idle-sandbox reaper (multi-user scaling blocker)

This is what let 40 stale containers accumulate and exhaust memory. It is a
distinct, smaller change but belongs with this work because it caused the
secondary 502 path.

### 7.1 Immediate manual cleanup (ops, no code)
```bash
# Remove paused (idle) agent-server containers:
docker ps --filter name=agent-server --filter status=paused -q | xargs -r docker rm -f
# Remove ALL agent-server containers when the loop/app is idle:
docker ps --filter name=agent-server -q | xargs -r docker rm -f
```

### 7.2 Real fix (server code)
Add an idle-sandbox reaper to the app-server: a background task that `docker rm`s
`oh-agent-server-*` containers whose conversation has been idle for > N minutes
(configurable, default ~30 min). One container ≈ 0.5–1 GiB; 30 GiB host →
practical ceiling ~20–30 ACTIVE sandboxes (whether 30 conversations from one
user or 30 users). Without a reaper, multi-user is not safe. Tie this to the
multi-user gate in `POCKETHANDS_REMAINING_WORK_PLAN.md`.

## 8. Notes & guardrails for Ralph

- **NEVER edit backend Python on the Mac** (AGENTS.md rule 1). All server-side
  fixes (T3/T4, §7.2) happen on WSL via overlay patches in
  `.pockethands-patches/v0/` + an image rebuild (see deploy runbook §2.5).
- The Mac repo holds Flutter + patch overlays only.
- Server connection: `sshpass -p "$(cat ~/.config/openhandapp/wsl_password)" ssh
  MVRAdmin@100.74.102.102 'wsl -d Ubuntu-24.04 --user claude -- bash -lc "<cmd>"'`
- User JWT for API tests lives at `/home/claude/joseph-lewis-jwt.txt` on WSL.
- Public URL: `https://oh.jeltechsolutions.com`.
- If the network/Tailscale link to `100.74.102.102` is down (SSH timeout), the
  host is unreachable — pause and surface that to the human rather than looping.
- **Do NOT declare victory on a trivial prompt.** Re-read GATE 1–5.

