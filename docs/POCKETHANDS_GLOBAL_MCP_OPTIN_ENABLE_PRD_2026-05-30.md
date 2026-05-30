---
tags: [project-doc, openhandapp, mcp, isolation, reconciler, opt-in, prd]
date: 2026-05-30
status: planned
---

# PocketHands — Enable the Global "Recommended MCPs" Opt-in/Opt-out Screen (PRD)

> **Status**: Drafted 2026-05-30 by Claude/Cursor for an autonomous Ralph loop.
>
> **Author intent (verbatim spirit)**: Joseph opened **Settings → AI & Agents →
> My MCP servers** and could NOT find the screen he asked for — the one that lets
> him **see which globally-supplied MCPs exist** (sentinel, obsidian, mempalace,
> **dbmcp**, playwright, marionette), **see which are active**, and **opt in /
> opt out / enable / disable** each one individually. That screen
> (`GlobalMcpsScreen`, titled "Recommended MCPs") **is already fully built in the
> Flutter app** but is hidden behind a hard-coded feature flag
> (`kRecommendedMcpsEnabled = false`). The flag was deliberately left OFF because
> turning it on before the **server-side per-user isolation reconciler** is
> *functionally* live would re-introduce a cross-user MCP container leak — the
> exact thing AGENTS.md rule #3 forbids.
>
> A live server investigation on 2026-05-30 (see §1) found the reconciler is
> RUNNING (`OH_PER_USER_RECONCILER_ENABLED=1` in the container) but **inert** —
> it scans the wrong settings dir (sees 0 users) and reads a stale catalog mirror
> (every catalog YAML is skipped for "missing name or isolation block"). So the
> isolation gate is **NOT empirically green yet**. This PRD makes it green, then
> flips the Flutter flag, then deploys, so Joseph can use the menu item in the
> morning.
>
> **Master deploy runbook (authoritative for build/deploy)**:
> `/Users/bigsms/notes/openhandapp/POCKETHANDS_DEPLOY_RUNBOOK.md`.
> **Remaining-work plan (isolation audits T-A1/T-A2, multi-user gate T-D2)**:
> `/Users/bigsms/notes/openhandapp/POCKETHANDS_REMAINING_WORK_PLAN.md`.

---

## §0 — Hard rules (re-stated from AGENTS.md because they bite)

1. **Never edit backend Python on the Mac live tree.** Backend changes go ONLY
   into the overlay at `.pockethands-patches/v0/openhands/...` (a.k.a. the
   `patches/v0` tree the WSL build rsyncs). The overlay IS the source of truth;
   the WSL deploy applies it. The backend fix in this PRD (§3) is an overlay edit
   to `openhands/server/mcp_catalog/per_user_desired_state.py` + a small wiring
   change in `openhands/app_server/app.py` (env resolution).
2. **Per-user isolation is non-negotiable** (rule #3). The whole point of this PRD
   is to make per-user isolation *actually work* before exposing opt-in. Two users
   opting into the same MCP MUST get two SEPARATE containers/resources — never a
   shared one. Do NOT flip the Flutter flag (§4) until §2's acceptance gate
   (`AC-GATE`) is empirically green on the prod WSL host.
3. **Never commit secrets.** No `.env`, `*.pem`, JWTs, connection strings.
4. **Commit per task.** Small commits (≤150 LOC each). Commit BEFORE any branch op
   so Ralph's stash/pop cycle can't eat work (AGENTS.md rule #5).
5. **Do NOT hand-edit `.ralph/queue.json` status fields.** Retry = new `id`, never
   reset `status` on a shipped PRD (AGENTS.md rule #6).
6. **Catalog YAML edits are the ONLY way to touch MCP server defs** (AGENTS.md
   "MCP catalog self-provisioning"). The repo catalog YAMLs are already correct
   (all `category: C`); the server's COPY is stale — §3.3 fixes the staleness, it
   does NOT change the repo YAMLs' schema.
7. **Full testing + full deploy are IN SCOPE for this PRD.** Unlike most code-only
   PRDs, Joseph explicitly wants Ralph to (a) run all unit tests green, (b) run the
   server-side isolation gate verification (§2), AND (c) perform the production
   deploy (§5) so the menu item is live when he wakes up. See §6 for the exact
   end-to-end runbook Ralph must follow.

---

## §0.1 — Working directories & key paths

**Mac repo (where Ralph works):**
- Repo root: `/Users/bigsms/src/Projects/OpenHandApp`
- Backend overlay root: `.pockethands-patches/v0/openhands/...`
- Reconciler desired-state module (PRIMARY backend fix):
  `.pockethands-patches/v0/openhands/server/mcp_catalog/per_user_desired_state.py`
- App lifespan wiring (env resolution for reconciler):
  `.pockethands-patches/v0/openhands/app_server/app.py`
- Reconciler loop + env resolvers:
  `.pockethands-patches/v0/openhands/server/mcp_catalog/background_reconciler.py`
- Catalog YAMLs (already correct, do NOT change schema):
  `pockethands/mcp-catalog/{dbmcp,sentinel,obsidian,mempalace,playwright,marionette}.yml`
- Catalog schema doc: `pockethands/mcp-catalog/SCHEMA.md`
- **Flutter feature flag (the flip):**
  `pockethands/lib/features/settings/mcp/recommended_flag.dart`
- Flutter global-MCP screen: `pockethands/lib/features/settings/global_mcps_screen.dart`
- Flutter global-MCP service: `pockethands/lib/features/settings/global_mcps_service.dart`
- Flutter "My MCP servers" entry screen:
  `pockethands/lib/features/settings/mcp/mcp_global_screen.dart`
- Flutter screen test: `pockethands/test/global_mcps_screen_test.dart`
- App router (route already registered): `pockethands/lib/app/app.dart`

**Prod WSL host (where the deploy + gate verification run):**
- Reached via the AGENTS.md SSH cheat-sheet (sshpass + `wsl -d Ubuntu-24.04 --user claude`).
- Build tree: `/home/claude/openhands-build/current` (overlay lands under `.../patches/v0/...`).
- App env file: `/home/claude/openhands-app.env` (has `OH_PER_USER_RECONCILER_ENABLED=1`).
- Systemd unit: `openhands-app` (user service). Restart = `systemctl --user restart openhands-app`.
- Catalog bind-mount source (the stale mirror — §3.3 fixes):
  `/home/claude/mac-repos-mirror/OpenHandApp/pockethands/mcp-catalog`
  → mounted **read-only** into the container at `/workspace/pockethands/mcp-catalog`.
- Per-user settings on disk (container view): `/.openhands/users/github:<id>/settings.json`
- Public URL: `https://oh.jeltechsolutions.com`

---

## §1 — Root-cause analysis (verified by live server inspection 2026-05-30)

The "Recommended MCPs" opt-in screen is hidden by one Flutter constant, but
flipping it requires THREE distinct defects to be fixed first. All three were
confirmed against the running prod container on 2026-05-30 ~22:40 AEST.

### 1.0 The Flutter side is ALREADY built (no Flutter feature work needed)

- `GlobalMcpsScreen` (`global_mcps_screen.dart`) renders one row per catalog MCP
  with an **Install / Uninstall** button, a **status dot** (green=active,
  orange=provisioning, red=failed, gray=off), and an opt-out **confirm dialog**.
- `GlobalMcpsService` (`global_mcps_service.dart`) calls the REAL Part-2 routes:
  - `GET /api/v1/settings` → parses `agent_settings.mcp_opt_ins` (no dedicated list
    route exists; this is intentional — see the file header).
  - `POST   /api/users/me/mcp_opt_ins/{name}` → opt IN.
  - `DELETE /api/users/me/mcp_opt_ins/{name}` → opt OUT.
- The route `/settings/mcp/recommended` is **already registered** in `app.dart`.
- The ONLY thing hiding the screen is the entry-point gate on `McpGlobalScreen`:
  the "Browse recommended" ★ AppBar action is wrapped in `if (recommendedEnabled)`,
  and `recommendedEnabled` comes from the constant below.

`recommended_flag.dart`:
```dart
// FLIP TO `true` ONLY AFTER:
//   1. POCKETHANDS_MCP_PRIVACY_AND_ISOLATION.md Phase 4 has landed, AND
//   2. `OH_PER_USER_RECONCILER_ENABLED=1` is verified live on the prod WSL host.
const bool kRecommendedMcpsEnabled = false;   // ← the flip
```

### 1.1 DEFECT A — reconciler reads the WRONG settings dir (sees 0 users)

The background reconciler resolves its settings dir via
`_resolve_settings_dir()` in `background_reconciler.py`:
```python
_SETTINGS_DIR_ENV   = 'OH_USER_SETTINGS_DIR'
_DEFAULT_SETTINGS_DIR = Path('/data/openhands/settings')
def _resolve_settings_dir() -> Path:
    return Path(os.environ.get(_SETTINGS_DIR_ENV, str(_DEFAULT_SETTINGS_DIR)))
```

**Container reality (verified):**
- `OH_USER_SETTINGS_DIR` is **UNSET** → it falls back to `/data/openhands/settings`,
  which is EMPTY (only a `.reconciler-queue.json.lock` lives there).
- Real per-user settings live at **`/.openhands/users/github:<id>/settings.json`**
  (the container also exports `OPENHANDS_USERS_DIR=/.openhands/users` and
  `FILE_STORE_PATH=/.openhands`).
- Reconciler log every tick: `settings_dir /data/openhands/settings does not exist;
  treating as empty` and `desired_state_summary users_scanned=0`.

**BUT there's a second half to this defect**: even if we point the env var at
`/.openhands/users`, the loader `_load_settings_dir()` in
`per_user_desired_state.py` does a **flat** glob:
```python
for path in sorted(settings_dir.glob('*.json')):   # flat — NOT recursive
```
Per-user settings are NESTED one directory deep
(`/.openhands/users/<safe-id>/settings.json`), so a flat `*.json` glob on
`/.openhands/users` finds NOTHING. The loader must also support the nested
per-user layout. **Both halves must be fixed** (env wiring + nested glob).

### 1.2 DEFECT B — reconciler reads a STALE catalog mirror (skips every MCP)

The reconciler resolves its catalog dir via:
```python
_CATALOG_DIR_ENV    = 'OH_MCP_CATALOG_REPO_PATH'
_DEFAULT_CATALOG_DIR = Path('/workspace/pockethands/mcp-catalog')
```
`/workspace/pockethands/mcp-catalog` is a **read-only bind-mount** from
`/home/claude/mac-repos-mirror/OpenHandApp/pockethands/mcp-catalog` on the host.

**Container reality (verified):** that mirror is a **stale git checkout**. Its
`dbmcp.yml` is the OLD pre-promotion version with NO `isolation` block (the repo's
current `dbmcp.yml` is `category: C` with a full isolation block — see §0.1). So the
reconciler's per-tick log reads, for ALL SIX MCPs:
```
per_user_desired_state: skipping catalog file dbmcp.yml — missing name or isolation block
... (mempalace.yml, obsidian.yml, playwright.yml, sentinel.yml all skipped too)
```
With every catalog entry skipped, `catalog_entries=0` → opt-in can never resolve a
desired per-user container → opt-in would fall back to (or simply do nothing /
leak). The fix is to **sync the host mirror to current `main` HEAD** so the live,
correct `category: C` YAMLs are what the reconciler reads.

### 1.3 DEFECT C — the Flutter entry-point flag is OFF (the intended final flip)

`kRecommendedMcpsEnabled = false`. This is correct *today* (because A+B make the
reconciler inert). Once A and B are fixed and the §2 gate is green, flipping this
to `true` exposes the menu item. This is the LAST change, gated on AC-GATE.

### 1.4 Why this ordering is mandatory

If we flip C before fixing A+B, a user tapping "Install dbmcp" fires
`POST /api/users/me/mcp_opt_ins/dbmcp`, the reconciler can't build a desired
per-user container (catalog skipped, user not seen), and the opt-in either silently
fails or — worse, depending on the opt-in router's fallback — provisions a SHARED
container. That is the cross-user leak AGENTS.md rule #3 forbids. **A → B → verify
gate → C** is the only safe order.

### 1.5 IMPORTANT nuance — per-user dir name vs `user_safe_id`

The on-disk per-user dirs are named with the RAW identity, e.g.
`/.openhands/users/github:42229769/settings.json`. But `github:42229769` contains a
colon and so is NOT a valid `user_safe_id` (the router's
`_USER_SAFE_ID_RE = ^[A-Za-z0-9][A-Za-z0-9-]{0,31}$` rejects it). Therefore the
nested-glob fix (§3.1) MUST derive each user's safe-id from the **content** of the
`settings.json` (via the existing `_detect_user_safe_id`, which reads
`user_id`/`user_safe_id`/`github_id` keys), NOT from the directory name. The
existing `_detect_user_safe_id(settings, fallback=path.stem)` already does the
right thing for content — the change needed is to FIND the nested files and pass a
sensible `fallback`. **Ralph must verify (§2 step 2) that `user_safe_id` resolves
to a regex-valid value for the two real users before flipping anything**, because
the reconciler's create() paths reject unsafe ids — if resolution yields
`github:...` the container is never created and opt-in appears to hang at
"provisioning".

---

## §2 — The isolation acceptance gate (`AC-GATE`) — flip the flag ONLY when GREEN

This gate is the empirical proof that flipping `kRecommendedMcpsEnabled` is safe.
Ralph MUST run it on the prod WSL host AFTER deploying the backend fixes (§3) and
BEFORE flipping the Flutter flag (§4). All checks use the AGENTS.md SSH cheat-sheet
and the read-only host-diagnostics endpoint where possible.

**AC-GATE-1 — reconciler sees the real users.** After §3 deploy, the reconciler
tick log must show `users_scanned >= 1` (we have 2 real users on prod:
`github:224364721` and `github:42229769`). Verify via:
```
journalctl --user -u openhands-app | grep desired_state_summary | tail -3
```
PASS = `users_scanned=2` (or however many real user dirs exist), NOT `0`.

**AC-GATE-2 — every catalog entry is loaded (none skipped).** The tick log must
NOT contain any `skipping catalog file ... missing name or isolation block` lines
for the 6 MCPs, and `catalog_entries` in the summary must be `>= 6`. Verify:
```
journalctl --user -u openhands-app | grep -E "skipping catalog file|desired_state_summary" | tail -10
```
PASS = no "skipping" lines for dbmcp/sentinel/obsidian/mempalace/playwright/marionette
AND `catalog_entries=6`.

**AC-GATE-3 — `user_safe_id` resolves to a valid value.** Confirm the reconciler's
resolved `user_safe_id` for each real user matches `^[A-Za-z0-9][A-Za-z0-9-]{0,31}$`
(i.e. it is NOT `github:<id>`). Easiest check: inspect a real user's settings.json
for a `user_safe_id` / `user_id` field, and confirm the desired-state log lines for
that user carry the sanitized id. PASS = no `github:` colon-form ids in desired
state.

**AC-GATE-4 — two-user opt-in produces TWO separate containers (the real test).**
This is the crux of rule #3. Using the two real prod users' JWTs (or a synthetic
two-user smoke per `tests/mcp_catalog/test_background_reconciler_smoke_flag.py`),
opt BOTH users into the SAME MCP (use `playwright` — cheap, stateless,
`hard_delete_immediate`, no secrets needed) and confirm the reconciler creates TWO
distinct containers:
```
docker ps --format '{{.Names}}' | grep -E 'oh-mcp-playwright-'
```
PASS = exactly TWO container names, one per user's `user_safe_id`
(`oh-mcp-playwright-<userA>` AND `oh-mcp-playwright-<userB>`), NEVER a single
shared `oh-mcp-playwright`. Then opt BOTH out and confirm BOTH containers are
removed (hard-delete strategy). If only ONE shared container appears, AC-GATE
FAILS — do NOT flip the flag; record the failure in the journal and the tracker.

> **If AC-GATE-4 cannot be run end-to-end with real JWTs** (e.g. minting a second
> user's JWT is impractical in the loop), Ralph MAY satisfy it with the existing
> backend smoke test `tests/mcp_catalog/test_background_reconciler_smoke_flag.py`
> run with `OH_PER_USER_RECONCILER_ENABLED=1` PROVIDED that test actually
> exercises the two-user → two-container path. Ralph must READ that test first and
> confirm it covers the two-container assertion; if it only checks the kill-switch,
> AC-GATE-4 needs the live opt-in or a new focused test (see §3.4).

**AC-GATE-5 — opt-out cleanup leaves no orphan.** After AC-GATE-4's opt-out, no
`oh-mcp-playwright-*` containers remain and no shared `oh-mcp-playwright` exists.
PASS = `docker ps -a | grep oh-mcp-playwright` returns nothing.

**Gate result handling:**
- ALL of AC-GATE-1..5 PASS → proceed to §4 (flip flag) + §5 (deploy Flutter).
- ANY fail → DO NOT flip the flag. Leave `kRecommendedMcpsEnabled = false`,
  commit the backend fixes that DID land, write the failing gate + evidence to
  `.ralph/journal.md` and the tracker, and surface it as an open question so Joseph
  sees it in the morning report. The backend fixes are still valuable (they make
  the reconciler functional) even if the final flip is deferred.

---

## §3 — Backend fixes (overlay edits on the Mac, deployed to WSL)

> Reminder (rule #1): edit ONLY the overlay tree
> `.pockethands-patches/v0/openhands/...` on the Mac. The WSL deploy (§5) rsyncs
> the overlay into `/home/claude/openhands-build/current/patches/v0/...` and
> rebuilds/restarts.

### 3.1 — Task T-BE1: nested per-user settings discovery (DEFECT A, half 1)

**File:** `.pockethands-patches/v0/openhands/server/mcp_catalog/per_user_desired_state.py`

Change `_load_settings_dir(settings_dir)` so it discovers BOTH layouts:
1. **Flat** (legacy / test fixtures): `settings_dir/*.json` — keep as-is.
2. **Nested per-user** (production): `settings_dir/*/settings.json` — NEW.

Concretely: after the existing flat glob, ALSO iterate `settings_dir.glob('*')`
for each child that `is_dir()`, and if `child/'settings.json'` exists, load it,
calling `_detect_user_safe_id(data, fallback=child.name)`. De-dupe so a path isn't
loaded twice. Preserve the existing JSON-error / non-dict skipping behavior and the
`normalize_agent_settings(data)` call. Keep the function's return type
(`list[tuple[str, dict]]`) and all existing log lines unchanged (the RC1 unit test
asserts on the `desired_state_summary` substring — do NOT rename it).

**Acceptance (unit):** add/extend a test in the overlay test tree
(`patches/v0/tests/mcp_catalog/`) proving a nested
`settings_dir/github:123/settings.json` fixture is discovered and yields the
sanitized `user_safe_id` from the file content (NOT the colon-form dir name). Keep
existing flat-layout tests green.

### 3.2 — Task T-BE2: point the reconciler at the real settings dir (DEFECT A, half 2)

**File:** `.pockethands-patches/v0/openhands/app_server/app.py` (lifespan wiring),
plus the prod env file (§5 deploy step).

Two acceptable approaches — pick the one that is **least invasive and most
self-documenting** (Ralph's judgment; prefer (a)):

- **(a) Env var (preferred):** set `OH_USER_SETTINGS_DIR=/.openhands/users` in the
  prod app env so `_resolve_settings_dir()` returns the real users dir. The nested
  glob from T-BE1 then finds `/.openhands/users/*/settings.json`. This is a
  deploy-time env change (§5), NOT a code change — but the PRD requires Ralph to
  ALSO add a code-level safety default (see (b)) so a fresh deploy isn't dependent
  on someone remembering the env var.
- **(b) Code-level smart default:** in `background_reconciler._resolve_settings_dir()`
  (or the `app.py` lifespan that calls it), if `OH_USER_SETTINGS_DIR` is unset,
  fall back to `${OPENHANDS_USERS_DIR}` when that env var is set (it is:
  `/.openhands/users`), THEN to `${FILE_STORE_PATH}/users`, THEN to the existing
  `/data/openhands/settings` default. This makes the reconciler correct-by-default
  on this deployment without an extra env var, while still honoring an explicit
  `OH_USER_SETTINGS_DIR` override. Keep `_DEFAULT_SETTINGS_DIR` as the final
  fallback so existing tests that rely on it stay green.

**Do BOTH (a) and (b):** set the env var on prod (belt) AND add the smart default
(braces). Add a unit test for the resolver precedence:
`OH_USER_SETTINGS_DIR` > `OPENHANDS_USERS_DIR` > `FILE_STORE_PATH/users` > default.

### 3.3 — Task T-BE3: sync the stale catalog mirror (DEFECT B)

The reconciler reads `/workspace/pockethands/mcp-catalog`, bind-mounted RO from
`/home/claude/mac-repos-mirror/OpenHandApp/pockethands/mcp-catalog` — a STALE
checkout whose `dbmcp.yml` lacks the `isolation` block. This is a **prod host
operation**, not a Mac code edit. As part of the §5 deploy, Ralph must update that
mirror to the current `main` HEAD so the live `category: C` YAMLs are what the
reconciler reads:
```
cd /home/claude/mac-repos-mirror/OpenHandApp && git fetch origin && git checkout main && git pull --ff-only origin main
```
Then confirm `pockethands/mcp-catalog/dbmcp.yml` in the mirror now contains
`isolation:` + `category: C`. (If the mirror has local cruft preventing a ff-pull,
prefer `git stash` or a clean re-clone over a force-reset — never destroy untracked
files without checking; AGENTS.md rule #5.) After the mirror is current, the
reconciler picks it up on its next tick automatically (RO bind-mount → no restart
needed for the catalog itself, but the §3.1/§3.2 code change DOES need a rebuild +
restart).

> Alternatively, if the mirror is meant to track a specific branch other than
> `main`, Ralph must read the deploy runbook (`POCKETHANDS_DEPLOY_RUNBOOK.md`) for
> the canonical "which branch does the prod mirror follow" answer and sync to THAT,
> rather than assuming `main`. The runbook is authoritative.

### 3.4 — Task T-BE4 (conditional): two-user isolation test

If the existing `tests/mcp_catalog/test_background_reconciler_smoke_flag.py` does
NOT already assert the two-user → two-container path (Ralph must READ it to decide),
add a focused unit/integration test that builds a desired state from a fixture with
TWO users both opted into the same `category: C` MCP and asserts the desired state
contains TWO distinct per-user container names. This makes AC-GATE-4 reproducible
in CI without live JWTs.

---

## §4 — Flutter flip (the menu item Joseph wants) — Task T-FL1

**ONLY after §2 AC-GATE is fully GREEN.**

**File:** `pockethands/lib/features/settings/mcp/recommended_flag.dart`

Change the single constant:
```dart
const bool kRecommendedMcpsEnabled = true;   // was false — flipped per §2 AC-GATE green
```
Update the file's header comment to record: the date flipped, that AC-GATE passed,
and a one-line pointer to this PRD. Do NOT change any other Flutter file — the
screen, service, route, and tests are already complete (§1.0).

**Navigation Joseph will use after this ships:**
Settings → AI & Agents → **My MCP servers** → tap the ★ **"Browse recommended"**
icon in the AppBar → **Recommended MCPs** screen → per-MCP Install/Uninstall +
status dots.

### 4.1 — Flutter tests must stay green

- `flutter analyze` clean.
- `flutter test` green, including `test/global_mcps_screen_test.dart`. If that test
  pins `recommendedEnabled: true` via the constructor param (it does — that's why
  the param exists), the flip does not break it. Confirm no test asserts the flag is
  `false`; if one does, update it to reflect the new shipped default and explain why
  in the commit.
- If `mcp_global_screen` has a widget test asserting the ★ action is ABSENT when
  the flag is off, add/adjust a counterpart asserting it's PRESENT when on.

---

## §5 — Deploy (so it's live in the morning) — Task T-DEPLOY

Joseph explicitly wants the FULL deploy done by Ralph. Follow the master runbook
`/Users/bigsms/notes/openhandapp/POCKETHANDS_DEPLOY_RUNBOOK.md` as the authoritative
source; the steps below are the expected shape — if the runbook differs, the
runbook wins.

**Order matters: backend first (so the gate can pass), then Flutter.**

### 5.1 — Backend deploy (T-BE1/T-BE2 code + T-BE3 mirror)
1. Commit the overlay changes on the Mac (small commits per task).
2. Push to the project's `main` branch (Ralph auto-commits/pushes each iter).
3. On the prod WSL host (SSH cheat-sheet): rsync/apply the overlay into
   `/home/claude/openhands-build/current/patches/v0/...` per the runbook's §2.5
   rebuild flow, OR pull the build repo if the runbook uses git there.
4. Set `OH_USER_SETTINGS_DIR=/.openhands/users` in `/home/claude/openhands-app.env`
   (T-BE2 (a)) — append if missing; do NOT clobber existing lines; make a `.bak`
   first (the env file already has timestamped backups — follow that convention).
5. Sync the catalog mirror (T-BE3): `cd /home/claude/mac-repos-mirror/OpenHandApp
   && git checkout main && git pull --ff-only`.
6. Rebuild the app image if the runbook requires it for overlay changes, then
   `systemctl --user restart openhands-app`.
7. Wait for the container to come healthy (`docker ps` shows `openhands-app` Up;
   `GET https://oh.jeltechsolutions.com` returns 200/redirect).

### 5.2 — Run AC-GATE (§2)
Run AC-GATE-1..5. Only proceed if ALL pass. If any fail, STOP at backend, leave the
Flutter flag OFF, and record the failure (see §2 gate result handling).

### 5.3 — Flutter deploy (T-FL1)
The Flutter app is a mobile client — "deploy" here means: land the flag flip on
`main`, ensure `flutter analyze` + `flutter test` are green, and (per the runbook)
build whatever artifact Joseph installs from (debug APK / TestFlight / however the
runbook says PocketHands ships to Joseph's phone). If the runbook does NOT describe
an automated mobile build step, Ralph should: (a) land + push the flip, (b) make a
clean `flutter build apk --debug` (or the runbook's stated build) succeed, and (c)
note in the morning report exactly how Joseph installs it. Do NOT block the whole
PRD on a phone install Ralph can't perform — the flip + green build is the
deliverable; Joseph installs in the morning.

### 5.4 — Post-deploy smoke
- Hit `GET /api/v1/settings` for the active user (Joseph's JWT if available) and
  confirm `agent_settings.mcp_opt_ins` is readable.
- Confirm the reconciler tick log is healthy (AC-GATE-1/2 still pass after restart).
- Record the final state in `docs/` per the project-docs rule (a short
  `GLOBAL_MCP_OPTIN_ENABLED.md` summary) so future sessions know this shipped.

---

## §6 — Consolidated task order (what Ralph executes, in order)

This is the canonical sequence. Each numbered item is a tracker box. Do NOT
reorder — the gate (step 6) MUST pass before the flip (step 7).

1. **T-BE1** — nested per-user settings discovery in `per_user_desired_state.py`
   `_load_settings_dir`. Add unit test. Commit.
2. **T-BE2** — settings-dir resolution: smart default in resolver +
   `OH_USER_SETTINGS_DIR` env (env set at deploy time, code default landed now).
   Add resolver-precedence unit test. Commit.
3. **T-BE4** — (conditional) two-user → two-container isolation unit test, if not
   already covered. Commit.
4. **Unit tests green** — backend `pytest` for the touched modules; `flutter
   analyze` still clean (no Flutter code changed yet).
5. **T-DEPLOY backend** (§5.1) — apply overlay to WSL, set env, sync catalog mirror
   (T-BE3), rebuild, restart, wait healthy.
6. **AC-GATE** (§2 / §5.2) — run AC-GATE-1..5 on prod. RECORD evidence in journal.
   - GREEN → continue to step 7.
   - RED → STOP. Commit landed backend fixes. Do NOT flip the flag. Log open
     question for Joseph. Mark remaining boxes blocked. END (the morning report
     will show exactly which gate failed + the docker/journal evidence).
7. **T-FL1** (§4) — flip `kRecommendedMcpsEnabled = true`. Update header comment.
   Commit.
8. **Flutter tests green** (§4.1) — `flutter analyze` + `flutter test`
   (incl. `global_mcps_screen_test.dart`).
9. **T-DEPLOY Flutter** (§5.3) — land flip on main, ensure clean build, note install
   path.
10. **Post-deploy smoke** (§5.4) + write `docs/GLOBAL_MCP_OPTIN_ENABLED.md` summary.
11. **Sentinel review** — per the Sentinel rule, run `sentinel_ensure_project`
    (repoPath `/Users/bigsms/src/Projects/OpenHandApp`) then `sentinel_review` with
    the full git diff, this PRD's intent as `taskPrompt`, and the test/build output.
    Triage findings; fix criticals; re-review (cap 2).

---

## §7 — Acceptance criteria (the tracker boxes — all must be ✅ to call it done)

- [ ] **AC-1** `per_user_desired_state._load_settings_dir` discovers nested
  `settings_dir/*/settings.json` AND keeps flat `*.json` working (unit test proves
  both).
- [ ] **AC-2** `user_safe_id` for nested files is derived from settings CONTENT, not
  the colon-form dir name (unit test asserts sanitized id).
- [ ] **AC-3** Reconciler settings-dir resolver precedence is
  `OH_USER_SETTINGS_DIR` > `OPENHANDS_USERS_DIR` > `FILE_STORE_PATH/users` >
  `/data/openhands/settings` (unit test).
- [ ] **AC-4** On prod, reconciler tick shows `users_scanned >= 2` and
  `catalog_entries == 6` with ZERO "skipping catalog file" lines (AC-GATE-1/2).
- [ ] **AC-5** Two-user opt-in to the same MCP yields TWO distinct per-user
  containers; opt-out removes BOTH; no shared container ever appears (AC-GATE-4/5,
  or the T-BE4 test if live JWTs unavailable — but prod docker evidence preferred).
- [ ] **AC-6** `kRecommendedMcpsEnabled == true` and the ★ "Browse recommended"
  entry point is visible on `McpGlobalScreen` (widget test or manual confirm).
- [ ] **AC-7** `flutter analyze` clean; `flutter test` green incl.
  `global_mcps_screen_test.dart`; touched backend `pytest` green.
- [ ] **AC-8** Backend + Flutter changes deployed to prod; `openhands-app` healthy;
  `GET /api/v1/settings` returns `mcp_opt_ins` for the active user.
- [ ] **AC-9** `docs/GLOBAL_MCP_OPTIN_ENABLED.md` written; Sentinel review run and
  criticals resolved.
- [ ] **AC-10 (gate-fail path)** If AC-GATE failed, the flag stays `false`, backend
  fixes are still committed/deployed, and the morning report clearly states which
  gate failed with docker/journal evidence. (This AC is satisfied EITHER by the full
  green path OR by a clean, well-documented gate-fail stop — never by a silent flip
  with a red gate.)

---

## §8 — Testing, risks, and out-of-scope

### 8.1 Tests Ralph runs (no device/E2E by Ralph — Joseph tests on phone in AM)
- Backend `pytest` for `mcp_catalog` overlay tests (settings discovery, resolver
  precedence, two-user isolation).
- `flutter analyze` + `flutter test` (full suite must stay green).
- Live prod AC-GATE via SSH + docker + journalctl (read-only diagnostics where
  possible; the opt-in toggles in AC-GATE-4 are the one intentional write, and they
  are reversed by the opt-out in AC-GATE-5).

### 8.2 Risks & mitigations
- **R1 — flipping the flag with an inert reconciler re-creates the cross-user
  leak.** Mitigated by the hard AC-GATE ordering (step 6 before step 7) and the
  gate-fail STOP path (AC-10).
- **R2 — the prod catalog mirror tracks a branch other than `main`.** Mitigated by
  §3.3's instruction to consult the deploy runbook for the canonical branch; runbook
  wins over the `main` assumption.
- **R3 — `_detect_user_safe_id` returns a colon-form id** (settings lack
  `user_safe_id`/`user_id`/`github_id`). Mitigated by AC-GATE-3 (verify resolved id
  is regex-valid) and by the create() paths already rejecting unsafe ids (fail safe,
  not leak). If this fires, it's an open question for Joseph, not a silent flip.
- **R4 — Marionette opt-in is heavy** (per-user Android AVD, ~90s cold start, ~4 GB
  RAM). The gate deliberately uses `playwright` (cheap, stateless) for AC-GATE-4.
  Do NOT use marionette for the gate. Marionette opt-in remains available to Joseph
  once the screen is live, but Ralph must not provision an AVD during the gate.
- **R5 — env-file edit clobbers other vars.** Mitigated by §5.1 step 4 (append +
  `.bak`, follow the existing timestamped-backup convention; never rewrite the file
  wholesale).

### 8.3 Explicitly OUT of scope
- No changes to the catalog YAML SCHEMA or to any MCP's `category`/isolation block
  (the repo YAMLs are already correct; only the prod MIRROR is stale).
- No changes to the opt-in router's POST/DELETE routes (they already work).
- No new "global MCP list" GET endpoint (the screen scrapes `/api/v1/settings` by
  design; adding a list route is a separate future PRD).
- No rework of the "My MCP servers" private-server CRUD screen, its Remote/Paste-JSON
  gated tabs, or the `testConnection` stub — those are tracked elsewhere.
- No widening of `OPENHANDS_ALLOWED_GITHUB_LOGINS` (multi-user gate T-D2 is separate;
  AGENTS.md rule #3).

### 8.4 Definition of done (one sentence)
Joseph opens **Settings → My MCP servers → ★ Browse recommended**, sees all six
global MCPs with live status dots, and can opt **dbmcp** (and the others) in/out —
with each opt-in provisioning a private, per-user container that never leaks to
another user — because the reconciler is now functionally live and the
`kRecommendedMcpsEnabled` flag is `true` on a deployed build.
