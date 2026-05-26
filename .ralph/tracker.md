# Ralph Tracker — Acceptance Checklist

> The loop picks the FIRST unchecked box every iteration. Order matters.
> Each item must be **independently verifiable** — passing tests + lint should be possible per task.
> The loop only checks a box when ALL guardrails pass for that task.

## Tasks

<!-- TASKS_START -->
- [x] FIRST_TASK: Fill this in. The PRD had no checkboxes — edit .ralph/tracker.md and add real, independently-verifiable tasks before running the loop.
- [x] T-KH-S1: Auto-detect MemPalace DB filename + schema (server). In `.pockethands-patches/v0/openhands/server/knowledge_health/router.py` add `MEMPALACE_DB_CANDIDATES`, `MEMPALACE_SCHEMA_MARKERS_CHROMA/LEGACY`, `_detect_mempalace_schema()`, cached `_resolve_mempalace_db()`, `_invalidate_resolution_cache()` + idempotent SIGHUP handler. Pytest T-KH-T1/T2/T3/T4/T5/T8 pass (PRD §1.1, §3.A, §3.C). No deploy.
- [x] T-KH-S2: Refactor `_gather_obsidian()` with mode branching (server). Add `_obsidian_mode()`, `DEFAULT_OBSIDIAN_MODE='local_only'`, `DEFAULT_OBSIDIAN_LOCAL_ONLY_SUMMARY`; rename current body to `_gather_obsidian_server_mounted()`; dispatcher branches local_only / server_mounted / mac_tailscale_probe(NotImplementedError). Pytest T-KH-T6/T7 (+T10 legacy-vault-path implies server_mounted) pass (PRD §1.3, §3.A, §8.6).
- [x] T-KH-S3: Response wrapper — `schema_version: 2` + 503 fallback (server). Add `KNOWLEDGE_HEALTH_RESPONSE_SCHEMA_VERSION = 2`; wrap the route handler in try/except (re-raise `HTTPException`, else return 503 `{schema_version, error:"knowledge_health_unavailable", detail}`); populate `mempalace.warning` candidate list when schema='unknown'. Pytest T-KH-T9 (503-on-unexpected-exception) passes (PRD §1.4, §3.A.5, §8.9).
- [x] T-KH-S4: Document 4 new env vars in `server/secrets/openhands-app.env.example` (server). Append (do not modify existing) the commented block for `OH_OBSIDIAN_MODE`, `OH_OBSIDIAN_VAULT_PATH`, `OH_MEMPALACE_DB_PATH`, `OH_MEMPALACE_PALACE_PATH` per §4.A. No inline secrets. Existing tests still pass (PRD §4.A).
- [x] T-KH-S5: Update systemd unit template (server). Add the 4 `-e OH_*=${OH_*}` lines alphabetically into the `docker run` block of the openhands-app systemd template (grep for exact path); verify with `systemd-analyze --user verify` on a rendered copy with empty env subs (PRD §4.C).
- [x] T-KH-S6: Idempotent env-update script (server, NEW). Write `.pockethands-patches/v0/server/scripts/apply_knowledge_health_env.sh` (SSH→WSL, append-if-absent the 4 keys to live `~/openhands-app.env`, keep mode 0600 claude:claude, never print file contents, exit 0/1) + test `.pockethands-patches/v0/tests/scripts/test_apply_knowledge_health_env.sh` (T-KH-D1: 4 keys appear with defaults, 2nd run is a no-op, exit 0; SSH layer mocked) (PRD §4.B).
- [ ] T-KH-S7: Build image v21 + deploy + smoke test (server, FINAL deploy). SSH WSL, run overlay image build, retag `v21`, update `POCKETHANDS_IMAGE`, `systemctl --user daemon-reload && systemctl --user restart openhands-app`. Smoke T-KH-D2: in-container + external curl returns 200 with `schema_version=2`, `obsidian.mode="local_only"`, `mempalace.schema_detected="chroma"`, `drawer_count>0`; `journalctl` clean. Rollback target = v20 (PRD §4.E, §7). [Requires live WSL access — may be skip-forward-blocked.]
- [x] T-KH-F1: Flutter response model v2 + tolerant v1 (client). In `pockethands/lib/features/settings/knowledge_health/knowledge_health_service.dart` add `schemaVersion`, obsidian `mode/reachable/summary`, mempalace `schemaDetected/wingCount`; make legacy fields nullable; `fromJson` tolerates missing keys + unknown enum→`unknown` variant; Refresh sends `Cache-Control: no-store`. Test T-KH-F2 (v1 parses without crash) passes; `dart analyze` clean (PRD §5.A).
- [x] T-KH-F2: Flutter screen chip-color matrix + info dialog (client). In `knowledge_health_screen.dart` add `_chipColorForObsidian()` + `_chipColorForMempalace()` per the §5.B matrix; info icon + `SimpleDialog` (strings in new `knowledge_health_strings.dart`); no widget-tree restructure. Widget tests T-KH-F1/F3/F4 pass; `flutter test test/features/settings/knowledge_health/` all green; `flutter analyze` clean (PRD §5.B, §5.C).
- [ ] T-KH-F3: Live verification on emulator (client, smoke). Via Marionette open Settings → Knowledge Store Health, tap Refresh; confirm Obsidian = green "local-only" and MemPalace = green with drawer_count>0. Save screenshot `docs/test-reports/screenshots/2026-05-27-knowledge-health-after-v21.png` + a "verified" note in the iter's `verification.md` (PRD §7 T-KH-F3, §6.15). [Requires running emulator + deployed v21 — may be skip-forward-blocked.]
- [x] T-KH-X1: Sentinel review + Obsidian AI-Capture + docs (cross-cutting). Run `sentinel_review` on the full diff (address findings; re-review cap 2). Write `Inbox/AI-Captures/openhandapp-knowledge-health-fix-2026-05-27.md` (bug-trace from §0.1, 3 root causes, fix shape, future-Ralph tip) and `docs/KNOWLEDGE_HEALTH_FIX.md` (PRD §7 T-KH-X1).
- [ ] FOLLOW-UP: publish the AI-Capture to Obsidian `Inbox/AI-Captures/openhandapp-knowledge-health-fix-2026-05-27.md` once the Obsidian local REST API is reachable (it was down during iter-010 — `fetch failed`). Verbatim source content is committed at `docs/ai-captures/openhandapp-knowledge-health-fix-2026-05-27.md`.
<!-- TASKS_END -->

## When all boxes are checked

The loop will:
1. Run a final full-suite test + lint pass.
2. Commit a "ralph: all tasks complete" message.
3. Write a summary to `.ralph/SUMMARY.md` with stats.
4. Exit cleanly. The driver sees zero unchecked tasks and stops spawning iters.
