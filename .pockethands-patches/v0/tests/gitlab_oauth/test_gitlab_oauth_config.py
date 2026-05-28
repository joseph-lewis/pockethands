"""Unit tests for ``openhands.server.auth.gitlab_oauth_config`` (T-GL-S13).

PRD §1.5 + §2.5 turn the four ``GITLAB_OAUTH_*`` env vars into the
gate that decides whether the router serves the OAuth dance or the 503
``gitlab_oauth_not_configured`` degrade path. These tests pin the
contract that gate depends on:

1. **All four env vars populated** ⇒ ``is_configured() == True`` and
   every accessor returns the configured value.
2. **Missing CLIENT_ID** ⇒ ``is_configured() == False`` (per-credential
   variants for completeness, since any one missing breaks the dance).
3. **Whitespace-only CLIENT_SECRET** ⇒ ``is_configured() == False``.
   A blank EnvironmentFile line ("KEY= ") must not satisfy the gate —
   the router would otherwise 302 to GitLab and immediately get
   rejected with ``invalid_client``.
4. **``base_url()`` default** is the public gitlab.com origin.
5. **Fresh reads** — every accessor re-reads ``os.environ``, so a
   ``systemctl restart`` after a secret rotation takes effect without
   needing a fresh import (PRD §0.1 deploy ergonomics).
6. **Trailing slash on ``POCKETHANDS_GITLAB_BASE_URL``** is stripped so
   the ``*_url()`` helpers can safely concatenate ``/oauth/authorize``
   etc.

Tests use ``monkeypatch.setenv`` / ``delenv`` directly (no shared
fixture from ``conftest.py``). The ``gitlab_oauth_env`` fixture exists
for integration tests that need the routers wired up — the config
module is leaf code and benefits from setting each env var inline so a
reader can see exactly which knob each assertion exercises.
"""
from __future__ import annotations

import pytest

from openhands.server.auth import gitlab_oauth_config
from openhands.server.auth.gitlab_oauth_config import (
    DEFAULT_BASE_URL,
    ENV_BASE_URL,
    ENV_CLIENT_ID,
    ENV_CLIENT_SECRET,
    ENV_REDIRECT_URI,
    authorize_url,
    base_url,
    client_id,
    client_secret,
    is_configured,
    redirect_uri,
    token_url,
    userinfo_url,
)

#: Non-secret test placeholders. Obviously synthetic so a grep across
#: the repo for the real deploy credentials never matches this file.
TEST_CLIENT_ID = 'test-client-id-fixture'
TEST_CLIENT_SECRET = 'test-client-secret-fixture'
TEST_REDIRECT_URI = 'https://oh.test.invalid/auth/gitlab/link/callback'

#: All four GitLab OAuth env vars handled by this module. Centralised
#: so the "unset everything" guard at the top of each test stays in
#: sync with the module's surface — adding a new env var to the module
#: will require updating this tuple, which the test author will see.
ALL_ENV_VARS = (
    ENV_CLIENT_ID,
    ENV_CLIENT_SECRET,
    ENV_REDIRECT_URI,
    ENV_BASE_URL,
)


@pytest.fixture
def clean_env(monkeypatch: pytest.MonkeyPatch) -> pytest.MonkeyPatch:
    """Strip every GitLab OAuth env var so each test starts unconfigured.

    Without this, a developer who happens to have ``GITLAB_OAUTH_*``
    exported in their shell would see the "missing" tests pass for the
    wrong reason (they'd fail to set the var, but the inherited value
    would still keep ``is_configured()`` true). ``delenv`` with
    ``raising=False`` is a no-op when the var was absent anyway, so
    this fixture is safe to compose with any test.
    """
    for name in ALL_ENV_VARS:
        monkeypatch.delenv(name, raising=False)
    return monkeypatch


# ─── The PRD-mandated four cases (T-GL-S13 acceptance) ───────────────────


def test_all_env_vars_set_is_configured(clean_env: pytest.MonkeyPatch) -> None:
    """All four GitLab OAuth env vars populated ⇒ ``is_configured`` True.

    The router (T-GL-S6) reads ``is_configured()`` on every link/start
    + link/callback request to decide between the OAuth dance and the
    503 degrade path. This is the happy-path side of that gate.
    """
    clean_env.setenv(ENV_CLIENT_ID, TEST_CLIENT_ID)
    clean_env.setenv(ENV_CLIENT_SECRET, TEST_CLIENT_SECRET)
    clean_env.setenv(ENV_REDIRECT_URI, TEST_REDIRECT_URI)
    clean_env.setenv(ENV_BASE_URL, 'https://gitlab.com')

    assert is_configured() is True


def test_missing_client_id_is_not_configured(
    clean_env: pytest.MonkeyPatch,
) -> None:
    """``GITLAB_OAUTH_CLIENT_ID`` absent ⇒ ``is_configured`` False.

    The other two credentials are populated to prove the gate fails on
    CLIENT_ID specifically — not on a transitive effect of all three
    being unset.
    """
    clean_env.setenv(ENV_CLIENT_SECRET, TEST_CLIENT_SECRET)
    clean_env.setenv(ENV_REDIRECT_URI, TEST_REDIRECT_URI)

    assert is_configured() is False


def test_whitespace_only_client_secret_is_not_configured(
    clean_env: pytest.MonkeyPatch,
) -> None:
    """A ``CLIENT_SECRET`` of pure whitespace must not satisfy the gate.

    PRD §2.5 + the module docstring guard against the "blank
    ``EnvironmentFile`` line" failure mode — ``GITLAB_OAUTH_CLIENT_SECRET= ``
    in the systemd drop-in would otherwise be a non-None empty-ish
    string and the router would 302 to GitLab with a blank secret in
    the POST body to ``/oauth/token``, getting ``invalid_client`` back.
    """
    clean_env.setenv(ENV_CLIENT_ID, TEST_CLIENT_ID)
    clean_env.setenv(ENV_CLIENT_SECRET, '   \t  ')
    clean_env.setenv(ENV_REDIRECT_URI, TEST_REDIRECT_URI)

    assert is_configured() is False
    assert client_secret() is None


def test_base_url_default_is_gitlab_com(clean_env: pytest.MonkeyPatch) -> None:
    """``POCKETHANDS_GITLAB_BASE_URL`` unset ⇒ ``base_url()`` returns
    the public ``https://gitlab.com`` origin (the module's
    ``DEFAULT_BASE_URL`` constant)."""
    # No env vars set at all (clean_env stripped them).
    assert base_url() == 'https://gitlab.com'
    assert base_url() == DEFAULT_BASE_URL


# ─── Per-credential ``is_configured`` symmetry ───────────────────────────


def test_missing_client_secret_is_not_configured(
    clean_env: pytest.MonkeyPatch,
) -> None:
    clean_env.setenv(ENV_CLIENT_ID, TEST_CLIENT_ID)
    clean_env.setenv(ENV_REDIRECT_URI, TEST_REDIRECT_URI)

    assert is_configured() is False


def test_missing_redirect_uri_is_not_configured(
    clean_env: pytest.MonkeyPatch,
) -> None:
    clean_env.setenv(ENV_CLIENT_ID, TEST_CLIENT_ID)
    clean_env.setenv(ENV_CLIENT_SECRET, TEST_CLIENT_SECRET)

    assert is_configured() is False


def test_all_env_vars_unset_is_not_configured(
    clean_env: pytest.MonkeyPatch,
) -> None:
    """The pure-degrade case — no env vars at all.

    This is the state a fresh dev box (or a CI runner without the
    OAuth credentials wired up) sees. PRD §1.5 requires the server to
    boot cleanly here; ``is_configured`` returning ``False`` is what
    lets the router 503 instead of crashing.
    """
    assert is_configured() is False
    assert client_id() is None
    assert client_secret() is None
    assert redirect_uri() is None


def test_base_url_alone_does_not_satisfy_is_configured(
    clean_env: pytest.MonkeyPatch,
) -> None:
    """``POCKETHANDS_GITLAB_BASE_URL`` is NOT a credential (PRD §0).

    Setting only the base URL must not trick the gate into reporting
    configured. The router would then 302 to a self-hosted gitlab
    origin with no client id/secret/redirect_uri — guaranteed failure.
    """
    clean_env.setenv(ENV_BASE_URL, 'https://gitlab.example.invalid')

    assert is_configured() is False


# ─── Whitespace-only symmetry across the three credential vars ───────────


def test_whitespace_only_client_id_is_not_configured(
    clean_env: pytest.MonkeyPatch,
) -> None:
    clean_env.setenv(ENV_CLIENT_ID, '\n  \t')
    clean_env.setenv(ENV_CLIENT_SECRET, TEST_CLIENT_SECRET)
    clean_env.setenv(ENV_REDIRECT_URI, TEST_REDIRECT_URI)

    assert is_configured() is False
    assert client_id() is None


def test_whitespace_only_redirect_uri_is_not_configured(
    clean_env: pytest.MonkeyPatch,
) -> None:
    clean_env.setenv(ENV_CLIENT_ID, TEST_CLIENT_ID)
    clean_env.setenv(ENV_CLIENT_SECRET, TEST_CLIENT_SECRET)
    clean_env.setenv(ENV_REDIRECT_URI, '    ')

    assert is_configured() is False
    assert redirect_uri() is None


def test_empty_string_credentials_are_not_configured(
    clean_env: pytest.MonkeyPatch,
) -> None:
    """A zero-length env var must behave identically to whitespace-only.

    ``EnvironmentFile=`` lines with no value after the ``=`` deliver an
    empty string, NOT an unset var. The module must coerce that to the
    same unconfigured state.
    """
    clean_env.setenv(ENV_CLIENT_ID, '')
    clean_env.setenv(ENV_CLIENT_SECRET, '')
    clean_env.setenv(ENV_REDIRECT_URI, '')

    assert is_configured() is False
    assert client_id() is None
    assert client_secret() is None
    assert redirect_uri() is None


# ─── Accessor return values when configured ──────────────────────────────


def test_accessors_return_configured_values(
    clean_env: pytest.MonkeyPatch,
) -> None:
    """When the env vars are set, each accessor echoes the raw value.

    Pinning this stops a future refactor from quietly returning
    ``.lower()`` / hashed / decorated forms — the router uses the
    accessor return values VERBATIM in the OAuth POST body and the
    GitLab authorise redirect.
    """
    clean_env.setenv(ENV_CLIENT_ID, TEST_CLIENT_ID)
    clean_env.setenv(ENV_CLIENT_SECRET, TEST_CLIENT_SECRET)
    clean_env.setenv(ENV_REDIRECT_URI, TEST_REDIRECT_URI)

    assert client_id() == TEST_CLIENT_ID
    assert client_secret() == TEST_CLIENT_SECRET
    assert redirect_uri() == TEST_REDIRECT_URI


def test_accessors_strip_surrounding_whitespace(
    clean_env: pytest.MonkeyPatch,
) -> None:
    """Padding around an env value must not survive into the OAuth POST.

    GitLab compares ``client_id`` byte-for-byte; a stray newline at
    the end of the EnvironmentFile line would otherwise produce
    ``invalid_client`` at runtime with no actionable error message.
    """
    clean_env.setenv(ENV_CLIENT_ID, f'  {TEST_CLIENT_ID}\n')
    clean_env.setenv(ENV_CLIENT_SECRET, f'\t{TEST_CLIENT_SECRET}  ')
    clean_env.setenv(ENV_REDIRECT_URI, f' {TEST_REDIRECT_URI} ')

    assert client_id() == TEST_CLIENT_ID
    assert client_secret() == TEST_CLIENT_SECRET
    assert redirect_uri() == TEST_REDIRECT_URI
    assert is_configured() is True


# ─── base_url() behaviour ────────────────────────────────────────────────


def test_base_url_returns_configured_value(
    clean_env: pytest.MonkeyPatch,
) -> None:
    clean_env.setenv(ENV_BASE_URL, 'https://gitlab.example.invalid')

    assert base_url() == 'https://gitlab.example.invalid'


def test_base_url_strips_trailing_slash(
    clean_env: pytest.MonkeyPatch,
) -> None:
    """A trailing slash on the env value would double-slash the
    ``*_url()`` helpers' output (``https://.../`` + ``/oauth/authorize``)."""
    clean_env.setenv(ENV_BASE_URL, 'https://gitlab.example.invalid/')

    assert base_url() == 'https://gitlab.example.invalid'


def test_base_url_strips_multiple_trailing_slashes(
    clean_env: pytest.MonkeyPatch,
) -> None:
    clean_env.setenv(ENV_BASE_URL, 'https://gitlab.example.invalid////')

    assert base_url() == 'https://gitlab.example.invalid'


def test_base_url_whitespace_only_falls_back_to_default(
    clean_env: pytest.MonkeyPatch,
) -> None:
    """A blank env value must hit the default — same rule as the
    credential accessors."""
    clean_env.setenv(ENV_BASE_URL, '   ')

    assert base_url() == DEFAULT_BASE_URL


def test_default_base_url_constant_is_gitlab_com() -> None:
    """The module's ``DEFAULT_BASE_URL`` constant is part of the
    contract (it's referenced by the runbook in T-GL-D1)."""
    assert DEFAULT_BASE_URL == 'https://gitlab.com'


# ─── Composite URL helpers ───────────────────────────────────────────────


def test_authorize_url_uses_default_base_url(
    clean_env: pytest.MonkeyPatch,
) -> None:
    assert authorize_url() == 'https://gitlab.com/oauth/authorize'


def test_token_url_uses_default_base_url(
    clean_env: pytest.MonkeyPatch,
) -> None:
    assert token_url() == 'https://gitlab.com/oauth/token'


def test_userinfo_url_uses_default_base_url(
    clean_env: pytest.MonkeyPatch,
) -> None:
    assert userinfo_url() == 'https://gitlab.com/api/v4/user'


def test_authorize_url_follows_configured_base_url(
    clean_env: pytest.MonkeyPatch,
) -> None:
    clean_env.setenv(ENV_BASE_URL, 'https://gitlab.example.invalid/')

    assert authorize_url() == (
        'https://gitlab.example.invalid/oauth/authorize'
    )
    assert token_url() == 'https://gitlab.example.invalid/oauth/token'
    assert userinfo_url() == (
        'https://gitlab.example.invalid/api/v4/user'
    )


def test_composite_urls_safe_when_credentials_unset(
    clean_env: pytest.MonkeyPatch,
) -> None:
    """``*_url()`` helpers consult only ``base_url()``.

    They must never raise (or return ``None``) just because the
    credentials are absent — the router calls them to log the GitLab
    origin even on the 503 path.
    """
    assert authorize_url() == 'https://gitlab.com/oauth/authorize'
    assert token_url() == 'https://gitlab.com/oauth/token'
    assert userinfo_url() == 'https://gitlab.com/api/v4/user'


# ─── Fresh-read semantics (rotation without re-import) ───────────────────


def test_accessors_reflect_env_changes_without_reimport(
    clean_env: pytest.MonkeyPatch,
) -> None:
    """A mid-process env mutation must be visible on the very next call.

    The module docstring promises this so an operator who rotates
    ``GITLAB_OAUTH_CLIENT_SECRET`` and ``systemctl restart``s the
    container (which is a re-exec, but the test stand-in is just a
    setenv) gets the new value without needing fresh imports.
    """
    clean_env.setenv(ENV_CLIENT_ID, TEST_CLIENT_ID)
    clean_env.setenv(ENV_CLIENT_SECRET, 'first-secret')
    clean_env.setenv(ENV_REDIRECT_URI, TEST_REDIRECT_URI)
    assert client_secret() == 'first-secret'
    assert is_configured() is True

    clean_env.setenv(ENV_CLIENT_SECRET, 'second-secret')
    assert client_secret() == 'second-secret'
    assert is_configured() is True

    clean_env.delenv(ENV_CLIENT_SECRET)
    assert client_secret() is None
    assert is_configured() is False


def test_base_url_reflects_env_changes_without_reimport(
    clean_env: pytest.MonkeyPatch,
) -> None:
    """The base URL fresh-reads too (used by self-hosted-GitLab future)."""
    assert base_url() == DEFAULT_BASE_URL

    clean_env.setenv(ENV_BASE_URL, 'https://first.example.invalid')
    assert base_url() == 'https://first.example.invalid'
    assert authorize_url() == 'https://first.example.invalid/oauth/authorize'

    clean_env.setenv(ENV_BASE_URL, 'https://second.example.invalid')
    assert base_url() == 'https://second.example.invalid'

    clean_env.delenv(ENV_BASE_URL)
    assert base_url() == DEFAULT_BASE_URL


# ─── Module constant identity (drift guard) ──────────────────────────────


def test_env_var_name_constants_match_documented_names() -> None:
    """The four constants ARE the wire contract with the deploy.

    Renaming them would silently break every drop-in
    EnvironmentFile in the wild. Lock them down so a refactor that
    "tidies up" the names trips this test.
    """
    assert ENV_CLIENT_ID == 'GITLAB_OAUTH_CLIENT_ID'
    assert ENV_CLIENT_SECRET == 'GITLAB_OAUTH_CLIENT_SECRET'
    assert ENV_REDIRECT_URI == 'GITLAB_OAUTH_REDIRECT_URI'
    assert ENV_BASE_URL == 'POCKETHANDS_GITLAB_BASE_URL'


def test_module_exposes_public_callables() -> None:
    """Documented public API surface — guards against accidental
    removal during refactor."""
    for name in (
        'is_configured',
        'client_id',
        'client_secret',
        'redirect_uri',
        'base_url',
        'authorize_url',
        'token_url',
        'userinfo_url',
    ):
        assert callable(getattr(gitlab_oauth_config, name)), name
