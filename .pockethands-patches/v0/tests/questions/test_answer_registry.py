"""Unit tests for `openhands.server.questions.answer_registry` (PRD §4, T14).

Covers the correlation + isolation lifecycle independent of FastAPI:

* register → await → resolve unblocks the Future with the answer.
* resolve for an unknown round → UNKNOWN_ROUND (no raise).
* cross-user resolve → FORBIDDEN_USER, and the owner's Future is untouched.
* cross-conversation resolve → FORBIDDEN_CONVERSATION, Future untouched.
* duplicate resolve → ALREADY_RESOLVED (idempotent).
* duplicate register of the same round_id → ValueError.
* discard cancels a still-pending Future and is repeat-safe.

Driven with `asyncio.run` so it needs no pytest-asyncio plugin. Requires
pydantic for the `AnswerRound` model (importorskip-gated; the overlay runs in
the OpenHands container where pydantic is present).
"""
from __future__ import annotations

import asyncio

import pytest

pytest.importorskip('pydantic')

from openhands.server.questions.answer_registry import (  # noqa: E402
    AnswerRoundRegistry,
    ResolveOutcome,
    get_answer_round_registry,
)
from openhands.server.questions.models import Answer, AnswerRound  # noqa: E402


def _answer(round_id: str) -> AnswerRound:
    return AnswerRound(
        round_id=round_id,
        answers=[Answer(question_id='q1', selected_option_ids=['o1'])],
    )


def test_register_await_resolve_roundtrips_the_answer() -> None:
    async def scenario() -> None:
        reg = AnswerRoundRegistry()

        async def waiter() -> AnswerRound:
            return await reg.await_answer(
                'qr_a', conversation_id='conv-1', user_id='alice'
            )

        task = asyncio.ensure_future(waiter())
        # Let the waiter register before we resolve.
        await asyncio.sleep(0)
        assert await reg.pending_count() == 1

        outcome = await reg.resolve(
            'qr_a', _answer('qr_a'), user_id='alice', conversation_id='conv-1'
        )
        assert outcome is ResolveOutcome.RESOLVED

        result = await asyncio.wait_for(task, timeout=1)
        assert result.round_id == 'qr_a'
        assert result.answers[0].selected_option_ids == ['o1']
        # await_answer's finally discards the round.
        assert await reg.pending_count() == 0

    asyncio.run(scenario())


def test_resolve_unknown_round_is_not_an_error() -> None:
    async def scenario() -> None:
        reg = AnswerRoundRegistry()
        outcome = await reg.resolve(
            'qr_missing', _answer('qr_missing'),
            user_id='alice', conversation_id='conv-1',
        )
        assert outcome is ResolveOutcome.UNKNOWN_ROUND

    asyncio.run(scenario())


def test_cross_user_resolve_is_forbidden_and_leaves_future_pending() -> None:
    async def scenario() -> None:
        reg = AnswerRoundRegistry()
        future = await reg.register(
            'qr_a', conversation_id='conv-1', user_id='alice'
        )

        outcome = await reg.resolve(
            'qr_a', _answer('qr_a'), user_id='mallory', conversation_id='conv-1'
        )
        assert outcome is ResolveOutcome.FORBIDDEN_USER
        # The owner's Future must be untouched — no side effect from the attack.
        assert not future.done()

        # The legitimate owner can still resolve afterward.
        ok = await reg.resolve(
            'qr_a', _answer('qr_a'), user_id='alice', conversation_id='conv-1'
        )
        assert ok is ResolveOutcome.RESOLVED
        assert future.done()

    asyncio.run(scenario())


def test_cross_conversation_resolve_is_forbidden() -> None:
    async def scenario() -> None:
        reg = AnswerRoundRegistry()
        future = await reg.register(
            'qr_a', conversation_id='conv-1', user_id='alice'
        )
        outcome = await reg.resolve(
            'qr_a', _answer('qr_a'), user_id='alice', conversation_id='conv-OTHER'
        )
        assert outcome is ResolveOutcome.FORBIDDEN_CONVERSATION
        assert not future.done()

    asyncio.run(scenario())


def test_duplicate_resolve_is_idempotent() -> None:
    async def scenario() -> None:
        reg = AnswerRoundRegistry()
        await reg.register('qr_a', conversation_id='conv-1', user_id='alice')
        first = await reg.resolve(
            'qr_a', _answer('qr_a'), user_id='alice', conversation_id='conv-1'
        )
        second = await reg.resolve(
            'qr_a', _answer('qr_a'), user_id='alice', conversation_id='conv-1'
        )
        assert first is ResolveOutcome.RESOLVED
        assert second is ResolveOutcome.ALREADY_RESOLVED

    asyncio.run(scenario())


def test_duplicate_register_raises() -> None:
    async def scenario() -> None:
        reg = AnswerRoundRegistry()
        await reg.register('qr_a', conversation_id='conv-1', user_id='alice')
        with pytest.raises(ValueError):
            await reg.register('qr_a', conversation_id='conv-1', user_id='alice')

    asyncio.run(scenario())


def test_discard_cancels_pending_future_and_is_repeat_safe() -> None:
    async def scenario() -> None:
        reg = AnswerRoundRegistry()
        future = await reg.register(
            'qr_a', conversation_id='conv-1', user_id='alice'
        )
        assert await reg.discard('qr_a') is True
        assert future.cancelled()
        # Second discard is a no-op.
        assert await reg.discard('qr_a') is False

    asyncio.run(scenario())


def test_get_answer_round_registry_is_a_singleton() -> None:
    assert get_answer_round_registry() is get_answer_round_registry()


def test_unowned_round_resolves_for_any_user_but_conversation_still_binds() -> None:
    """A round registered with user_id=None (owner-agnostic) still binds to its
    conversation — the user check is skipped but the conversation check holds."""

    async def scenario() -> None:
        reg = AnswerRoundRegistry()
        await reg.register('qr_a', conversation_id='conv-1', user_id=None)
        # Any user may resolve when no owner is recorded...
        outcome = await reg.resolve(
            'qr_a', _answer('qr_a'), user_id='whoever', conversation_id='conv-1'
        )
        assert outcome is ResolveOutcome.RESOLVED

        await reg.register('qr_b', conversation_id='conv-1', user_id=None)
        # ...but a foreign conversation is still refused.
        outcome2 = await reg.resolve(
            'qr_b', _answer('qr_b'), user_id='whoever', conversation_id='conv-2'
        )
        assert outcome2 is ResolveOutcome.FORBIDDEN_CONVERSATION

    asyncio.run(scenario())
