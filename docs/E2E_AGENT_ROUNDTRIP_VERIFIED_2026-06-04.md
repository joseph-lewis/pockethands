---
tags: [project-doc, pockethands, e2e, agent, fcm, verification]
date: 2026-06-04
status: complete
---
# E2E Agent Round-Trip Verified — Real Chat, File Edit, Git Push, FCM

## Summary
Proved end-to-end that the PocketHands/OpenHands agent actually works: a real
chat prompt drives the LLM to **create a file, commit it, and push it to a
live GitHub remote**, entirely server-side (no client attached), and a
completion FCM push fires to the user's registered devices. Also fixed two
push deep-link bugs found along the way (no-back-button trap + test-push
phantom chat).

## What was verified (E2E, against the live WSL server)
1. **JWT auth path** — minted a valid `github_oauth` JWT in-container
   (`_mint_jwt`, HS256, `sub=github:42229769`) and confirmed `/api/v1/...`
   accepts it (web-client/config 200, app-conversations reachable).
2. **Sandbox warmup pipeline** — `POST /api/v1/app-conversations/stream-start`
   streamed the full lifecycle to READY:
   `WORKING → WAITING_FOR_SANDBOX → PREPARING_REPOSITORY → RUNNING_SETUP_SCRIPT
   → SETTING_UP_GIT_HOOKS → IMPORTING_AGENT_CONFIG → SETTING_UP_SKILLS →
   STARTING_CONVERSATION → READY`. Client-minted UUID was honored.
3. **Agent actually responds + acts** — model `openai/cp/claude-opus-4-7` via
   the AI2 bridge (`https://ai2.jeltechsolutions.com/v1`), reasoning_effort
   high. The agent emitted real `thought` blocks, 5 `ActionEvent`→
   `ObservationEvent` pairs, then a final `MessageEvent` with **Markdown**
   (bullets + fenced code).
4. **File edit + git push (ground truth on GitHub)** — the agent:
   - `file_editor create` → `GOCODE_E2E_TEST.md`
   - `git add` + status
   - hit "Author identity unknown", **self-corrected** (set git identity), committed `ee08963`
   - `git push origin HEAD` → new branch on `joseph-lewis/gocode-sync`
   - Verified with `git ls-remote` (`ee08963…` on
     `refs/heads/openhands-workspace-34Lgn62XPaUi4bnsxZ4sBJ`) AND
     `gh api .../contents/GOCODE_E2E_TEST.md` (content matches exactly).
5. **Background processing** — the entire run completed with **no app/client
   attached** (the whole test was server-side curl). This IS the "close the
   app, server keeps working" guarantee.
6. **FCM completion push** — fired a real    `finished` push via the app's
   `PushDispatcher` wire-up; `fcm_enabled: True`, `SENT: 2`. One stale token
   (from a prior install) 404'd (benign — FCM prunes dead tokens).

## The one open gap — on-device FCM display needs login
The emulator was reinstalled fresh during this session (storage pressure), so
it is **logged out**. FCM device-token registration is tied to sign-in
(`FcmLifecycleCoordinator.onSignedIn`), so the *currently-installed* app
instance has not registered its token yet. The push therefore delivered to
the *previous* install's token (now gone) and showed "No notifications" on the
current emulator. To close the loop: log in on the emulator → its token
registers → re-fire the push → it appears in the tray. The server side is
fully proven (`SENT: 2`, `fcm_enabled: True`).

This is the same "FCM tied to login" property the user flagged earlier. Note a
cold-start race fix already landed (`app.dart` eagerly calls `onSignedIn()` if
already signed in), so a logged-in user registers their token on boot.

## Push deep-link bugs fixed this session
### 1. No-back-button trap (commit `00dd2ce`)
`PushNotificationListener._onPush` routed every deep-link via
`router.goNamed(...)`, which go_router treats as `go` (full stack REPLACE).
Tapping a push opened a chat/dashboard with **no back button**, and device
back **exited the app** (empty stack). Fix: `_deepLinkPush()` does
`goNamed(home)` then `pushNamed(target)` so the target sits on top of Home —
real back button, back returns Home. Applied to chat / ralph-dashboard /
ide-chat branches.

### 2. Test-push phantom chat (commit `11d1a46`)
The server test push mints `pockethands-fcm-test-<uuid>` (kind=finished, no
`source`). Tapping it fell into the default chat branch and opened a phantom
"No messages yet" chat. Fix: `isSyntheticConversationId()` matches the
`pockethands-fcm-test-` + legacy `gocode-notify-` prefixes; `_onPush` now
lands those Home, never a fake chat.

## Key Files
- `pockethands/lib/services/push_notification_service.dart` — `_deepLinkPush`,
  `isSyntheticConversationId`, guarded `_onPush`.
- `pockethands/test/push_notification_service_test.dart` — back-stack +
  synthetic-id tests.
- `pockethands/test/features/ide_chats/ide_chat_deep_link_test.dart` —
  `homeVisits` expectation updated 0→1.
- Server (read-only this session): `.pockethands-patches/v0/openhands/server/
  push/{routes.py,dispatcher.py,hooks.py}` — test-push + dispatcher wire-up.

## How to re-run the server-side E2E
1. Mint a JWT in-container with `_mint_jwt("github:<id>", login, "github", id)`.
2. `POST /api/v1/app-conversations/stream-start` with
   `{selected_repository, git_provider, conversation_id, initial_message:{role,
   content:[{type:text,text}], run:true}}`.
3. Poll `GET /api/v1/conversation/<id>/events/search?sort_order=TIMESTAMP&limit=100`
   (limit max = 100). Watch ActionEvent/ObservationEvent/MessageEvent +
   `execution_status: finished`.
4. Verify git push with `git ls-remote` / `gh api .../contents/<file>`.

## Dependencies / Side Effects
- Left a test branch `openhands-workspace-34Lgn62XPaUi4bnsxZ4sBJ` +
  `GOCODE_E2E_TEST.md` on `joseph-lewis/gocode-sync`. Safe to delete.
- The emulator is logged out after the reinstall — log in to resume in-app
  testing and to register its FCM token.

