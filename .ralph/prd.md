# PocketHands — Full Test Plan (post UX bug-fix batch, 2026-05-30)

> **Status**: Drafted 2026-05-30 by Claude/Cursor for an AI testing agent (Ralph / Homer / a Marionette+Playwright driver).
> **Purpose**: (A) Verify every one of the 12 UX issues from the 2026-05-29 testing pass is actually fixed and works end-to-end, AND (B) perform a full exploratory QA sweep of the ENTIRE app to catch any *other* broken, missing, dead, or non-functional behavior. Nothing should be assumed working — every screen, button, field, and flow must be exercised and confirmed to exist and function.
> **This is a TEST-ONLY PRD.** The agent is a tester, NOT a developer. Read-only on all source/data (see §0.3). The deliverable is a detailed report, not code changes.

> **Companion docs (read for context)**:
> - The fix PRD this verifies: `docs/POCKETHANDS_UX_BUGFIX_BATCH_2026-05-29.md` (tasks T-1…T-12).
> - Final verification report from the fix run: `docs/test-reports/2026-05-30-pockethands-ux-bugfix-batch-final-verification.md`.
> - Deferred upstream item note: `docs/test-reports/2026-05-30-followup-t6-upstream-affiliation-deploy-note.md`.
> - The e2e-testing rule/skill (authoritative tooling workflow): `pockethands/.openhands/microagents/e2e-testing.md` + `pockethands/skills/e2e-testing/SKILL.md`.

---

## §0 — How to run this test plan

### §0.1 Two driver options (the agent picks based on what's available)

| Target | Driver | Use when |
|---|---|---|
| **Flutter native app on Android emulator / device** | **Marionette MCP** (`server: marionette`) | The primary path — PocketHands is a native mobile app. Connect via the VM service URI from the debug console. |
| **Any web surface** (OAuth pages, the server's web client at `https://oh.jeltechsolutions.com`, Caddy health) | **Playwright MCP** (`server: playwright`) | OAuth provider pages (GitHub/GitLab authorize), the deeplink redirect chain, and the server config endpoint. |

The OAuth flows (Issues #5, #6, #11) cross from the native app INTO a browser and back via the `oh://` deeplink — those require BOTH drivers (Marionette to drive the app, Playwright/the in-app webview to observe the authorize page + redirect).

> **If neither MCP driver is connected**: follow the MCP Tool Usage Protocol — try `user-marionette` / `user-playwright` identifiers; if still unreachable, STOP and tell the user to restart the MCP server in Cursor Settings → MCP. Do NOT try to launch the **MCP servers** via shell (they're managed by Cursor's process manager). NOTE: this is different from launching the **Android emulator + `flutter run`**, which the agent SHOULD do via shell per §0.2a — those are normal processes, not MCP servers.

### §0.2 Prerequisites the human (Joseph) must provide before the agent starts

These are **human-only** and the agent must NOT attempt them itself (per the standing E2E policy). At kickoff, confirm each is ready; if not, mark the dependent sections `BLOCKED — needs <X>` and continue with everything that IS runnable:

1. **An emulator/AVD available on the machine** (so the agent can boot it per §0.2a). The agent launches the emulator + `flutter run` + connects Marionette ITSELF; Joseph only needs to step in for the fallback in §0.2a if auto-launch fails. (Not a blocking human prereq anymore — see §0.2a.)
2. **Server deployed** — is the latest overlay image (v22+ with the UX-batch backend changes) actually deployed to `https://oh.jeltechsolutions.com`? Several Issue fixes are backend/overlay and only behave correctly once deployed (see §0.5). The agent should detect deploy state, not assume it.
3. **A GitHub account** allow-listed (`joseph-lewis`) for sign-in, and a **GitLab account** (`jlewi142`) for the link/sign-in flows.
4. **At least one repo** the account owns + ideally one **shared/org repo** (to verify Issue #8/#12 "shared with me").
5. **(NEW — for TV-15 two-user isolation)** A **second, separate PocketHands user** = a *different GitHub login* (Joseph has several) that is **temporarily added to the allow-list**. Isolation is per-PocketHands-user (each GitHub login → its own `github:<id>` JWT → its own Docker sandbox); it is NOT the same as linking a 2nd GitLab account onto one user. **Prereq + AGENTS.md rule 3 caveat:** `OPENHANDS_ALLOWED_GITHUB_LOGINS` is currently gated to `joseph-lewis` only until the multi-user gate (T-D2) is green. To run TV-15 as a live check, that 2nd login must be added to `OPENHANDS_ALLOWED_GITHUB_LOGINS` on WSL first (a human/admin step). If it is NOT added, mark TV-15 `BLOCKED — needs 2nd allow-listed GitHub login`.

### §0.2a — Bring up the app: the AGENT launches the emulator + app itself

> **Guardrail exception (read first).** The standing E2E rule in `.ralph/guardrails.md` ("Ralph never boots an emulator / drives Marionette / signs into OAuth") was written for **unattended overnight** runs, where a booted emulator hits an OAuth wall the loop can't clear and hangs. **This test plan is ATTENDED** — Joseph is present and performs the two sign-in halts (§0.7). Therefore, for THIS plan, the agent IS explicitly authorized to boot the emulator, run the app, drive Marionette, and take screenshots. The only things still off-limits are the credential entry / Authorize presses (HALT-1/HALT-2) and any source/data writes (§0.3). The AI inside Ralph is fully capable of these shell steps — the prior restriction was policy for headless runs, not a capability limit.

**Two emulator setups exist** — the agent picks based on the section it's running:

- **Single emulator (default)** — used for Part A (except TV-15), Part B, and Part C. One AVD, one app instance, one Marionette connection.
- **Dual emulator, side-by-side (for TV-15 two-user isolation)** — two AVDs running at once, each app instance signed in as a DIFFERENT PocketHands user (different GitHub login). Marionette holds both VM service URIs and **switches between them** to compare the two users live, with NO logout/login churn. This is the preferred way to run TV-15 because both sessions stay alive simultaneously, so any cross-user bleed is provable in real time rather than inferred across a sign-out boundary.

#### §0.2a.1 — Single-emulator bring-up (default path)

1. **List emulators**: `emulator -list-avds` (or `flutter emulators`). Pick an available AVD (ask Joseph which if more than one and it's ambiguous).
2. **Boot it** (backgrounded, don't block): `flutter emulators --launch <avd>` OR `emulator @<avd> -no-snapshot-save &`. Poll `adb devices` until one shows `device` (not `offline`). If boot hangs >~3 min or no AVD/KVM is available → fall back to the human-assisted fallback below.
3. **Run the app** from `pockethands/`: `flutter run -d <device-id>` (backgrounded via the Shell tool with `block_until_ms: 0`; watch the terminal file for readiness).
4. **Capture the VM service URI** from the `flutter run` output — the line `A Dart VM Service ... is available at: http://127.0.0.1:<port>/<token>/`. This is what Marionette needs.
5. **Connect Marionette** to that URI: `marionette connect` with the captured VM service URI. Confirm with `getScreenDescription` that the first screen renders.
   - **Fallback (if the agent can't boot/run — no AVD, no KVM, headless CI, or `flutter run` fails):** ask Joseph to run `flutter run` from `pockethands/` and paste the VM service URI, then the agent does `marionette connect` to it. Mark the setup as "human-assisted" in the report but continue normally.
6. **Sanity check**: take one screenshot of the launch screen and confirm Marionette is driving the right app before starting the sweep.

#### §0.2a.2 — Dual-emulator bring-up (TV-15 side-by-side isolation)

> Run this when you reach TV-15 (or up front, if you want both ready from the start). Requires **two AVDs** available (a 2nd AVD can be cloned if only one exists — ask Joseph). Needs the 2nd GitHub login allow-listed (§0.2 item 5) — if it isn't, skip dual-emulator and mark TV-15 `BLOCKED`.

1. **Confirm two AVDs**: `emulator -list-avds`. If only one AVD exists, ask Joseph to create/clone a second (or accept the fallback: run TV-15 single-emulator via logout/login, noting it in the report).
2. **Boot BOTH** (each backgrounded; pick distinct ports so they don't collide):
   - `emulator @<avdA> -no-snapshot-save -port 5554 &`
   - `emulator @<avdB> -no-snapshot-save -port 5556 &`
   - Poll `adb devices` until **two** devices show `device` (e.g. `emulator-5554`, `emulator-5556`). Each emulator's `adb` serial = its name on the bus.
3. **Run the app on EACH device** (two separate `flutter run` invocations, each backgrounded with `block_until_ms: 0`, from `pockethands/`):
   - `flutter run -d emulator-5554`  → capture its VM service URI → call this **URI-A**
   - `flutter run -d emulator-5556`  → capture its VM service URI → call this **URI-B**
   - **Record both URIs in the report** (label clearly: URI-A ↔ User A ↔ emulator-5554; URI-B ↔ User B ↔ emulator-5556).
4. **Sign each instance in as a DIFFERENT user** (human does the OAuth per §0.7, once per emulator): emulator A → User A's GitHub login; emulator B → User B's (different) GitHub login. After both halts, both apps are on Home, each as its own user, both alive.
5. **Marionette connect + switch protocol**: Marionette drives ONE VM service URI at a time. To compare the two users, the agent **re-connects** Marionette to whichever URI it needs before each action and labels every screenshot with which user/emulator it came from:
   - `marionette connect <URI-A>` → `getScreenDescription` / `takeScreenshot` → (this is User A)
   - `marionette connect <URI-B>` → `getScreenDescription` / `takeScreenshot` → (this is User B)
   - Switching is just a re-`connect` to the other URI — **both apps stay running**; only Marionette's active target changes. Keep both URIs on hand for the whole TV-15 run.
   - If a `connect` to a stale URI fails (app hot-restarted → new token), re-read that instance's `flutter run` terminal for the refreshed VM service URI and reconnect. Do NOT kill the other emulator.
6. **Sanity check**: connect to URI-A, screenshot Home (User A); connect to URI-B, screenshot Home (User B); confirm the two Home screens are clearly two different users before running TV-15's comparison steps.
7. **Teardown after TV-15**: stop both `flutter run` processes and shut down both emulators (`adb -s emulator-5554 emu kill`, `adb -s emulator-5556 emu kill`), unless other dual-user checks remain.

> **Why dual-emulator beats logout/login for isolation**: with both sessions live at once, if User B's app ever shows User A's MCPs/rules/chats/knowledge, that's an unambiguous real-time leak (🔴). Logout/login could mask a leak behind cache-clearing on sign-out; side-by-side can't. TV-15's steps assume this dual setup (User A on emulator A, User B on emulator B); the single-emulator logout/login flow is the documented fallback only.

> Tool mechanics for the actual UI driving (connect → getScreenDescription → tap/enterText/scroll → takeScreenshot → pressBack) follow the **e2e-testing rule/skill** (`pockethands/.openhands/microagents/e2e-testing.md`) — this PRD says WHAT to test; that rule says HOW to call the Marionette/Playwright tools. Read it before starting.

### §0.3 READ-ONLY — the tester never modifies code or backend data

Per the e2e-testing rule: this is a strict read-only QA pass.
- ✅ Allowed: drive the UI, read source/config to confirm a root cause, read DB/logs for verification, take screenshots, write the report + screenshots under `docs/test-reports/`.
- ❌ Forbidden: edit any source file, change any DB record, call APIs/SPs directly to create/seed test data, run build/migrations, apply any fix. ALL testing goes through the app UI. If a fix is obvious, record it as a **recommendation** in the report — do not apply it.
- The ONLY writes allowed are the report markdown + screenshots under `docs/test-reports/`.

### §0.4 Speed + screenshots

- No artificial delays between actions (only wait for genuine navigation/network). See the e2e-testing rule §Speed.
- Screenshots are mandatory: every major screen + every issue. Save as real PNGs to `docs/test-reports/screenshots/2026-05-30-<screen>-<desc>-<n>.png` and reference them with relative paths in the report. Never embed raw base64 in the markdown.
- Build the report **incrementally** — create the file first, append findings as you go, update the summary counts at the end.

### §0.5 Deploy-gated vs already-shipped (CRITICAL — read before judging a "failure")

The fix run shipped Flutter changes AND backend overlay changes. Flutter changes are live in the app build immediately; **backend/overlay changes are only live once the v22+ image is rebuilt + deployed to WSL.** Before failing any backend-dependent check, the agent MUST determine deploy state and classify the result accordingly:

- **Flutter-side (testable on the device build right now)**: all UI copy, logos, the 401/403 split rendering, the paused-chat Resume UX, the GitLab onboarding button presence, the Memory toggle UI, the Sentinel model tile, the Delete-chat action, knowledge-health copy.
- **Backend/overlay (needs deploy to behave)**: GitHub username resolution (Issue #3a), provider-token persistence + repo enumeration (Issue #8/#12), the GitLab callback 302 (Issue #11 server half), the forced memory rule injection + `memory_enabled` persistence (Issue #9b), per-user auto-mine + per-user knowledge-health keying (Issue #9c / T-7v), `/web-client/config` advertising GitLab (Issue #6 server half). **2026-05-30 deploy (v25):** new-user global-MCP seeding + DBMCP-off (TV-13), the Ralph `openhands-conversation` runner inheriting per-user MCPs/rules/skills (TV-14), two-user isolation (TV-15) — all live on v25; verify against the deployed server.
- **Deferred (NOT expected to work yet — do not fail, just confirm the deferral)**: upstream `/git/repositories/search` *affiliation widening* for shared/org repos (FOLLOW-UP T-6), and the full lifecycle wiring of T-8/T-9 (the composable triggers ship in the overlay but the conversation-lifecycle call site lands at deploy time).

For each backend-dependent check, the report must state: **deploy state observed**, then PASS / FAIL-but-deploy-gated / FAIL-genuine.

### §0.6 Ground rules for the agent

- This is NOT a Ralph code loop — there are no checkboxes to flip into commits. It's a single (or resumable) testing session that produces ONE report. If run under Ralph, the "task" per tracker line is "test section X and append findings to the report"; the gate is "report section written", not "tests green".
- Do NOT halt on a single broken screen — log it and keep sweeping. The whole point is to find EVERYTHING in one pass.
- Classify severity: 🔴 Critical (broken/blocking/security), 🟡 Warning (UX/cosmetic/confusing), 🔵 Info (minor/nice-to-have).
- Cross-reference: if a bug is the same root cause as a known deferred item, link it rather than re-reporting.

### §0.7 Human-in-the-loop HALT points (the agent NEVER signs in itself)

There are exactly **two** points where the agent must STOP, hand control to Joseph, and wait for his confirmation before continuing. The agent does NOT type credentials, does NOT press "Authorize", does NOT complete any OAuth flow. (Per the standing E2E policy: the agent never signs into GitHub/GitLab itself.)

> **CRITICAL distinction:** "halt for the human to sign in" does NOT mean "skip everything around sign-in". The agent MUST fully inspect and verify the sign-in / link UI **before** handing over, and verify the **result** after the human acts. Only the actual credential entry + Authorize tap are the human's job. Everything the agent CAN check without credentials, it MUST check.

**HALT-1 — GitHub login (first auth gate, blocks the whole signed-in app).**
1. **Before halting, the agent verifies on the fresh sign-in screen (no credentials needed):**
   - BOTH "Sign in with GitHub" AND "Sign in with GitLab" buttons are present (so Joseph can choose either) — this is TV-5. *(If GitLab is missing, that's a finding — log it — but still proceed to halt so Joseph can use GitHub.)*
   - Both buttons show the **real brand logos** (GitHub mark, GitLab tanuki), not generic Material icons — TV-5 / Issue #6.
   - Hint/help copy is correct + PocketHands-branded (no "self-hosted"/"OpenHands") — TV-1.
   - Screenshot the sign-in screen and record these checks.
2. **Then HALT** with a clear message to Joseph: *"Sign-in screen verified (both provider buttons + logos present). Please sign in with GitHub now, then tell me when you're on the Home screen."*
3. **Wait** for Joseph to confirm he's signed in (don't poll forever — wait for his explicit "done"/"signed in").
4. **After he confirms, the agent resumes** and verifies the post-login result: lands on Home (not stuck on sign-in), session established, then continues the sweep (Projects, Settings, etc.).

**HALT-2 — GitLab account link (later, from Settings → Linked Providers).**
1. **Before halting, the agent verifies (no credentials needed):**
   - Settings → Linked Providers renders; GitHub row shows the username (TV-3) + real logo; there's a **Link** affordance for GitLab.
   - Starting the link opens the GitLab authorize page (the agent may navigate up to the authorize page but STOPS there — does not press Authorize).
   - Screenshot the Linked Providers screen + the authorize page.
2. **Then HALT**: *"Linked Providers verified. Please press Authorize on the GitLab page now, then tell me when it returns to the app."*
3. **Wait** for Joseph.
4. **After he confirms, the agent resumes** and verifies the result — this is the real test of TV-11: did the `oh://` deeplink redirect bring him back automatically (vs hang), and does GitLab now show as linked in Linked Providers? Record exactly what happened (auto-redirect vs manual-close-needed vs timeout).

**Everything between and around the halts is the agent's job** — it keeps testing all non-auth screens, copy, logos, navigation, etc. The halts are surgical: only the credential entry + Authorize press are deferred to Joseph.

**If run unattended (no human present):** mark HALT-1 and HALT-2 (and everything gated behind being signed in / having GitLab linked) as `BLOCKED — needs Joseph to sign in`, complete all pre-auth checks (sign-in screen logos/buttons/copy), and produce a partial report. Do NOT attempt to sign in.

---

# PART A — Targeted verification (TV-1…TV-12 UX fixes + TV-13…TV-15 the 2026-05-30 deploy)

> TV-1…TV-12 each map to an original screenshot issue from the 2026-05-29 pass. **TV-13…TV-15 verify the 2026-05-30 server deploy** (image `pockethands-openhands:e3d9abf-patches-v25`): new-user global-MCP default seeding, the Ralph `openhands-conversation` runner inheriting per-user MCPs/rules/skills, and two-user isolation. For each: do the EXACT steps, capture a screenshot, and record PASS / FAIL / FAIL-deploy-gated with evidence. The "Expected" is what the fix/deploy should have produced.

## TV-1 — No "self-hosted" / "OpenHands" in user-facing copy (Issue #1)

**Steps**:
1. Fresh launch → onboarding **Welcome** screen. Read the body copy.
2. Walk every onboarding step (Welcome → Sign in → any server-URL step → default-model step).
3. After login, open Settings and visit: Agent Config Sync, Knowledge Store Health, MCP Catalog, Settings hub "About/Docs" row, and trigger a file-upload error if feasible.
4. On any "About / Licenses" page, confirm the legal attribution block ("OpenHands (server runtime, MIT)") IS still present (it must stay).

**Expected**: NO rendered string says "self-hosted", "your OpenHands server", or "your OpenHands deployment". Welcome body reads PocketHands-as-a-service (e.g. "A native mobile client for PocketHands…", "isolated sandboxes" not "Docker sandboxes"). The ONLY "OpenHands" allowed is the licenses/attribution block + any technical `.openhands/` path strings. No subscription/billing wording.

**Fail if**: any marketing/UX string still says "self-hosted" or "OpenHands server".

## TV-2 — Test/sandbox chats in Active Runs + Delete action (Issues #2 & #4)

**Steps**:
1. Settings → Active runs. Note what's listed (the old test convos "Ping Test Request", "PONG Reply Test", "Conversation eddfe" may still appear — they are Joseph's own deploy smoke-tests, confirmed not a leak).
2. Verify there is a **Delete chat** affordance (swipe or overflow) on each row. Delete one of the test convos through the UI; confirm it disappears and stays gone after refresh.
3. Open one of the test convos → confirm sending a message no longer dumps a raw API string (cross-ref TV-12 / the paused-sandbox handling).
4. **Isolation spot-check (read-only)**: confirm Active Runs is behind the auth wall (not reachable signed-out). If a second user account is available, confirm user B does NOT see user A's convos. (If only one account, mark the cross-user check `BLOCKED — needs 2nd account` and note that the fix run's verdict was "Joseph's own convos, not a leak".)

**Expected**: Delete-chat works (Flutter, user-scoped, shipped on Active Runs AND project-detail chat list). No raw API string on send. No cross-user leak.

## TV-3 — Linked Providers: real logos + GitHub username (Issue #3)

**Steps**:
1. Settings → Linked Providers.
2. Inspect the GitHub row's TITLE.
3. Inspect both rows' ICONS.

**Expected**:
- GitHub row shows a **login handle** (e.g. `joseph-lewis`), NOT the number `42229769`. *(Backend-gated: needs the username-resolution overlay deployed. If still a number → check deploy state; if deployed-and-still-number = FAIL; if not deployed = FAIL-deploy-gated. Also confirm the Flutter all-digits fallback: even un-deployed it should fall back to showing "GitHub", never a bare number.)*
- Both rows show **real brand logos** (GitHub mark, GitLab tanuki) via the new `ProviderLogo` widget — NOT the generic `Icons.code` / tree glyph. *(Flutter-side; testable now.)*

## TV-4 — Agent Config Sync copy + non-error empty state (Issues #5 & #7)

**Steps**:
1. Settings → Agent Config Sync. Read the header blurb and the body when no project is attached.
2. Tap "Sync now" with no repo path (the common case for freeform-sandbox users).

**Expected**:
- Header says "PocketHands workspace" — NO "OpenHands per-user namespace".
- The "nothing to sync" state renders as **neutral/info copy** (not a red error banner): something like "Nothing to sync yet — start a chat from a project…". A red banner appears ONLY on a genuine sync failure (real 4xx/5xx).
- No raw `repo_path /workspace/project does not exist` string in the normal flow.

## TV-5 — Onboarding shows GitHub AND GitLab + real logos + GitLab works (Issue #6)

**Steps** (fresh install, signed out — this is the pre-HALT-1 verification, §0.7):
1. Reach the **Sign in** step.
2. Count the provider buttons and inspect their logos (real GitHub mark + GitLab tanuki, not Material icons).
3. Confirm the GitLab button is **enabled/live** (not greyed-out/disabled) — you may verify it's tappable, but do NOT complete a GitLab sign-in here yourself; the actual sign-in is Joseph's job. (The redirect-back behavior is tested at HALT-2/TV-11 when Joseph links GitLab.)
4. Then proceed to **HALT-1**: hand over for Joseph to sign in with GitHub.

**Expected**:
- TWO live buttons: "Sign in with GitHub" + "Sign in with GitLab", each with its **real brand logo**. *(GitLab button presence is server-gated on `/web-client/config` advertising `gitlab` — verify deploy/env. If the server only advertises GitHub, the safe fallback is GitHub-only; mark FAIL-deploy-gated and check that `GITLAB_OAUTH_*` env is wired + `curl https://oh.jeltechsolutions.com/api/v1/web-client/config` lists gitlab.)*
- The GitLab button is **live** (Flutter `signInWithGitLab` wired) — tapping it opens the GitLab authorize page. The redirect-back is TV-11.

## TV-6 — Projects: repos show; 403 ≠ "session expired" (Issues #8 & #12)

**Steps** (runs AFTER HALT-1, once Joseph is signed in with GitHub):
1. Open **Projects**.
2. Observe: do the user's repos list? Or "Sign-in required / session expired"? Or "No repositories found"?
3. If both providers are linked, tap the **All / GitHub / GitLab** filter chips and confirm "All" merges both providers' repos.
4. Tap a repo → confirm it opens project-detail with a "Chats" list.

**Expected**:
- After a valid login WITH a persisted provider token, Projects lists the user's repos (owned; shared/org is the deferred T-6 affiliation piece — see §C). *(Backend-gated: provider-token persistence must be deployed. If repos are empty due to missing provider token, the screen should now show the new **"Reconnect <provider>"** state — NOT the misleading "session expired".)*
- A genuine 401 (expired JWT) shows "session expired"; a 403 (provider not connected) shows "Reconnect <provider>" with an action. The two are no longer conflated. *(Flutter-side split is testable by inducing each; at minimum confirm the copy is no longer "session expired" when freshly logged in.)*
- "All" with two providers merges results.

## TV-7 — Knowledge Store Health: no "Mac" copy; isolated-vault framing (Issue #9a)

**Steps**:
1. Settings → Knowledge Store Health. Read every line of copy (both the Obsidian + MemPalace cards, the info dialogs behind the ⓘ icons, and the staleness tip).

**Expected**: NO "Mac", "launchd", "Tailscale", "Docker", or "OpenHands server" anywhere. Framed as the user's **private, isolated, auto-refreshing knowledge vault** the agent can read + add to. The old "very stale — check Mac launchd job" tip is gone; staleness now reads "refreshes automatically" (or similar passive copy). The green/yellow/red freshness dot still renders.

**Note for the report**: Joseph's vault showing "2.2k drawers / 22.3 MB" is a migration artifact for HIS account; new users must start empty (that's TV-7v, deploy/multi-user-gated).

## TV-7v — New-user knowledge isolation (Issue #9 isolation, deploy-gated)

**Steps** (only if a second/new account is available AND multi-user is enabled — otherwise mark BLOCKED):
1. Sign in as a brand-new user. Open Knowledge Store Health.

**Expected**: the new user's MemPalace reports **0 drawers** (empty) and cannot see another user's data. *(Per the fix run: per-user data isolation is structural via per-user docker volumes, BUT the health-report endpoint currently resolves a single process-level palace path and isn't per-user-keyed at request time — a documented diagnostic-reporting gap, not a data leak. So a new user MIGHT see the deploy's configured path stats until the endpoint is per-user-keyed. Record exactly what's observed; classify as the known reporting-gap follow-up, not a new bug, unless actual cross-user DATA is visible — that WOULD be 🔴 critical.)*

## TV-8 — Forced memory rule + Memory toggle that survives reinstall (Issue #9b)

**Steps**:
1. Settings → look for the **Memory** screen/toggle (`/settings/memory`). Confirm it exists and defaults **ON** for a new user.
2. Toggle Memory OFF → confirm a confirmation + that the obsidian/mempalace MCPs deprovision (cross-ref Global MCPs). Toggle back ON → restored.
3. **Persistence-across-reinstall** (human step): uninstall + reinstall + re-login as the SAME user → confirm the Memory preference is whatever it was set to (server-side, keyed to canonical user id), NOT reset to default. (Mark BLOCKED if reinstall can't be done this session.)
4. **Forced rule** (backend-gated, inspect-only): confirm via the agent's behavior or a system-prompt inspection that, with Memory ON, the agent is instructed to use obsidian + mempalace. *(The managed-block injection at the conversation lifecycle is a deploy-time wiring point — if not yet wired, mark FAIL-deploy-gated and confirm the `memory_enabled` setting + overlay tests exist.)*

**Expected**: Memory toggle present, default ON, opt-out/in works, persists server-side. Managed memory rule injected when ON (post-deploy).

## TV-9 — Auto-mine on session end / idle (Issue #9c, mostly deploy-gated)

**Steps** (mostly observational/backend):
1. After a real conversation ends (or a session goes idle), check Knowledge Store Health freshness over time — does it auto-refresh without manual action?
2. Confirm there is NO user-facing instruction to "run mempalace mine on the Mac" anywhere (cross-ref TV-7).

**Expected**: the per-user auto-mine triggers exist in the overlay (composable + tested); full lifecycle wiring (the call at conversation-end) lands at deploy time. So on a deployed server, freshness should trend green after sessions. *(If not deployed/wired → FAIL-deploy-gated; the report notes the lifecycle call site is the open follow-up. NO Mac dependency must remain.)*

## TV-10 — Sentinel model selection visible (Issue #10)

**Steps**:
1. Settings → LLM Profiles.
2. Look for a **"Default Sentinel Review Model"** tile (sibling to "Default Ralph Wiggums Loop Model").
3. Tap it → pick a profile → confirm it persists (re-open the screen, selection sticks).

**Expected**: the "Default Sentinel Review Model" tile is VISIBLE (the feature flag was flipped / self-enables) and selecting a profile persists `default_sentinel_review_profile`. Confirm it's a SEPARATE setting from the Ralph model (correcting Joseph's "did it move into the Ralph loop?" question — it did not).

## TV-11 — GitLab OAuth redirect returns to the app (no hang) (Issue #11)

**Steps** (this is **HALT-2**, §0.7 — needs Joseph + a GitLab account):
1. Agent: from Settings → Linked Providers, verify the screen (TV-3) and start the GitLab link flow up to the authorize page; screenshot it. Do NOT press Authorize.
2. **HALT** → Joseph presses **Authorize** on the GitLab page. (The agent never presses it.)
3. After Joseph acts, the agent observes the RESULT: does the in-app browser **automatically redirect back into the app** via the `oh://` deeplink and complete the link? Or does it hang spinning (the original bug)?
4. If it hangs, wait for the new **timeout** to fire (≈120s) — confirm it surfaces a retryable error ("GitLab sign-in timed out — try again"), NOT an infinite silent hang.
5. After completion, confirm the GitLab account shows as linked in Linked Providers.

**Expected**:
- Authorize → automatic redirect back into the app → link/sign-in completes (no manual browser close). *(Server-half: the GitLab callback must 302 to `oh://auth/{linked,callback}`. Backend-gated — if still hanging, check deploy state of the GitLab-302 overlay fix. The Flutter timeout is testable regardless: even un-deployed, a hang must now time out to a retryable error instead of spinning forever.)*

## TV-12 — Chat: friendly "Resume" instead of raw PAUSED string (Issue #2 send-error / #12)

**Steps**:
1. Open a conversation whose sandbox is **paused** (one of the old test convos likely is).
2. Type a message and send.

**Expected**: instead of the raw *"Sandbox is PAUSED. Use POST /api/v1/sandboxes/.../resume…"* SnackBar, the app shows a friendly message ("This sandbox is paused — Resume to keep chatting") with a working **Resume** action button. After tapping Resume, the sandbox resumes and the typed message can be sent (text was preserved). NO API paths/verbs in any copy. *(Flutter-side; testable now.)*

---

# PART A2 — 2026-05-30 server deploy verification (TV-13…TV-15)

> These three verify what shipped in image `pockethands-openhands:e3d9abf-patches-v25` (deployed 2026-05-30): all-global-MCPs-ON-by-default seeding (DBMCP off), the Ralph `openhands-conversation` runner inheriting the user's MCPs/rules/skills, and two-user isolation. All are **backend/overlay-gated** — they only behave correctly on the deployed server, so the §0.5 deploy-state probe applies. The agent verifies through the **app UI** (read-only, §0.3); container-internal `docker exec` inspection is for the human/admin to confirm root cause if a UI check fails, NOT something the read-only test agent does.

## TV-13 — New user gets all global/catalog MCPs ON by default, DBMCP OFF (2026-05-30 seeding)

**What shipped**: on a user's **first sign-in** (first settings-file creation), the server seeds their MCP opt-ins from the live catalog — every catalog MCP **ON**, with **`dbmcp` excluded** (opt-in only). Preferences then persist per-user across logout/login.

**Steps**:
1. **Best signal = a brand-new user** (a GitHub login that has NEVER signed into this server before — reuse the TV-15 2nd account if available, or any fresh allow-listed login). Sign in as that fresh user (human does the OAuth per §0.7).
2. Immediately open **Settings → Global MCPs** (`/settings/mcp`) — BEFORE toggling anything.
3. Record the **default state** of every MCP row: which are ON, which are OFF.
4. Specifically confirm **`dbmcp` is OFF** and every other catalog MCP that has a valid isolation block is **ON** (today the live set seeds as `mempalace`, `obsidian`, `playwright`, `sentinel` ON; `marionette` ON if its catalog file has an isolation block; `dbmcp` OFF).
5. Toggle one MCP OFF → confirm the opt-out confirm dialog → sign out → sign back in as the SAME user → confirm that MCP is **still OFF** (preference persisted, not reset to the default-ON).
6. Toggle `dbmcp` **ON** (opt-in) → sign out/in → confirm it **stays ON** for this user (the DBMCP-off default is only the *initial* seed, not a hard lock).

**Expected**:
- A first-time user sees **all isolation-valid catalog MCPs ON and `dbmcp` OFF** — no manual opt-in needed for the global set.
- Opt-out and opt-in **persist server-side per user** across logout/login (keyed to the canonical `github:<id>`).
- `dbmcp` is the only default-OFF MCP; it can be turned ON and stays ON.

**Fail if**: a new user lands with global MCPs OFF (seeding didn't fire); OR `dbmcp` is ON by default (rule violated); OR a toggled preference resets after re-login. *(Backend-gated: if the user signed in BEFORE this deploy, their settings file already existed so seeding won't re-fire — that's expected; test with a genuinely fresh login. Classify a pre-existing user's non-seeded state as "expected — not a first sign-in", not a bug.)*

## TV-14 — Ralph `openhands-conversation` runner inherits the user's MCPs, rules & skills (2026-05-30 runner)

**What shipped**: phone-launched Ralph loops now default to the `openhands-conversation` runner. Each iteration runs as a **user-turn into a server-managed OpenHands conversation** inside the user's own JWT-isolated Docker sandbox, using the user's **active LLM profile** ("Default Ralph Wiggums Loop Model") and — because it's the same code path as a normal chat — automatically inheriting the user's **per-user MCP set, global rules/microagents, and skills**. The inbound JWT is reused (`RALPH_OH_JWT`); no Anthropic creds / tmux involved.

**Steps** (runs AFTER HALT-1; needs a signed-in user with at least one LLM profile set as the Ralph loop model):
1. **Pre-req check (UI, read-only)**: Settings → LLM Profiles → confirm a **"Default Ralph Wiggums Loop Model"** is set (TV-10 sibling). If unset, set it (this is a normal user action, allowed). Confirm Settings → Global MCPs has a known opt-in set (from TV-13) and Settings → Global Rules has at least one rule (add a tiny identifiable rule via `/settings/rules/import` if empty — e.g. a rule that says "always start replies with the token `RALPH-RULE-OK`").
2. **Launch a Ralph loop from the app** (SB-7 Ralph Dashboard → start a loop on a small repo with a trivial PRD, e.g. "echo your available tools and active rules, then stop"). Pick the smallest/cheapest model profile to limit cost.
3. **Allow exactly ONE real iteration** to run end-to-end (this consumes a little LLM credit — that is authorized for TV-14 only). Observe via Ralph Progress (`/ralph-progress`) and the chat the loop creates.
4. **Inherited MCPs**: in the iteration's conversation, confirm the agent reports / can invoke the user's opted-in MCP tools (e.g. it lists mempalace/obsidian/etc. as available, matching TV-13's set — and does NOT have dbmcp if the user left it OFF).
5. **Inherited rules**: confirm the rule from step 1 took effect (the agent's reply starts with `RALPH-RULE-OK`, proving global rules/microagents were injected into the Ralph conversation).
6. **Inherited skills**: confirm any user skill is available (if a skill is installed, the agent can name/use it).
7. **Right model**: confirm the iteration ran on the user's selected Ralph loop model profile (visible on the conversation / progress), NOT a hard-coded/Anthropic model.
8. After one iteration, **stop the loop** from the UI (don't let it run unattended).

**Expected**:
- The loop runs via `openhands-conversation` (NOT claude-tmux, NOT the bare python runner) — a phone-launched loop needs no Anthropic creds and uses the user's own model.
- The iteration's agent has exactly the user's **opted-in MCPs**, the user's **global rules** (the `RALPH-RULE-OK` marker fires), and the user's **skills** — identical to what a normal chat for that user would have.
- The loop runs inside the user's isolated sandbox using the inbound JWT (`RALPH_OH_JWT`); no cross-user tool/rule bleed.

**Fail if**: the loop falls back to claude-tmux / a hard-coded model; OR the agent lacks the user's MCPs/rules/skills; OR it errors with "RALPH_BLOCKED: jwt expired/not set" on a freshly-signed-in user (would indicate JWT passthrough broken). *(Backend-gated: requires v25 deployed + the Ralph bin on WSL. If the loop can't start at all, run the §0.5 probe + record deploy state before judging.)*

> **Cost guard**: TV-14 is the ONLY check authorized to spend LLM credits, and only for ONE iteration on the cheapest profile. Do not loop. If the human prefers zero spend, downgrade TV-14 to observational: verify the runner is *selected* and that the conversation it would create carries the user's config (inspect the created conversation's settings via the app), and mark the live-iteration portion `BLOCKED — cost-deferred`.

## TV-15 — Two-user isolation: MCPs, rules, skills & chats don't cross-talk (2026-05-30 isolation)

**What shipped / what this guards**: each PocketHands user = a distinct GitHub login → distinct `github:<id>` JWT → distinct per-user settings store + per-user Docker sandbox. The 2026-05-30 work (MCP opt-in seeding keyed to the canonical user id + the reconciled isolation files) must NOT let user A's MCPs/rules/skills/chats appear for user B.

**Prereq**: a **2nd separate PocketHands user** — a different allow-listed GitHub login (see §0.2 item 5; NOT a 2nd GitLab link on one account). **When you reach TV-15, HALT and hand control to Joseph** — he will (a) add the 2nd GitHub login to `OPENHANDS_ALLOWED_GITHUB_LOGINS` on WSL himself and (b) perform the 2nd sign-in. Do NOT auto-skip to `BLOCKED` and move on; pause and wait for Joseph's "ready" before continuing TV-15. (This is a HALT point like HALT-1/HALT-2, §0.7 — only the admin/credential steps are his; everything else in TV-15 is yours.)

**Setup — dual emulator, side-by-side (preferred):** run §0.2a.2 first so User A is on **emulator A (URI-A)** and User B is on **emulator B (URI-B)**, both signed in and alive at once. Marionette switches between URI-A and URI-B (a re-`connect`) to compare the two users live — NO logout/login between checks. Label every screenshot with its user/emulator. *(Single-emulator fallback: if only one AVD is available, run the steps below via sign-out/sign-in between User A and User B instead, and note "single-emulator fallback" in the report — but dual-emulator is preferred per §0.2a.2's rationale.)*

**Steps** (two accounts; the human performs both sign-ins per §0.7):
1. **On emulator A (Marionette → URI-A), as User A**: set a distinctive config — opt a specific MCP OFF (e.g. turn `playwright` OFF), add a uniquely-named global rule (e.g. `USER-A-ONLY-RULE`), and create a chat with a unique title (e.g. "User A secret chat"). Screenshot each (label "User A / emul-A").
2. **Switch Marionette to emulator B (`marionette connect <URI-B>`), as User B** — emulator A keeps running untouched in the background; you are NOT signing out of A. *(Single-emulator fallback only: sign out of A, sign in as B.)*
3. **MCP isolation**: Settings → Global MCPs as User B → confirm User B sees the **default seeded set** (all-ON minus dbmcp, TV-13), NOT User A's `playwright`-OFF customization.
4. **Rule isolation**: Settings → Global Rules as User B → confirm `USER-A-ONLY-RULE` is **absent**.
5. **Chat isolation**: Active Runs (`/active-runs`) + Projects chat lists as User B → confirm "User A secret chat" is **absent** (the structural per-user-volume isolation regression, cross-ref TV-2).
6. **Knowledge isolation**: Knowledge Store Health as User B → confirm User B's drawer count is independent of User A (cross-ref TV-7v's known reporting-gap caveat: independent *data* is required; a shared process-level *stat* is the documented deferred reporting gap, not a leak).
7. **Ralph isolation** (if TV-14 was run for User A): confirm a Ralph loop launched by User B would use User B's profile/MCPs/rules, and that User B cannot see User A's Ralph runs/archives (`/ralph-archives`).
8. **Round-trip back to User A**: switch Marionette back to **URI-A** (emulator A is still running, still signed in as User A — no re-login needed) → confirm A's customizations (playwright OFF, `USER-A-ONLY-RULE`, "User A secret chat") are all **still intact** (B's concurrent session didn't clobber A's store). *(Single-emulator fallback: sign back in as User A.)*

**Expected**: User B sees **only their own** MCP defaults, rules, skills, chats, knowledge, and Ralph runs — zero bleed from User A; and User A's state survives B's session untouched.

**Fail (severity 🔴 Critical)**: ANY of User A's MCPs/rules/skills/chats/knowledge/Ralph-runs visible to User B = a real cross-user data leak, the single most important thing this plan guards (AGENTS.md rule 3). Screenshot + escalate immediately. *(A shared knowledge-health *stat* number with NO shared content = the documented TV-7v reporting gap, 🟡 not 🔴.)*

---

# PART B — Full-app exploratory sweep (every screen, button, field, flow)

> Goal: confirm the WHOLE app exists and works — not just the 12 fixes. Visit EVERY screen below, exercise EVERY interactive element, and confirm it does what it claims. Flag dead buttons, broken navigation, rendering issues, missing screens, empty states that look like errors, and any crash. This is the "make sure nothing else is broken" half.
>
> The route inventory below is the authoritative screen list (from `app.dart` + each screen's `routePath`). Tick each off in the report's "Screens Tested" table.

## SB-0 — App boot, auth gating, deep links

> **Sequencing**: items 1 + the sign-in-screen checks run BEFORE HALT-1 (§0.7). Items needing a signed-in session (2–5) run AFTER Joseph signs in at HALT-1. The agent verifies the signed-out gating + the sign-in UI first, then halts, then continues.

1. Cold launch **signed out** → must land on `/onboarding` (sign-in funnel). Any other route while signed out must redirect to sign-in.
2. Cold launch **signed in, onboarding completed** → must land on `/` (Home), NOT re-show the welcome wizard.
3. Cold launch **signed in, onboarding NOT completed** → `/onboarding` allowed (so the default-model step can render).
4. Kill + relaunch → session restored from secure storage (no re-login needed).
5. Sign out (find the sign-out affordance) → returns to sign-in; protected routes inaccessible.
6. **Deep links / share intake** (`/share-intake`): if testable, send a share intent → confirm it routes into a chat or project sensibly.
7. **Push notification deep link** (`push_notification_service.dart` → `ChatScreen.routeName`): if FCM is wired, a notification tap should open the right chat. (Mark BLOCKED if FCM can't be exercised.)

## SB-1 — Onboarding wizard (`/onboarding`)

1. Welcome step: copy correct (TV-1), "Get Started" advances.
2. Sign-in step: verify BOTH provider buttons + real logos + copy (TV-5) FIRST, then this is **HALT-1** (§0.7) — hand over to Joseph to sign in with GitHub; do NOT sign in yourself. Resume after he confirms.
3. Server-URL step (if present): field validates a URL; bad URL shows an error; help text correct (TV-1). If the server URL is now fixed/hidden, confirm the step is gone or read-only.
4. Default-model step: after Joseph's sign-in, the model-confirmation step renders and completing it lands on Home + marks onboarding complete.
5. Progress indicator (the 3-segment bar) advances correctly across steps.
6. Error states: cancel the OAuth → returns gracefully with a "Try again"; denied/not-allowed account → the reworded allow-list message (TV-1), no env-var leaked.

## SB-2 — Home (`/`)

1. All Home buttons/cards: "Projects", "Settings", any empty-state CTA — each navigates correctly (no dead buttons).
2. Empty state (no active chats) shows a sensible CTA, not an error.
3. Any home dashboard counts/quick-actions render real data.

## SB-3 — Projects (`/projects`) + Project Detail (`/projects/repo`)

1. Repo list loads (TV-6); search field filters; pull-to-refresh works.
2. All / GitHub / GitLab filter chips switch correctly (GitLab chip only when linked).
3. Each repo row's provider badge + name render; tapping opens detail.
4. Project Detail "Chats" list: lists conversations for that repo; "New chat" button → New Chat screen; tapping a chat → Chat screen; Delete-chat action present (TV-2 follow-up).
5. Empty states ("No repositories found" vs "Reconnect provider" vs "session expired") render the RIGHT one per condition (TV-6).

## SB-4 — New Chat (`/projects/:repo/chat/new`)

1. Repo context shown; "First message (optional)" field accepts input; model picker (if present) works.
2. Start chat → creates a conversation and navigates to the Chat screen.
3. Starting with empty first message is allowed (it's optional).

## SB-5 — Chat (`/conversations/:id`)

1. Message list renders events (user + agent); auto-scroll; "No messages yet" empty state is sensible.
2. Composer: type, send, attachments/file-upload button (if present), @-autocomplete (`at_autocomplete_controller`).
3. Sending: normal send works; paused-sandbox send shows friendly Resume (TV-12); 429/busy shows a sensible message.
4. Overflow menu: Pause sandbox / Resume sandbox / View rules — each works; "Resume" actually resumes.
5. Model picker chip (top bar "Model") opens + changes the model for the chat.
6. Status pill reflects agent state (running / awaiting input / paused / error).
7. Back navigation returns to the previous screen without losing state.
8. Live updates: new agent events appear automatically (events_service polling/stream).

## SB-6 — Settings hub + every settings sub-screen

Open Settings and visit EACH of these routes. For every one: it loads (no crash), its primary action works, empty/error states are sensible, and copy is PocketHands-branded.

| Route | Screen | Must verify |
|---|---|---|
| `/settings/profiles` | **LLM Profiles** | List of profiles; "Default Ralph Wiggums Loop Model" tile; "Default Sentinel Review Model" tile (TV-10); FAB "+" → Add provider flow. |
| `/settings/profiles/new` | **Provider Picker** | Lists providers; picking one → credentials form. |
| `/settings/profiles/new/:providerId` | **Provider Credentials** | BYOK key entry; "discover models" or manual fallback. |
| `/settings/profiles/new/select-models` | **Select Models** | Multi-select; "Create profiles" makes one profile per model. |
| `/settings/linked-providers` | **Linked Providers** | TV-3 (logos + username); Unlink rules (primary disabled until 2nd linked); Link affordance for unlinked provider; refresh. |
| `/settings/mcp` | **Global MCPs** | **Default-ON seeding for a fresh user (TV-13): all isolation-valid catalog MCPs ON, `dbmcp` OFF; persists per-user across logout/login.** Each toggle works; opt-out confirm dialog; "Includes usage rules" affordance; "Request a global MCP" button; Add-MCP editor (Remote URL / Command / Paste JSON modes); non-portable block dialog. |
| `/settings/mcp-catalog` | **MCP Catalog** | Operational view of running MCPs; reload; copy is "your PocketHands server" (TV-1). |
| `/settings/agent-config-sync` | **Agent Config Sync** | TV-4 (copy + info-not-error empty state); manual path field; Sync-from-repo button + results summary. |
| `/settings/knowledge-health` | **Knowledge Store Health** | TV-7 (no Mac copy); freshness dots; refresh; ⓘ info dialogs. |
| `/settings/memory` | **Memory** | TV-8 (toggle, default ON, opt-out/in). |
| `/settings/rules` | **Global Rules** | View/edit global rules; save persists. |
| `/settings/rules/import` | **Rules Paste/Import** | Paste rules → creates microagents (dedup, no overwrite); import summary. |
| `/settings/system-prompt` | **System Prompt** | Renders the global system prompt; confirm the managed/non-editable memory block (TV-8) is shown as managed and NOT user-deletable. |
| `/settings/dbmcp-projects` | **DBMCP Projects** | Lists DB targets (if any); add/edit; sensible empty state. |

For the **Add-MCP editor** specifically (high bug-surface): test Mode A (Remote URL) saves; Mode B (Command/stdio) behind Advanced; Mode C (Paste JSON) parses both `{"mcpServers":{}}` and OpenHands-native shapes; a non-portable entry (host path / localhost) is BLOCKED with the "Request this MCP" CTA; malformed JSON rejected gracefully (no crash).

## SB-7 — Ralph screens (in-app)

| Route | Screen | Must verify |
|---|---|---|
| `/ralph-dashboard` | **Ralph Dashboard** | Loads; shows loop status/cards; actions work. |
| `/ralph-progress` | **Ralph Progress** | Renders current run status, tasks done/remaining, questions. |
| `/ralph-queue` | **Ralph Queue** | Lists queued PRDs; add/remove if exposed. |
| `/ralph-archives` | **Ralph Archives** | Lists archived runs; opening one shows its summary. |

These may show empty states for a fresh user — confirm they're sensible (not crashes/raw errors), and that any model-selection / "Default Ralph Loop Model" wiring is consistent with LLM Profiles.

**Runner behavior (TV-14 cross-ref):** a loop launched from the dashboard must use the **`openhands-conversation` runner** by default — i.e. it runs on the user's "Default Ralph Wiggums Loop Model" profile inside the user's own sandbox, inheriting their MCPs/rules/skills, with NO Anthropic-creds / tmux dependency. The screens here just verify UI; the actual runner-inherits-config behavior is TV-14, and cross-user Ralph isolation is TV-15.

## SB-8 — Active Runs (`/active-runs`)

Covered by TV-2; additionally confirm the 5s polling refresh works, rows render title + model + date, and tapping a row opens the chat.

## SB-9 — Cross-cutting UI checks (apply to EVERY screen)

- **Rendering**: no overflow/clipping/misaligned widgets; icons + logos load; text readable in dark theme (the app is dark).
- **Back/nav**: every screen's back button + system back behave; no navigation dead-ends.
- **Loading/empty/error triad**: each data screen has a sensible spinner, empty state, AND error state (with retry). Empty ≠ error.
- **Accessibility**: interactive elements have semantic labels (Marionette `getScreenDescription` should name them).
- **No raw server strings**: scan every error/snackbar — none should leak API paths, `POST`/`GET` verbs, env var names, sandbox ids, or stack traces (this is the general form of TV-12).
- **No "OpenHands"/"self-hosted"/"Mac"** anywhere user-facing (general form of TV-1 / TV-7).
- **Crashes**: any crash, ANR, red error screen, or infinite spinner = 🔴 Critical, screenshot + repro steps.

---

# PART C — Known deferred / deploy-gated items (verify state, don't fail as bugs)

These are KNOWN-incomplete from the fix run. The tester confirms their CURRENT state and classifies them as "deferred (expected)" rather than "new bug" — unless they reveal something worse (e.g. an actual data leak).

| Item | Origin | Expected current state | What to record |
|---|---|---|---|
| Shared/org repos ("shared with me") | FOLLOW-UP T-6 | Owned repos list; shared/org repos may NOT appear until the upstream `/git/repositories/search` affiliation widening is applied at WSL deploy (see deploy note). | Do owned repos show? Do shared/org repos show? If not → "deferred-upstream", not a bug. |
| Per-user knowledge-health keying | FOLLOW-UP T-7v | Health endpoint may report a process-level palace path, not the caller's per-user volume. Per-user DATA isolation IS structural (per-user docker volumes). | New-user drawer count. If it shows another user's *stats* → reporting gap (deferred). If it shows another user's *data/content* → 🔴 escalate. |
| Forced memory rule injection at conversation start | T-8 deploy wiring | The `memory_enabled` setting + managed block exist in overlay; the actual injection call site lands at deploy. | Is the managed memory block present in the agent's system prompt on a deployed server? If not wired → deferred. |
| Auto-mine lifecycle call | T-9 deploy wiring | Composable triggers + idle gate ship in overlay + tested; the call at conversation-end / the periodic job land at deploy. | Does freshness auto-trend green after sessions on a deployed server? If not → deferred. |
| GitLab advertised in `/web-client/config` | T-5 server env | Needs `GITLAB_OAUTH_*` env wired on WSL. | Does the onboarding show the GitLab button? Does `curl …/web-client/config` list gitlab? |
| New-user global-MCP seeding (TV-13) | 2026-05-30 deploy (v25) | LIVE on v25: fresh user seeds all isolation-valid catalog MCPs ON, `dbmcp` OFF. Only fires on FIRST settings-file creation. | Pre-existing users won't re-seed (expected). A fresh login should seed correctly. Record which set seeded. |
| Catalog files missing isolation block | pre-existing (separate) | `dbmcp.yml`, `mempalace.yml`, `obsidian.yml`, `playwright.yml`, `sentinel.yml` log "skipping … missing name or isolation block" at catalog load. This is a SEPARATE pre-existing catalog-schema item, not from this deploy. | If a catalog MCP doesn't appear in the seed set because its YAML lacks an isolation block, that's the deferred catalog-schema item — not a TV-13 failure. |
| Ralph `openhands-conversation` runner (TV-14) | 2026-05-30 deploy (v25) + Ralph bin on WSL | LIVE: phone loops default to this runner; inherits user MCPs/rules/skills + model; reuses inbound JWT. | Does a launched loop run as the user with their config? If it can't start, record deploy state (image tag, bin present). |
| Two-user isolation (TV-15) | 2026-05-30 reconciled isolation files + seeding | LIVE structurally (per-user volumes + canonical-id-keyed stores). | Any cross-user MCP/rule/skill/chat/knowledge/Ralph bleed = 🔴 escalate. Shared knowledge *stat* only = TV-7v reporting gap (🟡). |

**Deploy-state probe (read-only, the tester should run this first)**: `curl -s https://oh.jeltechsolutions.com/api/v1/web-client/config` and note the image/version if exposed, and whether `available_providers` includes gitlab. This single check tells the tester whether the backend-gated items are even expected to work yet.

---

# §R — Report format & deliverable

Produce ONE report at `docs/test-reports/2026-05-30-pockethands-full-qa-report.md`, built incrementally, following the e2e-testing rule's format. Required sections:

```markdown
# PocketHands Full QA Report — 2026-05-30
Date · Target (emulator/device + server URL) · Tools (Marionette/Playwright) · Deploy state observed · Duration

## Summary
- Screens tested: N
- TV checks: 15 (X pass / Y fail / Z deploy-gated / W blocked)  ← TV-1…TV-12 (UX batch) + TV-13…TV-15 (2026-05-30 deploy: MCP seeding, Ralph OH runner, two-user isolation)
- Issues found: N (🔴 crit / 🟡 warn / 🔵 info)
- Screenshots: N

## Part A — 15-check verification results
(One subsection per TV-1…TV-15: PASS / FAIL / FAIL-deploy-gated / BLOCKED, with screenshot + evidence + one-line verdict. TV-1…TV-12 = the UX bug-fix batch; TV-13…TV-15 = the 2026-05-30 server deploy.)

## Part B — Full-app sweep findings
### 🔴 Critical issues   ### 🟡 Warnings   ### 🔵 Info
(Each: Location, Expected, Actual, Screenshot, Recommendation.)

## Part C — Deferred/deploy-gated state
(Table: each item → observed state → deferred-expected vs escalated.)

## Screens Tested
| Route | Screen | Status (✅/⚠️/❌/blocked) | Notes |
(Every SB route + every settings sub-screen row.)

## Recommendations (prioritized)
## Environment / blockers (what couldn't be tested and why)
```

**Final line of the report** must be an explicit overall verdict: e.g. *"12/12 fixes verified PASS (3 deploy-gated, confirmed correct post-deploy); full sweep found N issues (M critical). App is/ is not ship-ready pending: <list>."*

---

# §X — Running this under Ralph / Homer

If driven as an autonomous loop, scaffold the tracker so EACH line is a **report-section deliverable**, not a code task:
- One tracker line per Part-A TV check (**TV-1…TV-15**, including the three 2026-05-30 deploy checks), one per Part-B section (SB-0…SB-9), one for Part C, one for the final summary/verdict.
- `test`/`lint` gates = `true` (no-op) — this is a test-authoring loop, the gate is "report section appended with evidence + screenshot".
- The standing E2E guardrail still applies: the agent does NOT perform human-only steps (OAuth sign-in, reinstall, 2nd-account provisioning, **allow-listing the 2nd GitHub login for TV-15**) — it marks them `BLOCKED — needs <human step>` and Joseph completes those manually using this PRD as his checklist.
- **TV-14 cost note**: TV-14 is the ONLY check that may spend LLM credits (one iteration, cheapest profile). If running fully unattended with no cost approval, the loop must downgrade TV-14 to observational and mark the live-iteration portion `BLOCKED — cost-deferred` (see TV-14's cost guard). It must NOT spin a multi-iteration Ralph loop.
- **TV-15 prereq note**: needs a 2nd allow-listed GitHub login (§0.2 item 5). If absent, mark TV-15 `BLOCKED — needs 2nd allow-listed GitHub login` and continue.
- Sentinel is not required for a read-only test pass (no diff), but may be used to sanity-check the report's conclusions if desired.
- Do NOT let the loop "fix" anything it finds — read-only (§0.3). Findings become recommendations in the report; a SEPARATE fix PRD is created afterward if needed.

**One-pass acceptance**: every TV check (**TV-1…TV-15**) + every SB section has a recorded result, every route in the inventory appears in the "Screens Tested" table, all screenshots saved, and the report ends with the overall verdict line.
