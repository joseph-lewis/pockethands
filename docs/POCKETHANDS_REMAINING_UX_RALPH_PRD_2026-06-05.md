---
tags: [project-doc, openhandapp, gocode, prd, ralph, ux, remaining-work]
date: 2026-06-05
status: ready-for-ralph
---

# PocketHands — Remaining UX Work (Ralph PRD)

> **Purpose.** This is the autonomous build PRD for the *remaining* open items
> from the 21-issue hands-on QA batch (`docs/GOCODE_UX_FIX_BATCH_2026-06-04.md`),
> plus the leftover sub-tasks of Issue 13. It is written to be run by **Ralph**
> (fresh-context autonomous loop). Issues 1–12, the editable-chats / reaped-
> sandbox recovery, the Continue-in-GoCode flow, and the foreground heads-up
> notification banner are **already DONE + committed on `main`** (see the
> batch doc + commits `b8a2d8c`, `0eff786`). Do **NOT** redo them.

> **Read first, every iteration:** `docs/GOCODE_UX_FIX_BATCH_2026-06-04.md`
> (the living tracker with verified ground-truth per issue) and `AGENTS.md`
> (hard rules — overlay/deploy flow, per-user isolation, commit-before-walk-away).

---

## 0. Operating rules for THIS Ralph run (read every iter)

1. **The emulator is LIVE and LOGGED IN. Do NOT log out, `pm clear`, uninstall,
   or wipe app data on `emulator-5554`.** Doing so destroys the saved JWT and
   halts all testing until the human re-authenticates in the morning. If a task
   genuinely needs a fresh-install / logged-out state to verify, **defer that
   sub-verification** to a `### Deferred to human` note in the tracker and do
   everything else. The human will re-login in the morning and finish those.
2. **Test on the device with ADB, NOT Marionette.** Use
   `adb -s emulator-5554 exec-out screencap -p > /tmp/x.png`, `uiautomator dump`
   to find element bounds, and `adb shell input tap/text/swipe`. Marionette is
   explicitly out for this run (it kept hanging on reconnect).
3. **Flutter client = source of truth on the Mac, in git.** Author all `.dart`
   changes here, commit them. Server-side Python changes are **overlays** under
   `.pockethands-patches/v0/openhands/...` and require a Docker rebuild + redeploy
   to WSL (AGENTS.md §1 + runbook §2.5). **A second concurrent human/agent
   session may be deploying the server.** For any task that needs a server
   redeploy, prefer a **client-only** solution first; if a server change is
   unavoidable, write the overlay + a clear `### Needs server redeploy` note in
   the tracker and DO NOT block the loop on the redeploy — keep going on other
   tasks.
4. **Commit after every task.** Each tracker checkbox = one focused commit. Never
   leave uncommitted work between iters (Ralph stash/pop can lose it — AGENTS.md
   §5). Push is handled by the loop; never `git push --force`.
5. **Do NOT touch other sessions' uncommitted files.** At time of writing these
   are uncommitted and owned by other sessions — leave them alone, do not stage
   them, do not revert them:
   - `.pockethands-patches/v0/openhands/server/transcription/backends.py`
   - `pockethands/lib/features/home/home_recents_expanded.dart`
   - `pockethands/lib/features/settings/global_mcps_screen.dart`
   - `pockethands/lib/services/mic_button_service.dart`
   - `pockethands/test/push_notification_git_conflict_decoder_test.dart`
     (NOTE: this file is currently **broken by the other session** — it asserts a
     `home` route the test's router stub doesn't register. If `flutter test` on
     the whole suite fails ONLY in this file with `unknown route name: home`,
     that is a **pre-existing failure owned by another session** — do not
     "fix" it, just scope your test runs to the files you changed.)
6. **Sentinel every task.** After each task's diff, run `sentinel_review` with
   the full diff + the task's acceptance criteria as `taskPrompt`. Address
   high/medium correctness + error-handling findings; record feedback for any
   you dismiss. `pass` / `pass_with_warnings` (after addressing) → check the box.
7. **Per-iter gate:** `flutter analyze` must be clean on changed files, and
   `flutter test` must pass for the test files you added/changed. Then the
   per-task ADB acceptance check below must pass (screenshot evidence saved to
   `docs/test-reports/screenshots/2026-06-05-<task>-N.png`).

---

## 1. Environment cheat-sheet (for every iter)

- Emulator: `emulator-5554`, app `com.jeltechsolutions.pockethands`, account
  `@jlewi142` (`github:42229769`), server `https://oh.jeltechsolutions.com`.
- Run the app in debug to pick up Dart changes:
  `cd pockethands && flutter run -d emulator-5554 --debug` (hot-reload `r` /
  hot-restart `R` for Dart-only changes; full rebuild only if you add a native
  plugin or change Android Gradle).
- Screenshot scale: device is `1080x2400`. `uiautomator dump` gives exact
  element `bounds=[x1,y1][x2,y2]` in DEVICE pixels — tap the center of those
  bounds directly (no screenshot-coordinate scaling guesswork).
- Server read-only diagnostics (AGENTS.md "Host diagnostics"):
  `GET /api/v1/admin/host-diagnostics/run?command=<id>` (df_h, docker_ps,
  journalctl_tail, oh_mcp_status, …) — use the in-app JWT.
- Known-good test chat repo: `joseph-lewis/gocode-sync` (public, fast to clone).

---

## 2. What is already DONE (do NOT redo)

| Issue | State |
|---|---|
| 1 Notify banner restyle | ✅ done + verified |
| 2 Recents collapsed (3) | ✅ done |
| 3 Remove per-row dashboard icon | ✅ done |
| 4 Autopilot dashboard = loop-gated AppBar pill + dialog | ✅ done |
| 5 Autopilot stream/report wired | ✅ done |
| 6 Dashboard as chat-head dialog | ✅ done |
| 7 New-chat = real composer | ✅ done |
| 8 Background warmup while typing (client half) | ✅ done |
| 9 Branch picker chip (new-chat + chat) | ✅ done |
| 10 Remove Pause/Resume sandbox menu | ✅ done |
| 11 Project Rules cleanup + Project Settings from chat | ✅ done |
| 12 Run-on-Autopilot feedback + loop-aware | ✅ done |
| 13 (core) v1-schema parser fix — agent replies render | ✅ done |
| Editable chats: reaped-sandbox warm-on-open + Restart&continue | ✅ done (`b8a2d8c`) |
| Continue-in-GoCode for imported IDE chats | ✅ done (`b8a2d8c`) |
| Foreground heads-up notification banner | ✅ done (`0eff786`) |

The tracker file marks each with verified ground truth. This PRD covers ONLY
the OPEN items below.

---

## 3. TASK LIST (the tracker checkboxes Ralph executes)

> Ordered easiest→safest first (client-only, no server redeploy) so the loop
> banks wins before the heavier server-coupled items. Each task is independently
> verifiable. Server-coupled tasks carry a `[server]` tag and may be deferred if
> the concurrent deploy session is mid-flight.

### Issue 13 leftovers (chat send robustness + queueing)

- [ ] **T13a — Persist last-used model as the new-chat default.**
  - **Why:** user shouldn't reselect their model every new chat; it should
    default to last-used (falling back to the server's active/default profile).
  - **Where:** `pockethands/lib/features/conversations/` model selection
    (`model_badge.dart` + wherever new-chat reads the initial profile). Persist
    the chosen profile id via `shared_preferences` (key e.g.
    `chat.last_used_model_profile`). On new-chat init, prefer the persisted id if
    it's still in the user's profiles list, else the server default.
  - **Accept:** open a chat, pick a non-default model, send; start a NEW chat →
    the model chip shows the previously-picked model (not forced reselect).
    Persisted across app restart.
  - **ADB test:** new chat → tap Model chip → pick a model → send a short msg →
    back → new chat again → screenshot the Model chip shows the same model.
  - **Tests:** unit test the "persisted id still valid → use it; invalid →
    fallback to default" resolver.

- [ ] **T13b — Client send timeout → failed/retry (no bubble stuck greyed).**
  - **Why:** an optimistic bubble renders at 60% opacity and only clears when a
    poll echoes the exact user text; if the server normalises text / errors /
    polling halts, it sticks greyed forever. There is no client timeout.
  - **Where:** `chat_screen.dart` composer/optimistic state + `send_message_service.dart`.
  - **What:** after sending, start a timeout (e.g. 45s) for the optimistic
    bubble; if no matching server echo arrives, flip the bubble to a **Failed**
    state with a **Retry** affordance (re-send the held text) and a **Discard**.
    Reconciliation success cancels the timeout. Must not double-send on retry.
  - **Accept:** simulate by sending while offline (toggle emulator data off via
    `adb shell svc data disable` then re-enable) — bubble flips to Failed with
    Retry within the timeout, Retry re-sends and succeeds once data is back.
  - **ADB test:** `adb -s emulator-5554 shell svc wifi disable` + `svc data
    disable` → send a msg → wait → screenshot Failed+Retry → re-enable →
    tap Retry → screenshot it sends. (Re-enable radios at the end.)
  - **Tests:** widget test: send → no echo within timeout → state == failed +
    Retry button present; Retry re-enqueues exactly once.

- [ ] **T13c — Pending chat queue: reorder + edit + real delete.**
  - **Why:** `pending_messages_service.dart` supports enqueue (max 10) + a
    "Pending" bar, but delete is **client-side only** and there's **no reorder /
    edit**. User wants to queue multiple prompts, reorder, edit, and truly
    delete them; the next auto-sends when the current finishes.
  - **Where:** `pending_messages_service.dart` + the Pending bar UI in
    `chat_screen.dart`. Check the server endpoints under
    `/api/v1/.../pending-messages` for PATCH/DELETE/reorder support; if the
    server only supports add+list+clear, implement client reorder/edit against a
    local mirror and call the best available server op (document the gap). Prefer
    NOT to need a server redeploy — if reorder/edit can be done by
    delete+re-add against existing endpoints, do that.
  - **Accept:** queue 3 prompts while a run is busy; long-press/drag to reorder;
    edit one's text; delete one (and confirm it does NOT later get delivered);
    when the active run finishes the top-of-queue auto-sends.
  - **ADB test:** send a long-running prompt; while busy, enqueue 3 short ones;
    screenshot the Pending bar; reorder (drag handle), edit (tap → change text),
    delete (swipe/trash); screenshot each; confirm order/contents; let the run
    finish and confirm the new top auto-sends.
  - **Tests:** unit tests on the queue model: reorder preserves items, edit
    mutates text in place, delete removes from the to-send set.

- [ ] **T13d — Verify/repair the Autopilot (Ralph/PRD) queue screen.**
  - **Why:** the unified PRD references a queue screen with reorder + ETAs for
    Autopilot/Ralph PRDs (distinct from the normal-chat queue above). Confirm
    it's wired + reachable; fix if it 404s / shows a stub / can't reorder/delete.
  - **Where:** the Ralph dashboard queue entry (`onOpenQueue` callback wired in
    #5) + the queue screen widget. Cross-check `autopilot_appbar_action.dart`.
  - **Accept:** from a chat with an Autopilot loop affordance, open the queue
    screen; it lists queued PRDs (or a clean empty state), supports
    reorder/delete; no "not wired up yet" snackbar.
  - **ADB test:** open the Autopilot pill/dialog → Queue → screenshot the queue
    screen renders (list or empty state), not an error snackbar.
  - **Tests:** widget test the queue screen renders list + empty state.

### Issue 19 (client-only, easy win)

- [ ] **T19 — Restyle the "Active runs" screen (don't rename).**
  - **Why:** `active_runs_screen.dart` (3rd bottom-nav tab "Autopilot") polls
    `/app-conversations/search?status__in=running,awaiting_user_input` every 5s —
    it's genuinely "running now", NOT chat history. But the rows are messy /
    overlapping / basic.
  - **What:** restyle rows (status dot, title, model·repo, relative time, clean
    spacing, no text overlap); improve the empty state ("No active runs — start a
    chat or an Autopilot loop"); clarify the header/tab so it reads as "running
    now" vs Home's "all chats". Keep it as "Active runs" (do not rename to Chats).
  - **Accept:** the tab renders clean rows with no overlap; empty state is clear;
    a live run shows up with status/title/repo/time.
  - **ADB test:** tap the Autopilot bottom-nav tab → screenshot the restyled
    list (or empty state). Start a chat run, return, screenshot it appears.
  - **Tests:** widget test: row renders title+repo+time without overflow; empty
    state shows the new copy.

### Issue 20 (client-only)

- [ ] **T20 — Project-defaults model rows = profile pickers; group Autopilot; add Worker.**
  - **Why:** `project_settings_screen.dart` `_ModelsGroup` rows open a free-text
    "Enter an LLM profile name" dialog. Make them **pickers** of the user's
    existing LLM profiles (reuse the chat `model_badge.dart` picker bottom-sheet
    pattern), defaulting to "Default LLM" / "Inherit global default".
  - **What:**
    (a) Replace each free-text dialog with a profile-picker sheet listing the
        user's saved profiles + an "Inherit global default" option (star the
        default).
    (b) Find the model fields server-side (`llm.*` keys: default, autopilot
        model, oracle, oracle-prime, **worker**). Add the missing **Worker**
        row if the server field exists; if it does NOT exist server-side, add a
        `### Needs server field` note and wire the other 4.
    (c) Wrap the **Autopilot** models (default Autopilot model, oracle, oracle-
        prime, worker) in a collapsible `ExpansionTile` "Autopilot models" so the
        list isn't tall; keep "Default model" + "Sentinel review model" top-level.
    (d) Add a concise (not cluttered) explainer of what Autopilot is and what
        each model does (1 line each).
  - **Accept:** each model row opens a profile picker (not a text field); the
    Autopilot rows collapse under one expander; Worker row present (or noted);
    defaults read "Inherit global default" when unset.
  - **ADB test:** Settings → Project defaults → Models → screenshot the collapsed
    Autopilot group; expand it; tap "Default model" → screenshot the profile
    picker sheet (lists profiles, not a text field); pick one → it persists.
  - **Tests:** widget test: tapping a model row shows the picker (not a
    TextField); selecting persists; Autopilot group collapses/expands.

### Issue 15 (client-only)

- [ ] **T15 — Consolidate the 3 GoCode Notify settings entries; clarify per-project layers.**
  - **Why:** Settings hub has 3 separate notify entries ("GoCode Notify",
    "Connect a coding agent"/device, "Connected agents"/devices). Merge into one
    "GoCode Notify" screen with clear sub-sections. Also the project-defaults
    page has "Notify Settings" (git stop-hook) + "Phone notifications" (FCM) —
    these are genuinely DIFFERENT layers (the code header says so); group them
    under one per-project "Notifications" with explicit sub-headers so they don't
    look like duplicate device-notify logic.
  - **Where:** `settings_hub_screen.dart`, `notify_settings_screen.dart`,
    `connect_agent_screen.dart`, `connected_agents_screen.dart`, and the
    project-defaults notify section in `project_settings_screen.dart`.
  - **What:** one "GoCode Notify" hub screen with sub-sections (What gets
    notified · Quiet hours/min-duration · Auto-push · Connected devices · Connect
    a new device). Per-project: a single "Notifications" group with two clearly
    labelled sub-headers — "Git stop-hook (your computer)" vs "Phone alerts
    (this app, FCM)" — with a one-line explainer each. Do NOT merge their actual
    toggles (they control different layers) — just co-locate + label.
  - **Accept:** Settings shows ONE GoCode Notify entry that contains the former 3;
    project-defaults shows one Notifications group with the two labelled layers.
  - **ADB test:** Settings → screenshot one GoCode Notify entry; open it →
    screenshot the sub-sections; Project defaults → Notifications → screenshot
    the two labelled sub-headers.
  - **Tests:** widget tests for the consolidated hub screen (sub-sections render)
    and the per-project Notifications group (two labelled sub-headers).

### Issue 17 (client-only part; server part = note)

- [ ] **T17 — Move the Memory switch into Knowledge Store Health; investigate MemPalace staleness.**
  - **Why:** the Memory toggle (`memory_screen.dart`) and Knowledge Store Health
    (`knowledge_health_screen.dart`) are separate; the user wants the single
    Memory switch moved INTO the Health screen (it's one related control). Also
    MemPalace shows "stale (not mined 2 days)".
  - **What (client):** move `memoryEnabledSwitch` into the Knowledge Store Health
    screen as a single related control; collapse/remove the standalone Memory hub
    entry (or make it deep-link to Health). Keep the toggle's existing
    provider/endpoint wiring.
  - **What (investigate, no redeploy):** check whether the server-side per-user
    auto-mine lifecycle is actually running (host-diagnostics `journalctl_tail`,
    look for the mempalace mine cron/idle hook). If it's not running, write a
    `### Needs server: re-enable mempalace auto-mine` note with findings — do NOT
    block the loop on a server redeploy.
  - **Accept:** the Memory switch now lives on the Knowledge Store Health screen;
    toggling it still persists; the standalone Memory entry is gone/redirects.
  - **ADB test:** Settings → Knowledge Store Health → screenshot the Memory
    switch present there; toggle it → screenshot state persists; confirm the old
    Memory hub entry is gone or redirects.
  - **Tests:** widget test: Health screen renders the Memory switch + toggling
    calls the controller.

### Issue 18 (verify-first; likely already fixed)

- [ ] **T18 — Verify push test works end-to-end (FCM token registration).**
  - **Why:** "Push notifications are not available on this device" came from the
    STUB service when Firebase init fell back to stub. The `duplicate-app` fix +
    cold-start token registration already landed (batch doc) and we LIVE-verified
    real banners this session. This task is to **confirm + close**, and improve
    the failure message if init ever does fall back.
  - **What:** verify the real `FirebasePushNotificationService` is active (not
    stub) on the emulator; "Send test push" returns "delivered to N devices"
    (N≥1) and a banner appears; if `Firebase.initializeApp` ever fails, the test
    button should show a clearer reason than the generic stub string.
  - **Accept:** "Send test push" → success toast (delivered to ≥1) + a native
    banner; NOT the "not available on this device" stub message.
  - **ADB test:** Notify settings → Send test push → screenshot the success
    state + `adb shell dumpsys notification | grep gocode_foreground_alerts` shows
    the posted notification. (Already proven once this session — re-confirm on the
    current build and check the code path for the stub fallback message.)
  - **Tests:** unit test the stub's message is only used when the stub is active;
    assert the real service is wired when Firebase init succeeds (existing
    coverage may suffice — extend if there's a gap).

### Issue 16 [server] (investigate + client copy; redeploy = note)

- [ ] **T16 — Agent Config Sync: surface the real error, fix repo_path, clarify copy.**
  - **Why:** the sync screen shows "Errors: 1" (not shown) + 0 rules/skills/mcp.
    Ground truth: it replays a past failed sync (`GET /agent-config/last-sync-
    status`), most likely a bad/blank `repo_path`; and it imports from ONE cloned
    repo's `.cursor/.claude/.openhands`, NOT a cross-repo scan of all 100 repos.
  - **What (client):** (a) expand the "Errors" row to show the actual error text;
    (b) add a "Dismiss" to clear a stale replayed record; (c) clarify the copy
    that this imports from the CURRENT repo's configs, not all remote repos.
  - **What (server, note only if needed):** if `repo_path` resolution is broken
    server-side, write the overlay fix under `.pockethands-patches/v0/...` + a
    `### Needs server redeploy` note; do NOT block the loop.
  - **Accept:** the screen shows the real error text on expand; copy explains
    "imports from this repo's configs"; a real sync against `gocode-sync` imports
    its `.openhands/microagents/` rules (count > 0) — if that requires the server
    fix, note it.
  - **ADB test:** Settings → Agent config sync → expand Errors → screenshot the
    real error; screenshot the clarified copy.
  - **Tests:** widget test: error row expands to show detail; clarified copy
    present.

### Issue 21 (client discoverability now; server backfill = note)

- [ ] **T21 — Make the MCP opt-out reachable from Knowledge Store Health + Settings.**
  - **Why:** the opt-out engine EXISTS (`GlobalMcpsScreen` covers Sentinel /
    Obsidian / MemPalace / DBMCP / Playwright / Marionette with confirm dialog +
    status dots) but is buried behind a ⭐ icon titled "Recommended MCPs". And a
    real server bug means existing users' `mcp_opt_ins` is `None` so everything
    shows OFF.
  - **What (client):** (a) add an obvious "Manage / turn off" affordance on the
    Obsidian + MemPalace cards in **Knowledge Store Health** that deep-links to
    `GlobalMcpsScreen`; (b) add a link from **Project defaults** and/or relabel
    the Settings-hub entry so it reads as "Agents & integrations — turn any
    on/off" (not just "Recommended MCPs"); (c) add a one-line clarification on
    Knowledge Store Health that it shows *server reachability*, not your per-user
    opt-in.
  - **What (server, note only):** the idempotent backfill that re-seeds
    `default_opt_in_names()` for users whose `mcp_opt_ins` is None is a
    `### Needs server redeploy` overlay — write it under `.pockethands-patches/`
    but DO NOT block the loop; flag for the human/other deploy session.
    **CAUTION (AGENTS.md §3): per-user isolation is non-negotiable — the backfill
    must key strictly on each user's own settings file, never cross-user.**
  - **Accept:** from Knowledge Store Health you can reach the opt-out screen in
    one tap; the Settings entry reads as an opt-out place; the reachability-vs-
    opt-in clarification is present.
  - **ADB test:** Settings → Knowledge Store Health → screenshot the "Manage"
    affordance on Obsidian/MemPalace → tap → screenshot it opens GlobalMcpsScreen.
  - **Tests:** widget test: Health screen shows the manage/deep-link affordance;
    tapping navigates to the MCP opt-out route.

### Issue 14 — caching (SCOPED SLICE ONLY this run; full local-first = separate sub-PRD)

- [ ] **T14a — GitLab projects eager-load on home (the concrete bug).**
  - **Why:** GitLab projects sometimes don't show on Home until manually loaded —
    `homeLinkedProviderKinds` returns `['github']` while
    `linkedProvidersControllerProvider` is still loading, and repo providers are
    `autoDispose.family` (re-fetch on dispose, no cache).
  - **What:** eager-load linked providers (github + gitlab) on home mount so
    GitLab repos appear without a manual Projects→GitLab visit; ensure the
    provider-kinds resolve before the repo list renders (or render a loading
    state then both appear).
  - **Accept:** cold-open Home (after the providers resolve) shows GitLab repos in
    the Projects section without manually navigating to Projects→GitLab.
  - **ADB test:** kill + relaunch the app (do NOT clear data) → Home → wait for
    providers → screenshot the Projects list includes a GitLab repo.
  - **Tests:** unit test: home provider-kinds includes gitlab when a gitlab link
    exists; widget test the projects section requests both kinds.

> **Full Issue 14 (offline local-first cache of projects/chats/events/settings/
> profiles with a durable offline queue + red status dot) is explicitly OUT OF
> SCOPE for this run** — it's the largest architectural item and needs its own
> sub-PRD (Drift/Isar/Hive hydrate-then-revalidate). Do NOT start it here. The
> 2-min silent home auto-refresh already landed (`6dc886a`).

### Cross-cutting verification (do LAST, after the above land)

- [ ] **TV — 3-IDE sync + notify E2E re-confirm on device (ADB).**
  - **Why:** confirm, on the current build, the full loop the user asked for.
    (Notify path already proven live this session: real Claude + Cursor stop-hook
    banners landed in the tray while the app was foreground.)
  - **What to verify (per IDE: Claude, Cursor, OpenCode):** after the IDE's agent
    replies on the Mac, (1) the device gets a notification (now a foreground
    banner too); (2) sync mode is on; (3) the NEW conversation syncs to the device
    (auto every ~2 min, or on page-view refresh); (4) the synced transcript
    includes the AI's last message (stop-hook fired) so it reads complete; (5) the
    imported chat can be continued via **Continue in GoCode** (already built).
  - **Note:** the Mac-side IDE invocation may need the human (headless
    `cursor-agent`/`claude` CLIs don't fire interactive IDE stop hooks — see batch
    doc). Verify the SYNC + NOTIFY + CONTINUE pipeline on the device with whatever
    transcripts are present; if a fresh Mac-side send is required to complete an
    IDE leg, write a `### Deferred to human` note for that specific leg and verify
    everything else. Repeat the device-side checks for all 3 IDE source labels.
  - **ADB test:** Home → open an imported Claude chat → screenshot read-only
    banner + "Continue in GoCode" → tap → repo picker → new live chat seeded.
    Repeat for Cursor + OpenCode source labels. Screenshot the sync-toggle ON and
    a recently-synced transcript that ends with an assistant message.

---

## 4. Definition of done (whole run)

- Every `[ ]` above is `[x]` with: analyze clean, changed-file tests green,
  Sentinel addressed, and an ADB screenshot saved under
  `docs/test-reports/screenshots/2026-06-05-*`.
- Every server-coupled item that couldn't be redeployed is captured as a clear
  `### Needs server redeploy` / `### Deferred to human` note in this PRD (or the
  tracker) so the human can finish it in the morning.
- The batch tracker `docs/GOCODE_UX_FIX_BATCH_2026-06-04.md` is updated
  (`☐ → ☑`) for each issue as it lands.
- No logout / `pm clear` / uninstall happened on the emulator.
- All work committed (one focused commit per task); nothing left uncommitted.

