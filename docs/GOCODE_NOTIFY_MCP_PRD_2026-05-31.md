# GOCODE_NOTIFY — Free Phone Notifications for Any Coding Agent (MCP + Hooks + CLI)

> Build a **free, viral, install-in-one-line** notification gateway that pings a
> user's phone (via the existing GoCode app + FCM infrastructure) when their
> coding agent — **Cursor, Claude Code, OpenCode, or any Ralph/Homer-style
> loop** — finishes a session, goes idle waiting for input, errors out, or hits
> a loop completion/halt. The product is a **bundle of three independent
> triggers** (a client-runtime *hook*, an on-demand *MCP tool*, and an optional
> *Ralph/Homer shell hook*) that all funnel into the **same** push-send backend.
>
> Strategic purpose: a genuinely-useful free utility that markets the paid
> GoCode app. Nothing else on the market today sends a phone push when your
> Claude Code / Cursor session is done or your overnight Ralph loop halts with
> questions. This is the funnel.

---

## 0. Context the implementing agent MUST read first

This PRD is written to be executed by a **fresh-context Ralph iteration** that
has never seen the conversation that produced it. Everything you need is here.

### 0.1 Why an MCP is NOT the primary mechanism (read this or you'll build the wrong thing)

An **MCP tool** is invoked *by the agent's own decision* mid-conversation. For
"notify me when the session is done," that is unreliable — the agent has to
*remember* to call the tool as its final act, and it frequently stops before
doing so. The **deterministic** signal is a **client-runtime hook**:

- **Cursor** exposes a `stop` hook event (fires when the agent finishes
  responding) and `subagentStop`. See `~/.cursor/hooks.json`, schema version 1.
- **Claude Code** exposes `Stop`, `SubagentStop`, `Notification` (fires on
  `permission_prompt` / `idle_prompt` — i.e. "the agent needs you"),
  `SessionEnd`, and `StopFailure`. See `~/.claude/settings.json` `hooks` block.

Therefore the three triggers have **distinct, non-overlapping** roles:

| Trigger | Mechanism | Fires when | Role |
|---|---|---|---|
| **(A) Runtime hook** | Cursor `stop`/Claude `Stop`+`Notification`+`SubagentStop` | Agent finishes a turn / goes idle / errors | The automatic "done / needs-you / errored" pings — **the killer feature** |
| **(B) MCP tool** | `gocode_notify` tool the agent calls | The user *explicitly* asks "ping me when X is done" mid-task | On-demand, agent-driven pings only |
| **(C) Loop shell hook** | one line in the loop's completion/halt path | A Ralph/Homer loop reaches `completed` / `halted` / `awaiting_human` | Overnight-loop lifecycle pings |

**The rule/skill we ship MUST tell the agent: the automatic done/idle pings are
handled by hooks — do NOT also call `gocode_notify` for those, or the user gets
double-pinged. Only call `gocode_notify` when the user explicitly asks.**

### 0.2 "Are everyone's Ralph loops the same?" — No. Hook the RUNTIME, not the loop.

"Ralph Wiggum loop" is a *pattern* (fresh-context loop re-running a prompt), not
a standard. Variants in the wild: Geoffrey Huntley's literal
`while :; do cat PROMPT.md | agent; done` bash one-liner; Claude-Code-`Stop`-hook
self-continuation loops; this repo's own `ralph`/`homer` skills. **There is no
universal loop-completion signal.** We do **not** try to instrument a stranger's
arbitrary loop. Instead we instrument the **agent runtime** (Cursor/Claude Code),
whose hooks fire on every turn regardless of what loop wraps them. For *our own*
`ralph`/`homer` skills we additionally ship the optional shell-hook snippet (C),
because we know their exact completion/halt point.

### 0.3 What already exists in this repo (do NOT rebuild it)

The FCM push stack is **already coded** (client + server overlay patches). Your
job is to (a) finish two known wiring gaps, (b) add a **push-only API-key auth
path** (the hooks have no JWT), and (c) build the **client-facing CLI + installer
+ per-client configs + MCP + rule/skill**.

| Existing asset | Path | Reuse for |
|---|---|---|
| Server push routes (`/api/v1/push/device-tokens`, `/test`) | `.pockethands-patches/v0/openhands/server/push/routes.py` | Extend with pairing + API-key send endpoints |
| `PushDispatcher.send_for_event(user_id, …)` | `.pockethands-patches/v0/openhands/server/push/dispatcher.py` | Call from the new API-key send endpoint |
| FCM HTTP v1 transport (OAuth2 service-account) | `.pockethands-patches/v0/openhands/server/push/fcm_client.py` | Unchanged — reuse as-is |
| Device-token SQLite model | `.pockethands-patches/v0/openhands/server/push/models.py` | Add pairing-code + api-key tables alongside |
| **Precedent: shell→FCM CLI** | `.pockethands-patches/v0/openhands/server/services/ralph_push.py` | This is the EXACT pattern for trigger (C); study it |
| Flutter push client | `pockethands/lib/services/firebase_push_notification_service.dart` | Add the "Connect a coding agent" pairing UI |

**Two known gaps to close (already documented):**
1. `push_router` is included only in the **deprecated** `openhands/server/app.py`
   shim, **not** in the real `openhands/app_server/app.py`. The new router(s)
   MUST be mounted on `app_server/app.py`.
2. Flutter `registerDeviceTokenWithServer()` is defined but **never called**
   from the auth/sign-in flow. (Not strictly required for THIS feature since the
   new pairing flow registers via API key, but note it.)

### 0.4 Hard repo rules (from AGENTS.md — non-negotiable)

- **Never edit backend Python files on the Mac.** All server changes are
  **overlay patches** under `.pockethands-patches/v0/…`. Applied WSL-side per the
  runbook rebuild flow. The Mac repo holds Flutter + patch overlays only.
- **Never commit secrets.** No service-account JSON, `.env`, `*.key`, etc.
- **Per-user isolation is non-negotiable.** A user's API key may only ever send
  to that user's own devices. Enforce server-side from the key→user binding,
  never trust a client-supplied user id.
- **Commit before walking away** — every Ralph iter auto-commits.

---

## 1. End-to-end architecture

```
┌──────────────────────── USER'S DEV MACHINE ────────────────────────┐
│  Cursor / Claude Code / OpenCode / any Ralph-Homer loop            │
│                                                                     │
│  (A) Runtime hook  ──┐                                              │
│      Cursor: ~/.cursor/hooks.json  "stop"                          │
│      Claude: ~/.claude/settings.json  Stop/Notification/SubagentStop│
│                      │                                              │
│  (B) MCP tool       ─┼──►  gocode-notify  CLI  ──────────┐         │
│      gocode_notify   │     (single static binary OR node) │         │
│                      │     reads ~/.gocode/credentials     │         │
│  (C) Loop shell hook─┘     (scoped push-only API key)      │         │
└────────────────────────────────────────────────────────────┼───────┘
                                                               │ HTTPS
                          ┌────────────────────────────────────┘
                          ▼
   GoCode server (oh.jeltechsolutions.com)
     POST /api/v1/notify/pair/start      (app → get pairing code)
     POST /api/v1/notify/pair/claim      (CLI → exchange code for API key)
     POST /api/v1/notify/send            (CLI → send push; API-key auth)
        └─► PushDispatcher.send_for_event(user_id, …)  [EXISTING]
              └─► FCM HTTP v1  ──►  📱 GoCode app push notification
```

### 1.1 The pairing problem and its solution

Runtime hooks run on a **headless dev machine with no JWT**. GitHub OAuth is not
usable there. So we add a **device-pairing → scoped-API-key** flow (the same
model Pushover / ntfy / Pushcut use):

1. In the GoCode app, user taps **"Connect a coding agent"** → app calls
   `POST /api/v1/notify/pair/start` (JWT-authed) → server returns a short-lived
   **6-digit pairing code** (TTL 10 min) bound to that user id.
2. App shows the code (+ a copyable `gocode-notify login --code 123456` line and
   optionally a QR encoding the same).
3. On the machine, `gocode-notify login` (interactive prompt) or
   `gocode-notify login --code 123456` calls `POST /api/v1/notify/pair/claim`
   → server validates the code, mints a **scoped push-only API key** bound to
   the user id, returns it once.
4. CLI writes the key to `~/.gocode/credentials` (chmod 600).
5. Every send (`POST /api/v1/notify/send`, header `Authorization: Bearer
   <api_key>`) is resolved server-side to the bound user id, then dispatched
   only to **that user's** registered FCM device tokens. The client never
   supplies a user id.

**API-key scope:** push-send only. It can call `/notify/send` and nothing else.
It cannot read chats, settings, secrets, or trigger any agent action. Revocable
from the app (list connected agents → revoke).

### 1.2 Why a CLI (and not the agent calling HTTP directly)

A single `gocode-notify` CLI is the right primitive because:
- **All three triggers shell out to the same command** → one code path, one
  place for retry/timeout/offline handling.
- Hooks are shell commands by definition (Cursor & Claude Code both exec a
  command string).
- The agent-driven MCP tool can be a *thin wrapper* that itself calls the CLI,
  OR the MCP server can be the CLI running in `--mcp` mode (see §4). Either way
  the user installs **one** artifact.
- Distribution: a single static binary (Rust or Go) is ideal (no runtime dep).
  **Decision for v1: ship as a Node CLI published to npm** (`@gocode/notify`)
  because (a) the installer one-liner uses `npx` which devs already trust, (b)
  no cross-compilation matrix, (c) most target users already have Node. A
  static-binary build is a v2 optimization, out of scope here. Implement the CLI
  in TypeScript with zero heavy deps (use Node's built-in `fetch`, `fs`,
  `readline`).

---

## 2. The two install paths (BOTH must work — this is a core requirement)

The headline UX requirement: **dead-simple, one line.** Two equally-supported
paths:

### Path 1 — Human pastes a one-liner into their terminal

```bash
npx @gocode/notify@latest setup
```

This runs the interactive installer (§5): pairing + auto-detect runtimes + write
all configs. A `curl … | sh` thin shim that just runs the above is also provided
for non-npm users (it bootstraps npx).

### Path 2 — Human pastes the one-liner into their AI agent and the AGENT installs it

Many users will paste an instruction to Cursor/Claude Code and let the *agent*
do the install. So we ALSO ship a copy-pasteable **agent prompt** that the user
gives to their coding agent:

```
Install GoCode phone notifications for this machine. Run:
  npx @gocode/notify@latest setup --agent-driven --pair-code <CODE>
Then confirm the hooks and MCP server were written, and run
  npx @gocode/notify@latest test
to send a test push to my phone. Report whether the test push arrived.
```

`--agent-driven` mode means the CLI: (a) does NOT spawn interactive prompts
(reads `--pair-code` from the flag), (b) emits **structured, machine-readable
progress** to stdout (one JSON line per step) so the agent can verify each step,
(c) is fully idempotent (safe to re-run; merges configs, never clobbers).

Both paths converge on the same installer logic. The only difference is
interactive-prompts vs flags+JSON-output. The PRD's installer tasks MUST satisfy
both.

---

## 3. Server changes (overlay patches only — `.pockethands-patches/v0/…`)

### 3.1 New data model (extend `push/models.py`)

Add two tables to the existing push SQLite DB (`~/.openhands/push.db`):

**`pairing_codes`**
| column | type | notes |
|---|---|---|
| `code` | TEXT PK | 6-digit, server-generated, unique among unexpired |
| `user_id` | TEXT (indexed) | OpenHands identity (`github:<id>`) from JWT at creation |
| `created_at` | TIMESTAMP | |
| `expires_at` | TIMESTAMP | created_at + 10 min |
| `claimed_at` | TIMESTAMP NULL | set on successful claim; a code is single-use |

**`agent_api_keys`**
| column | type | notes |
|---|---|---|
| `id` | TEXT PK | uuid |
| `key_hash` | TEXT (indexed, unique) | **store only a SHA-256 hash** of the key, never the plaintext |
| `user_id` | TEXT (indexed) | binding — all sends resolve to this |
| `label` | TEXT | e.g. "MacBook Pro — Cursor" (from CLI hostname+runtime) |
| `created_at` | TIMESTAMP | |
| `last_used_at` | TIMESTAMP NULL | |
| `revoked_at` | TIMESTAMP NULL | revoked keys reject with 401 |

The plaintext key is shown to the CLI exactly once (on claim) and never stored
server-side. Format: `gck_` + 32 bytes base62. CLI stores it locally.

### 3.2 New endpoints (new overlay module `push/notify_routes.py`, mounted on `app_server/app.py`)

All under prefix `/api/v1/notify`. Mount the router on the **real**
`openhands/app_server/app.py` (NOT the deprecated `server/app.py` shim — that's
gap #1 from §0.3).

**`POST /api/v1/notify/pair/start`** — JWT-authed (existing `UserAuth` dep).
- No body. Generates a unique 6-digit code for the caller's `user_id`, TTL 10 min.
- Response: `{ "code": "123456", "expires_at": "<iso>", "cli_hint": "gocode-notify login --code 123456" }`
- Rate-limit: max 5 active unexpired codes per user (prevents flooding).

**`POST /api/v1/notify/pair/claim`** — NO JWT (the CLI has no JWT yet).
- Body: `{ "code": "123456", "label": "MacBook Pro — Cursor" }` (`extra="forbid"`).
- Validates: code exists, not expired, not already claimed. On success: marks
  `claimed_at`, mints an API key, stores its hash bound to the code's `user_id`.
- Response: `{ "api_key": "gck_…", "user_id": "github:123", "label": "…" }`
  (api_key returned exactly once).
- Failure (bad/expired/claimed code): `400` with a generic message (do not leak
  which condition failed).
- Rate-limit by IP: max 10 claim attempts / 10 min (brute-force defense on the
  6-digit space — combined with single-use + 10-min TTL this is safe).

**`POST /api/v1/notify/send`** — **API-key auth** (header `Authorization: Bearer
gck_…`). This is the hot path all three triggers hit.
- Resolve key → `key_hash` lookup → bound `user_id`. Reject (401) if not found
  or `revoked_at` set. Update `last_used_at`.
- Body (`extra="forbid"`):
  ```jsonc
  {
    "kind": "finished" | "error" | "awaiting_input" | "loop_completed" | "loop_halted",
    "title": "string (optional, server provides a default per-kind)",
    "body":  "string (optional)",
    "source": "cursor" | "claude_code" | "opencode" | "ralph" | "homer" | "manual",
    "project": "string (optional — repo/dir name for context)",
    "dedupe_key": "string (optional — coalesce duplicate sends within 30s)"
  }
  ```
- Maps `kind` → calls existing `PushDispatcher.send_for_event(user_id=<bound>,
  conversation_id=<synthetic>, kind=<canonical>, title=…, body=…)`. The
  dispatcher already fans out to the user's device tokens. NOTE: existing
  canonical kinds are `finished|error|awaiting_input`. The two loop kinds
  (`loop_completed`, `loop_halted`) MUST be added to the dispatcher's
  `CANONICAL_KINDS` and mapped to sensible notification copy. Reuse the
  Ralph-push titles convention from `ralph_push.py`.
- `dedupe_key`: if two sends with the same key arrive within 30s, send once.
  (Prevents Cursor `stop` + Claude `Stop` both firing, or a loop hook + runtime
  hook both firing on the same event.) Implement as a small in-memory TTL cache
  keyed by `(user_id, dedupe_key)`; if absent, generate one from
  `(kind, project, minute-bucket)`.
- Response: `{ "ok": true, "sent": <int>, "fcm_enabled": <bool> }`.

**`GET /api/v1/notify/keys`** + **`DELETE /api/v1/notify/keys/{id}`** —
JWT-authed. List the caller's connected agents (label, created_at,
last_used_at) and revoke one. Powers the app's "Connected agents" management UI.

### 3.3 Isolation tests the implementing agent MUST add (server-side)

Even though the USER runs the full E2E test matrix (§9), add **unit/integration
tests** in the overlay (run WSL-side; locally they're the no-op gate):
- A key bound to user A can never cause a send to user B's tokens (forge attempt
  → still resolves to A).
- A revoked key → 401 on `/notify/send`.
- An expired or already-claimed pairing code → 400 on `/pair/claim`.
- `/notify/send` with `extra` fields → 422 (schema `extra="forbid"`).
- Body cannot smuggle a `user_id`.

---

## 4. The `gocode-notify` CLI + MCP (new package `tools/gocode-notify/`)

Create a new top-level package in this repo at `tools/gocode-notify/` (a Node/TS
project, published to npm as `@gocode/notify`). It must NOT depend on the Flutter
app or the server. Self-contained.

### 4.1 CLI commands

| Command | Purpose |
|---|---|
| `gocode-notify login [--code N] [--label "..."] [--server URL]` | Pairing flow → writes `~/.gocode/credentials`. Interactive prompt for code if `--code` absent. |
| `gocode-notify send --kind K [--title T] [--body B] [--source S] [--project P] [--dedupe-key D]` | Send one push. Reads creds. Used by hooks + loop + MCP. |
| `gocode-notify test` | Send a canned test push (`kind=finished, title="GoCode test"`). Used post-install to verify the phone receives. |
| `gocode-notify setup [--agent-driven] [--pair-code N] [--server URL]` | The installer (§5): pair + detect runtimes + write configs. |
| `gocode-notify status` | Print: creds present? server reachable? which runtimes detected? which configs written? |
| `gocode-notify mcp` | Run in **MCP server mode** over stdio (see §4.3). |
| `gocode-notify uninstall` | Remove hooks/MCP/rule entries this tool added (clean, idempotent). |

### 4.2 Config & credential files

- `~/.gocode/credentials` — JSON `{ "api_key": "gck_…", "server": "https://oh.jeltechsolutions.com", "user_id": "github:123", "label": "…" }`, chmod 600.
- `~/.gocode/config.json` — non-secret prefs (default server, default source tag).
- The CLI resolves server URL precedence: `--server` flag > `GOCODE_SERVER` env >
  credentials file > built-in default (`https://oh.jeltechsolutions.com`).

### 4.3 MCP server mode (`gocode-notify mcp`)

Implements a minimal MCP server (stdio transport, JSON-RPC) exposing exactly
**two tools** (keep it tiny — more tools = more agent confusion):

1. **`gocode_notify`** — args `{ kind?, title, body?, project? }`. Sends an
   on-demand push. `kind` defaults to `finished`. This is what the agent calls
   when the user explicitly says "ping me when this is done."
2. **`gocode_notify_status`** — no args. Returns whether credentials are present
   and the server is reachable (so the agent can self-diagnose / tell the user
   to run `login`).

The MCP server is just a thin wrapper that calls the same internal send function
as `gocode-notify send`. Use the official MCP TypeScript SDK
(`@modelcontextprotocol/sdk`) for the stdio server. Register it in each client's
`mcp.json` pointing at `npx -y @gocode/notify mcp` (or the local install).

### 4.4 CLI resilience requirements

- **Never block the agent.** `send` must have a hard timeout (default 5s) and
  exit 0 even on network failure (a failed notification must NEVER cause a hook
  to block the agent's turn or fail the loop). Log failures to
  `~/.gocode/notify.log` (rotated, capped).
- Offline → enqueue to `~/.gocode/outbox/` and flush opportunistically on the
  next `send` (best-effort; cap queue size; drop oldest). Keep this SIMPLE; a
  missed "done" ping is acceptable, a blocked agent is not.
- `--agent-driven` / structured output: every step emits one JSON line
  `{ "step": "...", "ok": true|false, "detail": "..." }` to stdout so an agent
  installer can verify.

---

## 5. The installer (`gocode-notify setup`) — auto-detect + write per-client config

This is the heart of the "minimal manual setup" requirement. The installer:

### 5.1 Step 1 — Pair
- Interactive: prompt for the 6-digit code (or accept `--pair-code`).
- Call `login` logic → write credentials. Skip if already paired (idempotent;
  offer `--force` to re-pair).

### 5.2 Step 2 — Detect installed agent runtimes
Detect by probing well-known config locations:
| Runtime | Detect by | Config target |
|---|---|---|
| **Claude Code** | `~/.claude/` exists OR `claude` on PATH | `~/.claude/settings.json` (hooks) + `~/.claude/skills/gocode-notify/` (skill) + MCP in settings |
| **Cursor** | `~/.cursor/` exists | `~/.cursor/hooks.json` (stop hook) + `~/.cursor/rules/gocode-notify.md` (rule) + `~/.cursor/mcp.json` (MCP) |
| **OpenCode** | `~/.config/opencode/` or `~/.opencode/` exists | **v1: best-effort** — register MCP if OpenCode supports `mcp.json`; document its hook surface as a follow-up if unverified. Do NOT block install on OpenCode. |

For each detected runtime, write the configs (§5.3–5.5). For undetected
runtimes, skip silently (note in `status`). The installer reports a summary of
what it wrote.

### 5.3 Claude Code config (`~/.claude/settings.json` — MERGE, never clobber)

Add these hooks (merge into existing `hooks` object; preserve user's existing
hooks). All commands shell out to the CLI with a per-event `--kind` and
`--dedupe-key`:

```jsonc
{
  "hooks": {
    "Stop": [ { "hooks": [ { "type": "command",
      "command": "gocode-notify send --kind finished --source claude_code --dedupe-key \"$CLAUDE_SESSION_ID-stop\" || true" } ] } ],
    "Notification": [ { "hooks": [ { "type": "command",
      "command": "gocode-notify send --kind awaiting_input --source claude_code --title \"Agent needs you\" --dedupe-key \"$CLAUDE_SESSION_ID-notify\" || true" } ] } ],
    "SubagentStop": [ { "hooks": [ { "type": "command",
      "command": "gocode-notify send --kind finished --source claude_code --title \"Subagent done\" --dedupe-key \"$CLAUDE_SESSION_ID-subagent\" || true" } ] } ]
  }
}
```
Notes for the implementing agent:
- The hook script MUST check `stop_hook_active` is not relevant here (we don't
  block — we never return `decision: block`; we just fire-and-forget the push
  and exit 0). The `|| true` guarantees non-blocking.
- Claude `Notification` with `idle_prompt` = "agent waiting for you" — map to
  `awaiting_input`. (We can't easily filter only idle_prompt from a plain
  command hook without inspecting stdin; v1 sends on any Notification but uses
  the dedupe_key so permission prompts don't spam. Acceptable.)
- Verify the exact `settings.json` hooks schema against the live Claude Code
  version at build time; the structure above matches the documented format.

### 5.4 Cursor config (`~/.cursor/hooks.json` — MERGE)

```jsonc
{
  "version": 1,
  "hooks": {
    "stop": [ { "command": "gocode-notify send --kind finished --source cursor --dedupe-key cursor-stop || true" } ]
  }
}
```
- Cursor's `stop` event fires when the agent completes. Fire-and-forget, exit 0.
- If a `~/.cursor/hooks.json` already exists, merge the `stop` array (append our
  entry; don't remove theirs). Preserve `version`.
- Also write `~/.cursor/mcp.json` entry for the MCP (merge): a server named
  `gocode-notify` → `{ "command": "npx", "args": ["-y", "@gocode/notify", "mcp"] }`.

### 5.5 The rule / skill (answers "how does the agent know to use the MCP correctly")

Ship a short rule/skill into each client that prevents double-pings and tells the
agent exactly when the on-demand tool is appropriate. Write:

- **Cursor**: `~/.cursor/rules/gocode-notify.md` (a rule with `alwaysApply: false`,
  description triggers on "notify me / ping me / let me know when").
- **Claude Code**: `~/.claude/skills/gocode-notify/SKILL.md`.

Content (both, adapted to each format):

```markdown
# gocode-notify — on-demand phone notifications

You have a `gocode_notify` MCP tool that sends a push notification to the user's
phone via the GoCode app.

## CRITICAL: do NOT double-notify
Automatic "session done", "agent idle / needs input", and "error" notifications
are ALREADY handled by a runtime hook (Cursor `stop` / Claude Code
`Stop`+`Notification`). You MUST NOT call `gocode_notify` for those — the user
would get two pings. The hook is deterministic and always fires.

## When to call gocode_notify
ONLY when the user EXPLICITLY asks to be pinged about a specific thing mid-task,
e.g. "let me know when the build passes", "ping my phone when the migration is
done". Then call it once, at that moment, with a clear `title`/`body`.

## If it fails
If `gocode_notify_status` reports no credentials, tell the user to run
`npx @gocode/notify login` and pair from the GoCode app's "Connect a coding
agent" screen. Do not retry more than twice.
```

### 5.6 Optional Ralph/Homer integration snippet (trigger C)

For power users running THIS repo's `ralph`/`homer` skills (or any loop they
control), ship a documented one-line snippet to add at the loop's
completion/halt point. For our own skills, the natural spot is
`ralph_archive_and_advance.sh` (status branch) — mirroring the EXISTING
`ralph_push.py` pattern. The installer can optionally offer to wire this when it
detects `~/.cursor/skills/ralph/` or a `.ralph/` dir, but it is **opt-in** and
must never modify the user's loop scripts without explicit consent.

Snippet (documented in the package README, NOT auto-injected):
```bash
# At loop completion:
gocode-notify send --kind loop_completed --source ralph --project "$(basename "$PWD")" || true
# At loop halt (paused_max_failures / awaiting_human):
gocode-notify send --kind loop_halted --source ralph --project "$(basename "$PWD")" \
  --title "Ralph halted — needs you" || true
```

---

## 6. Flutter app changes (`pockethands/lib/…`)

### 6.1 "Connect a coding agent" screen
- New screen reachable from Settings (and ideally a prominent CTA, since this is
  the marketing funnel). Calls `POST /api/v1/notify/pair/start` (JWT-authed via
  existing Dio + JWT), displays the 6-digit code large, a copyable
  `npx @gocode/notify login --code 123456` line, a "Copy install command" button,
  and a QR (optional, nice-to-have) encoding the code.
- Poll or push-refresh: when the code is claimed, show a success state
  ("MacBook Pro — Cursor connected ✓"). Polling `GET /api/v1/notify/keys` every
  few seconds while the screen is open is acceptable for v1.
- Code countdown (expires in 10:00). "Generate new code" button.

### 6.2 "Connected agents" management screen
- Lists keys from `GET /api/v1/notify/keys` (label, last used). Each has a
  **Revoke** button → `DELETE /api/v1/notify/keys/{id}`.

### 6.3 Ensure device-token registration actually runs
- Close gap #2: call `registerDeviceTokenWithServer()` + `wireTokenRefresh()` +
  `requestPermission()` from the post-sign-in flow so the user's phone token is
  actually on the server (otherwise sends have no target). Verify the existing
  `firebase_push_notification_service.dart` methods are invoked once after auth.
- Ensure incoming pushes for the new kinds (`loop_completed`, `loop_halted`)
  decode and display correctly (extend the decoder/notification copy if needed).

### 6.4 Branding
- Use the GoCode branding (logo at `pockethands/assets/branding/gocode_logo.svg`).
  Copy: "Get notified on your phone when your AI coding agent finishes — free."

---

## 7. WHAT THE USER (JOSEPH) MUST DO MANUALLY — do NOT attempt these in the loop

The implementing Ralph loop must **build everything else** but explicitly STOP at
and clearly document the following human-only / credential / device steps. The
loop should write a checklist file `docs/GOCODE_NOTIFY_MANUAL_STEPS.md`
summarizing exactly these so the user can do them after the build.

1. **Android FCM — `google-services.json` for real-device testing.** The user
   must download the Android `google-services.json` from the Firebase console
   (project `pockethands-app`) and place it at the gitignored path the Flutter
   build expects. The loop cannot fetch this (requires console login).
2. **iOS APNs — Apple Push Notification key/cert.** The user must create an APNs
   Auth Key (.p8) in the Apple Developer portal, upload it to the Firebase
   console for the iOS app, and confirm the bundle id + push capability. The
   `ralph_push.py` precedent notes APNs was stubbed pending Apple enrollment —
   same blocker. Loop documents, user executes.
3. **FCM service-account JSON on the server.** Confirm
   `FIREBASE_SERVICE_ACCOUNT_JSON_PATH` is set on the WSL host and points at a
   valid `serviceAccountKey.json` (chmod 600). The loop verifies the
   config-loading code path but cannot place the secret.
4. **Deploy the overlay patches WSL-side + rebuild.** Per AGENTS.md, server
   changes are overlay patches applied on WSL, not the Mac. The loop writes the
   patches under `.pockethands-patches/v0/...`; the user runs the documented
   rebuild flow (runbook section 2.5) to apply them to the running server.
5. **Publish `@gocode/notify` to npm.** The loop builds and locally-verifies the
   package (`npm pack`, local install test) but the user owns the npm publish
   (requires npm auth). Until published, the one-liner can use a tarball/local
   path; document both.
6. **Full E2E test matrix (section 9).** The user runs end-to-end tests on real
   devices. The loop does only the smoke tests it can (section 8).

The loop MUST NOT: log in to Firebase/Apple/npm, place any secret, run the WSL
rebuild, or claim a feature is "done & verified on device" — those are the
user's gates.

---

## 8. SMOKE TESTS the loop SHOULD do where possible (no devices/secrets needed)

Local, no-credential checks the loop can and should run as per-task exit
criteria. Real E2E (section 9) is the user's job.

- **CLI unit tests**: arg parsing, creds read/write (temp HOME), server-URL
  precedence, `--agent-driven` JSON output shape, offline outbox enqueue/flush.
  Mock the HTTP layer.
- **Installer config-merge tests**: given a pre-existing `~/.cursor/hooks.json` /
  `~/.claude/settings.json` (fixtures), assert the installer MERGES (preserves
  existing entries, adds ours, idempotent on re-run, `uninstall` removes exactly
  ours). Run against a temp HOME.
- **MCP mode smoke**: spawn `gocode-notify mcp`, perform an MCP `initialize` +
  `tools/list` handshake over stdio, assert exactly the two tools are listed and
  their input schemas validate.
- **Server route unit/integration tests** (WSL-side / no-op locally): the
  isolation tests in section 3.3 + happy-path pair->claim->send with a mocked FCM
  client (assert `PushDispatcher.send_for_event` called with the bound user_id).
- **`gocode-notify send` against a MOCK server**: a tiny local HTTP stub records
  the request; assert the CLI posts the right body/headers and exits 0 on success
  AND on 5xx (non-blocking).
- **`gocode-notify status`** prints a coherent report given various states.

The loop CANNOT smoke-test: an actual push arriving on a real phone, Apple APNs
delivery, or the Firebase console side.

---

## 9. Full E2E test plan (USER-RUN — documented for the user, not executed by loop)

The loop writes this matrix into `docs/GOCODE_NOTIFY_MANUAL_STEPS.md`:

1. Pair from app -> run `npx @gocode/notify login --code N` -> assert creds written.
2. `npx @gocode/notify test` -> assert push arrives on Android device.
3. Same on iOS device (after APNs setup).
4. Cursor: finish an agent turn -> assert one "finished" push (no double).
5. Claude Code: finish a turn -> "finished" push; trigger an idle/permission
   prompt -> "needs you" push.
6. Run a ralph/homer loop to completion with the snippet wired -> "loop
   completed" push; force a halt -> "loop halted" push.
7. Agent-driven install: paste the section-2 Path-2 prompt into Cursor AND Claude
   Code, confirm the agent installs + the test push arrives.
8. Revoke the key from the app -> assert `/notify/send` now 401s and no push.
9. Per-user isolation: pair a second test account, assert account A's key never
   pushes to account B's device.

---

## 10. Task tracker (Ralph executes these as checkboxes — independently verifiable)

> Each task's exit criterion is the smoke test(s) it enables passing (section 8),
> plus lint/type-check on touched files. Server tasks land as overlay patches
> only. Device/secret/publish/deploy steps are EXCLUDED (section 7).

### Milestone A — CLI package skeleton
- [ ] Scaffold `tools/gocode-notify/` TS package (`package.json` name `@gocode/notify`, bin `gocode-notify`, zero heavy deps, test runner configured).
- [ ] Implement creds module: read/write `~/.gocode/credentials` (chmod 600) + `config.json`, with server-URL precedence (`--server` > `GOCODE_SERVER` > creds > default). Unit tests against temp HOME.
- [ ] Implement internal `send()` function: builds the `/notify/send` request, 5s timeout, exits 0 on any failure, logs to `~/.gocode/notify.log`. Unit test against a mock HTTP server (success + 5xx both non-blocking).
- [ ] Implement offline outbox enqueue/flush (capped, drop-oldest). Unit test.

### Milestone B — CLI commands
- [ ] `gocode-notify login [--code] [--label] [--server]` → calls `/notify/pair/claim`, writes creds. Interactive prompt when `--code` absent. Mock-server test.
- [ ] `gocode-notify send --kind … [flags]` wired to internal `send()`. Validates `kind` enum. Test.
- [ ] `gocode-notify test` → canned `finished` push. Test.
- [ ] `gocode-notify status` → reports creds/server/runtimes/configs. Test.
- [ ] `--agent-driven` structured JSON output (one line per step) across commands. Test the output shape.

### Milestone C — MCP server mode
- [ ] `gocode-notify mcp` stdio MCP server via `@modelcontextprotocol/sdk`, exposing exactly `gocode_notify` + `gocode_notify_status`.
- [ ] MCP handshake smoke test: `initialize` + `tools/list` → exactly two tools with valid input schemas.

### Milestone D — Installer
- [ ] `gocode-notify setup` orchestration: pair → detect runtimes → write configs → summary. Idempotent. `--force` re-pair.
- [ ] Runtime detection (Claude Code / Cursor / OpenCode best-effort). Unit test with fixture HOMEs.
- [ ] Claude Code config writer: MERGE `Stop`+`Notification`+`SubagentStop` into `~/.claude/settings.json` + write skill + MCP entry. Merge/idempotent/uninstall tests.
- [ ] Cursor config writer: MERGE `stop` hook into `~/.cursor/hooks.json` + write rule + MCP into `~/.cursor/mcp.json`. Merge/idempotent/uninstall tests.
- [ ] Write the rule/skill content (section 5.5 — anti-double-ping) for both clients.
- [ ] `gocode-notify uninstall` removes exactly our entries (no collateral). Test.
- [ ] Package the ralph/homer opt-in snippet + README docs for both install paths (terminal one-liner + agent-driven prompt).

### Milestone E — Server overlay patches (`.pockethands-patches/v0/…`)
- [ ] Add `pairing_codes` + `agent_api_keys` tables to `push/models.py` (hash-only key storage).
- [ ] New `push/notify_routes.py`: `/pair/start` (JWT), `/pair/claim` (no-JWT, rate-limited), `/notify/send` (API-key auth, dedupe), `/notify/keys` GET+DELETE (JWT). `extra="forbid"` everywhere.
- [ ] Add `loop_completed` + `loop_halted` to dispatcher `CANONICAL_KINDS` + notification copy.
- [ ] Mount the notify router on the REAL `openhands/app_server/app.py` (close gap #1), with a patch-footer note.
- [ ] Server isolation + happy-path tests (section 3.3) with mocked FCM client.

### Milestone F — Flutter app
- [ ] "Connect a coding agent" screen: pair/start, show 6-digit code + copyable install one-liner + countdown + claimed success state.
- [ ] "Connected agents" screen: list + revoke (`/notify/keys`).
- [ ] Close gap #2: invoke `registerDeviceTokenWithServer()`+`wireTokenRefresh()`+`requestPermission()` post-sign-in.
- [ ] Decode/display `loop_completed`+`loop_halted` push kinds. GoCode branding + funnel copy.
- [ ] `flutter analyze` clean on touched files.

### Milestone G — Docs
- [ ] Write `docs/GOCODE_NOTIFY_MANUAL_STEPS.md` (section 7 + section 9 verbatim — the user's checklist).
- [ ] Package README: both install paths, pairing, troubleshooting, ralph/homer snippet.
- [ ] `/docs` summary `docs/GOCODE_NOTIFY_FEATURE.md` per the project-docs rule.

---

## 11. Acceptance criteria (definition of "done" for the loop)

- All section-8 smoke tests pass; lint/type-check clean on all touched files.
- Server changes exist ONLY as overlay patches; no backend Python edited on the
  Mac; no secrets committed.
- `gocode-notify setup` is idempotent and merges (never clobbers) existing
  Cursor/Claude configs; `uninstall` is clean.
- The MCP exposes exactly two tools; the rule/skill explicitly forbids
  double-notifying (hooks own the automatic pings).
- Both install paths are documented and the agent-driven path emits verifiable
  structured output.
- `docs/GOCODE_NOTIFY_MANUAL_STEPS.md` clearly lists every user-only step
  (Android `google-services.json`, iOS APNs, server service-account, WSL
  rebuild, npm publish, real-device E2E).
- The loop has NOT attempted any device/secret/publish/deploy step.

## 12. Out of scope (v1)

- Static-binary CLI builds (npm/npx only for v1).
- OpenCode hook integration beyond best-effort MCP registration (verify + follow
  up later).
- Web-push / desktop notifications (phone push only).
- Billing / paid tiers (this is the free funnel).
- The actual npm publish, WSL deploy, and on-device verification (user-owned).
  Copy: "Get notified on your phone when your AI coding agent finishes — free."
