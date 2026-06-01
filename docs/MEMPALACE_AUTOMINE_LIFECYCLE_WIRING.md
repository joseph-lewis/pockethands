---
tags: [project-doc, openhandapp, mempalace, mining, isolation, lifecycle, knowledge-health]
date: 2026-06-01
status: implemented (overlay landed; live WSL deploy deferred to human)
---

# MemPalace Per-User Auto-Mining — Lifecycle Wiring

> **Source PRD**: `docs/POCKETHANDS_MEMPALACE_AUTOMINE_LIFECYCLE_WIRING_PRD_2026-05-31.md`
> (mirrored as `.ralph/prd.md` for the Ralph loop). Tracker: AC-1…AC-8, T-1…T-10.
> **Deploy runbook**: `docs/MEMPALACE_AUTOMINE_DEPLOY.md` (PRD §5, verbatim).
> **Post-deploy verification**: `docs/MEMPALACE_AUTOMINE_POSTDEPLOY_VERIFICATION.md`.
>
> This document is the architecture/decision summary required by T-10. It captures
> **what was intended**, the **orphaned-trigger root cause**, the **lifespan fix**,
> and **how per-user isolation is preserved**. It is a narrative companion to the
> code docstrings in `per_user_mining_loop.py` and `per_user_mining.py` — those
> remain the authoritative line-level reference.

---

## 1. The problem (in Joseph's words)

Joseph noticed his MemPalace knowledge store had not been mined in **120+ hours**
(the Knowledge Store Health card showed it very stale — earlier QA saw ~204.5h /
8 days). He barely uses the app, so he expected it to **mine in the off-time** —
when his session is idle — and wanted this to hold **for every user, in their own
Docker-isolated area, mining all the time periodically**, with **no Mac
dependency**.

## 2. Root cause — the orphaned trigger

The server-side, strictly-per-user mine **trigger** was built, unit-tested (16
isolation pytests), and committed back in Ralph iter-061 (`ba18f0b`) — but it was
the "smallest correct increment" the prior PRD authorised, and its **lifecycle
wiring was explicitly deferred to deploy and never landed**.

The three trigger functions live in the overlay at
`.pockethands-patches/v0/openhands/server/mcp_catalog/per_user_mining.py`:

- `mine_user_now(user_safe_id)` / `mine_on_session_end(user_safe_id)` — `docker
  exec` into THAT user's MemPalace container and run the mine command.
- `should_mine_on_idle(age_hours, session_active, …)` — the pure gate: mine only
  when the store is **stale** AND **no session is active**.

A repo-wide search for `per_user_mining` / `mine_user_now` / `mine_on_session_end`
/ `should_mine_on_idle` returned **only two files**: the module itself and its
test file. **No production importer existed.** No scheduler, no FastAPI lifespan,
no conversation-end hook ever called them. In production they were **orphaned
dead code** — so nothing ever mined.

### 2.1 — Why the wiring silently did nothing (the bug class)

`app.py` is constructed with a custom `lifespan=`. Under Starlette/FastAPI, when a
custom `lifespan=` is supplied, **`on_event` handlers are silently never invoked**.
The reconciler hit this exact bug class earlier and was fixed by mounting its loop
as a **real lifespan** (`_per_user_reconciler_lifespan`, `app.py:67–102`). The
mining trigger had no lifespan sibling at all — so even a flag-gated `on_event`
call would have been a dead no-op. The fix is the same pattern.

### 2.2 — The dead Mac launchd job (secondary, out of scope)

The legacy Mac job `com.bigsms.mempalace-mine` aborted every night since
2026-05-16 with `SKIP: mempalace.mcp_server is running … Refusing to mine —
concurrent writers corrupt the palace.` The lock is correct, but Cursor is
essentially always running, so the schedule was permanently useless. The per-user
container redesign (one MCP process per user, each owning its own `/data` volume)
was meant to dissolve that lock. **This work does not revive the Mac job — it is
dead by design** (PRD §0 rule 6, §1.3).

## 3. The fix — a real `_per_user_mining_lifespan`

Two overlay files, modelled byte-for-byte on the reconciler:

### 3.1 — `app.py` lifespan wiring (`app.py:105–144`)

A sibling of `_per_user_reconciler_lifespan`, gated on a **NEW** kill-switch env
`OH_MEMPALACE_AUTOMINE_ENABLED` (default `'0'` in code):

```python
if os.getenv('OH_MEMPALACE_AUTOMINE_ENABLED', '0') == '1':
    import asyncio
    from openhands.server.mcp_catalog.per_user_mining_loop import (
        DEFAULT_MINE_INTERVAL_SECONDS, _mining_loop,
    )

    @contextlib.asynccontextmanager
    async def _per_user_mining_lifespan(app):
        task = asyncio.create_task(
            _mining_loop(interval_seconds=DEFAULT_MINE_INTERVAL_SECONDS),
            name='oh-per-user-mempalace-automine',
        )
        logger.info('per-user mempalace auto-mine task spawned (name=%s)', task.get_name())
        try:
            yield
        finally:
            task.cancel()
            with contextlib.suppress(asyncio.CancelledError):
                await task
            logger.info('per-user mempalace auto-mine task cancelled')

    lifespans.append(_per_user_mining_lifespan)
```

**Dark by default**: when the flag is off the `if` block does not execute — no
asyncio task is created, nothing is appended to `lifespans`, **zero behaviour
change** until the deploy flips the flag to `'1'` (AC-2).

### 3.2 — `per_user_mining_loop.py` (the periodic driver)

Kept in its own module (not inlined in `app.py`) so it stays unit-testable
without importing the whole FastAPI app — mirroring how the reconciler's loop
lives in `background_reconciler.py`. Responsibilities:

| Function | Role |
|---|---|
| `_enumerate_user_safe_ids(settings_dir=None)` | Provisioned users, via the **same** `per_user_desired_state._load_settings_dir` the reconciler reads (handles flat `<user>.json` and nested `<user>/settings.json`). Each id re-validated with `_validated_safe_id`; non-conforming skipped; de-duplicated, order preserved. |
| `_user_palace_age_hours(user_safe_id)` | This user's freshness in hours, via the **same** `knowledge_health.router._gather_mempalace` the health card uses (per-user palace resolved through `OH_MEMPALACE_PER_USER_PALACE_TEMPLATE`). Read-only; never opens the store for writing. Returns `None` on unknown/error (no-raise). |
| `_user_session_active(user_safe_id)` | Best-effort "mid-session" signal. Documented **fallback** (always `False`) — see §4. |
| `_mining_tick(settings_dir=None)` | ONE idle-mine pass over all users. Per-user `try/except` + an enumeration-level `try/except` so it **never raises** to any caller. Calls `mine_user_now` only for stale+idle users. |
| `_mining_loop(interval_seconds, settings_dir=None)` | `while True: tick; sleep(interval)`. Tick runs via `asyncio.to_thread` (blocking docker/mtime I/O). All non-cancellation exceptions logged-and-swallowed; `CancelledError` propagates for clean shutdown. Per-tick info-level heartbeat. |

**Interval**: `DEFAULT_MINE_INTERVAL_SECONDS` reads `OH_MEMPALACE_MINE_INTERVAL_SECONDS`
(default 3600s). Non-numeric / non-positive / non-finite (inf/nan) values fall
back to 3600s so a bad env can never busy-spin or silently freeze the loop after
one tick.

**Staleness threshold**: reuses `_DEFAULT_STALE_AFTER_HOURS` from
`per_user_mining.py` — not redefined (single source of truth).

## 4. The "active session" heuristic (AC-4 / PRD §3.3)

The overlay exposes **no cheap per-user "session active" signal** at app-server
scope, so `_user_session_active` uses the documented **fallback** (§3.3 option 2):
it returns `False` (always eligible when stale) and relies on **in-container
lock-safety**. `mempalace mine` refuses to run while the MCP server is writing the
same palace (concurrent SQLite writers corrupt the store), and the exact
in-container invocation is overridable via `OH_MEMPALACE_MINE_COMMAND`. So even the
fallback **cannot corrupt the store** — at worst a tick is a no-op SKIP inside the
container. Joseph's box is "barely used" (idle is the common case), so this is
correct for v1. `_user_session_active` is kept as a named seam so a cheap per-user
probe can replace it later **without touching the loop's isolation contract**.

## 5. Per-user isolation (AC-6 — the non-negotiable invariant)

The loop **NEVER** constructs a container or volume name itself, and **NEVER**
runs a batch/global docker command. It only ever passes ONE validated
`user_safe_id` at a time to `mine_user_now`, which owns:

- the **injective** container name `oh-mcp-mempalace-<user_safe_id>`,
- the `SAFE_ID_RE` argv-injection / path-traversal guard,
- an anchored existence probe (`name=^<container>$`) before any `docker exec`.

`<user_safe_id>` = JWT `sub` (`github:42229769`) with `:` → `-`
(`github-42229769`). The colon form is **rejected** by `_validated_safe_id` by
design — the loop does not re-derive or normalise identity at a fresh call site
(PRD §0 rule 2).

Because enumeration reuses the reconciler's settings source, the **mined user-set
can never drift from the provisioned user-set**. A two-user settings dir produces
**exactly two** separate per-user mine calls, one per container, never a
cross-call — this is asserted by the isolation regression test in
`test_per_user_mining_loop.py` (AC-6). Mining for user A can therefore never reach
user B's container or named volume, by construction.

## 6. Session-end hook — `[DEFERRED — upstream hook not in overlay]` (AC-5 / T-3)

AC-5 asked, best-effort, to also fire `mine_on_session_end` on a
conversation-lifecycle terminal/idle transition. Both overlay-reachable candidates
were rejected for **substantive** reasons (not mere reachability):

1. **`event_callback._maybe_fire_push_hook`** canonicalises agent
   execution-status to `finished`/`error`/`awaiting_input` — **per-agent-turn**
   states that fire many times per conversation **while the session is still
   active**. Wiring a mine there would (a) fire on every turn (heavy churn,
   defeating the idle gate), (b) block event processing on a synchronous ≤900s
   `docker exec`, and (c) only has the **raw** user id (`github:42229769`), which
   the trigger rejects.
2. **Sandbox pause / hibernation** (`docker_sandbox_service`) governs the user's
   **runtime/agent sandbox** container, NOT the separate MemPalace MCP container,
   and a sandbox pause is not a per-conversation terminal signal meaning "mine
   this palace now". It is also isolation-critical lifecycle code that a
   best-effort feature must not perturb.

Per AC-5, the periodic idle loop (AC-1) alone satisfies Joseph's "mine in the
off-time" ask, so the session-end hook is deferred. When the upstream conversation
service exposes a real terminal hook at WSL build time, wire
`mine_on_session_end(user_safe_id)` there (fire-and-forget so the mine never
blocks teardown) — the documented "DEPLOY FOLLOW-UP" in `per_user_mining.py`.

## 7. Deploy & verification (AC-8)

- **Env keys** (`server/scripts/apply_knowledge_health_env.sh`, §5.1 — landed in
  overlay): `OH_MEMPALACE_AUTOMINE_ENABLED=1`,
  `OH_MEMPALACE_MINE_INTERVAL_SECONDS=3600`, plus commented optional
  `OH_MEMPALACE_MINE_COMMAND` / `OH_MEMPALACE_STALE_AFTER_HOURS` overrides.
- **Rebuild + restart**: per `POCKETHANDS_DEPLOY_RUNBOOK.md` §2.5 (rsync overlay →
  image tag bump → restart). Captured verbatim in `MEMPALACE_AUTOMINE_DEPLOY.md`.
- **Verify live**: `journalctl` shows `per-user mempalace auto-mine task spawned`;
  the per-user container log shows a mine run after one interval; the Knowledge
  Store Health card drops from 120h+ to fresh. Full checklist in
  `MEMPALACE_AUTOMINE_POSTDEPLOY_VERIFICATION.md`.
- **Status**: code + tests + env-script landed in the overlay; the live WSL
  rebuild was left `[DEFERRED — needs human deploy]` (see the deploy doc's
  decision note).

## 8. What is explicitly out of scope

- Reviving / fixing the Mac launchd job (dead by design).
- The stale-build "Mac/launchd copy" UI string (already fixed in repo; resolves on
  a fresh `flutter build`).
- Any change to `mempalace.yml` per-user container/volume schema.
- The Obsidian index-refresh arm (rides the same session-end callback at deploy
  time; not required for the periodic MemPalace mine).
- The multi-user empirical gate (needs a 2nd allow-listed GitHub account =
  human-only); the isolation **regression test** is in scope, the live
  two-account proof is not.

## 9. File map

| File | Role |
|---|---|
| `.pockethands-patches/v0/openhands/app_server/app.py` (§105–144) | Mounts `_per_user_mining_lifespan`, gated on `OH_MEMPALACE_AUTOMINE_ENABLED`. |
| `.pockethands-patches/v0/openhands/server/mcp_catalog/per_user_mining_loop.py` | The periodic driver (enumeration, age, session, tick, loop). |
| `.pockethands-patches/v0/openhands/server/mcp_catalog/per_user_mining.py` | The pre-existing per-user trigger + idle gate (isolation-critical; imported, never edited). |
| `.pockethands-patches/v0/tests/mcp_catalog/test_per_user_mining_loop.py` | Loop tests: enumeration, gate truth table, isolation regression, no-raise, cancellation. |
| `.pockethands-patches/v0/tests/mcp_catalog/test_per_user_mining.py` | Pre-existing trigger tests (regression guard). |
| `.pockethands-patches/v0/server/scripts/apply_knowledge_health_env.sh` | Adds the `OH_MEMPALACE_AUTOMINE_*` env keys for deploy. |
