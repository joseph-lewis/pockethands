---
tags: [test-report, pockethands, openhands, gate2, send-message]
date: 2026-06-02
prd: OPENHANDS_AGENT_WEDGE_FIRST_TURN
gate: GATE2_SEND_MESSAGE_200
result: PASS
---

# GATE2 — `send-message` returns HTTP 200 for a tool-requiring turn

> **Result: PASS.** A single `send-message` with a tool-requiring prompt returns
> **HTTP 200** in **0.433 s** (far inside the app-server's ~30 s httpx timeout). The
> behavior chosen by the server is **async / 200-immediate (fire-and-forget)**: the
> 200 is returned right away and the agent runs its turn in the background. We then
> confirmed the 200 is *real* — an agent `ActionEvent` appeared after it, so the fast
> 200 is not masking a wedge.

## PRD acceptance text (verbatim)

> **GATE 2 — `send-message` returns 200 (not 502) for a real turn.** After the fix, a
> single `send-message` with a tool-requiring prompt must return HTTP 200 within the
> app-server timeout. If the synchronous-blocking design is inherent, the fix may
> instead make `send-message` return 202/200 IMMEDIATELY (fire-and-forget) and the
> agent runs async — EITHER is acceptable as long as GATE 1 passes. **Document which
> behavior was chosen.**

GATE1 already passed (iter-003, `docs/test-reports/2026-06-02-GATE1-tool-turn-completes.md`),
so GATE2's "as long as GATE 1 passes" precondition holds.

## Which behavior was chosen

**ASYNC / 200-IMMEDIATE (fire-and-forget).** `send-message` returns `HTTP 200` in
~0.43 s — long before the agent could finish reading a file and replying. The agent
then executes its tool turn asynchronously (confirmed by a subsequent `ActionEvent`).
This is the PRD's explicitly-acceptable second form. It is also why the original 502
is gone: the synchronous-blocking path (where `send-message` blocked until the first
turn completed, then timed out at the app-server's ~30 s httpx limit → 502) is no
longer in play — the call no longer blocks on the agent turn at all.

## Setup

- **Server:** `https://oh.jeltechsolutions.com` (WSL host `mvrassist-com`, 100.74.102.102, via Tailscale).
- **Model:** `openai/cp/claude-opus-4-8` — the target the T3-fixed `sonnet` LlmProfile
  now points to (see `2026-06-02-T3-fix-applied.md`). This is the same model GATE1 used.
- **Repo cloned into sandbox:** `joseph-lewis/pockethands` (so `AGENTS.md` exists at the
  repo root → the prompt genuinely requires a tool call, not a canned text reply).
- **Prompt (tool-requiring):** *"Read the file AGENTS.md in the repo root and reply with
  the number of top-level ## headings in it."*
- **Auth:** user JWT (`/home/claude/joseph-lewis-jwt.txt`).
- Script: `.ralph/iterations/iter-004/gate2_send_message.sh` (run on the WSL host).

## Run log (verbatim, `.ralph/iterations/iter-004/gate2-run.log`)

```
===== GATE2 START 2026-06-02T01:38:31Z =====
model=openai/cp/claude-opus-4-8 repo=joseph-lewis/pockethands
--- baseline agent-server containers ---
oh-agent-server-7mPriCScCRiEZ40kGRdmb0 Created
oh-agent-server-6bzNr34C4oK3U1wus5xCGU Created
oh-agent-server-3oB94lWukaXZvCJLfV1NDr Exited (255) 11 days ago
stream-start HTTP=200
task_id=887f74e645514f0784f3533f089a1b0e
READY conv_id=26ea567970434a9ca9f3ee50ddf1d2d4
waiting 45s for sandbox events handler warmup + repo clone...
SINGLE send-message: HTTP=200 curl_time_total=0.433261s wall=0.451s
SEND_MESSAGE_HTTP=200
SEND_MESSAGE_BEHAVIOR=ASYNC_IMMEDIATE_200
AGENT_ACTION_EVENTS_AFTER_200=1
GATE2_RESULT=PASS

===== CLEANUP =====
new agent-server containers this run:
oh-agent-server-BlEg2R60ekMjimCB5OCmN
final agent-server container count: 3
===== GATE2 DONE 2026-06-02T01:40:01Z =====
```

## Pass criteria — checklist

| Criterion | Required | Observed | Verdict |
|---|---|---|---|
| Single `send-message`, tool-requiring prompt | yes | one POST, prompt requires reading `AGENTS.md` | ✅ |
| HTTP status | 200 (or async 202/200-immediate) | **200** | ✅ |
| Within app-server timeout (~30 s) | yes | 0.433 s (`curl_time_total`), 0.451 s wall | ✅ |
| Not 502 | yes | 200 | ✅ |
| 200 is real (agent acts, not a wedge) | (sanity) | 1 agent `ActionEvent` after the 200 | ✅ |
| GATE1 precondition | passed | iter-003 PASS | ✅ |

## Sandbox hygiene (GATE5 precondition)

Baseline 3 `oh-agent-server-*` containers → created 1 (`oh-agent-server-BlEg2R60ekMjimCB5OCmN`)
→ `docker rm -f` → back to **3**. No leak.

## Conclusion

GATE2 is satisfied. **Chosen behavior: async / 200-immediate (fire-and-forget).** The
502-on-send-message symptom from the original PRD is resolved on the T3-fixed model:
`send-message` no longer blocks on the agent's first turn, so it cannot hit the
app-server httpx timeout. Combined with GATE1 (the async turn actually completes
end-to-end with a correct numeric answer), the user-visible "send a message, nothing
ever comes back" defect does not reproduce.
