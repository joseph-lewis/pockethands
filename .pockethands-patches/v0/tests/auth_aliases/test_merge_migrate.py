"""T-LE-S24 / AC-8 — ``POST /merge`` ``strategy=migrate_into_current`` migration.

PRD §2.3 MERGE PATH + §4.1 (``.ralph/prd.md`` — *Login With Either (GitHub OR
GitLab, with Identity Aliasing)*). T-LE-S23 implemented the migrate strategy as a
set of per-item helpers ("Each migration step … is a helper function so tests can
hit them individually"). This module pins both layers:

* **Per-helper unit tests** drive the five §4.1 items the task names directly —
  chat copy, chat name-collision suffixing, settings diff-merge, llm-profile
  collision suffixing, and the rules union — by calling the helpers with two
  throwaway dirs. These assert the precise on-disk shape + the stats dict the
  §4.3 audit log (T-LE-S26) will consume, with no HTTP/auth machinery in the way.
* **Endpoint integration tests** drive the full ``POST /merge`` flow with
  ``strategy=migrate_into_current`` (AC-8 — "actually migrates per §4"): the 200
  response shape, the ``<orphan>.merged-<ts>/`` archive (§4.2 — preserved, never
  deleted), the orphan's data landing under the caller's canonical dir, the
  identity-critical alias row, and the orphan provider-token carry-over.

The helper layer NEVER overwrites canonical data — a collision is suffixed
(``.from-merged-orphan`` for chats, ``.from-orphan`` for profiles/rules) so both
sets coexist (§4.1). The endpoint layer's auth idiom mirrors
``test_merge_abandon.py`` (a header-only Bearer-decoder fake monkeypatched over
``linked_providers.get_user_auth``); the canonical comes from the JWT ``sub``
only, NEVER the body (AC-11 isolation gate).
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

#: The two ``fake_users_root``-seeded canonicals. In the endpoint tests the
#: GitHub canonical is the caller and the GitLab canonical is the orphan being
#: migrated into it (one direction is enough for AC-8 — the abandon suite already
#: pins provider-symmetry; migration semantics are provider-agnostic, exercised
#: by the helper tests on bare dirs).
GITHUB_CANONICAL = 'github:42229769'
GITLAB_CANONICAL = 'gitlab:7891011'

#: HS256 secret the conftest installs as ``OPENHANDS_JWT_SECRET`` (redeclared per
#: the sibling-module redeclare-don't-import convention).
TEST_JWT_SECRET = 'ralph-test-jwt-secret-not-a-real-deploy-secret'

#: Seconds to backdate the orphan dir mtime so the §1.3 ``orphan_recently_active``
#: guard (``RECENTLY_ACTIVE_WINDOW_SECONDS=300``) is cleanly cleared.
ORPHAN_BACKDATE_SECONDS = 600


# ─── Auth-stub plumbing (mirrors test_merge_abandon.py) ─────────────────────


class _FakeUserAuth:
    """Minimal stand-in for upstream ``UserAuth`` that returns a fixed user_id."""

    def __init__(self, user_id: Optional[str]) -> None:
        self._uid = user_id

    async def get_user_id(self) -> Optional[str]:
        return self._uid


def _decoding_fake_get_user_auth(secret: str):
    """Return a fake ``get_user_auth`` that decodes the Bearer header only.

    The merge endpoint's ``_require_user_id`` short-circuits to 401 when the
    ``Authorization`` header is missing, so this fake refuses anything else too.
    Duplicated from the sibling abandon suite (the test trees are not packages —
    no shared helper module).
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


# ─── Per-helper unit tests (the five §4.1 items the task names) ─────────────


def test_migrate_chats_copies_orphan_conversations(tmp_path):
    """Chat copy (§4.1): every orphan conversation dir lands under canonical ``chats/``.

    The no-collision path: two orphan conversations are copied verbatim (dir +
    payload preserved), the stats report two migrated / zero collided.
    """
    orphan = tmp_path / 'orphan'
    canonical = tmp_path / 'canonical'
    (orphan / 'chats' / 'conv-a').mkdir(parents=True)
    (orphan / 'chats' / 'conv-a' / 'message.json').write_text(
        '{"role": "user", "content": "alpha"}\n', encoding='utf-8'
    )
    (orphan / 'chats' / 'conv-b').mkdir(parents=True)
    (orphan / 'chats' / 'conv-b' / 'message.json').write_text(
        '{"role": "user", "content": "beta"}\n', encoding='utf-8'
    )
    (canonical / 'chats').mkdir(parents=True)

    stats = linked_providers._migrate_chats(orphan, canonical)

    assert stats == {'chats_migrated': 2, 'chats_collided': 0}
    assert (
        canonical / 'chats' / 'conv-a' / 'message.json'
    ).read_text(encoding='utf-8') == '{"role": "user", "content": "alpha"}\n'
    assert (
        canonical / 'chats' / 'conv-b' / 'message.json'
    ).read_text(encoding='utf-8') == '{"role": "user", "content": "beta"}\n'


def test_migrate_chats_suffixes_on_name_collision(tmp_path):
    """Chat name collision (§4.1): a clashing conv lands at ``.from-merged-orphan``.

    The canonical's existing conversation is NEVER overwritten — the orphan's
    same-named conversation is copied to ``<conv-id>.from-merged-orphan`` and the
    collision is counted.
    """
    orphan = tmp_path / 'orphan'
    canonical = tmp_path / 'canonical'
    (orphan / 'chats' / 'conv-shared').mkdir(parents=True)
    (orphan / 'chats' / 'conv-shared' / 'message.json').write_text(
        'ORPHAN', encoding='utf-8'
    )
    (canonical / 'chats' / 'conv-shared').mkdir(parents=True)
    (canonical / 'chats' / 'conv-shared' / 'message.json').write_text(
        'CANONICAL', encoding='utf-8'
    )

    stats = linked_providers._migrate_chats(orphan, canonical)

    assert stats == {'chats_migrated': 1, 'chats_collided': 1}
    # Canonical's original conversation is untouched.
    assert (
        canonical / 'chats' / 'conv-shared' / 'message.json'
    ).read_text(encoding='utf-8') == 'CANONICAL'
    # Orphan's conversation coexists under the suffixed name.
    suffixed = canonical / 'chats' / (
        'conv-shared' + linked_providers._CHAT_COLLISION_SUFFIX
    )
    assert (suffixed / 'message.json').read_text(encoding='utf-8') == 'ORPHAN'


def test_migrate_settings_diff_merges_keys(tmp_path):
    """Settings diff-merge (§4.1): orphan-only keys copied, shared keys keep canonical.

    For a key present only in the orphan, the orphan value is copied; for a key
    present in BOTH, the canonical value wins (the user chose "merge into
    current"). The stats name both buckets (§4.3 audit fields).
    """
    orphan = tmp_path / 'orphan'
    canonical = tmp_path / 'canonical'
    orphan.mkdir()
    canonical.mkdir()
    (orphan / 'settings.json').write_text(
        json.dumps({'shared_key': 'orphan_value', 'orphan_only': 'kept'}),
        encoding='utf-8',
    )
    (canonical / 'settings.json').write_text(
        json.dumps({'shared_key': 'canonical_value'}), encoding='utf-8'
    )

    stats = linked_providers._migrate_settings(orphan, canonical)

    assert stats == {
        'settings_keys_merged': ['orphan_only'],
        'settings_keys_kept_canonical': ['shared_key'],
    }
    merged = json.loads(
        (canonical / 'settings.json').read_text(encoding='utf-8')
    )
    # Canonical wins on the shared key; the orphan-only key is copied in.
    assert merged['shared_key'] == 'canonical_value'
    assert merged['orphan_only'] == 'kept'


def test_migrate_llm_profiles_suffixes_on_collision(tmp_path):
    """Profile collision suffix (§4.1): a clashing profile lands at ``.from-orphan``.

    Non-colliding profiles are copied as-is; a name clash is suffixed
    ``.from-orphan`` (the canonical original is preserved) and named in the
    collided list so the Flutter UI can prompt the user to reconcile.
    """
    orphan = tmp_path / 'orphan'
    canonical = tmp_path / 'canonical'
    (orphan / 'llm_profiles').mkdir(parents=True)
    (orphan / 'llm_profiles' / 'gpt5.json').write_text(
        'ORPHAN_GPT5', encoding='utf-8'
    )
    (orphan / 'llm_profiles' / 'claude.json').write_text(
        'ORPHAN_CLAUDE', encoding='utf-8'
    )
    (canonical / 'llm_profiles').mkdir(parents=True)
    (canonical / 'llm_profiles' / 'gpt5.json').write_text(
        'CANONICAL_GPT5', encoding='utf-8'
    )

    stats = linked_providers._migrate_llm_profiles(orphan, canonical)

    assert stats == {
        'profiles_migrated': 2,
        'profiles_collided': ['gpt5.json'],
    }
    # Canonical's gpt5 profile is untouched.
    assert (
        canonical / 'llm_profiles' / 'gpt5.json'
    ).read_text(encoding='utf-8') == 'CANONICAL_GPT5'
    # Orphan's gpt5 profile coexists under the suffixed name.
    assert (
        canonical
        / 'llm_profiles'
        / ('gpt5.json' + linked_providers._ORPHAN_COLLISION_SUFFIX)
    ).read_text(encoding='utf-8') == 'ORPHAN_GPT5'
    # Non-colliding profile copied verbatim.
    assert (
        canonical / 'llm_profiles' / 'claude.json'
    ).read_text(encoding='utf-8') == 'ORPHAN_CLAUDE'


def test_migrate_rules_copies_all_rules(tmp_path):
    """Rules union (§4.1): ALL orphan rules are copied; none overwritten, both coexist.

    A rule unique to the orphan is copied as-is; a rule colliding with a canonical
    rule is suffixed ``.from-orphan`` so BOTH the canonical and orphan versions
    survive (the §4.1 "copy ALL orphan rules; none overwritten" union).
    """
    orphan = tmp_path / 'orphan'
    canonical = tmp_path / 'canonical'
    (orphan / 'rules').mkdir(parents=True)
    (orphan / 'rules' / 'orphan-only.md').write_text(
        'ORPHAN_ONLY_RULE', encoding='utf-8'
    )
    (orphan / 'rules' / 'shared.md').write_text(
        'ORPHAN_SHARED_RULE', encoding='utf-8'
    )
    (canonical / 'rules').mkdir(parents=True)
    (canonical / 'rules' / 'canonical-only.md').write_text(
        'CANONICAL_ONLY_RULE', encoding='utf-8'
    )
    (canonical / 'rules' / 'shared.md').write_text(
        'CANONICAL_SHARED_RULE', encoding='utf-8'
    )

    stats = linked_providers._migrate_rules(orphan, canonical)

    assert stats == {'rules_migrated': 2, 'rules_collided': ['shared.md']}
    # Both canonical rules survive untouched.
    assert (
        canonical / 'rules' / 'canonical-only.md'
    ).read_text(encoding='utf-8') == 'CANONICAL_ONLY_RULE'
    assert (
        canonical / 'rules' / 'shared.md'
    ).read_text(encoding='utf-8') == 'CANONICAL_SHARED_RULE'
    # Orphan-only rule copied in.
    assert (
        canonical / 'rules' / 'orphan-only.md'
    ).read_text(encoding='utf-8') == 'ORPHAN_ONLY_RULE'
    # Colliding orphan rule coexists under the suffixed name (union, not overwrite).
    assert (
        canonical
        / 'rules'
        / ('shared.md' + linked_providers._ORPHAN_COLLISION_SUFFIX)
    ).read_text(encoding='utf-8') == 'ORPHAN_SHARED_RULE'


# ─── Endpoint integration tests (AC-8 — the full migrate flow) ──────────────


def _write_pending_row(
    users_root: Path,
    canonical: str,
    orphan_provider_id: str,
) -> Path:
    """Write the canonical user's ``pending_merges.json`` with one conflict row.

    Mirrors the on-disk shape the link callbacks produce (PRD §2.3 LINK PATH step
    3c); the merge endpoint indexes ``pending[<orphan_id>]`` to recognise the
    conflict. Written directly (not via a link callback) — only its presence at
    that key matters to the merge contract.
    """
    user_dir = users_root / canonical
    user_dir.mkdir(parents=True, exist_ok=True, mode=0o700)
    pending_path = user_dir / 'pending_merges.json'
    doc = {
        'version': 1,
        'pending': {
            orphan_provider_id: {
                'orphan_provider_id': orphan_provider_id,
                'orphan_chats': 1,
                'orphan_username': 'orphan-fixture-user',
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

    The merge endpoint copies ``tokens[<provider>]`` onto the caller (§4.1), so
    the block is keyed by the orphan's provider short name. Returns the block as
    stored so the caller-side assertion can compare by identity.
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


def _seed_orphan_migratable_payload(
    users_root: Path, orphan_provider_id: str
) -> None:
    """Seed the orphan dir with a chat conversation, a settings key, and a rule.

    Three distinct §4.1 items so the endpoint test can assert each one lands
    under the caller's canonical dir post-migrate. The ``chats/``, ``rules/``,
    and ``settings.json`` skeleton already exists from ``fake_users_root``; this
    adds the distinctive payloads.
    """
    orphan_dir = users_root / orphan_provider_id
    conv = orphan_dir / 'chats' / 'conv-migrate-fixture'
    conv.mkdir(parents=True, exist_ok=True)
    (conv / 'message.json').write_text(
        '{"role": "user", "content": "from orphan"}\n', encoding='utf-8'
    )
    (orphan_dir / 'settings.json').write_text(
        json.dumps({'orphan_theme': 'dark'}), encoding='utf-8'
    )
    (orphan_dir / 'rules' / 'orphan-rule.md').write_text(
        '# orphan rule\n', encoding='utf-8'
    )


def _backdate_orphan_dir(users_root: Path, orphan_provider_id: str) -> None:
    """Push the orphan dir mtime past the §1.3 ``orphan_recently_active`` window.

    MUST run AFTER every seeder (each write refreshes the dir mtime) and right
    before the request — otherwise the happy-path 200 turns into a 409.
    """
    backdate_to = time.time() - ORPHAN_BACKDATE_SECONDS
    os.utime(users_root / orphan_provider_id, (backdate_to, backdate_to))


def test_migrate_endpoint_returns_200_and_archives_to_merged(
    monkeypatch, fake_users_root, identity_aliases_path
):
    """The migrate happy path 200s and renames the orphan dir to ``.merged-<ts>/``.

    PRD §1.2 row 7 (response shape) + §4.2 (the orphan dir is MOVED to
    ``<orphan>.merged-<ts>/``, never deleted — preserved for support / undo). The
    original ``users/gitlab:7891011/`` MUST be gone so a later "Sign in with
    GitLab" cannot land on the now-migrated state, and the archive sibling MUST
    still hold the orphan's data.
    """
    _seed_orphan_migratable_payload(fake_users_root, GITLAB_CANONICAL)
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
            'strategy': 'migrate_into_current',
        },
    )

    assert resp.status_code == 200, resp.text
    body = resp.json()
    assert body['canonical_user_id'] == GITHUB_CANONICAL
    archived = body['orphan_archived_to']
    assert archived.startswith(f'{GITLAB_CANONICAL}.merged-')

    # Orphan dir moved out of the way; archive preserved with its data.
    assert not (fake_users_root / GITLAB_CANONICAL).exists()
    archived_dir = fake_users_root / archived
    assert archived_dir.is_dir()
    assert (
        archived_dir / 'chats' / 'conv-migrate-fixture' / 'message.json'
    ).read_text(encoding='utf-8') == '{"role": "user", "content": "from orphan"}\n'


def test_migrate_endpoint_migrates_data_and_writes_alias_and_tokens(
    monkeypatch, fake_users_root, identity_aliases_path
):
    """The migrate flow lands orphan data on the caller + writes alias + tokens.

    AC-8 ("actually migrates per §4"): after the migrate, the caller's canonical
    dir carries the orphan's chat conversation (§4.1 chat copy), the orphan-only
    settings key (§4.1 diff-merge), and the orphan rule (§4.1 rules union). The
    identity-critical alias row ``gitlab:7891011 → github:42229769`` is written
    (PRD §2.3 step 4a / §9), and the orphan's provider-token block is carried
    onto the caller (§4.1).
    """
    block = _seed_orphan_provider_token(GITLAB_CANONICAL)
    _seed_orphan_migratable_payload(fake_users_root, GITLAB_CANONICAL)
    _write_pending_row(fake_users_root, GITHUB_CANONICAL, GITLAB_CANONICAL)
    _backdate_orphan_dir(fake_users_root, GITLAB_CANONICAL)

    client = _build_client(monkeypatch)
    jwt = _mint_canonical_jwt(GITHUB_CANONICAL, TEST_JWT_SECRET)
    resp = client.post(
        '/api/v1/auth/linked-providers/merge',
        headers={'authorization': f'Bearer {jwt}'},
        json={
            'orphan_provider_id': GITLAB_CANONICAL,
            'strategy': 'migrate_into_current',
        },
    )
    assert resp.status_code == 200, resp.text

    canonical_dir = fake_users_root / GITHUB_CANONICAL
    # §4.1 chat copy — the orphan conversation now lives under the caller.
    assert (
        canonical_dir / 'chats' / 'conv-migrate-fixture' / 'message.json'
    ).read_text(encoding='utf-8') == '{"role": "user", "content": "from orphan"}\n'
    # §4.1 settings diff-merge — the orphan-only key is copied in.
    canonical_settings = json.loads(
        (canonical_dir / 'settings.json').read_text(encoding='utf-8')
    )
    assert canonical_settings['orphan_theme'] == 'dark'
    # §4.1 rules union — the orphan rule coexists under the caller.
    assert (
        canonical_dir / 'rules' / 'orphan-rule.md'
    ).read_text(encoding='utf-8') == '# orphan rule\n'

    # PRD §2.3 step 4a — the identity-critical alias row points orphan → caller.
    row = identity_aliases.IdentityAliasStore(identity_aliases_path).lookup(
        GITLAB_CANONICAL
    )
    assert row is not None
    assert row.provider_id == GITLAB_CANONICAL
    assert row.canonical == GITHUB_CANONICAL

    # §4.1 — the orphan provider's token block is carried onto the caller.
    tokens = provider_token_store.read(GITHUB_CANONICAL)
    assert tokens.get('gitlab') == block


def test_migrate_endpoint_clears_pending_row(
    monkeypatch, fake_users_root, identity_aliases_path
):
    """The resolved orphan row is dropped from the caller's ``pending_merges.json``.

    PRD §2.3 MERGE PATH step 5 — shared finalisation with the abandon strategy:
    clearing the row prevents the Flutter client from re-prompting about a
    conflict that has just been resolved (and blocks a racing second POST).
    """
    _seed_orphan_migratable_payload(fake_users_root, GITLAB_CANONICAL)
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
            'strategy': 'migrate_into_current',
        },
    )
    assert resp.status_code == 200, resp.text

    remaining = json.loads(pending_path.read_text(encoding='utf-8'))
    assert remaining['pending'] == {}
