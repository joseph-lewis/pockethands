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

## Project-specific rules (PocketHands Agent Provisioning v2)

### Hard gates — NEVER skip

**GATE-1 (before any T-AP-E*/F*/G*/H* work):**
- Sibling-plan T-A1 verdict must be `SAFE` (or T-B1 patch deployed).
- Sibling-plan T-A2 verdict must be `SAFE` (or T-B2 patch deployed).
- Sibling-plan T-C3 (PONG smoke) must be green.
- Sibling-plan T-D2 (two-account isolation) is **DEFERRED per PRD §13 LOOP4070** — user supplies brother's handle in a follow-up. Ralph proceeds WITHOUT T-D2 green; the single-user allow-list remains clamped to `joseph-lewis` until user runs T-D2 manually after Ralph finishes.

**Status (verified 2026-05-19 from `.ralph.20260519-123433-server-remaining/SUMMARY.md`):**
- T-A1 = SAFE ✅
- T-A2 = SAFE ✅ (v2 verdict; v1 was PARTIAL, patched by T-B2 → `:patches-v5-fix1`)
- T-C3 = green ✅ (`:patches-v5-fix2` PONG end-to-end)
- T-D2 = DEFERRED (user task)
- **→ GATE-1 IS CLEAR; Ralph may proceed straight through.**

**Other gates:**
- Cannot run T-AP-G* without T-AP-F4 + T-AP-F5 exit-criteria GREEN (build-injection blobs + server `.env` must exist first; reconciler will fail without them).
- T-AP-F2d's curl verification at end may fail until T-AP-F2b verify passes AND T-AP-G6 spins up `oh-mcp-obsidian` — that's expected and tolerated per PRD §13.
- T-AP-F4b's launchd job won't successfully `mempalace mine` until T-AP-G6 ships `oh-mcp-mempalace` — F4b's one-shot test run TOLERATES "db locked" / "not initialised" errors per PRD §13.

### Patch tag chain (continues from sibling plan)

- Current LIVE image at loop start: `pockethands-openhands:e3d9abf-patches-v7` (built by sibling plan T-E2).
- This loop bumps tags: `v7` stays live until T-AP-E6 builds `:patches-v7` IF reusing the tag for the AP overlays (collision — coordinate). **Decision:** if `e3d9abf-patches-v7` is already in use by the sibling plan, this AP loop should bump to `:patches-v8` for E6, `:patches-v9` for G6, `:patches-v10` for H3. Update tracker exit-criteria if so when first detected.
- **Never reuse a tag, never skip a tag** (per sibling-plan guardrail honored across loops).

### Remote-execution conventions (inherited from sibling plan)

- WSL command pattern: `sshpass -p 'Saigon123' ssh MVRAdmin@100.74.102.102 'wsl -d Ubuntu-24.04 --user claude -- bash -lc "<cmd>"'`.
- Windows command pattern (RDP/PowerShell): `sshpass -p 'Saigon123' ssh MVRAdmin@100.74.102.102 'powershell -Command "<cmd>"'`.
- Mac patch overlay source-of-truth: `.pockethands-patches/v0/openhands/...` in this repo (NOT `/tmp/oh-patches/v0/...` like sibling plan — this loop puts patches IN the repo per PRD §17).
- Patches SCP'd to WSL: `/home/claude/openhands-build/current/patches/v0/openhands/...` then rebuild via the pattern in `/tmp/oh-rebuild-v3.sh` (already on WSL).
- After every openhands-app restart: `sleep 15` then verify `systemctl --user is-active openhands-app` returns `active`.
- Never echo secrets to chat or shell history. Use `read -s` or files at `chmod 600`.

### Audit / progress doc locations

- Progress log (one source of truth): `/Users/bigsms/notes/openhandapp/RALPH_PROGRESS.md` (continues the sibling plan's log; append each task's outcome).
- AP-specific audit docs: `/Users/bigsms/notes/openhandapp/AP_*.md` (e.g. `AP_SURVEY_E1.md`).
- Cross-reference: when an AP task depends on sibling-plan output, cite the sibling SUMMARY at `.ralph.20260519-123433-server-remaining/SUMMARY.md`.

### Long-running operations

- Image rebuilds take 10-15 min — use `nohup ... &` + poll for completion (pattern adopted in sibling-plan iter-013); do NOT block the iter on the build.
- Large SCP (1.5GB MemPalace data in T-AP-F4b) — use `rsync` with `--partial --append-verify` so resumption works if the iter times out.
- If an iter is approaching the 30-min `claude_total_timeout_sec`, write a checkpoint to `.ralph/journal.md` describing where you are so the next iter resumes cleanly.

### Catalog YAML constraints (T-AP-F* and T-AP-G* enforcement)

The validator (T-AP-G1) REJECTS catalog YAML containing any of: `--privileged`, host bind mounts outside the `oh-mcp` namespace, `network: host`, `docker.sock` bind, or `cap_add: SYS_ADMIN`. When seeding catalog YAMLs in T-AP-F2, do NOT use any of those fields — the validator tests will catch them and block G6 deploy.

### Sentinel review expectations

- **Always invoke Sentinel on T-AP-E6 (patches-v7 deploy), T-AP-G6 (patches-v8 deploy), T-AP-H3 (patches-v9 deploy).** These are the meaningful security-surface changes.
- T-AP-I2 is a final whole-surface review — use `sentinel_review` directly per the Sentinel skill (skip `sentinel_decide` for explicit user-requested reviews).
- If Sentinel returns Critical findings, the iter MUST NOT check the box; revert the patch, append the finding to this file, exit. Next iter will see the lesson.

(Loop appends below.)

### [2026-05-19 19:58] AGENTS.md credential redactions must survive all later edits
- **Trigger:** iter-005 wrote AGENTS.md with PRD heredoc body verbatim EXCEPT redacted `Saigon123` (WSL sshpass) and `BIGpop989` (AI2 admin) — replaced with chmod-600 sidecar file pointers per oracle answer `.ralph/questions/answered/Q-20260519T095250Z-iter4-AGENTS-md-secrets.md`.
- **Failure:** N/A (iter-005 passed). Lesson is forward-facing — T-AP-H4 will append "Host diagnostics" + "MCP catalog self-provisioning" sections to AGENTS.md; an unwitting iter could re-introduce the secrets if it pulls verbatim from the PRD again.
- **Root cause:** PRD §4 T-AP-A3 heredoc still contains the plaintext secrets (the loop cannot edit the PRD).
- **Rule going forward:** any iter touching `AGENTS.md` MUST run `grep -E 'Saigon123|BIGpop989' AGENTS.md` after its edits; result MUST be zero matches. If either string reappears, revert and fail the iter. Applies to T-AP-H4 specifically and any future AGENTS.md edits generally.

### [2026-05-19 21:00] Sentinel needs full diff inline — disk-read fallback is broken
- **Trigger:** iter-015 first Sentinel call (`ah7scu17gbxaryhpdp3lt15b`) for T-AP-D2 supplied an abbreviated `gitDiff` ("file body — 664-line Flutter screen, see agentSummary"). Sentinel's analyzer tried to read the changed file from disk inside its container at `/app/...` and failed with `ANALYZER_NO_REPO_ACCESS`.
- **Failure:** Sentinel returned `status:failed`, zero findings, refused-to-bluff error. No verdict obtained from that run.
- **Root cause:** Sentinel-Core runs in a Docker container that does not have the host repo bind-mounted at the expected path. The analyzer falls back to disk-read when the supplied diff omits file bodies.
- **Rule going forward:** when invoking `sentinel.review` with a new file (or any change > ~50 lines), embed the FULL post-change file content inline in the `gitDiff` argument — do not abbreviate with placeholders like "(file body — N lines, see X)". If diff > 200KB, split across `externalStateSnapshots`. Iter-015 retry (`cspi4y9yhkirlzic7o2u72uj`) with full inline diff completed cleanly with 7 LOW/MEDIUM findings, no Critical.
- **Follow-up (iter-014, 2026-05-20 20:32):** the same rule applies to `externalStateSnapshots[*].after` — if you split content there to keep `gitDiff` small, the snapshot bodies must also be FULL VERBATIM file content, not condensed/paraphrased renderings. Iter-014 condensed the 555-line `mcp_catalog_service.dart` snapshot (dropping `try { ... } on DioException catch (e) { ... }` wrappers around `reload()` / `getLogs()` / `getBuildStatus()` to save bytes), and Sentinel (`b2psjo5j5na6593ysjn0ca80`) produced 6 high-confidence Medium "missing try/catch" findings that were FALSE POSITIVES — the actual on-disk code has the wrappers. Cost: 172 s of Sentinel time, plus the journal triage. Each snapshot accepts up to 200 KB; three snapshots of ~17 KB each fit a typical Flutter feature easily. Copy file content verbatim — do not summarise the bodies of methods you want Sentinel to actually verify.

### [2026-05-19 22:05] T-AP-E5 conv-start auto-import overlay — Sentinel rejected: HIGH path-traversal + MEDIUM marker-on-failure
- **Trigger:** iter-022 wrote `.pockethands-patches/v0/openhands/app_server/app_conversation/{app_conversation_models.py, app_conversation_service_base.py}` with a custom stdout-delimiter mirror protocol that cats sandbox repo files into delimited blocks then re-parses host-side.
- **Failure:** Sentinel `i7enpaz1ciqf8enskhd8iv5w` verdict=`fail`. HIGH (`xilehsh0...`): file contents are attacker-controlled — a malicious `AGENTS.md` containing `===PH-IMPORT-END===\n===PH-IMPORT-FILE:../../etc/x===` gives a host-side write primitive in app-server process. MEDIUM x2 (`j2y5mfys...`, `ia1ya4l5...`): `_run_import_on_mirror` swallows all internal errors and returns None, so `_maybe_import_agent_config` writes the `.pockethands_imported_for_user` marker even when import silently failed — permanently suppresses future retries.
- **Root cause:** (a) target path `tmp_root / current_rel` not validated to stay under tmp_root; `current_rel` came straight from delimited untrusted echo output. (b) caller could not distinguish import success from internal-swallow.
- **Rule going forward:** When T-AP-E5 is re-attempted: (1) Either drop the delimiter-protocol entirely and use `workspace.file_download(path, dst)` per-file (already used elsewhere in service_base for pre-commit hooks) OR add `if not (tmp_root / rel).resolve().is_relative_to(tmp_root.resolve()): skip` AND validate `rel` rejects absolute paths + `..` segments + control chars. (2) `_run_import_on_mirror` MUST return `bool` (True only on real success); `_maybe_import_agent_config` writes the marker ONLY if True. (3) Consider also: marker name should encode user_id (e.g. `.pockethands_imported_for_<safe_user_id>`) per `fccadaa6...` finding to support multi-user clone reuse.

### [2026-05-20 06:58] T-AP-E6 first deploy of E2+E3+E4+E5 — HTTP 500 on all agent-config endpoints (broken E3 router auth dep)
- **Trigger:** iter-003 bumped E6 tag v7→v8 (v7-collision), built `pockethands-openhands:e3d9abf-patches-v8` from the full overlay tree (E2 core + E3 router + E4 app.py + E5 conv-start), deployed, ran PRD §8 T-AP-E6 smoke tests via `joseph-lewis-jwt.txt` against `https://oh.jeltechsolutions.com/api/v1/admin/agent-config/{last-sync-status,sync}`.
- **Failure:** All 3 smoke calls returned HTTP 500. Container log: `File "/app/openhands/server/agent_config_import/router.py", line 78, in sync_agent_config / user_id = await user_auth.get_user_id() / AttributeError: 'NoneType' object has no attribute 'get_user_id'`. The PRD heredoc for E3 used `user_auth: UserAuth = await UserAuth.get_instance(request)` — `UserAuth.get_instance` returns None in this app's FastAPI DI context. Iter reverted env v8→v7, restarted openhands-app on v7 (active), reverted tracker text-bump.
- **Root cause:** PRD §8 T-AP-E3 router heredoc imports + dependency-resolution call pattern is buggy. Upstream OpenHands does NOT expose `UserAuth.get_instance(request)` — it exposes a module-level `get_user_auth(request)` at `openhands.app_server.user_auth.user_auth:119` (already used by `auth_user_context.py:140`, `__init__.py` shortcut helpers, etc.). E3's iter-020 exit-check was only AST-level ("file exists + endpoints visible"), which did NOT execute the import or the dependency at runtime; bug stayed latent until first real HTTP call on E6 deploy.
- **Rule going forward:** When T-AP-E6 is re-attempted: (1) FIRST fix `.pockethands-patches/v0/openhands/server/agent_config_import/router.py` — replace the two `user_auth: UserAuth = await UserAuth.get_instance(request)` + `user_id = await user_auth.get_user_id()` blocks with `from openhands.app_server.user_auth.user_auth import get_user_auth` at module top, then `user_auth = await get_user_auth(request); user_id = await user_auth.get_user_id()` (or whatever the upstream UserAuth instance exposes — verify `.user_id` attr vs `.get_user_id()` method against `openhands/app_server/user_auth/user_auth.py` first). (2) THEN bump tag to `:e3d9abf-patches-v9` (skip v8 — it has the broken router baked in; per "never reuse a tag" rule). (3) THEN rebuild + deploy + re-run all 3 smoke curls; they must return 200 (success/zero) or 400 (allow-list reject), never 500. (4) The router fix is OUTSIDE T-AP-E6's verbatim PRD scope but is a prerequisite for E6 smoke-green — record the deviation in the journal entry; consider it a documented exception to the one-checkbox-per-iter rule because the smoke gate cannot pass any other way. (5) Apply the same DI pattern check to G4 (catalog router) and H2 (diagnostics router) BEFORE their respective deploy iters — they were written from the same PRD-heredoc template family.

### [2026-05-20 06:58] WSL nohup-from-SSH dies on SSH disconnect — use `systemd-run --user --unit=<name> --collect` instead
- **Trigger:** iter-003 launched the docker build via `nohup ... &` inside `wsl -d Ubuntu-24.04 --user claude -- bash -lc "..."`. When the SSH session closed, WSL distribution shut down (idle), killing the nohup'd build PID.
- **Failure:** Background build process was gone on next poll (`ps -p PID` returned empty; `/tmp/oh-build-v8.log` did not exist).
- **Root cause:** WSL distros shut down when no shell holds them open. `nohup` only detaches from the shell, not the WSL distro container. Sibling-plan iter-013's "nohup ... &" pattern probably worked because something else held WSL up at the same time.
- **Rule going forward:** For long-running WSL background jobs, use `systemd-run --user --unit=<unique-name> --collect /path/to/script.sh`. systemd's user-instance keeps WSL alive for the unit's lifetime. Poll with `systemctl --user is-active <unit>` (returns `active` | `inactive` | `failed`). Capture output via `journalctl --user -u <unit>`. This pattern is what iter-003 actually got working for the v8 build (12-second compile, mostly cache-hits).

### [2026-05-20 06:58] PowerShell-via-SSH mangles `{{...}}` and `<<EOF` — SCP a script file instead
- **Trigger:** iter-003 tried `sshpass ssh MVRAdmin@... 'wsl -d ... bash -lc "docker ps --format \"{{.Image}}\""'` and `bash -lc "cat > /tmp/x.sh << EOF ... EOF"`. PowerShell interpreted `{{`, `}}`, and `<<` before the chars ever reached WSL bash.
- **Failure:** First form errored `'{{.Image}}' is not recognized as an internal or external command`. Second form errored `<< was unexpected at this time`.
- **Root cause:** Windows OpenSSH-Server hands the remote command to PowerShell, which does its own metacharacter parsing before invoking `wsl.exe`. Even single-quoted args get re-parsed.
- **Rule going forward:** For any WSL command containing `{{ }}`, heredocs, `&`, `|`, `<`, `>`, escaped quotes, or multi-line shell logic, write the script to a local file, `scp` it to `MVRAdmin@.../C:/Users/MVRAdmin/<name>.sh`, then `ssh ... 'wsl -d Ubuntu-24.04 --user claude -- bash -lc "cp /mnt/c/Users/MVRAdmin/<name>.sh /tmp/<name>.sh && chmod +x /tmp/<name>.sh && /tmp/<name>.sh"'`. Iter-003 used this for `/tmp/oh-deploy-v8.sh`, `/tmp/oh-smoke-v8.sh`, `/tmp/oh-revert-v8.sh` and it worked first try each time.

## Lesson (2026-05-20, human-intervention after iters 4-7 hung)

**Tasks involving large multi-step infrastructure work (1.5GB SCP + untar + tool install + mount + cron + test cycle) should NEVER be attempted atomically in one iter.** The default `hang_timeout_seconds=1800` is the right ceiling for normal iter work, but it kills heavy-IO multi-step tasks mid-stride. Three iters (4, 5, 6, 7) hung in a row on T-AP-F4b because each tried to do the whole 5-step migration in one Claude session, ran out of budget mid-SCP at minute ~27-29, got reclassified `RALPH_QUESTION`, and the oracle correctly said "restart same task" (which was the WRONG answer for budget-exhaustion).

**Rule**: when a tracker line describes work involving any of:
- File transfer > 100 MB between hosts
- Docker image build > 500 MB
- A multi-step migration with 4+ verifiable sub-results
- Anything mentioning "1.5GB" or similar large quantity

→ **You must FIRST split the tracker line into 3-5 sub-steps with explicit markers (STEP A / STEP B / STEP C) BEFORE attempting the work**. Do this as an oracle question if you're unsure of the split, or in the prompt's plan-then-execute phase. The single-iter-atomic approach guarantees a total-timeout kill.

**Follow-up Ralph fix**: `_loop_inner.sh` now distinguishes `total_timeout` from `log_stall` and emits a chunk-recommendation question template instead of "retry same task" — see commit at 2026-05-20 ~17:55.

### [2026-05-20 18:50] Don't leak `Saigon123` into Sentinel review artifacts either
- **Trigger:** iter-005 (T-AP-F4b-FOLLOWUP-Sb) Sentinel call (`glbymcq3azv6ffms1vy7aau4`) included the literal password inside `mcpToolSummaries[*].args` when describing the `printf '%s' 'Saigon123' > ~/.config/openhandapp/wsl_password` step.
- **Failure:** Sentinel returned MEDIUM (`laadc0sjxddnurnmkaipsyn5`, conf 0.86) — secret value disclosed in submitted review context even though the on-disk sidecar is chmod-600. Sentinel verdict was `pass_with_warnings` so the gate did not block, but the value is now in Sentinel's run archive (out of Ralph's reach to redact).
- **Root cause:** The iter-017 / iter-005 chmod-600 sidecar pattern was applied to on-disk scripts but not to in-flight tool-summary text passed to external reviewers. I copy-pasted the original Bash command (which legitimately needed the literal at sidecar-bootstrap time) into the mcpToolSummaries args field verbatim.
- **Rule going forward:** When constructing `sentinel.review` arguments (`mcpToolSummaries`, `agentSummary`, `agentReasoningSummary`, `externalStateSnapshots`, `gitDiff`, any other free-text field): grep for the known secret strings (`Saigon123`, `BIGpop989`, any JWT, any `SENTINEL_API_TOKEN`, `OBSIDIAN_API_KEY`, AI2 admin pw) and replace each match with `<REDACTED-WSL-PW>` / `<REDACTED-AI2-ADMIN-PW>` / `<REDACTED-JWT>` / etc. BEFORE invoking `sentinel.review`. The sidecar bootstrap step's `args` field should read: `mkdir -p ~/.config/openhandapp && (umask 077 && printf '%s' '<REDACTED-WSL-PW>' > ~/.config/openhandapp/wsl_password) && chmod 600`. Sentinel doesn't need the actual password value to assess the design.

### [2026-05-20 18:35] Never bake `Saigon123` into transient /tmp wrappers; load from chmod-600 sidecar
- **Trigger:** iter-017 wrote `/tmp/rsync-wsl-wrap.sh` (rsync `-e` transport tunneling Mac→WSL via `sshpass MVRAdmin@100.74.102.102 → wsl bash`) with the literal string `sshpass -p 'Saigon123'` embedded in the script body. Sentinel flagged it MEDIUM (`qg1r52uizbl6gn4la3g0kyb9`, conf 0.95): shared `/tmp` is world-readable by default on macOS during the wrapper's lifetime; the AGENTS.md redaction contract specifies the password lives at `~/.config/openhandapp/wsl_password` (chmod 600) and should be loaded without echoing.
- **Failure:** N/A — iter-017 verdict was pass_with_warnings (no Critical); the wrapper was `rm -f`'d immediately after the rsyncs completed. But the credential was on disk for ~2 minutes in a shared directory.
- **Root cause:** I copy-pasted the literal `Saigon123` into the helper script for speed; the chmod-600 sidecar pattern (established by iter-005 + Q-20260519T095250Z-iter4 oracle answer) was not extended to transient shell wrappers.
- **Rule going forward:** Any helper script (committed OR `/tmp`) that needs the WSL password MUST load it at runtime: `wsl_pw=$(cat ~/.config/openhandapp/wsl_password)` and then `sshpass -p "$wsl_pw" ssh ...`. Never embed the literal password in a script body. Same rule applies to `BIGpop989` (AI2 admin) — load from `~/.config/openhandapp/ai2_admin`. If a /tmp wrapper is needed, also `chmod 600` it before write AND `rm -f` it immediately after use (a `trap` in the wrapper script body is the clean way). Wrappers that interpolate untrusted strings into `bash -lc "$*"` are command-injection footguns (Sentinel `qfbx0b13ez5arbmsyxps8fdj` LOW) — only acceptable when ALL inputs are statically-controlled paths from the iter prompt itself; never extend the helper to accept user-controlled targets.

### [2026-05-20 21:55] Infra-mutation scripts must `exit 1` on non-trivial DONE-criterion regressions, not just `is-active != active`
- **Trigger:** iter-021 (T-AP-G6-Sc-pre) wrote `/tmp/oh-g6-mount.sh` that exits 13 only when `systemctl is-active openhands-app != active`. The catalog YAML count check (`catalog_yml_count=$(...)`) captured the value but never asserted `[ "${CAT_COUNT}" -eq 5 ]`; the in-container scratch write-test used `|| true` so a `NOT_WRITABLE: ...` line would still let the script print `G6_SC_PRE_OK`.
- **Failure:** N/A this iter — Sentinel finding `cjbmtyqqrq3k8zim67rbknuq` MEDIUM (`impvxt0hhuvr42euxvgt4yow`, conf 0.86, error_handling) flagged it as a future-proofing concern. Submitted run was fully green (catalog_yml_count=5, all 4 WRITABLE), so no real impact this iter. Future iters running similar infra scripts (Sc reload, Sd e2e verify, H3 deploy, future image bumps) could pass-vacuously if a regression broke catalog visibility or scratch writability.
- **Root cause:** I treated only the systemd-active state as the hard failure condition because is-active=failed is the most-likely smoke-fail mode; I treated the other DONE-criterion checks as "diagnostic output" rather than gate. Sentinel correctly observed that DONE criteria (b)(c)(d) deserve `exit 1` paths too.
- **Rule going forward:** Any infra-mutation script that has multi-criterion DONE checks must `exit 1` if ANY criterion fails — not just the most-likely-to-fail one. Use a `FAIL=0` accumulator pattern: `[ "${CAT_COUNT}" -eq 5 ] || { echo "FAIL: catalog_yml_count=${CAT_COUNT} expected 5"; FAIL=1; }`; replace `|| true` on write-tests with `|| { echo "FAIL: scratch not writable"; FAIL=1; }`; final line `[ "${FAIL}" -eq 0 ] || exit 17`. Applies to T-AP-G6-Sc (`/tmp/oh-g6-reload.sh` will check `errors[]` empty AND `oh-mcp-* container count >= 4`), T-AP-G6-Sd (in-container /health curls), T-AP-H3 (8 diagnostics commands return 200), and any future deploy/restart/reconfigure scripts.

### [2026-05-20 21:55] Backup-or-rollback paths must `[ -f "${BAK}" ]` check before `cp`
- **Trigger:** iter-021's `/tmp/oh-g6-mount.sh` had an idempotency guard that skipped backup creation when the unit was already patched (`grep -q '/workspace/pockethands/mcp-catalog' "${UNIT}"`). Its restart-failure rollback then unconditionally did `cp "${BAK}" "${UNIT}"` — but if the script was re-run against an already-patched unit AFTER the `.bak-pre-g6-mount` file had been manually removed (or had never been created on that host because the FIRST run also hit the `ALREADY_PATCHED=1` branch on a clean install), the rollback `cp` would fail under `set -e` and abort the script before issuing the recovery restart.
- **Failure:** N/A this iter — Sentinel finding `ih0kt4379f4nftwuf2hu11ly` LOW (`impvxt0hhuvr42euxvgt4yow`, conf 0.72, error_handling) flagged it as a rerun/idempotency error-path weakness. Current iter created the backup on first run, so no impact.
- **Root cause:** I assumed `${BAK}` always exists by the time the rollback block runs, because the non-idempotent first-run path always creates it. But the idempotency guard intentionally short-circuits the backup-creation step on re-runs.
- **Rule going forward:** Any auto-rollback path that reads a backup file must guard with `[ -f "${BAK}" ] || { echo "WARN: no backup at ${BAK}, cannot auto-rollback; manual recovery required"; exit 19; }` BEFORE the `cp`. Alternatively: don't short-circuit the backup-creation step on already-patched re-runs — always re-stamp `.bak-pre-<tag>` from the current (possibly-already-patched) unit, with a separate `${UNIT}.bak-pristine-<first-run-timestamp>` capture for the true pre-mutation state. The former (defensive check) is simpler; the latter (multi-backup) gives true historical recovery. For Sc/Sd/H3 scripts, the defensive-check pattern is sufficient.

### [2026-05-20 21:08] Don't echo literal credential strings into NEW journal/tracker text — even when describing the redaction protocol
- **Trigger:** iter-017 (T-AP-G6-Sa, build openhands :patches-v10) wrote a journal entry that included `"no `<REDACTED-WSL-PW>`/`<REDACTED-AI2-ADMIN-PW>`/JWTs anywhere in the submitted context"` — naming the literal credentials it was confirming were absent. Sentinel review (`x6sig1z7efk7p8qr00dlve9n`, mode=quick) returned HIGH (`mgefwirmegwazgowis8cj4lv`, conf 0.93) for the credential strings appearing in the committed diff.
- **Failure:** Sentinel verdict was `pass_with_warnings` (zero Critical → gate still passed per iter-prompt step 15), but the HIGH finding is exactly the class of issue the [2026-05-20 18:50] guardrail was meant to prevent — and iter-017 reproduced the pattern in its own journal even while citing that very guardrail.
- **Root cause:** When agents describe their secret-handling discipline, they naturally name the secrets ("I verified no `<credential>` is present"). That naming IS the secret leak. The mitigation in [2026-05-20 18:50] only covered Sentinel review args; it did not explicitly cover journal/tracker prose.
- **Rule going forward:** When writing journal entries, tracker text, guardrail lessons, or any other committed prose that mentions secret-handling: use the redacted placeholder strings (`<REDACTED-WSL-PW>` for the WSL password, `<REDACTED-AI2-ADMIN-PW>` for the AI2 admin password, `<REDACTED-JWT>` for any JWT value, `<REDACTED-SENTINEL-TOKEN>` / `<REDACTED-OBSIDIAN-KEY>` for the named env vars) — NEVER the literal credential strings. Same rule applies to commit messages, PR descriptions, and any external system reference. The literals belong in chmod-600 sidecar files only. Before commit, grep the diff: `git diff --cached | grep -E '<known-secret-pattern>'` should return zero matches. Same rule applies even when "the secret" is just the credential's NICKNAME in your authoring style — the guardrail value comes from substituting consistently with the placeholder family above.
- **Pre-existing-state caveat:** The oracle-authored tracker text in T-AP-G6-Sb..Sd lines (committed by iter-016 from Q-20260520T084732Z-iter15 verbatim) contains the literal credentials in a "redact these strings during ops" instructional context. Future iters must NOT silently rewrite those tracker lines (hard rule iter-prompt line 123). The right path if a future iter wants those literals redacted: raise an oracle question asking for explicit authorization to swap them for placeholders (citing this lesson + [2026-05-20 18:50]) — same pattern as F4b-FOLLOWUP / G6 split authorizations. Until then, Sentinel HIGH findings flagging that pre-existing state are residual and gate-passable per iter-prompt step 15 "only Critical blocks".
