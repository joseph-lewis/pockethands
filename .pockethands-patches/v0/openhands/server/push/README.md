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
