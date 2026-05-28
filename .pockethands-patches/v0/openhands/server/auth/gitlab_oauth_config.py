"""GitLab OAuth configuration — env-var reader for the link/start + link/callback flow.

T-GL-S3 / PRD §2.5. Reads four env vars (registered by Joseph in §0.1 +
shipped onto the WSL host via a systemd `EnvironmentFile` drop-in):

    GITLAB_OAUTH_CLIENT_ID        — public OAuth application id
    GITLAB_OAUTH_CLIENT_SECRET    — application secret (NEVER logged)
    GITLAB_OAUTH_REDIRECT_URI     — full URL to the link/callback route
    POCKETHANDS_GITLAB_BASE_URL   — gitlab origin, default https://gitlab.com

All four are read fresh from `os.environ` on every accessor call so a
deploy can rotate the secret (re-`scp` + `systemctl restart`) without
needing a fresh import. The router (T-GL-S6) calls `is_configured()` on
each request to decide between 302→gitlab.com (configured) and the 503
`gitlab_oauth_not_configured` degrade path (PRD §1.5 + §2.5).

Non-empty + non-whitespace is the only validation. The PRD requires the
server to boot cleanly when these vars are unset — accessor functions
return `None` for missing values and `is_configured()` returns False, so
the router can short-circuit before construction. The `*_url()` helpers
only consult `base_url()` (always present, defaulted) so they never raise
even when the OAuth credentials are unset.
"""
from __future__ import annotations

import os

#: Default GitLab origin. Stub for future self-hosted support (PRD §0
#: "Out of scope: self-hosted GitLab"). NOT used in v1 logic except as
#: the base for the three OAuth URLs below.
DEFAULT_BASE_URL = 'https://gitlab.com'

#: Env-var names. Kept as module constants so the test suite (T-GL-S13)
#: can monkeypatch them by name without string-literal drift.
ENV_CLIENT_ID = 'GITLAB_OAUTH_CLIENT_ID'
ENV_CLIENT_SECRET = 'GITLAB_OAUTH_CLIENT_SECRET'
ENV_REDIRECT_URI = 'GITLAB_OAUTH_REDIRECT_URI'
ENV_BASE_URL = 'POCKETHANDS_GITLAB_BASE_URL'


def _read_nonempty(name: str) -> str | None:
    """Return the env-var value if present and non-whitespace, else None.

    Whitespace-only values are treated as unset — guards against a
    blank `EnvironmentFile` line accidentally satisfying `is_configured`.
    """
    raw = os.environ.get(name)
    if raw is None:
        return None
    stripped = raw.strip()
    return stripped or None


def client_id() -> str | None:
    """Return the GitLab OAuth application's client id, or None if unset."""
    return _read_nonempty(ENV_CLIENT_ID)


def client_secret() -> str | None:
    """Return the GitLab OAuth application's client secret, or None if unset.

    NEVER logged. The router (T-GL-S6) only uses this value as the
    `client_secret` field in the POST body to `/oauth/token`.
    """
    return _read_nonempty(ENV_CLIENT_SECRET)


def redirect_uri() -> str | None:
    """Return the configured callback URL, or None if unset.

    Must match the value Joseph registered in the GitLab application
    settings EXACTLY (PRD §2.5). A trailing-slash mismatch causes GitLab
    to refuse the authorise call with `invalid_redirect_uri`.
    """
    return _read_nonempty(ENV_REDIRECT_URI)


def base_url() -> str:
    """Return the GitLab origin URL, defaulting to https://gitlab.com.

    Any trailing slash on the env value is stripped so the `*_url()`
    helpers can safely concatenate `/oauth/authorize` etc.
    """
    configured = _read_nonempty(ENV_BASE_URL)
    if configured is None:
        return DEFAULT_BASE_URL
    return configured.rstrip('/')


def authorize_url() -> str:
    """Return the GitLab OAuth `/oauth/authorize` endpoint URL."""
    return f'{base_url()}/oauth/authorize'


def token_url() -> str:
    """Return the GitLab OAuth `/oauth/token` endpoint URL."""
    return f'{base_url()}/oauth/token'


def userinfo_url() -> str:
    """Return the GitLab `/api/v4/user` endpoint URL.

    Called by the callback (T-GL-S6) after token exchange to fetch the
    GitLab numeric id + username that get persisted into
    `provider_tokens.json[gitlab]`.
    """
    return f'{base_url()}/api/v4/user'


def is_configured() -> bool:
    """Return True iff all three OAuth-credential env vars are populated.

    `POCKETHANDS_GITLAB_BASE_URL` is NOT required (defaults to
    gitlab.com), so it does not gate configuration. The router uses
    this gate to decide between the OAuth dance and the 503 degrade
    path (PRD §1.5).
    """
    return (
        client_id() is not None
        and client_secret() is not None
        and redirect_uri() is not None
    )
