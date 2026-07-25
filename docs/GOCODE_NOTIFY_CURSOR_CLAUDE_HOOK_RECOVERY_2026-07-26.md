---
tags: [project-doc, pockethands, gocode-notify, cursor, claude-code, ide-hooks, notifications]
date: 2026-07-26
status: complete
---
# GoCode Notify 0.6.5–0.6.6 — Cursor and Claude Hook Recovery

## Summary

GoCode Notify's server, pairing, FCM, and Autopilot lifecycle paths were healthy,
but local Cursor and Claude notifications had regressed. Version 0.6.5 repairs
Cursor's invalid hook schema, restores standalone Claude completion/question
hooks without duplicate Cursor pushes, tightens `doctor`, and guarantees a
completion fallback when auto-push is enabled but performs no notifying action.
Version 0.6.6 follows with a narrow Claude notification-classification fix:
only notification types that require human input produce “Agent needs you.”

## Root Causes

1. `@trygocode/notify@0.5.0` introduced Cursor question detection using Claude
   Code's nested hook-group schema. Current Cursor requires every
   `postToolUse` entry to carry `command` directly. Cursor therefore rejected
   all of `~/.cursor/hooks.json`, including the otherwise-correct Stop hook.
2. This Mac had `GOCODE_NOTIFY_SKIP_RUNTIMES="Claude Code"` in `~/.zshrc`, a
   historical workaround for Cursor importing Claude hooks and double-firing.
   That policy also removed legitimate standalone Claude `Stop` and
   `Notification` hooks.
3. `doctor` identified Claude hooks only by `--source claude_code`; GoCode Sync
   uses the same source marker, so Sync could be misreported as Notify.
4. `on-stop` delegated all enabled auto-push turns to `pushOnStop`. A clean tree
   returned without a push-owned notification, and the normal completion path
   remained suppressed.
5. Cursor treats hook stdout as a JSON protocol response. The notifier's normal
   human-readable success line was harmless to delivery but appeared as
   `Failed to parse JSON response from hook` in Cursor's hook log.
6. Claude's `Notification` event now includes both input-requiring classes and
   informational/completion classes. The 0.6.5 dispatcher forwarded all of them
   as `awaiting_input`, so `agent_completed` or `auth_success` could produce a
   misleading “Agent needs you” push.

## What Changed

- Cursor `postToolUse` now uses direct `{command, matcher}` entries.
- Setup and uninstall recognize both the valid direct entry and the malformed
  pre-0.6.5 nested entry, enabling a surgical in-place migration.
- Claude `Stop` remains on `on-stop`; `Notification` now uses
  `on-notification`, which forwards standalone Claude questions.
- Both dispatchers suppress a `claude_code` hook only when stdin contains
  Cursor's documented `cursor_version` marker. This preserves standalone
  Claude while making native Cursor hooks the single source inside Cursor.
- Auto-push outcomes with `notified !== true` fall back to the regular
  completion notification. Commit failures use an error fallback.
- `doctor` requires both a Notify package marker and the source marker.
- Lifecycle hook commands pass `--quiet`, keeping stdout empty while preserving
  phone and desktop notification side effects.
- Package/version/lock metadata and the README changelog were bumped to 0.6.5.
- The 0.6.6 hotfix adds a Claude matcher for `permission_prompt`,
  `idle_prompt`, `elicitation_dialog`, and `agent_needs_input`; the dispatcher
  also validates `notification_type` so existing 0.6.5 installs are protected
  immediately when their `@latest` command resolves 0.6.6.

## Architecture / Design Decisions

The deduplication decision is payload-based, not machine-wide. `cursor_version`
is documented as present on every Cursor hook payload and absent from standalone
Claude Code's schema. That makes it a narrow positive discriminator and avoids
guessing from paths, environment variables, terminal hosts, or model names.

Cursor's native `stop` and `postToolUse` entries remain authoritative inside
Cursor. Standalone Claude continues to own its `Stop` and `Notification`
events. Autopilot/Homer/Ralph notifications remain on their existing independent
loop lifecycle path.

## Key Files

- `tools/gocode-notify/src/cursor.ts`
- `tools/gocode-notify/src/claude.ts`
- `tools/gocode-notify/src/on_stop.ts`
- `tools/gocode-notify/src/cli.ts`
- `tools/gocode-notify/src/doctor.ts`
- `tools/gocode-notify/test/cursor.test.ts`
- `tools/gocode-notify/test/claude.test.ts`
- `tools/gocode-notify/test/on_stop.test.ts`
- `tools/gocode-notify/test/doctor.test.ts`

## Testing / Verification

- TypeScript typecheck passed.
- Full package suite passed: 540/540 tests after the 0.6.6 hotfix.
- Regression coverage includes:
  - valid direct Cursor question-hook schema;
  - migration of malformed nested Cursor entries;
  - Cursor-imported Claude Stop/Notification suppression;
  - standalone Claude completion/question forwarding;
  - input-only Claude Notification matching and defensive payload filtering;
  - suppression of Claude informational/completion notification classes;
  - clean-tree completion fallback and commit-failure error fallback;
  - GoCode Sync not satisfying Notify's doctor checks;
  - quiet lifecycle hooks producing no stdout for Cursor to misparse.

## Install / Release

After publishing 0.6.6:

```sh
npx -y @trygocode/notify@latest setup
```

Remove any stale `GOCODE_NOTIFY_SKIP_RUNTIMES="Claude Code"` policy first, then
restart Cursor and standalone Claude Code processes so they reload configuration.
