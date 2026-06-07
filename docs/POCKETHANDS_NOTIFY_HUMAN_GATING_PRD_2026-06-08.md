---
tags: [project-doc, pockethands, gocode-notify, notifications, autopilot, prd]
date: 2026-06-08
status: planned
---

# PocketHands — Notify Human-Gating PRD

> **One-line goal:** Stop pinging the user's phone for questions the Oracle
> answers autonomously. Only push for events that **genuinely need a human**
> (real halts, setup-questions, completion). Make every rule **dynamic and
> universal** (driven by the published `@trygocode/notify` package + server,
> not Ralph/Homer-specific shell logic), add **foreground-on-same-chat
> suppression**, **seamless deep-link-into-chat**, and an **edge-triggered
> offline/quota-stall debounce** so a 60s-retry loop pings once on stall and
> only again after a real recovery→stall cycle.

## 0. Why this PRD exists (the bug)

The user is getting phone pushes like:

```
17m
⚠️ Ralph · Autopilot — Autopilot has a question
iter 8 raised a question (needs a human or oracle)
```

…for **every** in-loop question, even though the **Oracle answers almost all of
them autonomously a few lines later** and the loop continues with no human in
the picture. The push fires from `_loop_inner.sh:1654`:

```bash
${PFX_UC}_QUESTION)
  push_notify ralph_question "iter $iter raised a question (needs a human or oracle)" ...
```

This line fires **unconditionally at the top** of the question handler —
*before* the handler decides whether the question is:

- **user_blocking** → genuinely halts the loop → **a human IS needed** (line ~1736)
- **scope_fence_override** → routed to Oracle (no human)
- **testing-deferral** → auto-advances the queue (no human)
- a normal **stuck-task** question → **the Oracle answers it** (no human) ← the noise

Worse: the genuine `user_blocking` halt branch (`status=awaiting_human`, line
~1736) currently does **NOT** fire any push at all. So today the user is
notified for the **wrong** thing (every Oracle question) and **not** notified
for the **right** thing (a real human-blocking halt).

## 1. Requirements (verbatim intent, restated)

1. **R1 — Oracle questions are silent.** A question the Oracle can answer
   autonomously must NOT produce a phone push. No `ralph_question` push on the
   stuck-task / scope-fence / testing-deferral paths.
2. **R2 — Real human-needed events DO push.** Emit a push only when:
   - the loop pauses **awaiting a human** (`user_blocking` question → halt), or
   - the loop pauses on **max consecutive failures** (`paused_max_failures`), or
   - a **setup-question before the loop starts** is raised
     (`ralph_synth_question`), or
   - the loop **completes** (`ralph_completed` / `loop_completed`).
3. **R3 — Dynamic & universal.** The gating must be a property of the published
   `@trygocode/notify` package + GoCode server, NOT hand-rolled into this repo's
   Ralph/Homer skill scripts. Any consumer (a different automation, Geoffrey
   Huntley's one-liner, a future runner) inherits the correct behaviour just by
   calling the package with the right **kind**. The **kind is the contract**:
   only human-facing kinds are push-worthy.
4. **R4 — Foreground-on-same-chat suppression.** If the app is **open on that
   exact chat**, don't push (the user sees the question live). If the app is
   **closed/backgrounded**, OR **open on a different chat**, DO push.
5. **R5 — Seamless deep-link.** Tapping the push opens **that chat page**
   directly, showing the question / latest response with no extra navigation.
6. **R6 — Offline/quota-stall debounce (edge-triggered).** A loop that retries
   every ~60s on a network/quota outage must push **once** when it first stalls,
   then stay **silent** while still stalled, and push again **only** after it
   **recovers and then stalls again**. No false positives, no 60s spam.
7. **R7 — Keep setup-questions notifying.** `ralph_synth_question` (a question
   raised *before* the loop spawns) genuinely needs the user — keep it pushing.
8. **R8 — Cursor needs-input notifications must work (§8.5).** Today Cursor only
   ever emits `finished` (no needs-input hook is wired). The package must emit an
   `awaiting_input`-class push when a Cursor turn yields back to the human.
   **Package-only** — ships in `@trygocode/notify`, never a per-machine hook edit.

## 2. Design decisions (locked with the user 2026-06-08)

| # | Decision | Choice |
|---|---|---|
| D1 | Foreground suppression lives where? | **Server-side presence heartbeat.** The Flutter app heartbeats "I'm foregrounded on conversation X"; the dispatcher suppresses a push whose `conversation_id` matches the live-foreground one. Universal + survives app restarts. |
| D2 | How is "needs a human" declared? | **Kind-based.** Oracle-answerable questions emit **no push-worthy kind** (either nothing, or a silent non-push `info` event). Only human-facing kinds (`ralph_halted` / `loop_halted` / `ralph_synth_question` / `ralph_completed` / `loop_completed`) are pushed. |
| D3 | Stall-debounce state machine lives where? | **Server-side**, per `(user, project)`, edge-triggered (drop repeat `waiting` until a `recovered`/`completed`/`halted` event resets it). Survives loop-process restarts. |
| D4 | How do this repo's loop scripts reconcile with "no local script changes"? | **Snippet-originated.** Fix the published `snippets/ralph-homer.sh` + CLI + server + Flutter; the loop scripts then **adopt the corrected snippet contract** (so the change originates from the package). Removing the unconditional `1654` notify is part of adopting the new contract. |

## 3. The three layers (and what changes in each)

```
┌─────────────────────────────────────────────────────────────────────┐
│ LAYER 1 — Caller / loop (snippet-originated)                         │
│   _loop_inner.sh, snippets/ralph-homer.sh, any user automation       │
│   • Decides WHICH lifecycle event to emit, and WHEN.                 │
│   • Oracle-answerable question → emit NOTHING (or a silent `info`).  │
│   • user_blocking halt / max-failures → emit ralph_halted.           │
│   • offline stall → emit ralph_waiting ONLY on the stall EDGE.       │
│   • recovery → emit ralph_resumed (resets server stall state).       │
│   • completion → emit ralph_completed.                               │
└─────────────────────────────────────────────────────────────────────┘
                              │  gocode-notify send --kind <K> …
                              ▼
┌─────────────────────────────────────────────────────────────────────┐
│ LAYER 2 — Published CLI  (@trygocode/notify)                         │
│   src/send.ts, src/cli.ts                                            │
│   • Thin client: validates --kind against the canonical enum,       │
│     forwards to POST /api/v1/notify/send (or /ralph/notify).         │
│   • NEW kinds added to NOTIFY_KINDS so the package can express them. │
│   • NO gating logic here (server is authoritative — universal).      │
└─────────────────────────────────────────────────────────────────────┘
                              │  HTTPS → GoCode server
                              ▼
┌─────────────────────────────────────────────────────────────────────┐
│ LAYER 3 — GoCode server (authoritative gate)                        │
│   push/dispatcher.py, push/ralph_events.py, push/notify_routes.py   │
│   + a small presence store + stall state machine                    │
│   • Decides DELIVERY: foreground-same-chat suppression (presence),  │
│     edge-triggered stall debounce, kind→push-worthiness.            │
│   • Only PUSH_WORTHY kinds ever reach FCM.                           │
│   • Deep-link payload (oh://conversations/<id>) already present.     │
└─────────────────────────────────────────────────────────────────────┘
```

**Why the gate is server-side (R3):** different users have different automation.
If the rule lived in shell, every author would have to re-implement it. By making
the **server** the authority — keyed only on the **kind** + **presence** +
**stall state** — every consumer of the package inherits identical behaviour for
free. The CLI stays a dumb pipe; the loop only has to pick the right kind.

## 4. Kind taxonomy — the contract (D2)

The **kind** carries the meaning. Server classifies every kind into exactly one
push-worthiness bucket. This table is the single source of truth and is encoded
in `dispatcher.py` (`PUSH_WORTHY_KINDS`).

| Kind | Meaning | Push-worthy? | Notes |
|---|---|---|---|
| `ralph_completed` / `loop_completed` | Loop finished cleanly | ✅ YES | R2. |
| `ralph_halted` / `loop_halted` | Paused, **human needed** (user_blocking / max-failures) | ✅ YES | R2. The genuine wake-the-human event. |
| `ralph_synth_question` | Setup question **before** loop starts | ✅ YES | R7 — needs a human up front. |
| `ralph_waiting` | Offline/quota stall (loop will auto-resume) | ✅ **EDGE ONLY** | R6 — pushed once on the stall edge; server drops repeats until reset. |
| `ralph_resumed` | **NEW** — stall recovered, loop running again | 🔕 NO push, **resets stall state** | R6 — silent control event. Arms the next `ralph_waiting` edge. |
| `ralph_question` | In-loop question the **Oracle will answer** | 🔕 **NO** (silent `info`) | R1 — the noise we are killing. Logged server-side for the dashboard, never pushed. |
| `ralph_advanced` | Queue advanced to next PRD | 🔕 NO (info) | Already non-pushed locally; server treats as info. |

### 4.1 What happens to `ralph_question`?

Two valid implementations; **we choose option (a)** for minimal blast radius:

- **(a) Caller stops emitting it** for Oracle-answerable paths. The unconditional
  `push_notify ralph_question` at `_loop_inner.sh:1654` is **removed**. The
  Oracle path simply does its work silently. The dashboard/journal already record
  the question via `.ralph/questions/`, so observability is unchanged.
- (b) Keep emitting `ralph_question` but have the server classify it as a
  **non-push `info`** kind (logged, never sent to FCM). Kept as a **server-side
  backstop** so that even if some *other* automation emits `ralph_question`, it
  can never spam a phone. We implement BOTH: caller stops emitting (a) **and**
  server demotes the kind to info (b) as defense-in-depth.

### 4.2 Where the genuine halt push is ADDED

The `user_blocking` branch (`_loop_inner.sh` ~line 1736) currently sets
`status=awaiting_human` and breaks **without notifying**. We add — adopting the
snippet contract — a single `push_notify ralph_halted` there so a real
human-blocking halt actually wakes the user. The `paused_max_failures` branch
(line ~1649) already fires `ralph_halted` correctly; keep it.

## 5. Server — foreground presence (R4 / D1)

### 5.1 The presence store

A tiny in-memory, per-process map on the app singleton (no DB row needed — it's
ephemeral live state, like the dedup map already in `dispatcher.py`):

```python
# (user_id) → ForegroundPresence(conversation_id, expiry_monotonic)
_presence: dict[str, ForegroundPresence]
```

- TTL-based: a heartbeat sets `expiry = now + PRESENCE_TTL_S` (default **45s**,
  so a 30s client heartbeat with one missed beat still counts as present).
- Evicted lazily on every read (same pattern as the dedup map) so it never grows.
- **Per-user isolation (AGENTS.md rule 3):** keyed by `user_id` resolved from the
  caller's auth (JWT `sub` for the app heartbeat). A user can only ever set/read
  their **own** presence. Never body-supplied.

### 5.2 New endpoint — `POST /api/v1/notify/presence`

JWT-authed (app only). Body: `{ conversation_id: str | null }`.

- `conversation_id` set → "I am foregrounded on this chat" (heartbeat; refreshes
  TTL).
- `conversation_id: null` (or app backgrounded) → clear presence for this user.
- Returns `{ ok: true, ttl_s: 45 }`. Best-effort, never blocks.

The Flutter app calls this:
- on resume / when a chat screen becomes the active route (with that chat's id),
- every `PRESENCE_HEARTBEAT_S` (default **30s**) while that chat stays foreground,
- with `null` on background / when leaving the chat for the conversation list.

### 5.3 Suppression rule in the dispatcher

In `send_for_event`, BEFORE fanning out to FCM, for **push-worthy** kinds:

```
present = _presence.get(user_id)
if present and present.conversation_id == conversation_id and not expired:
    log("push: foreground-suppressed kind=%s user=%s convo=%s")
    return 0   # the user is literally looking at this chat
```

- **Only suppresses when the foreground chat == the push's `conversation_id`.**
  App open on a *different* chat → presence.conversation_id mismatches → push goes
  out (R4). App closed → no presence entry → push goes out (R4).
- Applies to `ralph_question`-class only? **No** — applies to ALL push-worthy
  kinds. If the user is actively watching that chat, even a halt/completion is
  visible live; the in-app banner/live state covers it. (If the user later wants
  completion to ALWAYS push regardless of foreground, that's a one-line per-kind
  opt-out — noted in §9 Open Questions.)
- **Race fallback (defense-in-depth):** the Flutter FCM foreground handler also
  silences a banner whose `conversation_id` matches the currently-open chat, so a
  push that left the server in the ~45s TTL gap still doesn't double-surface.

## 6. Server — offline/quota-stall debounce (R6 / D3)

### 6.1 The stall state machine (per user+project)

```
states:  ARMED  ──ralph_waiting──▶  STALLED   (push fires, state→STALLED)
         STALLED ─ralph_waiting──▶  STALLED   (DROP push — already stalled)
         STALLED ─ralph_resumed─▶   ARMED     (no push — re-arm the edge)
         STALLED ─ralph_completed/halted─▶ ARMED  (terminal — re-arm)
         ARMED  ──(anything else)──▶ ARMED
```

In-memory map on the app singleton, keyed `(user_id, project_id)`:

```python
# (user_id, project_id) → "armed" | "stalled"   (+ expiry for GC)
_stall_state: dict[tuple[str, str], StallEntry]
```

- **First** `ralph_waiting` while `armed` → **push** + transition to `stalled`.
- **Subsequent** `ralph_waiting` while `stalled` → **drop** (the 60s-retry spam).
- `ralph_resumed` / `ralph_completed` / `ralph_halted` → transition to `armed`
  (the next genuine stall edge will push again — R6 "recovered then stalled").
- TTL safety valve: a `stalled` entry older than `STALL_TTL_S` (default **6h**)
  is GC'd back to `armed`, so a crashed loop that never sends `resumed` doesn't
  wedge the edge forever.

### 6.2 Why server-side (not caller-side)

- **Survives loop restarts.** If the loop process dies mid-stall and a fresh one
  starts, caller-side edge state would be lost and re-push on first failure. The
  server map persists across loop PIDs for the TTL window.
- **Universal.** A user's bespoke automation that just calls
  `gocode-notify send --kind ralph_waiting` every retry gets debounced for free —
  it never has to implement the edge logic. (The snippet still SHOULD only fire on
  edges as a cheap optimization, but correctness doesn't depend on it.)

### 6.3 `ralph_resumed` is a NEW silent kind

Added to `RALPH_KINDS` and to the CLI `NOTIFY_KINDS`. It is **never** pushed
(not in `PUSH_WORTHY_KINDS`); its only effect is to reset the stall state machine
to `armed`. The caller emits it when the endpoint becomes reachable again after a
`ralph_waiting`.

## 7. Seamless deep-link (R5)

**Already mostly built** — `ralph_events.deep_link_for()` emits
`oh://conversations/<id>` and the wire `data` carries `conversation_id` + `kind`.
What this PRD must verify/finish:

- Tapping the push routes to the **chat page** for `conversation_id`, scrolled to
  the **latest message / pending question**, with no intermediate list screen.
- If the chat has an **open question card** (the Oracle-bypassed user_blocking
  case), it renders inline so the user can answer immediately (R5).
- For `ralph_synth_question`, the deep-link opens the **synthesis/setup question**
  surface for that pending loop (it may not yet be a full conversation — confirm
  the synth deep-link target in T-FE2).
- Cold-start (app killed): the tap must still resolve the route after FCM
  cold-start init. Covered by the existing background→deep-link handler; T-FE2
  adds a regression test for the question-card case.

## 8. Task breakdown (PRD tracker)

### Layer 3 — Server (the authoritative gate)

- **T-S1 — `PUSH_WORTHY_KINDS` classifier.** In `dispatcher.py`, add the frozenset
  + a `_is_push_worthy(kind)` helper. Demote `ralph_question` + `ralph_advanced`
  to non-push **info** kinds (logged, never FCM'd). `send_for_event` early-returns
  0 for non-push-worthy kinds (after logging). *Tests:* a `ralph_question` send
  attempts zero FCM legs; a `ralph_halted` send fans out as today.
- **T-S2 — Foreground presence store + endpoint.** New `presence.py` (or fold into
  `notify_routes.py`): in-memory `_presence` map, TTL eviction, `POST
  /api/v1/notify/presence` (JWT-authed, body `{conversation_id|null}`,
  `extra="forbid"`). Per-user isolation test (user A's heartbeat never affects B).
- **T-S3 — Foreground suppression in dispatcher.** `send_for_event` consults
  presence for push-worthy kinds; suppress (return 0) when foreground chat ==
  `conversation_id`. *Tests:* same-chat foreground → 0 sends; different-chat → full
  fan-out; no-presence → full fan-out; expired-presence → full fan-out.
- **T-S4 — Stall state machine.** In-memory `_stall_state` map + transitions
  (§6.1). `ralph_waiting` edge-gates the push; `ralph_resumed`/`completed`/`halted`
  re-arm. TTL safety valve. *Tests:* 5×`ralph_waiting` → exactly 1 push;
  `waiting,resumed,waiting` → 2 pushes; TTL expiry re-arms.
- **T-S5 — `ralph_resumed` kind wiring.** Add to `RALPH_KINDS` + `ralph_events`
  (title/body unused since never pushed) + `ACCEPTED_KINDS`. Validate it routes to
  the state machine and never to FCM.
- **T-S6 — `/ralph/notify` + `/notify/send` honour the new classifier.** Both
  entry routes must run the SAME gate (presence + stall + push-worthiness) so the
  CLI path and the server `ralph_events` path behave identically (single source of
  truth — call one shared `_gate_and_dispatch`).

### Layer 2 — Published CLI (`@trygocode/notify`)

- **T-C1 — Extend `NOTIFY_KINDS`.** Add `ralph_waiting`, `ralph_resumed`
  (and confirm `ralph_question`/`ralph_advanced` are expressible if a caller still
  emits them — they're accepted but server-demoted). Update `isNotifyKind` + the
  `--kind` enum error string. *Tests:* `send --kind ralph_resumed` validates ok.
- **T-C2 — Bump package version + rebuild `dist/`.** `0.2.0 → 0.3.0`. `npm run
  build` so `dist/src/*.js` reflects the new enum. Publish step is operator-gated
  (see §10). Update `README.md` kind table.

### Layer 1 — Snippet + loop adoption (snippet-originated, D4)

- **T-L1 — Fix the published snippet.** `snippets/ralph-homer.sh`: document the
  full kind contract (completed / halted-needs-human / waiting-edge / resumed) and
  show the edge-only `ralph_waiting`+`ralph_resumed` pattern. This snippet is the
  canonical contract the loop scripts adopt.
- **T-L2 — Loop scripts adopt the snippet contract.** In `_loop_inner.sh`:
  **(a)** remove the unconditional `push_notify ralph_question` at line 1654;
  **(b)** add `push_notify ralph_halted` in the `user_blocking` halt branch
  (~1736); **(c)** convert the offline-stall path (line ~462) to emit
  `ralph_waiting` on the **edge** and `ralph_resumed` on recovery (instead of
  every retry). Mirror into Homer's synced copy. *Note:* per AGENTS.md rule 5,
  commit these script edits immediately — they live under `.cursor/skills/` which
  Ralph's stash/pop can discard.

### Layer 0 — Flutter (client)

- **T-FE1 — Presence heartbeat.** Post `/notify/presence` with the active chat's
  id on resume + every 30s while foregrounded on a chat; post `null` on
  background / leaving the chat. Best-effort, never blocks UI.
- **T-FE2 — Deep-link regression + foreground race-silence.** Verify tap→chat
  routes to the pending question card (R5). Add the client-side foreground
  same-chat banner-silence fallback (§5.3).

## 8.5 Cursor "agent needs input" notifications (NEW — 2026-06-08)

### The second bug the user hit

The user reported: *"I'm either not getting notified when questions appear in
Cursor, OR I'm only getting notified the agent finished."* Investigation
confirmed the root cause — and it is **entirely inside the published
`@trygocode/notify` package**, not the user's Mac:

- **Claude Code** wires TWO hooks (`src/claude.ts` `CLAUDE_HOOK_COMMANDS`):
  - `Stop → on-stop` (→ `finished`)
  - `Notification → send --kind awaiting_input` (→ "Agent needs you")
- **Cursor** wires ONLY ONE hook (`src/cursor.ts` `CURSOR_STOP_COMMAND`):
  - `stop → on-stop` (→ `finished`)
  - **There is NO Cursor hook that emits `awaiting_input`.**

So in Cursor the user can ONLY ever receive a `finished` push — a
needs-your-input event is **never sent**. That exactly matches the symptom.

### Why this isn't a simple "add the Notification hook"

Cursor's hook model differs from Claude's (confirmed against
`cursor.com/docs/hooks.md`, 2026-06):

- Cursor's agent-lifecycle hooks are: `sessionStart`/`sessionEnd`, `stop`,
  `afterAgentResponse`, `afterAgentThought`, `beforeSubmitPrompt`, `preCompact`,
  plus tool hooks (`preToolUse`/`postToolUse`/`beforeMCPExecution`/…).
- **Cursor has NO `Notification` / `agentRequiresInput` event.** There is no
  native "the agent is now waiting for the human" signal.
- The `stop` hook fires on completion and carries a `status` field:
  `'completed' | 'aborted' | 'error'` plus `conversation_id`, `generation_id`,
  `model`, `loop_count` (stdin JSON). It does NOT distinguish "finished the work"
  from "stopped to ask the user a question."
- Known upstream bug: tool-call hooks are currently skipped for the
  `AskQuestion`/`AskUserQuestion` tool, so even a `postToolUse` filter on that
  tool is unreliable today.

Net: we cannot get a clean, dedicated "Cursor agent needs input" event the way
Claude's `Notification` gives one. The package must approximate it.

### Package-only approach (NO Mac-specific changes)

Everything below ships in `@trygocode/notify` (the `cursor.ts` config writer +
the `on-stop` dispatcher) so EVERY user who installs the package gets it. The
user's machine only ever runs `gocode-notify setup` / `--force`, which re-merges
the corrected hook set into `~/.cursor/hooks.json` from the package — we never
hand-edit a specific machine's hooks.

**Strategy — map Cursor's `stop.status` to the right kind (best available signal):**

- `status === 'completed'` → `finished` (today's behaviour — keep).
- `status === 'aborted'` → treat as `awaiting_input`-class **"Agent stopped —
  may need you"**. An aborted turn in Cursor is the closest signal to "the agent
  yielded back to the human" (it stopped without completing). This is the
  pragmatic stand-in for Claude's `Notification`.
- `status === 'error'` → `error` ("Agent hit an error").

This requires the `on-stop` dispatcher to **read Cursor's stdin JSON** and
branch on `status`, instead of unconditionally sending `finished`. The Cursor
`stop` hook command is updated to pass the event through (`on-stop` already runs
on `stop`; it just needs to consume the status).

**Optional richer signal (behind a flag, later):** a `postToolUse` hook scoped
to the `AskQuestion`/`AskUserQuestion` tool that emits `awaiting_input` the
moment the agent asks — once Cursor fixes the known tool-hook-skip bug for that
tool. Tracked as a follow-up (T-CUR3), not required for the core fix.

### Tasks (package-only)

- **T-CUR1 — `on-stop` consumes Cursor `stop` status.** In `src/on_stop.ts`,
  parse the stdin hook JSON (when present) and map
  `completed→finished` / `aborted→awaiting_input` / `error→error`. Keep the
  existing auto-push branch for `completed`. Fully back-compatible: absent/empty
  stdin → today's `finished` behaviour. The kind chosen still flows through the
  SAME server gate (§5/§6) so foreground-suppression + dedup apply. *Tests:*
  stub stdin with each status → asserts the emitted kind.
- **T-CUR2 — Cursor `stop` hook passes the event through.** In `src/cursor.ts`,
  ensure `CURSOR_STOP_COMMAND` lets `on-stop` see the hook stdin (it already runs
  `on-stop --source cursor`; confirm stdin is forwarded, add `--from-hook cursor`
  if needed for the parser). Idempotent re-merge via `setup --force`. *Tests:*
  the merged `hooks.json` contains exactly our updated stop entry; uninstall
  strips it.
- **T-CUR3 (follow-up, flagged) — `AskQuestion` tool hook.** Once Cursor's
  tool-hook-skip bug for `AskQuestion` is resolved upstream, add an opt-in
  `postToolUse` hook scoped to that tool emitting `awaiting_input` for a true
  real-time "needs you" ping. Gated off by default until verified.
- **T-CUR4 — README + version bump.** Document the Cursor status→kind mapping in
  `tools/gocode-notify/README.md`; roll into the T-C2 `0.3.0` bump.

### Invariant

- **INV-5 (no Mac-specific edits).** The fix lives in the package's `cursor.ts` +
  `on_stop.ts`. The only thing that touches a user's machine is
  `gocode-notify setup`, which re-merges from the package. No per-machine hook
  hand-edits, ever (mirrors AGENTS.md: source of truth is the package/repo, the
  machine is a deploy target).

## 9. Key files

| Layer | File | Change |
|---|---|---|
| Server | `.pockethands-patches/v0/openhands/server/push/dispatcher.py` | `PUSH_WORTHY_KINDS`, presence map + suppression, stall state machine, `ralph_resumed` accepted (T-S1/S3/S4/S5). |
| Server | `.pockethands-patches/v0/openhands/server/push/notify_routes.py` | `POST /notify/presence`, shared `_gate_and_dispatch` so `/notify/send` honours the gate (T-S2/S6). |
| Server | `.pockethands-patches/v0/openhands/server/push/ralph_events.py` | `RALPH_RESUMED` const + title/body entries; never-push contract (T-S5). |
| Server | `.pockethands-patches/v0/openhands/server/routes/ralph.py` | `/ralph/notify` runs the shared gate (T-S6). |
| CLI | `tools/gocode-notify/src/send.ts` | `NOTIFY_KINDS` += `ralph_waiting`,`ralph_resumed` (T-C1). |
| CLI | `tools/gocode-notify/src/cli.ts` | enum error string + tests (T-C1). |
| CLI | `tools/gocode-notify/src/on_stop.ts` | parse Cursor `stop` stdin; map status→kind (T-CUR1, §8.5). |
| CLI | `tools/gocode-notify/src/cursor.ts` | `stop` hook forwards event stdin to `on-stop` (T-CUR2, §8.5). |
| CLI | `tools/gocode-notify/package.json` + `dist/` | version bump + rebuild (T-C2). |
| CLI | `tools/gocode-notify/README.md` | kind table (T-C2). |
| Snippet | `tools/gocode-notify/snippets/ralph-homer.sh` | full kind contract (T-L1). |
| Loop | `.cursor/skills/ralph/scripts/_loop_inner.sh` | remove 1654 notify; add halt notify; edge-trigger stall (T-L2). |
| Loop | Homer synced copy of `_loop_inner.sh` | mirror T-L2. |
| Flutter | push/foreground services + chat route | presence heartbeat + deep-link + race-silence (T-FE1/FE2). |

## 10. Edge cases & invariants

- **INV-1 (isolation).** Presence + stall maps keyed by the auth-resolved
  `user_id`; never body-supplied. One user can never read/affect another's
  presence or stall edge (AGENTS.md rule 3). Test: cross-user no-leak.
- **INV-2 (fail-open).** Any presence/stall lookup error → **send the push**
  (never eat a genuine human-needed alert because the gate threw).
- **INV-3 (never block the loop).** All gate logic is cheap in-memory; the
  `/notify/*` endpoints keep their best-effort, always-2xx-to-caller contract so a
  push decision can never stall a loop iteration.
- **INV-4 (single source of truth).** `/ralph/notify` and `/notify/send` MUST run
  the identical gate (`_gate_and_dispatch`). No second classifier.
- **EC-1 — App open on the conversation LIST (not a specific chat).** Presence
  `conversation_id` is null/list → does NOT match any push's id → push goes out.
  Correct: the user isn't watching that specific chat.
- **EC-2 — Two devices, one foreground one locked.** Presence is per-user, not
  per-device. If the user is foregrounded on chat X on phone A, a push for X is
  suppressed for the whole user — including locked phone B. Acceptable: the user
  is actively in that chat somewhere. (Revisit only if users complain.)
- **EC-3 — Stall during a foregrounded chat.** Presence suppression applies first;
  if it doesn't match, the stall edge gate runs. Both gates compose.
- **EC-4 — `ralph_resumed` lost (loop crash).** STALL_TTL_S re-arms after 6h so the
  edge isn't wedged forever (§6.1).

## 11. Deploy & test plan

1. **CLI:** `cd tools/gocode-notify && npm run build && npm test` (node --test).
   Bump to `0.3.0`. Publish (`npm publish`) is **operator-gated** — ask the user;
   do not publish autonomously.
2. **Server overlay:** edit `.pockethands-patches/v0/openhands/…`, add pytest
   coverage under `.pockethands-patches/v0/tests/push/`, then rebuild the Docker
   image per deploy runbook §2.5 and redeploy to WSL. Live-verify with a real
   `/notify/presence` heartbeat + a `ralph_question` (expect 0 sends) and a
   `ralph_halted` (expect a real push).
3. **Loop scripts (T-L2):** edit + **commit immediately** (AGENTS.md rule 5).
   Smoke: trigger a fake user_blocking question (expect halt push), a fake
   oracle-answerable question (expect NO push), 3× fake stall (expect 1 push),
   then resume+stall (expect a 2nd push).
4. **Flutter:** unit-test the heartbeat scheduler + deep-link route; manual E2E on
   device (foreground same chat → no banner; background → banner; tap → chat).
5. **Sentinel review** the full diff per the Sentinel protocol before merge.

## 12. Open questions (decide before/with implementation)

- **OQ-1 — Should `ralph_completed` ALWAYS push, even when foregrounded on that
  chat?** Default in this PRD: suppressed when foregrounded (user sees it live).
  One-line per-kind opt-out (`ALWAYS_PUSH_KINDS = {ralph_completed}`) if the user
  prefers a completion buzz regardless. *Leaning: leave suppressed; revisit.*
- **OQ-2 — Presence TTL / heartbeat cadence.** 45s TTL / 30s heartbeat proposed.
  Tune against battery once measured on-device.
- **OQ-3 — `ralph_synth_question` foreground suppression.** A setup question may
  not have a full conversation yet; if presence can't match it, it always pushes
  (correct — it needs the human). Confirm the synth deep-link target in T-FE2.

## 13. Status

**Planned — 2026-06-08.** Not yet implemented. *(Updated 2026-06-08 to add §8.5
— the Cursor "agent needs input" notification gap (R8 / T-CUR1–4), package-only.)* The currently-running web-deploy
Ralph loop is unrelated and already COMPLETED, so this is a fresh PRD (queue it as
its own loop or implement interactively). The single highest-value quick win, if
the user wants partial relief before the full build: **T-L2(a)+(b)** alone
(remove the 1654 notify, add the halt notify) kills the noise and fixes the
missing real-halt push — but without the server gate it won't be universal.
