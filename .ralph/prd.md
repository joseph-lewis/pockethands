---
tags: [project-doc, openhandapp, mempalace, mining, isolation, lifecycle, knowledge-health, prd]
date: 2026-05-31
status: planned
---

# PocketHands — Wire MemPalace Per-User Auto-Mining (Lifecycle + Idle) (PRD)

> **Status**: Drafted 2026-05-31 by Claude/Cursor for an autonomous Ralph loop.
>
> **Author intent (verbatim spirit)**: Joseph noticed his MemPalace store had not
> been mined in **120+ hours** (the Knowledge Store Health card shows it as very
> stale — earlier QA observed ~204.5h / 8 days). He barely uses the app, so he
> expected it to **mine in the off-time** — i.e. when his session is idle — and
> he wants this to be true **for every user, in their own Docker-isolated area,
> mining all the time periodically**, with **no Mac dependency**. His exact words:
> *"the mempalace still hasn't mined in like over 120 hours… do an investigation
> why it hasn't touched my account docker isolated area? I barely use it, it
> should be mining in the offtime right? mempalace needs to be available to all
> users isolated and mining all the time periodically?"*
>
> **Investigation result (2026-05-31, see §1)**: The server-side, strictly-per-user
> mining trigger was **built, unit-tested (16 isolation pytests), and committed**
> in Ralph iter-061 (`ba18f0b`) — but it was the "smallest correct increment" the
> prior PRD authorised, and its **lifecycle wiring was explicitly deferred to
> deploy and never landed**. The three trigger functions (`mine_user_now`,
> `mine_on_session_end`, `should_mine_on_idle`) live in the overlay at
> `openhands/server/mcp_catalog/per_user_mining.py` and are **imported by nothing
> except their own test file**. No scheduler, no FastAPI lifespan, no
> conversation-end hook ever calls them. So in production they are **orphaned dead
> code** and nothing ever mines. This PRD wires them up — modelled exactly on the
> reconciler-lifespan fix that solved the identical "flag-gated `on_event` never
> fires" bug class — then rebuilds + deploys the overlay so mining runs
> periodically per user.
>
> **Master deploy runbook (authoritative for build/deploy)**:
> `/Users/bigsms/notes/openhandapp/POCKETHANDS_DEPLOY_RUNBOOK.md`.
> **Remaining-work plan (isolation audits T-A1/T-A2, multi-user gate T-D2)**:
> `/Users/bigsms/notes/openhandapp/POCKETHANDS_REMAINING_WORK_PLAN.md`.

---

## §0 — Hard rules (re-stated from AGENTS.md because they bite)

1. **Never edit backend Python on the Mac live tree.** Backend changes go ONLY
   into the overlay at `.pockethands-patches/v0/openhands/...` (the `patches/v0`
   tree the WSL build rsyncs). The overlay IS the source of truth; the WSL deploy
   applies it. The backend change in this PRD (§3) is a wiring edit to
   `openhands/app_server/app.py` plus (optionally) a tiny enumeration helper in
   `openhands/server/mcp_catalog/per_user_mining.py`. **`per_user_mining.py`'s
   existing trigger functions and isolation guards MUST NOT be weakened** — they
   are isolation-critical and already proven.
2. **Per-user isolation is non-negotiable** (rule #3). Mining for user A must
   NEVER reach user B's container or named volume. The existing trigger already
   guarantees this by construction (injective container name
   `oh-mcp-mempalace-${user_safe_id}`, `SAFE_ID_RE` argv-injection guard). The new
   periodic loop MUST iterate users one at a time and call the per-user trigger
   per user — it must NOT introduce any shared/global mine path.
3. **Never commit secrets.** No `.env`, `*.pem`, JWTs, connection strings.
4. **Commit per task.** Small commits (≤150 LOC each). Commit BEFORE any branch op
   so Ralph's stash/pop cycle can't eat work (AGENTS.md rule #5).
5. **Do NOT hand-edit `.ralph/queue.json` status fields.** Retry = new `id`, never
   reset `status` on a shipped PRD (AGENTS.md rule #6).
6. **No Mac dependency.** The whole point: mining must be a pure server-side
   per-user background job. NO launchd, NO Tailscale-back-to-Mac, NO `mempalace`
   binary on the Mac involved. The legacy Mac launchd job
   (`com.bigsms.mempalace-mine`) is dead-by-design (permanent SKIP lock) and is
   NOT part of this architecture. Do not revive it.
7. **Full testing IS in scope. Production deploy is OPTIONAL/deferred-to-human.**
   Ralph MUST land the wiring + unit tests green in the overlay and document the
   exact rebuild/deploy commands (§5). The actual WSL rebuild+deploy may be run by
   Ralph **only if** the deploy preconditions in §5 are met unattended; otherwise
   it is left as a clearly-scoped `[DEFERRED — needs human deploy]` follow-up. The
   wiring itself (the thing currently missing) is the mandatory deliverable.

---

## §0.1 — Working directories & key paths

**Mac repo (where Ralph works — overlay only, never the live server tree):**

- Repo root: `/Users/bigsms/src/Projects/OpenHandApp`
- Overlay root: `.pockethands-patches/v0/`
- **Orphaned trigger (the smoking gun — DO NOT rewrite, only IMPORT it):**
  `.pockethands-patches/v0/openhands/server/mcp_catalog/per_user_mining.py`
- **Where the call-site is MISSING (the file to edit):**
  `.pockethands-patches/v0/openhands/app_server/app.py`
- **Pattern to copy (reconciler lifespan — identical bug class, already fixed):**
  same `app.py`, the `_per_user_reconciler_lifespan` block (~lines 67–102)
- **Per-user enumeration source (same one the reconciler uses):**
  `openhands/server/mcp_catalog/background_reconciler.py` →
  `_resolve_settings_dir()` (per-user `*.json` settings files)
- **Per-user palace age / health resolution (for the staleness gate):**
  `openhands/server/knowledge_health/router.py` (per-user palace path via
  `OH_MEMPALACE_PER_USER_PALACE_TEMPLATE` with `{user_safe_id}`)
- **Catalog (per-user container/volume design — read-only context):**
  `pockethands/mcp-catalog/mempalace.yml`
- **Deploy env script (currently does NOT wire mining — §5 adds the enable flag):**
  `.pockethands-patches/v0/server/scripts/apply_knowledge_health_env.sh`
- **Tests to add to:**
  `.pockethands-patches/v0/tests/mcp_catalog/test_per_user_mining.py` (existing)
  + a new lifespan/loop test file.

**WSL server (deploy target — Ralph touches only via the runbook's build flow):**

- Public URL: `https://oh.jeltechsolutions.com`
- Per-user MemPalace container: `oh-mcp-mempalace-<user_safe_id>`
- Per-user MemPalace volume: `oh-mcp-mempalace-<user_safe_id>-data` (mounted `/data`)

---

## §1 — Root-cause investigation (verbatim findings, 2026-05-31)

This section is the evidence trail. Ralph should treat it as the authoritative
diagnosis and NOT re-litigate it — go straight to the fix in §2/§3.

### 1.1 — Primary cause: the trigger is orphaned (built, never wired)

Ralph iter-061 (`ba18f0b`) shipped exactly the "smallest correct increment" the
prior PRD T-9 authorised:

> `ralph(iter-061): T-9 Auto-mine MemPalace per-user — overlay mine trigger
> (per-user docker exec, injective container, argv-injection guard, no-raise) +
> idle gate + 16 isolation pytests; **lifecycle wiring deferred to deploy**`

The module's own docstring marks the call-sites as a deploy follow-up
(`per_user_mining.py:32-40`):

```
DEPLOY FOLLOW-UP (not wired here — needs the upstream conversation service /
app lifespan, reachable only at WSL build time, exactly like the T-8 fold):
  (a) call mine_on_session_end(user_safe_id) where a conversation transitions
      to a terminal/idle state;
  (b) schedule a lightweight periodic job that, per user, calls
      mine_user_now iff should_mine_on_idle(...) returns True.
```

A repo-wide search for `per_user_mining` / `mine_on_session_end` /
`mine_user_now` / `should_mine_on_idle` returns **only two files**: the module
itself and its test file. **No production importer exists.** The functions are
dead code in the running server.

### 1.2 — The exact missing call-site (and the pattern that fixes it)

`app.py` already mounts a **real FastAPI lifespan** for the per-user reconciler
(`app.py:67-102`), gated on `OH_PER_USER_RECONCILER_ENABLED`:

```python
if os.getenv('OH_PER_USER_RECONCILER_ENABLED', '0') == '1':
    import asyncio
    from openhands.server.mcp_catalog.background_reconciler import (...)

    @contextlib.asynccontextmanager
    async def _per_user_reconciler_lifespan(app):
        task = asyncio.create_task(_reconciler_loop(...), name='oh-per-user-reconciler')
        setattr(app.state, _RECONCILER_TASK_KEY, task)
        try:
            yield
        finally:
            task.cancel()
            ...
    lifespans.append(_per_user_reconciler_lifespan)
```

The comment above it (`app.py:60-66`) documents the **exact bug class** we are
fixing again: *"FastAPI silently NEVER invokes on_event handlers when a custom
`lifespan=` is passed … so the flag-gated calls … are a dead no-op and the loop
never spawned. Mount the loop as a REAL lifespan instead."*

**The missing piece:** there is **no `_per_user_mining_lifespan`** sibling. We add
one, modelled byte-for-byte on the reconciler lifespan.

### 1.3 — Secondary (legacy) cause: the dead Mac launchd job

`docs/KNOWLEDGE_HEALTH_EMULATOR_VERIFICATION.md:34` records that the old Mac job
`com.bigsms.mempalace-mine` has **aborted every night since 2026-05-16** with
`SKIP: mempalace.mcp_server is running … Refusing to mine — concurrent writers
corrupt the palace.` The defensive lock is correct, but Cursor is essentially
always running, so the schedule was permanently useless. The per-user-container
redesign (one MCP process per user, each owning its own `/data` volume) was
specifically meant to dissolve that lock. **This PRD does not revive the Mac
job — it is dead by design.** (See §0 rule 6.)

### 1.4 — Per-user isolation is already correct (do not change it)

- Data: per-user Docker named volume `oh-mcp-mempalace-${user_safe_id}-data`
  mounted at `/data` inside per-user container `oh-mcp-mempalace-${user_safe_id}`
  (`mempalace.yml:50-53`). One SQLite store per user, never shared.
- `<user_safe_id>` = JWT `sub` (`github:42229769`) with `:` → `-`
  (`github-42229769`), validated by `SAFE_ID_RE` (path-traversal-safe,
  argv-injection-safe).
- `mine_user_now` validates the id, resolves the **injective** container name,
  probes with anchored filter `name=^<container>$`, then `docker exec`s into THAT
  container only. 16 isolation pytests prove A-can-never-reach-B.

The architecture is isolation-correct; the only problem is that the trigger is
never invoked.

### 1.5 — The "Mac/launchd copy still on screen" complaint is a stale build

The earlier QA sighting of "check Mac launchd job" copy was an **iter-034 debug
build**. The current repo `knowledge_health_strings.dart:34-37` already says *"It
refreshes automatically after your next session — no action needed."* The only
remaining `Mac`/`launchd` references in the tree are code comments + the
`macTailscaleProbe` enum identifier, none rendered. **This resolves on a fresh
`flutter build`; it is NOT a code defect and is OUT OF SCOPE here** (tracked
separately). Mentioned only so Ralph does not chase it.

---

## §2 — What "done" means (acceptance criteria)

The PRD is DONE when ALL of these are true (each maps to a tracker checkbox):

- [ ] **AC-1 — Periodic idle mine wired.** `app.py` mounts a real
  `_per_user_mining_lifespan` (a sibling of the reconciler lifespan) that runs a
  background loop: every `OH_MEMPALACE_MINE_INTERVAL_SECONDS` (default e.g.
  3600s), it enumerates provisioned users (same `*.json` settings dir the
  reconciler uses), and for EACH user calls `mine_user_now(user_safe_id)` **iff**
  `should_mine_on_idle(age_hours=<that user's palace age>, session_active=<that
  user's session state>)` returns `True`. One user at a time, per-user trigger
  only. NEVER raises out of the loop (mirrors the reconciler's no-raise contract).
- [ ] **AC-2 — Flag-gated + default-safe.** The lifespan is gated on a NEW
  kill-switch env `OH_MEMPALACE_AUTOMINE_ENABLED` (default `'0'` in code so it is
  inert until the deploy sets `'1'`, exactly like the reconciler flag). When the
  flag is off, zero background task is spawned and there is zero behaviour change.
- [ ] **AC-3 — Staleness source.** The loop derives each user's `age_hours` from
  the SAME per-user palace freshness the Knowledge Health endpoint reports (reuse
  the existing per-user palace path resolution; do NOT invent a second source of
  truth). If freshness is unknown for an idle user, `should_mine_on_idle` already
  treats `None` as "safe to refresh" — that is acceptable.
- [ ] **AC-4 — Session-active skip is honoured.** A user with an active session
  is skipped this tick (no churn, no concurrent-writer corruption). Define
  "active session" via the simplest server-side signal available (§3.3); if no
  cheap signal exists, document the chosen heuristic and default to the safe side.
- [ ] **AC-5 — Session-end hook (best-effort, in scope if reachable).** If the
  conversation-lifecycle terminal/idle transition is reachable from the overlay,
  wire `mine_on_session_end(user_safe_id)` there. If it is NOT cleanly reachable
  without touching upstream files outside the overlay, the periodic idle loop
  (AC-1) is sufficient to satisfy Joseph's "mine in the off-time" requirement;
  mark the session-end hook `[DEFERRED — upstream hook not in overlay]` with a
  one-line note. **Do not block the PRD on AC-5.**
- [ ] **AC-6 — Isolation preserved.** No new shared/global mine path. The new
  loop only ever calls the existing per-user trigger with one validated
  `user_safe_id` at a time. Add a regression test asserting that a two-user
  settings dir produces exactly two separate per-user mine calls (one per
  container) and never a cross-call.
- [ ] **AC-7 — Tests green.** All existing `test_per_user_mining.py` tests still
  pass; new tests for the loop/lifespan pass (enumeration, gate honoured,
  no-raise on docker-down, isolation regression). `flutter analyze` unaffected.
- [ ] **AC-8 — Deploy documented (+ executed if preconditions met).** §5's
  rebuild+deploy steps are documented verbatim and the `OH_MEMPALACE_AUTOMINE_*`
  env keys are added to `apply_knowledge_health_env.sh`. The actual WSL deploy is
  run only under the §5 unattended preconditions; otherwise left as
  `[DEFERRED — needs human deploy]`.

---

## §3 — Implementation plan (overlay-only backend)

> Reminder (§0 rule 1): edit ONLY under `.pockethands-patches/v0/`. Never the
> live server tree. Keep `per_user_mining.py`'s isolation guards intact.

### §3.1 — Add the mining lifespan to `app.py` (the core fix — AC-1, AC-2)

In `.pockethands-patches/v0/openhands/app_server/app.py`, **directly after** the
existing `_per_user_reconciler_lifespan` block, add a sibling gated on a new
env flag. Model it byte-for-byte on the reconciler lifespan so the
isolation/no-raise/cancellation semantics match:

```python
if os.getenv('OH_MEMPALACE_AUTOMINE_ENABLED', '0') == '1':
    import asyncio

    from openhands.server.mcp_catalog.per_user_mining_loop import (
        _mining_loop,
        DEFAULT_MINE_INTERVAL_SECONDS,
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

**Why a new `per_user_mining_loop.py` module rather than inlining in app.py:**
keeps `app.py` thin (matches the reconciler, whose loop lives in
`background_reconciler.py`) and makes the loop unit-testable without importing
the whole FastAPI app. Place it at
`.pockethands-patches/v0/openhands/server/mcp_catalog/per_user_mining_loop.py`.

### §3.2 — The loop module (AC-1, AC-3, AC-4, AC-6, no-raise)

`per_user_mining_loop.py` responsibilities (keep it small, ≤150 LOC):

1. `_enumerate_user_safe_ids()` — reuse the reconciler's settings-dir resolver
   (`background_reconciler._resolve_settings_dir()`), list `*.json` files, map
   each stem → `user_safe_id`. This is the SAME provisioned-user set the
   reconciler iterates, so mining and provisioning never diverge. Validate each
   id (skip non-conforming — defence in depth; the trigger re-validates anyway).
2. `_user_palace_age_hours(user_safe_id)` — resolve THIS user's palace freshness
   via the same per-user path the Knowledge Health endpoint uses
   (`OH_MEMPALACE_PER_USER_PALACE_TEMPLATE` with `{user_safe_id}`); return
   `age_hours: float | None` (None when unknown). Do NOT open the SQLite store
   for writing — read mtime / a freshness marker only.
3. `_user_session_active(user_safe_id)` — best-effort cheap signal of an active
   session/sandbox for the user (see §3.3). Returns bool.
4. `_mining_tick()` — for each enumerated user: compute `age_hours` +
   `session_active`; if `should_mine_on_idle(age_hours=…, session_active=…)` →
   call `mine_on_session_end(user_safe_id)` (the per-user trigger; it
   `docker exec`s into that user's container only). Log the `MineResult`. Wrap
   each user in try/except so one user's failure never aborts the tick or leaks
   into another user.
5. `_mining_loop(interval_seconds)` — `while True: await _mining_tick();
   await asyncio.sleep(interval_seconds)`, with `asyncio.CancelledError`
   propagated for clean shutdown and all other exceptions logged-and-swallowed.
   Define `DEFAULT_MINE_INTERVAL_SECONDS` (read `OH_MEMPALACE_MINE_INTERVAL_SECONDS`,
   default 3600). Reuse `_DEFAULT_STALE_AFTER_HOURS` from `per_user_mining.py`
   (do not redefine).

**Isolation invariant (AC-6):** the loop NEVER constructs a container/volume name
itself — it only passes a validated `user_safe_id` to the existing trigger, which
owns the injective naming. One user per call. No batch/global docker command.

### §3.3 — "Active session" heuristic (AC-4)

Pick the cheapest correct signal, in this preference order, and document which
one was chosen in the module docstring:

1. **Preferred**: a running per-user runtime/sandbox container or an
   in-progress conversation for that user (whatever the app server already tracks
   cheaply server-side).
2. **Fallback**: if no cheap per-user "is-active" signal exists in the overlay,
   treat `session_active=False` (always eligible when stale) BUT rely on the
   in-container lock-safety: `per_user_mining.py` documents that `mempalace mine`
   refuses to run while the MCP server is writing the same palace, and the
   in-container invocation is configurable via `OH_MEMPALACE_MINE_COMMAND` so the
   deploy can point it at a lock-aware invocation. So even the fallback cannot
   corrupt the store — at worst a tick is a no-op SKIP inside the container.
   **This fallback is acceptable for v1** since Joseph's machine is "barely used"
   (idle is the common case).

Document the chosen heuristic; do not over-engineer.

### §3.4 — Do NOT touch

- `per_user_mining.py`'s trigger/guard functions (import them, don't edit).
- `mempalace.yml` schema (per-user design is already correct).
- Flutter Dart (no client change; the health card already reads per-user
  freshness and will go green once mining runs).
- The Mac launchd job (dead by design — §0 rule 6).

---

## §4 — Tests (AC-6, AC-7)

Add to `.pockethands-patches/v0/tests/mcp_catalog/`:

- `test_per_user_mining_loop.py` (new):
  - **Enumeration**: a temp settings dir with two `*.json` files → exactly two
    distinct `user_safe_id`s enumerated; malformed/non-conforming stems skipped.
  - **Gate honoured**: stale + idle → mine called; fresh → not called;
    session-active → not called (parametrise the `should_mine_on_idle` truth table).
  - **Isolation regression (AC-6)**: two-user dir → the (mocked) trigger is
    invoked exactly once per user with that user's id, never with the other's;
    assert no call constructs a shared/cross container name.
  - **No-raise**: docker-runner raising / docker-down / mine-failed → tick logs a
    `MineResult` and the loop continues; `_mining_tick` never propagates.
  - **Cancellation**: `_mining_loop` task cancels cleanly on `CancelledError`.
- Existing `test_per_user_mining.py` — MUST stay green (regression guard).

Run (WSL build context, per runbook):
`pytest tests/mcp_catalog/test_per_user_mining*.py`. On the Mac, at minimum run
the pure-function units (`should_mine_on_idle`, enumeration helper). `flutter
analyze` must remain clean (no Dart changes).

---

## §5 — Deploy (AC-8) — rebuild overlay + enable the flag

> Authoritative build/deploy flow: `POCKETHANDS_DEPLOY_RUNBOOK.md` §2.5
> (overlay rebuild). This section is the mining-specific delta.

### §5.1 — Add the enable + tuning env keys

In `.pockethands-patches/v0/server/scripts/apply_knowledge_health_env.sh`, append
(idempotently, same style as the existing 4 health keys):

```bash
OH_MEMPALACE_AUTOMINE_ENABLED=1
OH_MEMPALACE_MINE_INTERVAL_SECONDS=3600
# OH_MEMPALACE_MINE_COMMAND=...        # optional: lock-aware in-container invocation
# OH_MEMPALACE_STALE_AFTER_HOURS=...   # optional override of the staleness gate
```

### §5.2 — Rebuild + restart (per runbook §2.5)

Use the runbook's exact overlay rebuild command (rsync overlay → image tag bump →
restart the app server so the new lifespan mounts and the env flag is read). Do
NOT improvise docker build args.

### §5.3 — Verify mining is live (read-only host diagnostics)

- `journalctl_tail` → expect `per-user mempalace auto-mine task spawned`.
- `docker_logs_oh_mcp_mempalace_<safe_id>` → expect a mine run after one interval.
- Knowledge Store Health card in the app → MemPalace age drops from 120h+ to
  fresh after the first successful tick.

### §5.4 — Unattended deploy preconditions (§0 rule 7)

Ralph MAY run §5.2 unattended ONLY if: (a) the WSL host is reachable via the
sshpass wrapper, (b) the overlay tests are green, (c) no destructive migration is
implied (this change adds a background task + 2 env keys — non-destructive). If
any precondition is unmet, STOP at §5.1 (env keys added) and mark §5.2/§5.3
`[DEFERRED — needs human deploy]` with the exact commands ready to paste.

---

## §6 — Tracker (Ralph flips these as it ships)

- [ ] **T-1** — Create `per_user_mining_loop.py` overlay module: enumeration +
  per-user age + session-active + `_mining_tick` + `_mining_loop` (§3.2/§3.3).
  Imports the existing trigger; no isolation-guard edits. (AC-1, AC-3, AC-4, AC-6)
- [ ] **T-2** — Wire `_per_user_mining_lifespan` into `app.py`, gated on
  `OH_MEMPALACE_AUTOMINE_ENABLED` (default off). (AC-1, AC-2)
- [ ] **T-3** — Best-effort session-end hook via `mine_on_session_end` IF
  reachable from the overlay; else documented `[DEFERRED — upstream hook]`. (AC-5)
- [ ] **T-4** — Add `test_per_user_mining_loop.py` (enumeration, gate truth
  table, isolation regression, no-raise, cancellation). (AC-6, AC-7)
- [ ] **T-5** — Confirm existing `test_per_user_mining.py` stays green +
  `flutter analyze` clean. (AC-7)
- [ ] **T-6** — Add `OH_MEMPALACE_AUTOMINE_*` env keys to
  `apply_knowledge_health_env.sh`. (AC-8)
- [ ] **T-7** — Document §5.2 rebuild/deploy commands verbatim from runbook §2.5;
  run the deploy IF §5.4 preconditions met, else `[DEFERRED — needs human deploy]`.
  (AC-8)
- [ ] **T-8** — Post-deploy verification via host diagnostics (journal +
  per-user container log) + Knowledge Health card goes fresh; if deploy deferred,
  record the verification steps to run after the human deploys. (AC-8)
- [ ] **T-9** — Sentinel review of the full diff (lifespan wiring + loop module +
  tests); triage findings; record verdicts. (quality gate)
- [ ] **T-10** — Write a `/docs` summary
  (`MEMPALACE_AUTOMINE_LIFECYCLE_WIRING.md`) capturing intended architecture,
  the orphaned-trigger root cause, the lifespan fix, and per-user isolation, per
  the project-docs-generation rule.

---

## §7 — Out of scope (explicitly)

- Reviving / fixing the Mac launchd job (dead by design — §0 rule 6).
- The stale-build "Mac/launchd copy" UI string (already fixed in repo; resolves
  on fresh `flutter build` — §1.5).
- Any change to `mempalace.yml` per-user container/volume schema.
- The Obsidian index-refresh arm (rides the same session-end callback at deploy
  time; not required for the periodic MemPalace mine that satisfies Joseph's ask).
- Multi-user empirical gate T-D2 (needs a 2nd allow-listed GitHub account =
  human-only); the isolation REGRESSION TEST (AC-6) is in scope, the live
  two-account proof is not.
