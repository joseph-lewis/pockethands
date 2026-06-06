---
tags: [project-doc, openhandapp, gocode, notifications, push, fcm, android, ios, priority, prd]
date: 2026-06-06
status: planned
issue: "Push notifications only arrive when the phone is UNLOCKED (deferred while locked/Doze)"
owner_note: "Author backend Python overlays on the Mac (in git), deploy to WSL (AGENTS.md rule 1). Commit before any Ralph op (rule 5)."
---

# PocketHands — High-Priority Push Delivery PRD (notifications only arrive when phone unlocked)

> **Origin (verbatim user ask).** "I notice my notifications are only coming
> through when I unlock the phone? Why aren't they coming through with my phone
> locked? (I haven't run the latest version yet but I don't think we touched this
> issue yet.)"
>
> **Author convention.** Each task (T-P1 … T-Pn) is independently shippable, has a
> concrete verification step, and is ordered so the push pipeline is never left
> broken. The fix is almost entirely in ONE function (`build_payload` in the
> server overlay `dispatcher.py`) plus a matching Android notification channel on
> the Flutter side. No new endpoints, no schema changes.

---

## 1. Problem statement

The user receives GoCode/PocketHands push notifications **only after unlocking
the phone** — never while the screen is locked or the device is idle. This is
the classic symptom of **normal-priority FCM messages being deferred by Android
Doze / App Standby** (and, on iOS, by APNs delaying a low-priority alert while
the device is locked). The notifications ARE being delivered — just queued by
the OS until the next "device active" window (which a screen-unlock triggers).

### Root cause (audited 2026-06-06)

The server builds every FCM HTTP v1 message in
`build_payload()` —
`.pockethands-patches/v0/openhands/server/push/dispatcher.py:430`. The message
it produces today contains:

- `data` (string-only routing block) ✅
- `notification` (`title` + `body`) ✅ — only when title/body set
- `android.notification.sound = "gocode_notify"` ✅
- `apns.payload.aps.sound = "gocode_notify.caf"` ✅

…but it sets **NO priority anywhere**:

- **Android:** there is **no `android.priority: "high"`** and **no
  `android.notification.channel_id`**. FCM therefore defaults the message to
  **`NORMAL` priority**, which Android is free to **defer under Doze / App
  Standby** until the next maintenance window or until the user wakes the device.
  Without a `channel_id` pointing at a **high-importance** channel, even a
  delivered notification won't break through as a heads-up banner on a locked
  screen (Android 8+ derives interruptiveness from the channel, not the payload).
- **iOS (APNs):** there is **no `apns.headers."apns-priority": "10"`** and **no
  `apns.headers."apns-push-type": "alert"`**. A missing/low `apns-priority`
  lets APNs throttle/delay delivery while the device is locked; a missing
  `apns-push-type` is increasingly rejected/penalised by APNs for alert pushes.

The transport layer (`fcm_client.py`) POSTs the message dict **verbatim** to FCM
HTTP v1 — it adds nothing — so the entire fix lives in `build_payload`.

### Why the foreground path already works

`lib/services/foreground_push_presenter.dart` creates a high-importance Android
channel `gocode_foreground_alerts_v2` (`kForegroundChannelId`, `Importance.high`)
and draws its own heads-up banner via `flutter_local_notifications`. But that
path **only runs when the app is foregrounded** (`FirebaseMessaging.onMessage`).
When the phone is **locked / app backgrounded / app killed**, the OS renders the
FCM `notification` block directly — and that path is exactly the one missing
priority + a high-importance channel. So the user sees notifications fine when
the app is open, and "only on unlock" otherwise — matching the report.

---

## 2. Current architecture — ground truth (real file:line refs)

The implementer MUST work against these exact locations.

### 2.1 Server — payload construction (the fix site)
- `.pockethands-patches/v0/openhands/server/push/dispatcher.py`
  - `build_payload(...)` — line **430**. Builds the `message` dict. The
    `android` + `apns` blocks are added at lines **504–509** (sound only). This
    is where `android.priority`, `android.notification.channel_id`,
    `apns.headers`, and the iOS `aps` alert/content fields must be added.
  - `send_for_event(...)` — line **584**. Calls `build_payload` twice (topic leg
    + per-token leg). No change needed here; both legs inherit the fix.
- `.pockethands-patches/v0/openhands/server/push/fcm_client.py`
  - `send(...)` POSTs the dict verbatim to `FCM_V1_ENDPOINT_TEMPLATE`
    (line 36). No change needed.
- Tests: `.pockethands-patches/v0/tests/push/test_payload_contract.py`,
  `test_dispatcher_sound.py`, `test_dispatcher_direct_send.py` — the new
  priority/channel assertions slot in alongside the existing sound assertions.

### 2.2 Flutter — Android high-importance channel for the BACKGROUND path
- `pockethands/lib/services/foreground_push_presenter.dart`
  - `kForegroundChannelId = 'gocode_foreground_alerts_v2'` (line 59),
    `Importance.high`, created in `_doInitialize()` (~line 153). This channel
    exists for FOREGROUND banners only.
  - **Gap:** the OS-rendered BACKGROUND notification needs a high-importance
    channel that is **created at app startup** (so it exists before any push
    arrives) and whose id the **server names** in
    `android.notification.channel_id`. The server and client MUST agree on the
    exact channel id string (single source of truth — see §4 risk #1).
- `pockethands/android/app/src/main/AndroidManifest.xml`
  - Already has `POST_NOTIFICATIONS`. May optionally declare a
    `default_notification_channel_id` meta-data (see T-P3) so FCM has a fallback
    channel even before Dart runs.

### 2.3 The wire contract the Flutter decoder reads
- `pockethands/lib/services/firebase_push_notification_service.dart`
  - `decodeRemoteMessage` reads `data.{conversation_id,kind,title,body,...}`.
    Priority/channel live in the `android`/`apns` envelope, NOT in `data`, so the
    decoder is **unaffected** — no Flutter decode changes required (regression-safe).

---

## 3. Tasks (ordered, independently shippable)

### T-P1 — Server: stamp Android high priority + channel id on every push

**File:** `.pockethands-patches/v0/openhands/server/push/dispatcher.py`,
inside `build_payload`, in the block that currently only sets the sound
(lines ~504–509).

Add (alongside the existing `sound` lines, inside the `notification`-present
branch so a pure data-only push is unaffected):

```python
android = message.setdefault("android", {})
# HIGH delivery priority so Android does NOT defer the push under Doze /
# App Standby (root cause: NORMAL-priority pushes were queued until the
# screen unlocked). Valid HTTP-v1 values are "NORMAL" | "HIGH".
android["priority"] = "HIGH"
android_notif = android.setdefault("notification", {})
android_notif["sound"] = "gocode_notify"          # existing
# Route to a high-importance channel the Flutter client creates at startup
# (foreground_push_presenter). Without this, Android 8+ renders the push on
# the low-importance default channel and it never breaks through on lock.
android_notif["channel_id"] = ANDROID_PUSH_CHANNEL_ID
```

Define a module-level constant at the top of `dispatcher.py` (single source of
truth, mirrored on the client):

```python
# MUST match the Android channel id the Flutter client creates at startup
# (foreground_push_presenter.dart: kBackgroundPushChannelId). A high-importance
# channel is what lets a backgrounded/locked phone draw a heads-up banner.
ANDROID_PUSH_CHANNEL_ID = "gocode_push_high_v1"
```

**Verify:** `test_payload_contract.py` (or a new `test_dispatcher_priority.py`)
asserts that for a push WITH title/body, `message["android"]["priority"] ==
"HIGH"` and `message["android"]["notification"]["channel_id"] ==
"gocode_push_high_v1"`; and that a data-only push (title=None, body=None) gets
NEITHER block (no regression to the existing data-only contract).

### T-P2 — Server: stamp APNs high priority + push-type + content fields (iOS)

**Same file/branch.** Augment the existing `apns` block (lines ~507–509):

```python
apns = message.setdefault("apns", {})
# apns-priority 10 = deliver immediately (5 = throttle-eligible). apns-push-type
# "alert" is REQUIRED by APNs for user-visible alerts and avoids delivery
# penalties. Both ride apns.headers (HTTP/2 headers, NOT inside aps).
apns_headers = apns.setdefault("headers", {})
apns_headers["apns-priority"] = "10"
apns_headers["apns-push-type"] = "alert"
aps = apns.setdefault("payload", {}).setdefault("aps", {})
aps["sound"] = "gocode_notify.caf"   # existing
# Make the alert wake a locked screen reliably. mutable-content is harmless
# and lets a future Notification Service Extension enrich the alert.
aps["mutable-content"] = 1
```

**Verify:** assert `message["apns"]["headers"]["apns-priority"] == "10"`,
`...["apns-push-type"] == "alert"`, and the existing `aps.sound` is preserved.
Data-only push (no title/body): no `apns` block.

### T-P3 — Flutter: create the high-importance BACKGROUND push channel at startup

**File:** `pockethands/lib/services/foreground_push_presenter.dart`.

Add a second channel constant + creation alongside the existing
`kForegroundChannelId`:

```dart
/// Channel the SERVER names in android.notification.channel_id for
/// OS-rendered (background / locked / cold-start) pushes. MUST equal the
/// server constant ANDROID_PUSH_CHANNEL_ID in dispatcher.py.
const String kBackgroundPushChannelId = 'gocode_push_high_v1';
```

In `_doInitialize()` (next to the existing `createNotificationChannel` call),
create it with `Importance.high` (or `max`), `playSound: true`, and the branded
sound (`kBrandedSoundRawResource`) so the locked-screen banner matches the
foreground one. Creating it at startup guarantees it exists before the first
push arrives.

Optionally add a manifest fallback so FCM has a channel even before Dart runs:
`pockethands/android/app/src/main/AndroidManifest.xml` (inside `<application>`):

```xml
<meta-data
    android:name="com.google.firebase.messaging.default_notification_channel_id"
    android:value="gocode_push_high_v1" />
```

**Verify:** `flutter test` (existing `foreground_push_presenter_test.dart`
extended to assert the new constant + that the background channel is created
with `Importance.high`). Manual: build APK, lock phone, fire a test push via
Settings → Notify → "Send test notification", confirm it lands on the lock
screen within seconds.

### T-P4 — Rebuild + deploy the server overlay, regression-check the pipeline

The Python change is an **overlay** baked into the Docker image at build time
(AGENTS.md rule 1 / deploy runbook §2.5). After T-P1/T-P2:

1. Commit the overlay edit on the Mac (rule 1 + rule 5 — commit BEFORE any Ralph
   op or branch switch).
2. Rebuild + redeploy the OpenHands image to WSL per
   `POCKETHANDS_FCM_DEPLOYMENT_RUNBOOK.md`.
3. Confirm via host-diagnostics that FCM is configured (`fcm_status`) so the new
   payload actually goes out (an enabled-but-dark deploy would silently no-op —
   see `_warn_unconfigured_once`).

**Verify (end-to-end, the real acceptance test):**
- Lock the phone (screen off). Trigger a real agent `finished` event (or hit
  `POST /api/v1/push/device-tokens/test`).
- The notification must appear on the **locked** screen within a few seconds —
  NOT only after unlocking. This is the single pass/fail the user reported.
- Repeat for a Ralph `ralph_question` / `loop_halted` kind to confirm all kinds
  inherit the priority (they all flow through `build_payload`).

---

## 4. Risks & mitigations

1. **Channel-id drift between server and client.** If `dispatcher.py`'s
   `ANDROID_PUSH_CHANNEL_ID` and the Flutter `kBackgroundPushChannelId` ever
   diverge, Android falls back to the low-importance default channel and the bug
   silently returns. *Mitigation:* both are documented as "MUST match"; the
   string `gocode_push_high_v1` is the single source of truth. Consider a code
   comment cross-reference in both files (done in the snippets above).

2. **Existing channel can't be upgraded in place.** Android caches channel
   importance at first creation; changing importance later is ignored for an
   already-created channel. Using a NEW channel id (`..._high_v1`, not reusing
   the foreground channel) sidesteps this — a fresh id always gets the requested
   importance.

3. **Data-only pushes must stay priority-free where intended.** The new blocks
   ride INSIDE the `notification`-present branch, so a pure data push (no
   title/body) is unchanged. Tests assert this explicitly (T-P1/T-P2).

4. **iOS not yet shipped.** Per FCM_FIREBASE_SETUP.md the project is Android-first
   (no APNs key uploaded yet). T-P2 is still correct to add now (harmless on a
   pure-Android fleet, ready when iOS lands), but the iOS lock-screen E2E in T-P4
   can only be verified once an APNs auth key is uploaded to Firebase.

5. **Doze whitelisting is NOT required.** HIGH-priority FCM is explicitly allowed
   to wake the app from Doze for a short window — this is the supported path and
   does not need battery-optimisation exemptions or a foreground service.

---

## 5. Non-goals (v1)
- Per-kind priority (e.g. `finished` low, `awaiting_input` high). v1 makes ALL
  kinds high — the user wants every notification to break through when locked.
- Battery-optimisation-exemption prompts / foreground service. Not needed for
  HIGH-priority FCM (risk #5).
- Reworking the foreground presenter. It already works; this PRD only adds the
  BACKGROUND/locked channel + payload priority.
- Web push. Lock-screen delivery semantics are Android/iOS only.

## 6. Acceptance summary (one line)
A push fired while the phone is **locked** appears on the lock screen within a
few seconds (high-priority, high-importance channel) — instead of being deferred
until the user unlocks — with no regression to foreground banners, deep-linking,
source labels, emoji titles, the branded sound, or cross-source dedup.
