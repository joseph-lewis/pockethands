# Joseph E2E runbook — Sentinel multi-tenant review sync (M1–M4)

> **Status: DEFERRED — Joseph runs E2E.** Ralph cannot perform these steps
> unattended: they need a built app on two emulators/devices, two real GitHub
> OAuth sign-ins, two real per-user `LlmProfile`s with real provider keys, a
> live Sentinel instance in multi-tenant mode (the sibling
> `SENTINEL_CORE_MULTI_TENANT.md` PRD), and inspection of Sentinel's own
> `sentinel.db`. Per Joseph's standing E2E policy (guardrails SEED rule, PRD
> §8.4, §9.1) Ralph's deliverable is THIS runbook + the shipped code; the live
> multi-account run is Joseph's job. **Do NOT attempt the live multi-account run
> from the loop.**
>
> Covers tracker acceptance box **D2** and PRD §8.4 manual smoke **M1–M4**,
> mapping to acceptance criteria **AC1–AC5**.

- **Date written:** 2026-05-28
- **PRD:** `.ralph/prd.md` (POCKETHANDS_SENTINEL_MULTI_TENANT) §8.4, §9, §10
- **Author:** Ralph (iter-019) — code shipped iters 002–018
- **Runs on:** two emulators/devices (or two OS-level profiles on one device) +
  Joseph's WSL/Mac host where the PocketHands/OpenHands overlay server runs +
  the live Sentinel instance reachable at `SENTINEL_BASE_URL`

---

## 0. What this proves

Each PocketHands user can pick **their own** Sentinel review model via the new
**"Default Sentinel Review Model"** tile, and from that point every
`sentinel_review` call from their sandbox runs against **their** model + **their**
API key (billed to them, not the operator). The sync is per-user, idempotent,
and failure-visible. This is the commercial-launch gate from PRD §1.1 — "the
public users aren't using my personal GPT account with sentinel."

The hermetic slices already pass in tests Ralph runs (no live infra needed):

- **Settings field round-trip + sync orchestration:**
  `.pockethands-patches/v0/openhands/server/sentinel_sync/tests/test_*.py`
  (U1–U7, I1 — JWT mint, client POST/PUT, idempotent `sync_user`, hooks gating,
  end-to-end against a mocked Sentinel HTTP server).
- **Per-user sandbox env injection:**
  `.pockethands-patches/v0/tests/mcp_catalog/test_sentinel_env_injection.py`
  (I3/AC6 — `SENTINEL_JWT` + `SENTINEL_BASE_URL` injected when configured, decode
  with the user identity; graceful legacy `SENTINEL_API_TOKEN` fallback when
  unset).
- **Flutter tile + sync chip:**
  `pockethands/test/llm_profiles_screen_test.dart` (§7.3 — tile opens picker,
  selection writes `default_sentinel_review_profile`, `SentinelSyncChip` renders
  🟢/🔴 and 🔴-tap → retry → 🟠 → 🟢).

This runbook is the **real two-account, real-key, real-Sentinel** upgrade those
tests deliberately cannot do.

---

## 0a. Known gap before you run this (read first)

As of iter-019 the **`SentinelSyncChip` widget is shipped and unit-tested but is
NOT yet mounted in `llm_profiles_screen.dart`**, and the Flutter `UserSettings`
model does not yet expose `sentinelSync` / an `adminApiProvider` retry hook
(this is unscheduled follow-up work — see iter-017 journal note). Practical
consequence for M2/M3 below: the in-app 🟠/🟢/🔴 chip transitions may **not be
visible in the app yet**. Until the chip is wired, treat the **server-side
`sentinel_sync` record + overlay logs + the admin `/status` endpoint** as the
authoritative source of sync state, and tick the "chip visible in app" lines
only if a later iter has wired the chip. The underlying sync behaviour (M1–M4)
is fully shipped server-side and is what these steps actually verify.

---

## 1. Prerequisites (Joseph provides — Ralph cannot)

| Need | Why Ralph can't | How Joseph gets it |
|------|-----------------|--------------------|
| A built PocketHands app on **two** emulators/devices (or two OS-level profiles) | Ralph never installs on emulator / drives ADB (standing E2E policy) | `flutter build apk --debug` then install on both; or two running emulators |
| **Two** GitHub accounts → operator + a test user | Real OAuth sign-ins; a second account Ralph cannot synthesize | Two GitHub logins Joseph controls |
| A live PocketHands/OpenHands overlay server reachable by both apps | No server in the loop sandbox | The deployed WSL instance |
| A live **Sentinel** instance in multi-tenant mode-1 with `/v1/me/*` routes | Sibling PRD; outside this repo | `SENTINEL_CORE_MULTI_TENANT.md` shipped + mode-1 flipped on WSL Sentinel |
| **Two different** configured `LlmProfile`s (one per user, different models + keys) | Real provider keys; per-user server state | e.g. operator → an OpenAI profile, test user → a Gemini/Anthropic/Ollama profile (any two distinct models each user has access to) |
| Both feature flags ON (see step 2) | Flags default OFF by design (PRD §9.1) | Flip on the overlay server + the app build |
| Read access to Sentinel's `sentinel.db` + the overlay host filesystem | Inspection of cross-repo runtime state | Shell on the WSL host |

> **Account/key hygiene:** use throwaway/test GitHub accounts and throwaway
> provider keys — the keys get pushed into Sentinel's vault per user. Never reuse
> a production credential for this smoke. Revoke them in cleanup (§5).

---

## 2. Setup (do once)

1. **Confirm the Sentinel side is live (PF1).** With any valid PocketHands user
   JWT, the providers route returns an empty list (200), not 404:

   ```bash
   curl -s -o /dev/null -w '%{http_code}\n' \
     -H "Authorization: Bearer <TEST_USER_JWT>" \
     "$SENTINEL_BASE_URL/v1/me/providers"        # expect 200 (body: [] when none yet)
   ```

2. **Flip both feature flags ON** (they default OFF per PRD §9.1):
   - Server: `kPocketHandsSentinelSyncEnabled=true` on the overlay (so the
     settings-update hook actually fires the sync).
   - Flutter: `feature.sentinel_review_profile_picker=true` (the
     `featureSentinelReviewProfilePickerProvider` override) so the tile renders.

3. **Set `SENTINEL_BASE_URL`** in the overlay server env to the live Sentinel URL
   (this is what switches the sandbox env from the legacy single-tenant
   `SENTINEL_API_TOKEN` bearer to per-user `SENTINEL_JWT` injection). Leave it
   UNSET only for M4.

4. For **each** of the two users, on their own device/emulator: launch
   PocketHands → sign in with GitHub → Settings → **LLM Profiles** → add an
   `LlmProfile` with a model the user has access to. Use a **different model for
   the operator vs the test user**. Confirm the key is accepted.

Server-side sanity (Joseph, on the host — each user's state lives at a distinct
path; `github:<id>` differs per user):

```bash
ls -la ~/.openhands/users/                       # expect a dir per github:<id>
# the new field is null until the user picks a Sentinel model (M1)
jq '.agent_settings.default_sentinel_review_profile' \
   ~/.openhands/users/github:<OPERATOR_ID>/settings.json
jq '.agent_settings.default_sentinel_review_profile' \
   ~/.openhands/users/github:<TESTUSER_ID>/settings.json
```

> Path note: the overlay's per-user state dir is host-dependent. The sync record
> lands as `sentinel_sync` on the user's settings, and a rolling history is kept
> per PRD §9.3 at `~/.openhands-state/users/<id>/sentinel_sync_history.json`.
> Confirm the actual state root on your deployment before running the `jq`/`ls`
> commands and adjust the paths.

---

## 3. The walkthrough — M1–M4 (numbered checklist for Joseph)

### M1 — two accounts, two distinct providers, two distinct reviews (AC1, AC2)

On the **operator** device:

- [ ] **1.1** Settings → **LLM Profiles**. Confirm a tile reads exactly
      **`Default Sentinel Review Model`** with helper text
      **`Sentinel will use this model when reviewing your code. Defaults to your
      active profile.`** Sub-line initially:
      **`Not configured — Sentinel will fall back to the operator default.`**
- [ ] **1.2** Tap the tile → picker bottom sheet opens (the same shared picker as
      the Ralph tile). Pick the operator's profile. Sheet closes; subtitle now
      names the chosen model.
- [ ] **1.3** Server check — the field persisted and a sync fired:

      ```bash
      jq '.agent_settings.default_sentinel_review_profile' \
         ~/.openhands/users/github:<OPERATOR_ID>/settings.json     # → the profile name
      jq '.agent_settings.sentinel_sync' \
         ~/.openhands/users/github:<OPERATOR_ID>/settings.json     # → {ok:true, last_at:..., sentinel_provider_id:...}
      ```

On the **test user** device:

- [ ] **1.4** Same flow, pick a **different** profile (different model + key).
- [ ] **1.5** Server check the test user's `default_sentinel_review_profile` and
      `sentinel_sync.ok == true` the same way.
- [ ] **1.6** **Sentinel DB — two distinct provider rows, two distinct users.**
      Inspect Sentinel's `sentinel.db` (path per the Sentinel deploy):

      ```bash
      sqlite3 /path/to/sentinel.db \
        "SELECT user_id, name, kind FROM providers WHERE name LIKE 'pockethands:%';"
      # expect TWO rows: distinct user_id, names pockethands:<operatorProfile>
      # and pockethands:<testUserProfile>.
      ```

- [ ] **1.7** From **each** user's sandbox, trigger one `sentinel_review` (run any
      tiny diff through the loop, or call the Sentinel MCP `sentinel_review` from
      that user's sandbox). Then confirm **two distinct review runs** under two
      distinct `user_id`s:

      ```bash
      sqlite3 /path/to/sentinel.db \
        "SELECT id, user_id, status FROM runs ORDER BY created_at DESC LIMIT 4;"
      # expect the two newest runs to carry the two different user_ids.
      ```

- [ ] **1.8** **AC1 billing check:** confirm each review billed against that
      user's own key/provider (Sentinel's run → provider mapping shows the
      `pockethands:<thatUser'sProfile>` provider, not the operator global one).

### M2 — key rotation → chip 🟠 then 🟢, provider row reflects new key (AC3, AC4)

On the **operator** (or test user) device:

- [ ] **2.1** Settings → LLM Profiles → edit the **linked** profile's API key to a
      new valid key for the same model. Save.
- [ ] **2.2** The on-profile-update hook fires a resync because the edited profile
      IS the linked one. Server check the sync re-ran successfully:

      ```bash
      jq '.agent_settings.sentinel_sync' \
         ~/.openhands/users/github:<USER_ID>/settings.json    # ok:true, last_at bumped
      ```

- [ ] **2.3** **In-app chip (only if the chip is wired — see §0a):** the
      `sentinel_sync_chip` transitions 🟠 *"Sync pending"* → 🟢 *"Synced … ago"*.
- [ ] **2.4** **Idempotency (AC3):** the resync did NOT create a duplicate
      provider row — the upsert is keyed by `name = pockethands:<profile>`:

      ```bash
      sqlite3 /path/to/sentinel.db \
        "SELECT count(*) FROM providers WHERE user_id='<SENTINEL_USER_ID>' \
         AND name='pockethands:<profile>';"                  # expect 1, not 2
      ```

- [ ] **2.5** **New key landed (AC4):** Sentinel's own providers route reflects
      the rotated key (or its masked tail), confirming the new credential
      propagated:

      ```bash
      curl -s -H "Authorization: Bearer <USER_JWT>" \
        "$SENTINEL_BASE_URL/v1/me/providers" | jq '.[] | {name, kind}'
      ```

### M3 — delete the linked profile → chip 🔴 `profile_not_found` (AC4)

- [ ] **3.1** Settings → LLM Profiles → **delete** the profile currently linked as
      the Default Sentinel Review Model.
- [ ] **3.2** Trigger a resync (re-save the picker, or use the admin escape hatch
      in M-admin below). The sync resolves the now-missing profile and records a
      failure:

      ```bash
      jq '.agent_settings.sentinel_sync' \
         ~/.openhands/users/github:<USER_ID>/settings.json
      # expect { ok:false, error:"profile_not_found:<deletedProfileName>", last_at:... }
      ```

- [ ] **3.3** **In-app chip (only if wired — see §0a):** `sentinel_sync_chip`
      shows 🔴 *"Sync failed: profile_not_found:<name>. Tap to retry."*

### M4 — `SENTINEL_BASE_URL` unset → field saves, NO sync attempted (AC6 fallback)

- [ ] **4.1** On the overlay server, **unset** `SENTINEL_BASE_URL` (the
      Mac/dev/single-tenant posture) and restart the overlay.
- [ ] **4.2** In the app, set/change the Default Sentinel Review Model. The field
      still **saves** (the picker write is independent of sync):

      ```bash
      jq '.agent_settings.default_sentinel_review_profile' \
         ~/.openhands/users/github:<USER_ID>/settings.json   # → the new value
      ```

- [ ] **4.3** **No HTTP sync attempted** — the overlay logs show the warning and
      no call reaches Sentinel:

      ```bash
      grep -i 'SENTINEL_BASE_URL unset\|skipping Sentinel\|legacy SENTINEL_API_TOKEN' \
        <overlay-log>          # expect the no-op warning, no /v1/me/* request logged
      ```

- [ ] **4.4** **Sandbox fallback:** a freshly started sandbox does NOT receive
      `SENTINEL_JWT`/`SENTINEL_BASE_URL`; the Sentinel MCP shim falls back to the
      legacy `SENTINEL_API_TOKEN` bearer (single-tenant behaviour preserved):

      ```bash
      docker exec <user-sandbox> printenv | grep -E 'SENTINEL_(JWT|BASE_URL)='
      # expect NO output (neither key present); legacy SENTINEL_API_TOKEN still set.
      ```

> Restore `SENTINEL_BASE_URL` and restart the overlay after M4.

### M-admin — operator escape hatch (AC5)

- [ ] **A.1** With an admin identity, trigger an on-demand resync for a user
      without the user doing anything:

      ```bash
      curl -s -X POST \
        -H "Authorization: Bearer <ADMIN_JWT>" \
        "$OVERLAY_BASE_URL/api/v1/admin/sentinel-sync/run-for/<USER_ID>" | jq .
      # expect { "user_id": "...", "status": { "ok": true|false, ... } }
      ```

- [ ] **A.2** Aggregate diagnostics:

      ```bash
      curl -s -H "Authorization: Bearer <ADMIN_JWT>" \
        "$OVERLAY_BASE_URL/api/v1/admin/sentinel-sync/status" | jq .
      # expect { "counts": { "ok": N, "pending": N, "error": N } }
      ```

- [ ] **A.3** **Auth gate:** the same two calls with **no** Authorization header
      return **401**; with a signed-in **non-admin** identity return **403**.

---

## 4. Pass criteria

✅ **PASS** if all hold:
1. **M1/AC1–AC2:** the tile renders with the exact label
   **`Default Sentinel Review Model`**; two users pick two different models; two
   distinct `pockethands:<profile>` provider rows exist under two distinct
   `user_id`s in `sentinel.db`; two distinct review runs are attributed to the
   two users; each review bills against that user's own key.
3. **M2/AC3–AC4:** rotating the linked profile's key resyncs (🟠→🟢 if the chip
   is wired) **without** creating a duplicate provider row (idempotent upsert),
   and Sentinel's provider row reflects the new key.
4. **M3/AC4:** deleting the linked profile yields
   `sentinel_sync.ok == false, error == "profile_not_found:<name>"` (🔴 in-app if
   wired).
5. **M4/AC6:** with `SENTINEL_BASE_URL` unset the field still saves, NO sync HTTP
   call is made (warning logged), and the sandbox omits the Sentinel env keys and
   falls back to the legacy `SENTINEL_API_TOKEN` bearer.
6. **M-admin/AC5:** `run-for/{user_id}` triggers a sync and returns the status;
   `/status` returns aggregate counts; both require admin auth (401 anon / 403
   non-admin).

❌ **FAIL / triage:**
- Tile label differs in case/wording → Flutter regression in
  `llm_profiles_screen.dart` (the Sentinel tile build).
- Both users map to ONE provider row, or reviews share a `user_id` → multi-tenant
  scoping break — check the per-user `SENTINEL_JWT` minting (`jwt.py`) and
  Sentinel's `user_id`-scoped provider rows (sibling PRD). Stop and file a
  security/billing issue — do NOT ship.
- Resync creates a second provider row → upsert key drift; the POST must be keyed
  by `name = pockethands:<profile>` (`service.py PROVIDER_NAME_PREFIX`).
- Deleted profile yields `ok:true` or a different error → the missing-profile
  branch in `SentinelSyncService._do_sync` regressed (expected
  `profile_not_found:<name>`).
- With `SENTINEL_BASE_URL` unset a sync HTTP call still fires, or the sandbox
  still gets `SENTINEL_JWT` → the no-op fallback in
  `per_user_category_c_actions.build_sentinel_user_env` regressed (PRD §6.2).
- Admin routes return 200 without auth → auth gate regression in
  `admin_routes.py` (must be 401 anon / 403 non-admin).

---

## 5. Cleanup

```bash
# In-app, per user: reset the Default Sentinel Review Model to "use active profile".
# Sentinel side (Joseph): remove the throwaway providers if desired.
#   sqlite3 /path/to/sentinel.db "DELETE FROM providers WHERE name LIKE 'pockethands:%' AND user_id IN ('<OP_ID>','<TEST_ID>');"
# Overlay side: restore SENTINEL_BASE_URL if you changed it for M4; flip the two
#   feature flags back to their intended rollout state.
# Revoke the throwaway provider keys at the provider console.
# Optionally remove throwaway test users' overlay state:
#   rm -rf ~/.openhands/users/github:<OP_ID> ~/.openhands/users/github:<TEST_ID>
```

---

## 6. Sign-off

| M-step | What it proves | Result |
|--------|----------------|--------|
| M1 — two distinct providers + reviews (AC1, AC2) | per-user model + per-user billing | ☐ PASS ☐ FAIL |
| M2 — key rotation resync, idempotent (AC3, AC4) | no dup rows; new key propagates | ☐ PASS ☐ FAIL |
| M3 — deleted profile → 🔴 `profile_not_found` (AC4) | failure surfaced, not silent | ☐ PASS ☐ FAIL |
| M4 — `SENTINEL_BASE_URL` unset → no-op (AC6) | legacy single-tenant fallback intact | ☐ PASS ☐ FAIL |
| M-admin — run-for + status, auth-gated (AC5) | operator escape hatch works | ☐ PASS ☐ FAIL |

| Field | Value |
|-------|-------|
| Operator `github:<id>` | _____________ |
| Test user `github:<id>` | _____________ |
| `SENTINEL_BASE_URL` used | _____________ |
| Overlay base URL | _____________ |
| Chip wired into screen yet? (see §0a) | ☐ yes ☐ no |
| Run by | Joseph |
| Date run | _____________ |
| Result | ☐ PASS ☐ FAIL (notes: __________) |

When Joseph completes this and it PASSes, tracker box **D2** and PRD §8.4
(M1–M4) / AC1–AC6 are satisfied by the real run; this doc is the record.
