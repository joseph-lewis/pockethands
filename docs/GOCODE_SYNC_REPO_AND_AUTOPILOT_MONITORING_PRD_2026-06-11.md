---
tags: [project-doc, openhandapp, gocode, sync, autopilot, notifications, deeplink, tokens, flutter, prd]
date: 2026-06-11
status: planned
---

# GoCode — Sync Repo/Branch Capture + Autopilot Monitoring & Deeplinking (PRD)

**Codename:** `GOCODE_SYNC_REPO_AUTOPILOT_MONITOR`
**Author:** Claude for Joseph
**Date:** 2026-06-11
**Target loop:** Homer (OpenAI-endpoint Ralph Wiggum loop; auto-creates its own branch)
**Status:** Ready to queue
**Test device:** Android emulator-5554 (already logged in)

---

## 0. TL;DR for the runner

Two big themes, six independently-testable deliverables. **Everything below was
grounded by reading the ACTUAL code on 2026-06-11** — do NOT re-architect things
that already exist; the catalog of "what exists" in §1 is authoritative.

**Theme A — synced IDE chats should know their repo + branch:**
1. **Capture repo + branch in the sync hook** (Cursor / Claude Code / OpenCode)
   and carry it end-to-end (TS capture → upload payload → server schema+DB →
   Dart model). Today the pipeline carries ONLY an opaque `workspace_path`
   string and nothing about git.
2. **"Continue in GoCode" auto-resolves the repo** (skips the "which project?"
   picker when the synced chat already knows its repo), and **synced chats appear
   UNDER their Project** (repo-filtered list on the Project detail screen).

**Theme B — Autopilot monitoring + notification deeplinking:**
3. **Autopilot notifications deeplink to the monitoring page**, not the bare chat.
   Tapping "Autopilot finished / question / blocked" opens the live dashboard /
   progress report with the right loop selected.
4. **Sticky-to-roof Autopilot banner** inside the loop's chat: a slim bar pinned
   under the app bar showing a mini progress bar + status; tap to expand DOWN into
   the full analytics (progress, checklist, tokens, models); collapse to reveal
   the **loop chat** so you can talk to the AI about the running PRD (adjust /
   cancel / resume / ask opinion). Works while typing; survives the keyboard.
5. **Local-loop (type-2) progress**: the on-stop hook pushes PRD + %-complete +
   checklist + branch to the server each iteration so the SAME monitoring page
   works for loops running on the user's own machine (Ralph/Homer/Autopilot
   local). Notification tap deeplinks to that summary (worst case: the project).
6. **Token usage** surfaced end-to-end for server loops (and local loops where
   the data exists): per-model / per-role (worker / oracle / oracle_prime) calls,
   tokens, wall-time — mirroring Homer's usage tracker.

**Each deliverable ships its own widget/unit tests and a green `flutter analyze`.**

---

## 1. GROUND TRUTH — what already exists (DO NOT REBUILD)

This was verified by reading the code on 2026-06-11. Treat as authoritative.

### 1.1 Sync pipeline (Theme A) — the gap is real and total
- **Capture adapters** `tools/gocode-sync/src/capture/{cursor,claude,opencode}.ts`
  each return `{ source, ide_session_id, workspace_path, title, messages }`
  (claude also `project` — a friendly LABEL, not a repo). **NONE read git.**
- **Upload** `tools/gocode-sync/src/upload.ts` `UploadBody` (lines 27-38) →
  POST `…/api/v1/ide-chats/upload`. Fields: `external_chat_id, source,
  ide_session_id, workspace_path, project?, title?, status, messages, autopilot?`.
  **No `repo`, `git_provider`, `branch`.** The `external_chat_id` hash
  (`transcript.ts:64-75`) is `(source, workspace_path, ide_session_id)`.
- **Server schema** `.pockethands-patches/v0/openhands/server/push/ide_chats_routes.py`
  `UploadRequest` (lines 121-134) has `model_config = ConfigDict(extra="forbid")`
  (line 124) — **so sending a new field today → 422**. Must relax / add fields.
- **Server DB** `.pockethands-patches/v0/openhands/server/push/models.py`
  `ExternalTranscript` (lines 406-445): columns `user_id, external_chat_id,
  source, ide_session_id, workspace_path, project?, title?, status, messages_json,
  autopilot, created_at, updated_at`. **No repo/branch/provider column.**
- **Dart model** `pockethands/lib/features/ide_chats/ide_chats_service.dart`
  `IdeChatDetail` (lines 86-130): `externalChatId, source, status, messages,
  project?, title?, workspacePath?, updatedAt?, autopilot`. **No repo/branch.**
  `IdeChatSummary` (47-83) is leaner (no `workspacePath`).
- **"Continue in GoCode"** `pockethands/lib/features/ide_chats/external_ide_chat_screen.dart`
  button lines 188-195 → `_continueInGoCode` (90-122) opens `_RepoPickerSheet`
  ("Continue in which project?", line 732) because the transcript has no repo.
  Then stages `PendingIdeSeed(repoFullName, seed)` (`continue_in_gocode.dart`)
  and pushes `NewChatScreen` with `{repo, gitProvider}` — a NEW seeded chat
  (transcript as context), NOT a live resume. Keep this seeded-chat model; only
  REMOVE the picker step when repo is already known.
- **Project detail** `pockethands/lib/features/projects/project_detail_screen.dart`
  lists only `app-conversations/search?selected_repository__eq=<full_name>`.
  Zero IDE-chat awareness. Server `GET /api/v1/ide-chats` filters by `user_id`
  only (no repo column to filter on yet).
- **REUSE THIS:** `tools/gocode-notify/src/repo_key.ts` already has
  `deriveRepoIdentity(cwd, git)` → `{ repo_key, repo_label (owner/repo), synced }`
  via `git remote get-url origin` + `normalizeRemoteUrl()` (SSH/HTTPS canonical),
  falling back to `local:<basename>`. The sync package should reuse this exact
  logic (port/share it) + add `git rev-parse --abbrev-ref HEAD` for the branch.
  DO NOT write a second, divergent repo-normaliser.

### 1.2 Autopilot UI (Theme B) — rich already, with specific gaps
- **`RalphDashboardScreen`** `pockethands/lib/screens/ralph_dashboard_screen.dart`
  — polls `GET /ralph/status` ~10s; progress bar (`ralph-dashboard-tracker-bar`),
  iter (done ✓ / failed ✗), branch, runtime+ETA, Stop, pending-question cards,
  live iter-log tail, queue strip, halted banner. Statuses include `blocked`,
  `paused_question`, `paused_thrash`.
- **`RalphProgressScreen`** `pockethands/lib/screens/ralph_progress_screen.dart`
  — one-shot `GET /ralph/progress`; attention items pinned top, header
  (project/branch/runner/state), progress bar (`ralph-progress-bar`), recent
  activity, questions+oracle answers, failed iters + lessons, hangs, sentinel,
  commit log.
- **Questions** render inline via shared `QuestionCard` — origins
  `QuestionOrigin.ralphInloop` / `ralphSynthesis` (`lib/services/structured_questions.dart`
  lines 51-52). Dashboard `_PendingQuestionsCard` (ralph_dashboard_screen.dart
  473-538) reuses the SAME card; submit → `POST /ralph/answer`.
- **Blocker reasons** ARE captured: `RalphLoopStatus.blockedReason`
  (`ralph_api.dart:496`), `RalphFailedIter.lesson` (642); server
  `ralph_events.py _title_and_body` uses `last_block_reason` as the push body.
- **Loop ↔ project/branch**: server loop `project_id == conversation_id`
  (`ralph_events.py:24-27`); Dart `RalphActiveLoop{projectId, loopId, origin, ide}`,
  `RalphProgressHeader{project, branch, runnerKind, currentState}`.
- **Notifications**: `pockethands/lib/services/push_notification_service.dart`
  (`PushNotificationKind`, `PushNotificationListener`, `_onPush` 852-957,
  `_deepLinkPush` 843-850 resets to Home then pushes target), and
  `firebase_push_notification_service.dart` (`decodeRemoteMessage` 395-438:
  payload `conversation_id, kind, source, project, chat, autopilot, ide_chat_id,
  origin, ide`). Kinds incl. `ralphQuestion, ralphHalted, ralphCompleted,
  ralphAdvanced, loopCompleted, loopHalted`.
  - **GAP:** only `ralph_halted` routes to the dashboard (875-882);
    `ralph_completed` + `ralph_question` route to the **chat** (911+);
    `loop_completed/halted` (external) route to **Home** (884-909). No kind opens
    `RalphProgressScreen` (`routeName 'ralph-progress'` exists, never used by the
    router; `kRalphDashboardRouteName` exists at line 694).
- **NO token usage** anywhere (model + server). `RalphStatus`/`RalphProgress`
  carry none. Clean greenfield add.
- **NO "discuss/adjust the loop" chat** — PRD sheet (`ralph_prd_sheet.dart`) is
  read-only; the loop's chat re-themes orange when active
  (`autopilot_loop_active.dart`, `chat_screen.dart:1076-1082`) but offers only
  Stop / View-PRD / answer-questions. No adjust/resume/discuss affordance.
- **Loop start (3 paths, all converge on `_spawn_loop`)**: `POST /api/v1/ralph/start`
  (app), `POST /api/v1/ralph/synthesize` (chat auto-route), `POST /api/v1/notify/launch`
  (`gocode-notify` desktop/IDE; `tools/gocode-notify/src/launch.ts`). IDE-launched
  loops are server-forced `origin='ide-launch'`.

### 1.3 Homer dashboard (the reference UX to selectively port)
`/Users/bigsms/.cursor/skills/homer/dashboard/static/{index.html,app.js,app.css}`
splits the project-detail view into independently-polled sections (so a slow
refresh never clears a fast one): **progress (~3s)**, **tokens (~60s, bar graph +
per-model table)**, **models (~60s, active worker + fallback cascade with 🟢/🔴
cooldown dots + live retry countdown)**, **rescues (~60s, Prime-takeover ledger +
per-worker rescue rate)**, plus Active/Completed tabs and a Stop/Merge/Archive
lifecycle bar. Token data is parsed from each iter's `agent.log`
(`round N: finish=… tokens=<n|None> dt=<s>s` + `[PRIME:<model>]`) into SQLite,
deduped by `(project, run_id, iter, round)`, aggregated by model+role. Tokens can
be NULL for subscription/PTY models — then CALLS + WALLTIME are the "who did the
work" signal. **We do NOT need full parity** — port: the mini progress bar idea,
the tokens-by-model/role table, and (if cheap) the model-cooldown dots.

---

## 2. DELIVERABLE 1 — Capture repo + branch in the sync hook (end-to-end)

**Goal:** every synced IDE chat carries the git repo identity + branch of the
workspace it was captured in, so the app can auto-resolve "which project/branch".

### 2.1 TS capture (gocode-sync) — add git fields
- **Reuse the proven derivation.** Port (or share) `gocode-notify`'s
  `tools/gocode-notify/src/repo_key.ts` `deriveRepoIdentity()` +
  `normalizeRemoteUrl()` into gocode-sync (e.g. `tools/gocode-sync/src/repo_key.ts`,
  or a shared module). DO NOT write a second normaliser. Add a tiny helper
  `deriveBranch(cwd, git)` → `git rev-parse --abbrev-ref HEAD` (trimmed);
  on failure/`HEAD` detached → `null`. NEVER throw — git missing / not a repo /
  empty all map to safe nulls (same contract as `deriveRepoIdentity`).
- Each capture adapter (`capture/cursor.ts`, `claude.ts`, `opencode.ts`) resolves
  the workspace dir it already computes (`workspace`/`cwd`), then attaches:
  - `repo_key` — 16-hex stable key OR `local:<basename>` (from deriveRepoIdentity)
  - `repo_label` — `owner/repo` OR basename (the human/clone label)
  - `git_provider` — best-effort `'github' | 'gitlab' | null` parsed from the
    normalized remote host (`github.com`→github, `gitlab.com`/self-hosted gitlab
    host→gitlab; else null). Keep it conservative — null is fine.
  - `branch` — from deriveBranch; null when unknown/detached
  - `synced` (bool) — true only when derived from a real `origin` remote
  All best-effort & fail-safe: a chat with no git still syncs exactly as today
  (all four null / `local:` fallback). This is ADDITIVE — never block a sync on
  git resolution, never slow it perceptibly (the two git calls are cheap).
- **`external_chat_id` identity:** KEEP it `(source, workspace_path,
  ide_session_id)` — do NOT fold repo/branch into the hash (a chat that gains a
  remote later must keep the same id so it updates in place, not duplicates).

### 2.2 Upload payload (gocode-sync) — extend `UploadBody`
Add to `tools/gocode-sync/src/upload.ts` `UploadBody` (and the POST body):
`repo_key?, repo_label?, git_provider?, branch?, synced?`. All optional. The
server must accept-and-store; an older server that doesn't know them must not
500 — but we control the server, so we add them there too (next).

### 2.3 Server schema + DB (overlay)
- `.pockethands-patches/v0/openhands/server/push/ide_chats_routes.py`
  `UploadRequest`: add `repo_key, repo_label, git_provider, branch, synced`
  (all `Optional[...] = None`). The model is `extra="forbid"` — these MUST be
  declared or uploads 422. Expose them on `IdeChatDetail`/`IdeChatSummary`
  response models (summary needs at least `repo_key`+`repo_label`+`branch` so the
  list can group/badge without a detail fetch).
- `.pockethands-patches/v0/openhands/server/push/models.py` `ExternalTranscript`:
  add nullable columns `repo_key (String 64), repo_label (String 512),
  git_provider (String 32), branch (String 255), synced (Boolean default False)`.
  **Migration discipline:** these are additive nullable columns. Follow the
  existing migration pattern in this file/module (there is an in-place
  `ALTER TABLE … ADD COLUMN IF NOT EXISTS`-style or SQLAlchemy create path —
  match whatever the surrounding columns use; do NOT drop/recreate the table).
  Backfill is NOT required — old rows keep null repo (they'll just still show the
  picker, which is the correct graceful degrade).
- Add an optional `repo_key`/`repo_label` filter to `GET /api/v1/ide-chats`
  (`_list_transcripts`) so the app can fetch "synced chats for THIS repo".
  Keep `user_id` scoping intact (per-user isolation — AGENTS.md rule 3).

### 2.4 Dart model
`pockethands/lib/features/ide_chats/ide_chats_service.dart`: add
`repoKey, repoLabel, gitProvider, branch, synced` to `IdeChatDetail` (parse from
`repo_key`/`repo_label`/`git_provider`/`branch`/`synced`) and the minimal subset
(`repoKey, repoLabel, branch`) to `IdeChatSummary`. All nullable. Add a
`bool get canAutoResolveRepo => synced == true && (repoLabel?.isNotEmpty ?? false)`.

### 2.5 SERVER OVERLAY discipline (AGENTS.md rules 1 + 5)
The `.py` under `.pockethands-patches/v0/…` bakes into the Docker image at BUILD
time. **Author + COMMIT** these overlay edits. DO NOT attempt the live Docker
rebuild from inside the loop — mark the live-deploy step "operator-verified" and
NEVER fail/stall the loop on the rebuild. The Mac repo is source-of-truth.

### 2.6 Tests (Deliverable 1)
- gocode-sync vitest: `deriveRepoIdentity`/branch reused → adapters emit
  repo_key/label/provider/branch; `local:` fallback when no origin; null branch
  on detached HEAD; a no-git workspace still produces a valid upload body.
- Server pytest: upload WITH the new fields persists+round-trips; upload WITHOUT
  them still works (back-compat); `GET /ide-chats?repo_key=` filters correctly
  and stays user-scoped (isolation test: user B can't see user A's repo chats).
- Dart unit: `IdeChatDetail.fromJson` parses new fields incl. all-null; legacy
  payload (no fields) → nulls + `canAutoResolveRepo == false`.

---

## 3. DELIVERABLE 2 — Continue auto-resolves repo + synced chats under Project

### 3.1 "Continue in GoCode" skips the picker when repo is known
In `external_ide_chat_screen.dart` `_continueInGoCode`:
- If `detail.canAutoResolveRepo` is true AND the app can find a matching
  GoCode-visible repo (match `detail.repoLabel` against the user's linked repos —
  reuse whatever provider the picker already lists; prefer an exact
  `owner/repo` + `gitProvider` match), then **skip `_RepoPickerSheet`** and go
  straight to staging `PendingIdeSeed(repoFullName: <resolved>, seed: …)` and
  pushing `NewChatScreen` with `{repo, gitProvider, branch: detail.branch}`.
- If `detail.branch` is known and `NewChatScreen` supports a starting branch,
  pre-select it (the new chat starts on the SAME branch the IDE session was on).
  If branch can't be honored (not present on the remote, etc.), fall back to the
  default branch — never error.
- If repo can't be resolved (no match among the user's repos, or `synced=false`),
  **keep today's picker** exactly as-is (graceful degrade). Show a one-line hint
  in the picker when we DID know a repo label but couldn't match it
  (e.g. "From <owner/repo> — not in your GoCode repos; pick one to continue").
- KEEP the "new seeded chat, not a live resume" model + `buildIdeSeedMessage`
  context-packing (`continue_in_gocode.dart`) — only the picker step changes.

### 3.2 The "Continue" button opens the chat ready to type
After Continue (auto-resolved OR picked), the user lands in the new chat with the
composer focused/ready (NewChatScreen → ChatScreen). Confirm the seeded chat
opens at the BOTTOM (Deliverable from the prior UX overhaul already does this for
the chat list). No extra taps to start typing.

### 3.3 Synced chats appear UNDER their Project
- `pockethands/lib/features/projects/project_detail_screen.dart`: add a section
  (below or tabbed alongside the conversations list) "Synced IDE chats" that
  queries `GET /api/v1/ide-chats?repo_key=<this repo's key>` (or `repo_label`).
  Derive THIS project's repo_key the same way (the app knows the repo
  `fullName`+`gitProvider`; compute the same normalized key, OR ask the server to
  match by `repo_label`). Reuse the existing IDE-chat row/tile widget from
  `ide_chats_list_screen.dart` (read-only, badged). Tapping a row opens the
  read-only `ExternalIdeChatScreen` (with its now-working Continue).
- Empty state: if no synced chats for this repo, render nothing (no empty box) —
  keep the project page clean.
- This is ADDITIVE; do not disturb the existing conversations list or its
  `selected_repository__eq` query.

### 3.4 Tests (Deliverable 2)
- Widget: synced chat WITH resolvable repo → Continue does NOT show the picker;
  pushes NewChatScreen with the right `repo`+`gitProvider`(+`branch`).
- Widget: synced chat with `synced=false`/unmatched repo → picker STILL shows
  (regression guard) + the "from <repo>" hint when a label was known.
- Widget: ProjectDetailScreen lists synced chats for its repo_key; another repo's
  chats are NOT shown; empty → no section. Existing conversations list unchanged.

---

## 4. DELIVERABLE 3 — Autopilot notifications deeplink to the monitoring page

**Goal:** tapping an Autopilot notification opens the right monitoring surface
with the loop selected — NOT the bare chat or the homepage.

### 4.1 Routing changes (`push_notification_service.dart` `_onPush`)
Today: only `ralph_halted` → dashboard; `ralph_completed`/`ralph_question` → chat;
external `loop_completed/halted` → Home. Change to (driver = `kind` + the payload
the server already sends — `conversation_id`/`project`/`origin`/`ide`):

| Notification kind | New deeplink target |
|---|---|
| `ralph_completed` | **Autopilot monitoring page** for that loop (the live dashboard if still resolvable, else the progress report `RalphProgressScreen`) |
| `ralph_question` | **Loop chat with the question card in view** (chat is correct here — the inline `QuestionCard` is the answer surface) AND ensure the sticky banner is present so the user can jump to analytics. Acceptable: open chat scrolled to the pending question. |
| `ralph_halted` / blocked | **Monitoring page**, attention/blocker reason visible (keep dashboard; also surface `blockedReason` — see §4.3) |
| `ralph_advanced` | Monitoring page for the now-active queued loop |
| `loop_completed` / `loop_halted` (external/local, type-2) | **Local-loop summary page** (Deliverable 5) for that project; worst case → the project, NOT bare Home |

- Continue to use `_deepLinkPush` (reset to Home then push target) so a back
  button always exists (the 2026-06-04 root-cause fix — preserve it).
- Wire `RalphProgressScreen.routeName` ('ralph-progress') + `kRalphDashboardRouteName`
  into the router so these targets are reachable by deeplink. Pass the
  loop/project id through the route args.
- Respect `foregroundedConversationIdProvider` suppression (don't yank focus if
  the user is already looking at that loop's chat).

### 4.2 Server payload (only if a field is missing)
`ralph_events.py` already tags `data_extra={"source":"gocode","autopilot":"true",
**origin_data}` and sets `oh://conversations/<id>`. Confirm the payload carries
enough to pick the target (loop/project id + kind). If a `route`/`target` hint is
needed to distinguish "open dashboard" vs "open chat", add a minimal
`data.autopilot_target` field server-side and honor it client-side (optional —
prefer deriving from `kind` if sufficient).

### 4.3 Dashboard surfaces the blocker reason
`ralph_dashboard_screen.dart` `_StatusCard`: when `loopStatus.blockedReason` is
non-null, show it (today only `_ProgressCard` in the progress screen does). So a
halted-loop deeplink lands somewhere the WHY is immediately visible.

### 4.4 Tests (Deliverable 3)
- Unit/widget on `_onPush` routing: each kind maps to the asserted route + args
  (use a fake navigator/router). `ralph_completed` → monitoring; `loop_completed`
  → local summary/project; back-stack always has Home.
- Widget: dashboard shows `blockedReason` when set.

---

## 5. DELIVERABLE 4 — Sticky-to-roof Autopilot banner + loop chat

**Goal (user's vision, verbatim intent):** inside a loop's chat, a slim banner
**stuck to the roof under the app bar**: "Autopilot in progress · tap to see more"
WITH a mini progress bar visible at a glance. Tap → it **expands DOWN** to reveal
the full analytics (progress, checklist, current iter, branch, tokens, models).
Collapse → reveals the **chat** tied to that autopilot loop so you can talk to the
AI about the running PRD. You can keep typing while it's stuck; it survives the
keyboard.

### 5.1 The sticky banner (collapsed state)
- A persistent header pinned directly under the `AppBar` in the loop's
  `ChatScreen` (the chat whose `conversationId == loopId/projectId`, the one that
  already re-themes orange via `autopilot_loop_active.dart`). Build on/replace the
  existing `RalphComposerStatusStrip` rather than adding a parallel system — but
  it must live at the ROOF (under app bar), not above the composer, per the user.
  (If the existing strip is composer-anchored, add a new roof banner and route the
  strip's data into it; keep one source of truth for status.)
- Collapsed content: a status label (Running / Paused-question / Blocked /
  Completed), a **mini `LinearProgressIndicator`** showing tracker %
  (`status.iterTotalDone / tracker total`), a compact "iter N · branch" caption,
  and an affordance (chevron) indicating it expands. Keyed
  `autopilot-roof-banner-collapsed` for tests.
- Tapping anywhere on the collapsed banner expands it. The composer stays
  usable the entire time (banner is a sliver/header, not a modal) — you can type
  while it shows. It must remain visible + correctly laid out when the keyboard
  is up (no jump, no overlap — same keyboard-safety discipline as the queued
  banner from the prior UX overhaul; reuse that approach).

### 5.2 The expanded state (analytics)
- Expands DOWN to a capped, scrollable panel (cap ~55–70% of vertical space;
  scroll within). Content = the live monitoring analytics, reusing the EXISTING
  dashboard widgets/data where possible (don't duplicate):
  - progress bar + % + iter (done ✓ / failed ✗)
  - the **tracker checklist** (tasks done/total, current task) — render the
    checklist nicely (reuse the progress-report rendering if available)
  - branch + runtime + ETA
  - **tokens** summary (Deliverable 6) — at least the headline (total tokens /
    calls / which model is doing the work) with a "details" affordance
  - **models** (active worker + fallback cascade; cooldown dots optional this round)
  - pending question card(s) inline (reuse `_PendingQuestionsCard`/`QuestionCard`)
  - blocker reason when blocked
  - a "Stop" action (guarded `POST /ralph/stop`) and "Open full report" → push
    `RalphProgressScreen` for the deep view.
- Keyed `autopilot-roof-banner-expanded`. A close/collapse control returns to the
  collapsed bar + reveals the chat beneath.

### 5.3 The loop chat (talk to the AI about the running PRD)
- Below/behind the banner is a CHAT tied to this autopilot loop (it already IS a
  conversation: `conversation_id == loopId`). The user can type messages to:
  adjust the PRD, ask the AI's opinion, ask it to cancel or resume, fix a
  conflict, etc. This chat must be tied to: (a) the autopilot PRD, (b) the
  project, (c) the autopilot branch the loop created.
- **How messages reach the loop:** prefer the existing conversation event stream
  (the loop runs as a server conversation; a user turn is a normal message into
  it). For control intents (cancel / resume / "adjust PRD"), wire explicit,
  safe actions:
  - **Cancel** → guarded `POST /ralph/stop` (exists).
  - **Resume** → if a resume endpoint exists use it; else a paused-question /
    blocked loop resumes by answering/clearing the blocker (document which).
  - **Adjust PRD / ask opinion** → a normal chat message; the loop's
    next-iteration agent reads the conversation. If a mid-loop "re-read PRD"
    affordance is cheap (the loop driver re-reads config each iter — Homer does;
    confirm GoCode's), surface an "applied next iter" hint. If NOT safely
    supported, the chat still records the message + the banner shows "your note
    will be considered next iteration" — do NOT pretend an unsupported control
    works. Be honest in the UI about what takes effect when.
- The PRD remains viewable (existing read-only `ralph_prd_sheet.dart`) from the
  expanded panel.

### 5.4 Reachable from Home / Autopilot tab
- The home `RalphStatusTile` and the Autopilot tab (`active_runs_screen.dart`)
  must open this same loop chat-with-roof-banner (so monitoring is reachable
  without a notification). Tapping an active loop → its chat → roof banner present.

### 5.5 Tests (Deliverable 4)
- Widget: collapsed banner shows mini progress bar + status + iter/branch; tap
  expands; expanded shows checklist + progress + Stop + "Open full report";
  collapse reveals chat + composer usable throughout.
- Widget: keyboard up → banner still visible, no layout jump/overlap, composer
  still works (mirror the queued-banner keyboard test).
- Widget: a non-loop chat shows NO roof banner (regression guard).
- Widget: typing a message in a loop chat sends it to the conversation; Stop
  calls the guarded endpoint.

---

## 6. DELIVERABLE 5 — Local-loop (type-2) progress via the stop-hook

**Context:** Type-2 loops are Ralph/Homer/Autopilot running on the USER's own
machine. Today the `gocode-notify` on-stop hook only fires question/halt/fail/
complete notifications; tapping them lands on Home (worst case). There is no live
progress for local loops because nothing pushes loop state to the server.

**Goal:** make the SAME monitoring page work for local loops by having the on-stop
hook push a lightweight progress snapshot to the server each time it fires, and
deeplink the notification to that summary. Branch may be unknowable for local
loops (they don't push to git until done) — handle gracefully.

### 6.1 What the hook can read locally (cull to what exists)
The on-stop hook runs ON the user's machine next to the loop's `.ralph/`/`.homer/`
state. It can read (best-effort, read-only):
- **PRD title** + path (from `.ralph/prd.md` / config).
- **Progress**: tasks done / total from `tracker.md` (count `- [x]` vs
  `- [ ]`), current iter, last iter outcome (from `runner.log`/state.json).
- **Status**: running / paused-question / blocked / completed / failed (+ reason
  / question text if present).
- **Branch**: from `git rev-parse --abbrev-ref HEAD` in the loop's worktree IF it
  has one; for a not-yet-pushed local loop the branch is local-only — send it as
  `branch` with a `branch_pushed=false` flag (the app shows it but notes it's
  local). If truly unknowable → null.
- **repo_key/repo_label**: reuse `deriveRepoIdentity` (Deliverable 1) on the loop
  cwd so the local loop ties to the right PROJECT in the app.
- **Tokens (optional)**: if a local usage source exists (Homer's
  `agent.log` `tokens=`/`[PRIME:]` lines), parse a light summary; else omit
  (type-2 token data is best-effort — cull if absent, per user).

### 6.2 Server endpoint for local-loop snapshots
Add `POST /api/v1/notify/loop-progress` (overlay, auth via the same `gck_`
key→user binding `notify/launch` uses — NOT JWT). Body: `{ repo_key, repo_label,
git_provider?, branch?, branch_pushed?, prd_title, prd_excerpt?, status,
tasks_done, tasks_total, iter_current, last_iter_outcome?, blocked_reason?,
question?, tokens_summary?, loop_kind ('ralph'|'homer'|'autopilot'), origin,
ide }`. Server stores the latest snapshot per (user, repo_key, loop) in a small
table (`ExternalLoopProgress` or similar) — last-write-wins, lightweight. This is
NOT the rich server-loop status; it's a mirror for monitoring + deeplink.
Per-user isolated (AGENTS.md rule 3). Rate-limit same as notify/launch.

### 6.3 Hook wiring (gocode-notify)
- `tools/gocode-notify/src/on_stop.ts`: after composing the notification, also
  POST the progress snapshot (best-effort; a failed POST NEVER blocks the hook /
  the loop). Add a `loop-progress` sender in `src/send.ts`/a new `loop_progress.ts`
  mirroring `launch.ts`'s POST helper. Reuse `repo_key.ts`.
- The notification payload gains the loop's `repo_key`/`project` so the tap can
  deeplink to the local-loop summary (Deliverable 3's `loop_completed/halted`
  row).

### 6.4 Local-loop summary page (Flutter)
- A read-only summary screen (reuse `RalphProgressScreen`'s layout/widgets where
  possible, or a trimmed variant `LocalLoopSummaryScreen`) fed by
  `GET /api/v1/notify/loop-progress?repo_key=` (latest snapshot). Shows: PRD
  title, progress bar + %, checklist (done/total), status + blocker/question,
  branch (with "local — not pushed yet" note when `branch_pushed=false`), tokens
  if present. NO Stop/answer controls (we can't control a loop on the user's
  machine from the server) — it's observe-only, with a clear "running on your
  computer" banner. If the user wants to act, they do it on their machine.
- Reachable from: the notification tap (Deliverable 3) AND the Autopilot tab
  (list local + server loops together; `active_runs_screen.dart` already
  discovers loops — extend to include local snapshots).
- Worst-case fallback (no snapshot yet / stale): deeplink opens the PROJECT the
  loop belongs to (not bare Home), per the user.

### 6.5 Tests (Deliverable 5)
- gocode-notify vitest: on_stop composes + posts a snapshot; tracker.md parse
  (done/total); branch read incl. `branch_pushed=false`; a failed POST does not
  throw / does not block. repo_key reuse verified.
- Server pytest: `POST /notify/loop-progress` upserts last-write-wins, user-scoped
  (isolation test); `GET …?repo_key=` returns latest; auth via gck_ key.
- Dart widget: LocalLoopSummaryScreen renders snapshot incl. local-branch note +
  observe-only banner; empty/stale → graceful.

---

## 7. DELIVERABLE 6 — Token usage (end-to-end)

**Goal:** surface per-model / per-role (worker / oracle / oracle_prime) token +
call + wall-time usage for autopilot loops, mirroring Homer's usage tracker.
Primary target = SERVER loops (type-1); local loops get it best-effort (§6.1).

### 7.1 Server: accumulate usage per loop
- Server autopilot loops run as OpenHands conversations — OpenHands already tracks
  LLM metrics (token usage / cost) per conversation/LLM. Source the per-loop
  usage from OpenHands' existing metrics (preferred) rather than re-parsing logs.
  Look for the LLM metrics/`llm_metrics`/usage accumulation on the conversation
  the loop runs in. If that's not readily exposed, fall back to parsing the loop's
  iter logs for token lines (Homer-style: `tokens=`/`finish=`/`[PRIME:<model>]`),
  attributing role by which model was active that round (worker vs the
  Prime-takeover model vs the oracle/ASK calls).
- Aggregate by `(model, role)`: `calls, tokens (nullable), walltime`. Tokens may
  be NULL for subscription/PTY models → show calls+walltime as the signal (mirror
  Homer's README behavior). Dedup so re-reads are idempotent.
- Expose `GET /api/v1/ralph/tokens` (or extend `/ralph/progress`) returning
  `{ overall: {calls, tokens, walltime}, by_model_role: [{model, role, calls,
  tokens, tokens_unknown_count, walltime_seconds}] }`. Per-user scoped.

### 7.2 Dart model + UI
- Add `RalphTokenUsage` model (overall + per-model/role rows) in `ralph_api.dart`;
  fetch via the new endpoint (poll ~60s, like Homer's tokens section).
- Render a **tokens section**: a headline (total tokens or "tokens n/a —
  subscription model", total calls, top working model) + an expandable
  per-model/role table (model · role · calls · tokens · walltime). Show a "TOK?"
  indicator/count when some rows have null tokens (explain: subscription model).
  Keep it compact in the roof-banner expanded panel (Deliverable 4) with a "full
  table" affordance into `RalphProgressScreen`/dashboard.
- Local loops: if `tokens_summary` present in the snapshot (§6.1) show it; else
  hide the section (don't show an empty/zeroed table).

### 7.3 Tests (Deliverable 6)
- Server pytest: token aggregation by model+role; null-token rows counted, not
  summed as 0; idempotent re-read; user-scoped.
- Dart unit: `RalphTokenUsage.fromJson` incl. null tokens + TOK? count.
- Widget: tokens section renders headline + table; null-token model shows "n/a"
  not "0"; absent data → section hidden.

---

## 8. HARD GATES (every iteration must keep these green)

1. **`flutter analyze` → "No issues found!"** in `pockethands/` after any Dart edit.
2. **`flutter test`** → no NEW failures vs the branch baseline. NOTE: ~28 tests
   are PRE-EXISTING flaky on main (apk_crash_dialog, active_runs, llm_profiles
   timing/mock suites) — do NOT chase those; only your new/changed tests + the
   suites you touch must be green. If unsure, compare against the merge-base
   baseline before claiming a regression.
3. **gocode-sync / gocode-notify**: their TS test suites (vitest) pass for any
   `tools/gocode-*` edit. Run the package's existing test command.
4. **Server overlay**: pytest under `.pockethands-patches/v0/tests/` passes for
   any `.py` overlay edit. New endpoints/columns get tests.
5. **Per-user isolation (AGENTS.md rule 3)**: every new server read/write is
   user-scoped; add an isolation test (user B cannot see user A's synced chats /
   loop snapshots / tokens). NON-NEGOTIABLE.
6. **Overlay deploy discipline (AGENTS.md rule 1)**: author + commit overlay `.py`;
   DO NOT run the live Docker rebuild from the loop; mark live-deploy
   operator-verified. NEVER stall the loop on the rebuild.
7. **Commit before any branch switch (AGENTS.md rule 5).**
8. **Additive & graceful**: every new field/column is nullable; a chat/loop/
   payload missing the new data must behave exactly as today (picker still shows,
   section hides, etc.). No hard dependency on the new fields.
9. **Keyboard-safety**: the roof banner (D4) must not jump/overlap when the
   keyboard toggles — reuse the queued-banner approach that already shipped.
10. **Don't break the prior UX overhaul** (now on main): chat-opens-at-bottom,
    queued banner, new-chat picker, local-first git, home redesign — regression
    tests for any file you touch that those features also touch.

## 9. TESTING ON THE EMULATOR (emulator-5554, already logged in)

- Prefer Marionette MCP for Flutter driving if connected; else widget tests are
  the gate (the loop CANNOT rely on a human for emulator taps).
- Smoke flows to verify where feasible (don't block the loop on these — they're
  bonus over the widget tests):
  - Open a synced chat that HAS a repo → Continue → no picker → lands in chat.
  - Open a synced chat with NO repo → Continue → picker still shows.
  - Project detail → Synced IDE chats section lists the repo's chats.
  - A (mock/real) active loop chat shows the roof banner; tap expands; collapse
    reveals chat; keyboard up keeps banner visible.
  - Simulate each autopilot notification kind → asserts the right screen opens
    (unit-level on `_onPush` is the real gate; emulator is confirmation).

## 10. OPEN QUESTIONS — RESOLVED (do not re-ask; build per these)

- **Q: Skip the Continue picker only when repo resolvable?** YES. If
  `synced && repoLabel` matches a user repo → skip; else keep picker (graceful).
- **Q: Carry the IDE branch into the new chat?** YES when the remote has it; else
  default branch. Never error on a missing branch.
- **Q: ralph_question deeplink → chat or dashboard?** CHAT (the inline QuestionCard
  is the answer surface), but ensure the roof banner is present to jump to
  analytics. completed/halted/advanced → monitoring page.
- **Q: Local loop branch?** Send it best-effort with `branch_pushed=false`; the
  app shows it + notes "local — not pushed yet". Null when unknowable. Worst-case
  notification tap → the PROJECT, not Home.
- **Q: Token source for server loops?** Prefer OpenHands' existing per-conversation
  LLM metrics; fall back to iter-log parsing (Homer-style) only if metrics aren't
  exposed. Null tokens for subscription models → show calls+walltime.
- **Q: One status source for the roof banner?** YES — reuse/extend the existing
  Ralph status data + `RalphComposerStatusStrip` data; don't fork a parallel
  status system. The banner is a NEW location (roof), one data source.
- **Q: Build the loop-chat control actions that aren't safely supported?** NO —
  be honest in the UI. Stop = supported (guarded endpoint). Adjust-PRD / opinion =
  a normal chat message ("considered next iteration"). Resume = only if a real
  endpoint exists; otherwise via answering the blocking question. Never fake a
  control.

## 11. OUT OF SCOPE (do NOT build this round)

- Live two-way control of LOCAL (type-2) loops from the phone (we can't reach the
  user's machine; type-2 is observe-only).
- Rewriting the question/answer system (it's complete — reuse `QuestionCard`).
- A full Homer-parity dashboard (rescues ledger, per-worker rescue-rate graphs,
  Chart.js visualizations) — only the mini progress bar + tokens table (+ optional
  cooldown dots) port this round.
- Cost/billing in dollars (tokens + calls + walltime only).
- Changing the seeded-chat model of "Continue" into a true live resume.
- The live Docker image rebuild/deploy (operator-verified, out of loop).

## 12. SUGGESTED SEQUENCING (the loop may reorder, but this is logical)

1. **D1** (sync repo/branch capture) — foundational; unblocks D2.
   TS → server schema/DB → Dart model → tests.
2. **D2** (Continue skip-picker + synced-under-project) — depends on D1.
3. **D3** (notification deeplink routing) — mostly client; independent.
4. **D6** (token usage server + model) — server-first; feeds D4's panel.
5. **D4** (sticky roof banner + loop chat) — pulls D6 + existing dashboard data.
6. **D5** (local-loop progress) — hook + endpoint + summary screen; can parallel.

Commit per deliverable (and per sub-step for D1's e2e chain). Keep each iter
small and independently green.

---

## 13. DONE = all of:

- Synced chats carry repo+branch; Continue skips the picker when resolvable and
  honors the branch; synced chats list under their Project. (D1+D2)
- Every autopilot notification opens the correct monitoring surface (not bare
  chat/Home); blocker reason visible on halt. (D3)
- A sticky roof banner with mini progress bar appears in loop chats, expands to
  analytics, collapses to a usable loop chat (adjust/cancel/ask), keyboard-safe,
  reachable from Home/Autopilot tab. (D4)
- Local loops mirror progress to the server via the on-stop hook; the same
  monitoring/summary works for them; tap deeplinks to the summary (worst case the
  project). (D5)
- Token usage (per model/role: calls/tokens/walltime) shows for server loops
  (and local where available), null-token-safe. (D6)
- `flutter analyze` clean; new/changed tests green; isolation tests added;
  overlay `.py` committed (deploy operator-verified); prior UX overhaul intact.
