---
tags: [project-doc, openhandapp, pockethands, firebase, fcm, android, push-notifications]
date: 2026-06-02
status: complete
---
# GoCode Firebase Project Setup

## Summary
Created Firebase project `gocode-4baf6` (display name: GoCode) under the STAKK Google account
(`admin@stakksoftware.com`) and connected it to the PocketHands Flutter app for Android FCM
push notifications. Configured the server-side service account on WSL.

## What Was Done

### 1. Firebase Project Created
- **Project ID:** `gocode-4baf6`
- **Display name:** GoCode
- **Account:** admin@stakksoftware.com (STAKK profile, Profile 19 in Chrome debug)
- **Google Analytics:** Enabled (Default Account for Firebase)
- **Gemini in Firebase:** Enabled
- **Billing plan:** Spark (free tier)
- **Created via:** agent-browser CLI on Chrome debug port 9222

### 2. Android App Registered
- **Package name:** `com.jeltechsolutions.pockethands`
- **App nickname:** GoCode Android
- **Firebase SDK:** Already configured in `pockethands/android/app/build.gradle.kts`
  (plugin `com.google.gms.google-services` already present)

### 3. google-services.json Downloaded
- Downloaded to `~/Downloads/google-services (2).json`
- Copied to `pockethands/android/app/google-services.json` (gitignored — contains project config)
- **Project ID in file:** `gocode-4baf6`
- **Project number:** 853530744470
- **Package:** `com.jeltechsolutions.pockethands`
- ⚠️ Previous `google-services.json` was linked to `pockethands-app` (not accessible under STAKK)
  — the new file replaces it.

### 4. Service Account JSON Generated
- **File:** `gocode-4baf6-firebase-adminsdk-fbsvc-51b5c601a7.json`
- **Client email:** `firebase-adminsdk-fbsvc@gocode-4baf6.iam.gserviceaccount.com`
- **Saved locally:** `~/.config/openhandapp/firebase-service-account.json` (chmod 600)
- **Deployed to WSL:** `/home/claude/.config/openhandapp/firebase-service-account.json` (chmod 600)

### 5. Server Configuration
Updated `~/.config/systemd/user/openhands-app.service.d/v22-env-passthrough.conf` (the
**drop-in file** that overrides ExecStart — NOT the base service file) to add:

```
-v /home/claude/.config/openhandapp/firebase-service-account.json:/run/secrets/firebase-sa.json:ro \
-e FIREBASE_SERVICE_ACCOUNT_JSON_PATH=/run/secrets/firebase-sa.json \
-e OPENHANDS_SANDBOX_REAPER_ENABLED=true \
-e OPENHANDS_SANDBOX_REAPER_IDLE_TTL_SEC=3600 \
-e OPENHANDS_SANDBOX_REAPER_INTERVAL_SEC=300 \
```

Also added `FIREBASE_SERVICE_ACCOUNT_JSON_PATH` to `~/openhands-app.env`.

Reloaded and restarted the service. Verified `FIREBASE_SERVICE_ACCOUNT_JSON_PATH` is set inside
the running container and `/run/secrets/firebase-sa.json` is accessible.

### 6. FCM Status
Firebase Cloud Messaging is **active** — enabled automatically at project creation. No separate
activation step needed. FCM console visible at:
`https://console.firebase.google.com/project/gocode-4baf6/messaging`

## Key Files

| File | Location | Purpose |
|---|---|---|
| `google-services.json` | `pockethands/android/app/` (gitignored) | Android FCM config |
| `firebase-service-account.json` | `~/.config/openhandapp/` on Mac + WSL | Server FCM auth |
| `v22-env-passthrough.conf` | `~/.config/systemd/user/openhands-app.service.d/` on WSL | Passes Firebase env to Docker |
| `build.gradle.kts` | `pockethands/android/app/` | Already has google-services plugin |

## Architecture / Design Decisions

- **STAKK account** used (admin@stakksoftware.com) — not the personal Joseph account.
- **Package name** is `com.jeltechsolutions.pockethands` — this is the existing Flutter app's
  package ID. The app is named "GoCode" but the package hasn't been renamed yet.
- **Service file gotcha:** The systemd ExecStart is defined in a **drop-in file**
  (`v22-env-passthrough.conf`), NOT in the base `openhands-app.service`. Any future changes to
  the docker run command must be made in the drop-in file, not the base service file.
- **systemd ExecStart length limit:** The base service's multi-line ExecStart hit a systemd
  truncation limit (~2048 chars), which is why the drop-in pattern exists. When adding new env
  vars, always edit the drop-in.

## What Still Needs to Be Done (Manual Steps)

1. **iOS APNs:** No Apple Developer account yet — iOS push notifications blocked until an
   Apple Developer account is created and an APNs `.p8` Auth Key is uploaded to Firebase.
2. **WSL overlay-patch rebuild (runbook §2.5):** The current running image (v42) is the latest.
   No rebuild needed unless FCM-specific code changes are required.
3. **npm publish @gocode/notify:** Publish the GoCode notification helper package.
4. **On-device E2E test:** The full 9-step test matrix for push notifications.

## Testing / Verification

```bash
# Verify service account is in container
docker exec openhands-app env | grep FIREBASE
# Expected: FIREBASE_SERVICE_ACCOUNT_JSON_PATH=/run/secrets/firebase-sa.json

docker exec openhands-app python3 -c "
import json; d=json.load(open('/run/secrets/firebase-sa.json'))
print('project_id:', d['project_id'])
"
# Expected: project_id: gocode-4baf6
```

## Dependencies / Side Effects

- **Previous google-services.json** was linked to `pockethands-app` (separate Firebase project,
  not accessible under STAKK). Replaced with `gocode-4baf6`.
- The `OPENHANDS_SANDBOX_REAPER_*` env vars were also added to the drop-in at the same time.
- `openhands-app.service` base file was also updated (to use wrapper script) but the drop-in
  takes precedence — the base file's ExecStart is effectively ignored.
