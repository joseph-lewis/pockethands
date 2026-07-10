"""T8 — minimum-duration toggle must actually gate pushes (server-side).

Covers: below-threshold non-critical kind suppressed, at/above-threshold
dispatched, ``min_duration_seconds`` of 0 (default) never suppresses,
critical/error-class kinds bypass the gate, malformed/absent value fails open,
and ``turn_duration_seconds=None`` (caller didn't measure) never suppresses.

Mirrors ``test_dispatcher_quiet_hours.py``'s in-memory-SQLite harness.
"""
from __future__ import annotations

import json
from datetime import datetime, timezone
from pathlib import Path
from typing import Any
from unittest.mock import AsyncMock

import pytest

pytest.importorskip("sqlalchemy")

from sqlalchemy import create_engine
from sqlalchemy.orm import sessionmaker
from sqlalchemy.pool import StaticPool

from openhands.server.push.config import PushConfig
from openhands.server.push.dispatcher import PushDispatcher
from openhands.server.push.models import Base, NotifySettings


def _make_session_factory():
    engine = create_engine(
        "sqlite://",
        connect_args={"check_same_thread": False},
        poolclass=StaticPool,
    )
    Base.metadata.create_all(engine)
    return sessionmaker(bind=engine)


def _seed_settings(session_factory, user_id: str, settings: dict[str, Any]) -> None:
    with session_factory() as session:
        session.merge(
            NotifySettings(
                user_id=user_id,
                settings_json=json.dumps(settings),
                updated_by="test",
            )
        )
        session.commit()


def _make_dispatcher(session_factory) -> PushDispatcher:
    fcm = AsyncMock()
    fcm.send = AsyncMock(return_value={"name": "projects/x/messages/1"})
    config = PushConfig(
        db_path=Path("/tmp/test-push-min-duration.db"),  # noqa: S108 — never touched
        service_account_path=None,
        service_account={
            "project_id": "test-project",
            "private_key": "PEM",
            "client_email": "svc@test.iam.gserviceaccount.com",
        },
    )
    return PushDispatcher(
        config=config,
        fcm_client=fcm,
        session_factory=session_factory,
        sleep=AsyncMock(),
    )


@pytest.mark.asyncio
async def test_below_threshold_suppressed() -> None:
    sf = _make_session_factory()
    _seed_settings(sf, "u1", {"min_duration_seconds": 30})
    d = _make_dispatcher(sf)
    n = await d.send_for_event(
        user_id="u1",
        conversation_id="c1",
        kind="loop_completed",
        turn_duration_seconds=5.0,
    )
    assert n == 0


@pytest.mark.asyncio
async def test_at_threshold_dispatched() -> None:
    sf = _make_session_factory()
    _seed_settings(sf, "u1", {"min_duration_seconds": 30})
    d = _make_dispatcher(sf)
    n = await d.send_for_event(
        user_id="u1",
        conversation_id="c1",
        kind="loop_completed",
        turn_duration_seconds=30.0,
    )
    assert n == 1


@pytest.mark.asyncio
async def test_above_threshold_dispatched() -> None:
    sf = _make_session_factory()
    _seed_settings(sf, "u1", {"min_duration_seconds": 30})
    d = _make_dispatcher(sf)
    n = await d.send_for_event(
        user_id="u1",
        conversation_id="c1",
        kind="loop_completed",
        turn_duration_seconds=120.0,
    )
    assert n == 1


@pytest.mark.asyncio
async def test_zero_default_never_suppressed() -> None:
    sf = _make_session_factory()
    _seed_settings(sf, "u1", {"min_duration_seconds": 0})
    d = _make_dispatcher(sf)
    n = await d.send_for_event(
        user_id="u1",
        conversation_id="c1",
        kind="loop_completed",
        turn_duration_seconds=0.0,
    )
    assert n == 1


@pytest.mark.asyncio
async def test_critical_kind_bypasses_min_duration() -> None:
    sf = _make_session_factory()
    _seed_settings(sf, "u1", {"min_duration_seconds": 300})
    d = _make_dispatcher(sf)
    n = await d.send_for_event(
        user_id="u1",
        conversation_id="c1",
        kind="error",
        turn_duration_seconds=1.0,
    )
    assert n == 1


@pytest.mark.asyncio
async def test_none_duration_never_suppressed() -> None:
    # Caller that doesn't measure elapsed time passes None -> gate is skipped
    # entirely (backward-compatible, no regression for legacy call sites).
    sf = _make_session_factory()
    _seed_settings(sf, "u1", {"min_duration_seconds": 300})
    d = _make_dispatcher(sf)
    n = await d.send_for_event(
        user_id="u1",
        conversation_id="c1",
        kind="loop_completed",
        turn_duration_seconds=None,
    )
    assert n == 1


@pytest.mark.asyncio
async def test_malformed_value_fails_open() -> None:
    sf = _make_session_factory()
    _seed_settings(sf, "u1", {"min_duration_seconds": "not-a-number"})
    d = _make_dispatcher(sf)
    n = await d.send_for_event(
        user_id="u1",
        conversation_id="c1",
        kind="loop_completed",
        turn_duration_seconds=1.0,
    )
    assert n == 1


@pytest.mark.asyncio
async def test_no_settings_row_fails_open() -> None:
    sf = _make_session_factory()
    d = _make_dispatcher(sf)
    n = await d.send_for_event(
        user_id="unseen",
        conversation_id="c1",
        kind="loop_completed",
        turn_duration_seconds=1.0,
    )
    assert n == 1
