---
tags: [project-doc, pockethands, gocode, autopilot, ralph, ide, mcp, notify, remote-launch]
date: 2026-06-05
status: planned
---

# PocketHands — Remote Autopilot Launch (fire a server-side loop from your IDE)

## 0. TL;DR / Problem statement

Today a user can fire an **Autopilot loop** (an autonomous Ralph build loop) from
**inside the phone app** — describe a task, GoCode synthesizes a PRD, and the
loop runs on the user's own server in their isolated sandbox until done, pinging
the phone when finished or blocked (see `GOCODE_FEATURE_CATALOG.md` §3).

What you CANNOT do today is **start that same server-side loop from your desktop
IDE** (Cursor / Claude Code / OpenCode). The desktop side only has
`@trygocode/notify` — it can *ping your phone when your local agent finishes*,
but it cannot **hand a job off to your GoCode server** so the work continues
after you close your laptop.

This PRD closes that gap. The headline use-case (feature-catalog item #12):

> You're on your computer, mid-flow in Cursor/Claude. You realise the next task
> is a big multi-step build you don't want to babysit. Instead of leaving your
> laptop open all night, you type one thing in your IDE — and GoCode **spins the
> Autopilot loop up on YOUR server**. You **shut your laptop and walk away.** The
> loop runs server-side in your isolated sandbox; it appears in the phone app
> where you can monitor it live; and your phone **buzzes when it's done** (or when
> it needs you). It is *exactly* the same as firing Autopilot from the app —
> except you kicked it off from the comfort of your desktop IDE, mid-session.

**The deliverable is a thin "launch" capability across all three surfaces a
desktop agent uses** — a CLI command, an MCP tool, and the skills/rules that
teach Cursor/Claude/OpenCode to use it — plus the **server bridge** that lets a
headless desktop machine (authed by a `gck_` notify key, NOT a browser JWT)
start a per-user, isolated server-side Ralph loop, and the **app monitoring
surface** so that loop shows up on the phone like any other Autopilot run.

### The one-sentence pitch (for marketing)

**"Hand off the heavy build to your server, right from your IDE — close your
laptop, the work keeps going, your phone tells you when it's done."**

## 1. Why this is genuinely new (and what it builds on)

This is **not** in any existing PRD. It is adjacent to three shipped/planned
pieces and reuses their plumbing — but the *launch-a-loop-from-the-desktop*
capability itself does not exist yet:

| Existing piece | What it does today | What this PRD adds |
|---|---|---|
| **`@trygocode/notify` CLI + MCP** (`tools/gocode-notify/`) | Desktop → phone **push** only (`send`, `on-stop`, MCP `gocode_notify`). Authed by a scoped `gck_` key. | A NEW `launch` command + a NEW MCP tool that **start a server-side loop**, reusing the same `gck_` creds + server-resolution. |
| **Ralph remote API** (`.pockethands-patches/v0/openhands/server/routes/ralph.py`) | `/api/v1/ralph/synthesize` (message → PRD → auto-start) and `/start` (PRD → loop) — but **JWT-authed**, and the `openhands-conversation` runner needs the inbound **30-day OAuth JWT** as `RALPH_OH_JWT`. | A NEW launch path that accepts a **`gck_` key** (headless desktop auth) and bridges it to a per-user loop — the missing auth seam. |
| **Notify pairing** (`notify_routes.py`, `gck_` keys) | `/pair/start` (JWT, app) + `/pair/claim` (CLI) mint a per-user `gck_` key bound to `user_id`. `/notify/send` resolves the key → `user_id`. | Reuse the SAME key + the SAME `key_hash → user_id` binding to authorize a loop launch. No new pairing flow. |

> **Relationship to the IDE Chat-Link PRD** (`FUTURE_PRD_IDE_CHAT_LINK.md`): that
> PRD streams a *read-only transcript* of your IDE chat up to the phone (a
> continuity/viewing feature, with a heavy supply-chain-trust design around the
> separate `@trygocode/sync` package). **This PRD is the opposite direction and a
> different thing**: it does not read your chat — it **starts a fresh, isolated
> server-side build** from an explicit task you hand it. The two compose (you
> could one day "continue this synced chat as a remote Autopilot loop"), but this
> PRD stands alone and ships in the base `@trygocode/notify` package because it
> reads NO conversation content (see §6 trust boundary).

## 2. Scope

### IN scope

- **Server:** a new launch endpoint that a `gck_`-keyed headless machine can call
  to start a per-user, isolated Ralph/Autopilot loop from a plain task message
  (synthesize → loop) OR a supplied PRD. Resolves the owning `user_id` from the
  key binding ONLY (never the body). Solves the `gck_`-key → loop-credential
  bridge (§3).
- **CLI:** `gocode-notify launch` (alias `autopilot`) — pair-aware, reuses
  `~/.gocode/credentials`, posts the task + repo context to the launch endpoint,
  prints the loop id + a deep link, exits cleanly. Non-blocking, no babysitting.
- **MCP tool:** a NEW `gocode_launch_autopilot` tool on the existing
  `gocode-notify mcp` stdio server, so the desktop agent (Cursor/Claude/OpenCode)
  can fire a remote loop **as a tool call** mid-session.
- **Skill + rule:** a Cursor skill + a Claude skill + an `AGENTS.md`/rule snippet
  that teach the desktop agent *when* and *how* to offload a big task to the
  server ("the user wants this to run after they close their laptop").
- **App monitoring surface:** the launched loop appears in the phone app's
  Active Runs / Autopilot surfaces like any app-launched loop, with live stream,
  progress, stop, and answer-question, and the standard completion/halt push.
- **Origin labelling:** the loop is tagged `origin: ide-launch` (+ which IDE) so
  the app + notifications can say "Autopilot (launched from Cursor)".

### OUT of scope (guardrails)

- **NOT** running the user's *local* IDE agent on the server (we don't lift
  Cursor's model/tool state — that's the same impossibility called out in the
  Chat-Link PRD §1). We start a **fresh server-side loop** from an explicit task.
- **NOT** reading or uploading the IDE conversation transcript (that's the
  separate `@trygocode/sync` companion + Chat-Link PRD). This launch reads only
  the explicit task string + optional repo/branch the user hands it.
- **NOT** a new pairing/login flow — reuse the existing `gck_` notify pairing.
- **NOT** a new fan-out/concurrency engine (that's Dynamic Workflows). This is
  the *existing* deep/sequential Autopilot loop, launched remotely.
- **NOT** widening `OPENHANDS_ALLOWED_GITHUB_LOGINS` — same tight allow-list; the
  launch endpoint is per-user isolated like every other endpoint.

## 3. Server design — the `gck_`-key → loop bridge (the crux)

Read these before writing code:
- `.pockethands-patches/v0/openhands/server/routes/ralph.py` — the JWT-authed
  `/start` + `/synthesize` + `_spawn_loop` (the loop-launch internals).
- `.pockethands-patches/v0/openhands/server/push/notify_routes.py` — the `gck_`
  pairing + `_require_api_key_user` (the headless-machine auth path).
- `.pockethands-patches/v0/openhands/server/push/models.py` — `AgentApiKey`
  (`key_hash → user_id` binding).

### 3.1 The core problem to solve

`/api/v1/ralph/synthesize` and `/start` authenticate with a **30-day OAuth JWT**
and — for the default `openhands-conversation` runner — **reuse that same JWT as
`RALPH_OH_JWT`**, the credential the spawned loop uses to drive the user's own
per-user OpenHands conversation/sandbox (`ralph.py` `_inbound_bearer_jwt` →
`_spawn_loop(oh_jwt=...)`). A headless desktop machine paired via notify has a
`gck_` key, **not** a JWT — and a `gck_` key cannot drive an OpenHands
conversation. **This mismatch is the whole engineering problem.** Three options:

| Option | Mechanism | Verdict |
|---|---|---|
| **A. Mint a short-lived OH JWT server-side from the `gck_` key** | Launch endpoint resolves `gck_` → `user_id`, then mints a scoped, short-TTL OH JWT for that `user_id` and passes it to `_spawn_loop` as `oh_jwt`. | ✅ **ADOPT.** Clean: the desktop never holds an OH JWT; the server bridges the identity it already trusts (the key binding) into the loop credential. Mirrors how the app's own JWT flows today, just minted from the key instead of carried. |
| **B. Require the desktop to also hold an OH JWT** | Desktop pairs a second time to obtain a JWT and passes it. | ❌ REJECT — second pairing flow; puts a 30-day OH JWT on every headless box (blast radius); defeats "reuse notify creds." |
| **C. Run the loop under a non-conversation runner** (`python`/`claude-tmux`) | Launch with a runner kind that needs no OH JWT. | ❌ REJECT as the default — loses the per-user MCP set + isolated sandbox that make Autopilot "theirs"; `claude-tmux` is Mac-only; `python` has no MCPs/skills. (Allowed as an explicit override, §3.4.) |

**Adopted: Option A — server-side mints the loop credential from the trusted key
binding.** The desktop proves identity with the `gck_` key it already has; the
server, which alone can mint OH identity tokens, derives the loop's `RALPH_OH_JWT`
for the bound `user_id`. The desktop is never handed a long-lived OH JWT.

> **D1 (token minting).** The mint MUST produce a token with `sub: github:<id>`
> for the **bound user only**, short TTL (e.g. ≤ the loop's expected wall-clock,
> capped at 24h), scoped to the ralph/conversation surface. It is passed to
> `_spawn_loop` in-process and into the spawned loop's env (same as today) —
> **never returned to the desktop, never logged, never persisted** beyond the
> loop's own ephemeral env (matching the existing `RALPH_OH_JWT` discipline).
> If the server cannot mint such a token (machinery unavailable), the launch
> returns a clear `503 mint_unavailable` rather than degrading silently.

### 3.2 New endpoint

Add to the **notify router** (`/api/v1/notify`, `gck_`-authed) — NOT the ralph
router (which is JWT-authed) — because the *authentication* is the `gck_` key.
The endpoint then calls *into* the ralph supervisor internals.

```
POST /api/v1/notify/launch
```

Auth: a scoped `gck_…` Bearer key, resolved to its bound `user_id` via the SAME
`_require_api_key_user` path `/notify/send` uses. The `user_id` is NEVER taken
from the body (`extra="forbid"`).

Body schema (`extra="forbid"`):

```jsonc
{
  // Exactly one of `message` OR `prd_markdown` is required.
  "message": "Refactor the auth module to use sessions, add tests",  // → synthesize → loop
  "prd_markdown": "<base64>",          // OR a pre-written checkbox PRD → loop
  "prd_filename": "my-prd.md",         // optional, when prd_markdown given
  "selected_repository": "owner/repo", // optional repo context for synthesis/target
  "branch_suffix": "remote-autopilot", // optional branch suffix
  "runner_kind": "openhands-conversation", // optional override (default below)
  "model_override": "My GPT-5 Profile",    // optional LlmProfile name
  "origin": "ide-launch",              // server-forced; see §3.3 (label only)
  "ide": "cursor"                      // optional free-text label: cursor|claude_code|opencode
}
```

Behaviour:
1. Resolve `user_id` from the `gck_` key (401 if revoked/unknown — reuse the
   existing key-auth failures).
2. Validate: exactly one of `message`/`prd_markdown` (422 otherwise). If
   `prd_markdown`, decode + `_require_checkboxes` (reuse `ralph.py` helpers).
3. **Mint the loop OH JWT** for `user_id` (§3.1 Option A / D1). On failure →
   `503 mint_unavailable`.
4. Resolve the effective runner kind (default `openhands-conversation`) + model
   (override → user's "Default Ralph Wiggums Loop Model" → active profile),
   reusing the SAME resolution `_spawn_loop` already does.
5. For `message`: run the SAME `synthesize_prd_markdown` path as `/synthesize`
   (deterministic fallback PRD on LLM failure — never 5xx). For `prd_markdown`:
   use it directly.
6. Pick the loop's `project_id` (== conversation id). For an IDE-launched loop
   there is no originating app conversation, so the server **generates a fresh
   conversation id** server-side and uses it as `project_id` (so the app's
   existing `projectId == conversation id` invariant holds and the loop shows up
   as a normal conversation — see §5).
7. Call `_spawn_loop(...)` with the minted `oh_jwt`, the resolved kind/model,
   and `origin`/`ide` stamped into the loop's owner/state metadata (§3.3).
   Register the project owner (`_register_project_owner`) to `user_id` so a later
   `/api/v1/ralph/notify` push is authorized (existing AUTHZ path).
8. Return `202 { loop_id, project_id, conversation_id, prd_title, origin,
   deep_link }` where `deep_link` opens the conversation/Autopilot view in the
   app (e.g. `gocode://conversation/<id>` or the https deep-link the app honours).

### 3.3 Origin labelling (so the app + pushes say "from Cursor")

Stamp `origin: "ide-launch"` and `ide: "<label>"` into the loop's state/owner
metadata at spawn (a small additive field — do NOT break existing readers).
- The app's Autopilot/Active-Runs tile reads it to badge "Launched from Cursor".
- The completion/halt push (existing `/api/v1/ralph/notify` → `send_ralph_event`)
  carries the origin so the banner can read "Autopilot (from Cursor) — done".
- `ide` is a sanitized free-text label (max 32 chars), NOT an enum — new IDEs
  shouldn't need a server change. Unknown/blank → omit the "from X" suffix.

### 3.4 Hard isolation invariants (inherited, non-negotiable)

1. **`user_id` resolves from the `gck_` key binding ONLY** — never the body. A
   key minted for user A can NEVER launch a loop that runs as / pushes to user B.
   (`extra="forbid"` blocks any smuggled `user_id`.)
2. **The minted OH JWT is for the bound user only**, short-TTL, never returned to
   the caller, never logged/persisted (D1).
3. **The loop runs in the bound user's existing JWT-isolated docker sandbox**
   with their per-user MCP set — identical isolation to an app-launched loop.
4. **Rate-limit launches**: max N launches per key per window (mirror the
   `/pair/claim` rate-limit helper) — a leaked key cannot spin up unbounded
   server loops. Suggested: 10 launches / 10 min / key. Over-limit → `429`.
5. **Respect the same `ralph:start` permission gate** the JWT path enforces
   (`require_ralph_permission`) for the resolved `user_id`.
6. **`runner_kind` override is validated** against `_VALID_RUNNER_KINDS`; a
   non-conversation kind that needs no OH JWT is allowed but still per-user
   isolated. Default stays `openhands-conversation`.

## 4. Desktop surface — CLI + MCP tool + skill + rule

The desktop agent has three ways to reach the server; we wire all three so the
feature works whether the user types a command, the agent calls a tool, or a
rule nudges the agent to offload. **All three funnel through the same internal
`launch()` function** (mirroring how `send()` backs the CLI + MCP today).

Read these before writing code:
- `tools/gocode-notify/src/cli.ts` — the CLI dispatcher (`COMMANDS`, `runAsync`).
- `tools/gocode-notify/src/mcp.ts` — the stdio MCP server (`TOOLS`, handlers).
- `tools/gocode-notify/src/send.ts` / `creds.ts` — the shared internals
  (`resolveServerUrl`, the `gck_` key read, the non-blocking send contract).
- `tools/gocode-notify/src/setup.ts` + `cursor.ts`/`claude.ts`/`opencode.ts` —
  per-runtime config writers (where the rule/skill snippet gets installed).

### 4.1 New internal `launch()` (shared core)

A new module `tools/gocode-notify/src/launch.ts` exporting `launch(opts)` that:
- Reads `~/.gocode/credentials` (the `gck_` key) via the same path as `send()`.
- Resolves the server URL (`resolveServerUrl` — same precedence: flag → env →
  creds → default).
- POSTs to `/api/v1/notify/launch` with `{message | prd_markdown, ...}` +
  `origin: "ide-launch"` + the detected `ide` label.
- Returns `{ ok, loop_id?, project_id?, deep_link?, error? }`.
- **Auto-detects the IDE label** from the env the hook/agent runs in (Cursor sets
  `CURSOR_*`, Claude Code sets `CLAUDE_*`, OpenCode its own) — best-effort, label
  only, falls back to `"ide"`.

### 4.2 New CLI command `gocode-notify launch`

Add `launch` to `COMMANDS` + `runAsync`:

```
gocode-notify launch "<task>" [--repo owner/repo] [--branch suffix]
                              [--prd-file path.md] [--model "Profile"]
                              [--runner-kind openhands-conversation]
                              [--server URL] [--agent-driven]
  # alias: gocode-notify autopilot "<task>"
```

Contract:
- Positional task string → `message`. `--prd-file` (read + base64) →
  `prd_markdown` (mutually exclusive with a task string; usage error if both).
- On success: print the loop id + the deep link + "Running on your GoCode server
  — close your laptop; your phone will buzz when it's done." Exit 0.
- On failure (not paired / unreachable / 4xx): print a clear actionable error
  (e.g. "not paired — run `gocode-notify login`") and exit non-zero. **Unlike the
  fire-and-forget `send`/`on-stop` hooks, `launch` is an interactive, explicit
  user action** — so it reports real failures with a non-zero exit (like `test`),
  and does NOT queue to the offline outbox (a stale launch surfacing hours later
  would be surprising and possibly duplicate work).
- `--agent-driven` emits one JSON step line (so an installer/agent can parse it).

### 4.3 New MCP tool `gocode_launch_autopilot`

Add a THIRD tool to `mcp.ts` `TOOLS` (keep the count low + the description
sharp so the agent doesn't over-call). Schema:

```jsonc
{
  "name": "gocode_launch_autopilot",
  "description":
    "Hand a LARGE, multi-step coding task off to the user's GoCode server to run "
    + "as an autonomous Autopilot loop — so it keeps running after the user closes "
    + "their laptop, and their phone is notified when it's done. Call this ONLY "
    + "when the user EXPLICITLY asks to offload/hand-off work to their server or to "
    + "run something in the background / overnight / after they close their machine "
    + "(e.g. \"run this on the server\", \"do this overnight\", \"hand this off so I "
    + "can shut down\"). Do NOT call it for normal tasks you can do right here — "
    + "those stay in this IDE session.",
  "inputSchema": {
    "type": "object",
    "properties": {
      "task":  { "type": "string", "description": "Plain-language task for the server loop to build. Required." },
      "repo":  { "type": "string", "description": "Optional owner/repo context for the loop." },
      "branch":{ "type": "string", "description": "Optional branch suffix the loop pushes to." }
    },
    "required": ["task"],
    "additionalProperties": false
  }
}
```

Handler `handleLaunch(args, deps)`:
- Validates `task` (required, non-empty) → `errorResult` if missing.
- Calls the shared `launch()` with `source/origin: ide-launch` + detected `ide`.
- On success returns a text result with the loop id + deep link + the
  "running on your server, you'll be pinged" line so the agent can relay it.
- On failure returns `errorResult` with the actionable message (re-pair hint).
- Like the notify tool, it does NOT queue offline — a remote launch is explicit
  and must report real failures to the agent.

### 4.4 Skill (Cursor + Claude) + rule snippet

The agent needs to *know when to offload*. Ship guidance on all three surfaces
`setup` already writes to (Cursor rule, Claude skill, OpenCode config):

- **Trigger phrases** (teach the agent to reach for `gocode_launch_autopilot`):
  "run this on the server", "do this overnight", "hand this off", "I'm closing my
  laptop, keep going", "offload this", "kick this off on GoCode", "fire an
  Autopilot loop for this".
- **What it does** (one paragraph the agent can relay): "This starts an
  autonomous build loop on your own GoCode server in your isolated sandbox. It
  runs after you close this IDE; you can monitor it in the GoCode phone app and
  you'll get a push when it finishes or needs you."
- **Guardrails the rule states explicitly:**
  - Only offload when the user EXPLICITLY asks to run it elsewhere/in the
    background — never silently move a task off the local session.
  - Offload is for BIG/long tasks (multi-step builds), not quick edits.
  - The server loop is a FRESH agent with NO access to the local IDE's open
    files / unsaved state — so the agent must pass a **self-contained task
    description** (and a repo) the server can act on from a clean checkout. Tell
    the user if the task depends on local uncommitted state ("commit/push first,
    then I'll hand it off").
  - After launching, tell the user the loop id + that they can watch it in the
    app + that they'll be pinged — then stop (don't keep "working" locally on a
    task that's now running on the server).

Install the snippet via the existing `setup.ts` per-runtime writers
(`cursor.ts` rule block, `claude.ts` skill, `opencode.ts`) so a single
`gocode-notify setup` wires notify + launch guidance together. The snippet text
lives in a new `rule-content.ts` export (reuse the existing rule-content module).

## 5. App monitoring surface (the loop shows up on the phone)

Because the launch endpoint generates a real conversation id and spawns through
the SAME `_spawn_loop` path as an app-launched loop, **the loop is already a
first-class Autopilot run on the server** — the app's existing Ralph/Autopilot
surfaces should pick it up with minimal client work. Read:
- `pockethands/lib/features/active_runs/active_runs_screen.dart`
- `pockethands/lib/screens/ralph_dashboard_screen.dart` /
  `ralph_stream_screen.dart` / `ralph_progress_screen.dart`
- `pockethands/lib/services/ralph_api.dart`

Client work required:
1. **Discovery — the loop must appear without the app having started it.** Today
   the app knows about loops it launched (it holds the conversation id). An
   IDE-launched loop's id was generated server-side, so the app needs to
   **discover** it. Add a lightweight `GET /api/v1/ralph/active` (JWT-authed,
   per-user) that lists the caller's currently-running loops (id, origin, ide,
   prd_title, status, started_at), and have the Active Runs screen merge those
   in. (Server already tracks running loops via the supervisor + per-project
   `state.json` / `owner.json`; this is a read-only projection of what exists.)
2. **Origin badge** — render "Launched from Cursor/Claude/OpenCode" on the
   Active Runs tile + at the top of the stream/progress screens, from the
   `origin`/`ide` metadata (§3.3).
3. **Deep link** — the completion/halt push deep-links into the conversation /
   Autopilot view for that loop (the push path already carries the project id;
   add the origin so the banner reads correctly).
4. **Full parity** — once discovered, the loop uses the EXISTING stream / status
   / progress / stop / answer-question screens unchanged (no new monitoring UI —
   that's the point: it's just an Autopilot run that happens to have been fired
   from a desktop).

## 5.5 Shipping the update — auto-publish to npm (the `npx` deploy)

The new `launch` command + `gocode_launch_autopilot` MCP tool live in the
**already-published** `@trygocode/notify` package (current `latest` = `0.1.6`,
authed npm publisher is live). Today the npm publish is a **manual** step
(`npm version` + `npm publish`; see `docs/GOCODE_NOTIFY_MANUAL_STEPS.md` §5 and
`pockethands/docs/POCKETHANDS_DEPLOY_RUNBOOK.md` §2). This PRD makes the publish
**automatic** so that when the Ralph loop finishes building `launch`, a new
version is pushed to npm and `npx @trygocode/notify@latest` immediately serves
it — no human npm step.

### Design: tag-triggered GitHub Actions publish (adopted)

| Option | Mechanism | Verdict |
|---|---|---|
| **A. GitHub Actions on a version-tag push** | Pushing a `notify-v*` git tag triggers a workflow that builds + tests + `npm publish` using an `NPM_TOKEN` repo secret. | ✅ **ADOPT.** Standard, auditable, secret never leaves CI, decoupled from the loop's git identity. The loop just bumps the version + pushes the tag (a normal git op it already does). |
| **B. Ralph loop runs `npm publish` directly** | The loop bumps + publishes from the build host using its local npm login. | ❌ REJECT as the default — couples publish to whatever host/login the loop runs on; an automation token on the build host has wide blast radius; harder to audit. (Kept as a documented fallback only.) |
| **C. Publish on GitHub Release** | Workflow fires on Release creation. | ⚠️ Viable but adds a manual Release step — defeats "fully automatic." Tag-push (A) is strictly simpler. |

### What the workflow does (`.github/workflows/notify-publish.yml`)

Triggered on `push` of tags matching `notify-v*.*.*`:
1. Checkout, set up Node 18+ (matches `engines.node`).
2. `cd tools/gocode-notify && npm ci`.
3. `npm run build` + `npm test` + `npm run typecheck` — **publish ONLY if green**
   (a failing build/test must NOT publish a broken package).
4. **Guard:** assert the git tag version == `package.json` `version` (fail loudly
   on mismatch so a stale tag can't publish the wrong version).
4b. **Version single-source guard (fixes a real shipped bug):** the CLI's
   `src/version.ts` currently hardcodes `VERSION` and has **drifted** —
   published `@trygocode/notify@0.1.6` reports `--version` as `0.1.3` because
   `version.ts` was never bumped. The workflow (and the T14 bump step) MUST keep
   `version.ts` in lockstep with `package.json` — either (preferred) generate
   `version.ts`/read the version from `package.json` at build time, or assert
   `VERSION === package.json.version` and fail the publish on mismatch. No release
   may ship a `--version` that disagrees with the npm version again.
5. **Idempotence guard:** if that exact version is already on npm
   (`npm view @trygocode/notify@<v>`), skip publish with a clear log line (so a
   re-run / re-pushed tag is a no-op, not an error).
6. `npm publish --access public` using `NODE_AUTH_TOKEN` from the `NPM_TOKEN`
   repo secret. Provenance (`--provenance`) enabled for supply-chain trust.

### What the Ralph loop does at end-of-PRD (the auto part)

As the final build step (a tracker task), the loop:
1. Bumps `tools/gocode-notify/package.json` `version` (minor bump — `launch` is a
   new feature: `0.1.6 → 0.2.0`), updates the README/changelog line.
2. Commits, and **creates + pushes the `notify-v0.2.0` tag** — which fires the
   publish workflow above. (The loop already auto-commits + pushes; tagging is
   one extra `git tag` + `git push --tags`.)
3. Net effect: the loop finishes → tag pushed → CI publishes → within minutes
   `npx @trygocode/notify@latest setup` serves the version WITH `launch`. The
   user just re-runs setup on their machine (§5.5 "installing the update").

### Operator one-time setup (human, documented — not loop work)

- Create an **npm granular access token** (Read+Write, scoped to `@trygocode/notify`)
  and add it as the `NPM_TOKEN` repo secret in GitHub. (This is the only human
  gate; documented in `GOCODE_NOTIFY_MANUAL_STEPS.md` as a new §5b.) Without it
  the workflow fails closed (no publish) — it never publishes unauthenticated.
- **Token creation is a human-only credential step (do NOT attempt to automate it).**
  Verified 2026-06-05: npm gates token creation behind the account password + 2FA
  (the `npm token create` CLI prompts for the password) AND npmjs.com sits behind a
  Cloudflare **Turnstile** that blocks *every* automated browser — debug-Chrome
  headed, dedicated-profile **headless**, and a dedicated profile is logged out of
  npm anyway. So an agent cannot mint the token; the operator creates it in their
  real browser and hands it over. The agent CAN then set the GitHub secret via
  `gh secret set NPM_TOKEN < file` (no browser needed; `gh` is logged in).
- **Browser-automation note (applies to any agent doing browser work in this repo):**
  **prefer headless** (`agent-browser --profile <dir>`, headless by default) and
  only fall back to a headed/debug browser if a bot-wall (Turnstile/captcha) or a
  login that needs the user's secret genuinely requires it. Headless is the default
  for non-interactive console work; headed is the exception, not the rule.

### Installing the update on a machine (what the user does to test)

Because `npx @trygocode/notify@latest` always resolves the newest published
version, **the user re-runs the same one-liner** to pick up `launch`:

```bash
# Pick up the newest published version (clears any npx cache of an older one):
npx @trygocode/notify@latest setup            # re-pairs (idempotent) + writes launch rule/MCP
# or, if installed globally:
npm install -g @trygocode/notify@latest
gocode-notify launch "build me X"             # the new command
```

> **Until `launch` is published** (i.e. right now, pre-build), the latest
> published version `0.1.6` is notify-only. Installing it today lets the user
> test pairing + notify + the existing MCP tools in Cursor; `launch` appears
> after the loop ships `0.2.0`.

## 6. Trust boundary — why this ships in the BASE `@trygocode/notify` package

The Chat-Link PRD (`FUTURE_PRD_IDE_CHAT_LINK.md`) deliberately puts transcript
*reading* in a SEPARATE `@trygocode/sync` package because "read your whole chat
and POST it somewhere" is structurally a supply-chain-exfiltration shape.

**This feature is categorically different and is safe in the base package**:
- It reads **NO conversation content** — only the explicit task string the user
  hands it (typed into a command or passed by the agent on an explicit request).
- It does not walk `~/.cursor` / `~/.claude` stores. It touches only
  `~/.gocode/credentials` (the `gck_` key it already uses for notify).
- It POSTs to the user's OWN configurable GoCode server (same `DEFAULT_SERVER`
  override discipline as notify — never hardcode the author's box for the world's
  installs).
- It is an **outbound action the user explicitly initiates**, not a passive
  end-of-turn data harvest.

So `launch` lives in the base package alongside `send`/`on-stop`. The base
package's README "this package never reads your conversation content" promise
**still holds** — `launch` reads a task argument, not your chat.

## 7. Security / privacy checklist

- [ ] `user_id` from the `gck_` key binding ONLY; `extra="forbid"` on the launch
      schema (no smuggled `user_id`).
- [ ] Minted OH JWT: bound user only, short TTL, never returned/logged/persisted.
- [ ] Rate-limit per key (10/10min); over-limit → 429.
- [ ] `ralph:start` permission gate enforced for the resolved user.
- [ ] `runner_kind` validated; default `openhands-conversation`; per-user sandbox.
- [ ] Configurable server URL in the CLI/MCP (no hardcoded author box for the
      open-source package).
- [ ] No conversation transcript read or uploaded anywhere in this path.
- [ ] Deep links sanitized (no injection via `ide`/`prd_title` into the banner).

## 8. Acceptance tracker (Ralph checklist)

> Each box is independently verifiable (tests + lint green per task). The loop
> picks the FIRST unchecked box each iteration — order matters.

<!-- TASKS_START -->
- [ ] (T1) Server — `POST /api/v1/notify/launch` skeleton on the notify router: `gck_`-authed via the SAME `_require_api_key_user` path as `/notify/send`; `extra="forbid"` request schema accepting exactly-one-of `message`/`prd_markdown` (+ optional repo/branch/model/runner_kind/ide); 422 on neither/both; 401 on revoked/unknown key. Unit tests: auth resolution, forbid-extra (422), exactly-one validation, key→user binding (cross-user smuggle rejected).
- [ ] (T2) Server — OH-JWT mint bridge (§3.1 Option A / D1): mint a short-TTL `sub: github:<id>` loop token for the bound user, capped ≤24h, never returned/logged/persisted; `503 mint_unavailable` when machinery is absent. Unit tests: token carries the bound sub only, TTL cap, mint-failure → 503, token never appears in the response body or logs (assert).
- [ ] (T3) Server — wire launch into `_spawn_loop`: synthesize path (reuse `synthesize_prd_markdown` + deterministic fallback PRD, never 5xx) AND direct `prd_markdown` path (decode + `_require_checkboxes`); generate a server-side conversation id as `project_id`; resolve runner kind (default `openhands-conversation`) + model (override → default-ralph-profile → active). Register project owner to the bound user. Returns `202 {loop_id, project_id, conversation_id, prd_title, origin, deep_link}`. Tests: synthesize→start, prd→start, owner registered, fallback PRD on LLM failure.
- [ ] (T4) Server — origin labelling: stamp `origin: "ide-launch"` + sanitized `ide` label into loop state/owner metadata (additive; existing readers unaffected); thread origin into the `send_ralph_event` push payload. Tests: metadata persisted + readable, push carries origin, malicious `ide` sanitized (≤32 chars, no banner injection).
- [ ] (T5) Server — rate-limit + permission gate: max 10 launches/10min/key → 429; `require_ralph_permission(user, 'ralph:start')` enforced. Tests: over-limit → 429, missing permission → 403.
- [ ] (T6) Server — `GET /api/v1/ralph/active` (JWT-authed, per-user): list the caller's running loops (id, origin, ide, prd_title, status, started_at) as a read-only projection of supervisor/`state.json`. Tests: lists only the caller's loops (isolation: user B's loop never returned), shape, empty-list when none.
- [ ] (T7) CLI — shared `launch()` internal (`launch.ts`): reads `~/.gocode/credentials`, `resolveServerUrl`, POSTs `/api/v1/notify/launch`, auto-detects IDE label (best-effort), returns `{ok, loop_id?, deep_link?, error?}`. Unit tests with stubbed fetch/HOME: success, not-paired, unreachable, IDE-label detection.
- [ ] (T8) CLI — `gocode-notify launch` (alias `autopilot`) wired into `COMMANDS`/`runAsync`: task positional → `message`; `--prd-file` → base64 `prd_markdown` (mutually exclusive); success prints loop id + deep link + "close your laptop" line (exit 0); failure → actionable error + non-zero exit; no offline-outbox queueing; `--agent-driven` JSON step. Tests: happy path, both-inputs usage error, failure non-zero, agent-driven line.
- [ ] (T9) MCP — third tool `gocode_launch_autopilot` on the stdio server: schema `{task(req), repo?, branch?}`, sharp "explicit offload only" description; `handleLaunch` funnels through the shared `launch()`; success text result with loop id + deep link; failure `errorResult` with re-pair hint; no offline queueing. Tests: handshake lists 3 tools, handleLaunch success/missing-task/failure.
- [ ] (T10) CLI — install the launch skill/rule snippet via `setup.ts` per-runtime writers (Cursor rule, Claude skill, OpenCode) from a new `rule-content.ts` export (trigger phrases + what-it-does + offload guardrails incl. "fresh server agent, no local file access — pass a self-contained task"). Tests: snippet written to each runtime, idempotent re-run, uninstall removes ONLY our snippet.
- [ ] (T11) App — Active Runs discovery + origin badge: call `GET /api/v1/ralph/active`, merge IDE-launched loops into the Active Runs screen, badge "Launched from <IDE>" on the tile + stream/progress headers; tapping opens the existing stream/progress/stop/answer screens unchanged. Widget tests: badge renders from metadata, IDE-launched loop appears in the list, navigation into existing screens.
- [ ] (T12) App — completion/halt push deep-links into the launched loop's conversation/Autopilot view and the banner reads "Autopilot (from <IDE>) — done/needs you". Test: push with origin routes to the conversation, banner copy, no-origin push still routes correctly (back-compat).
- [ ] (T13) Auto-publish CI: add `.github/workflows/notify-publish.yml` (§5.5) — on `notify-v*.*.*` tag push, `npm ci` + build + test + typecheck in `tools/gocode-notify`, guard tag-version == package version, skip if that version already on npm, then `npm publish --access public --provenance` via the `NPM_TOKEN` secret. Document the operator's one-time `NPM_TOKEN` setup in `GOCODE_NOTIFY_MANUAL_STEPS.md` (new §5b). Verify the workflow YAML lints (e.g. `actionlint` or a dry parse) — no live publish in CI tests.
- [ ] (T14) Version bump + tag as the FINAL build step: bump `tools/gocode-notify/package.json` to `0.2.0` (minor — `launch` is a new feature), update the README/changelog to document the `launch`/`autopilot` command + `gocode_launch_autopilot` tool, commit, and create + push the `notify-v0.2.0` tag so the T13 workflow publishes. (The loop's normal auto-commit/push already covers the commit; this adds the tag push.) Verify `npm pack` produces a tarball whose `dist/src/launch.js` + the new MCP tool are present (local pack check, not a publish).
- [ ] (T15) Docs + catalog: update `GOCODE_FEATURE_CATALOG.md` (flip item #12 from idea → QUEUED/SHIPPED as appropriate, note "ships in `@trygocode/notify` ≥0.2.0") and write a `/docs` summary of the shipped pipeline incl. the auto-publish flow. (Docs-only checkbox — no code.)
- [ ] `flutter analyze` clean; CLI `npm test` + `tsc` green; server `pytest` for the new push/ralph tests green; Sentinel pass; per-user isolation tests (cross-user launch + cross-user active-list) RED-on-leak and currently green.
<!-- TASKS_END -->

## 9. Open questions / risks

- **OH-JWT mint feasibility (T2) is the make-or-break.** If the server cannot
  mint a scoped OH JWT for an arbitrary bound `user_id` in-process, Option A is
  blocked and we fall back to documenting `runner_kind: python` (no OH JWT, but
  no per-user MCPs) as the only headless lane — a degraded experience. Confirm
  the mint primitive exists (or vendor it) EARLY, before building T3+.
- **Fresh-checkout context gap.** The server loop has none of the IDE's local
  state. The rule (§4.4) must make the agent pass a self-contained task + repo,
  and warn the user when the task depends on uncommitted local work. This is a
  product/UX guardrail, not a bug — but mis-set expectations here are the most
  likely source of "it didn't do what I wanted" reports.
- **Billing/concurrency.** Concurrent-loop caps are tier-gated (Business notes);
  an IDE-launched loop counts against the same cap. Surface a clear 409/429 when
  a user hits their concurrency limit, with an upsell-friendly message.
- **Discovery latency.** `GET /ralph/active` is a poll; an IDE-launched loop may
  take a few seconds to appear in the app. Acceptable (the push is the primary
  signal); a pull-to-refresh + the existing status poll cover it.

## 10. Estimated effort

Medium. Server ~2 days (the mint bridge + endpoint + active-list + tests are the
bulk; the loop-spawn reuse is free). CLI/MCP ~1–1.5 days (mirrors the existing
`send`/MCP scaffolding closely). App ~1–1.5 days (mostly reuse of existing Ralph
screens + a discovery call + a badge). CI auto-publish ~0.25 day (one workflow +
the version-bump/tag final step). Treat as its own Ralph PRD.

> **Auto-deploy summary (the user's explicit ask):** the loop ships the update to
> npm **automatically** — it bumps the version, pushes a `notify-v*` tag, and a
> GitHub Actions workflow publishes to npm (T13/T14). The only human gate is the
> one-time `NPM_TOKEN` repo secret. After it ships, `npx @trygocode/notify@latest`
> serves `launch` with no further action.
