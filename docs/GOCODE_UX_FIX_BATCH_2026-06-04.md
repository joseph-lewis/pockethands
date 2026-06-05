---
tags: [project-doc, openhandapp, gocode, ux, bug-fix, prd, tracking]
date: 2026-06-04
status: in-progress
---

# GoCode — UX Fix Batch (2026-06-04)

> Living tracking doc for the 19 issues the user raised on 2026-06-04 after a
> hands-on phone QA pass. We fix these **one at a time, one prompt at a time,
> NOT via Ralph.** Each issue has: the user's verbatim ask (summarised),
> verified ground truth from the current code, root cause, and the planned fix.
> After each fix lands I report "done" and wait for the user to say proceed.

---

## 0. META — "Did Ralph lose / revert my work?" (the big question)

**Short answer: almost nothing was lost to git. The real causes were three
different things, none of which is "Ralph destroyed committed work":**

1. **All 55 `ralph/*` branches ARE merged into `main`.** `git branch --merged main`
   shows every one as merged. Nothing is stranded on an un-merged branch. HEAD =
   `9139f95`.
2. **The thing you remember as "we fixed the new-chat page / warmup" was a PRD
   that was only PARTIALLY executed — not reverted.** Concretely:
   - The **Warm-Sandbox Fast-Chat-Start PRD** (`d5e6ca9 docs: add warm-sandbox…PRD`)
     had **two deliverables: (A)** the warm pool + optimistic background-warmup UI
     (§1–§11), and **(B)** a Ralph-mode orange theming pass (§12). The archived
     run's `tracker.md` contains **ONLY Deliverable B's 7 tasks (all done)**.
     **Deliverable A was never turned into tracker tasks and never ran** — there
     are zero warm-pool overlay files in `.pockethands-patches/` and zero
     implementation commits. So "background warmup while typing" (issue 8) was
     *scoped but never built*. Not lost — never executed.
   - The **rich new-chat page** (issue 7): commit `60aa254` first built a
     611-line `new_chat_screen.dart`, then `bbcb62a` (a human-authored fix on
     2026-06-01) deliberately **kept it as the simple 2-field form** while fixing
     the 422 + boot-resilience. There was never a committed "rich new-chat that
     reused the full chat UI"; the current simple form is the only version that
     ever shipped.
3. **The queue-repop bug WAS real and IS fixed.** `docs/RALPH_QUEUE_REPOP_BUG_FIX.md`
   (2026-05-25) documents a real incident where a completed PRD got re-popped and
   ran 12 pointless verify-iters. The fix (queue state machine: pending→active→
   completed/failed + archive-before-clobber guard `b5ce5ee` + safety net) is
   in place. The earlier lost-work post-mortems (FCM 2026-05-22) were about
   **uncommitted** working-tree state being stashed/popped — the AGENTS.md rule
   "commit before you walk away" exists because of those. Committed work was
   never the casualty.

**Net: the features you "remember working" mostly exist** (Autopilot rename +
auto-route DID land; project settings DID land; pending-message queue DID land).
The ones that feel missing are either (a) never-built PRD halves (warm-sandbox
background UI), (b) deliberately-simple versions (new-chat form), or (c) wired
in code but **not reachable** because a callback was never passed (Autopilot
dashboard stream/report buttons). Details per-issue below.

**Did the root issue get fixed?** Yes — the queue-repop state-machine fix is
live, and `6fa06aa` stopped tracking `.ralph/.homer` loop state so loops can no
longer clobber each other's queue files in git. The remaining risk is the
documented one: **uncommitted** edits during a Ralph stash/pop. We are not
running Ralph for this batch, so that risk doesn't apply here.

---

## Live emulator testing log

Testing is done on a running Android 14 emulator (`emulator-5554`, app
`com.jeltechsolutions.pockethands`, server `oh.jeltechsolutions.com`, account
`@jlewi142`). Marionette MCP is not connected this session, so verification uses
`adb exec-out screencap` + `uiautomator dump` (taps via `adb shell input tap`).
Debug build via `flutter build apk --debug` + `flutter run`.

- **Issues 1-3 (2026-06-04): ALL PASS, live-verified.**
  - #1 banner: renders as the new soft rounded card ("Get notified on your
    phone" / tonal "Connect an agent" / × dismiss). Tapping × hides it. ✓
  - #2 recents: "Recent chats (25)" shows exactly 3 rows + "Show 22 more";
    Projects ("joseph-lewis/pockethands" + 2 more) visible without scrolling. ✓
  - #3 icon: each chat row trailing is just the chevron; tapping a row opens the
    Chat screen (verified `Chat d2321…`), not the Autopilot dashboard. ✓
  - Incidental: log shows `[Firebase] init failed, falling back to stub:
    [core/duplicate-app]` → confirms issue #18 root cause (stub push service).

## Issue tracker (status: ☐ todo · ◐ in progress · ☑ done)

### ☑ 1. Notification banner looks clunky / out of place — DONE (2026-06-04)
**Fix landed:** `notify_home_affordance.dart` `NotifyHomeSetupCard` rebuilt from a
raw full-bleed `MaterialBanner` (hard divider, cramped 0-bottom padding) into a
soft rounded inline card: tinted `primaryContainer` surface, icon in a tinted
circle, "Get notified on your phone" title + muted subtitle, a tonal "Connect an
agent" CTA, and a × dismiss (session-scoped via `notifyHomeSetupDismissedProvider`).
Whole card is tappable. All keys preserved; +1 dismiss test; 7/7 tests pass.

**Refinement landed (2026-06-04, batch refinement):** per user feedback the copy
was reframed around connecting a *desktop IDE* (not an LLM "agent"):
- Title → **"Get phone alerts from your IDE"**.
- Body → *"Link your computer's coding tool (Cursor, Claude Code, OpenCode…) and
  know the moment a run on your desk finishes, errors, or needs you — free."*
  (clarifies *what* finishes and *where* — the user's main work computer).
- CTA → **"Connect my IDE"**.
- **Dismiss is now persistent + capped.** The old session-only
  `notifyHomeSetupDismissedProvider` (`StateProvider<bool>`) was replaced by a
  `shared_preferences`-backed `NotifyHomeSetupDismissController` /
  `notifyHomeSetupDismissProvider` (`StateNotifierProvider`). Each × tap hides
  the card for the session AND bumps a persisted lifetime counter; once the
  counter reaches `kNotifyHomeSetupMaxDismissals` (**3**) the card never shows
  again on this install. Because each dismiss hides it for the whole session,
  reaching 3 naturally spans ≥3 sessions ("3 dismissals across 3 sessions").
  Store is provider-injected (`notifyHomeSetupDismissStoreProvider`) with an
  `InMemoryNotifyHomeSetupDismissStore` for tests. 9/9 tests pass (added
  permanent-hide + below-cap cases; NoSplash theme dodges the pre-existing
  `ink_sparkle.frag` shader mismatch under FakeAsync).

<details><summary>original notes</summary>
- **Ask:** the "Get a phone notification when your AI agent finishes…" banner on
  Home looks out of place; make it look better.
- **Ground truth:** `features/onboarding/first_sign_in_banner.dart` (or the home
  "connect agent" banner) renders on Home. It's a full-width card with an icon,
  3 lines of copy, and a "Set up" action.
- **Fix plan:** restyle as a softer, dismissible inline card matching the app
  theme (rounded, muted surface, single-line + chevron, or a slimmer pill).
  Make it dismissible and only show when no agent is connected.
</details>

### ☑ 2. Recent chats expanded by default — DONE (2026-06-04)
**Fix landed:** lowered `kHomeRecentsCollapsedCount` 5 → 3 in
`home_recents_expanded.dart` (the single source of truth for both the slice and
the "Show N more" math), so Projects sit above the fold. Default was already
collapsed (`false`); your phone screenshot showing it expanded was a stale
persisted `home.recents_expanded=true` pref / older build — code default is
correct. Updated `home_recents_collapsible_test.dart` to reference the constant
instead of hard-coding 5; 8/8 tests pass, analyze clean.

> Note: if your phone still shows it expanded after this build, it's the
> persisted `home.recents_expanded=true` from a prior manual expand — tap the
> chevron to collapse once and it'll stick.

<details><summary>original notes</summary>
- **Ask:** show ~3 (you said 3, code currently uses 5) most recent collapsed by
  default with a "Show more"; so Projects are visible without scrolling.
- **Ground truth:** `home_recents_expanded.dart` ALREADY defaults collapsed
  (`load() → false`) and caps at `kHomeRecentsCollapsedCount = 5`. Your phone
  screenshot shows expanded → **the build on your phone is behind `main`, OR the
  persisted pref `home.recents_expanded` got set true.**
- **Fix plan:** change collapsed count 5 → 3, verify default-collapsed, and make
  sure the toggle persists. Confirm Projects section is reachable without scroll.
</details>

### ☑ 3. Quick-select dashboard icon on chat cell — DONE (2026-06-04)
**Fix landed:** removed the per-row `IconButton(Icons.dashboard_customize_outlined)`
("Autopilot dashboard" quick-select) from `_RecentChatRow` in `home_body.dart`.
The trailing is now just the chevron; tapping the row opens the chat (unchanged
`onTap`). `RalphDashboardScreen` import stays (still used by the status tile).
No tests referenced the removed key. 16/16 home tests pass, analyze clean.

<details><summary>original notes</summary>
- **Ask:** remove the little grid/dashboard icon on each home chat cell; tapping
  the cell should just open the chat.
- **Ground truth:** `home_body.dart` `_RecentChatRow` trailing row has
  `IconButton(Icons.dashboard_customize_outlined …)` → opens RalphDashboardScreen
  (only on HOME recent rows). The whole row already opens the chat.
- **Fix plan:** remove that IconButton from the row trailing (keep only the
  chevron). The Autopilot dashboard becomes reachable per issue 4/6 instead.
</details>

### ☑ 4. Autopilot dashboard — used for normal chats too? hide when idle — DONE (2026-06-04)
- **Ask:** is `RalphDashboardScreen` for autopilot only or all chats? It looks
  strange when nothing's running. Prefer: only surface it (as a top-right circle
  icon in the chat) when an Autopilot/Ralph loop is actually running; open it as
  a DIALOG over the chat, not a new page; hide/de-emphasise when idle.
- **Ground truth:** `RalphDashboardScreen` is a full page (route
  `/ralph/dashboard/:projectId`) reached from home row icon + chat overflow. It's
  used for Ralph/Autopilot loops (iter/tracker/runtime), not normal turn chats.
- **Fix shipped:** new `autopilot_appbar_action.dart` — `AutopilotAppBarAction`
  is a circular Autopilot pill (`Icons.smart_toy_outlined`) added to the chat
  AppBar actions. It watches the existing `autopilotLoopActiveProvider` (same
  signal that drives the orange Ralph theme) and renders `SizedBox.shrink()` when
  no loop is live — so it only appears while a loop runs. Tapping it opens the
  dashboard via `showAutopilotDashboardDialog` (a `Dialog.fullscreen` layered
  over the chat) with a top-right close button; the chat stays mounted underneath.
- **Verified:** live on emulator-5554 (chat with no loop → no pill, confirmed);
  widget tests `autopilot_appbar_action_test.dart` (pill hidden when inactive,
  shown when active). Sentinel `pass`.

### ☑ 5. Autopilot live-stream + progress-report screens "not wired up" — DONE (2026-06-04)
- **Ask:** the dashboard's "Stream live" and "View report" buttons just show an
  error snackbar.
- **Ground truth (confirmed):** `RalphStreamScreen` and `RalphProgressScreen`
  EXIST and are registered in `app.dart`, BUT `RalphDashboardScreen` only
  navigates via injected callbacks `onStreamLive` / `onViewReport`, and the route
  builder in `app.dart:500` constructs the dashboard with **all callbacks null**,
  so `_navOrToast` falls through to "The Autopilot <x> screen is not wired up yet."
- **Fix shipped:** `app.dart` dashboard route builder now passes real
  `onStreamLive` / `onViewReport` / `onOpenQueue` callbacks that
  `context.pushNamed(...)` the (already-registered) stream/progress/queue
  screens. The same callbacks are wired into the chat-pill dialog entry point
  (`autopilot_appbar_action.dart`), where they pop the dialog first then push
  (the dialog is an opaque route above go_router's navigator, so pushing without
  dismissing would render behind it).
- **Verified:** existing `ralph_dashboard_screen_test.dart` "Stream live / View
  report buttons fire their callbacks" passes; `flutter analyze` clean; Sentinel
  `pass` (the original null-callback regression was caught + fixed mid-review).

### ☑ 6. Autopilot dashboard too hard to reach — make it a chat-head dialog — DONE (2026-06-04)
- **Ask:** it's buried (overflow menu). Make it a chat-head-style icon in the
  chat page that opens a full-page DIALOG (not a route), easy to close and resume.
- **Ground truth:** currently only in the chat overflow `…` menu and the home row
  icon. No persistent affordance.
- **Fix shipped (merged with #4):** removed the always-visible "Autopilot
  dashboard" row from the chat overflow `…` menu (and its `openRalphDashboard`
  enum/handler); the dashboard is now reached via the loop-gated AppBar pill that
  opens the fullscreen dialog (see #4).
- **Verified:** live on emulator-5554 — overflow menu now shows only Pause
  sandbox · Resume sandbox · View rules (no "Autopilot dashboard" row).

### ☑ DONE 7. New Chat page reverted to a basic form
> **DONE 2026-06-04** (bundled with #8 + #9 as the "new-chat overhaul"). The
> new-chat launcher now opens the **real ChatScreen** (full composer: text +
> voice/STT mic + attachments + send; project rules/settings reachable from the
> chat AppBar overflow) instead of a 2-field form. Commits `0605f56`, `50eeb45`,
> `9251e95`. Live-tested on emulator end-to-end (message sent, conversation
> persisted with auto-title "Repo Overview Inquiry"). See "Session update — 2026-06-04
> PM2 (new-chat overhaul)" at the end of this doc.

- **Ask:** make new-chat reuse the normal chat page — auto default branch, change
  project settings/rules before chatting, voice/STT, photos+attachments on first
  message. We had a PRD for this and it worked once then reverted.
- **Ground truth:** NOT reverted — the rich version was never committed. `60aa254`
  built the 611-line progress form; `bbcb62a` (human, 2026-06-01) kept the simple
  2-field form. `new_chat_screen.dart` is a 4-phase state machine
  (idle→form, streaming/ready→progress). Branch is a free-text field; no
  voice/photo/rules on first message; chat UI only appears after sandbox READY.
- **Fix plan (bigger):** rebuild new-chat to mount the real chat composer (voice
  via `mic_button_controller.dart`, attachments via `file_upload_service.dart`),
  default-branch auto-resolved, project settings/rules reachable, and start the
  sandbox lazily on first send (ties into #8). This is the largest single item;
  may be split into sub-steps when we get to it.

### ☑ DONE 8. Warmup should happen in background while typing
> **DONE 2026-06-04** (client optimistic half). The client now pre-mints the
> conversation UUID and fires stream-start in the BACKGROUND the moment the
> launcher opens; the user types/picks-branch while the sandbox boots. A
> non-blocking inline "Warming up your sandbox…" / "Sandbox ready" pill replaces
> the old full-screen `_Progress` page. The first message is held and flushed on
> READY (`_handoffFlushed` guard). Live-verified: SSE stream progressed
> WAITING_FOR_SANDBOX→…→READY in ~28s while on the launcher. The server-side warm
> POOL remains a deferred larger effort (not needed for the felt speed win).

- **Ask:** boot the sandbox in the background as the user types the first message;
  only show "Waiting on warmup sandbox container" if they hit send while it's
  still booting. We had a PRD for this.
- **Ground truth (key finding):** the Warm-Sandbox PRD's **Deliverable A (warm
  pool + optimistic background-warmup UI, §1–§11) was NEVER executed** — only
  Deliverable B (orange theming) ran. Current warmup is a BLOCKING full-screen
  `_Progress` page with retry/backoff. No background warmup, no warm pool overlay.
  **Not reverted — never built.**
- **Fix plan:** client-side optimistic open (open chat immediately, kick off
  stream-start in the background, hold the first message and flush on READY, show
  a "warming up" inline state only if send is attempted before ready). The
  server-side warm POOL is a larger separate effort we can defer; the client
  optimistic-UI half delivers most of the felt speed. Ties into #7.

### ☑ DONE 9. "current" branch button on new chat does nothing
> **DONE 2026-06-04**. The new-chat launcher has a real branch picker chip
> (`showNewChatBranchPicker` → `_NewChatBranchPickerSheet`, reusing
> `gitBranchesServiceProvider`). The repo default branch is auto-resolved + the
> chip shows the branch name + ellipsis (no more "current"). **Bonus bug found+fixed:**
> `/git/branches/search` was returning HTTP 422 because the server declares
> `query` as a REQUIRED param and the client omitted it on an empty query —
> fixed in `git_branches_service.dart` to always send `query` (benefits the
> in-chat `ChatBranchChip` too). The branch-chip null-fix in `chat_branch_chip.dart`
> belongs to a separate concurrent session (NOT committed here).

- **Ask:** tapping the branch button should list all project branches to choose
  from; show the branch name (e.g. "main") not "current", with ellipsis if long.
- **Ground truth:** on the NEW-CHAT screen the branch is a plain `TextField`
  (no picker). The `ChatBranchChip` (on the CHAT screen) DOES list branches via
  `/git/branches/search` — but only when auto-push is ON; when OFF it deep-links
  to Notify settings. Also there's an uncommitted local fix in
  `chat_branch_chip.dart` switching `Navigator.pushNamed` → `context.pushNamed`
  (go_router) to stop a null-check crash.
- **Fix plan:** give new-chat a real branch picker (reuse `_BranchPickerSheet`),
  default-select the repo default branch, label with the branch name + ellipsis.
  Decouple the chip's branch-listing from the auto-push gate. Commit the existing
  branch-chip null-fix.

### ☑ 10. Remove Pause/Resume sandbox from chat actions — DONE (2026-06-04)
- **Ask:** the chat `…` menu has "Pause sandbox" / "Resume sandbox" — remove them;
  stopping should be via the stop button.
- **Ground truth:** `chat_screen.dart` overflow menu had Pause/Resume sandbox
  items (called sandbox pause/unpause endpoints). There IS a stop control for the
  running agent separately, and idle sandboxes are reaped server-side.
- **Resolution:**
  - Removed the two `PopupMenuItem`s (`chat-overflow-pause`, `chat-overflow-resume`)
    and the divider from `ChatOverflowMenu` in `chat_screen.dart`. The menu now
    shows **only "View rules"**.
  - Simplified `_runAction` to the read-only `viewRules` navigation (the
    pause/resume menu branch is gone).
  - **Kept** `ChatOverflowController.pause()/resume()` intact — they still back the
    inline **"Resume" SnackBar** that recovers from a server-paused-sandbox send
    error (`kPausedSandboxMessage`). That is a separate recovery affordance, not the
    manual menu item the user disliked.
  - Tests: `sandbox_actions_test.dart` — the menu-tap Pause/Resume tests were
    replaced with (a) a widget test asserting the menu shows "View rules" and NOT
    Pause/Resume, and (b) a `ChatOverflowController` controller-level group
    (lookup→pause/resume success, 409, booting, 5xx) that exercises the inline
    recovery path directly. All 25 pass. `flutter analyze` clean.
  - **Live-verified** on emulator-5554: opened a chat, tapped ⋮ → menu shows only
    "View rules"; no Pause/Resume rows.

### ☑ 11. Project Rules page is messy + Project Settings not reachable from chat — DONE (2026-06-04)
**Resolution:**
- **(a) Project Rules clearer** (`rules_project_screen.dart`): added a top
  read-only explainer card ("What the agent follows in this chat" — names are
  rule files, page is read-only, agent edits via PRs, tap Show preview to read);
  rewrote the section subtitles in plain language (dropped raw paths like
  `<repo>/.openhands/microagents/`); and made the noisy **"Other" (org/system)**
  group a **collapsible "System & org rules (N)"** section, **closed by default**
  ("Built-in rules the platform adds for every chat. Usually safe to ignore.").
- **(b) Project Settings reachable from chat** (`chat_screen.dart`): added a
  **"Project settings"** row to the chat overflow `…` menu
  (`ChatOverflowAction.projectSettings`, key `chat-overflow-project-settings`).
  It pushes `ProjectSettingsScreen` scoped to the chat's repo (via the same
  `repo`/`repoLabel` query-param contract the project-detail AppBar uses) — or
  the GLOBAL defaults scope when the chat has no repo. The menu now reads:
  Project settings · View rules.
- **Tests:** `rules_project_screen_test.dart` (explainer header present;
  "Other" collapsed-by-default + expands on tap; empty-repo copy updated);
  `sandbox_actions_test.dart` (menu now asserts "Project settings" + "View
  rules", still no Pause/Resume). 43 pass; analyze clean.
- **Live-verified** on emulator-5554: chat ⋮ → "Project settings" opens the
  repo-scoped settings (`joseph-lewis/gocode-sync`, "override the global
  defaults" banner); ⋮ → "View rules" shows the explainer + collapsed
  "System & org rules (43)" that expands on tap.

### (superseded) Issue 11 original notes
- **Ask:** the Project Rules page is disjointed, non-editable, full of jargon
  (add-javadoc, add-skill…). Make it clearer. Also Project Settings (default
  branch, auto-push, notify) should be reachable from the chat page, not just the
  project chat-list page. Was a queued PRD — did it land?
- **Ground truth:** `rules_project_screen.dart` is intentionally READ-ONLY (locks
  on every tile) and shows 3 groups: "In this repository", "From your global
  rules", "Other (org/system skills)". The jargon names are skill `name`s. Project
  Settings (`project_settings_screen.dart`) DID land and is rich (Models, Git
  publishing, Notify, Phone notifications) — reachable from project-detail AppBar
  (`Icons.tune_outlined`) and Settings hub, **but NOT from the chat screen**.
- **Fix plan:** (a) make Project Rules clearer — friendly group descriptions,
  explain read-only ("the agent edits these via PRs"), human-readable labels,
  hide/collapse the "Other" system noise; (b) add a "Project settings" entry to
  the chat overflow menu (or the new chat-AppBar affordance) routing to
  `ProjectSettingsScreen`.

### ☑ 12. "Run on Autopilot" feedback + auto-routing + toggle — DONE (2026-06-04)
**Resolution:** The auto-routing + manual override already existed and DO give
feedback when text is typed (drafting bubble → "Plan ready — building it
autonomously now" snackbar → orange chat theme once the loop is live). The real
defect was the **silent no-op**: tapping "Run on Autopilot" (+ sheet) or
long-pressing send with an **empty composer** did nothing.
- **`chat_screen.dart` `_startAutopilot`:** an empty composer now shows a clear
  toast — *"Type your request first, then tap Run on Autopilot — it turns your
  message into a plan and runs it autonomously."* — instead of returning false
  silently. (Live-verified on emulator-5554.)
- **`manual_autopilot_action.dart` + `chat_screen.dart`:** the + sheet
  "Run on Autopilot" row is now **loop-aware** — when a loop is already running
  for the chat it reads "Autopilot is running" and is disabled (so a tap can't
  kick off a second synthesize; the chat is already orange + the status strip
  shows progress). This is the practical "toggle"/state-awareness the user asked
  for without a risky armed-state rebuild.
- **Not built (deliberately, pending user input):** a persistent arm/disarm
  "Run on Autopilot ↔ Run on normal mode" composer toggle with an armed
  pre-send state — the current model runs immediately on tap. Auto-routing
  (high-confidence auto-fire + borderline suggestion chip) is unchanged and
  still fires.
- **Tests:** `manual_autopilot_action_test.dart` (loop-active row reads
  "Autopilot is running" + disabled). analyze clean.

### (superseded) Issue 12 original notes
- **Ask:** keep the manual "Run on Autopilot" option, but (a) auto-routing should
  still kick in for big/confident jobs (or ask the user when borderline); (b) the
  button gives no feedback — at least a toast / orange colour; (c) tapping again
  should toggle back to "Run on normal mode".
- **Ground truth:** the Unified-Chat PRD DID land — `autopilot_routing.dart`
  (heuristic+classify), `autopilot_suggestion_chip.dart` (borderline chip),
  `manual_autopilot_action.dart` (always-on manual override, `d6dbd9e`). So the
  auto-route logic exists. The "Run on Autopilot" entry in the `+` attachment
  sheet (image 10) may not be wired to the manual action / give no visible
  feedback.
- **Fix plan:** wire the `+`-sheet "Run on Autopilot" to `manual_autopilot_action`,
  add visible feedback (toast + orange composer theming already exists for Ralph
  mode), and make it a toggle ("Run on normal mode" when already armed). Verify
  the auto-route still fires for high-confidence big jobs and shows the chip for
  borderline ones.

### ◐ 13. Sent message stuck greyed / no AI response + model default + queueing
> **MAJOR ROOT CAUSE FOUND + FIXED (2026-06-04 PM, commit `956b5cb`).** The
> "no AI response in the chat window" symptom was NOT (only) a server wedge or a
> client reconcile race — it was that **the event parser dropped 100% of the
> server's events**, so chats showed "No messages yet" even when the agent had
> fully replied server-side. The real OpenHands server speaks the **v1 agent-SDK
> schema** (`kind:"MessageEvent"/"ActionEvent"/"ObservationEvent"`, author in
> `source`, text under `llm_message.content[]`), but `event.dart` only understood
> the legacy `kind:"message"` flat shape → every event became `unknown` → nothing
> renderable. Fixed the parser to accept both schemas. **Verified LIVE via
> Marionette** on emulator-5554: the "✅ E2E Test File Commit and Push" chat now
> renders the user prompt bubble + the agent's full Markdown reply (bullets,
> inline `code`, fenced code block, tappable PR hyperlink). See
> `docs/CHAT_EVENT_V1_SCHEMA_PARSER_FIX_2026-06-04.md`.
>
> **Still open under #13** (separate sub-prompts): (13a) persisted last-used model
> default; (13b) client-side send timeout → failed/retry so an optimistic bubble
> never sticks greyed forever; (13c) pending-message queue reorder/edit/real
> server-delete; (13d) verify/repair the Autopilot PRD queue screen. The core
> "talking to the agent works end-to-end in the app" acceptance is now MET.
- **Ask:** (a) new chat should default to my last-used/default model, not force a
  pick; (b) a sent "test" message shows greyed (stuck sending) and the AI never
  replies — find the bottleneck, test remotely, check logs; (c) chat queueing:
  queue multiple prompts, auto-send next when one finishes, reorder/edit/delete
  pending; (d) same for Ralph/Autopilot PRD queue. Confirm both exist + fix.
- **Ground truth:**
  - **Model:** `model_badge.dart` DOES default to the server's active profile (no
    forced reselect), but there's no persisted *last-used* cache (deferred to M6).
  - **Stuck-sending:** the optimistic bubble renders at 60% opacity and only
    clears when a 2s poll returns a server `role=user` event whose **trimmed text
    matches exactly**. If the server normalises the text, the agent errors, or
    polling halts (e.g. auth lapse), the bubble stays greyed forever. There's NO
    client timeout flipping it to failed/retry. The "no AI response" is likely a
    server-side first-turn wedge (there's a whole archived PRD:
    `.ralph-prd-openhands-agent-wedges-on-first-turn-silent-no-response`).
  - **Chat queue:** `pending_messages_service.dart` exists (enqueue when busy,
    max 10, 429 when full); a "Pending" bar renders queued bubbles; delete is
    **client-side only** (server may still deliver); **no reorder, no edit**.
  - **Autopilot/PRD queue:** the unified PRD references a queue screen with
    reorder + ETAs; need to verify the screen is wired.
- **Fix plan (investigate-first):** (1) reproduce the stuck-send + no-response by
  hitting the server directly (stream-start → send-message → poll events) and
  read `docker logs openhands-app` / host-diagnostics `journalctl_tail`; classify
  whether it's the first-turn wedge or a client reconcile bug. (2) Add a
  client-side send timeout → failed/retry state so a bubble never sticks. (3) Add
  persisted last-used model. (4) Add reorder + edit + real server-delete to the
  pending-messages queue; (5) verify/repair the Autopilot PRD queue screen
  (reorder/edit/delete). This issue likely splits into several prompts.

### ☐ 14. Offline caching / local-first architecture
- **Ask:** app should launch + work offline (after first launch): read old chats,
  view settings, navigate, queue chats — with the top-left status dot RED when
  offline. Cache everything (projects, chats, prompts+responses, settings, models)
  in local storage + memory, loaded on launch for speed. Pending prompts flush
  when connectivity returns (even briefly); heavy lifting stays on the WSL server.
  Navigation must be snappy.
- **Ground truth:** the app is currently online-first (Riverpod providers hit the
  server; `shared_preferences` used for small flags only). No comprehensive local
  cache / offline store. Status dot exists (green) top-left.
- **Partial step shipped early (2026-06-04, commit `6dc886a`):** the home screen
  now does a **silent background auto-refresh every 2 min** (invisible — keeps
  prior rows via `valueOrNull`/`hasValue`, swaps only when data changes) + an
  immediate refresh on app-resume. This fixes the "a finished chat never appeared
  until I pulled to refresh" complaint without waiting for the full cache layer.
- **Known related quick-win still open:** GitLab projects sometimes don't show on
  home until manually loaded — `homeLinkedProviderKinds` returns `['github']`
  while `linkedProvidersControllerProvider` is still loading, and the repo
  providers are `autoDispose.family` (re-fetch on dispose, no cache). Eager-load
  fix to fold in here.
- **Fix plan (large, multi-step):** introduce a local persistence layer
  (e.g. Drift/Isar/Hive) caching projects, conversations, events, settings,
  profiles; hydrate providers from cache on launch then revalidate online; wire
  the status dot to connectivity; make the pending-message queue durable so
  offline-queued prompts flush on reconnect. This is the biggest architectural
  item — will be broken into sub-PRDs when we reach it.

### ☐ 15. Consolidate the 3 GoCode Notify settings + per-project notify overlap
- **Ask:** Settings has 3 notify entries ("GoCode Notify", "Connect a coding
  agent", "Connected agents") — merge into one GoCode Notify page. Also the
  project-defaults page has "Notify Settings" + "Phone Notifications" — make sure
  these aren't duplicating the device-notify logic; centralise.
- **Ground truth:** the 3 hub entries are actually distinct: Notify settings
  (auto-push/stop-hook git notifications), Connect-agent (pairing funnel),
  Connected-agents (device list). Per-project: "Notify (auto-push/stop hook)" vs
  "Phone notifications" (`push.*` Firebase) — the code header explicitly says
  these are DISTINCT (dev-machine git stop-hook vs app-side phone pings).
- **Fix plan:** unify the 3 hub entries under one "GoCode Notify" screen with
  sub-sections (What gets notified, Quiet hours, Auto-push, Connected agents,
  Connect new agent). Clarify in UI that the project-level Notify (git stop-hook)
  and Phone notifications (FCM) are different layers, or merge their toggles under
  one per-project "Notifications" group with clear sub-headers.

### ☐ 16. Agent Config Sync: "Errors: 1", 0 rules/skills/mcp
- **Ask:** why "Errors: 1" (not shown) and 0 of everything, when my 100+ repos
  clearly have skills/rules/mcp? Why isn't anything syncing?
- **Ground truth:** the screen shows a REPLAYED past failed sync via
  `GET /agent-config/last-sync-status`. The 0-counts + 1-error are from a prior
  failed attempt — most likely a blank/invalid `repo_path` (the auto-derived path
  `/workspace/project/pockethands` may not exist for a freeform sandbox). A
  "Dismiss" clears the stale record. The sync only reads ONE cloned repo's
  `.cursor/`, `.claude/`, `.openhands/microagents/` — it is NOT a cross-repo
  scan of all 100 GitHub/GitLab projects (by design).
- **Fix plan:** (a) surface the actual error text (expand the Errors row); (b)
  fix the default `repo_path` resolution so it points at a real cloned repo; (c)
  clarify the UI copy that this imports from the CURRENT repo's configs, not all
  remote repos; (d) verify a real sync against `pockethands` imports its
  `.openhands/microagents/` rules.

### ☐ 17. MemPalace stale (not mined 2 days) + move Memory switch into Health
- **Ask:** MemPalace shows stale (last mine 2 days). I thought auto-mining when
  idle was set up (a Ralph loop). Did it revert? Also move the Memory switch from
  the Memory menu item INTO the Knowledge Store Health screen — it's one related
  setting.
- **Ground truth:** the app has NO client-side mining; mining is server/Mac-side.
  There are archived PRDs `.ralph-mempalace-per-user-auto-mine-deploy-verify` and
  `.ralph-pockethands-wire-mempalace-per-user-auto-mining-lifecycle`. Need to
  verify whether the server-side auto-mine lifecycle actually deployed or only
  the PRD/scaffold landed (parallel to the warm-sandbox half-execution pattern).
  The Memory toggle (`memory_screen.dart`) and Knowledge Health
  (`knowledge_health_screen.dart`) are separate screens today.
- **Fix plan:** (a) investigate the server-side auto-mine: is the cron/idle hook
  running on the Mac/WSL? Why 57h since last mine? Re-enable or re-deploy if
  reverted. (b) Move the `memoryEnabledSwitch` into the Knowledge Store Health
  screen as a single related control; collapse the separate Memory hub entry.

### ☐ 18. Push test always "not available on this device"
- **Ask:** test push everywhere returns "Push notifications are not available on
  this device." Is it because I need to log out/in to register the FCM key? Or a
  gap in the logic?
- **Ground truth (confirmed):** the message is hard-coded in
  `StubPushNotificationService.sendTestNotification`. The provider DEFAULTS to the
  stub and is only swapped for `FirebasePushNotificationService` in `main.dart`
  **if `Firebase.initializeApp()` succeeds**. So Firebase init is failing/not
  configured on your build (missing `google-services.json` / APNs), so the stub
  is active and no FCM token is ever registered.
- **Fix plan:** verify `google-services.json` is present + valid for the Android
  build, Firebase init succeeds (log it), the real service registers a device
  token on login, and the test endpoint `/push/device-tokens/test` works. If init
  fails, surface a clearer reason than the generic stub message. Logging
  out/in may re-register the token once the real service is active.

### ☐ 19. "Active runs" page == chat history? rename + restyle
- **Ask:** the Autopilot "Active runs" page looks like chat history — what's the
  difference vs home chat list? Rename to "Chats" if it's a dedicated page, and
  make it look much better (currently overlapping/messy/basic).
- **Ground truth:** `active_runs_screen.dart` is NOT chat history — it polls
  `/app-conversations/search?status__in=running,awaiting_user_input` every 5s, so
  it shows ONLY currently-running/awaiting conversations. It's the 3rd bottom-nav
  tab ("Autopilot"). The visual is basic (overlapping subtitle text per your
  screenshot 18).
- **Fix plan:** keep it as "Active runs" (it's genuinely different from history —
  live runs only) but restyle the rows (status dot, title, model/repo, relative
  time, clean spacing, no overlap), improve the empty state, and clarify the tab
  label/header so it's obviously "running now" vs "all chats" on Home.

---

## Lost-work ledger (for reference)

| Feature you remember | Reality | Action |
|---|---|---|
| Rich new-chat (reuse chat UI) | Never committed; simplified by `bbcb62a` | Rebuild (#7) |
| Background warmup | PRD Deliverable A never executed | Build client half (#8) |
| Autopilot rename + auto-route | **Landed** (`c416274`,`cc537b5`,`d6dbd9e`) | Wire feedback (#12) |
| Project settings screen | **Landed** (`ddb9e03`,`0a9ec41`) | Add chat entry point (#11) |
| Pending-message queue | **Landed** (partial: no reorder/edit) | Extend (#13) |
| Autopilot stream/report screens | Exist but callbacks never passed | Wire (#5) |
| MemPalace auto-mine | PRD exists; deploy unverified | Investigate (#17) |
| Queue-repop bug | Real, **fixed** 2026-05-25 | None — done |

> Process note: we work top-to-bottom, ONE issue per prompt, no Ralph. After each
> fix I update the matching `☐ → ☑` line here and reply "done".

---

## Added 2026-06-04 (issues 20-21) — total now 21 items

### ☐ 20. Project defaults → model rows should be pickers, group Autopilot, add Worker
- **Ask:** on the Project defaults page, the model rows (Default model, Default
  Autopilot Model, Autopilot oracle, Oracle prime, Sentinel review) currently
  open a free-text "Profile name" dialog (screenshot 1). Make them **dropdowns /
  a picker of the user's existing LLM profiles** (like the chat Model badge),
  defaulting to "Default LLM". Where is the **Oracle WORKER model**? Group the
  **Autopilot** models into a collapsible sub-section (4 rows: default Autopilot
  model, oracle, oracle prime, worker) so the list isn't so tall. Add clear (but
  not cluttered) copy explaining what Autopilot is and what each model does.
- **Ground truth:** `project_settings_screen.dart` `_ModelsGroup` has 5 rows that
  each open a free-text profile-name dialog (the "Default model — Enter an LLM
  profile name" sheet in screenshot 1). The chat `model_badge.dart` already has a
  proper profile picker bottom-sheet (lists `profiles`, stars the default) — we
  can reuse that pattern. Need to find the "worker"/oracle-prime model fields
  (`llm.*` keys) and confirm whether a Worker field exists server-side.
- **Fix plan:** (a) replace each free-text dialog with a profile-picker sheet
  (reuse the model-badge picker) listing the user's saved LLM profiles +
  "Inherit global default"; (b) add the missing **Worker** model row if the
  server field exists; (c) wrap the 4 Autopilot model rows in an
  `ExpansionTile`/collapsible "Autopilot models" sub-section with an explainer;
  (d) keep "Default model" + "Sentinel review" at top level.

### ☐ 21. Opt-out for Obsidian / MemPalace / Sentinel / Playwright / Marionette not discoverable
- **Ask:** Knowledge Store Health shows Obsidian + MemPalace as if forced-on,
  with no opt-out. A user shouldn't be FORCED into Sentinel / Obsidian /
  MemPalace / DBMCP / Playwright / Marionette — all are global defaults but must
  be opt-out-able anytime (DBMCP is off by default). "I asked Ralph to do this 2
  days ago — did Ralph lie?"
- **Ground truth (Ralph did NOT lie — the feature EXISTS):** `GlobalMcpsScreen`
  (`global_mcps_screen.dart`) is a full opt-in/opt-out screen for all six
  (Sentinel, Obsidian, MemPalace, DBMCP, Playwright, Marionette) with
  Install/Uninstall buttons, a §6.5 opt-out **confirmation dialog**
  (`mcp_optout_confirm_dialog.dart`), live status dots, and the framing "on by
  default — turn off any you don't need". The gate `kRecommendedMcpsEnabled` is
  **true**. The ONLY problem is **discoverability**: it's reached via a small ⭐
  "Browse recommended" icon in the AppBar of **"My MCP servers"** (route
  `/settings/mcp/recommended`, titled "Recommended MCPs") — not obvious as "the
  opt-out place", and nowhere near Knowledge Store Health or Project defaults.

- **NEW empirical finding (2026-06-04) — there IS a real bug underneath, but
  it's server-side, not the missing UI.** Investigated live: every catalog MCP
  shows **OFF** on `GlobalMcpsScreen` even though the PRD says all-on-by-default
  (except DBMCP). Queried the server (`~/.openhands/users/github:42229769/
  settings.json` on WSL): `agent_settings.mcp_opt_ins` is **`None`** for ALL
  users, including yours. Root cause: `mcp_opt_ins/default_seed.py`
  (`seed_default_opt_ins`) only runs on **first settings-file creation**
  (`FileSettingsStore.store` → `is_first_creation`). Every existing account's
  settings file predates that hook, and `migrate_part2.py` only **reverse-maps
  existing `mcp_config.servers` → opt-ins** (you had none), so it never seeded
  the default-on set. → Pre-existing users were never default-opted-in.
- **Why Knowledge Store Health still shows Obsidian/MemPalace "healthy":** that
  screen reads a DIFFERENT endpoint — `GET /api/v1/admin/knowledge-health` — which
  is a **server-side reachability check** of the Obsidian vault + MemPalace DB
  (does the *server* have them and can it reach them), NOT your per-user MCP
  opt-in. So the two screens measure unrelated things; nothing is "broken in the
  link", but the conceptual mismatch is exactly what confused the user. Worth a
  one-line clarification on the health screen ("server reachability, not your
  opt-in") and/or showing per-user opt-in status there too.
- **Server fix needed (overlay patch + redeploy, per AGENTS.md):** a one-time,
  idempotent backfill that re-seeds `default_opt_in_names()` for any existing
  user whose `mcp_opt_ins` is `None`/empty (so everyone lands on the
  all-on-except-DBMCP default). This is the actual "turn them on by default"
  fix; the Flutter discoverability work below is complementary.
- **Why it felt missing:** the screen is titled "Recommended MCPs" and hidden
  behind a star icon on another screen; from Knowledge Store Health / Project
  defaults there's no link to it at all. Ralph built the engine; the entry point
  is just buried.
- **Fix plan:** (a) add an obvious **opt-out affordance from Knowledge Store
  Health** — e.g. a "Manage / turn off" action on the Obsidian + MemPalace cards
  that deep-links to `GlobalMcpsScreen` (or inline toggles); (b) add a link from
  **Project defaults** and/or surface the opt-in screen more prominently in the
  Settings hub (rename/relabel so it reads as "Agents & integrations — turn any
  on/off"); (c) confirm Sentinel is in the same opt-out list (it is). No new
  engine needed — just make the existing opt-out reachable from where users look.

---

## GoNotify end-to-end install + FCM fix (2026-06-04, ☑ DONE + VERIFIED LIVE)

User asked to install GoNotify on the Mac, pair the emulator, install the
Cursor hook + MCP, and test FCM end-to-end — fixing + redeploying anything
broken. Done and verified live on `emulator-5554`. Three separate bugs found
and fixed:

1. **App showed the wrong npm package name (Flutter fix).**
   `connect_agent_screen.dart` built the on-screen one-liner as
   `npx @gocode/notify@latest …` — but `@gocode/notify` 404s on npm. The real
   published package is **`@trygocode/notify`** (the bare `@gocode` scope was
   unavailable). One-line fix. (The server `cli_hint` uses the bare
   `gocode-notify` binary form, which is fine once installed.)

2. **Android FCM never registered a device token (Flutter fix — the big one).**
   `main.dart::_initializeFirebase` called `Firebase.initializeApp(...)`, but on
   Android the native `google-services.json` **auto-initializes the `[DEFAULT]`
   app first**, so the Dart call threw `FirebaseException(code: 'duplicate-app')`.
   The old `on Exception` catch swallowed it and **fell back to the STUB push
   service** → no FCM token ever registered → "delivered to N devices" only ever
   hit the user's physical phone, never any fresh install. Fix: catch
   `FirebaseException` *before* `on Exception` and, on `duplicate-app`, **reuse
   the existing app and wire the REAL service**. Verified live: emulator went
   from "delivered to 1 device" (phone only) → **"delivered to 2 devices"**, the
   app logged `FLTFireMsgReceiver: broadcast received`, and the **GoCode
   notification rendered in the Android tray** when the app was backgrounded.
   (Foreground pushes are suppressed by design per PRD §9 — that's correct.)
   Also had to `pm grant … POST_NOTIFICATIONS` on the emulator (Android 13+).

3. **GoNotify hooks failed without a global install (package fix + redeploy).**
   In the `@trygocode/notify` repo, the Cursor `stop` hook and Claude
   `Stop`/`Notification`/`SubagentStop` hooks (and the Ralph/Homer snippet) ran
   a bare `gocode-notify send …`, which only resolves when the package is
   installed globally on `PATH`. After the documented `npx @trygocode/notify
   setup` flow the binary is NOT on PATH → every hook silently no-op'd under its
   `|| true` guard. Fix: hooks now run `npx -y @trygocode/notify send …`
   (matching the MCP entry's invocation form); merge/uninstall markers widened
   to `notify send` so they detect+replace both new and legacy bare-command
   hooks. Bumped to **0.1.2**, all 237 node tests pass, committed + pushed to
   `github.com/joseph-lewis/gocode-notify`, and **published to npm**. Verified
   end-to-end via the published `npx -y @trygocode/notify@0.1.2` (after clearing
   a stale npx cache): hook replaced cleanly (no dup, preserved user's
   `goal-stop.sh`), MCP entry added, and a real "Agent finished ✓" notification
   reached the emulator tray.

**Install state on this Mac after the session:** paired as `github:42229769`
(label "MacBook Pro — Cursor (e2e test)"), credentials at `~/.gocode/
credentials`; Cursor `~/.cursor/hooks.json` stop hook + `~/.cursor/mcp.json`
`gocode-notify` MCP + `~/.cursor/rules/gocode-notify.md` rule installed; Claude
Code equivalents written. OpenCode config writer is still a known stub (not yet
implemented). Minor non-blocking log: `FLTFireMsgService: no onBackgroundMessage
handler` — only affects data-only processing when the app is *killed*; since the
server sends a `notification:` block, the tray notification renders regardless.
A future enhancement could register a background handler + local-notifications
for richer killed-app behavior. (Also noticed but deferred: logcat warns
"Missing Default Notification Channel metadata in AndroidManifest" — a default
FCM channel could be declared; non-blocking, the OS uses a fallback.)

### Terminology sweep — "agent" → "device" / "IDE" (2026-06-04, ☑ DONE + VERIFIED LIVE)

User feedback: across the Notify/Connect flow we said "agent" where we really
mean the user's **computer running an IDE** (Cursor/Claude Code/OpenCode) — e.g.
"Connect another agent" on the Connected screen reads wrong, since the paired
thing isn't an LLM agent, it's a device. Decision: primary noun = **"device"**,
with the **IDE** named in supporting copy. Scope = **user-facing copy only**
(routes, class names, widget keys, provider/var names left untouched — no
breakage).

Copy changed (all verified live on emulator):
- **`connect_agent_screen.dart`**: AppBar "Connect a coding agent" → **"Connect
  a device"**; intro → "Get notified on your phone when a coding run on your
  computer finishes — free."; claimed body → "…when **a run on this device**
  finishes, needs you, or errors out."; **"Connect another agent"** → **"Connect
  another device"**; "Waiting for your agent to connect…" → "…**device**…";
  claimed-label fallback "Connected agent" → "Connected device".
- **`connected_agents_screen.dart`**: AppBar "Connected agents" → **"Connected
  devices"**; empty state "No agents connected yet" → "No **devices** connected
  yet" + device-oriented body; CTA "Connect a coding agent" → "Connect a
  device"; revoke dialog "Revoke this agent?" → "**Disconnect this device?**".
- **`settings_hub_screen.dart`**: tiles "Connect a coding agent" → "Connect a
  device" and "Connected agents" → "Connected devices" with device-oriented
  subtitles.
- **`notify_settings_screen.dart`**: "when your coding agents finish" →
  device-oriented; "an agent turn finishes/changes files" → "a coding run …";
  kind descriptions "When an agent turn completes" / "when the agent is waiting"
  → "a run on your device …"; "Only notify if the agent ran at least this long"
  → "…the run lasted at least this long". (The separate connected-machines
  sub-section already used "machine", which is consistent — left as-is.)
- **`notify_settings.dart` + `connect_agent_service.dart`**: both default
  "Connected agent" label fallbacks → "Connected device".

Also fixed a pre-existing stale assertion uncovered by the package-name fix:
`connect_agent_screen_test.dart` asserted the OLD `@gocode/notify` install
one-liner (both on-screen text and the clipboard copy) — updated to
`@trygocode/notify`. Tests touched: `connect_agent_screen_test.dart`,
`connected_agents_screen_test.dart`, `settings_hub_notify_promo_test.dart`,
`notify_settings_test.dart` — added NoSplash themes to dodge the
`ink_sparkle.frag` shader mismatch on button taps. 39/39 pass; analyze clean.


---

## Notification detail system overhaul + HTTP-500 deep-link fix (2026-06-04)

**Trigger:** User saw a chat titled "Chat gocode…" show *"Couldn't load messages
— Server replied with HTTP 500. Pull down to retry."* on the emulator, and asked
to (a) fix it, and (b) make notifications richer: status + source at a glance in
the title, detailed body, an Autopilot flag, and correct deep-linking.

### Root cause of the HTTP 500 (NOT a send/receive bug)

The chat in the screenshot was a **synthetic `gocode-notify-<uuid>` conversation**
created by the GoCode-funnel test pushes. Tapping such a notification routed to
the chat screen with that synthetic id, but there is **no real OpenHands
conversation behind it** → the conversation-load endpoint 500s. Real chats were
never affected — this was purely the funnel/IDE notification deep-linking into a
phantom chat. The fix is in the routing layer (below).

### What changed — SERVER (overlays)

- **`push/notify_routes.py`**: added `_DEFAULT_BODIES` (per-kind default body so a
  body-less funnel send is never title-only); added `autopilot: bool = False` to
  `NotifySendRequest`; the `/notify/send` handler now forwards
  `source` / `project` / `autopilot` into the FCM `data` payload via
  `data_extra` (they were previously accepted but dropped after dedupe).
- **`push/hooks.py`**: in-app chat-state pushes (`finished`/`error`/
  `awaiting_input`) now tag `data.source = "gocode"` and set
  `data.autopilot = "true"` when `_is_autopilot_session(session)` detects a
  Ralph/Homer-driven loop (best-effort marker probe, defaults false).
- **`push/ralph_events.py`**: all `ralph_*` loop events now send
  `data_extra = {source: "gocode", autopilot: "true"}` (loop events are always
  Autopilot + GoCode-sourced).
- `dispatcher.build_payload` needed NO change — `data_extra` already carries
  arbitrary non-reserved string keys to both fan-out legs.

### What changed — CLIENT

- **`push_notification_service.dart`**: `PushNotification` gained `source`,
  `project`, `autopilot` fields + `isExternalIde` getter + `sourceLabel`. Added
  top-level `sourceLabelFor()` (gocode→"GoCode", cursor→"Cursor",
  claude_code→"Claude", opencode→"OpenCode", ralph/homer→brand, manual→null).
  Added `kHomeRouteName = 'home'`. `_onPush` now routes **external IDE / `loop_*`
  notifications HOME** instead of to the phantom chat (the 500 fix); in-app
  GoCode chats + ralph/git_conflict still route to the conversation/dashboard as
  before.
- **`firebase_push_notification_service.dart`**: `decodeRemoteMessage` now reads
  `source`/`project`/`autopilot` and builds a decorated title via
  `decorateNotificationTitle()`:
  `"<emoji> <Source>[ · Autopilot] — <raw title>"`. Status emoji per kind:
  ✅ finished/completed/advanced, ❌ error, ❓ awaiting/question, ⚠️ halt,
  🔀 conflict. e.g. **"✅ GoCode · Autopilot — Loop completed"**,
  **"⚠️ Cursor — Loop halted"**, **"❓ GoCode — Agent needs you"**.

### Deep-linking behaviour (final)

| Notification | Routes to |
|---|---|
| In-app chat finished/error/awaiting (`source=gocode`) | the exact chat |
| `ralph_question` / `ralph_completed` / `ralph_advanced` | the chat/run |
| `ralph_halted` | the Ralph dashboard |
| `git_conflict` | the exact chat (conflict banner inline) |
| **External IDE / `loop_*` (Cursor/Claude/OpenCode/funnel)** | **Home** (no phantom-chat 500) |

### Tests

`push_notification_loop_decoder_test.dart` (rewrote routing group: loop_* +
external-source now assert HOME, added in-app-gocode-still-routes-to-chat case,
added source+autopilot + IDE-brand title-decoration cases),
`push_notification_ralph_decoder_test.dart`,
`push_notification_git_conflict_decoder_test.dart` updated for decorated titles.
**79/79 pass; `flutter analyze` clean; Python overlays `py_compile` clean.**

### Deliberately deferred (separate PRD)

The user's "link/resume IDE chats between PC and app" idea is captured in
`docs/FUTURE_PRD_IDE_CHAT_LINK.md` — paywalled, IDE→app read-only transcript
viewing only (app→IDE sync and true "resume" are not feasible). NOT built now.

---

## Session update — 2026-06-04 PM (deploy race, emoji tray, FCM token, title, cleanup)

### Parallel-deploy clobber (root cause + permanent fix)

The earlier notification image (v45) was silently overwritten by a **second
agent session** deploying Groq/Whisper voice-input at the same time. Both
pipelines auto-increment the image tag and rewrite the SAME
`/home/claude/openhands-app.env`; they collided on tag `v45` (their voice build
won). **Not** Ralph, **not** the docker watchdog (which only restarts dead
containers), **not** the user's app chats.

Permanent fix: commit the overlays (`601cbed`) so a rebuild can never lose them,
then build **`v47 = FROM v46 + surgical push hunks`** (NOT the diverged 1214-line
Mac `notify_routes.py` — only the v46-base + my deltas, so no unshipped code
rides along). Layering FROM the other session's latest tag means we now form a
clean chain instead of colliding. Canonical build dir:
`/home/claude/openhands-build/current/` (`Dockerfile.vNN` + `patches/`).

### Emoji-prefixed OS tray title (v48)

The status emoji was only applied client-side in `decorateNotificationTitle()`
(data-payload path). Backgrounded, the OS draws the server's
`notification.title` verbatim → tray showed NO emoji. Fixed server-side in
`dispatcher.build_payload`: `_STATUS_EMOJI` map prefixes `notification.title`
only (✅ finished/loop_completed/ralph_completed/ralph_advanced, ❌ error,
❓ awaiting_input/ralph_question, ⚠️ loop_halted/ralph_halted, 🔀 git_conflict).
`data.title` stays raw (no double emoji). Idempotent; unknown kinds pass
through. Commit `fd72bf2`, deployed v48. **Verified live on emulator tray:
"✅ Chat finished".**

### FCM token registration on cold-start (the "0 tokens" bug)

A session already-signed-in *before* FCM shipped never registered a device
token: `app.dart` wired the lifecycle via `listenManual`, which only fires on
auth TRANSITIONS after attach; a cold-start that resolves to
`AsyncData(account)` before the listener attaches produces no transition →
`onSignedIn()` never runs → 0 tokens → no delivery. Fix: eagerly call
`onSignedIn()` once if already signed in at attach time (idempotent). Commit
`3240e21`. **Verified: token registers on boot; all 4 kinds deliver to tray.**

### Chat AppBar title (the "Chat d…" clip)

`Text('Chat $conversationId')` single-line ellipsis clipped to 5 UUID chars.
New `conversationTitleProvider` resolves the REAL server title via
`/app-conversations/search`; AppBar renders it 2-line, `titleSmall`, w600.
Commit `3240e21`. **Verified: "📝 Count Top-Level Headings in AGENTS.md" wraps.**

### Stale test-chat cleanup

Wiped all 52 Ralph/CI debris conversations (CLEAN_PATH_OK, say HELLO, PONG/Ping,
GATE3_MARKER, empty "Conversation xxxxx", 12 claude-pty-bridge harness chats)
from `conversation_metadata` + `pending_messages` + `app_conversation_start_task`
in `/.openhands/openhands.db`. Backed up to
`/.openhands/_cleanup_backup_20260604T072353` first (reversible). Recents now
shows "0 chats active" — clean.

### Open follow-up captured for next chat

User wants a **custom notification sound** (local MP3) for the GoCode push
channel — feasible (Android notification channel `sound` URI / bundled raw
resource). To be built+tested next session.

---

## Session update — 2026-06-04 PM2 (new-chat overhaul: Issues 7+8+9)

Bundled Issues 7 (real composer on new-chat), 8 (background warmup while typing),
and 9 (real branch picker) into one coherent "new-chat overhaul", as agreed.

### Architecture decision: client-minted conversation UUID
The blocker for "open the real chat immediately" was that the chat's composer
(voice/attachments/send) needs a real `conversationId`, which historically only
existed once the server reported READY. Investigation of the server overlay
(`live_status_app_conversation_service.py`) found:
- The server already accepts a client-supplied id: `conversation_id =
  request.conversation_id or uuid4()` (line 324), and `AppConversationStartRequest`
  already declares `conversation_id: UUID | None`.
- That id flows through to the sandbox working dir (`working_dir/<id>.hex`) AND
  becomes the final `app_conversation_id`.

So the client now **pre-mints a v4 UUID** (`generateConversationUuidV4`, using
`dart:math` `Random.secure()` — no new package) and passes it on stream-start.
Verified live: the minted id became both the sandbox suffix
(`oh-agent-server-<id>`) and the READY `app_conversation_id`.

### What changed (client)
- **`new_chat/sandbox_warmup_controller.dart`** (new): `generateConversationUuidV4`
  + `SandboxWarmupController` (family-keyed by id, NOT autoDispose) that runs
  stream-start in the background reusing `newAppConversationServiceProvider` and
  the same retry-on-transient backoff, exposing `warming` / `ready` / `failed`.
- **`new_chat/new_chat_screen.dart`**: rewritten from the 4-phase form/progress
  state machine into a thin **launcher** — repo header + branch picker chip +
  first-message field. Fires warmup on default-branch resolve (and on first
  keystroke / Open-chat). "Open chat" `pushReplacement`s to the real ChatScreen
  with a `NewChatHandoff` in route `extra`. Added `_NewChatBranchPickerSheet` +
  `showNewChatBranchPicker` (Issue 9). Removed the old `_Form`/`_Progress`/
  `_ProgressIdle`/`_Unauthorized`/`_ErrorView` widgets.
- **`chat_screen.dart`**: `ChatScreen` gained an optional `newChatHandoff`. Shows
  a non-blocking `_WarmupPill` (warming/failed-with-retry; collapses on READY) and
  flushes the carried first message exactly once on READY (`_handoffFlushed` guard,
  `_flushHandoffMessage` via the same `sendMessageServiceProvider` the composer uses).
- **`new_app_conversation_service.dart`**: `StartConversationRequest` gained
  `conversationId` (+ `toJson` emits `conversation_id`); added `conv_id` to the
  stream-start debug log.
- **`git_branches_service.dart`**: always send `query` (empty = list-all) — fixes
  the 422 (server declares `query` required).
- **`app.dart`**: chat route reads `NewChatHandoff` from `state.extra`.

### Tests
- Removed the obsolete `NewChatScreen widget` test group (it drove the deleted
  form/progress UI) + its dead harness helpers; kept the still-valid
  `StartTaskUpdate.fromJson` + `NewAppConversationService.start` service tests.
- Added `test/sandbox_warmup_controller_test.dart` (5 tests): UUID canonical-form +
  uniqueness, warmup phase transitions, client-id forwarding, terminal failure.
- **All 22 tests pass; `flutter analyze` clean on every changed file.**

### Live emulator verification (end-to-end)
1. New-chat launcher renders: repo card, "Default branch" chip, first-message
   field, "Warming up your sandbox…" → "Sandbox ready", "Open chat".
2. Background warmup SSE progressed `WAITING_FOR_SANDBOX → PREPARING_REPOSITORY →
   RUNNING_SETUP_SCRIPT → SETTING_UP_GIT_HOOKS → IMPORTING_AGENT_CONFIG →
   SETTING_UP_SKILLS → STARTING_CONVERSATION → READY` (~28s) while on the launcher.
3. "Open chat" → real ChatScreen with full composer (text + mic + + attachments +
   send) + branch chip + model chip + overflow.
4. Sent "What is this repo" → message bubble appeared, conversation persisted with
   auto-title **"📝 Repo Overview Inquiry"** (model `openai/cp/claude-opus-4-7`).
5. Branch picker opens cleanly (422 gone after the fix); search field works.

### Notes / caveats
- **Sentinel** review was rate-limited (429 "usage limit reached, reset ~27m") and
  passed through without reviewing — NON-BLOCKING, not a code defect. Re-run when
  provider quota recovers for a real second opinion.
- A **separate concurrent session** has uncommitted work in `chat_branch_chip.dart`
  and added `features/ide_chats/` screens + routes in `app.dart` — those are NOT
  part of this overhaul and were left untouched.
- Re-login was required mid-session: freeing emulator storage needed `pm clear`,
  which wiped the saved JWT. User re-authenticated via GitHub OAuth.

### Commits
- `0605f56` feat(new-chat): optimistic warm-while-typing overhaul (Issues 7+8+9)
- `50eeb45` fix(git-branches): always send `query` param (fix 422)
- `9251e95` test(new-chat): replace obsolete widget tests with warmup tests

## Session update — 2026-06-04 PM3 (Issue 10 + onboarding skip)

### Issue 10 — remove Pause/Resume sandbox from chat overflow menu — DONE
See the Issue 10 tracker entry above. Menu now shows only "View rules"; the
inline paused-sandbox "Resume" SnackBar recovery is kept. 25/25 tests pass,
analyze clean, live-verified on emulator-5554.
- Commit: `cd7956a` fix(chat): remove Pause/Resume sandbox from overflow menu (UX #10)

### Onboarding step 3 (default-model) made explicitly skippable
- **Ask (user):** let the LLM/model step of signup be skippable for users who
  don't have an LLM and just want the phone-notify feature.
- **Finding:** `finishOnboarding()` already required no LLM — the step was
  *functionally* optional, but the only button said "Finish setup" with no
  obvious skip, so a brand-new user could think a model was mandatory.
- **Fix (`default_model_step.dart`):** for a brand-new user with **no profiles**:
  - Added a one-line subtitle: "Adding a model is optional — you can skip this
    and just use GoCode to get phone alerts…".
  - Primary CTA is now **"Add a model"** (pushes the provider picker via the
    same `_handleAddProvider` seam).
  - Added an explicit secondary **"Skip for now — just use notifications"** text
    button (`ValueKey('onboarding-skip-model')`) that calls
    `finishOnboarding()` → router redirects to Home.
  - A **returning user** (has profiles) is unchanged: single "Finish setup" CTA,
    no skip button (their CTA already finishes).
- **Tests:** updated `default_model_step_test.dart` (new-user now asserts
  "Add a model" CTA + skip button + skip-not-shown for returning users; "Add a
  model" uses the add-provider seam) and `widget_test.dart` (final-step finish
  now taps the skip button, since the signed-in test user has no profiles).
  All pass; analyze clean; debug APK rebuilt + installed on emulator-5554.

---

## Session update — 2026-06-05 (foreground banner + remaining-work PRD + Ralph)

### Native heads-up banner for FOREGROUND pushes — DONE + LIVE-VERIFIED (`0eff786`)
- **Ask:** remote IDE/device notifications must show as a native OS heads-up
  banner EVEN WHEN the app is open (not an in-app widget).
- **Root cause:** the OS suppresses its own banner while the app is foreground,
  and `FirebaseMessaging.onMessage` only fed an in-app deep-link router — so a
  remote push showed NOTHING while the app was open.
- **Fix:** new `ForegroundPushPresenter` (`flutter_local_notifications`) with a
  high-importance Android channel `gocode_foreground_alerts` + iOS/macOS Darwin
  present options. `FirebasePushNotificationService.onForegroundMessage` (only on
  the `onMessage` path) draws the banner; a banner tap re-injects the decoded
  push into the SAME `incomingMessages` stream so routing stays single-sourced.
  Android core-library desugaring enabled (plugin requirement).
- **Sentinel** `pass_with_warnings` → fixed the init race (shared `_initFuture`,
  `present()` awaits init so the first banner can't post before the channel
  exists), failed-init retry, and broadened the tap decode to catch `Object` +
  defensive type checks. +8 unit tests, analyze clean.
- **LIVE proof on emulator-5554:** `dumpsys notification` showed
  `channel=gocode_foreground_alerts importance=4` (heads-up), title
  `✅ PocketHands test push`; the shade rendered **5 native banners including
  real remote Claude + Cursor IDE stop-hook pushes** while the app was
  FOREGROUND. Before the fix: nothing was shown.

### Remaining-work Ralph PRD authored
`docs/POCKETHANDS_REMAINING_UX_RALPH_PRD_2026-06-05.md` — 13 independently-
verifiable tasks (13a–d, 19, 20, 15, 17, 18, 16, 21, 14a GitLab eager-load, and
a 3-IDE sync+notify E2E re-confirm), each with an ADB (not Marionette) test
plan. Hard rules baked in: no logout/`pm clear`/uninstall on the emulator;
client-only fixes preferred; server-coupled items noted (not blocked) so the
concurrent deploy session / human can finish them. Full offline local-first
cache (Issue 14) is explicitly OUT of scope for this run (separate sub-PRD).
This run is executed by **Ralph**, kicked off after committing this + the PRD.

### Status of the original 21
- **DONE:** 1–12 + editable-chats/reaped-recovery + Continue-in-GoCode +
  foreground banner.
- **OPEN (in the new PRD):** 13a–d, 14 (GitLab slice only), 15, 16, 17, 18
  (verify), 19, 20, 21.

### Status update — 2026-06-05 (Ralph landed everything in code)
Every T-task from the remaining-work Ralph PRD shipped on `main` (iters 27–39):
T13a–d, T14a, T15, T16, T17, T18, T19, T20, T21, TV. Plus the v50 server deploy
(`8f0aeea`: project-settings backend + T21 backfill + T20 worker slot) and the
repo-pagination + OpenCode-notify fix (`8d229ae`). **So none of the 21 issues are
deferred at the code level EXCEPT #14 (offline cache)**, which now has its own
sub-PRD: `docs/POCKETHANDS_OFFLINE_CACHE_PRD_2026-06-05.md`.

### CRITICAL — Notify 401: the real reason OpenCode (and all plain sends) don't reach the device
Diagnosed 2026-06-05 after the user reported OpenCode-GUI turns not notifying the
emulator.

- **The OpenCode plugin is fine.** `~/.config/opencode/plugin/gocode-notify.js`
  correctly listens to `session.idle` + `session.status`, debounces, and shells
  `on-stop --source opencode`. Verified by running that exact command by hand.
- **The actual failure is server-side auth.** `on-stop` → `send` returns
  **HTTP 401 "Invalid API key"**. Confirmed by direct curl to
  `POST /api/v1/notify/send` with the stored key (`gck_teMnF5…`).
- **Root cause:** the v50 deploy (2026-06-04) initialised a **fresh
  `/root/.openhands/push.db` inside the container** (the host-mounted
  `/home/claude/.openhands/push.db` is 0 bytes — wrong path; the container default
  is `~/.openhands` = `/root`). The new DB's `agent_api_keys` table is **EMPTY
  (0 rows)** — the user's previously-paired CLI key lived in the OLD db and was
  never migrated. So every `gck_…` send 401s.
- **device_tokens is intact** (`github:42229769` → 1 token) — FCM delivery to the
  emulator works the moment a VALID key is used. So this is ONLY a stale-CLI-key
  problem, not a device-registration problem.
- **Why "Cursor seemed to work":** Cursor's turns that auto-push take the
  `push` branch (its own notification carrying the commit summary) — and/or the
  user saw older deliveries. Any *plain* `finished` send 401s identically; this is
  IDE-agnostic, not OpenCode-specific.
- **Fix (user action required — interactive):** re-pair the Mac CLI so a new
  `agent_api_keys` row is minted into the live DB:
  1. In the GoCode app → Settings → connect a coding agent → get the 6-digit code.
  2. On the Mac: `npx -y @trygocode/notify login` → enter the code →
     `npx -y @trygocode/notify setup` to rewrite IDE configs.
  3. Verify: `npx -y @trygocode/notify test` should deliver to the emulator.
- **Hardening follow-ups (separate):** (a) set `POCKETHANDS_FCM_DB_PATH` to a
  HOST-MOUNTED path so push.db survives image redeploys (right now it lives in the
  ephemeral container FS at `/root/.openhands` and is lost on every redeploy —
  this WILL recur on the next deploy); (b) `status`/`test` should surface the 401
  body ("Invalid API key — re-pair with `login`") instead of the vague
  "not delivered"; (c) the queued outbox retries forever against a dead key —
  it should detect 401 and prompt re-pair rather than silently re-queue.
