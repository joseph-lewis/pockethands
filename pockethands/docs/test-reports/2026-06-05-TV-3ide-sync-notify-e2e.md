# TV — 3-IDE Sync + Notify E2E Re-Confirm (device)

- **Date:** 2026-06-05
- **Device:** `emulator-5554` (Android), logged in as `@jlewi142` (github:42229769)
- **Build under test:** installed `com.jeltechsolutions.pockethands` debug APK (the
  Dart fix below is committed but NOT yet in this running APK — see deferral D2)
- **Driver:** ADB (`screencap` + `uiautomator dump` + `input tap`), per project guardrail #2
- **Iteration:** iter-039

## Scope

Re-confirm, on the current build, the full loop the user asked for:
sync → notify → continue, across the three IDE source labels (Claude, Cursor,
OpenCode). Per the PRD note, fresh Mac-side IDE sends may require a human
(headless `cursor-agent`/`claude` CLIs don't fire interactive IDE stop hooks);
verify everything device-side that does not need a human, and write
`### Deferred to human` notes for legs that do.

## Results

| # | Check | Result | Evidence |
|---|-------|--------|----------|
| 1 | Sync mode is ON | ✅ PASS | toggle `checked=true`; screenshot `TV-05-sync-section.png` |
| 2 | A connected machine is registered | ✅ PASS | "Joe-Mac (Cursor)" · last used 10h ago · added 18h ago (`TV-05`) |
| 3 | New conversations sync to the device | ✅ PASS | "IDE chats" list populated with many synced transcripts (`TV-06`) |
| 4 | Synced transcript includes the AI's last message (reads complete) | ✅ PASS | transcript renders user/assistant turns and ends on an **Assistant** turn (`TV-07`, `TV-08`) |
| 5 | Imported chat is read-only badged | ✅ PASS | banner "Read-only · synced from Claude on your computer" (`TV-07`) |
| 6 | "Continue in GoCode" affordance present + opens repo picker | ✅ PASS | button present; bottom sheet "Continue in which project?" opens (`TV-07`, `TV-09`) |
| 7 | Repo picker loads repos → new live chat can be seeded | ⚠️ BUG FOUND → FIXED | "Could not load repositories…" reproduced (`TV-09`/`TV-10`). Root-caused + fixed (see below). Device re-verify deferred (D2). |
| 8 | Source-label breadth: Claude / Cursor / OpenCode | ⚠️ PARTIAL | only **Claude**-sourced chats present on device. Cursor/OpenCode legs need fresh human IDE sends (D1). |
| 9 | Notification (foreground banner) | ☑️ Previously proven live this session | per PRD note (real Claude + Cursor stop-hook banners landed in tray); not re-driven this run |

Sync toggle ON, the Claude leg's full chain (sync → synced transcript →
read-only viewer → Continue affordance), and transcript completeness are all
re-confirmed on the live device.

## Bug found during the CONTINUE re-confirm (and fixed)

**Symptom:** tapping **Continue in GoCode** on a synced chat opens the repo
picker, but it shows *"Could not load repositories. Check your sign-in and
linked providers."* — even though the **Projects** tab loads the same GitHub
repos fine in the same session (`TV-11-projects-tab.png`). Reproduced on two
fresh attempts + after a search query, so not transient.

**Root cause:** `_RepoPickerSheet` in
`lib/features/ide_chats/external_ide_chat_screen.dart` built its search as
`GitRepositoriesQuery(baseUrl, query)` — i.e. `provider: null`. The OpenHands V1
`/git/repositories/search` endpoint declares `provider` as a **required** query
param (omitting it returns **422 Unprocessable Entity**). That 422 maps to a
non-`GitRepositoriesOk` result, which the sheet renders as the misleading
"check your sign-in" message. `ProjectListScreen` already documents this exact
constraint (`project_list_screen.dart:230-237`) and always pins a provider —
which is why Projects worked and the picker didn't.

**Fix (client-only, this iter):** the picker now mirrors `ProjectListScreen` —
it watches `linkedProvidersControllerProvider` and:
- when **GitLab** is also linked → uses the resilient all-providers fan-out
  (`github`+`gitlab`; one provider failing doesn't blank the list);
- otherwise → pins `provider: 'github'`.

Covered by `test/features/ide_chats/continue_repo_picker_test.dart` (asserts
`search()` is never called with `provider: null`, and fans out across both
providers when GitLab is linked). Scoped `flutter analyze` clean; tests pass.

## Deferred to human

### D1 — Cursor & OpenCode source-label legs (fresh Mac-side IDE sends)
The device only has **Claude**-sourced synced chats (the connected "Joe-Mac
(Cursor)" machine has been running Claude Code via Ralph, so its synced
transcripts carry `source=claude_code` → label "Claude"). Producing **Cursor**-
and **OpenCode**-sourced transcripts requires interactive sends from those IDEs
on the Mac; headless CLIs don't fire the interactive stop hooks. The device-side
viewer/continue/notify pipeline is source-agnostic (the `sourceLabelFor` mapping
already covers `cursor`→"Cursor" and `opencode`→"OpenCode" — see
`push_notification_service.dart`), so once such transcripts sync they will list
and open the same way as the Claude ones verified above.

Manual one-liner to close this leg (human, on the Mac):
1. In **Cursor**, run any agent turn to completion (so the stop hook fires + `@trygocode/sync` uploads).
2. Repeat in **OpenCode**.
3. On the device: Settings → GoCode Notify → "View synced chats" → confirm rows
   labelled "Cursor" and "OpenCode" appear; open each → read-only banner reads
   "synced from Cursor/OpenCode" → tap "Continue in GoCode" → pick a repo →
   confirm a new live chat is seeded with the transcript as context.

### D2 — On-device re-verify of the repo-picker fix
The picker fix is committed + unit-test-covered, but the APK currently installed
on `emulator-5554` predates it. After the next `flutter build apk` / reinstall,
re-run the Continue-in-GoCode → repo-picker step and confirm the repo list loads
(no "Could not load repositories" message) and a new chat seeds.

(Both items recorded as a FOLLOW-UP line in `.ralph/tracker.md`.)

## Screenshots
All under `docs/test-reports/screenshots/`:
`2026-06-05-TV-01-home.png`, `-02-chat-open.png`, `-03-settings.png`,
`-04-gocode-notify-top.png`, `-05-sync-section.png`, `-06-synced-chats-list.png`,
`-07-ide-chat-readonly.png`, `-08-ide-chat-tail.png`,
`-09-continue-repo-picker.png`, `-10-repo-search.png`, `-11-projects-tab.png`.
