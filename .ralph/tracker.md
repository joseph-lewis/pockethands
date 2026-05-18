# Ralph Tracker — Acceptance Checklist

> The loop picks the FIRST unchecked box every iteration. Order matters.
> Each item must be **independently verifiable** — passing tests + lint should be possible per task.
> The loop only checks a box when ALL guardrails pass for that task.

## Tasks

<!-- TASKS_START -->
- [x] Install Docker in WSL, get OpenHands container running on `:3000`
- [x] Verify web UI loads via SSH tunnel
- [x] Configure AI2 as the LLM provider, create 3 profiles (opus, sonnet, haiku)
- [x] Run a single chat end-to-end via the web UI on a small public repo
- [x] systemd user service installed and surviving a reboot
- [x] nginx + DNS + cert for `oh.jeltechsolutions.com`
- [x] **Apply the GitHub OAuth patch (§5.3) — `GitHubOAuthUserAuth` provider + `/auth/github/login` + callback + allow-list check**
- [x] **Create the GitHub OAuth App, set env vars (`GITHUB_OAUTH_CLIENT_ID/SECRET`, `OPENHANDS_JWT_SECRET`, `OPENHANDS_ALLOWED_GITHUB_LOGINS`, `OPENHANDS_AUTH_STRATEGY=github_oauth`) in the systemd unit**
- [x] **Verify two-user isolation manually:** sign in as me in browser A, my brother (or a second test GitHub account) in browser B, confirm browser A's `/api/v1/app-conversations/search` returns only my chats and `/git/repositories/search` returns only my repos, and the same for browser B. Confirm `~/.openhands-state/users/github:<id1>/` and `users/github:<id2>/` are distinct directories on disk.
- [x] **Verify allow-list rejection:** sign in with a third GitHub account NOT in `OPENHANDS_ALLOWED_GITHUB_LOGINS` → 403 with the expected error body, no JWT issued, no user dir created.
- [x] Reach `https://oh.jeltechsolutions.com` from the phone over Tailscale, sign in via GitHub OAuth, run a chat
<!-- M1 (tasks 1–11) completed out-of-band by human operator on the WSL host; authorized by oracle answer Q-20260518T114438Z-server-ops-tasks.md. The Flutter loop begins at M2. -->
- [x] `flutter create pockethands`
- [x] Riverpod, go_router, dio set up
- [x] `flutter_web_auth_2` + deep-link scheme `oh://` registered (iOS Info.plist, Android intent-filter)
- [x] Onboarding wizard steps 1-3 (welcome → base URL → "Sign in with GitHub" OAuth flow per §7.8)
- [x] Multi-account storage in `flutter_secure_storage` keyed by `account.<github_user_id>`; active-account pointer
- [x] Auth interceptor on dio that attaches active account's JWT, handles 401 by routing back to sign-in
- [x] HomeScreen empty state with server pill + active-account avatar in the app bar
- [x] Manually verify on the phone: sign in as me, see my repos via `/git/repositories/search`; sign out, sign in as my brother, see his repos; sign back out and in as me, see my chats from before the switch (and not his)
- [x] ProjectListScreen pulling `/git/repositories/search`
- [x] ProjectDetailScreen with chat list (`/app-conversations/search?sandbox_id__eq=...`)
- [x] ChatScreen rendering messages from `/conversation/{id}/events/search` (poll every 2s while open)
- [x] Markdown rendering, code blocks, basic message UI
- [x] NewChatScreen → POST `/app-conversations` with `stream-start` for the progress UI
- [x] Composer with plain text send + `/send-message`
- [x] Status pills wired to `agent_state_change` events
- [x] Optimistic UI: user bubble appears instantly, then reconciles with the server event
- [x] ActiveRunsScreen with polled list of running conversations
- [x] Background polling isolate (lightweight, only when there's a running chat)
- [x] Pending-messages queue UI (composer detects busy state, queues via `/pending-messages`)
- [x] Model badge in chat app bar → bottom sheet → `switch_profile`
- [x] Pause/Resume sandbox actions in overflow menu
- [x] LLM Profiles tab: list/create/edit/delete/activate, fully working
- [x] System prompt tab (after applying server patch §5.1)
- [x] Rules tab — Global side (after applying server patch §5.2)
- [x] Rules tab — Project side (read-only via `/app-conversations/{id}/skills`)
- [x] MCP tab — Global side
- [x] + button → image picker → image inline in chat (uses `ImageContent` part)
- [x] + button → file picker → file uploaded to sandbox + path inserted as chip
- [x] Clipboard image paste in the composer (see §7.8)
- [x] Share-sheet target for images (see §7.8)
- [x] `@` autocomplete with pagination + ignore patterns + cache invalidation (see §7.8)
- [x] Mic button with cancel-on-swipe + lock-to-hands-free gestures (see §7.8)
- [x] FCM integration for push when agent finishes / errors / needs input
- [x] Server-side: add a `Stop`-event hook in OpenHands that calls FCM (small patch)
- [x] App icon + splash
- [ ] Theme toggle (System / Light / Dark) in Settings → Server (see §7.8)
- [ ] 4-step first-run onboarding wizard replacing bare ServerConfigScreen (see §7.8)
- [ ] TestFlight / sideload build for personal install
<!-- TASKS_END -->

## When all boxes are checked

The loop will:
1. Run a final full-suite test + lint pass.
2. Commit a "ralph: all tasks complete" message.
3. Write a summary to `.ralph/SUMMARY.md` with stats.
4. Exit cleanly. The driver sees zero unchecked tasks and stops spawning iters.
