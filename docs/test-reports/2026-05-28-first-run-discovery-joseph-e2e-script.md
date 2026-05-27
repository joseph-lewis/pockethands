# Manual E2E Script — First-Run Identity & Discovery

> **Status:** `[DEFERRED — Joseph runs E2E]`. Ralph does NOT execute this
> script (no emulator taps / OAuth sign-in / ADB per the standing E2E policy).
> Joseph runs it on his emulator after Ralph ships T-FR-1..T-FR-5.
>
> **Date authored:** 2026-05-28 · **PRD:** `docs/POCKETHANDS_FIRST_RUN_AND_DISCOVERY.md`
> **Implementation note:** `docs/FIRST_RUN_AND_DISCOVERY.md`
> **Device under test:** `emulator-5554`, package `com.jeltechsolutions.pockethands`.

## Prerequisites

- Emulator booted; PocketHands debug APK installed (`flutter install` or `flutter run`).
- A reachable OpenHands server (Tailscale up) the app is pointed at.
- A GitHub login that is in `OPENHANDS_ALLOWED_GITHUB_LOGINS`.

## Step 1 — Clean first run lands on /onboarding (AC-1)

1. `adb shell pm clear com.jeltechsolutions.pockethands`
2. Cold-launch the app.
3. **Expect:** the onboarding wizard, NOT a half-functional empty Home.
   - ❏ Pass ❏ Fail — notes: __________

## Step 2 — Empty Home now has a CTA (AC-2)

1. Complete onboarding (sign in with the allowed GitHub login).
2. Land on Home with no chats yet.
3. **Expect:** a primary **"Browse projects"** button (folder icon) plus the
   single-sentence subtitle *"Tap below to pick a Git repo and start a
   conversation."* — not just text.
   - ❏ Pass ❏ Fail — notes: __________

## Step 3 — CTA routes to Projects (AC-2)

1. Tap **"Browse projects"**.
2. **Expect:** the Project List screen (`ProjectListScreen`).
   - ❏ Pass ❏ Fail — notes: __________

## Step 4 — Stale JWT is caught at boot → /onboarding (AC-1, AC-5)

1. Force-stop the app.
2. Simulate a stale JWT: edit the secure-storage account row to a ~90-day-old
   fake/expired JWT (or revoke the real one server-side).
3. Cold-launch the app on a **healthy network**.
4. **Expect:** the boot-time validator gets a definitive 401/403, signs the
   user out, and lands them back on `/onboarding` — they never see the empty
   Home.
   - ❏ Pass ❏ Fail — notes: __________

## Step 5 — Network blip does NOT sign out (AC-5 race-safety)

1. Sign in normally, confirm Home.
2. Force-stop, then take the OpenHands server offline (Tailscale down, or stop
   the server) so `/api/v1/web-client/config` times out / refuses connection.
3. Cold-launch the app.
4. **Expect:** the user stays signed in (row kept) and the existing **offline
   banner** shows — they are NOT bounced to `/onboarding`.
   - ❏ Pass ❏ Fail — notes: __________

## Step 6 — Linked Providers "Sign in again" on stale session (AC-3)

1. With a stale/expired JWT (as in Step 4) but before the boot validator
   clears it (or via a server that returns 401 on the providers call), open
   **Settings → Linked Providers**.
2. **Expect:** a lock icon, title *"Your session has expired."*, and a primary
   **"Sign in again"** button. Tapping it signs out and routes to sign-in.
   - ❏ Pass ❏ Fail — notes: __________

## Sign-off

- Tester: __________  Date: __________
- Overall: ❏ All pass ❏ Issues filed: __________
