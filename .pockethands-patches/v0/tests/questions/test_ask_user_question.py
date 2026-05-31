"""Unit tests for `openhands.runtime.tools.ask_user_question` (PRD §2, §4).

The tool-call path: the agent calls `ask_user_question` with a label-only
`questions` array; the tool builds a `pockethands.question.v1` round (auto-
assigning ids, enforcing the §2 caps, forcing the always-present "Other" row),
emits it via the injected :class:`QuestionChannel`, pauses the turn, and returns
the user's flattened selections once the matching answer round arrives.

These tests cover:
* `build_question_round` — id auto-assignment, caps, `allowOther` forced true.
* The async `ask_user_question` flow with a fake channel (emit → await →
  flattened result), driven via ``asyncio.run`` (no pytest-asyncio plugin).
* Isolation (§2.3 / §4): `conversation_id` is auto-resolved server-side and is
  NEVER a tool argument; a mis-correlated answer round_id is rejected.

Requires pydantic for the models (importorskip-gated).
"""
from __future__ import annotations

import asyncio

import pytest

pytest.importorskip('pydantic')

from openhands.runtime.tools.ask_user_question import (  # noqa: E402
    MAX_QUESTIONS_PER_ROUND,
    AskUserQuestionError,
    QuestionChannel,
    ask_user_question,
    build_question_round,
    configure_conversation_resolver,
    configure_question_channel,
    generate_round_id,
    get_current_conversation_id,
)
from openhands.server.questions.models import (  # noqa: E402
    Answer,
    AnswerRound,
    QuestionRound,
)

CONV = 'conv-1'


def _single_q() -> list[dict]:
    return [
        {
            'header': 'Storage',
            'prompt': 'Where should drafts persist?',
            'options': [
                {'label': 'Local only', 'description': 'lost on reinstall'},
                {'label': 'Server-synced', 'description': 'needs an endpoint'},
            ],
        }
    ]


# --------------------------------------------------------------------------
# build_question_round — validation + caps
# --------------------------------------------------------------------------


def test_build_round_autoassigns_ids_and_forces_other() -> None:
    rnd = build_question_round(_single_q(), conversation_id=CONV)
    assert isinstance(rnd, QuestionRound)
    assert rnd.conversation_id == CONV
    assert rnd.origin == 'agent_clarify'
    q = rnd.questions[0]
    assert q.id == 'q1'
    assert [o.id for o in q.options] == ['o1', 'o2']
    assert q.multiSelect is False
    # Free-text "Other" row is forced on regardless of model input (PRD §2).
    assert q.allowOther is True
    assert rnd.round_id.startswith('qr_')


def test_build_round_honours_multiselect() -> None:
    qs = _single_q()
    qs[0]['multiSelect'] = True
    rnd = build_question_round(qs, conversation_id=CONV)
    assert rnd.questions[0].multiSelect is True


def test_empty_questions_raises() -> None:
    with pytest.raises(AskUserQuestionError):
        build_question_round([], conversation_id=CONV)


def test_too_many_questions_raises() -> None:
    too_many = _single_q() * (MAX_QUESTIONS_PER_ROUND + 1)
    with pytest.raises(AskUserQuestionError):
        build_question_round(too_many, conversation_id=CONV)


def test_too_few_options_raises() -> None:
    qs = _single_q()
    qs[0]['options'] = [{'label': 'only one'}]
    with pytest.raises(AskUserQuestionError):
        build_question_round(qs, conversation_id=CONV)


def test_missing_header_raises() -> None:
    qs = _single_q()
    del qs[0]['header']
    with pytest.raises(AskUserQuestionError):
        build_question_round(qs, conversation_id=CONV)


def test_overlong_header_raises() -> None:
    qs = _single_q()
    qs[0]['header'] = 'WayTooLongHeader'
    with pytest.raises(AskUserQuestionError):
        build_question_round(qs, conversation_id=CONV)


def test_generate_round_id_shape() -> None:
    assert generate_round_id().startswith('qr_')


# --------------------------------------------------------------------------
# conversation-id resolution — identity-bound, never a tool argument (§2.3)
# --------------------------------------------------------------------------


def test_conversation_id_resolved_from_context_not_argument() -> None:
    configure_conversation_resolver(lambda: 'resolved-conv')
    try:
        assert get_current_conversation_id() == 'resolved-conv'
    finally:
        configure_conversation_resolver(lambda: None)


def test_no_conversation_context_raises() -> None:
    configure_conversation_resolver(lambda: None)
    with pytest.raises(AskUserQuestionError):
        get_current_conversation_id()


# --------------------------------------------------------------------------
# The async tool flow — emit → await → flattened result (fake channel)
# --------------------------------------------------------------------------


class _FakeChannel(QuestionChannel):
    """Records the emitted round and hands back a canned answer."""

    def __init__(self, answer: AnswerRound, *, echo_round_id: bool = True) -> None:
        self.emitted: list[QuestionRound] = []
        self._answer = answer
        self._echo_round_id = echo_round_id

    async def emit_question(self, question_round: QuestionRound) -> None:
        self.emitted.append(question_round)

    async def await_answer(self, round_id, timeout_sec):  # noqa: ANN001
        if self._echo_round_id:
            # Correlate the canned answer to whatever round was just emitted.
            return AnswerRound(round_id=round_id, answers=self._answer.answers)
        return self._answer


def test_ask_user_question_round_trips_answer() -> None:
    configure_conversation_resolver(lambda: CONV)
    channel = _FakeChannel(
        AnswerRound(
            round_id='ignored',
            answers=[Answer(question_id='q1', selected_option_ids=['o2'])],
        )
    )
    configure_question_channel(channel)
    try:
        result = asyncio.run(ask_user_question(_single_q()))
    finally:
        configure_conversation_resolver(lambda: None)
    assert len(channel.emitted) == 1
    emitted = channel.emitted[0]
    assert emitted.conversation_id == CONV
    assert result['answered'] is True
    assert result['round_id'] == emitted.round_id
    assert result['answers'] == [
        {'question_id': 'q1', 'selected_option_ids': ['o2'], 'other_text': None}
    ]


def test_ask_user_question_rejects_mismatched_answer_round() -> None:
    """A channel handing back an answer for a DIFFERENT round must be rejected,
    never reported as this question's answer (anti cross-correlation)."""
    configure_conversation_resolver(lambda: CONV)
    channel = _FakeChannel(
        AnswerRound(
            round_id='qr_some_other_round',
            answers=[Answer(question_id='q1', selected_option_ids=['o1'])],
        ),
        echo_round_id=False,
    )
    configure_question_channel(channel)
    try:
        with pytest.raises(AskUserQuestionError):
            asyncio.run(ask_user_question(_single_q()))
    finally:
        configure_conversation_resolver(lambda: None)


def test_ask_user_question_without_channel_raises() -> None:
    """The default unconfigured channel fails loudly rather than silently
    dropping a question."""
    from openhands.runtime.tools.ask_user_question import _UnconfiguredChannel

    configure_conversation_resolver(lambda: CONV)
    configure_question_channel(_UnconfiguredChannel())
    try:
        with pytest.raises(AskUserQuestionError):
            asyncio.run(ask_user_question(_single_q()))
    finally:
        configure_conversation_resolver(lambda: None)
