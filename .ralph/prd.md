---
tags: [project-doc, openhandapp, mcp, rules, skills, import, prd]
date: 2026-05-29
status: planned
---

# PocketHands — MCP Add Redesign, Default Global MCPs, Request-an-MCP, and Global Config Import (PRD)

## 1. Summary

This PRD covers four tightly-related pieces of work, all aimed at making
PocketHands' agent-configuration story as frictionless as Claude/Cursor while
preserving PocketHands' hard per-user isolation guarantee (AGENTS.md rule #3):

1. **Add-MCP redesign** — replace today's single 4-field stdio-only form with a
   transport-first flow: a dead-simple **Remote (URL)** path (just name + URL +
   optional API key, exactly like Claude), the existing **Command (stdio)** path
   kept under an advanced affordance, and a **Paste JSON** path (Cursor-style)
   that accepts the standard `{"mcpServers": {...}}` shape.
2. **Default global MCPs ON** — flip five of the six curated catalog MCPs
   (sentinel, obsidian, mempalace, playwright, marionette) from default-OFF to
   **default-ON for every new user**, each with its bundled rules/microagents
   auto-attached, while letting the user disable any they don't want. **dbmcp
   stays default-OFF** (opt-in — it's a SQL Server/SSMS tool most users won't
   need). Each MCP's usage rule is **coupled to its opt-in state** — disabling
   an MCP detaches its rule so the agent is never told to use a disabled tool.
3. **Request-an-MCP** — an in-app "Request a global MCP" form that writes a row
   to a new DB table the admin (you) can review, so local-style tools users
   can't self-host get triaged into the catalog over time.
4. **Global config import** — let a user bring their existing Claude/Cursor
   global rules, skills, and (portable) MCPs into their PocketHands namespace,
   via BOTH a phone-side paste/upload flow AND the existing repo-clone flow
   (`agent_config_import`), with non-portable MCPs blocked + redirected to the
   catalog / request flow.

The north star: a user should land in PocketHands with the same global MCPs and
the same kind of rules they'd expect from Claude/Cursor — **without** manually
re-adding everything, and **without** ever being able to break another user's
isolation.

## 2. Why now / the problem

Today the app makes the user do too much manual work, and the one self-serve
path it offers is misleading:

- **The Add-MCP form only speaks stdio.** It asks for Name + Command + Args +
  Env (`mcp_global_screen.dart` → `_McpEditorPage`). Claude only asks for a
  name + URL because Claude users mostly add **remote** MCPs. OpenHands natively
  supports three transports — `sse_servers`, `shttp_servers`, and
  `stdio_servers` — but our form can only express stdio.
- **stdio MCPs silently can't work in our deployment.** A user-typed stdio entry
  (`command: npx, args: [@playwright/mcp]`) is launched *inside the user's
  OpenHands sandbox container*. Local tools like marionette (needs a Flutter SDK
  + a live VM service URI on the user's Mac) or playwright (needs browsers
  installed) have none of their dependencies in that sandbox, so they fail. The
  ONLY way those run isolated-per-user on our server is the **catalog** path
  (a prebuilt docker image, provisioned per user, reached by URL) — which is
  exactly why playwright/marionette already exist as catalog YAMLs.
- **New users start with zero MCPs.** Catalog MCPs default to OFF
  (`global_mcps_screen.dart` header: "PRD §3.1 Default to OFF"). A fresh user
  has to discover and toggle each one. We want them productive immediately.
- **No way to bring your dotfiles.** The user's Claude (`~/.claude.json`,
  `~/.claude/CLAUDE.md`) and Cursor (`~/.cursor/mcp.json`, `~/.cursor/rules/`)
  global config can't be imported from the phone. A half-built
  `agent_config_import` exists but only reads a repo already cloned into the
  sandbox; there's no paste/upload path.

## 3. Current state (verified) — what already exists vs. what's new

### 3.1 Two distinct MCP subsystems (do not merge them)

| | **"My MCP servers"** (user-added) | **"Recommended MCPs"** (catalog) |
|---|---|---|
| Flutter screen | `mcp_global_screen.dart` (4-field form) | `global_mcps_screen.dart` (Install/Uninstall toggles) |
| Stored at | `agent_settings.mcp_config.servers` as `{name,command,args,env}` | same map, but written by the **server** as `{url:"http://oh-mcp-<name>:<port>", headers:{X-User-Id:...}}` |
| Runs where | stdio process **inside** the user's sandbox container | a **dedicated docker container per user**, on the `oh-mcp` bridge |
| Provisioned by | the user (typed) | the server reconciler (`mcp_catalog/reconciler.py`) |
| Opt-in API | `POST /api/v1/settings` (whole-list re-POST) | `POST/DELETE /api/users/me/mcp_opt_ins/{name}` |

### 3.2 Key existing building blocks we will reuse (not rebuild)

- **Opt-in/opt-out/restore engine** — `mcp_opt_ins/router.py` already does the
  full per-user flock-guarded read-modify-write, the 7-day restore window, the
  reconciler enqueue, and the admin state view (`/api/admin/mcp_state.json`).
  Our "default ON" work piggybacks on this, NOT a new code path.
- **`mcp_config.servers` already supports `url`-shaped entries** — the catalog
  opt-in writes `{url, headers}` entries today. So the data model can already
  carry remote MCPs; only the Flutter form is stdio-locked.
- **`agent_config_import/core.py` + `router.py`** — already parses
  `.cursor/mcp.json`, `.cursor/rules/*.md`, `.claude/CLAUDE.md`, `AGENTS.md`,
  `.openhands/microagents/*.md` and imports (dedup-by-name, never overwrite)
  into the user's namespace. Today it requires a repo path under `/workspace`.
- **Rules editor** — `rules_global_screen.dart` + `user_skills_service.dart`
  already CRUD user-global microagents (`~/.openhands/users/<id>/microagents/`)
  via `GET/PUT/DELETE /api/v1/user-skills`.

### 3.3 The decisions driving this PRD (from the 2026-05-29 product convo)

- **D1 — Add-MCP becomes transport-first ("smart single flow"):** tab 1 Remote
  (URL), tab 2 Command (stdio, advanced), plus Paste JSON.
- **D2 — Block non-portable stdio adds.** Only URL/remote + catalog MCPs may be
  added by users. Local-binary stdio entries (Mac paths, localhost, known local
  npx servers) are refused with a redirect to the catalog or the request form.
- **D3 — Five catalog MCPs default-ON for new users; dbmcp default-OFF.**
  sentinel, obsidian, mempalace, playwright, marionette are auto-opted-in with
  bundled rules attached; dbmcp is opt-in only. Bundled rules attach/detach in
  lock-step with the opt-in toggle (smart bidirectional lifecycle, §5.3.1).
- **D4 — Add a "Request an MCP" feature** that writes to a DB table the admin
  reviews (capture enough to find + add it as a future global MCP).
- **D5 — Keep self-serve URL MCPs** so users can point the app at their own
  self-hosted MCP servers (just like Claude).
- **D6 — Import works from BOTH paste/upload AND a connected repo.**
- **D7 — Everything must stay per-user isolated and be expandable** to N future
  global MCPs without per-MCP bespoke code.

## 4. Add-MCP redesign (transport-first, block non-portable)

### 4.1 The new "Add MCP server" flow

Replace `_McpEditorPage`'s flat 4-field form with a **transport picker at the
top**, then transport-specific fields. Three modes, in this order:

**Mode A — Remote (URL)** *(default tab — the Claude-style simple case)*
- Fields: **Name** (`^[A-Za-z0-9_\-]+$`), **Server URL** (https required),
  **API key** (optional, stored as a header/`api_key`).
- Sub-toggle: transport = `SHTTP` (default, modern) or `SSE` (legacy). Most
  users never touch this; default to SHTTP.
- Writes to `mcp_config` as a remote entry (see 4.3). This is the ONLY mode a
  typical user needs, and it covers self-hosted MCPs (D5).

**Mode B — Command (stdio)** *(behind an "Advanced" expander)*
- Fields: the existing **Command / Args / Env** (+ Name).
- Gated by the portability validator (4.2) — non-portable commands are blocked.

**Mode C — Paste JSON** *(advanced; Cursor/Claude parity)*
- A single monospace textarea accepting the standard
  `{"mcpServers": {"<name>": {...}}}` shape (identical across Claude
  `~/.claude.json` and Cursor `~/.cursor/mcp.json`). Also accept OpenHands'
  native `{"sse_servers":[...],"shttp_servers":[...],"stdio_servers":[...]}`
  shape. On parse, each entry is run through the same transport detection +
  portability validator; portable entries are previewed for confirm, blocked
  entries are listed with the reason + a "Request this MCP" CTA.
- This same parser is shared with the Import feature (§7) — one code path.

### 4.2 Portability validator (the "block non-portable" gate, D2)

A pure function `classifyMcpEntry(entry) -> {transport, portable, reason}` used
by Modes B & C, by Paste JSON, and by Import. Mirrors and extends the existing
`agent_config_import.core._is_non_portable_mcp`, but here it BLOCKS (not warns):

Non-portable (REFUSE to add) when transport is stdio AND any of:
- `command` is an absolute host path (`/Users/`, `/home/`, `C:\`, `C:/`).
- `command`/`args` reference a local FS path or `localhost`/`127.0.0.1`.
- `command` is a known local-only launcher with no in-sandbox binary
  (heuristic list: `npx @playwright/mcp`, `marionette_mcp`, anything `dart run`,
  `flutter`, etc. — maintained as a small denylist, not exhaustive).

When blocked, the UI shows:
> "This looks like a tool that runs on your own machine. PocketHands runs each
> user's tools in an isolated container on the server, so local tools can't be
> added directly. If there's a server-side version (e.g. Playwright, Marionette
> are available under **Recommended MCPs**), enable it there. Otherwise, tap
> **Request this MCP** and we'll look at adding it for everyone."

Portable (ALLOWED): any `url`-based remote (SSE/SHTTP), and stdio entries whose
command is a self-contained package runner with no host-path/localhost refs
(e.g. `uvx mcp-server-fetch`) — these CAN run in the sandbox. (Conservative:
when unsure, treat stdio as non-portable and offer the request flow.)

### 4.3 Data shape written to settings

User-added remote MCPs join the SAME `mcp_config.servers` map the catalog uses,
so the runtime treats them uniformly:
```jsonc
// Remote (Mode A / portable Paste-JSON URL entry)
"servers": {
  "my-self-hosted": { "url": "https://mcp.example.com/shttp", "headers": { "Authorization": "Bearer ..." } }
}
// stdio (Mode B / portable Paste-JSON stdio entry) — unchanged shape
"servers": {
  "fetch": { "command": "uvx", "args": ["mcp-server-fetch"], "env": {} }
}
```
NOTE: a user-added remote does NOT get an `X-User-Id` header injected (that's a
catalog-isolation concern); for a user's own self-hosted server, isolation is
the user's responsibility — documented in the UI. The entry is still stored in
**that user's** settings file only, so cross-user leakage is impossible.

### 4.4 Backend

A small new endpoint (or extend the existing settings POST) to validate a single
user-added entry server-side with the same `classifyMcpEntry` logic (never trust
the client) before it lands in `mcp_config.servers`. Reject blocked entries with
422 + the reason string. Keep the existing whole-list re-POST as the persistence
mechanism (no schema migration needed — `servers` already supports `url`).

## 5. Default global MCPs ON + bundled rules (D3)

### 5.1 Behaviour change: default-ON, not default-OFF

Today new users start with every catalog MCP OFF. We flip this so a new user is
**auto-opted-into the five general-purpose MCPs** (sentinel, obsidian, mempalace,
playwright, marionette) on first sign-in, with each one's bundled rules attached,
and can disable any from the existing "Recommended MCPs" toggle screen.

**dbmcp is the exception — it is default-OFF (opt-in only).** It's a Windows /
SQL-Server / SSMS-style tool that most users won't touch, and it's inert until
the user connects a database. Forcing its usage rule on every user would tell
the agent to reach for a tool that isn't configured. See §5.1.1.

CAUTION — this interacts with cost/capacity. marionette is "~2 GB emulator" and
playwright "~250 MB" per user (per `kGlobalMcpCatalog` copy). Auto-provisioning
the five for every user multiplies server footprint. Two sub-options, pick at
implementation time with the admin:
- **5.1a (recommended): default-ON but lazy-provision.** The opt-in row is
  written (status reflects intent + bundled rules attach immediately), but the
  heavy container is only spun up on first actual use, or for the cheap MCPs
  immediately and the heavy ones (marionette, playwright, dbmcp) marked
  "enabled — starts on first use". Keeps the UX of "everything's already on"
  without paying 2 GB × N users up front.
- **5.1b: default-ON, eager-provision.** Simpler, but every new user costs the
  full footprint. Only viable while the user count is tiny (the current
  `joseph-lewis`-only gate). Revisit before opening `OPENHANDS_ALLOWED_GITHUB_LOGINS`.

#### 5.1.1 dbmcp = default-OFF (opt-in)

dbmcp is NOT in the default-ON set. It's left OFF for new users and only turns
on when the user explicitly enables it from "Recommended MCPs" (and then adds a
database via the existing `add_dbmcp_project` flow). Rationale:
- It has no value without a connected SQL Server DB (it provisions per-project,
  not per-user) — most users will never use it.
- Default-ON would attach its usage rule, telling the agent to use a DB tool
  that has no database configured — exactly the "rules telling them to use
  something we don't need" problem the §5.3 lifecycle is designed to avoid.

Because the §5.3 attach/detach lifecycle is fully bidirectional, dbmcp's rule is
simply absent until the user opts in, and attaches at that moment — no special
casing needed beyond leaving it out of `OH_DEFAULT_MCP_OPT_INS`.

### 5.2 First-sign-in seeding

On first settings-file creation (Part 1 already creates the file on first
sign-in), seed `agent_settings.mcp_opt_ins` with the default set. Implement as a
**server-side default list** (env-overridable, e.g.
`OH_DEFAULT_MCP_OPT_INS=sentinel,obsidian,mempalace,playwright,marionette` —
note dbmcp is deliberately ABSENT, §5.1.1) read by the same opt-in engine — NOT
a client decision — so the default is authoritative and expandable (D7). Adding
or removing a name from this env var is the ONLY change needed to alter the
default set; no MCP is special-cased. Each seeded opt-in runs the normal
`_do_opt_in` path (writes the server entry, history row, enqueues the
reconciler job per 5.1a/b), so there's exactly one provisioning code path.

### 5.3 Bundled rules per MCP (auto-attach + auto-detach)

Each catalog MCP gets a **bundled microagent** (rule) describing how to use it —
analogous to the user's existing Sentinel / knowledge / e2e rules. These live in
the repo so they're versioned and fleet-wide:
```
pockethands/mcp-catalog/rules/<name>.md      # NEW: one bundled rule per MCP
```
The catalog YAML gains an optional field pointing at it:
```yaml
# pockethands/mcp-catalog/<name>.yml
bundled_rules:
  - rules/sentinel.md
```
#### 5.3.1 Smart bidirectional lifecycle (CORE REQUIREMENT)

A bundled rule's lifecycle is **strictly coupled to its MCP's opt-in state**, so
the agent is never told to use a tool the user doesn't have enabled. The opt-in
engine (`_do_opt_in` / `_do_opt_out` / `_do_restore` in `mcp_opt_ins/router.py`)
is the single place this happens — every state transition attaches or detaches
the rule **atomically with the opt-in toggle**, under the same per-user flock:

| Transition | MCP state | Bundled rule action |
|---|---|---|
| Opt-IN (toggle ON, default seed, or restore) | active/provisioning | **Attach** each `bundled_rules/<name>.md` into the user's microagents as `mcp-<name>-<stem>.md` |
| Opt-OUT (toggle OFF) | off | **Detach** only the files THIS MCP attached (tracked in `mcp_opt_ins[*].bundled_rules`) |
| Restore (within 7 days) | active | **Re-attach** the same files |
| Already opted-in / already opted-out | unchanged | **No-op** (idempotent — never duplicate, never double-delete) |

Result: opting OUT of, say, marionette removes the "how to use marionette"
rule the same instant the tool is disabled — so the agent stops being told to
reach for it. Opting back IN restores it. dbmcp's rule therefore simply never
exists until the user opts in (§5.1.1).

#### 5.3.2 Safety rules for attach/detach
- **Namespace to avoid clobbering:** attach as `mcp-<name>-<stem>.md` so a
  bundled rule can never overwrite a user's own hand-written rule of the same
  stem.
- **Detach is surgical:** ONLY remove files recorded in this MCP's
  `mcp_opt_ins[*].bundled_rules` list. NEVER touch the user's own microagents,
  and NEVER touch another MCP's bundled rules.
- **Track exactly what was attached:** record the attached filenames on the
  opt-in entry so detach is precise even if the catalog's `bundled_rules` list
  later changes.
- **Idempotent + never-overwrite:** re-opting-in does not duplicate; if a user
  edited an attached bundled rule, keep their edit on re-attach (same
  never-overwrite rule as `agent_config_import`). On detach, a user-edited
  bundled rule is still removed (it was ours to manage) — but log it.
- **Failure isolation:** a rule-attach failure must NOT fail the opt-in (the MCP
  still provisions); log + surface a warning. A detach failure must NOT block
  opt-out. Rules are best-effort relative to the container lifecycle.

### 5.4 UI

"Recommended MCPs" screen (`global_mcps_screen.dart`) is largely unchanged — it
already renders toggles + status dots. Changes:
- New users see the five general-purpose MCPs **ON** and **dbmcp OFF**
  (reflecting the seeded opt-ins).
- Each row gets a small "Includes usage rules" affordance so the user knows
  enabling/disabling also attaches/detaches the bundled rule. (Reinforces the
  §5.3.1 coupling visually — the rule comes and goes with the toggle.)
- The header copy changes from "Default to OFF" framing to "These are on by
  default — turn off any you don't need."

## 6. Request-an-MCP feature (D4)

When a user hits the non-portable block (§4.2), or just wants something not in
the catalog, they can submit a request. The admin (you) reviews requests and
decides whether to promote them into a fleet-wide global MCP (the existing
catalog YAML + reconciler path), which is how every current global MCP got there.

### 6.1 Flutter UI

A "Request a global MCP" form, reachable from:
- the non-portable block dialog ("Request this MCP" — pre-fills from the entry
  they tried to add), and
- a button on the "Recommended MCPs" screen ("Don't see what you need? Request
  an MCP").

Fields (keep it light — enough for you to find + add it):
- **MCP name / tool** (required) — e.g. "Linear", "Figma", "Stripe".
- **Where it lives / how to install** (required, free text) — npm package, repo
  URL, docs URL, or "it's my own server at https://…".
- **Transport** (optional radio): Remote URL / stdio command / not sure.
- **Why you want it** (optional free text).
- Auto-captured: requesting `user_safe_id`, timestamp, and (if launched from the
  block dialog) the raw entry JSON they tried to add.

### 6.2 Backend — new table + endpoints

New table `mcp_requests` (lives in the server's existing data store — match the
storage pattern used by `billing`/`sentinel_sync` models under
`.pockethands-patches/v0/openhands/server/`):

| column | type | notes |
|---|---|---|
| `id` | uuid / autoincrement | PK |
| `user_safe_id` | text | who requested (sanitized identity) |
| `mcp_name` | text | free-text name/tool |
| `source_info` | text | install/repo/docs/URL the admin needs to find it |
| `transport_hint` | text nullable | `remote` / `stdio` / `unknown` |
| `reason` | text nullable | why they want it |
| `raw_entry_json` | text nullable | the blocked entry, if from §4.2 |
| `status` | text | `new` / `reviewing` / `accepted` / `rejected` (admin-set) |
| `created_at` | timestamptz | |
| `reviewed_at` | timestamptz nullable | |
| `admin_note` | text nullable | your triage note |

Endpoints (new router `mcp_requests/router.py`, mounted in `app.py`):
- `POST /api/users/me/mcp_requests` — authenticated user submits a request
  (rate-limited, e.g. ≤10/day/user). Validates + inserts a `new` row.
- `GET /api/admin/mcp_requests` — **admin-gated** (reuse the
  `OH_ADMIN_USER_SAFE_IDS` allowlist already used by `admin_mcp_state`), lists
  requests with filters by status. This is the "table I can check" the admin
  asked for.
- `PATCH /api/admin/mcp_requests/{id}` — admin sets `status` + `admin_note`.

Isolation: a user can only see/create their OWN requests; only the admin can
list across users (same gating pattern as `/api/admin/mcp_state.json`).

### 6.3 Admin review surface (optional, low priority)

For v1, the admin can read the table via the `GET /api/admin/mcp_requests`
endpoint (curl / a tiny Flutter admin list reusing the existing admin section
that already shows `mcp_state.json`). No fancy workflow — the point is a durable
queue you can scan. Promoting a request to a real global MCP remains the manual
catalog-YAML + reconciler-reload flow (AGENTS.md "MCP catalog self-provisioning").

## 7. Global config import (D6) — bring your Claude/Cursor setup

Goal: a user taps "Import my setup" and their existing global rules, skills, and
PORTABLE MCPs land in their PocketHands namespace, deduped, never clobbering.
Two source modes, ONE shared importer.

### 7.1 What's importable, from where

Claude and Cursor store global config in known shapes (verified on this Mac):
- **MCPs** — Cursor `~/.cursor/mcp.json` and Claude `~/.claude.json` both use
  `{"mcpServers": {"<name>": {command|url, args, env}}}`. Run every entry
  through `classifyMcpEntry` (§4.2): portable → import into `mcp_config.servers`;
  non-portable (marionette/playwright/sentinel-local/etc.) → SKIP + list them as
  "available as a server-side Recommended MCP" or "Request it".
- **Rules / skills** — Cursor `~/.cursor/rules/*.md` + project `.cursor/rules/`,
  Claude `~/.claude/CLAUDE.md` + skills `~/.claude/skills/**/SKILL.md`,
  OpenHands `.openhands/microagents/*.md`, repo `AGENTS.md`. Imported as
  user-global microagents (dedup by filename, never overwrite — exactly what
  `agent_config_import.core` already does).

### 7.2 Mode 1 — phone-side paste/upload (NEW)

For the user who just wants to copy-paste from their machine:
- **Paste MCP JSON** — reuses the §4.1 Mode C parser. User pastes
  `~/.cursor/mcp.json` (or `~/.claude.json`'s `mcpServers` block). The app shows
  a per-entry preview: ✅ will import (portable) / ⛔ blocked (with reason +
  "Request"). User confirms; portable entries POST to the validated add path
  (§4.4).
- **Paste / upload rules** — user pastes markdown or uploads `.md` files; each
  becomes a user microagent via the existing `PUT /api/v1/user-skills/{name}`.
  CLAUDE.md / AGENTS.md paste is folded into a single "imported-global-prompt"
  rule (or `global_system_prompt` once that field ships — see core.py §3 note).
- No repo clone, no sandbox involved — pure settings/microagent writes to the
  caller's namespace. Fully isolated by construction.

### 7.3 Mode 2 — from a connected repo (EXTEND existing)

Reuse `agent_config_import` (`POST /api/v1/admin/agent-config/sync` with a
`repo_path` under `/workspace`). Changes needed:
- Tighten the MCP import to the §4.2 BLOCK semantics (today core.py imports
  non-portable MCPs anyway with a warning — change to skip+report so dead
  entries never land). This is the one behavioural change to existing code.
- Surface it in Flutter: a "Sync from repo" button on the import screen that
  lets the user pick one of their connected repos; the server reads
  `.cursor/`, `.claude/`, `.openhands/`, `AGENTS.md` from the clone.
- Keep dedup-never-overwrite + the `last-sync-status` reporting that exists.

### 7.4 Import results UI

Both modes return the existing `ImportResult` shape (synced rules/skills/mcp,
skipped duplicate, skipped non-portable, warnings). Show a summary:
> "Imported 7 rules, 3 MCP servers. Skipped 2 (already present). 3 local tools
> can't run on the server — [enable Recommended MCPs] or [Request them]."

### 7.5 Shared importer contract

Factor the parse+classify+dedup logic so paste (7.2) and repo (7.3) share it:
- `parse_mcp_json(text|dict) -> list[entry]`
- `classify(entry) -> {transport, portable, reason}` (§4.2, server-authoritative)
- `import_into_user_namespace(user_id, entries, microagents, prompts, dry_run)`
  → returns `ImportResult`. core.py's `import_agent_config_from_repo` becomes a
  thin caller of this (read-from-repo → shared importer).

## 8. Per-user isolation review (non-negotiable — AGENTS.md rule #3)

Confirming every new surface preserves isolation:

- **Default opt-ins (§5):** seeded via the existing `_do_opt_in` engine, which
  is flock-guarded and writes ONLY to `<user_safe_id>.json`. Each catalog MCP is
  category-C (one container per opt-in user, enforced by
  `test_all_mcps_are_category_c.py`) reached by `X-User-Id`-headered URL. No
  shared container → no cross-user data path. ✅
- **Bundled rules (§5.3):** copied into the user's own
  `~/.openhands/users/<id>/microagents/` only. ✅
- **User-added remote MCPs (§4):** stored only in the caller's settings; no
  `X-User-Id` injection because it's the user's own server — but it can never
  appear in another user's settings. Document that self-hosted MCP isolation is
  the user's responsibility. ✅
- **Request-an-MCP (§6):** users see only their own rows; admin-only cross-user
  list reuses the proven `OH_ADMIN_USER_SAFE_IDS` gate. `raw_entry_json` may
  contain a user's tokens — store it, but the admin list response should redact
  obvious secret-looking values (Bearer/api_key/token) before returning. ⚠️ note
  for implementation.
- **Import (§7):** writes only to the caller's namespace. Repo-mode `repo_path`
  stays restricted to `/workspace`/`/tmp/sandbox` (existing guard). Non-portable
  MCPs are skipped, so an imported entry can never reference another user's
  resource. ✅

Add an isolation regression test mirroring the existing
`test_background_reconciler_two_users.py`: two users, one imports + opts into all
six + adds a self-hosted remote; assert neither user's settings/microagents/
request rows ever contain the other's data.

## 9. Expandability (D7) — adding the Nth global MCP later

The design must let you add a 7th, 8th… global MCP (e.g. a promoted request)
with NO bespoke per-MCP code:
- New global MCP = new `pockethands/mcp-catalog/<name>.yml` (+ optional
  `rules/<name>.md` + `builds/<name>/Dockerfile`) → commit → reload. The opt-in
  engine, bundled-rule attach, admin state view, and default-ON list all read
  the catalog generically (they already iterate `*.yml`).
- To make a new MCP default-ON, add its name to `OH_DEFAULT_MCP_OPT_INS` (env,
  no code change). The Flutter `kGlobalMcpCatalog` mirror should ideally be
  **fetched from the catalog** rather than hardcoded — a stretch goal; until
  then, adding a row there is the one Flutter edit per new global MCP.
- Promoted requests (§6) flow straight into this path: triage row → write YAML →
  reload → optionally add to default list.

## 10. Rollout, scope, and test plan

### 10.1 Suggested build order (each shippable independently)
1. **§4 Add-MCP redesign** (Flutter transport picker + Paste JSON + shared
   `classifyMcpEntry`; backend validate-on-add). Highest user-visible win.
2. **§7.2 paste import** (reuses §4's parser — cheap once §4 lands).
3. **§6 Request-an-MCP** (new table + 3 endpoints + light Flutter form).
4. **§5 default-ON + bundled rules** (touches provisioning + capacity — do with
   admin sign-off on 5.1a vs 5.1b given the marionette 2 GB footprint).
5. **§7.3 repo-import tightening** (small change to existing core.py).

### 10.2 Test plan (mirrors existing `.pockethands-patches/v0/tests/` patterns)
- Unit: `classifyMcpEntry` truth table (remote ok, stdio-local blocked,
  uvx-package allowed, localhost blocked, Windows path blocked).
- Unit: Paste-JSON parser accepts both Cursor `mcpServers` and OpenHands
  `*_servers` shapes; rejects malformed JSON gracefully.
- Backend: validate-on-add returns 422 for blocked entries; settings round-trip
  keeps sibling keys intact (extend `test_agent_settings_part2.py`).
- Backend: default-opt-in seeding on first sign-in writes the five default MCPs
  (NOT dbmcp), idempotent on re-sign-in, never duplicates.
- Backend: bundled-rule lifecycle (§5.3.1) — opt-IN attaches `mcp-<name>-*.md`;
  opt-OUT detaches ONLY this MCP's rules and leaves the user's own + other MCPs'
  rules untouched; restore re-attaches; double-toggle is a no-op; a user-edited
  bundled rule survives re-attach but is removed on detach; attach/detach
  failures don't fail the opt-in/opt-out.
- Backend: `mcp_requests` CRUD + admin gating (401 anon, 403 non-admin, 200
  admin) + secret redaction in admin list.
- Backend: import dedup-never-overwrite; non-portable skipped+reported.
- Isolation: the two-user regression test in §8.
- Flutter widget: transport picker switches field sets; block dialog shows
  "Request this MCP"; import results summary renders counts.

### 10.3 Out of scope (explicitly)
- Auto-promoting requests into the catalog (stays manual).
- OAuth-based MCP auth flows (OpenHands supports `auth=oauth`; defer).
- Fetching `kGlobalMcpCatalog` from the server (stretch goal noted in §9).
- `global_system_prompt` folding for CLAUDE.md/AGENTS.md if that field
  (sibling plan T-E2) hasn't shipped — fall back to a single imported rule.

## 11. Open questions for the admin
1. §5.1a (lazy-provision) vs §5.1b (eager) given marionette's 2 GB/user — which?
2. Should dbmcp be in the default-ON set even though it's inert without a DB?
3. Per-user opt-in rate limit is 10 (MAX_OPT_INS). Six defaults + headroom is
   fine, but if we grow the catalog past ~8 globals, the default seeding will
   bump the limit — raise `MAX_OPT_INS` or exempt defaults from it?
4. Where exactly does `mcp_requests` persist? (New SQLite/JSON store matching
   billing's pattern, or a real DB table if one exists server-side?)
