# PocketHands — Login With Either (GitHub OR GitLab, with Identity Aliasing)

> **Status:** Draft for Ralph (queued 2026-05-27 22:14 NZST).
> **Author:** Joseph (drafted by Claude after a recon pass over the existing OAuth + linked-providers overlay).
> **Scope:** Add GitLab as a **second primary login surface** AND an identity-alias table so a user who has linked both GitHub and GitLab to a single PocketHands account can sign in with **either provider next time** and land back in the same account (same JWT-scoped data, same sandbox, same MCPs).
> **The user-facing promise (verbatim, 2026-05-27):**
> > *"Once I login with one, and add the other, this links both github and gitlab to this user and then they can login with either next time and it logs in with this account."*
> **Out of scope (will NOT be done in this PRD):**
>   - Bitbucket / Forgejo / Azure DevOps. Provider abstraction must stay extensible but ship GitHub + GitLab only.
>   - Self-hosted GitLab (`gitlab.<company>.com`). `gitlab.com` only (re-use the existing `POCKETHANDS_GITLAB_BASE_URL` stub from `POCKETHANDS_GITLAB_OAUTH_PLAN.md` §0.2 — already in the env-loading path).
>   - Username/password sign-in. OAuth only (matches existing strategy `OPENHANDS_AUTH_STRATEGY=github_oauth`).
>   - Multi-tenant / org-scoped accounts. One human = one alias group.
>   - Backfilling pre-existing `github:<id>`-only accounts. Existing users keep working unchanged; the alias table is empty for them until they sign in with GitLab.
>   - Auto-merging two pre-existing single-provider accounts. If a user has separately signed up with both GitHub and GitLab in the past (creating two orphan accounts), this PRD provides an EXPLICIT merge UI ("Are these two accounts the same person?") but does NOT do it silently — per AGENTS.md rule 3, silent merges are an isolation-audit landmine.
> **Hard dependencies (must ship FIRST):**
>   - `POCKETHANDS_GITLAB_OAUTH_PLAN.md` — already shipped. Provides the GitLab-link flow + `provider_tokens.json` per-user file + the `state_cookie.py` / `oauth_state_store.py` machinery this PRD reuses verbatim for the new `/auth/gitlab/login` surface.
> **Soft dependencies (this PRD depends on, but they can also ship after):**
>   - `POCKETHANDS_MCP_PRIVACY_AND_ISOLATION.md` — per-user MCP catalog isolation. If it ships first, the merge flow doesn't need to think about MCP overlap. If it ships after, the merge UI documents "your linked MCPs will be combined" as a side-effect.
> **Working directory for all patches:** `.pockethands-patches/v0/` (per AGENTS.md rule 1 — NEVER edit live `/openhands/...` Python on Mac).
> **Server-side test directory:** `.pockethands-patches/v0/tests/auth_aliases/` (new).
> **Flutter test directory:** `pockethands/test/features/onboarding/` + `pockethands/test/features/settings/linked_providers/` (additions only).
> **Per AGENTS.md rule 3:** every change in this PRD must preserve the existing per-user isolation invariants. The alias table is the highest-risk module — a bug here = cross-user data leak. The T-A1/T-A2 audit pattern (see `POCKETHANDS_REMAINING_WORK_PLAN.md`) MUST be re-run against the alias-resolved JWT mint path before this PRD closes.

---

## §0 — What "done" looks like (the acceptance reality check)

A user picks up a new phone, installs PocketHands, and goes through this flow:

**Scenario A — Brand-new user, signs up with GitHub:**
1. Welcome → "Sign in with GitHub" (or "Sign in with GitLab") buttons both visible.
2. Tap GitHub → OAuth → JWT minted with `sub = github:<numeric-id>` → primary identity is GitHub. Folder `~/.openhands/users/github:<id>/` created. Identical to today.
3. Later, in Settings → Linked Providers, taps "Link GitLab account" → OAuth → `gitlab:<id>` is now aliased to their `github:<id>` canonical identity. **Alias table writes a row.**
4. Uninstalls. Reinstalls. Sees both "Sign in with GitHub" and "Sign in with GitLab".
5. Taps "Sign in with GitLab" → OAuth → server looks up `gitlab:<id>` in alias table → finds canonical `github:<id>` → mints JWT with `sub = github:<id>` (the ORIGINAL canonical sub) → loads ALL their existing data (chats, sandbox, MCPs, profiles, rules). **User is back in their account.**

**Scenario B — Brand-new user, signs up with GitLab:**
1. Same welcome screen → taps "Sign in with GitLab" → JWT minted with `sub = gitlab:<numeric-id>` → primary identity is GitLab. Folder `~/.openhands/users/gitlab:<id>/` created.
2. Later, in Settings → Linked Providers, taps "Link GitHub account" → OAuth → `github:<id>` is now aliased to their `gitlab:<id>` canonical identity.
3. Symmetric to Scenario A. After linking, they can sign in with either.

**Scenario C — Returning user has TWO orphan accounts (signed up separately with both providers in the past, pre-this-PRD):**
1. Signs in with GitHub → JWT minted with `sub = github:<id>` (their original GitHub account). Onboarding completes as today.
2. Goes to Settings → Linked Providers → taps "Link GitLab account" → OAuth.
3. Server detects: the `gitlab:<id>` they're trying to link ALREADY has its own `~/.openhands/users/gitlab:<id>/` folder with data in it.
4. Returns **409 Conflict** with body `{"reason": "gitlab_id_already_has_orphan_account", "orphan_summary": {"chats": 3, "linked_at": "2026-04-15T..."}}` to the Flutter app.
5. Flutter shows a merge dialog: *"This GitLab account has its own existing PocketHands account with 3 chats from April. Pick one: (A) Keep my current account + abandon the GitLab one. (B) Migrate the GitLab data into this account. (C) Cancel — don't link."*
6. User picks (A) → server writes the alias row pointing `gitlab:<id> → github:<id>` AND renames `~/.openhands/users/gitlab:<id>/` to `~/.openhands/users/gitlab:<id>.orphan-<timestamp>/` (preserved for support / accidental loss). The orphan folder is never auto-deleted.
7. User picks (B) → server merges (see §4 for the migration spec).
8. User picks (C) → no alias row written, link aborted, no data touched.

**Scenario D — User unlinks one provider:**
1. Signs in with GitHub (canonical = `github:<id>`). Has GitLab linked via alias row.
2. Settings → Linked Providers → "Unlink GitLab".
3. Server deletes the alias row + clears `provider_tokens.json.gitlab`. The user can still sign in with GitHub. Their GitLab data on the server is untouched (it lived under their `github:<id>` folder, never under `gitlab:<id>/`).
4. If the user later signs in with GitLab, they'll create a fresh `gitlab:<id>/` account (no auto-relink — they have to manually re-link from Settings).

**Scenario E — User unlinks the PRIMARY provider they're currently signed in as:**
1. Signs in with GitHub (canonical = `github:<id>`). Has GitLab linked.
2. Tries to "Unlink GitHub". Server returns **400** with `{"reason": "cannot_unlink_primary_provider", "hint": "Sign in with your other linked provider first, then unlink GitHub from there."}`. Flutter surfaces this in the UI as a disabled "Unlink" button on the primary row with a tooltip.

**Scenario F — Sentinel / token refresh / expiry:**
1. JWT expires after 30 days. The Flutter app prompts re-sign-in. Either provider works (alias resolution makes them equivalent). Same canonical identity is restored.
2. GitLab access token expires (2-hour upstream TTL). Existing `gitlab_refresher.py` handles refresh. NOT affected by this PRD.
3. The user revokes the GitLab OAuth app from `gitlab.com`. Next time they try to sign in with GitLab, the OAuth flow fails. Their `github:<id>` canonical account is unaffected; they sign in with GitHub instead.

---

## §1 — Contract (set in stone)

### 1.1 — Identity model

- **Canonical user identity** is whichever provider the user FIRST signed up with. Stored on disk as the user folder name under `~/.openhands/users/<canonical_user_id>/`. Format: `<provider>:<numeric-id>` — e.g. `github:42229769` or `gitlab:7891011`. Once set, NEVER changes (even after merge — the chosen "keep" identity stays canonical).
- **The JWT `sub` claim ALWAYS carries the CANONICAL user id**, never the provider the user authenticated with for this session. This is the single rule that makes "login with either" work without changing any downstream path-construction code.
- **Identity alias table** maps `<authenticated_provider_id> → <canonical_user_id>`. One alias per (provider, numeric-id) pair. A canonical identity is always implicitly aliased to itself (so the lookup is uniform). Persisted to `~/.openhands/identity_aliases.json` (single-file global JSON, file-locked, see §2.4 for shape + read/write protocol).
- **The provider used to authenticate THIS session** is recorded as a non-authoritative `auth_provider` claim on the JWT (e.g. `auth_provider: "gitlab"`) so the Flutter app can show "Signed in via GitLab" in the UI. NEVER used for path construction. NEVER used for authorization. NEVER trusted by any per-user file-access code.
- **Per AGENTS.md rule 3:** every file-access path on the server constructs user folders from `sub` (the canonical id) ONLY. Adding a new path that uses `auth_provider` is a P0 isolation bug and the T-LE-S20 audit will catch it.

### 1.2 — API contract (new + modified endpoints)

| Method | Path | Auth | Purpose |
|---|---|---|---|
| `GET` | `/auth/gitlab/login` | NONE (sign-in surface) | NEW. 302 to `https://gitlab.com/oauth/authorize?...` exactly mirroring `/auth/github/login`. Scope: `read_user` (identity only; the link flow at `/auth/gitlab/link/start` adds `read_api read_repository write_repository` later — primary-sign-in needs less because the agent doesn't yet have a project). The callback is `/auth/gitlab/login/callback`. |
| `GET` | `/auth/gitlab/login/callback` | NONE (browser redirect) | NEW. Exchanges code for token. Resolves the GitLab user's numeric id (`GET /api/v4/user`). **Alias lookup**: reads `identity_aliases.json` for the row `gitlab:<id>`. If found → canonical = that row's value, mint JWT with `sub = canonical`. If NOT found → canonical = `gitlab:<id>` (self-alias on first sign-in; the row is implicitly recorded by virtue of the user dir existing — see §2.4 for "the alias table only stores NON-canonical → canonical mappings"). Then 302 to `oh://auth/callback?token=<jwt>` (existing Flutter callback handler). |
| `GET` | `/auth/github/login` | NONE | UNCHANGED logic, but the callback now performs the SAME alias lookup as 1.2-row-2. The vast majority of existing users have `github:<id>` self-aliased — the lookup returns canonical = self, behaviour is identical. Required for symmetry. |
| `GET` | `/auth/github/login/callback` | NONE | MODIFIED. Adds the alias lookup step (single new function call). Unchanged JWT shape for users whose canonical IS `github:<id>`. |
| `POST` | `/auth/gitlab/link/start` | Bearer JWT (existing) | UNCHANGED. The link flow stays exactly as `POCKETHANDS_GITLAB_OAUTH_PLAN.md` shipped. THE LINK CALLBACK is where we now check for orphan-account conflicts and write the alias row (see 1.2-row-6). |
| `GET` | `/auth/gitlab/link/callback` | NO Bearer (browser, signed state cookie) | MODIFIED. After successful token exchange, BEFORE writing `provider_tokens.json.gitlab`: check if `gitlab:<id>` has an existing `~/.openhands/users/gitlab:<id>/` folder OR an existing alias row pointing elsewhere. If conflict → 302 back to redirect with `?provider=gitlab&link=conflict&conflict_id=<id>&orphan_chats=<n>` so the Flutter app can show the merge dialog. If no conflict → write alias row `gitlab:<id> → <canonical>` + write provider_tokens, then 302 with `?provider=gitlab&link=ok` as today. |
| `POST` | `/auth/github/link/start` | Bearer JWT (NEW) | NEW. Symmetric to `/auth/gitlab/link/start`. Required so a GitLab-primary user can link a GitHub account. Re-uses the same `state_cookie.py` + `oauth_state_store.py` modules with a `kind=github_link` discriminator. |
| `GET` | `/auth/github/link/callback` | NO Bearer (browser, signed state cookie) | NEW. Symmetric to the GitLab link callback. Same conflict-detection logic. |
| `POST` | `/api/v1/auth/linked-providers/merge` | Bearer JWT | NEW. Body: `{"orphan_provider_id": "gitlab:7891011", "strategy": "abandon_orphan" \| "migrate_into_current"}`. Server resolves the merge per §4 + writes alias row. 200 on success with `{"canonical_user_id": "...", "orphan_archived_to": "..."}`. 404 if no conflict outstanding. 409 if another merge is in flight for the same caller. |
| `DELETE` | `/api/v1/auth/linked-providers/github` | Bearer JWT | NEW. Symmetric to the existing `DELETE /api/v1/auth/linked-providers/gitlab`. Refuses (400) if GitHub is the caller's CURRENT canonical primary AND no other linked provider exists (refuses to leave the user account orphan'd). |
| `GET` | `/api/v1/auth/linked-providers` | Bearer JWT | MODIFIED. Now returns BOTH provider rows with metadata (primary/linked, username, linked_at, login_count). Each row carries a `provider_id` field (e.g. `github:42229769`) so the Flutter app can compare against the JWT `sub` to determine which is primary. |
| `GET` | `/api/v1/auth/whoami` | Bearer JWT | NEW (or extends existing if there's already a `/me` endpoint — Ralph recon T-LE-S0). Returns `{canonical_user_id, primary_provider, auth_provider (this session), linked_providers: [...]}`. Used by the Flutter app's account-management UI. |

### 1.3 — Failure mode contract

- **Alias table corrupted / unparseable** → JWT mint returns **503** with `{"error": "identity_table_unavailable"}`. NEVER fall through to "treat the auth as canonical" — that's the silent-merge landmine. The user sees a sign-in error; ops on the server-side restore from `identity_aliases.json.bak.<timestamp>` (the write-path keeps the last 10 backups, see §2.4).
- **Alias points to a canonical user whose folder no longer exists** → JWT mint returns **500** with `{"error": "identity_alias_dangling"}`. This is a server-side data integrity bug; do NOT auto-recover by signing the user up fresh under the auth-provider id (that would let an attacker who knows the alias shape force themselves into a new account with the old alias name).
- **Two concurrent sign-in attempts from the same provider+id** (e.g. two phones racing to first-sign-up) → one wins the write to `identity_aliases.json` under the fcntl lock. The other reads the resulting row, mints a JWT for the SAME canonical, and proceeds. No conflict.
- **Merge endpoint called with `orphan_provider_id` that has been signed-in to within the last 5 minutes** → **409** with `{"reason": "orphan_recently_active", "last_seen_at": "..."}`. The merge UI explains: "Wait 5 minutes or have the orphan device sign out first." Prevents an attacker from "stealing" a live account by linking it as their orphan.
- **GitLab OAuth env vars unset** → `/auth/gitlab/login` returns **503** (matches the existing `/auth/gitlab/link/start` behaviour). Flutter onboarding hides the GitLab button when the server reports it unconfigured via the existing `/api/v1/web-client/config` capability flag.
- **GitHub OAuth env vars unset** → `/auth/github/login` returns 503 too (new — currently always-on). Flutter hides the GitHub button. Both buttons hidden = onboarding shows an error screen, not a broken loop. (Joseph: at least ONE provider must be configured for the product to function. This is documented in `pockethands/docs/DEPLOY_RUNBOOK.md`.)

---

## §2 — Architecture (must read before implementing)

### 2.1 — New / modified backend modules

```
.pockethands-patches/v0/openhands/server/auth/
  identity_aliases.py        # NEW. Owns ~/.openhands/identity_aliases.json. Read/write/lookup helpers.
  gitlab_oauth.py            # MODIFIED. Add /auth/gitlab/login + /auth/gitlab/login/callback. Existing link/* endpoints unchanged.
  github_oauth_user_auth.py  # MODIFIED. The /auth/github/login/callback now calls identity_aliases.resolve_canonical() before _mint_jwt(). New _mint_jwt(canonical_user_id, login, auth_provider) signature.
  github_link.py             # NEW. Mirror of gitlab_oauth.py's link/* endpoints, for the GitLab-primary user linking GitHub.
  linked_providers.py        # MODIFIED. Adds GET /api/v1/auth/whoami, POST /merge, DELETE /github (extending the existing DELETE /gitlab).
  oauth_state_store.py       # MODIFIED. The `kind` enum gains `github_link`, `github_login`, `gitlab_login`. (Was: `gitlab_link` only.)
  state_cookie.py            # UNCHANGED. Already generic over `kind`.
  provider_token_store.py    # UNCHANGED. Per-canonical-user provider_tokens.json continues to be the storage.
```

### 2.2 — JWT `sub` claim & alias lookup at mint time

```
GitHub OAuth callback:
  numeric_id = github_api.get_user().id        # 42229769
  candidate_user_id = f"github:{numeric_id}"

  canonical_user_id = identity_aliases.resolve_canonical(candidate_user_id)
  # If candidate is in the alias table → returns the mapped canonical.
  # If not → returns candidate itself (self-alias / first sign-in).

  jwt = _mint_jwt(canonical_user_id=canonical_user_id, login=login, auth_provider="github")
  302 to oh://auth/callback?token=<jwt>
```

Symmetric for GitLab. The JWT payload becomes:

```json
{
  "sub":           "github:42229769",          // canonical — NEVER changes after first sign-up
  "auth_provider": "gitlab",                   // the provider used THIS session (informational)
  "auth_provider_id": "gitlab:7891011",        // the (provider:id) used THIS session (informational)
  "login":         "joseph-lewis-on-gitlab",   // login handle from this session's provider
  "iat":           1779876543,
  "exp":           1782468543
}
```

The `auth_provider*` claims are surfaced in `/api/v1/auth/whoami` but are NEVER read by `get_user_id()`. The path-construction code (`~/.openhands/users/<get_user_id()>/...`) continues to receive the canonical `sub` value — no per-path code changes.

### 2.3 — Identity alias data flow (the full state machine)

```
┌──────────────────────────────────────────────────────────────────────┐
│ SIGN-IN PATH (called from BOTH /auth/{github,gitlab}/login/callback)│
└──────────────────────────────────────────────────────────────────────┘
  1. Exchange OAuth code → access token → resolve numeric_id + login.
  2. candidate_user_id = f"{provider}:{numeric_id}"
  3. WITH IDENTITY_ALIASES_LOCK:
       row = aliases.lookup(candidate_user_id)         # cheap dict get
       if row exists:
           canonical = row.canonical_user_id
       else:
           canonical = candidate_user_id                # self
           # NOTE: we do NOT write a self-alias row. The table only stores
           # NON-IDENTITY mappings. The "implicit self-alias" is the rule.
  4. Verify ~/.openhands/users/<canonical>/ exists. If NOT (and canonical == candidate),
       this is first sign-in for this provider+id: create the folder (existing
       upstream code path). If NOT (and canonical != candidate), this is the
       "dangling alias" error → return 500, log loudly.
  5. _mint_jwt(canonical, login, auth_provider=provider, auth_provider_id=candidate).
  6. 302 to oh://auth/callback?token=<jwt>.

┌──────────────────────────────────────────────────────────────────────┐
│ LINK PATH (called from /auth/{github,gitlab}/link/callback)         │
└──────────────────────────────────────────────────────────────────────┘
  1. Verify state cookie HMAC + extract canonical_user_id from the JWT-derived
     state (the user is signed in already; the link flow has their JWT in state).
  2. Exchange OAuth code → token → resolve `target_id = f"{target_provider}:{numeric_id}"`.
  3. WITH IDENTITY_ALIASES_LOCK:
       a. If target_id == canonical_user_id → 400 "cannot_link_to_self".
       b. If aliases.lookup(target_id) exists → 409 "already_linked_elsewhere"
          with `{existing_canonical: ...}`. The Flutter UI explains "this account is
          already linked to a different PocketHands user".
       c. If ~/.openhands/users/<target_id>/ exists AS A REAL ACCOUNT (i.e. has
          chats / settings) → 302 back to redirect with conflict params (see
          §1.2 row 6); the Flutter app shows the merge dialog. DO NOT WRITE THE
          ALIAS YET.
       d. If ~/.openhands/users/<target_id>/ does NOT exist (or exists but is
          empty / placeholder) → write the alias row + provider_tokens.json
          atomically (see §2.4 for the write protocol).
  4. 302 to redirect with ?provider=<p>&link=ok.

┌──────────────────────────────────────────────────────────────────────┐
│ MERGE PATH (called from /api/v1/auth/linked-providers/merge)         │
└──────────────────────────────────────────────────────────────────────┘
  Body: {orphan_provider_id: "gitlab:7891011", strategy: "abandon"|"migrate"}
  1. Auth via Bearer JWT → canonical_user_id = jwt.sub.
  2. Verify the caller has an outstanding link-conflict for orphan_provider_id
     (recorded in a transient `~/.openhands/users/<canonical>/pending_merges.json`
     by the link callback when it returned the conflict). 404 if none.
  3. Verify the orphan hasn't signed in in the last 5 minutes (§1.3 rule).
  4. WITH IDENTITY_ALIASES_LOCK:
       a. strategy == "abandon":
          - Rename ~/.openhands/users/<orphan>/ → ~/.openhands/users/<orphan>.orphan-<ts>/.
          - Write alias row: orphan → canonical.
          - Write provider_tokens.json on canonical with the orphan's OAuth tokens.
       b. strategy == "migrate":
          - See §4 for the migration semantics (chats, settings, MCPs, profiles, rules).
          - On success: rename orphan dir to .merged-<ts>/, write alias row, write tokens.
  5. Clear pending_merges.json. Return 200 with the post-merge state.
```

### 2.4 — `identity_aliases.json` file shape + write protocol

**Path:** `~/.openhands/identity_aliases.json` (NOT under any per-user dir — this is global).

**Shape (canonical form):**

```json
{
  "version": 1,
  "aliases": {
    "gitlab:7891011": { "canonical": "github:42229769", "linked_at": "2026-05-27T22:30:00Z", "linked_via_jwt_iat": 1779876543 },
    "github:8889111": { "canonical": "gitlab:7777777", "linked_at": "...", "linked_via_jwt_iat": ... }
  },
  "last_modified": "2026-05-27T22:30:00Z"
}
```

**Invariants:**
- The keys of `aliases` are NEVER canonical identities themselves (self-aliases are implicit; storing them would invite the "circular alias" bug).
- A given key (e.g. `gitlab:7891011`) maps to EXACTLY ONE canonical. Re-linking after unlink is allowed (deletes the row, then writes a new row when re-linked).
- A canonical that has zero alias rows is FINE — that user just hasn't linked a second provider yet.
- The file is read on every sign-in callback (cheap — typical size <100 KB even at 10K users). Cached in memory with mtime-based invalidation if needed (T-LE-S15 perf gate decides; default to non-cached for v1).

**Write protocol:**
1. Open the file with `fcntl.flock(LOCK_EX)`.
2. Read current contents (or `{version:1, aliases:{}, last_modified:null}` if missing).
3. Mutate the dict in memory.
4. Snapshot the pre-write state to `~/.openhands/identity_aliases.json.bak.<unix-ts>` (chmod 600). Keep the last 10 backups; delete older.
5. Write to `identity_aliases.json.tmp`, fsync, rename atomically over `identity_aliases.json`. (rename is atomic on POSIX, see existing `provider_token_store.py` for the pattern.)
6. Release the lock.

**Concurrency:** all reads + writes go through the lock. A read-only "lookup" path takes `LOCK_SH` (shared) so it doesn't block other lookups. Writes take `LOCK_EX`. The lock is the file itself — no separate lockfile to maintain.

---

## §3 — Acceptance criteria (Ralph: every AC must verify green before this PRD closes)

### Backend ACs (Python overlay + pytest)

- **AC-1.** `/auth/gitlab/login` exists, mirrors `/auth/github/login` semantics, 302s to GitLab OAuth with the right scope (`read_user` only — primary sign-in doesn't need repository scopes; the link flow adds them later if the user opts in).
- **AC-2.** `/auth/gitlab/login/callback` mints a JWT whose `sub` claim is the CANONICAL user id from the alias lookup. Unit test: alias `gitlab:7891011 → github:42229769` exists → callback returns JWT with `sub: "github:42229769"`. (`test_login_with_alias.py`).
- **AC-3.** First-ever sign-in via GitLab (no alias row exists) → JWT `sub: "gitlab:<id>"` and `~/.openhands/users/gitlab:<id>/` folder is created. Symmetric to today's GitHub behaviour.
- **AC-4.** `/auth/github/login/callback` performs the same alias lookup. For a user whose alias maps `github:8889111 → gitlab:7777777`, signing in via GitHub yields JWT `sub: "gitlab:7777777"`. (`test_login_with_alias_github_side.py`).
- **AC-5.** `/auth/gitlab/link/callback` detects the orphan-conflict case correctly: 302s back with `?link=conflict&conflict_id=<id>` AND records the pending merge in `pending_merges.json`. (`test_link_conflict_detection.py`).
- **AC-6.** `/auth/github/link/start` + `/auth/github/link/callback` exist and are symmetric to the GitLab link flow. (`test_github_link_symmetry.py`).
- **AC-7.** `POST /api/v1/auth/linked-providers/merge` with `strategy=abandon_orphan` renames the orphan dir, writes the alias row, copies provider tokens. The orphan's `chats/` is preserved at `<orphan>.orphan-<ts>/chats/`. (`test_merge_abandon.py`).
- **AC-8.** `POST /api/v1/auth/linked-providers/merge` with `strategy=migrate_into_current` actually migrates per §4. (`test_merge_migrate.py`).
- **AC-9.** `DELETE /api/v1/auth/linked-providers/github` works symmetrically to `DELETE /api/v1/auth/linked-providers/gitlab`. Refuses (400) when GitHub is canonical primary AND no other provider linked. (`test_delete_github.py`).
- **AC-10.** `GET /api/v1/auth/whoami` returns the full identity surface (canonical, primary_provider, auth_provider, linked_providers list). (`test_whoami.py`).
- **AC-11. (ISOLATION GATE — non-negotiable per AGENTS.md rule 3.)** With two users A (canonical `github:1`) and B (canonical `gitlab:2`), and alias row `github:3 → gitlab:2` (meaning user B has GitHub linked):
  - User A's JWT MUST NEVER resolve to canonical `gitlab:2`.
  - User A's JWT MUST NEVER be able to read/write `~/.openhands/users/gitlab:2/`.
  - User A's JWT MUST NEVER be able to write/delete an alias row that maps anything to `gitlab:2`.
  - A crafted state cookie / mutated alias row MUST NOT let user A "claim" `gitlab:2` as their canonical.
  - The alias table read path MUST NOT be reachable without a valid JWT (i.e. the lookup helper is internal, never exposed as an HTTP surface).
  - `test_isolation_aliases.py` runs all five assertions in one suite. T-LE-S20 audit is this test.
- **AC-12.** Alias table corruption returns 503, NOT a silent fallback to canonical=auth_provider_id. (`test_corrupted_aliases.py`).
- **AC-13.** Dangling alias (`alias points to canonical user that doesn't exist on disk`) returns 500. (`test_dangling_alias.py`).
- **AC-14.** Concurrent sign-ins of the same provider+id are serialized via the fcntl lock and produce ONE alias row. (`test_concurrent_signin.py`).
- **AC-15.** Backups: writing to `identity_aliases.json` produces a `.bak.<ts>` snapshot; the oldest backups beyond 10 are deleted. (`test_alias_backups.py`).

### Flutter ACs (widget tests)

- **AC-F1.** `welcome_step.dart` / `github_signin_step.dart` (or a renamed step) shows BOTH "Sign in with GitHub" and "Sign in with GitLab" buttons when both providers are configured (read from `/api/v1/web-client/config`).
- **AC-F2.** Tapping "Sign in with GitLab" opens `flutter_web_auth_2` to `<baseUrl>/auth/gitlab/login?redirect=oh://auth/callback`. The callback handler treats the resulting token identically to the GitHub flow.
- **AC-F3.** The onboarding sign-in step subtitle reads: *"Sign in with the provider you used originally — or link a second provider later from Settings."*
- **AC-F4.** Settings → Linked Providers screen renders BOTH provider rows. The row matching the JWT's primary_provider is labelled "Primary"; the other is "Linked" with an Unlink button. Unlink on the primary is disabled with a tooltip from AC-9.
- **AC-F5.** Merge dialog renders when the link flow returns `?link=conflict`. Three buttons (Keep current / Migrate orphan / Cancel) each map to the corresponding `/merge` call. (`test/features/settings/linked_providers/merge_dialog_test.dart`).
- **AC-F6.** Account-info section (in Settings → Account, or Linked Providers header) shows "Signed in via GitLab as glab-user" derived from `/api/v1/auth/whoami`'s `auth_provider` field, NOT from the JWT sub.
- **AC-F7.** Cold-boot validation: `boot.dart` on app start calls `/api/v1/auth/whoami`; on 401 (JWT expired or canonical doesn't exist), routes back to `/onboarding`. (Combines with `POCKETHANDS_FIRST_RUN_AND_DISCOVERY.md`'s stale-JWT logic — that PRD's `whoami` endpoint name MIGHT be different; Ralph confirms during T-LE-F0.)

### Smoke / integration ACs

- **AC-S1.** End-to-end: with a freshly seeded WSL user state (one canonical, one alias), `curl https://oh.jeltechsolutions.com/api/v1/auth/whoami -H "Authorization: Bearer <jwt>"` returns the correct linked_providers list. Joseph runs this manually (Ralph deliverable: a curl checklist in `docs/test-reports/<date>-login-with-either-joseph-smoke-script.md`).
- **AC-S2.** `flutter build apk --release` succeeds with the new Flutter code (build-only — no install / no emulator walkthrough; per the standing E2E policy in `.ralph/guardrails.md`).

---

## §4 — Merge semantics (when strategy = `migrate_into_current`)

Merge is dangerous. This section spells out exactly what's copied, what's overwritten, and what's preserved-for-audit.

### 4.1 — What gets migrated FROM orphan INTO canonical

| Item | Action |
|---|---|
| `chats/` (per-conversation dirs) | **Copy each conversation dir** into canonical's `chats/` with a renamed suffix on collision (e.g. `<conv-id>.from-merged-orphan`). Never overwrite a canonical chat. |
| `settings.json` | **Diff-and-merge**: for any key NOT in canonical's settings, copy from orphan. For keys in BOTH, canonical wins (the user is choosing to "merge into current"). Save the diff to the merge log (§4.3). |
| `provider_tokens.json` | Tokens for the orphan's provider get written under canonical's namespace (so the orphan provider becomes linked). Other providers' tokens are NOT overwritten. |
| `llm_profiles/` | Copy any orphan profile that has no name-collision with canonical. On collision, suffix `.from-orphan` and let the user clean up in the Flutter UI. |
| `rules/` (microagents) | Copy ALL orphan rules. None overwritten — both sets coexist. |
| `mcp_opt_ins.json` | Set-union of opt-ins. (Per-user MCP isolation work in `POCKETHANDS_MCP_PRIVACY_AND_ISOLATION.md` Phase 4 will reconcile via the background reconciler on next tick.) |
| `notifications/` (FCM tokens) | Set-union. (Per `POCKETHANDS_NAV_OVERHAUL.md` PRD §10 — push tokens shouldn't conflict.) |
| `oauth_logs/`, `secret_metadata/`, other audit-style trees | Copy, suffix on collision. Audit data is append-only by nature. |
| Sandbox container | **NOT migrated.** The canonical user's sandbox stays. The orphan's sandbox is stopped + archived (`docker rename` to `<name>.merged-<ts>` and exited; never re-started). Joseph can manually clean up archived sandboxes weekly via an admin endpoint (out of scope for this PRD — `docs/follow_ups.md` entry instead). |

### 4.2 — What gets PRESERVED (never deleted) on merge

The orphan's entire `~/.openhands/users/<orphan>/` directory is renamed to `~/.openhands/users/<orphan>.merged-<ts>/` (NOT deleted). It is kept for:
- 30 days as a soft-undo window (the Flutter UI does NOT expose unmerge in v1, but support can manually swap the dirs back).
- Forever as an audit artifact. A future PRD can add a weekly `--gc-merged-orphans-older-than 90d` admin command.

### 4.3 — Merge audit log

Every merge appends a JSON line to `~/.openhands/merge_audit.jsonl`:

```json
{"ts":"2026-05-27T22:45:00Z","canonical":"github:42229769","orphan":"gitlab:7891011","strategy":"migrate_into_current","initiated_by_jwt_iat":1779876543,"chats_migrated":3,"chats_collided":0,"profiles_collided":["openai-gpt-5"],"settings_keys_merged":["agent_settings.model","ui_pref.theme"],"settings_keys_kept_canonical":["llm_api_keys"],"orphan_archived_to":"github:42229769.<sandbox>.merged-1779876600/"}
```

The log file is append-only, file-locked on write, never read by the running code (audit trail only).

---

## §5 — Flutter changes (whitelisted file list)

### 5.1 — Files Ralph MAY modify (server-side overlay)

- `.pockethands-patches/v0/openhands/server/auth/identity_aliases.py` — NEW
- `.pockethands-patches/v0/openhands/server/auth/github_link.py` — NEW
- `.pockethands-patches/v0/openhands/server/auth/gitlab_oauth.py` — MODIFIED (add login + login/callback endpoints)
- `.pockethands-patches/v0/openhands/server/auth/github_oauth_user_auth.py` — MODIFIED (alias-lookup hook in callback; new `_mint_jwt` signature)
- `.pockethands-patches/v0/openhands/server/auth/linked_providers.py` — MODIFIED (whoami, merge, DELETE /github)
- `.pockethands-patches/v0/openhands/server/auth/oauth_state_store.py` — MODIFIED (new kind enum values)
- `.pockethands-patches/v0/openhands/server/auth/__init__.py` — MODIFIED (register new routers)
- `.pockethands-patches/v0/openhands/server/auth/README.md` — MODIFIED (document the alias table + new endpoints)
- `.pockethands-patches/v0/tests/auth_aliases/*.py` — NEW (the 15 ACs above, each its own pytest file)

### 5.2 — Files Ralph MAY modify (Flutter)

- `pockethands/lib/features/onboarding/steps/github_signin_step.dart` — MODIFIED (rename to `provider_signin_step.dart` per §5.4; or keep filename + add the GitLab button — Ralph picks the lower-touch path)
- `pockethands/lib/features/onboarding/steps/welcome_step.dart` — MODIFIED (subtitle copy + link-in-Settings hint)
- `pockethands/lib/features/onboarding/onboarding_controller.dart` — MODIFIED (new `signInWithGitLab()` method mirroring `signInWithGitHub()`)
- `pockethands/lib/features/settings/linked_providers/linked_providers_controller.dart` — MODIFIED (handle merge dialog state)
- `pockethands/lib/features/settings/linked_providers/linked_providers_screen.dart` — MODIFIED (both providers symmetric, primary marker, unlink-primary disabled, merge dialog trigger)
- `pockethands/lib/features/settings/linked_providers/widgets/merge_dialog.dart` — NEW
- `pockethands/lib/services/auth/whoami_service.dart` — NEW (typed wrapper for `/api/v1/auth/whoami`)
- `pockethands/lib/services/web_client_config_service.dart` — MODIFIED if needed to surface the per-provider availability flags
- `pockethands/test/features/onboarding/provider_signin_step_test.dart` — NEW
- `pockethands/test/features/settings/linked_providers/merge_dialog_test.dart` — NEW
- `pockethands/test/services/auth/whoami_service_test.dart` — NEW

### 5.3 — Files Ralph must NOT touch

- Anything under live `/openhands/` Python on the Mac (AGENTS.md rule 1).
- Existing app.dart router (no new routes — re-use `/onboarding` + Settings → Linked Providers).
- `pubspec.yaml` (no new packages — `flutter_web_auth_2` is already a dep).
- Any chat / project list / sandbox plumbing.

### 5.4 — Onboarding screen redesign (visual spec)

```
┌──────────────────────────────────────────────────────────┐
│   Welcome to PocketHands                                 │
│   AI coding agents in your pocket. Get started:          │
│                                                          │
│   ┌────────────────────────────────────────────┐         │
│   │   <> Sign in with GitHub                   │         │
│   └────────────────────────────────────────────┘         │
│                                                          │
│   ┌────────────────────────────────────────────┐         │
│   │   <> Sign in with GitLab                   │         │
│   └────────────────────────────────────────────┘         │
│                                                          │
│   ⓘ  Already a PocketHands user? Sign in with the        │
│      provider you used the first time. You can link a    │
│      second provider later from Settings → Linked        │
│      Providers, so next time you can sign in with        │
│      either one.                                         │
│                                                          │
└──────────────────────────────────────────────────────────┘
```

- Both buttons styled the same (existing `_SignInButton` widget).
- If only ONE provider is configured (`/api/v1/web-client/config` reports `available_providers: ["github"]`), hide the other button.
- The hint paragraph is a `Text.rich` with the bold "the provider you used the first time" + an inline link to a help-text route (out of scope for v1 — link is a no-op or copies a docs URL).

---

## §6 — Phased task list (Ralph reads this as the tracker)

> Order matters. Each task is a checkbox. Ralph picks the first unchecked one per iter. One commit per task unless the task explicitly says otherwise.

### Phase 0 — Recon & test scaffolding

- [ ] T-LE-S0. Recon: read the live overlay files (`linked_providers.py`, `gitlab_oauth.py`, `github_oauth_user_auth.py`, `provider_token_store.py`, `oauth_state_store.py`) end-to-end. Read `~/.openhands/users/joseph-lewis-fixture/` shape on WSL via host-diagnostics. Produce `docs/test-reports/<date>-login-with-either-recon.md` summarizing: (a) exact `_mint_jwt` signature today, (b) the `state_cookie.py` API surface, (c) the upstream `get_user_id()` resolution path, (d) any path-construction code that uses `auth_provider*` claims (there should be ZERO — confirm). NO production edits this iter.
- [ ] T-LE-S1. Add `.pockethands-patches/v0/tests/auth_aliases/__init__.py` + `conftest.py` with a `fake_users_root` fixture (tmpdir of `~/.openhands/users/` shape). Pattern-mirror the existing `tests/gitlab_oauth/conftest.py`. ONE commit.
- [ ] T-LE-S2. Add a stub `identity_aliases.py` (just the public API surface — `resolve_canonical(candidate_id) -> str`, `lookup(id) -> Optional[AliasRow]`, `link(provider_id, canonical) -> None`, `unlink(provider_id) -> None`, `all_for_canonical(canonical) -> list[AliasRow]`) with `raise NotImplementedError` bodies. Plus the dataclass `AliasRow`. ONE commit.

### Phase 1 — Identity alias storage (`identity_aliases.py`)

- [ ] T-LE-S3. Implement `IdentityAliasStore` class wrapping a JSON file. Constructor takes `path: Path` (so tests can pass a tmpdir). `_load()` reads with `LOCK_SH`. `_save()` writes with `LOCK_EX`, including the backup rotation (§2.4). All five public methods backed by the in-memory dict + persistence. ONE commit.
- [ ] T-LE-S4. Add `test_identity_alias_store.py` covering: empty-file initialization, lookup of missing key returns None, link writes the row, unlink removes the row, all_for_canonical returns multiple rows, backup file is created on each write. ONE commit.
- [ ] T-LE-S5. Add `test_identity_alias_concurrent.py` using two threads to write to the same store concurrently — assert no row is lost, both rows present. ONE commit.
- [ ] T-LE-S6. Add `test_identity_alias_corruption.py`: write a malformed JSON file, assert `IdentityAliasStore.lookup()` raises `IdentityAliasCorruptedError` (not silent empty). ONE commit.
- [ ] T-LE-S7. Add `resolve_canonical(candidate_id)` module-level helper that constructs the singleton store from `~/.openhands/identity_aliases.json` and calls `store.lookup(candidate_id)` returning canonical (or candidate itself if not aliased). Lazy-singleton pattern. ONE commit.

### Phase 2 — Sign-in path (the alias-aware OAuth callback)

- [ ] T-LE-S8. Modify `_mint_jwt(numeric_id, login)` in `github_oauth_user_auth.py` to `_mint_jwt(canonical_user_id: str, login: str, auth_provider: str, auth_provider_id: str)`. The `sub` claim becomes `canonical_user_id` (verbatim, not `f"github:{}"`). Add `auth_provider` + `auth_provider_id` claims to the payload. Update ALL existing callers to pass the new signature with `canonical_user_id = f"github:{numeric_id}"` and `auth_provider="github"`, `auth_provider_id=f"github:{numeric_id}"` (i.e. no behaviour change yet — just plumbing). ONE commit.
- [ ] T-LE-S9. Add the alias lookup step to the GitHub OAuth callback: after resolving numeric_id, call `identity_aliases.resolve_canonical(f"github:{numeric_id}")`, pass the result as `canonical_user_id` to `_mint_jwt`. Add unit test `test_github_callback_with_alias.py`: stub the store with alias `github:N → gitlab:M`, hit the callback, assert minted JWT `sub == "gitlab:M"`. ONE commit.
- [ ] T-LE-S10. Add `/auth/gitlab/login` + `/auth/gitlab/login/callback` to `gitlab_oauth.py`, mirroring the GitHub login/callback structure. Re-use `oauth_state_store` with `kind="gitlab_login"`. Scope: `read_user` only. Mint JWT identically (canonical-aware). ONE commit.
- [ ] T-LE-S11. Add `test_gitlab_login_first_signin.py`: with NO alias row and NO existing `~/.openhands/users/gitlab:N/`, callback creates the user dir and mints JWT `sub: "gitlab:N"`. ONE commit.
- [ ] T-LE-S12. Add `test_gitlab_login_aliased.py`: with alias `gitlab:N → github:M`, callback mints JWT `sub: "github:M"`, does NOT create `~/.openhands/users/gitlab:N/`. ONE commit.
- [ ] T-LE-S13. Add `test_login_dangling_alias.py`: with alias `gitlab:N → github:99999` but NO `~/.openhands/users/github:99999/`, callback returns 500 with `error: identity_alias_dangling`. NEVER falls through to creating a new user as `gitlab:N`. ONE commit.
- [ ] T-LE-S14. Add `test_login_corrupted_aliases.py`: alias file is malformed, callback returns 503. ONE commit.

### Phase 3 — Link path (writing alias rows + orphan-conflict detection)

- [ ] T-LE-S15. Modify `/auth/gitlab/link/callback` to perform the orphan-conflict check BEFORE writing the alias row + provider_tokens (§2.3 LINK PATH step 3c). If conflict → 302 with `?link=conflict&conflict_id=<id>` AND write `~/.openhands/users/<canonical>/pending_merges.json`. ONE commit.
- [ ] T-LE-S16. Modify the same callback's no-conflict path: write the alias row via `identity_aliases.link(gitlab:<id>, canonical)` atomically with the provider_tokens write. ONE commit.
- [ ] T-LE-S17. Add `github_link.py` (new file) mirroring `gitlab_oauth.py`'s link/start + link/callback for the symmetric "GitLab-primary user links GitHub" case. Same conflict-detection logic. Same `oauth_state_store` with `kind="github_link"`. ONE commit.
- [ ] T-LE-S18. Add `test_link_conflict_detection.py` covering the orphan-conflict 302 path for both GitLab→GitHub and GitHub→GitLab link directions. ONE commit.
- [ ] T-LE-S19. Add `test_link_no_conflict.py` covering the happy path: link succeeds, alias row written, tokens stored. ONE commit.

### Phase 4 — Merge endpoint + isolation gate

- [ ] T-LE-S20. **ISOLATION GATE (AGENTS.md rule 3).** Implement `test_isolation_aliases.py` (the full AC-11 suite, all five assertions). This test runs FIRST in the next 3 iters' test gates so any future change that breaks isolation is caught immediately. ONE commit.
- [ ] T-LE-S21. Implement `POST /api/v1/auth/linked-providers/merge` with `strategy=abandon_orphan` (the simpler of the two strategies). §4.1 rules. ONE commit.
- [ ] T-LE-S22. Add `test_merge_abandon.py`: orphan dir is renamed to `.orphan-<ts>/`, alias row is written, provider_tokens for the orphan's provider are stored on canonical. ONE commit.
- [ ] T-LE-S23. Implement `strategy=migrate_into_current` per §4.1. Each migration step (chats, settings, profiles, rules, mcps, notifications) is a helper function so tests can hit them individually. ONE commit (or 2-3 if size demands).
- [ ] T-LE-S24. Add `test_merge_migrate.py` covering chat copy + name collision + settings diff-merge + profile collision suffix + rules union. ONE commit.
- [ ] T-LE-S25. Add `test_merge_orphan_recently_active.py`: simulate the orphan signing in within last 5 minutes, assert 409. ONE commit.
- [ ] T-LE-S26. Add merge_audit.jsonl writer (§4.3). Append-only, file-locked, never read by running code. Unit test asserts the row is present and well-formed. ONE commit.

### Phase 5 — Symmetric DELETE + whoami

- [ ] T-LE-S27. Implement `DELETE /api/v1/auth/linked-providers/github` symmetric to the existing `DELETE /gitlab`. Refuse (400) per §1.3 when GitHub is primary AND no other linked provider exists. ONE commit.
- [ ] T-LE-S28. Add `test_delete_github_primary_only_refuses.py` + `test_delete_github_secondary_succeeds.py`. ONE commit.
- [ ] T-LE-S29. Implement `GET /api/v1/auth/whoami` returning canonical, primary_provider, auth_provider (this session), linked_providers list. Re-uses linked_providers.py's existing list machinery. ONE commit.
- [ ] T-LE-S30. Add `test_whoami.py` covering: GitHub-primary user with linked GitLab, GitLab-primary user with linked GitHub, primary-only user (no linked secondary). ONE commit.

### Phase 6 — Flutter onboarding + merge UI

- [ ] T-LE-F1. Modify `welcome_step.dart` + `github_signin_step.dart` (or rename to `provider_signin_step.dart`) to render BOTH provider buttons. Read `available_providers` from `/api/v1/web-client/config`. Hide buttons for unconfigured providers. ONE commit.
- [ ] T-LE-F2. Add `onboarding_controller.signInWithGitLab()` mirroring `signInWithGitHub()`. Same `flutter_web_auth_2` invocation, different URL. ONE commit.
- [ ] T-LE-F3. Update onboarding subtitle + hint copy per §5.4. Widget test asserts both buttons + hint paragraph present. ONE commit.
- [ ] T-LE-F4. Modify `linked_providers_screen.dart` to render BOTH providers symmetrically. Primary marker. Unlink-disabled-with-tooltip when primary AND no other linked. Widget test for each case. ONE commit.
- [ ] T-LE-F5. Add `merge_dialog.dart` widget rendering the three-button conflict UI (Keep current / Migrate / Cancel). Routes each choice to `/merge` with the right strategy. Widget test asserts the API call. ONE commit.
- [ ] T-LE-F6. Wire merge dialog into the post-link-callback flow: after `flutter_web_auth_2` returns the redirect with `link=conflict`, parse `conflict_id` from the URL, show the dialog. ONE commit.
- [ ] T-LE-F7. Add `whoami_service.dart` + provider. Wire `/api/v1/auth/whoami` into a `WhoamiState`. Use it in linked_providers screen to determine primary_provider rather than parsing the JWT client-side. ONE commit.
- [ ] T-LE-F8. Boot-time `whoami` check (combines with `POCKETHANDS_FIRST_RUN_AND_DISCOVERY.md`'s logic if that PRD has shipped — Ralph checks during T-LE-S0 recon; if it has, this task is a no-op verification, otherwise it implements the check). ONE commit.

### Phase 7 — Polish + docs + smoke

- [ ] T-LE-P1. Run `flutter analyze` repo-wide. Zero new warnings on touched files. ONE commit.
- [ ] T-LE-P2. Update `.pockethands-patches/v0/openhands/server/auth/README.md` documenting: identity_aliases.json shape, the canonical+auth_provider model, the merge audit log, the isolation invariants. ONE commit.
- [ ] T-LE-P3. Add `## 2026-XX-XX — Login with either GitHub or GitLab` entry to `docs/CHANGELOG.md` with user-facing bullets. ONE commit.
- [ ] T-LE-P4. Write `docs/test-reports/<date>-login-with-either-joseph-smoke-script.md` — Joseph's manual smoke checklist (curl whoami, sign-in via each provider, link the other, merge orphan, unlink secondary). Mark `[DEFERRED — Joseph runs E2E]`. Ralph does NOT execute. ONE commit.
- [ ] T-LE-P5. UX audit pass per §3.UX of `POCKETHANDS_NAV_OVERHAUL.md` on all touched Flutter screens. Cheap fixes inline. Expensive → `docs/follow_ups.md`. ONE commit.

### Phase 8 — Closing (§8 DoD)

- [ ] T-LE-X1. Closing Sentinel review of the full PRD-scoped diff (`git diff <base>..HEAD` for the NAV-style file whitelist in §5). Address criticals; dismiss FPs with reason; record any record_feedback. Document runId + verdict in the final commit. ONE commit.
- [ ] T-LE-X2. Verify §8 DoD items one-by-one; write `docs/POCKETHANDS_AUTH_LOGIN_WITH_EITHER_DONE.md` citing commit hashes. Final commit message includes `[POCKETHANDS_AUTH_LOGIN_WITH_EITHER] done — N tasks across Phase 0–8`.

---

## §7 — Oracle guidance (read by Ralph at iter start)

If Ralph hits a question, the oracle should know:

- **Default answer for "should I touch live `/openhands/...` python on Mac?"** → NO. Per AGENTS.md rule 1. Add an overlay patch under `.pockethands-patches/v0/` and document the rebuild step for Joseph.
- **Default answer for "the alias table read path failed — should I silently treat the JWT auth as canonical?"** → NO. Return 503. Silent fallback is an isolation-audit landmine. The user sees an error; Joseph restores the alias file from backup.
- **Default answer for "two users have the same OAuth `email` field on their providers — should I match them?"** → NO. `email` is NOT a stable identity. Numeric IDs only. Email-based linking is a known account-takeover vector (an attacker who controls the upstream `email` can claim someone else's account).
- **Default answer for "should I implement BOTH abandon and migrate strategies in one iter?"** → NO. Abandon first (T-LE-S21), migrate second (T-LE-S23). Migration is the high-risk path; isolate it for review.
- **Default answer for "should I add Bitbucket / Forgejo / Azure DevOps while I'm here?"** → NO. Out of scope. Add a follow-up.
- **Default answer for "should the merge include the sandbox container?"** → NO. Canonical's sandbox stays. Orphan's sandbox is archived (`docker rename` to `<name>.merged-<ts>`). Sandbox migration is a separate PRD because it involves stopping a running container the orphan device might still be connected to.
- **Default answer for "the upstream OpenHands DefaultUserAuth uses `get_user_id()` everywhere — do I need to subclass it?"** → Probably NOT. The existing `GitHubOAuthUserAuth` subclass already returns the JWT's `sub` claim verbatim. As long as the JWT's `sub` carries the canonical ID, every downstream path-construction call gets the right value automatically. CONFIRM during T-LE-S0 recon.
- **Default answer for "should I write a `--gc-orphans` admin endpoint to clean up merged dirs?"** → NO. Out of scope for v1. Add to `docs/follow_ups.md`.
- **Default answer for "should I add an Anthropic / Google / Apple sign-in option while restructuring this?"** → NO. GitHub + GitLab only. The provider abstraction must be extensible (a `Provider` enum with two members today) so future PRDs can add more, but this PRD ships exactly two.
- **Default answer for "should I migrate the user's chat history to a new sandbox on merge?"** → NO. Chats are mostly stateless; the new conversation will spin up in the canonical sandbox using its existing state. If a chat genuinely depends on filesystem state inside the orphan sandbox, the user notices and can ask support to restore from the `.merged-<ts>/` archive.
- **Default answer for "I think a scope fence prevents legitimate progress — should I raise a `user_blocking` question?"** → Apply the standing E2E guardrail in `.ralph/guardrails.md` first. If the blocker is genuinely a non-test human action (Joseph must register a new OAuth client, run a migration, paste a secret), then yes. If it's "I can't test this without a 2nd account on the emulator", then NO — `[DEFERRED — Joseph runs E2E]` and move on.

---

## §8 — Definition of Done (Ralph: every item green = PRD closes)

1. **All ACs (§3 AC-1 through AC-15 + AC-F1 through AC-F7 + AC-S1, AC-S2) verified green** with cited commits.
2. **The full pytest suite passes**, including the new `tests/auth_aliases/` suite (target: 30+ tests across the 15 backend ACs).
3. **`flutter test` passes**, including all new widget tests.
4. **`flutter analyze` is clean** on every file in §5 (zero new warnings on touched files; pre-existing warnings on untouched files are not regressions).
5. **The closing Sentinel review (T-LE-X1) verdict is `pass`** OR every critical finding is documented + dismissed with reason + `sentinel_record_feedback` call recorded.
6. **`docs/POCKETHANDS_AUTH_LOGIN_WITH_EITHER_DONE.md` exists** with a task→commit map, per-DoD-item verification, and `[POCKETHANDS_AUTH_LOGIN_WITH_EITHER] done — N tasks` in the final commit message.
7. **`docs/CHANGELOG.md` has a release-notes entry** with user-facing bullets.
8. **`docs/follow_ups.md` has all deferred items** (Bitbucket/Forgejo support, orphan-GC admin endpoint, sandbox migration, the human-side smoke-script execution by Joseph, anything in the §3.UX expensive bucket).
9. **`.ralph/state.json` shows `status: completed`, `completed_tasks: N/N`.**
10. **The isolation gate (T-LE-S20 / `test_isolation_aliases.py`) passes** in EVERY iter from Phase 4 onward — a fail here is auto-halt + question.

---

## §9 — Known risks & footguns

| Risk | Mitigation |
|---|---|
| Alias table corruption silently lets users into wrong accounts | Hard 503 on read failure (§1.3). Backups on every write (§2.4). T-LE-S14 + T-LE-S6 cover this. |
| User signs in with provider A, then provider B, expecting merge — but signs in BEFORE linking → ends up with TWO orphan accounts | The onboarding hint copy (§5.4) tells them to use the same provider they used first. The link flow's orphan-detection (§2.3 LINK PATH step 3c) catches it when they DO try to link later, and the merge UI lets them recover. |
| Attacker steals a JWT and tries to use the link flow to "claim" a victim's account by linking the victim's provider id to themselves | The link flow's orphan-detection refuses (409 already_linked_elsewhere) when the target id is already aliased elsewhere. The orphan-conflict path requires the victim to be inactive for 5 minutes (§1.3) before merge is even offered. The merge endpoint itself is JWT-gated (the attacker can't merge without being signed in as the canonical they want to merge INTO). |
| User has linked GitLab, then their GitLab OAuth app gets revoked upstream → next sign-in via GitLab fails | They sign in with GitHub. The alias row is still there; the next GitLab link attempt (after they re-create the OAuth app) succeeds because we hash on numeric id, not on the OAuth grant. |
| Two phones racing to first-sign-up of the same provider id | The fcntl lock serializes writes. One wins, the other reads the same canonical, mints a JWT for the same user. No conflict. T-LE-S5 covers this. |
| The upstream OpenHands `DefaultUserAuth.get_user_id()` somewhere returns the auth-provider id instead of the canonical | Out-of-scope to fix upstream; out-of-scope to monkey-patch. T-LE-S0 recon confirms the existing override returns `sub` verbatim. If recon finds an upstream path that uses anything else, T-LE-S20 will fail and we file a question. |
| The merge endpoint is called while the orphan is still actively running a Ralph loop | 409 orphan_recently_active (§1.3). The 5-minute window covers all reasonable scenarios; longer-running loops would need to be stopped first by the orphan device. |
| The `auth_provider` claim leaks into a per-user path somewhere | T-LE-S20 specifically tests this. The recon T-LE-S0 also greps the codebase for any code reading `auth_provider` from the JWT. |
| User links GitLab while signed in as GitHub-primary, then UNLINKS GitHub | Refuse per §1.3 (Scenario E). The canonical stays `github:<id>` even if the GitHub provider is unlinked — canonical is forever. UI clarifies this: "Your account is identified as github:42229769 internally; signing in with GitLab still works." |

---

## §10 — Implementation order (Ralph: this is the chunk-plan)

If a task hangs the iter, sub-chunk it per the T-B2 STEP{1..4} pattern from `POCKETHANDS_AGENT_PROVISIONING_PLAN.md` lessons:

- Recon (T-LE-S0) is read-only and should never hang.
- Storage (Phase 1) is small + isolated.
- Sign-in path (Phase 2) is the biggest behavioural change but each task is small (1 endpoint or 1 test per commit).
- Link path + merge (Phases 3–4) is the riskiest. T-LE-S20 (isolation gate) is a hard gate — if it goes red, halt + question.
- Phases 5–6 (DELETE/whoami + Flutter) are mechanical.
- Phases 7–8 (polish + closing) follow the NAV_OVERHAUL pattern.

Expected iter count: ~50 tasks × 1 commit each ≈ 50 iters. At 4-5 min per iter, ~4 hours total. Should fit comfortably in a single overnight run.






