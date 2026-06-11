# PocketHands — Knowledge Health + MCP Install Pipeline Fix (PRD)

**Date:** 2026-06-11
**Owner loop:** Homer (autonomous)
**Evidence base (READ FIRST):** `docs/KNOWLEDGE_HEALTH_AND_MCP_INSTALL_ROOTCAUSE_2026-06-11.md`
**Related prior work:** `docs/MEMPALACE_AUTOMINE_DEPLOY.md`,
`docs/MEMPALACE_AUTOMINE_LIFECYCLE_WIRING.md`,
`docs/GLOBAL_MCP_OPTIN_ENABLED.md`,
`docs/POCKETHANDS_GLOBAL_MCP_OPTIN_ENABLE_PRD_2026-05-30.md`,
`.pockethands-patches/v0/NEEDS_SERVER_mcp_opt_in_backfill.md`

---

## §0. Context, invariants, and how to work

PocketHands is a Flutter app + a self-hosted OpenHands server (WSL Ubuntu on a
Windows box over Tailscale, `100.74.102.102`, public `https://oh.jeltechsolutions.com`).
This PRD fixes the **Knowledge Store Health** screen and the **Recommended MCPs**
screen so the whole "memory" pipeline works as a user expects.

**Three bugs, all root-caused live (see the evidence doc):**

1. **Mining is dead.** The per-user auto-mine loop runs hourly but
   `_enumerate_user_safe_ids()` returns `[]` on the live box (it can't see the
   nested `/.openhands/users/github:<id>/settings.json` layout), so EVERY tick
   logs `0 mine attempt(s)` and the MemPalace store never refreshes → permanent
   "very stale". `OH_MEMPALACE_PER_USER_PALACE_TEMPLATE` is unset; there is ONE
   global `oh-mcp-mempalace` store. The session-active probe is a `False` stub and
   the session-end mine hook is wired to nothing.

2. **"Manage" contradicts the card.** Health = global store reachability/freshness;
   Recommended MCPs = per-user opt-in. A fresh global store + a not-opted-in user
   reads as a contradiction. → **Unify**: the Health card must reflect YOUR opt-in.

3. **Install disappears on refresh.** Optimistic UI add reverts because the opt-in
   doesn't persist into the field the refresh reads (the original nested-path 404
   is already fixed+deployed, so this is a NEW remaining gap to diagnose).

### Hard invariants (do NOT violate)

- **Per-user isolation is non-negotiable** (AGENTS.md rule 3). The mining loop must
  NEVER run a batch/global docker command or construct container names itself; it
  passes ONE validated `user_safe_id` at a time to `mine_user_now`, which owns the
  `oh-mcp-mempalace-<safe_id>` naming + `SAFE_ID_RE` argv-injection guard. Today
  there is only the GLOBAL `oh-mcp-mempalace` — keep the isolation contract intact
  for when per-user containers arrive, but v1 mines the real (global) store.
- **Overlays are authored in git** (AGENTS.md rule 1). Server `.py` changes live as
  overlay copies under `.pockethands-patches/v0/openhands/…`. Commit before any
  branch switch.
- **Never commit secrets** (rule 2). The live env file `/home/claude/openhands-app.env`
  is read-only and NOT in the repo.
- **Don't break the running sync-autopilot Homer loop.** That loop owns
  `external_ide_chat_screen.dart` + the autopilot roof banner. This PRD touches
  `knowledge_health_*`, `global_mcps_*`, and the `mcp_catalog` / `mcp_opt_ins` /
  `knowledge_health` server overlays. No overlap — but if you must edit a shared
  file, patch surgically and re-run the relevant tests.

### Working method (per repo rules)

- READ the evidence doc + the prior docs above BEFORE writing code. Do not
  re-derive what's already pinned.
- Reproduce on the LIVE box (read-only) before and after each server fix using the
  commands in the evidence doc §"Key live commands".
- Flutter: `flutter analyze` must end **No issues found!**; add/keep widget+unit
  tests green (≈28 pre-existing flaky allowed, no NEW failures).
- Server: add pytest for every behavior change; keep user-isolation tests green.
- Commit overlay `.py` + Flutter + tests every iteration. Update `SUMMARY.md`.

---

## §1. DELIVERABLE 1 — Make MemPalace auto-mine actually mine (the "very stale" fix)

**Goal:** the MemPalace store refreshes on its own so the Health card stops saying
"very stale", and a user's chats/projects get mined into memory without them doing
anything. This is the #1 user complaint.

### 1.1 (server) Fix user enumeration — the loop must SEE the real users

Root cause: `_enumerate_user_safe_ids()` returns `[]` on the live box even though
`/.openhands/users/github:224364721/settings.json` (and 2 more) exist.

- Reproduce first (read-only on the box):
  `docker exec openhands-app python3 -c 'from openhands.server.mcp_catalog.per_user_mining_loop import _enumerate_user_safe_ids as e; print(e())'`
  → confirm `[]`, then confirm `ls /.openhands/users` shows the 3 dirs.
- Find why `resolve_settings_dir()` + `_load_settings_dir()` don't yield the nested
  `github:<id>/settings.json` ids. Likely: `resolve_settings_dir()` points at the
  wrong base (should derive from `OPENHANDS_USERS_DIR=/.openhands/users` /
  `FILE_STORE_PATH=/.openhands`), OR `_load_settings_dir()` only walks the flat
  `<id>.json` layout, not nested `<id>/settings.json`.
- **Fix:** make enumeration resolve the SAME nested layout the rest of the server
  already handles (the opt-in router's `_resolve_user_settings_path` proves the
  nested layout is `/.openhands/users/<raw_id>/settings.json`). Reuse that resolver
  / the reconciler's loader so the mined user-set === the provisioned user-set.
  Keep `_validated_safe_id` defence-in-depth. Note ids contain a colon
  (`github:224364721`) — ensure validation + container-name mapping handle that
  exactly as `mine_user_now` already does (do NOT change the safe-id mapping).
- **AC-1.1:** running the enumerator in the live container returns the 3 real ids
  (or however many exist), proven by a before/after `docker exec` capture in the
  iteration journal. pytest: enumeration over a temp nested layout
  (`<dir>/github:1/settings.json`) returns `['github:1', …]`; flat layout still works.

### 1.2 (server) Age probe + mine target the REAL store (global today)

`OH_MEMPALACE_PER_USER_PALACE_TEMPLATE` is unset and there are no per-user
containers — there is ONE global `oh-mcp-mempalace`. So:

- `_user_palace_age_hours(user)` must return the freshness of the store the user's
  MCP actually uses. Today that's the global palace via `_gather_mempalace`. Keep
  it reading the SAME source the Health card reads (no second source of truth).
- `mine_user_now(user)` runs `mempalace mine` in the container the user's MCP uses.
  Today that's the global `oh-mcp-mempalace` (the per-user-container path stays in
  place for the future, gated on the template/containers existing). Ensure the
  command run actually MINES the mounted project/chat sources (verify
  `mempalace mine` has inputs to mine inside that container — if the container has
  no source mounts, that's a sub-bug to fix: the mine must have the user's
  chats/projects available, e.g. the mirror at `/home/claude/mac-repos-mirror`
  or the OpenHands conversation store, whatever the existing mining design intends).
- **AC-1.2:** after a forced tick, `docker logs openhands-app | grep "mine attempted"`
  shows `outcome=ok` for at least one user, and the MemPalace store's newest
  `added_at` / drawer count INCREASES (capture `mempalace`-stats or the chroma
  `max(added_at)` before/after). The Health card age drops from 200h+ toward ~0.

### 1.3 (server) Real session-end mine hook (so chats mine right after they finish)

`mine_on_session_end` is wired to nothing today (`[DEFERRED]`). Wire a best-effort
trigger so when a user's conversation reaches a terminal/idle state, that user's
palace is mined (debounced — not on every agent turn).

- Find a CLEAN per-conversation terminal/idle signal that carries a validated
  `user_safe_id`. The evidence doc notes `_maybe_fire_push_hook` fires many times
  per turn (NOT a session end) — do not use raw agent-state. Prefer a
  conversation-closed / idle-timeout transition. If genuinely none exists in the
  overlay, add a minimal, debounced idle hook (e.g. "no events for N minutes on a
  conversation → mine that user once") rather than leaving it deferred.
- Best-effort + no-raise + debounced: a failed/duplicate mine must NEVER block the
  conversation lifecycle or corrupt the store (rely on the in-container SQLite lock
  safety already documented).
- **AC-1.3:** pytest proves the hook fires `mine_on_session_end(user)` exactly once
  per session-end (debounced), never on mid-turn agent-state changes, and swallows
  errors. Manual: finishing a chat triggers a mine within the debounce window
  (journal shows `mine attempted … outcome=ok`).

### 1.4 (server) Make `should_mine_on_idle` correct + add an operator "mine now"

- Verify `should_mine_on_idle(age_hours, session_active, stale_after_hours)` does
  the right thing now that enumeration works: stale (or unknown age) + not active →
  mine. Keep `_user_session_active` as the documented `False` fallback for v1 (the
  in-container lock prevents corruption), but leave the named seam.
- Add an authenticated **"Mine now"** server action (admin/per-user) so the Health
  card's manual button (D2.4) can force a mine for the calling user immediately,
  reusing `mine_user_now` (one user, isolated). JWT-gated, user-scoped, rate-limited.
- **AC-1.4:** pytest for `should_mine_on_idle` truth table; pytest + a live smoke
  that "Mine now" for the calling user returns 200 and triggers exactly that user's
  mine (isolation: cannot mine another user).

---

## §2. DELIVERABLE 2 — Unify the Health card with YOUR opt-in state

**Goal:** the Knowledge Store Health card never contradicts the Recommended-MCPs
"Manage" page. The card reflects whether YOU have the integration installed/opted-in,
not just whether the global store is reachable.

### 2.1 (server) Health endpoint returns per-user opt-in alongside reachability

`GET /api/v1/admin/knowledge-health` currently reports global reachability/freshness
only. Extend it (additively, back-compat) to ALSO return, per integration
(`mempalace`, `obsidian`, `sentinel`…), the **calling user's** opt-in/install state
read from `agent_settings.mcp_opt_ins` (the SAME field Recommended MCPs reads).

- New fields per section, e.g. `installed: bool` (this user opted in), plus keep
  existing `reachable`/`age_hours`/`drawer_count`/`db_size_mb`.
- JWT-gated, user-scoped (the `_require_user_id` already there). Old clients that
  don't read the new field keep working.
- **AC-2.1:** pytest — a user IN `mcp_opt_ins` gets `installed:true`; a user NOT in
  it gets `installed:false`; both still get reachability/freshness. Isolation: user
  A's `installed` never reflects user B.

### 2.2 (dart) Health card status model = function of (installed, reachable, fresh)

In `knowledge_health_screen.dart` + `knowledge_health_service.dart`, parse the new
`installed` field and drive the card state:

| installed | reachable | freshness | Card state |
|---|---|---|---|
| false | — | — | **Not installed** → "Enable/Install" CTA (NOT green) |
| true | false | — | **Red — unreachable** |
| true | true | fresh (<36h) | **Green — healthy** |
| true | true | stale (36–168h) | **Yellow — stale** + reason |
| true | true | very stale (>168h) | **Red — very stale** + reason + "Mine now" |

- The existing `_chipColorForMempalace/_Obsidian` thresholds stay, but gate the
  whole green/yellow/red ladder behind `installed == true`. When not installed, the
  card shows an install affordance that deep-links to (or inlines) the opt-in.
- Keep `_ReachabilityNote`, but reword so it's accurate under the new model
  (reachability is now ONE input; the card now also reflects your install state).
- **AC-2.2:** widget tests for all 5 rows above; a not-installed integration never
  shows a green "healthy" chip; "Manage"/CTA target is correct.

### 2.3 (dart) "Manage" can never contradict the card

`_ManageIntegrationLink` deep-links to Recommended MCPs. Ensure the card's own state
already agrees with what that screen will show (because both now read the same
`mcp_opt_ins`). If the card says "installed/green", Recommended MCPs shows
"Uninstall"; if the card says "not installed", it shows "Install".

- **AC-2.3:** widget/integration test: render Health card for a NOT-opted-in
  integration → card shows install CTA (not green); navigating to Recommended MCPs
  shows "Install" for the same integration (no contradiction). And the opted-in case
  shows green + "Uninstall".

### 2.4 (dart) "Mine now" button on a stale MemPalace card

When MemPalace is installed + stale/very-stale, show a **"Mine now"** button that
calls D1.4's endpoint for the calling user, shows progress, and refreshes the card
(age should drop). Disabled/hidden when not installed or already fresh.

- **AC-2.4:** widget test: stale card shows "Mine now"; tap → calls the endpoint →
  on success re-fetches health and the chip moves toward green. Failure shows a
  clear error, not a silent no-op.

---

## §3. DELIVERABLE 3 — Fix "Install shows installed then disappears on refresh"

**Goal:** opting an MCP in PERSISTS — the row stays "Uninstall" across a refresh —
and the UI never claims "installed" until the server confirms it.

### 3.1 (server) Reproduce + pin the remaining persistence gap

The original nested-path 404 is already fixed+deployed (`_resolve_user_settings_path`
is live). So reproduce the CURRENT revert on the live nested layout:

- As one of the 3 real users (or a test user with a nested settings dir), call
  `POST /api/users/me/mcp_opt_ins/mempalace`, then immediately
  `GET /api/v1/settings` and check whether `agent_settings.mcp_opt_ins` contains
  `mempalace`. If it does NOT → the write didn't persist where the read looks.
- Inspect `_do_opt_in`: confirm it writes BOTH `agent_settings.mcp_opt_ins` AND
  `mcp_config.servers`, and that the subsequent reconciler/provision job does not
  REWRITE settings.json and drop `mcp_opt_ins`. Check for a read/write field skew
  (list vs map; `mcp_opt_ins` vs `opt_ins`; top-level vs under `agent_settings`).
- Capture the exact gap in the iteration journal with the request/response + the
  on-disk settings.json before/after.
- **AC-3.1:** the journal contains a concrete root-cause statement: "POST writes X,
  GET reads Y, they diverge because Z" — backed by live captures.

### 3.2 (server) Fix persistence so an opt-in survives a fresh GET

Fix whatever 3.1 finds so that after `POST mcp_opt_ins/{name}`, a fresh
`GET /api/v1/settings` returns that name in `agent_settings.mcp_opt_ins`, and the
provision/reconcile job does not clobber it.

- **AC-3.2:** pytest (nested layout): opt-in → read settings → name present; opt-out
  → read → name absent; a provision/reconcile pass in between does NOT drop it.
  Isolation: user A's opt-in never appears for user B. Live smoke: the round-trip
  persists for a real user.

### 3.3 (dart) UI: don't claim "installed" until the server confirms

`GlobalMcpsController.toggle` currently flips to `Uninstall`/`provisioning`
optimistically. Change to confirm-then-show:

- On Install: show a transient "Installing…" state, then re-fetch `getOptIns()`.
  Only flip the row to **Uninstall/installed** once the refresh CONFIRMS the opt-in
  persisted. If the confirming refresh does NOT show it within a bounded window,
  show **"Install failed — Retry"** (never silently revert to a bare "Install").
- Keep the "~30s container warming" messaging, but separate "persisted opt-in"
  (must be confirmed) from "container provisioning" (may still be warming).
- **AC-3.3:** widget tests: (a) successful install → row becomes Uninstall and
  SURVIVES a manual refresh; (b) simulated non-persist → row shows "Install failed —
  Retry", not a silent revert; (c) the optimistic state never lies (no "Uninstall"
  shown while the server says not-installed after refresh).

---

## §4. DELIVERABLE 4 — Deploy to the live WSL box (GATED self-rebuild + auto-rollback)

The user opted to let Homer perform the live rebuild itself. Because this is OUTSIDE
the normal AGENTS.md boundary (rule 1: WSL is a deploy target, not authoring host),
it MUST be done with a hard safety gate so the box is never left broken.

**Connection (from AGENTS.md):** pipe the WSL password file; never echo it.
```bash
# pattern — run a remote bash via ssh stdin to avoid cmd.exe quoting:
cat /tmp/remote.sh | sshpass -p "$(cat ~/.config/openhandapp/wsl_password)" \
  ssh -o StrictHostKeyChecking=no MVRAdmin@100.74.102.102 \
  "wsl -d Ubuntu-24.04 --user claude -- bash -s"
```

### 4.1 Pre-flight backup (MANDATORY before any rebuild)
- Back up the env: copy `/home/claude/openhands-app.env` →
  `openhands-app.env.bak-pre-knowledge-health-<ts>`.
- Record the CURRENT running image id/tag of `openhands-app` (`docker inspect`),
  so rollback can re-point to it.
- Capture current health baseline: automine tick log, `_enumerate_user_safe_ids()`
  output, MemPalace store age — so "did it improve?" is measurable.

### 4.2 Build + deploy the overlay
- Follow the existing deploy flow (`docs/MEMPALACE_AUTOMINE_DEPLOY.md` +
  deploy runbook §2.5): bake the patched overlay `.py` into a new image tag
  (`patches-v<NEXT>`), then restart `openhands-app.service`.
- If a per-user palace template is required for the chosen design, set it in the env
  backup-then-edit; otherwise leave env unchanged (v1 mines the global store).

### 4.3 Post-deploy verification (REQUIRED — auto-rollback on failure)
Verify ALL of:
1. `openhands-app.service` is `active (running)` and the app answers health.
2. `_enumerate_user_safe_ids()` in the container returns the real users (NOT `[]`).
3. A forced/awaited automine tick logs `mine attempted … outcome=ok` and the
   MemPalace store age DROPS (newest `added_at` advances / drawer count grows).
4. Opt-in round-trip persists: `POST mcp_opt_ins/mempalace` then `GET /api/v1/settings`
   shows it; opt-out removes it.
5. No isolation regression (a quick two-user check that A can't see B).

**If ANY of 1–5 fails:** ROLL BACK — restart the service on the prior image tag,
restore the env backup, confirm the app is healthy again, and STOP (mark the deploy
task blocked with the captured failure). Never leave the box on a broken image.

### 4.4 Manual fallback checklist
Even on success, write a crisp `docs/` deploy note (image tag, env diff, the 5
verification captures, rollback command) so a human can reproduce/rollback. If the
self-rebuild is too risky at runtime (e.g. Docker build fails repeatedly), STOP and
leave this checklist for the operator instead of forcing it.

---

## §5. Acceptance criteria (whole-PRD gate)

A. **Mining works:** live automine tick logs `mine attempted … outcome=ok` (not
   `0 mine attempt(s)`); MemPalace Health age drops from 200h+ toward fresh; the
   card stops saying "very stale" after a mine.
B. **Session-end mining:** finishing a chat mines that user's palace once (debounced),
   proven by pytest + a live journal capture.
C. **Health card unified:** a not-opted-in integration shows an install CTA (never a
   green "healthy"); an opted-in+fresh one shows green; "Manage" never contradicts
   the card (D2 widget tests green).
D. **Mine now:** stale MemPalace card's "Mine now" forces a mine for the calling
   user and refreshes toward green; isolation-safe.
E. **Install persists:** opt-in survives a fresh `GET /api/v1/settings` (pytest +
   live round-trip); the row stays "Uninstall" across a refresh.
F. **Honest install UI:** UI never shows "installed/Uninstall" until the server
   confirms; non-persist shows "Install failed — Retry", not a silent revert.
G. **Quality gates:** `flutter analyze` = No issues found!; no NEW flutter test
   failures vs baseline; server pytest green incl. all new tests + isolation tests.
H. **Deploy:** live box verified per §4.3 OR rolled back cleanly with a blocked note;
   deploy doc written.
I. **No collision** with the running sync-autopilot loop; prior UX overhauls intact.

## §6. Out of scope (do NOT do)
- Building real per-user MemPalace containers / per-user palaces (template stays
  unset; v1 mines the single global store). Keep the isolation seams for later.
- Changing the safe-id → container-name mapping in `mine_user_now`.
- Touching `external_ide_chat_screen.dart` / the autopilot roof banner (other loop).
- Open-sourcing or changing the sync/notify trust model.

## §7. Task checklist (Homer tracker derives from this)
- [ ] D1.1 (server): fix `_enumerate_user_safe_ids` to see nested `/.openhands/users/<id>/settings.json` users; live proof returns real ids; pytest nested+flat. (§1.1)
- [ ] D1.2 (server): age-probe + `mine_user_now` target the real (global) store the user's MCP uses; verify `mempalace mine` has inputs; live mine increases store freshness. (§1.2)
- [ ] D1.3 (server): wire a real debounced session-end mine hook (terminal/idle, validated user_safe_id, no-raise); pytest fires-once + not-on-agent-turn. (§1.3)
- [ ] D1.4 (server): verify `should_mine_on_idle`; add JWT-gated user-scoped "Mine now" endpoint reusing `mine_user_now`; pytest truth-table + isolation. (§1.4)
- [ ] D2.1 (server): `GET /api/v1/admin/knowledge-health` additively returns per-user `installed` from `mcp_opt_ins`; pytest + isolation. (§2.1)
- [ ] D2.2 (dart): Health card state = f(installed, reachable, fresh) per the 5-row table; not-installed never green; widget tests. (§2.2)
- [ ] D2.3 (dart): "Manage" never contradicts the card (both read mcp_opt_ins); widget/integration test both directions. (§2.3)
- [ ] D2.4 (dart): "Mine now" button on stale MemPalace card → D1.4 endpoint → refresh toward green; widget test. (§2.4)
- [ ] D3.1 (server): reproduce + pin the install→refresh persistence gap on the live nested layout; journal root-cause statement. (§3.1)
- [ ] D3.2 (server): fix persistence so opt-in survives a fresh GET + provision pass doesn't clobber it; pytest round-trip + isolation. (§3.2)
- [ ] D3.3 (dart): confirm-then-show install UI; "Install failed — Retry" on non-persist; row survives refresh; widget tests. (§3.3)
- [ ] D4 (deploy): gated self-rebuild with pre-backup + §4.3 verification + AUTO-ROLLBACK on failure + deploy doc. (§4)
- [ ] FINAL: `flutter analyze` clean; no NEW flutter test failures; server pytest green; overlays committed; SUMMARY.md updated; §5 acceptance A–I met. (§5)

## §8. Open questions for the loop (answer via oracle, don't guess)
- If `mempalace mine` inside `oh-mcp-mempalace` has NO source inputs mounted (no
  chats/projects to mine), the mine will no-op even after enumeration is fixed.
  Investigate what the existing mining design expects as input (the mac-repos mirror?
  the OpenHands conversation store? a sync upload?) and make the input available, or
  escalate to the oracle if the design intent is unclear. A mine that runs but
  ingests nothing does NOT satisfy AC-A.
- If no clean session-end signal exists in the overlay, prefer a minimal debounced
  idle hook over leaving D1.3 deferred — but confirm the chosen signal carries a
  validated user_safe_id before wiring it.
