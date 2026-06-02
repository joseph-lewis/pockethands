# GOCODE_NOTIFY_ENHANCEMENT — Auto-Push-on-Stop, Two-Way Settings Sync & a Sleek Notify Settings Surface

> Extend the existing **GoCode Notify** product (the free phone-notification
> bridge for Cursor / Claude Code / OpenCode / Ralph-Homer loops) with three
> tightly-related capabilities:
>
> 1. **Auto-push-to-git after every prompt finishes** — an opt-in stop-hook
>    behaviour that `git add` + `git commit` (with an **AI-generated** commit
>    message describing what just changed) + `git push` to a user-chosen
>    branch, on BOTH the dev machine (Cursor/Claude stop hook) AND server-side
>    sandbox conversations driven from the phone app.
> 2. **Two-way settings sync** — change a Notify setting from the phone app OR
>    from the dev machine (CLI / MCP), and it propagates to the server and to
>    every other linked machine + device. One source of truth (server), many
>    editors.
> 3. **A first-class, sleek Notify settings surface in the app** — Notify is a
>    core feature of the GoCode brand now, so it must be easy to find (not
>    buried), pleasant to use, and cover the settings that matter without
>    overwhelming the user.
>
> Strategic purpose: deepen the free utility that markets the paid GoCode app.
> Auto-push-with-AI-commit-messages is a genuinely sticky, share-worthy feature;
> the polished settings surface is what converts a one-line install into a
> retained user.

---

## 0. Context the implementing agent MUST read first

This PRD is written to be executed by a **fresh-context Ralph iteration** that
has never seen the conversation that produced it. Everything you need is here.
Read §0.1–§0.6 fully before writing any code.

### 0.1 What already exists (do NOT rebuild it)

GoCode Notify is **already shipped and substantial.** The base product PRD is
`docs/GOCODE_NOTIFY_MCP_PRD_2026-05-31.md` — read it for the full architecture.
The pieces you are EXTENDING:

| Layer | Path | Language |
|---|---|---|
| CLI + MCP server (`@gocode/notify`) | `tools/gocode-notify/src/` | Node / TypeScript (ESM, zero runtime deps except `@modelcontextprotocol/sdk`) |
| Server pairing + send + key mgmt | `.pockethands-patches/v0/openhands/server/push/notify_routes.py` | Python (FastAPI) |
| Server DB models | `.pockethands-patches/v0/openhands/server/push/models.py` | Python (SQLAlchemy → `~/.openhands/push.db`) |
| FCM fan-out | `.pockethands-patches/v0/openhands/server/push/dispatcher.py` | Python |
| Flutter pairing UI | `pockethands/lib/features/settings/connect_agent/` | Dart |
| Flutter app settings sync | `pockethands/lib/features/settings/system_prompt/settings_service.dart` | Dart |

Key facts about the existing code you MUST honour:

- **The CLI funnels EVERY trigger through one `send()`** (`tools/gocode-notify/src/send.ts`)
  → `POST /api/v1/notify/send`, authenticated by a scoped `gck_…` Bearer key
  resolved server-side to the bound `user_id`. **A client NEVER supplies a
  user_id** (`extra="forbid"` on every schema — per-user isolation, base PRD §0.4).
- **Stop hooks are written by the installer** into `~/.cursor/hooks.json`
  (`cursor.ts`, `CURSOR_STOP_COMMAND`) and `~/.claude/settings.json`
  (`claude.ts`, `CLAUDE_HOOK_COMMANDS`). They shell out to
  `gocode-notify send … || true` — the `|| true` guarantees a slow/failed
  push can NEVER block the agent's turn (base PRD §4.4).
- **Local config lives in `~/.gocode/`** (`creds.ts`): `credentials` (secret,
  chmod 600 — `{api_key, server, user_id, label}`) and `config.json`
  (non-secret prefs, round-trips unknown keys).
- **Notification behaviour is currently hard-wired.** There are NO settings
  for thresholds, per-kind toggles, quiet hours, or git. The only "gate" today
  is a 30s server-side dedupe window. Everything in this PRD is net-new
  settings + one net-new client behaviour (git push).
- **There is currently NO notify-settings GUI/TUI/API.** Users re-run
  `setup`/`login` to pair, and revoke from the app. This PRD adds the settings
  surface + sync.
- **Server settings sync uses `agent_settings_diff`.** The app reads
  `GET /api/v1/settings` and writes `POST /api/v1/settings` with body
  `{"agent_settings_diff": {"<field>": <value>}}` (a partial deep-merge,
  per-user, keyed by GitHub `user_id`). This is the pattern `memory_enabled`,
  `default_ralph_runner_profile`, `oracle_escalation_mode` all use — see
  `settings_service.dart` `updateField()`. **Notify settings will live in a
  dedicated server store (NOT `agent_settings`) — see §3 for why.**

### 0.2 Hard repo rules (from AGENTS.md — non-negotiable)

- **Never edit backend Python files in the live tree on the Mac.** All server
  changes are **overlay patches** under `.pockethands-patches/v0/…`, applied
  WSL-side per the deploy runbook rebuild flow. The Mac repo holds Flutter +
  TypeScript CLI + patch overlays only.
- **Never commit secrets.** No service-account JSON, `.env`, `*.key`, tokens.
- **Per-user isolation is non-negotiable.** A user's API key/JWT may only ever
  read/write/send to that user's own data. Enforce server-side from the
  key→user (or JWT→user) binding; never trust a client-supplied user id.
- **The CLI stays zero-dependency** (Node built-ins + `@modelcontextprotocol/sdk`
  only). No new npm deps. Git is invoked via `child_process` (built-in);
  no `simple-git`, no `isomorphic-git`.
- **Commit before walking away** — every Ralph iter auto-commits.

### 0.3 The two distinct "auto-push" surfaces (read this or you'll build the wrong thing)

There are TWO completely separate git contexts, and this PRD covers BOTH
(the human chose "both"):

| Surface | Where git lives | Trigger | Who runs `git push` |
|---|---|---|---|
| **(P1) Dev-machine push** | The local repo Cursor/Claude is editing on the user's computer | The Cursor `stop` / Claude `Stop` hook | `gocode-notify` CLI (Node, on the dev machine) |
| **(P2) Sandbox push** | The per-user server-side OpenHands sandbox repo (when the user drives an agent from the **phone app**) | The end of a server-side conversation turn | The server (Python), inside the user's JWT-isolated sandbox |

They share the SAME user-facing settings (enable/disable, target branch,
branch-guard, AI-commit-message preference) but have **different execution
engines**. Build P1 in the TypeScript CLI and P2 in the server overlay; both
read the same per-user Notify settings from the server (§3).

### 0.4 Why the AI commit message is generated locally (P1) — "for free"

The user wants AI-written commit messages "for free" (no extra paid API call).
The cheap, correct answer for **P1 (dev machine)** is to **reuse the coding
agent's own credentials/model that are already configured on that machine**:

- Cursor and Claude Code both have a configured model + creds locally. The
  stop hook fires AFTER the agent has finished — we can ask the *same* runtime
  (or its CLI) to summarise the staged diff into a commit message, OR shell to
  a small local model if the user has one.
- This is "free" because it reuses creds the user already pays for; GoCode
  spends nothing.
- **Deterministic fallback is MANDATORY.** If no local model/creds are
  resolvable, OR the summary call times out (hard 8s cap), fall back to a
  structured deterministic message built from `git diff --stat` +
  changed-file list + branch + agent source. The push must NEVER block or
  fail because the AI summary was unavailable. See §2.3 for the exact
  resolution chain and fallback template.

For **P2 (server sandbox)** the server already has the user's **active LLM
profile** — use it directly to summarise the sandbox diff (the user is already
paying for that model). Same deterministic fallback applies.

### 0.5 Safety posture (the human chose the conservative defaults)

Auto-push is destructive-ish (it pushes code automatically). Therefore:

- **OFF by default.** Auto-push is opt-in, per the human's choice. A freshly
  paired machine does NOT auto-push until the user enables it.
- **Explicit first-time confirmation.** The first time auto-push is enabled
  (from app or CLI), the user sees a clear confirmation explaining what it
  does, that it pushes after every turn, and the target branch.
- **Branch guard (default ON).** Even when auto-push is enabled, NEVER
  auto-push to `main`/`master` unless the user has *separately* toggled
  "allow auto-push to protected branches". The default target is the current
  feature/dev branch; pushing to a protected branch requires an explicit
  second opt-in. This protects users from auto-shipping to production.
- **No force-push, ever.** Auto-push is a plain `git push` (fast-forward).
  If the push is rejected (non-FF, e.g. remote moved), DO NOT force — log it,
  send an `error`-kind notification ("auto-push failed: needs manual pull"),
  and stop. Never `git push --force` under any circumstance.
- **Never block the agent.** All git work in P1 is wrapped so a failure or
  timeout exits 0 (same contract as `send`). A failed push must never wedge
  Cursor/Claude.

### 0.6 Decisions locked by the human (do not relitigate)

| # | Decision | Choice |
|---|---|---|
| D1 | Auto-push surface | **Both** P1 (dev-machine stop hook) AND P2 (server sandbox) |
| D2 | AI commit message generation | **Reuse the local agent/LLM creds already on the machine** (P1); server uses the **active LLM profile** (P2); deterministic fallback mandatory both ways |
| D3 | Branch indicator location | **Chat-screen app bar** — a branch chip/icon, always visible, tap → branch picker bottom sheet |
| D4 | Auto-push default | **OFF, explicit opt-in, first-time confirmation** + branch guard (D-extra) |
| D5 | Extra settings to build | **Quiet hours**, **per-kind toggles**, **min-duration threshold**, **prominent test-push + health**, **rename/manage machines inline**, **per-project/per-repo overrides** |

---

## 1. End-to-end architecture (after this PRD lands)

```
┌──────────────── USER'S DEV MACHINE (P1) ────────────────┐
│ Cursor / Claude Code / OpenCode                          │
│   stop hook → gocode-notify send …                       │
│                 │                                        │
│                 ├─(NEW) if auto-push ON for this repo:    │
│                 │     gocode-notify push-on-stop          │
│                 │       → git add -A                      │
│                 │       → AI commit msg (local model)     │
│                 │         or deterministic fallback       │
│                 │       → git commit                      │
│                 │       → git push <branch> (FF only)     │
│                 │       → send(kind=finished, body=msg)   │
│                 │                                        │
│   reads ~/.gocode/{credentials,config.json}              │
│   (NEW) gocode-notify config get|set  ⇄  server          │
└──────────────────────────────┬───────────────────────────┘
                                │ HTTPS (gck_ key)
   ┌────────────────────────────┘
   ▼
GoCode server (oh.jeltechsolutions.com)
  (EXISTING) POST /api/v1/notify/{pair/start,pair/claim,send}
  (EXISTING) GET/DELETE /api/v1/notify/keys
  (NEW)  GET  /api/v1/notify/settings           ← read merged settings (CLI: gck key; app: JWT)
  (NEW)  PUT  /api/v1/notify/settings           ← write settings (CLI or app)
  (NEW)  GET  /api/v1/notify/settings/projects  ← per-project overrides
  (NEW)  PUT  /api/v1/notify/settings/projects/{repo_key}
  (NEW)  notify_settings table  (per-user, source of truth)
  (NEW)  PATCH /api/v1/notify/keys/{id}         ← rename a machine label
  └─ P2: end-of-sandbox-turn hook reads notify_settings,
         does the same git flow inside the user's sandbox.
                                │ FCM
                                ▼
                          📱 GoCode app
   (NEW) Notify settings screen — reads/writes the SAME /notify/settings
   (NEW) chat app-bar branch chip — reads/writes target branch
```

The **server `notify_settings` table is the single source of truth.** The app
edits it over JWT; the CLI edits it over the `gck_` key; both read the merged
result. Other linked machines pick up changes on their next `send` (which
piggy-backs a settings refresh) or via an explicit `gocode-notify config pull`.

---

## 2. P1 — Dev-machine auto-push (TypeScript CLI)

### 2.1 New CLI command: `gocode-notify push-on-stop`

Add a new subcommand to `tools/gocode-notify/src/cli.ts` `COMMANDS` and a new
module `tools/gocode-notify/src/push.ts`. Signature:

```
gocode-notify push-on-stop [--source cursor|claude_code|opencode]
                           [--cwd <dir>]        # repo root; defaults to $PWD
                           [--dry-run]          # print what it WOULD do, no git writes
                           [--server URL]
                           [--agent-driven]
```

Behaviour (ALL steps best-effort, ALWAYS exit 0 — never block the turn):

1. **Resolve settings.** Read merged Notify settings for this repo (§3):
   `GET /api/v1/notify/settings` keyed by the `gck_` key, plus any
   per-project override for this repo's `repo_key` (see §2.5). Cache the
   result in `~/.gocode/config.json` under `notify_settings` with a short TTL
   (default 60s) so the hot path doesn't always round-trip the network; if the
   network is down, use the cached copy; if no cache, treat auto-push as OFF
   (fail-safe).
2. **Gate.** If `auto_push.enabled !== true` for this repo → exit 0 (no-op).
3. **Verify git repo.** `git rev-parse --is-inside-work-tree`. If not a repo,
   or git missing → log + exit 0.
4. **Determine branch** (§2.4). Apply the branch guard (§0.5): if the resolved
   branch is protected and `allow_protected !== true` → log "skipped: protected
   branch", send NO push, exit 0.
5. **Stage.** `git add -A`. If nothing staged (clean tree) → exit 0 (nothing
   to commit; do not send a spurious notification).
6. **Compose commit message** (§2.3).
7. **Commit.** `git commit -m "<msg>"` (no `--amend`, no hooks bypass unless
   the user set `skip_git_hooks`, which defaults false).
8. **Push.** `git push <remote> <branch>` (FF only — never `--force`). On
   non-FF rejection → send `kind=error` body "auto-push rejected (remote moved);
   pull + retry", exit 0.
9. **Notify.** On success, `send({kind: "finished", title, body, source,
   project, dedupe_key})` where `body` includes the commit summary + branch +
   short SHA. Reuse the existing `send()` path so dedupe/outbox/logging all
   apply unchanged.

### 2.2 Wiring the hook (do NOT double-fire notifications)

The hook today is `gocode-notify send --kind finished …`. We must NOT end up
sending two pushes (one from `send`, one from `push-on-stop`). The rule:

- When auto-push is **enabled for the repo**, `push-on-stop` OWNS the
  end-of-turn notification (it sends after the commit, with the commit summary
  in the body). The plain `send` hook must be suppressed for that turn.
- When auto-push is **disabled**, the plain `send` hook fires as it does today.

Implementation: change the installed hook command (`cursor.ts`
`CURSOR_STOP_COMMAND`, `claude.ts` `CLAUDE_HOOK_COMMANDS` Stop entry) to call a
single dispatcher that decides:

```sh
gocode-notify on-stop --source cursor --dedupe-key cursor-stop || true
```

New `on-stop` command logic: resolve settings → if `auto_push.enabled` for this
repo, run the `push-on-stop` flow (which sends its own notification); else run
the existing `send --kind finished` flow. This keeps it to ONE hook entry, one
notification per turn, and stays backward-compatible (existing installs upgrade
their hook on next `setup`/`--force`). Keep `send`, `test`, `push-on-stop` as
independently-callable commands for power users + tests. The `uninstall`
markers must be updated to match the new `on-stop` command string while STILL
matching the old `send --source cursor` string (so old installs uninstall
cleanly) — match by the stable `["gocode-notify", "--source cursor"]` /
`["gocode-notify", "--source claude_code"]` token pairs, which both old and new
commands contain.

### 2.3 AI commit-message generation (local, "free") + deterministic fallback

New module `tools/gocode-notify/src/commit_message.ts`. Function
`composeCommitMessage({ stagedDiff, statSummary, branch, source, settings })`.

**Resolution chain (first that works wins, 8s hard cap total):**

1. **`commit_message.mode === "deterministic"`** → skip AI entirely, use the
   template below. (User opted out of AI.)
2. **Local agent CLI summariser** (when `mode` is `ai` or `auto`): if a local
   summariser command is configured/detected, pipe it the diff and read back a
   one-line subject + optional body. Detection order:
   - `settings.commit_message.command` (explicit user-provided command, e.g.
     `"claude -p"`, `"cursor-agent --print"`, `"ollama run llama3.2"`) — run it
     with the diff on stdin and a fixed prompt prefix.
   - Auto-detect from `--source`: if `claude_code`, try `claude` on PATH; if
     `cursor`, try `cursor-agent` on PATH; else try `ollama` if present.
   - The prompt: *"Write a concise git commit message (imperative subject ≤ 72
     chars, optional 1–3 line body) describing these staged changes. Output ONLY
     the message."* Pass `git diff --staged` (truncated to a configurable byte
     cap, default 60 KB, to keep it cheap) + `git diff --staged --stat`.
3. **Deterministic fallback** (always available, used if 1/2 fail or time out):

```
<type>: <N> file(s) changed on <branch>

<stat block: up to 10 "path | +A -D" lines, then "...and M more">

Auto-committed by GoCode Notify (source: <source>).
```

where `<type>` is inferred cheaply from the changed paths (`docs:` if all under
docs/`*.md`; `test:` if all under test dirs; `chore:` for config/lockfiles;
else `feat:`). This must be deterministic and dependency-free.

**Important:** sanitise AI output — strip code fences, leading "Here is…"
preambles, and clamp the subject line length. If the AI returns empty/garbage,
use the fallback. The commit message is passed to `git commit -m` via a temp
file (`-F`) to safely handle multi-line bodies and quotes.

### 2.4 Branch resolution

The effective push branch is resolved in this order:

1. **Per-project override** for this repo's `repo_key` (§2.5), if the user set
   one in the app/CLI (`auto_push.branch`).
2. Else the **global default branch** setting (`auto_push.default_branch`), if
   set and that branch exists locally.
3. Else the **current checked-out branch** (`git rev-parse --abbrev-ref HEAD`).

Never auto-create branches. If a configured branch doesn't exist locally, fall
back to the current branch and note it in the notification body. Apply the
protected-branch guard AFTER resolution (§0.5).

### 2.5 `repo_key` — stable per-repo identity

Per-project overrides + the app's branch picker need a stable key for "this
repo" that BOTH the dev machine and the app agree on. Define:

```
repo_key = sha256( normalize(git remote get-url origin) )[:16]
```

normalised by lowercasing, stripping `.git`, and canonicalising
`git@github.com:owner/repo` ↔ `https://github.com/owner/repo` to the same
`github.com/owner/repo` form. If there is no `origin` remote, fall back to
`local:<basename of repo root>` (clearly marked as machine-local, not
syncable across machines). The CLI sends `repo_key` + a human `repo_label`
(the `owner/repo` or basename) with settings reads/writes so the app can show
a friendly per-repo list.

### 2.6 `gocode-notify config` command (CLI-side settings editor)

New subcommand so users can change settings from the terminal (the human
explicitly wants this editable from the dev machine, not only the app):

```
gocode-notify config get [--repo]                 # print merged settings (JSON or pretty)
gocode-notify config set <key> <value> [--repo]   # write one setting → server
gocode-notify config pull                          # force-refresh local cache from server
```

- `config set auto_push.enabled true` → `PUT /api/v1/notify/settings`.
- `config set auto_push.branch dev --repo` → per-project override for the
  current repo's `repo_key`.
- `config set quiet_hours "23:00-07:00"`, `config set min_duration_seconds 30`,
  `config set kinds.error false`, etc.
- Writes go to the server (source of truth) AND update the local cache so the
  next stop-hook is immediate. Validate keys against a known schema; reject
  unknown keys with a helpful error listing valid keys.
- This is the "MCP gui / terminal for settings" the human asked about: the CLI
  IS the dev-machine settings editor. (We are NOT building a separate Electron
  GUI — the CLI `config` command + the phone app together cover it.)

---

## 3. Server — Notify settings store + sync API (overlay patch, Python)

### 3.1 Why a dedicated store (not `agent_settings`)

Notify settings are edited by the **headless CLI** which authenticates with a
`gck_` push-only key, NOT a JWT. The existing `/api/v1/settings` endpoint is
JWT-only and is the agent/LLM settings surface. Mixing push-key-writable fields
into `agent_settings` would either (a) force the CLI to hold a JWT (it can't)
or (b) widen the `gck_` key's scope dangerously. So Notify settings get their
**own table + endpoints** in the push subsystem, writable by EITHER auth path,
but scoped to exactly the bound user.

### 3.2 New table: `notify_settings` (in `push/models.py`)

Add alongside the existing `device_tokens` / `pairing_codes` / `agent_api_keys`
tables (same `Base`, same `~/.openhands/push.db`, created via the existing
`init_db()` `create_all`). Columns:

```
notify_settings
  user_id            String(255)  PK   # github:<id> — one row per user (global settings)
  settings_json      Text              # the global Notify settings blob (see §3.4)
  updated_at         DateTime(tz)
  updated_by         String(32)        # 'app' | 'cli:<label>' — for "last changed from" UI

notify_project_settings
  user_id            String(255)       # owner
  repo_key           String(64)        # §2.5 stable key
  repo_label         String(255)       # friendly owner/repo or basename
  overrides_json     Text              # ONLY the keys that override the global blob
  updated_at         DateTime(tz)
  updated_by         String(32)
  PRIMARY KEY (user_id, repo_key)
  INDEX (user_id)
```

Per-user isolation: every query filters by the auth-resolved `user_id`. The
`gck_` path resolves `user_id` from `key_hash` (existing
`_require_api_key_user`); the JWT path resolves from the token (existing
`get_user_auth`). A client can never address another user's row.

### 3.3 New endpoints (in `notify_routes.py`)

All accept EITHER a `gck_` Bearer key OR a JWT (add a small dual-auth dependency
`_require_notify_user` that tries the `gck_` key first, then falls back to
`get_user_auth`; both resolve to a `user_id`). All request bodies are
`extra="forbid"` (no smuggled `user_id`).

| Method + path | Auth | Purpose |
|---|---|---|
| `GET /api/v1/notify/settings?repo_key=…&repo_label=…` | gck OR JWT | Return the user's **merged** settings (global ← project override for `repo_key` if supplied). Upserts the project label if `repo_key` is new (so the app can list repos the CLI has touched). |
| `PUT /api/v1/notify/settings` | gck OR JWT | Replace/patch the **global** settings blob (partial deep-merge, same semantics as `agent_settings_diff`). Stamps `updated_by`. |
| `GET /api/v1/notify/settings/projects` | gck OR JWT | List the user's per-repo overrides (for the app's per-project UI). |
| `PUT /api/v1/notify/settings/projects/{repo_key}` | gck OR JWT | Upsert a per-repo override blob. |
| `DELETE /api/v1/notify/settings/projects/{repo_key}` | gck OR JWT | Remove a per-repo override (revert to global). |
| `PATCH /api/v1/notify/keys/{id}` | JWT | Rename a connected machine's `label` (the "manage machines inline" setting). 404 if not owned by the caller. |

Validate the settings blob server-side against a JSON schema (reject unknown
top-level keys, bad enum values, malformed time windows). Return the validated
merged blob so the editor always gets canonical state back.

### 3.4 The canonical Notify settings schema (ONE source of truth)

Define this once, server-side, and mirror it in the TS CLI (`settings.ts`) and
the Flutter app (`notify_settings.dart`). Keep it small and obvious:

```jsonc
{
  "version": 1,
  "kinds": {                      // per-kind toggles (D5)
    "finished": true,
    "error": true,
    "awaiting_input": true,
    "loop_completed": true,
    "loop_halted": true
  },
  "min_duration_seconds": 0,      // 0 = notify always; else only if turn ran ≥ N s (D5)
  "quiet_hours": {                // DND window (D5); null = off
    "enabled": false,
    "start": "23:00",            // local wall-clock, 24h
    "end": "07:00",
    "tz": "America/Chicago"      // IANA tz; client sends its tz, server stores it
  },
  "auto_push": {                  // §0.5 safety posture
    "enabled": false,            // OFF by default (D4)
    "default_branch": null,      // null = use current checked-out branch
    "allow_protected": false,    // block main/master unless true (branch guard)
    "remote": "origin",
    "skip_git_hooks": false
  },
  "commit_message": {
    "mode": "auto",              // "auto" | "ai" | "deterministic"
    "command": null,             // optional explicit local summariser command
    "max_diff_bytes": 61440
  }
}
```

Per-repo override blobs contain only the subset of keys that differ (most
commonly `auto_push.enabled` + `auto_push.branch`). Merge = deep-merge of the
override over the global blob.

### 3.5 How "min_duration" is measured

The CLI can't easily know turn duration from a stop hook alone. Measure it
client-side: on the FIRST tool/turn signal (or simply when the hook process
starts vs. a recorded "turn start"), the CLI records a timestamp in
`~/.gocode/config.json` per `(source, session)`; the stop hook computes
`now - start`. If no start timestamp is available (cold), treat duration as
unknown and **send anyway** (fail-open — never silently drop the user's first
notification). For P2 the server already tracks conversation turn timing — use
it directly. Document this approximation in code comments.

### 3.6 Two-way sync semantics (the heart of the feature)

- **Source of truth:** `notify_settings` (server). Every editor writes here.
- **App → server:** immediate `PUT` on toggle (optimistic UI + revert on error,
  same pattern as `memory_screen.dart`).
- **CLI → server:** immediate `PUT` on `config set`.
- **server → other devices/machines:**
  - The **app** re-reads on screen focus + pull-to-refresh (and optionally via
    an FCM data-message "settings_changed" ping — nice-to-have, see §8).
  - Each **dev machine** refreshes its local settings cache on every `send`
    (piggy-backed — the `send` response includes a settings `etag`/`updated_at`;
    if changed, the CLI re-pulls) and on explicit `config pull`. The 60s TTL
    cache (§2.1) bounds staleness on the hot path.
- **"Last changed from" surfacing:** `updated_by` lets the app show
  *"Auto-push enabled — changed from your MacBook 2m ago"* for trust + clarity.

---

## 4. P2 — Server-side sandbox auto-push (overlay patch, Python)

When the user drives an agent from the **phone app**, the work happens in their
per-user OpenHands sandbox, not on a dev machine. P2 mirrors P1 inside the
sandbox.

- **Trigger:** the end of a server-side conversation turn (hook into the same
  place the existing `loop_completed`/`finished` notification fires, or the
  conversation-turn-complete lifecycle). Find the existing turn-completion
  hook used by the push subsystem and extend it.
- **Gate:** read the user's `notify_settings` (global + the sandbox repo's
  `repo_key` override). If `auto_push.enabled` is false for that repo → no-op.
- **Git flow:** identical sequence to §2.1 steps 3–9, executed inside the
  sandbox working copy, using the sandbox's git identity. Honour the same
  branch guard + FF-only + no-force rules.
- **Commit message:** use the user's **active LLM profile** (already loaded for
  the conversation) to summarise the sandbox diff; deterministic fallback on
  failure/timeout (§2.3 template). The user already pays for that model → free.
- **Isolation:** strictly inside the user's sandbox; never touches another
  user's repo. Reuse the existing per-user sandbox isolation guarantees.
- **Notification:** the existing push fires with the commit summary in the body
  (do not double-send).

P2 is lower priority than P1 (most users will hit P1 first via Cursor/Claude),
but it's in scope because the human chose "both". If sandbox turn-completion
hooks don't yet exist cleanly, P2 may be split into a follow-up task — see §9
DEFERRED handling — but the settings schema + server store (§3) MUST land so
P2 can be wired without rework.

---

## 5. Flutter app — sleek, discoverable Notify settings surface

GoCode Notify is a **core brand feature** now. It must be easy to find, pleasant
to use, and cover the right settings without overwhelming. Follow the app's
existing Material 3 patterns (see `settings_service.dart`, `memory_screen.dart`,
`llm_profiles_screen.dart`, `connect_agent/`). **No new design system** — reuse
`ListTile` / `SwitchListTile` / `RadioListTile` and the `showModalBottomSheet`
picker pattern from `_showLlmProfilePicker`.

### 5.1 Discoverability (don't make users dig)

- **Promote Notify to the top of Settings.** In `settings_hub_screen.dart`,
  rename the existing `Notifications` `_Section` to **"GoCode Notify"** and move
  it to the TOP (above "Profile & Account") OR add a prominent pinned card. It
  must be the first thing a user sees when they open Settings.
- **Home-screen entry point.** Add a compact, dismissible-but-recurring
  affordance on the home screen for users who primarily use the Notify feature:
  - If the user has 0 connected agents → a "Set up phone notifications" card
    (CTA → Connect screen). Reuse the existing `push_permission_banner.dart`
    style.
  - If they have ≥1 connected agent → a small "Notify" status chip in the home
    app bar (next to the existing gear) that deep-links to the new Notify
    settings screen. Subtle, not nagging.
- **Keep it shallow.** The Notify settings screen is reachable in ONE tap from
  the hub and from the home chip.

### 5.2 New screen: `NotifySettingsScreen`

`pockethands/lib/features/settings/notify/notify_settings_screen.dart`
(+ `notify_settings_service.dart`, `notify_settings_controller.dart`,
`notify_settings.dart` model mirroring §3.4). Register the route in `app.dart`;
add a `_SettingsRow` "GoCode Notify" in the promoted section.

Layout (a single scroll, grouped with `_SectionHeader`s — concise subtitles,
not walls of text):

1. **Status header** — a card showing: paired? (X machines connected),
   server reachable?, push permission granted? With a prominent
   **"Send test push"** `FilledButton.icon` (reuse the `/notify/send` test
   flow / existing `_SendTestPushRow`) and a green/amber/red health dot.
2. **Auto-push to git** (the headline new feature):
   - `SwitchListTile` "Auto-push after every prompt" (global default). First
     enable → a confirmation `AlertDialog` explaining behaviour + branch +
     "this pushes code automatically after every agent turn".
   - When ON, reveal:
     - **Default branch** `ListTile` → branch picker bottom sheet (free-text +
       "use current branch" option; for repos the app knows via `repo_key`,
       offer recent branches). Subtitle shows the resolved branch.
     - `SwitchListTile` "Allow auto-push to main/master" (branch guard, default
       OFF) with a warning-styled subtitle.
     - **Commit messages** `ListTile` → picker: *AI (use your local model)* /
       *Auto (AI with fallback)* / *Plain summary*. One-line description each.
   - **Per-project overrides** `ListTile` → `NotifyProjectOverridesScreen`
     listing repos (`repo_label`) with their per-repo auto-push + branch; tap
     to edit; swipe/menu to remove (revert to global).
3. **What gets notified**:
   - Per-kind `SwitchListTile`s: Finished / Error / Needs you (awaiting_input) /
     Loop completed / Loop halted. Friendly labels + tiny descriptions.
   - **Minimum duration** `ListTile` → picker (Off / 15s / 30s / 1m / 2m /
     5m / custom). Subtitle: "Only notify if the agent ran at least this long."
4. **Quiet hours**:
   - `SwitchListTile` "Quiet hours". When ON: start/end `TimePicker` tiles +
     a tz line (defaults to device tz). Subtitle explains pushes are silenced
     in the window (still delivered to the app's history).
5. **Connected machines**:
   - Inline list (reuse `connected_agents_screen.dart`) with **rename**
     (`PATCH /notify/keys/{id}`) via an edit pencil → text dialog, plus revoke.
   - "Connect another machine" → existing Connect screen.
6. **Footer**: "Last changed from <updated_by> <relative time>", a link to the
   one-line install command (copyable `npx @gocode/notify@latest setup`), and a
   subtle link to docs.

Every interactive widget gets a `ValueKey('notify-…')` for tests. Use
optimistic updates + revert-on-error + SnackBars exactly like
`memory_screen.dart` / the Ralph profile tiles.

### 5.3 Chat app-bar branch chip (D3)

The human wants the active push branch **always visible in the chat window**,
tappable to change, showing all branches in a sleek dropdown.

- In the chat screen app bar (`pockethands/lib/features/conversations/…` —
  find the chat `AppBar`/header), add a compact **branch chip**: a small pill
  with a `Icons.call_split` (branch) icon + the branch name, truncated. Place
  it where it's glanceable but not crowding the title (e.g. a subtitle row or a
  trailing chip).
- Tap → `showModalBottomSheet` branch picker:
  - Header "Push branch for this repo".
  - A searchable list of branches. **Reuse the deferred
    `/git/branches/search` endpoint** the codebase already references (see
    `new_chat_screen.dart`'s header comment about deferring the branch
    dropdown) — wire it now. If that endpoint isn't available for the active
    conversation's repo, fall back to a free-text field + "use current branch".
  - Selecting a branch writes the per-repo `auto_push.branch` override (§3.3)
    for that conversation's `repo_key`, and updates the chip immediately.
- The chip reflects the **resolved** branch (per-repo override → global default
  → current). If auto-push is OFF for the repo, the chip is shown in a muted
  style with a tooltip "Auto-push is off — tap to configure", deep-linking to
  the Notify settings screen. This keeps the indicator meaningful without
  implying auto-push is happening when it isn't.
- Sleek/elegant: rounded pill, themed `colorScheme.secondaryContainer`, subtle
  elevation, animated branch-name change. Picker rows use the check/radio
  pattern from `_showLlmProfilePicker`.

---

## 6. Tasks / milestones (build in this order)

Each task is independently testable + committable. Prefer TDD: write the test,
then the code. Run `flutter analyze` + `flutter test` (Flutter) and the CLI
test suite (TS) before each commit. Server overlays get pytest under
`.pockethands-patches/v0/tests/`.

**Milestone S — Server settings store + API (foundation; unblocks everything):**
- **T-S1** `notify_settings` + `notify_project_settings` models in
  `push/models.py` (+ `init_db` create_all). Pytest: create/upsert/isolation.
- **T-S2** `_require_notify_user` dual-auth dependency (gck OR JWT → user_id).
  Pytest: gck path, JWT path, neither → 401, forged user_id → 422.
- **T-S3** Settings schema validator (§3.4) + merge logic (global ← override).
  Pytest: unknown key rejected, bad enum rejected, deep-merge correctness.
- **T-S4** `GET/PUT /notify/settings`, `GET/PUT/DELETE /notify/settings/projects`,
  `PATCH /notify/keys/{id}`. Pytest: full isolation matrix (user A cannot
  read/write/rename user B's rows/keys), `extra="forbid"` → 422.
- **T-S5** Mount the routes on the REAL `app_server/app.py` (NOT the deprecated
  shim — base PRD §0.3 gap #1). Pytest: routes reachable on the app factory.

**Milestone C — CLI auto-push + config (P1):**
- **T-C1** `commit_message.ts`: deterministic fallback template + path-based
  `<type>` inference. Unit tests (no network, no git — pure function over a
  diff/stat fixture).
- **T-C2** `commit_message.ts`: local-summariser resolution chain + sanitiser +
  8s cap + fallback. Tests with an injected fake summariser command.
- **T-C3** `push.ts` `push-on-stop`: git flow (inject a fake `git` runner) —
  gate-off no-op, clean-tree no-op, branch guard, FF push, non-FF → error
  notification, never-force, always-exit-0. Tests stub git + `send`.
- **T-C4** `repo_key` derivation (§2.5) + normalisation. Unit tests for
  ssh/https equivalence + no-origin fallback.
- **T-C5** `config.ts` `config get|set|pull` → server; local cache + 60s TTL;
  key validation. Tests stub fetch + fs.
- **T-C6** `on-stop` dispatcher + rewire Cursor/Claude hooks (`cursor.ts`,
  `claude.ts`) + update uninstall markers to match old AND new command strings.
  Tests: idempotent install, single notification per turn, clean uninstall of
  both old and new installs.

**Milestone A — Flutter Notify settings surface:**
- **T-A1** `notify_settings.dart` model (mirror §3.4) + `notify_settings_service.dart`
  (GET/PUT, projects, rename key). Tests: parse forgiving JSON, partial writes.
- **T-A2** `notify_settings_controller.dart` (StateNotifier, optimistic + revert).
- **T-A3** `NotifySettingsScreen` — status header, auto-push group (+ first-enable
  confirm dialog + branch guard warning), commit-message picker. Widget tests.
- **T-A4** What-gets-notified (per-kind + min-duration) + quiet-hours group.
  Widget tests incl. time pickers.
- **T-A5** Connected machines inline (rename + revoke) + per-project overrides
  screen. Widget tests.
- **T-A6** Discoverability: promote/rename the hub section, home-screen
  card/chip, route registration. Widget tests for the hub + home affordance.
- **T-A7** Chat app-bar branch chip + branch picker bottom sheet (wire
  `/git/branches/search`, free-text fallback, muted-when-off state). Widget
  tests incl. the off-state deep-link.

**Milestone P2 — Server sandbox auto-push:**
- **T-P1** Locate/define the sandbox turn-completion hook; gate on
  `notify_settings`; run the §2.1 git flow inside the sandbox. Pytest with a
  fake git + a temp repo; isolation test (user A's push never touches user B).
- **T-P2** Server commit-message generation via the active LLM profile +
  deterministic fallback. Pytest with a stubbed LLM client.

**Milestone D — Docs + deploy:**
- **T-D1** `/docs` summary `GOCODE_NOTIFY_AUTO_PUSH_AND_SYNC.md` (architecture,
  the two surfaces, settings schema, safety posture).
- **T-D2** Update `tools/gocode-notify/README.md` (new commands, auto-push,
  config) + `pockethands/docs/POCKETHANDS_DEPLOY_RUNBOOK.md` (new endpoints,
  rebuild flow for the overlay, new Dockerfile version bump if needed).
- **T-D3** Joseph manual-smoke runbook: enable auto-push on a test repo from the
  app → finish a Cursor turn → verify commit + push + phone notification with
  AI message; flip a setting from CLI → verify it shows in the app; flip from
  app → verify the next dev-machine turn honours it.

## 7. Acceptance criteria (definition of done)

- **AC-1** Auto-push is OFF by default; enabling it (app or CLI) requires a
  first-time confirmation; a Cursor/Claude turn with staged changes then
  produces a commit (AI message or deterministic fallback) + a FF push to the
  resolved branch + ONE phone notification carrying the commit summary.
- **AC-2** With auto-push OFF, behaviour is byte-identical to today (one
  `finished` notification per turn, no git writes). No regression.
- **AC-3** The push NEVER force-pushes; a non-FF rejection yields an `error`
  notification and a clean exit 0 (agent never blocked). Protected branches are
  never auto-pushed unless `allow_protected` is explicitly true.
- **AC-4** Changing any Notify setting from the app updates the server and is
  honoured by the dev machine on its next turn (within the 60s cache TTL or
  immediately after `config pull`); changing from the CLI shows up in the app
  on refresh. `updated_by` is surfaced.
- **AC-5** The AI commit message uses local creds (P1) / the active LLM profile
  (P2) and costs GoCode nothing; if unavailable/timeout, the deterministic
  fallback is used and the push still succeeds.
- **AC-6** Per-user isolation holds across ALL new endpoints + the sandbox push
  (verified by an A/B two-user test): no user can read, write, rename, or
  push on behalf of another.
- **AC-7** The Notify settings surface is reachable in ONE tap from the hub
  (promoted to the top) AND from a home-screen affordance; the chat branch chip
  is always visible and edits the per-repo branch.
- **AC-8** Per-kind toggles, min-duration, and quiet hours all measurably gate
  notifications (a muted kind / sub-threshold turn / quiet-hours window produces
  no push, verified end-to-end).
- **AC-9** `flutter analyze` clean; full Flutter test suite green; CLI test
  suite green; server pytest green. Sentinel review pass (0 Critical) on the
  consolidated diff.

## 8. Nice-to-haves (only if time remains; never block ACs)

- FCM **data-message** "settings_changed" ping so the app refreshes live
  without a manual pull.
- A `gocode-notify config` interactive TUI (single-screen toggles) — optional;
  the flag-based `config set` is the required surface.
- "Undo last auto-push" affordance (revert the last auto-commit) — risky;
  defer unless trivial.
- Commit-message style presets (conventional-commits vs. freeform).

## 9. Testing, verification & DEFERRED handling

- Backend changes are **overlay patches** — you cannot run the live server on
  the Mac. Write pytest against the overlay modules (import + FastAPI TestClient
  with dependency overrides, exactly like the existing
  `.pockethands-patches/v0/tests/` suites). Real-server verification is a
  Joseph manual-smoke step (T-D3), DEFERRED to a human with WSL access.
- CLI git logic is tested with an **injected git runner** + temp repos; do not
  shell to real `git` in unit tests (use a fake), but DO add one integration
  test that runs against a throwaway temp git repo to prove the real command
  strings work.
- If P2 (sandbox push) turn-completion hooks prove to need upstream OpenHands
  changes that can't be done as an overlay, mark T-P1/T-P2 **DEFERRED** with a
  precise note of the exact hook needed + the runbook param, and ensure the
  settings store (Milestone S) still lands fully so P2 is a pure follow-up.
  Follow the repo's established DEFERRED convention (oracle-answered, documented
  in the tracker + a Joseph runbook).
- Never weaken per-user isolation to make a test pass. If isolation can't be
  proven for a path, that path is not done.

## 10. Out of scope (do NOT build)

- A separate desktop/Electron GUI for the MCP (the CLI `config` command + the
  phone app cover settings editing — §2.6).
- Multi-remote / monorepo split-push, submodule handling, PR creation.
- Force-push, history rewriting, rebase, or any non-FF git operation.
- Changing the existing pairing / `gck_` key / FCM transport mechanics.
- Editing backend Python in the live tree (overlay patches only).
- Widening the `gck_` key scope beyond push + notify-settings read/write for
  the bound user.

---

## 11. Quick file map for the implementing agent

| Build | Path |
|---|---|
| CLI auto-push | `tools/gocode-notify/src/push.ts` (new) |
| CLI commit msg | `tools/gocode-notify/src/commit_message.ts` (new) |
| CLI config cmd | `tools/gocode-notify/src/config.ts` (new) |
| CLI settings schema | `tools/gocode-notify/src/settings.ts` (new, mirror §3.4) |
| CLI hook rewire | `tools/gocode-notify/src/cursor.ts`, `claude.ts`, `cli.ts` |
| Server store | `.pockethands-patches/v0/openhands/server/push/models.py` |
| Server API | `.pockethands-patches/v0/openhands/server/push/notify_routes.py` |
| Server mount | `.pockethands-patches/v0/openhands/app_server/app.py` |
| Server sandbox push (P2) | new module under `.pockethands-patches/v0/openhands/server/push/` |
| App model+service | `pockethands/lib/features/settings/notify/` (new) |
| App screen | `pockethands/lib/features/settings/notify/notify_settings_screen.dart` (new) |
| App hub promo | `pockethands/lib/features/settings/settings_hub/settings_hub_screen.dart` |
| App home affordance | `pockethands/lib/features/home/` |
| App chat branch chip | `pockethands/lib/features/conversations/` (chat app bar) |
| Route registration | `pockethands/lib/app.dart` |

Read the base PRD `docs/GOCODE_NOTIFY_MCP_PRD_2026-05-31.md` and AGENTS.md
before starting. When in doubt about isolation, fail closed.
