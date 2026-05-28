"""User-id-binding tests for ``/auth/gitlab/link/callback``.

T-GL-S17 part 3. PRD §2.3 + §2.4 part 2 mandate that the state cookie
is the **sole authority** for which ``user_id`` (which per-user file)
the callback writes provider tokens against. The Flutter client cannot
controlling this surface by:

* Sending a different ``?state=`` query value (the cookie/query
  byte-compare in §2.4 part 4 catches this — covered by
  ``test_link_callback_state_mismatch.py``).
* Crafting a forged state cookie that decodes to a different user_id
  (the HMAC verification catches this because the HMAC is computed
  over the WHOLE payload including ``user_id``).
* Setting their own browser cookie naming user B (the HMAC binds the
  cookie to whatever user_id was passed into ``mint`` at the server,
  and the verifier returns that user_id — no client-controlled field
  ever names the persistence path).

This module pins the *positive* side of the contract:

1. A callback bound to user A persists tokens at user A's path AND
   does NOT touch user B's path. The conftest fixture pre-seeds both
   user directories, so a regression that wrote into the wrong one
   would have a directory ready to receive the bad write and the
   assertion would fail loudly.
2. A pre-existing ``provider_tokens.json`` at user B's path (e.g.
   user B previously linked GitHub) is NOT modified by a callback
   bound to user A — the persistence path comes from the cookie's
   verified ``user_id``, not from any "wherever a file exists" lookup.
3. A forged state cookie that encodes user B in the payload but was
   signed under user A's HMAC fails verification (because the HMAC's
   input includes the payload, the signature only matches when the
   user_id is the one that was minted).

(3) is the headline security invariant — it's what makes the per-user
isolation guarantee in AGENTS.md rule 3 cryptographically enforced
rather than just policy.

Test plumbing mirrors ``test_link_callback_happy_path.py``:

* ``temp_openhands_home`` pre-seeds ``~/.openhands/users/github:111/``
  and ``~/.openhands/users/github:222/`` so both directories exist
  before the callback runs.
* ``mock_gitlab_http`` returns the canned 200 responses for the happy
  paths in this module (the positive cases need the callback to
  actually persist, so the outbound HTTP must succeed).
* Each test reads the on-disk file directly (``json.loads`` of the
  literal path) so a refactor of the store's read-path can't mask a
  wrong-path write.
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

from fastapi import FastAPI, HTTPException, status  # noqa: E402
from fastapi.testclient import TestClient  # noqa: E402

from openhands.server.auth import gitlab_oauth  # noqa: E402
from openhands.server.auth.state_cookie import (  # noqa: E402
    PREFIX as STATE_PREFIX,
    mint as mint_state,
)


#: Canonical user ids — matches conftest pre-seeded paths.
USER_ID_A = 'github:111'
USER_ID_B = 'github:222'

#: Default redirect URL.
EXPECTED_REDIRECT_URL = 'oh://auth/linked'

#: Expected GitLab username (from conftest's DEFAULT_USERINFO_RESPONSE).
EXPECTED_GITLAB_USERNAME = 'octocat-gl'

#: Opaque OAuth code.
AUTH_CODE = 'gitlab-authcode-fixture-user-id-binding'


# ─── Fakes / helpers (shared shape with happy-path module) ───────────────


class _FakeUserAuth:
    """Stub ``UserAuth`` — the callback must never invoke this."""

    def __init__(self, user_id: Optional[str]) -> None:
        self._uid = user_id

    async def get_user_id(self) -> Optional[str]:
        return self._uid


async def _never_called_get_user_auth(request):  # noqa: ANN001 - upstream shape
    """``get_user_auth`` stub that 401s — surfaces a regression loudly.

    If a future refactor accidentally added a Depends() that resolved
    the user_id from the JWT header on the callback path, this stub
    would 401 (because the test never sends an Authorization header)
    and the 401 surface would make the regression obvious.
    """
    raise HTTPException(
        status_code=status.HTTP_401_UNAUTHORIZED,
        detail='callback must not call get_user_auth',
    )


def _build_client(
    monkeypatch: pytest.MonkeyPatch,
    mock_http,
) -> TestClient:
    """Mount the gitlab_oauth router with the mocked HTTP client wired in."""
    monkeypatch.setattr(gitlab_oauth, 'get_user_auth', _never_called_get_user_auth)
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
    """Canonical on-disk location for a user's provider_tokens.json."""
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


def _forge_user_id_swap(token: str, new_user_id: str) -> str:
    """Forge a state cookie: payload says ``new_user_id``, HMAC is the original.

    This is the exact attack the HMAC integrity invariant defeats. We
    decode the payload segment of a legitimately-minted cookie, swap
    the ``user_id`` value, re-encode the payload, then reuse the
    UNCHANGED HMAC from the original cookie. The HMAC was computed
    over the original payload, so verifying the new payload against
    that HMAC fails — :class:`StateCookieInvalid` is raised, the
    router maps it to ``reason=state_invalid``, and the callback
    never reaches the persistence step.

    If this attack ever succeeded (i.e. a regression that verified
    the HMAC without including ``user_id`` in the HMAC input), an
    attacker with ANY valid state cookie could rewrite the user_id
    inside it and land tokens on the victim's per-user file — a
    cross-user data-corruption surface. That's why this test is the
    headline test of the whole module.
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


def _seed_user_b_with_github_only(home: Path) -> None:
    """Pre-write user B's ``provider_tokens.json`` with a github-only entry.

    Simulates the realistic state where user B has linked GitHub but
    NOT yet linked GitLab. The user-A callback must not touch this
    file in any way — neither adding a ``gitlab`` key nor mutating
    the existing ``github`` key.
    """
    path = _provider_tokens_path(home, USER_ID_B)
    path.write_text(
        json.dumps(
            {
                'github': {
                    'token': 'gh-user-b-existing-token',
                    'user_id': '222',
                    'host': 'github.com',
                }
            },
            indent=2,
            sort_keys=True,
        ),
        encoding='utf-8',
    )


# ─── 1. State cookie is the persistence authority ────────────────────────


def test_user_a_state_cookie_persists_to_user_a_path(
    monkeypatch: pytest.MonkeyPatch,
    temp_openhands_home: Path,
    gitlab_oauth_env: dict[str, str],
    mock_gitlab_http,
) -> None:
    """A user-A state cookie writes user A's ``provider_tokens.json``.

    The positive case: a happy-path callback with the cookie bound to
    user A creates the file at ``~/.openhands/users/github:111/`` —
    NOT at user B's path, even though both directories exist. Pins
    the cookie-is-authority contract from the success side.
    """
    client = _build_client(monkeypatch, mock_gitlab_http)
    state = mint_state(USER_ID_A)
    cookies = _make_cookies(state, EXPECTED_REDIRECT_URL)

    _do_callback(client, code=AUTH_CODE, state=state, cookies=cookies)

    assert _provider_tokens_path(temp_openhands_home, USER_ID_A).exists()


def test_user_a_state_cookie_does_not_write_user_b_path(
    monkeypatch: pytest.MonkeyPatch,
    temp_openhands_home: Path,
    gitlab_oauth_env: dict[str, str],
    mock_gitlab_http,
) -> None:
    """A user-A callback does NOT create user B's file.

    User B's directory exists (pre-seeded by the fixture); a regression
    that picked the persistence path from anything other than the
    cookie's verified user_id (e.g. "find the first existing dir under
    ~/.openhands/users/") would happily land tokens here. Pinning the
    absence of user B's file catches that.
    """
    client = _build_client(monkeypatch, mock_gitlab_http)
    state = mint_state(USER_ID_A)
    cookies = _make_cookies(state, EXPECTED_REDIRECT_URL)

    _do_callback(client, code=AUTH_CODE, state=state, cookies=cookies)

    assert not _provider_tokens_path(temp_openhands_home, USER_ID_B).exists()


def test_user_b_state_cookie_persists_to_user_b_path(
    monkeypatch: pytest.MonkeyPatch,
    temp_openhands_home: Path,
    gitlab_oauth_env: dict[str, str],
    mock_gitlab_http,
) -> None:
    """Symmetric: a user-B state cookie writes user B's file.

    Pins the contract from both directions. If only user A's positive
    case were tested, a regression that always wrote to user A's path
    regardless of the cookie's user_id would slip through.
    """
    client = _build_client(monkeypatch, mock_gitlab_http)
    state = mint_state(USER_ID_B)
    cookies = _make_cookies(state, EXPECTED_REDIRECT_URL)

    _do_callback(client, code=AUTH_CODE, state=state, cookies=cookies)

    assert _provider_tokens_path(temp_openhands_home, USER_ID_B).exists()


def test_user_b_state_cookie_does_not_write_user_a_path(
    monkeypatch: pytest.MonkeyPatch,
    temp_openhands_home: Path,
    gitlab_oauth_env: dict[str, str],
    mock_gitlab_http,
) -> None:
    """Symmetric: a user-B callback does NOT create user A's file."""
    client = _build_client(monkeypatch, mock_gitlab_http)
    state = mint_state(USER_ID_B)
    cookies = _make_cookies(state, EXPECTED_REDIRECT_URL)

    _do_callback(client, code=AUTH_CODE, state=state, cookies=cookies)

    assert not _provider_tokens_path(temp_openhands_home, USER_ID_A).exists()


# ─── 2. Existing user-B file is untouched by a user-A callback ───────────


def test_user_a_callback_does_not_modify_existing_user_b_file(
    monkeypatch: pytest.MonkeyPatch,
    temp_openhands_home: Path,
    gitlab_oauth_env: dict[str, str],
    mock_gitlab_http,
) -> None:
    """User B's pre-existing ``provider_tokens.json`` is left untouched.

    Realistic scenario: user B has previously linked GitHub, so their
    ``provider_tokens.json`` already exists with a ``github`` key. A
    user-A link callback runs concurrently (or sequentially). User B's
    file must remain byte-identical to what it was before. A
    regression that derived the path from "the most-recently-touched
    user dir" or similar would mutate user B's file here.
    """
    _seed_user_b_with_github_only(temp_openhands_home)
    user_b_path = _provider_tokens_path(temp_openhands_home, USER_ID_B)
    before_bytes = user_b_path.read_bytes()

    client = _build_client(monkeypatch, mock_gitlab_http)
    state = mint_state(USER_ID_A)
    cookies = _make_cookies(state, EXPECTED_REDIRECT_URL)

    _do_callback(client, code=AUTH_CODE, state=state, cookies=cookies)

    after_bytes = user_b_path.read_bytes()
    assert before_bytes == after_bytes


def test_user_a_callback_does_not_add_gitlab_key_to_user_b_file(
    monkeypatch: pytest.MonkeyPatch,
    temp_openhands_home: Path,
    gitlab_oauth_env: dict[str, str],
    mock_gitlab_http,
) -> None:
    """User B's file does NOT gain a ``gitlab`` key from user A's callback.

    Stronger than the byte-equal assertion above — this would catch
    a regression that mutated user B's file in a way that happened
    to round-trip to the same byte sequence (very unlikely but
    pinning it makes the contract explicit). Read the parsed
    document and assert the keyset.
    """
    _seed_user_b_with_github_only(temp_openhands_home)
    user_b_path = _provider_tokens_path(temp_openhands_home, USER_ID_B)

    client = _build_client(monkeypatch, mock_gitlab_http)
    state = mint_state(USER_ID_A)
    cookies = _make_cookies(state, EXPECTED_REDIRECT_URL)

    _do_callback(client, code=AUTH_CODE, state=state, cookies=cookies)

    user_b_doc = json.loads(user_b_path.read_text(encoding='utf-8'))
    assert set(user_b_doc.keys()) == {'github'}


def test_user_a_callback_creates_gitlab_only_in_user_a_file(
    monkeypatch: pytest.MonkeyPatch,
    temp_openhands_home: Path,
    gitlab_oauth_env: dict[str, str],
    mock_gitlab_http,
) -> None:
    """The gitlab key lands in user A's file, ONLY user A's file.

    Compound positive — assert both "user A's file has gitlab" AND
    "user B's file does not have gitlab" in the same test, in the
    presence of a pre-existing user-B github-only document. Catches
    the worst-case regression where the callback writes to BOTH files
    (a bug that would otherwise hide behind isolated positive tests).
    """
    _seed_user_b_with_github_only(temp_openhands_home)

    client = _build_client(monkeypatch, mock_gitlab_http)
    state = mint_state(USER_ID_A)
    cookies = _make_cookies(state, EXPECTED_REDIRECT_URL)

    _do_callback(client, code=AUTH_CODE, state=state, cookies=cookies)

    user_a_doc = json.loads(
        _provider_tokens_path(temp_openhands_home, USER_ID_A)
        .read_text(encoding='utf-8')
    )
    user_b_doc = json.loads(
        _provider_tokens_path(temp_openhands_home, USER_ID_B)
        .read_text(encoding='utf-8')
    )
    assert 'gitlab' in user_a_doc
    assert 'gitlab' not in user_b_doc


def test_user_a_callback_persists_username_into_user_a_only(
    monkeypatch: pytest.MonkeyPatch,
    temp_openhands_home: Path,
    gitlab_oauth_env: dict[str, str],
    mock_gitlab_http,
) -> None:
    """The persisted GitLab ``username`` field lives only in user A's file.

    Belt-and-braces over the key-presence assertion above. The
    ``username`` is the most operator-visible field (it surfaces in
    the Flutter linked-providers row); pinning that it's in the right
    file gives a clear "who got which username" diagnostic if a
    regression ever lands tokens cross-user.
    """
    _seed_user_b_with_github_only(temp_openhands_home)

    client = _build_client(monkeypatch, mock_gitlab_http)
    state = mint_state(USER_ID_A)
    cookies = _make_cookies(state, EXPECTED_REDIRECT_URL)

    _do_callback(client, code=AUTH_CODE, state=state, cookies=cookies)

    user_a_doc = json.loads(
        _provider_tokens_path(temp_openhands_home, USER_ID_A)
        .read_text(encoding='utf-8')
    )
    user_b_doc = json.loads(
        _provider_tokens_path(temp_openhands_home, USER_ID_B)
        .read_text(encoding='utf-8')
    )
    assert user_a_doc['gitlab']['username'] == EXPECTED_GITLAB_USERNAME
    # No gitlab key on B → no username present on B either.
    assert 'gitlab' not in user_b_doc


def test_user_a_callback_redirect_carries_username_not_path(
    monkeypatch: pytest.MonkeyPatch,
    temp_openhands_home: Path,
    gitlab_oauth_env: dict[str, str],
    mock_gitlab_http,
) -> None:
    """Success redirect query has ``username=<gitlab-username>``.

    The redirect URL's query field must use the GitLab-side username,
    not anything derived from the local user_id. A regression that
    leaked the local user_id into this surface would expose internal
    identifiers to the Flutter client — minor info-disclosure, but
    catchable here.
    """
    client = _build_client(monkeypatch, mock_gitlab_http)
    state = mint_state(USER_ID_A)
    cookies = _make_cookies(state, EXPECTED_REDIRECT_URL)

    resp = _do_callback(client, code=AUTH_CODE, state=state, cookies=cookies)

    qs = parse_qs(urlparse(resp.headers['location']).query)
    assert qs.get('username') == [EXPECTED_GITLAB_USERNAME]
    # Negative: the LOCAL user_id (the path component) must NOT be
    # echoed into the redirect — it's a server-internal identifier.
    assert USER_ID_A not in resp.headers['location']


# ─── 3. Forged cookie: HMAC binds payload (the headline security case) ───


def test_forged_cookie_with_swapped_user_id_fails_verification(
    monkeypatch: pytest.MonkeyPatch,
    temp_openhands_home: Path,
    gitlab_oauth_env: dict[str, str],
    mock_gitlab_http,
) -> None:
    """Cookie minted under user A, payload swapped to user B → rejected.

    The headline security invariant: the HMAC's input includes the
    payload (and therefore ``user_id``). Re-encoding the payload with
    a different user_id breaks the HMAC, and the verifier raises
    ``StateCookieInvalid`` → the router maps to ``reason=state_invalid``
    → the callback never reaches persistence.

    Without this invariant, an attacker who could read user A's state
    cookie (e.g. via a sibling-subdomain XSS) could rewrite the
    cookie's user_id to user B and land tokens on user B's file —
    cross-user data corruption. The HMAC is the cryptographic gate
    that makes per-user isolation enforceable.
    """
    client = _build_client(monkeypatch, mock_gitlab_http)
    valid_a_state = mint_state(USER_ID_A)
    forged = _forge_user_id_swap(valid_a_state, USER_ID_B)
    cookies = _make_cookies(forged, EXPECTED_REDIRECT_URL)

    resp = _do_callback(client, code=AUTH_CODE, state=forged, cookies=cookies)

    assert _reason_of(resp) == 'state_invalid'


def test_forged_cookie_does_not_write_user_b_file(
    monkeypatch: pytest.MonkeyPatch,
    temp_openhands_home: Path,
    gitlab_oauth_env: dict[str, str],
    mock_gitlab_http,
) -> None:
    """A forged user-B cookie under user A's HMAC does NOT touch user B's file.

    Pins the consequence of the previous test from the persistence
    side: even if a regression let the forged cookie's payload be
    "trusted" without HMAC verification, the persistence path must
    not land on user B's file. The dual assertion (state_invalid
    redirect AND no file write) makes a future single-point regression
    less likely to slip through.
    """
    client = _build_client(monkeypatch, mock_gitlab_http)
    valid_a_state = mint_state(USER_ID_A)
    forged = _forge_user_id_swap(valid_a_state, USER_ID_B)
    cookies = _make_cookies(forged, EXPECTED_REDIRECT_URL)

    _do_callback(client, code=AUTH_CODE, state=forged, cookies=cookies)

    assert not _provider_tokens_path(temp_openhands_home, USER_ID_B).exists()


def test_forged_cookie_does_not_write_user_a_file(
    monkeypatch: pytest.MonkeyPatch,
    temp_openhands_home: Path,
    gitlab_oauth_env: dict[str, str],
    mock_gitlab_http,
) -> None:
    """A forged cookie under user A's HMAC also does NOT write user A's file.

    Boundary case: even though the original cookie was minted for
    user A, the FORGED variant has been mutated — and a mutated
    cookie is no longer a legitimate user-A cookie either. The
    verifier rejects it outright (HMAC mismatch), so persistence
    must NOT run for either user.
    """
    client = _build_client(monkeypatch, mock_gitlab_http)
    valid_a_state = mint_state(USER_ID_A)
    forged = _forge_user_id_swap(valid_a_state, USER_ID_B)
    cookies = _make_cookies(forged, EXPECTED_REDIRECT_URL)

    _do_callback(client, code=AUTH_CODE, state=forged, cookies=cookies)

    assert not _provider_tokens_path(temp_openhands_home, USER_ID_A).exists()


def test_forged_cookie_does_not_call_gitlab(
    monkeypatch: pytest.MonkeyPatch,
    temp_openhands_home: Path,
    gitlab_oauth_env: dict[str, str],
    mock_gitlab_http,
) -> None:
    """A forged cookie short-circuits before any outbound GitLab call.

    Defensive: the failed HMAC verification must be the first gate,
    not a post-token-exchange check. A regression that ran the token
    exchange BEFORE verifying the state cookie would burn
    rate-limit against gitlab.com and leak the configured
    ``client_id`` to logs, regardless of the eventual reject.
    """
    client = _build_client(monkeypatch, mock_gitlab_http)
    valid_a_state = mint_state(USER_ID_A)
    forged = _forge_user_id_swap(valid_a_state, USER_ID_B)
    cookies = _make_cookies(forged, EXPECTED_REDIRECT_URL)

    _do_callback(client, code=AUTH_CODE, state=forged, cookies=cookies)

    assert mock_gitlab_http.requests == []


def test_legit_user_a_cookie_still_verifies_after_forge_attempt_demo(
    monkeypatch: pytest.MonkeyPatch,
    temp_openhands_home: Path,
    gitlab_oauth_env: dict[str, str],
    mock_gitlab_http,
) -> None:
    """The ORIGINAL user-A cookie still works alongside the forge attempt.

    Sanity check: minting + forging in the same test scope must not
    have side effects on the ``mint_state`` machinery (e.g. a clock-
    monkeypatch leak). After running the forge construction, the
    original user-A cookie must still successfully drive a happy-path
    callback. Catches a future regression where the forge helper
    accidentally mutates module-level state.
    """
    # First run the forge to ensure no side effects.
    valid_a_state = mint_state(USER_ID_A)
    _forge_user_id_swap(valid_a_state, USER_ID_B)

    # Now run a fresh happy-path callback with the original cookie.
    client = _build_client(monkeypatch, mock_gitlab_http)
    state = mint_state(USER_ID_A)
    cookies = _make_cookies(state, EXPECTED_REDIRECT_URL)

    resp = _do_callback(client, code=AUTH_CODE, state=state, cookies=cookies)

    parsed = urlparse(resp.headers['location'])
    qs = parse_qs(parsed.query)
    assert qs.get('link') == ['ok']
    assert _provider_tokens_path(temp_openhands_home, USER_ID_A).exists()


def test_cookie_minted_for_user_a_persists_under_user_a_regardless_of_b_dir(
    monkeypatch: pytest.MonkeyPatch,
    temp_openhands_home: Path,
    gitlab_oauth_env: dict[str, str],
    mock_gitlab_http,
) -> None:
    """User A's cookie persists under user A even when user B's dir is busy.

    Scenario combining the per-user-binding invariant with realistic
    cohabitation: user B has already linked GitHub AND has cached
    state — user A's link/callback runs in this environment and must
    still land entirely under user A's tree. The persistence path must
    derive from the cookie's verified user_id, period. Pre-existing
    file activity on user B's tree must NOT influence the destination.
    """
    _seed_user_b_with_github_only(temp_openhands_home)

    client = _build_client(monkeypatch, mock_gitlab_http)
    state = mint_state(USER_ID_A)
    cookies = _make_cookies(state, EXPECTED_REDIRECT_URL)

    _do_callback(client, code=AUTH_CODE, state=state, cookies=cookies)

    user_a_doc = json.loads(
        _provider_tokens_path(temp_openhands_home, USER_ID_A)
        .read_text(encoding='utf-8')
    )
    assert 'gitlab' in user_a_doc
    assert user_a_doc['gitlab']['username'] == EXPECTED_GITLAB_USERNAME
