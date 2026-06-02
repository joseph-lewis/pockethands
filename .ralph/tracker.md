# Tracker — GOCODE_NOTIFY_ENHANCEMENT_PRD_2026-06-02

## Milestone S — Server settings store + API

- [x] T-S1: `notify_settings` + `notify_project_settings` models in `push/models.py` (+ `init_db` create_all). Pytest: create/upsert/isolation.
- [x] T-S2: `_require_notify_user` dual-auth dependency (gck OR JWT → user_id). Pytest: gck path, JWT path, neither → 401, forged user_id → 422.
- [x] T-S3: Settings schema validator (§3.4) + merge logic (global ← override). Pytest: unknown key rejected, bad enum rejected, deep-merge correctness.
- [x] T-S4: `GET/PUT /notify/settings`, `GET/PUT/DELETE /notify/settings/projects`, `PATCH /notify/keys/{id}`. Pytest: full isolation matrix, `extra="forbid"` → 422.
- [x] T-S5: Mount the routes on the REAL `app_server/app.py`. Pytest: routes reachable on the app factory.

## Milestone C — CLI auto-push + config (P1)

- [x] T-C1: `commit_message.ts`: deterministic fallback template + path-based `<type>` inference. Unit tests (pure function over diff/stat fixture).
- [x] T-C2: `commit_message.ts`: local-summariser resolution chain + sanitiser + 8s cap + fallback. Tests with injected fake summariser command.
- [x] T-C3: `push.ts` `push-on-stop`: git flow (inject fake git runner) — gate-off no-op, clean-tree no-op, branch guard, FF push, non-FF → error notification, never-force, always-exit-0.
- [x] T-C4: `repo_key` derivation (§2.5) + normalisation. Unit tests for ssh/https equivalence + no-origin fallback.
- [x] T-C5: `config.ts` `config get|set|pull` → server; local cache + 60s TTL; key validation. Tests stub fetch + fs.
- [x] T-C6: `on-stop` dispatcher + rewire Cursor/Claude hooks (`cursor.ts`, `claude.ts`) + update uninstall markers. Tests: idempotent install, single notification per turn, clean uninstall of both old and new installs.

## Milestone A — Flutter Notify settings surface

- [x] T-A1: `notify_settings.dart` model (mirror §3.4) + `notify_settings_service.dart` (GET/PUT, projects, rename key). Tests: parse forgiving JSON, partial writes.
- [x] T-A2: `notify_settings_controller.dart` (StateNotifier, optimistic + revert).
- [x] T-A3: `NotifySettingsScreen` — status header, auto-push group (+ first-enable confirm dialog + branch guard warning), commit-message picker. Widget tests.
- [x] T-A4: What-gets-notified (per-kind + min-duration) + quiet-hours group. Widget tests incl. time pickers.
- [x] T-A5: Connected machines inline (rename + revoke) + per-project overrides screen. Widget tests.
- [x] T-A6: Discoverability: promote/rename hub section, home-screen card/chip, route registration. Widget tests for the hub + home affordance.
- [x] T-A7: Chat app-bar branch chip + branch picker bottom sheet (wire `/git/branches/search`, free-text fallback, muted-when-off state). Widget tests incl. off-state deep-link.
- [x] FOLLOW-UP (T-A7): plumb the conversation's stable `repo_key`/`repo_label`/`repo_full_name` into `ChatBranchChip` (chat_screen.dart) so the chip reads/writes the PER-REPO `auto_push.default_branch` override (PRD §2.5/§5.3) instead of the global default. The chip already accepts these params — the chat screen currently passes none because conversation→repo identity isn't fetched yet.

## Milestone P2 — Server sandbox auto-push

- [x] T-P1: Locate/define sandbox turn-completion hook; gate on `notify_settings`; run §2.1 git flow inside sandbox. Pytest with fake git + temp repo; isolation test.
- [ ] T-P2: Server commit-message generation via active LLM profile + deterministic fallback. Pytest with stubbed LLM client.

## Milestone D — Docs + deploy

- [ ] T-D1: `/docs` summary `GOCODE_NOTIFY_AUTO_PUSH_AND_SYNC.md` (architecture, two surfaces, settings schema, safety posture).
- [ ] T-D2: Update `tools/gocode-notify/README.md` (new commands, auto-push, config) + `pockethands/docs/POCKETHANDS_DEPLOY_RUNBOOK.md` (new endpoints, rebuild flow).
- [ ] T-D3: Joseph manual-smoke runbook: enable auto-push on test repo from app → finish Cursor turn → verify commit + push + phone notification with AI message; flip setting from CLI → verify in app; flip from app → verify next dev-machine turn honours it.
