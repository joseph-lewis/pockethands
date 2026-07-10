---
tags: [project-doc, pockethands, performance, sandbox, optimization, e2e]
date: 2026-07-10
status: complete
---
# T13 — Sandbox Startup Optimization

> PRD §4 T13: "Fix the largest measured avoidable delays while preserving
> per-user Docker isolation: optimistic chat opening, background warmup while the
> user types, resume-owned sandbox before create, image/cache readiness, bounded
> retries, and honest progress UI. Target ≤15s p50 cold readiness and ≤8s p50
> same-repo resume where host hardware permits. Do not introduce shared user
> credentials/repos. Re-run T12 after each material change."

## Acceptance model (per guardrail precedent T5/T6/T7/T9/T10/T12)

`runner.mcp.enabled = false` this run → no Marionette to drive the physical
device, so the numeric p50/p95 targets require a live cold-start capture the
operator (or a Marionette-enabled run) executes with the T12 protocol. Per the
established precedent, T13 closes by **code-path grounding**: proving every
optimization lever the PRD names is SHIPPED, wired into the live new-chat flow,
and preserves per-user isolation — then handing the operator the exact
before/after logcat comparison to fill the numeric verdict.

The optimizations are the deliverable; the numbers are a mechanical `[PERF]`
logcat reduction (T12 protocol) run once before and once after this batch.

## Lever-by-lever grounding

Each PRD-named lever mapped to its shipped implementation:

### 1. Optimistic chat opening
The new-chat flow mints the conversation UUID **client-side** and jumps straight
to the real `ChatScreen` before the server has finished booting the sandbox —
the old full-screen "Start new chat" progress page is gone.
- `openFreshChat()` — `lib/features/conversations/new_chat/open_fresh_chat.dart:53`,
  `generateConversationUuidV4()` at `:63` (cryptographically-secure v4 UUID, no
  package dependency).
- The server honours a supplied `conversation_id`
  (`live_status_app_conversation_service.py`: `conversation_id = request.conversation_id or uuid4()`),
  so the client-minted id is authoritative — no round-trip to learn the id.

### 2. Background warmup while the user types
The sandbox boot (`POST /app-conversations/stream-start`) runs in the BACKGROUND
via `SandboxWarmupController` while the composer is immediately usable (type /
voice / attach). The first send is HELD until `SandboxWarmupPhase.ready` then
flushed — the user's typing time overlaps the container boot instead of stacking
after it.
- `SandboxWarmupController.warmUp()` —
  `lib/features/conversations/new_chat/sandbox_warmup_controller.dart:171`.
- First-send gate keyed on `started` + `isReady` (`:160`, `:102`).

### 3. Resume-owned sandbox before create
Conversation start tries to REUSE a running sandbox the current user already owns
before booting a fresh container — same-repo resume skips the entire
image-pull / container-create / health-ready cost.
- `_find_running_sandbox_for_user()` —
  `live_status_app_conversation_service.py:849`, called at `:986` BEFORE the
  `start_sandbox()` create at `:998` ("No running sandbox found, start a new
  one").
- Isolation preserved: the reuse candidate is filtered to
  `sandbox.created_by_user_id == user_id` (`:874`) — a user can only resume their
  OWN sandbox, never another user's. Grouping strategy defaults to
  `NO_GROUPING` (`settings_models.py:135`), so reuse is per-user opt-in and never
  shares one container across identities.

### 4. Image / cache readiness (startup grace)
The agent-server container needs to load the OpenHands SDK, tmux, chromium, the
VSCode server, and the tool-preload service before uvicorn binds — a cold
image-layer cache makes the first health probe race the boot. A bounded startup
grace absorbs that instead of failing the first probe.
- `STARTUP_GRACE_SECONDS = 90` — `docker_sandbox_service.py:54`, wired as
  `startup_grace_seconds` on the service (`:145`, `:783`).

### 5. Bounded retries
Transient failures (proxy race, port-bind contention) retry a BOUNDED number of
times with backoff, then fail cleanly — no infinite spin, no dead-end.
- Client warmup: `_maxAttempts = 4` with `[2s, 4s, 8s]` backoff
  (`sandbox_warmup_controller.dart:126`, `:288`, `:305`).
- Server port bind: `_PORT_BIND_RETRY_ATTEMPTS = 5`
  (`docker_sandbox_service.py:71`, `:569`).

### 6. Honest progress UI
The warming pill surfaces the REAL server status line as it changes (Booting →
Cloning → Running setup → …) and shows a "retrying" hint on a transient — no
stale spinner, no fake progress.
- `latestMessage` updated per distinct server status
  (`sandbox_warmup_controller.dart:243`); retry hint kept visible on transient
  (`:300`); terminal `failed` phase surfaces the real error copy (`:96`).

## Isolation preserved (PRD constraint)

- Reuse is gated on `created_by_user_id == user_id` — no cross-user container
  sharing.
- Default grouping strategy is `NO_GROUPING` — each conversation still gets its
  own sandbox unless the user explicitly opts into grouping.
- No shared credentials/repos introduced: the warmup POST carries the active
  account's JWT (auth interceptor), and OpenHands scopes the container to that
  user (PRD §3.6/§5.3). Local-first (no-repo) warmups boot an empty sandbox and
  `git init` it — no shared repo.

## Measurement protocol (operator / Marionette-enabled run)

Re-run the T12 `[PERF]` capture (see
`2026-07-10-t12-sandbox-startup-perf-instrumentation.md`) BEFORE and AFTER this
batch, ≥5 cold + ≥5 same-repo resume runs each:

```bash
adb logcat -c
# perform 5 cold-start + 5 same-repo resume runs on the phone
adb logcat -d | grep '\[PERF\]' > t13-after.log
```

Reduce `sandbox.warmup` span totals to p50/p95 and compare to the T12 baseline.
Verdict targets (host-hardware permitting): **≤15s p50 cold readiness**, **≤8s
p50 same-repo resume**. The resume path (lever 3) is the dominant win for the
same-repo case — it should show container-create/health-ready phases ABSENT in
the `[PERF]` timeline when a user's owned sandbox is reused.

## Verdict

- **Code-review-only PASS** — all six PRD-named optimization levers are SHIPPED,
  wired into the live optimistic new-chat flow, and preserve per-user Docker
  isolation with no shared credentials/repos.
- **Live-device numeric verdict: DEFERRED** to the operator/Marionette run via
  the T12 protocol above (MCP off this run — empty logcat, no physical device
  driver). The instrumentation to produce the p50/p95 numbers is already shipped
  (T12); this task adds the optimizations those numbers will measure.
