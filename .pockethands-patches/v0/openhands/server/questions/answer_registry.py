"""Per-process correlation registry for paused question rounds (PRD §4, T14).

When a question surface (the `ask_user_question` tool, the text-fallback
parser, or a future ralph in-loop escalation) emits a
`pockethands.question.v1` round and pauses the turn via
`QuestionChannel.await_answer(round_id)`, it registers a pending entry HERE,
keyed by ``round_id`` and tagged with the OWNING identity
(``user_id`` + ``conversation_id``) captured server-side at emit time. The
answer-round endpoint (`POST /api/v1/conversation/{id}/answer-round`,
`openhands.server.questions.router`) later resolves that entry with the inbound
`pockethands.answer.v1` payload, unblocking the paused turn.

Isolation (PRD §2.3 / §4)
-------------------------
A round is owned by exactly one ``(user_id, conversation_id)`` pair, both
recorded at registration time from identity-bound context — never from a
request body. :meth:`AnswerRoundRegistry.resolve` REFUSES any caller whose
JWT-derived ``user_id`` or path ``conversation_id`` does not match the
registered owner, returning a ``FORBIDDEN_*`` outcome with NO side effect.
A foreign caller can therefore never resume, read, or even probe the
existence of another user's paused turn (a mismatched round is indistinguishable
from an unknown round at the HTTP layer — see the router).

The registry is the single source of truth for resume correlation; injecting
the answer as the next user turn (the pending-message store) is a separate,
best-effort concern handled by the endpoint's `AnswerTurnInjector`.
"""

from __future__ import annotations

import asyncio
import enum
import logging
from dataclasses import dataclass
from typing import Dict, Optional

from openhands.server.questions.models import AnswerRound

logger = logging.getLogger(__name__)


class ResolveOutcome(enum.Enum):
    """Result of :meth:`AnswerRoundRegistry.resolve`.

    The router maps each to an HTTP status:

    * :attr:`RESOLVED` → 200 (the paused turn was unblocked).
    * :attr:`UNKNOWN_ROUND` → 200 (no pending round; best-effort inject only).
    * :attr:`ALREADY_RESOLVED` → 409 (a duplicate answer for a settled round).
    * :attr:`FORBIDDEN_USER` / :attr:`FORBIDDEN_CONVERSATION` → 403 (the round
      is owned by a different identity; no side effect).
    """

    RESOLVED = "resolved"
    ALREADY_RESOLVED = "already_resolved"
    UNKNOWN_ROUND = "unknown_round"
    FORBIDDEN_USER = "forbidden_user"
    FORBIDDEN_CONVERSATION = "forbidden_conversation"


@dataclass
class _PendingRound:
    """One paused round awaiting its answer."""

    future: "asyncio.Future[AnswerRound]"
    conversation_id: str
    user_id: Optional[str]
    resolved: bool = False


class AnswerRoundRegistry:
    """Async-safe map ``round_id -> _PendingRound`` with ownership-checked resolve.

    Lives process-wide (see :func:`get_answer_round_registry`). The live
    `QuestionChannel` registers + awaits here; the answer-round endpoint
    resolves here. Tests drive it directly.
    """

    def __init__(self) -> None:
        self._rounds: Dict[str, _PendingRound] = {}
        # No asyncio.Lock: every critical section below is await-free, so it is
        # already atomic under cooperative scheduling within a single event
        # loop (the only supported usage). A Lock would also bind to the loop
        # that first acquired it and then raise "attached to a different loop"
        # if a later call ran on another loop — exactly what FastAPI's
        # TestClient (portal thread/loop) would trigger.

    async def register(
        self,
        round_id: str,
        *,
        conversation_id: str,
        user_id: Optional[str] = None,
    ) -> "asyncio.Future[AnswerRound]":
        """Record a pending round and return the Future the caller awaits.

        ``conversation_id`` / ``user_id`` are the identity-bound owner captured
        at emit time. Raises :class:`ValueError` on a duplicate ``round_id`` so
        a correlation-id collision fails loudly rather than silently dropping
        the earlier paused turn.
        """
        if not round_id:
            raise ValueError("round_id must be a non-empty string")
        if round_id in self._rounds:
            raise ValueError(f"round {round_id!r} is already registered")
        future: "asyncio.Future[AnswerRound]" = (
            asyncio.get_event_loop().create_future()
        )
        self._rounds[round_id] = _PendingRound(
            future=future,
            conversation_id=conversation_id,
            user_id=user_id,
        )
        logger.info(
            "answer-registry: registered round %s (conversation=%s, user=%s); "
            "%d round(s) pending",
            round_id,
            conversation_id,
            user_id,
            len(self._rounds),
        )
        return future

    async def await_answer(
        self,
        round_id: str,
        *,
        conversation_id: str,
        user_id: Optional[str] = None,
        timeout_sec: Optional[float] = None,
    ) -> AnswerRound:
        """Register and block until the round is resolved (or times out).

        A convenience the live `QuestionChannel.await_answer` delegates to.
        Always :meth:`discard`s the round on exit (answered, timed out, or
        cancelled) so a dropped turn never leaks a pending entry.
        """
        future = await self.register(
            round_id, conversation_id=conversation_id, user_id=user_id
        )
        try:
            if timeout_sec is not None:
                return await asyncio.wait_for(future, timeout_sec)
            return await future
        except asyncio.TimeoutError:
            logger.warning(
                "answer-registry: round %s timed out after %ss; discarding",
                round_id,
                timeout_sec,
            )
            raise
        finally:
            await self.discard(round_id)

    async def resolve(
        self,
        round_id: str,
        answer: AnswerRound,
        *,
        user_id: str,
        conversation_id: str,
    ) -> ResolveOutcome:
        """Resolve a pending round with ``answer`` after an ownership check.

        Ownership is verified BEFORE any state mutation, so a forbidden caller
        produces no side effect (the future is never touched). Idempotent: a
        second resolve of an already-settled round returns
        :attr:`ResolveOutcome.ALREADY_RESOLVED`.
        """
        async with self._lock:
            pending = self._rounds.get(round_id)
            if pending is None:
                logger.info(
                    "answer-registry: resolve for unknown round %s "
                    "(conversation=%s, user=%s)",
                    round_id,
                    conversation_id,
                    user_id,
                )
                return ResolveOutcome.UNKNOWN_ROUND
            # Isolation gate (PRD §2.3): conversation first, then user. Either
            # mismatch is refused with no mutation.
            if pending.conversation_id != conversation_id:
                logger.warning(
                    "answer-registry: REFUSED round %s — conversation mismatch "
                    "(owner=%s, caller=%s)",
                    round_id,
                    pending.conversation_id,
                    conversation_id,
                )
                return ResolveOutcome.FORBIDDEN_CONVERSATION
            if pending.user_id is not None and pending.user_id != user_id:
                logger.warning(
                    "answer-registry: REFUSED round %s — user mismatch "
                    "(owner=%s, caller=%s)",
                    round_id,
                    pending.user_id,
                    user_id,
                )
                return ResolveOutcome.FORBIDDEN_USER
            if pending.resolved or pending.future.done():
                logger.info(
                    "answer-registry: round %s already resolved (duplicate answer)",
                    round_id,
                )
                return ResolveOutcome.ALREADY_RESOLVED
            pending.resolved = True
            if not pending.future.cancelled():
                pending.future.set_result(answer)
            logger.info(
                "answer-registry: resolved round %s (conversation=%s, user=%s, "
                "%d answer(s))",
                round_id,
                conversation_id,
                user_id,
                len(answer.answers),
            )
            return ResolveOutcome.RESOLVED

    async def discard(self, round_id: str) -> bool:
        """Drop a pending round, cancelling its Future if still unresolved.

        Returns True if a round was removed. Safe to call repeatedly.
        """
        async with self._lock:
            pending = self._rounds.pop(round_id, None)
            if pending is None:
                return False
            if not pending.future.done():
                pending.future.cancel()
            return True

    async def pending_count(self) -> int:
        """Number of rounds currently awaiting an answer (diagnostics/tests)."""
        async with self._lock:
            return len(self._rounds)


# --------------------------------------------------------------------------
# Process-wide singleton (shared by the live QuestionChannel + the endpoint)
# --------------------------------------------------------------------------

_registry = AnswerRoundRegistry()


def get_answer_round_registry() -> AnswerRoundRegistry:
    """Return the process-wide :class:`AnswerRoundRegistry`."""
    return _registry


__all__ = [
    "ResolveOutcome",
    "AnswerRoundRegistry",
    "get_answer_round_registry",
]
