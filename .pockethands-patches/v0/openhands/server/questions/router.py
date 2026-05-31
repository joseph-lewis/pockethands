"""FastAPI router for the answer-round endpoint (PRD §4, Phase 2 T14).

``POST /api/v1/conversation/{conversation_id}/answer-round`` accepts a
`pockethands.answer.v1` payload and:

1. Resolves the matching paused question round (correlated by ``round_id``)
   via the process-wide :class:`AnswerRoundRegistry`, unblocking the agent
   turn that called `ask_user_question` (or any other question surface).
2. Best-effort INJECTS the answer as the next user turn through a pluggable
   :class:`AnswerTurnInjector` (the live one writes to the per-user
   pending-message store; tests inject a fake / rely on resolve only).

Isolation (PRD §2.3 / §4)
-------------------------
``user_id`` is derived from the JWT ``sub`` ONLY (via the OpenHands
``UserAuth`` dependency — the same `_require_user_id` convention as
`openhands.server.push.routes` and `openhands.server.routes.ralph`); the body
schema (:class:`AnswerRound`, ``extra="forbid"``) cannot smuggle one. The
registry refuses to resolve a round owned by a different user or conversation,
so a caller can only ever resume their OWN paused turn in their OWN
conversation. A cross-user / cross-conversation attempt and a genuinely
unknown round are deliberately indistinguishable at the boundary for the
mismatch case (403 with no side effect) so the endpoint never discloses
whether some other user holds a given ``round_id``.

Wiring
------
Like ``ralph_router`` / ``push_router`` before they were mounted, this router
is exported but intentionally left UNMOUNTED here — wiring
``app.include_router(answer_round_router)`` into the live
``app_server/app.py`` (and configuring the live injector) is a separate
tracker item. Tests exercise the router directly via FastAPI's ``TestClient``,
monkeypatching :func:`get_user_auth` and the module-level registry / injector.
"""

from __future__ import annotations

import logging
from abc import ABC, abstractmethod
from typing import Optional

from fastapi import APIRouter, Depends, HTTPException, Request, status

from openhands.app_server.user_auth.user_auth import UserAuth, get_user_auth
from openhands.server.questions.answer_registry import (
    AnswerRoundRegistry,
    ResolveOutcome,
    get_answer_round_registry,
)
from openhands.server.questions.models import AnswerRound

logger = logging.getLogger(__name__)

answer_round_router = APIRouter(prefix="/api/v1/conversation", tags=["questions"])


# --------------------------------------------------------------------------
# Turn injection (pluggable; best-effort — resolve is the primary resume path)
# --------------------------------------------------------------------------


class AnswerTurnInjector(ABC):
    """Injects an answered round as the next user turn in a conversation.

    The live implementation (wired at startup) writes the rendered answer into
    the per-user-scoped pending-message store
    (`app_server/pending_messages/pending_message_service.py`) so the resumed
    agent sees the user's selections as the next turn. It MUST scope the write
    to ``conversation_id`` for ``user_id`` — never trust a foreign conversation.
    """

    @abstractmethod
    async def inject(
        self, *, conversation_id: str, user_id: str, answer: AnswerRound
    ) -> bool:
        """Inject ``answer`` as the next user turn. Returns True if injected."""


class _NoopAnswerTurnInjector(AnswerTurnInjector):
    """Default injector — relies solely on registry resolve, logs a no-op.

    Used until the runtime wires the live pending-message injector. With no
    injector, resolving the paused future is still enough to resume an
    `ask_user_question` turn (it returns the answer directly); the explicit
    user-turn injection is the belt-and-braces path for surfaces that resume
    by re-prompting rather than by a blocked tool call.
    """

    async def inject(
        self, *, conversation_id: str, user_id: str, answer: AnswerRound
    ) -> bool:
        logger.info(
            "answer-round: no turn injector configured; relying on round-resolve "
            "only (conversation=%s, round=%s)",
            conversation_id,
            answer.round_id,
        )
        return False


_injector: AnswerTurnInjector = _NoopAnswerTurnInjector()


def configure_answer_turn_injector(injector: AnswerTurnInjector) -> None:
    """Install the process-wide :class:`AnswerTurnInjector` (runtime / tests)."""
    global _injector
    _injector = injector


def get_answer_turn_injector() -> AnswerTurnInjector:
    """FastAPI-free accessor for the configured injector."""
    return _injector


# --------------------------------------------------------------------------
# Auth (JWT sub ONLY — mirrors push/ralph routers)
# --------------------------------------------------------------------------


async def _require_user_id(request: Request) -> str:
    """Resolve the caller's identity → 401 on a missing / invalid JWT.

    Per PRD §2.3 this is the ONLY source of ``user_id``; the body schema
    forbids extra fields so a body ``user_id`` can never reach the handler.
    """
    user_auth: UserAuth = await get_user_auth(request)
    user_id = await user_auth.get_user_id()
    if not user_id:
        raise HTTPException(status.HTTP_401_UNAUTHORIZED, "Missing user identity")
    return user_id


# --------------------------------------------------------------------------
# Endpoint
# --------------------------------------------------------------------------


@answer_round_router.post("/{conversation_id}/answer-round")
async def submit_answer_round(
    conversation_id: str,
    body: AnswerRound,
    user_id: str = Depends(_require_user_id),
) -> dict:
    """Submit a `pockethands.answer.v1` round, resuming the paused turn.

    Correlated to its question round by ``body.round_id``. Behaviour:

    * Owned by this caller + conversation → resolve the paused future, inject
      the answer as the next user turn (best-effort), return
      ``{round_id, resolved: true, injected}``.
    * No matching pending round (already discarded / never paused) → still
      inject the answer best-effort, return ``{..., resolved: false}``.
    * Round owned by a DIFFERENT user or conversation → 403, NO side effect.
    * Round already resolved (duplicate answer) → 409.

    Body validation (schema discriminator, ``round_id`` presence, answer shape)
    is enforced by :class:`AnswerRound` → FastAPI returns 422 on a bad payload.
    """
    registry: AnswerRoundRegistry = get_answer_round_registry()
    outcome = await registry.resolve(
        body.round_id,
        body,
        user_id=user_id,
        conversation_id=conversation_id,
    )

    if outcome in (
        ResolveOutcome.FORBIDDEN_USER,
        ResolveOutcome.FORBIDDEN_CONVERSATION,
    ):
        # Do not disclose which dimension mismatched, nor that the round
        # exists under another identity (PRD §2.3 isolation).
        raise HTTPException(
            status.HTTP_403_FORBIDDEN,
            "answer round does not belong to this caller or conversation",
        )
    if outcome is ResolveOutcome.ALREADY_RESOLVED:
        raise HTTPException(
            status.HTTP_409_CONFLICT,
            "answer round has already been answered",
        )

    # RESOLVED or UNKNOWN_ROUND — inject the next user turn best-effort.
    injector = get_answer_turn_injector()
    injected = False
    try:
        injected = await injector.inject(
            conversation_id=conversation_id, user_id=user_id, answer=body
        )
    except Exception:  # noqa: BLE001 — injection is best-effort; never 500 the resume
        logger.exception(
            "answer-round: turn injection failed for round %s (conversation=%s) "
            "— the paused turn was still resolved=%s",
            body.round_id,
            conversation_id,
            outcome is ResolveOutcome.RESOLVED,
        )

    return {
        "round_id": body.round_id,
        "resolved": outcome is ResolveOutcome.RESOLVED,
        "injected": injected,
    }


__all__ = [
    "answer_round_router",
    "AnswerTurnInjector",
    "configure_answer_turn_injector",
    "get_answer_turn_injector",
    "submit_answer_round",
]
