# Ralph Guardrails — Hard-Won Lessons

> This file is the loop's long-term memory. Every iteration reads it BEFORE picking a task.
> When a guardrail check fails or a bug is introduced, the loop appends a SHORT lesson here.
> Future iterations see these lessons in their fresh context and avoid repeating mistakes.

## Format for new entries

```
### [YYYY-MM-DD HH:MM] <one-line title>
- **Trigger:** what the agent was trying to do
- **Failure:** what broke (1-2 lines, paste the error if short)
- **Root cause:** the actual reason
- **Rule going forward:** the imperative to follow next time
```

## Universal rules (always-on)

- Never commit secrets, API keys, .env files, or credentials.
- Never delete a tracker checkbox to "skip" a task. If a task is wrong, escalate it in `journal.md` and stop the loop.
- Never edit `.ralph/prd.md` (it's the spec — read-only to the loop).
- Never run on a branch that isn't `ralph/*`. Check `git branch --show-current` first.
- Always run the configured test command before checking a box. No exceptions.
- Always run the configured lint command before checking a box. No exceptions.
- If a guardrail fails twice in a row on the same task, append a lesson AND stop the loop (the loop driver enforces this via `max_consecutive_failures`).
- Prefer reverting failing changes over committing partial work. Clean working tree at iter end.

## Project-specific rules

### [2026-05-21 init] PRD hard gates (from PRD §13.1) — MUST hold at all times
- **GATE-3'** — Part 1's `RALPH-AP-COMPLETE` marker MUST be present in `/Users/bigsms/notes/openhandapp/RALPH_PROGRESS.md`. T-AP2-PRE1 verifies this. If absent at any iter start, HALT.
- **GATE-3'a** — T-D2 (multi-user isolation empirical test from Part 1) MUST be GREEN within last 14 days before any Phase TEST work. If sibling T-D2 was deferred (per Part 1 SUMMARY §10 — "USER follow-up #1: brother's GitHub handle"), Ralph raises an oracle question at T-AP2-PRE2 and follows the user's chosen path.
- **GATE-3'b** — Windows host accessible from WSL with admin-equivalent rights. T-AP2-MAR3 (PowerShell setup) requires admin. HALT with oracle question if check fails.
- **GATE-3'c** — At <10GB free on server `/data`, opt-in is rejected. Reconciler enforces. Phase TEST checks before kicking off scenarios.
- **GATE-3'd** — Image rebuild → deploy cycle (Part 1 §10) MUST be working. T-AP2-PRE3 records next tag; T-AP2-FINAL builds against it.

### [2026-05-21 init] Inherited project rules from AGENTS.md (workspace-level)
- **NEVER edit backend Python files on the Mac.** Ralph's git-stash-pop cycle has destroyed files before. Server-side Python work (openhands/* fixes) MUST happen on WSL only. Mac repo holds Flutter + patch overlays (`.pockethands-patches/v0/`) only. If a task seems to require editing server-side Python locally, STOP and reframe as an overlay-patch + remote-apply.
- **NEVER commit secrets.** `.env`, `*.jwt`, `*.key`, `*.pem`, `GoogleService-Info.plist`, `google-services.json` are gitignored. Per-user secrets go via FileSecretsStore at runtime, NOT in repo.
- **Per-user isolation is non-negotiable.** Two users on the same OpenHands server must NEVER see each other's chats / settings / secrets / MCP config. This is the entire reason Part 2 exists. Every per-user resource MUST be tagged with `user_safe_id` (regex `[^a-zA-Z0-9-]` → `-`, max 32 chars, must not equal `.` or `..` per T-AP-E5 lesson).
- **Auth strategy is GitHub OAuth only** (`OPENHANDS_AUTH_STRATEGY=github_oauth`). Per-user identity = `github:<numeric-id>`. `user_safe_id` derives from this.

### [2026-05-21 init] Inherited Part 1 lessons (carried forward from `.ralph.agent-provisioning-v2/guardrails.md`)
- **Sentinel needs full inline diff** in `gitDiff` — NEVER abbreviate with `// rest of file omitted` or `/* unchanged */` markers. Sentinel's intake now detects these but the right fix is to send the real diff.
- **User-safe-id path-traversal hardening** (T-AP-E5 lesson) — every template that interpolates `${user_safe_id}` MUST validate the sanitized value rejects `.`, `..`, empty string, and anything with `/` or `\`. Adversarial-input unit test required (T-AP2-Y2's validator covers this for catalog YAMLs).
- **WSL nohup dies on SSH disconnect** — for long-running ops on the server (Marionette emulator boot, large rebuilds), use `systemd-run --user --unit=<name> --collect ...` not `nohup`.
- **PowerShell-via-SSH mangles `{{...}}` and heredocs** — for the windows-bridge setup script (T-AP2-MAR3) use SCP-a-script pattern: write `.ps1` locally, scp to host, exec via SSH with the path.
- **Large multi-step tasks must be split** before attempting (the F4b iters-4-7 hang lesson). T-AP2-RC3 is already split into RC3a/b/c/d for this reason. If any other task here proves too big, split it before retrying.
- **Backup-or-rollback paths must guard with `[ -f "$BAK" ]`** — applies to T-AP2-S3/S4/S5 migrations.
- **Infra scripts must `exit 1` on any DONE-criterion failure** — accumulate failures with `FAIL=0; ...; FAIL=1 if ...; exit $FAIL` pattern. Applies to T-AP2-MAR3 PowerShell + T-AP2-S3/S4/S5 migration scripts.

### [2026-05-21 init] Server connection rules (from AGENTS.md cheat sheet)
- WSL bash as `claude`: `sshpass -p "$(cat ~/.config/openhandapp/wsl_password)" ssh MVRAdmin@100.74.102.102 'wsl -d Ubuntu-24.04 --user claude -- bash -lc "<cmd>"'`. Password file is chmod 600.
- Tailscale IP for Windows host: `100.74.102.102`.
- Public URLs: `https://oh.jeltechsolutions.com` (PocketHands), `https://ai2.jeltechsolutions.com` (AI2 bridge).
- AI2 admin password lives at `~/.config/openhandapp/ai2_admin` (chmod 600). Paste from `cat ~/.config/openhandapp/ai2_admin | pbcopy`. NEVER echo to shell.
- For Windows-side ops (T-AP2-MAR2/MAR3), SSH to `MVRAdmin@100.74.102.102` and use `powershell.exe -ExecutionPolicy Bypass -File <path>` — NOT `wsl` prefix.

### [2026-05-21 oracle Q-…S4-bridge-dep] T-AP2-S4 DEFERRED until T-AP2-RC3a checked
- **Trigger:** picking the first unchecked tracker task.
- **Failure:** S4 [VERIFY] requires the per-user MemPalace bridge ("update bridge's per-user routing config"); that bridge is built by T-AP2-RC3a. iter-010 already proved settings-only S4 fails Sentinel (run nanmmupb9zfu9kd1ze6n7chq, HIGH `t68xb0zfeczs7oq5c9v6q658`).
- **Root cause:** PRD subclause depends on an artifact PRD itself only commissions in a later phase. Per PRD §13.4 line 885, S3/S4/S5 are a parallel branch — order is suggested, not strict.
- **Rule going forward:** Until BOTH T-AP2-RC3a-bridge AND T-AP2-RC3a-bridge-openapi are `[x]`, every iter MUST skip T-AP2-S4 and pick the next unchecked task. When both land, the FIRST subsequent iter re-attempts S4 by: (a) snapshotting host palace baseline counts (embeddings/collections/segments/file mtime/size) into the audit prelude BEFORE any move — iter-011's question file recorded 2199 embeddings / 2 collections / 4 segments / ~1.5 GB at `/home/claude/openhands-mcp/mempalace-data/chroma.sqlite3`; (b) coordinating with the live `mempalace-mine.timer` writer (stop the systemd timer, capture lock, copy not mv if any doubt, restart timer pointed at the new dir); (c) bind-mounting the host palace into the container at `/data/mempalace/joseph-lewis/`, restarting the container with the new bridge process listening on the same port AND serving mcpo-compatible per-tool routes (NOT the JSON-RPC-only iter-021 shape); (d) running `mempalace_search` from joseph's session via BOTH the new per-tool OpenAPI route AND the X-User-Id JSON-RPC route — both expected to succeed; (e) asserting drawer count matches the recorded baseline (≥1 drawer, exact embeddings-count match); (f) writing audit to `docs/audits/T-AP2-S4-<date>.md`.

### [2026-05-21 oracle Q-…S5-empty-server-sentinel] T-AP2-S5 DEFERRED until T-AP2-RC3a checked
- **Trigger:** picking the first unchecked tracker task.
- **Failure:** S5 [VERIFY] requires renaming joseph's existing Sentinel projects to `joseph-lewis/<name>` AND verifying via `sentinel_list_runs({projectIdOrName: "joseph-lewis/OpenHandApp"})`. Server-side Sentinel DB does not exist (`/data/sentinel.db` absent in docker volume `oh-mcp-sentinel-data`); joseph's actual 14 projects + 356 runs live on the Mac-local Sentinel (`/Users/bigsms/src/Personal/Sentinal/data/sentinel.db`), which is outside Ralph's workspace AND powers Ralph's own Sentinel review gate. The prefix `joseph-lewis/` only becomes a useful tag once the per-user Sentinel routing layer (T-AP2-RC3a) exists.
- **Root cause:** Same structural pattern as S4 — PRD subclause depends on an artifact PRD itself only commissions in a later phase. Per PRD §13.4 line 942, S3/S4/S5 are a parallel branch — order is suggested, not strict.
- **Rule going forward:** Until T-AP2-RC3a-bridge is `[x]` AND a follow-on T-AP2-RC3a-sentinel-proxy task (TO BE oracle-authorized when iter post-bridge reaches it; mirrors §4.3 thin proxy that rewrites projectIdOrName) is `[x]`, every iter MUST skip T-AP2-S5 and pick the next unchecked task. When both are checked, FIRST subsequent iter re-attempts S5 by: (a) verifying server-side `/data/sentinel.db` is populated via the new sentinel proxy; (b) idempotent SQL migration `UPDATE projects SET name = 'joseph-lewis/' || name WHERE name NOT LIKE 'joseph-lewis/%'` against the server DB (with `.bak` snapshot guarded by `[ -f "$BAK" ]`, `exit 1` on any FAIL); (c) verifying `sentinel_list_runs({projectIdOrName: "joseph-lewis/OpenHandApp"})` returns migrated runs via the new X-User-Id route; (d) audit at `docs/audits/T-AP2-S5-<date>.md`; (e) Mac-local Sentinel untouched (cross-boundary).

### [2026-05-21 iter-015] WHPX must be enabled on Windows host (`100.74.102.102`) before downstream Marionette boot tasks
- **Trigger:** T-AP2-MAR3 [VERIFY] — live boot probe on `WS2022`.
- **Failure:** `emulator -avd AVD_TEMPLATE_Pixel6API34 ...` → `ERROR | x86_64 emulation currently requires hardware acceleration!` Emulator exits immediately. `Get-WindowsOptionalFeature -Online -FeatureName HypervisorPlatform` returns `Disabled`.
- **Root cause:** Host-side Windows Optional Feature. PRD §9.2 step 4 explicitly contemplates this case ("T-AP2-W1 checks this and prints a clear error if not") — script behaves correctly. Enabling WHPX requires admin + REBOOT, which is outside the script's autonomous scope.
- **Rule going forward:** T-AP2-MAR3 box was flipped after script delivery + AVD create + `emulator -list-avds` GREEN (conditional [VERIFY] per audit `docs/audits/T-AP2-MAR3-2026-05-21.md`). Downstream tasks T-AP2-MAR4 (hibernation loop — boots emulators) and T-AP2-TEST3 (two-user concurrent Marionette) BOTH require WHPX to be enabled on the host. BEFORE picking either of those tasks, the iter MUST first probe via `Get-WindowsOptionalFeature -Online -FeatureName HypervisorPlatform`; if Disabled, raise a `user_blocking` oracle question requesting joseph enable WHPX + reboot the Windows server (`Enable-WindowsOptionalFeature -Online -FeatureName HypervisorPlatform -All; Restart-Computer`), then re-run `setup_emulator_host.ps1` (idempotent — pre-boot step 8 will now run end-to-end and populate `~/.android/avd/AVD_TEMPLATE_Pixel6API34.avd/snapshots/default_boot`).

### [2026-05-21 oracle Q-…S4-bridge-missing] T-AP2-RC3a-bridge added; S4/S5 deferred to it
- **Trigger:** picking the first unchecked tracker task on or after iter-019.
- **Failure:** RC3a (iter-018 commit 0d33a09) shipped filesystem-CRUD only — no HTTP bridge, no X-User-Id routing, no .sessions.json, no reaper. PRD §4.2 lines 140-148 mandate the bridge but commission it nowhere. Live `oh-mcp-mempalace` CMD is single-tenant `mcpo --port 8765 -- python -m mempalace.mcp_server --palace /data`.
- **Root cause:** PRD has a genuine gap — §4.2 says "extends the bridge" but "Part 1's stdio→HTTP bridge" is third-party `mcpo` with no first-party extension point. Oracle authorized a new tracker task `T-AP2-RC3a-bridge` (placed in Phase RC after T-AP2-RC3a, before T-AP2-RC3b) to close the gap.
- **Rule going forward:** S4 and S5 stay deferred per the updated rules in the two prior guardrail blocks. The new T-AP2-RC3a-bridge task is the next pickable task after T-AP2-RC3b. Subsequent oracle authorization will name a sibling task `T-AP2-RC3a-sentinel-proxy` for §4.3 routing once an iter reaches that point post-bridge. NEW TRACKER LINES are otherwise forbidden — this is the ONLY oracle-authorized tracker addition; later iters MUST raise an oracle question before adding any other lines.

### [2026-05-21 iter-020] mempalace_bridge restart-recovery cannot adopt live PIDs (stdio is lost)
- **Trigger:** T-AP2-RC3a-bridge — `restore_from_disk()` rehydrating `/data/mempalace/.sessions.json` on bridge startup.
- **Failure:** Sentinel run `c76n19w13o7nnx3ur4oak51y` returned HIGH x3 ("Recovered live PIDs are reused with no stdio handles, so first post-restart call returns 503"). Adopted sessions stored `_Proc(pid=N, stdin=None, stdout=None)`; `get_or_spawn()` then treated them as warm; `call()` rejected with 503.
- **Root cause:** A restarted bridge process cannot reattach to a child's stdin/stdout pipes from PID alone — Unix pipes are not recoverable across exec boundaries. The "adopt-live-PID" semantic is structurally impossible.
- **Rule going forward:** On restart, `.sessions.json` PIDs are ORPHANS — they cannot be talked to via stdio. `restore_from_disk()` MUST send SIGTERM (or SIGKILL after grace) to every live PID it finds and persist an empty registry; next call respawns fresh. Update test `test_restart_adopts_live_pids_and_discards_dead_ones` to assert "live PIDs killed, registry empty post-restore" (not "live PIDs adopted"). Same lesson applies to any future PRD subprocess-pool that persists PIDs across restarts.

### [2026-05-21 oracle Q-…S4-bridge-wire-protocol] T-AP2-RC3a-bridge-openapi added; S4 gated on it
- **Trigger:** iter-22 picking the first unchecked tracker task; live-container probe showed `oh-mcp-mempalace` serves mcpo OpenAPI-per-tool routes (`POST /mempalace_status`, `/mempalace_search`, …) while iter-021's bridge serves only JSON-RPC `POST /mcp`.
- **Failure:** Dropping the iter-021 bridge in as-is 404s every existing OpenHands MCP client call (clients hit `/mempalace_search` and friends, not `/mcp`). S4's exit criterion ("`mempalace_search` from joseph's session returns same drawer count") becomes unmet-able by construction.
- **Root cause:** PRD §4.2 lines 140-148 specify routing/spawn/reap but say NOTHING about outward HTTP shape — second genuine PRD gap on the §4.2 bridge. Oracle authorized one new task `T-AP2-RC3a-bridge-openapi` (Phase RC after T-AP2-RC3a-bridge, before T-AP2-RC3b) to close the gap with hardcoded mcpo-compatible per-tool routes wrapping the existing JSON-RPC `tools/call` path.
- **Rule going forward:** S4 stays deferred per the updated rule on the iter-019-oracle S4 block. T-AP2-RC3a-bridge-openapi becomes the next pickable task. This is the SECOND and intended-FINAL oracle-authorized tracker addition for the bridge phase; later iters MUST raise an oracle question before adding any other lines. The §4.3 sentinel-proxy task remains pending separate authorization when the iter reaches it post-bridge-openapi.

### [2026-05-21 iter-024] Docker Desktop WSL2 bind-mounts UID-remap; chmod required for host-uid-700 dirs
- **Trigger:** T-AP2-S4 deploy of the per-user MemPalace bridge — bind-mount `/home/claude/openhands-mcp/mempalace-data` → `/data/mempalace/joseph-lewis/palace.db` in container `oh-mcp-mempalace`.
- **Failure:** First `POST /mempalace_status` returned `{"error":"No palace found"}`. Inside-container `ls /data/mempalace/joseph-lewis/palace.db/` returned `Permission denied`, even though `id` inside container reports `uid=0(root)`.
- **Root cause:** Docker Desktop on Windows + WSL2 routes bind-mounts through `/run/desktop/mnt/host/wsl/docker-desktop-bind-mounts/Ubuntu-24.04/...` and uses a uid sub-range. In-container "root" (uid 0) is NOT host root — it cannot override permissions on host-`uid=1500 mode 700` files via this bind-mount path.
- **Rule going forward:** Before bind-mounting any per-user dir into a container served on WSL2 with Docker Desktop, ensure the source dir is readable+writable by "other" — practical fix: `chmod -R o+rwX <dir>` (ONLY on a single-user dev box; document in audit). Cleanup/verify checklist for the operator BEFORE applying this workaround on any new dir: (1) confirm host is single-user (`getent passwd | awk -F: '$3 >= 1000 {print $1}'` returns ≤1 non-system user), (2) record pre-chmod mode + owner (`stat -c "%a %u:%g"`) so the rollback can restore exact pre-state, (3) prefer ONE of the production-safe alternatives if the box is shared: (a) `--user <host-uid>:<host-gid>` on the container so in-container processes match the host owner, (b) chown the bind source to a shared UID owned by neither the host login nor in-container root, (c) seed a docker named-volume from the source (rsync once) rather than bind-mounting. Captured in `docs/audits/T-AP2-S4-2026-05-21.md` §Caveats #1 and the concrete rollback recipe in that file's Rollback section.

### [2026-05-21 init] Read-only existing-state files
- `/Users/bigsms/notes/openhandapp/POCKETHANDS_DEPLOY_RUNBOOK.md` — read-only.
- `/Users/bigsms/notes/openhandapp/POCKETHANDS_REMAINING_WORK_PLAN.md` — read-only.
- `/Users/bigsms/notes/openhandapp/POCKETHANDS_AGENT_PROVISIONING_PLAN.md` (Part 1) — read-only; this is the spec Part 2 builds on.
- `/Users/bigsms/notes/openhandapp/RALPH_PROGRESS.md` — APPEND-ONLY (T-AP2-PRE1 reads, T-AP2-FINAL appends).
- `.ralph.agent-provisioning-v2/` and `.ralph.flutter-done/` — archived loops, READ-ONLY for reference (their guardrails + journal contain prior lessons).

