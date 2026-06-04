---
tags: [project-doc, pockethands, ide-chat-sync, opencode, integration]
date: 2026-06-04
status: complete
---
# OpenCode Chat Sync (@trygocode/sync)

## Summary
Added full OpenCode support to the optional `@trygocode/sync` companion package,
bringing OpenCode to parity with Cursor and Claude Code for IDE chat sync. When
an OpenCode session goes idle, a small generated plugin fetches **only that one
session's** messages via OpenCode's own SDK and pipes them to the audited
`gocode-sync` CLI, which gates, redacts, size-caps, and uploads them to the
user's self-hosted GoCode server. Shipped as `@trygocode/sync@0.2.1` on npm and
in the standalone `github.com/joseph-lewis/gocode-sync` repo.

## What Changed
- **`src/capture/opencode.ts`** — replaced the always-null stub with a real
  capture adapter. Parses the plugin payload (the result of
  `client.session.messages()`, shape `{ info, parts }[]`) into transcript
  messages. Current-session-only, fail-safe (returns `null` on no session id or
  no usable messages), with lenient fallbacks (a bare `messages` array, a
  `{ data: [...] }` wrapper, or a string `content`). Epoch-ms `time.created` is
  normalised to ISO. **`reasoning` parts are deliberately NOT synced** (hidden
  thinking is never uploaded); only visible `text` + tool-name summaries are.
- **`src/setup.ts`** — installs an OpenCode `session.idle` plugin at
  `~/.config/opencode/plugin/gocode-sync.js` (OpenCode has no hooks-file command
  array). Installed **only when an OpenCode config dir already exists**, so we
  never create `~/.config/opencode` for a non-OpenCode user. Also merges an MCP
  entry into `opencode.json` using OpenCode's distinct shape
  (`{ type: "local", command: [...], enabled: true }`). Uninstall is surgical:
  the plugin file is removed only if it carries both markers
  (`gocode-sync` + `--source opencode`), and the MCP entry is stripped by key.
- **`src/sync.ts` / `src/cli.ts`** — wired the `opencode` source through the
  gated `onSync` dispatcher and the `on-sync --source opencode --stdin` CLI path.
- **`src/mcp.ts`** — `gocode_sync_current_chat` now recognises `source:
  "opencode"` (added to the input-schema enum) and returns the same
  "syncs automatically via the installed plugin" guidance as Cursor.
- **Docs/metadata** — README marks OpenCode supported; `opencode` keyword +
  description updated; version `0.1.1 → 0.2.0 → 0.2.1`.

## Architecture / Design Decisions
- **Plugin fetches, CLI does everything sensitive.** The generated plugin's only
  job is to fetch the idle session's messages and pipe them to the audited CLI.
  All gating / redaction / size-cap / upload stays in `@trygocode/sync` source,
  so the security-sensitive logic remains auditable in one place. The plugin
  itself is tiny and inert.
- **Use OpenCode's SDK, not the on-disk store.** OpenCode persists sessions as
  JSON under `~/.local/share/opencode/storage/{message,part}/…`, but that layout
  is internal and changes between releases. Reading it would be brittle and
  would risk reading the wrong session. Instead the plugin calls
  `client.session.messages({ path: { id: event.properties.sessionID } })`, which
  is OpenCode's stable public SDK and guarantees **current-session-only** by
  construction — it never lists or reads other sessions.
- **`session.idle` is the end-of-turn hook.** OpenCode has no
  `session.turn.completed` event yet (tracked upstream in anomalyco/opencode
  #23503); `session.idle` is the equivalent everyone uses and matches what the
  production `@trygocode/notify` OpenCode plugin already subscribes to.
- **Never block the session.** The plugin spawns the CLI detached + unref'd with
  stdio `["pipe","ignore","ignore"]` and swallows every error (plus the
  command's own `|| true`). This is intentional parity with the notify plugin
  and the Cursor/Claude hooks — diagnostics live CLI-side (`~/.gocode/sync.log`,
  `--verbose`, `--dry-run`), never in the IDE session.
- **Discovery:** the PRD claimed OpenCode was blocked on its notify writer being
  a stub, but that was stale — `@trygocode/notify` already fully supports
  OpenCode via a `session.idle` plugin. The sync feature mirrors that pattern.

## Key Files
- `tools/gocode-sync/src/capture/opencode.ts` — capture adapter
- `tools/gocode-sync/src/setup.ts` — `session.idle` plugin install/uninstall + MCP merge
- `tools/gocode-sync/src/sync.ts`, `src/cli.ts`, `src/mcp.ts` — dispatch + MCP wiring
- `tools/gocode-sync/test/capture.test.ts`, `test/setup.test.ts` — coverage
- Server already whitelists `opencode` in `SyncSourceLit`
  (`.pockethands-patches/v0/openhands/server/push/ide_chats_routes.py`)

## Testing / Verification
- 46 unit tests pass (`node --test`), `tsc` clean, in both the monorepo copy and
  the standalone repo.
- Capture tests cover the SDK `{info,parts}` shape (incl. epoch-ms → ISO
  timestamp), `sessionID` alias + `{data:[...]}` wrapper, string-content
  fallback, reasoning-parts-excluded, and fail-safe nulls.
- Setup tests cover: skip (and do not create a dir) when no OpenCode config dir;
  write plugin + MCP entry when a dir exists; idempotent re-run; surgical
  uninstall preserving the user's own `mcp` servers and plugin files; and never
  deleting a same-named plugin that lacks our markers.

## Dependencies / Side Effects
- Privacy: OpenCode `reasoning` parts are intentionally dropped — if you change
  `textFromParts`, do not re-add reasoning without a product decision.
- Sentinel reviewed (run `jdlr5fkfdmeekoiqacfnn2hy`): two findings fixed (MCP
  schema enum, reasoning privacy); the swallow-all/no-plugin-logging and
  bare-`gocode-sync`-on-PATH findings were recorded `wont_fix` as intentional
  parity with the notify plugin.
- Published to npm (`@trygocode/sync@0.2.1`) and pushed to
  `github.com/joseph-lewis/gocode-sync` (tag `v0.2.1`).

