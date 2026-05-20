# Ralph Tracker — PocketHands Agent Self-Provisioning (Option D / v2)

> The loop picks the FIRST unchecked box every iteration. Order matters.
> Each item must be **independently verifiable** — its exit-criteria from `prd.md` is the gate.
> The loop only checks a box when the task's exit criteria from `prd.md` are met AND any hard-gate preconditions from `guardrails.md` are satisfied.
>
> **PRD:** `.ralph/prd.md` (mirror of `/Users/bigsms/notes/openhandapp/POCKETHANDS_AGENT_PROVISIONING_PLAN.md`)
> **Companion plan (already complete):** `/Users/bigsms/notes/openhandapp/POCKETHANDS_REMAINING_WORK_PLAN.md` — see `.ralph.20260519-123433-server-remaining/SUMMARY.md` for the closed-loop record.
>
> **Topology:**
> - This Mac repo is the control plane + Flutter source.
> - WSL host (`MVRAdmin@100.74.102.102` → `wsl -d Ubuntu-24.04 --user claude`) runs the openhands-app + MCP containers.
> - Windows host (`MVRAdmin@100.74.102.102`) runs Obsidian.app.
> - All audit / progress notes go to `/Users/bigsms/notes/openhandapp/AP_*.md` (`AP_` prefix distinguishes from sibling plan).
> - Server overlay patches: `.pockethands-patches/v0/openhands/...` (Mac) → SCP to WSL `/home/claude/openhands-build/current/patches/v0/openhands/...` → image tags bump v7 → v8 → v9.
> - Three tasks (T-AP-F2b/F2c/F2d) are marked PRE-DONE per PRD §13 (verified 2026-05-19); loop must still re-verify idempotency on first touch.

## Tasks

<!-- TASKS_START -->
- [x] **T-AP-A0** — Pre-flight environment checks (RALPH-AUTOMATED, MUST RUN FIRST). Run the verification block from PRD §4 T-AP-A0 verbatim. HALT-AND-REPORT on any failure — do NOT proceed to A1 if any check is red. DONE when the script emits `PREFLIGHT-GREEN` to `/Users/bigsms/notes/openhandapp/RALPH_PROGRESS.md`.
- [x] **T-AP-A1** — Create private GitHub repo for PocketHands per PRD §4 T-AP-A1. Use `gh repo create` non-interactively (`--confirm` / `--source . --private --remote origin`). DONE when `git remote get-url origin` returns the new URL AND `gh repo view` succeeds.
- [x] **T-AP-A2** — Update `.gitignore` to exclude Ralph + secrets per PRD §4 T-AP-A2. DONE when `.gitignore` contains all required entries from the PRD's heredoc.
- [x] **T-AP-A3** — Write the root `AGENTS.md` per PRD §4 T-AP-A3 (canonical agent-instructions file, verbatim heredoc). DONE when `AGENTS.md` exists at repo root and contains the required section headings.
- [x] **T-AP-A4** — First commit + push to GitHub per PRD §4 T-AP-A4. DONE when `git log origin/HEAD..HEAD` is empty (push succeeded) AND PRD-listed paths appear on the remote.
- [x] **T-AP-A5** — Switch default branch to `main`, push it per PRD §4 T-AP-A5. DONE when `gh api repos/{owner}/{repo} -q .default_branch` returns `main`.
- [x] **T-AP-B1** — Copy `~/.cursor/` global configs into `.cursor/` at repo root per PRD §5 T-AP-B1. Include the §5 "Security note — mcp.json contains live tokens" subsection (keys must NOT be committed in plaintext). DONE when `.cursor/{mcp.json.example,rules/,skills/,skills-cursor/}` exists with the structure PRD specifies and `.cursor/mcp.json` is either redacted or `.gitignore`d.
- [x] **T-AP-B2** — Copy `~/.claude/` global configs into `.claude/` at repo root per PRD §5 T-AP-B2. DONE when `.claude/{skills/goal/,CLAUDE.md}` (or equivalent per PRD heredoc) exists with the structure specified.
- [x] **T-AP-B3** — Create `pockethands/.openhands/microagents/` with translated rules per PRD §5 T-AP-B3 (project-docs-generation.md). DONE when the file exists with PRD-specified frontmatter + body.
- [x] **T-AP-B4** — Write the remaining 4 microagent files per PRD §5 T-AP-B4 (knowledge-and-memory.md, mcp-tool-usage-protocol.md, e2e-testing.md, sentinel.md). DONE when all 5 files exist in `pockethands/.openhands/microagents/`.
- [x] **T-AP-C1** — Single commit covering Phase B per PRD §6 T-AP-C1, push. DONE when commit lands and remote has the new paths.
- [x] **T-AP-D1** — Flutter: new `AgentConfigSyncService` per PRD §7 T-AP-D1 (signatures + tests from the heredoc). DONE when the service file compiles (`flutter analyze pockethands/lib/features/settings/agent_config_sync/`) and its unit tests pass.
- [x] **T-AP-D2** — Flutter: new `AgentConfigSyncScreen` per PRD §7 T-AP-D2. DONE when the screen file compiles and renders in `flutter analyze`.
- [x] **T-AP-D3** — Wire the screen into the Settings drawer per PRD §7 T-AP-D3. DONE when `pockethands/lib/features/settings/...` shows the new entry AND `flutter analyze` is clean.
- [x] **T-AP-E1** — Survey: read the upstream conversation-start path per PRD §8 T-AP-E1; write findings to `/Users/bigsms/notes/openhandapp/AP_SURVEY_E1.md`. DONE when that file exists with the PRD-required content (hook point, function signature to wrap, file:line refs).
- [x] **T-AP-E2** — Write the auto-import core module per PRD §8 T-AP-E2 (`.pockethands-patches/v0/openhands/server/agent_config_import/core.py`). DONE when the file exists at the spec'd path with the spec'd function signatures.
- [x] **T-AP-E2b** — Unit tests for the import core per PRD §8 T-AP-E2b. DONE when `pytest .pockethands-patches/v0/tests/agent_config_import/` is green (run inside a temporary venv per PRD).
- [x] **T-AP-E3** — Write the FastAPI router per PRD §8 T-AP-E3 (`.pockethands-patches/v0/openhands/server/agent_config_import/router.py`). DONE when the file exists with the required endpoints (`POST /api/v1/agent-config-sync/run`, `GET /api/v1/agent-config-sync/status`).
- [x] **T-AP-E4** — Register the router in `app.py` overlay per PRD §8 T-AP-E4. DONE when `.pockethands-patches/v0/openhands/app_server/app.py` imports and registers the router.
- [x] **T-AP-E5** — Conversation-start auto-trigger per PRD §8 T-AP-E5 (the "automatic on clone" hook). DONE when the hook overlay file exists and matches PRD spec.
- [x] **T-AP-E6** — Rebuild image as `:e3d9abf-patches-v7`, deploy, smoke-test per PRD §8 T-AP-E6. DONE when (a) `POCKETHANDS_IMAGE=pockethands-openhands:e3d9abf-patches-v7` in `/home/claude/openhands-app.env`; (b) `systemctl --user is-active openhands-app` = `active`; (c) the PRD's E6 smoke-test (auto-import status endpoint returns expected payload on a fresh conversation) is green.
- [x] **T-AP-F1** — Write the catalog schema doc per PRD §9 T-AP-F1 (`pockethands/mcp-catalog/SCHEMA.md`). DONE when the file exists with all PRD-required sections (Required/Optional/Forbidden fields + 2 examples).
- [x] **T-AP-F2** — Seed catalog: write 5 starter YAML files per PRD §9 T-AP-F2 (`pockethands/mcp-catalog/{sentinel,obsidian,mempalace,dbmcp,playwright}.yml`). DONE when all 5 files exist and pass the catalog schema (run the validator from T-AP-G1 in dry-run).
- [x] **T-AP-F2b** — Obsidian.app on Windows + REST API plugin (RALPH-AUTOMATED, PRE-DONE 2026-05-19). Verify idempotency: confirm Obsidian.app installed, plugin loaded, port-proxy + firewall active, HTTPS-on-27124 verified Mac↔server. If verification passes, mark box and continue. DONE when `curl -sk https://100.74.102.102:27124/vault/` returns 200 (or 401-with-auth-required, which proves the REST plugin is up).
- [x] **T-AP-F2c** — Migrate Obsidian vault Mac→Windows (RALPH-AUTOMATED, PRE-DONE 2026-05-19, just need to register the 4am backup task). Verify vault already on server (3828 files); register `ObsidianVaultBackup` daily 4am scheduled task with 30-day retention. DONE when `schtasks /query /tn ObsidianVaultBackup` (via SSH to Windows) returns the task definition.
- [x] **T-AP-F2d** — Rewrite Mac's global MCP configs to point at server (RALPH-AUTOMATED, Obsidian portion PRE-DONE 2026-05-19). Verify `~/.cursor/mcp.json` and `~/.claude.json` already rewritten for Obsidian to `https://100.74.102.102:27124`; ensure `.bak-pre-server-canonical` files exist. MemPalace portion is N/A (handled by F4b). DONE when both Mac config files contain the server URL for obsidian AND the `.bak-pre-server-canonical` backup files exist.
- [x] **T-AP-F3** — Write 3 starter Dockerfiles per PRD §9 T-AP-F3 (`pockethands/mcp-catalog/builds/{sentinel,mempalace,dbmcp}/Dockerfile`). DONE when all 3 Dockerfiles exist.
- [x] **T-AP-F4** — Populate build-injection blobs on the server (RALPH-AUTOMATED) per PRD §9 T-AP-F4. SCP `Sentinal/apps/mcp/dist/` and `alerc8/dbmcp-joelocal/` to `/home/claude/openhands-mcp/build-injections/`. DONE when `ls /home/claude/openhands-mcp/build-injections/sentinel/dist.tgz` and `ls /home/claude/openhands-mcp/build-injections/dbmcp/dbmcp-source/` both succeed on WSL.
- [x] **T-AP-F4b** — Migrate 1.5GB MemPalace data Mac→server + set up fuse-t-based mining (RALPH-AUTOMATED). SCP `~/.mempalace/` → `/home/claude/openhands-mcp/mempalace-data/` on WSL; install `fuse-t`; create launchd job for 3am `mempalace mine` against the sshfs mount. DONE when (a) server dir exists with file count matching source; (b) `launchctl list | grep mempalace` shows the job; (c) sshfs mount `~/.mempalace-remote/` works (tolerates "db locked" / "not initialised" until G6 ships per PRD §13 caveat).
- [ ] **T-AP-F4b-FOLLOWUP** — Fix MemPalace remote-mine wrapper: the `/wsl$/Ubuntu-24.04/...` UNC path is NOT exposed via Windows OpenSSH SFTP (it's a virtual SMB share, not a real filesystem). The launchd job `com.bigsms.mempalace-remote-mine` was bootstrapped successfully but the mount fails. Fix path: either (a) install OpenSSH server inside WSL (`sudo apt install openssh-server`, enable systemd-systemctl, port-forward Windows 2222→WSL:22) and update the wrapper to `claude@100.74.102.102:2222`, OR (b) move mining ONTO the server (cron inside WSL running `mempalace mine` against the local palace + rsync Mac repos onto server first). Recommended: (b) is cleaner. DONE when `tail /Users/bigsms/.mempalace/logs/remote-mine.log` shows successful mining cycles for at least 2 projects.
- [ ] **T-AP-F5** — Populate server's MCP `.env` file (RALPH-AUTOMATED) per PRD §9 T-AP-F5. Generate `/home/claude/openhands-mcp/.env` with 5 vars (SENTINEL_API_TOKEN, OBSIDIAN_API_KEY, MSSQL_*, OBSIDIAN_WRITE_ALLOWED=true), `chmod 600`. DONE when `ls -la /home/claude/openhands-mcp/.env` returns `-rw-------` and `wc -l` returns ≥5.
- [ ] **T-AP-G1** — Catalog validator module per PRD §10 T-AP-G1 (`.pockethands-patches/v0/openhands/server/mcp_catalog/validator.py` + 15 unit tests). DONE when `pytest .pockethands-patches/v0/tests/mcp_catalog/test_validator.py` passes all 15.
- [ ] **T-AP-G2** — Compose generator per PRD §10 T-AP-G2 (`compose_generator.py` + 6 unit tests). DONE when `pytest .pockethands-patches/v0/tests/mcp_catalog/test_compose_generator.py` passes all 6.
- [ ] **T-AP-G3** — Reconciler module per PRD §10 T-AP-G3 (`reconciler.py` + 6 integration tests). DONE when `pytest .pockethands-patches/v0/tests/mcp_catalog/test_reconciler.py` passes all 6.
- [ ] **T-AP-G4** — FastAPI catalog router per PRD §10 T-AP-G4 (`router.py` exposing PRD's endpoints). DONE when the router file exists with the spec'd endpoints AND is wired into the overlay `app.py`.
- [ ] **T-AP-G5** — Flutter "MCP catalog" screen per PRD §10 T-AP-G5 (`pockethands/lib/features/settings/mcp_catalog/`). DONE when the screen compiles + `flutter analyze` is clean + it appears in the Settings drawer.
- [ ] **T-AP-G6** — Rebuild as `:e3d9abf-patches-v8`, deploy, end-to-end test per PRD §10 T-AP-G6. DONE when (a) image deployed; (b) `POST /api/v1/mcp-catalog/reload` returns 200 with the 5 seed entries reconciled; (c) `docker ps` on WSL shows `oh-mcp-sentinel`, `oh-mcp-mempalace`, `oh-mcp-dbmcp`, `oh-mcp-obsidian`, `oh-mcp-playwright` running.
- [ ] **T-AP-G7** — Knowledge-health endpoint per PRD §10 T-AP-G7 (returns Obsidian + MemPalace reachability + counts; + 3 unit tests). DONE when `GET /api/v1/knowledge/health` returns 200 with the spec'd JSON shape AND tests pass.
- [ ] **T-AP-G8** — Flutter "Knowledge Store Health" tile in Settings per PRD §10 T-AP-G8. DONE when the tile renders + `flutter analyze` is clean.
- [ ] **T-AP-H1** — Diagnostics dispatch module per PRD §11 T-AP-H1 (`host_diagnostics/dispatch.py` — 8 fixed commands, no agent-supplied args). DONE when the module exists with the 8 commands AND unit tests pass.
- [ ] **T-AP-H2** — FastAPI diagnostics router per PRD §11 T-AP-H2 (`POST /api/v1/admin/host-diagnostics/run`). DONE when the router file exists and is registered in `app.py` overlay.
- [ ] **T-AP-H3** — Rebuild as `:e3d9abf-patches-v9` (catalog v8 + diagnostics), deploy per PRD §11 T-AP-H3. DONE when (a) image deployed; (b) all 8 diagnostics commands return 200 with expected stdout shape.
- [ ] **T-AP-H4** — Update `AGENTS.md` so the agent knows about diagnostics + catalog per PRD §11 T-AP-H4 (append "Host diagnostics" + "MCP catalog self-provisioning" sections). DONE when `AGENTS.md` contains both new sections.
- [ ] **T-AP-I1** — Document the full system in `pockethands/docs/AGENT_PROVISIONING_OVERVIEW.md` per PRD §12 T-AP-I1. DONE when the file exists with the PRD-required sections.
- [ ] **T-AP-I2** — Sentinel final review of the full v3 → v9 surface per PRD §12 T-AP-I2. Use the Sentinel MCP (`sentinel_review` directly per skill); cap at 2 re-reviews. DONE when Sentinel returns a terminal report with no Critical findings (Highs allowed if recorded with `record_feedback` reasoning).
- [ ] **T-AP-FINAL** — Write `.ralph/SUMMARY.md` per PRD §12 T-AP-FINAL listing every box's final state, every question raised + answered, every audit verdict, every image tag deployed, every catalog entry. Append `RALPH-AP-COMPLETE` to `/Users/bigsms/notes/openhandapp/RALPH_PROGRESS.md`. DONE when both markers exist.
<!-- TASKS_END -->

## When all boxes are checked

The loop will:
1. Run a final `true` (no-op test+lint per `config.json`; per-task exit criteria from PRD are the real gate).
2. Commit a "ralph: AP plan complete" message.
3. Write the summary referenced in T-AP-FINAL.
4. Exit cleanly. The driver sees zero unchecked tasks and stops spawning iters.

User then performs the **2 USER-ONLY items from PRD §14**:
1. Provide brother's GitHub handle for sibling-plan T-D2 two-account isolation test.
2. Phone-side testing of the Flutter app (sign-in, chats, MCP catalog screen).
