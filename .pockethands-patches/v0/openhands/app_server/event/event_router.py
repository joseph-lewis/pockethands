"""Event router for OpenHands App Server.

POCKETHANDS OVERLAY (2026-06-04)
================================
Faithful copy of the upstream ``openhands/app_server/event/event_router.py``
(SDK v1.22.1) with ONE behavioural change: the three read endpoints no longer
500 when ``conversation_id`` is not a valid UUID.

Why: the GoCode-funnel push path mints a SYNTHETIC ``gocode-notify-<uuid4>``
conversation id purely to carry the FCM payload (it has no real OpenHands
conversation behind it — see ``server/push/notify_routes.py``). If such an id
ever reaches ``GET /conversation/{id}/events/search`` (e.g. a notification tap
that deep-links into the phantom chat), upstream did ``UUID(conversation_id)``,
which raises ``ValueError: badly formed hexadecimal UUID string`` →
**HTTP 500 Internal Server Error** → the app shows "Couldn't load messages —
Server replied with HTTP 500."

The Flutter client already routes funnel/IDE notifications HOME instead of into
the phantom chat (``push_notification_service.dart``), so this is belt-and-
braces defense in depth: even if a malformed id reaches the server, it now
degrades gracefully:
  - ``/search`` → empty ``EventPage`` (the app renders "No messages yet"),
  - ``/count``  → ``0``,
  - ``GET ''`` (batch) → ``404 Not Found`` (a batch fetch of a non-conversation
    is a client bug, so a clear 4xx is correct there).

Keeping the upstream signatures + happy path byte-for-byte means a future SDK
bump only needs this guard re-applied, nothing else.
"""

from datetime import datetime
from typing import Annotated
from uuid import UUID

from fastapi import APIRouter, HTTPException, Query

from openhands.agent_server.models import EventPage, EventSortOrder
from openhands.app_server.config import depends_event_service
from openhands.app_server.event.event_service import EventService
from openhands.app_server.event_callback.event_callback_models import EventKind
from openhands.app_server.utils.dependencies import get_dependencies
from openhands.sdk import Event

# We use the get_dependencies method here to signal to the OpenAPI docs that this endpoint
# is protected. The actual protection is provided by SetAuthCookieMiddleware
router = APIRouter(
    prefix='/conversation/{conversation_id}/events',
    tags=['Events'],
    dependencies=get_dependencies(),
)
event_service_dependency = depends_event_service()


def _try_conversation_uuid(conversation_id: str) -> UUID | None:
    """Return the parsed UUID, or ``None`` when ``conversation_id`` is not a
    valid hexadecimal UUID string.

    POCKETHANDS guard: upstream called ``UUID(conversation_id)`` inline, which
    raised ``ValueError`` (→ HTTP 500) for synthetic ``gocode-notify-<uuid>``
    push ids. Returning ``None`` lets the read endpoints degrade to an
    empty/zero result instead of a 500.
    """
    try:
        return UUID(conversation_id)
    except (ValueError, AttributeError, TypeError):
        return None


# Read methods


@router.get('/search')
async def search_events(
    conversation_id: str,
    kind__eq: Annotated[
        EventKind | None,
        Query(title='Optional filter by event kind'),
    ] = None,
    timestamp__gte: Annotated[
        datetime | None,
        Query(title='Optional filter by timestamp greater than or equal to'),
    ] = None,
    timestamp__lt: Annotated[
        datetime | None,
        Query(title='Optional filter by timestamp less than'),
    ] = None,
    sort_order: Annotated[
        EventSortOrder,
        Query(title='Sort order for results'),
    ] = EventSortOrder.TIMESTAMP,
    page_id: Annotated[
        str | None,
        Query(title='Optional next_page_id from the previously returned page'),
    ] = None,
    limit: Annotated[
        int,
        Query(title='The max number of results in the page', gt=0, le=100),
    ] = 100,
    event_service: EventService = event_service_dependency,
) -> EventPage:
    """Search / List events."""
    # POCKETHANDS: a non-UUID id (e.g. a synthetic ``gocode-notify-<uuid>`` push
    # id) has no events — return an empty page so the app shows "No messages
    # yet" instead of a 500.
    cid = _try_conversation_uuid(conversation_id)
    if cid is None:
        return EventPage(items=[], next_page_id=None)
    return await event_service.search_events(
        conversation_id=cid,
        kind__eq=kind__eq,
        timestamp__gte=timestamp__gte,
        timestamp__lt=timestamp__lt,
        sort_order=sort_order,
        page_id=page_id,
        limit=limit,
    )


@router.get('/count')
async def count_events(
    conversation_id: str,
    kind__eq: Annotated[
        EventKind | None,
        Query(title='Optional filter by event kind'),
    ] = None,
    timestamp__gte: Annotated[
        datetime | None,
        Query(title='Optional filter by timestamp greater than or equal to'),
    ] = None,
    timestamp__lt: Annotated[
        datetime | None,
        Query(title='Optional filter by timestamp less than'),
    ] = None,
    event_service: EventService = event_service_dependency,
) -> int:
    """Count events matching the given filters."""
    # POCKETHANDS: a non-UUID id has no events — count is 0 (no 500).
    cid = _try_conversation_uuid(conversation_id)
    if cid is None:
        return 0
    return await event_service.count_events(
        conversation_id=cid,
        kind__eq=kind__eq,
        timestamp__gte=timestamp__gte,
        timestamp__lt=timestamp__lt,
    )


@router.get('')
async def batch_get_events(
    conversation_id: str,
    id: Annotated[list[str], Query()],
    event_service: EventService = event_service_dependency,
) -> list[Event | None]:
    """Get a batch of events given their ids, returning null for any missing event."""
    if len(id) > 100:
        raise HTTPException(
            status_code=400,
            detail=f'Cannot request more than 100 events at once, got {len(id)}',
        )
    # POCKETHANDS: a batch fetch against a non-UUID conversation id is a client
    # bug — return a clear 404 instead of a 500 (and before touching event ids).
    cid = _try_conversation_uuid(conversation_id)
    if cid is None:
        raise HTTPException(
            status_code=404,
            detail='conversation not found',
        )
    event_ids = [UUID(id_) for id_ in id]
    events = await event_service.batch_get_events(cid, event_ids)
    return events
