"""Unit tests for `openhands.server.questions.hooks` (PRD §2.4 FOLLOW-UP).

`hooks.py` is the call-site adapter that connects the live assistant-event path
to the text-fallback parser. These tests cover:

* assistant-event recognition (`is_assistant_event`) — only scan model text,
  never a user/environment/system turn;
* text extraction (`extract_assistant_text`) across event shapes (bare string,
  ``message``/``text``/``content`` attr, a ``content`` list of text blocks,
  a nested ``llm_message``);
* `scan_assistant_event` end-to-end — a fenced block on an assistant event is
  re-emitted once through the configured sink with the caller's
  ``conversation_id`` (NOT the model text), a user-sourced event is ignored, an
  unconfigured sink is a safe no-op, and a raising sink is swallowed;
* `register` returns a surface name and degrades to ``"manual"`` cleanly.

Driven without a FastAPI app or event loop. Requires pydantic for the
`QuestionRound` model the parser builds (importorskip-gated; the overlay runs
in the OpenHands container where pydantic is present).
"""
from __future__ import annotations

import pytest

pytest.importorskip('pydantic')

from openhands.server.questions import hooks  # noqa: E402
from openhands.server.questions.models import QuestionRound  # noqa: E402

CONV = 'conv-hooks-1'

_FENCED = '''Here's some reasoning the model emitted first.

```pockethands-question
{
  "schema": "pockethands.question.v1",
  "origin": "agent_clarify",
  "questions": [
    {"header": "Storage", "prompt": "Where should data live?",
     "multiSelect": false,
     "options": [
       {"label": "Local", "description": "device only"},
       {"label": "Server", "description": "synced"}
     ]}
  ]
}
```

…and a trailing sentence.'''


@pytest.fixture(autouse=True)
def _reset_emit():
    """Ensure each test starts/ends with no process-wide sink installed."""
    hooks.set_question_emit_for_test(None)
    yield
    hooks.set_question_emit_for_test(None)


# --------------------------------------------------------------------------
# is_assistant_event
# --------------------------------------------------------------------------


class _Evt:
    def __init__(self, **kw):
        for k, v in kw.items():
            setattr(self, k, v)


def test_bare_string_is_assistant_text():
    assert hooks.is_assistant_event('some assistant text') is True


@pytest.mark.parametrize('src', ['agent', 'assistant', 'AI', 'EventSource.AGENT'])
def test_affirmative_assistant_sources_accepted(src):
    assert hooks.is_assistant_event(_Evt(source=src)) is True


@pytest.mark.parametrize('src', ['user', 'human', 'environment', 'system'])
def test_user_and_system_sources_rejected(src):
    assert hooks.is_assistant_event(_Evt(source=src)) is False


def test_unknown_source_rejected_conservatively():
    # No recognisable source → do NOT scan (avoid re-emitting user/tool text).
    assert hooks.is_assistant_event(_Evt(kind='SomethingElse')) is False


def test_role_on_nested_message_used():
    assert hooks.is_assistant_event(_Evt(message=_Evt(role='assistant'))) is True


# --------------------------------------------------------------------------
# extract_assistant_text
# --------------------------------------------------------------------------


def test_extract_from_bare_string():
    assert hooks.extract_assistant_text('hello') == 'hello'


def test_extract_from_message_attr():
    assert hooks.extract_assistant_text(_Evt(message='hi there')) == 'hi there'


def test_extract_from_content_list_of_blocks():
    blocks = [_Evt(text='part one'), {'text': 'part two'}, 'part three']
    assert hooks.extract_assistant_text(_Evt(content=blocks)) == (
        'part one\npart two\npart three'
    )


def test_extract_from_nested_llm_message():
    inner = _Evt(content=[{'text': 'deep text'}])
    assert hooks.extract_assistant_text(_Evt(llm_message=inner)) == 'deep text'


def test_extract_returns_none_when_no_text():
    assert hooks.extract_assistant_text(_Evt(kind='Action')) is None
    assert hooks.extract_assistant_text(None) is None


# --------------------------------------------------------------------------
# scan_assistant_event
# --------------------------------------------------------------------------


def test_scan_reemits_fenced_block_once_with_caller_conversation():
    seen = []
    hooks.configure_question_emit(seen.append)
    event = _Evt(source='agent', content=_FENCED)

    rnd = hooks.scan_assistant_event(CONV, event)

    assert isinstance(rnd, QuestionRound)
    assert len(seen) == 1 and seen[0] is rnd
    # conversation_id comes from the caller context, not the model text.
    assert rnd.conversation_id == CONV
    assert rnd.questions[0].header == 'Storage'
    # An always-present free-text "Other" row is forced on.
    assert rnd.questions[0].allowOther is True


def test_scan_forwards_ralph_project_id():
    seen = []
    hooks.configure_question_emit(seen.append)
    rnd = hooks.scan_assistant_event(
        CONV, _Evt(source='agent', message=_FENCED), ralph_project_id='proj-9'
    )
    assert rnd is not None and rnd.ralph_project_id == 'proj-9'


def test_scan_ignores_user_authored_block():
    seen = []
    hooks.configure_question_emit(seen.append)
    # Same fenced block but on a USER turn — must NOT be re-emitted.
    out = hooks.scan_assistant_event(CONV, _Evt(source='user', content=_FENCED))
    assert out is None and seen == []


def test_scan_no_block_is_noop():
    seen = []
    hooks.configure_question_emit(seen.append)
    out = hooks.scan_assistant_event(CONV, _Evt(source='agent', message='just prose'))
    assert out is None and seen == []


def test_scan_without_configured_sink_is_safe_noop():
    # No emit configured (fixture cleared it) → return None, do not raise.
    out = hooks.scan_assistant_event(CONV, _Evt(source='agent', content=_FENCED))
    assert out is None


def test_scan_swallows_raising_sink():
    def _boom(_round):
        raise RuntimeError('event stream down')

    hooks.configure_question_emit(_boom)
    # Must be swallowed — the assistant turn is never broken.
    out = hooks.scan_assistant_event(CONV, _Evt(source='agent', content=_FENCED))
    assert out is None


def test_scan_swallows_malformed_block():
    seen = []
    hooks.configure_question_emit(seen.append)
    bad = '```pockethands-question\n{not valid json}\n```'
    out = hooks.scan_assistant_event(CONV, _Evt(source='agent', content=bad))
    assert out is None and seen == []


# --------------------------------------------------------------------------
# register
# --------------------------------------------------------------------------


def test_register_falls_back_to_manual_when_no_surface():
    # The base package is not importable in unit isolation → "manual".
    surface = hooks.register()
    assert surface == 'manual'
    assert hooks.registered_via() == 'manual'
    assert hooks.is_registered() is False
