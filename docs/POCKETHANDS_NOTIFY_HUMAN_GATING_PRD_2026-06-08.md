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

- `status === 'completed'` → `finished` (clean turn completion).
- `status === 'aborted'` → **SUPPRESS (send nothing).** **⚠️ SUPERSEDED
  2026-06-13 — see the correction note below.** This was originally an
  `awaiting_input`-class "Agent stopped — may need you" stand-in for Claude's
  `Notification`, but it fired a FALSE question push every time the user pressed
  the Stop button.
- `status === 'error'` → `error` ("Agent hit an error").

> **CORRECTION (2026-06-13) — Cursor `aborted` → SUPPRESS (no notification).**
> Cursor fires `stop.status: "aborted"` when the **user manually presses the
> Stop button** to interrupt a turn — a RELIABLE manual-stop signal (distinct
> from `completed`). The original `aborted → awaiting_input` stand-in sent a
> false **"Agent needs you"** push on every manual interrupt (the reported bug).
> Per the user's follow-up, a manual stop must send **NO notification at all**.
>
> **The implemented behaviour (`tools/gocode-notify/src/on_stop.ts`):**
> - **Cursor `aborted`** → `onStop` short-circuits via
>   `shouldSuppressAbortedStop(source, status)` at "Step 0.5", BEFORE the
>   auto-push OR plain-send paths, and returns `mode: "aborted-suppressed"` —
>   no push, no commit, no ping. (Cursor is the only runtime with a reliable
>   manual-stop discriminator.)
> - **Claude Code & OpenCode** → their `Stop` / `session.idle` / `session.status`
>   hooks fire IDENTICALLY for a normal completion and a manual stop (no field
>   distinguishes them), so suppressing there would eat legitimate completion
>   pings. They keep the **`finished` fallback** (the user's explicit "if not
>   possible, just send a DONE notification instead").
> - `cursorStopStatusToKind('aborted')` still returns `finished` as a *defensive
>   fallback* for any caller that bypasses the suppression gate — never a question.
>
> **Real "agent needs you" pings are unaffected:** Claude Code keeps its
> dedicated `Notification → awaiting_input` hook (a genuine needs-input signal),
> and the CORRECT Cursor real-question signal remains the future `AskQuestion`
> `postToolUse` hook (T-CUR3 below) — never the `aborted` stand-in.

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
  `completed→finished` / **Cursor `aborted`→SUPPRESS** *(see 2026-06-13
  correction above; was `aborted→awaiting_input`, briefly `→finished`)* /
  `error→error`. Keep the existing auto-push branch for `completed`. Fully
  back-compatible: absent/empty stdin → `finished`. Non-suppressed kinds still
  flow through the SAME server gate (§5/§6) so foreground-suppression + dedup
  apply. *Tests:* stub stdin with each status → asserts the emitted kind, plus
  `shouldSuppressAbortedStop` unit coverage + an `onStop` suppression test
  (Cursor `aborted` → `mode: "aborted-suppressed"`, zero sends, zero pushes).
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

## 8.6 "How does ANY script know to notify GoCode?" — coverage & discoverability (NEW — 2026-06-08)

### The user's real question

> *"Do scripts running AI like my Homer or Claude know to notify GoCode? How
> could they know? Is this just a limitation, or did we find a way?"*

This is a **coverage + discoverability** question, distinct from the gating work
(§4–§8.5, which only decides what happens once `notify` is called). Answering it
honestly:

### The mechanism (it's a one-time pairing handshake, not magic)

1. **Pair once per machine:** `npx @trygocode/notify login --code <CODE>` (code
   from the app's "Connect a coding agent" screen). The CLI exchanges the code
   for a scoped API key `gck_…` and writes it to `~/.gocode/credentials`.
2. **Any process on that machine** can then call `gocode-notify send --kind … `.
   The CLI reads the creds, POSTs to the GoCode server, which fans the push to
   **that user's** devices. The script needs ZERO knowledge of the phone/account
   — the paired creds + server do all the routing.

So a script "knows to notify GoCode" iff **two** things are true:

- **(P) Paired** — `~/.gocode/credentials` exists on the machine, AND
- **(C) Called** — something actually invokes `gocode-notify` at the right
  moment (an installed hook, or an explicit line in the script).

### Who is wired today (the coverage matrix)

| Runner | Paired? | Calls notify? | Result today |
|---|---|---|---|
| **Homer / Ralph** | uses same `~/.gocode/creds` | YES — `_loop_inner.sh push_notify → gocode-notify` | ✅ completion + (post-fix) real halts push |
| **Claude Code** | per machine | YES — `Stop`+`Notification` hooks the package installs | ✅ finished + needs-input |
| **Cursor** | per machine | PARTIAL — only `stop→finished` (§8.5 fixes needs-input) | ⚠️ fixed by T-CUR1/2 |
| **A user's own bespoke script** | only if they paired | only if they added a `gocode-notify` line | ❓ depends on them |

### Is it "just a limitation"? — Honest answer

**The limitation is real but narrow, and it is a *wiring* limitation, not a
*reach* limitation.** GoCode cannot observe an arbitrary AI process it was never
told about — nothing can. There is no OS-level "an AI just finished" signal to
hook. So a totally bespoke script that (a) never paired or (b) never calls the
CLI simply cannot notify — and that is unavoidable for ANY notification system.

**But for the runners we control (Homer, Ralph, Claude, Cursor) it is fully
solvable**, and this PRD's §8.5 + the tasks below close the remaining gaps so
that "did Autopilot notify on finish?" is **reliably YES** for every runner we
ship hooks/snippets for. For third-party scripts, the answer is "yes, with one
copy-paste line" — and we make that line trivially discoverable (T-COV3).

### New requirements

- **R9 — Autopilot ALWAYS notifies on finish (every runner we ship).** A Homer,
  Ralph, Claude, or Cursor run that reaches a terminal state (completed / halted /
  errored) MUST produce exactly one phone push (subject to the gating in §4–§6).
  No silent finishes for the runners we control. Verified end-to-end per runner.
- **R10 — Self-diagnosable.** A user (or agent) must be able to run ONE command
  that answers "will this machine actually notify me?" — checking pairing,
  reachability, AND which runner hooks are installed — and prints the exact fix
  for any gap. No guessing whether it's wired.
- **R11 — Third-party scripts: one-line, discoverable.** A bespoke script becomes
  notify-capable with a single documented line; the path to that line is surfaced
  in `status` output and the README so users don't have to know it exists.

### Why "Autopilot finished" can currently be missed (and the fixes)

| Failure mode | Cause | Fix (task) |
|---|---|---|
| Loop finishes but no push | `runner.openhands.*` unset AND `gocode-notify` not on PATH → `push_notify_local` silently `return 0` (`_loop_inner.sh:86`) | T-COV1: detect+log the no-op; `status` reports "loop completion pushes: NOT wired" |
| Loop killed (not clean exit) | Only `completed`/`halted`/`question` paths call `push_notify`; a `kill -9` or crash emits nothing | T-COV2: a `trap`-based terminal-notify on unexpected exit (best-effort) so a crashed loop still buzzes once |
| Machine never paired | No `~/.gocode/credentials` | T-COV4: `status` / `doctor` flags it with the exact `login` command |
| Cursor needs-input never fires | §8.5 (only `stop→finished` wired) | T-CUR1/T-CUR2 |
| Third-party script silent | Author never added a notify call | T-COV3: documented one-liner + discoverability |

### Tasks (package-only)

- **T-COV1 — Make the silent no-op LOUD.** In the loop snippet/contract +
  `gocode-notify`, when a completion/halt notify is attempted but the CLI is
  absent or unpaired, write a clear one-line diagnostic to the loop log AND make
  it visible in `status` ("⚠️ loop completion pushes will NOT reach your phone —
  run `gocode-notify login`"). No silent failure.
- **T-COV2 — Crash-safe terminal notify.** Document (in `snippets/ralph-homer.sh`)
  and provide a `trap`-based pattern so an UNEXPECTED loop exit (crash / kill)
  still fires a single best-effort `loop_halted` push, so "Autopilot finished"
  (or died) is never silent for the runners we ship. Server gate still applies.
- **T-COV3 — Third-party one-liner + discoverability.** A single documented line
  any script can paste (`gocode-notify send --kind finished --source <name> ||
  true`), surfaced in the README and echoed by `gocode-notify status` ("To notify
  from your own script, add: …"). Make the capability self-advertising.
- **T-COV4 — `gocode-notify doctor` (self-diagnostic, R10).** A new CLI subcommand
  (or extend `status`) that prints a checklist: (1) paired? (2) server reachable?
  (3) which runner hooks are installed (Cursor stop/needs-input, Claude
  Stop/Notification)? (4) is `gocode-notify` on PATH for non-login shells (so
  loop `push_notify_local` resolves it)? Each ✗ prints the exact fix command.
  Exit 0 always (diagnostic, never blocks). node --test per check.

### Invariant

- **INV-6 (unavoidable-gap honesty).** The PRD does NOT claim to notify processes
  that never paired or never call the CLI — that is physically impossible for any
  notifier. It DOES guarantee every runner WE ship (Homer/Ralph/Claude/Cursor) is
  wired, loud about misconfiguration (T-COV1/COV4), and crash-safe (T-COV2), and
  that third-party wiring is one discoverable line (T-COV3).

## 8.7 EVERY loop-exit path must notify (NEW — 2026-06-10, live finding)

### What we found running this very PRD on Homer

While Homer was building this PRD it **halted** with
`Status: paused_max_failures` (the GLM-4.6 worker produced repeated
`HOMER_UNKNOWN` exit markers — it wasn't emitting the loop's clean
`HOMER_ITER_OK` sentinel). Critically: **NO phone push fired** for this halt.

Root cause (`_loop_inner.sh`): the loop has **multiple terminal-exit paths**, and
only SOME call `push_notify`:

| Exit path | Line | Calls `push_notify`? |
|---|---|---|
| Oracle-escalation failure cap | ~1673 | ✅ `ralph_halted` |
| Question raised | ~1678 | ✅ `ralph_question` (→ silenced per §4) |
| Testing-deferral advance | ~1751 | ✅ `ralph_advanced` |
| All tasks done | ~1986 | ✅ `ralph_completed` |
| Network/quota stall | ~462 | ✅ `ralph_waiting` |
| **Unknown-marker failure cap** | **~2070** | **❌ NONE — silent halt** |

So a loop that "finishes early" via the unknown-marker cap (a very common
small-model failure) pauses **silently**. This is exactly the user's concern:
*"this should also let Homer/Ralph call notify for halts… if it finished early."*

### Requirement

- **R12 — No silent terminal exit.** EVERY path that sets a terminal `status`
  (`paused_max_failures`, `awaiting_human`, `completed`, `killed`, any `break`
  out of the loop) MUST emit exactly one `push_notify` of the correct kind before
  breaking. A loop can never reach a terminal state without notifying (subject to
  the §4–§6 gate). This is the loop-driver analogue of the crash-safe trap
  (T-COV2): T-COV2 covers *unexpected* exits (kill/crash); R12 covers *expected*
  terminal branches that simply forgot to notify.

### Task

- **T-COV5 — Audit + wire EVERY terminal-exit path.** Walk `_loop_inner.sh`
  (Ralph + Homer synced copies) and ensure every terminal `break`/exit calls
  `push_notify` with the right kind:
  - unknown-marker failure cap (~2070) → add `push_notify ralph_halted "iter $iter:
    repeated unrecognised exit markers — loop paused"`.
  - any other `break` that sets a terminal `status` and currently lacks a notify.
  Implement as a single helper (`terminal_halt <kind> <detail>`) that sets status
  + notifies + breaks, so no future path can forget. Snippet-originated (the
  helper pattern is documented in `snippets/ralph-homer.sh`). *Verify:* force each
  terminal path in a dry-run harness and assert a `push_notify` was attempted.

## 8.8 Multi-provider fallover bug + GUI flag accuracy (NEW — 2026-06-10, live finding)

### What happened (the real story behind the "rate limited" halt)

While building this PRD, Homer halted with `paused_max_failures`. The GUI portal
showed GLM-4.6 as **"rate-limited / quota exhausted, retries in 23h 50m"**. That
was *partly* true but **misleading** — the actual halt cause was a **broken
fallover**, not the quota. Forensics from `iter-017/agent.log`:

1. `⏭ skipping glm-4.6 (cooling for 1431m)` — GLM-4.6 DID hit a real quota cap
   and got a legitimate 24h cooldown. ✅ (the GUI's quota flag was correct here)
2. The loop **correctly tried to fall over** to the next model (`9r-cx-gpt-5.5`).
3. **BUG:** the request went out with model =
   `'{'model': 'cx/gpt-5.5', 'endpoint': '…', 'api_key_env': '…'}'` →
   `HTTP 400 — Unknown Model (code 1211)`. Every fallback died the same way.
4. With every model call failing, the worker produced no clean exit sentinel →
   `HOMER_UNKNOWN` ×5 → `paused_max_failures`.

### Root cause

The config's `runner.fallback_models` is an **array of OBJECTS**
(`{model, endpoint, api_key_env, label, group}` — the multi-provider chain). The
shell driver (`_loop_inner.sh`) flattened it to CSV via `json_get_csv`, which
`str()`-stringifies each object into a **Python dict-repr**:

```
{'model': 'cx/gpt-5.5', 'endpoint': '…', …},{'model': 'kr/claude-sonnet-4.5', …}
```

That string was passed to `--fallback-models`; `homer_runner.py` split it on
commas and sent each fragment (`{'model': 'cx/gpt-5.5'`) verbatim as the model
name → HTTP 400. **The object-style multi-provider fallback never worked through
the shell driver** (it worked only for plain-string fallback lists).

### The fix (applied 2026-06-10 — Mac-local skill scripts, the actual bug site)

- **`_common.sh`** (Ralph + Homer): new `json_get_json` getter — emits the field
  as compact JSON (structure-preserving), `""` for missing/null/empty-list.
- **`_loop_inner.sh`** (Ralph + Homer): resolve `runner.fallback_models` via
  `json_get_json` and pass the **raw JSON array** to `--fallback-models`
  (was the mangled CSV).
- **`homer_runner.py`**: new `_parse_fallback_models()` — JSON-array-first
  (objects preserved), CSV fallback for back-compat, malformed → `[]` (non-fatal).
- **Verified live:** after the fix, iter-018 skips the cooled GLM and calls the
  9router fallback with **zero HTTP 400s** (was the halt cause). 19 fallback
  entries now round-trip as objects; CSV back-compat + empty-input both pass.

### Why this matters to THIS PRD (not a tangent)

This is the same class of bug as §8.7 (R12): a loop reaching a terminal state.
The fallover bug *caused* the silent halt, and §8.7's R12/T-COV5 would have at
least **notified** the user it halted. Together: §8.8 fixes the *cause* (fallover
works), §8.7 ensures the *symptom* (any halt) always pushes a phone notification.

### New requirements

- **R13 — Fallover must actually work for object-style chains.** A primary model
  in cooldown/quota MUST transparently fall over to the next live model in
  `fallback_models` (string OR object entries) with NO malformed request. (FIXED.)
- **R14 — GUI portal halt reason must be SPECIFIC and ACCURATE.** The portal must
  not show a generic/misleading "rate limited / quota exhausted" when the true
  terminal cause was different (e.g. "fallover failed: HTTP 400 Unknown Model",
  "repeated unrecognised exit markers", "worker produced no tool calls"). The
  surfaced reason must be the ACTUAL `last_block_reason` / terminal cause, per
  model AND per loop.

### Tasks

- **T-FB1 — Fallover object-chain fix.** *(DONE 2026-06-10, Mac-local skill
  scripts.)* `json_get_json` + driver + `_parse_fallback_models`. Follow-up: add a
  regression test (`tests/scripts/test_fallback_models_json.sh`) asserting an
  object array round-trips and a CSV still works.
- **T-FB2 — Accurate GUI halt reason (R14).** Server/portal: when a loop halts,
  surface the SPECIFIC terminal cause (the loop's `state.json.last_block_reason` /
  the runner's last `__HOMER_CALL__` outcome), not a generic provider-status
  badge. The "rate limited" badge is a *model-health* signal; the *halt reason* is
  a separate field — show BOTH, don't conflate. Package/server scope.
- **T-FB3 — Distinguish model-health from loop-halt in the portal.** A model can
  be quota-cooled (health) while the loop is fine (it failed over). The portal
  currently implies "model rate-limited ⇒ that's why it stopped" — decouple them.

## 8.9 Homer dashboard accuracy bugs (NEW — 2026-06-10, two live findings + FIXES)

While verifying the §8.8 fallover fix on two concurrent Homer worktrees, the
local Homer dashboard (`~/.cursor/skills/homer/dashboard/server.py` + static
JS/CSS — strictly READ-ONLY, never mutates `.homer/`) surfaced TWO independent
accuracy bugs. Both are GUI-only (no loop-logic change) and BOTH are FIXED in
this session. They are siblings of R14/T-FB2 (portal must tell the truth).

### Bug A — models timing out showed 🟢 "available" (FIXED)

**Symptom.** A worktree whose every model was wedging (120s read/connect
timeouts on the `ai2` paid endpoint) showed all three cascade models as green
"available". The user correctly asked "if it's hitting blockers why do they all
say available?".

**Root cause.** The Models panel coloured each dot SOLELY from `cooldowns.json`
(green = no entry, red = cooled). But failure classes write cooldowns
*selectively*: a **429/quota** writes a cooldown (so those projects looked
right), whereas a **wedge** (read/connect timeout, no HTTP response) DELIBERATELY
writes NO cooldown — wedges keep their retry budget to un-wedge on their own
(`homer_runner._classify_failure`/`_set_cooldown`). So a wedging model left
`cooldowns.json` empty → the panel had nothing to redden → green "available", a
lie. The GUI was only ever truthful for the quota path.

**Fix (DONE).** Added `_recent_call_outcomes()` to the dashboard: reads the
newest iteration's `agent.log`, parses the runner's `__HOMER_CALL__ {json}`
breadcrumbs (`served_model`/`endpoint`/`outcome`), keyed by `<endpoint>|<model>`,
last-write-wins, with a 900s staleness guard (a dead/finished run must not keep
reddening dots). `project_models.annotate()` now sets `recent_failure` on a
target that is NOT cooled but whose most-recent attempt was `fellover`. Cooled
still wins (stronger signal). Frontend renders a NEW amber **"degraded / recently
failed (wedge/timeout)"** dot + chip + hover tooltip. Best-effort: any IO/parse
error falls back to the cooldown-only view. Verified live: worktree 234147's
active `cp/claude-sonnet-4-6` now reports DEGRADED.

### Bug B — a healthy run showed 🔴 "stopped" (FIXED)

**Symptom.** Worktree 230931 (this PRD's run) showed 🔴 "stopped" on the
dashboard while it was actually at 7/17, on iter 23, writing log lines every few
seconds with a live `_loop_inner.sh` driver.

**Root cause.** The dashboard reconciles status via
`_pid_alive(state.json.last_pid)` → if a "running" loop's `last_pid` is dead it
relabels it "stopped". But `last_pid` is written ONCE by `homer_run.sh` at launch
and is NEVER updated when the driver process changes (restart, detached re-spawn
via `homer_archive_and_advance`, or any kill/relaunch churn). After such churn
the recorded `last_pid` pointed at a dead PID while the REAL driver had a new PID
→ false "stopped".

**Fix (DONE).** Added `_driver_alive_for_root(abs_root)` mirroring
`homer_run.sh`'s OWN duplicate-guard: enumerate `_loop_inner.sh` processes and
match the one whose CWD == this project root (via `lsof -a -p <pid> -d cwd`). The
status reconciliation now treats a loop as alive if EITHER the recorded
`last_pid` is alive OR a driver is iterating in this root; only then does a dead
state warrant "stopped". `pid_alive` in the API now reflects this real liveness.
Read-only, best-effort. Verified live: 230931 + 234147 both report `running`.

### Follow-ups (package/server parity — NOT yet done)

- **T-FB4 — `last_pid` self-heal (loop-side).** The deeper fix is for the loop to
  KEEP `state.json.last_pid` current (write the live driver PID each iter, or on
  re-spawn). The dashboard fallback (Bug B) papers over a stale field; the
  authoritative fix is to stop the field going stale. Loop-script scope; commit
  immediately per AGENTS.md rule 5.
- **T-FB5 — Mirror both dashboard fixes into the server-side portal.** These two
  fixes landed in the LOCAL Homer dashboard. The PocketHands server portal
  (Flutter/web) that renders the same model-cascade + run-status must apply the
  SAME truthfulness: surface wedge/`fellover` as a degraded (not available) state
  and detect a live driver rather than trusting a single recorded PID. Package /
  server overlay scope (ties into R14/T-FB2/T-FB3).

This closes the loop opened by the user's two GUI questions: the dashboard now
tells the truth in BOTH directions — it no longer hides a wedging model behind a
green dot (Bug A), and it no longer reports a live run as stopped (Bug B).

## 8.10 Wedge re-tax + degenerate fallback chain (NEW — 2026-06-10, FIXED)

The 234147 worktree (98-task Flutter PRD) sat at 0% for ~1.5h. The ai2-bridge
analysis nailed it: the iter's ~107k-token conversation DETERMINISTICALLY wedges
the sonnet/haiku PTY worker at exactly 120s every time (a known, content-specific
bridge wedge — `HUNG_LARGE_PROMPT_BUG.md`), and 234147's fallback chain was
DEGENERATE: `cp/claude-sonnet-4-6 → cp/claude-opus-4-8 → cp/claude-haiku-4-5`, all
on the SAME `ai2` endpoint. The wedge is content-specific, not model-specific, so
the same payload wedged every Claude worker on that one endpoint — no escape.

### Two distinct problems, both fixed

**Problem 1 — opus WAS stepping in, but behind a 120s/round tax.** Per-iter log
analysis: `cp/claude-opus-4-8` returned `ok` 12× (4-45s) and `fellover` only 1×;
`cp/claude-sonnet-4-6` was `fellover` 14× (always 120s). So opus *did* the work
every round — but the runner re-led each round with the wedging sonnet, paying
~120s before failing over. A wedge set NO cooldown, so the model was never
skipped. **Fix (DONE, runner):** on wedge-failover, cool the wedged model for
`HOMER_WEDGE_COOLDOWN_MIN` (default 20m) so the SKIP-on-read filter jumps straight
to the working model next round. Benefits ALL projects.

**Problem 2 — degenerate single-endpoint chain.** 234147 had only 2 fallbacks,
all on the wedging `ai2` endpoint. **Fix (DONE, config):** gave it the SAME
diversified 19-model chain the healthy 230931 worktree uses — primary `glm-4.6`
(free, z.ai) → 17 free/cheap 9router models (cx/kr/cc/cl/oc) → paid `cp/sonnet`
(fb18) → paid `cp/opus` LAST (fb19, the wedge-proof rescuer). Verified live:
iter-009 now lands on `cc/claude-sonnet-4-6` @ 9router in ~3s/round and does real
work — no 120s wedge tax.

### Config gotcha that bit us (document for next time)

The loop's PRIMARY `--model` is resolved from **`loop.default_model`** (via the
`MODEL` env exported by `homer_run.sh`), NOT `runner.model`. Updating only
`runner.model` left the loop launching with the OLD primary → it called an
`ai2` model (`cp/claude-sonnet-4-6`) against the z.ai endpoint → `HTTP 400 code
1211` (z.ai "unknown model"). **Both** `loop.default_model` AND `runner.model`
must be set to the new primary, and the loop must be RESTARTED (the `MODEL` env
is fixed at launch — a config edit alone won't re-export it).

### Why NOT raise the 120s hosted timeout to 300s (decided)

The user asked whether extending `HOMER_HOSTED_TIMEOUT_SEC` to 300s would help.
**No** — sonnet/haiku wedge DETERMINISTICALLY and NEVER return, so a longer
timeout makes each wedge waste 300s instead of 120s (2.5× WORSE). opus's real
work finishes in 4-45s, well under 120s, so the cap was never truncating genuine
opus thinking. The right fixes are the two above (skip the wedger; diversify the
chain), not a longer wait. NOTE: worker calls are `stream:False`, so we cannot
currently distinguish "model streaming tokens" from "socket wedged" — a true
"is it still doing work?" liveness gate would require streaming (`stream:True`),
a larger future change (candidate T-FB6).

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
| CLI | `tools/gocode-notify/src/status.ts` | surface pairing + runner-hook coverage + one-liner hint (T-COV1/COV3/COV4, §8.6). |
| CLI | `tools/gocode-notify/src/cli.ts` | `doctor` subcommand / extended `status` self-diagnostic (T-COV4, §8.6). |
| Snippet | `tools/gocode-notify/snippets/ralph-homer.sh` | crash-safe `trap` terminal-notify + loud no-op note (T-COV1/COV2, §8.6). |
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
— the Cursor "agent needs input" gap (R8 / T-CUR1–4); and §8.6 — coverage &
discoverability: Autopilot-always-notifies-on-finish (R9), self-diagnostic
`doctor` (R10), third-party one-liner (R11), crash-safe terminal notify
(T-COV1–4). All package-only.)*

> **NOTE — currently RUNNING on Homer** (branch `homer/20260609-230931`, GLM-4.6,
> started 2026-06-09 23:09 UTC+10). The Homer tracker covers the §4–§8.5 gating +
> Cursor tasks (12 boxes). The §8.6 coverage tasks (T-COV1–4) were added AFTER the
> loop started — if you want Homer to also build them, append them to
> `.homer/tracker.md` in the worktree (the loop reads it fresh each iter). The currently-running web-deploy
Ralph loop is unrelated and already COMPLETED, so this is a fresh PRD (queue it as
its own loop or implement interactively). The single highest-value quick win, if
the user wants partial relief before the full build: **T-L2(a)+(b)** alone
(remove the 1654 notify, add the halt notify) kills the noise and fixes the
missing real-halt push — but without the server gate it won't be universal.
