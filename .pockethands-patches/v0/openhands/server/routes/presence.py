"""Presence heartbeat endpoint for in-loop escalation routing (PRD §3.4).

The Ralph Learned-Oracle escalation pre-step, when the per-user
``oracle_escalation_mode`` is ``both``, must decide chat-vs-async delivery for a
below-threshold question: route a live chat card if the user is reachable in the
app, else pause the loop + push + dashboard. This router is the presence signal
behind that decision.

* ``POST /api/v1/presence/heartbeat`` — the Flutter client calls this while
  foregrounded (optionally tagged with the open ``conversation_id``) to mark the
  authenticated user present. Returns ``{ok, present, conversation_id}``.
* ``GET  /api/v1/presence/heartbeat`` — the §5.3 oracle driver calls this (with
  ``RALPH_OH_JWT``, the loop owner's token) to read presence for a conversation.
  Returns ``{open, present, conversation_id, ttl_seconds}`` where ``open`` is the
  boolean the driver branches on (it reads ``.open // .present // false``).

**AUTHZ (Sentinel f_05d019).** Presence is bound to ``get_user_id()`` (the JWT
``sub``) ONLY. A ``user_id`` in the request body is rejected with 400; the query
string carries only an opaque ``conversation_id`` (a scoping label, never an
identity). Thus a caller can mark/read presence for THEIR OWN account only and
cannot spoof another user's presence to force sync-vs-async delivery.

**AUDIT (Sentinel f_445881).** Every read/write logs a structured line
(``user``, ``conversation``, ``present``) so a dropped/misrouted question is
diagnosable. The branch decision itself is additionally logged by the oracle
driver (``escalate routing: round_id=… branch=… presence=…``).

Default-to-async: an unknown/stale presence returns ``present=false`` so the
``both`` branch falls back to async — a question is NEVER dropped (PRD §3.4).
"""

from __future__ import annotations

import logging
from typing import Optional

from fastapi import APIRouter, HTTPException, Query, Request
from pydantic import BaseModel

from openhands.app_server.user_auth.user_auth import UserAuth, get_user_auth
from openhands.server.presence import get_presence_store

logger = logging.getLogger(__name__)

presence_router = APIRouter(prefix='/api/v1/presence', tags=['presence'])


async def _require_user_id(request: Request) -> str:
    """Resolve the caller's canonical ``user_id`` from the JWT ``sub`` ONLY.

    Mirrors ``server/routes/oracle.py``: pull the per-request :class:`UserAuth`,
    read ``get_user_id()`` (the validated JWT ``sub``), and reject an
    identity-less caller with 401. This id is the ONLY thing that selects which
    user's presence is read or written.
    """
    user_auth: UserAuth = await get_user_auth(request)
    user_id = await user_auth.get_user_id()
    if not user_id:
        raise HTTPException(status_code=401, detail='Missing user identity')
    return user_id


class PresenceHeartbeatRequest(BaseModel):
    """Heartbeat body. ``conversation_id`` is an optional scoping label.

    ``user_id`` is accepted only to be explicitly REJECTED — the acting identity
    is the JWT ``sub``, never a body value (PRD §3.4 AUTHZ). See the handler's
    400 below.
    """

    conversation_id: Optional[str] = None
    user_id: Optional[str] = None


@presence_router.post('/heartbeat')
async def post_heartbeat(
    request: Request, body: PresenceHeartbeatRequest
) -> dict:
    """Mark the authenticated user present (optionally for one conversation)."""
    user_id = await _require_user_id(request)

    # Isolation guard (PRD §3.4): the acting user is the JWT sub ONLY. A body
    # user_id is never honoured — reject it so presence can't be spoofed onto
    # another account to force sync-vs-async delivery.
    if body.user_id is not None:
        raise HTTPException(
            status_code=400,
            detail='user_id must not be supplied in the body; it is derived '
            'from the authenticated token',
        )

    store = get_presence_store()
    store.heartbeat(user_id, body.conversation_id)
    logger.info(
        'presence heartbeat: user=%s conversation=%s ttl=%.0fs',
        user_id,
        body.conversation_id or '<global>',
        store.ttl,
    )
    return {
        'ok': True,
        'present': True,
        'conversation_id': body.conversation_id,
    }


@presence_router.get('/heartbeat')
async def get_heartbeat(
    request: Request,
    conversation_id: Optional[str] = Query(default=None),
) -> dict:
    """Read whether the authenticated user is currently present.

    Returns ``open``/``present`` (synonyms) — the oracle driver reads
    ``.open // .present // false`` and routes the ``both`` branch to chat when
    true, async otherwise. Unknown/stale presence → ``false`` (async).
    """
    user_id = await _require_user_id(request)
    store = get_presence_store()
    present = store.is_present(user_id, conversation_id)
    logger.info(
        'presence read: user=%s conversation=%s present=%s',
        user_id,
        conversation_id or '<global>',
        present,
    )
    return {
        'open': present,
        'present': present,
        'conversation_id': conversation_id,
        'ttl_seconds': store.ttl,
    }
