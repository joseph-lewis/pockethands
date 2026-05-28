"""T-LE-S22 — POST /api/v1/auth/linked-providers/merge ``strategy=abandon_orphan`` happy path.

PRD §2.3 MERGE PATH + §4.1 + §1.2 row 7 (``.ralph/prd.md`` — *Login With Either
(GitHub OR GitLab, with Identity Aliasing)*). T-LE-S21 implemented the merge
endpoint with the abandon strategy; this module pins the contract for the happy
path in BOTH link directions:

> A signed-in canonical with an outstanding link-conflict (recorded by the link
> callback as ``pending_merges.json``) POSTs ``{orphan_provider_id, strategy:
> "abandon_orphan"}``. The endpoint snapshots the orphan's provider tokens,
> renames the orphan's per-user dir to ``<orphan>.orphan-<ts>/`` (preserved,
> never deleted — §4.2), writes the alias row ``orphan → caller`` (the
> identity-critical artifact, PRD §9), copies the orphan provider's tokens onto
> the caller's ``provider_tokens.json``, clears the pending row, and 200s with
> ``{canonical_user_id, orphan_archived_to}``.

The two seeded canonicals from the ``fake_users_root`` fixture double as each
other's orphan in the opposite direction (both are REAL accounts on disk —
``settings.json`` + ``chats/`` + ``llm_profiles/`` + ``rules/``), so the
``.orphan-<ts>`` rename is observable and contents preservation can be asserted:

* **GitHub-primary direction** (``test_gitlab_merge_abandon_*``): caller
  ``github:42229769`` abandons orphan ``gitlab:7891011``. Tokens land on the
  caller as a ``gitlab`` provider block.
* **GitLab-primary direction** (``test_github_merge_abandon_*``): caller
  ``gitlab:7891011`` abandons orphan ``github:42229769``. Tokens land on the
  caller as a ``github`` provider block.

Each direction asserts the four-artifact contract: the 200 response shape, the
``.orphan-<ts>`` archive sibling (with contents preserved byte-for-byte from the
orphan dir, §4.2), the alias row written under the global table pointing
``orphan → caller`` (PRD §2.3 step 4a — alias BEFORE tokens), and the orphan's
provider tokens carried onto the caller (PRD §4.1). The pending row is also
cleared (PRD §2.3 step 5) so a stale conflict cannot re-trigger.

Auth idiom mirrors ``tests/gitlab_oauth/test_linked_providers_delete.py``: the
merge endpoint reads the canonical from the JWT ``sub`` only (NEVER the body —
AC-11 isolation gate), so we monkeypatch ``linked_providers.get_user_auth`` with
a header-only Bearer-decoder fake and POST with ``Authorization: Bearer <jwt>``.
The pending row is written directly to ``pending_merges.json`` in the canonical
on-disk shape (matching ``gitlab_oauth._write_pending_merge``) rather than
driving the link callback again — the merge endpoint only reads
``pending[orphan_provider_id]`` to confirm a conflict exists; the row's
provenance is irrelevant here.
"""
from __future__ import annotations

import json
import os
import time
from pathlib import Path
from typing import Optional

import pytest

pytest.importorskip('fastapi')
pytest.importorskip('jwt')

import jwt as pyjwt  # noqa: E402
from fastapi import FastAPI, HTTPException, status  # noqa: E402
from fastapi.testclient import TestClient  # noqa: E402

from openhands.server.auth import (  # noqa: E402
    identity_aliases,
    linked_providers,
    provider_token_store,
)

#: The two ``fake_users_root``-seeded canonicals (conftest constants, redeclared
#: per the sibling-module redeclare-don't-import convention). Each is a REAL
#: account on disk; in each test direction one plays the caller (canonical) and
#: the other plays the orphan being abandoned.
GITHUB_CANONICAL = 'github:42229769'
GITLAB_CANONICAL = 'gitlab:7891011'

#: HS256 secret the conftest installs as ``OPENHANDS_JWT_SECRET``. The merge
#: endpoint itself does not verify the JWT (the upstream ``get_user_auth`` does
#: — here stubbed by ``_decoding_fake_get_user_auth``); we sign with this so
#: the fake decoder accepts the test JWT.
TEST_JWT_SECRET = 'ralph-test-jwt-secret-not-a-real-deploy-secret'

#: Number of seconds in the past to backdate the orphan dir mtime, so the §1.3
#: ``orphan_recently_active`` guard (``RECENTLY_ACTIVE_WINDOW_SECONDS=300``) is
#: cleanly cleared. Ten minutes is comfortably outside the window without being
#: so old that clock-skew on slow CI matters.
ORPHAN_BACKDATE_SECONDS = 600


# ─── Auth-stub plumbing (mirrors tests/gitlab_oauth/test_linked_providers_delete.py) ─


class _FakeUserAuth:
    """Minimal stand-in for upstream ``UserAuth`` that returns a fixed user_id."""

    def __init__(self, user_id: Optional[str]) -> None:
        self._uid = user_id

    async def get_user_id(self) -> Optional[str]:
        return self._uid


def _decoding_fake_get_user_auth(secret: str):
    """Return a fake ``get_user_auth`` that decodes the Bearer header only.

    The merge endpoint's ``_require_user_id`` short-circuits to 401 when the
    ``Authorization`` header is missing (PRD §5 rule 11 — the ``?jwt=`` query
    fallback is strictly scoped to ``/auth/gitlab/link/start``), so this fake
    refuses anything else too. Duplicated from the sibling gitlab_oauth suite
    (the two test trees are not packages — no shared helper module).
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


def _mint_canonical_jwt(sub: str, secret: str) -> str:
    """Sign an HS256 JWT carrying ``sub=<canonical>`` for the merge auth gate."""
    now = int(time.time())
    encoded = pyjwt.encode(
        {'sub': sub, 'iat': now, 'exp': now + 3600},
        secret,
        algorithm='HS256',
    )
    if isinstance(encoded, bytes):  # PyJWT 1.x compatibility
        encoded = encoded.decode('ascii')
    return encoded


def _build_client(monkeypatch: pytest.MonkeyPatch) -> TestClient:
    """Mount the linked-providers router with the Bearer-decoder auth fake."""
    monkeypatch.setattr(
        linked_providers,
        'get_user_auth',
        _decoding_fake_get_user_auth(TEST_JWT_SECRET),
    )
    app = FastAPI()
    app.include_router(linked_providers.linked_providers_router)
    return TestClient(app)


# ─── Fixture seeders ──────────────────────────────────────────────────────────


def _write_pending_row(
    users_root: Path,
    canonical: str,
    orphan_provider_id: str,
    *,
    orphan_chats: int = 0,
    orphan_username: str = 'orphan-fixture-user',
) -> Path:
    """Write the canonical-user's ``pending_merges.json`` with one conflict row.

    Mirrors the on-disk shape ``gitlab_oauth._write_pending_merge`` /
    ``github_link._write_pending_merge`` produce (PRD §2.3 LINK PATH step 3c):
    the merge endpoint's ``_read_pending_entry`` indexes ``pending[<orphan_id>]``
    so the row needs to live at that key for the conflict to be recognised.
    Written directly (not via the link callback) because the row's provenance
    is irrelevant to the merge contract — only its presence at that key.
    """
    user_dir = users_root / canonical
    user_dir.mkdir(parents=True, exist_ok=True, mode=0o700)
    pending_path = user_dir / 'pending_merges.json'
    doc = {
        'version': 1,
        'pending': {
            orphan_provider_id: {
                'orphan_provider_id': orphan_provider_id,
                'orphan_chats': orphan_chats,
                'orphan_username': orphan_username,
                'detected_at': '2026-05-28T14:00:00Z',
            }
        },
        'last_modified': '2026-05-28T14:00:00Z',
    }
    pending_path.write_text(
        json.dumps(doc, indent=2, sort_keys=True), encoding='utf-8'
    )
    pending_path.chmod(0o600)
    return pending_path


def _seed_orphan_provider_token(orphan_provider_id: str) -> dict:
    """Write a fixture provider-token block on the orphan's ``provider_tokens.json``.

    The merge endpoint reads ``provider_token_store.read(orphan_provider_id)``
    and copies ``tokens[<provider>]`` onto the caller (§4.1) — so the block must
    be keyed by the orphan's provider short name (``gitlab`` / ``github``).
    Returns the block exact-as-stored so the caller-side assertion can compare
    by identity.
    """
    provider = orphan_provider_id.split(':', 1)[0]
    block = {
        'token': f'{provider}-orphan-access-token-fixture',
        'user_id': orphan_provider_id.split(':', 1)[1],
        'username': f'orphan-{provider}-user',
        'linked_at': '2026-05-28T14:05:00Z',
    }
    provider_token_store.set_provider_token(orphan_provider_id, provider, block)
    return block


def _backdate_orphan_dir(users_root: Path, orphan_provider_id: str) -> None:
    """Push the orphan dir mtime ``ORPHAN_BACKDATE_SECONDS`` into the past.

    The §1.3 ``orphan_recently_active`` guard rejects merges when the orphan
    dir mtime is within ``RECENTLY_ACTIVE_WINDOW_SECONDS=300``. ``set_provider_token``
    above touches the dir (refreshing its mtime), so this MUST run AFTER the
    token seed and right before the request — otherwise the happy-path 200 turns
    into a 409.
    """
    backdate_to = time.time() - ORPHAN_BACKDATE_SECONDS
    os.utime(users_root / orphan_provider_id, (backdate_to, backdate_to))


def _seed_orphan_payload_dir(users_root: Path, orphan_provider_id: str) -> Path:
    """Add a distinctive conversation under the orphan's ``chats/`` for preservation checks.

    Returns the path to the seeded message file (under the original orphan dir).
    Callers snapshot the inventory of the orphan dir AFTER all seeding is done
    (i.e. after ``_seed_orphan_provider_token`` writes ``provider_tokens.json``)
    so the §4.2 preservation assertion compares against the final on-disk shape
    the merge endpoint should move verbatim — not a partial snapshot that omits
    files seeded later.
    """
    orphan_dir = users_root / orphan_provider_id
    conv = orphan_dir / 'chats' / 'conv-merge-abandon-fixture'
    conv.mkdir()
    payload = conv / 'message.json'
    payload.write_text('{"role": "user", "content": "hello"}\n', encoding='utf-8')
    return payload


def _orphan_dir_inventory(users_root: Path, orphan_provider_id: str) -> dict:
    """Snapshot the orphan dir's top-level + ``chats/`` entries + seeded message.

    Run AFTER every seeder so the §4.2 preservation assertion can compare the
    pre-merge on-disk shape (including ``provider_tokens.json`` if it was
    seeded) against the post-merge ``<orphan>.orphan-<ts>/`` sibling.
    """
    orphan_dir = users_root / orphan_provider_id
    payload = orphan_dir / 'chats' / 'conv-merge-abandon-fixture' / 'message.json'
    return {
        'top': sorted(p.name for p in orphan_dir.iterdir()),
        'chats': sorted(p.name for p in (orphan_dir / 'chats').iterdir()),
        'message_text': payload.read_text(encoding='utf-8'),
    }


# ─── GitHub-primary direction: github:42229769 abandons gitlab:7891011 orphan ─


def test_gitlab_merge_abandon_returns_200_with_archive_metadata(
    monkeypatch, fake_users_root, identity_aliases_path
):
    """The happy-path 200 carries ``canonical_user_id`` + ``orphan_archived_to``.

    PRD §1.2 row 7: the merge endpoint's 200 body names the canonical (so the
    Flutter client doesn't have to re-derive it) AND the archive directory the
    orphan was renamed to (so the operator can locate the preserved data under
    ``~/.openhands/users/`` — §4.2). The ``orphan_archived_to`` value is the
    sibling NAME (not a full path), matching the response shape T-LE-S21
    documents.
    """
    _seed_orphan_provider_token(GITLAB_CANONICAL)
    _write_pending_row(fake_users_root, GITHUB_CANONICAL, GITLAB_CANONICAL)
    _backdate_orphan_dir(fake_users_root, GITLAB_CANONICAL)

    client = _build_client(monkeypatch)
    jwt = _mint_canonical_jwt(GITHUB_CANONICAL, TEST_JWT_SECRET)
    resp = client.post(
        '/api/v1/auth/linked-providers/merge',
        headers={'authorization': f'Bearer {jwt}'},
        json={
            'orphan_provider_id': GITLAB_CANONICAL,
            'strategy': 'abandon_orphan',
        },
    )

    assert resp.status_code == 200, resp.text
    body = resp.json()
    assert body['canonical_user_id'] == GITHUB_CANONICAL
    archived = body['orphan_archived_to']
    assert archived.startswith(f'{GITLAB_CANONICAL}.orphan-')


def test_gitlab_merge_abandon_renames_orphan_dir_with_preserved_contents(
    monkeypatch, fake_users_root, identity_aliases_path
):
    """The orphan dir is moved to ``<orphan>.orphan-<ts>/`` with contents intact.

    PRD §4.1 step "rename orphan dir" + §4.2 "preserved, never deleted". The
    original ``users/gitlab:7891011/`` MUST be gone (so a later "Sign in with
    GitLab" via 7891011 cannot accidentally land on the abandoned state), and
    the ``<orphan>.orphan-<ts>/`` sibling MUST hold byte-for-byte the same
    files (top-level entries, ``chats/`` contents, the seeded message payload).
    """
    _seed_orphan_payload_dir(fake_users_root, GITLAB_CANONICAL)
    _seed_orphan_provider_token(GITLAB_CANONICAL)
    _write_pending_row(fake_users_root, GITHUB_CANONICAL, GITLAB_CANONICAL)
    inventory = _orphan_dir_inventory(fake_users_root, GITLAB_CANONICAL)
    _backdate_orphan_dir(fake_users_root, GITLAB_CANONICAL)

    client = _build_client(monkeypatch)
    jwt = _mint_canonical_jwt(GITHUB_CANONICAL, TEST_JWT_SECRET)
    resp = client.post(
        '/api/v1/auth/linked-providers/merge',
        headers={'authorization': f'Bearer {jwt}'},
        json={
            'orphan_provider_id': GITLAB_CANONICAL,
            'strategy': 'abandon_orphan',
        },
    )
    assert resp.status_code == 200, resp.text

    assert not (fake_users_root / GITLAB_CANONICAL).exists()
    archived_name = resp.json()['orphan_archived_to']
    archived_dir = fake_users_root / archived_name
    assert archived_dir.is_dir()
    assert sorted(p.name for p in archived_dir.iterdir()) == inventory['top']
    assert sorted(
        p.name for p in (archived_dir / 'chats').iterdir()
    ) == inventory['chats']
    preserved_msg = (
        archived_dir / 'chats' / 'conv-merge-abandon-fixture' / 'message.json'
    ).read_text(encoding='utf-8')
    assert preserved_msg == inventory['message_text']


def test_gitlab_merge_abandon_writes_alias_row(
    monkeypatch, fake_users_root, identity_aliases_path
):
    """The alias row ``gitlab:7891011 → github:42229769`` is written.

    PRD §2.3 step 4a — the alias row is the identity-critical artifact and is
    written BEFORE the tokens, so any racing "Sign in with GitLab" via 7891011
    resolves to the caller's canonical instead of a freshly-materialised orphan
    dir (PRD §9 silent-orphan landmine).
    """
    _seed_orphan_provider_token(GITLAB_CANONICAL)
    _write_pending_row(fake_users_root, GITHUB_CANONICAL, GITLAB_CANONICAL)
    _backdate_orphan_dir(fake_users_root, GITLAB_CANONICAL)

    client = _build_client(monkeypatch)
    jwt = _mint_canonical_jwt(GITHUB_CANONICAL, TEST_JWT_SECRET)
    resp = client.post(
        '/api/v1/auth/linked-providers/merge',
        headers={'authorization': f'Bearer {jwt}'},
        json={
            'orphan_provider_id': GITLAB_CANONICAL,
            'strategy': 'abandon_orphan',
        },
    )
    assert resp.status_code == 200, resp.text

    row = identity_aliases.IdentityAliasStore(identity_aliases_path).lookup(
        GITLAB_CANONICAL
    )
    assert row is not None
    assert row.provider_id == GITLAB_CANONICAL
    assert row.canonical == GITHUB_CANONICAL


def test_gitlab_merge_abandon_copies_orphan_tokens_onto_canonical(
    monkeypatch, fake_users_root, identity_aliases_path
):
    """The orphan's ``gitlab`` provider token block lands on the caller's file.

    PRD §4.1 "tokens for the orphan's provider get written under canonical":
    after abandon, the caller's ``provider_tokens.json`` carries a ``gitlab``
    block whose contents match the orphan's seeded block (token, user_id,
    username, linked_at) — so the caller's later GitLab API calls authenticate
    against the orphan's stored access token rather than dropping coverage.
    """
    block = _seed_orphan_provider_token(GITLAB_CANONICAL)
    _write_pending_row(fake_users_root, GITHUB_CANONICAL, GITLAB_CANONICAL)
    _backdate_orphan_dir(fake_users_root, GITLAB_CANONICAL)

    client = _build_client(monkeypatch)
    jwt = _mint_canonical_jwt(GITHUB_CANONICAL, TEST_JWT_SECRET)
    resp = client.post(
        '/api/v1/auth/linked-providers/merge',
        headers={'authorization': f'Bearer {jwt}'},
        json={
            'orphan_provider_id': GITLAB_CANONICAL,
            'strategy': 'abandon_orphan',
        },
    )
    assert resp.status_code == 200, resp.text

    tokens = provider_token_store.read(GITHUB_CANONICAL)
    assert 'gitlab' in tokens
    assert tokens['gitlab'] == block


def test_gitlab_merge_abandon_clears_pending_row(
    monkeypatch, fake_users_root, identity_aliases_path
):
    """The resolved orphan row is dropped from the caller's ``pending_merges.json``.

    PRD §2.3 MERGE PATH step 5 — clearing the row prevents the Flutter client
    from re-prompting the user about a conflict that has just been resolved,
    and prevents a stale conflict from being re-acted on by a racing second
    POST. Only the resolved key is removed; the file is left in place (a user
    mid-conflict on two providers keeps their other row).
    """
    _seed_orphan_provider_token(GITLAB_CANONICAL)
    pending_path = _write_pending_row(
        fake_users_root, GITHUB_CANONICAL, GITLAB_CANONICAL
    )
    _backdate_orphan_dir(fake_users_root, GITLAB_CANONICAL)

    client = _build_client(monkeypatch)
    jwt = _mint_canonical_jwt(GITHUB_CANONICAL, TEST_JWT_SECRET)
    resp = client.post(
        '/api/v1/auth/linked-providers/merge',
        headers={'authorization': f'Bearer {jwt}'},
        json={
            'orphan_provider_id': GITLAB_CANONICAL,
            'strategy': 'abandon_orphan',
        },
    )
    assert resp.status_code == 200, resp.text

    remaining = json.loads(pending_path.read_text(encoding='utf-8'))
    assert remaining['pending'] == {}


# ─── GitLab-primary direction: gitlab:7891011 abandons github:42229769 orphan ─


def test_github_merge_abandon_returns_200_with_archive_metadata(
    monkeypatch, fake_users_root, identity_aliases_path
):
    """Symmetric 200 shape — the response is provider-agnostic.

    Same body shape as the GitLab direction (``canonical_user_id`` +
    ``orphan_archived_to``), proving the endpoint does not special-case the
    primary provider — the only thing that varies is which canonical signs in
    and which provider id appears in the archive name.
    """
    _seed_orphan_provider_token(GITHUB_CANONICAL)
    _write_pending_row(fake_users_root, GITLAB_CANONICAL, GITHUB_CANONICAL)
    _backdate_orphan_dir(fake_users_root, GITHUB_CANONICAL)

    client = _build_client(monkeypatch)
    jwt = _mint_canonical_jwt(GITLAB_CANONICAL, TEST_JWT_SECRET)
    resp = client.post(
        '/api/v1/auth/linked-providers/merge',
        headers={'authorization': f'Bearer {jwt}'},
        json={
            'orphan_provider_id': GITHUB_CANONICAL,
            'strategy': 'abandon_orphan',
        },
    )

    assert resp.status_code == 200, resp.text
    body = resp.json()
    assert body['canonical_user_id'] == GITLAB_CANONICAL
    archived = body['orphan_archived_to']
    assert archived.startswith(f'{GITHUB_CANONICAL}.orphan-')


def test_github_merge_abandon_renames_orphan_dir_with_preserved_contents(
    monkeypatch, fake_users_root, identity_aliases_path
):
    """Symmetric §4.2 preservation assertion for the GitHub-orphan direction.

    The GitHub orphan dir is renamed to ``<orphan>.orphan-<ts>/`` and the seeded
    conversation message survives byte-for-byte — proving the rename is a pure
    directory move (not a per-file copy that could lose attrs or skip files).
    """
    _seed_orphan_payload_dir(fake_users_root, GITHUB_CANONICAL)
    _seed_orphan_provider_token(GITHUB_CANONICAL)
    _write_pending_row(fake_users_root, GITLAB_CANONICAL, GITHUB_CANONICAL)
    inventory = _orphan_dir_inventory(fake_users_root, GITHUB_CANONICAL)
    _backdate_orphan_dir(fake_users_root, GITHUB_CANONICAL)

    client = _build_client(monkeypatch)
    jwt = _mint_canonical_jwt(GITLAB_CANONICAL, TEST_JWT_SECRET)
    resp = client.post(
        '/api/v1/auth/linked-providers/merge',
        headers={'authorization': f'Bearer {jwt}'},
        json={
            'orphan_provider_id': GITHUB_CANONICAL,
            'strategy': 'abandon_orphan',
        },
    )
    assert resp.status_code == 200, resp.text

    assert not (fake_users_root / GITHUB_CANONICAL).exists()
    archived_name = resp.json()['orphan_archived_to']
    archived_dir = fake_users_root / archived_name
    assert archived_dir.is_dir()
    assert sorted(p.name for p in archived_dir.iterdir()) == inventory['top']
    assert sorted(
        p.name for p in (archived_dir / 'chats').iterdir()
    ) == inventory['chats']
    preserved_msg = (
        archived_dir / 'chats' / 'conv-merge-abandon-fixture' / 'message.json'
    ).read_text(encoding='utf-8')
    assert preserved_msg == inventory['message_text']


def test_github_merge_abandon_writes_alias_row(
    monkeypatch, fake_users_root, identity_aliases_path
):
    """Symmetric alias write: ``github:42229769 → gitlab:7891011``.

    Mirrors the GitLab direction's identity-critical assertion: after the
    GitHub-orphan abandon, a later "Sign in with GitHub" via 42229769 resolves
    to ``gitlab:7891011``, NOT a freshly-materialised ``users/github:42229769/``
    (PRD §9 — the rename + alias write together close the silent-orphan window).
    """
    _seed_orphan_provider_token(GITHUB_CANONICAL)
    _write_pending_row(fake_users_root, GITLAB_CANONICAL, GITHUB_CANONICAL)
    _backdate_orphan_dir(fake_users_root, GITHUB_CANONICAL)

    client = _build_client(monkeypatch)
    jwt = _mint_canonical_jwt(GITLAB_CANONICAL, TEST_JWT_SECRET)
    resp = client.post(
        '/api/v1/auth/linked-providers/merge',
        headers={'authorization': f'Bearer {jwt}'},
        json={
            'orphan_provider_id': GITHUB_CANONICAL,
            'strategy': 'abandon_orphan',
        },
    )
    assert resp.status_code == 200, resp.text

    row = identity_aliases.IdentityAliasStore(identity_aliases_path).lookup(
        GITHUB_CANONICAL
    )
    assert row is not None
    assert row.provider_id == GITHUB_CANONICAL
    assert row.canonical == GITLAB_CANONICAL


def test_github_merge_abandon_copies_orphan_tokens_onto_canonical(
    monkeypatch, fake_users_root, identity_aliases_path
):
    """Symmetric token copy: the orphan's ``github`` block lands on the caller.

    Same shape as the GitLab direction's assertion — the orphan's GitHub access
    token, user_id, username, and linked_at are carried over as the caller's
    ``github`` provider block, so the caller can keep authenticating as the
    abandoned identity from the merged session forward (§4.1).
    """
    block = _seed_orphan_provider_token(GITHUB_CANONICAL)
    _write_pending_row(fake_users_root, GITLAB_CANONICAL, GITHUB_CANONICAL)
    _backdate_orphan_dir(fake_users_root, GITHUB_CANONICAL)

    client = _build_client(monkeypatch)
    jwt = _mint_canonical_jwt(GITLAB_CANONICAL, TEST_JWT_SECRET)
    resp = client.post(
        '/api/v1/auth/linked-providers/merge',
        headers={'authorization': f'Bearer {jwt}'},
        json={
            'orphan_provider_id': GITHUB_CANONICAL,
            'strategy': 'abandon_orphan',
        },
    )
    assert resp.status_code == 200, resp.text

    tokens = provider_token_store.read(GITLAB_CANONICAL)
    assert 'github' in tokens
    assert tokens['github'] == block


def test_github_merge_abandon_clears_pending_row(
    monkeypatch, fake_users_root, identity_aliases_path
):
    """Symmetric pending-row cleanup for the GitHub-orphan direction.

    Same §2.3 MERGE PATH step 5 contract: the resolved orphan key is removed
    from ``pending_merges.json`` so the Flutter client can rely on the file
    being authoritative ground truth for "is there still a conflict?".
    """
    _seed_orphan_provider_token(GITHUB_CANONICAL)
    pending_path = _write_pending_row(
        fake_users_root, GITLAB_CANONICAL, GITHUB_CANONICAL
    )
    _backdate_orphan_dir(fake_users_root, GITHUB_CANONICAL)

    client = _build_client(monkeypatch)
    jwt = _mint_canonical_jwt(GITLAB_CANONICAL, TEST_JWT_SECRET)
    resp = client.post(
        '/api/v1/auth/linked-providers/merge',
        headers={'authorization': f'Bearer {jwt}'},
        json={
            'orphan_provider_id': GITHUB_CANONICAL,
            'strategy': 'abandon_orphan',
        },
    )
    assert resp.status_code == 200, resp.text

    remaining = json.loads(pending_path.read_text(encoding='utf-8'))
    assert remaining['pending'] == {}
