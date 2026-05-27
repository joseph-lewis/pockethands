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

