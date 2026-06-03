# GoCode — Project Settings: Implementation Summary

**Date:** 2026-06-03
**Status:** shipped (Mac-side Flutter + `.pockethands-patches/v0/` server overlay; WSL rebuild pending — see §7)
**Source PRD:** `docs/GOCODE_PROJECT_SETTINGS_PRD_2026-06-02.md` (PRD "C")
**Read-by:** PRD "B" (`docs/GOCODE_UNIFIED_CHAT_AND_AUTOPILOT_PRD_2026-06-02.md`) consumes the
git-publish defaults this feature owns.

This is the developer-facing summary of the **Project Settings** feature: a per-project
(per-repo) override layer over a global defaults layer, with
`effective = global ← project override` deep-merge. It adds a new server settings dimension
(store + 6 endpoints) and a new Flutter surface, reusing the existing GoCode Notify schema
verbatim for the `notify` sub-object (no fork).

---

## 1. The two scopes

| Scope | What it is | Where it lives | API |
|---|---|---|---|
| **Global defaults** | One blob per user. The documented default posture (§3) plus any user edits. | `project_settings` table, keyed by `user_id`. | `GET/PUT /api/v1/project-settings/global` |
| **Per-project override** | A partial diff per repo. `null`/absent = "inherit global". | `project_settings_overrides` table, keyed by `(user_id, repo_key)`. | `GET/PUT/DELETE /api/v1/project-settings/projects/{repo_key}` |
| **Effective (read)** | `global ← override`, fully merged + which leaves are overridden. | computed, not stored | `GET /api/v1/project-settings?repo_key=…` |

- **Per-user isolation** is non-negotiable: identity is the auth-resolved `user_id` only
  (dual `gck_` Bearer key OR JWT, reused from `notify_routes._require_notify_identity`). A client
  can never address another user's rows; a cross-user `DELETE` gets the same 404 as a missing
  override (no existence leak).
- **`repo_key`** is the same stable identity the Notify store uses:
  `sha256(normalize(remote-url))[:16]` — scheme/`.git`/auth stripped so `git@host:org/repo.git`
  and `https://host/org/repo` map to the **same** key (ssh/https equivalence). Python:
  `project_settings_store.repo_key_for_remote()`. Dart: `repo_key.ts` (`normalizeRemoteUrl` +
  `repoKeyFromNormalized`).

---

## 2. The schema (`version: 1`)

One JSON blob per scope. Top-level keys: `version`, `llm`, `git_publish`, `notify`, `push`.
Canonical source of truth:
`.pockethands-patches/v0/openhands/server/push/project_settings_schema.py`. Flutter mirror
(forgiving parse): `pockethands/lib/features/settings/project_settings/project_settings_model.dart`.

```jsonc
{
  "version": 1,

  // Per-project default-LLM overrides. Each value is an LlmProfile NAME or null=inherit global.
  "llm": {
    "default_profile": null,
    "default_autopilot_profile": null,        // formerly default_ralph_runner_profile
    "autopilot_oracle_profile": null,
    "autopilot_oracle_prime_profile": null,
    "sentinel_review_profile": null
  },

  // Git-publish defaults — PRD B reads these (see §4).
  "git_publish": {
    "default_branch": null,                    // "main"/"dev"; null = repo HEAD branch
    "mode": "merge_push",                       // "merge_push" (default) | "create_pr"  (create_pr OFF by default)
    "auto_on_finish": false,                    // auto Merge&push (or PR) when an Autopilot loop finishes. OFF by default.
    "allow_protected_branch": false             // branch guard: allow auto/direct publish to main/master. OFF by default.
  },

  // GoCode Notify (auto-push / stop-hook). DELEGATED to the Notify schema — never forked.
  "notify": { /* exactly notify_settings_schema.py: auto_push, commit_message, quiet_hours, kinds, min_duration_seconds */ },

  // Firebase phone notifications (distinct from Notify — see §5).
  "push": {
    "autopilot_finished": true,
    "autopilot_halted": true,
    "autopilot_question": true,
    "chat_reply": true,
    "quiet_hours": null                         // {start, end, tz} or null. null IS the "disabled" state (no `enabled` field).
  }
}
```

### 2.1 Default posture (the authoritative defaults)
- `git_publish.mode = "merge_push"` — **Create PR is OFF by default** (90% of repos want direct
  merge+push; PR is the team/commercial-repo exception).
- `git_publish.auto_on_finish = false` — explicit tap by default; opt-in to auto-publish.
- `git_publish.allow_protected_branch = false` — never auto/direct-publish to main/master unless on
  (the branch guard is **ON** by default).
- All `llm.*` = `null` (inherit the existing global model settings).
- All `push.*` toggles = `true`; `push.quiet_hours = null` (no quiet window).
- `notify` = the canonical Notify defaults (from `notify_settings_schema.default_settings()`).

### 2.2 Validation (fail-closed)
`validate_settings()` accepts a full OR partial diff and returns a normalised copy of **only the
supplied keys** (so a partial PUT stays partial for deep-merge). It rejects, with a 422:
- unknown keys (top-level AND nested),
- bad enum (`git_publish.mode` outside `{merge_push, create_pr}`),
- wrong types (e.g. int `0/1` where a bool is required — strict bool check),
- malformed `push.quiet_hours.{start,end}` (must be `"HH:MM"` 24-hour), empty `tz`,
- an unsupported `version`.

The `notify` sub-object is delegated to `notify_settings_schema.validate_settings()` and its
error re-raised as `ProjectSettingsError` so callers see one error class.

---

## 3. Effective-merge semantics

`effective = deep_merge(global, override)` — `project_settings_schema.effective_project_settings()`
(alias of `merge_settings` / `deep_merge`). Rules:

- **Dicts merge key-by-key** (recursive).
- **Every other value type replaces** — scalars, lists, AND `None`. (So an override that sets a
  leaf back to `null` writes `null`; absence = inherit.)
- `base` (global) is never mutated — a fresh deep copy is returned.
- Same `agent_settings_diff` semantics the rest of the per-user settings already use.

The effective endpoint also returns `overridden`: the sorted list of **dotted leaf paths** that
came from the per-repo override (including `notify.*`). A field NOT in `overridden` is inherited.
This is what drives the screen's per-field "Inheriting global · Override" chips.

---

## 4. Git-publish defaults PRD B reads

PRD B (Unified Chat + Autopilot) reads three keys off the effective blob for a repo. They are
guaranteed present + readable via `GET /api/v1/project-settings?repo_key=…`:

- `git_publish.default_branch` — the merge-sheet target branch (`null` ⇒ repo HEAD branch).
- `git_publish.mode` — `merge_push` (default) vs `create_pr`.
- `git_publish.auto_on_finish` — whether to publish automatically when an Autopilot loop finishes
  (PRD B §11.6).

PRD ordering: this PRD (C) ships **before** PRD B so B can read these. If reordered, PRD B has
documented fallbacks (these same keys) and never hard-blocks.

---

## 5. `notify` vs `push` — why both exist (and stay separate)

Two different transports with different triggers. The screen groups them separately and labels
them so a user is never confused:

- **`notify` — GoCode Notify (auto-push / stop-hook).** Fires AFTER a coding-agent turn finishes
  on a dev machine / server sandbox and (optionally) auto-pushes git. It is about the *coding-agent
  loop's git lifecycle*. Single source of truth = the existing Notify schema/store; this feature
  **reuses it verbatim** (NG3 / R1) and only delegates — it never duplicates a Notify blob.
- **`push` — Firebase phone notifications.** App-side event pings: an Autopilot loop
  finished/halted/asked a question, or a chat reply arrived. New to this feature.

A user may want phone pings for loop events but NOT auto-push-to-git, or vice versa — hence two
independent setting groups at both scopes.

---

## 6. The 6 endpoints (`/api/v1/project-settings*`)

Router: `.pockethands-patches/v0/openhands/server/push/project_settings_routes.py`
(`project_settings_router`, mounted on the app factory at
`.pockethands-patches/v0/openhands/app_server/app.py` via `app.include_router(...)`).
All request bodies are `extra="forbid"` (a smuggled `user_id` → 422).

| Method & path | Body | Action |
|---|---|---|
| `GET /api/v1/project-settings?repo_key=…` | — | **Effective** (merged) blob + `overridden` dotted-leaf flags. Pure read (creates no rows). |
| `GET /api/v1/project-settings/global` | — | The global defaults blob (canonical). |
| `PUT /api/v1/project-settings/global` | `{settings: <partial §3 blob>}` | Validate + deep-merge into global. |
| `GET /api/v1/project-settings/projects` | — | List repos that hold an override. |
| `PUT /api/v1/project-settings/projects/{repo_key}` | `{overrides: <partial §3 blob>, repo_label?}` | Upsert a per-repo override (validate + deep-merge). |
| `DELETE /api/v1/project-settings/projects/{repo_key}` | — | Revert that repo to global (drops PS **and** delegated Notify override; 404 only if neither existed). |

**Notify delegation in the routes:** an incoming blob is split — `llm`/`git_publish`/`push`/`version`
go to `project_settings_store`; the `notify` piece is written through the Notify store helpers
reused from `notify_routes` (`_write_global_settings` / `_upsert_project_override` /
`_delete_project_override`). Reads compose: the effective blob's `notify` key is filled from the
Notify store (a side-effect-free read), the rest from the project-settings store. The
`project_settings*` tables never hold a Notify blob.

### 6.1 Flutter surface
- **Model:** `project_settings_model.dart` (§3 mirror, forgiving parse).
- **Service:** `project_settings_service.dart` (typed client for the 6 endpoints — effective read,
  global + per-repo writes, sealed result types).
- **Controller:** `project_settings_controller.dart` (StateNotifier, optimistic write + revert on
  failure; mirrors the Notify controller pattern). Whole-override revert calls `DELETE` (there is no
  per-leaf delete on the server).
- **Screen:** `project_settings_screen.dart`. Sections: **Models** (LlmProfile-name entry per
  `llm.*` slot), **Git publishing** (default-branch picker, `Merge & push`/`Create PR` segmented
  control, auto-publish switch with a first-enable confirm dialog, protected-branch guard switch),
  **Notify** (routes to the existing `NotifySettingsScreen`; degrades to a disabled "coming soon"
  tile when no router — never crashes), **Phone notifications** (the 4 `push.*` toggles + quiet
  hours). In per-project mode every field shows an "Inheriting global · Override" chip with revert.
- **Route:** `routePath = '/settings/project'`, `routeName = 'projectSettings'` (registered in
  `pockethands/lib/app.dart`). Scope is by query param: absent/empty `repo` ⇒ **global** scope
  (`repoKey == null`); a present `repo` ⇒ **per-repo override** scope. (Query-param, not path-param,
  because repo names contain `/`.)
- **Entry points:** an AppBar settings action on `project_detail_screen.dart` (per-repo) and a
  "Project defaults (global)" row in the Settings Hub's AI & Agents section (global).

---

## 7. Deploy runbook addendum — WSL rebuild + new endpoints

> The authoritative living deploy runbook is `~/notes/openhandapp/POCKETHANDS_DEPLOY_RUNBOOK.md`
> §2.5 ("Drop patches into `.pockethands-patches/v0/`, rebuild image, restart"). That file is
> outside this repo; this section is the in-repo addendum the WSL rebuild should fold in. Same
> overlay-only / human-triggers-rebuild rule as the Notify feature.

**WSL-only rule (PRD §4 / AGENTS.md rule 1):** the Python overlay is committed under
`.pockethands-patches/v0/...`. The loop NEVER ssh-edits live server files. A human triggers the WSL
rebuild; the Dockerfile already `COPY`s the overlay over the upstream tree at build time.

### 7.1 New overlay files to ship (server)
```
.pockethands-patches/v0/openhands/server/push/project_settings_schema.py   # §3 schema: validator + effective-merge
.pockethands-patches/v0/openhands/server/push/project_settings_store.py    # store: global blob + per-repo overrides, repo_key normalisation
.pockethands-patches/v0/openhands/server/push/project_settings_routes.py   # the 6 endpoints (notify delegated)
.pockethands-patches/v0/openhands/server/push/models.py                    # + ProjectSettings, ProjectSettingsOverride tables
.pockethands-patches/v0/openhands/app_server/app.py                        # include_router(project_settings_router)
```
Tests (run WSL-side or in any env with SQLAlchemy/FastAPI):
```
.pockethands-patches/v0/tests/push/test_project_settings_schema.py
.pockethands-patches/v0/tests/push/test_project_settings_store.py
.pockethands-patches/v0/tests/push/test_project_settings_routes.py
```

### 7.2 New tables (auto-created by the existing per-user metadata create-all)
- `project_settings` — keyed `user_id` (global blob, `settings_json`).
- `project_settings_overrides` — keyed `(user_id, repo_key)` (per-repo `overrides_json` + `repo_label`).

Both are additive; no migration of existing data. Rollback = stop mounting the router + stop
reading the new keys (reverts to today's global-only behaviour).

### 7.3 New endpoints (smoke after rebuild, single-user)
All under `https://<host>/api/v1/project-settings`:
```
GET    /api/v1/project-settings/global
PUT    /api/v1/project-settings/global
GET    /api/v1/project-settings?repo_key=<16-hex>
GET    /api/v1/project-settings/projects
PUT    /api/v1/project-settings/projects/{repo_key}
DELETE /api/v1/project-settings/projects/{repo_key}
```
Smoke (Joseph, post-rebuild): `GET /global` returns the default posture (Create PR off,
auto-publish off, protected-branch guard on); `PUT /projects/{repo_key}` with
`{"overrides":{"git_publish":{"mode":"create_pr"}}}` then `GET ?repo_key=…` shows
`git_publish.mode == "create_pr"` with `"git_publish.mode"` in `overridden`; `DELETE` reverts it;
a `notify` sub-object in a PUT lands in the Notify store (not duplicated).

---

## 8. Acceptance mapping (PRD §7)
- **A1** Project Settings screen, reachable per-repo (project home AppBar action) + globally
  (Settings Hub row). ✔
- **A2** Per-project fields show inherit-vs-override + revert. ✔ (`overridden` flags + chips)
- **A3** `effective = global ← override` correct, verified via the effective endpoint. ✔
- **A4** Defaults: Create PR OFF, auto-publish OFF, protected-branch guard ON. ✔ (§2.1)
- **A5** PRD B can read `git_publish.{default_branch,mode,auto_on_finish}`. ✔ (§4)
- **A6** Notify reused (delegated, not forked); phone-push separate + labelled. ✔ (§5)
- **A7** Per-user isolation; unknown keys / bad enums → 422. ✔ (§2.2, §1)
- **A8** `flutter analyze` clean, `flutter test` green (Mac-side). ✔

---

## 9. File map
**Server overlay** (`.pockethands-patches/v0/`):
`openhands/server/push/project_settings_schema.py`,
`openhands/server/push/project_settings_store.py`,
`openhands/server/push/project_settings_routes.py`,
`openhands/server/push/models.py` (tables),
`openhands/app_server/app.py` (mount),
`tests/push/test_project_settings_{schema,store,routes}.py`.

**Flutter** (`pockethands/lib/features/settings/project_settings/`):
`project_settings_model.dart`, `project_settings_service.dart`,
`project_settings_controller.dart`, `project_settings_screen.dart`;
route in `pockethands/lib/app.dart`; entry points in
`pockethands/lib/features/projects/project_detail_screen.dart` and
`pockethands/lib/features/settings/settings_hub/settings_hub_screen.dart`.
Tests under `pockethands/test/features/settings/project_settings/`.
