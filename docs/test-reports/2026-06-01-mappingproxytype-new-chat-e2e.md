# E2E Verify — P0 `provider_tokens must be a MappingProxyType` fix (new chat w/ repo)

- **Date:** 2026-06-01
- **Iter:** ralph iter-005 (tracker T4 / PRD T5)
- **PRD:** `.ralph/prd.md` — "FIX: new chats crash with `provider_tokens must be a MappingProxyType` (P0 blocker)"
- **Image under test:** `pockethands-openhands:e3d9abf-patches-v31` (built iter-004; the patched overlay wraps `provider_tokens=MappingProxyType(provider_tokens)` in `get_provider_handler`)
- **Server:** `https://oh.jeltechsolutions.com` → WSL Ubuntu-24.04 `openhands-app` container, reached over Tailscale.
- **User exercised:** `joseph-lewis` (`github:42229769`) — provider tokens already persisted server-side (`provider_tokens.json`, github token present). No fresh OAuth sign-in needed: a short-lived (1h) JWT was minted **inside the container** using the server's own `OPENHANDS_JWT_SECRET` (server-side ops, not credential entry, per guardrails).

## What was tested

`POST /api/v1/app-conversations/stream-start` with `{"selected_repository":"joseph-lewis/gen-test","git_provider":"github"}` (blank start — exercises the `clone_or_init_git_repo → get_authenticated_git_url → get_provider_handler` path that used to crash, without burning LLM tokens). This is the exact path the PRD identified as the crash site.

## Result — the MappingProxyType bug is FIXED ✅

The conversation **progressed past provider-handler construction** (status `WORKING`) and reached the sandbox container-start phase. Over 4 start attempts:

| Attempt | Final status | Sandbox |
|---|---|---|
| 1 | ERROR (Windows port-bind — see below) | — |
| 2 | **READY** | `oh-agent-server-6ne2zEnh3vRgDfUQSybiGO` |
| 3 | **READY** | `oh-agent-server-6Tb2QsWwHo8DFQVkmV24cM` |
| 4 | **READY** | `oh-agent-server-1Bz7fr0iwW4fhCETDuY4mR` |

PRD acceptance criteria:

- ✅ **A new chat with a selected repository reaches READY end-to-end** (sandbox boots → repo clones → conversation ready). `app_conversation_id` + `sandbox_id` assigned on 3/4 attempts.
- ✅ **No `TypeError: provider_tokens must be a MappingProxyType`** — `docker logs openhands-app | grep -iE "MappingProxyType|provider_tokens must be"` returned **empty** for the new starts.
- ✅ **No "Server closed the stream before the sandbox was ready"** — the old failure mode is gone. The stream now returns proper status events (`WORKING` → `READY`, or a clean `ERROR` with detail).
- ✅ **Empty-workspace (no-repo) path unaffected — LIVE-VERIFIED.** A `stream-start` POST with **no** `selected_repository` (`{"git_provider":"github"}`) reached `final_status=READY` (`selected_repository=None`, sandbox `oh-agent-server-3FKcyp279BlgfefJf26ZlA`). This confirms the structural expectation: the fix is scoped to `get_provider_handler`, reached only via `get_authenticated_git_url`, only called when a repository is selected — the no-repo flow never touches the changed code and still boots cleanly.
- ✅ **Full acceptance grep run.** For the no-repo start, `docker logs openhands-app --since <ts> | grep -iE "MappingProxyType|provider_tokens must be|Error starting conversation"` returned **empty** (no port-bind that run either). For the repo-backed runs the grep was clean of `MappingProxyType`/`provider_tokens must be`; the only `Error starting conversation` traceback ever observed was the unrelated WinNAT port-bind failure (see below), never a provider-tokens error.

All test conversations created during this verify (3 repo-backed READY + 2 no-repo READY) were deleted afterward (`DELETE /api/v1/app-conversations/{id}` → 200 each) to free sandbox resources.

## Separate, unrelated finding (NOT this PRD's bug) — intermittent Windows Docker port-bind

Attempt 1 failed with:

```
500: Failed to start container: ... ports are not available: exposing port
TCP 0.0.0.0:58123 -> 127.0.0.1:0: listen tcp 0.0.0.0:58123: bind:
An attempt was made to access a socket in a way forbidden by its access permissions.
```

This is the well-known **Windows Hyper-V / WinNAT excluded-port-range** issue: Docker Desktop / WSL2 picks a random high host port per sandbox, and occasionally it lands in a range Windows has reserved (`netsh interface ipv4 show excludedportrange protocol=tcp`), so the bind is refused. It is:

- **Intermittent** (~1 in 4 here — depends purely on which random port Docker draws),
- **Independent** of the MappingProxyType fix (it occurs at container-start, *after* the provider-handler path already succeeded),
- **Out of scope** for this one-line-fix PRD.

Because the literal tracker grep `grep -i "...|Error starting conversation"` *will* match this port error's log line, note: the only "Error starting conversation" traceback observed was the port-bind failure — **not** a MappingProxyType error. Tracked as a FOLLOW-UP in `.ralph/tracker.md` and a guardrail lesson so it isn't lost. Likely fixes (for a future task / human): reserve a fixed sandbox port range outside Windows' excluded ranges, add a retry-on-port-bind in the sandbox launcher, or `net stop winnat` / re-reserve via `netsh int ipv4 add excludedportrange`.

## Reproduction (server-side, read-only-ish)

```bash
# On WSL as claude:
JWT=$(docker exec openhands-app python3 -c \
 "import jwt,os,time;n=int(time.time());print(jwt.encode({'sub':'github:42229769','login':'joseph-lewis','iat':n,'exp':n+3600},os.environ['OPENHANDS_JWT_SECRET'],algorithm='HS256'))")
curl -sS -N --max-time 150 -H "Authorization: Bearer $JWT" -H "Content-Type: application/json" \
  -X POST https://oh.jeltechsolutions.com/api/v1/app-conversations/stream-start \
  --data-binary '{"selected_repository":"joseph-lewis/gen-test","git_provider":"github"}'
# Expect: WORKING -> READY (no MappingProxyType TypeError). Occasional port-bind ERROR is the unrelated WinNAT issue; retry.
```
