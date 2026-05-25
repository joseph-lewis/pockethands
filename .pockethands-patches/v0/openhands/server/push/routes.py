"""FastAPI router for the PocketHands FCM device-token endpoints.

PRD: ``.ralph/prd.md`` §2.1 (the two endpoints), §2.3 (per-user isolation —
``user_id`` comes from the JWT ``sub`` claim ONLY, never from a body field),
§6 (the ``/test`` endpoint fires a real push so Joseph can verify the WSL
deploy end-to-end from his phone).

Both endpoints are gated by the existing OpenHands ``UserAuth`` dependency,
same convention as ``openhands.server.routes.ralph`` and the other admin
routers in this overlay: a missing or invalid Bearer JWT is a 401 raised
out of :func:`_require_user_id`.

Wiring lives in ``app.py.patch`` (T-FCM-S21): the app factory calls
:func:`configure_push_router` once — after the SQLAlchemy engine and the
:class:`PushDispatcher` have been built — and then ``include_router``s
:data:`push_router`. Tests bypass that and inject mocks via
``app.dependency_overrides[get_session_factory]`` /
``app.dependency_overrides[get_dispatcher]`` (or override
:func:`_require_user_id` to simulate JWT outcomes).

Per-user isolation is enforced at three layers and the SQL queries are
shaped so user A can never read, modify, or delete user B's row:

1. The Pydantic request schema (``extra="forbid"`` — T-FCM-S3) blocks any
   attempt to smuggle a ``user_id`` body field.
2. This router resolves the caller's identity ONLY from the JWT and
   threads it into every ``WHERE`` clause as ``user_id = :sub``.
3. A 409 is raised if the inbound token already belongs to a different
   user, so a Bearer-for-A POST cannot claim B's existing device row.
"""

from __future__ import annotations

import asyncio
import logging
import uuid
from datetime import datetime, timezone
from typing import Optional

from fastapi import APIRouter, Depends, HTTPException, Request, status
from sqlalchemy import select
from sqlalchemy.orm import Session, sessionmaker

from openhands.app_server.user_auth.user_auth import UserAuth, get_user_auth

from .dispatcher import PushDispatcher
from .models import DeviceToken
from .schemas import RegisterTokenRequest, RegisterTokenResponse


logger = logging.getLogger(__name__)

push_router = APIRouter(prefix="/api/v1/push", tags=["push"])


# --------------------------------------------------------------------------
# Module-level wiring (mirrors openhands.server.routes.ralph)
# --------------------------------------------------------------------------

_session_factory: Optional[sessionmaker[Session]] = None
_dispatcher: Optional[PushDispatcher] = None


def configure_push_router(
    *,
    session_factory: Optional[sessionmaker[Session]] = None,
    dispatcher: Optional[PushDispatcher] = None,
) -> None:
    """Install the process-wide session factory + push dispatcher.

    Called once from the patched ``app.py`` (T-FCM-S21) after the
    SQLAlchemy engine and :class:`PushDispatcher` have been built. Tests
    bypass this and patch ``app.dependency_overrides`` for
    :func:`get_session_factory` / :func:`get_dispatcher` directly so they
    can supply in-memory factories and mocked dispatchers without touching
    module globals (which would leak across tests in the same process).
    """
    global _session_factory, _dispatcher
    if session_factory is not None:
        _session_factory = session_factory
    if dispatcher is not None:
        _dispatcher = dispatcher


def get_session_factory() -> sessionmaker[Session]:
    """FastAPI dependency yielding the configured session factory."""
    if _session_factory is None:  # pragma: no cover - guarded by configure_push_router
        raise HTTPException(
            status.HTTP_503_SERVICE_UNAVAILABLE,
            "push device-token store is not configured",
        )
    return _session_factory


def get_dispatcher() -> PushDispatcher:
    """FastAPI dependency yielding the configured :class:`PushDispatcher`."""
    if _dispatcher is None:  # pragma: no cover - guarded by configure_push_router
        raise HTTPException(
            status.HTTP_503_SERVICE_UNAVAILABLE,
            "push dispatcher is not configured",
        )
    return _dispatcher


# --------------------------------------------------------------------------
# Auth
# --------------------------------------------------------------------------


async def _require_user_id(request: Request) -> str:
    """Resolve the caller's identity → 401 on missing / invalid JWT.

    Mirrors the helper used by ``openhands.server.routes.ralph`` so JWT
    failure modes (no header, malformed header, expired token, invalid
    signature) all surface as the same 401 the OpenHands ``UserAuth``
    layer already raises. Per PRD §2.3 this is the ONLY source of
    ``user_id`` — any body ``user_id`` would have been rejected at the
    schema layer (:class:`RegisterTokenRequest` is ``extra="forbid"``).
    """
    user_auth: UserAuth = await get_user_auth(request)
    user_id = await user_auth.get_user_id()
    if not user_id:
        raise HTTPException(
            status.HTTP_401_UNAUTHORIZED, "Missing user identity"
        )
    return user_id


# --------------------------------------------------------------------------
# Helpers
# --------------------------------------------------------------------------


def _utcnow() -> datetime:
    return datetime.now(timezone.utc)


# --------------------------------------------------------------------------
# Endpoints
# --------------------------------------------------------------------------


@push_router.post(
    "/device-tokens",
    response_model=RegisterTokenResponse,
)
async def register_device_token(
    body: RegisterTokenRequest,
    user_id: str = Depends(_require_user_id),
    session_factory: sessionmaker[Session] = Depends(get_session_factory),
) -> RegisterTokenResponse:
    """Register / re-register / unregister the caller's FCM token.

    PRD §2.1 + §2.3 — ``user_id`` always comes from the JWT ``sub`` claim;
    the body carries only ``token``, ``platform`` and the optional
    ``unregister`` flag (validated by :class:`RegisterTokenRequest`).

    Register / re-register (``unregister=False``):

    - If ``(user_id, token)`` already exists → update ``last_seen_at``
      (and ``platform`` in case the device's OS family changed) and
      return ``200 {ok: true}``. Token rotation for the same user keeps
      the row, never inserts a duplicate (T-FCM-S9 / T-FCM-S17).
    - If ``token`` exists for a DIFFERENT user → 409 Conflict. The
      UNIQUE constraint on ``fcm_token`` is the enforcement floor; we
      translate it into a meaningful HTTP status so the Flutter client
      surfaces a useful error instead of a 500. Per PRD §2.3 we MUST
      refuse such mismatched claims so a Bearer-for-A cannot capture
      user B's device row.
    - Else insert a new row and return ``200 {ok: true}``.

    Unregister (``unregister=True``):

    - If ``(user_id, token)`` exists → delete the row and return
      ``200 {ok: true}``.
    - Else → 404. A token registered to a DIFFERENT user is opaque
      from this caller's POV (the ``WHERE user_id = :sub`` filter sees
      nothing); we never disclose whether such a row exists in some
      other user's name (PRD §2.3 / T-FCM-S10 isolation gate).
    """
    if body.unregister:
        deleted = await asyncio.to_thread(
            _delete_for_user, session_factory, user_id, body.token
        )
        if not deleted:
            raise HTTPException(
                status.HTTP_404_NOT_FOUND, "token not registered"
            )
        return RegisterTokenResponse(ok=True)

    outcome = await asyncio.to_thread(
        _upsert_for_user, session_factory, user_id, body.token, body.platform
    )
    if outcome == "conflict":
        raise HTTPException(
            status.HTTP_409_CONFLICT,
            "token already registered to a different user",
        )
    return RegisterTokenResponse(ok=True)


@push_router.post("/device-tokens/test")
async def test_device_token(
    user_id: str = Depends(_require_user_id),
    dispatcher: PushDispatcher = Depends(get_dispatcher),
) -> dict:
    """Send a test push to every device this caller has registered.

    PRD §2.1 + §6 — used to verify the WSL deploy end-to-end (Joseph
    POSTs from the phone, expects a notification within a few seconds).
    Delegates to :meth:`PushDispatcher.send_for_event`, which fans out
    a topic-targeted send to a synthetic test conversation plus one
    direct send per registered token (the only delivery path that
    matters for an unsubscribed cold-start client like a fresh test).

    When FCM is unconfigured (no ``FIREBASE_SERVICE_ACCOUNT_JSON_PATH``)
    the dispatcher returns 0 and emits the documented warn-once log
    (PRD §2.4). We surface ``fcm_enabled`` in the response so a test
    caller can distinguish "disabled" from "enabled but no devices
    registered" without scraping server logs.
    """
    test_conversation_id = f"pockethands-fcm-test-{uuid.uuid4()}"
    sent = await dispatcher.send_for_event(
        user_id=user_id,
        conversation_id=test_conversation_id,
        kind="finished",
        title="PocketHands test push",
        body="If you see this, FCM is configured for your account.",
    )
    return {
        "ok": True,
        "sent": sent,
        "fcm_enabled": dispatcher.fcm_enabled,
        "test_conversation_id": test_conversation_id,
    }


# --------------------------------------------------------------------------
# Sync DB helpers (run via asyncio.to_thread so the event loop never blocks
# on SQLite disk I/O — same pattern PushDispatcher uses for token lookups).
# --------------------------------------------------------------------------


def _upsert_for_user(
    session_factory: sessionmaker[Session],
    user_id: str,
    token: str,
    platform: str,
) -> str:
    """Insert / update one device-token row scoped to ``user_id``.

    Returns one of:

    - ``"updated"`` — an existing ``(user_id, token)`` row was refreshed.
    - ``"inserted"`` — a brand-new row was created.
    - ``"conflict"`` — the token is already owned by a DIFFERENT user;
      we refuse to overwrite (PRD §2.3 mismatched-claim rule).
    """
    with session_factory() as session:
        with session.begin():
            existing = session.scalars(
                select(DeviceToken).where(
                    DeviceToken.user_id == user_id,
                    DeviceToken.fcm_token == token,
                )
            ).first()
            if existing is not None:
                existing.platform = platform
                existing.last_seen_at = _utcnow()
                return "updated"
            collision = session.scalars(
                select(DeviceToken.user_id).where(
                    DeviceToken.fcm_token == token
                )
            ).first()
            if collision is not None:
                return "conflict"
            session.add(
                DeviceToken(
                    user_id=user_id,
                    fcm_token=token,
                    platform=platform,
                )
            )
            return "inserted"


def _delete_for_user(
    session_factory: sessionmaker[Session],
    user_id: str,
    token: str,
) -> bool:
    """Delete the ``(user_id, token)`` row if it exists; return True on hit.

    A token owned by another user is invisible here (``WHERE user_id = :sub``
    sees nothing), so the caller gets the same "not registered" outcome
    they would for a token they never owned — no cross-user leak.
    """
    with session_factory() as session:
        with session.begin():
            row = session.scalars(
                select(DeviceToken).where(
                    DeviceToken.user_id == user_id,
                    DeviceToken.fcm_token == token,
                )
            ).first()
            if row is None:
                return False
            session.delete(row)
            return True


__all__ = [
    "push_router",
    "configure_push_router",
    "get_session_factory",
    "get_dispatcher",
    "register_device_token",
    "test_device_token",
]
