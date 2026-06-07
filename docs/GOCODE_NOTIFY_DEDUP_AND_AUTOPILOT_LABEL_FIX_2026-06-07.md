---
tags: [project-doc, pockethands, gocode, notifications, push, dedup, autopilot, fix]
date: 2026-06-07
status: complete
---
# GoCode Notify — Duplicate-Push Fix + Autopilot-vs-Chat Notification Distinction

## Summary

Two related GoCode Notify problems fixed in one batch:

1. **Duplicate phone notifications.** Because Claude Code runs *inside* Cursor,
   BOTH the Cursor `stop` hook and the Claude `Stop` hook fired `on-stop` for the
   same turn — two pushes, one wanted. Fixed by removing the Claude-side hooks
   entirely (Cursor is the single source) and making that stick across CLI
   re-setups.
2. **No Autopilot-vs-chat distinction.** All notifications (including
   Ralph/Autopilot loops) showed up as generic "Agent finished" pushes. Fixed by
   badging loop notifications with the word **"Autopilot"** — accurately (no false
   positives), dynamically (any loop runner), for BOTH local Mac loops and WSL
   server loops.

## Problem 1 — Duplicate notifications

### Root cause
- `~/.cursor/hooks.json` → `on-stop --source cursor --dedupe-key cursor-stop`
- `~/.claude/settings.json` → `on-stop --source claude_code --dedupe-key "$CLAUDE_SESSION_ID-stop"`

Two different processes, two different `--dedupe-key` values. The server's
route-level dedup keys on the raw `dedupe_key` (so the two never match), and the
deeper identity coalescer (`dispatcher._dedup_should_suppress`, keyed on
`(user_id, repo_key, kind)`) is per-process in-memory — fragile under multiple
ASGI workers or a `project`-label mismatch between the two independent git
derivations. Net: duplicates slipped through.

### Fix (the user runs Claude *through* Cursor, so Cursor's hooks are enough)
1. **Emptied the `hooks` block in `~/.claude/settings.json`** — removed the
   gocode-notify `Stop` (`on-stop`), the gocode-sync `Stop` (`on-sync`), and the
   `Notification` (`awaiting_input`) hooks. Left `mcpServers` (gocode-notify /
   gocode-sync) intact so the `gocode_launch_autopilot` + notify-settings MCP
   tools still work on demand (tools don't auto-fire, so no duplicates).
2. **Patched the CLI `setup` step to honor `GOCODE_NOTIFY_SKIP_RUNTIMES`** — a
   comma-separated, case-insensitive list of runtime names to skip even when
   detected. Applied to BOTH:
   - the live global install `/opt/homebrew/lib/node_modules/@trygocode/notify/dist/src/setup.js`
   - the repo source `tools/gocode-notify/src/setup.ts` (for upstreaming)
   Default behaviour (env unset) is unchanged for everyone else — no regression.
3. **Persisted `export GOCODE_NOTIFY_SKIP_RUNTIMES="Claude Code"` in `~/.zshrc`**
   so any future `gocode-notify setup` never re-adds Claude's hooks.

### Why local-only (not a global package patch)
The Claude-in-Cursor double-hook is a per-user setup choice, not a universal bug,
so the durable fix lives on this Mac (settings.json + setup.js + zshrc). The
`setup.ts` mirror is there if we later choose to publish it.

## Problem 2 — Autopilot vs chat distinction

### Ground truth before the fix
- Server-side Ralph loops (`ralph_*` kinds via `POST /api/v1/ralph/notify`)
  ALREADY rendered "✅ … · Autopilot — Autopilot finished" (the badge comes from
  `dispatcher._decorated_title` when `data_extra["autopilot"]=="true"`, set by
  `ralph_events`).
- **Gaps:** (a) the CLI funnel kinds `loop_completed`/`loop_halted` said "Loop
  completed", not "Autopilot"; (b) a purely-local Mac Ralph loop with no
  `runner.openhands.*` binding sent NO push at all (silent no-op) — so the user
  only ever saw the generic chat-stop "Agent finished".

### Fix — accurate by construction, dynamic for any runner
1. **Server auto-badges loop kinds.** `notify_routes.notify_send` now sets
   `data_extra["autopilot"]="true"` when `body.autopilot OR body.kind in
   LOOP_KINDS`. `loop_completed`/`loop_halted` are emitted EXCLUSIVELY by loop
   runners (a hand-driven chat sends `finished`/`error`/`awaiting_input`, never a
   loop kind), so this **cannot mislabel a normal chat** (no false positives) and
   **automatically covers any third-party loop runner** that funnels a loop kind
   through `/notify/send` (dynamic — no per-script opt-in needed).
2. **"Autopilot" wording** in `dispatcher.LOOP_KIND_COPY`
   ("Autopilot completed" / "Autopilot halted — needs you"), consistent with the
   app's Ralph→Autopilot rename.
3. **Optional `--autopilot` CLI flag** + `autopilot?: boolean` on `SendPayload`,
   threaded through `send.ts buildBody` as a JSON boolean — for an explicit
   Autopilot-labelled non-loop send.
4. **Local-loop fallback** in `_loop_inner.sh`: when `runner.openhands.*` is
   absent, `push_notify` now calls `push_notify_local`, which maps the ralph
   lifecycle event → a CLI loop kind (`ralph_completed→loop_completed`,
   `ralph_halted/ralph_question/ralph_waiting→loop_halted`, `ralph_advanced`
   skipped) and sends via `gocode-notify send`. The server then auto-badges it
   "Autopilot". Best-effort/fire-and-forget — never blocks the loop.

### Coverage matrix (after fix)

| Notification source | Path | Tray title |
|---|---|---|
| Normal chat finished | `on-stop` → `finished` | ✅ Cursor — Agent finished *(unchanged, correct)* |
| Server (WSL) Autopilot loop | `/api/v1/ralph/notify` (`ralph_*`) | ✅ GoCode · Autopilot — Autopilot finished *(already worked)* |
| Local Mac Autopilot loop (OH-bound) | `/api/v1/ralph/notify` (`ralph_*`) | ✅ GoCode · Autopilot — Autopilot finished |
| Local Mac Autopilot loop (no OH binding) | `_loop_inner.sh` → CLI `loop_*` | ✅ Ralph · Autopilot — Autopilot finished *(NEW — was silent)* |
| Any third-party loop runner | CLI/`/notify/send` `loop_*` | ✅ … · Autopilot — Autopilot completed *(NEW — dynamic)* |

## Key Files

- `~/.claude/settings.json` — emptied `hooks` (live, Mac-local)
- `~/.zshrc` — `GOCODE_NOTIFY_SKIP_RUNTIMES="Claude Code"`
- `/opt/homebrew/lib/node_modules/@trygocode/notify/dist/src/setup.js` — live patch
- `tools/gocode-notify/src/setup.ts` — repo mirror of the skip-runtimes patch
- `tools/gocode-notify/src/send.ts` — `autopilot` field + `buildBody` boolean
- `tools/gocode-notify/src/cli.ts` — `--autopilot` flag
- `.pockethands-patches/v0/openhands/server/push/notify_routes.py` — kind-based badge
- `.pockethands-patches/v0/openhands/server/push/dispatcher.py` — Autopilot copy
- `.cursor/skills/ralph/scripts/_loop_inner.sh` (+ repo copy) — local fallback

## Deploy / verification

- **Server overlay** (`dispatcher.py` + `notify_routes.py`): baked into the next
  `e3d9abf-patches-vNN` image. A live Ralph loop on this repo auto-swept these
  edits into commit `21ede52f`; they will deploy on the loop's next server-build
  iter. `py_compile` + import-line check passed (won't break the build smoke).
- **CLI**: `tsc --noEmit` clean; `node --check` clean on the patched global JS.
- **Loop script**: `bash -n` clean.
- **Manual checks to confirm on device:**
  1. Run one Cursor turn → exactly ONE push (source = Cursor), no Claude dup.
  2. Run a local Autopilot loop to completion → "Autopilot finished" push.
  3. A normal chat finish still says "Agent finished" (no false Autopilot badge).

## Dependencies / Side Effects

- Removing Claude's `on-sync` hook also stops Claude-side chat *sync* duplication
  (intended — Cursor's sync is the single source).
- The `setup.ts` change is backward-compatible (opt-in env); safe to publish.
- The server badge keys on `LOOP_KINDS` — if a new loop kind is added to
  `dispatcher.LOOP_KINDS`, it inherits the Autopilot badge automatically.

## Deploy status — UPDATE 2026-06-07 (what's actually LIVE)

- **npm:** `@trygocode/notify@0.2.0` **published** (dist-tag `latest`). The
  `GOCODE_NOTIFY_SKIP_RUNTIMES` skip-runtimes logic is now in the published
  package, so it survives package updates permanently. Mac global install
  upgraded to 0.2.0 (no more local hack).
- **Server image `e3d9abf-patches-v67` BUILT + DEPLOYED + LIVE** on WSL
  (systemd `openhands-app`, root 200). Built `FROM v66` via the standard
  `vNN-stage/` + `Dockerfile.vNN` pattern (Dockerfile.v67 committed to repo
  for git-record). In-image smoke test asserted the copy; live container
  verified:
  - `LOOP_KIND_COPY['loop_completed'][0]` == **"Autopilot completed"** ✅
  - `LOOP_KIND_COPY['loop_halted'][0]`    == **"Autopilot halted — needs you"** ✅
- **`notify_routes.py` `or body.kind in LOOP_KINDS` auto-badge — NOW LIVE in
  `e3d9abf-patches-v68`.** First attempt (syncing repo's full notify_routes.py)
  failed its build smoke with `ModuleNotFoundError: openhands.server.push.loop_oh_jwt`
  — the repo file had advanced to depend on the unshipped Remote-Autopilot-Launch
  + Inbound-Webhook features (`loop_oh_jwt.py`, `models.InboundWebhook`). Rather
  than drag two unrelated features onto production, v68 was built **surgically**:
  it takes the LIVE v67 `notify_routes.py` and applies ONLY the two needed edits
  (import `LOOP_KINDS`; `if body.autopilot or body.kind in LOOP_KINDS:`). Built
  `FROM v67`, single-file overlay, smoke-tested + live-verified:
  - `notify_routes` imports cleanly (no ModuleNotFound) ✅
  - `if body.autopilot or body.kind in LOOP_KINDS:` present ✅
  - dispatcher copy still "Autopilot completed" ✅, root 200 ✅
  Dockerfile.v68 committed for git-record. **Note:** the repo's
  `notify_routes.py` (full feature version) intentionally differs from the
  deployed surgical v68 file — the repo file will deploy in full when the
  Remote-Launch/Inbound-Webhook features ship together with their deps.
