# Ralph Tracker — Acceptance Checklist

> The loop picks the FIRST unchecked box every iteration. Order matters.
> Each item must be **independently verifiable** — passing tests + lint should be possible per task.
> The loop only checks a box when ALL guardrails pass for that task.

## Tasks

<!-- TASKS_START -->
- [x] FIRST_TASK: Fill this in. The PRD had no checkboxes — edit .ralph/tracker.md and add real, independently-verifiable tasks before running the loop.

### Milestone S — Server Notify settings store + sync API (overlay patch, Python; foundation — unblocks everything)
- [ ] T-S1: Add `notify_settings` + `notify_project_settings` SQLAlchemy models to `.pockethands-patches/v0/openhands/server/push/models.py` (same Base, created via existing `init_db()` create_all). Pytest under `.pockethands-patches/v0/tests/`: create/upsert a row, per-user isolation (user A cannot see user B's row).
- [ ] T-S2: Add `_require_notify_user` dual-auth dependency (try `gck_` key → user_id via existing `_require_api_key_user`, else fall back to JWT `get_user_auth`) in `notify_routes.py`. Pytest: gck path resolves user, JWT path resolves user, neither → 401, client-supplied user_id → 422 (`extra="forbid"`).
- [ ] T-S3: Settings schema validator (§3.4) + deep-merge (global ← per-repo override) helpers. Pytest: unknown top-level key rejected, bad enum/time-window rejected, deep-merge correctness.
- [ ] T-S4: Implement `GET/PUT /api/v1/notify/settings`, `GET/PUT/DELETE /api/v1/notify/settings/projects[/{repo_key}]`, `PATCH /api/v1/notify/keys/{id}` in `notify_routes.py`. Pytest: full isolation matrix (A cannot read/write/rename B's rows/keys), `extra="forbid"` → 422, merged blob returned.
- [ ] T-S5: Mount the new routes on the real `.pockethands-patches/v0/openhands/app_server/app.py` factory (not the deprecated shim). Pytest: routes reachable via FastAPI TestClient on the app factory.

### Milestone C — CLI auto-push + config (P1, TypeScript, zero-dep)
- [ ] T-C1: New `tools/gocode-notify/src/commit_message.ts` — deterministic fallback template (§2.3) + path-based `<type>` inference (docs/test/chore/feat). Unit tests over a diff/stat fixture (no network, no git).
- [ ] T-C2: Extend `commit_message.ts` — local-summariser resolution chain (settings.command → source autodetect → ollama), output sanitiser (strip fences/preambles, clamp subject ≤72), 8s hard cap, fallback on fail. Tests with an injected fake summariser command.
- [ ] T-C3: New `tools/gocode-notify/src/push.ts` `push-on-stop` git flow (inject a fake git runner): gate-off no-op, clean-tree no-op, branch guard (protected → skip), FF push, non-FF → `error` notification, never `--force`, always exit 0. Tests stub git + `send`.
- [ ] T-C4: `repo_key` derivation (§2.5): sha256 of normalised `origin` url (ssh↔https equivalence, strip `.git`, lowercase) [:16]; `local:<basename>` fallback when no origin. Unit tests for equivalence + no-origin.
- [ ] T-C5: New `tools/gocode-notify/src/config.ts` + `settings.ts` — `config get|set|pull` → server, local cache with 60s TTL, key validation against schema (reject unknown keys with helpful list). Tests stub fetch + fs.
- [ ] T-C6: `on-stop` dispatcher in `cli.ts` + rewire Cursor/Claude hooks (`cursor.ts`, `claude.ts`); update uninstall markers to match BOTH old (`send --source …`) and new (`on-stop … --source …`) command strings. Tests: idempotent install, single notification per turn, clean uninstall of old + new.

### Milestone A — Flutter Notify settings surface
- [ ] T-A1: `pockethands/lib/features/settings/notify/notify_settings.dart` model (mirror §3.4) + `notify_settings_service.dart` (GET/PUT settings, projects, rename key). Tests: forgiving JSON parse, partial writes.
- [ ] T-A2: `notify_settings_controller.dart` (StateNotifier, optimistic update + revert-on-error). Unit tests.
- [ ] T-A3: `NotifySettingsScreen` — status header (paired/reachable/permission + Send-test-push + health dot), auto-push group (first-enable confirm dialog, branch guard warning, commit-message picker). Widget tests.
- [ ] T-A4: What-gets-notified group (per-kind toggles + min-duration picker) + quiet-hours group (enable + start/end TimePicker + tz). Widget tests incl. pickers.
- [ ] T-A5: Connected-machines inline (rename via `PATCH /notify/keys/{id}` + revoke) + `NotifyProjectOverridesScreen` (list/edit/remove per-repo overrides). Widget tests.
- [ ] T-A6: Discoverability — promote/rename hub section to "GoCode Notify" at top of `settings_hub_screen.dart`, home-screen card/chip affordance, register route in `app.dart`. Widget tests for hub + home affordance.
- [ ] T-A7: Chat app-bar branch chip (D3) + branch picker bottom sheet (wire `/git/branches/search`, free-text fallback, muted-when-off deep-link). Widget tests incl. off-state deep-link.

### Milestone P2 — Server-side sandbox auto-push (overlay patch, Python)
- [ ] T-P1: Locate/define the sandbox turn-completion hook; gate on `notify_settings`; run the §2.1 git flow (steps 3–9) inside the user's sandbox repo (FF-only, branch guard, no force). Pytest with a fake git + temp repo + isolation test. If it requires upstream OpenHands changes not doable as an overlay, mark DEFERRED per §9 with the exact hook + runbook param.
- [ ] T-P2: Server commit-message generation via the user's active LLM profile + deterministic fallback (§2.3 template). Pytest with a stubbed LLM client.

### Milestone D — Docs + deploy
- [ ] T-D1: `/docs/GOCODE_NOTIFY_AUTO_PUSH_AND_SYNC.md` — architecture, the two push surfaces, settings schema, safety posture.
- [ ] T-D2: Update `tools/gocode-notify/README.md` (new commands, auto-push, config) + `pockethands/docs/POCKETHANDS_DEPLOY_RUNBOOK.md` (new endpoints, overlay rebuild flow, Dockerfile version bump if needed).
- [ ] T-D3: [User-blocking — needs human WSL access] Joseph manual-smoke runbook: enable auto-push on a test repo from the app → finish a Cursor turn → verify commit + push + phone notification with AI message; flip a setting from CLI → verify in app; flip from app → verify next dev-machine turn honours it.
<!-- TASKS_END -->

## When all boxes are checked

The loop will:
1. Run a final full-suite test + lint pass.
2. Commit a "ralph: all tasks complete" message.
3. Write a summary to `.ralph/SUMMARY.md` with stats.
4. Exit cleanly. The driver sees zero unchecked tasks and stops spawning iters.
