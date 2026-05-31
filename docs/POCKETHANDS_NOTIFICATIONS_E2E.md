# PocketHands Notifications — End-to-End Summary

> **Audience:** anyone needing the whole-system picture of how a push gets
> from a server-side event to a tap on the phone — chat agent transitions
> AND Ralph loop events, in one place.
> **Scope:** Android is the supported, verified platform. **iOS / APNs is
> out-of-scope** for this release — the dispatcher and decoder carry no APNs
> path (the old `ralph_push.py` APNs placeholder is deprecated, see below).
> **Sources of truth:** PRD `.ralph/prd.md` §1–§7, deployment runbook
> `docs/POCKETHANDS_FCM_DEPLOYMENT_RUNBOOK.md`, overlay operator notes
> `.pockethands-patches/v0/openhands/server/push/README.md`.

---

## TL;DR

Every notification — whether a chat agent reached `finished` or a Ralph loop
halted — travels the **same path**: one process-wide `PushDispatcher`, one
per-user `device_tokens` registry, one FCM client, one deep-link scheme
(`oh://conversations/<id>`), one Flutter decoder (`decodeRemoteMessage`).
There is no longer a second sender. Per-user isolation is enforced at the
token registry and the `/ralph/notify` ownership check; a user only ever
receives pushes for their own conversations and loops.

---

## The unified transport (one dispatcher, one registry)

```
                       server-side event
                              │
        ┌─────────────────────┴──────────────────────┐
        │                                             │
  chat agent transition                        Ralph loop event
  (finished / error /                          (_loop_inner.sh /
   awaiting_input)                              supervisor advance site)
        │                                             │
  SQLEventCallbackService                       POST /api/v1/ralph/notify
  .execute_callbacks(...)                        (JWT-gated; sub OWNS
  → push.hooks.on_agent_state_change             project_id, else 403)
        │                                             │
        │                                       server/push/ralph_events.py
        │                                       .send_ralph_event(...)
        └──────────────────────┬──────────────────────┘
                               ▼
                  PushDispatcher.send_for_event(kind, conversation_id,
                                 user_id, title, body)
                               │
            per-user device_tokens (SQLite, POCKETHANDS_FCM_DB_PATH)
                               │
                  FCM client (FIREBASE_SERVICE_ACCOUNT_JSON_PATH)
                  3× exponential backoff (1s/2s/4s) on 5xx
                               ▼
                        Android device
                               │
       firebase_push_notification_service.dart .decodeRemoteMessage()
                               ▼
                   deep-link router → conversation / dashboard
```

Both arms converge on **`PushDispatcher.send_for_event`**. Wiring lives in
the live app factory `.pockethands-patches/v0/openhands/app_server/app.py`
(`_push_dispatcher_lifespan` + `app.include_router(push_router)`), **not** the
dead `openhands/server/app.py` shim. See the deployment runbook "Where the
wiring lives" section.

---

## The event matrix

`kind` is the single discriminator carried in the FCM `data` block. The
server emits one push per transition; the Flutter decoder maps the `kind`
string (snake_case from the server, with a few tolerant aliases) to a
`PushNotificationKind` and a destination surface.

### Chat agent transitions

Canonical server kinds: `CANONICAL_KINDS = {"finished", "error", "awaiting_input"}`
(`server/push/dispatcher.py`). Emitted from
`SQLEventCallbackService.execute_callbacks(...)` via
`push.hooks.on_agent_state_change`.

| `kind` | Fires when | Default title / body | Decoder kind | Routes to |
|---|---|---|---|---|
| `finished` | Agent turn reached `finished` | from event (e.g. "Agent finished" / "5 files changed") | `PushNotificationKind.finished` | the conversation |
| `error` | Agent turn reached an error/failed state | error summary | `PushNotificationKind.error` | the conversation |
| `awaiting_input` | Agent paused awaiting user input | prompt summary | `PushNotificationKind.awaitingInput` | the conversation |

Decoder aliases (all collapse to the canonical three): `done`/`stopped` →
`finished`; `errored`/`failed` → `error`; `awaitinginput`/`needs_input` →
`awaiting_input`.

> **Per-iter Ralph suppression:** an `openhands-conversation` Ralph iter also
> drives the agent to `finished` every iteration. Those per-iter `finished`
> transitions are **suppressed** at the callback surface (see
> `server/push/README.md` §b) so the user gets loop-level Ralph pushes (below),
> not a buzz per iteration.

### Ralph loop events

Canonical kinds (`server/push/ralph_events.py`). Emitted via
`POST /api/v1/ralph/notify` → `send_ralph_event(...)` →
`PushDispatcher.send_for_event`. The `detail` field (free text from the notify
endpoint) overrides the default body when provided.

| `kind` | Fires when | Default title | Default body | Decoder kind | Routes to |
|---|---|---|---|---|---|
| `ralph_question` | Loop escalated an in-loop clarification; awaiting input | "Ralph needs your input" | "A question is waiting — tap to answer." | `ralphQuestion` | conversation + pending-question card / dashboard |
| `ralph_halted` | Loop ended on a non-clean terminal status (`RALPH_BLOCKED` / 3× `RALPH_ITER_FAIL`) | "Ralph loop halted" | "Your loop stopped and needs attention." | `ralphHalted` | dashboard |
| `ralph_completed` | Loop finished cleanly (all tasks done) | "Ralph loop complete" | "All tasks finished — tap to review." | `ralphCompleted` | the conversation |
| `ralph_advanced` | Queue auto-advanced to the next PRD | "Ralph queue advanced" | "Moved on to the next task in the queue." | `ralphAdvanced` | the conversation |

Decoder aliases: each `ralph_*` kind also accepts its no-underscore form
(`ralphquestion`, `ralphhalted`, `ralphcompleted`, `ralphadvanced`).

---

## Deep-link routing

Every push carries a deep-link in its `data` block. The scheme is
**`oh://conversations/<id>`** (the OpenHands scheme — **not** `pockethands://`),
built by `ralph_events.deep_link_for(conversation_id)`. For Ralph events the
`<id>` is the ralph `project_id`, which **equals the originating
conversation_id** (PRD §3.1).

On the device, `decodeRemoteMessage()` produces a `PushNotification` with a
`kind`; the deep-link router then:

- **conversation-bound kinds** (`finished`, `error`, `awaiting_input`,
  `ralph_question`, `ralph_completed`, `ralph_advanced`) → open the target
  conversation (and, for `ralph_question`, surface the pending-question card).
- **`ralph_halted`** → open the **Ralph dashboard** (the loop is no longer
  live in the conversation, so the dashboard is the actionable surface).

Messages that can't be decoded (unknown `kind`, missing fields) decode to
`null` and are dropped rather than crashing the handler.

---

## Per-user isolation

Isolation is enforced at three independent layers — no single bug leaks a
push across users:

1. **Token registry is per-user.** `device_tokens` rows are keyed by
   `user_id` (the JWT `sub`). `send_for_event` only ever fans out to the
   owning user's tokens; there is no broadcast path.
2. **`/ralph/notify` ownership check.** The endpoint derives `user_id` from
   the JWT `sub` **ONLY** (never from the request body) and verifies that the
   `sub` **owns** the supplied `project_id` before sending — a mismatch is
   rejected `403`. An authenticated user B cannot spoof a halt/question/
   completion push into user A's project. (Isolation test asserts B's JWT
   cannot notify A's project.)
3. **`user_id` never crosses the request boundary.** Both the chat hook
   (resolves the owning user from the session/event) and the ralph path
   (resolves from `RALPH_OH_JWT` sub) compute `user_id` server-side; it is
   never accepted from a client-supplied field.

---

## Delivery observability

Every Ralph event logs a structured `RalphEventResult` (`as_log_dict()`):
`event` (kind), `user_id`, `conversation_id`, `deep_link`, `send_attempted`,
`successes`, `degraded_reason`. A dropped or misrouted question/halt/
completion push is therefore diagnosable from the server log alone (these are
the user-blocking paths). The dispatcher's own 3× exponential backoff on 5xx
surfaces its final per-token outcome rather than swallowing it.

If the dispatcher is unwired or FCM is disabled (`POCKETHANDS_FCM_ENABLED=1`
but service-account JSON missing/invalid), `send_ralph_event` degrades to a
logged no-op with a `degraded_reason` — it never raises into the loop. The
`fcm_status` host-diagnostics command reports this enabled-but-dark state as a
clear FAILURE (not "ok"), so a misconfigured deploy is visible.

---

## End-to-end verification

The single transport means one test exercises both arms' transport:

- `POST /api/v1/push/device-tokens/test` (real JWT) → HTTP 200, dispatcher
  attempts a send, phone buzzes within ~5 s. This confirms registry → FCM →
  device for **all** kinds. (See deployment runbook Step 5; also surfaced as
  the in-app Settings "Send test notification" button.)
- Driving an agent to `finished`/`error`/`awaiting_input` → one
  `send_for_event` per transition (chat arm).
- A Ralph loop hitting question/halt/completion → exactly one push per event
  through the same dispatcher to the same per-user token set with an
  `oh://conversations/<id>` deep-link (ralph arm).

---

## Manual verification checklist (Android)

> Gated on the human's one-time service-account JSON drop (deployment runbook
> Steps 1–4). Everything not requiring that JSON is already green via the
> overlay test suite.

- [ ] Sign in on the phone → a `device_tokens` row exists for the user.
- [ ] In-app Settings → **Send test notification** → phone buzzes within ~5 s.
- [ ] Open a conversation → topic `conversations.<id>` subscribed.
- [ ] Run an agent turn to `finished` → one push, taps to the conversation.
- [ ] Drive a turn to `awaiting_input` → one push, taps to the conversation.
- [ ] Start a Ralph loop; force a low-confidence in-loop question →
      `ralph_question` push, taps to the conversation's pending-question card.
- [ ] Let a loop finish cleanly → `ralph_completed` push, taps to the
      conversation.
- [ ] Force a halt (`RALPH_BLOCKED`) → `ralph_halted` push, taps to the Ralph
      dashboard.
- [ ] Confirm a second user signed in on another device receives **none** of
      the above (per-user isolation).

---

## Deprecated / out-of-scope

- **`server/services/ralph_push.py`** — the standalone CLI sender and its
  separate `devices.json` registry are **deprecated**, superseded by the
  unified `/ralph/notify` → `ralph_events` → `PushDispatcher` path. Do not
  route pushes through it. Its APNs placeholder is left untouched but unused.
- **iOS / APNs** — out-of-scope for this release. No APNs credentials, client
  wiring, or dispatcher path exist. Android (FCM) is the supported platform.
