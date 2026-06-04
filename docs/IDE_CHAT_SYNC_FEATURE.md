---
tags: [project-doc, openhandapp, pockethands, ide-chat-sync, security, mcp, api]
date: 2026-06-04
status: complete
---
# IDE Chat Sync — @trygocode/sync companion + server + app + MCP

## Summary
Shipped the `FUTURE_PRD_IDE_CHAT_LINK` feature: a way to sync **only the
current IDE chat** (Cursor / Claude Code) from a user's computer up to their
self-hosted GoCode server so they can read it on their phone, picking up exactly
where they left off. It is **off by default**, double-gated, current-session-only,
and deliberately built as a **separate optional npm package** rather than baked
into the always-installed notifier.

## Why a separate package (the key decision)
Chat-reading + remote-upload code inside an always-installed open-source `npx`
package is structurally identical to a real supply-chain exfiltration attack —
security researchers grep npm for exactly that shape (`fs.read` of `~/.cursor` /
`~/.claude` → `fetch(remoteUrl)`). The *presence of the code* is the reputational
risk, regardless of any opt-in flag. So:

- The base `@trygocode/notify` package stays auditably "notifications only — it
  never reads your conversation content."
- The sync capability lives in a small, single-purpose companion
  (`@trygocode/sync`) whose entire reason for existing is the one scary
  capability — a skeptic can read just that one tiny repo in minutes.
- Installing it is a **deliberate, separate opt-in** — that second install IS
  the trust signal that defuses the "trojan" accusation.

Rejected alternatives: (A) putting it in the base package (the trojan-shaped
risk), and (B) forking the whole repo (perpetual 2× maintenance, and "a fork
that also reads your chats" reads *worse* to a skeptic).

## What shipped
- **npm:** `@trygocode/sync@0.1.1` (public).
- **repo:** `github.com/joseph-lewis/gocode-sync` (public, standalone mirror of
  `tools/gocode-sync/`).
- **server overlays:** new `/api/v1/ide-chats` router + 2 SQLAlchemy models.
- **Flutter app:** read-only viewer + list + opt-in toggle + push deep-link.
- **MCP:** `gocode_sync_current_chat` + `gocode_sync_status` tools.

## Security model (how it stays safe)
- **Current session only.** The hook captures ONLY the conversation that fired
  it (Claude: the one session JSONL keyed by `$CLAUDE_SESSION_ID`; Cursor: the
  hook stdin payload — never the undocumented SQLite store). It never enumerates
  other chats.
- **Double-gated, off by default.** Nothing uploads unless BOTH (1) the
  `@trygocode/sync` package is installed AND (2) the user flips on
  `ideChatSync.enabled` in the app (a universal, server-synced, cross-device
  setting that defaults OFF).
- **Fail-closed.** The client fetches the gate before every upload; any error,
  timeout, non-2xx, or missing field resolves to `{enabled:false}` → uploads
  nothing. The server independently re-checks the gate and returns 403 if off
  (defence in depth) so a stale CLI can't store anything.
- **Per-user isolation.** Upload is api-key-authed → the transcript is stored
  under the key's bound `user_id`; bodies are `extra="forbid"` so a smuggled
  `user_id` is a 422. List/detail/delete are JWT-authed and every query filters
  by the auth-resolved `user_id`, so a cross-user read is an invisible 404.
- **Best-effort redaction + size cap.** Common secret shapes (sk-/ghp_/gho_/
  AKIA/Bearer/key=value/our own gck_) are masked and the payload is capped
  (512 KiB client, 1.5 MB / 2000 msgs server) BEFORE upload. Explicitly NOT a
  guarantee — which is part of why it's opt-in.
- **Never blocks the agent.** Every hook path is fire-and-forget: never throws,
  always exits 0.
- **Configurable server.** The package's `DEFAULT_SERVER` is overridable at
  every layer (`--server` > `GOCODE_SERVER` > `creds.server` > built-in). A
  one-time stderr warning fires if an unconfigured self-hoster would fall
  through to the built-in default.

## No-duplicates design
Each synced chat is keyed on a deterministic
`external_chat_id = sha256(source\0workspace_path\0ide_session_id)[:32]`. The
same IDE session always maps to the same server record, so re-syncing UPDATES in
place (server-side upsert on the composite PK `(user_id, external_chat_id)`)
instead of creating a new chat every turn. New IDE session → new id → new chat.

## Key Files
- `tools/gocode-sync/` — the companion package (cli, setup, sync, upload,
  redact, creds, transcript, mcp, capture/{claude,cursor,opencode}).
- `.pockethands-patches/v0/openhands/server/push/ide_chats_routes.py` — the
  `/api/v1/ide-chats` FastAPI router (upload/settings/list/detail/delete).
- `.pockethands-patches/v0/openhands/server/push/models.py` — `IdeChatSyncSettings`
  + `ExternalTranscript` models (+ `init_db` table creation).
- `.pockethands-patches/v0/openhands/app_server/app.py` — router registration.
- `pockethands/lib/features/ide_chats/` — `ide_chats_service.dart` (API client),
  `external_ide_chat_screen.dart` (viewer), `ide_chats_list_screen.dart` (list).
- `pockethands/lib/features/settings/notify/notify_settings_screen.dart` — the
  `_IdeChatSyncGroup` opt-in toggle (confirm-on-enable) + "View synced chats".
- `pockethands/lib/services/{push,firebase_push}_notification_service.dart` —
  new `ide_chat_id` push field + deep-link routing to the viewer.

## Testing / Verification
- TS companion: 39 `node --test` tests pass (capture/redact/setup/sync/upload/
  transcript/mcp/creds).
- Server: 6 python isolation/happy-path tests pass — gate-defaults-off,
  happy-path, upsert-no-dup, cross-user-invisible, smuggled-user-id-422, delete.
- Flutter: deep-link routing + JSON-parse tests pass; `kIdeChatRouteName` guard
  test pins the route-name mirror to `ExternalIdeChatScreen.routeName`.
- Sentinel: `pass_with_warnings`. Two material findings FIXED here:
  (1) concurrent first-upload PK race → `IntegrityError`-retry idempotent upsert;
  (2) built-in-default-server config-safety → `resolveServerWithSource` + warning.
  Deferred (v1): structured audit logs on the ide-chat routes; upload
  retry/backoff; denormalized `message_count` to avoid reparsing JSON on list.

## Dependencies / Side Effects
- The companion depends on `@trygocode/notify` (shared `~/.gocode/credentials`
  pairing — no second login) and `@modelcontextprotocol/sdk` (MCP mode).
- The server overlays must be rebuilt into the Docker image to deploy (runbook
  §2.5) — they are not live until the image is rebuilt + redeployed.
- Access gating is beta = everyone via `_ide_chat_link_entitled()` (a single
  `# TODO(paywall)` site); no billing layer exists yet.
- Do NOT widen `OPENHANDS_ALLOWED_GITHUB_LOGINS` for this until the multi-user
  isolation gate (T-D2) is empirically green — this is a data-export surface.
