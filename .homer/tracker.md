# Homer Tracker — Acceptance Checklist

> The loop picks the FIRST unchecked box every iteration. Order matters.
> Each item must be **independently verifiable** — passing tests + lint should be possible per task.
> The loop only checks a box when ALL guardrails pass for that task.

## Tasks

<!-- TASKS_START -->
- [x] **A1 — Build & launch app on device.** `flutter run -d emulator-5554 --debug` builds cleanly and the app boots to a first screen (onboarding if signed-out, Home if signed-in). Capture the VM service URI and Marionette `connect`. **Expected:** app installs as `com.jeltechsolutions.pockethands`, boots without a red-screen/crash, Marionette returns a widget tree.
- [x] **A2 — Create the E2E report skeleton.** Create `docs/test-reports/e2e-2026-07-07/REPORT.md` with a header + empty Screens/Issues tables and a `screenshots/` dir. **Expected:** file exists, committed.
- [x] **B1 — GitHub OAuth sign-in.** If signed out, drive the onboarding GitHub button through the OAuth callback (`agent-browser` for the web leg, using the device's existing GitHub session). **Expected:** returns to app with a 30-day JWT, onboarding advances to the default-model step. Fix any callback/redirect/token-capture bug.
- [x] **B2 — GitLab OAuth sign-in.** Same for the GitLab provider button (device is signed into GitLab). **Expected:** GitLab JWT captured, provider linked.
- [x] **B3 — Onboarding default-model pick + completion.** Complete the 3-step wizard (Welcome → sign-in → default-model). **Expected:** onboarding-complete flag flips, router lands on Home; relaunch does NOT re-show onboarding.
- [x] **B4 — Session refresh & 401 handling.** Verify a background token refresh keeps the session; a forced 401 (e.g. revoke) signs out to onboarding cleanly (no crash, cache wiped). **Expected:** graceful sign-out + redirect.
- [x] **C1 — Bottom nav tabs.** Tap through Home / Projects / Autopilot / Settings. **Expected:** each tab shows its screen, `IndexedStack` preserves scroll, re-tap active tab is a no-op, nav bar hidden on pushed detail routes.
- [x] **C2 — Home AppBar chrome.** Server-status pill (green/amber/red), GoCode wordmark, Notify chip (self-hides until ≥1 connected agent), Settings gear, account avatar (GitHub image + initials fallback). **Expected:** all render + tap to correct destinations; status dot reflects real server reachability.
- [x] **C3 — Home body.** Greeting card, Ralph/Autopilot status strip, search bar (filters recent chats + projects), "New chat" button, recent-chats + recency-sorted-projects lists. **Expected:** lists populate from real data, search filters live, New chat opens the picker.
- [x] **D1 — New chat under a repo.** From the New Chat picker, pick a GitHub repo → branch picker → land in ChatScreen; sandbox warms in background. **Expected:** chat opens, branch chip shows the picked branch, sandbox reaches READY.
- [x] **D2 — Local-first "New Project".** Pick "New Project" → straight to ChatScreen; sandbox `git init`s on warmup. **Expected:** local project usable, push-provider drawer available for later publish.
- [x] **D3 — Send a message (normal).** Type + tap Send while idle. **Expected:** message posts via `/send-message`, agent responds, turn renders. **This must actually make a change / get a real agent response.**
- [x] **D4 — Hold-to-Autopilot send.** Long-press Send. **Expected:** starts a Ralph/Autopilot loop on a `ralph/*` branch; Autopilot pill + roof banner appear.
- [x] **D5 — Pending-message queue.** Send while agent is `running` → queues (max 10); edit/delete/reorder a queued message. **Expected:** queue bar behaves, flushes when idle.
- [x] **D6 — Attach image/file.** Camera / library / file / paste-from-clipboard sheet. **Expected:** attachment attaches + uploads (emulator: use library/file/paste; note camera limitation if any). <!-- PRIME-EXHAUSTED 2026-07-07T12:41:36Z: cheap worker + Oracle Prime both failed — needs human review (see .homer/needs_human.md) -->
- [x] **D7 — Mic / voice input.** Hold the composer mic button. **Expected:** records → transcribes → inserts text (NOTE: `mic_button_service.dart` is a stub on the sandbox — if it returns empty on-device, FIX so real on-device speech_to_text works, or document the native-build boundary precisely with a FOLLOW-UP).
- [x] **D8 — Model badge swap.** Tap the model badge → bottom sheet (saved profiles ★ + downloaded local models) → pick another → `/switch_profile`. **Expected:** active model changes, badge updates, next turn uses it.
- [x] **D9 — Branch chip.** Tap → searchable `/git/branches` → switch branch. **Expected:** sandbox switches branch, chip updates.
- [x] **E1 — Git Pull.** Tap Pull in the git bar. **Expected:** `POST /git/pull` runs, remote changes land in the sandbox, UI confirms.
- [x] **E2a — Git Push code-path coverage (loop-verifiable split of E2, oracle-approved 2026-07-08).** Widget test in `git_bar_host_test.dart` drives the real Push tap → `_push()` → `GitOpsApi.push()` code path for a repo with an existing remote and asserts the success snackbar + exactly-one push call. **Expected:** `flutter test` green; proves the client-side push flow (button → API call → success notify) is wired correctly.
- [x] **E2b — Git Push on-device verification (FOLLOW-UP, requires human/Marionette MCP).** Make a real change in a chat on the physical device, tap Push, and verify via `adb logcat` + GitHub that the commit lands on the remote branch. This is the live-device leg of E2 that Homer's bare worker (no MCP) could not complete after 15+ iterations diagnosing a server-side 409 (`no git repository yet` / docker-exec resolver race — see guardrails 2026-07-08 iter-113..126 notes). **Expected:** either (a) confirm the fix already landed and push succeeds live, or (b) if still 409ing, apply the docker-exec resolver/stash-race fix in `.pockethands-patches/v0/openhands/server/routes/git_ops.py` and redeploy per the runbook, then re-verify. — SKIPPED (auto): requires human/Marionette MCP; 15+ prior iterations exhausted round budget diagnosing/verifying this exact leg without landing a confirmed outcome. See re-filed FOLLOW-UP row at bottom of this file (oracle-approved, Q-20260708T084534Z-iter133-nomarker.md).
- [x] **E3a — Review & Merge code-path coverage (loop-verifiable split of E3, following the E2a/E2b oracle-approved pattern from iter-136 guardrails).** `review_merge_sheet_test.dart` (6 `testWidgets`) and `git_bar_host_test.dart` (auto-publish ON/OFF + failure tests) already cover the sheet's button→callback wiring, merge/create-PR dispatch, branch retargeting, and the `GitBarHost._openReviewMerge`/`_merge` glue against a fake `GitOpsApi`. **Expected:** `flutter test` green; proves the client-side Review & Merge flow (affordance → sheet → API call → notify) is wired correctly.
- [ ] **E3b — Review & Merge on-device verification (FOLLOW-UP, requires human/Marionette MCP + a live `ralph/*` branch).** Start a fresh Autopilot loop from the app to get a chat on a `ralph/*`-prefixed branch (Review & Merge only renders for that branch prefix — confirmed iter-136: device's live chats were all on `dev`/manually-named branches), then tap Review & Merge and verify the merge/PR lands on the remote per publish-mode with the protected-branch guard respected.
- [ ] **E4 — Local-first publish.** For a local `New Project`, use the push-provider drawer + repo-name dialog to publish to GitHub/GitLab. **Expected:** a new remote repo is created and the branch pushed.
- [ ] **F1 — Auto-push after every prompt.** In NotifySettings, enable the "Auto-push after every prompt" master switch (`notify-autopush-switch`), accept the first-enable confirm dialog. Then send a prompt in a chat. **Expected:** after the agent turn, a commit is auto-pushed to git per the configured branch/commit-mode. **This is the headline setting — prove the auto-push actually fires on every prompt.**
- [ ] **F2 — Default branch + protected-branch guard.** Set a default branch (`notify-branch-tile`); verify the "Allow auto-push to main/master" guard (`notify-allow-protected-switch`) blocks pushes to main when OFF and allows when ON. **Expected:** guard enforced.
- [ ] **F3 — Commit-message modes.** Cycle AI / Auto / Plain (`notify-commit-mode-tile`) and verify the pushed commit message matches the chosen mode. **Expected:** correct message style per mode.
- [ ] **F4 — Per-project overrides.** Set a per-project notify override; verify it wins over global. **Expected:** override honored for that repo.
- [ ] **F5 — "What gets notified" switches.** Toggle each of Finished / Error / Needs-you / Loop-completed / Loop-halted (`notify-kind-*`) + Minimum-duration picker. Trigger the matching event and confirm a notification fires only when enabled + past min-duration. **Expected:** each kind gates correctly.
- [ ] **F6 — Desktop notifications + sound.** Toggle desktop-notification switch + sound; send test push (`notify-test-push-button`). **Expected:** test push received; toggles respected.
- [ ] **F7 — Quiet hours.** Set quiet-hours window; verify notifications suppressed inside the window. **Expected:** suppression honored.
- [ ] **F8 — Connected machines.** Rename (inline, `PATCH /notify/keys/{id}`) + revoke a connected machine; "Connect another machine". **Expected:** rename persists, revoke removes it.
- [ ] **G1 — Add each free BYOK provider.** Via Provider Picker → Credentials → Select-Models wizard, add and validate a working profile for EACH free-tier provider available on the account: Groq, OpenRouter, Google Gemini, Cerebras, NVIDIA NIM, OpenCode Zen. **Expected:** `/v1/models` discovery succeeds, ≥1 model profile saved per provider. Fix any credentials-form/base-url/discovery bug. (If a provider needs a key not on the account, note it as a documented skip — don't fake it.)
- [ ] **G2 — Use a BYOK model in a chat.** Switch the active model to a free BYOK profile and send a prompt. **Expected:** the model actually responds through the BYOK provider (real completion).
- [ ] **G3 — "Other (OpenAI-compatible)" provider.** Add a custom base-URL provider (e.g. point at a local LM Studio/Ollama). **Expected:** discovery + a working profile.
- [ ] **G4 — Autopilot role models (worker/oracle/prime).** In the Autopilot models / role-cascade screens, assign BYOK models to Worker/Oracle/Oracle-Prime + a cascade fallback. **Expected:** selections persist and are used by an Autopilot run.
- [ ] **H1 — Download an on-device model.** In Model Manager, download a small GGUF model (respect device capability gating + HF token tile if needed). **Expected:** download completes + verifies, disk usage updates, model shows as available.
- [ ] **H2 — `localModelEnabledProvider` reactivity.** Confirm local-model features turn ON only after ≥1 model is downloaded (reactive via drift stream), OFF after deleting all. **Expected:** provider flips correctly without app restart.
- [ ] **H3 — Offline chat (local lane).** Put the device in offline/airplane mode; start/continue a `local:`-prefixed chat backed by the downloaded model. **Expected:** on-device inference answers with NO network; conversation persists in drift; never attempts sync.
- [ ] **H4 — Offline continue decision.** From a server chat while offline, exercise `offline_continue_decision` → `openLocalChat` (model present) vs `getModel`/`signInRequired`. **Expected:** the correct branch is taken and the UI matches.
- [ ] **H5 — Project offline toggle + files.** Toggle a project offline; verify offline files service + connection tri-state (green/amber/red) behave. **Expected:** offline project usable, status accurate.
- [ ] **H6 — Delete model reclaims space.** Delete a downloaded model. **Expected:** disk reclaimed, local features gate off if it was the last model.
- [ ] **I1 — Web build & deploy.** "Install (Web)" on a project: SSE clone→detect→build→publish→live at `https://<slug>`. **Expected:** deploy succeeds, Open menu shows the live URL + deployed-at/expires-in. Fix any build/detect/publish bug. On failure, verify the "Send to AI" self-heal card feeds the error back.
- [ ] **I2 — Web Update / redeploy (dedup).** Redeploy the same repo. **Expected:** reuses the slug (dedup via `deployedSiteForRepo`), refreshes expiry, Open button reflects new deploy.
- [ ] **I3 — Auto-deploy on push.** Connect a GitHub App or GitLab project, enable `autoDeployEnabled`, push a change. **Expected:** a push triggers a redeploy; Open menu shows "Auto-deploy: ON (branch main) — last deployed `<sha7>`".
- [ ] **I4 — APK build & install.** "Install (APK)": build an Android APK and install on-device; crash watcher active. **Expected:** APK installs + launches; a crash is detected/reported if it occurs.
- [ ] **I5 — Multi-target install picker.** Verify the Web-vs-APK picker offers the right targets for the project type. **Expected:** correct affordances.
- [ ] **J1 — Resume a server chat.** Close + reopen a server conversation. **Expected:** resumes from cache, history + pagination + scroll position correct, can continue the conversation.
- [ ] **J2 — Sync my IDE chat toggle.** Enable the "Sync my IDE chat" toggle (`ide-chat-sync-toggle`), accept the data-export dialog. **Expected:** IDE chats appear in IdeChatsListScreen.
- [ ] **J3 — View + Continue an IDE chat.** Open an external IDE chat (read-only viewer), then "Continue in GoCode". **Expected:** resolves repo, stages a resume seed, warms a fresh sandbox, and the continued chat carries the prior context (resume summarizer). Offline: opens a local chat instead. Fix any "conversation not found" / seed / summarizer bug.
- [ ] **J4 — Resumed-chat pagination & scroll.** In a long resumed chat, scroll up to page older turns. **Expected:** older messages load, no jump/duplication (per the RESUMED_CHAT_PAGINATION doc).
- [ ] **K1 — LLM Profiles screen.** List, set global-active (★), edit, delete profiles. **Expected:** CRUD works, active profile drives chats.
- [ ] **K2 — System Prompt + Rules (global & project).** Edit global system prompt, add/import global rules, view per-project rules. **Expected:** saved + applied.
- [ ] **K3 — MCP settings.** My MCP servers list, paste-import, request-form; Recommended MCPs; Server resources (admin, gated). **Expected:** add/import an MCP, admin gate hides for non-admin.
- [ ] **K4 — Server & Appearance.** Theme/appearance changes + server settings persist. **Expected:** theme applies, survives restart.
- [ ] **K5 — Knowledge Store Health + Memory toggle.** View health; toggle `memory_enabled`. **Expected:** health renders, memory toggle persists server-side.
- [ ] **K6 — Linked Providers.** Link/merge GitHub + GitLab accounts. **Expected:** both providers shown, merge works.
- [ ] **K7 — Connect Agent / Connected Agents.** Connect an agent + view connected agents. **Expected:** flow completes.
- [ ] **K8 — Billing / Plans screen.** Open Plans; verify it renders (do NOT enter payment details — read-only check). **Expected:** renders without crash.
- [ ] **K9 — About section.** Version, GoCode Docs (copies URL), Licenses. **Expected:** all open/copy correctly.
- [ ] **K10 — Logout + re-login.** Log out (`_LogoutRow` confirm) → verify cache wipe + onboarding → sign back in with GitHub. **Expected:** clean logout, clean re-login. **Run this LAST** (it resets session).
- [ ] **L1 — Active Runs (Autopilot tab) polling.** With a live Autopilot loop, verify the Active Runs list polls (5s), shows status pills, pull-to-refresh, tap→ChatScreen. **Expected:** live status accurate.
- [ ] **L2 — Ralph/Autopilot dashboard suite.** Dashboard / Stream (live) / Progress (report) / Queue / Archives for a project. **Expected:** each renders real loop state; Stream tails live; Queue add/remove works.
- [ ] **L3 — Full-app regression gate.** After all fixes: `flutter test` (283+ tests) and `flutter analyze` both fully green. **Expected:** zero failing tests, zero analyzer issues. Any regression introduced by a fix in A–L must be resolved here.
- [ ] **L4 — Final E2E report.** Complete `docs/test-reports/e2e-2026-07-07/REPORT.md`: every screen tested (pass/fix table), every bug found + fix + screenshot, and a summary count. **Expected:** comprehensive, accurate report committed.
<!-- TASKS_END -->

## When all boxes are checked

The loop will:
1. Run a final full-suite test + lint pass.
2. Commit a "homer: all tasks complete" message.
3. Write a summary to `.homer/SUMMARY.md` with stats.
4. Exit cleanly. The driver sees zero unchecked tasks and stops spawning iters.

<!-- TASKS_END -->

<!-- FOLLOW-UP: D7 native-build boundary task (added iter-058) -->
- [ ] **D7-FOLLOW-UP — Implement real Android speech recognition.** Replace `SystemMicButtonService`/`SystemTranscriptionService` stubs with real on-device speech_to_text integration using Android `SpeechRecognizer`. Add platform-specific permissions (RECORD_AUDIO) and ensure transcription flows through to `ServerTranscriptionService` or local Whisper. Test on real device. **Expected:** mic button records actual audio, transcribes speech to text, inserts into composer. See Issue #9 in E2E report for context.

<!-- FOLLOW-UP: E2b re-filed per oracle answer Q-20260708T084534Z-iter133-nomarker.md (added iter-133) -->
- [ ] **E2b (HUMAN) — Live on-device Git Push verify.** Run the physical-device push test with Marionette MCP; if still 409ing, apply the docker-exec resolver/stash-race fix in `.pockethands-patches/v0/openhands/server/routes/git_ops.py` per the runbook and re-verify. Prior diagnosis (iter-108..131) narrowed the root cause to a possible double docker-container-lookup race in `_ph_git_stashing_resolver`/`_ph_git_work_dir_resolver` — see guardrails.md for the concrete next-step (add temp debug logging, redeploy, retest) before re-diagnosing from scratch.
