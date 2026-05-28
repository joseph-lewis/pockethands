"""DELETE /api/v1/auth/linked-providers/gitlab tests (T-GL-S19, half 2).

PRD §1.2 + tracker T-GL-S19 specify the DELETE endpoint's contract:

* DELETE removes the ``gitlab`` key from the calling user's
  ``provider_tokens.json``. The 204 status code is fixed by the route
  decorator (``status_code=HTTP_204_NO_CONTENT``).
* The DELETE is **idempotent**: a second call (when there is no longer
  a gitlab key to remove) returns 204 too. The store's
  ``delete_provider_token`` collapses both "no file" and "no key" to
  ``return False``; the handler returns 204 in either case.
* The ``github`` key is **never touched** by the DELETE. The store
  re-reads the document under the lock, deletes only the gitlab key,
  and writes the rest back (never-clobber invariant, AGENTS.md rule 3).

Per-user isolation (AGENTS.md rule 3 / T-GL-S20):

* User A's DELETE only mutates user A's file; user B's file is left
  bit-for-bit identical. A naive implementation that derived the path
  from a client-controlled parameter could leak across users — the
  path is built server-side from the JWT-derived user_id, so this
  test pins the invariant at the handler boundary.

Auth-surface inherited from T-GL-S14:

* No JWT → 401.
* Invalid JWT → 401.
* ``?jwt=`` query parameter is NOT accepted on DELETE (T-GL-S14 already
  covers the "header beats query" + "query alone returns 401" pair —
  here we add the per-user-isolation flavour).

The plumbing mirrors ``test_linked_providers_get.py``: same
header-decoding fake ``get_user_auth``. ``gitlab_oauth_env`` is NOT
required (DELETE works regardless of whether linking is currently
configured — PRD §1.5 / T-GL-S21 documents this is a judgement call,
and the implementation chose "permit unlink even when env is unset"
to avoid trapping users who linked under a prior deployment).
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


USER_ID_A = 'github:111'
USER_ID_B = 'github:222'


# ─── Fakes / helpers ─────────────────────────────────────────────────────


class _FakeUserAuth:
    """Minimal stand-in for ``UserAuth``."""

    def __init__(self, user_id: Optional[str]) -> None:
        self._uid = user_id

    async def get_user_id(self) -> Optional[str]:
        return self._uid


def _decoding_fake_get_user_auth(secret: str):
    """Build a header-only Bearer-decoder fake (no ``?jwt=`` honouring).

    Identical to the helper in ``test_linked_providers_get.py`` — kept
    duplicated rather than imported because ``tests/gitlab_oauth/`` is
    not a Python package (sibling-files convention).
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


def _gitlab_payload(username: str) -> dict:
    """Minimal gitlab block matching the callback's wire shape (T-GL-S6)."""
    return {
        'token': f'glab-token-for-{username}',
        'refresh_token': f'glab-refresh-for-{username}',
        'user_id': '777',
        'username': username,
        'host': 'gitlab.com',
        'linked_at': '2026-05-25T00:00:00Z',
    }


def _github_payload(username: str) -> dict:
    """Minimal github block — used to prove DELETE never touches github."""
    return {
        'token': 'gh-token-must-survive',
        'user_id': '99',
        'username': username,
        'host': 'github.com',
    }


# ─── 1. Happy path: removes gitlab key, returns 204 ──────────────────────


def test_delete_removes_gitlab_key(
    monkeypatch: pytest.MonkeyPatch,
    temp_openhands_home,
    jwt_secret: str,
    jwt_user_a: str,
) -> None:
    """DELETE on a linked user → 204 and the gitlab key is gone from disk.

    Seeds the gitlab block, calls DELETE, asserts (a) HTTP 204 and (b)
    the on-disk read returns ``{}`` (no remaining gitlab key, and no
    other keys were collateral-deleted because none were ever set).
    """
    provider_token_store.set_provider_token(
        USER_ID_A, 'gitlab', _gitlab_payload('octocat-gl')
    )
    assert 'gitlab' in provider_token_store.read(USER_ID_A)  # sanity
    client = _build_client(monkeypatch, jwt_secret)

    resp = client.request(
        'DELETE',
        '/api/v1/auth/linked-providers/gitlab',
        headers={'Authorization': f'Bearer {jwt_user_a}'},
    )

    assert resp.status_code == 204
    assert resp.content == b''
    assert provider_token_store.read(USER_ID_A) == {}


# ─── 2. Idempotency: second DELETE still returns 204 ─────────────────────


def test_delete_idempotent_second_call(
    monkeypatch: pytest.MonkeyPatch,
    temp_openhands_home,
    jwt_secret: str,
    jwt_user_a: str,
) -> None:
    """Two consecutive DELETEs → both return 204 (PRD §1.2 "204 either way").

    After the first DELETE, the gitlab key is gone; a second DELETE has
    nothing to remove. The store returns ``False`` ("nothing removed")
    in that case, and the handler still returns 204. This is the
    explicit T-GL-S19 acceptance criterion.
    """
    provider_token_store.set_provider_token(
        USER_ID_A, 'gitlab', _gitlab_payload('octocat-gl')
    )
    client = _build_client(monkeypatch, jwt_secret)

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


def test_delete_idempotent_when_no_token_file_exists(
    monkeypatch: pytest.MonkeyPatch,
    temp_openhands_home,
    jwt_secret: str,
    jwt_user_a: str,
) -> None:
    """DELETE against a user who has never linked anything → 204.

    The store's ``delete_provider_token`` returns ``False`` for both
    "file missing" and "key missing"; both collapse to a 204 response.
    Without ``temp_openhands_home`` seeding a token file, there is no
    file at all — and the unlink still succeeds idempotently.
    """
    # temp_openhands_home creates the user *dir* but no token file yet.
    client = _build_client(monkeypatch, jwt_secret)

    resp = client.request(
        'DELETE',
        '/api/v1/auth/linked-providers/gitlab',
        headers={'Authorization': f'Bearer {jwt_user_a}'},
    )

    assert resp.status_code == 204


# ─── 3. Never-clobber: github survives ───────────────────────────────────


def test_delete_preserves_github_key(
    monkeypatch: pytest.MonkeyPatch,
    temp_openhands_home,
    jwt_secret: str,
    jwt_user_a: str,
) -> None:
    """The github block is bit-for-bit identical before and after DELETE.

    AGENTS.md rule 3 + PRD §2.3 never-clobber invariant: removing
    gitlab MUST NOT mutate or remove the github entry. Seeds both keys,
    DELETEs gitlab, reads the file back, asserts the github block is
    exactly what was written.
    """
    github_block = _github_payload('user-a-github-login')
    provider_token_store.set_provider_token(USER_ID_A, 'github', github_block)
    provider_token_store.set_provider_token(
        USER_ID_A, 'gitlab', _gitlab_payload('octocat-gl')
    )
    client = _build_client(monkeypatch, jwt_secret)

    resp = client.request(
        'DELETE',
        '/api/v1/auth/linked-providers/gitlab',
        headers={'Authorization': f'Bearer {jwt_user_a}'},
    )

    assert resp.status_code == 204
    remaining = provider_token_store.read(USER_ID_A)
    assert remaining == {'github': github_block}


def test_delete_when_only_github_present_is_noop_idempotent(
    monkeypatch: pytest.MonkeyPatch,
    temp_openhands_home,
    jwt_secret: str,
    jwt_user_a: str,
) -> None:
    """User has github only, never linked gitlab → DELETE returns 204 noop.

    Sharper than the "no file" idempotency test: here the file EXISTS
    (carries github) but lacks the gitlab key. The store distinguishes
    "missing key" from "missing file" only internally — both return
    204 to the caller, AND the github block is preserved.
    """
    github_block = _github_payload('user-a-github-login')
    provider_token_store.set_provider_token(USER_ID_A, 'github', github_block)
    client = _build_client(monkeypatch, jwt_secret)

    resp = client.request(
        'DELETE',
        '/api/v1/auth/linked-providers/gitlab',
        headers={'Authorization': f'Bearer {jwt_user_a}'},
    )

    assert resp.status_code == 204
    assert provider_token_store.read(USER_ID_A) == {'github': github_block}


# ─── 4. Auth-surface negative cases ──────────────────────────────────────


def test_delete_no_jwt_returns_401(
    monkeypatch: pytest.MonkeyPatch,
    temp_openhands_home,
    jwt_secret: str,
) -> None:
    """No ``Authorization`` header → 401 before any file read."""
    # Pre-seed so that an erroneous "no-auth → allowed" wouldn't be hidden
    # by a coincidentally-empty store.
    provider_token_store.set_provider_token(
        USER_ID_A, 'gitlab', _gitlab_payload('octocat-gl')
    )
    client = _build_client(monkeypatch, jwt_secret)

    resp = client.request(
        'DELETE', '/api/v1/auth/linked-providers/gitlab'
    )

    assert resp.status_code == 401
    # File untouched.
    assert 'gitlab' in provider_token_store.read(USER_ID_A)


def test_delete_invalid_jwt_returns_401(
    monkeypatch: pytest.MonkeyPatch,
    temp_openhands_home,
    jwt_secret: str,
) -> None:
    """Garbage Bearer JWT → 401; the gitlab block is left intact."""
    provider_token_store.set_provider_token(
        USER_ID_A, 'gitlab', _gitlab_payload('octocat-gl')
    )
    client = _build_client(monkeypatch, jwt_secret)

    resp = client.request(
        'DELETE',
        '/api/v1/auth/linked-providers/gitlab',
        headers={'Authorization': 'Bearer not-a-real-jwt'},
    )

    assert resp.status_code == 401
    assert 'gitlab' in provider_token_store.read(USER_ID_A)


# ─── 5. Per-user isolation ───────────────────────────────────────────────


def test_delete_only_affects_calling_user(
    monkeypatch: pytest.MonkeyPatch,
    temp_openhands_home,
    jwt_secret: str,
    jwt_user_a: str,
    jwt_user_b: str,
) -> None:
    """User A's DELETE leaves user B's gitlab token bit-for-bit identical.

    Cross-user-file-safety check. Seeds both A and B with distinct
    gitlab blocks, DELETEs as A, asserts A is empty AND B's block is
    EXACTLY what was written (no fields mutated, no fields added).
    This is the AGENTS.md rule 3 invariant at the API surface.
    """
    b_block = _gitlab_payload('user-b-untouched-username')
    provider_token_store.set_provider_token(
        USER_ID_A, 'gitlab', _gitlab_payload('user-a-gitlab')
    )
    provider_token_store.set_provider_token(USER_ID_B, 'gitlab', b_block)
    client = _build_client(monkeypatch, jwt_secret)

    resp = client.request(
        'DELETE',
        '/api/v1/auth/linked-providers/gitlab',
        headers={'Authorization': f'Bearer {jwt_user_a}'},
    )

    assert resp.status_code == 204
    assert provider_token_store.read(USER_ID_A) == {}
    assert provider_token_store.read(USER_ID_B) == {'gitlab': b_block}


# ─── 6. Unconfigured: DELETE still works (PRD §1.5 / T-GL-S21) ───────────


def test_delete_works_without_gitlab_oauth_env(
    monkeypatch: pytest.MonkeyPatch,
    temp_openhands_home,
    jwt_secret: str,
    jwt_user_a: str,
) -> None:
    """No ``GITLAB_OAUTH_*`` env vars → DELETE still 204s and removes the key.

    PRD §1.5 / T-GL-S21 documents this as a judgement call — the
    implementation chose to permit unlink so a user who linked under a
    prior deployment isn't trapped after the operator unsets the env
    vars. Pin that behaviour here.
    """
    for key in (
        'GITLAB_OAUTH_CLIENT_ID',
        'GITLAB_OAUTH_CLIENT_SECRET',
        'GITLAB_OAUTH_REDIRECT_URI',
        'POCKETHANDS_GITLAB_BASE_URL',
    ):
        monkeypatch.delenv(key, raising=False)
    provider_token_store.set_provider_token(
        USER_ID_A, 'gitlab', _gitlab_payload('octocat-gl')
    )
    client = _build_client(monkeypatch, jwt_secret)

    resp = client.request(
        'DELETE',
        '/api/v1/auth/linked-providers/gitlab',
        headers={'Authorization': f'Bearer {jwt_user_a}'},
    )

    assert resp.status_code == 204
    assert provider_token_store.read(USER_ID_A) == {}
