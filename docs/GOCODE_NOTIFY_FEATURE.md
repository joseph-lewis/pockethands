# GoCode Notify — Feature Summary (free phone push for any coding agent)

**Status:** Built (Ralph loop, branch `ralph/20260601-164712`) — pending the
user-only release gates in §6.
**PRD:** [`docs/GOCODE_NOTIFY_MCP_PRD_2026-05-31.md`](./GOCODE_NOTIFY_MCP_PRD_2026-05-31.md)
(mirrored at `.ralph/prd.md`)
**Manual / human-only steps:** [`docs/GOCODE_NOTIFY_MANUAL_STEPS.md`](./GOCODE_NOTIFY_MANUAL_STEPS.md)
**Scope:** `tools/gocode-notify/` (CLI/MCP/installer), `.pockethands-patches/v0/openhands/server/push/` (server overlay), `pockethands/lib/features/settings/connect_agent/` (Flutter UI)
**Date summarized:** 2026-06-01

---

## 0. TL;DR

**GoCode Notify** is a free, install-in-one-line gateway that sends a push to the
user's phone (via the existing GoCode app + FCM stack) when their coding agent —
**Cursor, Claude Code, OpenCode, or any Ralph/Homer-style loop** — finishes a
turn, goes idle waiting for input, errors, or a loop completes/halts.

It is a bundle of **three independent triggers** that all funnel into the **same**
push-send backend:

| Trigger | Mechanism | Fires when | Role |
|---|---|---|---|
| **(A) Runtime hook** | Cursor `stop`/`subagentStop`; Claude `Stop`+`Notification`+`SubagentStop` | Agent finishes a turn / goes idle / errors | The automatic "done / needs-you / errored" pings — the killer feature |
| **(B) MCP tool** | `gocode_notify` tool the agent calls | The user *explicitly* asks "ping me when X is done" | On-demand, agent-driven pings only |
| **(C) Loop shell hook** | one snippet in a Ralph/Homer loop's completion/halt path | A loop reaches `completed` / `halted` / `awaiting_human` | Overnight-loop lifecycle pings |

**Anti-double-ping rule:** the rule/skill we ship tells the agent the automatic
done/idle pings are owned by hooks (A) — do **not** also call `gocode_notify` for
those. (B) is for explicit user requests only.

Strategic purpose: a genuinely-useful free utility that markets the paid GoCode
app — *"Get notified on your phone when your AI coding agent finishes — free."*

---

## 1. What was built

### 1.1 The `@gocode/notify` CLI + MCP (`tools/gocode-notify/`)

A zero-heavy-deps TypeScript/Node package (bin `gocode-notify`, `node:test`
runner, strict `tsc`). Modules under `src/`:

- **`creds.ts`** — read/write `~/.gocode/credentials` (chmod 600) + `config.json`;
  server-URL precedence `--server` > `GOCODE_SERVER` > creds > default.
- **`send.ts`** — internal `send()`: builds `/notify/send`, 5s timeout, **exits 0
  on any failure** (never blocks the agent), logs to `~/.gocode/notify.log`.
- **`outbox.ts`** — offline outbox enqueue/flush (capped, drop-oldest).
- **`login.ts`** — `login [--code] [--label] [--server]` → `/pair/claim`, writes
  creds; prompts only when `--code` is truly absent.
- **commands** — `send` (validates `kind` enum), `test` (canned `finished` push),
  `status` (creds/server/runtimes/configs), plus `--agent-driven` structured
  one-line-per-step JSON output across commands.
- **`mcp.ts`** — `gocode-notify mcp` stdio MCP server (`@modelcontextprotocol/sdk`)
  exposing **exactly two** tools: `gocode_notify` + `gocode_notify_status`.
- **`setup.ts`** — `setup` orchestration: pair → detect runtimes → write configs →
  summary; idempotent, `--force` re-pairs.
- **`detect.ts`** — best-effort runtime detection (Claude Code / Cursor / OpenCode).
- **`claude.ts` / `cursor.ts`** — config writers that **MERGE** (never clobber)
  hooks + rule/skill + MCP entries into the client config files.
- **`rule-content.ts`** — the §5.5 anti-double-ping rule/skill content for both
  clients.
- **`uninstall.ts`** — removes exactly our entries, no collateral.
- **`snippets/ralph-homer.sh`** — the opt-in loop shell-hook snippet (trigger C).

Every module has a co-located `*.test.ts` (merge/idempotent/uninstall, MCP
handshake, structured-output shape, mock-server send, etc.).

### 1.2 Server overlay (`.pockethands-patches/v0/openhands/server/push/`)

- **`models.py`** — added `pairing_codes` + `agent_api_keys` tables (hash-only key
  storage).
- **`notify_routes.py`** — `/pair/start` (JWT), `/pair/claim` (no-JWT,
  rate-limited), `/notify/send` (API-key auth, dedupe), `/notify/keys` GET+DELETE
  (JWT). `extra="forbid"` on every schema.
- **dispatcher** — `loop_completed` + `loop_halted` added to `CANONICAL_KINDS` with
  notification copy.
- **gap #1 closed** — the notify router is mounted on the **real**
  `openhands/app_server/app.py` (not just the deprecated shim), with a patch-footer
  note.
- **tests** — server isolation + happy-path (PRD §3.3) with a mocked FCM client.

### 1.3 Flutter app (`pockethands/lib/features/settings/connect_agent/`)

- **`connect_agent_screen.dart`** — "Connect a coding agent": `pair/start`, shows
  the 6-digit code + copyable install one-liner + countdown + claimed-success
  state.
- **`connected_agents_screen.dart`** — list + revoke via `/notify/keys`.
- **gap #2 closed** — `registerDeviceTokenWithServer()` + `wireTokenRefresh()` +
  `requestPermission()` are now invoked post-sign-in.
- **push decode** — `loop_completed` + `loop_halted` kinds decoded/displayed with
  GoCode branding + funnel copy.
- `flutter analyze` clean on all touched files.

### 1.4 Docs

- **`docs/GOCODE_NOTIFY_MANUAL_STEPS.md`** — the user's human-only checklist (PRD
  §7 + §9 verbatim).
- **`tools/gocode-notify/README.md`** — both install paths (terminal one-liner +
  agent-driven prompt), pairing walkthrough, troubleshooting, ralph/homer snippet.
- **This file** — the `/docs` feature summary.

---

## 2. End-to-end flow

```
USER'S DEV MACHINE                                  GoCode server (oh.jeltechsolutions.com)
  Cursor / Claude Code / OpenCode / Ralph-Homer       POST /api/v1/notify/pair/start   (app → 6-digit code)
   (A) hook ─┐                                         POST /api/v1/notify/pair/claim   (CLI → API key)
   (B) MCP  ─┼─► gocode-notify CLI ──── HTTPS ───►      POST /api/v1/notify/send         (CLI → push; API-key auth)
   (C) loop ─┘   (~/.gocode/credentials)                  └─► PushDispatcher.send_for_event(user_id, …)  [EXISTING]
                                                              └─► FCM HTTP v1 ──► 📱 GoCode app push
```

1. In the app, **Connect a coding agent** → shows a 6-digit pairing code + the
   `npx @gocode/notify login --code N` one-liner.
2. On the dev machine, `npx @gocode/notify setup` (or `login`) claims the code →
   server mints a **per-user, push-only API key** stored hash-only, returned once
   and written to `~/.gocode/credentials` (chmod 600).
3. `setup` merges the runtime hooks + rule/skill + MCP entry into the detected
   clients.
4. From then on, hooks/MCP/loop snippets call `/notify/send` with the API key; the
   server resolves key→user and dispatches the push through the existing FCM stack.

---

## 3. Key design decisions

- **Hooks, not MCP, are the primary mechanism.** An MCP tool relies on the agent
  *remembering* to call it as its final act; runtime hooks fire deterministically.
  MCP (B) is reserved for explicit "ping me when X" requests only.
- **Per-user isolation is enforced server-side** from the key→user binding; the
  client-supplied user id is never trusted. A user's key may only push to that
  user's own devices.
- **Send never blocks the agent:** `send()` has a 5s timeout and exits 0 on any
  failure, with an offline outbox (capped, drop-oldest) so transient outages don't
  lose pings or wedge a turn.
- **Configs are merged, never clobbered**, and `uninstall` removes exactly our
  entries — safe to run against a user's existing Cursor/Claude config.
- **Exactly two MCP tools** are exposed; the shipped rule forbids double-notifying.
- **Server changes are overlay patches only** (`.pockethands-patches/v0/…`), per
  AGENTS.md — no backend Python edited on the Mac, no secrets committed.

---

## 4. Acceptance criteria (PRD §11) — status

- ✅ §8 smoke tests pass; lint/type-check clean on touched files.
- ✅ Server changes exist only as overlay patches; no Mac backend Python edited; no
  secrets committed.
- ✅ `setup` idempotent and merges (never clobbers); `uninstall` clean.
- ✅ MCP exposes exactly two tools; rule/skill forbids double-notifying.
- ✅ Both install paths documented; agent-driven path emits verifiable structured
  output.
- ✅ `docs/GOCODE_NOTIFY_MANUAL_STEPS.md` lists every user-only step.
- ✅ The loop attempted no device/secret/publish/deploy step.

---

## 5. Out of scope (v1)

Static-binary CLI builds (npm/npx only); OpenCode hook integration beyond
best-effort MCP registration; web-push / desktop notifications; billing / paid
tiers; and the actual npm publish, WSL deploy, and on-device verification (all
user-owned — see §6).

---

## 6. Remaining user-only release gates

These cannot be done inside the loop (credentials / devices / publish). Full
detail in [`docs/GOCODE_NOTIFY_MANUAL_STEPS.md`](./GOCODE_NOTIFY_MANUAL_STEPS.md):

1. Android FCM `google-services.json` (Firebase console → gitignored path).
2. iOS APNs Auth Key (.p8) uploaded to Firebase for the iOS app.
3. FCM service-account JSON on the server (`FIREBASE_SERVICE_ACCOUNT_JSON_PATH`).
4. Deploy the overlay patches WSL-side + rebuild (runbook §2.5).
5. Publish `@gocode/notify` to npm (until then, use a tarball/local path).
6. Full real-device E2E matrix (PRD §9).

---

## 7. Pointers

- **Spec:** [`docs/GOCODE_NOTIFY_MCP_PRD_2026-05-31.md`](./GOCODE_NOTIFY_MCP_PRD_2026-05-31.md)
- **CLI/MCP/installer:** `tools/gocode-notify/` (README + `src/` + co-located tests)
- **Server overlay:** `.pockethands-patches/v0/openhands/server/push/notify_routes.py`, `models.py`, `dispatcher.py`
- **Flutter UI:** `pockethands/lib/features/settings/connect_agent/`
- **Human-only steps:** [`docs/GOCODE_NOTIFY_MANUAL_STEPS.md`](./GOCODE_NOTIFY_MANUAL_STEPS.md)
- **Per-task build history:** `.ralph/tracker.md`, `.ralph/journal.md`
