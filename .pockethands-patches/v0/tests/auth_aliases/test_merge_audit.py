"""T-LE-S26 / PRD §4.3 — the ``merge_audit.jsonl`` append-only audit writer.

PRD §4.3 (``.ralph/prd.md`` — *Login With Either (GitHub OR GitLab, with Identity
Aliasing)*): "Every merge appends a JSON line to ``~/.openhands/merge_audit.jsonl``
… The log file is append-only, file-locked on write, never read by the running
code (audit trail only)." This module pins that writer at two layers:

* **Unit tests** drive ``linked_providers._write_merge_audit`` directly: the row is
  well-formed (the §4.3 core fields present + correctly typed), a migrate carries
  the per-item migration stats folded in while an abandon carries none, writes are
  append-only (two calls ⇒ two ordered lines), and the file is owner-only (0o600).
  The path-resolution test pins that the log is a GLOBAL sibling of
  ``identity_aliases.json`` (NOT under any per-user dir, §4.3 / §2.4).
* **Endpoint integration tests** drive the full ``POST /merge`` flow for BOTH
  strategies and assert a well-formed row lands on disk with the right ``strategy``
  and ``orphan_archived_to`` (matching the 200 body), and that the migrate row
  carries the migration counts while the abandon row does not.

The endpoint auth idiom mirrors ``test_merge_migrate.py`` / ``test_merge_abandon.py``
(a header-only Bearer-decoder fake monkeypatched over
``linked_providers.get_user_auth``); the canonical comes from the JWT ``sub`` only.
"""
from __future__ import annotations

import json
import os
import stat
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
    linked_providers,
    provider_token_store,
)

#: The two ``fake_users_root``-seeded canonicals (GitHub caller / GitLab orphan).
GITHUB_CANONICAL = 'github:42229769'
GITLAB_CANONICAL = 'gitlab:7891011'

#: HS256 secret the conftest installs as ``OPENHANDS_JWT_SECRET`` (redeclared per
#: the sibling-module redeclare-don't-import convention).
TEST_JWT_SECRET = 'ralph-test-jwt-secret-not-a-real-deploy-secret'

#: Seconds to backdate the orphan dir mtime so the §1.3 ``orphan_recently_active``
#: guard (``RECENTLY_ACTIVE_WINDOW_SECONDS=300``) is cleanly cleared.
ORPHAN_BACKDATE_SECONDS = 600

#: The six core §4.3 fields every row carries regardless of strategy.
_CORE_AUDIT_KEYS = {
    'ts',
    'canonical',
    'orphan',
    'strategy',
    'initiated_by_jwt_iat',
    'orphan_archived_to',
}


# ─── Unit tests: the writer in isolation ────────────────────────────────────


def test_merge_audit_path_is_global_sibling_of_alias_table(fake_openhands_home):
    """The audit log lives at ``~/.openhands/merge_audit.jsonl`` — NOT per-user (§4.3).

    It must be a sibling of ``identity_aliases.json`` (``_users_root().parent``) so
    it rides the same persisted-volume override and is never scoped to one user's
    dir (which would defeat its cross-user audit purpose).
    """
    audit_path = linked_providers._merge_audit_path()
    assert audit_path.name == 'merge_audit.jsonl'
    assert audit_path.parent == provider_token_store._users_root().parent


def test_write_merge_audit_appends_well_formed_abandon_row(fake_openhands_home):
    """An abandon row carries exactly the §4.3 core fields, all correctly typed.

    No migration happened, so the migration-only counts (``chats_migrated`` …) must
    be ABSENT; the row is a single JSON object on one line.
    """
    linked_providers._write_merge_audit(
        canonical_user_id=GITHUB_CANONICAL,
        orphan_provider_id=GITLAB_CANONICAL,
        strategy='abandon_orphan',
        orphan_archived_to=f'{GITLAB_CANONICAL}.orphan-1779876600',
        initiated_by_jwt_iat=1779876543,
    )

    path = linked_providers._merge_audit_path()
    lines = path.read_text(encoding='utf-8').splitlines()
    assert len(lines) == 1
    row = json.loads(lines[0])
    assert set(row) == _CORE_AUDIT_KEYS
    assert row['canonical'] == GITHUB_CANONICAL
    assert row['orphan'] == GITLAB_CANONICAL
    assert row['strategy'] == 'abandon_orphan'
    assert row['initiated_by_jwt_iat'] == 1779876543
    assert row['orphan_archived_to'] == f'{GITLAB_CANONICAL}.orphan-1779876600'
    # The §2.4 ISO shape — parseable, UTC ``Z`` suffix.
    assert row['ts'].endswith('Z')
    time.strptime(row['ts'], '%Y-%m-%dT%H:%M:%SZ')


def test_write_merge_audit_folds_migration_stats_into_row(fake_openhands_home):
    """A migrate row folds the §4.1 per-item stats in alongside the core fields (§4.3).

    The §4.3 example row names ``chats_migrated`` / ``chats_collided`` /
    ``profiles_collided`` / ``settings_keys_merged`` / ``settings_keys_kept_canonical``
    — these come verbatim from the migration helpers' aggregated stats dict.
    """
    migration_stats = {
        'chats_migrated': 3,
        'chats_collided': 0,
        'settings_keys_merged': ['agent_settings.model', 'ui_pref.theme'],
        'settings_keys_kept_canonical': ['llm_api_keys'],
        'profiles_migrated': 2,
        'profiles_collided': ['openai-gpt-5'],
        'rules_migrated': 1,
        'rules_collided': [],
        'mcp_opt_ins_added': 4,
        'notifications_added': 0,
        'audit_entries_migrated': 0,
        'audit_entries_collided': [],
    }
    linked_providers._write_merge_audit(
        canonical_user_id=GITHUB_CANONICAL,
        orphan_provider_id=GITLAB_CANONICAL,
        strategy='migrate_into_current',
        orphan_archived_to=f'{GITLAB_CANONICAL}.merged-1779876600',
        initiated_by_jwt_iat=1779876543,
        migration_stats=migration_stats,
    )

    path = linked_providers._merge_audit_path()
    row = json.loads(path.read_text(encoding='utf-8').strip())
    # Core §4.3 fields present …
    assert _CORE_AUDIT_KEYS.issubset(row)
    assert row['strategy'] == 'migrate_into_current'
    # … plus every migration-stat key folded in verbatim.
    for key, value in migration_stats.items():
        assert row[key] == value


def test_write_merge_audit_is_append_only(fake_openhands_home):
    """Two writes ⇒ two ordered JSON lines; the first row is never clobbered (§4.3)."""
    linked_providers._write_merge_audit(
        canonical_user_id=GITHUB_CANONICAL,
        orphan_provider_id=GITLAB_CANONICAL,
        strategy='abandon_orphan',
        orphan_archived_to=f'{GITLAB_CANONICAL}.orphan-1',
        initiated_by_jwt_iat=111,
    )
    linked_providers._write_merge_audit(
        canonical_user_id=GITLAB_CANONICAL,
        orphan_provider_id=GITHUB_CANONICAL,
        strategy='migrate_into_current',
        orphan_archived_to=f'{GITHUB_CANONICAL}.merged-2',
        initiated_by_jwt_iat=222,
        migration_stats={'chats_migrated': 1, 'chats_collided': 0},
    )

    path = linked_providers._merge_audit_path()
    lines = path.read_text(encoding='utf-8').splitlines()
    assert len(lines) == 2
    first = json.loads(lines[0])
    second = json.loads(lines[1])
    assert first['orphan'] == GITLAB_CANONICAL
    assert first['strategy'] == 'abandon_orphan'
    assert first['initiated_by_jwt_iat'] == 111
    assert second['orphan'] == GITHUB_CANONICAL
    assert second['strategy'] == 'migrate_into_current'
    assert second['chats_migrated'] == 1


def test_write_merge_audit_tolerates_missing_jwt_iat(fake_openhands_home):
    """A ``None`` iat is written verbatim — the breadcrumb is best-effort (§4.3).

    The iat is informational; a token that omitted it must not break the row (the
    key stays present with a JSON ``null`` so the schema is stable for log readers).
    """
    linked_providers._write_merge_audit(
        canonical_user_id=GITHUB_CANONICAL,
        orphan_provider_id=GITLAB_CANONICAL,
        strategy='abandon_orphan',
        orphan_archived_to=f'{GITLAB_CANONICAL}.orphan-1',
        initiated_by_jwt_iat=None,
    )

    row = json.loads(
        linked_providers._merge_audit_path().read_text(encoding='utf-8').strip()
    )
    assert 'initiated_by_jwt_iat' in row
    assert row['initiated_by_jwt_iat'] is None


def test_write_merge_audit_file_is_owner_only(fake_openhands_home):
    """The audit log is created 0o600 — it records identity ids (privacy, §4.3)."""
    linked_providers._write_merge_audit(
        canonical_user_id=GITHUB_CANONICAL,
        orphan_provider_id=GITLAB_CANONICAL,
        strategy='abandon_orphan',
        orphan_archived_to=f'{GITLAB_CANONICAL}.orphan-1',
        initiated_by_jwt_iat=1,
    )
    mode = stat.S_IMODE(linked_providers._merge_audit_path().stat().st_mode)
    assert mode == 0o600


# ─── Endpoint auth plumbing (mirrors test_merge_migrate.py) ─────────────────


class _FakeUserAuth:
    """Minimal stand-in for upstream ``UserAuth`` that returns a fixed user_id."""

    def __init__(self, user_id: Optional[str]) -> None:
        self._uid = user_id

    async def get_user_id(self) -> Optional[str]:
        return self._uid


def _decoding_fake_get_user_auth(secret: str):
    """Return a fake ``get_user_auth`` that decodes the Bearer header only."""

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


def _mint_canonical_jwt(sub: str, secret: str, iat: int) -> str:
    """Sign an HS256 JWT with an explicit ``iat`` so the §4.3 breadcrumb is pinnable."""
    encoded = pyjwt.encode(
        {'sub': sub, 'iat': iat, 'exp': iat + 3600},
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


def _write_pending_row(
    users_root: Path, canonical: str, orphan_provider_id: str
) -> Path:
    """Write the caller's ``pending_merges.json`` with one outstanding conflict row."""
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


def _seed_orphan_provider_token(orphan_provider_id: str) -> None:
    """Write a fixture provider-token block on the orphan's ``provider_tokens.json``."""
    provider = orphan_provider_id.split(':', 1)[0]
    block = {
        'token': f'{provider}-orphan-access-token-fixture',
        'user_id': orphan_provider_id.split(':', 1)[1],
        'username': f'orphan-{provider}-user',
        'linked_at': '2026-05-28T14:05:00Z',
    }
    provider_token_store.set_provider_token(orphan_provider_id, provider, block)


def _seed_orphan_migratable_payload(
    users_root: Path, orphan_provider_id: str
) -> None:
    """Seed the orphan dir with a chat conversation so a migrate has work to do."""
    orphan_dir = users_root / orphan_provider_id
    conv = orphan_dir / 'chats' / 'conv-audit-fixture'
    conv.mkdir(parents=True, exist_ok=True)
    (conv / 'message.json').write_text(
        '{"role": "user", "content": "from orphan"}\n', encoding='utf-8'
    )


def _backdate_orphan_dir(users_root: Path, orphan_provider_id: str) -> None:
    """Push the orphan dir mtime past the §1.3 ``orphan_recently_active`` window."""
    backdate_to = time.time() - ORPHAN_BACKDATE_SECONDS
    os.utime(users_root / orphan_provider_id, (backdate_to, backdate_to))


# ─── Endpoint integration tests ─────────────────────────────────────────────


def test_merge_abandon_endpoint_writes_audit_row(
    monkeypatch, fake_users_root, identity_aliases_path
):
    """A successful abandon merge appends one well-formed §4.3 row to the log.

    The row's ``strategy`` / ``canonical`` / ``orphan`` / ``orphan_archived_to``
    must match the resolved merge, the ``initiated_by_jwt_iat`` must echo the
    caller JWT's ``iat``, and no migration counts are present (abandon migrates
    nothing).
    """
    iat = int(time.time())
    _seed_orphan_provider_token(GITLAB_CANONICAL)
    _write_pending_row(fake_users_root, GITHUB_CANONICAL, GITLAB_CANONICAL)
    _backdate_orphan_dir(fake_users_root, GITLAB_CANONICAL)

    client = _build_client(monkeypatch)
    token = _mint_canonical_jwt(GITHUB_CANONICAL, TEST_JWT_SECRET, iat)
    resp = client.post(
        '/api/v1/auth/linked-providers/merge',
        headers={'authorization': f'Bearer {token}'},
        json={
            'orphan_provider_id': GITLAB_CANONICAL,
            'strategy': 'abandon_orphan',
        },
    )
    assert resp.status_code == 200, resp.text
    archived = resp.json()['orphan_archived_to']

    audit_path = linked_providers._merge_audit_path()
    lines = audit_path.read_text(encoding='utf-8').splitlines()
    assert len(lines) == 1
    row = json.loads(lines[0])
    assert row['strategy'] == 'abandon_orphan'
    assert row['canonical'] == GITHUB_CANONICAL
    assert row['orphan'] == GITLAB_CANONICAL
    assert row['orphan_archived_to'] == archived
    assert row['initiated_by_jwt_iat'] == iat
    # Abandon migrated nothing — the migrate-only stat keys must be absent.
    assert 'chats_migrated' not in row


def test_merge_migrate_endpoint_writes_audit_row_with_stats(
    monkeypatch, fake_users_root, identity_aliases_path
):
    """A successful migrate merge logs a row carrying the §4.1 migration counts (§4.3).

    The row's ``strategy`` is ``migrate_into_current`` and it carries the
    per-item counts the migration helpers returned — at minimum the seeded
    conversation shows up as ``chats_migrated == 1``.
    """
    iat = int(time.time())
    _seed_orphan_provider_token(GITLAB_CANONICAL)
    _seed_orphan_migratable_payload(fake_users_root, GITLAB_CANONICAL)
    _write_pending_row(fake_users_root, GITHUB_CANONICAL, GITLAB_CANONICAL)
    _backdate_orphan_dir(fake_users_root, GITLAB_CANONICAL)

    client = _build_client(monkeypatch)
    token = _mint_canonical_jwt(GITHUB_CANONICAL, TEST_JWT_SECRET, iat)
    resp = client.post(
        '/api/v1/auth/linked-providers/merge',
        headers={'authorization': f'Bearer {token}'},
        json={
            'orphan_provider_id': GITLAB_CANONICAL,
            'strategy': 'migrate_into_current',
        },
    )
    assert resp.status_code == 200, resp.text
    archived = resp.json()['orphan_archived_to']

    audit_path = linked_providers._merge_audit_path()
    lines = audit_path.read_text(encoding='utf-8').splitlines()
    assert len(lines) == 1
    row = json.loads(lines[0])
    assert row['strategy'] == 'migrate_into_current'
    assert row['canonical'] == GITHUB_CANONICAL
    assert row['orphan'] == GITLAB_CANONICAL
    assert row['orphan_archived_to'] == archived
    assert row['initiated_by_jwt_iat'] == iat
    # The seeded conversation was migrated — the §4.1 counts are in the row.
    assert row['chats_migrated'] == 1
    assert row['chats_collided'] == 0


def test_failed_merge_writes_no_audit_row(
    monkeypatch, fake_users_root, identity_aliases_path
):
    """A 404 (no outstanding conflict) leaves the audit log untouched (§4.3).

    The audit row is written only on a SUCCESSFUL merge — a pre-flight rejection
    (here: no ``pending_merges.json`` row) must not append anything.
    """
    client = _build_client(monkeypatch)
    token = _mint_canonical_jwt(GITHUB_CANONICAL, TEST_JWT_SECRET, int(time.time()))
    resp = client.post(
        '/api/v1/auth/linked-providers/merge',
        headers={'authorization': f'Bearer {token}'},
        json={
            'orphan_provider_id': GITLAB_CANONICAL,
            'strategy': 'abandon_orphan',
        },
    )
    assert resp.status_code == 404, resp.text
    assert not linked_providers._merge_audit_path().exists()
