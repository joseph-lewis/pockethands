---
tags: [project-doc, pockethands, gocode, notifications, npx, bugfix]
date: 2026-06-12
status: complete
---
# GoCode `.cursor` Bug Root Causes + Seamless `npx` Updates

## Summary
Fixed the recurring **".cursor" project-name** and **"Chat not found" deep-link**
bugs in GoCode notifications, and closed a **seamless-update gap** that would have
forced every future user to manually clear their `npx` cache to get our fixes.
Published `@trygocode/notify@0.3.3` and `@trygocode/sync@0.2.9`.

## The two problems (and why they were separate)

### Problem A — `npx` never auto-updates (seamless-update gap)
The IDE hooks invoked the CLIs as bare `npx -y @trygocode/notify` (no `@latest`).
Per **npm/cli#6664** (and verified empirically), bare `npx <pkg>` caches the
first-resolved version **forever** and never picks up a newer publish. So a user
who installed an old build would keep running it after we shipped a fix — with no
remedy short of `rm -rf ~/.npm/_npx` by hand. That is exactly the "had to send an
AI to fix my npx" failure mode we want to avoid.

**Note:** the `npm_config_userconfig=/dev/null` publish error seen in prior
sessions was the *Cursor agent sandbox env*, NOT a package bug. Users never hit it.

### Problem B — Cursor's real workspace field was being ignored
Cursor runs stop hooks with `process.cwd()` set to `~/.cursor` and delivers the
real project root **only** in the snake_case field **`workspace_roots`** (per
cursor.com/docs/hooks). It does NOT send `workspace_path`, camelCase
`workspaceRoots`, or `cwd`. Code that read only those fell through to the
`~/.cursor` cwd → label/workspace became `.cursor`.

## What Changed

### `@latest` pin (Problem A) — both packages
- `notify`: `cursor.ts` (CURSOR_STOP_COMMAND), `claude.ts` (Stop + Notification),
  `opencode.ts` (OPENCODE_STOP_COMMAND).
- `sync`: `setup.ts` (CURSOR/CLAUDE/OPENCODE_SYNC_COMMAND).
- All now `npx -y @trygocode/<pkg>@latest …`. Tests assert `@latest` is present so
  it can't silently regress.
- Idempotent-merge matchers key on the bare `@trygocode/<pkg>` substring, which
  `@latest` preserves — so re-running `setup` **replaces** old bare-npx hooks in
  place (no duplicates), proven by existing upgrade test `T-CUR2`.

### `workspace_roots` reads (Problem B) — three code paths
1. **`notify.projectLabel`** (via `workspaceRootFromHookStdin`): already read
   `workspace_roots` from a prior fix → label = `alerc8`. Now pinned by a new
   end-to-end regression test using Cursor's exact documented stdin.
2. **`notify.ideChatIdFromHookStdin`** (the deep-link id): did **NOT** read
   `workspace_roots`, so it hashed the `~/.cursor` cwd fallback while `sync`
   hashed the real root → **id mismatch → "Chat not found" on tap**. Now reuses
   `workspaceRootFromHookStdin`. Cross-package id parity pinned by a test.
3. **`sync.captureCursor`**: did **NOT** read `workspace_roots`, so the synced
   chat stored `.cursor` as `workspace_path`/`repo_label`. Now reads it.

## Architecture / Design Decisions
- **Server push dispatcher is a passthrough.** `dispatcher.py` decorates the OS
  tray title/body with whatever `project`/`chat` the client sends — it has no
  `.cursor` logic. So the fix belongs entirely in the npm packages; no server
  redeploy was needed for this.
- **Flutter client renders, doesn't derive.** `firebase_push_notification_service
  .dart` reads `data['project']` / `data['chat']` straight from the FCM payload.
  So the **phone APK needs NO rebuild** — once the packages send the right values,
  the phone shows them. The `.cursor` bug was 100% computer-side.
- **`@latest` latency tradeoff accepted.** Pinning `@latest` makes every stop hook
  do a registry version-check (~200–500ms). For a fire-and-forget notification
  that's acceptable, and it's the only version-independent way to guarantee
  updates (bare npx caching is npm-version-dependent and unreliable).
- **One-time migration required for existing installs.** Publishing `@latest` only
  affects *newly written* hook strings. Existing users must re-run
  `npx @trygocode/<pkg>@latest setup` **once** to migrate their installed hooks to
  the `@latest` form (the idempotent merge replaces the old string in place).
  After that one rerun, they self-update forever.

## Key Files
- `tools/gocode-notify/src/{cursor,claude,opencode}.ts` — `@latest` pins.
- `tools/gocode-notify/src/on_stop.ts` — `ideChatIdFromHookStdin` now reads
  `workspace_roots` (deep-link parity).
- `tools/gocode-sync/src/setup.ts` — `@latest` pins.
- `tools/gocode-sync/src/capture/cursor.ts` — `captureCursor` reads
  `workspace_roots`.
- Tests: `deeplink.test.ts` (+ id-parity + e2e label), `capture.test.ts`
  (workspace_roots), `on_stop.test.ts` / `opencode.test.ts` / `setup.test.ts`
  (`@latest` assertions).

## Testing / Verification
- **Replicated the bug** with Cursor's exact documented stdin: with
  `workspace_roots: ["…/alerc8"]`, `projectLabel` → `alerc8` (never `.cursor`).
- **Deep-link parity proven empirically:** notify deep-link id == sync chat id ==
  `cb598bd6…` for the same `workspace_roots` stdin (before the fix they differed,
  causing "Chat not found").
- **Migration proven on real disk:** after re-running setup, this Mac's
  `~/.cursor/hooks.json` shows `npx -y @trygocode/notify@latest on-stop` /
  `@trygocode/sync@latest on-sync` — old strings replaced in place, no duplicates.
- All tests green per-file (notify deeplink 13, on_stop 54, opencode pass; sync
  107). Aggregate notify run shows a node test-runner parallel-IPC flake
  ("Unable to deserialize cloned data") unrelated to these changes — every file
  passes individually.
- Sentinel: `pass_with_warnings`. The one medium finding (existing installs keep
  bare-npx) is real but mitigated by the one-time setup rerun (recorded as
  `confirmed_bug` with the mitigation note). `|| true` observability findings
  recorded `wont_fix` (deliberate fire-and-forget; failures still hit the logs).

## Dependencies / Side Effects
- If you add a NEW hook command anywhere, it MUST use `npx -y @trygocode/<pkg>@latest`
  or users will get stuck on a stale cached version again. Tests enforce this.
- The deep-link id is `sha256(source\0 lower(workspace) \0 session)[:32]` and MUST
  stay byte-identical between `notify` and `sync`. Both now resolve the workspace
  from `workspace_roots` first — keep them in lockstep.
- Published: `@trygocode/notify@0.3.3`, `@trygocode/sync@0.2.9`. Commit `9dfff33f`.

