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
