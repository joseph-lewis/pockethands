---
tags: [project-doc, openhandapp, prd, bugfix, e2e, llm-profiles, sync, agent-config-sync, active-runs, apk-build, web-deploy]
date: 2026-06-09
status: planned
owner: joseph-lewis
run_host: Mac (Homer loop, claude-pty bridge)
emulator: emulator-5554 (Medium_Phone_API_34) — PocketHands installed + logged in as joseph-lewis
---

# PocketHands — Five-Bug Fix + Full Emulator E2E PRD (2026-06-09)

> **One PRD, five user-reported bugs.** Each bug gets: (a) a code fix,
> (b) a smoke test (`flutter analyze` + `flutter test`), and (c) a **REAL
> end-to-end test on the live Android emulator** (`emulator-5554`,
> `Medium_Phone_API_34`, PocketHands already installed + signed in as
> `joseph-lewis`) driven by the **Marionette MCP** before moving to the
> next bug. No bug is "done" until its emulator E2E passes and a
> screenshot proves it.
>
> **HARD RULE (from the user):** Do NOT proceed to the next bug until you
> have verified your fix on the emulator with a real Marionette-driven
> test (≥1 real emulator test per bug = 5 real emulator tests total).
> Smoke tests (`flutter analyze`/`flutter test`) are fine and expected
> BEFORE the emulator test, but the emulator test is the gate. If a step
> is **literally impossible without a human** (e.g. a one-time host TLS
> cert, a Windows-host emulator provision, a 2FA prompt), PROCEED past it
> but **FLAG it loudly** in `docs/test-reports/2026-06-09-five-bug-fix-e2e-report.md`
> under a top "🚩 HUMAN-NEEDED" section so Joseph sees it in the morning.
> No silent skips.

---

## §0 — Why this PRD exists (context for a fresh agent)

Joseph reported five bugs from his phone. Deep code investigation already
mapped each root cause (this PRD encodes those findings so you don't
re-investigate from scratch — but DO re-read the cited files to confirm,
since Homer may run on a different branch with newer code).

The five bugs:

1. **On-device (local) LLM download fails with HTTP 401** + the
   On-device-models / LLM-Profiles menu wants restructuring.
2. **Home "Recent chats" is stale** (shows "10h ago", not the latest),
   synced transcripts render raw `[tool: Edit]` / `[tool result]` noise,
   autopilot chats aren't labelled, and notification deep-linking must be
   verified.
3. **Agent Config Sync** shows "Errors: 1" on open, "Sync now" appears to
   do nothing, and "Dismiss" returns **HTTP 405**.
4. **Active Runs** lists conversations that aren't active runs, with
   generic "Conversation c8b03" names, all showing "Unknown" status, and
   no Cursor/Claude/GoCode/Autopilot differentiation.
5. **APK build** fails with "A dependency could not be resolved." and the
   "Send to AI" (Fix-with-AI) button + the Install-button flash + website
   deploy all need a real verify.

---

## §1 — Environment, tooling, and credentials (verify FIRST, before any task)

**Run host:** Mac. Everything is local — no SSH/WSL hop for the emulator
walk itself. The OpenHands server the app talks to is
`https://oh.jeltechsolutions.com` (production — the same one Joseph's
phone uses).

### §1.1 — Preconditions (these were all green at PRD-authoring time)

```bash
which adb                                        # adb present
which flutter                                    # ~/development/flutter/bin/flutter
test -x ~/.pub-cache/bin/marionette_mcp && echo "marionette ok"
adb devices                                      # emulator-5554  device  (PocketHands installed here)
adb -s emulator-5554 emu avd name                # Medium_Phone_API_34
adb -s emulator-5554 shell pm list packages | grep pockethands
                                                 # package:com.jeltechsolutions.pockethands
test -s ~/.config/openhandapp/github_test_password && echo "pw-present"
```

`emulator-5554` (`Medium_Phone_API_34`) **already has PocketHands
installed and is signed in as `joseph-lewis`** — do NOT wipe it, do NOT
sign out. There is a second emulator `emulator-5556` (no app) — ignore it
unless you need a clean install for the APK test (§6).

### §1.2 — Marionette MCP attach procedure (the E2E backbone)

Marionette drives the **native Flutter widget tree** of a running DEBUG
build. To attach you need a VM service URI from a debug session.

```bash
# 1. Confirm the emulator is booted:
adb -s emulator-5554 shell getprop sys.boot_completed   # → 1

# 2. Launch a Flutter debug session against it (tees the VM service URI):
cd /Users/bigsms/src/Projects/OpenHandApp/pockethands
TARGET_DEVICE=emulator-5554 bash scripts/run_flutter_debug.sh &
# Wait up to 120s for /tmp/marionette_vm_uri.txt to be non-empty:
cat /tmp/marionette_vm_uri.txt                          # ws://127.0.0.1:.../ws

# 3. Attach Marionette (MCP tool, NOT shell):
#    marionette.connect(vmServiceUri=<contents of /tmp/marionette_vm_uri.txt>)
#    marionette.getScreenDescription()   → widget tree
#    marionette.tap(selector="<Key>")    → synthetic tap
#    marionette.enterText(selector=..., text=...)
#    marionette.takeScreenshot(outputPath="docs/test-reports/screenshots/<name>.png")
#    marionette.pressBack()
```

**Marionette config note (POSSIBLE HUMAN-FLAG):** the global Cursor
`~/.cursor/mcp.json` `marionette` entry is currently pinned to the
Hub2One project dir, not PocketHands. Homer imports MCP servers into
`.homer/config.json` via `homer_mcp.sh --import-cursor --only marionette`.
If Marionette refuses to attach to the PocketHands VM URI because of the
pinned working dir, the runner must either (a) override the marionette
server's `cwd`/args in `.homer/config.json` to point at
`/Users/bigsms/src/Projects/OpenHandApp/pockethands`, or (b) if that's not
possible, FLAG it as HUMAN-NEEDED ("Marionette MCP pinned to wrong repo")
and fall back to `adb exec-out screencap` + `flutter`-driven taps where
feasible. Do not loop more than twice on a Marionette attach failure
(MCP Tool Usage Protocol).

### §1.3 — Failure ceiling (per operation)

If Marionette / the emulator / the Flutter debug session fails **twice in
a row on the same operation**, STOP that operation, capture diagnostics
(`adb -s emulator-5554 logcat -d | tail -200`, the failing log,
`flutter doctor -v`) into the iter's evidence dir, and FLAG it as
HUMAN-NEEDED in the report. Continue with other testable bugs that don't
depend on the blocked operation.

### §1.4 — Safety / do-not-touch

- This is the LIVE production server + Joseph's real signed-in session.
  All emulator actions are read-only on Joseph's account EXCEPT the
  deliberate test actions this PRD prescribes (download a small local
  model, run a website deploy on a repo Joseph owns, etc.).
- Do NOT sign Joseph out. Do NOT change his saved LLM profile / rules /
  MCP config / system prompt. Do NOT push commits to any repo other than
  `OpenHandApp` itself.
- Do NOT echo the GitHub test password to shell/chat/logs/commits.
- Backend `.py` changes are authored as overlay copies under
  `.pockethands-patches/v0/openhands/...` (AGENTS.md hard rule 1) — they
  are NOT live until redeployed to WSL. Where a fix is server-side and
  needs a redeploy, the emulator test may not pass until Joseph
  redeploys; in that case ship the overlay + a passing UNIT/contract test
  and FLAG the "needs WSL redeploy to verify on emulator" item as
  HUMAN-NEEDED rather than blocking.

---

## §2 — BUG 1: On-device LLM download 401 + LLM-Profiles menu restructure

### §2.1 — Root cause (confirmed)

1. **Placeholder URLs never pinned.** `pockethands/assets/local_models/catalog.json`
   ships every model `url` as `https://huggingface.co/REPLACE/<file>.gguf`.
   The literal `REPLACE` is an invalid repo → HuggingFace returns **401**.
   The catalog's own `_comment` says these were "to be PINNED before
   download is enabled". That pinning step was never done.
2. **No auth header.** `pockethands/lib/features/local_models/model_manager_service.dart`
   `defaultDownloadOpener` (≈ lines 28–67) uses a bare `Dio()` with only a
   `Range` header — no `Authorization`. Even with correct URLs, *gated*
   models (Gemma, Llama) require an HF token and would still 401.
3. **Strict `validateStatus`** (≈ line 41: `s >= 200 && s < 400`) turns the
   401 into the raw `DioException [bad response]` string the user sees.

### §2.2 — Fix tasks

- [ ] **T1.1 — Pin real, publicly-downloadable GGUF URLs in `catalog.json`.**
      Replace every `https://huggingface.co/REPLACE/...` with a real
      **ungated** community GGUF using the HF resolve pattern
      `https://huggingface.co/<org>/<repo>/resolve/main/<file>.gguf`.
      Prefer ungated mirrors so NO token is needed:
      - Gemma 3 270M (it) Q4_K_M → e.g. `unsloth/gemma-3-270m-it-GGUF` or
        `ggml-org`/`lmstudio-community` equivalent.
      - Llama 3.2 1B Instruct Q4_K_M → e.g. `bartowski/Llama-3.2-1B-Instruct-GGUF`
        or `unsloth/Llama-3.2-1B-Instruct-GGUF` (ungated mirror).
      - Qwen 2.5/3 ~0.8B Q4_K_M → e.g. `Qwen/Qwen2.5-0.5B-Instruct-GGUF`
        (Qwen GGUFs are ungated) — pick the closest small Qwen that's
        genuinely public.
      - Gemma 4 E2B (the ★ recommended default) → pin to a real ungated
        GGUF if one exists; if NOT available ungated, either (a) make it
        require an optional HF token (T1.3), or (b) demote it from
        "recommended default" to a token-gated entry and set a different
        ungated model as the recommended default so the happy path needs
        zero token.
      **Verify each URL resolves to a real file BEFORE committing** with a
      `curl -sIL -o /dev/null -w '%{http_code}' <url>` (expect `200` or a
      `302`→`200` redirect chain). Record the verified status code + final
      file size for each in the task evidence. Pin the `sha256` for each
      where feasible (compute from a `curl` of the first bytes is not
      enough — if you download the full file to checksum it, delete it
      after; if you can't get a trustworthy sha256, leave it empty so the
      existing `hasChecksum`-skips-verify path still works, and NOTE it).
- [ ] **T1.2 — Graceful 401/403 handling + clear error copy.** In
      `defaultDownloadOpener` / the `catch` that builds `'Download failed: $e'`,
      special-case auth failures: when the response is 401/403, surface a
      human message like *"This model needs a HuggingFace access token (it's
      a gated model). Tap Settings → add a token, or pick an ungated model."*
      instead of the raw Dio stack string. Keep the strict `validateStatus`
      but map the DioException to a typed error the UI renders nicely.
- [ ] **T1.3 — (Optional, only if a chosen model is gated) HF token support.**
      Add an optional HF-token field (stored in secure storage, never
      committed) and inject `Authorization: Bearer <token>` into the
      download request when present. The happy path (ungated models from
      T1.1) must NOT require this. If you implement it, add it to the
      restructured menu (§2.3) under the local-models page.
- [ ] **T1.4 — LLM-Profiles menu restructure** (the design the user asked
      for). On the **LLM Profiles** screen
      (`pockethands/lib/features/settings/llm_profiles/llm_profiles_screen.dart`):
      - Group the **three Autopilot tiles** —
        `DefaultRalphRunnerProfileTile` ("Default Autopilot Model"),
        `DefaultRalphOracleProfileTile` ("Autopilot oracle model (overseer)"),
        `DefaultRalphOraclePrimeProfileTile` ("Oracle Prime model (rescuer)")
        (currently rendered inline ≈ lines 1517–1519) — into a **single new
        menu item** ("Autopilot models" / "Autopilot model setup") that
        pushes a new sub-screen (e.g. `AutopilotModelsScreen`) containing
        those three tiles + the existing `_RalphLoopModelsHelper` cost tip.
      - **Below** that new menu item, add a menu item **"On-device (local) models"**
        that opens the EXISTING `ModelManagerScreen`
        (`/settings/on-device-models`) — i.e. move/surface the on-device
        models entry into the LLM Profiles screen (it currently lives in the
        Settings hub's "AI & Agents" section in
        `settings_hub_screen.dart`). Keep the Settings-hub entry too OR
        remove it — pick one and be consistent; the user wants it reachable
        from LLM Profiles. Use a clear subtitle ("Download a local model for
        read-only Offline Ask").
      - **Below** that, keep the **"Default Sentinel Review Model"** tile
        (`DefaultSentinelReviewProfileTile`).
      - **Below** that, list **all the cloud LLM profiles the user has
        access to** (the existing profile list / picker that's already on
        this screen — make sure it renders after the new grouped items, not
        buried). The end ordering the user wants, top→bottom:
        **1) Autopilot models (sub-page)**, **2) On-device models (page)**,
        **3) Sentinel review model**, **4) all cloud LLMs they can use**.
      - Add stable `Key()`s to the new menu items + sub-screen for E2E:
        `Key('llm-profiles-autopilot-models')`,
        `Key('llm-profiles-on-device-models')`,
        `Key('autopilot-models-screen')`.
      - Register the new sub-screen route in `pockethands/lib/app.dart`.

### §2.3 — Smoke gate (before emulator test)

- [ ] `flutter analyze` clean (no new errors).
- [ ] `flutter test` passes (add/adjust a widget test asserting the new
      LLM-Profiles ordering + that the Autopilot sub-page shows the 3
      tiles; and a unit test that the download error mapper turns a 401
      DioException into the friendly typed error).

### §2.4 — REAL EMULATOR E2E (the gate — do NOT skip)

Attach Marionette (§1.2), then:

- [ ] Navigate Home → Settings → **LLM Profiles**. `getScreenDescription`
      + screenshot. Assert the new order: Autopilot-models item, On-device
      item, Sentinel item, then cloud profiles.
- [ ] Tap **"Autopilot models"** → assert the sub-page shows the 3 tiles
      (Default Autopilot, Oracle, Oracle Prime). Screenshot. `pressBack`.
- [ ] Tap **"On-device (local) models"** → assert `ModelManagerScreen`
      opens with the model list. Screenshot.
- [ ] **Actually download a model.** Pick the SMALLEST ungated model
      (Gemma 3 270M ≈ 307 MB, or Qwen ~0.8B ≈ 512 MB — pick the smallest
      that's genuinely ungated after T1.1). Tap **Download**. Poll the card
      state via `getScreenDescription` until it reaches a downloading %
      then **completes** (allow up to ~10 min for the download given
      emulator network; extend the iter watchdog accordingly). Screenshot
      the in-progress %, and screenshot the **completed** state. The 401 is
      FIXED only when a real download reaches 100% / "Downloaded".
- [ ] If a gated model is tapped and T1.3 isn't implemented, confirm the
      FRIENDLY error copy (not the raw Dio string) appears. Screenshot.
- [ ] Record pass/fail + screenshots in the report under "Bug 1".

> If the download genuinely cannot complete on the emulator network within
> the watchdog window (very large file / slow link), that's acceptable ONLY
> if you proved the request now returns **200 and bytes are streaming**
> (progress advancing) rather than an instant 401 — capture the advancing-%
> screenshot as proof and NOTE the size/time in the report. An instant 401
> is still a FAIL.

---

## §3 — BUG 2: Home "Recent chats" freshness + raw tool noise + autopilot label + deep-link

### §3.1 — Root causes (confirmed)

1. **Stale "10h ago".** The sort IS correct (newest-first by timestamp in
   `mergeSortHomeRecents`, `home_body.dart`). The displayed time is the
   server *upsert* time (`ide_chats_routes.py` sets `updated_at = _utcnow()`
   on each upload). The home list only refreshes every **2 min**
   (`kHomeBackgroundRefreshInterval`), on app resume, or pull-to-refresh —
   there is **no push-driven invalidation** when a new sync lands. So a
   freshly-synced chat doesn't jump to top immediately, and if the Mac
   Claude turn didn't re-sync (the Claude on-sync hook was removed; Cursor's
   hook is the single source), the row legitimately stays old.
2. **Raw `[tool: Edit]` / `[tool result]` noise.** Written at CAPTURE time
   on the Mac by the sync adapters — `tools/gocode-sync/src/capture/claude.ts`
   (≈ lines 69–70: pushes `\u200b[tool: <name>]` and `\u200b[tool result]`)
   and `opencode.ts` (≈ line 76). The app renders `message.content`
   verbatim (`external_ide_chat_screen.dart` `_IdeChatMarkdown`), so the
   noise is faithfully shown. The `\u200b` (zero-width space) prefix is a
   reliable sentinel the app can detect.
3. **Autopilot chats not labelled.** There is NO autopilot field anywhere
   in the sync schema (transcript.ts, upload schema, `ExternalTranscript`,
   `IdeChatSummary`/`IdeChatDetail`, Flutter models). Push notifications DO
   have `PushNotification.autopilot`, but that flag never reaches the synced
   transcript record.
4. **Deep-link.** Routing IS correctly wired (`push_notification_service.dart`
   `_onPush` → if `push.ideChatId` present → `kIdeChatRouteName`
   read-only viewer). It only fires if the push payload carries
   `data.ide_chat_id`. Needs verification that the notify push for a synced
   session actually includes it.

### §3.2 — Fix tasks

- [ ] **T2.1 — Push-driven home refresh.** When a sync/IDE push notification
      arrives (foreground OR on tap/resume), invalidate
      `homeSyncedIdeChatsProvider(baseUrl)` so the latest synced chat appears
      immediately instead of waiting for the 2-min poll. Wire this in the
      push handler / app-resume path. Keep the 2-min poll as a backstop.
      Also: when the app comes to foreground from a sync notification,
      trigger an immediate `_silentRefresh`.
- [ ] **T2.2 — Prettify tool-call markers in the app renderer** (fix on the
      APP side so it works for already-synced chats, AND optionally improve
      the capture adapters). In `external_ide_chat_screen.dart`
      (`_IdeChatMarkdown` / `_MessageBubble`), detect the `\u200b[tool: X]`
      and `\u200b[tool result]` sentinels and render them as a styled,
      compact **"tool call" chip** (icon + monospace tool name, e.g. a
      subtle pill "🔧 Edit", "🔧 Bash") and a collapsed "tool result" chip —
      NOT raw text walls. Group consecutive tool lines so a tool-heavy turn
      doesn't become a wall. Plain assistant/user text renders as markdown
      as before. Add a `Key('ide-chat-tool-chip')` for E2E assertion.
      **Explain to the user (in the chip or a tooltip)** what these are:
      they ARE the assistant's own tool calls (the worker/agent running
      Edit/Bash/etc.), summarised at capture time — the user did not "send"
      them; they're the agent's actions. For Cursor/Claude synced chats the
      full conversation text IS shown (only tool internals are summarised);
      make that legible.
- [ ] **T2.3 — Carry an "autopilot/source" label end-to-end.** Add an
      optional `autopilot` (bool) + keep existing `source` through the sync
      schema so synced autopilot runs can be badged:
      - Mac: `tools/gocode-sync/src/transcript.ts` `CapturedTranscript`
        (+ the capture adapters) — detect autopilot/Ralph/Homer runs (e.g.
        the session originates from a loop) and set the flag. If detection
        isn't reliably available at capture time, at minimum thread the
        field through so it CAN be set; FLAG "autopilot detection at capture
        time" as a follow-up if undetectable.
      - Server overlay: `.pockethands-patches/v0/openhands/server/push/ide_chats_routes.py`
        upload schema (`UploadRequest` has `extra="forbid"` — must add the
        field), `ExternalTranscript`, `IdeChatSummary`, `IdeChatDetail`.
      - Flutter: `IdeChatSummary`/`IdeChatDetail` models + the home
        `_SyncedChatRow` and `external_ide_chat_screen.dart` to render an
        **"Autopilot"** badge (reuse the notification's autopilot styling)
        alongside the existing "Synced" + source badge.
      - **Backend changes are overlay-only until redeployed** — ship the
        overlay + a contract/unit test; the live emulator badge won't show
        until Joseph redeploys WSL. FLAG the redeploy as HUMAN-NEEDED.
- [ ] **T2.4 — Verify + harden notification deep-linking.** Confirm the
      notify push for a synced session carries `data.ide_chat_id`. Trace
      `@trygocode/notify` ↔ `@trygocode/sync` linkage (the notify push must
      attach the synced transcript's `external_chat_id`). If it doesn't,
      fix the notify side to include it. Ensure tapping a sync notification
      opens the read-only synced-chat viewer (`kIdeChatRouteName`) with a
      working back button (it goes Home → pushNamed target). Keep/extend the
      existing tests: `pockethands/test/features/ide_chats/ide_chat_deep_link_test.dart`,
      `pockethands/test/push_notification_*decoder_test.dart`.

### §3.3 — Smoke gate

- [ ] `flutter analyze` clean.
- [ ] `flutter test` passes, including: a widget test that the tool-chip
      renderer turns `\u200b[tool: Edit]` into a chip (not raw text); a
      decoder test that `autopilot` round-trips through `IdeChatSummary`;
      the deep-link test asserting `ide_chat_id` routes to the viewer.
- [ ] `cd tools/gocode-sync && npm test` (or the repo's TS test cmd) passes
      for the transcript/capture changes.

### §3.4 — REAL EMULATOR E2E (the gate)

Attach Marionette (§1.2), then:

- [ ] Open the app on Home. Screenshot the **Recent chats** list. Pick a
      synced chat and open it.
- [ ] Assert the transcript view shows **tool-call CHIPS**, not raw
      `[tool: Edit]` / `[tool result]` text. `getScreenDescription` should
      find `ide-chat-tool-chip` keys and NOT find literal `[tool result]`
      text nodes. Screenshot the cleaned-up transcript.
- [ ] If a synced autopilot chat exists (and the server is redeployed),
      assert the **Autopilot** badge renders. If the server isn't
      redeployed, assert the FLUTTER side renders the badge given a mocked
      summary (widget test covers this) and FLAG the live verify as
      pending-redeploy.
- [ ] **Freshness:** trigger a fresh sync from the Mac (run a tiny Cursor/
      Claude turn that the sync hook captures, OR call the upload endpoint
      directly with a test transcript using Joseph's api-key), then send the
      corresponding push. Confirm the new chat appears at the TOP of Recent
      chats **without** a manual pull-to-refresh (push-driven invalidate).
      Screenshot before/after. If you cannot trigger a real Mac IDE turn,
      simulate by POSTing a transcript to `/api/v1/ide-chats/upload` and
      firing the FCM test push, then verify the home invalidation path —
      NOTE the method used.
- [ ] **Deep-link:** send a sync push (with `ide_chat_id`) to the emulator
      and TAP it; assert it lands on the read-only viewer for that exact
      chat, and that back returns to Home (doesn't exit the app). Screenshot.
- [ ] Record pass/fail + screenshots under "Bug 2".

---

## §4 — BUG 3: Agent Config Sync — "Errors: 1" on open, "Dismiss" → HTTP 405, "Sync now" does nothing

### §4.1 — Root causes (confirmed)

1. **"Errors: 1" on open** = a STALE persisted failure. `GET /api/v1/admin/agent-config/last-sync-status`
   replays `~/.openhands/users/<id>/agent_config_sync_status.json`, which
   holds a 2026-05-27 failure (`repo_path /workspace/project does not exist`).
   The overlay fix already exists (router persists only on success), but
   **the running WSL server predates it**.
2. **"Dismiss" → HTTP 405.** The Flutter `clearLastSyncStatus()` does
   `DELETE /api/v1/admin/agent-config/last-sync-status`. The overlay
   `.pockethands-patches/v0/openhands/server/agent_config_import/router.py`
   HAS the `DELETE /last-sync-status` handler (≈ lines 157–189), but the
   **deployed image only has GET/POST** → 405. This is a redeploy gap, not
   a code gap.
3. **"Sync now" does nothing / 0-0-0 tiles** = the EXPECTED empty state
   when there's no repo cloned into an active chat (this feature imports the
   ONE active-chat repo's `.cursor/`/`.claude/`/`.openhands/microagents/`,
   NOT a global scan of 140 repos). With a blank `repo_path` the client
   short-circuits and shows a neutral info banner. **This is working as
   designed** — BUT the UX is confusing.

### §4.2 — Fix tasks

- [ ] **T3.1 — Confirm overlay correctness + ship a redeploy.** Verify the
      overlay router has the DELETE endpoint and the persist-only-on-success
      guard. The real fix for bugs (1) and (4) is a WSL redeploy of the
      `.pockethands-patches/v0` overlay (deploy runbook §2.5). Since Homer on
      the Mac cannot redeploy WSL autonomously, do BOTH:
      - (a) Make the client **resilient to the pre-redeploy 405**: when
        `DELETE /last-sync-status` returns 405 (old server), fall back to a
        graceful local clear (clear the in-memory status + show "Cleared
        (will fully clear after server update)") instead of the raw "Server
        replied HTTP 405." red error. So Dismiss WORKS on the emulator
        TODAY even before redeploy.
      - (b) FLAG "redeploy `.pockethands-patches/v0` overlay to WSL to fully
        fix the stale status + DELETE endpoint" as HUMAN-NEEDED in the
        report (it's a one-command deploy Joseph runs).
- [ ] **T3.2 — Clear the user's stale status (best-effort).** If the live
      server already has the DELETE endpoint after a redeploy, one tap of
      Dismiss clears it. If not, T3.1(a) makes Dismiss appear to work
      client-side. Either way the "Errors: 1" should no longer be a dead-end.
- [ ] **T3.3 — Fix the confusing UX (the user's real complaint).** The page
      currently looks broken when it's actually the empty state. Improve it:
      - When there's no active-chat repo (blank `repo_path`), show a clear
        **empty-state explainer**: "This imports rules/skills/MCP from the
        repo cloned into your *active chat* — open a chat with a repo first,
        then come back here. It is not a scan of all your GitHub/GitLab
        repos." (Keep the existing header copy but make the empty state
        unmistakable — disable or clearly annotate "Sync now" so it's
        obvious why nothing happens.)
      - Make the "Sync now" button **disabled with a helper subtitle** when
        `repo_path` is blank, instead of silently no-op'ing.
      - Add `Key('agent-config-sync-empty-state')` for E2E.
- [ ] **T3.4 — (Design decision the user raised) Should it show a global
      overview?** The user asked "would it list a total then break down by
      project?" That is **explicitly out of scope** per the existing PRD
      (`POCKETHANDS_AGENT_CONFIG_SYNC_STALE_ERROR_PRD_2026-05-30.md`) — this
      feature is single-active-repo by design. Do NOT build a 140-repo
      global scanner here. Instead, the empty-state copy (T3.3) sets the
      right expectation. FLAG in the report that a "global config overview
      across all repos" is a separate future feature if Joseph still wants
      it.

### §4.3 — Smoke gate

- [ ] `flutter analyze` clean.
- [ ] `flutter test` passes: a test that a 405 from `clearLastSyncStatus`
      yields the graceful local-clear path (not the raw HTTP-405 error); a
      widget test that the empty-state explainer + disabled "Sync now" show
      when `repo_path` is blank.

### §4.4 — REAL EMULATOR E2E (the gate)

Attach Marionette (§1.2), then:

- [ ] Open Settings → **Agent Config Sync**. Screenshot the initial state.
- [ ] Tap **Dismiss** on the error. Assert it does NOT show "Server replied
      HTTP 405." — instead it clears (or shows the graceful message).
      Screenshot. (This proves T3.1(a) on the live old server.)
- [ ] Assert the **empty-state explainer** renders and "Sync now" is clearly
      disabled/annotated when no active-chat repo is set. Screenshot.
- [ ] (If feasible) Open a chat against a repo, return to Agent Config Sync,
      confirm `repo_path` auto-fills and "Sync now" becomes enabled. Tapping
      it should attempt a real import (may still depend on server version —
      NOTE the result). Screenshot.
- [ ] Record pass/fail + screenshots under "Bug 3", including the
      HUMAN-NEEDED redeploy flag.

---

## §5 — BUG 4: Active Runs lists non-active conversations, generic names, "Unknown" status, no run-type

### §5.1 — Root causes (confirmed)

1. **Lists everything, not just active runs.** The screen calls
   `GET /api/v1/app-conversations/search` with `status__in=running,awaiting_user_input`,
   but the server search has **no status filter** (no status column;
   `_apply_filters` only supports title/created/updated/sandbox_id), so the
   param is **silently ignored** → it returns ALL the user's top-level
   conversations (test chats, old chats, deploy smoke-tests).
2. **Generic "Conversation c8b03" names.** Hard-coded at creation:
   `live_status_app_conversation_service.py` ≈ line 421
   `title=f'Conversation {info.id.hex[:5]}'`. A `SetTitleCallbackProcessor`
   is supposed to rename from the first prompt but these rows were never
   renamed (loop/test/ACP conversations that never had a normal first turn).
3. **"Unknown" status.** Field-name mismatch: the search response exposes
   `execution_status` / `sandbox_status`, but the Dart `AppConversation`
   model only reads `raw['status']` → absent → `AppConversationStatus.unknown`.
4. **No Cursor/Claude/GoCode/Autopilot differentiation.** Only IDE-launched
   Ralph loops get an `OriginBadge` (via `GET /ralph/active`). Ordinary
   chats carry `agent_kind`/`acp_server` tags but the Dart model never reads
   or renders them.

### §5.2 — Fix tasks

- [ ] **T4.1 — Only show ACTUALLY-active runs.** Filter the list to genuinely
      active/running items. Two acceptable approaches (pick the robust one):
      - (a) **Client-side derive status**: read `execution_status` /
        `sandbox_status` from the search response in the Dart model
        (`AppConversation.fromJson`) and map to `AppConversationStatus`;
        then filter the Active Runs list to only `running` /
        `awaiting_user_input` (drop idle/stopped/missing-sandbox chats).
      - (b) Prefer the **`GET /ralph/active`** source for autopilot runs +
        only merge interactive conversations whose live status is actually
        running. The Active Runs page should mean "things running NOW", not
        "all my chats". Empty state: "No active runs" when nothing is live.
      Whichever approach: the page must NOT show Joseph's stale "Test
      Conversation" / "Markdown Formatting Showcase" etc. when they're idle.
- [ ] **T4.2 — Render real names.** Use the conversation `title` when it's a
      real name; when it's still the generic `Conversation <hex>` pattern,
      fall back to a better label derived from available context (e.g. the
      `selected_repository` + first-prompt snippet if exposed, else
      "Untitled run"). Do NOT show raw `Conversation c8b03`. If the server
      exposes a first-prompt/summary field, use it; if not, FLAG that the
      server-side `SetTitleCallbackProcessor` rename isn't firing for these
      rows as a server follow-up.
- [ ] **T4.3 — Show a real status pill** (not "Unknown"). Map
      `execution_status`/`sandbox_status` to Running / Awaiting input /
      Stopped / etc. with the right colour. No live row should read
      "Unknown".
- [ ] **T4.4 — Run-type differentiation (like the notifications).** Badge
      each row with what it is:
      - **Autopilot** (Ralph/Homer loop) — from `GET /ralph/active` origin /
        the loop registry.
      - **Cursor / Claude / OpenCode** (IDE-launched) — from the existing
        `origin`/`ide` (`OriginBadge` `ideDisplayLabel`).
      - **GoCode** (an interactive app conversation) — the default for
        normal in-app chats (`agent_kind == 'openhands'`).
      - Read `agent_kind` / `acp_server` / `origin` from the search response
        (add them to the Dart model) and render a small typed badge. Reuse
        the notification-differentiation styling for consistency.
      - Add `Key('active-run-type-badge')` + `Key('active-run-status-pill')`.
- [ ] **T4.5 — Backend note.** If the search endpoint genuinely cannot
      filter by status server-side without an overlay, do the filtering
      client-side (T4.1a) so it works TODAY on the live server. Any
      server-side improvement (real `status__in` support, surfacing
      first-prompt title) goes in `.pockethands-patches/v0` as overlay +
      FLAG the redeploy. The emulator test must pass with the client-side
      fix regardless of redeploy.

### §5.3 — Smoke gate

- [ ] `flutter analyze` clean.
- [ ] `flutter test` passes: a model test that `execution_status`/
      `sandbox_status` decode to a real status; a list test that idle
      conversations are filtered out; a widget test that the type badge +
      status pill render and that a generic `Conversation <hex>` title is
      replaced with a friendlier label.

### §5.4 — REAL EMULATOR E2E (the gate)

Attach Marionette (§1.2), then:

- [ ] Open the **Active Runs / Autopilot** page. `getScreenDescription` +
      screenshot.
- [ ] Assert the list does NOT contain idle/stale conversations when nothing
      is actually running (or shows a clean "No active runs" empty state).
      If Joseph has a real active run, assert it shows with a real status
      pill (NOT "Unknown") and a run-type badge (Autopilot / Cursor / Claude
      / GoCode). Screenshot.
- [ ] To get a deterministic positive case: start ONE real run (e.g. launch
      a quick GoCode conversation, or an autopilot loop) and confirm it
      appears in Active Runs with the correct type badge + Running pill +
      a non-generic name. Screenshot. Then confirm it leaves the list (or
      flips to a terminal state) when done.
- [ ] Assert NO row reads literally "Conversation c8b03"-style; names are
      friendly. Screenshot.
- [ ] Record pass/fail + screenshots under "Bug 4".

---

## §6 — BUG 5: APK build failure + "Send to AI" routing + Install-button flash + website deploy

### §6.1 — Root causes (confirmed)

1. **"A dependency could not be resolved."** is a SERVER-side classifier
   string (`apk_build_flow.py` ≈ line 571, regex `missing_dep`). The
   `bclewisenterprises/hub2one` build genuinely failed at `flutter pub get`
   / Gradle dependency resolution. **Not a UI bug** — a real build failure.
2. **"Fix with AI" IS implemented** — it's labelled **"Send to AI"**
   (`apk_error_dialog.dart` ≈ line 205, key `apk-send-to-ai-button`,
   wand icon). It seeds a new GoCode chat via `pendingIdeSeedProvider` →
   `NewChatScreen` and is gated to non-infra (AI-fixable) errors;
   `missing_dep` IS AI-fixable so the button SHOULD show. Routing is
   correct in source.
3. **Observability fix (v69).** `Dockerfile.v69` carries the REAL,
   secret-scrubbed build log tail into the dialog + Send-to-AI seed (it
   used to store a placeholder, so the AI got no real error). Verify the
   live WSL image is ≥ v69 — if older, the button shows but the AI gets no
   useful log.
4. **Install button flashes / slow.** Visibility is gated by two LIVE,
   uncached server probes (`apkDetectProvider` → `GET /api/v1/apk/detect`,
   `webDetectProvider` → `GET /api/v1/web/detect`). Until they resolve the
   button is hidden, then pops in. No on-device cache exists (the offline
   cache PRD is unshipped).
5. **Website deploy** code is fully present + router mounted
   (`web_deploy.py`, `app.py` ≈ 484–487); PRD marked "planned" only for a
   one-time host TLS step.

### §6.2 — Fix tasks

- [ ] **T5.1 — Verify "Send to AI" shows + routes on a real failed build.**
      Trigger an APK build that fails with `missing_dep` (use
      `bclewisenterprises/hub2one` — the known-failing repo). Confirm the
      error dialog shows the **"Send to AI"** button (`apk-send-to-ai-button`).
      Tap it; confirm it lands on `NewChatScreen` prefilled with the build
      error seed (repo, ref, classified error, log tail) for that exact
      repo. If the button does NOT show or does NOT route, FIX the gating /
      routing (check `isApkErrorAiFixable`, `kApkInfraErrorKinds`,
      `sendApkErrorToAi`, `pendingIdeSeedProvider` consumption in
      `new_chat_screen.dart`). The user thinks it's "clearly not routing" —
      prove it routes, or fix it so it does.
- [ ] **T5.2 — Ensure the AI gets the REAL error (v69 log tail).** Confirm
      the seed contains the actual Gradle/pub-get log tail, not a
      placeholder. If the live server image predates v69, the seed will be
      empty — FLAG "redeploy WSL image ≥ v69 so Send-to-AI carries the real
      build log" as HUMAN-NEEDED. (Code side is already correct.)
- [ ] **T5.3 — Kill the Install-button flash (cache it).** Add a lightweight
      on-device cache for the detect results so the Install button appears
      instantly from cache and revalidates in the background
      (stale-while-revalidate), instead of being hidden until a live probe
      returns. Scope: cache `apkDetect`/`webDetect` per `(user, repo, ref)`
      in local storage (e.g. shared_preferences/hive), show the cached
      installable state immediately on project open, then refresh. No flash,
      works offline for the last-known state. Keep it minimal — this is the
      one piece of the (unshipped) offline-cache PRD relevant here; do NOT
      build the whole cache layer.
      - Add `Key('apk-install-button')` assertions remain valid.
- [ ] **T5.4 — Real website deploy verify.** Pick a real web repo Joseph
      owns from GitHub/GitLab (a static site / React / etc. — choose one
      that builds cleanly). Trigger **Deploy** via the Install action's web
      target, stream the stages (`cloning → detecting → building →
      publishing → ready`), and confirm a live `https://<slug>.jeltechsolutions.com`
      URL comes back and the button flips Install→Open. If the deploy fails
      because of the one-time host TLS/Caddy wildcard step (PRD §0.1/§3.4),
      FLAG it as HUMAN-NEEDED (host config, not code) and capture the
      failing stage. If it fails for a code reason, fix it.
- [ ] **T5.5 — Don't try to fix hub2one's actual dependency** in THIS PRD
      (that's a different repo's problem and exactly what Send-to-AI is for).
      The deliverable here is: the build-failure UX works (Send to AI shows
      + routes + carries the real log), the install button is cached/instant,
      and web deploy is verified on a clean repo.

### §6.3 — Smoke gate

- [ ] `flutter analyze` clean.
- [ ] `flutter test` passes: a test that the install-button cache returns a
      cached installable state synchronously (no flash); a test that
      `isApkErrorAiFixable(missing_dep)` is true and the seed builder
      includes the log tail; the existing Send-to-AI self-targeting guard
      test still passes.

### §6.4 — REAL EMULATOR E2E (the gate)

Attach Marionette (§1.2), then:

- [ ] Open a project that has the **Install** button. Confirm it appears
      (ideally instantly from cache on a second open — screenshot the FIRST
      open and a SECOND open to show no flash). `getScreenDescription`
      should find `apk-install-button` quickly.
- [ ] Trigger a build that fails (hub2one). Confirm the **error dialog +
      "Send to AI" button** appear. Screenshot.
- [ ] Tap **Send to AI**. Confirm it routes to a new chat prefilled with the
      build error for that repo. Screenshot the prefilled composer.
- [ ] Run a **website deploy** on a clean web repo. Confirm stages stream
      and a live URL returns (or FLAG the host-TLS blocker). Screenshot the
      "ready" + the opened site (or the flagged failure).
- [ ] Record pass/fail + screenshots under "Bug 5".

---

## §7 — Final report + closeout (always runs last)

- [ ] **T-FINAL — Write the human-facing report** at
      `docs/test-reports/2026-06-09-five-bug-fix-e2e-report.md` following the
      `e2e-testing` rule structure (Summary, 🚩 HUMAN-NEEDED first, then
      Critical 🔴 / Warnings 🟡 / Info 🔵, a "Bugs fixed" table with
      pass/fail per bug, and a Screens-Tested table). Save all screenshots
      to `docs/test-reports/screenshots/` named
      `2026-06-09-bug<N>-<desc>-<n>.png` and reference them relatively.
      Build it incrementally as each bug is verified — don't wait to the end.
- [ ] **T-FINAL2 — `/docs` summary** per the project-docs rule once the work
      is meaningful: keep THIS PRD updated to `status: complete` and write a
      short `docs/FIVE_BUG_FIX_SUMMARY_2026-06-09.md` (what changed, key
      files, what still needs a WSL redeploy/host step).
- [ ] **T-FINAL3 — Self-review gate.** Re-read the full `git diff` critically
      (Homer's review step — no Sentinel in Homer). Confirm: no secrets
      committed, no server `.py` edited outside `.pockethands-patches/v0/`,
      `flutter analyze`/`flutter test` green, TS tests green, every bug has a
      screenshot or a HUMAN-NEEDED flag.

---

## §8 — Tracker (the checkbox list Homer drives)

> Homer picks the FIRST unchecked box each iter. Ordering matters: do each
> bug's fix → smoke → **emulator E2E** before starting the next bug.

- [ ] T0 — Verify §1 preconditions (emulator booted, flutter debug running,
      Marionette attached). Capture the attach proof.
- [ ] T1.1 — Pin real ungated GGUF URLs in `catalog.json` (verify each 200).
- [ ] T1.2 — Graceful 401/403 download error mapping + friendly copy.
- [ ] T1.3 — (Optional) HF token support for gated models.
- [ ] T1.4 — LLM-Profiles menu restructure (Autopilot sub-page, on-device
      item, Sentinel, then cloud profiles) + routes + Keys.
- [ ] T1-SMOKE — `flutter analyze` + `flutter test` green for Bug 1.
- [ ] T1-E2E — **Emulator: real model download completes** + menu order
      verified + screenshots. (GATE before Bug 2.)
- [ ] T2.1 — Push-driven home refresh (invalidate synced provider).
- [ ] T2.2 — Tool-call chips in transcript renderer (strip `\u200b[tool: …]`
      noise) + explain what they are.
- [ ] T2.3 — Autopilot/source label threaded through sync schema (overlay) +
      Flutter badge.
- [ ] T2.4 — Verify/harden notification deep-link (`ide_chat_id`).
- [ ] T2-SMOKE — flutter + TS tests green for Bug 2.
- [ ] T2-E2E — **Emulator: transcript shows chips not raw noise**, fresh
      sync appears at top without pull-to-refresh, deep-link opens viewer +
      screenshots. (GATE before Bug 3.)
- [ ] T3.1 — Client resilient to 405 on Dismiss (graceful clear) + FLAG
      redeploy.
- [ ] T3.3 — Empty-state explainer + disabled "Sync now" when no active repo.
- [ ] T3-SMOKE — flutter tests green for Bug 3.
- [ ] T3-E2E — **Emulator: Dismiss no longer shows HTTP 405**, empty-state
      clear + screenshots. (GATE before Bug 4.)
- [ ] T4.1 — Filter Active Runs to genuinely-running only (client-side
      status derive) + empty state.
- [ ] T4.2 — Friendly names (no raw `Conversation <hex>`).
- [ ] T4.3 — Real status pill (no "Unknown").
- [ ] T4.4 — Run-type badge (Autopilot / Cursor / Claude / OpenCode /
      GoCode) + Keys.
- [ ] T4-SMOKE — flutter tests green for Bug 4.
- [ ] T4-E2E — **Emulator: Active Runs shows only real runs with real
      names + status + type badges** + screenshots. (GATE before Bug 5.)
- [ ] T5.1 — Verify/fix "Send to AI" shows + routes on a real failed build.
- [ ] T5.2 — Ensure AI gets the real log tail (v69) or FLAG redeploy.
- [ ] T5.3 — Cache Install-button detect (kill the flash, offline last-known).
- [ ] T5.4 — Real website deploy verify on a clean repo (or FLAG host-TLS).
- [ ] T5-SMOKE — flutter tests green for Bug 5.
- [ ] T5-E2E — **Emulator: install button instant (no flash), Send-to-AI
      routes, web deploy returns a live URL** + screenshots. (GATE.)
- [ ] T-FINAL — Incremental human report at
      `docs/test-reports/2026-06-09-five-bug-fix-e2e-report.md`.
- [ ] T-FINAL2 — `/docs` summary + mark this PRD `status: complete`.
- [ ] T-FINAL3 — Self-review gate on the full diff.

---

## §9 — Question/blocker guidance for the Homer oracle

- Prefer **autonomous best-guess + screenshot** over halting. Joseph would
  rather wake up to "I tried X, here's the screenshot" than a paused loop.
- **HUMAN-NEEDED (flag, don't block, proceed to other work):** WSL overlay
  redeploys; the v69 image bump; the one-time web-deploy host TLS/Caddy
  wildcard; a 2FA prompt during OAuth; Marionette pinned to the wrong repo
  if it can't be overridden from config. List ALL of these at the TOP of
  the report under "🚩 HUMAN-NEEDED" with the exact one command/step Joseph
  must run.
- **Never** `OPENHANDS_ALLOWED_GITHUB_LOGINS` writes; never sign Joseph out;
  never commit secrets; never edit server `.py` outside
  `.pockethands-patches/v0/`.
- If an emulator E2E for a bug is blocked ONLY by a needs-redeploy backend
  change, it is acceptable to: ship the overlay + a green unit/contract
  test, verify the FLUTTER side on the emulator (mock the server response if
  needed), and FLAG the live-server verify as pending-redeploy. That counts
  as satisfying the gate for that bug — but you MUST say so explicitly in
  the report, not silently.

---

## §10 — WSL SERVER REDEPLOY IS AUTONOMOUS (correction to earlier "HUMAN-NEEDED" framing)

**Correction (2026-06-10):** earlier this PRD flagged WSL overlay redeploys as
HUMAN-NEEDED. That was wrong. The Mac CAN redeploy WSL autonomously — verified
end-to-end:

- `sshpass` is installed (`/opt/homebrew/bin/sshpass`); the WSL password is at
  `~/.config/openhandapp/wsl_password` (chmod 600). One-hop command pattern:
  ```bash
  sshpass -p "$(cat ~/.config/openhandapp/wsl_password)" \
    ssh -o StrictHostKeyChecking=no MVRAdmin@100.74.102.102 \
    'wsl -d Ubuntu-24.04 --user claude -- bash -s' < /tmp/<script>.sh
  ```
  (Pipe scripts via stdin to avoid nested-quote mangling through SSH→WSL→bash.)
- The OpenHands deploy lives on WSL at
  `/home/claude/openhands-build/current/` with `openhands-upstream/.pockethands-patches/v0/`
  + incremental `Dockerfile.vNN` files. **Running image: `pockethands-openhands:e3d9abf-patches-v69`.**

### §10.1 — Verified findings driving the deploy work

- **Bug 3 (agent-config-sync 405) IS a real deploy gap, not just an old build.**
  The running v69 image's `/app/openhands/server/agent_config_import/router.py`
  has ONLY `@auto_import_router.get("/last-sync-status")` — **no `.delete(...)`**.
  The WSL on-disk overlay also lacks it. But the **Mac repo overlay HAS it**
  (`.pockethands-patches/v0/openhands/server/agent_config_import/router.py`
  line 157 `@auto_import_router.delete("/last-sync-status")` + the
  persist-only-on-success guard at line 115). So the fix = push the Mac overlay
  to WSL and build a new image.
- **Bug 5 (APK log tail / v69) is ALREADY deployed.** Running image is v69; the
  `scrub_secrets` + real-tail-carry fix is live. So Send-to-AI already gets the
  real log. No redeploy needed for Bug 5's server side — just verify on emulator.
- **Drift to watch:** the systemd unit env declares
  `POCKETHANDS_IMAGE=pockethands-openhands:e3d9abf-patches-v39` while the
  running container is v69. When you bump to v70, set BOTH the unit's
  `POCKETHANDS_IMAGE` (and/or the `sed` image-tag line per runbook §2.5) so a
  restart doesn't silently revert to v39.

### §10.2 — The incremental build convention (mirror v69 exactly)

Each `Dockerfile.vNN`:
1. `FROM pockethands-openhands:e3d9abf-patches-v(NN-1)`
2. `COPY vNN-stage/<path> /app/<path>` for each changed file (LIVE tree)
3. `COPY vNN-stage/<path> /app/.pockethands-patches/v0/<path>` (in-image mirror)
4. `RUN find ... -name __pycache__ -prune -exec rm -rf {} +`
5. A `RUN python -c "..."` import+behaviour smoke (routes registered, the new
   symbol exists, etc.)
6. `LABEL pockethands.deploy.version="e3d9abf-patches-vNN"`

### §10.3 — NEW TASK T3.5 — Deploy the agent-config-sync DELETE fix to WSL (v70)

- [ ] **T3.5 — Build + deploy `patches-v70` with the agent-config-sync overlay.**
  Steps (run from the Mac, scripts piped over SSH→WSL):
  1. Copy the Mac repo's updated overlay file(s) to WSL into a `v70-stage/` under
     `/home/claude/openhands-build/current/`:
     `openhands/server/agent_config_import/router.py` (and `core.py` if its
     persist behaviour also changed — diff the Mac overlay vs the running image
     first). Use `scp`/`rsync` over the same sshpass SSH, OR `cat | ssh ... 'cat >'`.
  2. Write `Dockerfile.v70` `FROM ...-v69`, COPYing those file(s) into BOTH the
     live tree and the `/app/.pockethands-patches/v0/` mirror, with a smoke
     `RUN python -c` asserting `@auto_import_router.delete` route is registered
     (`'/last-sync-status'` appears for the DELETE method on `auto_import_router`).
  3. `docker build -f Dockerfile.v70 -t pockethands-openhands:e3d9abf-patches-v70 .`
  4. Bump the image tag in the systemd unit (BOTH the `POCKETHANDS_IMAGE` env line
     AND any hard-coded image ref), `systemctl --user daemon-reload`.
  5. `systemctl --user restart openhands-app; sleep 15; systemctl --user is-active
     openhands-app` — must be `active`. Tail `journalctl --user -u openhands-app
     -n 40` for stack traces.
  6. Smoke from the Mac:
     `curl -s -X DELETE -H "Authorization: Bearer <joseph JWT>"
     https://oh.jeltechsolutions.com/api/v1/admin/agent-config/last-sync-status`
     → expect 200 (NOT 405). Also clears Joseph's stale status file.
  7. **If the build fails or the service won't come back active, ROLL BACK**: set
     the unit image tag back to v69, restart, confirm active — NEVER leave the
     production server down. Capture the failure and FLAG it.
- [ ] **T3.5-VERIFY — Re-run Bug 3 emulator E2E against the redeployed server.**
  After v70 is live, the emulator "Dismiss" should fully clear server-side (200,
  no 405) and "Errors: 1" should not reappear after a refresh. Screenshot.

### §10.4 — Production-safety rules for ANY WSL deploy in this loop

- This is the LIVE production server Joseph + other users hit. A bad
  `docker build` is harmless (old image keeps running); a bad `restart` is NOT.
- ALWAYS keep a known-good rollback tag (v69) and roll back on any failure to
  reach `active` within 30s. NEVER leave `openhands-app` inactive.
- Do the build FIRST, confirm the smoke `RUN` passed (build won't tag if the
  `RUN python -c` assert fails), and only THEN flip the unit + restart.
- Do NOT touch the env file's secrets, the OAuth strategy, the JWT secret, or
  `OPENHANDS_ALLOWED_GITHUB_LOGINS`. Image swap only.
- Restart during a quiet window if possible; the restart is ~15s of downtime.
- If a concurrent Homer/Ralph is mid-build on the same host, serialize — don't
  run two `docker build`s of the OpenHands image at once.
