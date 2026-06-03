"""Lifecycle + isolation tests for the conversation git-conflict surface.

PRD: ``.ralph/prd.md`` (GoCode Notify Pull-Before-Push + AI-Solve) §4 (the
persisted ``conversation_conflict`` record), §7 (``GET /api/v1/git/conflict`` +
``POST /api/v1/git/conflict/acknowledge``), plus the ``git_conflict`` push kind
(error-class, honours quiet hours) added to the Notify/dispatcher schema.

Covers, per the tracker line ("record lifecycle, isolation, acknowledge"):
- **record lifecycle** — ``record_conflict`` upserts an ``open`` row; the GET
  surface returns it; acknowledge flips it to ``acknowledged`` and the GET then
  reads as none; a re-aborted push re-opens the same conversation's row (dedup).
- **isolation** — user B cannot read (reads as none) or acknowledge (404) user
  A's conflict; ``extra="forbid"`` rejects a smuggled field with 422.
- **acknowledge** — the status transition + idempotency.
- **the git_conflict kind** — present in the settings schema (per-kind toggle,
  defaults on) and the dispatcher's ACCEPTED (not CANONICAL) kind set.
"""
from __future__ import annotations

from datetime import datetime, timezone
from pathlib import Path
from typing import Optional

import pytest

pytest.importorskip("fastapi")
pytest.importorskip("sqlalchemy")

from fastapi import FastAPI  # noqa: E402
from fastapi.testclient import TestClient  # noqa: E402

from openhands.server.push import conflict_routes  # noqa: E402
from openhands.server.push import notify_routes  # noqa: E402
from openhands.server.push import routes as push_routes  # noqa: E402
from openhands.server.push.conflict_routes import (  # noqa: E402
    record_conflict,
    _acknowledge_conflict,
    _get_active_conflict,
)
from openhands.server.push.models import (  # noqa: E402
    CONFLICT_STATUS_ACKNOWLEDGED,
    CONFLICT_STATUS_OPEN,
    AgentApiKey,
    ConversationConflict,
    hash_api_key,
    init_db,
    make_engine,
    make_session_factory,
)


# --------------------------------------------------------------------------
# Fixtures / helpers
# --------------------------------------------------------------------------


class _FakeUserAuth:
    def __init__(self, user_id: Optional[str]) -> None:
        self._uid = user_id

    async def get_user_id(self) -> Optional[str]:
        return self._uid


def _make_session_factory(tmp_path: Path):
    engine = make_engine(str(tmp_path / "conversation-conflict.db"))
    init_db(engine)
    return make_session_factory(engine)


def _seed_key(session_factory, user_id: str, key_id: str, plaintext: str) -> None:
    now = datetime.now(timezone.utc)
    with session_factory() as session, session.begin():
        session.add(
            AgentApiKey(
                id=key_id,
                key_hash=hash_api_key(plaintext),
                user_id=user_id,
                label="laptop",
                created_at=now,
            )
        )


_GCK_A = "Bearer gck_useraaaaaa"
_GCK_B = "Bearer gck_userbbbbbb"


def _seed_two_user_keys(session_factory) -> None:
    _seed_key(session_factory, "user-a", "key-a", "gck_useraaaaaa")
    _seed_key(session_factory, "user-b", "key-b", "gck_userbbbbbb")


def _make_client(monkeypatch, session_factory) -> TestClient:
    # The conflict endpoints authenticate via the shared dual-auth dependency in
    # notify_routes; for a no-gck JWT fallback we monkeypatch get_user_auth there.
    async def _fake_get_user_auth(request):  # noqa: ARG001
        return _FakeUserAuth(None)

    monkeypatch.setattr(notify_routes, "get_user_auth", _fake_get_user_auth)

    app = FastAPI()
    app.include_router(conflict_routes.conflict_router)
    app.dependency_overrides[push_routes.get_session_factory] = (
        lambda: session_factory
    )
    return TestClient(app)


# --------------------------------------------------------------------------
# Store-level record lifecycle
# --------------------------------------------------------------------------


def test_record_then_get_then_acknowledge_lifecycle(tmp_path):
    session_factory = _make_session_factory(tmp_path)

    rec = record_conflict(
        session_factory,
        user_id="user-a",
        conversation_id="conv-1",
        repo_key="repo123",
        branch="feature",
        remote="origin",
        conflicting_files=["a.py", "b.py"],
    )
    assert rec.status == CONFLICT_STATUS_OPEN
    assert rec.conflicting_files == ["a.py", "b.py"]
    assert rec.branch == "feature"

    active = _get_active_conflict(session_factory, "user-a", "conv-1")
    assert active is not None
    assert active.status == CONFLICT_STATUS_OPEN

    acked = _acknowledge_conflict(session_factory, "user-a", "conv-1")
    assert acked is not None
    assert acked.status == CONFLICT_STATUS_ACKNOWLEDGED

    # Acknowledged → cleared: the GET surface reads as none.
    assert _get_active_conflict(session_factory, "user-a", "conv-1") is None


def test_record_conflict_upserts_and_reopens(tmp_path):
    """A re-aborted push for the SAME conversation replaces + re-opens the row."""
    session_factory = _make_session_factory(tmp_path)
    record_conflict(
        session_factory,
        user_id="user-a",
        conversation_id="conv-1",
        conflicting_files=["a.py"],
    )
    _acknowledge_conflict(session_factory, "user-a", "conv-1")

    rec2 = record_conflict(
        session_factory,
        user_id="user-a",
        conversation_id="conv-1",
        branch="main",
        conflicting_files=["c.py", "d.py"],
    )
    assert rec2.status == CONFLICT_STATUS_OPEN
    assert rec2.conflicting_files == ["c.py", "d.py"]
    assert rec2.branch == "main"

    # Exactly one row — deduped on the conversation_id PK.
    with session_factory() as session:
        rows = session.query(ConversationConflict).all()
        assert len(rows) == 1
        assert rows[0].status == CONFLICT_STATUS_OPEN


def test_acknowledge_missing_returns_none(tmp_path):
    session_factory = _make_session_factory(tmp_path)
    assert _acknowledge_conflict(session_factory, "user-a", "nope") is None


# --------------------------------------------------------------------------
# HTTP surface — happy path + acknowledge
# --------------------------------------------------------------------------


def test_get_conflict_returns_record_then_null_after_acknowledge(tmp_path, monkeypatch):
    session_factory = _make_session_factory(tmp_path)
    _seed_two_user_keys(session_factory)
    record_conflict(
        session_factory,
        user_id="user-a",
        conversation_id="conv-1",
        repo_key="repo123",
        branch="feature",
        remote="origin",
        conflicting_files=["a.py", "b.py"],
    )
    client = _make_client(monkeypatch, session_factory)

    resp = client.get(
        "/api/v1/git/conflict",
        params={"conversation_id": "conv-1"},
        headers={"Authorization": _GCK_A},
    )
    assert resp.status_code == 200, resp.text
    conflict = resp.json()["conflict"]
    assert conflict is not None
    assert conflict["status"] == CONFLICT_STATUS_OPEN
    assert conflict["conflicting_files"] == ["a.py", "b.py"]
    assert conflict["branch"] == "feature"

    ack = client.post(
        "/api/v1/git/conflict/acknowledge",
        json={"conversation_id": "conv-1"},
        headers={"Authorization": _GCK_A},
    )
    assert ack.status_code == 200, ack.text
    assert ack.json()["status"] == CONFLICT_STATUS_ACKNOWLEDGED

    # Banner cleared after acknowledge.
    resp2 = client.get(
        "/api/v1/git/conflict",
        params={"conversation_id": "conv-1"},
        headers={"Authorization": _GCK_A},
    )
    assert resp2.status_code == 200
    assert resp2.json()["conflict"] is None


def test_get_conflict_null_when_none_exists(tmp_path, monkeypatch):
    session_factory = _make_session_factory(tmp_path)
    _seed_two_user_keys(session_factory)
    client = _make_client(monkeypatch, session_factory)

    resp = client.get(
        "/api/v1/git/conflict",
        params={"conversation_id": "unknown"},
        headers={"Authorization": _GCK_A},
    )
    assert resp.status_code == 200, resp.text
    assert resp.json()["conflict"] is None


def test_acknowledge_missing_conflict_404(tmp_path, monkeypatch):
    session_factory = _make_session_factory(tmp_path)
    _seed_two_user_keys(session_factory)
    client = _make_client(monkeypatch, session_factory)

    resp = client.post(
        "/api/v1/git/conflict/acknowledge",
        json={"conversation_id": "nope"},
        headers={"Authorization": _GCK_A},
    )
    assert resp.status_code == 404, resp.text


def test_acknowledge_extra_field_rejected_422(tmp_path, monkeypatch):
    session_factory = _make_session_factory(tmp_path)
    _seed_two_user_keys(session_factory)
    client = _make_client(monkeypatch, session_factory)

    resp = client.post(
        "/api/v1/git/conflict/acknowledge",
        json={"conversation_id": "conv-1", "user_id": "forged"},
        headers={"Authorization": _GCK_A},
    )
    assert resp.status_code == 422, resp.text


# --------------------------------------------------------------------------
# Per-user isolation
# --------------------------------------------------------------------------


def test_user_b_cannot_read_user_a_conflict(tmp_path, monkeypatch):
    session_factory = _make_session_factory(tmp_path)
    _seed_two_user_keys(session_factory)
    record_conflict(
        session_factory,
        user_id="user-a",
        conversation_id="conv-1",
        conflicting_files=["a.py"],
    )
    client = _make_client(monkeypatch, session_factory)

    resp = client.get(
        "/api/v1/git/conflict",
        params={"conversation_id": "conv-1"},
        headers={"Authorization": _GCK_B},
    )
    assert resp.status_code == 200, resp.text
    assert resp.json()["conflict"] is None


def test_user_b_cannot_acknowledge_user_a_conflict(tmp_path, monkeypatch):
    session_factory = _make_session_factory(tmp_path)
    _seed_two_user_keys(session_factory)
    record_conflict(
        session_factory,
        user_id="user-a",
        conversation_id="conv-1",
        conflicting_files=["a.py"],
    )
    client = _make_client(monkeypatch, session_factory)

    resp = client.post(
        "/api/v1/git/conflict/acknowledge",
        json={"conversation_id": "conv-1"},
        headers={"Authorization": _GCK_B},
    )
    assert resp.status_code == 404, resp.text

    # User A's record is untouched — still open.
    assert (
        _get_active_conflict(session_factory, "user-a", "conv-1").status
        == CONFLICT_STATUS_OPEN
    )


def test_unauthenticated_request_401(tmp_path, monkeypatch):
    session_factory = _make_session_factory(tmp_path)
    _seed_two_user_keys(session_factory)
    client = _make_client(monkeypatch, session_factory)

    resp = client.get(
        "/api/v1/git/conflict", params={"conversation_id": "conv-1"}
    )
    assert resp.status_code == 401, resp.text


# --------------------------------------------------------------------------
# The git_conflict push kind (schema + dispatcher)
# --------------------------------------------------------------------------


def test_git_conflict_kind_in_settings_schema():
    from openhands.server.push.notify_settings_schema import (
        default_settings,
        validate_settings,
    )

    assert default_settings()["kinds"]["git_conflict"] is True
    # Per-kind toggle round-trips through the validator.
    validated = validate_settings({"kinds": {"git_conflict": False}})
    assert validated["kinds"]["git_conflict"] is False


def test_git_conflict_kind_in_dispatcher_accepted_not_canonical():
    from openhands.server.push.dispatcher import (
        ACCEPTED_KINDS,
        CANONICAL_KINDS,
        CONFLICT_KIND_COPY,
        CONFLICT_KINDS,
    )

    assert "git_conflict" in CONFLICT_KINDS
    assert CONFLICT_KINDS <= ACCEPTED_KINDS
    assert CONFLICT_KINDS.isdisjoint(CANONICAL_KINDS)
    assert set(CONFLICT_KIND_COPY) == set(CONFLICT_KINDS)
