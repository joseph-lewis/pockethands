---
tags: [project-doc, openhandapp, agent-config-sync, bugfix, prd]
date: 2026-05-30
status: planned
---

# PocketHands — Agent Config Sync: Stale Persisted Error + Repo Discovery (PRD)

> **Status**: Drafted 2026-05-30 by Claude/Cursor for an autonomous Ralph loop.
> **Author intent**: Joseph re-opened the **Agent Config Sync** screen and still
> sees a red **"Errors: 1 — `repo_path /workspace/project does not exist`"** at
> the top of the screen, even though (a) the 2026-05-27 auto-fill bug was fixed
> and (b) the 2026-05-29 T-4 wording/info-banner fix shipped. He now has projects
> in **both GitHub and GitLab** and asks why he's *still* getting this error.
>
> **Companion / predecessor PRDs (context only, do NOT re-do their work)**:
> - `docs/POCKETHANDS_UX_BUGFIX_BATCH_2026-05-29.md` — **T-4** reworded the screen
>   + introduced the neutral `_InfoBanner` for the "nothing to sync" precondition,
>   and **T-6** covers GitHub/GitLab repo enumeration (provider-token persistence).
>   This PRD finishes the part of T-4 that was **missed**: the *persisted* historical
>   failure that `/last-sync-status` replays forever.
> - `docs/POCKETHANDS_MCP_AND_GLOBAL_CONFIG_IMPORT_PRD_2026-05-29.md` — the broader
>   import/MCP redesign (currently the active Ralph queue entry).
>
> **Master deploy runbook (authoritative for build/deploy)**: `/Users/bigsms/notes/openhandapp/POCKETHANDS_DEPLOY_RUNBOOK.md`.

---

## §0 — Hard rules (re-stated from AGENTS.md because they bite)

1. **Never edit backend Python on the Mac live tree.** Backend changes go ONLY
   into `.pockethands-patches/v0/...` overlay files. The overlay IS the source of
   truth; the WSL deploy rsyncs it. The main fix in this PRD is a backend overlay
   edit (`agent_config_import/router.py` + `core.py`).
2. **Per-user isolation is non-negotiable** (rule 3). The per-user status file
   (`~/.openhands/users/<safe-id>/agent_config_sync_status.json`) MUST stay scoped
   to the authenticated user — never read/write another user's namespace.
3. **Never commit secrets.** No `.env`, `*.pem`, JWTs.
4. **Commit per task.** Small commits (≤150 LOC each). Commit before any branch op
   so Ralph's stash/pop cycle can't eat work.
5. **Do NOT hand-edit `.ralph/queue.json` status fields.** Retry = new id, never
   reset status.
6. **This PRD is code-only.** Ralph SHOULD run `flutter analyze` + `flutter test`
   (and backend `pytest` where overlay tests exist) and keep them green. Ralph does
   NOT need to run the app on a device or do E2E — Joseph tests in the morning.

---

## §0.1 — Working directories & key paths

- Mac repo root: `/Users/bigsms/src/Projects/OpenHandApp`
- Backend overlay root: `.pockethands-patches/v0/openhands/...`
- **Server endpoints**: `.pockethands-patches/v0/openhands/server/agent_config_import/router.py`
- **Importer core**: `.pockethands-patches/v0/openhands/server/agent_config_import/core.py`
- **Flutter screen**: `pockethands/lib/features/settings/agent_config_sync/agent_config_sync_screen.dart`
- **Flutter service**: `pockethands/lib/features/settings/agent_config_sync/agent_config_sync_service.dart`
- **Flutter screen test**: `pockethands/test/agent_config_sync_screen_test.dart`

---

## §1 — Root-cause analysis (verified by code read on 2026-05-30)

There are **two distinct things** happening, only one of which is a true bug.

### 1.1 PRIMARY BUG — the red "Errors: 1" is a *stale persisted failure*, replayed forever

This is the actual defect and the thing Joseph is reacting to in the screenshot.

**The mechanism:**

1. `POST /api/v1/admin/agent-config/sync` persists the `ImportResult` to a
   per-user JSON file on **every non-dry-run call** — *including calls that
   failed*. See `router.py`:
   ```python
   # router.py lines ~106-111
   if not body.dry_run:
       status_file = _last_sync_file(user_id)
       status_file.parent.mkdir(parents=True, exist_ok=True)
       status_file.write_text(json.dumps(result.to_dict(), indent=2))
   ```
   There is **no check** that the sync actually succeeded before persisting.

2. On **2026-05-27** (before that day's auto-fill fix), the Flutter screen
   auto-filled `repo_path` with the old buggy default `/workspace/project`
   (`kDefaultSandboxRoot`). The server's `import_agent_config_from_repo`
   (`core.py` ~line 583-587) returns an `ImportResult` whose `errors` list
   contains the literal string:
   ```python
   result.errors.append(f"repo_path {repo_path} does not exist")
   ```
   That **failed** result — `{errors: ["repo_path /workspace/project does not
   exist"], timestamp: "2026-05-27T..."}` — was written to
   `agent_config_sync_status.json` and has sat there ever since.

3. `GET /api/v1/admin/agent-config/last-sync-status` (`router.py` ~line 125-140)
   blindly returns that persisted file. The Flutter `AgentConfigSyncController.
   refreshStatus()` loads it on every screen build, and `_SkippedAndErrors`
   (`agent_config_sync_screen.dart` ~line 728-752) renders `result.errors` in a
   red `ExpansionTile` titled "Errors: 1".

**Net effect:** the screen shows a permanent red error that the user **cannot
clear**. The "Last synced: 3 days ago" timestamp in the screenshot matches the
2026-05-27 failed run exactly. The 2026-05-29 T-4 fix correctly stopped *new*
bad syncs and added the neutral info banner (visible at the bottom of the
screenshot), but it **never cleared / stopped persisting the old failure** —
T-4 point 3 wrongly assumed the string "should NOT surface in the normal flow
now that the screen leaves the field blank," overlooking the persisted replay.

### 1.2 SECONDARY (expected behaviour, not a bug here) — "No repo to sync"

The bottom info banner ("No repo to sync — your active chats are freeform
sandboxes with no Git project attached…") is **correct and intended**. The sync
can only import from a repo **already cloned into a live conversation's sandbox**
on the server. The feature derives `repo_path` from the user's most-recent
**active conversation that has a `selected_repository`** (`_resolveDefaultRepoPath`,
`agent_config_sync_screen.dart` ~line 298-375). Having projects in GitHub/GitLab
is **not** sufficient — there must be a *running/paused chat attached to one of
those repos*. Joseph's active chats are freeform sandboxes, so there's nothing to
sync from. (Whether his GitHub/GitLab repos even *enumerate* in the Projects
screen is the separate **T-6** work in the 2026-05-29 batch — provider-token
persistence — and is explicitly OUT OF SCOPE here; see §4.)

This PRD's job is to (a) **kill the stale persisted error** so a normal empty
state never shows a permanent red banner, and (b) make the empty state
**self-explanatory + actionable** so Joseph understands the GitHub/GitLab repos
aren't the problem — he just needs an attached chat.

---

## §2 — Recon Ralph MUST do FIRST (before any edit)

This codebase has had two recent passes touch this exact screen. For EACH task,
Ralph first confirms the current code, and if a task is already satisfied marks it
"already-correct (verified <date>)" in the journal and skips the edit. Before
starting:

```bash
cd /Users/bigsms/src/Projects/OpenHandApp
# Confirm the persist-on-failure behaviour is still present:
sed -n '95,125p' .pockethands-patches/v0/openhands/server/agent_config_import/router.py
# Confirm the importer still emits the literal error string on a missing repo:
grep -n "does not exist" .pockethands-patches/v0/openhands/server/agent_config_import/core.py
# Confirm the Flutter screen still renders result.errors in a red ExpansionTile:
grep -n "Errors:" pockethands/lib/features/settings/agent_config_sync/agent_config_sync_screen.dart
# Existing tests so Ralph knows the baseline:
cat pockethands/test/agent_config_sync_screen_test.dart | head -60
```

If the persist-on-failure guard (`T-1`) is already in place (i.e. the router only
persists on success), Ralph still does `T-2` (clear endpoint) + `T-3` (Flutter
"Clear" affordance) + `T-4` (empty-state copy), because the **already-persisted**
bad file from 2026-05-27 still exists on the live server for Joseph's user and
must be clearable.

---

## §3 — Tasks

> Ordering: T-1 and T-2 are backend overlay (the real fix). T-3, T-4 are Flutter.
> T-5 is tests. Each task is independently committable.

### T-1 — Backend: stop persisting *failed* syncs as the "last sync status"

**File**: `.pockethands-patches/v0/openhands/server/agent_config_import/router.py`

**Problem**: `sync_agent_config` persists the status file on every non-dry-run
call, even when `result.errors` is non-empty (a failed sync). That failed result
then becomes the permanent "last sync status".

**Required edit**: only persist when the sync actually succeeded. A sync is
"successful enough to record" when `result.errors` is empty. On a failed run, do
NOT overwrite the existing (possibly-good) status file — return the failure in the
response body so the UI can show a transient red banner for *that* attempt, but
don't make it sticky.

```python
# router.py — replace the unconditional persist block
if not body.dry_run and not result.errors:
    status_file = _last_sync_file(user_id)
    status_file.parent.mkdir(parents=True, exist_ok=True)
    status_file.write_text(json.dumps(result.to_dict(), indent=2))
```

**Rationale**: the response body still carries the full result (errors included),
so the Flutter `sync()` path can render a one-shot red banner for the failed
attempt via `state.lastError`. But `/last-sync-status` will only ever return a
*successful* historical run (or the zeroed-out never-synced shape). This is the
core fix — it makes the screenshot's permanent red error impossible going forward.

**Edge case**: a "successful sync that skipped everything" (0 synced, 0 errors)
IS a success and SHOULD persist (it legitimately updates the timestamp). Only
`result.errors` gates persistence, not the synced counts.

**Backend test** (`T-5` covers this): add a `pytest` asserting (a) a sync with a
non-existent `repo_path` returns errors in the body but does NOT write/overwrite
the status file, and (b) a clean sync DOES persist.

### T-2 — Backend: add a "clear last sync status" endpoint

**File**: `.pockethands-patches/v0/openhands/server/agent_config_import/router.py`

**Problem**: even with T-1, Joseph's user **already** has the stale failed file on
disk from 2026-05-27. We need a user-triggerable way to clear it (and it's good
hygiene generally). A server redeploy does NOT clear per-user state files.

**Required edit**: add a `DELETE /api/v1/admin/agent-config/last-sync-status`
endpoint (per-user scoped, same auth as the others) that deletes the user's
`agent_config_sync_status.json` if it exists and returns the zeroed-out
"never-synced" shape:

```python
@auto_import_router.delete("/last-sync-status")
async def clear_last_sync_status(request: Request) -> dict[str, Any]:
    user_auth: UserAuth = await get_user_auth(request)
    user_id = await user_auth.get_user_id()
    if not user_id:
        raise HTTPException(401, "Missing user identity")
    status_file = _last_sync_file(user_id)
    try:
        if status_file.exists():
            status_file.unlink()
    except OSError as e:
        logger.warning("could not clear sync status for %s: %s", user_id, e)
    return {
        "synced": {"rules": 0, "skills": 0, "mcp_servers": 0},
        "skipped": {"duplicate": 0, "non_portable": 0},
        "errors": [],
        "portability_warnings": [],
        "timestamp": None,
    }
```

**Isolation note**: `_last_sync_file(user_id)` already sanitises the id
(`replace("/", "_")`) and scopes under `users/<safe>/` — the DELETE inherits that,
so one user can never clear another's status. Keep it that way.

### T-3 — Flutter: wire a "Clear" / "Dismiss this error" affordance + service method

**Files**:
- `pockethands/lib/features/settings/agent_config_sync/agent_config_sync_service.dart`
- `pockethands/lib/features/settings/agent_config_sync/agent_config_sync_screen.dart`

**3a — Service method**: add `clearLastSyncStatus({required String baseUrl})` to
`AgentConfigSyncService` mirroring `getLastSyncStatus` but issuing
`DELETE .../last-sync-status`. Reuse the same `_parse` + auth + result sealed
types. Return a `LastSyncStatusResult` (a cleared status parses to
`LastSyncStatusNever` semantics — zeroed shape with null timestamp → treat as
never-synced).

**3b — Controller method**: add `Future<void> clearStatus()` to
`AgentConfigSyncController` that calls the service, and on success sets
`hasNeverSynced: true`, `clearLastResult: true`, `clearLastError: true`.

**3c — UI affordance**: in `_SkippedAndErrors`, when `result.hasErrors`, add a
small trailing **"Dismiss"** `TextButton` (or an `IconButton` with a tooltip
"Clear") on the "Errors: N" `ExpansionTile` that calls `ctrl.clearStatus()`. After
clearing, the red section disappears and the stat cards drop to the never-synced
empty state. Show a confirmation `SnackBar` ("Cleared previous sync status.").

**Important**: the "Dismiss" affordance is for **historical** errors surfaced via
`state.lastResult.errors` (from `/last-sync-status`). It is distinct from the
transient `_ErrorBanner` driven by `state.lastError` (a live failed attempt) —
that one already clears itself on the next action. Don't conflate them.

### T-4 — Flutter: make the empty-state copy explain the GitHub/GitLab confusion

**File**: `pockethands/lib/features/settings/agent_config_sync/agent_config_sync_screen.dart`

**Problem**: Joseph reasonably assumed "I have GitHub + GitLab projects, so why
nothing to sync?" The current copy says "your active chats are freeform sandboxes
with no Git project attached" — accurate but it doesn't close the mental loop that
*having repos in GitHub/GitLab is not the same as having a chat attached to one*.

**Required edit**: tighten the `_activeConversationsHaveNoRepo` helper/info copy
(both `_helperText()` ~line 388-401 and the `_onSync` pre-flight ~line 493-504) to
explicitly say something like:

> "Nothing to sync yet. This screen imports config from a repo that's **cloned
> into an open chat** — not from your GitHub/GitLab account directly. Open a chat
> on one of your projects (Projects screen → pick a repo → start a chat), then
> come back here. Or enter a server path manually (e.g.
> `/workspace/project/<repo>`)."

Keep it in the neutral `_InfoBanner` (NOT the red error banner). Reword the
"No active conversation found" branch similarly. No "OpenHands" wording (T-4 of
the prior batch already removed those — verify none crept back).

### T-5 — Tests

**Backend overlay `pytest`** (next to existing agent-config-import tests; search
`.pockethands-patches/v0/tests/` for the right home, e.g. an
`agent_config_import/test_router.py` — create if absent):
1. `test_failed_sync_does_not_persist_status`: POST `/sync` with a bogus
   `repo_path` under `/workspace` that doesn't exist → response body has
   `errors` non-empty AND the status file is **not** created (or, if a prior good
   one exists, it is **unchanged**).
2. `test_clean_sync_persists_status`: a sync with no errors writes the status file.
3. `test_clear_last_sync_status_deletes_file`: DELETE endpoint removes the file
   and returns the zeroed shape; a second DELETE is idempotent (still 200).
4. `test_clear_is_user_scoped`: clearing user A's status does not touch user B's
   file (use two distinct `user_id`s / temp dirs).

**Flutter `flutter test`** (`pockethands/test/agent_config_sync_screen_test.dart`):
1. A `LastSyncStatusOk` whose `errors` is non-empty renders the "Errors: N"
   section AND a "Dismiss" affordance.
2. Tapping "Dismiss" calls the service DELETE and the section disappears (use a
   fake service).
3. The empty-state info banner contains the new GitHub/GitLab-clarifying copy and
   is the neutral banner, not the red one.

---

## §4 — Explicitly OUT OF SCOPE

- **GitHub/GitLab repo enumeration / provider-token persistence** — that is **T-6**
  in `docs/POCKETHANDS_UX_BUGFIX_BATCH_2026-05-29.md`. If Joseph's repos don't show
  in the Projects screen at all, that's the fix, NOT this PRD. This PRD assumes the
  Projects screen works and focuses only on the sync screen's stale-error +
  empty-state UX.
- **Syncing directly from a GitHub/GitLab repo without an open chat** (i.e.
  server-side clone-on-demand for the sync) — a larger feature. Noted as a possible
  future enhancement; not built here.
- Any change to the importer's classification / dedup logic (`classify_mcp_entry`,
  `import_into_user_namespace`) — untouched.

---

## §5 — Acceptance criteria

1. A **failed** sync (bad `repo_path`) returns its errors in the POST response body
   but does **NOT** become the persisted `/last-sync-status` — so the red "Errors"
   section never appears on a fresh screen load caused by a *past* failure.
2. A user can **clear** an existing stale status via the new DELETE endpoint +
   "Dismiss" affordance; after clearing, the screen shows the never-synced empty
   state.
3. The "nothing to sync" empty state is **neutral/info-styled** (not red) and the
   copy explains that having GitHub/GitLab repos is not enough — a chat must be
   attached. No "OpenHands" in rendered strings.
4. Per-user isolation preserved: clear/persist/read all stay within the
   authenticated user's namespace (overlay test proves cross-user safety).
5. `flutter analyze` clean, `flutter test` green, backend overlay `pytest` green.

---

## §6 — Notes for the deploy (Joseph, morning)

- The backend changes (T-1, T-2) land in the overlay and ship via the standard WSL
  rsync deploy (runbook §2.5). Until redeployed, the DELETE endpoint won't exist —
  the Flutter "Dismiss" button will surface a graceful error if tapped pre-deploy.
- Joseph's **existing** stale file
  (`~/.openhands/users/<his-id>/agent_config_sync_status.json`) is cleared either
  by (a) tapping the new "Dismiss" button post-deploy, or (b) running one
  **successful** sync (which overwrites it). Both work.
- This does not require widening `OPENHANDS_ALLOWED_GITHUB_LOGINS`.
