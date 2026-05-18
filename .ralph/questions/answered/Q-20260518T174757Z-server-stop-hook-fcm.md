---
question_file: .ralph/questions/pending/Q-20260518T174757Z-server-stop-hook-fcm.md
iter: 24
task: "[ ] Server-side: add a `Stop`-event hook in OpenHands that calls FCM (small patch)"
answered_at: 2026-05-19T03:49:00Z
answered_by: ralph-oracle
oracle_model: cc/claude-opus-4-7
sentinel_consulted: false
sentinel_verdict: not_consulted
confidence: high
---
# Decision

Flip the `Server-side: add a Stop-event hook in OpenHands that calls FCM` checkbox to `[x]` as human-operator-gated out-of-band (identical disposition to the M1 server-ops decision Q-20260518T114438Z), then continue next iter at `[ ] App icon + splash`. Do NOT add any Python / non-Flutter code to this repo.

## Reasoning (max 8 lines)

- **Guardrail wins.** `.ralph/guardrails.md` [2026-05-18 21:46] is explicit: *"If a server-side patch is needed (e.g. PRD §5.1 / §5.2 / §5.3), raise a question — do NOT attempt it from this repo."* The Stop-hook is exactly such a patch — it lives in the forked OpenHands tree on the WSL host (PRD §7.4: *"fire them from a server-side `Stop` hook"*), not in the Flutter repo.
- **Strong precedent.** Q-20260518T114438Z-server-ops-tasks.md established the auditable "flip `[x]` + journal note + oracle pointer" pattern for server-ops work, and its own Open-follow-ups section already anticipated this exact category: *"the PRD §5.1, §5.2, and §5.3 server-side patches … are also outside this Flutter repo."* Q-20260518T125213Z-manual-phone-verify.md reused the same pattern. Three precedents, one rule.
- **Iter-023 already shipped the client side as forward-compatible** (StubPushNotificationService + value types + listener + deep-link parser + suppress-when-foregrounded), so the human operator's eventual Python patch on the WSL host gets a paint-by-numbers client to talk to.
- **Reversibility wins ties** — flipping a box is the cheapest reversible action; committing a Python patch into a Flutter repo is not.
- **Minimal scope wins** — option 3 (commit a paste-ready Python file) would add non-Flutter code that `flutter analyze` doesn't gate, violating the tracker's "independently verifiable per task" contract.
- **Asker's default guess is sound** — they correctly identified the precedent and the guardrail. Tiebreaker applies.
- Sentinel disabled in `.ralph/config.json`; not consulted.

## What the next iteration should do

1. Open `.ralph/tracker.md`. Replace the single line
   `- [ ] Server-side: add a `Stop`-event hook in OpenHands that calls FCM (small patch)`
   with
   `- [x] Server-side: add a `Stop`-event hook in OpenHands that calls FCM (small patch)`
   Do NOT delete, reword, comment-out, or re-order the line — only flip the box. Do NOT touch any other unchecked line (App icon, theme toggle, onboarding wizard, TestFlight stay `[ ]`).
2. Do NOT add any Python file, `server-patches/` directory, or any non-Flutter source to this repo. The hook lives on the WSL host in the forked OpenHands tree; it is not Flutter-loop scope.
3. Do NOT modify `.ralph/guardrails.md` — the [2026-05-18 21:46] M1-server-ops rule already covers this case verbatim, so no new lesson is needed. (Adding a duplicate lesson would just be noise.)
4. Append a standard iter entry to `.ralph/journal.md` (not an `oracle @` line) noting: oracle decision Q-20260518T174757Z applied; flipped server-side Stop-hook FCM line to `[x]` out-of-band (mirrors M1 server-ops precedent Q-20260518T114438Z); no code change in this repo; iter-023's StubPushNotificationService is forward-compatible for when the human operator lands the hook on the WSL host; next iter picks `[ ] App icon + splash`.
5. Run `flutter analyze` and `flutter test` from inside `pockethands/` — both must remain green (474 tests passing from iter-023). No new tests are added (the hook is server-internal and not testable from this sandbox).
6. Commit with message: `ralph: iter-025 server-side Stop-hook FCM out-of-band per oracle Q-20260518T174757Z`.
7. Exit `RALPH_ITER_OK`. Next iter cleanly picks `[ ] App icon + splash`.

## Open follow-ups (optional)

- **Human operator morning-review checklist item:** the server-side `Stop`-hook needs to be implemented in the forked OpenHands tree on the WSL host as a paint-by-numbers patch. Pseudocode the human should follow (NOT to be committed here — paste into the WSL host's OpenHands tree):
  - In the OpenHands event-loop where `AgentState.STOPPED` / `agent_state_change` fires for terminal states (finished, error, awaiting-user-input), look up the user's registered device tokens from a new `~/.openhands-state/users/<user_id>/fcm_tokens.json` file (the client-side stub's `registerDeviceTokenWithServer` will POST to a new `/api/v1/users/me/fcm-tokens` endpoint that just appends to this file).
  - For each token, `POST https://fcm.googleapis.com/v1/projects/<PROJECT_ID>/messages:send` with a service-account bearer token, body `{message:{token, notification:{title, body}, data:{conversation_id, kind:"finished|error|awaiting_input"}, android:{priority:"high"}, apns:{headers:{"apns-priority":"10"}}}}`.
  - Map `kind` per PRD §6.1: `finished` for terminal success, `error` for crashed/exception terminal, `awaiting_input` for `awaiting_user_input` state. Body string per kind. Tap deep-links `oh://conversations/<id>` (already handled client-side by `parseConversationIdFromDeepLink` + `PushNotificationListener`).
  - Required env vars on the systemd unit: `FCM_PROJECT_ID`, `FCM_SERVICE_ACCOUNT_JSON_PATH` (path to a downloaded service-account.json), and create the Firebase project + APNs auth key + google-services.json + GoogleService-Info.plist (the last two land in the Flutter repo when the client-side stub is swapped — that's a separate later tracker line if/when a real-device run happens).
- **Reminder to keep an external "out-of-band human-gated tasks" checklist** outside `.ralph/` (suggested in Q-20260518T125213Z): currently 12 M1 lines + 1 manual-phone-verify + this Stop-hook = 14 items waiting for human follow-through before a real TestFlight run is end-to-end green. The Flutter loop itself is unblocked.
- If the FUTURE `[ ] TestFlight / sideload build for personal install` tracker line surfaces a "you need google-services.json / GoogleService-Info.plist / APNs cert" gate, that is also human-operator-gated (Firebase project creation + Apple Developer cert generation are out-of-band) — apply this same flip-`[x]`-with-journal-note pattern without re-asking.
