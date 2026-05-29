"""GET /api/v1/auth/linked-providers tests (T-GL-S19, half 1).

PRD §1.2 + tracker T-GL-S19 specify the GET endpoint's contract:

* With a valid JWT for user A and **no** gitlab token on disk → the
  response surfaces exactly one row: ``{kind: github, username: <login
  from jwt>}``. The "github is always present" invariant comes straight
  from the PRD: the JWT itself proves the GitHub linkage, so listing
  must never hide it.
* When a gitlab block exists in ``provider_tokens.json`` for the same
  user → a second row ``{kind: gitlab, username: <stored>}`` is appended.
  The ``<stored>`` value is whatever the callback persisted (T-GL-S6),
  not anything derivable from the JWT alone.
* The response NEVER includes the access / refresh tokens. Wire shape
  is the metadata-only ``{kind, username, linked_at}`` triple — leaking
  the token through this endpoint would defeat the whole reason it
  exists (PRD §1.2: "NEVER returns the actual tokens").

Auth-surface specifics inherited from T-GL-S14 (the linked-providers
endpoints scope JWT-via-query strictly to ``link/start``):

* No JWT → 401.
* Invalid JWT → 401.
* ``?jwt=`` query is NOT honoured on GET.

Isolation invariant (AGENTS.md rule 3 / T-GL-S20):

* User A's GET sees only user A's gitlab block, never user B's.

The plumbing mirrors ``test_link_start_requires_jwt.py``: the same
header-decoding fake ``get_user_auth`` is monkeypatched onto the
``linked_providers`` module so a real JWT round-trips through the
production ``_require_user_id`` helper. ``gitlab_oauth_env`` is NOT
required here because GET must return 200 regardless of whether the
GitLab OAuth env vars are configured (PRD §1.5 / T-GL-S21).
"""
from __future__ import annotations

from typing import Optional

import pytest

pytest.importorskip('fastapi')
pytest.importorskip('jwt')

import jwt as pyjwt  # noqa: E402
from fastapi import FastAPI, HTTPException, status  # noqa: E402
from fastapi.testclient import TestClient  # noqa: E402

from openhands.server.auth import linked_providers, provider_token_store  # noqa: E402


#: Two distinct user ids, matching what ``temp_openhands_home`` seeds.
#: Redeclared locally because ``tests/gitlab_oauth/`` is not a package
#: (mirrors the sibling test-files' convention).
USER_ID_A = 'github:111'
USER_ID_B = 'github:222'

#: The "<login from jwt>" the tracker refers to: ``_username_from_user_id``
#: extracts the tail after the colon in the JWT ``sub``. For ``github:111``
#: that is the string ``'111'``. The GitHub entry's username falls back to
#: this when the on-disk file has no ``github`` block carrying a richer
#: ``username`` field.
USER_A_FALLBACK_USERNAME = '111'


# ─── Fakes / helpers ─────────────────────────────────────────────────────


class _FakeUserAuth:
    """Minimal stand-in for ``UserAuth`` (only ``get_user_id`` is used)."""

    def __init__(self, user_id: Optional[str]) -> None:
        self._uid = user_id

    async def get_user_id(self) -> Optional[str]:
        return self._uid


def _decoding_fake_get_user_auth(secret: str):
    """Build a fake ``get_user_auth`` that decodes Bearer JWTs via PyJWT.

    The fake exclusively reads the ``Authorization`` header and verifies
    the signature with the shared test secret. It does NOT inspect
    ``?jwt=`` query parameters — the linked-providers endpoints must
    short-circuit to 401 on a missing header before the fake even runs,
    so honouring the query here would silently hide a real regression
    in ``_require_user_id``.
    """

    async def _fake(request):  # noqa: ANN001 - matches upstream signature
        auth = request.headers.get('authorization')
        if not auth or not auth.lower().startswith('bearer '):
            raise HTTPException(
                status_code=status.HTTP_401_UNAUTHORIZED,
                detail='Missing or malformed Authorization header',
            )
        token = auth[len('bearer '):].strip()
        try:
            payload = pyjwt.decode(token, secret, algorithms=['HS256'])
        except pyjwt.PyJWTError as exc:
            raise HTTPException(
                status_code=status.HTTP_401_UNAUTHORIZED,
                detail='Invalid token',
            ) from exc
        sub = payload.get('sub')
        if not isinstance(sub, str) or not sub:
            raise HTTPException(
                status_code=status.HTTP_401_UNAUTHORIZED,
                detail='Missing sub claim',
            )
        return _FakeUserAuth(sub)

    return _fake


def _build_client(
    monkeypatch: pytest.MonkeyPatch, secret: str
) -> TestClient:
    """Mount the linked-providers router on a fresh ``FastAPI`` app."""
    monkeypatch.setattr(
        linked_providers, 'get_user_auth', _decoding_fake_get_user_auth(secret)
    )
    app = FastAPI()
    app.include_router(linked_providers.linked_providers_router)
    return TestClient(app)


def _gitlab_payload(username: str, user_id: str = '777') -> dict:
    """Build a realistic ``provider_tokens.json[gitlab]`` block.

    Matches the shape ``gitlab_oauth.link_callback`` writes (T-GL-S6 /
    T-GL-S16): token, refresh_token, user_id, username, host,
    linked_at. Tests use ``token`` / ``refresh_token`` to assert they
    are NEVER returned in the GET response.
    """
    return {
        'token': f'glab-token-for-{username}',
        'refresh_token': f'glab-refresh-for-{username}',
        'user_id': user_id,
        'username': username,
        'host': 'gitlab.com',
        'linked_at': '2026-05-25T00:00:00Z',
    }


# ─── 1. Auth-surface negative cases ──────────────────────────────────────


def test_get_no_jwt_returns_401(
    monkeypatch: pytest.MonkeyPatch,
    temp_openhands_home,
    jwt_secret: str,
) -> None:
    """No ``Authorization`` header → 401 before any file read."""
    client = _build_client(monkeypatch, jwt_secret)

    resp = client.get('/api/v1/auth/linked-providers')

    assert resp.status_code == 401


def test_get_invalid_jwt_returns_401(
    monkeypatch: pytest.MonkeyPatch,
    temp_openhands_home,
    jwt_secret: str,
) -> None:
    """Garbage Bearer JWT → 401 (PyJWT signature-verification rejects)."""
    client = _build_client(monkeypatch, jwt_secret)

    resp = client.get(
        '/api/v1/auth/linked-providers',
        headers={'Authorization': 'Bearer not-a-real-jwt'},
    )

    assert resp.status_code == 401


def test_get_query_jwt_rejected(
    monkeypatch: pytest.MonkeyPatch,
    temp_openhands_home,
    jwt_secret: str,
    jwt_user_a: str,
) -> None:
    """``?jwt=`` is scoped to ``link/start``; GET must require the header.

    T-GL-S14 negative assertion expanded to GET as well: every endpoint
    except ``link/start`` rejects the query-param JWT fallback. The
    ``_require_user_id`` helper short-circuits on missing
    ``Authorization`` BEFORE the upstream auth chain runs.
    """
    client = _build_client(monkeypatch, jwt_secret)

    resp = client.get(
        '/api/v1/auth/linked-providers',
        params={'jwt': jwt_user_a},
    )

    assert resp.status_code == 401


# ─── 2. Happy path: github-only ──────────────────────────────────────────


def test_get_returns_github_only_when_no_gitlab_token(
    monkeypatch: pytest.MonkeyPatch,
    temp_openhands_home,
    jwt_secret: str,
    jwt_user_a: str,
) -> None:
    """No on-disk gitlab block → response carries just the github row.

    The tracker shorthand ``[{kind: github, username: <login from jwt>}]``
    maps to: exactly one ``providers`` entry, ``kind == 'github'``,
    ``username`` derived from the JWT ``sub`` (the tail after the colon),
    and no gitlab row present at all.
    """
    client = _build_client(monkeypatch, jwt_secret)

    resp = client.get(
        '/api/v1/auth/linked-providers',
        headers={'Authorization': f'Bearer {jwt_user_a}'},
    )

    assert resp.status_code == 200
    body = resp.json()
    assert isinstance(body, dict)
    providers = body['providers']
    assert isinstance(providers, list)
    assert len(providers) == 1
    github_entry = providers[0]
    assert github_entry['kind'] == 'github'
    assert github_entry['username'] == USER_A_FALLBACK_USERNAME
    # No gitlab row when no gitlab token is on disk.
    kinds = [p['kind'] for p in providers]
    assert 'gitlab' not in kinds


def test_get_returns_github_only_when_user_dir_missing(
    monkeypatch: pytest.MonkeyPatch,
    tmp_path,
    jwt_secret: str,
    jwt_user_a: str,
) -> None:
    """A brand-new user (no ``~/.openhands/users/<id>/`` dir yet) → github-only.

    ``provider_token_store.read`` returns ``{}`` for a missing file
    (T-GL-S5 contract), so the GET handler still surfaces the github
    row via the JWT-derived fallback. Without this assertion, a
    deployment that GETs before any provider has ever been linked
    could regress to a 404 / 500.
    """
    home = tmp_path / 'home'
    home.mkdir()
    monkeypatch.setenv('HOME', str(home))
    monkeypatch.setenv(
        'OPENHANDS_JWT_SECRET',
        'ralph-test-jwt-secret-not-a-real-deploy-secret',
    )
    client = _build_client(monkeypatch, jwt_secret)

    resp = client.get(
        '/api/v1/auth/linked-providers',
        headers={'Authorization': f'Bearer {jwt_user_a}'},
    )

    assert resp.status_code == 200
    providers = resp.json()['providers']
    assert len(providers) == 1
    assert providers[0]['kind'] == 'github'
    assert providers[0]['username'] == USER_A_FALLBACK_USERNAME


# ─── 3. Happy path: gitlab linked ────────────────────────────────────────


def test_get_adds_gitlab_row_when_token_present(
    monkeypatch: pytest.MonkeyPatch,
    temp_openhands_home,
    jwt_secret: str,
    jwt_user_a: str,
) -> None:
    """Gitlab block on disk → response carries both rows in [github, gitlab] order.

    Asserts both the presence of the gitlab row AND the relative order
    (github first, gitlab second) — the wire shape PRD §1.2 documents.
    The gitlab username is the STORED value (e.g. ``octocat-gl``), not
    a JWT-derived fallback — proves the callback's metadata propagates.
    """
    provider_token_store.set_provider_token(
        USER_ID_A, 'gitlab', _gitlab_payload('octocat-gl')
    )
    client = _build_client(monkeypatch, jwt_secret)

    resp = client.get(
        '/api/v1/auth/linked-providers',
        headers={'Authorization': f'Bearer {jwt_user_a}'},
    )

    assert resp.status_code == 200
    providers = resp.json()['providers']
    assert len(providers) == 2
    assert providers[0]['kind'] == 'github'
    assert providers[1]['kind'] == 'gitlab'
    assert providers[1]['username'] == 'octocat-gl'


def test_get_gitlab_row_surfaces_linked_at(
    monkeypatch: pytest.MonkeyPatch,
    temp_openhands_home,
    jwt_secret: str,
    jwt_user_a: str,
) -> None:
    """The gitlab row's ``linked_at`` is the stored ISO-8601 string.

    The Flutter Linked-Providers screen renders "Linked <relative time>"
    from this field (T-GL-F5). Regressing it to ``null`` would silently
    break the UX without any backend-test failure — pin it here.
    """
    provider_token_store.set_provider_token(
        USER_ID_A, 'gitlab', _gitlab_payload('octocat-gl')
    )
    client = _build_client(monkeypatch, jwt_secret)

    resp = client.get(
        '/api/v1/auth/linked-providers',
        headers={'Authorization': f'Bearer {jwt_user_a}'},
    )

    gitlab_entry = next(
        p for p in resp.json()['providers'] if p['kind'] == 'gitlab'
    )
    assert gitlab_entry['linked_at'] == '2026-05-25T00:00:00Z'


# ─── 4. Security: tokens NEVER returned ──────────────────────────────────


def test_get_never_returns_access_or_refresh_token(
    monkeypatch: pytest.MonkeyPatch,
    temp_openhands_home,
    jwt_secret: str,
    jwt_user_a: str,
) -> None:
    """The wire shape MUST exclude ``token`` and ``refresh_token`` fields.

    PRD §1.2 explicitly says "NEVER returns the actual tokens". A bug
    that turned this into a Bearer-token-leak vector would be a P0
    incident — assert by walking the entire response body for the
    fixture-known token strings AND for the ``token`` / ``refresh_token``
    keys themselves.
    """
    provider_token_store.set_provider_token(
        USER_ID_A, 'gitlab', _gitlab_payload('octocat-gl')
    )
    client = _build_client(monkeypatch, jwt_secret)

    resp = client.get(
        '/api/v1/auth/linked-providers',
        headers={'Authorization': f'Bearer {jwt_user_a}'},
    )

    body_text = resp.text
    assert 'glab-token-for-octocat-gl' not in body_text
    assert 'glab-refresh-for-octocat-gl' not in body_text
    # No row should carry a ``token`` / ``refresh_token`` key either.
    for entry in resp.json()['providers']:
        assert 'token' not in entry
        assert 'refresh_token' not in entry


# ─── 5. Per-user isolation (AGENTS.md rule 3) ────────────────────────────


def test_get_isolated_from_other_users(
    monkeypatch: pytest.MonkeyPatch,
    temp_openhands_home,
    jwt_secret: str,
    jwt_user_a: str,
    jwt_user_b: str,
) -> None:
    """User A's GET surfaces ONLY user A's gitlab block, never user B's.

    Seeds user B with a recognisable gitlab username, GETs as user A,
    confirms user B's username appears nowhere in the response body.
    Locks in the per-user-isolation invariant at the API surface — a
    regression here would be a cross-account-data-leak P0.
    """
    provider_token_store.set_provider_token(
        USER_ID_B, 'gitlab', _gitlab_payload('user-b-secret-username')
    )
    client = _build_client(monkeypatch, jwt_secret)

    resp = client.get(
        '/api/v1/auth/linked-providers',
        headers={'Authorization': f'Bearer {jwt_user_a}'},
    )

    assert resp.status_code == 200
    body_text = resp.text
    assert 'user-b-secret-username' not in body_text
    providers = resp.json()['providers']
    assert len(providers) == 1
    assert providers[0]['kind'] == 'github'


def test_get_two_users_see_their_own_gitlab(
    monkeypatch: pytest.MonkeyPatch,
    temp_openhands_home,
    jwt_secret: str,
    jwt_user_a: str,
    jwt_user_b: str,
) -> None:
    """A and B each linked → each user's GET sees its OWN username only.

    Stronger than the isolation test: confirms NEITHER side accidentally
    sees both. A buggy implementation that scanned all user dirs would
    surface both rows for whichever user GET'd first.
    """
    provider_token_store.set_provider_token(
        USER_ID_A, 'gitlab', _gitlab_payload('username-a')
    )
    provider_token_store.set_provider_token(
        USER_ID_B, 'gitlab', _gitlab_payload('username-b')
    )
    client = _build_client(monkeypatch, jwt_secret)

    resp_a = client.get(
        '/api/v1/auth/linked-providers',
        headers={'Authorization': f'Bearer {jwt_user_a}'},
    )
    resp_b = client.get(
        '/api/v1/auth/linked-providers',
        headers={'Authorization': f'Bearer {jwt_user_b}'},
    )

    a_gitlab = next(
        p for p in resp_a.json()['providers'] if p['kind'] == 'gitlab'
    )
    b_gitlab = next(
        p for p in resp_b.json()['providers'] if p['kind'] == 'gitlab'
    )
    assert a_gitlab['username'] == 'username-a'
    assert b_gitlab['username'] == 'username-b'
    # And neither response should mention the OTHER user's username.
    assert 'username-b' not in resp_a.text
    assert 'username-a' not in resp_b.text


# ─── 6. PRD §1.5 / T-GL-S21 preview: GET works while OAuth is unconfigured ─


# ─── 7. T-3a: GitHub row resolves the login handle, not the numeric id ────


def _mint_jwt_with_login(
    sub: str, login: str, secret: str, ttl_seconds: int = 3600
) -> str:
    """Mint an HS256 JWT carrying BOTH ``sub`` and a ``login`` claim.

    The conftest ``jwt_user_a`` fixture omits ``login`` (it predates T-3a), so
    the T-3a tests mint their own token with the GitHub handle the sign-in
    callback (``github_oauth_user_auth._mint_jwt``) writes into the real JWT.
    """
    import time

    payload = {
        'sub': sub,
        'login': login,
        'iat': int(time.time()),
        'exp': int(time.time()) + ttl_seconds,
    }
    encoded = pyjwt.encode(payload, secret, algorithm='HS256')
    if isinstance(encoded, bytes):
        encoded = encoded.decode('ascii')
    return encoded


def test_get_github_username_uses_jwt_login_not_numeric_id(
    monkeypatch: pytest.MonkeyPatch,
    temp_openhands_home,
    jwt_secret: str,
) -> None:
    """GitHub-primary user, no on-disk github block → username is the LOGIN.

    The reported bug: the Linked-Providers screen showed the numeric JWT-``sub``
    id ("111") instead of the GitHub handle. A GitHub-primary login mints a JWT
    with ``login=<handle>`` but writes no ``provider_tokens.json[github]`` block,
    so the username must come from the JWT ``login`` claim — never the numeric
    ``sub`` tail. Asserts the row carries the handle AND the digits do not leak.
    """
    token = _mint_jwt_with_login('github:111', 'joseph-lewis', jwt_secret)
    client = _build_client(monkeypatch, jwt_secret)

    resp = client.get(
        '/api/v1/auth/linked-providers',
        headers={'Authorization': f'Bearer {token}'},
    )

    assert resp.status_code == 200
    providers = resp.json()['providers']
    assert len(providers) == 1
    github_entry = providers[0]
    assert github_entry['kind'] == 'github'
    assert github_entry['username'] == 'joseph-lewis'
    assert not github_entry['username'].isdigit()


def test_get_github_username_falls_back_to_id_when_no_login_claim(
    monkeypatch: pytest.MonkeyPatch,
    temp_openhands_home,
    jwt_secret: str,
    jwt_user_a: str,
) -> None:
    """No ``login`` claim (legacy JWT) → the numeric-tail fallback still holds.

    Pins backward-compatibility: a token minted before the ``login`` claim
    existed must keep resolving to the ``sub`` tail rather than raising or
    dropping the github row. Guards the T-3a change from regressing the
    no-claim path the older GET tests exercise.
    """
    client = _build_client(monkeypatch, jwt_secret)

    resp = client.get(
        '/api/v1/auth/linked-providers',
        headers={'Authorization': f'Bearer {jwt_user_a}'},
    )

    assert resp.status_code == 200
    providers = resp.json()['providers']
    assert len(providers) == 1
    assert providers[0]['kind'] == 'github'
    assert providers[0]['username'] == USER_A_FALLBACK_USERNAME


def test_get_stored_github_username_beats_jwt_login(
    monkeypatch: pytest.MonkeyPatch,
    temp_openhands_home,
    jwt_secret: str,
) -> None:
    """A stored ``provider_tokens.json[github].username`` wins over the claim.

    The LINK callback persists the GitHub login into the github token block;
    that explicit metadata takes precedence over the (also-correct) JWT claim,
    matching the documented resolution order. Both are the same handle in
    practice — this pins the precedence so the source of truth is unambiguous.
    """
    provider_token_store.set_provider_token(
        USER_ID_A,
        'github',
        {
            'token': 'gh-token',
            'user_id': '111',
            'host': 'github.com',
            'username': 'stored-handle',
            'linked_at': '2026-05-26T00:00:00Z',
        },
    )
    token = _mint_jwt_with_login('github:111', 'claim-handle', jwt_secret)
    client = _build_client(monkeypatch, jwt_secret)

    resp = client.get(
        '/api/v1/auth/linked-providers',
        headers={'Authorization': f'Bearer {token}'},
    )

    assert resp.status_code == 200
    github_entry = resp.json()['providers'][0]
    assert github_entry['kind'] == 'github'
    assert github_entry['username'] == 'stored-handle'
    assert github_entry['linked_at'] == '2026-05-26T00:00:00Z'


def test_get_returns_200_even_without_gitlab_oauth_env(
    monkeypatch: pytest.MonkeyPatch,
    temp_openhands_home,
    jwt_secret: str,
    jwt_user_a: str,
) -> None:
    """No ``GITLAB_OAUTH_*`` env vars → GET still returns 200 + github row.

    PRD §1.5 + T-GL-S21 require the listing surface to work even when
    linking is disabled (otherwise the Flutter settings screen breaks
    on a fresh deploy that hasn't yet been configured). Pinned here so
    a future "gate everything on is_configured()" refactor regresses
    loudly.
    """
    for key in (
        'GITLAB_OAUTH_CLIENT_ID',
        'GITLAB_OAUTH_CLIENT_SECRET',
        'GITLAB_OAUTH_REDIRECT_URI',
        'POCKETHANDS_GITLAB_BASE_URL',
    ):
        monkeypatch.delenv(key, raising=False)
    client = _build_client(monkeypatch, jwt_secret)

    resp = client.get(
        '/api/v1/auth/linked-providers',
        headers={'Authorization': f'Bearer {jwt_user_a}'},
    )

    assert resp.status_code == 200
    providers = resp.json()['providers']
    assert len(providers) == 1
    assert providers[0]['kind'] == 'github'
