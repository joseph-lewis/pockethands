# MemPalace Per-User Auto-Mine — Post-Deploy Verification Checklist (PRD §5.3 / T-8)

> Source PRD: `POCKETHANDS_MEMPALACE_AUTOMINE_LIFECYCLE_WIRING` (`.ralph/prd.md`).
> Tracker: **T-8 → AC-8**. Companion: `MEMPALACE_AUTOMINE_DEPLOY.md` (the §5.2 rebuild steps).
>
> **Status when this was written (2026-06-01): the live WSL deploy is `[DEFERRED — needs
> human deploy]`** (see `MEMPALACE_AUTOMINE_DEPLOY.md` deploy-decision note). Because the
> deploy has not run, the verification below could not be executed by the unattended Ralph
> loop. Per PRD §5.4 / §0 rule 7, T-8's deliverable in the deferred case is to **record the
> exact verification steps to run AFTER the human executes §5.2.** This is that record.
>
> **When to run this:** immediately after a human (or an attended Ralph run) completes the
> `§5.2` rebuild + restart from `MEMPALACE_AUTOMINE_DEPLOY.md`. All commands here are
> **read-only host diagnostics** — they observe, they never mutate the server.

---

## Pre-flight — confirm the flag is actually enabled

The lifespan is gated on `OH_MEMPALACE_AUTOMINE_ENABLED` (default `'0'` in code). The deploy
must have set it to `'1'` (via `apply_knowledge_health_env.sh`, §5.1) for any of the checks
below to pass. Confirm on the WSL host (run as `claude`):

```bash
# Confirm the enable + interval keys are present in the env file the app server reads.
# (Does NOT print secrets — only greps the two automine keys.)
grep -E '^OH_MEMPALACE_(AUTOMINE_ENABLED|MINE_INTERVAL_SECONDS)=' \
    /home/claude/.config/openhandapp/knowledge_health.env
```

**Expect:**

```
OH_MEMPALACE_AUTOMINE_ENABLED=1
OH_MEMPALACE_MINE_INTERVAL_SECONDS=3600
```

If `OH_MEMPALACE_AUTOMINE_ENABLED` is missing or `=0`, STOP — the background task was never
spawned. Re-run `§5.1`, then `§5.2` (restart), then return here.

> Note: the env file path above mirrors the `apply_knowledge_health_env.sh` target. If the
> deploy uses a different env-file location, substitute it — the key names are what matter.

---

## Check 1 — Lifespan spawned the background task (host journal)

The lifespan logs `per-user mempalace auto-mine task spawned` exactly once at app startup
when the flag is on (see `app.py` `_per_user_mining_lifespan`). This is the single most
important signal: it proves the wiring is live and the flag was read.

```bash
journalctl --user -u openhands-app --no-pager | grep -i 'auto-mine task spawned'
```

**Expect** one line resembling:

```
per-user mempalace auto-mine task spawned (name=oh-per-user-mempalace-automine)
```

- **PASS:** the line is present (dated at/after the restart in `§5.2`).
- **FAIL — line absent:** the flag is off, OR the build did not pick up the new
  `per_user_mining_loop.py` / `app.py` overlay. Re-check pre-flight, then confirm the overlay
  `find openhands -type f -name '*.py'` (from `§5.2`) actually lists both files before the
  `docker build`.

To watch it appear live right after a restart:

```bash
journalctl --user -u openhands-app -n 50 --no-pager -f   # Ctrl-C to stop
```

---

## Check 2 — A mine actually ran inside THIS user's container (per-user log)

The loop calls the existing per-user trigger, which `docker exec`s a mine into the user's
**own** container only: `oh-mcp-mempalace-<user_safe_id>`. For Joseph, the safe id is
`github-42229769` (JWT `sub` `github:42229769` with `:` → `-`), so the container is
`oh-mcp-mempalace-github-42229769` (volume `…-data` mounted at `/data`). To verify a
**different** user, substitute their `<user_safe_id>` everywhere below — that is the only
value that changes.

The first tick runs on app startup; subsequent ticks run every
`OH_MEMPALACE_MINE_INTERVAL_SECONDS` (3600s = 1h). So allow **up to one interval** for a
result if the palace was already fresh, or expect a mine on the first tick if it was stale
(it was 120h+ stale — so the first tick should mine).

```bash
# Confirm the per-user container is up. Docker's `name` filter is a substring match, and an
# anchored `^…$` regex must include Docker's leading slash (`^/name$`) or it returns no rows —
# so match exactly against the rendered name list instead (avoids a false "container absent"):
docker ps --format '{{.Names}}\t{{.Status}}' | grep -F 'oh-mcp-mempalace-github-42229769'

# Tail the per-user container log for a mine run:
docker logs --since 2h oh-mcp-mempalace-github-42229769 2>&1 | grep -iE 'min(e|ing)|palace'
```

**Expect:** evidence of a mine invocation (a `mempalace mine …` run and a completion/refresh
line). The exact log wording depends on `OH_MEMPALACE_MINE_COMMAND`; the key signal is that a
mine ran **without** the legacy `SKIP: … concurrent writers` abort.

- **PASS:** a mine ran (or a clean idle SKIP if a session was genuinely active this tick — see
  Check 3). The point is the trigger reached the right container.
- **FAIL — container absent:** the user was never provisioned, or the safe id differs. List
  all MemPalace containers with `docker ps -a --filter 'name=oh-mcp-mempalace-'` and confirm
  the id.
- **FAIL — `SKIP: concurrent writers`:** a writer held the palace lock. This is the in-container
  safety lock doing its job, not a wiring bug. It will mine on a later idle tick; re-check after
  the next interval. (If it persists, point `OH_MEMPALACE_MINE_COMMAND` at a lock-aware
  invocation per §5.1's commented optional.)

> **Isolation note (AC-6):** Check 2 must only ever touch ONE container per user. If you see
> the loop issuing a docker command against a shared/global or cross-user container name, that
> is a regression — file it. The shipped loop passes a single validated `user_safe_id` to the
> trigger and never constructs a container name itself.

---

## Check 3 — Session-active skip behaves (no churn during active sessions)

`should_mine_on_idle` skips a user whose session is active. To confirm the gate is honoured,
note whether you had an active conversation/sandbox during a given tick:

- If a session was active at tick time → expect **no mine** for that user that tick (a debug
  log noting the skip, or simply no mine line). This is correct anti-churn behaviour (AC-4).
- If idle and stale → expect a mine (Check 2).

This check is observational — there is no failure unless a mine fires *during* a known-active
session (which would risk concurrent-writer churn). The v1 fallback treats unknown session
state as idle-eligible and relies on the in-container lock (PRD §3.3), so a missed-skip
degrades to a harmless SKIP, never corruption.

---

## Check 4 — Knowledge Store Health card goes fresh (end-to-end, in the app)

The whole point of Joseph's ask: the MemPalace age must drop from 120h+ to fresh after the
first successful tick. The health card reads the **same** per-user palace freshness the loop
mines, so a successful mine should flip the card.

1. Open the app (`https://oh.jeltechsolutions.com`), sign in as the user.
2. Open the **Knowledge Store Health** card.
3. **Expect:** MemPalace age shows a small/fresh value (hours since the mine in Check 2), no
   longer 120h+. The card copy already says *"It refreshes automatically after your next
   session — no action needed."* — that statement is now actually true.

- **PASS:** age is fresh (≪ 24h, matching the mine timestamp from Check 2).
- **FAIL — still 120h+ after a confirmed mine:** the card's freshness source and the loop's
  age source have diverged (they should both resolve via
  `OH_MEMPALACE_PER_USER_PALACE_TEMPLATE`). Confirm the template env var is identical for both
  the `knowledge_health` router and the loop on the deployed image.

---

## Acceptance summary (T-8 / AC-8)

| # | Check | Signal | Pass criteria |
|---|-------|--------|---------------|
| 0 | Pre-flight | env file | `OH_MEMPALACE_AUTOMINE_ENABLED=1` present |
| 1 | Lifespan spawned | host journal | `auto-mine task spawned` line at startup |
| 2 | Per-user mine ran | container log | mine ran in `oh-mcp-mempalace-github-42229769`, no cross-container call |
| 3 | Active-session skip | tick behaviour | no mine fires during a known-active session |
| 4 | Card goes fresh | app UI | MemPalace age drops 120h+ → fresh |

**T-8 is fully satisfied when Checks 1, 2, and 4 PASS after a real deploy.** Check 3 is
observational; Check 0 is a precondition gate.

Until the human runs the `§5.2` deploy, T-8's status is: **verification steps recorded (this
document); execution `[DEFERRED — needs human deploy]`**, consistent with T-7 and PRD §5.4.

---

## After running these checks

Record the outcome (which checks passed, any FAIL with the diagnostic output) in the project
deploy log / journal, and — if all green — note that Joseph's "mine in the off-time, per user,
no Mac dependency" requirement is verified live. If any check FAILs, the troubleshooting
pointer is inline with that check above.
