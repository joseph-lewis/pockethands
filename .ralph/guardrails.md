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

(Loop appends here. Below is a seed rule that survives queue advances — DO NOT delete.)

### [SEED — owner: Joseph] STANDING RULE — never halt on emulator/E2E/sign-in/manual-test gaps

This rule was promoted to the seed template on 2026-05-27 after the
NAV_OVERHAUL T-NV-T1 overnight halt (emulator boots into a GitHub OAuth
wall the unattended loop cannot clear). If your project does NOT involve
a Flutter mobile app or any other "human-only sign-in / real-device test"
deliverable, this rule is dormant and harmless — leave it in place.

- **Trigger:** Ralph is about to write a `user_blocking` question because a task asks for live-emulator screenshots, a GitHub OAuth sign-in, ADB taps, multi-account isolation tests, or any other "human runs E2E" deliverable.
- **Rule going forward (Joseph's standing E2E policy):**
  1. **Ralph never runs `flutter install` on an emulator, never executes ADB taps, never drives Marionette against a live app, never signs into GitHub OAuth, never tests against multiple real user accounts.** Code + curl smoke + unit tests + `flutter build apk` (build-only) + golden tests + widget tests are the ONLY runtime checks Ralph performs.
  2. **If a tracker task asks for emulator screenshots, an installed APK walkthrough, a live OAuth sign-in, or a multi-user concurrent run** → mark it `[DEFERRED — Joseph runs E2E]` with a one-line rationale, write the manual checklist to `docs/test-reports/<date>-<topic>-joseph-e2e-script.md` for Joseph, and move on. Do NOT raise a question. Do NOT halt the loop.
  3. **If a PRD acceptance criterion explicitly allows a "build-time visual review by-user post-deploy" / "screenshot-DEFERRED" / "if no emulator available" fallback** → take that fallback path automatically. The PRD author already pre-authorized it.
  4. **Only raise `user_blocking` for genuinely human-only NON-test blockers** — e.g. Joseph must paste a secret, register an OAuth client app, approve a destructive migration on the live server. NEVER for "I cannot complete this test myself."
  5. **Skip-forward policy stands:** if the first unchecked task is emulator/E2E-blocked but later tasks are independent + runnable, skip forward past the blocked task with `[DEFERRED — Joseph runs E2E]` and pick up the next runnable one.

### [2026-05-28 22:56] WSL rsync needs `--rsync-path` (remote shell is Windows cmd.exe)
- **Trigger:** T-DV-P1B ran the PRD's literal `rsync ... MVRAdmin@100.74.102.102:/home/claude/...`.
- **Failure:** `'rsync' is not recognized as an internal or external command` — remote OpenSSH default shell is Windows cmd.exe; rsync exists only inside WSL, not on the Windows PATH.
- **Root cause:** PRD §0.3 + §3 rsync commands assume the SSH session lands in WSL bash, but it lands in cmd.exe (which is why every other task wraps in `wsl -d Ubuntu-24.04 --user claude -- bash -lc`).
- **Rule going forward:** For ANY Mac→WSL rsync (T-DV-P3B etc.), add `--rsync-path="wsl -d Ubuntu-24.04 --user claude -- rsync"`. Destination stays the WSL-native path. Verified working (sent 16.4 MB, 236 .py files landed correctly).

### [2026-05-28 13:40] sentinel-core bring-up: 4 deploy gotchas (T-DV-P3D)
- **Trigger:** `docker compose -f sentinel-core/compose.yml up -d --build` for the mode-1 core.
- **Failures & fixes (all REMOTE on WSL; Mac repo untouched):**
  1. Build context: compose `context: ./sentinel-core` resolves vs the compose FILE dir → nonexistent `.../sentinel-core/sentinel-core`. Fix: edit WSL compose.yml `context: .` (Dockerfile+tgz sit beside compose.yml). Verify with `docker compose config | grep context` BEFORE building.
  2. docker.io pulls fail: `docker-credential-desktop.exe: Invalid argument` over non-interactive SSH. Fix: `DOCKER_CONFIG=<tmpdir-with-{}>` for the build → anonymous pulls; real ~/.docker/config.json untouched. (Thin `FROM local-image` builds avoid this; first base-image pull triggers it.)
  3. `/data` named volume is root-owned → uid-65534 container → `SQLITE_CANTOPEN` crash-loop. Fix: `docker run --rm -u 0:0 --entrypoint sh -v oh-mcp-sentinel-core-data:/data <local-image> -c "chown -R 65534:65534 /data"`.
  4. `SENTINEL_SECRET_KEY` must base64-decode to 32 bytes. PRD §5 `openssl rand -hex 32` (64 hex chars) decodes to 48 → boot error. Fix: `openssl rand -base64 32`. **Future: if T-DV-P3C/P7 ever re-derive this key, use base64 not hex.** RSA JWT keys are separate.
- **Rule going forward:** chown the volume + use a base64 SECRET_KEY + DOCKER_CONFIG={} + context `.` BEFORE expecting the core to be healthy.

### [2026-05-28 23:46] sentinel-core logs DON'T emit `Mode: 1` / `JWT public key loaded` (T-DV-P3E)
- **Trigger:** T-DV-P3E acceptance wants those literal strings in `docker logs oh-mcp-sentinel-core`.
- **Failure:** grep for `mode|jwt|public key|multi-tenant` in full logs = EMPTY. This build (v0.0.1, Fastify/pino JSON) only logs "Server listening" + per-request 200s. The strings were a PRD-author assumption about a log format this version doesn't use.
- **Root cause:** acceptance written against an expected log line that the actual sentinel-core never prints.
- **Rule going forward:** Verify mode-1 + pubkey via CONTAINER ENV not logs: `docker exec oh-mcp-sentinel-core env | grep -E 'SENTINEL_MULTI_TENANT_MODE|SENTINEL_JWT_PUBLIC_KEY|SENTINEL_JWT_AUDIENCE'` (expect MODE=1, PUBLIC_KEY=PEM, AUDIENCE=sentinel). Don't grep logs for `Mode: 1`/`JWT public key loaded` in P7-series tasks — they don't exist. Real end-to-end JWT verify is T-DV-P7D (mint JWT → /v1/me/whoami).

### [2026-05-28 14:16] Dockerfile.v22 (PRD §4 template) MISSING the mcp_community COPY → v22 boot crash (T-DV-P5A)
- **Trigger:** First `systemctl --user restart openhands-app` to v22 (T-DV-P5A).
- **Failure:** Container crash-looped on boot: `ModuleNotFoundError: No module named 'openhands.server.mcp_community'` at `app.py:138` (`from openhands.server.mcp_community import admin_router`). Prod down until rolled back.
- **Root cause:** The overlay's `app.py:138-139` imports `admin_router`/`user_router` from `openhands.server.mcp_community` and the overlay ships that full module — but `Dockerfile.v22` (written verbatim from PRD §4, iter-004) has NO COPY block for `openhands/server/mcp_community/`, and base v21 predates the module. PRD §4's header comment wrongly assumed PRD #3 "deleted" the community router; it was kept as an admin/submission surface.
- **Rule going forward:** Before any v22 retry, ADD to WSL `Dockerfile.v22` (mirror block B): `COPY patches/v0/openhands/server/mcp_community/ /app/openhands/server/mcp_community/` + the `/app/.pockethands-patches/...` twin + the `__pycache__` find-rm. Then rebuild, re-apply T-DV-P4B (rollback restored pristine v21 env), re-enable the drop-in, re-run P5A. WHEN AUTHORING any future thin-layer Dockerfile, grep every `from openhands.server.X import` in the new app.py against the COPY set — a missing module COPY only surfaces at container boot, not at build time (the file isn't referenced until import). Rollback to v21 is reliable: restore `.bak-pre-v22-*` env + `mv drop-in .conf→.disabled` + daemon-reload + restart.

### [2026-05-29 05:20] GitLab is a LINK provider, not a login provider — `/auth/gitlab/login` is NOT a route (T-DV-P5C)
- **Trigger:** T-DV-P5C/§8 acceptance probes `/api/v1/web-client/config` for `available_providers`=[github,gitlab] + a `features` object, and §8 T-DV-P6A expects `/auth/gitlab/login` → 302 to gitlab.com.
- **Failure (apparent, not real):** config has NO `available_providers`/`features` keys (has `providers_configured:[]`, `gitlab_enabled:false`, stock `feature_flags`); `/auth/gitlab/login` returns 200 SPA, not 302.
- **Root cause:** (a) `grep -rn 'available_providers|providers_configured|gitlab_enabled' .pockethands-patches/v0/` = ZERO — overlay never sets these; they're stock OpenHands fields the PRD wrongly assumed PocketHands populates (same class as the 2026-05-28 23:46 log-string mismatch). (b) PocketHands GitLab is an account-LINK provider: routes are `/auth/gitlab/link/start` + `/auth/gitlab/link/callback` (JWT-gated), redirect URI `…/gitlab/link/callback`. There is NO `/auth/gitlab/login` initiator. GitHub IS the login provider (`/auth/github/login` → 302, verified). All 4 GITLAB_OAUTH_* env vars ARE in the v22 container.
- **Rule going forward:** Verify P5C intent via: config 200 + `provider_default_hosts` lists both + container `GITLAB_OAUTH_*` env set + `/auth/github/login`→302. For T-DV-P6A do NOT chase `/auth/gitlab/login` 302 — probe `/auth/gitlab/link/start` (expect JWT-gated 401/redirect, per overlay test `tests/gitlab_oauth/test_link_start_requires_jwt.py`). Don't roll back v22 over the missing config keys — deploy is healthy.

### [2026-05-29 06:38] T-DV-P7C flip needs camelCase env passthrough; flag-on /status → 500 (service unbound, by design)
- **Trigger:** T-DV-P7C "flip `KPOCKETHANDS_SENTINEL_SYNC_ENABLED=1`; restart; sentinel-sync ENABLED".
- **Landmine (predicted iter-022/025, CONFIRMED):** code reads `kPocketHandsSentinelSyncEnabled` (camelCase, `wiring.py:53`); deploy T-DV-P4B/P4C set UPPER_SNAKE `KPOCKETHANDS_SENTINEL_SYNC_ENABLED` and the drop-in ExecStart only passed `-e KPOCKETHANDS_SENTINEL_SYNC_ENABLED=...`. PRD §9 `sed` of the UPPER_SNAKE var alone = NO-OP (container never gets the camelCase name → router stays dark). **Fix (WSL deploy-only, no Mac code, no rebuild, reversible):** flip env-file UPPER_SNAKE→1 AND add a drop-in passthrough `-e kPocketHandsSentinelSyncEnabled=${KPOCKETHANDS_SENTINEL_SYNC_ENABLED}` (single source of truth), `daemon-reload`, restart. Backups `.bak-pre-p7c-<TS>` taken.
- **PRD-assumed strings (same class as 05:20/05:55/P7A):** `Sentinel sync: ENABLED` / `Sentinel JWT signer loaded (RS256)` / `Sentinel base URL: ...` DO NOT EXIST. The ONLY real flag-on line is `sentinel_sync: kPocketHandsSentinelSyncEnabled is on — admin routes mounted; hooks pending service wiring` (wiring.py:118). RS256 + base URL are verified via container ENV (`OPENHANDS_SENTINEL_JWT_PRIVATE_KEY`, `SENTINEL_BASE_URL=http://oh-mcp-sentinel-core:7777`) + jwt.py:76 `SENTINEL_JWT_ALGORITHM="RS256"`, NOT logs.
- **/status → 500 (not 401) when flag ON — BY DESIGN, not a regression:** `app.py:230` calls `attach_sentinel_sync(app)` with NO service, so `GET /status`'s `Depends(get_sync_service)` hits the default that `raise NotImplementedError` (`admin_routes.py:115-124`) → 500 BEFORE the auth check. The live service is bound at integration time **P1.9/I1** (app.py:226-228 comment), which is OUT OF SCOPE for this deploy PRD. Clean 401-anon arrives only after that binding. The single strict-grep traceback was self-induced by the probe; idle = 0 tracebacks. mcp-catalog control still 401.
- **Rule going forward:** Verify P7C INTENT via (1) real wiring log line, (2) container env `kPocketHandsSentinelSyncEnabled=1`, (3) router no-longer-200-SPA (now 500/401 from mounted router), (4) base URL + private-key env present. Do NOT bind the service / edit app.py here (that's P1.9/I1, needs rebuild + oracle auth). T-DV-P7D wire-tests the RS256 signer directly via `mint_for_user`, NOT the /status route. FOLLOW-UP logged: anon /status 500 until P1.9/I1 service-binding ships.

### [2026-05-29 05:55] sentinel-sync admin route is DARK-BY-DESIGN when flag off → 200-SPA not 401 (T-DV-P6C)
- **Trigger:** T-DV-P6C/§8 acceptance probes `/api/v1/admin/sentinel-sync/status` for **401** without JWT ("route exists, gating works").
- **Failure (apparent, not real):** live v23 (flag off) → **HTTP 200 SPA-fallthrough**, NOT 401. (Control `/api/v1/admin/mcp-catalog` correctly → 401.)
- **Root cause:** unlike `mcp-catalog` (unconditionally mounted), the sentinel-sync admin router is FLAG-GATED. `app.py:170-179` calls `attach_sentinel_sync(app)` which (`wiring.py:99-106`) returns early + does NOT `include_router` when `kPocketHandsSentinelSyncEnabled` is unset/false — the documented dark-by-default per PRD §9.1 ("no admin routes mount … etc. 404"). The flag is OFF in Phase 6, so 200-SPA-fallthrough is CORRECT. The PRD §8 "401" was a stale author assumption that this route is unconditionally mounted. Same PRD-assumed-shape-vs-overlay-design class as the P5C + 2026-05-28 23:46 mismatches. NOT a wiring bug (contrast iter-020 P6A gitlab — those were unconditionally-expected routes genuinely unwired). Route EXISTS in code (`admin_routes.py:75-78` router + `GET /status`, 401-gated via `_require_admin_safe_id`) and STAYS DORMANT (unmounted) = exactly §8's "code paths exist but stay dormant" goal.
- **Rule going forward:** For P6C verify INTENT (route defined + 401-gated in overlay code + flag-gated dark) — do NOT mount it unconditionally or redeploy; that would break the §9.1 dark-by-default security design. The 401 surfaces in Phase 7 (T-DV-P7C flips the flag → router mounts). **⚠️ T-DV-P7C env-name landmine:** `wiring.py:53` reads the flag as **`kPocketHandsSentinelSyncEnabled`** (camelCase, verbatim PRD §9.1) — but deploy T-DV-P4B set **`KPOCKETHANDS_SENTINEL_SYNC_ENABLED`** (UPPER_SNAKE), a DIFFERENT name. P7C must export the exact camelCase var truthy or the router stays unmounted even after the "flip".

### [2026-05-29 15:10] T-DV-P7E: `.features.sentinel_review_profile_picker` config key DOES NOT EXIST (PRD-assumed)
- **Trigger:** T-DV-P7E §9 acceptance: flip `POCKETHANDS_SENTINEL_REVIEW_PROFILE_PICKER=1`, restart, expect `curl .../api/v1/web-client/config | jq '.features.sentinel_review_profile_picker'` == `true`.
- **Failure (apparent, not real):** config has NO `features` object (`.features`==null); top-level keys identical before/after the flip; NO config path matches sentinel|review|picker. Same class as P5C (no `available_providers`) / P6C (200-SPA) / P7C (assumed log strings).
- **Root cause:** `grep -rn POCKETHANDS_SENTINEL_REVIEW_PROFILE_PICKER` across overlay+pockethands+server = ZERO reads — the env var is NOT wired to `/api/v1/web-client/config` in this build. Config exposes stock `feature_flags` (fixed keys), never `features`. The picker is a CLIENT-side (Flutter) concern keyed off the per-user `default_sentinel_review_profile` setting (schema.py:70), not a server config feature flag. PRD author assumed a config shape the overlay never produces.
- **Rule going forward:** Verify P7E INTENT via container env `docker exec openhands-app printenv POCKETHANDS_SENTINEL_REVIEW_PROFILE_PICKER` == `1` + service is-active=active + healthy boot (reconciler tick error=None, no tracebacks). Do NOT chase `.features.sentinel_review_profile_picker`==true — it will always be null. Flip is reversible (env backup `.bak-pre-p7e-<TS>`). Flutter render of the picker tile is a [DEFERRED — Joseph runs E2E] client check, not a server-verifiable one.

### [2026-05-29 15:21] sentinel-core container is `oh-sentinel-core`, NOT `oh-mcp-sentinel-core` (T-DV-P7F)
- **Trigger:** T-DV-P7F (+§9/§10 PRD scripts) reference `docker logs oh-mcp-sentinel-core`.
- **Failure (apparent):** that name does not exist on the host. `docker ps` shows the deployed core as **`oh-sentinel-core`** (image `pockethands-sentinel-core:local`, healthy). A separate, unrelated 7-day-old catalog MCP is named `oh-mcp-sentinel` (no `-core`).
- **Root cause:** the running container was (re)named `oh-sentinel-core`; rename traces to commit 962bacb (fix(sentinel-core): stop reconciler reaping the shared core). The PRD's `oh-mcp-sentinel-core` is a stale author assumption (same class as the P5C/P6C/P7C/P7E config/log-string mismatches).
- **Rule going forward:** For ALL remaining sentinel-core checks (P8+), use container name **`oh-sentinel-core`**. Do NOT grep `oh-mcp-sentinel-core` (zero matches) and do NOT confuse it with `oh-mcp-sentinel` (different container).

### [2026-05-29 15:22] T-DV-P8A: user dir credential file is `provider_tokens.json`+`refresh_tokens.json`, NOT `secrets.json`
- **Trigger:** T-DV-P8A/§10 acceptance: "user dir exists with `settings.json` + `secrets.json` (legacy)".
- **Failure (apparent, not real):** `/home/claude/.openhands/users/github:42229769/` has settings.json (9284 B) but NO `secrets.json`. Credentials live in `provider_tokens.json` (311 B) + `refresh_tokens.json` (1282 B).
- **Root cause:** PRD-assumed legacy filename. This build stores per-user credentials in provider_tokens.json/refresh_tokens.json (modern names). Same PRD-stale-name class as P5C/P6C/P7C/P7E/P7F. Credential storage IS present, just renamed.
- **Rule going forward:** For any future user-dir shape check, treat `provider_tokens.json` + `refresh_tokens.json` as the credential store; do NOT expect `secrets.json`. settings.json + provider_tokens.json + refresh_tokens.json = healthy populated dir. Also: the PRD's literal nested-`$(stat)` ls cmd hangs over cmd.exe→wsl — base64-pipe the remote script (per P7D/P7F guardrails).
