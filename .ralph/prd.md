# Pockethands — Ralph-on-Server (`/ralph` from your phone) Build Plan

**Status:** Draft — to be executed by a future Ralph loop, AFTER the main `POCKETHANDS_AGENT_PROVISIONING_PLAN.md` is complete and deployed.

**Created:** 2026-05-19 (during Pockethands provisioning plan finalisation)
**Author:** Joe + Cursor
**Related docs:** `POCKETHANDS_AGENT_PROVISIONING_PLAN.md` (must complete first), and the three Cursor-side skills we're porting verbatim:
- `~/.cursor/skills/ralph/SKILL.md` + `scripts/` (core loop, 11 bash scripts + 2 prompts)
- `~/.cursor/skills/ralph-progress/SKILL.md` + `scripts/report.sh` (morning-after rich report, 16 KB)
- `~/.cursor/skills/ralph-stream/SKILL.md` + `scripts/stream.sh` (live tmux pane capture, 6.5 KB)

**Last updated:** 2026-05-21 — added full `/ralph-progress` and `/ralph-stream` coverage (3 microagents, 6 REST endpoints, 6 MCP tools, 2 dedicated Flutter screens) so all three Cursor skills work identically on phone. **2026-05-21 (late):** rewrote `/ralph-stream` from one-shot snapshot to a **continuous SSE stream with iter-rollover handling** to match the Cursor skill's actual implementation (capture every 3s → diff → emit new lines only; auto-detect tmux session end → print footer → find next iter's session → print header with `M/N tasks complete` + first unchecked task → resume streaming). **2026-05-21 (later still):** T-RP-J4.5 done upstream on Mac — `report.sh --json` now emits the full structured shape (verified against live `.ralph/`: 19/42 tasks, 17 answered questions, 7 hangs, 20 commits, 1 attention item) and `stream.sh --json-events` emits NDJSON events (`header`/`lines`/`footer`/`rollover`/`heartbeat`/`end`) with proper SIGTERM cleanup (verified: TERM signal → final `{"event":"end","reason":"signal_TERM"}` → exit 143). Human-readable modes unchanged so Cursor skills keep working. **2026-05-22:** added full coverage for the **`/ralph-queue` system** that already exists on Mac (`ralph_queue.sh` + `ralph_archive_and_advance.sh` + the standalone `~/.cursor/skills/ralph-queue/` skill). Server gets a 7th microagent, 6 new REST endpoints, the per-project `queue.json` file shape, auto-advance + halt-on-non-clean-finish policy, and a Flutter Queue tab. The whole point: queue 5 PRDs at night, wake up with all 5 done sequentially (or stopped at the first that paused on a question). **2026-05-22 (late):** captured the **queue auto-advance silent-death postmortem** (§7.4) — five compounding bugs that fired ONLY on queue auto-advance (never on a normal `ralph_run.sh` start), all now fixed upstream on Mac. Most load-bearing was a `set -e` leakage from `_common.sh` into `_loop_inner.sh` causing the driver to die silently on its first failed `grep | sort | tail` pipeline over an empty iter dir on a fresh `.ralph/`. Fixes ported to the install-list: `_loop_inner.sh` now has `set +e` after sourcing `_common.sh`; `ralph_archive_and_advance.sh` replaces Bash-4-only `mapfile` with a portable `while IFS= read -r`, validates `ralph_init.sh` produced `config.json`+`state.json`, uses `ralph_detached_spawn.sh` (Python double-fork → PPID=1) instead of `& disown`, and runs a 30s smoke-test waiting for `runner.log` content or a live `loop.lock` PID — if neither appears, writes `state.json.status=failed_to_start` so the watchdog HALTs instead of respawn-looping a broken loop; `ralph_init.sh` swaps the naive `grep '^- \[ \]'` checkbox extractor for a Python multi-line walker that joins indented continuations into single tracker tasks; both watchdog scripts add `failed_to_start` to their skip-list. **The server-side supervisor MUST adopt all five of these fixes verbatim** plus treat `failed_to_start` as a terminal status equivalent to `paused_max_failures` (HALT, no respawn). The silent-death symptom to watch for: "queued loop spawns, `runner.log` stays 0 bytes, no `iter-NNN/` dirs created, watchdog respawns dead PIDs every 60s". **2026-05-22 (latest):** captured the **smart-extension hang watchdog** model that replaces the old hard 30-min kill (§7.5). Previously, `_loop_inner.sh` killed any iter at exactly `HANG_TIMEOUT_SEC` (1800s) regardless of whether the agent was still genuinely productive — costing ~30 min of work per kill on legitimate big-task iterations. The new model: at the 30-min soft ceiling, the watchdog measures whether `agent.log` grew ≥ `HANG_PRODUCTIVE_GROW_BYTES` (1000 bytes) in the last `HANG_PRODUCTIVE_WINDOW_SEC` (60s). If yes → extend by `HANG_PRODUCTIVE_EXTEND_SEC` (1200s / +20 min). Up to `HANG_MAX_EXTENSIONS` (3 extensions), capped at `HANG_MAX_TOTAL_SEC` (5400s / 90 min). Genuinely stuck loops still die at 30 min (idle-stall detector at `HANG_STALL_SEC` 5min unchanged). Productive loops get up to 90 min. **Server-side implications:** five new `loop.hang_*` tunables in `config.json` must round-trip through the server config layer; `/progress` JSON gains an `extensions_granted` array per iter; `/stream` SSE adds an `extension` event so the phone shows real-time "iter is productive, +20min granted" banners; `ralph_runner_claude.sh --total-timeout-sec` is auto-bumped at invocation to `HANG_MAX_TOTAL_SEC + 120`. Iters can now legitimately run 90 min — Flutter UI must NOT treat anything < 90 min as "stuck", and push-notification triggers must not fire on long-running iters that are still productive.

---

## §0 — TL;DR

Add **eleven** slash commands to Pockethands, matching the Cursor-side surface 1:1:

| Group | Commands |
|---|---|
| Core loop | `/ralph`, `/ralph-status`, `/ralph-stop`, `/ralph-answer` |
| Visibility | `/ralph-progress`, `/ralph-stream` |
| **Queue** (NEW in this revision) | `/ralph-queue` (= list), `/ralph-queue-add`, `/ralph-queue-remove`, `/ralph-queue-clear` |
| Archives | `/ralph-review <slug>` (read an archived `.ralph-<slug>/`) |

When typed in a chat, they trigger a long-running **fresh-context Claude Code loop** on the server (WSL) that picks tasks from a PRD, executes them with strict guardrails (test + lint + Sentinel), and self-corrects via a learned-lessons file. The user types one slash command + attaches a PRD on their phone, locks their phone, and walks away. Hours later they open Pockethands and see "RALPH-COMPLETE — 47 iters, 20/20 tasks done, 12 commits, ready for review on `ralph/20260520-0312`."

**With the queue:** the user types `/ralph` once + attaches `auth-prd.md`, then `/ralph-queue-add` + attaches `billing-prd.md`, then `/ralph-queue-add` + attaches `notifications-prd.md`. They lock the phone. Overnight, Ralph completes auth → auto-archives `.ralph/` to `.ralph-auth-refactor/` → spawns a fresh loop on `billing-prd.md` (branching off the dev HEAD that now has the auth commits in it) → completes that → archives → spawns notifications. By morning: three branches merged-ready, three archived `.ralph-<slug>/` dirs with full audit trails. **If any run pauses on a question / hits max-failures / is killed, the queue HALTS** — the user resolves the halted run before the next PRD starts, by design.

**OpenHands equivalent of a Cursor "skill" = a microagent** (`.openhands/microagents/<name>.md` with `triggers:` frontmatter, auto-loaded when the agent sees a matching keyword in the user's message). Each Cursor skill gets a 1:1 microagent counterpart on the server, plus a matching MCP tool the agent calls. This plan provisions **all three Cursor-side Ralph skills** (`ralph`, `ralph-progress`, `ralph-stream`) on OpenHands — same triggers, same UX, same outputs — so the phone experience is symmetric with the Mac experience.

The current Mac implementation (~2500 lines of bash + 2 prompt files) is **mostly portable to the server with the runner backend swapped from `claude-tmux` to `claude-tmux-in-wsl`** (same `claude` CLI, same MCP access — just inside WSL instead of macOS).

**Estimated build effort:** 18-25 hours of Ralph-loop work. Best done AS the first Pockethands feature once the base provisioning is live (great dogfood test).

---

## §1 — Why this is worth building

| Without `/ralph` on phone | With `/ralph` on phone |
|---|---|
| To kick off an overnight Ralph job, you must be at your Mac, awake, with the IDE open. | Type `/ralph` + attach PRD from anywhere (waiting at a doctor's, in bed, on a plane). |
| Mac must stay awake (`caffeinate -d`) for ~8-12 hr; battery/heat impact, blocks other use. | Server is always on (Windows Server 2022 + WSL). Mac can sleep/be off. |
| If you walk away from the Mac during the loop, you can't intervene if it pauses on a question. | Phone notification when ralph pauses → tap to answer → loop resumes. |
| Cursor crashes / IDE updates / Mac reboots → loop dies mid-run. | Server is independent — Cursor/IDE state irrelevant. WSL reboots are rare. |
| Multiple Ralph loops on multiple projects = multiple Mac IDE windows + tmux sessions = chaos. | Multiple loops = multiple OpenHands conversations on the server, each isolated. Status tile per project in Flutter. |
| You forget you started a Ralph loop, leave Mac somewhere. | Always visible in Pockethands; push-notified on completion. |

**Highest-value use case:** you have a multi-hour build task, you're going to sleep, you reach for your phone (not your laptop) on the bedside table, type `/ralph build the auth refactor PRD` + attach the PRD file, drop phone, sleep. Morning: open Pockethands, see "done — review the diff." Same workflow as today on Mac, but no Mac required.

---

## §2 — What "Ralph" actually is (recap, to anchor the rest of this doc)

For an honest plan, we need a shared model of the existing implementation. Source of truth: `~/.cursor/skills/ralph/SKILL.md` + `scripts/*.sh` (2538 total lines, mostly bash).

### 2.1 — File layout of an existing Ralph project (on Mac)

```
<project>/
├── .ralph/                          ← all state lives here, gitignored
│   ├── config.json                  ← runner kind, model, mcps, timeouts
│   ├── prd.md                       ← the build plan (user-provided)
│   ├── tracker.md                   ← flat checkbox list extracted from PRD
│   ├── guardrails.md                ← lessons learned (appended on failure)
│   ├── state.json                   ← {status, pid, iter_count, started_at, last_commit}
│   ├── STOP                         ← sentinel file: presence stops the loop
│   ├── iterations/
│   │   ├── iter-001/
│   │   │   ├── prompt.md            ← exact prompt sent to claude this iter
│   │   │   ├── claude.log           ← full tmux pane scrollback
│   │   │   └── result.json          ← {marker, duration, gates_passed}
│   │   ├── iter-002/...
│   ├── questions/
│   │   ├── pending/Q-<ts>.md        ← questions waiting for the oracle
│   │   ├── answered/A-<ts>.md       ← oracle's answer + reasoning
│   │   └── resolved/                ← original Q after answer
│   └── runner.log                   ← top-level driver log
└── ralph/<timestamp>                ← git branch the loop commits to (NEVER main)
```

### 2.2 — The loop body (verbatim, what each iter does)

```
1. Read .ralph/prd.md
2. Read .ralph/guardrails.md          ← lessons from prior failures
3. Read .ralph/questions/answered/    ← prior decisions made by the oracle
4. Read .ralph/tracker.md, pick the FIRST unchecked task
5. Implement it (full Claude Code tools: Read/Write/Edit/Bash/Grep/Glob/MCP)
6. Run test cmd from config.json     ← must pass
7. Run lint cmd from config.json     ← must pass
8. Call sentinel.review (if significant change) — no Critical findings
9. Check the box in tracker.md
10. Commit with descriptive message
11. Print RALPH_ITER_OK (exit marker) and quit

If ANY gate fails:
  • Do NOT check the box.
  • Append SHORT lesson to guardrails.md (root cause + fix).
  • Revert failing changes (keep working tree clean).
  • Print RALPH_ITER_FAIL and quit.
  • Next iter retries with the new guardrail in context.

If ambiguity arises:
  • DO NOT ask the user.
  • Write question to .ralph/questions/pending/Q-<ts>.md.
  • Print RALPH_QUESTION and quit.
  • Driver spawns oracle (fresh-context agent, possibly different model)
    which answers; next iter reads the answer.
```

### 2.3 — The runner (the part we're swapping out)

The current `ralph_runner_claude.sh` (370 lines) does this per iteration on Mac:

1. **Spawn fresh tmux session** (220×60 pane, in workspace dir)
2. **Launch `claude --permission-mode bypassPermissions`** inside it
3. **Handle the "trust this folder" + "bypass permissions confirmation" prompts** by detecting them in the pane and sending Enter / arrow keys
4. **Wait for Claude TUI to be idle** (no "Thinking...", "Running...", "Compacting" indicators; "❯" prompt glyph at bottom)
5. **Inject the prompt** by telling Claude to read `iterations/iter-NNN/prompt.md` (the prompt itself is too long for `send-keys`)
6. **Watchdog loop**: poll pane every 10s, look for RALPH_* exit marker, idle/total timeouts
7. **Capture last 200 lines of pane** as evidence, print exit marker, kill tmux session

**Key insight for porting:** this runner is OS-agnostic. It needs `tmux`, `claude` CLI, and a workspace directory. **All three exist inside WSL on the Pockethands server already** (or will, after the main provisioning plan completes — `claude` CLI is installed as part of the OpenHands runtime setup).

### 2.4 — The oracle (self-answer mechanism)

When an iter prints `RALPH_QUESTION`, the driver spawns `ralph_answer_question.sh` which:

- Launches a **separate fresh agent** (currently `cursor-agent`, but `claude` works identically) with `prompts/oracle.md`.
- Reads PRD + tracker + guardrails + journal + prior answers (dedupes).
- May call `sentinel.review` for a second opinion on high-stakes decisions.
- Writes answer to `.ralph/questions/answered/` with `confidence` field.
- Next iter reads it and proceeds.

This is the **anti-pause guarantee**: a Ralph loop never blocks on the user. Worst case, the oracle picks a sub-optimal default and the user reviews it morning.

---

## §3 — Why this is feasible (not vaporware)

Honest assessment of the technical assumptions:


| Assumption | Verified? | Notes |
|---|---|---|
| `claude` CLI runs inside WSL Ubuntu 24.04 | ⚠️ Untested but well-documented (Anthropic supports Linux). Install via `npm i -g @anthropic-ai/claude-code`. | One-time `claude` interactive launch + Claude Max login required to cache auth tokens at `~/.config/claude/` inside WSL. |
| `claude` inside WSL can access global MCPs (sentinel, obsidian, mempalace, dbmcp, playwright) via `claude mcp add` | ⚠️ Untested at this scale | The OpenHands provisioning plan already wires these MCPs into the OpenHands runtime container. Adding them to the WSL-host `claude` config separately is straightforward `claude mcp add` calls. |
| `tmux` runs in WSL | ✅ Standard package (`apt-get install tmux`) | Works identically to macOS. |
| OpenHands has REST endpoints for "headless conversations" (driven programmatically, no human in the loop) | ✅ Yes — `POST /api/conversations` + `POST /api/conversations/<id>/events` with an initial task message | Documented in OpenHands source. Already touched by the main provisioning plan. |
| Pockethands Flutter app can receive push notifications when ralph completes/pauses | ⚠️ Requires APNs/FCM setup | Not part of the base plan. Either add (complex) or fall back to polling-while-app-open (simple, slightly worse UX). |
| A loop process kept alive in WSL survives Mac reboots / Cursor crashes / phone-app close | ✅ Yes — WSL processes are independent of Mac. systemd (in WSL2 with `[boot] systemd=true` in `/etc/wsl.conf`) supervises them. | One-time WSL config change. |
| The catalog reconciler (Phase G of main plan) can manage the Ralph supervisor as a "system service" rather than an MCP | ✅ Yes — extend the catalog schema to support `service_type: systemd` entries OR run Ralph supervisor as its own Docker container | Either works; we recommend a dedicated `ralph-supervisor.yml` catalog entry. |

**Failure mode honesty:** the two most likely halt points if we try this without testing:

1. **`claude` CLI not running well in WSL.** Possible: tmux + WSL has been known to have flaky TTY behavior. Mitigation: pre-test on the actual WSL instance before committing to the architecture. If it fails, fallback is to use the **Python runner** (`ralph_runner.py`) which is stdlib-only and goes through an HTTP endpoint (AI2 / 9router / OpenAI) — loses MCP access but gains reliability.
2. **Long-running Claude Max session in WSL hitting subscription rate limits over a multi-hour loop.** Anthropic's Max plan has fair-use limits. A 50-iter overnight loop = ~50 separate Claude sessions; should be fine, but never measured this scale on Linux/WSL specifically. Mitigation: instrument the loop to log token usage + back off if rate-limited.

---

## §4 — Architecture overview

### 4.1 — Component diagram

```
┌──────────────────────────────┐
│ Pockethands Flutter (phone)  │
│                              │
│  Chat input: /ralph build... │──── 1. Slash-command parser detects /ralph
│       + attach PRD.md        │      → calls POST /api/v1/ralph/start
│                              │
│  Dashboard tile:             │──── 2. Polls GET /api/v1/ralph/status?project_id=
│   "Ralph: 12/20 ✓ — 4h23m"   │      every 30s while app open
│                              │
│  Push notification:          │──── 3. APNs/FCM sends when status → completed
│   "Ralph done on auth-PRD"   │      or status → paused_question
└──────────────┬───────────────┘
               │ HTTPS (Tailscale)
               ▼
┌─────────────────────────────────────────────────────────────────┐
│ OpenHands Server (WSL Ubuntu 24.04 on Windows Server 2022)      │
│                                                                  │
│  ┌──────────────────────────────────────────────────────┐       │
│  │ openhands-server (existing) — extended with Phase J  │       │
│  │   /api/v1/ralph/start   → POST                       │       │
│  │   /api/v1/ralph/status  → GET                        │       │
│  │   /api/v1/ralph/stop    → POST                       │       │
│  │   /api/v1/ralph/answer  → POST (resume on question)  │       │
│  └────────────────────────┬─────────────────────────────┘       │
│                           │                                      │
│                           ▼                                      │
│  ┌──────────────────────────────────────────────────────┐       │
│  │ ralph-supervisor (new — systemd or sidecar Docker)   │       │
│  │   • Manages 0..N concurrent loops                    │       │
│  │   • Each loop = a long-running bash process          │       │
│  │   • Owns: ralph_run.sh + _loop_inner.sh + runner.sh  │       │
│  │   • Writes state to /home/claude/openhands-ralph/    │       │
│  │     <project>/<loop-id>/.ralph/                      │       │
│  └────────────────────────┬─────────────────────────────┘       │
│                           │                                      │
│                           ▼                                      │
│  ┌──────────────────────────────────────────────────────┐       │
│  │ Per-iteration tmux session                           │       │
│  │   $ claude --permission-mode bypassPermissions       │       │
│  │     ↓                                                 │       │
│  │   Reads .ralph/prd.md, guardrails.md, tracker.md     │       │
│  │   Calls MCPs: sentinel, obsidian, mempalace, dbmcp,  │       │
│  │              playwright (all via `claude mcp add`)   │       │
│  │   Implements next unchecked task                      │       │
│  │   Runs test + lint + sentinel.review                  │       │
│  │   Commits to ralph/<ts> branch                        │       │
│  │   Prints RALPH_ITER_OK                                │       │
│  │   Exits → tmux session killed → next iter starts      │       │
│  └──────────────────────────────────────────────────────┘       │
└─────────────────────────────────────────────────────────────────┘
```

### 4.1.1 — Slash-command parity matrix (Cursor skill ↔ OpenHands microagent ↔ MCP tool ↔ REST endpoint)

The three Cursor skills the user uses on Mac (`ralph`, `ralph-progress`, `ralph-stream`) each map to exactly ONE OpenHands microagent + ONE MCP tool + ONE backing implementation. Same triggers, same outputs, same UX — just running on the server instead of the Mac.

| Phone command | Cursor skill (Mac source-of-truth) | OpenHands microagent | MCP tool the agent calls | Backing implementation |
|---|---|---|---|---|
| `/ralph <text> [+PRD]` | `~/.cursor/skills/ralph/SKILL.md` | `.openhands/microagents/ralph-commands.md` (triggers: `/ralph`, "kick off ralph", "ralph this", "ralph overnight") | `ralph_start(prd_markdown, branch_suffix?, model_override?)` | `POST /api/v1/ralph/start` → supervisor → `ralph_init.sh + ralph_run.sh --unlimited` |
| `/ralph-status` | (lightweight — also covered by `ralph-progress` skill triggers) | same microagent | `ralph_status()` | `GET /api/v1/ralph/status` → reads `.ralph/state.json` |
| `/ralph-progress` *(rich report)* | `~/.cursor/skills/ralph-progress/SKILL.md` (`scripts/report.sh`, 16 KB) | `.openhands/microagents/ralph-progress.md` (triggers: `/ralph-progress`, "morning report", "how did ralph go", "anything need my attention") | `ralph_progress()` | `GET /api/v1/ralph/progress` → supervisor runs ported `report.sh` against the project's `.ralph/` dir, returns structured JSON (header, progress, recent activity, questions+oracle answers, failed iters with lessons, hangs, sentinel verdicts, commit log, attention items) |
| `/ralph-stream` *(live pane, continuous)* | `~/.cursor/skills/ralph-stream/SKILL.md` (`scripts/stream.sh`, ~6.5 KB) | `.openhands/microagents/ralph-stream.md` (triggers: `/ralph-stream`, `/ralph-tail`, `/ralph-watch`, `/ralph-live`, "show me what ralph is doing", "stream ralph", "watch ralph think") | `ralph_stream(duration_sec?, interval_sec?, lines?)` | `GET /api/v1/ralph/stream?duration_sec=1800&interval_sec=3&lines=80` → **Server-Sent Events** (`text/event-stream`). Supervisor spawns `ralph_stream.sh --json-events` as a long-running subprocess, proxies its stdout line-by-line to the SSE response. Stream emits events: `header` (project + iter + `M/N tasks complete` + first-unchecked task), `lines` (newly-appeared pane lines since last snapshot — never duplicates), `footer` (exit marker when an iter ends), `rollover` (new iter started), `end` (duration cap reached or loop stopped). Strictly project-locked (matches `state.json.current_iter` against `ralph-iter-NNN-*`; never cross-projects). **Read-only — never sends keys**. |
| `/ralph-stop [graceful]` | (no separate Cursor skill — covered by ralph skill docs) | same microagent | `ralph_stop(graceful=true)` | `POST /api/v1/ralph/stop` → touches `.ralph/STOP` (or SIGTERMs supervisor PID) |
| `/ralph-answer <qid> <text>` | (no separate Cursor skill — answered via Cursor's AskQuestion in current Mac flow) | same microagent | `ralph_answer(question_id, answer_markdown)` | `POST /api/v1/ralph/answer` → writes `.ralph/questions/answered/A-<ts>.md`, moves pending → resolved |
| `/ralph-queue` *(= list)* | `~/.cursor/skills/ralph-queue/SKILL.md` (`scripts/ralph_queue.sh`) | `.openhands/microagents/ralph-queue.md` (triggers: `/ralph-queue`, `/ralph-queue-add`, `/ralph-queue-list`, `/ralph-queue-remove`, `/ralph-queue-clear`, "queue ralph", "line up ralph", "schedule next ralph", "ralph next", "what's queued") | `ralph_queue_list()` | `GET /api/v1/ralph/queue?project_id=<id>` → reads `<project>/.ralph/queue.json`, returns entries array |
| `/ralph-queue-add` + PRD attachment | same Cursor skill | same microagent | `ralph_queue_add(prd_markdown, init_args?)` | `POST /api/v1/ralph/queue/add` → writes PRD to `<project>/.ralph/queue/prds/<ts>-<slug>.md`, appends to `queue.json` |
| `/ralph-queue-remove <pos\|id>` | same Cursor skill | same microagent | `ralph_queue_remove(position_or_id)` | `POST /api/v1/ralph/queue/remove` → removes entry by 1-based position OR id |
| `/ralph-queue-clear` | same Cursor skill | same microagent | `ralph_queue_clear()` | `POST /api/v1/ralph/queue/clear` → empties `queue.json` entries |
| (internal — auto-advance) | `ralph_archive_and_advance.sh` invoked from `_loop_inner.sh` post-loop | same microagent surface via `ralph_queue_list()` reflecting new state | n/a (not user-facing) | Internal hook in `_loop_inner.sh`: on `status ∈ {completed, finished}` AND queue non-empty → rename `.ralph/ → .ralph-<slug>/`, init next PRD, propagate remaining queue, spawn detached `ralph_run.sh --unlimited`. On any other terminal status → HALT queue (no archive, no advance). |
| `/ralph-review <slug>` | `~/.cursor/skills/ralph-review/SKILL.md` (if it exists; otherwise reuse ralph-progress against the archive) | (added in a future revision OR shoehorned into `/ralph-progress` with `--archive <slug>` flag) | `ralph_review(archive_slug)` | `GET /api/v1/ralph/review?project_id=<id>&archive=<slug>` → runs `report.sh --json --project-root <project> --ralph-dir <project>/.ralph-<slug>` — same shape as `/ralph/progress` but pointed at an archived dir. **Cosmetic in v1; can ship after the main 11 commands.** |

**Key invariants:**

1. Every Cursor `/ralph-*` command has an OpenHands microagent with the EXACT SAME triggers (plus the natural-language variants from the Cursor SKILL.md frontmatter). Goal: muscle memory transfers cleanly.
2. `/ralph-progress` and `/ralph-status` are NOT the same — `status` is the cheap JSON poll the dashboard tile uses (every 30s while app open); `progress` is the rich morning-after report and ALWAYS runs `report.sh` on the server.
3. `/ralph-stream` is the **only** command that returns a continuous data stream (SSE). It's NOT a one-shot snapshot — it runs for up to `duration_sec` (default 1800s, capped at 3600s), emitting newly-appeared pane lines every `interval_sec` (default 3s, min 2s, max 10s). Snapshots are diffed server-side so only NEW content reaches the client (matches the Cursor skill's behaviour 1:1). Iter rollovers are handled inside the stream: when an iter's tmux session ends, the stream emits a `footer` event with the exit marker, finds the next iter's session, emits a `rollover` + new `header` event (with updated `M/N tasks complete` + first unchecked task), and keeps streaming. Client can disconnect any time; server kills the `ralph_stream.sh` subprocess on disconnect.
4. The Flutter slash-command parser (§6.2 Option A) recognises all twelve commands client-side for instant UX; the microagents (§6.2 Option B) cover the natural-language variants and any new commands added without a Flutter release.
5. **Queue ops always auto-resolve to the current project_id** (from the OpenHands conversation context). The MCP tools NEVER accept a `project_id` override from the user — matches the Cursor skill's "always derived from `$PWD`" invariant and prevents accidental cross-project queue writes.

### 4.2 — Where each thing lives on the server

```
/home/claude/openhands-ralph/                       ← root (chmod 700)
├── bin/                                            ← cloned from ~/.cursor/skills/ralph/scripts/
│   ├── _common.sh
│   ├── _loop_inner.sh
│   ├── ralph_init.sh
│   ├── ralph_run.sh
│   ├── ralph_runner_claude.sh                      ← unchanged from Mac version
│   ├── ralph_mcp_preflight.sh
│   ├── ralph_answer_question.sh
│   ├── ralph_status.sh
│   ├── ralph_stop.sh
│   ├── ralph_questions.sh
│   └── ralph_endpoint.sh
├── prompts/                                        ← cloned from ~/.cursor/skills/ralph/prompts/
│   ├── loop_body.md
│   └── oracle.md
├── templates/
│   └── config.json.tmpl                            ← runner.kind defaults to claude-tmux
├── projects/                                       ← one subdir per active Ralph loop
│   ├── <project-id>/
│   │   ├── workspace/                              ← the actual git repo we're working on
│   │   │   ├── (cloned from GitHub on /ralph start)
│   │   │   ├── .ralph/                             ← state dir (as per §2.1)
│   │   │   │   └── ...
│   │   ├── ralph-supervisor.pid                    ← PID of the ralph_run.sh driver
│   │   └── meta.json                               ← {created_by, github_user, repo_url, ...}
├── logs/                                           ← top-level supervisor logs
└── .env                                            ← CLAUDE_AUTH_TOKEN, etc.
```

### 4.3 — Lifecycle of a single `/ralph` invocation

```
Phone:  user types "/ralph build the auth refactor"
        + attaches auth-refactor-prd.md
   │
   ▼
Flutter: POST /api/v1/ralph/start
        body: { project_id: "openhandapp", prd: "<uploaded base64>", branch_suffix: "auth-refactor" }
   │
   ▼
Server endpoint:
   1. Validates project_id exists in catalog
   2. Validates user has access (GitHub OAuth allow-list)
   3. Saves PRD to /home/claude/openhands-ralph/projects/<project_id>/workspace/.ralph/prd.md
   4. Runs bin/ralph_init.sh inside workspace dir
   5. Runs bin/ralph_run.sh --unlimited (backgrounded, PID written to ralph-supervisor.pid)
   6. Returns { loop_id, status: "running", branch: "ralph/20260520-0312" }
   │
   ▼
Supervisor (now backgrounded):
   while not .ralph/STOP and tracker not all-checked:
     iter_dir = .ralph/iterations/iter-NNN
     write prompt.md (loop body, rendered with current tracker state)
     marker = bin/ralph_runner_claude.sh --prompt-file prompt.md --workspace .
     case marker:
       RALPH_ITER_OK:    iter++ ; continue
       RALPH_ITER_FAIL:  iter++ ; continue (guardrail already appended)
       RALPH_QUESTION:   spawn oracle ; if oracle answers, continue ;
                         if oracle dies, status = paused_question ; push-notify user
       RALPH_ALL_DONE:   status = completed ; push-notify user ; exit
       RALPH_BLOCKED:    status = blocked ; push-notify user ; exit
       (timeout):        consecutive_fails++ ; if >= 5, status = paused_thrash ; exit

---

## §5 — Server-side changes (OpenHands fork)

This is the bulk of the work. Roughly **10-12 hr** of Ralph-loop time.

### 5.1 — File changes summary

| File / dir | Action | Purpose |
|---|---|---|
| `openhands/server/routes/ralph.py` | **NEW** | FastAPI router: `/start`, `/status`, `/progress`, `/stream`, `/stop`, `/answer`, `/queue` (GET), `/queue/add`, `/queue/remove`, `/queue/clear`, `/review` (12 endpoints total — 6 core + 4 queue + `/review` + reserved) |
| `openhands/server/services/ralph_supervisor.py` | **NEW** | Wraps subprocess management for the bash scripts, owns the project registry, also dispatches `report.sh` (progress), `tmux capture-pane` (stream), and `ralph_queue.sh` (queue ops) on demand. Also exposes a `queue_advance_hook(project_id)` entrypoint used by `_loop_inner.sh` on clean finish to invoke `ralph_archive_and_advance.sh` and spawn the next loop. |
| `openhands/server/auth/permissions.py` | EDIT | Add `ralph:start`, `ralph:read`, `ralph:stop`, `ralph:queue:write` permissions (gated by GitHub OAuth allow-list). `read` covers `/status`, `/progress`, `/stream`, `/queue` (GET). `queue:write` covers `/queue/add`, `/queue/remove`, `/queue/clear`. |
| `openhands/server/main.py` | EDIT | Mount the new `ralph.py` router under `/api/v1/ralph` |
| `pockethands/mcp-catalog/ralph-supervisor.yml` | **NEW** | Catalog entry that ensures `/home/claude/openhands-ralph/` is populated + supervisor systemd unit is active |
| `pockethands/scripts/install_ralph_bin.sh` | **NEW** | One-shot script: clones **all four** Cursor skills' scripts from the user's Mac → `/home/claude/openhands-ralph/bin/` on WSL (idempotent). Specifically `~/.cursor/skills/ralph/scripts/*.sh` (includes `ralph_queue.sh` + `ralph_archive_and_advance.sh`), `~/.cursor/skills/ralph-progress/scripts/report.sh`, `~/.cursor/skills/ralph-stream/scripts/stream.sh`, and `~/.cursor/skills/ralph-queue/scripts/*` (if any extra helpers exist there beyond what's symlinked from `ralph/scripts/`). |
| `pockethands/systemd/ralph-supervisor.service` | **NEW** | systemd unit for WSL2 — supervises all active loops, restarts on crash. Crucially, also responsible for re-spawning queued PRDs after a clean finish (the `--unlimited` child process spawned by `ralph_archive_and_advance.sh` must survive the parent loop exiting — same `setsid` / `disown` pattern as the Mac side). |
| `pockethands/.openhands/microagents/ralph-commands.md` | **NEW** | Microagent: triggers for `/ralph`, `/ralph-status`, `/ralph-stop`, `/ralph-answer`; explains how to draft PRDs from freeform descriptions. |
| `pockethands/.openhands/microagents/ralph-progress.md` | **NEW** | Microagent: triggers for `/ralph-progress`, "morning report", "how did ralph go", "anything need my attention". Calls `ralph_progress()` tool, renders the rich report. Mirrors `~/.cursor/skills/ralph-progress/SKILL.md` semantics. **Also surfaces queue state in the report** ("3 PRDs queued, next: billing-prd.md"). |
| `pockethands/.openhands/microagents/ralph-stream.md` | **NEW** | Microagent: triggers for `/ralph-stream`, `/ralph-tail`, "show me what ralph is doing", "watch ralph think", etc. Opens an SSE stream via `ralph_stream()` tool; renders `header`/`lines`/`footer`/`rollover` events into a continuous live log. Mirrors `~/.cursor/skills/ralph-stream/SKILL.md` semantics. **A `rollover` event triggered by queue auto-advance carries `reason: "queue_advance"` and includes the new PRD's slug** so the UI can render a clear "✅ auth-refactor done → starting billing-prd 📋" banner inline. |
| `pockethands/.openhands/microagents/ralph-queue.md` | **NEW** | Microagent: triggers for `/ralph-queue`, `/ralph-queue-add`, `/ralph-queue-list`, `/ralph-queue-remove`, `/ralph-queue-clear`, "queue ralph", "queue a ralph", "queue PRD", "line up ralph", "schedule next ralph", "ralph next", "what's queued", "show ralph queue". Mirrors `~/.cursor/skills/ralph-queue/SKILL.md` 1:1. Explains the per-project isolation (always `$PWD`-relative, never global), the halt-on-non-clean-finish policy, the branch model (each queued PRD branches off current `dev` HEAD so cumulative builds work), and how to attach a PRD to a queue-add command from the phone. |
| `openhands/runtime/tools/ralph.py` | **NEW** | MCP tool wrappers: `ralph_start`, `ralph_status`, `ralph_progress`, `ralph_stream`, `ralph_stop`, `ralph_answer`, `ralph_queue_list`, `ralph_queue_add`, `ralph_queue_remove`, `ralph_queue_clear`, `ralph_review` (11 tools). |
| `tests/integration/test_ralph_endpoints.py` | **NEW** | Integration tests for all endpoints, including: progress JSON shape against a fixture `.ralph/` dir, stream capture against a synthetic tmux session, **queue.json round-trips (add/list/remove/clear), and the auto-advance hook (fake a fixture `.ralph/` with `status: completed` + 2 queue entries → call `queue_advance_hook` → assert `.ralph-<slug>/` archive created, new `.ralph/` initialised, queue propagated minus the popped head, detached child spawned)**. |

### 5.2 — REST endpoint specs

#### `POST /api/v1/ralph/start`
**Request body:**
```json
{
  "project_id": "openhandapp",                  // must exist in catalog
  "prd_markdown": "<base64 of PRD file>",       // required
  "branch_suffix": "auth-refactor",             // optional; appended to ralph/<ts>-<suffix>
  "model_override": null,                       // optional; defaults to config.json default_model
  "max_iter": null,                             // optional; defaults to unlimited
  "runner_kind": "claude-tmux",                 // "claude-tmux" | "python"
  "stack_override": null                        // optional; auto-detected if null
}
```
**Response (200):**
```json
{
  "loop_id": "openhandapp-20260520-031234",
  "branch": "ralph/20260520-031234-auth-refactor",
  "tracker_count": 18,
  "pid": 142857,
  "started_at": "2026-05-20T03:12:34.000Z",
  "status": "running",
  "expected_completion_eta_min": 54         // tracker_count * 3
}
```
**Error responses:**
- `403 Forbidden` — user lacks `ralph:start` permission
- `409 Conflict` — a loop is already running for this project_id (returns the existing loop_id)
- `422 Unprocessable Entity` — PRD has no extractable checkboxes

#### `GET /api/v1/ralph/status?project_id=openhandapp`
**Response (200):**
```json
{
  "loop_id": "openhandapp-20260520-031234",
  "status": "running",                          // running | waiting_for_network | paused_question | paused_thrash | completed | blocked | stopped
  "iter_current": 12,
  "iter_total_done": 11,                        // iters that ended RALPH_ITER_OK
  "iter_total_failed": 1,
  "tracker_done": 11,
  "tracker_total": 18,
  "started_at": "...",
  "last_iter_at": "...",
  "last_commit_sha": "abc1234",
  "last_commit_msg": "Add JWT refresh endpoint",
  "current_iter_log_tail": "<last 30 lines of pane>",   // for live-progress UI
  "pending_questions": [                                // empty unless status=paused_question
    {
      "id": "Q-20260520-040112",
      "summary": "Use HS256 or RS256 for JWT signing?",
      "default_guess": "RS256 (industry standard for distributed systems)",
      "raised_at": "..."
    }
  ],
  "consecutive_failures": 0,
  "runtime_seconds": 12300,
  "last_network_outage_sec": 0,          // 0 if never offline; otherwise duration of last outage
  "current_iter_elapsed_sec": 2734,      // ADDED 2026-05-22: seconds since current iter started (informational, helps Flutter render "iter has been running 45min")
  "current_iter_extensions_used": 1,     // ADDED 2026-05-22: how many smart-extensions the watchdog has granted to the CURRENT iter (0-HANG_MAX_EXTENSIONS); 0 if no extensions used yet OR no current iter
  "current_iter_hang_budget_sec": 3000   // ADDED 2026-05-22: the current effective hang budget for the live iter (1800 base + extensions_used×1200, capped at HANG_MAX_TOTAL_SEC). Flutter UI uses this to render a "Xm remaining" indicator that's accurate even mid-extension.
}
```

**Note on `current_iter_elapsed_sec` ≥ 1800 (added 2026-05-22):** the smart-extension watchdog (§7.5) allows iters to legitimately run up to 90 min (default `HANG_MAX_TOTAL_SEC` = 5400s). The Flutter UI MUST NOT render anything like "stuck" or "hung" purely based on `current_iter_elapsed_sec > 1800`. Use `current_iter_extensions_used` ≥ 1 as the signal "this iter has crossed the soft ceiling but is still productive" (positive, e.g. green badge "📈 Productive, extended"). Only consider hang-like UI when the supervisor explicitly emits status=`paused_thrash`/`blocked` OR a `RALPH_HANG` exit marker appears in the stream.

**Note on `waiting_for_network`:** the loop's per-iter network preflight (in `_loop_inner.sh`) probes the Claude API before each iter starts. If unreachable (DNS/connect/timeout failure), the loop transitions to `waiting_for_network`, sleeps `loop.network.retry_interval_sec` (default 60s), and re-probes — indefinitely. Only `.ralph/STOP` ends this wait. When the API comes back, status → `running` and the iter starts. Additionally, if an iter's agent log shows API-error fingerprints (mid-iter outage), the iter is reclassified `RALPH_API_OFFLINE` and does NOT count against `consecutive_failures` (so a thrash-pause never fires from network issues). The Flutter dashboard should treat `waiting_for_network` as a "soft" state (loop still active, just paused for connectivity) — render with a network icon + outage duration, NOT as an alert/error.

#### `GET /api/v1/ralph/progress?project_id=openhandapp`

Rich morning-after report. Mirrors `~/.cursor/skills/ralph-progress/scripts/report.sh` output, but as structured JSON (the microagent renders it into markdown for the user). The supervisor invokes the ported `report.sh --project-root <workspace> --json` and returns the parsed result.

**Response (200):**
```json
{
  "loop_id": "openhandapp-20260520-031234",
  "header": {
    "project": "openhandapp",
    "branch": "ralph/20260520-031234-auth-refactor",
    "runner_kind": "claude-tmux",
    "started_at": "...",
    "last_active_at": "...",
    "current_state": "running"   // running | waiting_for_network | paused_question | paused_thrash | completed | blocked | stopped
  },
  "progress": {
    "tasks_done": 11,
    "tasks_total": 18,
    "iters_run": 13,
    "last_iter_outcome": "RALPH_ITER_OK"
  },
  "loop_status": {
    "pid_alive": true,
    "stop_file_present": false,
    "blocked_reason": null
  },
  "recent_activity": [                                  // last 5 iter outcomes from runner.log
    { "iter": 13, "outcome": "RALPH_ITER_OK", "task": "Add JWT refresh endpoint", "duration_sec": 187 },
    ...
  ],
  "questions_raised": [
    {
      "id": "Q-20260520-040112",
      "iter": 7,
      "question": "Use HS256 or RS256 for JWT signing?",
      "oracle_answer": "RS256...",
      "oracle_confidence": 0.85,
      "sentinel_verdict": null                         // null | "agreed" | "disputed" + reasoning
    }
  ],
  "failed_iters": [
    { "iter": 5, "task": "Wire JWT middleware", "lesson": "<short root-cause summary>" }
  ],
  "hangs_detected": [
    {
      "iter": 9,
      "killed_at": "...",
      "elapsed_sec_at_kill": 5400,                   // post-2026-05-22: up to 90min (HANG_MAX_TOTAL_SEC) with extensions
      "extensions_granted": 3,                       // post-2026-05-22: how many +20min extensions the smart-watchdog gave before killing
      "kill_reason": "max_total_reached",            // "max_total_reached" | "productivity_check_failed" | "idle_stall" | "user_stop"
      "last_pane_excerpt": "<5 lines>"
    }
  ],
  "extensions_granted_summary": {                    // ADDED 2026-05-22: only present if any iter received an extension this loop
    "total_extensions_granted": 7,                   // sum across all iters
    "iters_with_extensions": [
      {"iter": 13, "extensions_granted": 2, "final_runtime_sec": 4800, "outcome": "RALPH_ITER_OK"},   // productive iter that finished within extended budget
      {"iter": 17, "extensions_granted": 3, "final_runtime_sec": 5400, "outcome": "RALPH_HANG"}       // hit hard cap despite extensions — counted under hangs_detected too
    ]
  },
  "sentinel_reviews": [
    { "iter": 13, "critical": 0, "warning": 1, "info": 3 }
  ],
  "commits": [
    { "sha": "abc1234", "msg": "Add JWT refresh endpoint", "at": "..." },
    ...                                                 // last 20
  ],
  "attention_items": [                                  // 🔴 items needing human action
    {
      "kind": "low_confidence_oracle_answer",
      "iter": 7,
      "summary": "Oracle picked RS256 with 0.65 confidence — review before merging"
    }
  ]
}
```

#### `GET /api/v1/ralph/stream?project_id=openhandapp&duration_sec=1800&interval_sec=3&lines=80`

**Continuous Server-Sent Events stream** of newly-appearing pane content from the currently-running iter, with automatic iter-rollover handling. Mirrors `~/.cursor/skills/ralph-stream/scripts/stream.sh` 1:1. **Read-only — never sends keys to the tmux session.**

This endpoint exists because Cursor's Shell (and any HTTP client) doesn't have a TTY, so `tmux attach` doesn't work. Instead the server runs `tmux capture-pane -p` every `interval_sec`, **diffs against the previous snapshot**, and emits only the new lines as SSE events. The Cursor skill arrived at this design after `tmux attach` failed; the server inherits it directly.

**Implementation:** the supervisor spawns `ralph_stream.sh --json-events --project-root <ws> --interval <s> --lines <n> --duration <s>` as a long-running subprocess. The script's stdout is one NDJSON event per line (instead of the human-readable text it currently emits — see T-RP-J4.5 for the `--json-events` flag). FastAPI proxies each line as one SSE `data:` frame. When the client disconnects (browser close, app background, Flutter screen pop), the supervisor SIGTERMs the subprocess.

**Query params:**
- `duration_sec` (default 1800, min 30, max 3600) — wall-clock cap on the stream; server closes after this.
- `interval_sec` (default 3, min 2, max 10) — seconds between pane captures.
- `lines` (default 80, min 20, max 200) — visible-window cap per capture (after filter, `tail -n <lines>`).

**Response: `text/event-stream`.** Event types:

```
event: header
data: {"iter": 13, "project": "openhandapp", "session": "ralph-openhandapp-iter-013-142857",
       "tasks_done": 26, "tasks_total": 31, "first_unchecked": "Add JWT refresh endpoint",
       "interval_sec": 3, "duration_sec": 1800, "started_at": "..."}

event: lines
data: {"iter": 13, "at": "...", "text": "> Running flutter test...\n> ✓ 42 tests pass\n"}

event: lines
data: {"iter": 13, "at": "...", "text": "> Calling sentinel.review...\n"}

event: footer
data: {"iter": 13, "exit_marker": "RALPH_ITER_OK", "ended_at": "..."}

event: rollover
data: {"prev_iter": 13, "next_iter": 14, "new_session": "ralph-openhandapp-iter-014-142890"}

event: header
data: {"iter": 14, ...}    // new iter's header — same shape as the first header event

event: heartbeat
data: {"at": "...", "elapsed_sec": 245}    // emitted every 30s while no pane changes — keeps proxies/SSE clients alive

event: extension
data: {                                     // ADDED 2026-05-22 (smart-extension watchdog, §7.5)
  "iter": 13,
  "extensions_used": 2,                     // 1-based count after this extension was granted
  "max_extensions": 3,                      // mirrors HANG_MAX_EXTENSIONS from config
  "new_total_limit_sec": 4200,              // budget AFTER this extension (e.g. 1800 base + 2×1200)
  "max_total_sec": 5400,                    // hard cap from HANG_MAX_TOTAL_SEC
  "log_growth_bytes": 3247,                 // how much agent.log grew in the productivity window
  "window_sec": 60,                         // mirrors HANG_PRODUCTIVE_WINDOW_SEC
  "at": "..."
}
// OR, when the productivity check FAILS at the soft ceiling (iter is about to be killed):
event: extension
data: {
  "iter": 13,
  "extensions_used": 2,
  "decision": "denied",                     // present only when an extension was checked-for but denied
  "reason": "productivity_check_failed",    // "productivity_check_failed" | "max_extensions_reached" | "max_total_reached"
  "log_growth_bytes": 312,                  // below HANG_PRODUCTIVE_GROW_BYTES threshold
  "at": "..."
}

event: end
data: {"reason": "duration_cap" | "loop_completed" | "loop_stopped" | "no_session_5min" | "client_disconnect", "at": "..."}
```

**Event ordering invariants:**
- Always start with one `header`.
- `lines` events ONLY contain newly-appeared content (already diffed server-side) — clients can concatenate naively, never dedupe.
- `footer` always precedes `rollover`, which always precedes the next `header`.
- `end` is the LAST event; after `end` the connection closes (HTTP/1.1) or sends `data: [DONE]` (HTTP/2).
- Heartbeats are emitted every 30s of stream idleness to keep load balancers / Cloudflare / Caddy from killing the connection.
- **`extension` events appear AT MOST `HANG_MAX_EXTENSIONS` times per iter** (default 3 — see §7.5). They fire when the smart-watchdog grants OR denies an extension at the soft-ceiling boundary (1800s, 3000s, 4200s, 5400s elapsed). Clients should render them as an inline banner ("📈 Iter 13 is productive — +20 min granted (extension 2/3)") and NOT treat the iter as hung just because elapsed > 30 min. The `decision: "denied"` variant means the iter is about to be killed — the next event will usually be a `footer` with `exit_marker: "RALPH_HANG"`.
- **Source of truth for extension events:** `_loop_inner.sh` writes a structured line to `runner.log` each time the watchdog evaluates a potential extension (`[hang-watchdog] iter=13 extended limit=...→... extensions_used=N/M reason=productive growth=X bytes` OR `[hang-watchdog] iter=13 NOT extended reason=productivity_check_failed growth=X bytes`). `stream.sh --json-events` parses these lines and emits the corresponding `extension` SSE event. **This is part of the T-RP-J4.5 work that needs an upstream patch to `stream.sh`** — it currently emits `lines` for runner.log content but not `extension`. See T-RP-J4.6 below for the spec.

**Error responses (before stream opens):**
- `404 Not Found` — no Ralph loop for this project_id, OR loop exists but no live tmux session AND no driver alive in the last 5 min (loop in `completed`/`stopped` state). Body includes `state` so the agent can suggest `/ralph-progress` instead.
- `429 Too Many Requests` — same project_id already has an active stream connection (we allow exactly 1 stream per project_id per client; phone tabs/screens that backgrounded should close their connection cleanly before opening a new one).

**Security note:** the pane content can contain anything the agent has printed, including secrets if the loop's task involves them. The endpoint is gated by `ralph:read` (same allow-list as `/status`). The Flutter app shows a discreet "contains live agent output" hint above the code block. **The `--json-events` mode on `ralph_stream.sh` preserves the same `filter_pane` rules as the Cursor skill** (drops shell init noise, the Claude banner, the `─────` separator lines, etc.) so secrets that aren't in the pane in the first place aren't leaked.

**Why SSE and not WebSockets:** SSE is one-way (server → client), which matches the read-only nature. It's natively supported in Dart's `http` package via `Stream<List<int>>` and trivially proxyable through Caddy. WebSockets would add bidirectional complexity we don't need.

**Why NOT a polling endpoint (the old design):** the Cursor skill captures+diffs every 3s and prints only new lines. A polling client would have to maintain client-side "previous pane" state and do the diff itself, OR receive duplicated content. SSE pushes the diff state into the server (where it belongs) and the client just appends.

#### `POST /api/v1/ralph/stop`
**Request body:**
```json
{ "project_id": "openhandapp", "graceful": true }
```
Touches `.ralph/STOP`; supervisor finishes current iter then exits. With `graceful: false`, kills the supervisor PID immediately.

#### `POST /api/v1/ralph/answer`
**Request body:**
```json
{
  "project_id": "openhandapp",
  "question_id": "Q-20260520-040112",
  "answer_markdown": "Use RS256. Generate keys via openssl genrsa 4096."
}
```
Writes to `.ralph/questions/answered/`, moves `pending/` → `resolved/`, supervisor's next iter picks it up. Status returns to `running` automatically.

#### `GET /api/v1/ralph/queue?project_id=openhandapp`
**Response (200):**
```json
{
  "project_id": "openhandapp",
  "queue_file": "/home/claude/openhands-ralph/projects/openhandapp/workspace/.ralph/queue.json",
  "version": 1,
  "entries": [
    {
      "id": "q-1716345600-billing-prd",
      "prd_path": "/home/claude/openhands-ralph/projects/openhandapp/workspace/.ralph/queue/prds/20260520-145000-billing-prd.md",
      "prd_title": "Stripe billing — webhooks + retries",
      "prd_summary_first_line": "Add Stripe webhook handler with idempotent retry semantics...",
      "tracker_count": 14,
      "added_at": "2026-05-20T14:50:00Z",
      "status": "pending",
      "init_args": [],
      "position": 1
    },
    {
      "id": "q-1716345900-notifications",
      "prd_path": ".../notifications-prd.md",
      "prd_title": "Push notifications via FCM",
      "tracker_count": 8,
      "added_at": "2026-05-20T14:55:00Z",
      "status": "pending",
      "init_args": [],
      "position": 2
    }
  ],
  "active_loop_id": "openhandapp-20260520-031234",
  "active_loop_status": "running",
  "auto_advance_enabled": true
}
```

If no `.ralph/` exists (no current loop, no queue yet) → `200` with `entries: []` and `active_loop_id: null`. If the user lacks `ralph:read` → `403`.

**Note:** Empty/missing `queue.json` is normal, not an error. The supervisor lazily creates it on first `/queue/add`.

#### `POST /api/v1/ralph/queue/add`
**Request body:**
```json
{
  "project_id": "openhandapp",
  "prd_markdown": "<base64 of PRD file>",
  "prd_filename": "billing-prd.md",
  "init_args": []
}
```
**Behaviour:**
1. Decode `prd_markdown` → write to `<project>/.ralph/queue/prds/<utc-ts>-<slug-of-filename>.md`. The PRD file MUST be inside the project root (the bash `ralph_queue.sh add` does a defence-in-depth check); the server enforces this strictly (`prd_filename` is sanitised to a leaf basename, the absolute write path is asserted to be inside `<project>/.ralph/queue/prds/`).
2. Compute slug from PRD's first H1 (matching `ralph_archive_and_advance.sh` slug logic exactly — lowercase, non-alnum → hyphen, max 60 chars).
3. Validate the PRD has at least one extractable `- [ ]` checkbox; if not → `422` with `"reason": "no_tracker_checkboxes"`.
4. Append entry to `queue.json` with `id = q-<unix-ts>-<slug>`, `status: "pending"`.

**Response (200):** the new entry shape (same as a single element of the `/queue` GET response).

**Error responses:**
- `403` — missing `ralph:queue:write`
- `404` — no project with that id
- `422` — PRD has no checkboxes / not valid markdown

#### `POST /api/v1/ralph/queue/remove`
**Request body:**
```json
{
  "project_id": "openhandapp",
  "target": "1"          // 1-based position OR full entry id (e.g. "q-1716345600-billing-prd")
}
```
**Response (200):** the removed entry, plus updated `entries` list.
**Errors:** `404` if no match.

#### `POST /api/v1/ralph/queue/clear`
**Request body:** `{"project_id": "openhandapp"}`
**Behaviour:** Empties `entries: []` in `queue.json`. Does NOT delete the PRD files written under `.ralph/queue/prds/` — they stay as audit trail (the user can manually clean them up). Does NOT affect the currently-running loop.
**Response (200):** `{"cleared": <prior-entry-count>}`

#### `GET /api/v1/ralph/review?project_id=openhandapp&archive=<slug>`
Reuses the `/progress` JSON shape, but `report.sh` is pointed at `<project>/.ralph-<slug>/` instead of `<project>/.ralph/`. Used by the Flutter "Archives" tab to render a wrap-up for any previously-completed PRD. If `archive=` is omitted, returns the list of available archives:
```json
{
  "project_id": "openhandapp",
  "archives": [
    {"slug": "auth-refactor",          "completed_at": "2026-05-20T08:14:22Z", "tracker_done": 18, "tracker_total": 18, "branch": "ralph/20260519-2200-auth-refactor"},
    {"slug": "billing-stripe-webhooks","completed_at": "2026-05-20T11:03:45Z", "tracker_done": 14, "tracker_total": 14, "branch": "ralph/20260520-0815-billing-stripe-webhooks"}
  ]
}
```

### 5.2.1 — `queue.json` file shape (canonical, server reads & writes via `ralph_queue.sh`)

File path: `<project>/.ralph/queue.json` (per-project, never global).

```json
{
  "version": 1,
  "entries": [
    {
      "id":         "q-1716345600-billing-prd",
      "prd_path":   "/abs/path/to/<project>/.ralph/queue/prds/20260520-145000-billing-prd.md",
      "added_at":   "2026-05-20T14:50:00Z",
      "status":     "pending",
      "init_args":  []
    }
  ]
}
```

**Invariants (mirrors the Mac `ralph_queue.sh` semantics 1:1, ports it verbatim — DO NOT diverge):**

1. Entries are processed FIFO: only the first `status: pending` entry is popped.
2. `id` format: `q-<unix-ts>-<slug-derived-from-prd-basename-or-h1>`. Stable for the entry's lifetime.
3. `prd_path` is always absolute, always inside the project root (defence in depth — the bash script warns but continues; the server REJECTS).
4. `status` is always `"pending"` in this file; once popped, the entry is REMOVED, not marked `"completed"` (the archive itself is the success record, under `.ralph-<slug>/`).
5. `init_args` is an opaque string array passed through to `ralph_init.sh` when the entry runs. Common values: `--branch-suffix <name>`, `--max-iter N`, `--model-override <model>`.
6. **Auto-advance writes to TWO queue files during the handoff.** When `_loop_inner.sh` finishes cleanly, it calls `ralph_archive_and_advance.sh`, which: (a) renames `.ralph/` → `.ralph-<slug>/` (so the old `queue.json` is now inside the archive); (b) reads the next pending entry from the archive's `queue.json`; (c) runs `ralph_init.sh` to create a fresh `.ralph/`; (d) copies the REMAINING entries (minus the popped head) from the archive's queue into the new `.ralph/queue.json`; (e) clears `entries: []` in the archive's `queue.json` (the entries have moved, not duplicated); (f) `disown`s a fresh `ralph_run.sh --unlimited &` for the next PRD. The server-side hook mirrors this exactly via a subprocess call to `ralph_archive_and_advance.sh` — no reimplementation in Python.

### 5.2.2 — Auto-advance hook: the supervisor's responsibilities

The `_loop_inner.sh` driver, on its final iter, decides whether to advance the queue based on the terminal `status` in `.ralph/state.json`:

| Final status | Queue action | Why |
|---|---|---|
| `completed` | ARCHIVE + ADVANCE (if queue non-empty) | The PRD's tracker is 100% ✅ — clean finish, safe to roll to next PRD. |
| `finished` (alias for `completed` in some older state files) | ARCHIVE + ADVANCE | Same as `completed`. |
| `paused_max_failures` | **HALT** (no archive, no advance) | Loop hit `loop.max_consecutive_failures` (default 5). User must inspect `.ralph/runner.log` and decide. |
| `awaiting_human` | **HALT** | A question was raised that the oracle couldn't resolve to high confidence. User must `/ralph-answer` first. |
| `killed` | **HALT** | User typed `/ralph-stop` or the supervisor was SIGKILLed. User may want to restart from where it was, not throw away the half-done `.ralph/`. |
| `stopped` | **HALT** | Graceful stop (`.ralph/STOP` sentinel). Same reasoning as `killed`. |
| `failed_to_start` | **HALT** (added 2026-05-22) | New status written by `ralph_archive_and_advance.sh` itself when its 30s smoke-test fails (no `runner.log` content AND no live `loop.lock` PID after init). Means `ralph_init.sh` succeeded on paper but the child `ralph_run.sh` died before producing any output. **Critical: the watchdog must HALT on this, never respawn** — otherwise it loop-spawns dead PIDs every 60s burning CPU and Claude Max tokens. Both `ralph_watchdog.sh` and `ralph_watchdog_daemon.sh` include `failed_to_start` in their skip-list. Surfaces to the user as an attention item: "Queue advance to billing-prd failed to start — check `.ralph/runner.log` and `.ralph/iterations/` for clues." |
| any other / unknown | **HALT (safety default)** | Better to surface a weird state to the user than silently advance. |

This policy is enforced inside `ralph_archive_and_advance.sh` (lines 50–62 on Mac, with the new `failed_to_start` writer at line ~246) — the server-side hook just invokes that script and trusts its decision. **DO NOT reimplement the HALT logic in Python**; it must stay in the bash so Mac and server behaviour are bit-identical.

**Reporting:** when HALT fires (queue had pending entries but loop didn't finish cleanly), the supervisor sets `loops[project_id].queue_halt_reason` to the terminal status and exposes it on `/status` and `/progress` responses (`{"queue_halted": true, "queue_halt_reason": "paused_max_failures", "queue_pending_count": 3}`) so the Flutter Queue tab can render a clear "⚠️ Queue halted — resolve the auth-refactor failure first to resume" banner. For `failed_to_start` specifically, the banner copy is different: "⚠️ Auto-advance to <next-prd> failed — the new loop didn't produce any output within 30s. Tap to inspect.".

**Detached spawn:** on advance, the new `ralph_run.sh --unlimited` MUST outlive the parent `_loop_inner.sh` process. The Mac side uses `& disown`; the server side uses `setsid` (more reliable inside a systemd-supervised tree) + writes the new PID to `<project>/ralph-supervisor.pid` so a supervisor restart can re-adopt it via `state.json` discovery (§5.4).

### 5.3 — Authentication + authorization

Reuse the existing GitHub OAuth allow-list from the main provisioning plan. Specifically:

- **`ralph:start`** — only `joseph-lewis` + brother's-handle (T-D2)
- **`ralph:read`** — same as above (covers `/status`, `/progress`, `/stream`, `/queue` GET, `/review`)
- **`ralph:stop`** — same as above, PLUS: a user can always stop their OWN loop, regardless of permission level (safety valve)
- **`ralph:answer`** — same as `ralph:start`
- **`ralph:queue:write`** — same as `ralph:start` (covers `/queue/add`, `/queue/remove`, `/queue/clear`). Queueing a PRD is functionally equivalent to starting a Ralph loop (it WILL start one, just deferred until the current one finishes), so it has the same trust boundary.

Justification: Ralph spawns long-running processes that can commit code + push to GitHub. Strictly gated.

**Queue-specific safety:** the auto-advance hook also enforces that the next PRD's `prd_path` is still inside `<project>/.ralph/queue/prds/` at advance time (not symlinked out, not replaced with a path traversal payload between `/queue/add` and the eventual advance). If the path moved or disappeared, the entry is SKIPPED (not removed — manual review required) and the supervisor surfaces it via `attention_items` in `/progress`.

### 5.4 — How the supervisor manages multiple concurrent loops

A single supervisor process (systemd-managed) listens on a Unix socket at `/run/ralph-supervisor.sock`. The REST endpoints in `openhands/server/routes/ralph.py` communicate with it via this socket (NOT by directly spawning subprocesses — keeps the OpenHands server process clean of long-lived children).

Internally the supervisor maintains:

```python
# pseudocode
loops: Dict[str, LoopState] = {}    # project_id → state
mailboxes: Dict[str, Queue] = {}    # project_id → message queue for the loop driver

class LoopState:
    loop_id: str
    project_id: str
    pid: int                        # PID of ralph_run.sh subprocess
    workspace_dir: Path             # /home/claude/openhands-ralph/projects/<pid>/workspace
    status: str                     # running | ...
    started_at: datetime
    last_status_check: datetime
```

Each `ralph_run.sh` subprocess writes status to `.ralph/state.json` (existing convention) and the supervisor watches the file (inotify on Linux). The supervisor's read path is purely file-based — even if the supervisor itself crashes and restarts, it reconstructs `loops` by scanning `projects/*/workspace/.ralph/state.json` AND `projects/*/workspace/.ralph/queue.json` (to know which projects have pending work). The supervisor's queue knowledge is fully derived from these files; there's no in-memory queue that could be lost on crash.

**Queue + supervisor interaction (updated 2026-05-22 to reflect the silent-death postmortem fixes):**

```
ralph_run.sh (PID 142857)
  └─ _loop_inner.sh                                              ← `set +e` after sourcing _common.sh (fix #5)
       ├─ iter 1..N (Claude in tmux)
       └─ on final iter:
            ├─ read .ralph/state.json → status
            └─ exec ralph_archive_and_advance.sh
                 ├─ if status ∈ {completed, finished} AND queue non-empty:
                 │    ├─ mv .ralph/ .ralph-<slug>/
                 │    ├─ ralph_init.sh <next-prd> --project-root <root>
                 │    │      (multi-line checkbox extractor — fix #2)
                 │    ├─ assert .ralph/{config,state}.json exist     ← init-success gate (fix #4)
                 │    ├─ propagate queue.json (minus popped head)
                 │    ├─ ralph_detached_spawn.sh ralph_run.sh ...    ← Python double-fork, PPID=1 (fix #3)
                 │    └─ wait ≤30s for runner.log content OR live    ← smoke-test (fix #4)
                 │       loop.lock; else state.json.status=failed_to_start
                 └─ else:
                      └─ exit 0 (queue halted, .ralph/ stays as-is)

# Bash 3.2 portability — fix #1 — applies on Mac (Bash 3.2 default) but NOT on
# WSL Ubuntu 24.04 (ships Bash 5+). The portable `while IFS= read -r` pattern
# stays in the script anyway — same code path, harmless on Bash 5.
```

**Why this matters for the server port:**

The Mac side hit this bug because `ralph_archive_and_advance.sh` is the ONLY code path that gives `_loop_inner.sh` a brand-new empty `.ralph/iterations/` to look at on its first iter pickup pipeline (`ls | grep -E '^iter-[0-9]+$' | sed | sort -n | tail -1`). A normal `ralph_run.sh` invocation goes through `ralph_init.sh` first (which writes iter dirs in init? — actually no, it doesn't, BUT) the previously-running loop typically had at least one iter dir already, masking the issue. Queue auto-advance ALWAYS goes init → spawn → first iter pickup, with `iterations/` truly empty.

**The server must port all five fixes verbatim** — even the Bash 3.2 portability one (#1). Reasoning: (a) the scripts are the source of truth on Mac, not the server; (b) `while IFS= read -r` works identically on Bash 5, so there's zero cost to keeping it; (c) future maintenance is easier when there's no Mac-vs-server divergence.

The supervisor (`ralph_supervisor.py`) is NOT in the auto-advance code path — the bash scripts handle it autonomously. The supervisor LEARNS about the new child via inotify on the project dir (sees a new `.ralph/state.json` appear after the rename + init), reads the new PID from `ralph-supervisor.pid`, and updates its in-memory `loops` map. This makes auto-advance robust to supervisor restarts: the bash will still spawn the next loop even if the supervisor is briefly down, and the supervisor will pick it up on next startup.

**Critical supervisor invariant (added 2026-05-22):** when the supervisor sees `state.json.status == "failed_to_start"`, it MUST NOT respawn or restart the loop. Same rule as `paused_max_failures` / `awaiting_human`. The bash watchdog's skip-list already enforces this on Mac; the Python supervisor must mirror it (see §5.4.1 below for the explicit list of HALT-equivalent statuses).

### 5.4.1 — HALT-equivalent statuses (DO NOT respawn list)

The supervisor's restart logic (and any watchdog logic ported from `ralph_watchdog.sh`) must treat the following `state.json.status` values as **terminal — DO NOT respawn**:

| Status | Meaning | Source |
|---|---|---|
| `completed` / `finished` | Loop ran to clean completion. Queue may auto-advance (see §5.2.2) but this loop is done. | `_loop_inner.sh` writes when all tracker boxes ✅ |
| `stopped` | User typed `/ralph-stop`. | `ralph_stop.sh` |
| `killed` | Supervisor was SIGKILLed or systemd reaped the cgroup. | inferred from missing PID at supervisor startup |
| `paused_max_failures` | Hit `loop.max_consecutive_failures` (default 5). | `_loop_inner.sh` |
| `awaiting_human` | Question raised, oracle low confidence. | `_loop_inner.sh` via `ralph_questions.sh` |
| `blocked` | Driver hit an unrecoverable bash error. Rare. | `_loop_inner.sh` |
| `paused_oracle_failures` | Oracle itself failed N times in a row (LLM connectivity issue, not a code issue). | `_loop_inner.sh` |
| **`failed_to_start`** | **`ralph_archive_and_advance.sh` 30s smoke-test failed (no `runner.log`, no `loop.lock` PID). NEW 2026-05-22.** | **`ralph_archive_and_advance.sh`** |

These must be in the Python supervisor's skip-list AND the WSL-ported `ralph_watchdog.sh`/`ralph_watchdog_daemon.sh` skip-lists. **The list MUST be a single constant** referenced from both Python and bash (load from a shared `pockethands/ralph/halt_statuses.txt` if possible) to prevent the two sides drifting.

Any other status (`running`, `waiting_for_network`) is respawnable if the supervisor finds no live PID — that's how the inotify-based "supervisor restart re-adopts orphan loops" path works.


---

## §6 — Flutter (Pockethands) changes

Roughly **5-7 hr** of Ralph-loop time.

### 6.1 — File changes summary

| File | Action | Purpose |
|---|---|---|
| `lib/services/ralph_api.dart` | **NEW** | Typed client for all REST endpoints: 6 core (`start`, `status`, `progress`, `stream`, `stop`, `answer`) + 4 queue (`queue` GET, `queue/add`, `queue/remove`, `queue/clear`) + `review` |
| `lib/widgets/chat_input.dart` | EDIT | Detect slash commands (`/ralph`, `/ralph-status`, `/ralph-progress`, `/ralph-stream`, `/ralph-stop`, `/ralph-answer`, `/ralph-queue`, `/ralph-queue-add`, `/ralph-queue-list`, `/ralph-queue-remove`, `/ralph-queue-clear`, `/ralph-review` + aliases `/ralph-tail`, `/ralph-watch`, `/ralph-live`); route to RalphCommandHandler instead of normal chat |
| `lib/services/slash_command_handler.dart` | **NEW** | Parses slash commands, maps to Ralph API calls, surfaces results back to chat. Renders `/ralph-stream` output as a fenced code block message; `/ralph-progress` as a structured report card; `/ralph-queue` (no args) as a queue table; `/ralph-queue-add` expects an attached PRD (same attachment widget as `/ralph`). |
| `lib/screens/ralph_dashboard_screen.dart` | **NEW** | Dedicated full-screen view: tracker checkboxes, current iter log tail, pending questions, stop button, "Stream live" button (opens ralph-stream view). **Also shows a queue strip at the bottom**: "📋 3 queued — billing-prd, notifications, analytics" with a tap-to-open queue screen. |
| `lib/screens/ralph_stream_screen.dart` | **NEW** | Full-screen live pane viewer. Opens an **SSE connection** to `/ralph/stream?duration_sec=1800&interval_sec=3&lines=120` while the screen is in the foreground. Renders an append-only monospaced log view (auto-scrolls to bottom; pause-on-touch). Handles all event types: `header` renders a rich card with `M/N tasks complete` + first-unchecked task + iter number; `lines` appends to the log; `footer` renders an iter-divider with the exit marker; `rollover` clears the log and renders the new header (with a special "✅ <prev-slug> done → starting <next-slug> 📋" banner when `reason == "queue_advance"`); `heartbeat` updates an "alive Xs ago" indicator; **`extension` (added 2026-05-22 §7.5) renders an inline green banner "📈 Iter 13 is productive — +20 min granted (ext 2/3, budget now 70min)" for `decision:"granted"` OR a red banner "💀 Iter 13 productivity check failed (312 bytes/60s) — killing" for `decision:"denied"`.** Closes the SSE connection cleanly on screen pop / app background (server SIGTERMs `ralph_stream.sh`). |
| `lib/screens/ralph_progress_screen.dart` | **NEW** | Full-screen rich report viewer. Renders the `/ralph/progress` JSON: header, tracker, recent activity, questions+oracle answers (with sentinel verdicts), failed iters + lessons, hangs, sentinel review counts, commit log, **🔴 attention items pinned at top**, **📋 queue summary** ("3 PRDs queued — next: billing-prd.md") when present. Same content as the Cursor `ralph-progress` skill's markdown report. |
| `lib/screens/ralph_queue_screen.dart` | **NEW** | Dedicated queue management screen. Lists pending PRDs in order with: title (from first H1), tracker count, added timestamp, position. Per-row actions: remove (swipe), reorder (long-press drag — translates to remove-then-re-add since the bash doesn't support reorder; v2 enhancement). Bottom action bar: "+ Add PRD" (opens file picker → `/queue/add`), "Clear all" (confirmation modal). Header shows the active loop's status + a "auto-advance" toggle (read-only in v1 — always true; v2 might let the user pause auto-advance globally). If `queue_halted=true` from `/status`, renders a yellow banner at top: "⚠️ Queue halted because <reason> — resolve before next PRD runs". |
| `lib/screens/ralph_archives_screen.dart` | **NEW** | Lists `.ralph-<slug>/` archives via `GET /ralph/review?project_id=<id>` (no `archive=` → returns the list). Tap a row → opens a `RalphProgressScreen` variant pointed at that archive (URL: `/ralph/review?project_id=<id>&archive=<slug>`). Used to retrospect on past completed PRDs without leaving the phone. |
| `lib/widgets/ralph_status_tile.dart` | **NEW** | Compact tile shown on the project's home screen when a loop is active: "Ralph: 12/20 ✓ — 4h23m — tap to view". **If queue has pending entries, shows a subtle "+3 queued" badge**. |
| `lib/widgets/ralph_queue_attach_widget.dart` | **NEW** | Reusable PRD attachment widget shared between `/ralph` (start) and `/ralph-queue-add`. Same file picker + markdown preview + tracker-count validation. |
| `lib/services/push_notifications.dart` | **NEW** | APNs/FCM setup, registers device token, handles notification taps. **Adds queue-specific notifications**: "📋 Ralph completed auth-refactor, starting billing-prd…" (auto-advance fired), "⚠️ Queue halted on auth-refactor — tap to resolve" (halt). |
| `lib/models/ralph_loop_state.dart` | **NEW** | Dart models matching `/status`, `/progress`, `/stream` responses |
| `lib/models/ralph_queue_entry.dart` | **NEW** | Dart model matching a single `queue.json` entry (`id`, `prd_path`, `prd_title`, `tracker_count`, `added_at`, `status`, `position`) |
| `lib/screens/chat_screen.dart` | EDIT | Wire RalphStatusTile into the project header when an active loop exists |

### 6.2 — Slash-command parsing (client-side vs server-side)

Two valid approaches:

**Option A — Client-side parsing (recommended)**:
- The Flutter chat input regex-matches `^/(ralph|ralph-status|ralph-progress|ralph-stream|ralph-tail|ralph-watch|ralph-live|ralph-stop|ralph-answer|ralph-queue|ralph-queue-add|ralph-queue-list|ralph-queue-remove|ralph-queue-clear|ralph-review)(\s.*)?$` on submit. (The `-tail`/`-watch`/`-live` aliases all route to the same handler as `-stream` — matches the Cursor skill's trigger list verbatim. `/ralph-queue` with no args = list; with `add` = expects an attached PRD; with `remove <n>` = remove by position; with `clear` = clear.)
- Matched commands bypass the normal `/api/v1/conversation/<id>/messages` send and instead call the Ralph API directly.
- Pros: instant, deterministic, no token waste, works offline-aware (can show "queued" if no connection).
- Cons: requires a Flutter release for each new command added.

**Option B — Server-side parsing via microagent**:
- The chat input sends the slash command as a regular user message.
- A new microagent (`ralph-commands.md`) is loaded into the conversation that triggers on `/ralph*` patterns and tells the agent to call the Ralph API tools.
- Pros: extensible without Flutter releases; same parsing logic for web/CLI/API users.
- Cons: costs 1 LLM round-trip per command; less snappy.

**Recommendation:** **Both.** Client-side for the 6 known commands (instant UX) — they're a known finite set matching the Cursor skills 1:1. Microagent for the natural-language variants ("show me what ralph is doing", "morning report", "how did ralph go") AND for forwards-compatibility (e.g. a future `/ralph-clone-and-run`). The microagents are the ONLY entry path for natural-language phrasing — the regex parser deliberately doesn't try to NLP-match.

### 6.3 — Push notifications

Required for the "set and forget" UX promise. Two transports:

- **iOS (APNs)** — requires Apple Developer Program account ($99/yr) + a tiny APNs service running on the server. Worth it.
- **Android (FCM)** — free, requires Firebase project + `google-services.json` in `pockethands/android/`. Also worth it.

**Notification triggers:**
- Loop status changes from `running` → `completed` ("Ralph done on auth-refactor — review")
- Loop status changes from `running` → `paused_question` ("Ralph needs input on auth-refactor — tap to answer")
- Loop status changes from `running` → `blocked` or `paused_thrash` ("Ralph stuck on auth-refactor — needs attention")
- A new commit is made (optional, opt-in; default OFF to avoid noise)

**Fallback if push notifications aren't set up:** poll `/api/v1/ralph/status` every 30s while the app is in the foreground. Worse UX (no notifications when phone is locked) but the loop still works correctly.

### 6.4 — UI sketch (text mock — replace with real Figma later)

**Chat screen with active loop tile:**
```
╭───────────────────────────────────────────────╮
│ ← OpenHandApp                          ⋮      │
├───────────────────────────────────────────────┤
│ ┌─────────────────────────────────────────┐  │
│ │ 🤖 Ralph running on auth-refactor       │  │
│ │ 12/20 tasks ✓ — iter 13 — 4h 23m       │  │
│ │ Last: "Add JWT refresh endpoint"        │  │
│ │ ▶ Tap to view tracker + log             │  │
│ └─────────────────────────────────────────┘  │
│                                               │
│ You: /ralph build the auth refactor          │
│      📎 auth-refactor-prd.md                  │
│                                               │
│ System: Ralph started on auth-refactor.       │
│         Branch: ralph/20260520-031234         │
│         Tracker: 20 tasks                     │
│         ETA: ~60 min                          │
│                                               │
│ ┌─────────────────────────────────────────┐  │
│ │  Type a message...                      │  │
│ └─────────────────────────────────────────┘  │
╰───────────────────────────────────────────────╯
```

**Ralph dashboard (after tapping the tile):**
```
╭───────────────────────────────────────────────╮
│ ← Ralph: auth-refactor                ⏹ Stop  │
├───────────────────────────────────────────────┤
│ Status: ●  RUNNING                            │
│ (or: 🌐  WAITING FOR NETWORK — offline 4m 23s)│
│ Iter:    13 (12 ✓, 1 ✗)                       │
│ Tracker: 12/20 done — 60%                     │
│ Branch:  ralph/20260520-031234                │
│ Runtime: 4h 23m                               │
│ ETA:     ~28 min remaining                    │
├───────────────────────────────────────────────┤
│ Tracker:                                      │
│  ✓ 1. Read existing auth middleware           │
│  ✓ 2. Design JWT token refresh schema         │
│  ✓ 3. Add refresh_tokens table migration      │
│  ✓ ... 9 more ✓ ...                          │
│  ◐ 13. Add JWT refresh endpoint   ← current   │
│  ☐ 14. Wire frontend to refresh on 401        │
│  ☐ ... 6 more ☐ ...                          │
├───────────────────────────────────────────────┤
│ Current iter log (last 30 lines):             │
│  > Reading .ralph/tracker.md...               │
│  > Picked task: "Add JWT refresh endpoint"    │
│  > Implementing in src/routes/auth.ts...      │
│  > Running flutter test...                    │
│  > ✓ 42 tests pass                            │
│  > Running flutter analyze... ✓               │
│  > Calling sentinel.review...                 │
│                                               │
│ ▶ View full log    ▶ Recent commits           │
╰───────────────────────────────────────────────╯
```


---

## §7 — Porting the Mac Ralph implementation to WSL

This is the cleverest part of the plan: **we don't rewrite the loop, we copy it.**

### 7.1 — What gets copied verbatim (zero changes)

```
# Core loop scripts (ralph skill)
~/.cursor/skills/ralph/scripts/_common.sh                       → /home/claude/openhands-ralph/bin/
~/.cursor/skills/ralph/scripts/_loop_inner.sh                   → /home/claude/openhands-ralph/bin/
~/.cursor/skills/ralph/scripts/ralph_init.sh                    → /home/claude/openhands-ralph/bin/
~/.cursor/skills/ralph/scripts/ralph_run.sh                     → /home/claude/openhands-ralph/bin/
~/.cursor/skills/ralph/scripts/ralph_runner_claude.sh           → /home/claude/openhands-ralph/bin/
~/.cursor/skills/ralph/scripts/ralph_mcp_preflight.sh           → /home/claude/openhands-ralph/bin/
~/.cursor/skills/ralph/scripts/ralph_answer_question.sh         → /home/claude/openhands-ralph/bin/
~/.cursor/skills/ralph/scripts/ralph_status.sh                  → /home/claude/openhands-ralph/bin/
~/.cursor/skills/ralph/scripts/ralph_stop.sh                    → /home/claude/openhands-ralph/bin/
~/.cursor/skills/ralph/scripts/ralph_questions.sh               → /home/claude/openhands-ralph/bin/
~/.cursor/skills/ralph/scripts/ralph_endpoint.sh                → /home/claude/openhands-ralph/bin/
~/.cursor/skills/ralph/scripts/ralph_queue.sh                   → /home/claude/openhands-ralph/bin/   ← NEW (queue CRUD)
~/.cursor/skills/ralph/scripts/ralph_archive_and_advance.sh     → /home/claude/openhands-ralph/bin/   ← NEW (auto-advance hook — contains the 2026-05-22 mapfile→read-loop, init-success gate, smoke-test, failed_to_start writer fixes)
~/.cursor/skills/ralph/scripts/ralph_detached_spawn.sh          → /home/claude/openhands-ralph/bin/   ← NEW (Python double-fork — PPID=1, survives parent death. LOAD-BEARING for queue auto-advance after 2026-05-22 fix #3)
~/.cursor/skills/ralph/scripts/ralph_watchdog.sh                → /home/claude/openhands-ralph/bin/   ← NEW (skip-list includes failed_to_start per 2026-05-22 fix)
~/.cursor/skills/ralph/scripts/ralph_watchdog_daemon.sh         → /home/claude/openhands-ralph/bin/   ← NEW (long-running variant; same skip-list)
~/.cursor/skills/ralph/prompts/loop_body.md                     → /home/claude/openhands-ralph/prompts/
~/.cursor/skills/ralph/prompts/oracle.md                        → /home/claude/openhands-ralph/prompts/
~/.cursor/skills/ralph/templates/config.json.tmpl               → /home/claude/openhands-ralph/templates/

# Progress report script (ralph-progress skill)
~/.cursor/skills/ralph-progress/scripts/report.sh               → /home/claude/openhands-ralph/bin/ralph_report.sh

# Live stream script (ralph-stream skill)
~/.cursor/skills/ralph-stream/scripts/stream.sh                 → /home/claude/openhands-ralph/bin/ralph_stream.sh
```

The supervisor invokes:

- `ralph_report.sh --project-root <ws> --json` for `/api/v1/ralph/progress` (one-shot — exits when report done; supervisor parses stdout as JSON)
- `ralph_stream.sh --project-root <ws> --interval <s> --lines <n> --duration <s> --json-events` for `/api/v1/ralph/stream` (long-running — supervisor proxies stdout line-by-line as SSE `data:` frames; SIGTERMs on client disconnect)
- `ralph_queue.sh {list|add|remove|clear|peek|pop} [args] --project-root <ws>` for `/api/v1/ralph/queue*` endpoints (one-shot per call; the bash is the source of truth for queue.json format and operations)
- `ralph_archive_and_advance.sh --project-root <ws>` invoked autonomously by `_loop_inner.sh` after a clean finish — the supervisor does NOT call this directly, it just observes the resulting filesystem changes via inotify (§5.4)

**Honest note:** the Mac scripts currently emit human-readable text only. The port adds two new flags:

- `report.sh --json` — emits one JSON object then exits (T-RP-J4.5).
- `stream.sh --json-events` — emits one NDJSON event per line as the stream progresses (`{"event": "header", ...}\n{"event": "lines", "text": "..."}\n...`). Maps 1:1 to the SSE events in §5.2. This is a ~30-line change to `stream.sh` — replace each `echo` with a `json_event` helper that wraps it in `{"event": ..., "data": ...}`. The human-readable mode (default) stays unchanged so the Cursor skill keeps working on Mac.

Both changes go upstream in the Cursor skill repo (Mac is source-of-truth) so the install script can `tar | scp` them without forking.

**Why this works**: bash is bash, tmux is tmux, claude CLI is claude CLI. The scripts use POSIX paths, `$HOME`, and standard Unix tools. None of them depend on macOS-specific behavior.

### 7.2 — What needs to change

#### 7.2.1 — Environment defaults

`_common.sh` reads `${RALPH_HOME:-$HOME/.ralph}` etc. On WSL we set `RALPH_HOME=/home/claude/openhands-ralph`. Already overridable via env var — no code change.

#### 7.2.2 — MCP preflight

`ralph_mcp_preflight.sh` runs `claude mcp list` and checks expected MCPs are present. On WSL we need:
1. Install `claude` CLI: `npm i -g @anthropic-ai/claude-code`
2. One-time interactive login (`claude` → press Enter → log in via Claude Max)
3. Register MCPs at user scope:
   ```bash
   claude mcp add sentinel   -- ssh sentinel-host /path/to/sentinel-mcp
   claude mcp add obsidian   -- npx -y obsidian-mcp-server@3.1.4
   claude mcp add mempalace  -- /home/claude/.local/bin/mempalace mcp-server
   claude mcp add dbmcp      -- node /path/to/dbmcp/dist/server.js
   claude mcp add playwright -- npx -y @microsoft/playwright-mcp
   ```
4. Set `~/.claude/settings.json` allow-list to permit all `mcp__*__*` tools + `Bash`/`Read`/`Write`/`Edit`/`Grep`/`Glob`.

**These MCPs already exist as Docker containers** (set up by the main provisioning plan's catalog). But Claude CLI talks to MCPs via stdio, not HTTP. We have two options:

**Option 1 (simple):** Re-launch each MCP as a stdio subprocess for Claude CLI (separate from the Docker containers OpenHands uses). Doubles the memory footprint but is dead simple.

**Option 2 (clever):** Write a tiny stdio↔HTTP bridge. Claude CLI talks stdio to the bridge → bridge talks HTTP to the existing Docker MCP container. Saves memory, but is one more component to maintain.

**Recommendation: Option 1.** Memory is cheap, simplicity isn't. Server has 32+ GB; doubling MCP footprint adds ~500 MB total.

#### 7.2.3 — Per-iter tmux session name uniqueness

The Mac runner names sessions `ralph-iter-NNN-$$`. On WSL with multiple concurrent loops, prefix with project_id: `ralph-<project_id>-iter-NNN-$$`. One-line patch in `ralph_runner_claude.sh`.

#### 7.2.4 — Authentication token persistence

Claude CLI on Linux stores auth at `~/.config/claude/`. This must persist across WSL restarts (it does by default — WSL home is on the Windows filesystem when not using `wsl --import` with separate disk; for our setup, `/home/claude/` is inside the WSL2 disk, so it's persistent). One-time login on first install.

#### 7.2.5 — Python interpreter path (added 2026-05-22)

`ralph_detached_spawn.sh` and `ralph_init.sh` both hardcode `/usr/bin/python3`. On macOS that's Apple's stock Python; on Ubuntu 24.04 it's a symlink to `python3.12` (the distro default). **The hardcoded path works identically on both.**

What we MUST NOT do: rewrite the scripts to use `python3` (no path) or `${PYTHON3:-python3}`. The reasons are subtle but load-bearing:

1. **PATH inheritance is unreliable across the double-fork.** `ralph_detached_spawn.sh` invokes `/usr/bin/python3` directly from the script body (not via `env`). After the fork+setsid+fork dance, the grandchild has `PPID=1` and inherits init's PATH, which on systemd may not include `/usr/local/bin/` where homebrew/pyenv/asdf pythons live. Hardcoded `/usr/bin/python3` sidesteps the whole problem.
2. **The install script verifies `/usr/bin/python3` exists on the target.** Add a one-line preflight in `install_ralph_bin.sh`: `[[ -x /usr/bin/python3 ]] || { echo "FATAL: /usr/bin/python3 not found"; exit 1; }`. On Ubuntu 24.04 it always does. If it ever doesn't (someone built a stripped image), fail fast.
3. **Mac/server divergence on `python3` would mask future bugs.** The whole point of "Mac is source of truth, copy verbatim" is one binary diff. If we patch the Python path in the WSL copy, the next time the Mac side changes the Python invocation, the install script's `tar | tar` won't carry the change cleanly.

If `/usr/bin/python3` is somehow unavailable on the WSL target, the fix is to `apt install python3` (already a hard system dep on Ubuntu 24.04 — `apt install` will say "already newest version") OR `ln -s "$(command -v python3)" /usr/bin/python3` as a one-time install step, NOT rewriting the bash scripts.

#### 7.2.6 — Bash version (added 2026-05-22, informational)

The 2026-05-22 silent-death postmortem (see §7.4) caught a Bash 3.2-vs-Bash 4+ portability issue: `ralph_archive_and_advance.sh` originally used `mapfile` / `readarray` which doesn't exist on macOS's default `/bin/bash` 3.2. **Ubuntu 24.04 ships Bash 5.2, so `mapfile` works there** — but the upstream Mac script was rewritten to use a portable `while IFS= read -r` loop instead, and we copy it verbatim. **No further WSL-side patches needed for Bash compatibility.**

Lesson for future script edits: **always test against `bash --version 3.2.57` (the macOS default) when adding new bash features**, even though the server can take advantage of Bash 5. Forking the scripts between Mac and server would defeat the verbatim-copy architecture.

### 7.3 — Install script (`pockethands/scripts/install_ralph_bin.sh`)

```bash
#!/usr/bin/env bash
# Idempotently install Ralph scripts on the server.
# Source: Mac at ~/.cursor/skills/ralph/{scripts,prompts,templates}/
# Dest:   WSL at /home/claude/openhands-ralph/{bin,prompts,templates}/

set -euo pipefail

DEST=/home/claude/openhands-ralph
mkdir -p $DEST/{bin,prompts,templates,projects,logs}
chmod 700 $DEST

# Pull the latest from the user's Mac via scp (Mac is the source of truth)
MAC_SRC=/Users/bigsms/.cursor/skills/ralph
ssh mac-via-tailscale "tar -czf - -C $MAC_SRC scripts prompts templates" \
  | tar -xzf - -C /tmp/ralph-pull
cp /tmp/ralph-pull/scripts/*.sh $DEST/bin/
cp /tmp/ralph-pull/prompts/*.md $DEST/prompts/
cp /tmp/ralph-pull/templates/* $DEST/templates/
chmod +x $DEST/bin/*.sh
rm -rf /tmp/ralph-pull

# Verify claude CLI present
command -v claude >/dev/null || { echo "ERROR: claude CLI missing — run: npm i -g @anthropic-ai/claude-code"; exit 1; }

# Verify MCPs registered
claude mcp list | grep -q sentinel || { echo "ERROR: sentinel MCP not registered"; exit 1; }

echo "✅ Ralph bin installed at $DEST"
```

The supervisor systemd unit runs this on first start AND on a daily cron to keep scripts in sync with the Mac source-of-truth.

### 7.4 — Postmortem: queue auto-advance silent death (2026-05-22)

**Important — read this before implementing T-RP-J6.5 (the auto-advance hook).** This is the bug we hit on Mac while building the queue feature; the fixes are already upstream, but the server-side port must include all five OR the bug will resurface on WSL. The bug ONLY fires on the queue auto-advance path; a normal `ralph_run.sh` start works fine.

#### Symptom

```
[archive] starting new Ralph loop for billing-prd.md...
# ...then silence. forever.
$ ls -la <project>/.ralph/iterations/
runner.log  (0 bytes)
# no iter-NNN/ dirs
# loop.lock present, PID listed in it, but `ps -p <pid>` shows no such process
# watchdog respawns every 60s, each time the new PID dies within a second
```

The loop announced it was starting, the watchdog then tried to keep it alive, but the driver died before writing a single byte. Indistinguishable from a Claude API outage at first glance.

#### Root cause (five compounding bugs)

| # | File | Bug | Fix |
|---|---|---|---|
| 1 | `ralph_archive_and_advance.sh` | Used `mapfile -t NEXT_INIT_ARGS` (Bash 4+) which is silently absent on macOS Bash 3.2. The `init_args` array stayed empty, so `ralph_init.sh` was invoked without flags it needed. | Replaced with portable `while IFS= read -r _arg; do NEXT_INIT_ARGS+=("$_arg"); done <<< "$rest"`. |
| 2 | `ralph_init.sh` | Naive `grep -E '^\s*-\s*\[\s*\]'` checkbox extractor only captured the first line of multi-line markdown checkboxes (e.g. continuation lines indented 4 spaces). Truncated tracker tasks like "Phase 1 edge function deployed to dev. Both old and new payload\n shapes return 200 OK" → "...new payload". The loop saw a misleading task and couldn't satisfy the acceptance criteria. | Replaced with a Python multi-line walker that joins indented continuation lines into a single tracker entry, stopping at blank line / new heading / new list item. |
| 3 | `ralph_archive_and_advance.sh` | Spawned the next loop as a child of the dying `_loop_inner.sh` via plain `&; disown`. SIGHUP could reach the child before `nohup` had completed setup. Vulnerable to launchd/systemd cgroup reaping. | Switched to `ralph_detached_spawn.sh` — a Python double-fork (`fork → setsid → fork`) that gives the grandchild `PPID=1`, a new session, and reopens stdio. Survives parent death AND systemd cgroup reaping. |
| 4 | `ralph_archive_and_advance.sh` | No smoke-test that the new loop actually came up. Watchdog would forever respawn dead PIDs on a broken init, burning CPU and Claude Max tokens. | Added a 30s smoke-test: wait for `runner.log` content OR a live `loop.lock` PID. If neither appears within 30s, write `state.json.status="failed_to_start"`. Both watchdog scripts now include `failed_to_start` in their skip-list. |
| 5 | `_loop_inner.sh` (line 9) | **Load-bearing root cause.** `_loop_inner.sh` does `set -uo pipefail` (no `-e`), but line 13 `source _common.sh` runs `set -euo pipefail`, silently enabling errexit in the driver. At line ~487 there's a `ls "$LOG_DIR" 2>/dev/null \| grep -E '^iter-[0-9]+$' \| sed ... \| sort -n \| tail -1` pipeline to find the highest existing iter dir. On a brand-new `.ralph/` with zero `iter-NNN/` dirs, `grep` exits 1 → pipefail propagates → errexit → driver dies before writing a single byte to `runner.log`. **Normal `ralph_run.sh` starts mask this** because by the time the loop properly started, iter dirs existed and grep matched. **Queue auto-advance ALWAYS hits a fresh init**, so it ALWAYS hits this. | Added `set +e` on line 23 immediately after `source _common.sh`. The driver has its own `iter_safe_body \|\| true` + `consecutive_failures` handling and must NOT die on a single non-zero command. |

#### Why bug #5 is load-bearing

Apply fix #5 alone and the loop will probably come up (you might still hit init_args being empty or a malformed tracker task, but the driver itself will be alive to report it). Apply fixes #1-4 alone without #5 and the loop still silently dies on first iter pickup. **Order of importance when porting: #5 first, then #1-4 for full robustness.**

#### How to confirm the port carries the fixes

After running `install_ralph_bin.sh` on the server, run these grep checks:

```bash
ssh wsl-host bash -c '
  grep -q "^set +e" /home/claude/openhands-ralph/bin/_loop_inner.sh || echo "FAIL: fix #5 missing"
  grep -q "while IFS= read -r _arg" /home/claude/openhands-ralph/bin/ralph_archive_and_advance.sh || echo "FAIL: fix #1 missing"
  grep -q "ralph_detached_spawn.sh" /home/claude/openhands-ralph/bin/ralph_archive_and_advance.sh || echo "FAIL: fix #3 missing"
  grep -q "failed_to_start" /home/claude/openhands-ralph/bin/ralph_archive_and_advance.sh || echo "FAIL: fix #4 missing"
  grep -q "failed_to_start" /home/claude/openhands-ralph/bin/ralph_watchdog.sh || echo "FAIL: watchdog skip-list missing"
  grep -q "failed_to_start" /home/claude/openhands-ralph/bin/ralph_watchdog_daemon.sh || echo "FAIL: watchdog-daemon skip-list missing"
  python3 -c "import re; src=open(\"/home/claude/openhands-ralph/bin/ralph_init.sh\").read(); assert \"python3 - .ralph/prd.md\" in src, \"fix #2 missing — checkbox extractor still bash-only\""
'
```

The install script SHOULD include this verification block and fail loudly if any check fails. **See also §7.5 for the smart-extension watchdog grep-checks** — same install-script block, append the §7.5 checks below the §7.4 ones.

#### Reproduction test (must pass before T-RP-J6.5 is signed off)

```
1. Init a test project: ralph_init.sh /tmp/test-prd-a.md --project-root /tmp/test-project
2. Add a queued PRD: ralph_queue.sh add /tmp/test-prd-b.md --project-root /tmp/test-project
3. Force PRD A to complete in 1 iter (write `- [x]` on the only checkbox manually + set status=completed).
4. Manually invoke ralph_archive_and_advance.sh --project-root /tmp/test-project
5. Within 30s: verify /tmp/test-project/.ralph/iterations/runner.log has nonzero bytes.
6. Within 30s: verify /tmp/test-project/.ralph/loop.lock contains a PID that's alive (ps -p $(cat .ralph/loop.lock)).
7. Within 60s: verify at least one iter-001-* tmux session exists.
8. Negative test: temporarily revert fix #5 (remove the `set +e`), repeat steps 1-4, assert that state.json.status flips to failed_to_start within 30s AND the watchdog does NOT respawn.
```

Step 8 is the regression test that locks in fix #5 — it MUST stay green forever.

### 7.5 — Smart-extension hang watchdog (2026-05-22)

**Status:** ✅ Already implemented upstream in `~/.cursor/skills/ralph/scripts/_loop_inner.sh`. **All the server side has to do is carry the bash verbatim and add a Python-side config layer + extra streaming/reporting fields.**

#### Why this changed

The previous watchdog killed any iter at exactly `HANG_TIMEOUT_SEC` (default 1800s / 30 min) regardless of whether the agent was still productive. This cost ~30 minutes of real work per kill on legitimate big-task iterations — large refactors, multi-file deploys, migration sequences that need 45-60 min of straight execution. The kill was unconditional and there was no way to distinguish "agent has been thinking productively for 30 min" from "agent has been spinning a useless loop".

#### The new model

```
elapsed     watchdog action
────────    ────────────────────────────────────────────────────────────────────────────────
0–1800s     normal iter execution (HANG_TIMEOUT_SEC soft ceiling)
1800s       SOFT CEILING — measure productivity over the next 60s window (HANG_PRODUCTIVE_WINDOW_SEC)
            ├─ if agent.log grew ≥ 1000 bytes (HANG_PRODUCTIVE_GROW_BYTES):
            │  └─ GRANT extension #1 → new budget = 1800 + 1200 = 3000s (50 min)
            │     EMIT extension event {"decision":"granted","extensions_used":1,...}
            └─ if agent.log grew < 1000 bytes:
               └─ DENY extension → KILL iter, exit_marker=RALPH_HANG, kill_reason="productivity_check_failed"
                  EMIT extension event {"decision":"denied","reason":"productivity_check_failed"}
3000s       SAME CHECK — extension #2 if productive → new budget = 4200s (70 min)
4200s       SAME CHECK — extension #3 if productive → new budget = 5400s (90 min, HARD CAP)
5400s       HARD CAP — kill regardless of productivity, kill_reason="max_total_reached"
                  EMIT extension event {"decision":"denied","reason":"max_total_reached"}
            (no further extensions; HANG_MAX_EXTENSIONS=3)

Idle stall detector (HANG_STALL_SEC, default 300s / 5 min) is UNCHANGED and runs in parallel.
"5 min of zero log growth" is still the canonical "agent is stuck" signal and kills immediately
regardless of total elapsed time. So a productive iter that suddenly goes silent for 5 min still
dies at 30 min + stall window, even though it could have lived to 90 min on extension budget.
```

#### Config tunables (all in `<project>/.ralph/config.json` under `loop.*`)

| Config key | Default | Bash var | Effect |
|---|---|---|---|
| `loop.hang_timeout_seconds` | `1800` | `HANG_TIMEOUT_SEC` | Soft ceiling. Productivity check fires here. (Unchanged from pre-2026-05-22.) |
| `loop.hang_stall_seconds` | `300` | `HANG_STALL_SEC` | Idle detector — N seconds of zero log growth = immediate kill. (Unchanged.) |
| `loop.hang_max_total_seconds` | `5400` | `HANG_MAX_TOTAL_SEC` | **NEW.** Hard cap — kill regardless of productivity at this elapsed time. |
| `loop.hang_productive_window_seconds` | `60` | `HANG_PRODUCTIVE_WINDOW_SEC` | **NEW.** How long to measure agent.log growth at each soft ceiling. |
| `loop.hang_productive_grow_bytes` | `1000` | `HANG_PRODUCTIVE_GROW_BYTES` | **NEW.** Minimum log growth in the window to qualify as "productive". |
| `loop.hang_productive_extend_seconds` | `1200` | `HANG_PRODUCTIVE_EXTEND_SEC` | **NEW.** How much to extend the budget when productive. |
| `loop.hang_max_extensions` | `3` | `HANG_MAX_EXTENSIONS` | **NEW.** Max number of extensions per iter. Set to `0` to restore the old hard-30-min-kill behaviour. |

**Backwards compatibility:** projects with no `loop.hang_*` entries in their `config.json` get the new defaults automatically. To pin the old behaviour explicitly: `loop.hang_max_extensions: 0`.

**Server-side wiring:** the OpenHands `config.json` template (`pockethands/.openhands/microagents/ralph-commands.md` mentions the file; the actual template is at `pockethands/runtime/ralph/templates/config.json.tmpl`) must include all 5 new defaults so newly-spawned loops on the server use them. The Flutter "Loop settings" sub-screen (if/when added in a future revision) should expose them with sensible bounds (e.g. `hang_max_total_seconds ∈ [hang_timeout_seconds + 600, 14400]` — 4h hard cap to prevent runaway).

#### Auto-bump of the runner backstop

`_loop_inner.sh` invokes `ralph_runner_claude.sh --total-timeout-sec <N>`. With the smart-extension model, `N` must always be `≥ HANG_MAX_TOTAL_SEC + 120`s — otherwise the inner runner's own timeout would fire before the outer (extending) watchdog gets a chance to evaluate productivity at the upper extensions.

**This is already done in `_loop_inner.sh` line ~288 (`effective_runner_total = max(CLAUDE_TOTAL_TIMEOUT, HANG_MAX_TOTAL_SEC + 120)`).** The server doesn't need to do anything except carry the line verbatim. **DO NOT** add a separate Python-side total-timeout calculation — that would double up on the math and almost certainly drift from the bash.

#### What `stream.sh --json-events` needs to do (T-RP-J4.6 — NEW)

The `stream.sh` script currently emits `header`, `lines`, `footer`, `rollover`, `heartbeat`, `end` events. It needs ONE more event type — `extension` — emitted whenever the source `runner.log` shows a line matching `^\[hang-watchdog\]`:

```python
# Pseudo-code, to be added inside stream.sh's pane-filter loop
for line in new_pane_lines:
    if line.startswith("[hang-watchdog]"):
        # Parse: "[hang-watchdog] iter=13 extended limit=1800→3000 extensions_used=1/3 reason=productive growth=3247 bytes"
        m = re.match(r"\[hang-watchdog\] iter=(\d+) extended limit=(\d+)→(\d+) extensions_used=(\d+)/(\d+) reason=(\S+) growth=(\d+) bytes", line)
        if m:
            emit_event("extension", {
                "iter": int(m.group(1)),
                "extensions_used": int(m.group(4)),
                "max_extensions": int(m.group(5)),
                "new_total_limit_sec": int(m.group(3)),
                "max_total_sec": HANG_MAX_TOTAL_SEC,   # from state.json or config
                "log_growth_bytes": int(m.group(7)),
                "window_sec": 60,                       # from state.json or config
                "decision": "granted",
                "at": now_utc(),
            })
            continue  # don't ALSO emit this line as a `lines` event
        # Parse denied variant: "[hang-watchdog] iter=13 NOT extended reason=productivity_check_failed growth=312 bytes"
        m = re.match(r"\[hang-watchdog\] iter=(\d+) NOT extended reason=(\S+) growth=(\d+) bytes", line)
        if m:
            emit_event("extension", {
                "iter": int(m.group(1)),
                "decision": "denied",
                "reason": m.group(2),
                "log_growth_bytes": int(m.group(3)),
                "at": now_utc(),
            })
            continue
```

**Upstream patch needed:** the user's existing `stream.sh --json-events` doesn't emit `extension` events yet (the smart-extension watchdog was only added 2026-05-22 (today); `stream.sh` was last touched 2026-05-21). This is a small additional patch — same shape as the `header`/`lines`/`footer` work in T-RP-J4.5. **T-RP-J4.6 below covers it.**

#### What `report.sh --json` needs to do (T-RP-J4.7 — NEW)

`report.sh` already emits `hangs_detected`. Two upgrades needed (the hangs_detected entries get richer; a new `extensions_granted_summary` top-level field is added). See §5.2 `/progress` shape for the full schema. The parsing logic:

```python
# Pseudo-code for report.sh's hang-detection scan
hang_iters = []
ext_summary = {"total_extensions_granted": 0, "iters_with_extensions": []}

for iter_dir in sorted_iter_dirs:
    runner_log = read(iter_dir / "runner.log")
    iter_num = int(iter_dir.name.split("-")[1])

    # Count extensions granted to this iter
    granted = [l for l in runner_log.splitlines() if l.startswith("[hang-watchdog]") and "extended" in l and "NOT extended" not in l]
    denied = [l for l in runner_log.splitlines() if l.startswith("[hang-watchdog]") and "NOT extended" in l]

    # Find the hang line (if any)
    hang_line = next((l for l in runner_log.splitlines() if "RALPH_HANG" in l), None)

    if hang_line:
        elapsed = parse_elapsed(runner_log, hang_line)
        kill_reason = "max_total_reached" if elapsed >= 5400 else (
            "productivity_check_failed" if denied else "idle_stall"
        )
        hang_iters.append({
            "iter": iter_num,
            "killed_at": parse_timestamp(hang_line),
            "elapsed_sec_at_kill": elapsed,
            "extensions_granted": len(granted),
            "kill_reason": kill_reason,
            "last_pane_excerpt": tail(read(iter_dir / "pane-snapshot.txt"), 5),
        })

    if granted:
        ext_summary["total_extensions_granted"] += len(granted)
        ext_summary["iters_with_extensions"].append({
            "iter": iter_num,
            "extensions_granted": len(granted),
            "final_runtime_sec": parse_final_runtime(runner_log),
            "outcome": parse_exit_marker(runner_log),  # RALPH_ITER_OK or RALPH_HANG
        })

report["hangs_detected"] = hang_iters
if ext_summary["total_extensions_granted"] > 0:
    report["extensions_granted_summary"] = ext_summary
```

**Upstream patch needed:** same as `stream.sh` — `report.sh` was last touched 2026-05-21 and doesn't know about extensions yet. T-RP-J4.7 covers it.

#### Verification (extends the §7.4 install-time grep-check)

```bash
ssh wsl-host bash -c '
  grep -q "HANG_MAX_TOTAL_SEC=5400" /home/claude/openhands-ralph/bin/_loop_inner.sh || echo "FAIL: smart-extension watchdog missing (HANG_MAX_TOTAL_SEC)"
  grep -q "HANG_PRODUCTIVE_WINDOW_SEC=60" /home/claude/openhands-ralph/bin/_loop_inner.sh || echo "FAIL: smart-extension watchdog missing (HANG_PRODUCTIVE_WINDOW_SEC)"
  grep -q "extensions_used" /home/claude/openhands-ralph/bin/_loop_inner.sh || echo "FAIL: smart-extension watchdog missing (extensions_used)"
  grep -q "HANG_MAX_EXTENSIONS > 0" /home/claude/openhands-ralph/bin/_loop_inner.sh || echo "FAIL: smart-extension watchdog logic missing (extension gate)"
  grep -q "effective_runner_total" /home/claude/openhands-ralph/bin/_loop_inner.sh || echo "FAIL: runner-timeout auto-bump missing"
'
```

Add these grep-checks to the install script's verification block (§7.4) so a future regression that removes the smart-extension model is caught immediately.

#### Test plan (T-RP-J4.6+J4.7 acceptance)

1. **Productive iter test:** spawn a synthetic iter that writes 2000 bytes to `agent.log` every 30s. Verify watchdog grants extension at 1800s (`extension` event with `decision:"granted"`, `extensions_used:1`, `new_total_limit_sec:3000`), at 3000s (`extensions_used:2`, `new_total_limit_sec:4200`), at 4200s (`extensions_used:3`, `new_total_limit_sec:5400`), and kills at 5400s with `kill_reason:"max_total_reached"`.
2. **Unproductive iter test:** spawn a synthetic iter that does nothing (writes 0 bytes after 1800s). Verify watchdog kills at ~1860s (1800s ceiling + 60s window) with `extension` event `decision:"denied"`, `reason:"productivity_check_failed"`, then `footer` event `exit_marker:"RALPH_HANG"`.
3. **Mixed iter test:** spawn an iter that's productive at extensions 1 and 2 but goes idle for extension 3. Verify `granted` events at 1800s and 3000s, `denied` event at 4200s, kill at 4260s. `hangs_detected[].extensions_granted == 2`, `kill_reason == "productivity_check_failed"`.
4. **Backwards-compat test:** set `loop.hang_max_extensions: 0` in `config.json`. Verify watchdog kills at exactly 1800s with NO extension events emitted (old behaviour preserved).
5. **Flutter UI test:** when `current_iter_extensions_used > 0` on `/status`, verify the dashboard renders a 📈 "Productive, extended" badge — NOT a 🔴 "stuck" badge — even at 4500s elapsed.


---

## §8 — Ralph microagents for the OpenHands agent runtime

The OpenHands runtime agent (the thing that responds to your normal chat messages) needs to know about Ralph so it can:
1. Recognize when you've typed a `/ralph*` command (or a natural-language variant) and route it correctly
2. Explain Ralph to you if you ask "what does /ralph do?"
3. Help you draft PRDs that are Ralph-friendly (clear acceptance criteria, independently-testable tasks)
4. Render the rich progress report and the live pane stream with the right formatting

The OpenHands equivalent of a Cursor skill is a **microagent** — a markdown file under `.openhands/microagents/<name>.md` with `triggers:` frontmatter, auto-loaded when the agent sees a matching keyword in the user's message. We provision **four** microagents (one per Cursor-side skill) so the trigger surface matches what the user already has muscle memory for on Mac:

| Microagent | Covers | Cursor skill mirrored |
|---|---|---|
| `ralph-commands.md` | `/ralph`, `/ralph-status`, `/ralph-stop`, `/ralph-answer` + natural-language variants | `~/.cursor/skills/ralph/SKILL.md` |
| `ralph-progress.md` | `/ralph-progress` + "morning report" variants | `~/.cursor/skills/ralph-progress/SKILL.md` |
| `ralph-stream.md` | `/ralph-stream`, `/ralph-tail`, `/ralph-watch`, `/ralph-live` + "watch ralph" variants | `~/.cursor/skills/ralph-stream/SKILL.md` |
| `ralph-queue.md` | `/ralph-queue`, `/ralph-queue-add`, `/ralph-queue-list`, `/ralph-queue-remove`, `/ralph-queue-clear` + "queue ralph"/"line up ralph"/"ralph next"/"what's queued" variants | `~/.cursor/skills/ralph-queue/SKILL.md` |

### 8.1 — `pockethands/.openhands/microagents/ralph-commands.md`

(Covers `/ralph`, `/ralph-status`, `/ralph-stop`, `/ralph-answer`.)

```markdown
---
triggers: ["/ralph", "/ralph-status", "/ralph-stop", "/ralph-answer", "ralph this", "ralph loop", "kick off ralph", "ralph overnight", "start a ralph loop"]
---

# Ralph Slash Commands

The user has invoked Ralph — a long-running autonomous build loop that runs on this
server (NOT on the user's Mac). The user is likely on their phone via Pockethands.

## What each command does

| Command | What you do |
|---|---|
| `/ralph <text>` + optional PRD attachment | Call `ralph_start(prd_markdown=..., branch_suffix=...)` MCP tool. If no PRD attached, ask the user to either attach one OR tell you to draft one from their description. |
| `/ralph-status` | Call `ralph_status()` MCP tool. Return a one-line summary + tracker progress bar. Cheap, use this for "is it still going?". |
| `/ralph-stop` | Confirm with user, then call `ralph_stop(graceful=true)`. |
| `/ralph-answer <question_id> <answer>` | Call `ralph_answer(question_id, answer_markdown)`. |

For `/ralph-progress` (rich morning report) → the `ralph-progress` microagent handles it.
For `/ralph-stream` (live pane) → the `ralph-stream` microagent handles it.

## Drafting a PRD when the user gives a freeform description

If the user says `/ralph build the auth refactor` without a PRD file, ask:
"What's the goal? I'll draft a PRD with acceptance criteria you can review before
kicking off Ralph."

Then draft a PRD with:
- 1-paragraph goal statement
- Flat checkbox list of 5-30 independently-testable acceptance criteria
- "Out of scope" section to prevent Ralph from wandering
- Suggested test cmd + lint cmd (based on detected stack)

Get the user's approval, then call `ralph_start` with the drafted PRD.

## When NOT to use Ralph

- Single-file edits ("fix the typo on line 42")
- Questions / analysis (no code to commit)
- Anything destructive without a sandbox

## Where Ralph runs

Ralph runs on the SERVER (this WSL instance), using `claude` CLI in tmux. It has
access to the same MCPs you do: sentinel, obsidian, mempalace, dbmcp, playwright.
The user's Mac is NOT involved — they can lock their phone and walk away.
```

### 8.1.2 — `pockethands/.openhands/microagents/ralph-progress.md`

(Covers `/ralph-progress` plus all the natural-language morning-report variants.)

```markdown
---
triggers: ["/ralph-progress", "morning report", "ralph report", "ralph results", "ralph summary", "how did ralph go", "how is ralph going", "is ralph done", "what did ralph do overnight", "what happened overnight", "anything need my attention", "any questions from ralph"]
---

# Ralph Progress — Morning Report

The user wants a rich report on the Ralph loop. Mirrors the Cursor `ralph-progress`
skill (~/.cursor/skills/ralph-progress/SKILL.md).

## What to do

1. Call `ralph_progress()` MCP tool.
2. If response is `{"error": "no_loop"}` → tell user "No Ralph loop on this project — start one with `/ralph`."
3. Render the JSON as a structured markdown report with these sections (in order):
   - **Header** — project, branch, runner kind, started/last-active, current state (use 🟢/🟡/🔴 emoji per state)
   - **🔴 Attention items** (PIN AT TOP if non-empty) — items needing human action
   - **Progress** — `{tasks_done}/{tasks_total}` tasks ✓, `{iters_run}` iters, last outcome
   - **Recent activity** — last 5 iters as a bulleted list
   - **Questions raised** — for each: question, oracle answer, oracle confidence, sentinel verdict (if any)
   - **Failed iters** — iter#, task, lesson learned
   - **Hangs detected** — iter#, killed_at, last pane excerpt
   - **Sentinel reviews** — counts of critical/warning/info per iter
   - **Commits** — `git log --oneline` style, last 20
4. After the report, suggest next steps:
   - Still running → "ETA ~Xm — I'll re-check on `/ralph-progress`. Use `/ralph-stream` to watch the current iter."
   - Done, all clean → "✅ All tasks complete, here's what got built. Review on branch `<branch>`."
   - Done with issues → walk through each attention item, ask user to confirm/fix.

## What NOT to do

- Don't call `ralph_status()` instead — that returns lightweight JSON without the report.
- Don't stop the loop, start a new one, or answer pending questions. Those have their own commands.
- Don't paraphrase oracle answers — quote them verbatim in code blocks so the user can audit.
```

### 8.1.3 — `pockethands/.openhands/microagents/ralph-stream.md`

(Covers `/ralph-stream` and all its aliases. Read-only.)

```markdown
---
triggers: ["/ralph-stream", "/ralph-tail", "/ralph-watch", "/ralph-live", "stream ralph", "ralph stream", "tail ralph", "show me what ralph is doing", "what is ralph doing right now", "show ralph thinking", "watch ralph think", "show ralph live", "ralph live", "attach to ralph", "follow ralph"]
---

# Ralph Stream — Live Agent View (continuous)

The user wants to see what the currently-running Ralph iter is doing RIGHT NOW —
the live tmux pane content, streamed continuously with iter-rollover handling.
Mirrors the Cursor `ralph-stream` skill (~/.cursor/skills/ralph-stream/SKILL.md)
including its diff-and-emit-new-lines-only behaviour.

## Why this isn't a one-shot

The Cursor skill captures the tmux pane every 3s, diffs against the previous snapshot,
and prints only NEW lines. The user sees a readable, ever-growing stream of Claude's
commands, tool outputs, and progress spinners. The server endpoint does the same thing
via Server-Sent Events. **Do NOT try to snapshot once and re-call** — that would
either duplicate content or miss content. Let the SSE stream do the diffing for you.

## Read-only guarantee

This microagent ONLY opens an SSE stream that captures pane output server-side. It NEVER:
- Attaches interactively (would steal control from Ralph)
- Sends keys to the session
- Kills, restarts, or modifies any Ralph state

## What to do

1. Default: call `ralph_stream(duration_sec=120, interval_sec=3, lines=80)`.
   - `duration_sec=120` for "show me a quick look" — 2 minutes of live stream.
   - User can stop the agent at any time to close the stream.
2. If user explicitly asks to watch for longer ("stream for 10 minutes", "watch until done"):
   call `ralph_stream(duration_sec=600)` (or up to 1800).
3. The MCP tool yields SSE events as they arrive. Render each event:

   - **`header`**: emit a divider with iter number, `M/N tasks complete`, and the first-unchecked task. Example:
     ```
     ━━━ Iter 13 — openhandapp ━━━
       Progress: 26 / 31 tasks complete
       Task: Add JWT refresh endpoint
     ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
     ```
   - **`lines`**: append `data.text` to the current code block. NO dedup needed — already diffed server-side.
   - **`footer`**: emit a footer divider with the exit marker. Example: `═══ Iter 13 exit: RALPH_ITER_OK ═══`
   - **`rollover`**: print a transition note ("→ moving to iter 14…"). Next event will be a new `header`.
   - **`heartbeat`**: ignore (or, if helpful, update an "alive Xs ago" indicator at the bottom).
   - **`end`**: print a final footer with `data.reason`. Stream is over — tell user how to start a new one if they want.

4. Render pane content in a `text` fenced code block (NEVER paraphrase — the user wants verbatim agent output).

## Edge cases

- HTTP 404 with `{"state": "completed"}` → "Loop finished — use `/ralph-progress` for the report."
- HTTP 404 with `{"state": "paused_question"}` → "Loop paused on a question — use `/ralph-progress` to see it."
- HTTP 404 with `{"state": "stopped"}` → "Loop is stopped — start a new one with `/ralph` if needed."
- HTTP 429 → "Another stream is already active for this project — close it first or wait for it to end."
- `end` event with `reason: "no_session_5min"` → "Stream ended — no live iter for 5 minutes. The loop may have completed or been paused."

## Anti-patterns (never do these)

- Do NOT call `ralph_stream` repeatedly in a tight loop — open ONE SSE connection and let it run.
- Do NOT request `duration_sec > 1800` unprompted — that ties up the server connection.
- Do NOT use this to debug Ralph itself — use `/ralph-progress` for state.
- Do NOT paraphrase the pane content — render it verbatim in a code block.
- Do NOT dedup `lines` events client-side — the server already diffed them; deduping again would drop legitimately-repeated lines (e.g. a progress spinner the agent printed twice).
```

### 8.1.4 — `pockethands/.openhands/microagents/ralph-queue.md`

(Covers `/ralph-queue`, `/ralph-queue-add`, `/ralph-queue-list`, `/ralph-queue-remove`, `/ralph-queue-clear` plus all natural-language variants. Mirrors `~/.cursor/skills/ralph-queue/SKILL.md` 1:1.)

```markdown
---
triggers: ["/ralph-queue", "/ralph-queue-add", "/ralph-queue-list", "/ralph-queue-remove", "/ralph-queue-clear", "queue ralph", "queue a ralph", "queue PRD", "line up ralph", "add to ralph queue", "schedule next ralph", "ralph next", "what's queued", "show ralph queue", "remove from queue", "clear queue"]
---

# Ralph Queue — line up the next PRD

The user wants to add, list, remove, or clear PRDs from this project's Ralph queue.
After a Ralph loop finishes cleanly, the next queued PRD will start automatically
without the user needing to be at the keyboard. Mirrors the Cursor `ralph-queue`
skill (~/.cursor/skills/ralph-queue/SKILL.md).

## Per-project isolation (CRITICAL)

The queue is ALWAYS per-project, derived from the current project_id in the conversation
context. Each project's queue is at `<project>/.ralph/queue.json`. NEVER touch another
project's queue, even if mentioned by name. The MCP tools `ralph_queue_*` always
auto-resolve to the current project — never accept a `project_id` override from the user.

## What each command does

| Command | What you do |
|---|---|
| `/ralph-queue` (no args) or `/ralph-queue-list` | Call `ralph_queue_list()`. Render a numbered table: position, PRD title (from first H1), tracker count, added timestamp. If empty: "Queue is empty. Use `/ralph-queue-add` + attach a PRD to add one." Also surface `queue_halted` state if present. |
| `/ralph-queue-add` + PRD attachment | Call `ralph_queue_add(prd_markdown=<base64>, prd_filename=<original>)`. If no attachment: ask "Attach a PRD markdown file to add to the queue." If attached but no checkboxes: explain that Ralph needs `- [ ]` tracker boxes and offer to draft one. On success, confirm: "Added <title> to the queue (position N). Will run after <currently-active-or-position-N-1>." |
| `/ralph-queue-remove <pos\|id>` | Confirm with user (`"Remove position 2: billing-prd? [y/N]"`), then call `ralph_queue_remove(target)`. |
| `/ralph-queue-clear` | Confirm with user (`"Clear all N queued PRDs? [y/N]"`), then call `ralph_queue_clear()`. |

## How auto-advance works (explain to user when they ask)

When the active Ralph loop finishes:

| Final loop status | What happens |
|---|---|
| `completed` / `finished` (all tracker boxes ✅) | Server auto-archives `.ralph/` → `.ralph-<slug>/`, pops the next queued PRD, runs `ralph_init.sh` on it, propagates the remaining queue, and spawns a new `ralph_run.sh --unlimited`. The new PRD branches off whatever `dev` HEAD is at that moment — so it sees ALL the commits from the previous PRD. |
| `paused_max_failures` / `awaiting_human` / `killed` / `stopped` | Queue HALTS. Nothing archived, nothing started. User must resolve the halted run first (`/ralph-answer` or `/ralph-progress` to see what's blocking, then either fix manually or restart the loop). |

This is intentional — if a run halts with questions or blockers, the user almost
certainly wants to look at them before charging ahead with the next PRD.

## Branch model

Each queued PRD gets a fresh `ralph/<timestamp>` branch (created by `ralph_init.sh`),
branched off whatever the project's `dev` HEAD is at start. Because each Ralph iter
auto-commits + pushes to `dev`, the queued PRD inherits ALL the code work the previous
run produced. Cumulative builds across multiple PRDs work naturally.

## When the user is unsure what to queue

Suggest queueable patterns:
- "Add billing on top of the auth refactor you're running" → write a PRD that uses
 the auth code (it'll be on `dev` by the time billing's loop starts)
- "Run independent feature A then independent feature B back-to-back overnight"
- "Run a refactor PRD, then a test-tightening PRD on the refactored code"

NOT queueable cleanly (warn the user):
- PRDs that conflict on the same files as the active PRD — better to wait and queue
 AFTER the first one is done so the user can review for conflicts first
- Anything destructive (DB migrations the user wants to review) — queue is set-and-forget

## What NOT to do

- NEVER call `ralph_start()` from this microagent — that's for `/ralph`, not queue ops.
- NEVER skip the confirmation on `remove`/`clear` — those are irreversible UI actions.
- NEVER auto-fix a halted queue by starting a new loop — the HALT is by design; ask the user.
- NEVER promise the queue will run if there's no active loop — queues only auto-advance
 from a completing loop. If the queue is full but no loop is running, tell the user
 to `/ralph` the first one manually (or use `/ralph` with the first queued PRD's path).
```

### 8.2 — MCP tool wrappers for the agent

The microagent above references tools like `ralph_start`. These need to exist as MCP tools the agent can call. Option A: extend an existing MCP. Option B: a new tiny MCP server.

**Recommendation: extend `openhands-tools` MCP** (the existing in-process MCP that exposes Read/Write/Bash etc.) with **11 new tools** (6 core + 4 queue + `ralph_review`, one per REST endpoint):

```python
# openhands/runtime/tools/ralph.py

@tool
async def ralph_start(prd_markdown: str, branch_suffix: str = "", model_override: str | None = None) -> dict:
    """Start a Ralph loop on the current project. Returns the loop_id and tracker summary."""
    project_id = get_current_project_id()
    return await http_post(f"http://localhost:8080/api/v1/ralph/start", json={
        "project_id": project_id,
        "prd_markdown": prd_markdown,
        "branch_suffix": branch_suffix,
        "model_override": model_override,
    })

@tool
async def ralph_status() -> dict:
    """Get the lightweight status of the active Ralph loop on the current project (or null if none).
    Use this for "is it still going?" — cheap JSON poll, used by the dashboard tile."""
    project_id = get_current_project_id()
    return await http_get(f"http://localhost:8080/api/v1/ralph/status", params={"project_id": project_id})

@tool
async def ralph_progress() -> dict:
    """Get the RICH morning-after report on the Ralph loop — tracker, recent activity, questions+oracle
    answers, failed iters with lessons, hangs, sentinel verdicts, commit log, attention items.
    Used by the /ralph-progress command. Server runs ralph_report.sh against the project's .ralph/ dir."""
    project_id = get_current_project_id()
    return await http_get(f"http://localhost:8080/api/v1/ralph/progress", params={"project_id": project_id})

@tool
async def ralph_stream(duration_sec: int = 120, interval_sec: int = 3, lines: int = 80) -> AsyncIterator[dict]:
    """Open a continuous SSE stream of the running Ralph iter's live tmux pane (read-only).
    Yields events as they arrive: `header`, `lines`, `footer`, `rollover`, `heartbeat`, `end`.
    Iter rollovers are handled inside the stream (footer → rollover → new header). Server diffs
    pane content so `lines` events only contain newly-appeared text — no client-side dedup needed.
    Used by the /ralph-stream command. Default 2-min stream; user can ask to extend up to 30min."""
    project_id = get_current_project_id()
    async for event in http_get_sse(f"http://localhost:8080/api/v1/ralph/stream", params={
        "project_id": project_id, "duration_sec": duration_sec,
        "interval_sec": interval_sec, "lines": lines,
    }):
        yield event    # {"event": "header"|"lines"|..., "data": {...}}

@tool
async def ralph_stop(graceful: bool = True) -> dict:
    """Stop the active Ralph loop on the current project."""
    project_id = get_current_project_id()
    return await http_post(f"http://localhost:8080/api/v1/ralph/stop", json={
        "project_id": project_id, "graceful": graceful
    })

@tool
async def ralph_answer(question_id: str, answer_markdown: str) -> dict:
    """Answer a paused-question in the active Ralph loop. Resumes the loop."""
    project_id = get_current_project_id()
    return await http_post(f"http://localhost:8080/api/v1/ralph/answer", json={
        "project_id": project_id, "question_id": question_id, "answer_markdown": answer_markdown
    })

# ───── Queue tools (mirror ralph_queue.sh 1:1) ─────

@tool
async def ralph_queue_list() -> dict:
    """List PRDs queued on the current project. Returns {version, entries: [...],
    active_loop_id, active_loop_status, auto_advance_enabled}. Use this for
    /ralph-queue (no args) and /ralph-queue-list."""
    project_id = get_current_project_id()
    return await http_get("http://localhost:8080/api/v1/ralph/queue", params={"project_id": project_id})

@tool
async def ralph_queue_add(prd_markdown: str, prd_filename: str, init_args: list[str] | None = None) -> dict:
    """Add a PRD to the END of the current project's queue. The PRD will run when the
    currently-active Ralph loop finishes CLEANLY (status=completed). If the active loop
    halts (paused_max_failures / awaiting_human / killed), the queue stays put until the
    user resolves it. Returns the new entry."""
    project_id = get_current_project_id()
    return await http_post("http://localhost:8080/api/v1/ralph/queue/add", json={
        "project_id": project_id, "prd_markdown": prd_markdown,
        "prd_filename": prd_filename, "init_args": init_args or [],
    })

@tool
async def ralph_queue_remove(target: str) -> dict:
    """Remove an entry from the current project's queue. `target` is either a 1-based
    position (e.g. "1" = next to run) or a full entry id (e.g. "q-1716345600-billing-prd").
    Returns the removed entry."""
    project_id = get_current_project_id()
    return await http_post("http://localhost:8080/api/v1/ralph/queue/remove", json={
        "project_id": project_id, "target": target,
    })

@tool
async def ralph_queue_clear() -> dict:
    """Clear ALL pending entries from the current project's queue. Does NOT affect the
    currently-running loop. Returns {cleared: <prior-entry-count>}."""
    project_id = get_current_project_id()
    return await http_post("http://localhost:8080/api/v1/ralph/queue/clear", json={
        "project_id": project_id,
    })

@tool
async def ralph_review(archive_slug: str | None = None) -> dict:
    """Get the rich report for an ARCHIVED Ralph run (i.e. a `.ralph-<slug>/` dir).
    With no slug, returns the list of available archives. With a slug, returns the
    same shape as ralph_progress() but pointed at the archive instead of the live
    `.ralph/`. Used by /ralph-review <slug>."""
    project_id = get_current_project_id()
    params = {"project_id": project_id}
    if archive_slug:
        params["archive"] = archive_slug
    return await http_get("http://localhost:8080/api/v1/ralph/review", params=params)
```

**Per-project resolution:** all queue tools use `get_current_project_id()` from the
conversation context — they NEVER accept a `project_id` override from the user. This
matches the Cursor skill's "always auto-resolves from $PWD" invariant and prevents
the agent from accidentally adding a PRD to the wrong project's queue.

This means: agent calls tool → tool calls REST endpoint → endpoint calls supervisor via Unix socket → supervisor launches/queries the bash scripts. Clean separation.

---

## §9 — Phased rollout (the actual build plan)

This section is what Ralph itself would execute. Roughly mirrors the structure of the main provisioning plan.

### Phase J — Server-side Ralph backend (12-15 hr — was 10-12 before queue was added)

**T-RP-J1** — Install `claude` CLI + tmux inside WSL, do one-time interactive login.
- `npm i -g @anthropic-ai/claude-code` + `apt-get install tmux`
- User-blocking: **Yes (one-time).** Need user to type Claude Max email + paste auth code. Document the steps; can't be automated.

**T-RP-J2** — Write `pockethands/scripts/install_ralph_bin.sh` and run it.
- Copies scripts from Mac to `/home/claude/openhands-ralph/bin/`
- User-blocking: No (Ralph runs it).

**T-RP-J3** — Register MCPs at user scope for the WSL `claude` install.
- `claude mcp add sentinel ...` × 5
- User-blocking: No.

**T-RP-J4** — End-to-end test the bash loop OUTSIDE the OpenHands integration.
- Create a tiny test project, drop a 3-task PRD, run `ralph_init.sh + ralph_run.sh --unlimited` manually.
- Verify: loop runs, MCPs work, sentinel.review fires, oracle answers a forced question.
- ALSO verify: run `ralph_report.sh --json` and `ralph_stream.sh --json` against the live `.ralph/` and a live tmux session — both produce parseable JSON.
- This is the **GO/NO-GO gate** for the rest of Phase J. If it fails here, the architecture needs rework before any UI changes.
- User-blocking: No (Ralph does it).

**T-RP-J4.5** — ✅ **DONE 2026-05-21** (upstream on Mac, awaiting commit). Add `--json` flag to `report.sh` and `--json-events` flag to `stream.sh`.

What was implemented:
- `~/.cursor/skills/ralph-progress/scripts/report.sh --json`: emits ONE JSON object then exits. Top-level keys: `loop_id`, `header`, `progress`, `loop_status`, `recent_activity`, `questions_raised`, `pending_questions`, `failed_iters`, `hangs_detected`, `sentinel_reviews`, `commits`, `attention_items`, `schema_version`. Validated against live `.ralph/`.
- `~/.cursor/skills/ralph-stream/scripts/stream.sh --json-events`: emits NDJSON events to stdout, one per line. Event types: `header` (iter + project + session + `tasks_done`/`tasks_total` + first_unchecked + interval_sec + duration_sec), `lines` (iter + at + text), `footer` (iter + exit_marker), `rollover` (prev_iter + next_iter + new_session), `heartbeat` (every 30s of stream idleness, with `elapsed_sec`), `end` (reason ∈ {`duration_cap`, `no_session_at_start`, `signal_TERM`, `signal_INT`, `signal_HUP`}). Strict project-locking preserved (matches `state.json.current_iter` against `ralph-iter-NNN-*`, never crosses projects).
- **SIGTERM cleanup verified:** when the supervisor sends TERM (on client SSE disconnect), the script's trap emits a final `{"event":"end","reason":"signal_TERM"}` then exits 143. The temp diff files (`/tmp/ralph-stream-{prev,curr}.*`) are removed on every exit path. This is exactly the behaviour the SSE proxy needs — no orphaned subprocesses, clean final frame.
- Stderr stays clean in JSON mode (Python deprecation warning fixed).
- Human-readable mode (default) is unchanged so the Cursor skills work identically on Mac.

Open items (server-side, NOT skill-side):
- The `loop_completed` and `loop_stopped` end-reasons aren't yet emitted by `stream.sh` — they need the supervisor to detect those states externally and SIGTERM the script. That's part of T-RP-J6 (REST endpoint implementation), not the upstream skill change.

User-blocking: No (already done; user should commit the changes when ready).

**T-RP-J4.6** — **NEW** — Upstream patch: add `extension` event emitter to `~/.cursor/skills/ralph-stream/scripts/stream.sh --json-events`.

- Add NDJSON `extension` event emission when the source `runner.log` matches `^\[hang-watchdog\]` per §7.5 ("What stream.sh --json-events needs to do"). Parse both granted and denied variants.
- Human-readable mode (default — no `--json-events`) gets a one-line "📈 Iter 13 extended +20min (productivity: 3247 bytes/60s, ext 1/3)" or "💀 Iter 13 NOT extended — productivity check failed (312 bytes/60s, below 1000 threshold)" rendered inline with the other pane content. So a user watching `stream.sh` directly on the Mac sees the extension activity too.
- Must NOT emit the matched `[hang-watchdog]` line as a `lines` event (clients would see the same info twice; the `extension` event is the canonical surface).
- Strict project-locking preserved (same `state.json.current_iter` matching as the existing event types).
- **Unit test:** craft a fixture `runner.log` with 3 `[hang-watchdog] iter=13 extended ...` lines + 1 `[hang-watchdog] iter=13 NOT extended ...` line. Pipe through `stream.sh --json-events --once` (or whatever one-shot mode exists). Assert exactly 4 `extension` events emitted in order, zero `lines` events containing `[hang-watchdog]`.
- User-blocking: No (Ralph does it on Mac, then re-runs install on server).

**T-RP-J4.7** — **NEW** — Upstream patch: add `extensions_granted_summary` + enrich `hangs_detected[]` in `~/.cursor/skills/ralph-progress/scripts/report.sh --json`.

- Per §7.5 ("What report.sh --json needs to do"): scan each iter's `runner.log` for `[hang-watchdog]` lines, count granted vs denied, populate the new fields.
- Backwards-compat: if zero iters got extensions, OMIT `extensions_granted_summary` (don't emit an empty object — keeps the JSON tidy for the common case).
- Enrich each `hangs_detected[]` entry with `elapsed_sec_at_kill`, `extensions_granted`, `kill_reason` per §5.2 `/progress` shape.
- Human-readable mode renders a new "Extensions granted" section between "Failed iters" and "Hangs detected" when `total_extensions_granted > 0`. Format: one-liner per iter, e.g. "Iter 13: 2 extensions, finished OK in 79min (4740s)".
- **Unit test:** fixture `.ralph/` with a mix of clean iters, productive-extended iters, hang-killed-after-extensions iters. Validate the full JSON shape with `jq` + schema check.
- User-blocking: No.

**T-RP-J5** — Build the supervisor (`openhands/server/services/ralph_supervisor.py`).
- Owns project registry, watches state.json files, exposes Unix socket API.
- Add dispatch methods:
  - `run_report(project_id) → dict` (one-shot: shells out to `ralph_report.sh --json`, parses stdout, returns).
  - `open_stream(project_id, duration_sec, interval_sec, lines) → AsyncIterator[bytes]` (long-running: spawns `ralph_stream.sh --json-events ...` as subprocess, yields each stdout line. On caller cancellation/disconnect, SIGTERMs the subprocess + waits up to 3s, then SIGKILLs).
- Stream endpoint enforces **1 active stream per project_id** (in-memory dict of active connections). If a second client tries to open one, return 429.
- **Hang-watchdog config propagation (added 2026-05-22 — §7.5):** the supervisor's `start_loop()` method must accept optional `hang_*` overrides in the `/start` request body and inject them into the new project's `config.json` before invoking `ralph_init.sh`. Defaults baked into `pockethands/runtime/ralph/templates/config.json.tmpl`: `hang_timeout_seconds: 1800`, `hang_stall_seconds: 300`, `hang_max_total_seconds: 5400`, `hang_productive_window_seconds: 60`, `hang_productive_grow_bytes: 1000`, `hang_productive_extend_seconds: 1200`, `hang_max_extensions: 3`. The supervisor also surfaces these (resolved) values on `/status` so the Flutter UI can render accurate "Xm remaining" indicators.
- **`current_iter_*` field computation (added 2026-05-22):** on every `/status` call, the supervisor reads `.ralph/iterations/iter-<NNN>/runner.log` (latest iter), greps for the highest `[hang-watchdog] iter=N extended limit=...→X extensions_used=Y/Z` line, derives `current_iter_extensions_used=Y` and `current_iter_hang_budget_sec=X`. If no extensions yet, returns `0` and `HANG_TIMEOUT_SEC` (from config). `current_iter_elapsed_sec` is `now - iter_started_at` (read from runner.log's first timestamp or state.json's `current_iter_started_at`).

**T-RP-J6** — Build the REST endpoints (`openhands/server/routes/ralph.py`).
- **6 core endpoints** per §5.2: `start`, `status`, `progress`, `stream` (**SSE — `StreamingResponse` with `media_type="text/event-stream"`**), `stop`, `answer`. Wire to supervisor via Unix socket.
- **5 queue endpoints** per §5.2: `GET /queue`, `POST /queue/add`, `POST /queue/remove`, `POST /queue/clear`, `GET /review` (the review endpoint shells out to `ralph_report.sh --json` pointed at the archive dir). Wire to supervisor's `run_queue(project_id, cmd, args)` dispatch which shells out to `ralph_queue.sh` and parses its output. All queue mutations atomically rewrite `queue.json` via the bash (no double-write race).
- `/stream` endpoint: async generator that iterates `supervisor.open_stream(...)`, formats each NDJSON line as `event: <type>\ndata: <json>\n\n`. Emit `heartbeat` event every 30s of stream idleness. Catch client disconnect (`asyncio.CancelledError`) → close upstream subprocess cleanly.
- **Queue auto-advance integration:** the `/stream` endpoint, when it observes a `rollover` event from `stream.sh` AND the new session's iter is `iter-001-*` (fresh init), surfaces it as `rollover` with `reason: "queue_advance"` and includes the new PRD's slug + tracker count. The Flutter screen renders this distinctively (see §6.1 `ralph_stream_screen.dart`).
- Integration tests for all endpoints, including: fixture `.ralph/` dir with answered questions + failed iters for `/progress` shape; synthetic tmux session for `/stream` (bash one-liner that loops printing every 2s to a tmux pane); end-to-end SSE test that opens a stream, asserts at least one `header` + one `lines` event arrive within 10s, then disconnects and asserts the subprocess is reaped; **queue round-trip test (add 3 PRDs → list → remove position 2 → list → clear → list empty); auto-advance integration test (build a fixture .ralph/ with status=completed + 2 queue entries → call the supervisor's queue_advance hook → assert `.ralph-<slug>/` archive created, new `.ralph/` initialised with the popped PRD, queue propagated minus the head, new ralph_run.sh PID alive with PPID=1)**; **silent-death regression test (per §7.4 step 8): temporarily revert fix #5 (`set +e` line) in a copy of `_loop_inner.sh`, run the same auto-advance fixture, assert `state.json.status` flips to `failed_to_start` within 30s AND the supervisor's `respawnable_statuses` check correctly skips it (no respawn attempt). Restore fix #5 before exiting the test.**

**T-RP-J6.5** — **NEW** — Build queue auto-advance hook integration. **READ §7.4 BEFORE STARTING — the silent-death postmortem documents five compounding bugs that fired ONLY on this code path; all must be ported verbatim.**

- Verify the install carried all 5 fixes from §7.4 by running the grep-check block from §7.4 "How to confirm the port carries the fixes" — wire this into the install script as an exit-1-on-fail check.
- The spawn pattern is no longer "`& disown`" — it's `ralph_detached_spawn.sh` (Python double-fork). Confirm `/usr/bin/python3` exists on the WSL target (§7.2.5). The grandchild process MUST have `PPID=1` after spawn; if `ps -o ppid=` shows anything else, the double-fork failed.
- Reproduce the §7.4 happy-path test (steps 1-7) on a real WSL install end-to-end. Must pass before T-RP-J7 starts.
- Reproduce the §7.4 negative test (step 8) — revert fix #5, assert `state.json.status=failed_to_start` fires, watchdog does NOT respawn. Then re-apply fix #5. This locks in the regression test.
- Write a destructive test: start a loop with `--max-iter 3` (will complete after 3 trivial PRD boxes), add a 2nd PRD to the queue, kill the supervisor, restart the supervisor. Verify the 2nd PRD's loop is running (supervisor re-adopted it from `state.json` discovery). This validates the inotify discovery path AND that the python double-fork survives a supervisor restart.
- **Supervisor HALT list:** ensure the Python supervisor's `respawnable_statuses` excludes ALL entries in §5.4.1's table — `failed_to_start` being the new one. Wire this off a shared `pockethands/ralph/halt_statuses.txt` constant referenced from both Python and the WSL-ported watchdog scripts (§5.4.1) so Mac and server can't drift.

**T-RP-J7** — Add MCP tool wrappers (`openhands/runtime/tools/ralph.py`).
- **11 tools** per §8.2: 6 core (`ralph_start`, `ralph_status`, `ralph_progress`, `ralph_stream`, `ralph_stop`, `ralph_answer`) + 4 queue (`ralph_queue_list`, `ralph_queue_add`, `ralph_queue_remove`, `ralph_queue_clear`) + `ralph_review`. Register in the runtime's tool registry.

**T-RP-J8** — Write **four** microagents in `pockethands/.openhands/microagents/`:
- `ralph-commands.md` — `/ralph`, `/ralph-status`, `/ralph-stop`, `/ralph-answer` + natural-language triggers (§8.1)
- `ralph-progress.md` — `/ralph-progress` + morning-report natural-language triggers (§8.1.2)
- `ralph-stream.md` — `/ralph-stream`, `/ralph-tail`, `/ralph-watch`, `/ralph-live` + "show me what ralph is doing" variants (§8.1.3)
- `ralph-queue.md` — `/ralph-queue`, `/ralph-queue-add`, `/ralph-queue-list`, `/ralph-queue-remove`, `/ralph-queue-clear` + "queue ralph"/"line up ralph"/"ralph next"/"what's queued" variants (§8.1.4)
- All auto-loaded by upstream OpenHands on matching triggers. Verify by typing each command in a conversation and checking the agent calls the right tool.

**T-RP-J9** — Add systemd unit (`pockethands/systemd/ralph-supervisor.service`) + WSL2 systemd-enable.
- Enable systemd in WSL via `/etc/wsl.conf` `[boot] systemd=true`. Reboot WSL once.
- Install and `systemctl enable --now ralph-supervisor`.

**T-RP-J10** — Permissions: add `ralph:*` to the GitHub OAuth allow-list.
- Edit `openhands/server/auth/permissions.py`.
- Permissions: `ralph:start`, `ralph:read`, `ralph:stop`, `ralph:answer`, `ralph:queue:write`. (`ralph:read` covers `/queue` GET and `/review`.) All gated to `joseph-lewis` + brother's-handle for v1.

### Phase K — Flutter Pockethands client (7-9 hr — was 5-7 before queue was added)

**T-RP-K1** — Add `lib/services/ralph_api.dart` typed client.
- 11 methods, one per REST endpoint. Dart models for `RalphStatus` (includes `current_iter_elapsed_sec`, `current_iter_extensions_used`, `current_iter_hang_budget_sec`), `RalphProgress` (includes `extensions_granted_summary`, enriched `hangs_detected[]` with `extensions_granted` / `kill_reason`), `RalphStreamEvent` (sealed class with subtypes for `header`, `lines`, `footer`, `rollover`, `heartbeat`, **`extension`** (added 2026-05-22 §7.5 — both granted and denied variants), `end`), `RalphQueueEntry`, `RalphArchive`.

**T-RP-K2** — Add `lib/services/slash_command_handler.dart` with regex parsing.
- 12 commands + aliases per §6.2. Wire into `chat_input.dart`.

**T-RP-K3** — Build `lib/screens/ralph_dashboard_screen.dart`.
- Per §6.4 UI sketch. Includes "Stream live" + "View report" buttons that open the dedicated screens.

**T-RP-K3.1** — Build `lib/screens/ralph_progress_screen.dart` (rich report).
- Renders all sections from §5.2 `/progress` shape. 🔴 attention items pinned at top. Expandable cards for questions+oracle answers, failed iters, hangs, sentinel reviews. Commit log at bottom.

**T-RP-K3.2** — Build `lib/screens/ralph_stream_screen.dart` (live pane, SSE).
- Opens an SSE connection to `/ralph/stream?duration_sec=1800&interval_sec=3&lines=120` on screen-enter. Use `http` package's `StreamedResponse` + a line-by-line parser for `event:` / `data:` frames.
- Renders an append-only monospaced log view. Auto-scrolls to bottom; pause-on-touch (releases on scroll-to-bottom).
- Event handlers:
  - `header` → render an iter-divider card with `M/N tasks complete` + first-unchecked task.
  - `lines` → append `data.text` to the log buffer.
  - `footer` → render an end-of-iter divider with exit marker.
  - `rollover` → render a transition line.
  - `heartbeat` → update "alive Xs ago" indicator at the bottom.
  - **`extension` (added 2026-05-22 §7.5) → render an inline banner:**
    - `decision: "granted"` (or absent) → 📈 green banner: "Iter 13 is productive — +20 min granted (extension {extensions_used}/{max_extensions}, budget now {new_total_limit_sec/60}min)". Update the dashboard tile's hang-budget meter via shared state.
    - `decision: "denied"` → 💀 red banner: "Iter 13 productivity check failed ({log_growth_bytes} bytes in {window_sec}s, below {HANG_PRODUCTIVE_GROW_BYTES} threshold) — killing". The next `footer` will usually have `exit_marker: "RALPH_HANG"`.
  - `end` → close the connection, render final footer, show "Reconnect" button.
- Closes SSE on screen pop, on app background, and on explicit user "stop" tap. Server SIGTERMs `ralph_stream.sh` within ~1s.
- **CRITICAL UX rule (§7.5):** the screen must NOT show any "hung" / "stuck" / "needs attention" UI just because an iter has been running > 30 min. Iters are now allowed to run up to 90 min on extensions. The only triggers for hang-like UI are: (a) `extension` event with `decision: "denied"`, (b) explicit `RALPH_HANG` in `footer.exit_marker`, (c) `paused_thrash` / `blocked` / `awaiting_human` from `/status`.

**T-RP-K3.3** — **NEW** — Build `lib/screens/ralph_queue_screen.dart` (queue management).
- Lists pending PRDs from `GET /ralph/queue`. Per-row: title (first H1), tracker count, added timestamp, position.
- Actions: swipe-left to remove (calls `POST /queue/remove` with position), tap "+ Add PRD" → file picker → `POST /queue/add` with base64 PRD, tap "Clear all" → confirm modal → `POST /queue/clear`.
- Header strip: if `queue_halted=true` from `/status`, render yellow banner: "⚠️ Queue halted because <reason> — resolve before next PRD runs". If `active_loop_status=running` and queue non-empty: "Next up after current loop: <title>".
- Reachable from: (a) the `/ralph-queue` slash command (opens this screen), (b) a "📋 N queued" tap target in `ralph_dashboard_screen.dart`.

**T-RP-K3.4** — **NEW** — Build `lib/screens/ralph_archives_screen.dart`.
- Lists archives from `GET /ralph/review?project_id=<id>` (no `archive=`). Per-row: slug, completion timestamp, tracker N/N, branch name.
- Tap a row → opens a variant of `ralph_progress_screen.dart` pointed at `GET /ralph/review?...&archive=<slug>`. Used to retrospect on past completed PRDs.

**T-RP-K3.5** — **NEW** — Build `lib/widgets/ralph_queue_attach_widget.dart` (shared PRD picker).
- File picker + markdown preview + tracker-count validation. Used by both `/ralph` start and `/ralph-queue-add`. Extracts the first H1 as a preview title.

**T-RP-K4** — Build `lib/widgets/ralph_status_tile.dart` for project home.
- Shows the active loop + a subtle "+N queued" badge when the queue has pending entries.

**T-RP-K5** — Push notifications: APNs (iOS) + FCM (Android) setup.
- Requires Apple Developer Program enrollment + Firebase project.
- Queue-specific notifications: "📋 Ralph completed auth-refactor, starting billing-prd" (auto-advance fire), "⚠️ Queue halted on auth-refactor — tap to resolve" (HALT), "✅ Queue done — all N PRDs complete" (final entry finished).
- User-blocking: **Yes** for one-time enrollment steps. Document; defer to user.

**T-RP-K6** — End-to-end smoke test from a phone:
- Type `/ralph` + attach PRD A → loop starts within 5s.
- Type `/ralph-queue-add` + attach PRD B → queue updates within 2s.
- Type `/ralph-queue` → shows PRD B at position 1.
- Type `/ralph-status` → lightweight tile updates, shows "+1 queued" badge.
- Type `/ralph-stream` → see the live tmux pane content in chat.
- Type `/ralph-progress` → see the rich morning-report including queue summary.
- Lock phone for 10 min → re-open, `/ralph-progress` shows progress.
- Wait for PRD A to complete → verify auto-advance: `.ralph-<slug-of-A>/` archive exists, new `.ralph/` on PRD B, `/ralph-status` reflects new loop, push notification fired.
- Verify HALT case: while PRD B is running, force a question (use `/ralph-answer` flow), let it pause, queue a PRD C → verify queue stays at 1 entry, no auto-advance fires until question is answered.
- Type `/ralph-stop` on PRD B → loop stops cleanly within 1 iter. Verify queue is HALTED (PRD C stays queued, doesn't start).
- Type `/ralph` again on PRD B's PRD → re-launches it, with PRD C still queued.
- Verify push notifications on each transition (if push set up).
- **Smart-extension UX smoke test (added 2026-05-22 §7.5):** synthesize a long-running iter (set test PRD task to "sleep 3600 && echo done") with `loop.hang_productive_grow_bytes: 1` so it auto-extends. Open `/ralph-stream` and verify: (a) at 30 min, a 📈 green "extension granted" banner appears; (b) the dashboard tile does NOT change to a "stuck" color; (c) at 50 min, a second 📈 banner appears; (d) `/ralph-status` returns `current_iter_extensions_used: 2`, `current_iter_hang_budget_sec: 4200`; (e) NO push notification "Ralph stuck" fires (the iter is productive). Then flip the config to `hang_productive_grow_bytes: 99999` (impossible to satisfy), wait for the next soft-ceiling, verify a 💀 "productivity check failed" banner appears and the iter dies with `RALPH_HANG`.

### Phase L — Polish + docs (2-3 hr)

**T-RP-L1** — README + screenshots in `pockethands/docs/RALPH_ON_POCKETHANDS.md`.
**T-RP-L2** — Add `e2e-testing` skill update so Pockethands E2E test sweeps include `/ralph` flow.
**T-RP-L3** — Add Sentinel knowledge note about Ralph-on-server architecture (so future code reviews of Ralph-related changes have full context).


---

## §10 — Open questions (to resolve before / during build)

These need user input. Defaults provided where reasonable.

1. **Which runner backend?**
   - **Default: `claude-tmux` (recommended).** Full MCP access, uses Claude Max subscription billing. Requires WSL claude CLI install + one-time login.
   - **Alternative: `python` (fallback).** No MCPs, no Sentinel, but works against any OpenAI-compatible endpoint (your 9router, AI2 bridge, OpenRouter). Use if claude-tmux-in-WSL turns out flaky.

2. **One supervisor for all projects, or one per project?**
   - **Default: one supervisor for ALL projects.** Simpler, single Unix socket, single systemd unit. Concurrency cap = N (configurable, default 3 — don't want 10 simultaneous Claude sessions hammering Max limits).
   - **Alternative: one per project.** Wastes resources but isolates failures.

3. **Multi-tenant or single-user?**
   - **Default: multi-tenant (you + brother).** Each user's loops are scoped to projects they have access to per the GitHub OAuth allow-list. A loop user-A starts is invisible to user-B (unless they're both on the same project).
   - Worth doing now because it's much cheaper than retrofitting later.

4. **Push notifications: do them now, or polling-only for v1?**
   - **Default: polling-only for v1.** Push needs Apple Developer enrollment ($99/yr) + Firebase setup. Defer until base feature works.
   - Once base works, push is a nice add-on (1 day of work).

5. **Where do PRDs come from on the phone?**
   - Option A: user attaches a `.md` file (existing Pockethands file attachment flow).
   - Option B: user types a freeform description, agent drafts the PRD, user approves.
   - **Default: both, with B more common.** Pulling a `.md` from the phone is awkward; typing "build the auth refactor with JWT + refresh tokens + middleware" and getting back a structured PRD is more natural.

6. **Auto-stop after N hours?**
   - **Default: yes, 12-hour soft cap.** After 12h continuous runtime, push-notify user and pause; require explicit resume. Prevents runaway loops from burning Max subscription.
   - Configurable per-loop on `/ralph start` request.

7. **What about Cursor's Max subscription vs the user's Mac?**
   - The Mac's Claude CLI uses the Max sub. Server's Claude CLI in WSL also uses the same Max sub (one account, two logins is fine).
   - **Risk:** Anthropic might rate-limit cross-device sessions. Mitigation: pre-test with two simultaneous Claude sessions (Mac + server) for an hour.

8. **Do we want the OpenHands agent to be able to call `ralph_start` autonomously?**
   - I.e. agent decides "this task is too big, let me kick off a Ralph loop on it."
   - **Default: NO for v1.** Only user-typed slash commands start loops. Avoid runaway agents starting their own background processes.
   - Revisit after 1-2 months of normal use.

---

## §11 — Risks (honest accounting)

| Risk | Likelihood | Severity | Mitigation |
|---|---|---|---|
| `claude` CLI in WSL is flaky with tmux | Medium | High (architecture blocker) | Pre-test in T-RP-J4 before committing rest of plan. Fallback: python runner. |
| Claude Max rate limits trigger during long overnight loops | Low-Medium | Medium | Instrument token usage. Back off on 429s. Have python runner as fallback. |
| MCP stdio re-launch (Option 1 in §7.2.2) doubles memory + hits weird state | Low | Low | Memory is cheap. If state issues arise, switch to bridge (Option 2). |
| Supervisor crashes mid-loop, loop becomes orphaned | Low | Medium | Supervisor reconstructs state by scanning `state.json` files on restart. Test this explicitly. |
| WSL2 reboots silently (Windows Update) and kills the loop | Medium | Medium | systemd unit auto-restarts supervisor. Loops resume from last completed iter via tracker checkpoints. Worst case: re-run current iter. |
| User attaches a 10MB PRD by accident, ralph wanders for 200 iters | Low | Medium | Hard cap of `--max-iter 100` if PRD tracker exceeds 50 boxes (sanity check). |
| Push notifications fail silently (cert expiry etc.) and user thinks ralph is stuck | Medium | Low | Polling fallback in app + explicit "alive" indicator in dashboard. |
| Bash scripts have subtle macOS-vs-Linux differences (e.g. `sed -i` syntax) | Medium | Low | Already scanned; the scripts use POSIX patterns. Test in T-RP-J4. |
| **Silent-death regression: a future bash edit reintroduces `set -e` leakage or another `grep \| sort \| tail` pipefail trap on a fresh `.ralph/`** | Medium (the codebase is fragile here) | **High (loops appear to spawn but die in 0 bytes; user sees nothing for hours)** | §7.4 documents the exact pattern. §12 DoD step locks in the regression test. Add a CI check (or watchdog alert) that fires if any `.ralph/runner.log` stays at 0 bytes for >2 min while `loop.lock` exists — that's the canonical silent-death signal. |
| **Mac `/usr/bin/python3` (Apple stock) vs WSL `/usr/bin/python3` (symlink to python3.12) behave differently** | Low | Medium | The double-fork script uses only stdlib `os.fork`/`os.setsid`/`os.execvp` which are POSIX-identical. But if a future fix introduces non-stdlib imports, the WSL side may need a venv. Pin: T-RP-J6.5 verifies `/usr/bin/python3 -c 'import os; assert hasattr(os, "fork") and hasattr(os, "setsid")'` succeeds at install time. |
| **Long-running productive iter (90 min on extensions) gets misread as "stuck" — user manually kills it AND/OR push-notification storm fires** | Medium (this WILL happen the first time a user sees a 60-min iter) | Medium (lost work) | UX rule (§7.5 T-RP-K3.2 last bullet): Flutter MUST use `current_iter_extensions_used` ≥ 1 as the "productive, extended" signal — green badge, NOT red. Push notification for "stuck" only fires on `status ∈ {paused_thrash, blocked, awaiting_human}` or an actual `RALPH_HANG` exit marker, NEVER on elapsed-time alone. Documented in the user-facing `RALPH_ON_POCKETHANDS.md` so the user knows long iters are normal. |
| **Smart-extension watchdog config drift between Mac and server** | Medium (5 new tunables, easy to forget one) | Low-Medium (a missing tunable = old hard-30-min-kill behaviour silently restored) | Install-script grep-check (§7.5) catches missing constants. Config template (`config.json.tmpl`) is part of the verbatim-copy bundle. Defense in depth: supervisor's `start_loop()` injects sensible defaults if config keys are missing. |
| **Stream `extension` event spec drifts from `_loop_inner.sh` log line format** | Medium (these are coupled — a bash-side reword breaks the stream parser silently) | Low (extension banner stops showing; loop itself still works) | T-RP-J4.6 unit test pins the exact regex. Add a Sentinel knowledge note: "if you change `[hang-watchdog]` runner.log format in `_loop_inner.sh`, also update `stream.sh --json-events` parser and the §7.5 spec in the build plan." |
| WSL `claude mcp add` doesn't support Docker container MCPs at all | Low | High | This is the architecture's biggest unknown. Pre-test in T-RP-J3. Fallback: stdio re-launch (Option 1). |
| Two users start `/ralph` on the same project simultaneously | Low | Medium | 409 Conflict response with the existing loop_id; user can `/ralph-stop` first. |
| SSE stream connection killed by Caddy / mobile proxy / Cloudflare due to idleness | Medium | Low | 30s `heartbeat` events keep the connection warm. Client also auto-reconnects on close (one retry). |
| `ralph_stream.sh` subprocess survives client disconnect (orphan) | Low | Medium | Supervisor tracks the subprocess PID per project_id; on `asyncio.CancelledError` or stream end, SIGTERM + 3s wait + SIGKILL. Periodic sweep (every 5 min) reaps any orphans whose parent FastAPI task is gone. |
| Two phones / two browser tabs try to open the same project's stream | Low | Low | Server enforces 1-active-stream-per-project-id (429 on the 2nd). Client UX: "another device is streaming — disconnect there first". |
| SSE event mid-line split (proxy buffer flush) | Low | Low | Client parser must handle partial frames (accumulate until `\n\n`). Standard SSE — battle-tested in Dart `eventflux` and similar packages. |

---

## §12 — Definition of Done

This feature is "done" when:

- [ ] From a phone running Pockethands, typing `/ralph build the auth refactor` + attaching `auth-refactor-prd.md` starts a loop on the server within 5 seconds.
- [ ] Closing the phone app, locking the phone, walking away for 30 min, then re-opening the app shows the loop has progressed (≥3 iters done).
- [ ] **Typing `/ralph-stream` (or "show me what ralph is doing") opens an SSE stream within 2 seconds. The chat then renders a continuous, ever-growing log of the current iter's tmux pane (new lines every ~3s). When the iter ends, the stream emits the exit marker, finds the next iter, prints a fresh header with `M/N tasks complete` + first-unchecked task, and keeps going. The render is read-only and does NOT disturb the running iter.**
- [ ] **Closing the Ralph stream screen (or backgrounding the app) closes the SSE connection within ~1s, and the server-side `ralph_stream.sh` subprocess is reaped (verify with `ps aux | grep ralph_stream`).**
- [ ] **Typing `/ralph-progress` (or "morning report" or "how did ralph go") renders the full rich report — tracker, recent activity, questions + oracle answers, failed iters with lessons, sentinel verdicts, commit log, attention items.**
- [ ] **All four Cursor-side ralph skills (`ralph`, `ralph-progress`, `ralph-stream`, `ralph-queue`) work identically on phone (Pockethands) and on Mac (Cursor) — same triggers, same outputs, same per-project isolation, same HALT-on-non-clean-finish policy.**
- [ ] **Queue auto-advance works end-to-end:** start PRD A, queue PRD B, let A finish cleanly → `.ralph-<slug-of-A>/` exists with full archive, new `.ralph/` is on PRD B with the queue propagated, the new `ralph_run.sh` subprocess is alive, and the supervisor's `loops` map reflects the new PID.
- [ ] **Queue HALT works correctly:** if the active loop ends with `paused_max_failures` / `awaiting_human` / `killed` / `stopped`, the queue is NOT advanced; the supervisor reports `queue_halted: true` with the halt reason; a phone push notification fires within 60s.
- [ ] **Queue cumulative-build verified:** queue 2 PRDs where PRD B references files PRD A creates. After A completes and B auto-starts, verify B's first iter can see A's files (i.e. B branched off `dev` which now contains A's commits).
- [ ] **Queue per-project isolation:** with 2 concurrent loops running on different projects, each with a queue, queue ops via slash command in project A's conversation NEVER touch project B's queue (verified by `queue.json` mtimes + content).
- [ ] **Silent-death regression test (§7.4 step 8) passes:** the negative test that reverts `_loop_inner.sh` fix #5 produces `state.json.status=failed_to_start` within 30s and the supervisor / watchdog correctly HALT (do not respawn). Restoring fix #5 returns the system to working order. This locks in the load-bearing root-cause fix forever.
- [ ] **All 5 fixes from §7.4 are present in the installed `/home/claude/openhands-ralph/bin/` scripts** (verified by the install script's grep-check block — `_loop_inner.sh` has `set +e`, `ralph_archive_and_advance.sh` has the portable read loop + smoke-test + `failed_to_start` writer + `ralph_detached_spawn.sh` invocation, `ralph_init.sh` has the Python multi-line checkbox walker, both watchdog scripts include `failed_to_start` in their skip-list).
- [ ] **Smart-extension hang watchdog from §7.5 is present** (verified by the §7.5 install-script grep-checks — `_loop_inner.sh` has `HANG_MAX_TOTAL_SEC=5400`, `HANG_PRODUCTIVE_WINDOW_SEC=60`, `extensions_used` tracking, the `HANG_MAX_EXTENSIONS > 0` gate, and `effective_runner_total` auto-bump). `stream.sh --json-events` emits `extension` events for both granted and denied variants. `report.sh --json` emits enriched `hangs_detected[]` + the optional `extensions_granted_summary` field. The Flutter stream screen renders extension banners and does NOT show "stuck" UI for any iter < 90 min that's still productive.
- [ ] Typing `/ralph-stop` stops the loop cleanly within 1 iter completion (~3 min).
- [ ] When the loop completes, a push notification arrives on the phone within 60s (if push set up — otherwise visible in dashboard).
- [ ] When the loop pauses on a question, push-notify within 60s; tapping the notification opens the Ralph dashboard with the question + "Answer" button.
- [ ] The Ralph dashboard accurately reflects state.json: tracker checkboxes, iter count, runtime, last commit.
- [ ] All commits land on `ralph/<timestamp>-<suffix>` branch, never on `main`.
- [ ] After T-RP-J4 passes, all subsequent phase J/K tasks pass their own per-task acceptance criteria (Ralph itself enforces this when run on its own plan).
- [ ] Brother's GitHub handle can `/ralph` on a project where they have access; cannot see/stop user-A's loops on projects they DON'T have access to (multi-tenant isolation test).
- [ ] Sentinel reviews of all new code pass with no Critical findings.
- [ ] `pockethands/docs/RALPH_ON_POCKETHANDS.md` exists with screenshots + setup instructions.

---

## §13 — Estimated effort (recap)

| Phase | Tasks | Effort |
|---|---|---|
| J (server backend) | J1-J10 + J4.5 + J4.6 + J4.7 + J6.5 | 15-18 hr (added since previous estimate: smart-extension `stream.sh` patch (J4.6) + smart-extension `report.sh` patch (J4.7) + supervisor config-propagation + `current_iter_*` field computation) |
| K (Flutter client) | K1-K6 + K3.1, K3.2, K3.3, K3.4, K3.5 | 10-12 hr (added: `extension` event handlers in stream screen + hang-budget meter in dashboard + UX rule enforcement that long iters aren't "stuck") |
| L (polish + docs) | L1-L3 | 2-3 hr |
| **Total** | **28 tasks** | **27-33 hr** |

Plus contingency for unknown unknowns: **add 4-6 hr** → realistic **31-39 hr**.

If executed as a Ralph loop with ~3 min per iter and ~3 iters per task on average, that's roughly **~170 iters** → **~8-10 hr of wall time** for the loop itself. So you could:
- Kick off Ralph-on-Pockethands as ITS OWN ralph loop (using your Mac) overnight, OR
- Build it manually over a long weekend, OR
- Best: complete the base Pockethands first, then dogfood: use Pockethands to type `/ralph build the ralph-on-pockethands plan` on your phone. Recursive milestone.

---

## §14 — What this plan does NOT cover (out of scope, by design)

- **Web UI** — Pockethands is phone-first. Adding a web dashboard is a future enhancement, not part of this plan.
- **Cross-Mac Ralph compatibility** — this is a Pockethands feature. Mac Cursor users continue using their local `/ralph` skill. No sync of state between the two.
- **Public access** — Pockethands is a private app for you + your brother. No public Ralph-as-a-service.
- **Backups of `.ralph/` state** — git history captures everything important (tracker, commits, branch). Iteration logs are ephemeral by design.
- **Custom runner backends beyond claude-tmux and python** — extensible later if needed (e.g. a Codex backend), but not v1.
- **Ralph-orchestrated multi-project workflows** ("ralph this PRD across 5 repos") — interesting but v2.
- **Voice input on phone** ("hey siri, ask ralph for status") — possible but not v1.

---

## §15 — Closing thought

The beauty of this design is how little new code there is. The Ralph loop logic already exists — the **four** Cursor skills total ~3500 lines of bash + 2 prompts + 4 SKILL.md docs, written and battle-tested on Mac over months (the queue+archive logic is `ralph_queue.sh` ~270 lines + `ralph_archive_and_advance.sh` ~180 lines, both already in production). The OpenHands server framework already exists. The Flutter Pockethands app already exists. **What we're building is the integration layer** — REST endpoints (11), MCP tool wrappers (11), Flutter slash parsers (12 commands + 3 aliases), four microagents (one per Cursor skill), four new Flutter screens (dashboard + stream + progress + queue + archives), and a systemd unit.

Total NEW code is probably 2400-3000 lines (mostly Python server-side, Dart Flutter-side, and the four microagent markdown files). Existing code we copy verbatim: ~3500 lines (the four skills' scripts including `ralph_queue.sh` + `ralph_archive_and_advance.sh`). Existing code we modify: ~300 lines (chat_input.dart, microagent registration, +`--json` flags on the two skill scripts — already done upstream).

**Total system after build = ~6500-7000 lines** for a feature that gives you the full quadrumvirate (`/ralph` + `/ralph-progress` + `/ralph-stream` + `/ralph-queue`) from your phone, with parity to your Mac muscle memory. The killer feature is the queue: type three slash commands at 11pm, walk away, and wake up to three completed PRDs each on their own merge-ready branch — or one halted run with a question, depending on what the night brought.

That is the right complexity-to-value ratio.

---

**End of plan.**
