# PocketHands FCM Push (server-side)

Patch overlay for OpenHands server. Adds FCM push notifications fired on
`finished` / `error` / `awaiting_input` agent state transitions.

Placeholder — see `.ralph/prd.md` §3 for the final file layout. Modules
(`models`, `schemas`, `config`, `fcm_client`, `dispatcher`, `routes`,
`hooks`) land in subsequent tracker tasks.

## Hook entry point (T-FCM-S8 discovery findings)

`hooks.py` exposes a single coroutine that the OpenHands state-change
surface calls on every transition:

```python
await on_agent_state_change(session, old_state, new_state)
```

Only the three canonical kinds (PRD §1) trigger a push — everything else
(running / idle / paused / etc.) falls through as a no-op:

| Canonical wire kind | Accepted incoming state aliases                                                  |
|---------------------|-----------------------------------------------------------------------------------|
| `finished`          | `finished`, `done`, `stopped`, `completed`                                        |
| `error`             | `error`, `errored`, `failed`                                                      |
| `awaiting_input`    | `awaiting_input`, `awaiting_user_input`, `needs_input`, `awaitinginput`           |

`hooks.register(app)` walks a priority list of known OpenHands surfaces
on app startup (called from the `app.py` overlay patch — T-FCM-S21):

1. `openhands.app_server.event_callback.event_callback_models.register_agent_state_callback`
2. `openhands.events.stream.EventStream.subscribe_agent_state_change`
3. `openhands.sdk.conversation.conversation_state.register_state_observer`
4. `manual` fallback — the `app.py` overlay invokes
   `on_agent_state_change` directly from a state-change call site it
   patches in. Used when none of the above surfaces are present in the
   running OpenHands build.

Verify which surface is live in a deployed container:

```bash
docker exec openhands python -c \
  "from openhands.server.push import hooks; print(hooks.registered_via())"
```

The T-FCM-S24 operator README will fold the verified entry point + the
full deploy/test/disable runbook into this file.
