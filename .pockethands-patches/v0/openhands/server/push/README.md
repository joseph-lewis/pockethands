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
the `manual` fallback (the `app.py` overlay calls `on_agent_state_change`
directly). Check which one bound:

    docker exec openhands python -c "from openhands.server.push import hooks; \
      print('registered=', hooks.is_registered(), 'via=', hooks.registered_via())"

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
