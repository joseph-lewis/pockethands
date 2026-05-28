# PocketHands — Server-Side Auth Overlay

Patches that live here are applied by the WSL rebuild flow (see `POCKETHANDS_DEPLOY_RUNBOOK.md` §2.5) on top of upstream OpenHands. This directory currently houses:

- `permissions.py` — Ralph allow-list (T-RP-J10, prior PRD).
- *Pending in the GitLab-OAuth PRD* — `gitlab_oauth_config.py`, `state_cookie.py`, `provider_token_store.py`, `gitlab_oauth.py`, `linked_providers.py`.

The rest of this file is the **T-GL-S1 recon record**: the upstream provider-token JSON shape that `provider_token_store.py` (T-GL-S5) and `gitlab_oauth.py` (T-GL-S6) must conform to. **Do not change this section without re-doing T-GL-S1.**

---

## §A — Provider-token JSON schema (T-GL-S1 recon)

**Confirmed against upstream `OpenHands/OpenHands@main`** (recon date 2026-05-25; commits at HEAD on `main`). Sources read:

- `openhands/app_server/integrations/provider.py` — `ProviderToken` Pydantic model.
- `openhands/app_server/integrations/service_types.py` — `ProviderType` enum (canonical key strings).
- `openhands/app_server/secrets/secrets_models.py` — `Secrets` model + `provider_tokens` field serializer.
- `openhands/app_server/secrets/file_secrets_store.py` — file-backed `Secrets` persistence.
- `openhands/app_server/integrations/gitlab/gitlab_service.py` — `GitLabService.__init__` accepts `external_auth_token: SecretStr | None`, `token: SecretStr | None`, `user_id`, `base_domain`.

### A.1 — The `ProviderToken` Pydantic model

```python
# openhands/app_server/integrations/provider.py
class ProviderToken(BaseModel):
    token: SecretStr | None = Field(default=None)
    user_id: str | None    = Field(default=None)
    host: str | None       = Field(default=None)

    model_config = ConfigDict(
        frozen=True,
        validate_assignment=True,
    )
```

Three fields, all `Optional`. `model_config` does **not** set `extra=`, so Pydantic's default applies: `extra='ignore'`. **Implication:** writing additional keys per provider entry (e.g. `refresh_token`, `username`, `linked_at`) is safe — upstream silently drops them at `ProviderToken.from_value()` time. PocketHands stores them alongside as link-flow metadata; only `token` / `user_id` / `host` round-trip through upstream.

### A.2 — The `ProviderType` enum (canonical key strings)

```python
# openhands/app_server/integrations/service_types.py
class ProviderType(Enum):
    GITHUB                 = 'github'
    GITLAB                 = 'gitlab'
    BITBUCKET              = 'bitbucket'
    BITBUCKET_DATA_CENTER  = 'bitbucket_data_center'
    FORGEJO                = 'forgejo'
    AZURE_DEVOPS           = 'azure_devops'
    ENTERPRISE_SSO         = 'enterprise_sso'
```

Per-provider keys in `provider_tokens.json` MUST be the lowercase `.value` strings shown above. The GitLab-OAuth PRD writes `"gitlab"` (matches `ProviderType.GITLAB.value`). The pre-existing GitHub OAuth callback writes `"github"`.

### A.3 — The `Secrets` serializer (canonical per-provider shape)

`Secrets.provider_tokens_serializer` (in `openhands/app_server/secrets/secrets_models.py`) emits each provider entry as **exactly** these three keys:

```json
{
  "token":   "<string | null>",
  "host":    "<string | null>",
  "user_id": "<string | null>"
}
```

Round-trip is symmetric: `Secrets.convert_dict_to_mappingproxy` (`model_validator(mode='before')`) calls `ProviderToken.from_value(value)`, which silently drops any extra keys (per A.1).

### A.4 — On-disk layout in PocketHands' downstream namespace

**Path:** `~/.openhands/users/<user_id>/provider_tokens.json` (per PRD §0.2, pre-Ralph WSL recon).
- `<user_id>` is the JWT `sub`, sanitised by the regex `^[a-z]+:[0-9]+$` (T-GL-S5). For the v1 deployment that means `github:<numeric-id>`.
- The path is constructed **server-side** from the authenticated user_id; never from client input (AGENTS.md rule 3, PRD §2.3).
- The file is written under `fcntl.flock(LOCK_EX)` (T-GL-S5) to keep concurrent writes from clobbering keys.

**File JSON layout (what PocketHands writes / reads):** top-level keys are provider names, values are the per-provider dict from A.3 + PocketHands metadata fields:

```json
{
  "github": {
    "token":   "ghp_xxx",
    "user_id": "42229769",
    "host":    "github.com"
  },
  "gitlab": {
    "token":         "glpat-xxx",
    "user_id":       "1234567",
    "host":          "gitlab.com",
    "refresh_token": "rt-xxx",
    "username":      "joe-lewis-gitlab",
    "linked_at":     "2026-05-25T19:00:00Z"
  }
}
```

Per A.1 the three Pydantic-known keys (`token`, `user_id`, `host`) are consumed by upstream `ProviderToken`; the three extras (`refresh_token`, `username`, `linked_at`) are PocketHands metadata and are dropped on `ProviderToken.from_value()` — they do **not** leak into upstream services or appear in any `Secrets.model_dump()` output.

### A.5 — Wrapper vs. bare-providers file: open verification

Upstream `FileSecretsStore.load()` reads a JSON document shaped `{"provider_tokens": {...}, "custom_secrets": {...}}` (the `Secrets` model). That file is named `secrets.json` by default in upstream `file_store` conventions.

PocketHands' downstream `provider_tokens.json` (PRD §2.2 write recipe) deliberately writes the **bare providers dict** (A.4) — *not* the wrapped `Secrets` shape. The two files coexist:
- `secrets.json` (if present) is upstream's general settings/secrets store.
- `provider_tokens.json` (this PRD's surface) is a focused, file-locked store dedicated to the per-provider OAuth tokens that the link/unlink flow mutates.

This split lets the link/unlink writers stay tiny (no need to round-trip the full `Secrets` model) while still producing entries that upstream `ProviderToken.from_value()` can consume verbatim (the per-provider value shape is identical).

**Verification gate:** T-GL-S12 (`test_upstream_gitlab_service_reads_token.py`) constructs a `GitLabService` against a fixture `provider_tokens.json` written in the A.4 shape and asserts the outgoing GitLab API request carries the expected auth header. If that test fails, the bare-providers assumption is wrong — re-run T-GL-S1 with live WSL inspection (`ssh ... wsl ... cat ~/.openhands/users/github:42229769/provider_tokens.json` and `python -c "from openhands... import FileSecretsStore"`) and update this section before continuing.

### A.6 — Auth-header behaviour (GitLab side)

The PRD's T-GL-S12 expects upstream `GitLabService` to send either `PRIVATE-TOKEN: <token>` or `Authorization: Bearer <token>` for a GitLab.com OAuth access token. The constructor signature confirmed in recon is:

```python
def __init__(
    self,
    user_id: str | None = None,
    external_auth_id: str | None = None,
    external_auth_token: SecretStr | None = None,
    token: SecretStr | None = None,
    external_token_manager: bool = False,
    base_domain: str | None = None,
) -> None: ...
```

For an OAuth-issued GitLab token the conventional header is `Authorization: Bearer`; for a PAT it's `PRIVATE-TOKEN`. Either is acceptable as long as T-GL-S12's mocked GitLab endpoint sees one of them with the token value from `provider_tokens.json[gitlab].token`.

---

## §B — Operator notes (T-GL-S8)

Operator-facing recipe for enabling, smoke-testing and unlinking the GitLab link surface. The dev runbook at `docs/POCKETHANDS_GITLAB_OAUTH_RUNBOOK.md` (T-GL-D1) covers the WSL rebuild flow; this section is the local-to-the-overlay quick-reference.

### B.1 — Required env vars + OAuth-app registration

The overlay reads four env vars (defaults shown):

| Var | Required | Default | Where it comes from |
|---|---|---|---|
| `GITLAB_OAUTH_CLIENT_ID`     | yes | — | GitLab application id (non-sensitive, but treat the secret as paired with it) |
| `GITLAB_OAUTH_CLIENT_SECRET` | yes | — | GitLab application secret (NEVER log, NEVER commit) |
| `GITLAB_OAUTH_REDIRECT_URI`  | yes | — | Full callback URL, e.g. `https://oh.jeltechsolutions.com/auth/gitlab/link/callback` — must match the value registered in the GitLab application EXACTLY (trailing-slash mismatch → `invalid_redirect_uri`) |
| `POCKETHANDS_GITLAB_BASE_URL`| no  | `https://gitlab.com` | Stub for future self-hosted GitLab; leave unset for v1 |

If any of the three required vars are unset, the server boots cleanly and the link endpoints return 503 `{"error":"gitlab_oauth_not_configured"}` (PRD §1.5). `GET /api/v1/auth/linked-providers` still returns 200 with the GitHub row (T-GL-S21).

Register the application at <https://gitlab.com/-/user_settings/applications> with redirect URI matching `GITLAB_OAUTH_REDIRECT_URI` and scopes `read_user read_api read_repository write_repository`. The on-host env-file location for the current deployment is documented in PRD §0.1.

### B.2 — Smoke-test the link flow with curl

Replace `<SERVER>` with the API origin (e.g. `https://oh.jeltechsolutions.com`) and `<JWT>` with a valid GitHub-minted Bearer JWT (extract from the Flutter app's secure storage, or mint locally with `OPENHANDS_JWT_SECRET`).

```sh
# 1. Kick off the link dance. The 302 Location is the gitlab.com authorize URL.
curl -i -c /tmp/gl_link_jar -H "Authorization: Bearer <JWT>" \
  "<SERVER>/auth/gitlab/link/start?redirect=oh://auth/linked"
# Expect: HTTP/1.1 302; Location: https://gitlab.com/oauth/authorize?...
#         Set-Cookie: gl_link_state=...; HttpOnly; Secure; SameSite=Lax
# The browser then completes the dance and GitLab redirects back to
# GITLAB_OAUTH_REDIRECT_URI?code=...&state=... — the callback writes the token
# and 302s the browser at oh://auth/linked?provider=gitlab&link=ok&username=<u>.

# 2. Confirm the token landed under your user's namespace.
curl -s -H "Authorization: Bearer <JWT>" "<SERVER>/api/v1/auth/linked-providers" | jq .
# Expect: {"providers":[{"kind":"github",...},{"kind":"gitlab","username":"<u>",...}]}
```

The `?jwt=<JWT>` query-param fallback is accepted **only** on `/auth/gitlab/link/start` (it lets `flutter_web_auth_2` carry auth across the browser hop). Every other endpoint requires `Authorization: Bearer` and returns 401 to `?jwt=` (T-GL-S14).

### B.3 — Unlink a user's GitLab account

```sh
curl -i -X DELETE -H "Authorization: Bearer <JWT>" \
  "<SERVER>/api/v1/auth/linked-providers/gitlab"
# Expect: HTTP/1.1 204 (idempotent — repeat calls also return 204; T-GL-S19).
```

DELETE removes only the `gitlab` key from the caller's `~/.openhands/users/<user_id>/provider_tokens.json`; the `github` key is preserved verbatim (PRD §2.3 isolation invariant; T-GL-S11 + T-GL-S20). If `curl` is unavailable on the host, an operator may edit `provider_tokens.json` by hand under `fcntl.flock` — preferred only as a break-glass.

### B.4 — Known limitations (v1)

1. **No refresh-token dance.** The OAuth response's `refresh_token` is stored alongside the access token (README §A.4) but is **never used** in v1. GitLab.com access tokens default to a 2-hour TTL — when the upstream `GitLabService` next returns 401 (PRD §1.5), the Flutter app surfaces a "GitLab link expired — tap to re-link" banner and the user re-runs the link flow. A future PRD introduces the proactive refresh dance.
2. **gitlab.com only.** Self-hosted GitLab is explicitly out of scope (PRD §0); `POCKETHANDS_GITLAB_BASE_URL` is a stub plumbed through the URL helpers but not exercised in v1.
3. **No GitLab-as-primary login.** GitLab is an *attachment* on the existing `github:<id>` primary identity; there is no `gitlab:<id>` user namespace (PRD §5 rule 3). A user must first sign in via GitHub OAuth before they can link GitLab.
4. **Tokens are server-side only.** The link surface never returns the access or refresh tokens to clients — `GET /api/v1/auth/linked-providers` returns metadata only (kind/username/linked_at; PRD §1.2).

> **Superseded by the Login-With-Either PRD (§C below).** Limitation 3 (no GitLab-as-primary login) is REMOVED by `identity_aliases.py` + `/auth/gitlab/login`: GitLab is now a first-class primary login surface and a user may sign up with EITHER provider, then link the other and sign in with either next time. The other three limitations still hold.

---

## §C — Login-With-Either identity aliasing (PRD `POCKETHANDS_AUTH_LOGIN_WITH_EITHER`)

This section documents the identity-alias subsystem added by the *Login With Either (GitHub OR GitLab, with Identity Aliasing)* PRD. Modules added/modified:

- `identity_aliases.py` — **NEW.** Owns the global `identity_aliases.json` table (§C.1) and the `resolve_canonical()` mint-time lookup (§C.2).
- `gitlab_oauth.py` — adds `/auth/gitlab/login` + `/auth/gitlab/login/callback` (GitLab as a primary sign-in surface, not just a link attachment).
- `github_oauth_user_auth.py` — `_mint_jwt` now takes the resolved `canonical_user_id` + `auth_provider*` claims (§C.2).
- `github_link.py` — **NEW.** Symmetric `/auth/github/link/start` + `/auth/github/link/callback` so a GitLab-primary user can link GitHub.
- `linked_providers.py` — adds `GET /api/v1/auth/whoami`, `POST /api/v1/auth/linked-providers/merge`, `DELETE /api/v1/auth/linked-providers/github`, and the `merge_audit.jsonl` writer (§C.3).

### C.1 — `identity_aliases.json` shape + write protocol

**Path:** `<openhands-root>/identity_aliases.json` — a GLOBAL, single-file table that is a **sibling** of the per-user `users/` tree, deliberately NOT under any per-user dir (PRD §2.4). It rides the same `OPENHANDS_USERS_DIR` override that `provider_token_store._users_root()` honours (resolved as `_users_root().parent / "identity_aliases.json"`), so it lands on the persisted `/.openhands` volume rather than an ephemeral container home.

**Wire format:**

```json
{
  "version": 1,
  "aliases": {
    "gitlab:7891011": {
      "canonical": "github:42229769",
      "linked_at": "2026-05-27T22:30:00Z",
      "linked_via_jwt_iat": 1779876543
    }
  },
  "last_modified": "2026-05-27T22:30:00Z"
}
```

Each `aliases` entry maps an **authenticated (non-canonical)** `<provider>:<numeric-id>` (the dict KEY) to the `canonical` user id the JWT `sub` carries. `linked_at` is the ISO-8601 UTC link time; `linked_via_jwt_iat` is the `iat` of the JWT in effect when the link was written (audit breadcrumb).

**Invariants (enforced in `IdentityAliasStore`):**
- **Keys are NEVER canonical identities themselves.** Self-aliases are implicit — `link()` raises `ValueError` if `provider_id == canonical`. Storing `github:1 → github:1` would invite the circular-alias bug.
- **A given key maps to EXACTLY ONE canonical.** Re-linking after unlink is allowed: `unlink()` deletes the row, a later `link()` writes a fresh one.
- **A canonical with zero alias rows is valid** — that user simply hasn't linked a second provider yet (`all_for_canonical()` returns `[]`, not an error).

**Write protocol** (`IdentityAliasStore._save`, PRD §2.4):
1. Open the file and hold `fcntl.flock(LOCK_EX)` across the ENTIRE read → mutate → backup → write critical section.
2. Snapshot the pre-write bytes to `identity_aliases.json.bak.<unix-ns>` (chmod `0o600`), then prune to the newest **10** backups.
3. Write the new document **in place** (`seek(0) + ftruncate(0) + write + fsync`). It deliberately does **NOT** use `tmp + rename`: an atomic rename replaces the inode and silently voids the `flock` held on the original fd, so two concurrent linkers would lose a row (the AC-14 / `test_identity_alias_concurrent.py` failure). Keeping the lock on the persistent inode + writing in place is what serialises racing writers cleanly.

**Reads** take `fcntl.flock(LOCK_SH)` (concurrent lookups don't block each other). The file is read on every sign-in callback (cheap; <100 KB even at 10K users; non-cached in v1).

**Corruption is a HARD error, never a silent empty.** Invalid JSON, a non-object root, a non-object `aliases`, or an entry missing its `canonical` field raises `IdentityAliasCorruptedError` → the OAuth callbacks translate it to **HTTP 503** `{"error": "identity_table_unavailable"}`. NEVER fall through to "treat the auth-provider id as canonical" — that is the silent-merge landmine (PRD §1.3). Recovery is operator-side from a `identity_aliases.json.bak.<ts>` snapshot.

### C.2 — The canonical + `auth_provider` JWT model

The single rule that makes "sign in with either provider, land in the same account" work without touching any downstream path-construction code:

> **The JWT `sub` claim ALWAYS carries the CANONICAL user id**, never the provider the user authenticated with for this session.

Both OAuth login callbacks (`/auth/github/login/callback` and `/auth/gitlab/login/callback`) resolve the canonical id **before** minting:

```python
candidate_user_id = f"{provider}:{numeric_id}"          # e.g. "gitlab:7891011"
canonical_user_id = identity_aliases.resolve_canonical(candidate_user_id)
# → returns the aliased canonical if a row exists, else candidate itself
jwt = _mint_jwt(
    canonical_user_id,                                   # → "sub" (verbatim)
    login=login,
    auth_provider=provider,                              # informational only
    auth_provider_id=candidate_user_id,                  # informational only
)
```

The minted payload:

```json
{
  "sub":              "github:42229769",        // CANONICAL — never changes after first sign-up
  "auth_provider":    "gitlab",                 // provider used THIS session (informational)
  "auth_provider_id": "gitlab:7891011",         // (provider:id) used THIS session (informational)
  "login":            "joseph-lewis-on-gitlab", // login handle from this session's provider
  "iat":              1779876543,
  "exp":              1782468543
}
```

- **`sub` (canonical)** is the ONLY value used for path construction (`~/.openhands/users/<get_user_id()>/...`). `get_user_id()` returns `sub` verbatim — no per-path code changed. A canonical id is always `github:<digits>` OR `gitlab:<digits>` (the two primary providers this PRD ships).
- **`auth_provider` / `auth_provider_id`** record the provider used this session. They are surfaced in `GET /api/v1/auth/whoami` so the Flutter app can show "Signed in via GitLab", but are **NEVER** read by `get_user_id()`, never used for authorization, and never used to construct a per-user path. Adding any path that reads `auth_provider*` is a P0 isolation bug (caught by the §C.4 isolation gate).
- **Canonical is forever.** Even after a merge, or after the user unlinks the provider their canonical id names, `sub` stays the original canonical. The alias table makes the *other* provider resolve to that same canonical.

**Failure modes** (PRD §1.3):
- Corrupt/unparseable alias table → **503** (`identity_table_unavailable`).
- Alias points to a canonical whose `~/.openhands/users/<canonical>/` folder no longer exists (dangling) → **500** (`identity_alias_dangling`). Does NOT auto-recover by signing the user up fresh under the auth-provider id (that would let an attacker who knows the alias shape force into a new account).

### C.3 — The merge audit log (`merge_audit.jsonl`)

**Path:** `<openhands-root>/merge_audit.jsonl` — global, a sibling of `identity_aliases.json` (same `OPENHANDS_USERS_DIR` override).

Every account merge (`POST /api/v1/auth/linked-providers/merge`, either strategy) appends ONE JSON line. The writer (`linked_providers._write_merge_audit`):
- is **append-only**, `fcntl.flock(LOCK_EX)`-serialised, `fsync`'d, file mode `0o600`;
- is **never read back by the running code** — pure audit trail, so there is no parse path to break and a corrupt prior line cannot wedge a future write;
- **swallows + logs write failures** — losing an audit breadcrumb must NOT fail a merge that has already mutated the user's data on disk.

Record schema (a `migrate_into_current` merge folds the per-item migration counts in; an `abandon_orphan` merge has only the core fields):

```json
{"ts":"2026-05-27T22:45:00Z","canonical":"github:42229769","orphan":"gitlab:7891011","strategy":"migrate_into_current","initiated_by_jwt_iat":1779876543,"orphan_archived_to":"gitlab:7891011.merged-1779876600/","chats_migrated":3,"chats_collided":0,"profiles_collided":["openai-gpt-5"],"settings_keys_merged":["agent_settings.model"],"settings_keys_kept_canonical":["llm_api_keys"]}
```

`initiated_by_jwt_iat` is a best-effort read of the (already cryptographically verified) caller JWT's `iat` — informational only, `null` if unreadable. The orphan user dir is renamed (never deleted) to `<orphan>.orphan-<ts>/` (abandon) or `<orphan>.merged-<ts>/` (migrate) and recorded in `orphan_archived_to`.

### C.4 — Isolation invariants (AGENTS.md rule 3 / AC-11 / `test_isolation_aliases.py`)

The alias table is the highest-risk module in the auth overlay: a bug here is a cross-user data leak. The `test_isolation_aliases.py` gate (T-LE-S20) asserts all five of the following, with two users A (canonical `github:1`) and B (canonical `gitlab:2`) and alias row `github:3 → gitlab:2` (B has GitHub linked):

1. User A's JWT MUST NEVER resolve to canonical `gitlab:2`.
2. User A's JWT MUST NEVER be able to read/write `~/.openhands/users/gitlab:2/`.
3. User A's JWT MUST NEVER be able to write/delete an alias row that maps anything to `gitlab:2`.
4. A crafted state cookie / mutated alias row MUST NOT let user A "claim" `gitlab:2` as their canonical.
5. The alias-table read path (`resolve_canonical` / `lookup`) MUST NOT be reachable without a valid JWT — the lookup helper is **internal**, never exposed as an HTTP surface.

Supporting invariants baked into the implementation:
- **Path construction uses `sub` (canonical) only** — never `auth_provider*` (§C.2).
- **Identity matching is by numeric provider id only** — NEVER by OAuth `email` (email is not a stable identity and is a known account-takeover vector).
- **Corrupt → 503, dangling → 500** — both hard errors, never a silent fallback to canonical = auth-provider-id (§C.1, §C.2).
- The isolation gate runs FIRST in the test gate from Phase 4 onward; a red here is an auto-halt (PRD §8 DoD item 10).
