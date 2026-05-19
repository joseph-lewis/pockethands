---
tags: [project-doc, pockethands, openhands, ralph-plan, handoff]
date: 2026-05-19
status: ready-for-ralph
project: pockethands
companion_to: POCKETHANDS_DEPLOY_RUNBOOK.md
---
# PocketHands — Remaining Work Plan (Ralph-loop friendly)

> **Purpose:** discrete, verifiable tasks to take PocketHands from "single-user OAuth, no LLM" to "open-signin, multi-user, working chat end-to-end." Designed so each task can be assigned to a Ralph loop iteration with an explicit done-signal.
>
> **Read first:** `POCKETHANDS_DEPLOY_RUNBOOK.md` (single source of truth for current state and how everything is wired).
>
> **Read second:** `AI2_OPENHANDS_FLUTTER_APP_BUILD_PLAN.md` at `/Users/bigsms/src/Projects/alerc8/docs/` (original product plan).

---

## 0. Current state snapshot (verified 2026-05-19 by Claude)

| Item | State |
|---|---|
| `https://oh.jeltechsolutions.com` reachable, TLS auto-issued | ✅ |
| Caddy reverse proxy → WSL OpenHands `:3000` | ✅ |
| Image deployed | `pockethands-openhands:e3d9abf-patches-v3` |
| OAuth round-trip working | ✅ (verified browser-driven login → JWT) |
| Per-user FileSettingsStore + FileSecretsStore isolation | ✅ patched and verified |
| Allow-list | 🔒 clamped to `joseph-lewis` only |
| LLM configured | ❌ none — chats can't reply yet |
| Web UI "Sign in with GitHub" button | ❌ stock SPA, no OAuth UI |
| Flutter app | ❓ claimed done, never verified |
| DB isolation (conversation_metadata, events) | ❓ unaudited |
| `/.openhands/.keys` (origin unknown) | ❓ unaudited |

**Existing JWT for joseph-lewis** (for API smoke tests; expires 2026-06-18, 30-day TTL):
```
eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJzdWIiOiJnaXRodWI6NDIyMjk3NjkiLCJsb2dpbiI6Impvc2VwaC1sZXdpcyIsImlhdCI6MTc3OTE1MjMyNywiZXhwIjoxNzgxNzQ0MzI3fQ.kf7NizquQPHcW0lnBEdvel-bCJc-rJm0d8HeA-HYfHQ
```

If invalidated (JWT_SECRET rotation), re-mint by browser-driving `https://oh.jeltechsolutions.com/auth/github/login?redirect=https://example.com/done`.

---

## 1. Conventions for Ralph

Each task has:
- **ID** — for cross-reference (e.g. `T2.1`)
- **Goal** — one sentence, plain English
- **Inputs** — what the agent needs to know before starting (paths, credentials hint, prior task IDs)
- **Steps** — ordered shell-runnable instructions
- **Exit criteria** — exact thing that confirms done; what Ralph greps for to know to advance
- **Revert** — one-command undo if the task breaks something
- **Estimated time** — for sequencing
- **Risk** — low/med/high

Conventions:
- All Mac-side scripts go in `/tmp/oh-*` (never commit; pre-existing artifacts there from the prior session are fine to leave).
- Remote scripts via SCP through `MVRAdmin@100.74.102.102` (Windows host over Tailscale), password `Saigon123`, then `wsl -d Ubuntu-24.04 --user claude`.
- **Never echo secrets to chat or shell history**: use `read -s` for interactive prompts or pipe from a file with `chmod 600`.
- After every restart of openhands-app: `sleep 15` then `systemctl --user is-active openhands-app` must return `active`.
- The patch overlay tree is `/home/claude/openhands-build/current/patches/v0/openhands/...`. Add new files, then rebuild via the pattern in `/tmp/oh-rebuild-v3.sh` (already on WSL).

---

## 2. Phase A — Audits (no code changes, just verification)

These run BEFORE any code changes so we know what to patch. They're cheap and can be done in any order.

### T-A1 — Audit `/.openhands/.keys` origin

**Goal:** Confirm whether the `.keys` file in the bind-mount is per-user state (leak risk) or container-level state (safe).

**Inputs:** running container `openhands-app`.

**Steps:**
```bash
# On WSL as claude:
docker exec openhands-app grep -rn "\.keys\|/.openhands/.keys" /app/openhands/ 2>/dev/null | head -20
docker exec openhands-app find /app -name "*.py" -path "*file_store*" -exec grep -l "\.keys" {} \;
# Also inspect current contents:
docker exec openhands-app head -c 200 /.openhands/.keys
docker exec openhands-app file /.openhands/.keys
```

**Exit criteria:** A note saved to `/Users/bigsms/notes/openhandapp/AUDIT_KEYS.md` with:
- What writes `.keys` (source file + line)
- What's in it (encryption keys? user tokens? something else?)
- Verdict: "per-user-state-LEAK" / "global-server-state-OK" / "needs-isolation-patch"

**Revert:** none (read-only).

**Time:** 10 min. **Risk:** low.

---

### T-A2 — Audit SQL services for `user_id` filtering

**Goal:** Determine if the SQLAlchemy queries on `conversation_metadata`, `event_callback`, `pending_messages`, `app_conversation_start_task`, `v1_remote_sandbox` actually filter by `user_id`. The visible `delete` in `sql_app_conversation_info_service.py:delete_app_conversation_info` filters only by `conversation_id` — there must be a session-level user_context filter OR this is a real leak.

**Inputs:** running container.

**Steps:**
```bash
# Pull the relevant SQL service files to Mac for careful reading:
sshpass -p 'Saigon123' ssh MVRAdmin@100.74.102.102 'wsl -d Ubuntu-24.04 --user claude -- bash -lc "cd /home/claude/openhands-build/current/openhands-upstream && tar czf /tmp/oh-sql-audit.tgz openhands/app_server/app_conversation/sql_*.py openhands/app_server/config*.py openhands/app_server/event/sql_*.py openhands/app_server/event_callback/sql_*.py openhands/app_server/pending_messages/*.py openhands/app_server/sandbox/sql_*.py openhands/app_server/services/ && cp /tmp/oh-sql-audit.tgz /mnt/c/Users/MVRAdmin/oh-sql-audit.tgz"'
sshpass -p 'Saigon123' scp -O 'MVRAdmin@100.74.102.102:C:/Users/MVRAdmin/oh-sql-audit.tgz' /tmp/oh-sql-audit.tgz
mkdir -p /tmp/oh-sql-audit && tar xzf /tmp/oh-sql-audit.tgz -C /tmp/oh-sql-audit

# Then read these in order:
# /tmp/oh-sql-audit/openhands/app_server/config.py        ← get_user_context implementation
# /tmp/oh-sql-audit/openhands/app_server/services/        ← Injector / user_context wrappers
# /tmp/oh-sql-audit/openhands/app_server/app_conversation/sql_app_conversation_info_service.py
# /tmp/oh-sql-audit/openhands/app_server/event_callback/sql_event_callback_service.py
# /tmp/oh-sql-audit/openhands/app_server/sandbox/sql_*.py
```

For each, check: does the WHERE clause include `user_id == user_context.user_id` (or similar)? Look for SQLAlchemy event listeners or `with_loader_criteria` that might add user_id filter session-wide.

**Exit criteria:** A note saved to `/Users/bigsms/notes/openhandapp/AUDIT_SQL_ISOLATION.md` with one of three verdicts:
- ✅ **SAFE** — user_id filtering happens at session/loader level (cite the file/line)
- ⚠️ **PARTIAL** — some tables safe, some not (list which ones leak)
- 🔴 **LEAK** — no user_id filtering, all users see all conversations/events

**Revert:** none (read-only).

**Time:** 30 min. **Risk:** low.

---

## 3. Phase B — Isolation fixes (only if audits flag leaks)

### T-B1 — Patch `.keys` if T-A1 verdict was "per-user-state-LEAK"

**Goal:** Make the `.keys` file per-user, matching the pattern used in `file_settings_store.py` and `file_secrets_store.py`.

**Inputs:** T-A1 result identifying the source file + the writer code.

**Steps:**
1. Identify the upstream file from T-A1 (likely something in `openhands/app_server/file_store/` or a similar utility module).
2. Add an overlay at `/tmp/oh-patches/v0/openhands/<same-path>.py` that:
   - Imports the same `_sanitize_user_id` helper pattern from the settings patch
   - Threads `user_id` into the file path
3. Rebuild image as `pockethands-openhands:e3d9abf-patches-v4`:
```bash
cd /tmp/oh-patches && tar czf /tmp/oh-patches-v4.tgz v0/
sshpass -p 'Saigon123' scp -O /tmp/oh-patches-v4.tgz 'MVRAdmin@100.74.102.102:C:/Users/MVRAdmin/'
# Use /tmp/oh-rebuild-v3.sh as template; change NEW_TAG to ...-patches-v4 and PATCH_TGZ to v4.
```
4. Update env file POCKETHANDS_IMAGE → `:e3d9abf-patches-v4` and restart.

**Exit criteria:**
- `docker exec openhands-app find /.openhands -name ".keys*"` shows per-user paths (or `.keys` gone from top level)
- Service active after restart

**Revert:** `sed -i 's|patches-v4|patches-v3|' /home/claude/openhands-app.env && systemctl --user restart openhands-app`

**Time:** 30 min. **Risk:** med (touching another upstream module).

**Skip if** T-A1 says SAFE.

---

### T-B2 — Patch SQL isolation if T-A2 verdict was "PARTIAL" or "LEAK"

**Goal:** Add user_id WHERE clauses (or SQLAlchemy `with_loader_criteria`) to make all DB queries user-scoped.

**Inputs:** T-A2 result listing the leaking tables + their service files.

**Steps:** (will depend on what T-A2 finds — likely overlay 1-4 service files to thread `user_context.user_id` into queries)

1. For each leaking service:
   - Overlay the file at `/tmp/oh-patches/v0/openhands/<path>.py`
   - Find every `select(...)`, `delete(...)`, `update(...)`, `insert(...)` that touches the table
   - Add `.where(<Model>.user_id == self.user_context.user_id)` (insert: set the column)
   - The model itself may need a `user_id` column — check the StoredX models and decide whether to alembic-migrate or use raw user-keyed scoping. Likely upstream tables already have user_id columns and the service just isn't using them.
2. Rebuild as `:e3d9abf-patches-v5`, update env, restart.
3. Verify with a manual test: with allow-list re-opened to 2 handles, sign in as both, create chats from both, and assert each sees only their own.

**Exit criteria:**
- T-A2 verdict re-run is now ✅ SAFE
- Manual 2-account isolation test passes (see T-D2)

**Revert:** swap image tag back, restart.

**Time:** 1-2 hr. **Risk:** high (touching real DB query code; could break upstream features if done wrong).

**Skip if** T-A2 says SAFE.

---

## 4. Phase C — LLM configuration

These are independent of Phase A/B and can run in parallel. They give joseph-lewis a working chat.

### T-C0 — Obtain AI2 bootstrap key

**Goal:** Get the AI2 API key value into a file on WSL without echoing it to chat.

**Inputs:** AI2 admin GUI access. From the runbook: `https://ai2.jeltechsolutions.com/admin` (admin password `BIGpop989` per the build plan's "server connection cheat sheet").

**Steps:**
1. User (or Ralph with Chrome MCP) opens `https://ai2.jeltechsolutions.com/admin`, logs in with `BIGpop989`, navigates to "API Keys" panel, copies an existing bootstrap key OR generates a new one for "PocketHands".
2. **Hidden-prompt path** (preferred — secret never in chat):
```bash
# On WSL as claude:
read -s -p "Paste AI2 bootstrap key: " AI2_KEY
echo "$AI2_KEY" > /home/claude/ai2-bootstrap.key
chmod 600 /home/claude/ai2-bootstrap.key
unset AI2_KEY
```

**Exit criteria:** `ls -la /home/claude/ai2-bootstrap.key` shows `-rw-------` and a non-zero size.

**Revert:** `rm /home/claude/ai2-bootstrap.key`.

**Time:** 5 min. **Risk:** low.

---

### T-C1 — POST default LLM profile (opus) for joseph-lewis

**Goal:** Configure the default LLM to point at AI2 so joseph-lewis can have a chat.

**Inputs:** T-C0 done; valid JWT (in section 0).

**Steps:**
```bash
# On WSL as claude (so the key never leaves the box):
AI2_KEY=$(cat /home/claude/ai2-bootstrap.key)
JWT=$(cat /home/claude/joseph-lewis-jwt.txt)  # save the JWT once via: echo '<jwt>' > /home/claude/joseph-lewis-jwt.txt; chmod 600

curl -s -X POST \
  -H "Authorization: Bearer $JWT" \
  -H "Content-Type: application/json" \
  -d "{\"agent_settings_diff\": {\"llm\": {\"model\": \"openai/cp/claude-opus-4-7\", \"base_url\": \"https://ai2.jeltechsolutions.com/v1\", \"api_key\": \"$AI2_KEY\"}}}" \
  http://localhost:3000/api/v1/settings

# Then verify (api_key is NEVER returned in clear):
curl -s -H "Authorization: Bearer $JWT" http://localhost:3000/api/v1/settings | python3 -m json.tool | grep -E 'model|base_url|llm_api_key_set'

unset AI2_KEY
```

**Exit criteria:**
- POST returns 200 + `{"message":"Settings stored"}`
- GET shows `"model": "openai/cp/claude-opus-4-7"`, `"base_url": "https://ai2.jeltechsolutions.com/v1"`, `"llm_api_key_set": true`
- On-disk file `/home/claude/.openhands/users/github:42229769/settings.json` now contains the new LLM block (sanity check with `grep -o '"model":"[^"]*"' …/settings.json`)

**Revert:** POST with `{"agent_settings_diff": {"llm": null}}` (or restore from a backup file taken right before).

**Time:** 5 min. **Risk:** low.

---

### T-C2 — POST sonnet + haiku profiles

**Goal:** Save profiles for the other two models so they're switchable mid-conversation.

**Inputs:** T-C1 done.

**Steps:**
```bash
AI2_KEY=$(cat /home/claude/ai2-bootstrap.key)
JWT=$(cat /home/claude/joseph-lewis-jwt.txt)

for spec in "opus:openai/cp/claude-opus-4-7" "sonnet:openai/cp/claude-sonnet-4-7" "haiku:openai/cp/claude-haiku-4-5"; do
    NAME="${spec%%:*}"
    MODEL="${spec#*:}"
    curl -s -X POST \
      -H "Authorization: Bearer $JWT" \
      -H "Content-Type: application/json" \
      -d "{\"llm\": {\"model\": \"$MODEL\", \"base_url\": \"https://ai2.jeltechsolutions.com/v1\", \"api_key\": \"$AI2_KEY\"}}" \
      "http://localhost:3000/api/v1/settings/profiles/$NAME"
    echo
done

# Verify list:
curl -s -H "Authorization: Bearer $JWT" http://localhost:3000/api/v1/settings/profiles
unset AI2_KEY
```

**Exit criteria:** GET `/settings/profiles` returns an array containing `opus`, `sonnet`, `haiku`, all with `api_key_set: true`.

**Revert:** `DELETE /api/v1/settings/profiles/<name>` for each.

**Time:** 5 min. **Risk:** low.

---

### T-C3 — End-to-end LLM smoke test (real agent reply)

**Goal:** Prove the agent can actually generate a response through AI2.

**Inputs:** T-C1 done.

**Steps:**
```bash
JWT=$(cat /home/claude/joseph-lewis-jwt.txt)

# Start a conversation with no repo (just a sandbox + agent + initial message):
START=$(curl -s -X POST \
  -H "Authorization: Bearer $JWT" \
  -H "Content-Type: application/json" \
  -d '{"initial_message": {"role": "user", "content": [{"type": "text", "text": "Reply with exactly the word PONG and nothing else."}]}}' \
  http://localhost:3000/api/v1/app-conversations)
echo "$START" | python3 -m json.tool

# Extract the conversation_id (in the task), then poll events:
CONV_ID=$(echo "$START" | python3 -c 'import sys, json; print(json.load(sys.stdin)["conversation_id"])')

# Wait up to 90s for the agent to finish:
for i in $(seq 1 30); do
    sleep 3
    STATUS=$(curl -s -H "Authorization: Bearer $JWT" "http://localhost:3000/api/v1/app-conversations/$CONV_ID" | python3 -c 'import sys, json; print(json.load(sys.stdin).get("status"))')
    echo "tick $i: status=$STATUS"
    [[ "$STATUS" == "awaiting_user_input" || "$STATUS" == "finished" || "$STATUS" == "error" ]] && break
done

# Dump the events and grep the assistant message:
curl -s -H "Authorization: Bearer $JWT" "http://localhost:3000/api/v1/conversation/$CONV_ID/events/search?limit=20" | python3 -m json.tool | grep -A 3 '"role": "assistant"'
```

**Exit criteria:**
- Conversation finishes with `awaiting_user_input` or `finished` (NOT `error`)
- An assistant event exists with `PONG` in the text

**Revert:** `DELETE /api/v1/app-conversations/$CONV_ID`.

**Time:** 5 min (mostly polling). **Risk:** med (first real test of full stack; will surface any AI2 connectivity or model-name issue).

**If this fails:** check the systemd logs for the openhands-app container, then check AI2's logs (`/v1/health` and admin GUI activity feed). The `openai/` prefix on the model is required (LiteLLM-isms); without it requests will be routed to OpenAI's actual API and 401.

---

## 5. Phase D — Re-open allow-list (only after A + B + C are green)

### T-D1 — Re-open allow-list to empty (anyone)

**Pre-conditions:**
- T-A1 + T-A2 + (T-B1 if needed) + (T-B2 if needed) all green
- T-C3 passes (LLM works)

**Goal:** Set `OPENHANDS_ALLOWED_GITHUB_LOGINS=` so any GitHub user can sign in.

**Steps:**
```bash
# On WSL as claude:
cp /home/claude/openhands-app.env /home/claude/openhands-app.env.bak-pre-reopen
sed -E -i 's|^OPENHANDS_ALLOWED_GITHUB_LOGINS=.*|OPENHANDS_ALLOWED_GITHUB_LOGINS=|' /home/claude/openhands-app.env
grep OPENHANDS_ALLOWED_GITHUB_LOGINS /home/claude/openhands-app.env
systemctl --user restart openhands-app
sleep 15
docker exec openhands-app python -c 'from openhands.server.auth.github_oauth_user_auth import ALLOWED_LOGINS; print("ALLOWED =", ALLOWED_LOGINS); assert ALLOWED_LOGINS == set()'
```

**Exit criteria:** `ALLOWED = set()` printed; service active.

**Revert:** `cp /home/claude/openhands-app.env.bak-pre-reopen /home/claude/openhands-app.env && systemctl --user restart openhands-app`.

**Time:** 2 min. **Risk:** **HIGH if Phases A/B not actually green** — would expose other users' data. Ralph must NOT run this task unless T-A1/A2/B1/B2 done-files all exist.

---

### T-D2 — Two-account isolation manual test

**Goal:** Empirically confirm two different GitHub users cannot see each other's data.

**Inputs:** T-D1 done. Two GitHub accounts (yours + a throwaway, OR coordinate with brother).

**Steps:**
1. Browser A (yours, `joseph-lewis`): open `https://oh.jeltechsolutions.com/auth/github/login?redirect=https://example.com/A`, complete OAuth, capture JWT_A from the URL.
2. Browser B (incognito, different GitHub account): same, capture JWT_B.
3. Verify isolation via API:
```bash
# From Mac:
JWT_A='<token from A>'
JWT_B='<token from B>'

# A posts a marker setting:
curl -s -X POST -H "Authorization: Bearer $JWT_A" -H 'Content-Type: application/json' \
  -d '{"language": "en-A-marker"}' https://oh.jeltechsolutions.com/api/v1/settings

# B reads — should NOT see A's marker:
curl -s -H "Authorization: Bearer $JWT_B" https://oh.jeltechsolutions.com/api/v1/settings | grep -o '"language":"[^"]*"'
# expect: anything that's NOT "en-A-marker" — either 404, B's own settings, or empty

# B posts a different marker:
curl -s -X POST -H "Authorization: Bearer $JWT_B" -H 'Content-Type: application/json' \
  -d '{"language": "fr-B-marker"}' https://oh.jeltechsolutions.com/api/v1/settings

# A reads — should still see A's marker:
curl -s -H "Authorization: Bearer $JWT_A" https://oh.jeltechsolutions.com/api/v1/settings | grep -o '"language":"[^"]*"'
# expect: "en-A-marker"

# Cross-check disk:
sshpass -p 'Saigon123' ssh MVRAdmin@100.74.102.102 'wsl -d Ubuntu-24.04 --user claude -- ls /home/claude/.openhands/users/'
# expect TWO github:<id> dirs
```

4. Also test conversation isolation (after T-B2 is verified):
```bash
# A creates a chat with a unique marker
# B does GET /api/v1/app-conversations/search — should NOT see A's chat
```

**Exit criteria:** Both users' settings are read back as the value they each posted, no cross-visibility. Both `github:<id>` dirs exist. Conversation search per-user is isolated.

**Revert:** none needed (isolated test data).

**Time:** 15 min. **Risk:** if this FAILS, immediately revert T-D1 — there's a leak somewhere we missed.

---

## 6. Phase E — Optional polish

### T-E1 — Patch `/api/v1/users/me` first-time-user crash

**Goal:** Stop the `assert settings is not None` 500 in upstream `/users/me`, replace with a sane default response.

**Steps:**
1. Locate the handler: `grep -rn 'assert settings is not None' /tmp/oh-survey/openhands/app_server/user/`
2. Overlay the file at `/tmp/oh-patches/v0/openhands/app_server/user/<file>.py` to replace the assertion with a guard that returns a 200 with default/empty user info (or 404, whichever matches the frontend's expectation — Flutter app should be checked).
3. Rebuild as `:patches-v6`, restart.

**Exit criteria:** Brand-new GitHub user signs in → GET `/api/v1/users/me` returns 200 instead of 500.

**Time:** 30 min. **Risk:** low.

---

### T-E2 — Implement §5.1 global system prompt prefix

**Goal:** Add the `global_system_prompt` user setting that gets prepended to every conversation's system_message_suffix.

**Inputs:** the survey work in Phase 2.1 of the runbook covers most of this.

**Steps:**
1. Overlay `openhands/app_server/settings/settings_models.py` to add `global_system_prompt: str | None` field on `Settings`.
2. Find the conversation-start path (read `app_conversation_router.py` line 362 area, then `live_status_app_conversation_service.py` or `app_conversation_service.py`). The injection point is right before `start_request` is forwarded to the agent_server.
3. Read the user's settings via `await user_auth.get_user_settings()`, prepend the prompt to `system_message_suffix`, forward.
4. Rebuild + redeploy.
5. Smoke test: set `global_system_prompt` via POST /settings, start a chat, check that the system message in the conversation event log includes the prefix.

**Exit criteria:** Smoke test passes — the prefix appears in the conversation's system message.

**Time:** 45 min. **Risk:** low-med.

---

### T-E3 — Add a "Sign in with GitHub" button to the web UI (optional)

**Goal:** Make the web UI usable from a browser, not just the Flutter app.

**Background:** The upstream React SPA doesn't know about `/auth/github/login`. Either (a) inject a small JS shim that adds a button to the login screen, OR (b) make `/` redirect to `/auth/github/login?redirect=/?token_landing=true` and add a tiny landing-page JS that stores the JWT in localStorage and reloads. Then patch the SPA's API client to attach `Authorization: Bearer <jwt>` from localStorage.

**Steps:** Out of scope for v1 — the Flutter app is the intended client. Add to backlog.

---

## 7. Phase F — Flutter app verification (USER-DRIVEN, not Ralph-automatable)

### T-F1 — Build Flutter app on Mac

**Steps:** From `/Users/bigsms/src/Projects/OpenHandApp/pockethands`:
```bash
flutter doctor
flutter pub get
flutter run -d "iPhone 15 Pro"  # or any simulator from `flutter devices`
```

**Exit criteria:** App launches in simulator, onboarding wizard shows.

**Time:** 15-30 min depending on toolchain state.

---

### T-F2 — Sign in via app

**Steps:** In the running app:
1. Server URL pre-filled with `https://oh.jeltechsolutions.com` → tap **Test connection** → green check.
2. Sign in with GitHub → ASWebAuthenticationSession (iOS) opens → GitHub login + Authorize → returns to app with JWT.
3. Home screen shows your repos + chats.

**Exit criteria:** Home screen loads with actual data (not error states).

---

### T-F3 — Send a real chat message via app

**Steps:** New chat → "Hello, what's 2+2?" → wait → expect a real reply from the AI2-routed model.

**Exit criteria:** Agent reply appears.

**If this works**, the build plan's end-to-end vision is realized for one user.

---

## 8. Ralph loop sequencing

A safe loop order for Ralph:

```
LOOP1: T-A1 (audit .keys)        → writes AUDIT_KEYS.md
LOOP2: T-A2 (audit SQL isolation)→ writes AUDIT_SQL_ISOLATION.md
LOOP3: branch on audit verdicts:
         T-B1 if T-A1 was leak
         T-B2 if T-A2 was leak/partial
LOOP4: T-C0 (AI2 key) — USER step (Ralph just prepares the env file path + waits for the file to exist)
LOOP5: T-C1 (default LLM profile)
LOOP6: T-C2 (sonnet + haiku profiles)
LOOP7: T-C3 (smoke test PONG)
LOOP8: GATE — only proceed if Phase B (if needed) is green AND T-C3 passed
LOOP9: T-D1 (re-open allow-list)
LOOP10: T-D2 (two-account isolation test) — USER provides second account, Ralph drives the API checks
LOOP11: T-E1 (/users/me patch — optional polish)
LOOP12: T-E2 (§5.1 prompt prefix — optional polish)
LOOP13: USER takes over for Phase F (Flutter)
```

**Each loop should:**
1. Check exit-criteria of its task — if already met, mark done and advance.
2. Otherwise run the task's Steps.
3. Re-check exit-criteria; if not met, retry up to 3 times then halt with a clear "stuck on T-Xn because Y" message.
4. Append progress to `/Users/bigsms/notes/openhandapp/RALPH_PROGRESS.md` so resumption is trivial.

**Hard gates (Ralph must NOT skip):**
- Cannot run T-D1 unless `AUDIT_KEYS.md` and `AUDIT_SQL_ISOLATION.md` both exist AND both contain the line "verdict: SAFE" (or B-tasks have run to clean up the leaks).
- Cannot run T-C1/C2 unless `/home/claude/ai2-bootstrap.key` exists and is `chmod 600`.

---

## 9. What user (you) MUST do that Ralph cannot

1. **T-C0** — obtain the AI2 bootstrap key (admin GUI login). Could be Chrome-MCP-driven but easier with you in seat.
2. **T-D2** — provide a second GitHub account for the isolation test (or coordinate with brother).
3. **T-F1–F3** — Flutter build, install, and end-user testing on a real device.
4. Read each audit/progress doc Ralph produces and approve the verdict before allowing gate crossings (especially T-D1).

---

## 10. Files Ralph should expect to find / create

| Path | Purpose | Created by |
|---|---|---|
| `POCKETHANDS_DEPLOY_RUNBOOK.md` | Master state doc | Prior sessions |
| `POCKETHANDS_REMAINING_WORK_PLAN.md` | This file | This session |
| `AUDIT_KEYS.md` | T-A1 verdict | Ralph loop 1 |
| `AUDIT_SQL_ISOLATION.md` | T-A2 verdict | Ralph loop 2 |
| `RALPH_PROGRESS.md` | Loop-by-loop progress log | Ralph |
| `/home/claude/ai2-bootstrap.key` (WSL) | AI2 API key, chmod 600 | User via T-C0 |
| `/home/claude/joseph-lewis-jwt.txt` (WSL) | Current JWT, chmod 600 | One-time, can re-mint |
| `/tmp/oh-patches/v0/openhands/...` (Mac) | Patch overlays | Whoever's writing patches |
| `/home/claude/openhands-build/current/patches/v0/openhands/...` (WSL) | Installed patches | Rebuild scripts |

---

## 11. Estimated time end-to-end

| Phase | Time |
|---|---|
| A (audits) | 40 min |
| B (isolation fixes — conditional) | 0-2 hr |
| C (LLM config + smoke test) | 20 min |
| D (re-open + isolation test) | 20 min |
| E (optional polish, two patches) | 1-1.5 hr |
| F (Flutter — user) | 30-60 min |

**Total optimistic** (no B work needed): ~2 hr Ralph-time + ~1 hr user-time.
**Total realistic** (B partial work needed): ~4 hr Ralph-time + ~1 hr user-time.

---

## 12. Done definition

PocketHands is "shipped" for the build-plan's purpose when ALL of:
- T-D2 passes (multi-user isolation proven empirically)
- T-C3 passes (real LLM round-trip works)
- T-F3 passes (Flutter app sends real chat)
- The runbook + this plan + the audit docs all reflect the final state

After that, the only remaining work is optional (FCM push, §5.2 user-skills CRUD, web UI sign-in button).

---

**End of plan.**
