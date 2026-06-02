<!--
  GoCode — Project Settings PRD (per-project + global defaults home)
  Author: human + Cursor (context-gathering session 2026-06-02)
  Runner: intended for a claude-tmux Ralph loop on the Mac.
  Builds the SETTINGS FOUNDATION that the Unified-Chat+Autopilot PRD (B) reads.
  Queue order: this PRD (C) ships BEFORE PRD B.
  Wire identifiers stay as-is; user-facing "Ralph" reads "Autopilot" (per PRD B rename).
-->

# GoCode — Project Settings PRD

**Date:** 2026-06-02
**Status:** planned
**Scope:** `pockethands/` Flutter client + additive server overlay (per-project settings store + API)
**Depends on:** nothing hard. **Depended on by:** PRD B (Unified Chat + Autopilot) reads the
git-publish defaults + default branch this PRD owns. **Sibling:** GoCode Notify PRD already ships
a per-repo Notify settings store (`NotifyProjectSettings`) — this PRD GENERALISES that pattern to
a real per-project settings home and surfaces it (plus Notify) in one place.

---

## 0. TL;DR

Today GoCode has **global/user settings only** (the Settings Hub: LLM profiles, MCP, system
prompt, rules, etc., stored server-side per-user in `~/.openhands/users/<id>/settings.json`).
There is **no project-level settings screen** anywhere. The only per-project concept that exists
server-side is the GoCode Notify per-repo override (`NotifyProjectSettings`), and the app doesn't
consume it yet.

This PRD adds a **Project Settings** surface — both a **global default** layer and a
**per-project (per-repo) override** layer, with `effective = global ← project override` deep-merge
(the exact pattern Notify already uses). It controls:

- **Default LLMs** (default model, default Autopilot model, oracle / oracle-prime / sentinel
  models) — surfaced per-project as overrides of the existing global values.
- **Default git target branch** (per-project; remembered + overridable — feeds PRD B's merge sheet).
- **Git publish mode** — `Merge & push` (default) vs `Create PR` (**OFF by default**) — feeds PRD B.
- **Auto-publish on Autopilot finish** (`git_publish.auto_on_finish`, OFF by default) — feeds PRD B §11.6.
- **Notification settings** — both the **GoCode Notify** auto-push/stop-hook settings (reusing the
  Notify schema) AND the **phone push** settings (Autopilot finish/halt/question, chat replies),
  at global + per-project scope.

It does NOT change the loop engine, auth, or isolation. It is additive: a new settings store
dimension + a new Flutter surface that reads/writes it.

---

## 1. Background (verified 2026-06-02)

### 1.1 What exists (global, server-side per-user)
- Settings Hub: `pockethands/lib/features/settings/settings_hub/settings_hub_screen.dart` indexes
  ~11 sections (LLM Profiles, System Prompt, Rules-Global, MCP, MCP Catalog, Agent Config Sync,
  Knowledge Health, Memory, Linked Providers, Connect/Connected Agents, Server).
- Default model knobs: `llm_profiles/llm_profiles_screen.dart` hosts "Default Autopilot Model"
  (formerly "Default Ralph Wiggums Loop Model"), "Autopilot oracle model", "Oracle Prime model",
  "Default Sentinel Review Model". Model + read/write in
  `settings/system_prompt/settings_service.dart` (`UserSettings`).
- Persistence: server-side per-user `~/.openhands/users/<id>/settings.json` via `GET/POST
  /api/v1/settings` (`agent_settings_diff` deep-merge). `FileSettingsStore`. NOT shared_preferences.

### 1.2 What exists (per-project, server-side — Notify only)
- `.pockethands-patches/v0/openhands/server/push/notify_settings_schema.py` — Notify schema
  (`kinds`, `min_duration_seconds`, `quiet_hours`, `auto_push`, `commit_message`) + global←override merge.
- `.pockethands-patches/v0/openhands/server/push/notify_routes.py` — `GET/PUT /api/v1/notify/settings`,
  `GET /notify/settings/projects`, `PUT/DELETE /notify/settings/projects/{repo_key}`.
- `NotifyProjectSettings` model keyed `(user_id, repo_key)`. The Flutter Notify settings UI is being
  built by the running Notify PRD (`NotifySettingsScreen`, `notify_settings.dart`).

### 1.3 What does NOT exist
- No project settings screen/model in Flutter.
- No general (non-Notify) per-project settings store server-side.
- No git-publish defaults (branch / mode / auto-on-finish) anywhere — PRD B needs them.

---

## 2. Goals & non-goals

### Goals
- **G1.** A **Project Settings** screen reachable from a project (and from the Settings Hub) that
  edits per-project overrides, with a clear "inheriting global default" indicator per field.
- **G2.** A **global defaults** layer for the same fields (so a per-project override is optional).
- **G3.** `effective = global ← project override` deep-merge, surfaced to the app and to PRD B.
- **G4.** Own the git-publish defaults (default branch, mode=merge_push|create_pr [create_pr OFF
  by default], auto_on_finish [OFF by default]) that PRD B consumes.
- **G5.** Surface Notify + phone-push settings at both scopes (reuse the Notify schema; don't fork it).
- **G6.** Per-project default LLM overrides (model, autopilot, oracle, oracle-prime, sentinel).

### Non-goals
- **NG1.** No change to the loop engine, supervisor, queue, auth, or isolation.
- **NG2.** No rename of wire identifiers (consistent with PRD B: display says "Autopilot").
- **NG3.** Not re-implementing the Notify schema — reuse `notify_settings_schema.py`.
- **NG4.** The actual git merge/push/PR ACTIONS live in PRD B; this PRD only owns the DEFAULTS.

---

## 3. The project-settings schema

A single JSON blob per scope. `effective = deep_merge(global, project_override_for_repo_key)`.
`null`/absent at the project scope = "inherit global"; `null`/absent at global = the documented default.

```jsonc
{
  "version": 1,
  // --- Default LLMs (mirror the global UserSettings fields; per-project override) ---
  "llm": {
    "default_profile": null,              // name of an LlmProfile, or null=inherit
    "default_autopilot_profile": null,    // formerly default_ralph_runner_profile
    "autopilot_oracle_profile": null,     // formerly default_ralph_oracle_profile
    "autopilot_oracle_prime_profile": null,
    "sentinel_review_profile": null
  },
  // --- Git publish defaults (PRD B reads these) ---
  "git_publish": {
    "default_branch": null,               // e.g. "main"/"dev"; null = repo HEAD branch
    "mode": "merge_push",                 // "merge_push" (default) | "create_pr"  (create_pr OFF by default)
    "auto_on_finish": false,              // auto Merge&push (or PR) when an Autopilot loop finishes. OFF by default.
    "allow_protected_branch": false       // branch guard: allow auto/direct publish to main/master. OFF by default.
  },
  // --- Notify (auto-push stop-hook) — REUSE the Notify schema, do not fork ---
  "notify": { /* exactly the shape of notify_settings_schema.py (auto_push, commit_message, quiet_hours, kinds, min_duration_seconds) */ },
  // --- Phone push (distinct from Notify stop-hook): chat replies + loop events ---
  "push": {
    "autopilot_finished": true,
    "autopilot_halted": true,
    "autopilot_question": true,
    "chat_reply": true,
    "quiet_hours": null                   // {start,end,tz} or null
  }
}
```

> **Why `notify` and `push` are separate (the user asked):** they are two different transports
> with different triggers. **`notify`** = the GoCode Notify *stop-hook* on a dev machine / server
> sandbox that fires AFTER a turn finishes and (optionally) auto-pushes git — it's about the
> *coding-agent loop's git lifecycle*. **`push`** = Firebase phone notifications for *app-side*
> events (an Autopilot loop finished/halted/asked a question; a chat reply arrived). A user may
> want phone pings for loop events but NOT want auto-push-to-git, or vice versa. Keep both, clearly
> labelled, at both scopes. The Notify schema is reused verbatim under `notify`; `push` is new here.

### 3.1 Defaults (the authoritative default posture)
- `git_publish.mode = "merge_push"` — **Create PR is OFF by default** (per the user: 90% of repos
  want direct merge+push; PR is the team/commercial-repo exception).
- `git_publish.auto_on_finish = false` — explicit tap by default; opt-in to auto-publish.
- `git_publish.allow_protected_branch = false` — never auto/direct-publish to main/master unless on.
- All `llm.*` = `null` (inherit the existing global model settings).

---

## 4. Server: per-project settings store + API (additive overlay)

> **WSL-only rule:** the Python overlay is committed under `.pockethands-patches/v0/...`; the human
> triggers the WSL rebuild (runbook §2.5). The loop must NOT ssh-edit live server files.

### 4.1 Store
- Reuse the per-user `FileSettingsStore` root (`~/.openhands/users/<id>/`). Add a `project_settings`
  store: global blob at `agent_settings.project_defaults` (or a sibling key) + per-repo overrides
  keyed by `repo_key` (same normalisation as Notify's `repo_key`, §2.5 of the Notify PRD — ssh/https
  equivalence). Mirror Notify's `NotifyProjectSettings` storage so the two are consistent.
- Deep-merge helper `effective_project_settings(user_id, repo_key)` = `global ← override`.

### 4.2 API (NEW, additive)
| Endpoint | Body | Action |
|---|---|---|
| `GET /api/v1/project-settings?repo_key=…` | — | Return **effective** (merged) settings for the repo (+ which fields are overridden vs inherited). |
| `GET /api/v1/project-settings/global` | — | Return the global defaults blob. |
| `PUT /api/v1/project-settings/global` | partial blob | Deep-merge into global defaults. |
| `GET /api/v1/project-settings/projects` | — | List repos that have an override. |
| `PUT /api/v1/project-settings/projects/{repo_key}` | partial blob | Upsert a per-repo override (deep-merge). |
| `DELETE /api/v1/project-settings/projects/{repo_key}` | — | Revert that repo to global. |

- Per-user isolation enforced (user_id from auth only; `extra="forbid"`; validator rejects unknown
  keys / bad enums — same posture as Notify routes).
- For the `notify` sub-object, DELEGATE to the existing Notify store/validator rather than
  duplicating (single source of truth). `project-settings` composes Notify + the new `llm`/`git_publish`/`push`.

---

## 5. Flutter: the Project Settings surface

### 5.1 Entry points
- A **"Project settings"** row on `project_detail_screen.dart` (the project home) → opens the
  per-project screen scoped to that repo.
- A **"Project defaults (global)"** row in the Settings Hub → opens the same screen in global mode.

### 5.2 Screen — `project_settings_screen.dart`
Grouped sections, each field showing an **"Inheriting global · Override"** affordance in per-project
mode (tap to override; revert clears the override):
- **Models** — default model, **Default Autopilot Model**, oracle, oracle-prime, sentinel
  (reuse the `llm_profiles` pickers; per-project these write the `llm.*` overrides).
- **Git publishing** — default target branch (picker, free-text fallback); **Publish mode**
  segmented `Merge & push` / `Create PR` (default Merge & push); **Auto-publish when Autopilot
  finishes** SwitchListTile (OFF default, first-enable confirm dialog explaining it pushes code
  automatically); **Allow publishing to protected branches** (OFF, guarded).
- **Notify (auto-push / stop hook)** — embed/route to the Notify settings surface the Notify PRD
  builds (`NotifySettingsScreen`), scoped to this repo. Do NOT rebuild it.
- **Phone notifications** — the `push.*` toggles (loop finished/halted/question, chat reply, quiet hours).

### 5.3 Client
- NEW `pockethands/lib/features/settings/project_settings/project_settings_service.dart` — typed
  client for the §4.2 endpoints (effective read, global + per-repo writes), forgiving JSON parse.
- NEW `project_settings_controller.dart` — StateNotifier, optimistic + revert (mirror the Notify
  controller pattern T-A2).
- NEW `project_settings_model.dart` — the §3 schema mirror.

---

## 6. Tasks

> Ordered implement → test → verify. Python tasks are OVERLAY edits (`.pockethands-patches/v0/...`);
> human triggers the WSL rebuild. Dart tasks are Mac-side.

### Phase 1 — Server store + API (overlay)
- [ ] Add `project_settings_schema.py` (§3 schema: `version`, `llm`, `git_publish`, `push`; `notify` delegated to the Notify schema) with a validator (reject unknown keys / bad enums) + `effective_project_settings(global, override)` deep-merge. Pytest: defaults, deep-merge correctness, unknown-key/bad-enum rejection.
- [ ] Add the per-project settings store (global blob + per-repo overrides keyed by normalised `repo_key`, reusing the Notify `repo_key` normalisation) on the per-user `FileSettingsStore` root. Pytest: upsert/read/delete, ssh/https repo_key equivalence, per-user isolation.
- [ ] Add the 6 `/api/v1/project-settings*` endpoints (§4.2), delegating the `notify` sub-object to the existing Notify store/validator (no duplication). Per-user isolation, `extra="forbid"`. Mount on the app factory. Pytest: full isolation matrix, effective-merge endpoint returns overridden-vs-inherited flags.

### Phase 2 — Flutter model + client + controller
- [ ] Add `project_settings_model.dart` (§3 mirror, forgiving parse) + `project_settings_service.dart` (effective read, global + per-repo writes). Unit tests: parse partial/forgiving JSON, partial writes, inherit-vs-override flags.
- [ ] Add `project_settings_controller.dart` (StateNotifier, optimistic + revert). Unit tests for optimistic write + revert on failure.

### Phase 3 — Flutter screen
- [ ] Add `project_settings_screen.dart` with the Models + Git publishing sections (§5.2): default-branch picker, publish-mode segmented (default Merge & push), auto-publish switch with first-enable confirm dialog, protected-branch guard switch. Per-project mode shows "Inheriting global · Override" per field with revert. Widget tests: override + revert, first-enable confirm, default posture (Create PR off, auto-publish off).
- [ ] Wire the Notify section to route to the Notify PRD's `NotifySettingsScreen` scoped to the repo (do NOT rebuild Notify UI); add the Phone-notifications `push.*` toggles + quiet hours. Widget tests for the push toggles. Degrade gracefully if the Notify screen isn't present yet (show a "coming soon"/disabled row, never crash).
- [ ] Add entry points: "Project settings" row on `project_detail_screen.dart` (per-repo) + "Project defaults (global)" row in `settings_hub_screen.dart` (global mode) + route registration. Widget tests for both entry points opening the right scope.

### Phase 4 — Docs + gate
- [ ] `/docs` summary `GOCODE_PROJECT_SETTINGS_SUMMARY.md` (schema, scopes, effective-merge, the git-publish defaults PRD B reads, the notify-vs-push distinction). Update the deploy runbook with the new endpoints + WSL rebuild note.
- [ ] Final gate: `flutter analyze` clean + `flutter test` green across `pockethands/`; the effective-settings endpoint returns correct merged values for a repo with and without an override; PRD B's documented fallback keys (`git_publish.default_branch`, `git_publish.mode`, `git_publish.auto_on_finish`) are present and readable via `GET /api/v1/project-settings?repo_key=…`.

---

## 7. Acceptance criteria
- **A1.** A Project Settings screen exists, reachable per-repo (project home) and globally (Settings Hub).
- **A2.** Per-project fields clearly show inherit-vs-override and can be reverted to global.
- **A3.** `effective = global ← project override` is correct (verified via the effective endpoint).
- **A4.** Defaults: Create PR OFF, auto-publish OFF, protected-branch guard ON (publish disallowed) — by default.
- **A5.** PRD B can read `git_publish.{default_branch,mode,auto_on_finish}` for a repo.
- **A6.** Notify settings are reused (not forked); phone-push settings are separate and labelled.
- **A7.** Per-user isolation holds; unknown keys / bad enums rejected (422).
- **A8.** `flutter analyze` clean, `flutter test` green.

## 8. Risks & mitigations
- **R1 — Schema drift vs Notify.** Mitigated by delegating the `notify` sub-object to the existing Notify store/validator instead of copying it.
- **R2 — PRD ordering.** This PRD (C) is queued BEFORE PRD B so B can read the git-publish defaults. If reordered, B has documented fallbacks (§11) and never hard-blocks.
- **R3 — Editing live WSL Python.** Overlay-only; human triggers rebuild (runbook §2.5).
- **R4 — Confusing notify vs push.** Mitigated by explicit labels + the §3 explanation; the screen groups them separately.

## 9. Rollback
- Fully additive (new store dimension + new endpoints + new screen). Removing the screen route +
  not reading the new keys reverts to today's global-only behaviour. No existing data is migrated
  or destroyed.
