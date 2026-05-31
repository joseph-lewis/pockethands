# pyright: reportArgumentType=false
"""SQL implementation of EventCallbackService.

PocketHands T-B2 patch:
- Added `user_id` column to both `StoredEventCallback` and `StoredEventCallbackResult`.
- Added `user_id: str | None = None` field to `SQLEventCallbackService`.
- Set user_id on insert in `create_event_callback` and `execute_callback`.
- Gate every query on `if self.user_id:`.
- Injector resolves user via `await user_context.get_user_id()` and passes it in.
"""

from __future__ import annotations

import asyncio
import logging
from dataclasses import dataclass
from datetime import datetime
from types import SimpleNamespace
from typing import AsyncGenerator
from uuid import UUID, uuid4

from fastapi import Request
from sqlalchemy import Enum, String, and_, func, or_, select
from sqlalchemy.ext.asyncio import AsyncSession
from sqlalchemy.orm import Mapped, mapped_column

from openhands.agent_server.utils import utc_now
from openhands.app_server.event_callback.event_callback_models import (
    CreateEventCallbackRequest,
    EventCallback,
    EventCallbackPage,
    EventCallbackProcessor,
    EventCallbackStatus,
    EventKind,
)
from openhands.app_server.event_callback.event_callback_result_models import (
    EventCallbackResultStatus,
)
from openhands.app_server.event_callback.event_callback_service import (
    EventCallbackService,
    EventCallbackServiceInjector,
)
from openhands.app_server.services.injector import InjectorState
from openhands.app_server.utils.sql_utils import (
    Base,
    UtcDateTime,
    create_json_type_decorator,
    row2dict,
)
from openhands.sdk import Event

_logger = logging.getLogger(__name__)


# --------------------------------------------------------------------------
# PocketHands Phase 6 — manual FCM push state-change call site
# (notifications PRD §Phase 6 / §2.2). ``openhands.server.push.hooks.register()``
# walks a priority list of dynamic state-change surfaces
# (``app_server.event_callback`` / ``events.stream.EventStream`` /
# ``sdk.conversation``) and falls back to ``"manual"`` when none of them expose
# a registration entry point — which is the case on the OpenHands release this
# overlay targets (none of those three modules define
# ``register_agent_state_callback`` / ``subscribe_agent_state_change`` /
# ``register_state_observer``). In ``"manual"`` mode the app overlay is
# responsible for invoking ``on_agent_state_change()`` directly from a real
# state-change call site (hooks.py L295-302). THIS is that call site: every
# conversation ``Event`` is fanned out through :meth:`execute_callbacks`, so we
# inspect each event for an agent/conversation execution-status value and, when
# it canonicalises to a watched transition (``finished`` / ``error`` /
# ``awaiting_input``), fire the push hook. Everything else is a no-op. The whole
# path is exception-contained so a push regression can never disturb event
# processing (PRD §5.6/§5.7).
# --------------------------------------------------------------------------

# Event attributes that may carry the agent/conversation execution status,
# tried in priority order. We deliberately do NOT fall back to ``event.kind``
# (the event TYPE name) — a non-state event whose kind happens to alias a
# watched word (e.g. an "error" event kind) must not fire a spurious push;
# only an explicit execution-state field counts.
_PUSH_STATE_ATTRS = (
    'execution_status',
    'agent_state',
    'new_state',
    'state',
    'status',
)


def _event_execution_state(event: Event) -> object | None:
    """Best-effort pull an agent/conversation execution-status off an event."""
    for attr in _PUSH_STATE_ATTRS:
        value = getattr(event, attr, None)
        if value is not None:
            return value
    return None


def _conversation_has_active_ralph_loop(conversation_id: UUID) -> bool:
    """True iff `conversation_id` is an actively-running Ralph loop.

    PocketHands Phase 6 — per-iter ``finished`` suppression. For a chat-launched
    Ralph loop the loop's ``project_id`` IS the originating ``conversation_id``
    (notifications/Ralph PRD §3.1 — projectId == conversation id). The
    ``openhands-conversation`` runner drives a FRESH agent turn per iter into
    that same conversation, and every turn reaches ``finished`` exactly once — so
    the chat-level state-change hook would fire a "finished" push EVERY iteration
    (dozens per loop). That per-iter spam is redundant with the Phase 5 in-loop
    question escalation and the Phase 7 loop-level Ralph pushes
    (``ralph_question`` / ``ralph_halted`` / ``ralph_completed`` /
    ``ralph_advanced``), so we suppress the raw per-iter chat-level transitions
    while the loop is non-terminal. Once the loop reaches a terminal/halt status
    the workspace stays on disk but normal interactive pushes resume.

    Fail-OPEN: any error (supervisor unconfigured, no such project, disk error)
    returns ``False`` — a redundant push is always preferable to a swallowed one.
    """
    try:
        from openhands.server.routes.ralph import get_supervisor

        supervisor = get_supervisor()
        status = supervisor.get_status(str(conversation_id)).get('status')
        return bool(status) and not supervisor.is_terminal(status)
    except Exception:  # noqa: BLE001 — best-effort, fail open
        # Degraded path: a supervisor/disk error here silently disables the
        # per-iter suppression and reintroduces noisy `finished` pushes, so log
        # at debug (most calls legitimately hit ProjectNotFoundError for normal
        # non-Ralph chats — that is expected and not worth a louder level).
        _logger.debug(
            'ralph-loop suppression check failed for conversation %s; failing '
            'open (push will fire)', conversation_id, exc_info=True,
        )
        return False


async def _maybe_fire_push_hook(
    user_id: str | None, conversation_id: UUID, event: Event
) -> None:
    """Manual call site for ``openhands.server.push.hooks`` (registered_via=="manual").

    Fires :func:`on_agent_state_change` when an event carries a watched
    execution-status transition. Defensive + exception-contained: a missing
    push overlay, a non-state event, or a dispatcher error must never disturb
    event processing.
    """
    new_state = _event_execution_state(event)
    if new_state is None:
        return
    try:
        from openhands.server.push import hooks as _push_hooks
    except Exception:  # noqa: BLE001 — push overlay optional / import guard
        # The push overlay should always import in a built container; a failure
        # here means a broken deployment that would silently disable ALL pushes
        # (this is the make-or-break manual path). Log once at debug so the
        # absence of notifications is at least diagnosable, then degrade safely.
        _logger.debug(
            'push hooks import failed; FCM push state-change hook disabled '
            'for this event', exc_info=True
        )
        return
    # PocketHands Phase 6 — suppress the per-iter chat-level state push for an
    # actively-running Ralph loop conversation (Phase 5/7 own all user-facing
    # Ralph notifications; see _conversation_has_active_ralph_loop + push/README).
    # Only consult the supervisor when the event actually canonicalises to a
    # WATCHED kind, so routine running/idle events stay a cheap no-op.
    canonical = _push_hooks._canonical_kind(new_state)
    if canonical is not None and _conversation_has_active_ralph_loop(conversation_id):
        _logger.debug(
            'suppressing per-iter %s push for active Ralph loop conversation %s '
            '(Phase 7 loop-level pushes own this)',
            canonical,
            conversation_id,
        )
        return
    # ``on_agent_state_change`` canonicalises the state itself and no-ops for
    # non-watched values, so we hand it the raw state via a tiny session shim
    # (it reads user_id + conversation_id defensively via getattr).
    session = SimpleNamespace(
        user_id=user_id,
        conversation_id=str(conversation_id),
    )
    try:
        await _push_hooks.on_agent_state_change(session, None, new_state)
    except Exception:  # noqa: BLE001 — last-line defence (PRD §5.6/§5.7)
        _logger.warning(
            'push hook on_agent_state_change failed for conversation %s',
            conversation_id,
            exc_info=True,
        )


class StoredEventCallback(Base):
    __tablename__ = 'event_callback'

    id: Mapped[UUID] = mapped_column(primary_key=True)
    conversation_id: Mapped[UUID | None] = mapped_column(nullable=True)
    # PocketHands T-B2: per-user isolation column.
    user_id: Mapped[str | None] = mapped_column(String, nullable=True, index=True)
    status: Mapped[EventCallbackStatus] = mapped_column(
        Enum(EventCallbackStatus), nullable=False, default=EventCallbackStatus.ACTIVE
    )
    processor: Mapped[EventCallbackProcessor] = mapped_column(
        create_json_type_decorator(EventCallbackProcessor)
    )
    event_kind: Mapped[str | None] = mapped_column(String, nullable=True)
    created_at: Mapped[datetime] = mapped_column(
        UtcDateTime, server_default=func.now(), index=True
    )
    updated_at: Mapped[datetime] = mapped_column(
        UtcDateTime, server_default=func.now(), index=True
    )


class StoredEventCallbackResult(Base):
    __tablename__ = 'event_callback_result'

    id: Mapped[UUID] = mapped_column(primary_key=True, default=uuid4)
    # PocketHands T-B2: per-user isolation column.
    user_id: Mapped[str | None] = mapped_column(String, nullable=True, index=True)
    status: Mapped[EventCallbackResultStatus | None] = mapped_column(
        Enum(EventCallbackResultStatus), nullable=True
    )
    event_callback_id: Mapped[UUID] = mapped_column(index=True)
    event_id: Mapped[str] = mapped_column(String, index=True)
    conversation_id: Mapped[UUID] = mapped_column(index=True)
    detail: Mapped[str | None] = mapped_column(String, nullable=True)
    created_at: Mapped[datetime] = mapped_column(
        UtcDateTime, server_default=func.now(), index=True
    )


@dataclass
class SQLEventCallbackService(EventCallbackService):
    """SQL implementation of EventCallbackService."""

    db_session: AsyncSession
    user_id: str | None = None

    async def create_event_callback(
        self, request: CreateEventCallbackRequest
    ) -> EventCallback:
        """Create a new event callback."""
        # Create EventCallback from request
        event_callback = EventCallback(
            conversation_id=request.conversation_id,
            processor=request.processor,
            event_kind=request.event_kind,
        )

        # Create stored version and add to db_session (set user_id on insert)
        stored_callback = StoredEventCallback(
            **event_callback.model_dump(), user_id=self.user_id
        )
        self.db_session.add(stored_callback)
        await self.db_session.commit()
        await self.db_session.refresh(stored_callback)
        return EventCallback.model_validate(row2dict(stored_callback))

    async def get_event_callback(self, id: UUID) -> EventCallback | None:
        """Get a single event callback, returning None if not found."""
        stmt = select(StoredEventCallback).where(StoredEventCallback.id == id)
        if self.user_id:
            stmt = stmt.where(StoredEventCallback.user_id == self.user_id)
        result = await self.db_session.execute(stmt)
        stored_callback = result.scalar_one_or_none()
        if stored_callback:
            return EventCallback.model_validate(row2dict(stored_callback))
        return None

    async def delete_event_callback(self, id: UUID) -> bool:
        """Delete an event callback, returning True if deleted, False if not found."""
        stmt = select(StoredEventCallback).where(StoredEventCallback.id == id)
        if self.user_id:
            stmt = stmt.where(StoredEventCallback.user_id == self.user_id)
        result = await self.db_session.execute(stmt)
        stored_callback = result.scalar_one_or_none()

        if stored_callback is None:
            return False

        await self.db_session.delete(stored_callback)
        await self.db_session.commit()
        return True

    async def search_event_callbacks(
        self,
        conversation_id__eq: UUID | None = None,
        event_kind__eq: EventKind | None = None,
        event_id__eq: UUID | None = None,
        page_id: str | None = None,
        limit: int = 100,
    ) -> EventCallbackPage:
        """Search for event callbacks, optionally filtered by parameters."""
        # Build the query with filters
        conditions = []

        if conversation_id__eq is not None:
            conditions.append(
                StoredEventCallback.conversation_id == conversation_id__eq
            )

        if event_kind__eq is not None:
            conditions.append(StoredEventCallback.event_kind == event_kind__eq)

        # Note: event_id__eq is not stored in the event_callbacks table
        # This parameter might be used for filtering results after retrieval
        # or might be intended for a different use case

        # Build the base query
        stmt = select(StoredEventCallback)

        if conditions:
            stmt = stmt.where(and_(*conditions))

        # PocketHands T-B2: per-user isolation
        if self.user_id:
            stmt = stmt.where(StoredEventCallback.user_id == self.user_id)

        # Handle pagination
        if page_id is not None:
            # Parse page_id to get offset or cursor
            try:
                offset = int(page_id)
                stmt = stmt.offset(offset)
            except ValueError:
                # If page_id is not a valid integer, start from beginning
                offset = 0
        else:
            offset = 0

        # Apply limit and get one extra to check if there are more results
        stmt = stmt.limit(limit + 1).order_by(StoredEventCallback.created_at.desc())

        result = await self.db_session.execute(stmt)
        stored_callbacks = result.scalars().all()

        # Check if there are more results
        has_more = len(stored_callbacks) > limit
        if has_more:
            stored_callbacks = stored_callbacks[:limit]

        # Calculate next page ID
        next_page_id = None
        if has_more:
            next_page_id = str(offset + limit)

        # Convert stored callbacks to domain models
        callbacks = [
            EventCallback.model_validate(row2dict(cb)) for cb in stored_callbacks
        ]
        return EventCallbackPage(items=callbacks, next_page_id=next_page_id)

    async def save_event_callback(self, event_callback: EventCallback) -> EventCallback:
        event_callback.updated_at = utc_now()
        # PocketHands T-B2: preserve user_id on merge by setting it on the stored row.
        stored_callback = StoredEventCallback(
            **event_callback.model_dump(), user_id=self.user_id
        )
        await self.db_session.merge(stored_callback)
        return event_callback

    async def execute_callbacks(self, conversation_id: UUID, event: Event) -> None:
        # PocketHands Phase 6: manual FCM push state-change hook. Fires once per
        # event, independent of any user-registered callbacks below, so a push
        # is sent even when the user has no stored callbacks. See
        # _maybe_fire_push_hook (module top) for the rationale + safety.
        await _maybe_fire_push_hook(self.user_id, conversation_id, event)
        query = (
            select(StoredEventCallback)
            .where(StoredEventCallback.status == EventCallbackStatus.ACTIVE)
            .where(
                or_(
                    StoredEventCallback.event_kind == event.kind,
                    StoredEventCallback.event_kind.is_(None),
                )
            )
            .where(
                or_(
                    StoredEventCallback.conversation_id == conversation_id,
                    StoredEventCallback.conversation_id.is_(None),
                )
            )
        )
        # PocketHands T-B2: only execute callbacks owned by the current user.
        if self.user_id:
            query = query.where(StoredEventCallback.user_id == self.user_id)
        result = await self.db_session.execute(query)
        stored_callbacks = result.scalars().all()
        if stored_callbacks:
            callbacks = [
                EventCallback.model_validate(row2dict(cb)) for cb in stored_callbacks
            ]
            await asyncio.gather(
                *[
                    self.execute_callback(conversation_id, callback, event)
                    for callback in callbacks
                ]
            )

            # Persist any new changes callbacks may have made to itself
            for callback in callbacks:
                await self.save_event_callback(callback)
            await self.db_session.commit()

    async def execute_callback(
        self, conversation_id: UUID, callback: EventCallback, event: Event
    ):
        try:
            result = await callback.processor(conversation_id, callback, event)
            if result is None:
                return
            stored_result = StoredEventCallbackResult(
                **result.model_dump(), user_id=self.user_id
            )
        except Exception as exc:
            _logger.exception(f'Exception in callback {callback.id}', stack_info=True)
            stored_result = StoredEventCallbackResult(
                status=EventCallbackResultStatus.ERROR,
                event_callback_id=callback.id,
                event_id=event.id,
                conversation_id=conversation_id,
                detail=str(exc),
                user_id=self.user_id,
            )
        self.db_session.add(stored_result)

    async def __aexit__(self, exc_type, exc_value, traceback):
        """Stop using this event callback service."""
        pass


class SQLEventCallbackServiceInjector(EventCallbackServiceInjector):
    async def inject(
        self, state: InjectorState, request: Request | None = None
    ) -> AsyncGenerator[EventCallbackService, None]:
        from openhands.app_server.config import get_db_session, get_user_context

        async with (
            get_user_context(state, request) as user_context,
            get_db_session(state) as db_session,
        ):
            user_id = await user_context.get_user_id()
            yield SQLEventCallbackService(db_session=db_session, user_id=user_id)
