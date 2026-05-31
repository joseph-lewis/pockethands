"""Unit tests for `openhands.server.questions.fallback_parser` (PRD §2.4, §4).

The text-fallback parser is the model-agnostic path: when a model will NOT call
the `ask_user_question` tool but instead emits a fenced ```pockethands-question
block in its assistant text (per the `clarifying_questions` microagent rule),
the server scans that text, validates the JSON against the §4 schema + §2 caps,
and re-emits an IDENTICAL `pockethands.question.v1` round so the Flutter card
renders the same regardless of which path produced it.

These tests cover:
* The "won't-call-tools" mock model → text-fallback parity with the tool path.
* Single- and multi-select rounds; the always-present "Other" row.
* Strict hardening of untrusted model text: `multiSelect` string coercion,
  auto-assigned ids, the §2 caps, the strict 3-backtick fence.
* Isolation (§2.3 / §4): round_id / conversation_id / ralph_project_id come
  from the caller, NEVER from the model text.
* `reemit_question_from_text` emits found rounds and swallows malformed blocks
  (a bad block must never break the turn).

Driven without a FastAPI app or event loop — the parser is pure text → model.
Requires pydantic for the `QuestionRound` model (importorskip-gated; the overlay
runs in the OpenHands container where pydantic is present).
"""
from __future__ import annotations

import pytest

pytest.importorskip('pydantic')

from openhands.server.questions.fallback_parser import (  # noqa: E402
    FENCE_TAG,
    FallbackQuestionParseError,
    find_question_blocks,
    generate_round_id,
    parse_fallback_question,
    parse_question_block,
    reemit_question_from_text,
)
from openhands.server.questions.models import (  # noqa: E402
    QUESTION_ROUND_SCHEMA,
    QuestionRound,
)

CONV = 'conv-1'


# --------------------------------------------------------------------------
# Helpers — emulate a model that emits a fenced block instead of a tool call
# --------------------------------------------------------------------------


def _fenced(body_json: str, *, fence: str = '```', tag: str = FENCE_TAG) -> str:
    """Wrap ``body_json`` in a fenced block, embedded in normal prose so the
    parser must scan for it (a real "won't-call-tools" assistant message)."""
    return (
        "Sure — I need to clarify a couple of things first.\n\n"
        f"{fence}{tag}\n{body_json}\n{fence}\n\n"
        "Let me know and I'll proceed."
    )


_SINGLE_BODY = """
{
  "schema": "pockethands.question.v1",
  "origin": "agent_clarify",
  "questions": [
    {
      "header": "Storage",
      "prompt": "Where should drafts persist?",
      "multiSelect": false,
      "options": [
        {"label": "Local only", "description": "lost on reinstall"},
        {"label": "Server-synced", "description": "needs an endpoint"}
      ]
    }
  ]
}
"""

_MULTI_BODY = """
{
  "schema": "pockethands.question.v1",
  "questions": [
    {
      "header": "Targets",
      "prompt": "Which platforms?",
      "multiSelect": true,
      "options": [
        {"label": "Android"},
        {"label": "iOS"},
        {"label": "Web"}
      ]
    }
  ]
}
"""


# --------------------------------------------------------------------------
# Block extraction
# --------------------------------------------------------------------------


def test_find_blocks_returns_empty_when_no_block() -> None:
    assert find_question_blocks('') == []
    assert find_question_blocks('just some prose, no fenced block here') == []


def test_find_blocks_extracts_one_body() -> None:
    blocks = find_question_blocks(_fenced(_SINGLE_BODY))
    assert len(blocks) == 1
    assert '"header": "Storage"' in blocks[0]


def test_four_backtick_fence_is_not_recognised() -> None:
    """The microagent contract is EXACTLY three backticks; a 4-backtick fence
    puts a literal backtick before the tag and must not match (so a model that
    quotes the instructions verbatim cannot accidentally trigger a round)."""
    assert find_question_blocks(_fenced(_SINGLE_BODY, fence='````')) == []


# --------------------------------------------------------------------------
# The "won't-call-tools" model → parity with the tool path
# --------------------------------------------------------------------------


def test_wont_call_tools_model_text_parses_to_valid_round() -> None:
    text = _fenced(_SINGLE_BODY)
    rnd = parse_fallback_question(text, CONV)
    assert isinstance(rnd, QuestionRound)
    assert rnd.schema_ == QUESTION_ROUND_SCHEMA
    assert rnd.origin == 'agent_clarify'
    assert rnd.conversation_id == CONV
    assert len(rnd.questions) == 1
    q = rnd.questions[0]
    # IDs are auto-assigned (q1 / o1…) — the model only supplied labels.
    assert q.id == 'q1'
    assert q.header == 'Storage'
    assert q.multiSelect is False
    assert [o.id for o in q.options] == ['o1', 'o2']
    assert [o.label for o in q.options] == ['Local only', 'Server-synced']
    # A free-text "Other" row is ALWAYS offered (PRD §2).
    assert q.allowOther is True


def test_text_fallback_matches_tool_path_shape() -> None:
    """The text-fallback round is identical in shape to what the tool builder
    produces for the same logical question — that parity is the whole point of
    §2.4 (one widget renders both)."""
    tools = pytest.importorskip('openhands.runtime.tools.ask_user_question')
    tool_round = tools.build_question_round(
        [
            {
                'header': 'Storage',
                'prompt': 'Where should drafts persist?',
                'multiSelect': False,
                'options': [
                    {'label': 'Local only', 'description': 'lost on reinstall'},
                    {'label': 'Server-synced', 'description': 'needs an endpoint'},
                ],
            }
        ],
        conversation_id=CONV,
        origin='agent_clarify',
        round_id='qr_fixed',
    )
    text_round = parse_fallback_question(
        _fenced(_SINGLE_BODY), CONV, round_id='qr_fixed'
    )
    assert text_round is not None
    # Both serialise to the same §4 wire payload (ids, caps, allowOther, schema).
    assert text_round.model_dump(by_alias=True) == tool_round.model_dump(
        by_alias=True
    )


def test_multi_select_round_parses() -> None:
    rnd = parse_fallback_question(_fenced(_MULTI_BODY), CONV)
    assert rnd is not None
    q = rnd.questions[0]
    assert q.multiSelect is True
    assert [o.label for o in q.options] == ['Android', 'iOS', 'Web']


def test_no_block_returns_none() -> None:
    assert parse_fallback_question('no question here, just an answer.', CONV) is None


# --------------------------------------------------------------------------
# Strict typing / hardening of untrusted model text
# --------------------------------------------------------------------------


def test_multiselect_string_false_coerces_to_false() -> None:
    """A JSON string "false" is non-empty (truthy under bool()) — the parser
    must resolve it to a real ``False`` (the hardening the tool's bool() left)."""
    body = _SINGLE_BODY.replace('"multiSelect": false', '"multiSelect": "false"')
    rnd = parse_fallback_question(_fenced(body), CONV)
    assert rnd is not None
    assert rnd.questions[0].multiSelect is False


def test_multiselect_string_true_coerces_to_true() -> None:
    body = _SINGLE_BODY.replace('"multiSelect": false', '"multiSelect": "true"')
    rnd = parse_fallback_question(_fenced(body), CONV)
    assert rnd is not None
    assert rnd.questions[0].multiSelect is True


def test_garbage_multiselect_raises() -> None:
    body = _SINGLE_BODY.replace('"multiSelect": false', '"multiSelect": "maybe"')
    with pytest.raises(FallbackQuestionParseError):
        parse_fallback_question(_fenced(body), CONV)


def test_malformed_json_block_raises() -> None:
    with pytest.raises(FallbackQuestionParseError):
        parse_fallback_question(_fenced('{not valid json'), CONV)


def test_wrong_schema_discriminator_raises() -> None:
    body = _SINGLE_BODY.replace(
        '"schema": "pockethands.question.v1"', '"schema": "pockethands.answer.v1"'
    )
    with pytest.raises(FallbackQuestionParseError):
        parse_fallback_question(_fenced(body), CONV)


def test_too_many_questions_raises() -> None:
    one_q = (
        '{"header": "H", "prompt": "p?", '
        '"options": [{"label": "a"}, {"label": "b"}]}'
    )
    body = (
        '{"schema": "pockethands.question.v1", "questions": ['
        + ','.join([one_q] * 5)  # 5 > MAX (4)
        + ']}'
    )
    with pytest.raises(FallbackQuestionParseError):
        parse_fallback_question(_fenced(body), CONV)


def test_too_few_options_raises() -> None:
    body = (
        '{"schema": "pockethands.question.v1", "questions": ['
        '{"header": "H", "prompt": "p?", "options": [{"label": "only one"}]}]}'
    )
    with pytest.raises(FallbackQuestionParseError):
        parse_fallback_question(_fenced(body), CONV)


def test_overlong_header_raises() -> None:
    body = _SINGLE_BODY.replace('"Storage"', '"WayTooLongHeader"')
    with pytest.raises(FallbackQuestionParseError):
        parse_fallback_question(_fenced(body), CONV)


# --------------------------------------------------------------------------
# Isolation (§2.3 / §4) — owner ids come from the caller, never the model text
# --------------------------------------------------------------------------


def test_owner_ids_come_from_caller_not_model_text() -> None:
    """A model that tries to smuggle its own conversation_id / round_id /
    ralph_project_id into the JSON must be ignored — those are supplied by the
    authenticated caller from the turn context (the parser drops extras)."""
    body = _SINGLE_BODY.replace(
        '"origin": "agent_clarify",',
        '"origin": "agent_clarify",\n  "conversation_id": "ATTACKER-CONV",\n'
        '  "round_id": "qr_attacker",\n  "ralph_project_id": "ATTACKER-PROJ",',
    )
    rnd = parse_question_block(
        find_question_blocks(_fenced(body))[0],
        conversation_id='owner-conv',
        round_id='qr_owner',
        ralph_project_id='owner-proj',
    )
    assert rnd.conversation_id == 'owner-conv'
    assert rnd.round_id == 'qr_owner'
    assert rnd.ralph_project_id == 'owner-proj'


def test_missing_conversation_id_raises() -> None:
    with pytest.raises(FallbackQuestionParseError):
        parse_question_block(_SINGLE_BODY, conversation_id='')


def test_round_id_autogenerated_when_caller_omits() -> None:
    rnd = parse_fallback_question(_fenced(_SINGLE_BODY), CONV)
    assert rnd is not None
    assert rnd.round_id.startswith('qr_')


def test_generate_round_id_shape() -> None:
    rid = generate_round_id()
    assert rid.startswith('qr_')
    assert len(rid) > len('qr_')


# --------------------------------------------------------------------------
# reemit_question_from_text — the call-site adapter
# --------------------------------------------------------------------------


def test_reemit_emits_found_round() -> None:
    emitted: list[QuestionRound] = []
    rnd = reemit_question_from_text(
        _fenced(_SINGLE_BODY), CONV, emit=emitted.append
    )
    assert rnd is not None
    assert emitted == [rnd]
    assert emitted[0].conversation_id == CONV


def test_reemit_no_block_does_not_emit() -> None:
    emitted: list[QuestionRound] = []
    rnd = reemit_question_from_text('plain answer text', CONV, emit=emitted.append)
    assert rnd is None
    assert emitted == []


def test_reemit_swallows_malformed_block() -> None:
    """A malformed fenced block must be logged + swallowed (returns None, emits
    nothing) so an invalid round never breaks the assistant's turn."""
    emitted: list[QuestionRound] = []
    rnd = reemit_question_from_text(
        _fenced('{bad json'), CONV, emit=emitted.append
    )
    assert rnd is None
    assert emitted == []
