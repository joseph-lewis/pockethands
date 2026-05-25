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
