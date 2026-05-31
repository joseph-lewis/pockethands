# PocketHands FCM Push (server-side)

Patch overlay for OpenHands. Fires FCM pushes on `finished` / `error` /
`awaiting_input` agent state transitions. PRD: `.ralph/prd.md` §1–§3.
Full deploy checklist: `docs/POCKETHANDS_FCM_DEPLOYMENT_RUNBOOK.md`.

## a) Drop the service-account JSON on the WSL host

Generate the key in Firebase Console → Project Settings → Service
Accounts → "Generate new private key" (project `pockethands-app`,
number `336721542364`). From the Mac:

```bash
scp ~/Downloads/pockethands-app-firebase-adminsdk-*.json \
    claude@oh.jeltechsolutions.com:/home/claude/.openhands/serviceAccountKey.json
ssh claude@oh.jeltechsolutions.com 'chmod 600 /home/claude/.openhands/serviceAccountKey.json'
```

Add `FIREBASE_SERVICE_ACCOUNT_JSON_PATH=/home/claude/.openhands/serviceAccountKey.json`
to `/home/claude/.openhands/.env`, then restart the container.

## b) Verify the hook is registered

`hooks.register(app)` walks state-change surfaces in order — first one
that imports wins: `app_server.event_callback`,
`events.stream.EventStream`, `sdk.conversation.conversation_state`, then
the `manual` fallback. Check which one bound:

    docker exec openhands python -c "from openhands.server.push import hooks; \
      print('registered=', hooks.is_registered(), 'via=', hooks.registered_via())"

`registered_via()` returns the surface that bound — on this overlay's
target release that is `"manual"` (see the manual call site below). It is
NOT `None`/unbound: the manual path is a verified live surface, not a dead
fallback.

### Live wiring location (`app_server/app.py`)

The push subsystem is mounted on the **live** `app_server` app
(`.pockethands-patches/v0/openhands/app_server/app.py`) — NOT the
deprecated `server/app.py` shim (whose `@app.on_event("startup")` handler
never fires under a custom `lifespan=`; see that file's SUPERSEDED note).
Two wiring points:

1. **Process-wide dispatcher + hook — `_push_dispatcher_lifespan`
   (app.py ~L105–193).** A REAL lifespan (mirrors
   `_per_user_reconciler_lifespan`), gated on `POCKETHANDS_FCM_ENABLED`
   (default ON). It builds the SQLite store
   (`POCKETHANDS_FCM_DB_PATH`) + `PushDispatcher` (FCM client from
   `FIREBASE_SERVICE_ACCOUNT_JSON_PATH` only when `fcm_enabled`), then
   calls `configure_push_router(...)`, `hooks.configure_hooks(dispatcher)`,
   and `registered_via = hooks.register(app)` — logging the resolved
   `registered_via` on boot. Appended to `lifespans` BEFORE
   `FastAPI(..., lifespan=combine_lifespans(*lifespans))`. The whole build
   is wrapped: an invalid/missing service-account JSON degrades to a
   logged warn-once no-op and boot NEVER crashes (PRD §2.4).
2. **Device-token endpoints — `app.include_router(push_router)`
   (app.py ~L279–288).** Mounts `POST /api/v1/push/device-tokens` +
   `/api/v1/push/device-tokens/test` (the `_push_dispatcher_lifespan`
   above connects them to the live store/dispatcher so they stop 503-ing).

### Manual call site (`registered_via() == "manual"`)

On the OpenHands release this overlay targets, none of the three dynamic
surfaces expose a registration entry point
(`register_agent_state_callback` / `subscribe_agent_state_change` /
`register_state_observer`), so `register()` returns `"manual"`. In that
mode the **verified live state-change call site** is
`SQLEventCallbackService.execute_callbacks(conversation_id, event)` in
`app_server/event_callback/sql_event_callback_service.py`: every
conversation `Event` is fanned out through it, so its `_maybe_fire_push_hook`
helper inspects each event for an agent/conversation execution-status value
(`execution_status` / `agent_state` / `new_state` / `state` / `status`) and,
when it canonicalises to a watched transition (`finished` / `error` /
`awaiting_input`), invokes `hooks.on_agent_state_change(session, None,
new_state)`. It fires once per event, before the user-callback fan-out and
independent of whether the user registered any callbacks, and is fully
exception-contained (PRD §5.6/§5.7). Non-state events and routine
`running`/`idle`/`paused` transitions are a no-op. The push `app.py` lifespan
(`_push_dispatcher_lifespan`) logs the resolved `registered_via` on boot.

### Per-iter `finished` suppression for Ralph loops (Phase 6 decision)

**Verified:** the manual call site DOES reach a `finished` transition for
`openhands-conversation` Ralph iters — each iter runs as a fresh agent turn
into the loop's own per-user conversation, so the agent enters `finished`
once per iter and `execute_callbacks` fans that state event through
`_maybe_fire_push_hook` exactly as for an interactive chat.

**Decision: per-iter `finished` pushes are NOISY → suppressed.** A loop can
run dozens of iters; one identical "Agent finished" push per iter is spam.
The user-facing Ralph signals are owned by the Phase 5 in-loop question
escalation and the Phase 7 loop-level pushes (`ralph_question` /
`ralph_halted` / `ralph_completed` / `ralph_advanced`). So while a Ralph
loop owns a conversation, the raw per-iter chat-level transitions
(`finished` / `error` / `awaiting_input`) are suppressed.

**How:** `_conversation_has_active_ralph_loop(conversation_id)` in
`app_server/event_callback/sql_event_callback_service.py` asks the Ralph
supervisor (`get_status` + `is_terminal`) whether `conversation_id` is a
**non-terminal** loop project — for chat-launched loops the loop `project_id`
IS the conversation id (PRD §3.1). If so, `_maybe_fire_push_hook`
short-circuits before dispatch. The check is only consulted once an event
canonicalises to a WATCHED kind (so routine running/idle stays cheap) and
fails OPEN (any error → push fires) so a supervisor hiccup never swallows a
real notification. Once the loop reaches a terminal/halt status the
workspace remains on disk but normal interactive pushes resume.

## c) Fire a test push

```bash
curl -X POST https://oh.jeltechsolutions.com/api/v1/push/device-tokens/test \
     -H "Authorization: Bearer $JWT"
# → {"ok": true, "fcm_enabled": true, "sends": N, "test_conversation_id": "..."}
```

Phone should buzz within ~5s. `fcm_enabled: false` means the env var is
unset or the JSON failed validation — see logs for the warn-once line.

## d) Disable

Remove `FIREBASE_SERVICE_ACCOUNT_JSON_PATH` from `/home/claude/.openhands/.env`
on WSL and restart the container. The dispatcher degrades to a no-op
(PRD §2.4); chat flow is unaffected.
