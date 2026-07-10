"""BUGB-1 — quiet hours must actually gate pushes (server-side).

Covers: inside-window suppressed, outside-window dispatched, midnight-crossing
window, disabled → never suppressed, malformed block → fail-open (dispatch).
Critical/error-class kinds always bypass quiet hours.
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
    # StaticPool + check_same_thread=False: plain "sqlite://" hands out a FRESH
    # empty in-memory DB per connection checkout, so tables created via
    # create_all() vanish before the dispatcher's background-thread query runs.
    # StaticPool pins everything to one connection so the schema persists.
    engine = create_engine(
        "sqlite://",
        connect_args={"check_same_thread": False},
        poolclass=StaticPool,
    )
    Base.metadata.create_all(engine)
    return sessionmaker(bind=engine)


def _seed_settings(session_factory, user_id: str, quiet_hours: dict[str, Any]) -> None:
    with session_factory() as session:
        session.merge(
            NotifySettings(
                user_id=user_id,
                settings_json=json.dumps({"quiet_hours": quiet_hours}),
                updated_by="test",
            )
        )
        session.commit()


def _make_dispatcher(session_factory, *, now: datetime) -> PushDispatcher:
    fcm = AsyncMock()
    fcm.send = AsyncMock(return_value={"name": "projects/x/messages/1"})
    config = PushConfig(
        db_path=Path("/tmp/test-push-quiet-hours.db"),  # noqa: S108 — never touched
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
        now=lambda: now,
    )


@pytest.mark.asyncio
async def test_inside_window_suppressed() -> None:
    sf = _make_session_factory()
    _seed_settings(
        sf, "u1", {"enabled": True, "start": "22:00", "end": "23:00", "tz": "UTC"}
    )
    now = datetime(2026, 1, 1, 22, 30, tzinfo=timezone.utc)
    d = _make_dispatcher(sf, now=now)
    n = await d.send_for_event(user_id="u1", conversation_id="c1", kind="loop_completed")
    assert n == 0


@pytest.mark.asyncio
async def test_outside_window_dispatched() -> None:
    sf = _make_session_factory()
    _seed_settings(
        sf, "u1", {"enabled": True, "start": "22:00", "end": "23:00", "tz": "UTC"}
    )
    now = datetime(2026, 1, 1, 12, 0, tzinfo=timezone.utc)
    d = _make_dispatcher(sf, now=now)
    n = await d.send_for_event(user_id="u1", conversation_id="c1", kind="loop_completed")
    assert n == 1


@pytest.mark.asyncio
async def test_midnight_crossing_window_inside() -> None:
    sf = _make_session_factory()
    _seed_settings(
        sf, "u1", {"enabled": True, "start": "22:00", "end": "07:00", "tz": "UTC"}
    )
    now = datetime(2026, 1, 1, 2, 0, tzinfo=timezone.utc)
    d = _make_dispatcher(sf, now=now)
    n = await d.send_for_event(user_id="u1", conversation_id="c1", kind="loop_completed")
    assert n == 0


@pytest.mark.asyncio
async def test_midnight_crossing_window_outside() -> None:
    sf = _make_session_factory()
    _seed_settings(
        sf, "u1", {"enabled": True, "start": "22:00", "end": "07:00", "tz": "UTC"}
    )
    now = datetime(2026, 1, 1, 12, 0, tzinfo=timezone.utc)
    d = _make_dispatcher(sf, now=now)
    n = await d.send_for_event(user_id="u1", conversation_id="c1", kind="loop_completed")
    assert n == 1


@pytest.mark.asyncio
async def test_disabled_never_suppressed() -> None:
    sf = _make_session_factory()
    _seed_settings(
        sf, "u1", {"enabled": False, "start": "00:00", "end": "23:59", "tz": "UTC"}
    )
    now = datetime(2026, 1, 1, 12, 0, tzinfo=timezone.utc)
    d = _make_dispatcher(sf, now=now)
    n = await d.send_for_event(user_id="u1", conversation_id="c1", kind="loop_completed")
    assert n == 1


@pytest.mark.asyncio
async def test_malformed_block_fails_open() -> None:
    sf = _make_session_factory()
    _seed_settings(sf, "u1", {"enabled": True, "start": "not-a-time", "end": "23:00"})
    now = datetime(2026, 1, 1, 22, 30, tzinfo=timezone.utc)
    d = _make_dispatcher(sf, now=now)
    n = await d.send_for_event(user_id="u1", conversation_id="c1", kind="loop_completed")
    assert n == 1


@pytest.mark.asyncio
async def test_critical_kind_bypasses_quiet_hours() -> None:
    sf = _make_session_factory()
    _seed_settings(
        sf, "u1", {"enabled": True, "start": "00:00", "end": "23:59", "tz": "UTC"}
    )
    now = datetime(2026, 1, 1, 12, 0, tzinfo=timezone.utc)
    d = _make_dispatcher(sf, now=now)
    n = await d.send_for_event(user_id="u1", conversation_id="c1", kind="error")
    assert n == 1


@pytest.mark.asyncio
async def test_no_settings_row_fails_open() -> None:
    sf = _make_session_factory()
    now = datetime(2026, 1, 1, 22, 30, tzinfo=timezone.utc)
    d = _make_dispatcher(sf, now=now)
    n = await d.send_for_event(user_id="unseen", conversation_id="c1", kind="loop_completed")
    assert n == 1
