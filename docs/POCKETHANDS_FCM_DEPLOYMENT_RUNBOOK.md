# PocketHands FCM — Deployment Runbook

> **Audience:** Joseph (you), running through this once after Ralph's
> `.pockethands-patches/v0/openhands/server/push/` overlay lands on `main`.
> **Goal:** From a freshly-rebuilt OpenHands image with the FCM overlay
> applied → phone receives a push within ~5 s of any agent reaching
> `finished` / `error` / `awaiting_user_input`.
> **Time:** ~15 minutes once the overlay is committed; the Firebase
> Console click is the slowest step.
> **Sources of truth:** PRD `.ralph/prd.md` §6 + master runbook
> `/Users/bigsms/notes/openhandapp/POCKETHANDS_DEPLOY_RUNBOOK.md` §2.5
> (rebuild flow) + operator notes `.pockethands-patches/v0/openhands/server/push/README.md`.

---

## TL;DR

1. Generate a Firebase service-account JSON in the Firebase Console.
2. `scp` it to WSL at `/home/claude/.openhands/serviceAccountKey.json` and
   `chmod 600`.
3. Add `FIREBASE_SERVICE_ACCOUNT_JSON_PATH=…` to `~/.openhands/.env` on WSL.
4. Run the rebuild flow per
   `/Users/bigsms/notes/openhandapp/POCKETHANDS_DEPLOY_RUNBOOK.md` §2.5
   (drop overlay → `docker build` → bump systemd image tag → restart).
5. Hit `POST /api/v1/push/device-tokens/test` from the phone and confirm
   a push arrives.

If anything fails partway, the dispatcher degrades to a no-op when the
JSON is missing or invalid (PRD §2.4) — chat keeps working while you
debug.

---

## Prerequisites

- The Ralph branch `ralph/20260524-203610` (or whatever lands on `main`)
  is merged. All 25 boxes in `.ralph/tracker.md` are checked.
- You can `ssh` into the Windows host and drop into WSL as `claude`
  using the cheat sheet in `AGENTS.md` ("Server connection cheat sheet").
- You own the Firebase project **`pockethands-app`** (project number
  `336721542364`) — same project the Flutter client already targets via
  `pockethands/lib/services/firebase_push_notification_service.dart`.
- The Flutter client is signed in on the phone, has called
  `POST /api/v1/push/device-tokens` at least once (it does this
  automatically after sign-in), and the device row exists in the
  server's `device_tokens` table.

---

## Step 1 — Generate the Firebase service-account JSON (3 min)

In a browser on your Mac:

1. Open <https://console.firebase.google.com/project/pockethands-app/settings/serviceaccounts/adminsdk>.
2. Tab **Service accounts** → click **Generate new private key** →
   confirm **Generate key**.
3. A file like `pockethands-app-firebase-adminsdk-<hash>-<id>.json` is
   downloaded to `~/Downloads/`. **Do NOT** commit it, paste it into
   chat, or copy it anywhere that syncs to a cloud drive.

The JSON must contain at minimum the keys `project_id`, `private_key`,
and `client_email` — the overlay's `config.py` validates these at
service startup (T-FCM-S4). If validation fails the dispatcher logs
`FCM not configured — pushes disabled` once and continues as no-op.

---

## Step 2 — Copy the JSON onto WSL (2 min)

From the Mac (replace the glob with the actual filename if more than
one matches):

```bash
scp ~/Downloads/pockethands-app-firebase-adminsdk-*.json \
    claude@oh.jeltechsolutions.com:/home/claude/.openhands/serviceAccountKey.json
ssh claude@oh.jeltechsolutions.com \
    'chmod 600 /home/claude/.openhands/serviceAccountKey.json && \
     ls -la /home/claude/.openhands/serviceAccountKey.json'
```

Expected `ls` output: `-rw------- 1 claude claude … serviceAccountKey.json`.
If the perms are anything else, re-run the `chmod 600` line — the
service account is a credential.

After the copy succeeds, **shred the file on the Mac**:

```bash
rm -P ~/Downloads/pockethands-app-firebase-adminsdk-*.json
```

(Don't rely on Trash — `rm -P` overwrites first.)

---

## Step 3 — Wire the env var on WSL (1 min)

`ssh` into WSL as `claude`, then:

```bash
echo 'FIREBASE_SERVICE_ACCOUNT_JSON_PATH=/home/claude/.openhands/serviceAccountKey.json' \
    >> ~/.openhands/.env
chmod 600 ~/.openhands/.env
grep '^FIREBASE_SERVICE_ACCOUNT_JSON_PATH=' ~/.openhands/.env
```

The `grep` should print exactly one line. If you see two, you appended
twice — open the file, delete the duplicate.

Optional: also set `POCKETHANDS_FCM_DB_PATH` if you want the SQLite
`device_tokens` DB somewhere other than the default
`~/.openhands/push.db` (T-FCM-S4 — the default works fine; only change
this if `~/.openhands/` is space-constrained).

---

## Step 4 — Rebuild the OpenHands image with the overlay (5 min)

Follow `/Users/bigsms/notes/openhandapp/POCKETHANDS_DEPLOY_RUNBOOK.md`
§2.5 verbatim — that's the canonical rebuild flow. The short version:

```bash
# On WSL as claude:
cd /home/claude/openhands-build/current/openhands-upstream

# Apply the FCM app.py overlay (T-FCM-S22, idempotent — safe to rerun).
python3 .pockethands-patches/v0/tool/apply_push_overlay.py \
    --target openhands/server/app.py \
    --patch .pockethands-patches/v0/openhands/server/app.py.patch

# Rebuild — bump the image tag so systemd picks up the new layer.
docker build \
    -f Dockerfile.pockethands \
    --build-arg UPSTREAM_IMAGE=upstream-openhands:e3d9abf \
    --build-arg OPENHANDS_BUILD_VERSION=e3d9abf-patches-fcm-v1 \
    -t pockethands-openhands:e3d9abf-patches-fcm-v1 \
    .

# Point the systemd unit at the new tag.
sed -i 's|pockethands-openhands:[a-z0-9-]*|pockethands-openhands:e3d9abf-patches-fcm-v1|' \
    /home/claude/.config/systemd/user/openhands-app.service
systemctl --user daemon-reload
systemctl --user restart openhands-app
sleep 15
systemctl --user is-active openhands-app      # expect: active
journalctl --user -u openhands-app -n 60 --no-pager | grep -iE 'fcm|push|error'
```

What you're looking for in the journal:

- No stack traces around the FCM imports.
- Either no FCM log lines at all (silent = healthy) **or** a single
  startup line confirming the push router + hooks registered. The exact
  surface the hook bound to (see push/README.md §b) varies by upstream
  version.

If the build fails, **leave the systemd unit pointing at the previous
working tag** — the FCM overlay is additive, the rest of the server
runs fine without it. Capture the failing `docker build` output for
debugging; do not flip back-and-forth between tags.

---

## Step 5 — Verify with the /test endpoint (2 min)

You need a JWT for an account that has registered a device token. The
simplest path: sign in on the phone, then on WSL pull the most recent
JWT out of the OpenHands logs OR mint one via the OAuth callback flow
(`/auth/github/login?redirect=oh://x` — same as the smoke tests in
master runbook §3).

From any shell with the JWT in `$JWT`:

```bash
curl -X POST https://oh.jeltechsolutions.com/api/v1/push/device-tokens/test \
     -H "Authorization: Bearer $JWT" \
     -H 'Content-Type: application/json' -d '{}'
# Expect: HTTP 200, body roughly
#   {"ok": true, "fcm_enabled": true, "sends": N, "test_conversation_id": "..."}
```

- `fcm_enabled: true` and `sends >= 1` → success. Phone should buzz
  within ~5 s.
- `fcm_enabled: false` → env var is unset, the JSON path is wrong, or
  the JSON failed `config.py` validation. Re-check steps 2–4 and tail
  `journalctl --user -u openhands-app -n 100` for the warn-once line.
- `sends: 0` with `fcm_enabled: true` → the user has no device tokens
  registered. Open the app, sign in, wait ~2 s, retry.
- HTTP 401 → JWT is missing/invalid/expired. Mint a new one.

If a push lands but the phone shows the wrong title/body or doesn't
route to the right conversation, the **payload contract** is the
issue — re-check `pockethands/lib/services/firebase_push_notification_service.dart`
`decodeRemoteMessage()` against the dispatcher's `data` block (the
T-FCM-S20 contract test pins these together).

---

## Disable / rollback

Removing FCM is one line + a restart:

```bash
# On WSL as claude:
sed -i '/^FIREBASE_SERVICE_ACCOUNT_JSON_PATH=/d' ~/.openhands/.env
systemctl --user restart openhands-app
```

The dispatcher logs `FCM not configured — pushes disabled` once and
degrades to no-op (PRD §2.4). Routes stay mounted (idempotent registration
calls become harmless) and chat is unaffected. To fully strip the
overlay, redeploy the previous image tag — the patch is additive and
the device-tokens table is the only DB change (drop it manually if you
care; otherwise it sits empty).

To rotate the service-account key (Firebase Console → revoke + regenerate),
repeat steps 1–3 with the new file overwriting the old, then
`systemctl --user restart openhands-app`. No image rebuild needed —
the file is read at request time, not bake time.

---

## Troubleshooting cheat sheet

| Symptom | Most likely cause | Where to look |
|---|---|---|
| `fcm_enabled: false` in `/test` response | env var unset or JSON failed validation | `journalctl … | grep FCM` for the warn-once line |
| 401 on `/test` | JWT missing or expired | re-mint via `/auth/github/login` |
| `sends: 0` with `fcm_enabled: true` | no device tokens registered for this user | sign in on the phone, confirm a row in `~/.openhands/push.db` (`sqlite3 push.db 'select * from device_tokens'`) |
| Push lands but phone ignores it | payload contract drift | diff `dispatcher.py`'s `data` keys against `firebase_push_notification_service.dart` `decodeRemoteMessage()` |
| FCM returns 5xx repeatedly | upstream FCM outage | dispatcher retries 3× exponential (1s/2s/4s) then logs and gives up; status page <https://status.firebase.google.com/> |
| Same push fires twice on the phone | topic + direct fan-out hit the same device | expected; FCM dedups client-side within its window (PRD §2.2). Harmless. |

Container logs: `journalctl --user -u openhands-app -f` (follow).
DB inspect: `sqlite3 ~/.openhands/push.db '.schema device_tokens'`.
