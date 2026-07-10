# GoCode / PocketHands — Full E2E Test-AND-Fix PRD

> **Loop kind:** Homer (OpenAI-endpoint Ralph loop) with MCP enabled.
> **Worker model:** `cc/claude-fable-5` · **Fallback:** `cc/claude-opus-4-8`
> **Endpoint:** `https://ai.jeltechsolutions.com/v1`
> **Mandate:** This is NOT a test-only pass. For every feature: **TEST it → if it
> misbehaves, FIX the code → rebuild/redeploy to the device → RE-TEST → repeat
> until the observed behaviour matches the expected result.** A task is only
> checked off when the real, on-device (or on-web) behaviour is correct AND
> `flutter test` + `flutter analyze` are green.

## Mission

Exhaustively exercise the GoCode Flutter app (`pockethands/`) on a **real
attached Android device/emulator** using the **Marionette MCP** (Flutter-native
driving) and **`agent-browser`** (web / GitHub / GitLab OAuth flows), covering
**every feature and every page** the app presents. Where a feature is broken,
mis-wired, crashes, renders wrong, or does not do what the UI promises, **fix
it in the Dart code**, rebuild, redeploy, and re-test. Rinse and repeat until
the expected result is achieved.

The device is already attached and signed into **GitHub and GitLab**, and is
capable of **offline mode**. Use it. Real network actions (git push/pull,
deploys, BYOK model calls) are expected and in-scope.

## Environment (given — do not re-derive)

- **Primary test device:** **PHYSICAL Android `RF8R11D6J9T`** (Samsung SM G780F,
  Android 13 / API 33) — signed in as `@joseph-lewis`, server healthy. **Use this
  device for ALL tasks**, and it is REQUIRED for the local on-device AI (H1–H6)
  and offline-mode tasks (emulators can't run the GGUF llama.cpp engine). Launch:
  `cd pockethands && flutter run -d RF8R11D6J9T --debug` and read the VM service
  URI for Marionette. Secondary/parallel: emulators `emulator-5554` (API 31),
  `emulator-5556` (API 34).
- **App id:** `com.jeltechsolutions.pockethands`.
- **Repo:** this worktree. Flutter project lives in `pockethands/`.
- **Marionette needs a running debug app + its VM service URI.** Standard launch:
  `cd pockethands && flutter run -d emulator-5554 --debug` — capture the
  `ws://127.0.0.1:PORT/xxxx/ws` VM service URI from stdout, then Marionette
  `connect` to it. Keep the app running across tasks; only relaunch after a
  code change + rebuild.
- **Signed in already:** GitHub + GitLab sessions exist on the device/Chrome.
  Do NOT sign out unless a task explicitly tests logout (and then sign back in).
- **Test account free BYOK providers** to exercise: Groq, OpenRouter, Google
  Gemini, Cerebras, NVIDIA NIM, OpenCode Zen (all free-tier, in
  `llm_provider.dart` → `byoKeyFree`).

## How to run each task (the test→fix→retest contract)

For EVERY tracker task below:

1. **Arrange:** ensure the debug app is running on `emulator-5554` and Marionette
   is `connect`ed. Navigate to the relevant screen.
2. **Act + Observe:** drive the exact user flow via Marionette
   (`getScreenDescription` → `tap` / `enterText` / `scroll` / `pressBack` →
   `takeScreenshot`). For web/OAuth flows use `agent-browser` (headless first).
3. **Assert:** compare observed behaviour to the **Expected** line in the task.
   Save a screenshot to `docs/test-reports/e2e-2026-07-07/screenshots/`.
4. **If PASS:** record a one-line PASS note in
   `docs/test-reports/e2e-2026-07-07/REPORT.md` (append), check the box, commit.
5. **If FAIL:** this is where the loop earns its keep —
   a. Root-cause it (read the widget + provider + service code).
   b. **Fix the Dart code.** Real fix, not a test stub.
   c. Rebuild (`flutter run` hot-restart, or full rebuild for native changes).
   d. **Re-test the same flow** on the device.
   e. Loop a–d until observed == Expected.
   f. Then run the gates (`flutter test`, `flutter analyze`), record the
      bug + fix in REPORT.md, check the box, commit
      `homer(iter-NNN): fix <feature> — <root cause> (E2E verified on device)`.

**Never check a box on a feature you could not actually drive to the expected
result.** If a feature is genuinely un-testable on this device (e.g. needs a
physical camera the emulator lacks), record WHY in REPORT.md, add a FOLLOW-UP
line, and move on — do not fake a pass.

---

## Tasks (each is a full test→fix→retest cycle)

### A. Setup & harness

- [ ] **A1 — Build & launch app on device.** `flutter run -d emulator-5554 --debug` builds cleanly and the app boots to a first screen (onboarding if signed-out, Home if signed-in). Capture the VM service URI and Marionette `connect`. **Expected:** app installs as `com.jeltechsolutions.pockethands`, boots without a red-screen/crash, Marionette returns a widget tree.
- [ ] **A2 — Create the E2E report skeleton.** Create `docs/test-reports/e2e-2026-07-07/REPORT.md` with a header + empty Screens/Issues tables and a `screenshots/` dir. **Expected:** file exists, committed.

### B. Auth & onboarding

- [ ] **B1 — GitHub OAuth sign-in.** If signed out, drive the onboarding GitHub button through the OAuth callback (`agent-browser` for the web leg, using the device's existing GitHub session). **Expected:** returns to app with a 30-day JWT, onboarding advances to the default-model step. Fix any callback/redirect/token-capture bug.
- [ ] **B2 — GitLab OAuth sign-in.** Same for the GitLab provider button (device is signed into GitLab). **Expected:** GitLab JWT captured, provider linked.
- [ ] **B3 — Onboarding default-model pick + completion.** Complete the 3-step wizard (Welcome → sign-in → default-model). **Expected:** onboarding-complete flag flips, router lands on Home; relaunch does NOT re-show onboarding.
- [ ] **B4 — Session refresh & 401 handling.** Verify a background token refresh keeps the session; a forced 401 (e.g. revoke) signs out to onboarding cleanly (no crash, cache wiped). **Expected:** graceful sign-out + redirect.

### C. Home shell & navigation

- [ ] **C1 — Bottom nav tabs.** Tap through Home / Projects / Autopilot / Settings. **Expected:** each tab shows its screen, `IndexedStack` preserves scroll, re-tap active tab is a no-op, nav bar hidden on pushed detail routes.
- [ ] **C2 — Home AppBar chrome.** Server-status pill (green/amber/red), GoCode wordmark, Notify chip (self-hides until ≥1 connected agent), Settings gear, account avatar (GitHub image + initials fallback). **Expected:** all render + tap to correct destinations; status dot reflects real server reachability.
- [ ] **C3 — Home body.** Greeting card, Ralph/Autopilot status strip, search bar (filters recent chats + projects), "New chat" button, recent-chats + recency-sorted-projects lists. **Expected:** lists populate from real data, search filters live, New chat opens the picker.

### D. New chat & conversation core

- [ ] **D1 — New chat under a repo.** From the New Chat picker, pick a GitHub repo → branch picker → land in ChatScreen; sandbox warms in background. **Expected:** chat opens, branch chip shows the picked branch, sandbox reaches READY.
- [ ] **D2 — Local-first "New Project".** Pick "New Project" → straight to ChatScreen; sandbox `git init`s on warmup. **Expected:** local project usable, push-provider drawer available for later publish.
- [ ] **D3 — Send a message (normal).** Type + tap Send while idle. **Expected:** message posts via `/send-message`, agent responds, turn renders. **This must actually make a change / get a real agent response.**
- [ ] **D4 — Hold-to-Autopilot send.** Long-press Send. **Expected:** starts a Ralph/Autopilot loop on a `ralph/*` branch; Autopilot pill + roof banner appear.
- [ ] **D5 — Pending-message queue.** Send while agent is `running` → queues (max 10); edit/delete/reorder a queued message. **Expected:** queue bar behaves, flushes when idle.
- [ ] **D6 — Attach image/file.** Camera / library / file / paste-from-clipboard sheet. **Expected:** attachment attaches + uploads (emulator: use library/file/paste; note camera limitation if any).
- [ ] **D7 — Mic / voice input.** Hold the composer mic button. **Expected:** records → transcribes → inserts text (NOTE: `mic_button_service.dart` is a stub on the sandbox — if it returns empty on-device, FIX so real on-device speech_to_text works, or document the native-build boundary precisely with a FOLLOW-UP).
- [ ] **D8 — Model badge swap.** Tap the model badge → bottom sheet (saved profiles ★ + downloaded local models) → pick another → `/switch_profile`. **Expected:** active model changes, badge updates, next turn uses it.
- [ ] **D9 — Branch chip.** Tap → searchable `/git/branches` → switch branch. **Expected:** sandbox switches branch, chip updates.

### E. Git integration (must really push & pull)

- [ ] **E1 — Git Pull.** Tap Pull in the git bar. **Expected:** `POST /git/pull` runs, remote changes land in the sandbox, UI confirms.
- [ ] **E2 — Git Push.** Make a real change in a chat, tap Push. **Expected:** `POST /git/push` pushes a commit to the remote (GitHub); verify the commit appears on the remote branch. **Prove it can push.**
- [ ] **E3 — Review & Merge (Autopilot branch).** For a mergeable `ralph/*` branch, use Review & Merge. **Expected:** merges/creates PR per publish-mode; protected-branch guard respected.
- [ ] **E4 — Local-first publish.** For a local `New Project`, use the push-provider drawer + repo-name dialog to publish to GitHub/GitLab. **Expected:** a new remote repo is created and the branch pushed.

### F. Notify settings — incl. "push on every prompt"

- [ ] **F1 — Auto-push after every prompt.** In NotifySettings, enable the "Auto-push after every prompt" master switch (`notify-autopush-switch`), accept the first-enable confirm dialog. Then send a prompt in a chat. **Expected:** after the agent turn, a commit is auto-pushed to git per the configured branch/commit-mode. **This is the headline setting — prove the auto-push actually fires on every prompt.**
- [ ] **F2 — Default branch + protected-branch guard.** Set a default branch (`notify-branch-tile`); verify the "Allow auto-push to main/master" guard (`notify-allow-protected-switch`) blocks pushes to main when OFF and allows when ON. **Expected:** guard enforced.
- [ ] **F3 — Commit-message modes.** Cycle AI / Auto / Plain (`notify-commit-mode-tile`) and verify the pushed commit message matches the chosen mode. **Expected:** correct message style per mode.
- [ ] **F4 — Per-project overrides.** Set a per-project notify override; verify it wins over global. **Expected:** override honored for that repo.
- [ ] **F5 — "What gets notified" switches.** Toggle each of Finished / Error / Needs-you / Loop-completed / Loop-halted (`notify-kind-*`) + Minimum-duration picker. Trigger the matching event and confirm a notification fires only when enabled + past min-duration. **Expected:** each kind gates correctly.
- [ ] **F6 — Desktop notifications + sound.** Toggle desktop-notification switch + sound; send test push (`notify-test-push-button`). **Expected:** test push received; toggles respected.
- [ ] **F7 — Quiet hours.** Set quiet-hours window; verify notifications suppressed inside the window. **Expected:** suppression honored.
- [ ] **F8 — Connected machines.** Rename (inline, `PATCH /notify/keys/{id}`) + revoke a connected machine; "Connect another machine". **Expected:** rename persists, revoke removes it.

### G. BYOK / BYO-LLM free providers

- [ ] **G1 — Add each free BYOK provider.** Via Provider Picker → Credentials → Select-Models wizard, add and validate a working profile for EACH free-tier provider available on the account: Groq, OpenRouter, Google Gemini, Cerebras, NVIDIA NIM, OpenCode Zen. **Expected:** `/v1/models` discovery succeeds, ≥1 model profile saved per provider. Fix any credentials-form/base-url/discovery bug. (If a provider needs a key not on the account, note it as a documented skip — don't fake it.)
- [ ] **G2 — Use a BYOK model in a chat.** Switch the active model to a free BYOK profile and send a prompt. **Expected:** the model actually responds through the BYOK provider (real completion).
- [ ] **G3 — "Other (OpenAI-compatible)" provider.** Add a custom base-URL provider (e.g. point at a local LM Studio/Ollama). **Expected:** discovery + a working profile.
- [ ] **G4 — Autopilot role models (worker/oracle/prime).** In the Autopilot models / role-cascade screens, assign BYOK models to Worker/Oracle/Oracle-Prime + a cascade fallback. **Expected:** selections persist and are used by an Autopilot run.

### H. On-device models & offline mode

- [ ] **H1 — Download an on-device model.** In Model Manager, download a small GGUF model (respect device capability gating + HF token tile if needed). **Expected:** download completes + verifies, disk usage updates, model shows as available.
- [ ] **H2 — `localModelEnabledProvider` reactivity.** Confirm local-model features turn ON only after ≥1 model is downloaded (reactive via drift stream), OFF after deleting all. **Expected:** provider flips correctly without app restart.
- [ ] **H3 — Offline chat (local lane).** Put the device in offline/airplane mode; start/continue a `local:`-prefixed chat backed by the downloaded model. **Expected:** on-device inference answers with NO network; conversation persists in drift; never attempts sync.
- [ ] **H4 — Offline continue decision.** From a server chat while offline, exercise `offline_continue_decision` → `openLocalChat` (model present) vs `getModel`/`signInRequired`. **Expected:** the correct branch is taken and the UI matches.
- [ ] **H5 — Project offline toggle + files.** Toggle a project offline; verify offline files service + connection tri-state (green/amber/red) behave. **Expected:** offline project usable, status accurate.
- [ ] **H6 — Delete model reclaims space.** Delete a downloaded model. **Expected:** disk reclaimed, local features gate off if it was the last model.

### I. Deploy / install targets

- [ ] **I1 — Web build & deploy.** "Install (Web)" on a project: SSE clone→detect→build→publish→live at `https://<slug>`. **Expected:** deploy succeeds, Open menu shows the live URL + deployed-at/expires-in. Fix any build/detect/publish bug. On failure, verify the "Send to AI" self-heal card feeds the error back.
- [ ] **I2 — Web Update / redeploy (dedup).** Redeploy the same repo. **Expected:** reuses the slug (dedup via `deployedSiteForRepo`), refreshes expiry, Open button reflects new deploy.
- [ ] **I3 — Auto-deploy on push.** Connect a GitHub App or GitLab project, enable `autoDeployEnabled`, push a change. **Expected:** a push triggers a redeploy; Open menu shows "Auto-deploy: ON (branch main) — last deployed `<sha7>`".
- [ ] **I4 — APK build & install.** "Install (APK)": build an Android APK and install on-device; crash watcher active. **Expected:** APK installs + launches; a crash is detected/reported if it occurs.
- [ ] **I5 — Multi-target install picker.** Verify the Web-vs-APK picker offers the right targets for the project type. **Expected:** correct affordances.

### J. Resume, sync & IDE chats

- [ ] **J1 — Resume a server chat.** Close + reopen a server conversation. **Expected:** resumes from cache, history + pagination + scroll position correct, can continue the conversation.
- [ ] **J2 — Sync my IDE chat toggle.** Enable the "Sync my IDE chat" toggle (`ide-chat-sync-toggle`), accept the data-export dialog. **Expected:** IDE chats appear in IdeChatsListScreen.
- [ ] **J3 — View + Continue an IDE chat.** Open an external IDE chat (read-only viewer), then "Continue in GoCode". **Expected:** resolves repo, stages a resume seed, warms a fresh sandbox, and the continued chat carries the prior context (resume summarizer). Offline: opens a local chat instead. Fix any "conversation not found" / seed / summarizer bug.
- [ ] **J4 — Resumed-chat pagination & scroll.** In a long resumed chat, scroll up to page older turns. **Expected:** older messages load, no jump/duplication (per the RESUMED_CHAT_PAGINATION doc).

### K. Remaining settings & pages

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

### L. Cross-cutting

- [ ] **L1 — Active Runs (Autopilot tab) polling.** With a live Autopilot loop, verify the Active Runs list polls (5s), shows status pills, pull-to-refresh, tap→ChatScreen. **Expected:** live status accurate.
- [ ] **L2 — Ralph/Autopilot dashboard suite.** Dashboard / Stream (live) / Progress (report) / Queue / Archives for a project. **Expected:** each renders real loop state; Stream tails live; Queue add/remove works.
- [ ] **L3 — Full-app regression gate.** After all fixes: `flutter test` (283+ tests) and `flutter analyze` both fully green. **Expected:** zero failing tests, zero analyzer issues. Any regression introduced by a fix in A–L must be resolved here.
- [ ] **L4 — Final E2E report.** Complete `docs/test-reports/e2e-2026-07-07/REPORT.md`: every screen tested (pass/fix table), every bug found + fix + screenshot, and a summary count. **Expected:** comprehensive, accurate report committed.

## Definition of done

Every box above checked, each backed by (a) real on-device/on-web verification
of the Expected behaviour, (b) a code fix where behaviour was wrong, (c) green
`flutter test` + `flutter analyze`, and (d) a REPORT.md entry. The app's every
feature and page has been tested AND fixed to the expected result.
