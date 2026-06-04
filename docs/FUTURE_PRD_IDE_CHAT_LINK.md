---
tags: [project-doc, pockethands, notifications, future-prd, paywall, ide-link]
date: 2026-06-04
status: planned
---
# FUTURE PRD — Link & Resume IDE Chats in the App (Paywalled)

> **STATUS: PLANNED / NOT BUILT.** This is a scoped-but-deliberately-deferred
> feature. Do NOT implement it as part of the 2026-06-04 notification-enhancement
> batch. It is captured here so the idea survives, with explicit boundaries on
> what is feasible vs. what is not. When it ships it must be gated behind a
> subscription (open to all during beta — see "Access gating" below).
>
> **2026-06-04 ARCHITECTURE DECISION (read this first):** the transcript-sync
> capability ships as a **separate, optional companion npm package**
> (`@trygocode/sync`), NOT inside the always-installed `@trygocode/notify` base
> package and NOT as a fork. Reason: chat-reading + remote-upload code in the
> base package is structurally identical to a supply-chain exfiltration attack
> and would torch the project's reputation regardless of any opt-in flag. See
> the "ARCHITECTURE DECISION (2026-06-04 revision)" section near the bottom —
> it is the canonical plan and supersedes the older design sketches above.

## One-line summary

Let a user's external IDE coding sessions (Cursor / Claude Code / OpenCode,
driven through the `gocode-notify` hook/MCP on their computer) stream a
**read-only transcript** up to the PocketHands server so the user can **view**
that conversation in the phone app and pick up context on the go. This is a
*companion / continuity* feature, NOT true cross-device chat sync.

## Why this is a separate PRD (and not part of the notification batch)

During the 2026-06-04 notification-enhancement work the user asked whether we
could "link chats with mcp / stop hooks … to resume chats seamlessly between PC
and computers to our app." That request mixes three very different scopes, only
one of which is realistic:

1. **App → IDE sync (resume an app chat inside Cursor/Claude): NOT FEASIBLE.**
   Cursor and Claude Code persist conversation history in private, undocumented,
   frequently-changing local stores (Cursor: SQLite blobs under
   `~/Library/Application Support/Cursor`; Claude Code: JSONL under `~/.claude`).
   There is no public, stable API to *inject* a conversation so it appears in
   their UI. Reverse-engineering private storage would break on every IDE
   update. **Explicitly out of scope — do not attempt.**

2. **IDE → App, "true resume" (continue the IDE chat from the phone with a live
   agent): NOT FEASIBLE as advertised.** Even if we capture the transcript, a
   server-side OpenHands agent resuming it has none of the IDE's local context
   (open files, workspace state, the actual Cursor/Claude model + tool state).
   It would be a *fresh* agent that merely *read* a transcript — not a true
   resume. Offering "resume" would over-promise. If continuation is ever built,
   it must be framed as "start a new GoCode chat seeded with this transcript,"
   never "resume your Cursor chat."

3. **IDE → App, read-only transcript VIEWING: FEASIBLE but a real project.**
   This is the realistic, valuable core. The hook already runs in the IDE
   session and already calls our server (`POST /api/v1/notify/send`). It *could*
   additionally upload the transcript. The app *could* render it read-only.
   This is a data pipeline + a new screen, not a copy tweak — hence its own PRD.

## Scope (what this PRD covers)

IN scope:
- IDE-side transcript capture in the `gocode-notify` hook/MCP (opt-in per run).
- Upload to a new per-user, JWT/api-key-isolated server endpoint.
- Server-side storage of external transcripts (separate from OpenHands
  conversations; clearly marked as "external / read-only").
- A read-only "External IDE chat" viewer screen in the Flutter app.
- Deep-link: tapping an IDE notification opens the linked transcript (instead of
  routing Home, which is the current safe fallback shipped 2026-06-04).
- Access gating behind a subscription entitlement (beta = everyone).

OUT of scope (do NOT build):
- App → IDE sync (#1 above).
- True live "resume" of an IDE chat (#2 above).
- Editing / continuing the external transcript with a live agent (a possible
  *future* follow-on, explicitly framed as "new chat seeded from transcript").

## Access gating (paywall)

This is a premium continuity feature and must be gated behind a subscription
entitlement when it leaves beta.

- **During beta:** enabled for everyone so we can dogfood + test the pipeline.
  Implement the gate as a feature flag / entitlement check that currently
  returns `true` for all users, with a `// TODO(paywall): restrict to
  subscribers post-beta` marker at every gate site.
- **Post-beta:** the transcript-upload endpoint AND the in-app viewer screen
  check a `subscription.ideChatLink` entitlement. Non-subscribers see an upsell
  ("Link your IDE chats — upgrade to view desk sessions on your phone") instead
  of the transcript.
- Gate sites to mark NOW (so the future work is greppable):
  - `gocode-notify` hook: only upload transcript when the server's pairing
    response advertises the entitlement (the CLI should not waste bandwidth
    uploading for non-entitled users).
  - Server upload endpoint: 402/403 for non-entitled users.
  - Flutter viewer route: entitlement guard → upsell screen.

## Server-side design sketch (for when this is built)

- New table `external_transcripts` (per-user isolated, keyed on the api-key →
  user binding, mirroring `notify_routes` isolation). Columns: id, user_id,
  source (cursor/claude_code/opencode), project, started_at, ended_at,
  transcript_json (or a blob ref), status (finished/error/halted).
- New endpoint `POST /api/v1/ide-chats/upload` (api-key authed, `extra="forbid"`
  schema). Body carries `{source, project, transcript, status, dedupe_key?}`.
  Reuse the `gck_` api-key auth path from `notify_routes._require_api_key_user`.
- New endpoints `GET /api/v1/ide-chats` + `GET /api/v1/ide-chats/{id}` (JWT
  authed) for the app to list + read.
- The existing notification carries `data.source` + `data.project` already (see
  the 2026-06-04 batch). Add an optional `data.ide_chat_id` so the notification
  can deep-link straight to the uploaded transcript once it exists.

## Client-side design sketch

- New read-only viewer screen `ExternalIdeChatScreen` (route `ide-chat`).
  Renders the transcript message list; clearly badged "Read-only · from
  <Source> on your computer". No composer.
- Deep-link: in `_PushNotificationListenerState._onPush`, when an external IDE
  push carries `ide_chat_id` AND the user is entitled, route to `ide-chat`
  instead of Home. The Home fallback shipped 2026-06-04 stays as the
  not-entitled / no-transcript path.
- List entry point: a section in the app (e.g. under Projects or a new "Desk
  sessions" tab) listing recent external IDE chats.

## Relationship to the 2026-06-04 notification batch (already shipped)

The notification-enhancement batch shipped the *foundation* this PRD builds on:
- Notifications now carry `data.source` (gocode/cursor/claude_code/…),
  `data.project`, and `data.autopilot`.
- Titles are decorated `<emoji> <Source>[ · Autopilot] — <raw>`.
- External IDE / `loop_*` notifications route **Home** (not a phantom
  `gocode-notify-<uuid>` chat — that was the HTTP 500 bug). This PRD upgrades
  that Home fallback to "open the linked transcript" once transcripts exist.

So the wire fields and the routing seam are already in place; this PRD adds the
transcript pipeline + viewer + paywall on top.

## Estimated effort

Medium-large. Roughly: 2-3 days IDE-side capture + upload (and testing across
Cursor/Claude/OpenCode hook shapes), 1-2 days server (tables, endpoints,
isolation tests), 2-3 days Flutter (viewer screen, list, deep-link, entitlement
gate + upsell). Treat as its own Ralph PRD, not a side-quest.

## Risks / open questions

- Transcript size + privacy: transcripts can be large and contain secrets/code.
  Need size caps, redaction policy, and explicit per-run user consent before
  upload. This is the biggest reason it's paywalled + opt-in, not default-on.
- IDE hook shapes differ (Cursor vs Claude vs OpenCode) — capture is per-IDE
  work, not one adapter.
- Entitlement system: PocketHands has no subscription/billing layer yet. This
  PRD assumes one exists or is built first; the beta "everyone" flag lets us
  ship value before billing lands.

---

# ARCHITECTURE DECISION (2026-06-04 revision) — DO NOT put this in the base package

> This section supersedes the earlier sketch's assumption that transcript
> capture lives inside `@trygocode/notify`. After a skeptical-user review the
> decision is: **the transcript-sync capability ships as a SEPARATE, OPTIONAL
> companion npm package — never in the always-installed base package, and never
> as a full fork.** Everything below is the canonical plan.

## The trust problem (why this is not a normal feature)

Code that reads a user's *entire AI chat transcript* and POSTs it to a remote
URL on every end-of-turn is **structurally identical to a real supply-chain
exfiltration attack.** Security researchers grep npm for exactly this shape:
`fs.read(~/.cursor | ~/.claude) → fetch(remoteUrl)`. The fact that it is
opt-in and off-by-default does **not** neutralise the risk, because the *risk
is the presence of the code in the always-installed binary*, not whether the
flag is on. One "this npm package exfiltrates your AI chats" blog post ends the
project's reputation. The user flagged this instinct correctly; it drives the
architecture.

**Hard rule: `@trygocode/notify` (the base package every user installs) must
NEVER contain transcript-reading or transcript-upload code.** It stays
auditably "sends a push when your run finishes — full stop." Its README gains a
verifiable promise: *"This package never reads your conversation content."*

## Options evaluated

| Option | What | Verdict |
|---|---|---|
| **A. In base package, opt-in flag** | sync code in `@trygocode/notify`, gated by a setting | ❌ REJECT — trojan-shaped; code-in-binary is the risk regardless of the flag |
| **B. Fork the whole repo** | duplicate everything + add sync | ❌ REJECT — perpetual 2x maintenance; "fork that also reads chats" looks *more* suspicious |
| **C. Separate companion package** | distinct npm pkg `@trygocode/sync` that depends on `@trygocode/notify` and adds ONLY the transcript pipeline | ✅ ADOPT — clean trust boundary; ~400 LOC auditable in isolation; base reputation untouched |

## The adopted design — Option C (companion addon)

- **New repo + npm package: `@trygocode/sync`** (name TBD; must read as
  "the chat-sync addon"). It declares `@trygocode/notify` as a dependency so it
  reuses creds/auth/server-resolution for free — no duplicated logic, no fork.
- **Shared pairing:** the companion reuses the SAME `~/.gocode/credentials`
  (same JWT/api-key, same paired device). No re-pairing. Its `setup` adds an
  extra hook step that runs ALONGSIDE the notify hook (it does not replace it).
- **The extra install step IS the trust signal, not a UX wart.** Mental model
  we want the user to hold:
  > "`@trygocode/notify` pings my phone — that's all, I can read the code.
  > If I *separately and deliberately* install `@trygocode/sync`, I'm
  > consenting to my current chat being uploaded. I made that choice."
  That deliberate second `npx` is precisely what defuses the "trojan"
  accusation. We do NOT try to hide it or make it one-click invisible.
- **Base package's only involvement:** it may READ the server-side opt-in flag
  solely to decide whether to PRINT an install hint (`"Enable IDE chat sync:
  npx @trygocode/sync setup"`). It performs zero upload itself.

## Hard safety constraints (non-negotiable)

1. **Current session ONLY.** The companion captures ONLY the conversation that
   triggered THIS stop hook — identified by the IDE's per-session id (Cursor
   passes a session/conversation id to the hook; Claude Code's JSONL path is
   per-session). It MUST NOT walk `~/.claude/` or the Cursor SQLite store to
   harvest other chats. "Read every chat ever" is the trojan behaviour and is
   explicitly forbidden. This is the user's #1 stated requirement.
2. **Stable chat identity → in-place update, no duplicates.** Key each synced
   chat on a deterministic
   `external_chat_id = hash(source + workspace_path + ide_session_id)`. Same
   session → same id → server UPDATES the existing record (full re-sync of the
   markdown). New session → new id. This is what makes "come back to GoCode and
   your conversation is right there, updated, not duplicated" work. The IDE's
   own chat title is stored as display metadata but is NOT the identity key
   (titles change / collide).
3. **Markdown fidelity.** Capture the raw markdown the IDE persists (both Cursor
   and Claude store message content as markdown/text), upload verbatim, render
   read-only in the app. No lossy round-trip, no re-formatting.
4. **Double-gated, off by default.** Upload happens ONLY when BOTH are true:
   (a) the universal app setting `ideChatSync.enabled` is on, AND (b) the
   `@trygocode/sync` companion is installed. Either off → zero upload.
5. **Fires at end-of-turn only** (the stop hook), same cadence as notify — not
   on every keystroke. One re-sync per completed turn.
6. **Size cap + redaction pass** before upload (truncate huge transcripts; best
   -effort secret redaction). Per the existing risks section.

## Universal opt-in setting (new, cross-device synced)

Add a NEW universal setting `ideChatSync.enabled` (default **false**) stored
server-side in the user's settings (same store as `mcp_opt_ins` / notify
settings), so it syncs across ALL the user's devices automatically — toggle on
one phone, reflected everywhere. Surfaced in the app under the GoCode Notify /
Agents settings area as **"Sync my IDE chat to my phone (preview)"** with the
security disclosure (below) shown inline at the toggle. The base notify package
reads this flag ONLY to print the companion install hint; it never uploads.

## Security messaging (MANDATORY — surfaced at opt-in AND in companion README)

The user explicitly requires that we tell users what happens and reassure them.
The following MUST appear (a) in-app at the moment they flip `ideChatSync.enabled`
on, and (b) on line 1 of the `@trygocode/sync` README. Mention isolation on
BOTH variants (base notify + sync), per the user's ask:

- **What is uploaded:** "Only the single conversation currently open in your
  IDE, captured at the end of each turn. Never your other chats, your files, or
  your history."
- **Where it goes:** YOUR OWN PocketHands server (the user's self-hosted
  instance) — not a shared GoCode cloud — into a **per-user, JWT/api-key-
  isolated** store (mirrors `notify_routes` isolation).
- **Isolation (both variants):** processed inside the **per-user isolated Docker
  sandbox**; two users never see each other's data (AGENTS.md non-negotiable
  isolation rule). Say this for the base notify path too, not just sync.
- **Encryption in transit:** HTTPS via Caddy (TLS) — same secured path
  notifications already use.
- **Control:** off by default; toggling off stops uploads immediately; a
  "Delete my synced chats" action wipes the server-side store.
- **Auditability is the pitch:** "The code that does this lives in one small,
  single-purpose open-source package — read it in 10 minutes." Transparency,
  not obscurity, is the security story.

## Endpoint exposure & firewall posture (answering "is my box safe?")

The hostname `oh.jeltechsolutions.com` ALREADY appears in committed files in
this repo (`AGENTS.md`, `server_config.dart`, the deploy runbook). If the repo
is public, the hostname is discoverable — but **a known hostname is not a
vulnerability**; what matters is what's behind it. Current protections:

- **GitHub OAuth only** (`OPENHANDS_AUTH_STRATEGY=github_oauth`) — no anonymous
  access; every request needs a valid 30-day JWT minted from OAuth.
- **Login allow-list** `OPENHANDS_ALLOWED_GITHUB_LOGINS` locked to
  `joseph-lewis` — even a valid GitHub login is rejected unless allow-listed.
- **Per-user JWT/api-key isolation** on every endpoint (the new upload endpoint
  reuses the `notify_routes._require_api_key_user` path).
- **Caddy/TLS** terminates HTTPS; the Windows host is reached over **Tailscale**
  (`100.74.102.102` is a tailnet IP, not a public IP).

→ Net: the hostname is public-ish, the ENDPOINTS are auth-gated + allow-listed.
Correct posture. Two hard requirements this PRD adds:

1. **Configurable server URL in the open-source companion — do NOT hardcode the
   author's personal box.** The README must make users point `@trygocode/sync`
   at THEIR OWN server. We must never let the world's `npx @trygocode/sync`
   default to POSTing transcripts at one person's box (privacy problem for them,
   abuse/load problem for the box owner). `DEFAULT_SERVER` stays overridable via
   flag/env/creds as today.
2. **Rate-limit + size-cap the upload endpoint; keep the allow-list tight.** Do
   NOT widen `OPENHANDS_ALLOWED_GITHUB_LOGINS` until the multi-user isolation
   gate (T-D2 in the remaining-work plan) is empirically green — doubly true
   once chat CONTENT is stored, not just notifications.

> Note: this repo cannot verify the live Windows firewall / WSL runtime config —
> that's a check on the box, not in source. Read-only host diagnostics
> (`GET /api/v1/admin/host-diagnostics/run`) can inspect the running server but
> not the host firewall itself.

## Per-IDE capture adapters (the real engineering work)

Capture differs per IDE — this is per-IDE work, NOT one adapter. Target all 3:

- **Cursor:** stop hook receives session/conversation context; conversation
  history persists in SQLite blobs under `~/Library/Application Support/Cursor`.
  Prefer reading the id/transcript the hook is handed over reverse-engineering
  the private store where possible.
- **Claude Code:** per-session JSONL under `~/.claude`; the active session file
  is identifiable from the hook's working dir + session id.
- **OpenCode:** capture shape TBD; the base package's OpenCode config writer is
  still a known stub (see GOCODE_UX_FIX_BATCH §GoNotify install) — sync support
  for OpenCode lands after that stub is real.

All three: extract ONLY the current session's markdown, never enumerate others.

## Revised decision summary (supersedes the original sketch)

1. Architecture: **Option C — separate companion package** `@trygocode/sync`,
   own repo, depends on `@trygocode/notify`. NOT in base, NOT a fork.
2. Base `@trygocode/notify` stays auditably notifications-only (+ README promise
   it never reads conversation content).
3. Scope hard-limit: **current session only**; stable `external_chat_id` for
   in-place updates (no duplicates); markdown verbatim; read-only viewer.
4. **Double-gated:** universal cross-device `ideChatSync.enabled` (server-synced,
   default off) AND companion installed.
5. Security messaging at opt-in + in README, both variants emphasising per-user
   Docker isolation + TLS + your-own-server.
6. Server endpoint reuses `notify_routes` api-key isolation; configurable URL;
   rate/size-capped; allow-list stays tight.
7. All three IDEs (Cursor / Claude Code / OpenCode) via per-IDE capture adapters.
8. Still PLANNED / NOT BUILT — its own Ralph PRD when scheduled, not a side-quest.
