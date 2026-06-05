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
