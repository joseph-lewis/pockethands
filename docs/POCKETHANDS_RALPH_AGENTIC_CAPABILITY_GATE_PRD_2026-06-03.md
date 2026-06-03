---
tags: [project-doc, pockethands, ralph, autopilot, llm, agentic, validation, context-window]
date: 2026-06-03
status: planned
priority: P1
---

# PRD — Ralph/Autopilot Agentic-Capability Gate + Context-Overflow Clarity

> **One-line:** Stop a non-tool-calling model from being assigned to an agentic
> Ralph role (Worker / Oracle Prime) by **probing tool-calling capability at
> assignment time and BLOCKING the save** with a clear message, and turn the
> existing silent context-overflow / wedge failures into **explicit,
> human-readable markers** instead of a generic `idle timeout`.

## 0. Why this exists (the Homer cross-reference)

The user hit a class of failure in **Homer** (the OpenAI-endpoint Ralph
sibling that drives the GoCode app's server): a role's model wedged in a way
that was "really hard to track down." Two distinct concerns came out of that
post-mortem, and BOTH are checked here against PocketHands' Ralph:

1. **Agentic vs chat capability per role.** A Worker MUST be able to *act*
   (emit tool calls → edit/create/delete files). An Oracle Prime temporarily
   acts as a Worker, so it MUST be agentic too. A normal Oracle only reasons,
   so it can be "chat-like in intent" — but in *our* architecture even the
   Oracle runs as a turn into a sandbox, so the distinction is about INTENT
   (the `oracle.md` prompt forbids code writes), not a separate transport.

2. **Context-window overflow on small models.** A large system prompt + rules
   exceeding a tiny model's context window can crash the turn. The user later
   concluded this was NOT actually Homer's root cause (Homer's failure was an
   HTTP 503 worker-wedge on the bridge, ~26K tokens, nowhere near any window).
   So context-overflow handling is **secondary** here: we do the cheap, robust
   thing (clear messaging) and explicitly DEFER auto-summarization.

### How PocketHands' architecture differs from Homer (important)

| | Homer | PocketHands Ralph |
|---|---|---|
| Where role tools run | Locally on the Mac (`.homer/`) | Inside the user's **OpenHands sandbox** (server-side, JWT-isolated) |
| "Agentic" mechanism | Homer executes the model's `tool_calls` itself | The **sandbox agent** owns 22 tools; every role turn is inherently agentic |
| Oracle Prime | `--prime-*` flags, stays agentic | `switch_profile` repoints the SAME running conversation's model — stays agentic |
| Non-tool-caller failure | Bridge PTY wedge | Sandbox emits **zero ActionEvents** → conversation stuck `running` → `RALPH_BLOCKED: idle timeout` (no specific cause) |

The PocketHands wedge is already documented as a **P0 blocker** in
`docs/OPENHANDS_AGENT_WEDGE_FIRST_TURN_PRD_2026-06-01.md` and empirically
proven in `docs/test-reports/2026-06-02-T3-opus-vs-sonnet-toolcalls.md`:

| Model | Emits `tool_calls`? | Result |
|---|---|---|
| `cp/claude-opus-4-8` | yes | works |
| `cp/claude-sonnet-4-6` / `4-7` | no (`finish_reason=stop`) | **silent wedge forever** |

That wedge PRD's scope is "fix the sandbox so a real turn completes." THIS PRD
is the complementary **preventative** layer: never let a user assign a model
that can't tool-call to an agentic role in the first place, and make any
residual failure legible.

## 1. Goals / Non-goals

### Goals
- **G1** — A pre-flight **tool-calling capability probe** that, given a profile,
  returns `agentic_capable: true|false` with a reason.
- **G2** — The Flutter LLM-Profiles screen **BLOCKS** assigning a probe-failing
  model to **Worker** or **Oracle Prime**, with a clear, non-scary message and
  an explicit override escape hatch (advanced users).
- **G3** — The Oracle (normal) tile **WARNS but does not block** (the Oracle may
  legitimately be a reasoning-only model that still tool-calls inside its own
  sandbox; it does no code writes, so a weaker tool surface is acceptable).
- **G4** — Runtime: the `openhands-conversation` runner classifies a
  **zero-tool-call wedge** and a **context-window-overflow** into SPECIFIC
  markers (`RALPH_BLOCKED: model X emitted no tool call (not agentic-capable?)`
  and `RALPH_BLOCKED: context too long for model X`) instead of a generic
  `idle timeout` / `ErrorEvent`.
- **G5** — The user is **notified** of the specific reason (push + dashboard +
  the loop's `state.json` `last_block_reason`).
- **G6** — All server-side code authored **here on the Mac, in git**, deployed
  to WSL via the overlay → image-rebuild flow (see §5). No "edit on WSL first."

### Non-goals
- **NG1** — Auto-summarization / context compaction / truncation of the running
  conversation. Explicitly deferred (OpenHands manages its own context; the user
  confirmed overflow was not the real Homer issue). We only *message* it.
- **NG2** — Changing the role→model resolution / fallback chain (it's correct).
- **NG3** — Fixing the underlying sandbox wedge (that's the separate P0 PRD).
- **NG4** — Token counting on the client. We rely on the provider's own
  `400 context length exceeded`, classified at runtime.

## 2. The three roles — confirmed correct, restated for the record

| Tier | Mode (intent) | Tool-calling REQUIRED? | This PRD's gate |
|---|---|---|---|
| **Worker** | Agentic — does the building | **YES** | **BLOCK** on probe fail |
| **Oracle Prime** | Agentic — temporarily acts as Worker | **YES** | **BLOCK** on probe fail |
| **Oracle (normal)** | Reasoning/diagnosis — never writes code | No (keeps full file/context access) | **WARN** only |

This is exactly the user's stated design. Nothing about the role split changes;
we only add a capability gate in front of the two agentic tiers.

## 3. Pre-flight tool-calling capability probe (G1 / G2 / G3)

### 3.1 Why a probe (and not a static capability table)
A static "which models tool-call" table rots instantly (new models weekly) and
can't know about the user's own LiteLLM proxy aliases (e.g. `cp/claude-...`),
which is *exactly* where the Sonnet wedge lives. The only honest answer is to
**ask the model to make one tool call and see if it does.** This is a single
cheap `/chat/completions` round-trip, ~1–2s.

### 3.2 Server endpoint (new overlay file)
`POST /api/v1/llm-profiles/{profile_name}/capability-probe`

- **File:** `.pockethands-patches/v0/openhands/server/routes/llm_capability.py`
  (new `APIRouter(prefix="/api/v1/llm-profiles")`, mounted in `app.py` next to
  `oracle_router` per the existing include_router pattern at line ~380).
- **Auth:** standard per-user JWT (`AuthUserContext`); reads the profile's
  `model` / `base_url` / `api_key` from the caller's `settings.json`
  (`llm_profiles.profiles.<name>`), same resolution `ralph_runner_openhands.sh`
  already does. **NEVER returns the key.**
- **Behaviour:** issues ONE non-streaming `/chat/completions` with:
  - a minimal system message identical-in-spirit to the OpenHands agent
    contract (so we catch the "Sonnet refuses the agent prompt" case — the
    probe MUST resemble the real agent prompt enough to trip the same refusal);
  - one trivial tool in `tools=[...]` (e.g. `report_ok(status: string)`);
  - `tool_choice: "auto"`;
  - a user message: *"Call report_ok with status='ready'."*
- **Pass criteria:** the response contains a well-formed `tool_calls[0]` for
  `report_ok`. `finish_reason: stop` with no tool call → **FAIL**.

### 3.3 Response shape
```json
{
  "profile_name": "sonnet",
  "model": "cp/claude-sonnet-4-7",
  "agentic_capable": false,
  "reason": "model_returned_no_tool_call",
  "detail": "finish_reason=stop, tool_calls=null — model did not emit a tool call",
  "probe_latency_ms": 1180,
  "context_window": 200000
}
```
`reason` enum:
- `ok` — emitted a valid tool call.
- `model_returned_no_tool_call` — replied but no tool call (the Sonnet case).
- `model_refused_prompt` — refused / safety-blocked the agent-style prompt.
- `context_too_small` — the probe itself overflowed (400 ctx-exceeded) → the
  model can't even hold the agent system prompt (the §0 context concern, caught
  here at assignment time too — bonus).
- `provider_error` — 5xx / network / timeout (probe inconclusive → "unknown").
- `unauthorized` — 401/403 (bad key).

### 3.4 Optional context-window capture (cheap win)
If the probe response or `GET {base_url}/v1/models` exposes a context window,
return it as `context_window`. This finally **populates the dead
`DiscoveredModel.contextWindow` field** in `model_discovery_service.dart`
(currently declared but never set). Used only for §3.6 warning copy — NOT for
any client-side token math (NG4).

### 3.5 Failure-handling philosophy — block the KNOWN-bad, never the unknown
- `agentic_capable:false` with reason ∈ {`model_returned_no_tool_call`,
  `model_refused_prompt`, `context_too_small`} → **BLOCK** the Worker/Prime
  save (deterministic, reproducible model properties).
- reason = `provider_error` → **DO NOT block** (probe inconclusive). Show a soft
  "couldn't verify — proceed at your own risk" note.
- reason = `unauthorized` → block with "fix your API key."

### 3.6 Flutter UI changes (G2 / G3)
In `pockethands/lib/features/settings/llm_profiles/llm_profiles_screen.dart`:

- **`DefaultRalphRunnerProfileTile`** (Worker) +
  **`DefaultRalphOraclePrimeProfileTile`** (Prime): after the pick in
  `_showLlmProfilePicker` but BEFORE `service.updateField(...)`, call the probe.
  On a hard-fail reason, show a blocking dialog: *"<model> can't run agentic
  work — it didn't make a tool call, so it can't reliably edit/create/delete
  files as a Worker. Autopilot would stall silently. Pick a tool-calling model,
  or [Use anyway (advanced)] / [Cancel]."*
  - **[Cancel]** → discard the pick, keep the old value.
  - **[Use anyway (advanced)]** → write the field AND a sibling flag
    `default_ralph_runner_profile_force=true` (no re-nag; runtime detector §4
    knows the user opted in).
- **`DefaultRalphOracleProfileTile`** (Oracle): probe runs, fail shows a
  **non-blocking** warning banner; save proceeds (G3).
- A small **spinner** on the tile while the probe runs (≤3s; timeout →
  `provider_error` = soft, never hang the UI).

### 3.7 Tests
- Server: `tests/llm_capability/test_capability_probe.py` — mock the completion
  endpoint; assert each `reason` maps correctly; assert the api_key never
  appears in the response body or logs (mirror the model-discovery key-leak test).
- Flutter: extend `pockethands/test/llm_profiles_screen_test.dart` — Worker pick
  + fail → blocking dialog → Cancel keeps old value; Use-anyway sets `_force`;
  Oracle pick + fail → non-blocking banner + save proceeds.

## 4. Runtime detection — make residual failures legible (G4 / G5)

Even with the §3 gate, residual failures happen (user clicked "Use anyway",
profile changed out-of-band, a model regresses). Today these surface as a
generic `RALPH_BLOCKED: idle timeout` — the "really hard to track down" symptom.
We add two SPECIFIC classifications in the runner.

### 4.1 Zero-tool-call wedge detector
**File:** `.cursor/skills/ralph/scripts/ralph_runner_openhands.sh`, in
`oh_poll_loop` (the existing event-polling loop, ~lines 508–580).

- Count agent `ActionEvent`s this turn (reuse `OH_SPIRAL_JQ` — already selects
  `source==agent` + `kind==ActionEvent`).
- Count agent `MessageEvent`s this turn (text replies).
- If, when the **idle timeout** is about to fire, the turn produced **≥1
  assistant MessageEvent but ZERO ActionEvents** → that is the wedge signature
  (model replied with prose, never tool-called). Emit:
  `RALPH_BLOCKED: model emitted a reply but no tool call (not agentic-capable?) — see capability probe`
  instead of bare `idle timeout`. (ZERO of BOTH → keep `idle timeout`: that's a
  genuine hang/network case.)

This is the exact inverse of the existing spiral detector (which catches
*repeated* tool calls); together they cover "too many identical actions" and
"no actions at all."

### 4.2 Context-overflow classification (G4 — clear message, NO summarization)
**File:** same runner, the `ErrorEvent` branch of `oh_poll_loop` (~line 532,
currently blanket-classifies any `ErrorEvent` → `RALPH_API_OFFLINE`).

- Signatures (case-insensitive substring): `maximum context length`,
  `context_length_exceeded`, `context window`, `too many tokens`,
  `prompt is too long`, `reduce the length`, HTTP `400` + `context`.
- Emit: `RALPH_BLOCKED: context too long for model <model> — the system prompt + rules + history exceeded its context window`.
- Everything else stays `RALPH_API_OFFLINE` (retryable) as today.
- **No truncation, no summarization** (NG1). A v2 PRD can add auto-compaction
  (multi-model PRD §9.7 earmarked this).

### 4.3 Surface the reason to the human (G5)
**Files:** `_loop_inner.sh` (writes `state.json`) +
`.pockethands-patches/v0/openhands/server/push/ralph_events.py` /
`server/routes/ralph.py`.

- On a `RALPH_BLOCKED:` marker, persist the FULL marker string into
  `state.json` as `last_block_reason`.
- Include `last_block_reason` in the Ralph push payload + `/api/v1/ralph/status`
  so the dashboard / push show *"Autopilot paused: context too long for
  cp/claude-…"* rather than a generic "paused."
- `/ralph-progress` already reads `state.json` → picks up `last_block_reason`
  for the morning report with no change.

### 4.4 Tests
- `tests/scripts/test_loop_zero_toolcall_detection.sh` — MessageEvent + no
  ActionEvent → specific `not agentic-capable` marker; 0+0 → `idle timeout`.
- `tests/scripts/test_context_overflow_classification.sh` — ErrorEvent with
  `maximum context length` → specific marker; generic ErrorEvent →
  `RALPH_API_OFFLINE` (regression).
- Server: `last_block_reason` round-trips through `/ralph/status` + push payload.

## 5. Deploy / redeploy discipline (G6)

> **The user's requirement:** server-side Python must live in this repo + git, on
> the Mac, so it can be **redeployed fresh anywhere** if the WSL box dies
> tomorrow. THIS ALREADY HOLDS — and this PRD keeps it that way.

### 5.1 What already exists (verified 2026-06-03)
- ~150 server-side `.py` overlay files at `.pockethands-patches/v0/openhands/…`
  (incl. `ralph_runner_profile.py`, `services/ralph_supervisor.py`,
  `runtime/tools/ralph.py`, `routes/ralph.py`, `routes/oracle.py`, the whole
  `oracle/` engine, `sandbox/idle_sandbox_reaper.py`). All git-tracked.
- `Dockerfile.v26 / v27 / v41` — each copies the overlay tree OVER upstream
  OpenHands at image-build time (deploy runbook §2.5).
- So: full git record, redeployable from scratch, Mac-side copies. All present.

### 5.2 The authoring flow this PRD uses (Mac-first, NOT WSL-first)
1. **Author** the new overlay files HERE, in this repo, in git:
   - `.pockethands-patches/v0/openhands/server/routes/llm_capability.py` (new)
   - edit `.pockethands-patches/v0/openhands/app_server/app.py` (mount router)
   - edit `.pockethands-patches/v0/openhands/server/push/ralph_events.py` +
     `server/routes/ralph.py` (carry `last_block_reason`).
2. **Commit** before any deploy.
3. **Deploy** to WSL: sync the overlay tree to
   `/home/claude/openhands-build/current/openhands-upstream/.pockethands-patches/v0/`,
   rebuild the image (runbook §2.5), bump to `Dockerfile.v42` if the copy set
   changed, restart the systemd unit on the new tag.
4. The Mac repo stays the **source of truth**; WSL is a deploy target.

### 5.3 Authoring server Python on the Mac is the intended flow
Per the user (2026-06-03), authoring server overlays on the Mac is correct and
expected. The only real safety rule is the general one: **commit before walking
away / before any Ralph operation or branch switch**, because Ralph's stash/pop
and queue-advance can discard uncommitted working-tree state.

## 6. Acceptance gates (Ralph MUST satisfy ALL)

**GATE 1 — Probe correctly classifies a known non-tool-caller.**
Probe a Sonnet-class profile that wedges (per T3) → `agentic_capable:false`,
`reason:model_returned_no_tool_call`. Probe an Opus-class model →
`agentic_capable:true`, `reason:ok`. API key never appears in response/logs.

**GATE 2 — Worker/Prime assignment is blocked on a probe fail.**
Picking a known non-tool-caller as Worker shows the blocking dialog; Cancel
keeps the previous value; "Use anyway (advanced)" writes the field + sets
`_force=true`. Picking it as Oracle shows a non-blocking warning and saves.

**GATE 3 — Runtime zero-tool-call wedge is labelled, not generic.**
With a forced non-tool-caller Worker, an iter that produces a prose reply + zero
ActionEvents emits the `not agentic-capable` marker, NOT `idle timeout`. A
genuine no-output hang still emits `idle timeout`.

**GATE 4 — Context overflow is labelled, not generic.**
An ErrorEvent carrying a `maximum context length` body classifies as
`RALPH_BLOCKED: context too long for model <model>`. A generic ErrorEvent still
classifies as `RALPH_API_OFFLINE` (regression intact). No summarization (NG1).

**GATE 5 — The reason reaches the human.**
`state.json.last_block_reason` carries the full marker; `/api/v1/ralph/status`
and the Ralph push payload include it; `/ralph-progress` shows it.

**GATE 6 — Deployed + live-verified.**
The server overlay is built into a new image tag, deployed to WSL, and the probe
endpoint is exercised LIVE against the running server with the user's JWT (one
Sonnet profile + one Opus profile), results attached to a completion report in
`docs/test-reports/`. Do NOT mark done on unit tests alone.

### GATE 6 — live-test runbook (copy-paste; for Ralph OR a human)
Prerequisites:
- **JWT** — a valid per-user JWT. On WSL: `cat /home/claude/joseph-lewis-jwt.txt`.
  If expired, sign into the GoCode/PocketHands app once to mint a fresh 30-day
  JWT (OAuth callback). NEVER echo the JWT to a shared shell / log.
- **Two profiles saved in the test user's account** (verify via
  `GET /api/v1/settings` → `llm_profiles.profiles`):
  - one Sonnet-class (expected FAIL), e.g. model `cp/claude-sonnet-4-7`;
  - one Opus-class (expected PASS), e.g. model `cp/claude-opus-4-8`.
  If absent, create them first via the normal LLM-profile PUT, or in the app.
- **Base URL:** `https://oh.jeltechsolutions.com`.

Run (substitute the saved profile NAMES, not model strings):
```bash
JWT="$(cat /home/claude/joseph-lewis-jwt.txt)"   # on WSL
BASE="https://oh.jeltechsolutions.com"

# Expect: agentic_capable=false, reason=model_returned_no_tool_call
curl -sS -X POST "$BASE/api/v1/llm-profiles/<sonnet-profile-name>/capability-probe" \
  -H "Authorization: Bearer $JWT" | jq .

# Expect: agentic_capable=true, reason=ok
curl -sS -X POST "$BASE/api/v1/llm-profiles/<opus-profile-name>/capability-probe" \
  -H "Authorization: Bearer $JWT" | jq .
```
PASS criteria: the Sonnet probe returns `agentic_capable:false` with reason
`model_returned_no_tool_call` (or `model_refused_prompt`); the Opus probe
returns `agentic_capable:true`, `reason:ok`. Confirm the JSON contains **no**
`api_key` field. Paste both JSON bodies (JWT/key redacted) into the
`docs/test-reports/` completion report.

UI-only verification (human, in the app): on the LLM Profiles screen, pick the
Sonnet profile as **Worker** → the blocking dialog appears; pick it as
**Oracle** → a non-blocking warning appears and the save proceeds.

## 7. Task tracker

- [ ] **T1** — Server: `routes/llm_capability.py` probe endpoint + key-safe
  response + `reason` enum + optional `context_window` capture. Unit tests.
- [ ] **T2** — Server: mount router in `app.py`; carry `last_block_reason`
  through `ralph_events.py` + `routes/ralph.py` + `/ralph/status`.
- [ ] **T3** — Flutter: probe call + blocking dialog on Worker/Prime tiles +
  `_force` flag + non-blocking warning on Oracle tile; populate
  `DiscoveredModel.contextWindow`. Widget tests.
- [ ] **T4** — Runner: zero-tool-call wedge detector in `oh_poll_loop`. Test.
- [ ] **T5** — Runner: context-overflow ErrorEvent classification. Test.
- [ ] **T6** — Driver: persist `last_block_reason` into `state.json`.
- [ ] **T7** — Deploy overlay → new image tag → WSL → LIVE probe verification
  (Sonnet vs Opus) → completion report in `docs/test-reports/`.

## 8. Out-of-scope follow-ups (note, don't do here)
- Auto-compaction / summarization when a long conversation balloons
  (multi-model PRD §9.7) — separate v2 PRD.
- Fixing the underlying sandbox first-turn wedge — the separate P0 PRD
  `OPENHANDS_AGENT_WEDGE_FIRST_TURN_PRD_2026-06-01.md`.
- A periodic re-probe of saved profiles (models regress over time).
