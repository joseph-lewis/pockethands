---
tags: [project-doc, pockethands, gocode, notifications, fcm, push, autopilot, ralph, homer, ux, ralph-prd]
date: 2026-06-07
status: planned
---

# GoCode Notifications — Project/Chat Name + Autopilot Differentiation (PRD)

> **Ralph PRD.** Makes phone notifications distinguishable: show the PROJECT/CHAT
> name in every notification, and clearly flag when a notification is from an
> **Autopilot (Ralph/Homer) loop** finishing vs a normal hand-driven chat turn.
> Spans three layers (Flutter client + the `@trygocode/notify` npm package + the
> Ralph/Homer loop scripts + a server-forward check), so it's real multi-layer
> work — hence a dedicated loop. Build E2E with tests + a live verification.

## 0. The problem (verbatim user report + screenshot evidence)

The user's phone shows a stack of **identical** notifications:

```
✅ Cursor — Agent finished
Your coding run finished — tap to review.
```

…repeated 11× with only the relative time differing. The user asks:
1. *"My notifications are still not differentiating when my ralph/homer loops are
   finishing? I thought it would say Autopilot…"*
2. *"They all look the same."*
3. *"It would be nice to have the chat/conversation name or even the project name
   in the notification message body/description or title."*

This PRD fixes all three. This has been attempted before and **kept not landing**
because the work touches THREE separate deploy targets that must align (see §1).

## 1. Why past attempts didn't stick (root-cause map — READ FIRST)

### 1.0 CRITICAL ARCHITECTURE CLARIFICATION (corrects an earlier misframing)

A deeper trace (2026-06-07, second pass) corrected an important misunderstanding:

- **Ralph/Homer loops do NOT run the agent inside Cursor.** Ralph's `claude-tmux`
  runner launches `claude` in its OWN standalone tmux pane; Homer's python runner
  has no `claude`/stop-hook at all. So **the Cursor stop hook never fires for loop
  iterations.** Loops ALREADY self-report via `_loop_inner.sh::push_notify_local`
  (`gocode-notify send --kind loop_completed --source ralph --project … --title
  "Autopilot finished"`). **No consumer/IDE/script changes are required for a loop
  to be detectable as a loop — the loop announces itself.**
- **The user's screenshot of 11× "✅ Cursor — Agent finished" is NOT loops.** It is
  their INTERACTIVE Cursor session (normal chats, one ping per turn) via
  `~/.cursor/hooks.json` → `on-stop --source cursor`. Those SHOULD look like normal
  chat pings — they are not loop completions.
- **Therefore the "differentiation" the user wants is almost entirely a CLIENT
  RENDERING problem**, not a detection problem: the loop's `loop_completed` ping
  already carries source+autopilot-able kind, but (a) the client doesn't render the
  Autopilot/project distinctly enough, and (b) the project name passed is the ugly
  worktree dir. There is NO need to env-mark consumers or have third parties "add
  anything" — a loop that uses this package's `send --kind loop_completed` is
  self-identifying. (An OPTIONAL generic env marker — §3.2a — is a nice-to-have for
  a hypothetical loop that runs the agent INSIDE an IDE we don't control, but it is
  NOT needed for Ralph/Homer and is explicitly low priority.)

### 1.0a SOURCE-OF-TRUTH LOSS (must fix — separate Homer task, see §9)

`@trygocode/notify` is **published at v0.2.0** (globally installed) but the source
repo `/Users/bigsms/src/gocode-notify-public` is stuck at **v0.1.2** and is MISSING
the TypeScript source for the 4 files added in 0.2.0:
`dedup_lock`, `launch`, `on_stop`, `opencode` (verified by diffing the published
`dist/src/*.js` against `src/*.ts`). The other 20 modules have source. `@trygocode/
sync` (the other hook package) similarly has no local source. **Editing the package
cleanly is blocked until the 0.2.0 source is reconstructed + committed.** This is
its own task (§9) and the user asked to run it as a **Homer** loop.

### 1.1-trace The original field-plumbing trace (still valid)

A full pipeline trace (2026-06-07) found the fields are *plumbed* but the
**display** and **flagging** are incomplete. The pipeline is:

```
SENDER (Mac)                    SERVER (WSL/Docker)             PHONE (Flutter app)
@trygocode/notify  ──/notify/send──▶  notify_routes.py  ──FCM data──▶  firebase_push_
(npm, global)                    forwards source/                notification_service.dart
                                 project/autopilot               renders title + body
```

| Field | Sender sends? | Server forwards? | Client DISPLAYS? | Net result |
|---|---|---|---|---|
| `source` (cursor/ralph/…) | ✅ | ✅ | ✅ in title | works |
| `project` | ✅ (on-stop derives `repo_label`; loop passes `--project`) | ✅ (`notify_routes.py:988`) | ❌ **stored, never rendered** | **MISSING on phone** |
| `autopilot` | ❌ NOT by per-turn stop hook; ✅ by loop's own `loop_completed` ping | ✅ | ✅ in title (if true) | **never shows for Cursor-stop pings** |

**Three concrete root causes:**

1. **Client drops `project`.** `firebase_push_notification_service.dart`
   `decorateNotificationTitle()` uses `source`+`autopilot` only; the body is the
   raw server body. `project` is parsed (line ~420) and stored on
   `PushNotification` (line ~463) but **never placed in the title or body**. → Fix
   in the client (§3.1).
2. **Per-turn Cursor/Claude stop hooks can't carry Autopilot.** `~/.cursor/hooks.json`
   calls `npx @trygocode/notify on-stop --source cursor` on EVERY turn (normal
   chats included). `on_stop.js` never sets `autopilot`. So a loop finishing looks
   identical to a chat finishing. The RELIABLE autopilot signal is the loop's OWN
   completion ping (`_loop_inner.sh push_notify_local` already sends
   `--kind loop_completed --source ralph`), which the server badges as Autopilot.
   The fix is to make the loop path authoritative AND ensure the npm package
   forwards an explicit `--autopilot` flag end-to-end (§3.2, §3.3).
3. **`project` is often the wrong/empty string.** The loop passes
   `--project "$PROJECT_NAME"` = the *directory basename*, which for a worktree run
   is e.g. `ralph-20260607-211432` (ugly + meaningless). And `on_stop.js`'s
   `repo_label` can be empty when cwd has no git origin. → Derive a FRIENDLY
   project/chat name (§3.4).

## 1.1 Layer ownership + deploy targets (so Ralph plans the rollout)

| Layer | Repo/path | How it ships | Owner of which fix |
|---|---|---|---|
| Flutter client | `pockethands/lib/services/firebase_push_notification_service.dart` | App build (APK/IPA) | Fix #1 (display project), Fix #3 (autopilot title already supported — verify) |
| npm package | `@trygocode/notify` (global at `/opt/homebrew/lib/node_modules/@trygocode/notify`; source repo is SEPARATE — locate it, see §2) | `npm publish` + reinstall, OR a local patch the loop calls | Fix #2 (autopilot flag), Fix #3b (friendly name) |
| Loop scripts | `~/.cursor/skills/ralph/scripts/_loop_inner.sh` + `_common.sh` | Edit-in-place (NOT this git repo) | Fix #2 (pass `--autopilot`), Fix #3 (pass friendly name) |
| Server | `.pockethands-patches/v0/openhands/server/push/notify_routes.py` + `dispatcher.py` | overlay→image rebuild (runbook §2.5) | Verify-only (already forwards all 3); add body-project fallback ONLY if §3.1 decides server-side |

## 2. Locate the `@trygocode/notify` source (T-N0, do FIRST)

The globally-installed package is COMPILED JS (`dist/src/*.js`). The TypeScript
source lives in a separate repo. Find it before editing:

- Check `npm view @trygocode/notify repository` and the package.json `repository`
  field at `/opt/homebrew/lib/node_modules/@trygocode/notify/package.json`.
- Likely a sibling project under `/Users/bigsms/src/` (search for `on_stop.ts`,
  `send.ts`, `package.json` with name `@trygocode/notify`).
- If the source repo is found: make changes there, rebuild (`npm run build`),
  bump version, and decide publish-vs-local-link with the user.
- If the source repo is NOT found / not desired to touch: the loop scripts can pass
  the new flags to the EXISTING CLI surface (e.g. `send --autopilot` if supported;
  if not supported, this PRD adds it to the source repo — do NOT hand-edit the
  compiled `dist/*.js` as the permanent fix, though a temporary local patch is OK
  to unblock a live test as long as it's documented).

Write findings → `docs/test-reports/2026-06-07-notif-diff/package-source.md`.

**Decision gate:** confirm with the journal whether we're editing the npm source
repo or routing around it via loop-script flags. Both are acceptable; pick one and
record it so the rollout (§5) is unambiguous.

## 3. Design

### 3.1 Show project/chat name on the phone (the high-value fix)

**Client-side** (`firebase_push_notification_service.dart`):
- Parse `project` (already done at ~line 420) AND a NEW optional `chat`/`title`
  context if present (see §3.4 for what the sender provides).
- **Body:** when `project` is non-blank, prefix the body with it:
  `"<project> · <existing body>"` →
  e.g. `"openhandapp · Your coding run finished — tap to review."`
  When a chat/conversation name is present, prefer the most specific:
  `"<project> › <chat> · <body>"` (keep it short — phones truncate ~2 lines).
- **Title:** OPTIONAL — also fold `project` into the decorated title AFTER the
  source label: `"✅ Cursor · openhandapp — Agent finished"`. Keep it from getting
  too long; if title+project exceeds a sane width, prefer project-in-body only.
  Make this a single well-tested helper (`decorateNotificationTitle` already
  exists and is `@visibleForTesting` — extend it, keep tests green).
- This is the ONLY change needed to make the user's #3 ask work, and it works for
  EVERY source (Cursor/Claude/GoCode/Ralph) because they all already send
  `project`. Ship it even if §3.2/§3.3 slip.

**Decide client-vs-server for the body prefix:** doing it CLIENT-side is preferred
(no server rebuild, instantly testable, one rendering path). Only do it server-side
if there's a reason the client can't (there isn't — the client owns display).

### 3.2 Autopilot differentiation — make the loop ping authoritative

The per-turn Cursor/Claude stop hook CANNOT reliably know it's an Autopilot loop
(it fires for normal chats too), so DO NOT try to flag autopilot there. Instead:

- **The loop already sends its own completion ping** (`_loop_inner.sh`
  `push_notify_local`: `--kind loop_completed --source ralph`). The server badges
  `loop_completed`/`loop_halted` as Autopilot via `LOOP_KIND_COPY` +
  `_decorated_title(... autopilot=...)`. VERIFY this end-to-end actually produces
  "✅ Ralph · Autopilot — Autopilot finished" on the phone today. If it does, the
  loop path is FINE and the only reason the user didn't see it is that their
  screenshot pings were per-turn Cursor-stop pings, not loop completions.
- **Add an explicit `--autopilot` flag** to the sender so the loop's ping is
  unambiguous even if the server's kind-based badging changes: the loop calls
  `gocode-notify send --kind loop_completed --source ralph --autopilot …`. The
  package's `send.ts` already serializes `autopilot:true` when set (`send.js:55`);
  ensure the CLI exposes a `--autopilot` flag that sets it (T-N3). The server's
  `NotifyBody.autopilot` already accepts it.
- **Suppress the redundant per-turn ping during a loop** (avoid the user getting
  BOTH "Cursor — Agent finished" AND "Ralph · Autopilot — finished" for the same
  loop iteration). The package's `on-stop` already has cross-source dedup; confirm
  a loop-driven turn doesn't double-fire. If the loop runs the agent in a way that
  also trips the Cursor stop hook, gate the stop-hook send when an Autopilot loop
  owns the turn (e.g. an env marker the loop exports, read by `on_stop.ts`).

### 3.3 The `--autopilot` flag (npm package)

In the package CLI (`cli.ts` → `send`): add a boolean `--autopilot` flag that sets
`payload.autopilot = true`. `send.ts:buildBody` already forwards it. Add a unit
test. Keep the flag OPTIONAL + default false so existing callers are unaffected.

### 3.4 Friendly project + chat/conversation name (no more `ralph-<timestamp>`)

Today the loop passes `--project "$PROJECT_NAME"` = the worktree DIR basename,
which for worktree runs is `ralph-20260607-211432` — meaningless. Fix the NAME the
user sees:

- **Loop scripts** (`_loop_inner.sh` / `_common.sh`): derive a friendly project
  name, in priority order:
  1. The `origin_repo` basename from `.ralph/config.json` (`loop.origin_repo`) —
     for a worktree run this is the REAL project (`OpenHandApp`), not the worktree
     dir. Use this.
  2. The git remote `repo_label` (owner/repo) if available.
  3. Fall back to the current basename only if nothing better exists.
- **Chat/conversation name:** for an OpenHands-bound loop, include the PRD title or
  conversation name if cheaply available (the loop knows its `running_prd_path` →
  derive a short title). Pass it as a NEW optional `--chat`/`--context` arg the
  client folds into the body (§3.1). Keep optional — Cursor-stop pings won't have a
  chat name, and that's fine (they show project only).
- **Cursor/Claude stop-hook pings:** `on_stop.ts` should keep deriving `project`
  from `repo_label`; when `repo_label` is empty, fall back to the cwd basename so
  the phone at least shows SOMETHING. (Better-than-nothing rule.)

### 3.5 What each notification should read AFTER this PRD

| Trigger | source | autopilot | Title (phone) | Body (phone) |
|---|---|---|---|---|
| Normal Cursor chat turn ends | cursor | false | `✅ Cursor · <project> — Agent finished` | `<project> · Your coding run finished — tap to review.` |
| Normal Claude chat turn ends | claude_code | false | `✅ Claude · <project> — Agent finished` | `<project> · …` |
| **Ralph loop COMPLETED** | ralph | **true** | `✅ Ralph · Autopilot — Autopilot finished` | `<project> › <prd-title> · Loop completed — tap to review.` |
| **Ralph loop HALTED/question** | ralph | **true** | `⚠️ Ralph · Autopilot — Autopilot paused — needs you` | `<project> › <prd-title> · …` |
| Homer loop completed | homer | true | `✅ Homer · Autopilot — Autopilot finished` | `<project> › … · …` |

The DIFFERENTIATION the user wants = (a) project name everywhere, (b) the word
"Autopilot" + a distinct kind/emoji for loop events vs the generic per-turn ping.

## 4. Tasks (tracker)

- [ ] **T-N0** — Locate `@trygocode/notify` source repo (§2); document path + the
  publish/local-link decision → `docs/test-reports/2026-06-07-notif-diff/package-source.md`.
- [ ] **T-N1** — CLIENT: render `project` (and optional `chat`) in the notification
  BODY (and optionally title) in `firebase_push_notification_service.dart`. Extend
  `decorateNotificationTitle` + the body builder behind one tested helper. Widget/
  unit tests: project present → shown; absent → graceful; long names truncate; all
  sources (cursor/claude/gocode/ralph). `flutter analyze` clean.
- [ ] **T-N2** — CLIENT: verify the Autopilot title path already works
  (`autopilot:true` + `loop_completed` kind → "✅ Ralph · Autopilot — …"). Add a
  test asserting the exact string for each loop kind. Fix the decorator if the
  string is wrong.
- [ ] **T-N3** — NPM PKG: add `--autopilot` flag to `send` (sets
  `payload.autopilot`). Unit test. (If routing around the package per T-N0, instead
  document that the loop sets autopilot via the existing wire and skip the flag —
  but the flag is the clean fix.)
- [ ] **T-N4** — NPM PKG / `on_stop.ts`: when `repo_label` is empty, fall back to
  cwd basename for `project` so per-turn pings always carry a name. Unit test.
- [ ] **T-N5** — LOOP SCRIPTS: in `_loop_inner.sh` / `_common.sh`, pass a FRIENDLY
  project name (prefer `loop.origin_repo` basename over the worktree dir) and an
  optional short chat/PRD-title context to `gocode-notify send`, plus `--autopilot`
  for loop_completed/loop_halted. Keep best-effort/fire-and-forget (never block the
  loop). NOTE: these scripts live OUTSIDE this git repo (`~/.cursor/skills/ralph/`)
  — edit in place; back up first; do NOT edit while a loop is running (a mid-run
  edit caused a syntax-error crash on 2026-06-07 — see journal). Snapshot the files
  into `docs/test-reports/2026-06-07-notif-diff/loop-script-edits/` for the record.
- [ ] **T-N6** — SERVER: verify `notify_routes.py` forwards `project`+`autopilot`
  into FCM data unchanged (it does today at ~line 988). Only change the server if
  §3.1 decides a server-side body fallback is needed; otherwise VERIFY + add a test
  asserting the forward. No gratuitous server rebuild.
- [ ] **T-N7** — Dedup: confirm a single loop turn does NOT produce BOTH a per-turn
  Cursor/Claude "finished" ping AND the loop's Autopilot ping. If it can, gate the
  stop-hook send when an Autopilot loop owns the turn (§3.2). Test the suppression.
- [ ] **T-N8** — FULL E2E + live verify: trigger each notification type against the
  LIVE server + a real phone (or the FCM data inspected): (a) a normal Cursor chat
  finish shows project; (b) a Ralph loop completion shows "Autopilot" + project +
  PRD title; (c) a halt shows the ⚠️ Autopilot needs-you copy. Capture screenshots
  → `docs/test-reports/2026-06-07-notif-diff/REPORT.md`. Honest report of what
  shipped vs what needs a publish/app-build to go fully live.

## 5. Rollout (each layer ships differently — call out blockers honestly)

1. **Client (T-N1/T-N2/T-N7-client):** lands in `pockethands/` → needs an **app
   build** to reach the phone. The loop should NOT build/deploy the APK
   unattended; commit the code + note in the report that a build is required (the
   user said "code only" for the earlier related change). If a live APK build IS
   wanted, do it as the LAST step explicitly.
2. **npm package (T-N3/T-N4):** if the source repo is found and the user wants it
   published, `npm version patch && npm publish` + reinstall globally. If not,
   document the local-patch/route-around decision (T-N0). A publish is a human
   decision — surface it, don't auto-publish without confirmation.
3. **Loop scripts (T-N5):** edit in place under `~/.cursor/skills/ralph/scripts/`.
   These take effect on the NEXT loop iteration immediately (no build). Back up
   first; never edit mid-run.
4. **Server (T-N6):** verify-only in the common case → no rebuild. If a server
   change is genuinely needed, overlay→image rebuild per runbook §2.5 + live-verify.

## 6. Acceptance criteria

1. Every notification shows the **project name** (in body, optionally title), for
   all sources — proven on-device or via inspected FCM data.
2. A **Ralph/Homer loop completion** is visually distinct from a normal chat ping:
   it reads **"Autopilot"** + a distinct kind/emoji, and carries the project + PRD/
   chat title.
3. The friendly project name is the REAL project (e.g. `OpenHandApp`), never a
   worktree dir like `ralph-20260607-211432`.
4. No double-notification for a single loop turn (per-turn ping suppressed when an
   Autopilot loop owns the turn).
5. All new logic has unit/widget tests; `flutter analyze` clean; npm package tests
   pass; loop-script edits backed up + snapshotted.
6. An honest REPORT.md states exactly what is live vs what awaits an app build /
   npm publish (no overclaiming — the past failures came from assuming "code
   committed" == "live on phone").

## 7. Guardrails for Ralph

- **Three layers must align** — a client-only change won't show project if the
  field isn't sent; a sender-only change won't show if the client doesn't render.
  Trace the WHOLE path for each field before claiming done (the §1 table is truth).
- **Don't auto-publish npm or auto-build the APK** without surfacing it — the user
  said "code only" for the prior related change. Make the live steps explicit + ask.
- **Loop scripts are OUTSIDE this repo** and **fragile**: back up before editing,
  NEVER edit while a loop runs (caused a crash 2026-06-07), keep all sends
  best-effort/fire-and-forget so a notifier change can never block or break a loop.
- **Per-user isolation:** notifications already route by the API-key-bound user;
  never leak another user's project/chat name. Verify the user-scoping on any new
  field.
- **No secrets in git** (AGENTS.md rule 2). The notify JWT / FCM creds stay in
  their existing secret locations.
- **Commit before any branch switch / Ralph op** (rules 1 & 5).
- **Prefer client-side display** for project-in-body (no server rebuild, one
  rendering path, instantly testable).

## 8. Out of scope (do NOT do here)

- Rewriting the notification settings/quiet-hours system.
- Changing the dedup window semantics beyond the loop-vs-turn suppression (T-N7).
- iOS-specific notification work beyond what the shared Flutter path gives.
- Adding new notification KINDS beyond the existing loop_completed/loop_halted set.
- **The npm source reconstruction (§9) — that is a SEPARATE Homer task** that must
  land FIRST if any `@trygocode/notify` `.ts` edit is required. This (notification)
  PRD's client-only fixes (T-N1/T-N2) do NOT depend on it and can ship alone.

## 9. PREREQUISITE — `@trygocode/notify` v0.2.0 source reconstruction (HOMER TASK)

> **This is its own task, to be run as a HOMER loop** (per the user). It is a hard
> prerequisite for any npm-package edit (T-N3/T-N4). The client-only notification
> fixes (T-N1/T-N2) can proceed in parallel without it.

**Problem:** v0.2.0 is published + installed but its TS source was never committed
(§1.0a). The repo `/Users/bigsms/src/gocode-notify-public` is at 0.1.2.

**Missing source files (reconstruct from the published `dist/src/*.js`):**
`dedup_lock.ts`, `launch.ts`, `on_stop.ts`, `opencode.ts` — plus reconcile any
DIFFS in the 20 files that DO have source (the published 0.2.0 `.js` may have
drifted from the 0.1.2 `.ts`; diff each and update the source to match what's
actually shipped, so a rebuild reproduces 0.2.0 byte-for-behavior).

**Acceptance:**
1. `gocode-notify-public` builds (`npm run build`) and `npm test` passes.
2. A fresh `npm pack` / build reproduces the v0.2.0 behavior (CLI surface:
   `on-stop`, `launch`, `send --autopilot`, `dedup_lock`, `opencode` adapter).
3. `package.json` version reconciled to ≥ 0.2.0 with a `repository` field set (it
   is currently MISSING — add it so this never happens again).
4. Source committed + pushed. A short `docs/SOURCE_RECONSTRUCTION.md` notes which
   files were decompiled vs. recovered and how fidelity was verified.
5. (Optional, ask the user) do the same audit for `@trygocode/sync` — it also lacks
   local source.

**Method:** the published `dist/src/*.js` is clean ESM (Node built-ins only, zero
runtime deps per the package rule) and reads almost like the original TS — this is
a transcribe-and-type task, not a hostile-minifier decompile. Preserve the existing
.ts style (JSDoc headers, injectable deps for testability) so the reconstructed
files match the repo's conventions. Do NOT change behavior during reconstruction —
fidelity first; the on-stop loop-detection ENHANCEMENT (§3.2a / T-N3/T-N4) is a
SEPARATE follow-up applied AFTER source parity is proven.

**Once §9 is done**, the notification PRD's npm tasks (T-N3 `--autopilot` flag —
note: `send --autopilot` ALREADY EXISTS per cli.ts:218; verify it; T-N4 empty-name
fallback) become trivial edits on a real source tree, rebuilt + reinstalled
globally on the Mac (`npm run build && npm i -g .` or `npm link`).

## 10. Revised priority (given §1.0 + §9)

1. **T-N1 (client: render project in body/title)** — highest value, no deps, ships
   with an app build. Do FIRST.
2. **T-N2 (client: verify Autopilot loop-kind renders distinctly)** — pairs with
   T-N1; together they deliver the user's entire visible ask for LOOP pings.
3. **§9 Homer task (source reconstruction)** — unblocks npm edits; run as Homer.
4. **T-N4/T-N5 (friendly project name in the loop ping + empty-name fallback)** —
   after §9. The loop-script edit (T-N5) is a 1-line env/arg change; do it ONLY
   when no loop is running (mid-run edits crashed the loop 2026-06-07) — or fold it
   into a loop the user starts deliberately.
5. **T-N3 (`--autopilot` flag)** — likely already present; verify + test.
6. **T-N7 (dedup)** — only relevant if a single turn double-fires; for Ralph/Homer
   it does NOT (loops don't trip the Cursor hook), so this is low priority.
