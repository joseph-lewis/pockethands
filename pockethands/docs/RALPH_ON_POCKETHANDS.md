---
tags: [pockethands, ralph, readme, onboarding, slash-commands, sse, wsl]
date: 2026-05-23
status: v1 — Phase L T-RP-L1 doc (review pass during V-22)
related:
  - ralph_wsl_setup.md          # T-RP-J1 — `claude` CLI + tmux on the WSL host
  - ralph_push_setup.md         # T-RP-K5 — APNs/FCM enrollment
  - AGENT_PROVISIONING_OVERVIEW.md
  - ../../docs/audits/T-RP-J4-2026-05-23.md   # GO/NO-GO smoke
  - ../../docs/audits/T-RP-J9-2026-05-23.md   # systemd unit
  - ../../docs/audits/T-RP-K6-2026-05-23.md   # phone smoke playbook
  - ../../.ralph/prd.md         # full source spec (POCKETHANDS_RALPH_ON_SERVER_PLAN)
---

# `/ralph` from your phone — the Pockethands README

Run an unattended overnight build loop on the server from anywhere. Type one
slash command in Pockethands, attach a PRD, lock your phone, sleep. By
morning the work is on a `ralph/<timestamp>-<slug>` branch ready for review.

> **Screenshots in this doc are SVG mockups generated for the doc smoke
> read.** They reflect the v1 UI exactly (lifted from the live Flutter
> screens at `pockethands/lib/screens/ralph_*.dart` and the PRD §6.4 UI
> sketch). They will be replaced with real phone captures during the on-device
> walkthrough that closes V-01..V-08 — see
> [`docs/audits/T-RP-K6-2026-05-23.md`](../../docs/audits/T-RP-K6-2026-05-23.md)
> §2 for the per-step capture playbook.

---

## TL;DR — five lines

1. Get the WSL host set up once: [`ralph_wsl_setup.md`](ralph_wsl_setup.md) (`claude` CLI + tmux + Claude Max login). Then `systemctl enable --now ralph-supervisor` (audit at `docs/audits/T-RP-J9-2026-05-23.md`).
2. Install Pockethands on your phone; sign in with your GitHub OAuth identity (must have `ralph:*` permissions — see `.pockethands-patches/v0/openhands/server/auth/permissions.py`).
3. In a project chat type `/ralph build the auth refactor` and tap the paperclip to attach a `*-prd.md` file with `- [ ]` checkboxes.
4. Lock the phone. The supervisor spawns iter-001 within ~5s. Each iter picks the first unchecked task, runs test + lint + `sentinel.review`, checks the box, commits.
5. Wake up. Type `/ralph-progress` for the rich morning report; type `/ralph-stream` to watch live; `/ralph-queue` to line up the next PRD.

---

## §1 — What you get

| Without `/ralph` on phone | With `/ralph` on phone |
|---|---|
| Mac must stay awake all night running the loop. | Server runs it; Mac and phone can sleep. |
| If the loop pauses on a question, you don't know until you check the IDE. | Phone notification within 60s when a question lands. |
| One loop at a time per Mac. | N concurrent loops on the server, each per-project isolated. |
| Re-running an overnight job needs you at the Mac. | Type one slash command from bed, plane, doctor's office, anywhere. |

The acceptance gates that prove this works are V-01..V-22 in the tracker.
V-01 ("start within 5s of the slash command landing") and V-02 ("walk away
30min, come back, progress is real") are the load-bearing ones.

---

## §2 — One-time setup

### §2.1 — Mac dev side

Nothing to install — the Mac is purely a **dev** machine for editing the
upstream Cursor skills + the `.pockethands-patches/v0/` overlay. You never
run the loop on the Mac for Pockethands; it runs in WSL.

To kick off the loop from the Mac (e.g. for testing), `cd` into the
repo and use the Cursor `/ralph` skill exactly as you would for any
local Ralph project. The phone path goes through the server instead.

> **Hard rule (from `AGENTS.md`):** never edit `openhands/server/*` Python
> on the Mac. All server-side work lives in `.pockethands-patches/v0/` and
> is deployed to WSL by overlay. The Ralph supervisor, REST routes, MCP
> tool wrappers, and permissions are all under that overlay.

### §2.2 — WSL server side (one-time)

Follow `ralph_wsl_setup.md` (T-RP-J1) — install `tmux`, `node`, the
`@anthropic-ai/claude-code` CLI, and run `claude auth login` once with a
Claude Max account. Then install the Ralph bin:

```bash
# From the Mac, deploy the bin scripts to WSL:
pockethands/scripts/install_ralph_bin.sh
```

This installs the 18 bash scripts into `/home/claude/openhands-ralph/bin/`
including the five §7.4 silent-death fixes and the §16 `--from-queue-advance`
markers. The install script runs its own 6 grep-checks to verify the fixes
landed.

Register MCPs at the WSL user scope (T-RP-J3) — `sentinel`, `obsidian`,
`mempalace`, plus optional `playwright`/`marionette`. Confirm with
`claude mcp list` showing **5/5 ✓ Connected**.

Bring up the supervisor as a systemd unit (T-RP-J9):

```bash
sudo systemctl enable --now ralph-supervisor
systemctl status ralph-supervisor     # active (running), enabled
```

The audit at [`docs/audits/T-RP-J9-2026-05-23.md`](../../docs/audits/T-RP-J9-2026-05-23.md)
shows the live deploy output.

### §2.3 — Phone side

Install Pockethands from the relevant TestFlight / Play Track. Sign in
with your GitHub OAuth identity. For push notifications, complete the
enrollment in [`ralph_push_setup.md`](ralph_push_setup.md) (T-RP-K5) —
this is a one-time Apple Developer + Firebase step. Until push is
enrolled the dashboard tile polls every 30s while the app is open, which
covers the foreground UX; you just miss locked-phone notifications.

---

## §3 — Four-command primer

These are the four commands a new user must internalise. Each one
matches the Cursor-side skill 1:1 — same triggers, same behaviour, same
output shape. Phone and Mac muscle memory transfer cleanly.

### §3.1 — `/ralph` — start a loop

Type in a project chat:

```
/ralph build the auth refactor PRD
```

Tap the paperclip and attach a markdown file with `- [ ]` checkboxes (the
loop's tracker). Submit. Within ~5s the dashboard tile turns green and
iter-001 begins.

![/ralph start with PRD attached → dashboard tile flips to running](screenshots/01-ralph-start.svg)

What the server does:

1. `POST /api/v1/ralph/start` lands on `.pockethands-patches/v0/openhands/server/routes/ralph.py`.
2. Endpoint validates the project, base64-decodes the PRD, drops it at `<project>/.ralph/prd.md`.
3. Supervisor runs `ralph_init.sh` (extracts the tracker via Python multi-line checkbox walker, writes `state.json`).
4. Supervisor spawns `ralph_run.sh --unlimited` via `ralph_detached_spawn.sh` (Python double-fork → PPID=1; survives parent death).
5. 30-second smoke test waits for `runner.log` content or a live `loop.lock` PID; if neither appears, writes `state.json.status=failed_to_start` so the watchdog HALTs instead of respawn-looping a broken loop.
6. Each iter spawns a fresh `tmux` pane running `claude --permission-mode bypassPermissions`, reads PRD + guardrails + tracker, picks first unchecked task, implements it, runs the configured test + lint, calls `sentinel.review`, checks the box, commits on `ralph/<ts>-<suffix>`.

**Aliases the parser also accepts:** `/ralph-start`, "kick off ralph",
"ralph this", "ralph overnight".

### §3.2 — `/ralph-progress` — the rich morning report

```
/ralph-progress
```

(or any of the natural-language aliases: "morning report", "how did
ralph go", "anything need my attention".) Opens the progress screen with
the full structured report from `ralph_report.sh --json`.

![/ralph-progress — tracker, attention items, extensions granted, commits](screenshots/02-ralph-progress.svg)

Sections, in render order:

1. **🔴 Attention items pinned at top** — pending questions, awaiting-human pauses, blocked iters.
2. **Tracker** — checkboxes with percentage progress bar.
3. **Recent activity** — last 5 iter outcomes with timing.
4. **Questions + oracle answers** — expandable card per Q-id.
5. **Failed iters with lessons** — root cause from `guardrails.md`.
6. **Extensions granted summary** *(§7.5)* — only renders when one or more iters got the smart-extension `+20min` bump. Per-iter line: which iter, when, why (productivity threshold met), new total budget. **Absence of this section is normal** — extensions only fire when an iter legitimately needs > 30 min.
7. **Hangs detected** — enriched with `elapsed_sec_at_kill`, `extensions_granted`, `kill_reason`.
8. **Sentinel verdicts** — `Critical` / `Warning` / `Info` counts per reviewed change.
9. **Commit log** — last N commits on the ralph branch.

The Cursor-side equivalent is `~/.cursor/skills/ralph-progress/scripts/report.sh`;
the phone path uses the same script over a JSON wire format
(see [T-RP-J4.7 audit](../../docs/audits/) for the schema mirror).

### §3.3 — `/ralph-stream` — watch a live loop

```
/ralph-stream
```

(aliases: `/ralph-tail`, `/ralph-watch`, `/ralph-live`, "show me what ralph
is doing", "watch ralph think".) Opens an SSE stream on
`GET /api/v1/ralph/stream?duration_sec=1800&interval_sec=3&lines=120`.
The stream emits the current tmux pane's newly-appeared lines every ~3s,
auto-scrolls, and pauses on touch.

![/ralph-stream — live tmux pane, extension banner, footer controls](screenshots/03-ralph-stream.svg)

Events the stream emits *(all rendered by `ralph_stream_screen.dart`)*:

| Event | When | UI |
|---|---|---|
| `header` | Iter starts | Blue "━━ iter N · M/N tasks complete ━━" strip with first-unchecked task. |
| `lines` | Every interval, only **new** lines (diffed server-side) | Monospaced green/grey log lines. |
| `heartbeat` | 30s of pane idleness | (silent — keeps the SSE alive across mobile networks). |
| `extension` granted | Iter past 30min, log grew ≥1KB / 60s | Green 📈 banner: "Iter productive — +20 min granted (extension 1/3, budget now 50min)". |
| `extension` denied | Hit `HANG_MAX_TOTAL_SEC=5400` | Red 💀 banner. |
| `footer` | Iter ends | Renders the exit marker (`RALPH_ITER_OK`, `RALPH_ITER_FAIL`, `RALPH_QUESTION`, `RALPH_HANG`). |
| `rollover` | New iter session begins | Blue separator + new header. |
| `end` | Duration cap reached or stream stopped | Stream closes; subprocess reaped within ~1s (V-04). |

**Critical UX rule (PRD §7.5):** the screen MUST NOT show "stuck" UI just
because an iter has been running > 30 min. Long productive iters are
normal — extensions can push budget up to 90 min. Only red flags are
`extension decision: denied`, `RALPH_HANG` in `footer.exit_marker`, or
`paused_thrash` / `blocked` / `awaiting_human` from `/status`.

Closing the screen (back-button, app-background, explicit close tap)
SIGTERMs the subprocess server-side within ~1s. Verified by V-04.

### §3.4 — `/ralph-queue` — line up multiple PRDs

```
/ralph-queue
```

(aliases: `/ralph-queue-list`, "queue ralph", "line up ralph", "what's
queued".) Opens the queue management screen. Three sibling commands
write to it:

- `/ralph-queue-add` + PRD attachment → `POST /api/v1/ralph/queue/add` → appends to `<project>/.ralph/queue.json`.
- `/ralph-queue-remove <pos|id>` → removes by 1-based position OR full entry id.
- `/ralph-queue-clear` → empties the queue (confirmation modal on the phone).

![/ralph-queue — active + 3 queued + halt policy reminder](screenshots/04-ralph-queue.svg)

How auto-advance works:

1. Active loop finishes cleanly (`state.json.status ∈ {completed, finished}` AND `tracker.md` all `- [x]`).
2. `_loop_inner.sh` invokes `ralph_archive_and_advance.sh` (with `--from-queue-advance` per PRD §16).
3. The active `.ralph/` is renamed to `.ralph-<slug-of-completed-prd>/` (full audit trail preserved).
4. The next queue entry's PRD is dropped into a fresh `.ralph/`, `ralph_init.sh` runs, `ralph_run.sh --unlimited` spawns detached.
5. The 30s smoke-test verifies the new loop actually started; on failure, `state.json.status=failed_to_start` HALTs the queue.

Auto-advance fires push: `📋 Ralph completed auth-refactor, starting billing-prd`.

**Halt policy (V-08):** queue HALTS — no auto-advance — on any of
`paused_max_failures`, `awaiting_human`, `killed`, `stopped`,
`failed_to_start`. The supervisor reports `queue_halted: true` with the
reason; push fires `⚠️ Queue halted on <slug> — tap to resolve`.

Cumulative-build is the killer feature (V-09): PRD B is branched off the
dev HEAD that now contains PRD A's commits, so B's first iter sees A's
files.

---

## §4 — How the pieces fit together

```
Phone (Pockethands Flutter)
   │
   │  /ralph + PRD over HTTPS
   ▼
OpenHands server (WSL Ubuntu)
   │
   │  POST /api/v1/ralph/start
   ▼
.pockethands-patches/v0/openhands/server/routes/ralph.py   ← 11 endpoints
   │
   │  Unix-socket RPC
   ▼
.pockethands-patches/v0/openhands/server/services/ralph_supervisor.py
   │
   │  spawns + watches
   ▼
ralph_run.sh --unlimited                                  ← long-running driver
   │
   │  one tmux pane per iter
   ▼
$ claude --permission-mode bypassPermissions              ← the agent
   │
   │  MCPs: sentinel, obsidian, mempalace (+ playwright/marionette opt.)
   ▼
Test → Lint → sentinel.review → check box → commit → RALPH_ITER_OK
```

The supervisor is a single systemd unit (`pockethands/systemd/ralph-supervisor.service`).
It exposes a Unix socket; the FastAPI routes proxy to it; the Flutter
client talks REST to the routes. End-to-end the slash command travels
about six processes — but only one of them (`claude`) is doing actual
agent work.

---

## §5 — Quickstart smoke walk (the "follow this start to finish" path)

This is the path a brand-new user follows from zero to "I see my PRD
running on my phone". The five steps mirror V-01..V-04 exactly.

1. **Bring the supervisor up.** SSH to WSL, run `systemctl status ralph-supervisor`. Must say `active (running), enabled`. If not, follow [T-RP-J9 audit](../../docs/audits/T-RP-J9-2026-05-23.md) §3.
2. **Verify claude auth.** SSH to WSL as `claude`, run `claude auth status`. Must say `subscriptionType: max`. If not, re-do [`ralph_wsl_setup.md`](ralph_wsl_setup.md) §5.
3. **Open Pockethands on your phone.** Navigate to a project that the GitHub-OAuth identity you signed in with has access to.
4. **Kick off a tiny loop.** In the project chat, type `/ralph trivial smoke test` and attach a 3-task `*-prd.md` (a stub PRD with `- [ ] echo "hi"`-grade tasks). Submit.
5. **Watch.** Within 5s the dashboard tile flips to running. Tap it. Tap "Stream live". You should see green log lines within 2s. Wait for the first iter to complete (~30s for a trivial task). The tile updates to `1/3 ✓`.

If step 4 errors with `409 conflict — active loop already running on this
project`, run `/ralph-stop` first.

If step 5 stream stays blank longer than 30s, the supervisor's
`ralph_stream.sh` subprocess may have failed to attach to the tmux pane
— check `journalctl -u ralph-supervisor -n 50` on WSL.

If the iter dies with `failed_to_start` before iter-001 completes, that's
the PRD §7.4 silent-death scenario — re-run the install script's grep-checks:

```bash
pockethands/scripts/install_ralph_bin.sh --verify
# Must report: ✓ 6/6 grep-check markers verified (5 silent-death + 1 from-queue-advance)
```

---

## §6 — Troubleshooting (one-page summary)

| Symptom | Likely cause | Where to look |
|---|---|---|
| `/ralph` returns 5s "started" but no iter-001 appears | PRD §7.4 silent-death | `state.json.status` — if `failed_to_start`, see [T-RP-J6.5 audit](../../docs/audits/T-RP-J6.5-2026-05-23.md) |
| `/ralph-stream` shows nothing for > 30s | `ralph_stream.sh` failed to attach to tmux pane | `journalctl -u ralph-supervisor -n 50` |
| `/ralph-progress` shows 🔴 Attention item that won't clear | Pending oracle question | Tap → answer via `/ralph-answer <qid> <text>` |
| Iter past 30 min and the tile turns orange | NOT stuck — extension was granted | Should show 📈 banner; if no banner appears, file a bug ([T-RP-J4.6](../../docs/audits/) regression) |
| Loop ends with `RALPH_HANG` | Hit 90 min hard cap with no productive growth | Inspect last iter's `agent.log`; probably a real hang — escalate via `/ralph-answer` |
| Queue stops advancing after a PRD finishes | Non-clean finish triggered HALT policy (V-08) | `/ralph-progress` shows halt reason; resolve via `/ralph` to restart manually |
| Push notifications never arrive | T-RP-K5 enrollment incomplete | Re-do [`ralph_push_setup.md`](ralph_push_setup.md) |
| `claude auth status` returns 401 days later | Token expired/revoked | Re-do `ralph_wsl_setup.md` §5 (see `Q-20260522T201612Z-iter30-T-RP-J4-wsl-claude-auth-401.md` for prior incident) |

Deep dives live in the per-task audits at [`docs/audits/`](../../docs/audits/).

---

## §7 — Where to read more

- **Full spec:** [`.ralph/prd.md`](../../.ralph/prd.md) — the
  POCKETHANDS_RALPH_ON_SERVER_PLAN with all 11 REST endpoints, 11 MCP
  tools, 4 microagents, 5 Flutter screens, the queue state machine, the
  §7.4 silent-death postmortem, the §7.5 smart-extension model.
- **Architecture overview:** PRD §4 (component diagram + per-process responsibilities).
- **REST API:** `.pockethands-patches/v0/openhands/server/routes/ralph.py` (11 endpoints).
- **Supervisor:** `.pockethands-patches/v0/openhands/server/services/ralph_supervisor.py`.
- **Phone screens:** `pockethands/lib/screens/ralph_*.dart` (5 screens) and `pockethands/lib/widgets/ralph_*.dart` (status tile + queue attach widget).
- **Cursor-side reference (source-of-truth for the bash):** `~/.cursor/skills/ralph/`, `~/.cursor/skills/ralph-progress/`, `~/.cursor/skills/ralph-stream/`, `~/.cursor/skills/ralph-queue/`.
- **Per-task audits:** [`docs/audits/T-RP-*.md`](../../docs/audits/).

---

## §8 — Verification gate

This README closes T-RP-L1. V-22 is the broader sign-off: "the doc
exists with screenshots + setup instructions, and a new user can follow
it start to finish." The smoke read for V-22 is **§5 above** — a fresh
operator should be able to walk through steps 1-5 on a clean phone and
fresh WSL host with no further documentation needed; the four audits
linked from §6 cover every failure mode encountered to date.

Real phone screenshots replace the SVG mockups during the V-01..V-08
on-device walkthrough — see [T-RP-K6 §2](../../docs/audits/T-RP-K6-2026-05-23.md)
for the per-step capture playbook.
