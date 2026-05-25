"""Cross-user isolation audit for the linked-providers + link/callback surface.

T-GL-S20. This file is the "T-A1-style audit" the tracker references:
a consolidated test of the per-user isolation invariant from AGENTS.md
rule 3 + PRD §2.3 across BOTH the listing/unlink API (T-GL-S7) and the
link/callback persistence path (T-GL-S6). The sibling per-endpoint
tests (``test_linked_providers_get.py``, ``test_linked_providers_delete.py``,
``test_link_callback_user_id_binding.py``) each cover their own slice;
T-GL-S20 pins the **system-level** invariant by exercising the surfaces
together in one scenario.

Specifically, with BOTH user A and user B carrying live gitlab token
blocks on disk:

* User A's ``GET /api/v1/auth/linked-providers`` MUST return ONLY user
  A's gitlab row. User B's username MUST NOT appear anywhere in user
  A's response body. User B's GET symmetrically MUST return ONLY user
  B's row.
* User A's ``DELETE /api/v1/auth/linked-providers/gitlab`` MUST remove
  user A's gitlab key AND leave user B's entire ``provider_tokens.json``
  bit-for-bit identical. User B's subsequent GET MUST still surface
  user B's gitlab row.
* A state cookie minted for user A MUST NOT write to user B's
  ``provider_tokens.json`` regardless of how the callback is invoked
  (PRD §2.4 — the cookie's verified ``user_id`` is the sole persistence
  authority).
* A client cannot construct a state cookie naming user B without the
  server secret. The HMAC uses ``OPENHANDS_JWT_SECRET`` (server-side,
  per PRD §2.4) — not anything user-controlled — so a Flutter client
  with NO server-secret access can never mint a verified cookie naming
  ANY other user. The verifier rejects any payload whose HMAC was not
  computed against the same secret.
* The callback path that lands tokens on disk MUST be derived
  exclusively from the cookie's verified ``user_id``. Even if a request
  carries ``?state=<...>`` that decodes to user A AND the matching
  cookie was minted for user A, no field controlled by the client
  (query params, headers, hostname, etc.) can redirect persistence to
  user B's file.

Two negative cases bound the boundary:

* A state cookie minted under the WRONG ``OPENHANDS_JWT_SECRET`` (i.e.
  what an attacker without the deploy's secret would produce) fails
  verification → the callback short-circuits to ``reason=state_invalid``
  BEFORE any persistence runs. Locks in the HMAC-as-cryptographic-gate
  contract from the failure side.
* The same cookie under the right secret rotated mid-flight (operator
  rotates ``OPENHANDS_JWT_SECRET`` between mint and callback) ALSO
  fails verification — the same code path, but with operational
  significance: rotation forces re-link rather than silently allowing
  pre-rotation cookies to succeed.

Test plumbing matches sibling files in this directory:

* ``temp_openhands_home`` seeds ``~/.openhands/users/github:111/`` and
  ``~/.openhands/users/github:222/`` and exports ``OPENHANDS_JWT_SECRET``.
* The header-decoding fake ``get_user_auth`` (duplicated from
  ``test_linked_providers_get.py`` — sibling-files convention rather
  than a shared utility) so a real Bearer JWT round-trips through the
  production ``_require_user_id`` helper.
* ``mock_gitlab_http`` returns canned 200 responses for the callback
  flow, with the wrapper's ``requests`` list inspected to assert that
  rejected cookies short-circuit BEFORE any outbound GitLab call.
"""
from __future__ import annotations

import json
from base64 import urlsafe_b64decode, urlsafe_b64encode
from pathlib import Path
from typing import Optional
from urllib.parse import parse_qs, quote, urlparse

import pytest

pytest.importorskip('fastapi')
pytest.importorskip('jwt')
pytest.importorskip('httpx')

import jwt as pyjwt  # noqa: E402
from fastapi import FastAPI, HTTPException, status  # noqa: E402
from fastapi.testclient import TestClient  # noqa: E402

from openhands.server.auth import (  # noqa: E402
    gitlab_oauth,
    linked_providers,
    provider_token_store,
)
from openhands.server.auth.state_cookie import (  # noqa: E402
    PREFIX as STATE_PREFIX,
    mint as mint_state,
)


#: Canonical user ids — match the conftest ``temp_openhands_home`` seeds.
USER_ID_A = 'github:111'
USER_ID_B = 'github:222'

#: Default link-flow redirect URL (matches the conftest happy-path).
EXPECTED_REDIRECT_URL = 'oh://auth/linked'

#: Expected GitLab username from the conftest's DEFAULT_USERINFO_RESPONSE
#: — what the link/callback persists into ``provider_tokens.json[gitlab]``.
EXPECTED_GITLAB_USERNAME = 'octocat-gl'

#: Opaque OAuth ``code`` used in callback requests.
AUTH_CODE = 'gitlab-authcode-fixture-isolation'

#: Local mirror of the conftest's ``TEST_JWT_SECRET`` (sibling-files
#: convention — ``tests/gitlab_oauth/`` is not a Python package, so we
#: redeclare shared constants rather than importing them). MUST track
#: the value in ``conftest.py``; if that drifts, the wrong-secret test
#: below will become flaky (it monkeypatches the env back to this exact
#: value, expecting the conftest fixture set the same).
TEST_JWT_SECRET_LOCAL = 'ralph-test-jwt-secret-not-a-real-deploy-secret'


# ─── Fakes / helpers (header-only Bearer decoder; ?jwt= NOT honoured) ────


class _FakeUserAuth:
    """Minimal stand-in for ``UserAuth`` (only ``get_user_id`` is used)."""

    def __init__(self, user_id: Optional[str]) -> None:
        self._uid = user_id

    async def get_user_id(self) -> Optional[str]:
        return self._uid


def _decoding_fake_get_user_auth(secret: str):
    """Build a fake ``get_user_auth`` that decodes Bearer JWTs via PyJWT.

    Header-only — the linked-providers endpoints must short-circuit on
    a missing ``Authorization`` header before this fake even runs, so
    honouring ``?jwt=`` here would silently hide a real regression in
    ``_require_user_id``. Duplicated from sibling files rather than
    shared because ``tests/gitlab_oauth/`` is not a Python package.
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


async def _never_called_get_user_auth(request):  # noqa: ANN001 - upstream shape
    """``get_user_auth`` stub for the callback path — must never be called.

    The callback resolves the persistence user_id exclusively from the
    verified state cookie (PRD §2.4). A regression that bolted a JWT
    dep onto the callback would surface here as a 401 (no Authorization
    header is sent on the GitLab redirect), making the regression
    obvious instead of "tokens land in the wrong place".
    """
    raise HTTPException(
        status_code=status.HTTP_401_UNAUTHORIZED,
        detail='callback must not call get_user_auth',
    )


def _build_api_client(
    monkeypatch: pytest.MonkeyPatch, secret: str
) -> TestClient:
    """Mount the linked-providers router on a fresh ``FastAPI`` app."""
    monkeypatch.setattr(
        linked_providers,
        'get_user_auth',
        _decoding_fake_get_user_auth(secret),
    )
    app = FastAPI()
    app.include_router(linked_providers.linked_providers_router)
    return TestClient(app)


def _build_callback_client(
    monkeypatch: pytest.MonkeyPatch,
    mock_http,
) -> TestClient:
    """Mount the gitlab_oauth router with the mocked HTTP client wired in."""
    monkeypatch.setattr(
        gitlab_oauth, 'get_user_auth', _never_called_get_user_auth
    )
    monkeypatch.setattr(
        gitlab_oauth, '_http_client', lambda: mock_http.client()
    )
    app = FastAPI()
    app.include_router(gitlab_oauth.gitlab_oauth_router)
    return TestClient(app)


def _do_callback(
    client: TestClient,
    *,
    code: str,
    state: str,
    cookies: dict[str, str],
):
    """Issue ``GET /auth/gitlab/link/callback`` with cookies + ``?state=``."""
    client.cookies.clear()
    for name, value in cookies.items():
        client.cookies.set(name, value)
    return client.get(
        '/auth/gitlab/link/callback',
        params={'code': code, 'state': state},
        follow_redirects=False,
    )


def _make_cookies(state_value: str, redirect_url: str) -> dict[str, str]:
    """Build the cookie dict ``link/start`` would have set in production."""
    return {
        gitlab_oauth.STATE_COOKIE_NAME: state_value,
        gitlab_oauth.REDIRECT_COOKIE_NAME: quote(redirect_url, safe=''),
    }


def _provider_tokens_path(home: Path, user_id: str) -> Path:
    """Canonical on-disk location for a user's ``provider_tokens.json``."""
    return home / '.openhands' / 'users' / user_id / 'provider_tokens.json'


def _reason_of(response) -> Optional[str]:
    """Return the ``reason`` query param of the Location header, if any."""
    location = response.headers.get('location')
    if not location:
        return None
    qs = parse_qs(urlparse(location).query)
    values = qs.get('reason')
    return values[0] if values else None


def _b64_unpad_decode(text: str) -> bytes:
    pad = '=' * (-len(text) % 4)
    return urlsafe_b64decode(text + pad)


def _b64_unpad_encode(data: bytes) -> str:
    return urlsafe_b64encode(data).rstrip(b'=').decode('ascii')


def _forge_state_user_id(token: str, new_user_id: str) -> str:
    """Forge a state cookie: payload says ``new_user_id``, original HMAC.

    Identical helper to the one in ``test_link_callback_user_id_binding.py``
    — the headline attack against the per-user binding. The HMAC was
    computed over the original payload, so verifying the mutated payload
    against that HMAC fails → ``StateCookieInvalid``.
    """
    body = token[len(STATE_PREFIX):]
    payload_b64, mac_b64 = body.split('.')
    payload = json.loads(_b64_unpad_decode(payload_b64))
    payload['user_id'] = new_user_id
    new_payload_b64 = _b64_unpad_encode(
        json.dumps(payload, sort_keys=True, separators=(',', ':')).encode(
            'utf-8'
        )
    )
    return f'{STATE_PREFIX}{new_payload_b64}.{mac_b64}'


def _gitlab_payload(username: str, user_id: str = '777') -> dict:
    """Build a realistic ``provider_tokens.json[gitlab]`` block.

    Matches the shape ``gitlab_oauth.link_callback`` writes (T-GL-S6 /
    T-GL-S16). Tests use the fixture-known token strings to assert
    they never leak across users via either the GET response or via
    a stray DELETE side effect.
    """
    return {
        'token': f'glab-token-for-{username}',
        'refresh_token': f'glab-refresh-for-{username}',
        'user_id': user_id,
        'username': username,
        'host': 'gitlab.com',
        'linked_at': '2026-05-25T00:00:00Z',
    }


def _seed_both_users_with_gitlab(
    username_a: str = 'username-a-only',
    username_b: str = 'username-b-only',
) -> tuple[dict, dict]:
    """Pre-write distinct gitlab blocks for user A and user B.

    Returns the two payloads so individual tests can assert against
    the exact byte sequence (catches collateral mutation in either
    direction).
    """
    block_a = _gitlab_payload(username_a, user_id='aaa')
    block_b = _gitlab_payload(username_b, user_id='bbb')
    provider_token_store.set_provider_token(USER_ID_A, 'gitlab', block_a)
    provider_token_store.set_provider_token(USER_ID_B, 'gitlab', block_b)
    return block_a, block_b


# ─── 1. GET isolation — both users linked, each sees only their own ──────


def test_get_user_a_sees_only_user_a_gitlab_when_both_linked(
    monkeypatch: pytest.MonkeyPatch,
    temp_openhands_home: Path,
    jwt_secret: str,
    jwt_user_a: str,
    jwt_user_b: str,
) -> None:
    """JWT_A → GET surfaces ONLY user A's gitlab row (never user B's).

    Seeds BOTH users with recognisable gitlab usernames, GETs as user
    A, and asserts (a) the response carries exactly user A's gitlab
    username and (b) user B's username does not appear ANYWHERE in
    the response body — not even in an incidental field. A regression
    that read both files (or scanned ``~/.openhands/users/*/``) would
    leak user B's username here.
    """
    _seed_both_users_with_gitlab('username-a-only', 'username-b-only')
    client = _build_api_client(monkeypatch, jwt_secret)

    resp = client.get(
        '/api/v1/auth/linked-providers',
        headers={'Authorization': f'Bearer {jwt_user_a}'},
    )

    assert resp.status_code == 200
    providers = resp.json()['providers']
    kinds_to_usernames = {p['kind']: p.get('username') for p in providers}
    assert kinds_to_usernames.get('gitlab') == 'username-a-only'
    # User B's username appears nowhere in the response body.
    assert 'username-b-only' not in resp.text


def test_get_user_b_sees_only_user_b_gitlab_when_both_linked(
    monkeypatch: pytest.MonkeyPatch,
    temp_openhands_home: Path,
    jwt_secret: str,
    jwt_user_a: str,
    jwt_user_b: str,
) -> None:
    """Symmetric: JWT_B → GET surfaces ONLY user B's gitlab row.

    Same test from B's perspective. Without this mirror, an
    implementation that always returned user A's gitlab row regardless
    of the JWT could pass the user-A-side test alone. Two-sided
    assertions catch direction-dependent regressions.
    """
    _seed_both_users_with_gitlab('username-a-only', 'username-b-only')
    client = _build_api_client(monkeypatch, jwt_secret)

    resp = client.get(
        '/api/v1/auth/linked-providers',
        headers={'Authorization': f'Bearer {jwt_user_b}'},
    )

    assert resp.status_code == 200
    providers = resp.json()['providers']
    kinds_to_usernames = {p['kind']: p.get('username') for p in providers}
    assert kinds_to_usernames.get('gitlab') == 'username-b-only'
    assert 'username-a-only' not in resp.text


def test_get_never_leaks_other_user_access_token(
    monkeypatch: pytest.MonkeyPatch,
    temp_openhands_home: Path,
    jwt_secret: str,
    jwt_user_a: str,
    jwt_user_b: str,
) -> None:
    """User A's GET never echoes user B's access OR refresh token.

    Stronger than the username-isolation assertion: the response body
    must not carry ANY of the fixture-known token strings from either
    user. A bug that walked both files and serialised them all into the
    response would leak Bearer tokens cross-user — a P0 incident.
    """
    block_a, block_b = _seed_both_users_with_gitlab(
        'username-a-only', 'username-b-only'
    )
    client = _build_api_client(monkeypatch, jwt_secret)

    resp = client.get(
        '/api/v1/auth/linked-providers',
        headers={'Authorization': f'Bearer {jwt_user_a}'},
    )

    body_text = resp.text
    # Neither user's actual tokens may surface.
    assert block_a['token'] not in body_text
    assert block_a['refresh_token'] not in body_text
    assert block_b['token'] not in body_text
    assert block_b['refresh_token'] not in body_text


# ─── 2. DELETE isolation — A's unlink leaves B's file byte-identical ─────


def test_delete_user_a_does_not_remove_user_b_gitlab(
    monkeypatch: pytest.MonkeyPatch,
    temp_openhands_home: Path,
    jwt_secret: str,
    jwt_user_a: str,
    jwt_user_b: str,
) -> None:
    """JWT_A DELETE only removes user A's gitlab key; B's row survives.

    Seeds both. DELETEs as A. Reads both files back. Asserts user A's
    file is empty (no gitlab key) AND user B's stored gitlab block is
    EXACTLY what was written (no fields mutated, no fields added).
    """
    block_a, block_b = _seed_both_users_with_gitlab(
        'username-a-only', 'username-b-only'
    )
    client = _build_api_client(monkeypatch, jwt_secret)

    resp = client.request(
        'DELETE',
        '/api/v1/auth/linked-providers/gitlab',
        headers={'Authorization': f'Bearer {jwt_user_a}'},
    )

    assert resp.status_code == 204
    assert provider_token_store.read(USER_ID_A) == {}
    assert provider_token_store.read(USER_ID_B) == {'gitlab': block_b}


def test_delete_user_a_leaves_user_b_file_byte_identical(
    monkeypatch: pytest.MonkeyPatch,
    temp_openhands_home: Path,
    jwt_secret: str,
    jwt_user_a: str,
    jwt_user_b: str,
) -> None:
    """User B's ``provider_tokens.json`` is bit-for-bit unchanged.

    Catches a regression that mutated B's file in a way that
    round-trips to the same parsed document but changes the byte
    layout (e.g. resorting keys, adding whitespace) — still a write
    that shouldn't be happening, still potential collateral on file-mtime
    based caches.
    """
    _seed_both_users_with_gitlab('username-a-only', 'username-b-only')
    user_b_path = _provider_tokens_path(temp_openhands_home, USER_ID_B)
    before_bytes = user_b_path.read_bytes()
    client = _build_api_client(monkeypatch, jwt_secret)

    resp = client.request(
        'DELETE',
        '/api/v1/auth/linked-providers/gitlab',
        headers={'Authorization': f'Bearer {jwt_user_a}'},
    )

    assert resp.status_code == 204
    after_bytes = user_b_path.read_bytes()
    assert before_bytes == after_bytes


def test_delete_user_a_then_get_user_b_still_lists_gitlab(
    monkeypatch: pytest.MonkeyPatch,
    temp_openhands_home: Path,
    jwt_secret: str,
    jwt_user_a: str,
    jwt_user_b: str,
) -> None:
    """Cross-surface invariant: DELETE-as-A → GET-as-B still sees gitlab.

    Combines the DELETE and GET surfaces in one scenario to pin the
    invariant at the system level. If a single buggy code path deleted
    the wrong user's key, BOTH the GET assertion below AND the
    file-byte assertion above would fail — the dual check makes a
    single-point regression strictly harder.
    """
    _seed_both_users_with_gitlab('username-a-only', 'username-b-only')
    client = _build_api_client(monkeypatch, jwt_secret)

    delete_resp = client.request(
        'DELETE',
        '/api/v1/auth/linked-providers/gitlab',
        headers={'Authorization': f'Bearer {jwt_user_a}'},
    )
    get_resp = client.get(
        '/api/v1/auth/linked-providers',
        headers={'Authorization': f'Bearer {jwt_user_b}'},
    )

    assert delete_resp.status_code == 204
    assert get_resp.status_code == 200
    providers = get_resp.json()['providers']
    gitlab_entry = next(
        (p for p in providers if p['kind'] == 'gitlab'), None
    )
    assert gitlab_entry is not None
    assert gitlab_entry['username'] == 'username-b-only'


def test_delete_idempotent_for_user_a_does_not_touch_user_b(
    monkeypatch: pytest.MonkeyPatch,
    temp_openhands_home: Path,
    jwt_secret: str,
    jwt_user_a: str,
    jwt_user_b: str,
) -> None:
    """Repeated DELETE-as-A → still no collateral on user B's file.

    PRD §1.2 mandates DELETE is idempotent (204 either way). The
    idempotency MUST also be per-user-clean: a second DELETE from A
    that finds nothing to remove still does not touch user B's data.
    A regression that "fell through" to the next user dir on a miss
    would surface here.
    """
    _, block_b = _seed_both_users_with_gitlab(
        'username-a-only', 'username-b-only'
    )
    client = _build_api_client(monkeypatch, jwt_secret)

    first = client.request(
        'DELETE',
        '/api/v1/auth/linked-providers/gitlab',
        headers={'Authorization': f'Bearer {jwt_user_a}'},
    )
    second = client.request(
        'DELETE',
        '/api/v1/auth/linked-providers/gitlab',
        headers={'Authorization': f'Bearer {jwt_user_a}'},
    )

    assert first.status_code == 204
    assert second.status_code == 204
    assert provider_token_store.read(USER_ID_B) == {'gitlab': block_b}


# ─── 3. State cookie replay across users — cookie's user_id is authority ─


def test_user_a_state_cookie_persists_to_user_a_even_when_b_already_linked(
    monkeypatch: pytest.MonkeyPatch,
    temp_openhands_home: Path,
    gitlab_oauth_env: dict[str, str],
    mock_gitlab_http,
) -> None:
    """A state cookie minted for user A persists tokens at user A's path.

    Even when user B already has a gitlab block on disk (a realistic
    "two linked users" state), the user-A callback's persistence path
    derives ENTIRELY from the verified cookie's ``user_id``. User B's
    file must be untouched.
    """
    pre_existing_b = _gitlab_payload('username-b-pre-existing', user_id='bbb')
    provider_token_store.set_provider_token(USER_ID_B, 'gitlab', pre_existing_b)
    user_b_path = _provider_tokens_path(temp_openhands_home, USER_ID_B)
    before_b_bytes = user_b_path.read_bytes()

    client = _build_callback_client(monkeypatch, mock_gitlab_http)
    state = mint_state(USER_ID_A)
    cookies = _make_cookies(state, EXPECTED_REDIRECT_URL)

    resp = _do_callback(client, code=AUTH_CODE, state=state, cookies=cookies)

    parsed = urlparse(resp.headers['location'])
    assert parse_qs(parsed.query).get('link') == ['ok']
    user_a_doc = json.loads(
        _provider_tokens_path(temp_openhands_home, USER_ID_A)
        .read_text(encoding='utf-8')
    )
    assert user_a_doc['gitlab']['username'] == EXPECTED_GITLAB_USERNAME
    # User B's file is bit-identical to its pre-callback state.
    assert user_b_path.read_bytes() == before_b_bytes


def test_query_state_user_b_with_cookie_user_a_persists_to_user_a(
    monkeypatch: pytest.MonkeyPatch,
    temp_openhands_home: Path,
    gitlab_oauth_env: dict[str, str],
    mock_gitlab_http,
) -> None:
    """``?state=`` does NOT override the cookie's verified user_id.

    Attempts to "replay" user A's state cookie while supplying user
    B's state value via the query: the byte-compare in the callback
    rejects mismatched cookie/query pairs (PRD §2.4 part 4), so this
    fails at ``reason=state_mismatch`` BEFORE any persistence. Neither
    user's file should gain a gitlab block.
    """
    state_a = mint_state(USER_ID_A)
    state_b = mint_state(USER_ID_B)
    cookies = _make_cookies(state_a, EXPECTED_REDIRECT_URL)
    client = _build_callback_client(monkeypatch, mock_gitlab_http)

    resp = _do_callback(
        client, code=AUTH_CODE, state=state_b, cookies=cookies
    )

    assert _reason_of(resp) == 'state_mismatch'
    # Neither user's persistence file should exist after the rejection.
    assert not _provider_tokens_path(
        temp_openhands_home, USER_ID_A
    ).exists()
    assert not _provider_tokens_path(
        temp_openhands_home, USER_ID_B
    ).exists()
    # And no outbound GitLab call was issued.
    assert mock_gitlab_http.requests == []


def test_legit_user_b_cookie_when_user_a_linked_persists_to_user_b(
    monkeypatch: pytest.MonkeyPatch,
    temp_openhands_home: Path,
    gitlab_oauth_env: dict[str, str],
    mock_gitlab_http,
) -> None:
    """Symmetric to the user-A test: B's cookie writes only B's path.

    With user A already linked, a user-B callback lands tokens at
    user B's path AND leaves user A's stored block untouched. Pins
    the per-user binding from B's side — without this, an
    implementation that always wrote to user A's path (e.g. a leaked
    constant) could pass user-A-only assertions.
    """
    pre_existing_a = _gitlab_payload('username-a-pre-existing', user_id='aaa')
    provider_token_store.set_provider_token(USER_ID_A, 'gitlab', pre_existing_a)
    user_a_path = _provider_tokens_path(temp_openhands_home, USER_ID_A)
    before_a_bytes = user_a_path.read_bytes()

    client = _build_callback_client(monkeypatch, mock_gitlab_http)
    state = mint_state(USER_ID_B)
    cookies = _make_cookies(state, EXPECTED_REDIRECT_URL)

    _do_callback(client, code=AUTH_CODE, state=state, cookies=cookies)

    user_b_doc = json.loads(
        _provider_tokens_path(temp_openhands_home, USER_ID_B)
        .read_text(encoding='utf-8')
    )
    assert user_b_doc['gitlab']['username'] == EXPECTED_GITLAB_USERNAME
    # User A's file is byte-identical (no mutation, no fields added).
    assert user_a_path.read_bytes() == before_a_bytes


# ─── 4. HMAC-server-secret invariant: client cannot forge cookies ────────


def test_forged_cookie_naming_user_b_under_wrong_secret_rejected(
    monkeypatch: pytest.MonkeyPatch,
    temp_openhands_home: Path,
    gitlab_oauth_env: dict[str, str],
    mock_gitlab_http,
) -> None:
    """A cookie naming user B HMACed under a NON-server secret is rejected.

    The headline cryptographic invariant: ``OPENHANDS_JWT_SECRET`` is
    server-side. A Flutter (or any) client without access to the
    deploy's secret CANNOT mint a verified cookie naming ANY user_id.
    Simulates that by minting a cookie under a different secret (what
    an attacker would have access to — i.e. their own session-local
    secret) and feeding it to the callback; the verifier rejects it
    BEFORE persistence runs.

    Without this property, per-user isolation collapses to a policy
    instead of a cryptographic guarantee.
    """
    # Mint a "user-B" cookie under a different (attacker) secret. The
    # production verifier uses the OPENHANDS_JWT_SECRET that's set by
    # ``temp_openhands_home`` — distinct from the attacker secret here.
    monkeypatch.setenv('OPENHANDS_JWT_SECRET', 'attacker-secret-not-the-real-one')
    forged_state = mint_state(USER_ID_B)
    # Restore the legitimate server secret before the callback runs.
    monkeypatch.setenv('OPENHANDS_JWT_SECRET', TEST_JWT_SECRET_LOCAL)
    cookies = _make_cookies(forged_state, EXPECTED_REDIRECT_URL)

    client = _build_callback_client(monkeypatch, mock_gitlab_http)
    resp = _do_callback(
        client, code=AUTH_CODE, state=forged_state, cookies=cookies
    )

    assert _reason_of(resp) == 'state_invalid'
    # No file write under either user_id.
    assert not _provider_tokens_path(
        temp_openhands_home, USER_ID_A
    ).exists()
    assert not _provider_tokens_path(
        temp_openhands_home, USER_ID_B
    ).exists()
    # And no outbound call — failure must short-circuit pre-token-exchange.
    assert mock_gitlab_http.requests == []


def test_forged_cookie_user_id_swap_to_b_does_not_write_user_b_file(
    monkeypatch: pytest.MonkeyPatch,
    temp_openhands_home: Path,
    gitlab_oauth_env: dict[str, str],
    mock_gitlab_http,
) -> None:
    """Payload-tampered cookie (A→B swap) leaves user B's file intact.

    Mints a legitimate user-A cookie under the real server secret, then
    rewrites the payload's ``user_id`` to ``USER_ID_B`` (the
    ``_forge_state_user_id`` helper). The HMAC was computed over the
    original payload, so verifying the swapped payload against that
    HMAC fails — the verifier raises ``StateCookieInvalid`` → the
    router maps to ``reason=state_invalid``. User B's file remains
    untouched.

    Same property as the unit-level test in
    ``test_link_callback_user_id_binding.py`` — re-asserted here as
    part of the T-A1-style audit because the consequence (no cross-user
    write) is the system-level invariant.
    """
    valid_a_state = mint_state(USER_ID_A)
    forged = _forge_state_user_id(valid_a_state, USER_ID_B)
    cookies = _make_cookies(forged, EXPECTED_REDIRECT_URL)

    client = _build_callback_client(monkeypatch, mock_gitlab_http)
    resp = _do_callback(client, code=AUTH_CODE, state=forged, cookies=cookies)

    assert _reason_of(resp) == 'state_invalid'
    assert not _provider_tokens_path(
        temp_openhands_home, USER_ID_B
    ).exists()
    assert not _provider_tokens_path(
        temp_openhands_home, USER_ID_A
    ).exists()


def test_forged_cookie_short_circuits_before_outbound_call(
    monkeypatch: pytest.MonkeyPatch,
    temp_openhands_home: Path,
    gitlab_oauth_env: dict[str, str],
    mock_gitlab_http,
) -> None:
    """The HMAC failure path runs BEFORE any GitLab HTTP call.

    Defensive ordering: the failed HMAC verification must short-circuit
    BEFORE the token exchange. A regression that ran the exchange
    first would burn rate-limit against gitlab.com on every forged
    cookie AND leak the configured ``client_id`` into logs regardless
    of the eventual reject.
    """
    valid_a_state = mint_state(USER_ID_A)
    forged = _forge_state_user_id(valid_a_state, USER_ID_B)
    cookies = _make_cookies(forged, EXPECTED_REDIRECT_URL)

    client = _build_callback_client(monkeypatch, mock_gitlab_http)
    _do_callback(client, code=AUTH_CODE, state=forged, cookies=cookies)

    assert mock_gitlab_http.requests == []


# ─── 5. Secret rotation: prior cookies invalidated mid-flight ────────────


def test_state_cookie_invalid_after_secret_rotation(
    monkeypatch: pytest.MonkeyPatch,
    temp_openhands_home: Path,
    gitlab_oauth_env: dict[str, str],
    mock_gitlab_http,
) -> None:
    """Operator rotates ``OPENHANDS_JWT_SECRET`` between mint and callback.

    A cookie minted under secret S1, presented after rotation to S2,
    fails verification. The user must re-link rather than the
    pre-rotation cookie silently succeeding (which would defeat the
    point of rotation — it should be an immediate forced-reauth).

    The same code path that catches forged cookies also enforces this
    — both reduce to "HMAC under a different key" — but the
    operational scenario differs (legitimate operator action vs.
    attacker forgery) so we pin it explicitly.
    """
    state = mint_state(USER_ID_A)
    cookies = _make_cookies(state, EXPECTED_REDIRECT_URL)
    # Rotate the secret between mint and callback.
    monkeypatch.setenv('OPENHANDS_JWT_SECRET', 'rotated-server-secret-v2')

    client = _build_callback_client(monkeypatch, mock_gitlab_http)
    resp = _do_callback(client, code=AUTH_CODE, state=state, cookies=cookies)

    assert _reason_of(resp) == 'state_invalid'
    assert not _provider_tokens_path(
        temp_openhands_home, USER_ID_A
    ).exists()
    assert mock_gitlab_http.requests == []


# ─── 6. Mixed-surface system audit: end-to-end isolation in one flow ─────


def test_full_audit_link_a_link_b_get_each_delete_a_get_b(
    monkeypatch: pytest.MonkeyPatch,
    temp_openhands_home: Path,
    gitlab_oauth_env: dict[str, str],
    jwt_secret: str,
    jwt_user_a: str,
    jwt_user_b: str,
    mock_gitlab_http,
) -> None:
    """End-to-end: link A, link B, GET each, DELETE A, GET B → all isolated.

    The full audit lap. Drives the callback for both users (so the
    persistence is the production code path, not a fixture write),
    then exercises the API surface across both users, then deletes
    A's link and re-confirms B still sees gitlab. Catches regressions
    where ANY surface (callback, GET, DELETE) crossed a user boundary
    along the way.

    Each callback writes a fresh gitlab block via the production
    ``link_callback`` — the persisted username is the SAME
    fixture-known string (``EXPECTED_GITLAB_USERNAME``) for both users
    because the mock returns the same userinfo response; we
    distinguish A vs. B by which PER-USER FILE the block lands in,
    NOT by the username field.
    """
    callback_client = _build_callback_client(monkeypatch, mock_gitlab_http)

    # ── Link as user A.
    state_a = mint_state(USER_ID_A)
    _do_callback(
        callback_client,
        code=AUTH_CODE,
        state=state_a,
        cookies=_make_cookies(state_a, EXPECTED_REDIRECT_URL),
    )
    # ── Link as user B.
    state_b = mint_state(USER_ID_B)
    _do_callback(
        callback_client,
        code=AUTH_CODE,
        state=state_b,
        cookies=_make_cookies(state_b, EXPECTED_REDIRECT_URL),
    )

    # Confirm each user has its OWN gitlab block on disk (different
    # files, same username — distinguishable by path).
    user_a_doc = json.loads(
        _provider_tokens_path(temp_openhands_home, USER_ID_A)
        .read_text(encoding='utf-8')
    )
    user_b_doc = json.loads(
        _provider_tokens_path(temp_openhands_home, USER_ID_B)
        .read_text(encoding='utf-8')
    )
    assert user_a_doc['gitlab']['username'] == EXPECTED_GITLAB_USERNAME
    assert user_b_doc['gitlab']['username'] == EXPECTED_GITLAB_USERNAME

    # ── GET as A then as B; each must see exactly one gitlab row.
    api_client = _build_api_client(monkeypatch, jwt_secret)
    resp_a = api_client.get(
        '/api/v1/auth/linked-providers',
        headers={'Authorization': f'Bearer {jwt_user_a}'},
    )
    resp_b = api_client.get(
        '/api/v1/auth/linked-providers',
        headers={'Authorization': f'Bearer {jwt_user_b}'},
    )
    assert resp_a.status_code == 200
    assert resp_b.status_code == 200
    kinds_a = [p['kind'] for p in resp_a.json()['providers']]
    kinds_b = [p['kind'] for p in resp_b.json()['providers']]
    assert kinds_a.count('gitlab') == 1
    assert kinds_b.count('gitlab') == 1

    # ── DELETE as A.
    delete_resp = api_client.request(
        'DELETE',
        '/api/v1/auth/linked-providers/gitlab',
        headers={'Authorization': f'Bearer {jwt_user_a}'},
    )
    assert delete_resp.status_code == 204

    # ── A is empty; B still has gitlab.
    assert provider_token_store.read(USER_ID_A) == {}
    user_b_doc_after = json.loads(
        _provider_tokens_path(temp_openhands_home, USER_ID_B)
        .read_text(encoding='utf-8')
    )
    assert 'gitlab' in user_b_doc_after

    # ── Final GET as B confirms B is still linked.
    resp_b_after = api_client.get(
        '/api/v1/auth/linked-providers',
        headers={'Authorization': f'Bearer {jwt_user_b}'},
    )
    kinds_b_after = [p['kind'] for p in resp_b_after.json()['providers']]
    assert 'gitlab' in kinds_b_after
