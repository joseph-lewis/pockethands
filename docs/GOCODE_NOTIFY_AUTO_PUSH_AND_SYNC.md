# GoCode Notify — Auto-Push-on-Stop & Two-Way Settings Sync

> Architecture summary for the auto-push + settings-sync enhancement shipped on
> top of the base **GoCode Notify** product. This is the durable reference doc;
> the build spec lives in
> [`GOCODE_NOTIFY_ENHANCEMENT_PRD_2026-06-02.md`](./GOCODE_NOTIFY_ENHANCEMENT_PRD_2026-06-02.md)
> and the base product is documented in
> [`GOCODE_NOTIFY_MCP_PRD_2026-05-31.md`](./GOCODE_NOTIFY_MCP_PRD_2026-05-31.md)
> and [`GOCODE_NOTIFY_FEATURE.md`](./GOCODE_NOTIFY_FEATURE.md).
>
> **Follow-on:** the non-FF rejection path described in §6 ("auto-push failed:
> needs manual pull") is superseded by the **safe pull-before-push + AI-Solve**
> flow — see
> [`GOCODE_NOTIFY_PULL_BEFORE_PUSH_AND_AI_SOLVE.md`](./GOCODE_NOTIFY_PULL_BEFORE_PUSH_AND_AI_SOLVE.md).

---

## 1. What this feature adds

GoCode Notify started as a free phone-notification bridge for Cursor / Claude
Code / OpenCode / Ralph loops. This enhancement layers three tightly-related
capabilities on top of it:

1. **Auto-push-to-git after every prompt finishes** — an opt-in stop-hook
   behaviour that `git add` + `git commit` (with an **AI-generated** commit
   message) + `git push` to a user-chosen branch, on **both** the dev machine
   and the server-side phone-app sandbox.
2. **Two-way settings sync** — change a Notify setting from the phone app *or*
   the dev machine (CLI), and it propagates through the server to every other
   linked machine and device. One source of truth (the server), many editors.
3. **A first-class, discoverable Notify settings surface in the app** — promoted
   to the top of Settings, with a home-screen affordance and an always-visible
   chat app-bar branch chip.

The strategic purpose is to deepen the free utility that markets the paid GoCode
app: auto-push-with-AI-commit-messages is sticky and share-worthy; the polished
settings surface converts a one-line install into a retained user.

---

## 2. End-to-end architecture

```
┌──────────────── USER'S DEV MACHINE (P1) ────────────────┐
│ Cursor / Claude Code / OpenCode                          │
│   stop hook → gocode-notify on-stop --source cursor      │
│                 │                                        │
│                 ├─ if auto-push ON for this repo:         │
│                 │     push-on-stop flow:                  │
│                 │       → git add -A                      │
│                 │       → AI commit msg (local model)     │
│                 │         or deterministic fallback       │
│                 │       → git commit                      │
│                 │       → git push <branch> (FF only)     │
│                 │       → send(kind=finished, body=msg)   │
│                 │                                        │
│                 └─ else: existing send --kind finished    │
│                                                          │
│   reads ~/.gocode/{credentials,config.json}              │
│   gocode-notify config get|set|pull  ⇄  server           │
└──────────────────────────────┬───────────────────────────┘
                                │ HTTPS (gck_ key)
   ┌────────────────────────────┘
   ▼
GoCode server (oh.jeltechsolutions.com)
  (EXISTING) POST /api/v1/notify/{pair/start,pair/claim,send}
  (EXISTING) GET/DELETE /api/v1/notify/keys
  (NEW)  GET  /api/v1/notify/settings           ← read merged settings
  (NEW)  PUT  /api/v1/notify/settings           ← write global settings
  (NEW)  GET  /api/v1/notify/settings/projects  ← list per-project overrides
  (NEW)  PUT  /api/v1/notify/settings/projects/{repo_key}
  (NEW)  DELETE /api/v1/notify/settings/projects/{repo_key}
  (NEW)  PATCH /api/v1/notify/keys/{id}          ← rename a machine label
  (NEW)  notify_settings + notify_project_settings tables (per-user, source of truth)
  └─ P2: end-of-sandbox-turn hook reads notify_settings,
         runs the same git flow inside the user's isolated sandbox.
                                │ FCM
                                ▼
                          📱 GoCode app
   (NEW) Notify settings screen — reads/writes the SAME /notify/settings
   (NEW) chat app-bar branch chip — reads/writes the per-repo target branch
```

The **server `notify_settings` table is the single source of truth.** The app
edits it over a JWT; the CLI edits it over the `gck_` push key; both read the
merged result. Other linked machines pick up changes on their next `send`
(which piggy-backs a settings refresh) or via an explicit `gocode-notify config
pull`.

---

## 3. The two auto-push surfaces

There are two completely separate git contexts, and the feature covers **both**.
They share the same user-facing settings but have different execution engines.

| | **(P1) Dev-machine push** | **(P2) Sandbox push** |
|---|---|---|
| Where git lives | The local repo Cursor/Claude is editing on the user's computer | The per-user server-side OpenHands sandbox repo (driven from the phone app) |
| Trigger | The Cursor `stop` / Claude `Stop` hook | The end of a server-side conversation turn |
| Who runs `git push` | `gocode-notify` CLI (Node, on the dev machine) | The server (Python), inside the user's JWT-isolated sandbox |
| Commit-message LLM | Reuses the local coding agent's own model/creds ("free") | Uses the user's **active LLM profile** (already paid for) |
| Implemented in | `tools/gocode-notify/src/` (TypeScript) | `.pockethands-patches/v0/openhands/server/push/` (Python overlay) |

Both read the **same** per-user Notify settings from the server and honour the
same safety rules (branch guard, FF-only, never force, deterministic fallback).

### 3.1 P1 — Dev-machine push (CLI)

Triggered by the installed stop hook, now a single dispatcher:

```sh
gocode-notify on-stop --source cursor --dedupe-key cursor-stop || true
```

The `on-stop` dispatcher resolves the merged settings for the repo and:

- **auto-push ON for the repo** → runs the `push-on-stop` flow, which OWNS the
  end-of-turn notification (sends after the commit, with the commit summary in
  the body). The plain `send` is suppressed so we never double-notify.
- **auto-push OFF** → runs the existing `send --kind finished` flow, byte-for-byte
  identical to today.

`push-on-stop` flow (all steps best-effort, **always exits 0** so a slow/failed
push can never block the agent's turn):

1. Resolve merged settings (global ← per-repo override), cached in
   `~/.gocode/config.json` with a 60s TTL; fail-safe to OFF if no cache.
2. Gate: if `auto_push.enabled !== true` for this repo → no-op exit 0.
3. Verify it's a git repo (`git rev-parse --is-inside-work-tree`).
4. Resolve the branch (§5) and apply the branch guard (§6).
5. `git add -A`; if the tree is clean → exit 0 (no spurious notification).
6. Compose the commit message (§4).
7. `git commit` (via a temp `-F` file for safe multi-line/quoting).
8. `git push <remote> <branch>` — **FF only, never `--force`**. On non-FF
   rejection → send a `kind=error` notification and exit 0.
9. On success → `send({kind: "finished", …})` with the commit summary + branch +
   short SHA, reusing the existing `send()` path (dedupe/outbox/logging unchanged).

The CLI stays **zero-dependency** — git is invoked via Node's built-in
`child_process`; no `simple-git`/`isomorphic-git`.

### 3.2 P2 — Server-side sandbox push (overlay)

When the user drives an agent from the phone app, the work happens in their
per-user OpenHands sandbox, not on a dev machine. P2 mirrors P1 inside the
sandbox:

- **Trigger:** the end of a server-side conversation turn (the turn-completion
  hook the push subsystem already uses).
- **Gate:** read the user's `notify_settings` (global + the sandbox repo's
  `repo_key` override). Disabled → no-op.
- **Git flow:** identical sequence to P1 steps 3–9, executed inside the sandbox
  working copy with the sandbox's git identity, honouring branch guard + FF-only
  + no-force.
- **Commit message:** the user's active LLM profile summarises the sandbox diff;
  deterministic fallback on failure/timeout. The user already pays for that
  model → free to GoCode.
- **Isolation:** strictly inside the user's sandbox; never touches another
  user's repo. Reuses the existing per-user sandbox isolation guarantees.

---

## 4. AI commit-message generation ("for free") + deterministic fallback

The headline trick is that the commit message is generated using credentials the
user **already pays for**, so GoCode spends nothing.

- **P1 (dev machine):** reuse the coding agent's own configured model. The stop
  hook fires after the agent finishes, so we ask the same runtime to summarise
  the staged diff, or shell to a local model.
- **P2 (server sandbox):** use the user's active LLM profile directly.

**Resolution chain (first that works wins, hard 8s cap total):**

1. `commit_message.mode === "deterministic"` → skip AI, use the template.
2. **Local summariser** (`mode` is `ai` or `auto`):
   - `settings.commit_message.command` if set (e.g. `"claude -p"`,
     `"cursor-agent --print"`, `"ollama run llama3.2"`).
   - Else auto-detect from `--source`: `claude` for `claude_code`,
     `cursor-agent` for `cursor`, else `ollama` if present.
   - Prompt: *"Write a concise git commit message (imperative subject ≤ 72
     chars, optional 1–3 line body) describing these staged changes. Output ONLY
     the message."* Fed `git diff --staged` (truncated to `max_diff_bytes`,
     default 60 KB) + the `--stat`.
3. **Deterministic fallback** (always available — used if 1/2 fail or time out):

   ```
   <type>: <N> file(s) changed on <branch>

   <stat block: up to 10 "path | +A -D" lines, then "...and M more">

   Auto-committed by GoCode Notify (source: <source>).
   ```

   `<type>` is inferred cheaply from the changed paths: `docs:` (all under
   `docs/*.md`), `test:` (all under test dirs), `chore:` (config/lockfiles),
   else `feat:`.

AI output is sanitised — strip code fences, "Here is…" preambles, and clamp the
subject length. Empty/garbage output → fallback. **The fallback is mandatory:
the push must never block or fail because the AI summary was unavailable.**

---

## 5. Branch resolution & `repo_key`

The effective push branch is resolved in order:

1. **Per-project override** for this repo's `repo_key` (`auto_push.branch`).
2. Else the **global default** (`auto_push.default_branch`), if set and the
   branch exists locally.
3. Else the **current checked-out branch** (`git rev-parse --abbrev-ref HEAD`).

Branches are never auto-created. A configured-but-missing branch falls back to
the current branch and notes it in the notification body.

**`repo_key`** is the stable per-repo identity both the dev machine and the app
agree on:

```
repo_key = sha256( normalize(git remote get-url origin) )[:16]
```

normalised by lowercasing, stripping `.git`, and canonicalising
`git@github.com:owner/repo` ↔ `https://github.com/owner/repo` to the same
`github.com/owner/repo` form. With no `origin`, it falls back to
`local:<basename>` (machine-local, not syncable). The CLI also sends a human
`repo_label` (`owner/repo` or basename) so the app can show a friendly list.

---

## 6. Safety posture (conservative by default)

Auto-push is destructive-ish, so the defaults are deliberately conservative:

- **OFF by default.** A freshly paired machine does not auto-push until the user
  enables it.
- **Explicit first-time confirmation.** The first enable (app or CLI) shows a
  clear confirmation explaining that it pushes after every turn, and to which
  branch.
- **Branch guard (default ON).** Even when enabled, NEVER auto-push to
  `main`/`master` unless the user *separately* sets `allow_protected: true`. The
  default target is the current feature/dev branch.
- **No force-push, ever.** Auto-push is a plain FF `git push`. A non-FF
  rejection sends an `error`-kind notification ("auto-push failed: needs manual
  pull") and stops — never `git push --force`. (The follow-on **pull-before-push
  + AI-Solve** feature replaces this dead-end with a safe `pull --rebase
  --autostash` retry and a deep-link conflict-resolution flow — see
  [`GOCODE_NOTIFY_PULL_BEFORE_PUSH_AND_AI_SOLVE.md`](./GOCODE_NOTIFY_PULL_BEFORE_PUSH_AND_AI_SOLVE.md).)
- **Never block the agent.** All P1 git work is wrapped so a failure or timeout
  exits 0, same contract as `send`. A failed push must never wedge Cursor/Claude.
- **Per-user isolation is non-negotiable.** Every server query filters by the
  auth-resolved `user_id`; clients never supply a `user_id` (`extra="forbid"`).
  The sandbox push stays strictly inside the user's own sandbox.

---

## 7. The canonical Notify settings schema

Defined once server-side and mirrored in the TS CLI (`settings.ts`) and the
Flutter app (`notify_settings.dart`):

```jsonc
{
  "version": 1,
  "kinds": {                      // per-kind toggles
    "finished": true,
    "error": true,
    "awaiting_input": true,
    "loop_completed": true,
    "loop_halted": true
  },
  "min_duration_seconds": 0,      // 0 = always; else only if the turn ran ≥ N s
  "quiet_hours": {                // DND window; enabled=false = off
    "enabled": false,
    "start": "23:00",            // local wall-clock, 24h
    "end": "07:00",
    "tz": "America/Chicago"      // IANA tz; client sends its tz, server stores it
  },
  "auto_push": {                  // safety posture above
    "enabled": false,            // OFF by default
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
commonly `auto_push.enabled` + `auto_push.branch`). **Merge = deep-merge of the
override over the global blob.** The server validates the blob (rejects unknown
top-level keys, bad enum values, malformed time windows) and returns the
validated merged blob so editors always get canonical state back.

### How `min_duration` is measured

The CLI records a per-`(source, session)` turn-start timestamp in
`~/.gocode/config.json`; the stop hook computes `now - start`. If no start
timestamp is available (cold), duration is treated as unknown and the
notification is **sent anyway** (fail-open — never silently drop the first
notification). For P2 the server already tracks conversation turn timing and
uses it directly.

---

## 8. Two-way sync semantics

- **Source of truth:** `notify_settings` (server). Every editor writes here.
- **App → server:** immediate `PUT` on toggle (optimistic UI + revert on error).
- **CLI → server:** immediate `PUT` on `config set`.
- **server → other devices/machines:**
  - The **app** re-reads on screen focus + pull-to-refresh.
  - Each **dev machine** refreshes its local cache on every `send` (the response
    carries an `updated_at`; if changed, the CLI re-pulls) and on explicit
    `config pull`. The 60s TTL bounds staleness on the hot path.
- **"Last changed from":** `updated_by` (`app` | `cli:<label>`) lets the app
  surface *"Auto-push enabled — changed from your MacBook 2m ago"* for trust.

### Server store

Two tables in `push/models.py` (same `Base`, same `~/.openhands/push.db`,
created via `init_db()`):

- `notify_settings` — PK `user_id`; one row per user (the global blob), with
  `updated_at` / `updated_by`.
- `notify_project_settings` — composite PK `(user_id, repo_key)` + index on
  `user_id`; holds `repo_label`, the `overrides_json` subset, and audit columns.

All new endpoints accept **either** a `gck_` Bearer key **or** a JWT via the
`_require_notify_user` dual-auth dependency (tries the `gck_` key first, then
falls back to JWT; both resolve to a `user_id`). Notify settings get their own
table + endpoints (not `agent_settings`) precisely because the headless CLI
authenticates with a push-only key, not a JWT — so we neither force the CLI to
hold a JWT nor widen the `gck_` key's scope dangerously.

---

## 9. App surfaces

- **Discoverability:** the Settings hub section is promoted/renamed to
  **"GoCode Notify"** at the top, plus a home-screen affordance (a setup card
  when 0 agents are connected, or a status chip in the home app bar when ≥1 is).
  The Notify settings screen is reachable in one tap.
- **`NotifySettingsScreen`** (single scroll, grouped): status header + "Send test
  push", the auto-push group (with first-enable confirm dialog, branch guard
  warning, commit-message picker, per-project overrides), what-gets-notified
  (per-kind toggles + min-duration), quiet hours, connected machines (inline
  rename + revoke), and a "last changed from" footer.
- **Chat app-bar branch chip:** an always-visible pill showing the resolved push
  branch; tap → a branch picker bottom sheet (wires `/git/branches/search`, with
  a free-text fallback). Selecting a branch writes the per-repo
  `auto_push.branch` override for that conversation's `repo_key`. When auto-push
  is OFF for the repo, the chip is muted and deep-links to the Notify settings
  screen.

---

## 10. Testing & verification posture

- **Server changes are overlay patches** under `.pockethands-patches/v0/…`,
  applied WSL-side per the deploy runbook — never edited in the live tree on the
  Mac. They are tested with pytest + FastAPI `TestClient` and dependency
  overrides under `.pockethands-patches/v0/tests/`.
- **CLI git logic** is tested with an injected fake git runner + temp repos (no
  real `git` in unit tests), plus one integration test against a throwaway temp
  repo to prove the real command strings work.
- **Per-user isolation** is verified by A/B two-user tests across every new
  endpoint and the sandbox push. It is never weakened to make a test pass.
- **Real-server end-to-end verification** is a manual Joseph smoke step
  (documented in the deploy runbook / manual-steps doc), DEFERRED to a human with
  WSL access — the Mac repo cannot run the live server.

---

## 11. File map

| Area | Path |
|---|---|
| CLI auto-push | `tools/gocode-notify/src/push.ts` |
| CLI commit msg | `tools/gocode-notify/src/commit_message.ts` |
| CLI config cmd | `tools/gocode-notify/src/config.ts` |
| CLI settings schema | `tools/gocode-notify/src/settings.ts` |
| CLI hook rewire | `tools/gocode-notify/src/cursor.ts`, `claude.ts`, `cli.ts` |
| Server store | `.pockethands-patches/v0/openhands/server/push/models.py` |
| Server API | `.pockethands-patches/v0/openhands/server/push/notify_routes.py` |
| Server mount | `.pockethands-patches/v0/openhands/app_server/app.py` |
| Server sandbox push (P2) | `.pockethands-patches/v0/openhands/server/push/` |
| App model + service | `pockethands/lib/features/settings/notify/` |
| App screen | `pockethands/lib/features/settings/notify/notify_settings_screen.dart` |
| App hub promo | `pockethands/lib/features/settings/settings_hub/settings_hub_screen.dart` |
| App home affordance | `pockethands/lib/features/home/` |
| App chat branch chip | `pockethands/lib/features/conversations/` |
| Route registration | `pockethands/lib/app.dart` |

---

*Build spec: `docs/GOCODE_NOTIFY_ENHANCEMENT_PRD_2026-06-02.md`. Base product:
`docs/GOCODE_NOTIFY_MCP_PRD_2026-05-31.md`.*
