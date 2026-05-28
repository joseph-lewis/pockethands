"""T-LE-S25 — POST /api/v1/auth/linked-providers/merge refuses a recently-active orphan.

PRD §1.3 failure-mode contract (``.ralph/prd.md`` — *Login With Either (GitHub
OR GitLab, with Identity Aliasing)*):

> **Merge endpoint called with ``orphan_provider_id`` that has been signed-in to
> within the last 5 minutes** → **409** with ``{"reason":
> "orphan_recently_active", "last_seen_at": "..."}``. […] Prevents an attacker
> from "stealing" a live account by linking it as their orphan.

T-LE-S21 implemented the gate as MERGE PATH step 4 (``linked_providers.py``):
after the pending-conflict / orphan-dir-present / not-aliased-elsewhere guards,
it compares the orphan dir's mtime against ``RECENTLY_ACTIVE_WINDOW_SECONDS``
(300s — the activity proxy, see the module comment) and returns 409 when the
orphan was touched inside the window. The happy-path abandon/migrate suites
(``test_merge_abandon.py`` / ``test_merge_migrate.py``) deliberately *backdate*
the orphan dir 10 minutes to clear this gate; this module does the OPPOSITE — it
marks the orphan dir freshly active and pins the refusal:

* the 409 status + ``reason: orphan_recently_active`` body (both link
  directions — the gate is provider-agnostic);
* the ``last_seen_at`` field is present and well-formed (the merge UI surfaces
  "Wait 5 minutes or have the orphan device sign out first.");
* the gate fires for ``migrate_into_current`` too — it lives BEFORE the strategy
  branch (step 4 vs step 5), so it is not abandon-specific;
* the refusal has NO side effects — the orphan dir is NOT renamed/archived, NO
  alias row is written, and the pending conflict row is NOT cleared (the user
  can retry after the window elapses, §9 live-account footgun).

Auth + seeding idiom mirrors ``test_merge_abandon.py`` (the sibling happy-path
suite): a header-only Bearer-decoder fake stands in for upstream
``get_user_auth`` and the pending row is written directly to
``pending_merges.json`` in the canonical on-disk shape — the merge endpoint only
reads ``pending[orphan_provider_id]`` to confirm a conflict exists.
"""
from __future__ import annotations

import json
import os
import time
from datetime import datetime, timezone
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
)

#: The two ``fake_users_root``-seeded canonicals (conftest constants, redeclared
#: per the sibling-module redeclare-don't-import convention). Each is a REAL
#: account on disk; in each test direction one plays the caller (canonical) and
#: the other plays the recently-active orphan whose merge must be refused.
GITHUB_CANONICAL = 'github:42229769'
GITLAB_CANONICAL = 'gitlab:7891011'

#: HS256 secret the conftest installs as ``OPENHANDS_JWT_SECRET`` — the test JWTs
#: are signed with it so the Bearer-decoder fake accepts them.
TEST_JWT_SECRET = 'ralph-test-jwt-secret-not-a-real-deploy-secret'

#: Seconds in the PAST to set the orphan dir mtime so it lands clearly INSIDE the
#: §1.3 window (``RECENTLY_ACTIVE_WINDOW_SECONDS=300``). 60s = "signed in a minute
#: ago" — unambiguously recent, with enough headroom that test-host clock jitter
#: cannot push it past 300s.
RECENT_ACTIVITY_SECONDS = 60


# ─── Auth-stub plumbing (mirrors test_merge_abandon.py) ──────────────────────


class _FakeUserAuth:
    """Minimal stand-in for upstream ``UserAuth`` that returns a fixed user_id."""

    def __init__(self, user_id: Optional[str]) -> None:
        self._uid = user_id

    async def get_user_id(self) -> Optional[str]:
        return self._uid


def _decoding_fake_get_user_auth(secret: str):
    """Return a fake ``get_user_auth`` that decodes the Bearer header only.

    The merge endpoint's ``_require_user_id`` short-circuits to 401 when the
    ``Authorization`` header is missing, so this fake refuses anything that is
    not a ``Bearer <jwt>`` it can decode with ``secret``. Duplicated from the
    sibling merge suite (the two test trees are not packages — no shared helper).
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


# ─── Fixture seeders ─────────────────────────────────────────────────────────


def _write_pending_row(
    users_root: Path,
    canonical: str,
    orphan_provider_id: str,
) -> Path:
    """Write the canonical-user's ``pending_merges.json`` with one conflict row.

    Mirrors the on-disk shape the link callbacks produce (PRD §2.3 LINK PATH step
    3c). The merge endpoint's ``_read_pending_entry`` indexes
    ``pending[<orphan_id>]`` so the row must live at that key for the conflict to
    be recognised — without it the endpoint 404s on step 1 before ever reaching
    the recently-active gate this module exercises. Returns the file path so the
    no-side-effects assertion can confirm the row is NOT cleared on refusal.
    """
    user_dir = users_root / canonical
    user_dir.mkdir(parents=True, exist_ok=True, mode=0o700)
    pending_path = user_dir / 'pending_merges.json'
    doc = {
        'version': 1,
        'pending': {
            orphan_provider_id: {
                'orphan_provider_id': orphan_provider_id,
                'orphan_chats': 0,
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


def _mark_orphan_recently_active(users_root: Path, orphan_provider_id: str) -> float:
    """Set the orphan dir mtime to ``RECENT_ACTIVITY_SECONDS`` ago (inside the window).

    The §1.3 guard uses the orphan dir mtime as the activity proxy (there is no
    per-sign-in last-seen marker in the overlay yet — see the
    ``RECENTLY_ACTIVE_WINDOW_SECONDS`` module comment). Setting it to a minute ago
    simulates the orphan device having just signed in. Returns the epoch it was
    set to so the ``last_seen_at`` assertion can sanity-check the rendered value.
    """
    recent = time.time() - RECENT_ACTIVITY_SECONDS
    os.utime(users_root / orphan_provider_id, (recent, recent))
    return recent


# ─── GitHub-primary direction: github:42229769 refuses recently-active gitlab orphan ─


def test_gitlab_orphan_recently_active_returns_409(
    monkeypatch, fake_users_root, identity_aliases_path
):
    """A merge against a just-active GitLab orphan is refused 409 (PRD §1.3).

    Caller ``github:42229769`` has an outstanding conflict for orphan
    ``gitlab:7891011`` but the orphan dir was touched 60s ago — inside the
    5-minute window — so the endpoint returns 409 ``orphan_recently_active``
    instead of proceeding to abandon. Stops an attacker from folding a live
    account into theirs while the victim is still signed in (§9 footgun table).
    """
    _write_pending_row(fake_users_root, GITHUB_CANONICAL, GITLAB_CANONICAL)
    _mark_orphan_recently_active(fake_users_root, GITLAB_CANONICAL)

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

    assert resp.status_code == 409, resp.text
    assert resp.json()['reason'] == 'orphan_recently_active'


def test_gitlab_orphan_recently_active_reports_last_seen_at(
    monkeypatch, fake_users_root, identity_aliases_path
):
    """The 409 body carries a well-formed ``last_seen_at`` (PRD §1.3 body shape).

    The merge UI surfaces this so the user knows how long to wait ("Wait 5
    minutes or have the orphan device sign out first."). It must be present and
    parse as the overlay's ``YYYY-MM-DDTHH:MM:SSZ`` UTC shape, and reflect the
    recent activity (not some default/zero epoch).
    """
    _write_pending_row(fake_users_root, GITHUB_CANONICAL, GITLAB_CANONICAL)
    recent_epoch = _mark_orphan_recently_active(fake_users_root, GITLAB_CANONICAL)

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

    assert resp.status_code == 409, resp.text
    last_seen_at = resp.json()['last_seen_at']
    parsed = datetime.strptime(last_seen_at, '%Y-%m-%dT%H:%M:%SZ').replace(
        tzinfo=timezone.utc
    )
    # The rendered instant must match the mtime we set (truncated to whole
    # seconds by the ISO formatter), proving last_seen_at derives from the
    # orphan's activity rather than a placeholder.
    assert parsed.timestamp() == pytest.approx(float(int(recent_epoch)), abs=1.0)


def test_gitlab_orphan_recently_active_has_no_side_effects(
    monkeypatch, fake_users_root, identity_aliases_path
):
    """A refused merge leaves the orphan, alias table, and pending row untouched.

    PRD §1.3 — the guard rejects BEFORE step 5, so nothing identity-critical is
    mutated: the orphan dir is NOT renamed to ``<orphan>.orphan-<ts>/`` (so a
    real "Sign in with GitLab" still lands on the live account), NO alias row is
    written (the orphan keeps its own canonical identity), and the pending
    conflict row is preserved so the user can retry once the window elapses.
    """
    pending_path = _write_pending_row(
        fake_users_root, GITHUB_CANONICAL, GITLAB_CANONICAL
    )
    _mark_orphan_recently_active(fake_users_root, GITLAB_CANONICAL)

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
    assert resp.status_code == 409, resp.text

    # Orphan dir still at its original path; no ``.orphan-<ts>`` sibling created.
    assert (fake_users_root / GITLAB_CANONICAL).is_dir()
    archived_siblings = [
        p.name
        for p in fake_users_root.iterdir()
        if p.name.startswith(f'{GITLAB_CANONICAL}.orphan-')
    ]
    assert archived_siblings == []

    # No alias row written — the orphan keeps its own canonical identity.
    row = identity_aliases.IdentityAliasStore(identity_aliases_path).lookup(
        GITLAB_CANONICAL
    )
    assert row is None

    # Pending conflict row preserved so the user can retry after the window.
    remaining = json.loads(pending_path.read_text(encoding='utf-8'))
    assert GITLAB_CANONICAL in remaining['pending']


def test_gitlab_orphan_recently_active_blocks_migrate_strategy_too(
    monkeypatch, fake_users_root, identity_aliases_path
):
    """The recently-active gate is strategy-agnostic — it precedes the branch.

    MERGE PATH step 4 (the recently-active guard) runs BEFORE step 5 (the
    abandon/migrate branch), so ``strategy=migrate_into_current`` is refused with
    the same 409 ``orphan_recently_active``. This pins that the high-risk migrate
    path cannot be used to side-step the live-account guard.
    """
    _write_pending_row(fake_users_root, GITHUB_CANONICAL, GITLAB_CANONICAL)
    _mark_orphan_recently_active(fake_users_root, GITLAB_CANONICAL)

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

    assert resp.status_code == 409, resp.text
    assert resp.json()['reason'] == 'orphan_recently_active'


# ─── GitLab-primary direction: gitlab:7891011 refuses recently-active github orphan ─


def test_github_orphan_recently_active_returns_409(
    monkeypatch, fake_users_root, identity_aliases_path
):
    """Symmetric refusal — caller ``gitlab:7891011`` vs recently-active github orphan.

    Proves the gate does not special-case the primary provider: the same 409
    ``orphan_recently_active`` fires when a GitLab-primary user tries to abandon
    a just-active ``github:42229769`` orphan.
    """
    _write_pending_row(fake_users_root, GITLAB_CANONICAL, GITHUB_CANONICAL)
    _mark_orphan_recently_active(fake_users_root, GITHUB_CANONICAL)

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

    assert resp.status_code == 409, resp.text
    assert resp.json()['reason'] == 'orphan_recently_active'
