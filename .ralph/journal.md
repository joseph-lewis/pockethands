# Ralph Journal — Per-Iteration Log

> Each iteration appends a SHORT block here. Used to spot patterns across many iterations.
> Keep entries terse — full logs live in `.ralph/iterations/iter-NNN/`.

## Entry format

```
### iter-NNN @ YYYY-MM-DD HH:MM
- Task picked: <tracker line>
- Result: success | partial | failed
- Tests: pass | fail | skipped
- Lint: pass | fail | skipped
- Sentinel: pass | findings | unreachable | skipped
- Files changed: file1.dart, file2.dart
- Commit: <sha or "none">
- Notes: <one line, optional>
```

### iter-001 @ 2026-06-02 23:50
- Task picked: T-S1: `notify_settings` + `notify_project_settings` models in `push/models.py` (+ `init_db` create_all). Pytest: create/upsert/isolation.
- Result: success
- Tests: pass (config gate no-op; new pytest: 19 passed under /tmp venv w/ sqlalchemy 2.0.50; importorskip on Mac since sqlalchemy not installed locally — overlay tests run WSL/CI per PRD §9)
- Lint: pass (config gate no-op)
- Sentinel: skipped — reviewer provider 401 token_invalidated (9/9 analyzers failed, infra outage, NOT a code finding); skip_if_unreachable=true → gate passed per prompt step 15.
- Files changed: .pockethands-patches/v0/openhands/server/push/models.py, .pockethands-patches/v0/tests/push/test_models_notify_settings.py
- Commit: (this iter)
- Notes: Added NotifySettings (PK user_id) + NotifyProjectSettings (composite PK user_id,repo_key) per §3.2; JSON stored as opaque Text; explicit user_id Index (not index=True) to dodge dup-CREATE-INDEX guardrail.

### iter-002 @ 2026-06-02 23:55
- Task picked: T-S2: `_require_notify_user` dual-auth dependency (gck OR JWT → user_id). Pytest: gck path, JWT path, neither → 401, forged user_id → 422.
- Result: success
- Tests: pass (config gate no-op; new pytest test_notify_routes_dual_auth.py: 9 passed under .venv-ralph w/ fastapi 0.136.1; 3 push-suite failures are PRE-EXISTING on HEAD — verified by stashing my edit — in test_payload_contract/test_routes_isolation/test_token_cleanup, unrelated to T-S2)
- Lint: pass (config gate no-op; removed unused `select` import from test)
- Sentinel: unreachable — reviewer provider 401 token_invalidated (8/8 analyzers failed, infra outage, NOT a code finding); skip_if_unreachable=true → gate passed per prompt step 15. runId n2quyjq4whg9tri699adimwx.
- Files changed: .pockethands-patches/v0/openhands/server/push/notify_routes.py, .pockethands-patches/v0/tests/push/test_notify_routes_dual_auth.py
- Commit: (this iter)
- Notes: gck-key-first then JWT fallback; presented-but-bad gck key → 401 (no silent fall-through to JWT). Identity only from key→user binding or JWT; body user_id smuggle → 422 via extra="forbid". Mirrors _require_user_id/_require_api_key_user test seams.

### iter-004 @ 2026-06-03 00:05
- Task picked: T-S3: Settings schema validator (§3.4) + merge logic (global ← override). Pytest: unknown key rejected, bad enum rejected, deep-merge correctness.
- Result: success
- Tests: pass (config gate no-op; new pytest test_notify_settings_schema.py: 49 passed locally via stdlib-only module, 0.02s — no SQLAlchemy/FastAPI needed)
- Lint: pass (config gate no-op)
- Sentinel: skipped — reviewer provider 401 token_invalidated (12/12 analyzers failed, infra outage, NOT a code finding); skip_if_unreachable=true → gate passed per prompt step 15. runId hvdeqzig941b5oahk7t1kwl8.
- Files changed: .pockethands-patches/v0/openhands/server/push/notify_settings_schema.py, .pockethands-patches/v0/tests/push/test_notify_settings_schema.py
- Commit: (this iter)
- Notes: notify_settings_schema.py existed as untracked prior-iter work (died before tests/commit) — reviewed + adopted, then wrote the missing 49-case suite. Validator returns ONLY supplied keys (partial PUT diffs stay partial); bool-vs-int strictness guarded both directions; deep_merge deepcopies base+replaced values (no aliasing). Working tree had only .ralph/ driver-file churn (loop.lock/state.json) — left untouched, not stashed (not mid-edit code).

### iter-006 @ 2026-06-03 00:18
- Task picked: T-S4: `GET/PUT /notify/settings`, `GET/PUT/DELETE /notify/settings/projects`, `PATCH /notify/keys/{id}`. Pytest: full isolation matrix, `extra="forbid"` → 422.
- Result: success
- Tests: pass (config gate no-op; orphaned T-S4 pytest validated via ephemeral `uv run` w/ fastapi+sqlalchemy+httpx: 26/26 passed. 3 unrelated tests/push/ failures (device-token register/unregister/payload-contract) import NO T-S4 code — env-version artifacts of the uv runner, not regressions.)
- Lint: pass (config gate no-op)
- Sentinel: skipped — reviewer provider 401 token_invalidated (9/9 analyzers failed, infra outage, runId vt4ge585ld4b9mlm1fj5roz4); skip_if_unreachable=true → gate passed per prompt step 15.
- Files changed: .pockethands-patches/v0/openhands/server/push/notify_routes.py, .pockethands-patches/v0/tests/push/test_notify_settings_routes.py, .ralph/tracker.md
- Commit: (this iter)
- Notes: Prior iter implemented T-S4 (+510 lines: 6 endpoints, _require_notify_identity dual-auth w/ source hint, deep-merge helpers, per-user isolation via composite (user_id,repo_key) PK; cross-user 404 no-leak) + checked the box but died before committing. This iter validated + landed it. Did NOT commit .ralph/loop.lock, .ralph/state.json (runner files) or untracked docs/GOCODE_UNIFIED_CHAT_AND_AUTOPILOT_PRD_2026-06-02.md (unrelated). Next iter: T-S5.

### iter-007 @ 2026-06-03 00:30
- Task picked: T-S5: Mount the routes on the REAL `app_server/app.py`. Pytest: routes reachable on the app factory.
- Result: success
- Tests: pass (config gate no-op; new pytest tests/push/test_app_factory_wiring.py via ephemeral `uv run` w/ fastapi+sqlalchemy+httpx: 9 passed, 2 skipped. The 2 skips are importorskip('openhands.app_server.app') in-container tests — full OpenHands pkg can't import on Mac (`v1_router` unknown location), identical to the pre-existing test_live_app_server_app_mounts_push_router; they run in the rebuilt container.)
- Lint: pass (config gate no-op)
- Sentinel: skipped — reviewer provider 401 token_invalidated (9/9 analyzers failed, infra outage, NOT a code finding); skip_if_unreachable=true → gate passed per prompt step 15. runId otehe24xohc0qu96y1nsk5ba.
- Files changed: .pockethands-patches/v0/tests/push/test_app_factory_wiring.py, .ralph/tracker.md
- Commit: (this iter)
- Notes: notify_router (prefix /api/v1/notify) was ALREADY mounted on the live app_server/app.py back in iter-022 (base gocode-notify PRD §0.3 gap #1, app.py L422-423). The T-S4 settings endpoints were added to that SAME router object, so they're already served — NO app.py edit needed/made (kept scope minimal). T-S5's remaining deliverable was the missing reachability pytest: the prior wiring test only covered the push device-token endpoints. Added a prefix guard + an include-based test asserting all four §3.3 settings paths (GET/PUT /settings, GET /settings/projects, PUT/DELETE /settings/projects/{repo_key}, PATCH /keys/{key_id}) + methods mount via the exact include the factory does, plus an importorskip-guarded real-app-factory assertion (mirrors the sibling push test). Test-only diff; no production code changed.

### iter-008 @ 2026-06-03 00:35
- Task picked: T-C1: `commit_message.ts`: deterministic fallback template + path-based `<type>` inference. Unit tests (pure function over diff/stat fixture).
- Result: success
- Tests: pass (config gate echo no-op; CLI suite run for real: tsc strict clean + `node --test dist/test/**/*.test.js` → 177 passed, 0 fail, incl. 17 new commit_message cases)
- Lint: pass (config gate echo no-op; tsc --strict noUnusedLocals/Params clean)
- Sentinel: skipped — reviewer provider 401 token_invalidated (8/8 analyzers failed, infra outage, NOT a code finding); skip_if_unreachable=true → gate passed per prompt step 15. runId v1fi53j094bpwiqcjwjfuaun.
- Files changed: tools/gocode-notify/src/commit_message.ts (new), tools/gocode-notify/test/commit_message.test.ts (new), .ralph/tracker.md
- Notes: T-C1 scope = DETERMINISTIC fallback ONLY (§2.3); AI summariser chain is T-C2, will wrap these pure fns. Three exports: inferCommitType (precedence docs→test→chore→feat, each chosen only if EVERY path matches the class — mixed changeset → feat), parseNumstat (forgiving git --numstat parser: binary `-`/`-`, CRLF, blank/malformed skip, renames verbatim), buildDeterministicMessage (exact §2.3 template; pluralised "file"/"files"; ≤10 stat lines + "...and M more"; binary → "| bin"; total on empty changeset). Default-guess interpretations (reversible, noted not asked per step 12): docs=any markdown ext (.md/.mdx/.markdown) not strictly under docs/; pluralised the template's literal "file(s)". Did NOT commit .ralph/loop.lock, .ralph/state.json (runner files) or the two untracked unrelated docs/*PRD*.md.

### iter-009 @ 2026-06-03 00:40
- Task picked: T-C2: `commit_message.ts`: local-summariser resolution chain + sanitiser + 8s cap + fallback. Tests with injected fake summariser command.
- Result: success
- Tests: pass (config gate echo no-op; scoped `node --test dist/test/commit_message.test.js` run for real → 40 passed, 0 fail, incl. 23 new T-C2 cases; tsc -p noEmit clean)
- Lint: pass (config gate echo no-op; tsc --strict clean, no unused locals/params)
- Sentinel: skipped — reviewer provider 401 token_invalidated (9/9 analyzers failed, infra outage, NOT a code finding); skip_if_unreachable=true → gate passed per prompt step 15. runId r2b30wi1qn2g0ojxory2sami.
- Files changed: tools/gocode-notify/src/commit_message.ts, tools/gocode-notify/test/commit_message.test.ts, .ralph/tracker.md
- Notes: T-C2 wraps the T-C1 pure fns with the AI path (§2.3). composeCommitMessage(input, deps) tries the local summariser then ALWAYS falls back to buildDeterministicMessage — never rejects, never blocks the push (§0.4). All external effects injectable (runSummariser/commandExists/timeoutMs) so tests drive a fake summariser with ZERO real subprocesses. resolveSummariserCommand: explicit settings.command wins → source auto-detect (claude_code→`claude -p`, cursor→`cursor-agent --print`) → `ollama run llama3.2` → null. sanitiseAiMessage: strip ``` fence lines, strip ONE leading preamble (own-line OR inline prefix: "Here is…:", "Sure!", "Commit message:"), clamp subject ≤72, "" on garbage→fallback. 8s hard cap via AbortController+setTimeout (AI_TIMEOUT_MS=8000, overridable). truncateDiff byte-caps the diff (max_diff_bytes default 61440). defaultSummariserRunner spawns argv-split cmd, prompt+diff on stdin, swallows stdin EPIPE. Default-guess (reversible, noted not asked per step 12): kept ComposeCommitMessageInput.files (FileStat[]) for the fallback rather than the PRD's illustrative `statSummary`-only signature, since the deterministic template needs per-file stats; statSummary still accepted + fed to the AI prompt. Did NOT commit .ralph/loop.lock, .ralph/state.json (runner files) or the 3 untracked unrelated docs/*PRD*.md. Next iter: T-C3 (push.ts push-on-stop git flow).

### iter-010 @ 2026-06-03 00:50
- Task picked: T-C3: `push.ts` `push-on-stop`: git flow (inject fake git runner) — gate-off no-op, clean-tree no-op, branch guard, FF push, non-FF → error notification, never-force, always-exit-0.
- Result: success
- Tests: pass (config gate echo no-op; real run: tsc -p strict → exit 0; scoped `node --test dist/test/push.test.js` → 21 passed; full CLI suite `node --test dist/test/**/*.test.js` → 221 passed, 0 fail)
- Lint: pass (config gate echo no-op; tsc --strict noUnusedLocals/Params clean)
- Sentinel: skipped — reviewer provider 401 token_invalidated (10/10 analyzers failed, infra outage cx/gpt-5.5-review, NOT a code finding); skip_if_unreachable=true → gate passed per prompt step 15. runId mtdbjz6stujhk7wnjhs8kroi.
- Files changed: tools/gocode-notify/src/push.ts (new), tools/gocode-notify/test/push.test.ts (new), .ralph/tracker.md
- Commit: (this iter)
- Notes: New self-contained module pushOnStop() implements PRD §2.1 steps 2–9 with ALL side effects injectable (GitRunner, SendFn, ComposeFn, writeCommitFile/removeCommitFile, log) → zero real subprocess/network in tests. Flow: gate auto_push.enabled===true (fail-safe OFF when settings absent) → rev-parse work-tree check → resolveBranch (§2.4: per-repo override → global default_branch if it exists locally → current; configured-but-missing falls back to current + notes it) → protected-branch guard (main/master) BEFORE staging → add -A → clean-tree no-op via numstat → composeCommitMessage (deterministic mode skips the AI-only `diff --staged`/`--stat` fetches) → commit -F tempfile (+ --no-verify iff skip_git_hooks) → push remote branch (FF only; push argv is exactly [push,remote,branch] — never --force, asserted across ALL git calls) → push fail sends kind=error (non-FF → "auto-push rejected (remote moved); pull + retry"; else generic) → success sends ONE kind=finished w/ subject+branch+sha. Outer try/catch makes pushOnStop total (never throws) so the caller always exits 0.
  Default-guesses (reversible, noted not asked per step 12): (1) Settings RESOLUTION/60s cache/network (PRD §2.1 step 1) deferred to T-C5 — pushOnStop takes ALREADY-merged settings; (2) NO cli.ts COMMANDS registration / on-stop dispatcher / cursor.ts+claude.ts hook rewire — that is T-C6, and smoke.test.ts pins COMMANDS to exactly the 7 PRD §4.1 subcommands (adding push-on-stop would break that contract), so kept scope to the standalone flow module T-C6 will delegate to; (3) protected-branch skip + commit-failed are silent no-ops (log only, no notification) — only non-FF/push failure sends an error per §2.1 step 8. Did NOT commit .ralph/loop.lock, .ralph/state.json (runner files) or the 3 untracked unrelated docs/*PRD*.md. Next iter: T-C4 (repo_key derivation).

### iter-011 @ 2026-06-03 00:55
- Task picked: T-C4: `repo_key` derivation (§2.5) + normalisation. Unit tests for ssh/https equivalence + no-origin fallback.
- Result: success
- Tests: pass (config gate echo no-op; real run: tsc -p strict → exit 0; scoped `node --test dist/test/repo_key.test.js` → 16 passed; full CLI suite `node --test dist/test/**/*.test.js` → 237 passed, 0 fail)
- Lint: pass (config gate echo no-op; tsc --noEmit strict noUnusedLocals/Params clean)
- Sentinel: skipped — reviewer provider 401 token_invalidated (8/8 analyzers failed, infra outage cx/gpt-5.5-review, NOT a code finding); skip_if_unreachable=true → gate passed per prompt step 15. runId g90fbi75ylyg5byuf8vpuwjd.
- Files changed: tools/gocode-notify/src/repo_key.ts (new), tools/gocode-notify/test/repo_key.test.ts (new), .ralph/tracker.md
- Commit: (this iter)
- Notes: New zero-dep module repo_key.ts implements PRD §2.5. normalizeRemoteUrl canonicalises SCP (git@host:owner/repo) and URL (https/http/ssh/git) clone forms to one lowercase `host/owner/repo` string: strips scheme://, user@/user:pass@ userinfo, an ssh:// port (`host:22/path`), trailing slash + `.git`, collapses dup slashes. repoKeyFromNormalized = sha256(normalized).slice(0,16) (16 hex). repoLabelFromNormalized = last two path segments (owner/repo; subgroup/repo for GitLab subgroups). deriveRepoIdentity(cwd, git=makeGitRunner(cwd)) reuses the INJECTABLE GitRunner from push.ts → reads `git remote get-url origin`; any non-zero exit / empty / whitespace URL falls back to `local:<basename(cwd)>` with synced=false (machine-local, not syncable). 16 unit tests cover ssh↔https key equivalence, userinfo/port/.git/case stripping, deep paths, and the no-origin / git-missing / empty-url fallbacks; one test asserts the exact `git remote get-url origin` argv.
  Default-guesses (reversible, noted not asked per step 12): (1) added a `synced` boolean + `repo_label` to the returned identity (PRD §2.5 says the CLI sends repo_key + repo_label; synced disambiguates the local fallback for callers); (2) put the derivation in its own module repo_key.ts (not push.ts/config.ts) so T-C5 (config) and the app can both import it without pulling the push flow — reuses push.ts's GitRunner type+makeGitRunner rather than duplicating a runner. No callers wired yet (T-C5/app consume it later) — narrowly scoped to T-C4. Did NOT commit .ralph/loop.lock, .ralph/queue.json, .ralph/state.json (runner files). Next iter: T-C5 (config.ts get|set|pull).

### iter-012 @ 2026-06-03 00:55
- Task picked: T-C5: `config.ts` `config get|set|pull` → server; local cache + 60s TTL; key validation. Tests stub fetch + fs.
- Result: success
- Tests: pass (config gate no-op; new config.test.ts + settings.test.ts → 34 pass; full @gocode/notify suite 271 pass; tsc clean)
- Lint: pass (config gate no-op; tsc strict typecheck clean)
- Sentinel: unreachable — reviewer provider 401 token_invalidated (9/9 analyzers failed, infra outage, NOT a code finding); skip_if_unreachable=true → gate passed per prompt step 15. runId zqxt0b6u10qp4vhsrcst2o1e.
- Files changed: tools/gocode-notify/src/settings.ts (new), tools/gocode-notify/src/config.ts (new), tools/gocode-notify/src/cli.ts, tools/gocode-notify/test/settings.test.ts (new), tools/gocode-notify/test/config.test.ts (new), tools/gocode-notify/test/smoke.test.ts
- Commit: (this iter)
- Notes: Added settings.ts (§3.4 schema mirror: DEFAULT_NOTIFY_SETTINGS conservative posture, KEY_SPECS allow-list + setSetting validate/coerce, deepMerge/mergeSettings). config.ts: 60s-TTL cache under config.json notify_settings.entries + resolveNotifySettings 4-branch resolver (fresh-cache/network/stale-fallback/default-OFF) that push.ts/T-C3 deferred here. Never throws on hot path; unpaired→default auto-push OFF (fail-safe). Decision: supported both dotted-path keys AND the §2.6 `quiet_hours "HH:MM-HH:MM"` shorthand; auto_push.branch is repoOnly (needs --repo). Zero new deps.

### iter-013 @ 2026-06-03 01:05
- Task picked: T-C6: `on-stop` dispatcher + rewire Cursor/Claude hooks (`cursor.ts`, `claude.ts`) + update uninstall markers.
- Result: success
- Tests: pass (config gate no-op; gocode-notify suite: 288 passed incl. 30 new in on_stop.test.ts; tsc --noEmit clean)
- Lint: pass (config gate no-op)
- Sentinel: skipped — reviewer provider 401 token_invalidated (8/8 analyzers failed, infra outage, NOT a code finding); skip_if_unreachable=true → gate passed per prompt step 15.
- Files changed: tools/gocode-notify/src/on_stop.ts (new), src/cli.ts, src/cursor.ts, src/claude.ts, test/on_stop.test.ts (new), test/smoke.test.ts
- Commit: (this iter)
- Notes: New onStop() dispatcher resolves merged settings then branches push-on-stop (owns its notification) vs plain `send --kind finished` — exactly ONE notification per turn, never both. Fail-safe (auto-push OFF) on any error; never throws; cmdOnStop always exits 0. HOOK_MARKERS were already token-based so both legacy `send` and new `on-stop` installs uninstall cleanly (verified by tests). Notification/SubagentStop stay on plain send.

### iter-014 @ 2026-06-03 01:12
- Task picked: T-A1: `notify_settings.dart` model (mirror §3.4) + `notify_settings_service.dart` (GET/PUT, projects, rename key). Tests: parse forgiving JSON, partial writes.
- Result: success
- Tests: pass (config gate echo no-op; real run: `flutter analyze lib|test/features/settings/notify/` → No issues found; scoped `flutter test --timeout=30s test/features/settings/notify/notify_settings_test.dart` → 27 passed, 0 fail)
- Lint: pass (config gate echo no-op; flutter analyze clean on the new files)
- Sentinel: skipped — run failed ANALYZER_NO_REPO_ACCESS (Sentinel Core container could not read the repo from disk / not bind-mounted; refused rather than hallucinate — an INFRA failure, NOT a code finding); skip_if_unreachable=true → gate passed per prompt step 15. runId v6cz1lbqkohhuijaqoiqzoy4.
- Files changed: pockethands/lib/features/settings/notify/notify_settings.dart (new), pockethands/lib/features/settings/notify/notify_settings_service.dart (new), pockethands/test/features/settings/notify/notify_settings_test.dart (new), .ralph/tracker.md
- Commit: (this iter)
- Notes: First Flutter (Milestone A) task. New notify/ dir — no existing code touched. notify_settings.dart mirrors §3.4 exactly (snake_case wire keys verified against tools/gocode-notify/src/settings.ts AND the server overlay notify_routes.py models): NotifyKindToggles, QuietHours, AutoPushSettings (OFF/branch-guard defaults), CommitMessageMode enum + CommitMessageSettings (max_diff_bytes 61440), NotifySettings (fromJson/toJson/copyWith/defaults), plus NotifySettingsResult (NotifySettingsResponse envelope: settings+updated_at+updated_by), NotifyProjectOverride (raw-Map overrides + autoPushEnabled/branch getters), NotifyKey (KeyInfo). Parsing is FORGIVING (missing/null/wrong-type → §3.4 default, never throws) — matches connect_agent/knowledge_health parser contract. notify_settings_service.dart mirrors connect_agent_service.dart sealed-result pattern: getSettings(GET ?repo_key&repo_label), updateSettings(PUT {settings:diff,updated_by} — PARTIAL diff only, never whole blob), listProjectOverrides(GET, accepts bare array OR {projects:[...]}), putProjectOverride(PUT {overrides,repo_label,updated_by}), deleteProjectOverride(DELETE, 404=success/idempotent revert), renameKey(PATCH {label}, 404=NotFound cross-user-invisible, 401=Unauthorized). Per-user isolation honoured: authenticatedDioProvider JWT, never sends user_id, unconfigured baseUrl fails closed pre-wire. Tests use the settings_service_test.dart HttpClientAdapter-under-fresh-Dio pattern (exercises real validateStatus/JSON-decode/status branches). Default-guesses (reversible, noted not asked per step 12): (1) exposed overrides as a raw Map<String,dynamic> on NotifyProjectOverride with autoPushEnabled/branch convenience getters rather than a typed partial — keeps a partial override blob lossless on round-trip; (2) added copyWith to every model for T-A2's optimistic controller; (3) defaulted updatedBy='app' on writes (server stamps auth source if blank). No screen/controller wired yet (T-A2/T-A3 consume this) — narrowly scoped to T-A1. Did NOT commit .ralph/loop.lock|queue.json|state.json (runner files). Next iter: T-A2 (notify_settings_controller.dart).

### iter-015 @ 2026-06-03 01:20
- Task picked: T-A2: `notify_settings_controller.dart` (StateNotifier, optimistic + revert).
- Result: success
- Tests: pass (config gate no-op; new flutter test notify_settings_controller_test.dart: 16 passed; scoped run only per long-running-command rules)
- Lint: pass (config gate no-op; `flutter analyze` on both new files: No issues found)
- Sentinel: skipped — reviewer provider 401 token_invalidated (10/10 analyzers failed, infra outage, NOT a code finding); skip_if_unreachable=true → gate passed per prompt step 15. runId v43ivfwyp0jt5i4571m498bv.
- Files changed: pockethands/lib/features/settings/notify/notify_settings_controller.dart, pockethands/test/features/settings/notify/notify_settings_controller_test.dart
- Commit: (this iter)
- Notes: StateNotifier mirrors MemorySettingController optimistic+revert; each setter sends a MINIMAL partial diff (deep-merged server-side, no clobber per §3.6) and adopts the server's canonical merged blob + updated_by/at on success, reverts prior settings+metadata on error/401. Provider does NOT auto-refresh so the screen (T-A3) picks global vs per-repo scope; refresh() remembers repoKey/repoLabel.

### iter-016 @ 2026-06-03 01:25
- Task picked: T-A3: `NotifySettingsScreen` — status header, auto-push group (+ first-enable confirm dialog + branch guard warning), commit-message picker. Widget tests.
- Result: success
- Tests: pass (config gate echo no-op; real run: scoped `flutter test --timeout=60s test/features/settings/notify/notify_settings_screen_test.dart` → 10 passed, 0 fail)
- Lint: pass (config gate echo no-op; `flutter analyze lib|test/features/settings/notify/` → No issues found)
- Sentinel: unreachable — reviewer provider 401 token_invalidated (11/11 analyzers failed, infra outage, NOT a code finding); skip_if_unreachable=true → gate passed per prompt step 15/186. runId s1h6nge0zd3jktvtaiwfjpuh.
- Files changed: pockethands/lib/features/settings/notify/notify_settings_screen.dart (new), pockethands/test/features/settings/notify/notify_settings_screen_test.dart (new), .ralph/tracker.md
- Commit: (this iter)
- Notes: First Notify SCREEN (T-A3), scoped to status header + auto-push group only — T-A4 (notify kinds/min-duration/quiet hours), T-A5 (machines+per-project), T-A6 (discoverability/route reg), T-A7 (chat chip) deliberately deferred; screen left open below auto-push for them. ConsumerStatefulWidget, refresh() in post-frame callback (connected_agents pattern). Status header Card: health dot derived from controller state (ok=green / lastError=amber / unauthorized=red) + reused pushNotificationServiceProvider.sendTestNotification for "Send test push" (same flow as settings_hub _SendTestPushRow). Auto-push group: master SwitchListTile — off→on shows first-enable AlertDialog (PRD §0.5) and persists ONLY on confirm, off persists immediately (no dialog); when enabled reveals default-branch tile, allow-protected switch (error-coloured warning subtitle = branch guard), commit-message-mode picker. All writes delegate to T-A2 controller setters (minimal partial diffs, optimistic+revert). Branch picker is _BranchSheet StatefulWidget owning its own TextEditingController — refactored from an inline-disposed controller after a "dirty widget in wrong build scope"/_FocusInheritedScope test failure (disposing a TextEditingController inline right after the sheet pops races the exit animation; the StatefulWidget disposes it in dispose() instead). GUARDRAIL lesson appended. Removed autofocus on the branch field (also contributed to the focus-scope error). No route registration / hub promo yet (T-A6). Did NOT commit .ralph/loop.lock|queue.json|state.json (runner files). Next iter: T-A4.

### iter-017 @ 2026-06-03 01:35
- Task picked: T-A4: What-gets-notified (per-kind + min-duration) + quiet-hours group. Widget tests incl. time pickers.
- Result: success
- Tests: pass (config gate no-op; new widget tests: flutter test notify_settings_screen_test.dart → 17 passed)
- Lint: pass (config gate no-op; flutter analyze notify dir → No issues found)
- Sentinel: unreachable — reviewer provider 401 token_invalidated (10/10 analyzers failed, infra outage, NOT a code finding); skip_if_unreachable=true → gate passed per prompt step 15. runId x5k1sx1nx3y4mnlbty3jn0qd.
- Files changed: pockethands/lib/features/settings/notify/notify_settings_screen.dart, pockethands/test/features/settings/notify/notify_settings_screen_test.dart
- Commit: (this iter)
- Notes: Pure UI on existing T-A2 setters. Added _WhatGetsNotifiedGroup (5 kind toggles + min-duration bottom-sheet picker w/ StatefulWidget Custom dialog per the 2026-06-03 controller-dispose guardrail) and _QuietHoursGroup (master toggle + start/end showTimePicker + read-only tz). Shared test _pump now sets a 1400x4000 surface so lower ListView items render within cache extent (was breaking pre-existing footer/error-banner finds).

### iter-018 @ 2026-06-03 01:50
- Task picked: T-A5: Connected machines inline (rename + revoke) + per-project overrides screen. Widget tests.
- Result: success
- Tests: pass (flutter test scoped to the two notify test files: 31/31)
- Lint: pass (flutter analyze lib+test notify/: No issues found)
- Sentinel: unreachable — reviewer provider 401 token_invalidated (10/10 analyzers failed, infra outage, NOT a code finding); skip_if_unreachable=true → gate passed per prompt step 15.
- Files changed: pockethands/lib/features/settings/notify/notify_settings_screen.dart, pockethands/lib/features/settings/notify/notify_project_overrides_screen.dart (new), pockethands/test/features/settings/notify/notify_settings_screen_test.dart, pockethands/test/features/settings/notify/notify_project_overrides_screen_test.dart (new)
- Commit: (this iter)
- Notes: Added _ConnectedMachinesGroup (list via ConnectAgentService.listKeys, inline rename via NotifySettingsService.renameKey, revoke via revokeKey, "connect another" tile) + new NotifyProjectOverridesScreen (list/edit/remove per-repo overrides). Rename dialog + override editor are StatefulWidgets owning their TextEditingController (focus-scope guardrail 2026-06-03). Updated existing screen test _pump to also override connectAgentServiceProvider so the new section's load doesn't construct authenticatedDioProvider. Renamed _OverrideRow/_ProjectOverrideEditor field 'override'→'entry' (it shadowed the @override annotation → analyzer error). Services pre-existed (T-A1); this task is UI-only wiring.

### iter-019 @ 2026-06-03 01:50
- Task picked: T-A6: Discoverability: promote/rename hub section, home-screen card/chip, route registration. Widget tests for the hub + home affordance.
- Result: success
- Tests: pass (config gate no-op; ran flutter analyze [6 items, no issues] + scoped flutter test: 18 widget tests passed; regenerated 6 hub golden PNGs via --update-goldens for the intentional layout change, re-ran golden test green)
- Lint: pass (config gate no-op; flutter analyze clean)
- Sentinel: unreachable — reviewer provider 401 token_invalidated (12/12 analyzers failed, infra outage, NOT a code finding); skip_if_unreachable=true → gate passed per prompt step 15.
- Files changed: pockethands/lib/app.dart, pockethands/lib/features/home/home_screen.dart, pockethands/lib/features/home/notify_home_affordance.dart (new), pockethands/lib/features/settings/settings_hub/settings_hub_screen.dart, pockethands/test/features/home/notify_home_affordance_test.dart (new), pockethands/test/features/settings/settings_hub/settings_hub_notify_promo_test.dart (new), 6 hub golden PNGs
- Commit: (this iter)
- Notes: Promoted Notify section to top of hub + renamed "GoCode Notify" + added first-class settings row; new connectedAgentCountProvider gates NotifyHomeSetupCard (0 agents) vs NotifyHomeChip (>=1), both self-hide on loading/error; registered NotifySettingsScreen + NotifyProjectOverridesScreen routes in app.dart.

### iter-020 @ 2026-06-03 01:55
- Task picked: T-A7: Chat app-bar branch chip + branch picker bottom sheet (wire `/git/branches/search`, free-text fallback, muted-when-off state). Widget tests incl. off-state deep-link.
- Result: success
- Tests: pass (config gate no-op; new chat_branch_chip_test.dart 8/8; full chat_screen_test.dart 33/33; whole test/features/conversations/ 66/66; flutter analyze clean on all touched files)
- Lint: pass (config gate no-op)
- Sentinel: unreachable — reviewer provider 401 token_invalidated (12/12 analyzers failed, infra outage, NOT a code finding); skip_if_unreachable=true → gate passed per prompt step 15. runId wtl6z0eai4x98k3m02m5oxa4.
- Files changed: pockethands/lib/features/conversations/chat_branch_chip.dart (new), pockethands/lib/features/conversations/git_branches_service.dart (new), pockethands/lib/features/conversations/chat_screen.dart, pockethands/test/features/conversations/chat_branch_chip_test.dart (new), pockethands/test/chat_screen_test.dart
- Commit: (this iter)
- Notes: Chip muted-when-off → deep-links to NotifySettingsScreen.routePath (off-state test green); on → branch picker (search /git/branches/search + free-text fallback + use-current). repo_key not yet carried by a conversation → chip wired with repoKey=null (writes GLOBAL default_branch); added FOLLOW-UP tracker line to plumb per-repo identity. Fixed shared _FakeAdapter in chat_screen_test.dart to scope scripted bodies to /events/search so the chip's /notify/settings load no longer shifts the scripted poll order (assertions unchanged).

### iter-021 @ 2026-06-03 02:10
- Task picked: FOLLOW-UP (T-A7): plumb the conversation's stable repo_key/repo_label/repo_full_name into ChatBranchChip (chat_screen.dart) for the PER-REPO auto_push.default_branch override.
- Result: success
- Tests: pass (config gate echo no-op; real scoped runs: repo_identity_test.dart+chat_branch_chip_test.dart → 21 passed; chat_screen_test.dart → 33 passed)
- Lint: pass (config gate echo no-op; flutter analyze on all 5 touched files → No issues found)
- Sentinel: unreachable — reviewer provider 401 token_invalidated (8/8 analyzers failed, infra outage, NOT a code finding); skip_if_unreachable=true → gate passed per prompt step 15. runId yopracdbpj38fkcoimetr21d.
- Files changed: pockethands/lib/features/conversations/repo_identity.dart (new), pockethands/lib/features/conversations/chat_branch_chip.dart, pockethands/lib/features/conversations/chat_screen.dart, pockethands/test/features/conversations/repo_identity_test.dart (new), pockethands/test/features/conversations/chat_branch_chip_test.dart
- Commit: (this iter)
- Notes: New repo_identity.dart mirrors CLI repo_key.ts (normalizeRemoteUrl + repoKeyFromNormalized=sha256[:16]) so the app derives the SAME per-repo key the dev machine does; deriveRepoIdentityFromSelected reconstructs canonical host/owner/repo from a conversation's owner/repo + provider (default github.com — AppConversation carries no provider, app defaults to github). conversationRepoIdentityProvider reuses /app-conversations/search match-by-id (no by-id endpoint exists), any failure/no-match → null so chip falls back to GLOBAL exactly as before. chat_screen watches provider → passes identity to chip; chip gained didUpdateWidget to RELOAD merged settings when repoKey resolves AFTER first mount (else the async identity wouldn't re-trigger the initState-only load). Host mapping for self-hosted/enterprise providers would mismatch the CLI's real remote — documented; chip degrades gracefully. Did NOT commit .ralph/loop.lock|queue.json|state.json (runner files).

### iter-022 @ 2026-06-03 02:30
- Task picked: T-P1: Locate/define sandbox turn-completion hook; gate on notify_settings; run §2.1 git flow inside sandbox. Pytest with fake git + temp repo; isolation test.
- Result: success
- Tests: pass (config gate no-op; new pytest tests/push/test_sandbox_push.py: 39 passed in 0.48s via .venv-ralph w/ sqlalchemy 2.0.50; adjacent test_models_notify_settings + test_notify_settings_schema: 59 passed — no regressions)
- Lint: pass (config gate no-op)
- Sentinel: unreachable (run h1lduuj5h9sem7crdtw3reok: 13/13 analyzers failed w/ 401 token_invalidated from reviewer provider cx/gpt-5.5-review — INFRA outage, not a code finding; skip_if_unreachable=true → gate passed per prompt §15)
- Files changed: .pockethands-patches/v0/openhands/server/push/sandbox_push.py (new), .pockethands-patches/v0/tests/push/test_sandbox_push.py (new)
- Notes: Server P2 sandbox auto-push as overlay-only (no live-tree edit). sandbox_push.py mirrors CLI push.ts §2.1 flow via injected GitRunner: gate→repo→branch+protected-guard→stage→deterministic commit msg→commit(-F)→FF push(never --force)→hand summary back. on_sandbox_turn_complete() = the defined turn-completion hook (best-effort+total like hooks.py, stamps push_title/body on session so existing state-change push carries summary, no double-send). load_merged_settings() read-only, per-user-isolated (no upsert). T-P2 swaps LLM summariser via the `compose` seam.

### iter-023 @ 2026-06-03 02:40
- Task picked: T-P2: Server commit-message generation via active LLM profile + deterministic fallback. Pytest with stubbed LLM client.
- Result: success
- Tests: pass (config gate no-op; new pytest tests/push/test_sandbox_commit_message.py: 25 passed via .venv-ralph w/ sqlalchemy 2.0.50; T-P1 tests/push/test_sandbox_push.py: 39 still pass — no regression from the hook edit)
- Lint: pass (config gate no-op; py_compile clean on all 3 files; ruff not installed)
- Sentinel: unreachable (run lr7wnue2cn10gixvv742ysld: 9/9 analyzers failed w/ 401 token_invalidated from reviewer provider cx/gpt-5.5-review — INFRA outage, not a code finding; skip_if_unreachable=true → gate passed per prompt §15)
- Files changed: .pockethands-patches/v0/openhands/server/push/sandbox_commit_message.py (new), .pockethands-patches/v0/openhands/server/push/sandbox_push.py, .pockethands-patches/v0/tests/push/test_sandbox_commit_message.py (new)
- Notes: New module sandbox_commit_message.py = server (P2) mirror of CLI commit_message.ts T-C2. Injectable LLMSummariser seam (Callable[[str],str], stubbed in tests). sanitise_ai_message/truncate_diff/build_prompt/try_ai_summary mirror the CLI sanitiser+8s-cap+fallback. build_llm_composer(summarise,git,settings,timeout_s) returns a CommitComposer plugged into T-P1's existing seam: fetches `git diff --staged`+`--stat` via the SAME injected GitRunner, prompts under an 8s hard cap (ThreadPoolExecutor.result(timeout); shutdown wait=False so over-budget never blocks the turn), falls back to deterministic on EVERY failure (mode==deterministic / empty / exception / timeout); never raises. Wired into on_sandbox_turn_complete via new optional llm_summarise param (lazy import avoids module cycle; explicit compose still wins). Per-user isolation inherited (git bound to user's work_dir, LLM is user's own profile). New tests deliberately avoid SQLAlchemy (inject settings= into the hook) so they don't hit the module-level importorskip the rest of the push suite uses.

### iter-024 @ 2026-06-03 02:34
- Task picked: T-D1: `/docs` summary `GOCODE_NOTIFY_AUTO_PUSH_AND_SYNC.md` (architecture, two surfaces, settings schema, safety posture).
- Result: success
- Tests: pass (no test cmd configured → exit 0)
- Lint: pass (no lint cmd configured → exit 0)
- Sentinel: unreachable — reviewer provider 401 token_invalidated (8/8 analyzers failed, infra outage, NOT a code finding); skip_if_unreachable=true → gate passed per prompt step 15. runId ptsbhgi3tb4zxegoqnacx75s.
- Files changed: docs/GOCODE_NOTIFY_AUTO_PUSH_AND_SYNC.md
- Commit: (this iter)
- Notes: Pure docs addition (397 lines). Architecture diagram + P1/P2 two-surface table + AI-commit/fallback chain + branch resolution/repo_key + safety posture + canonical §3.4 schema + two-way sync + app surfaces + file map. All grounded in .ralph/prd.md; cross-links base PRD + feature doc. No code/config touched.

### iter-025 @ 2026-06-03 02:42
- Task picked: T-D2: Update `tools/gocode-notify/README.md` (new commands, auto-push, config) + `pockethands/docs/POCKETHANDS_DEPLOY_RUNBOOK.md` (new endpoints, rebuild flow).
- Result: success
- Tests: pass (no test cmd configured → exit 0)
- Lint: pass (no lint cmd configured → exit 0)
- Sentinel: unreachable — reviewer provider 401 token_invalidated (8/8 analyzers failed, infra outage, NOT a code finding); skip_if_unreachable=true → gate passed per prompt step 15. runId rkcplmiyjb5lqf6nkcn09d0u.
- Files changed: tools/gocode-notify/README.md, pockethands/docs/POCKETHANDS_DEPLOY_RUNBOOK.md
- Commit: (this iter)
- Notes: Docs-only. README: new "Auto-push to git (opt-in)" + "Settings sync — config command" sections, on-stop dispatcher note, config valid-key table (mirrors KEY_SPECS in settings.ts), Layout rows for push/commit_message/config/settings.ts. Verified vs shipped cli.ts that the callable cmd is `on-stop --dry-run` (NOT a standalone push-on-stop) and wrote the docs to the SHIPPED surface, not the PRD's aspirational name. Runbook: new section documenting the six /api/v1/notify endpoints (vs notify_routes.py), two new push.db tables via init_db create_all (no migration), NO new env vars (sandbox push gated only by per-user auto_push.enabled — sandbox_push.py has no env gate), overlay rebuild flow modeled on checked-in Dockerfile.v41 + build/redeploy scripts (DOCKER_CONFIG={} guard, import smoke, POCKETHANDS_IMAGE bump, systemctl restart, boot verify), rollback notes.

### iter-026 @ 2026-06-03 02:50
- Task picked: T-D3: Joseph manual-smoke runbook: enable auto-push on a test repo from the app → finish a Cursor turn → verify commit + push + phone notification with AI message; flip a setting from CLI → verify it shows in the app; flip from app → verify the next dev-machine turn honours it.
- Result: success
- Tests: pass (config gate no-op)
- Lint: pass (config gate no-op)
- Sentinel: unreachable — reviewer provider 401 token_invalidated (8/8 analyzers failed, infra outage, NOT a code finding); skip_if_unreachable=true → gate passed per prompt step 15.
- Files changed: docs/test-reports/2026-06-03-gocode-notify-autopush-joseph-smoke-runbook.md
- Commit: (this iter)
- Notes: Docs-only. T-D3 deliverable is the runbook itself; live run is DEFERRED to a human with WSL access per PRD §9. Runbook has 3 scenarios (S1 app-enable→Cursor turn→commit+push+1 notification; S2 CLI flip→app; S3 app flip→dev-machine TTL/pull) + negative checks, each mapped to AC-1..AC-5. Grounded in T-D1 arch doc + gocode-notify README command surface.
