---
tags: [project-doc, pockethands, ralph, push-notifications, fcm, apns, setup]
date: 2026-05-22
status: code-complete — runtime enrollment pending (user-blocking)
related: [FCM_FIREBASE_SETUP.md, RALPH_ON_POCKETHANDS.md]
---

# Ralph queue push notifications — setup guide (T-RP-K5)

## What this covers

Ralph's **queue-lifecycle** push notifications — the three alerts a phone
receives while a `/ralph` queue runs overnight:

| Event | Notification | When it fires |
|---|---|---|
| `queue_advanced` | 📋 *Ralph completed auth-refactor, starting billing-prd* | A queued PRD finished cleanly and the auto-advance hook spawned the next one. |
| `queue_halted` | ⚠️ *Queue halted on auth-refactor — tap to resolve* | The active loop ended on a non-clean terminal status, so the queue did **not** advance (PRD §5.2.2 HALT policy). |
| `queue_completed` | ✅ *Queue done — all N PRDs complete* | The final queued PRD finished and the queue is empty. |

The send logic lives in
`.pockethands-patches/v0/openhands/server/services/ralph_push.py` and is fully
unit-tested with **stubbed** FCM/APNs transports
(`.pockethands-patches/v0/tests/ralph/test_ralph_push.py`, 31 tests). It runs
end-to-end *before* any credentials exist: every transport degrades to
`status: "skipped", reason: "not_configured"` rather than crashing — so the
code ships now and the human wires the real certs afterwards.

> **This guide is the user-blocking part of T-RP-K5.** The code is done. The
> steps below are one-time runtime enrollment that only a human can do
> (Apple Developer account, Firebase console, certificate uploads).

---

## §1 — What the code expects: the push config directory

The supervisor / auto-advance hook reads one directory (default on the WSL
server: `/home/claude/openhands-ralph/push/`). It holds three files, **all
git-ignored, all `chmod 600`** — never commit them (AGENTS.md rule 2):

```
/home/claude/openhands-ralph/push/
├── devices.json               ← registered phone tokens (not a secret, but per-user)
├── fcm-service-account.json   ← Firebase service-account key (SECRET)
└── apns.json                  ← APNs key id / team id / bundle id + key path
    apns-key.p8                ← Apple APNs auth key (SECRET)
```

Any file may be absent — the matching transport simply reports `not_configured`
and the loop keeps running. You can enable Android first and add iOS later.

### `devices.json`

```json
{
  "version": 1,
  "devices": [
    {"token": "<FCM-or-APNs-device-token>", "platform": "android"},
    {"token": "<APNs-device-token>",        "platform": "ios"}
  ]
}
```

The Flutter app already obtains its FCM token via
`FirebasePushNotificationService` (see `FCM_FIREBASE_SETUP.md`). A future task
wires a `/ralph` device-registration endpoint that appends to this file; until
then you can paste a token in by hand for testing.

---

## §2 — Android (FCM) — free, ~15 min

The Firebase project **`pockethands-app`** already exists (created during
`FCM_FIREBASE_SETUP.md` — project number `336721542364`). You only need a
**service-account key** so the server can call the FCM HTTP v1 API.

1. Firebase console → **Project settings** → **Service accounts**.
2. Click **Generate new private key** → downloads a JSON file.
3. Copy it to the server as `fcm-service-account.json`, `chmod 600`:
   ```bash
   # from the Mac — pipe the file, never echo its contents
   scp ./pockethands-app-firebase-adminsdk-XXXX.json \
       MVRAdmin@100.74.102.102:/tmp/fcm.json
   sshpass -p "$(cat ~/.config/openhandapp/wsl_password)" ssh MVRAdmin@100.74.102.102 \
     'wsl -d Ubuntu-24.04 --user claude -- bash -lc \
      "mkdir -p ~/openhands-ralph/push && \
       mv /tmp/fcm.json ~/openhands-ralph/push/fcm-service-account.json && \
       chmod 600 ~/openhands-ralph/push/fcm-service-account.json"'
   ```
4. Ensure the OpenHands container has the `google-auth` library (the production
   token provider imports `google.oauth2.service_account`). Add it to the
   container's requirements during the next WSL rebuild — see the deploy
   runbook §2.5.

That's it for Android — `FcmTransport.from_credentials_file()` reads the FCM
project id straight out of the JSON's `project_id` field.

---

## §3 — iOS (APNs) — requires Apple Developer Program ($99/yr)

This is the genuinely user-blocking step. APNs cannot be set up without an
enrolled Apple Developer account.

1. **Enrol** in the Apple Developer Program — <https://developer.apple.com/programs/>
   ($99/yr). Allow 24–48 h for approval.
2. Apple Developer portal → **Certificates, Identifiers & Profiles** → **Keys**
   → **+** → enable **Apple Push Notifications service (APNs)** → register.
   Download the **`.p8` auth key** (downloadable **once** — keep it safe).
3. Note three values: the **Key ID** (10 chars), your **Team ID** (10 chars,
   top-right of the portal), and the app **Bundle ID**
   (`com.jeltechsolutions.pockethands`).
4. Copy the key + write `apns.json` on the server (`chmod 600` both):
   ```json
   {
     "bundle_id": "com.jeltechsolutions.pockethands",
     "key_id": "ABCD123456",
     "team_id": "EFGH7890IJ",
     "key_path": "apns-key.p8"
   }
   ```
5. Wire a real APNs sender. APNs needs **HTTP/2** plus a JWT signed with the
   `.p8` key (ES256), so the stdlib client can't do it. Pass an `apns_sender`
   into `build_notifier(...)` backed by an HTTP/2 client
   (e.g. `httpx[http2]` + `cryptography` for the ES256 JWT, or the `aioapns`
   package). Until that sender is injected, `ApnsTransport` stays
   `not_configured` and iOS notifications are skipped — Android keeps working.

> The Xcode project also needs the **Push Notifications** capability enabled
> and a matching provisioning profile. That is part of the iOS app build, not
> this server-side task.

---

## §4 — Verifying it works

With no certs (current state) — the code path runs and skips cleanly:

```bash
python3 -m openhands.server.services.ralph_push \
    --event queue_advanced --project-id openhandapp \
    --completed-slug auth-refactor --next-slug billing-prd \
    --config-dir /home/claude/openhands-ralph/push
# → exits 0, prints {"event":"queue_advanced","sent":0,"skipped":N,"failed":0,...}
```

After §2/§3 — the same command sends real pushes. The auto-advance bash hook
(`ralph_archive_and_advance.sh`, T-RP-J6.5) invokes this exact CLI on each
queue transition; the `queue_halted` and `queue_completed` events are fired the
same way.

Run the unit suite any time (no certs needed — transports are stubbed):

```bash
cd .pockethands-patches/v0 && python3 -m pytest tests/ralph/test_ralph_push.py -q
```

---

## §5 — Checklist: what the user must do post-build

- [ ] **Android:** generate the Firebase service-account key for
      `pockethands-app`, copy to `~/openhands-ralph/push/fcm-service-account.json`
      (`chmod 600`).
- [ ] Add `google-auth` to the OpenHands container during the next WSL rebuild.
- [ ] **iOS:** enrol in the Apple Developer Program ($99/yr).
- [ ] **iOS:** create an APNs `.p8` auth key; copy it + write `apns.json` to
      `~/openhands-ralph/push/` (`chmod 600`).
- [ ] **iOS:** inject an HTTP/2-based `apns_sender` into `build_notifier(...)`
      (see §3 step 5).
- [ ] Populate `devices.json` with at least one phone token (manually for now;
      the registration endpoint is a later task).
- [ ] Re-run the verify command in §4 and confirm a real push lands.

Until this checklist is done, Ralph queue runs still work end-to-end — the
phone just won't get push alerts (the dashboard tile + `/ralph-progress` remain
the fallback, per PRD §6.3).
