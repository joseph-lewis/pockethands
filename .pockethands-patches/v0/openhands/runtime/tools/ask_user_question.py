"""The `ask_user_question` agent tool (PRD §2 Phase 2, §4 contract).

A first-class clarifying-question tool the OpenHands runtime agent can call
when it needs the user to choose between genuinely-different valid approaches.
It builds a ``pockethands.question.v1`` round (the §4 wire schema, modelled in
`openhands.server.questions.models`), emits it to the app, then **pauses the
turn** until the matching ``pockethands.answer.v1`` round comes back —
correlated by ``round_id`` — and returns the user's selections so the agent
can resume.

How the pause works (reuse of the pending-message / event mechanism)
--------------------------------------------------------------------
The tool does NOT reimplement turn control. It delegates emit + await to a
pluggable :class:`QuestionChannel` that the OpenHands runtime wires at startup:

* ``emit_question`` surfaces the round on the conversation's event stream so
  the Flutter app (Phase 2 widget, T14) renders it as tappable cards.
* ``await_answer`` blocks the agent turn until the answer-round endpoint
  (T13, ``POST /api/v1/conversation/{id}/answer-round``) injects the answer as
  the next user turn via the per-user-scoped pending-message store
  (`app_server/pending_messages/pending_message_service.py`) and resolves the
  pending round.

This mirrors the `runtime/tools/ralph.py` design: a thin, testable tool over a
pluggable backend (tests inject a fake channel; the runtime injects the live
one via :func:`configure_question_channel`). No event/pending-message logic is
duplicated here.

Isolation (PRD §2.3 / §4)
-------------------------
``conversation_id`` is the identity-bound owner of the round; the **model never
supplies it** — it is auto-resolved server-side via the conversation resolver
(default: the ``OPENHANDS_CONVERSATION_ID`` env var the runtime sets per turn),
exactly as `ralph.py` auto-resolves ``project_id``. The tool's input schema
exposes only the ``questions`` array, so a model cannot target another user's
or another conversation's stream.

Design caps (PRD §2 "Design rules we adopt")
--------------------------------------------
Enforced at build time so a misbehaving model can't drip-feed or overwhelm:
1–4 questions per round; 2–4 options each; ``header`` ≤ 12 chars (Claude
parity); a free-text "Other" row is ALWAYS offered (``allowOther`` is forced
true and the app renders it regardless). Question and option ids are always
auto-assigned (``q1``/``o1`` …) so the model only writes labels, and any
caller-supplied id is ignored.
"""
from __future__ import annotations

import logging
import os
import uuid
from abc import ABC, abstractmethod
from typing import Any, Callable, List, Optional

from openhands.server.questions.models import (
    Answer,
    AnswerRound,
    Question,
    QuestionOption,
    QuestionRound,
)

logger = logging.getLogger(__name__)

# ── Design caps (PRD §2) ────────────────────────────────────────────
MAX_QUESTIONS_PER_ROUND = 4
MIN_OPTIONS_PER_QUESTION = 2
MAX_OPTIONS_PER_QUESTION = 4
#: Short chip-label cap for Claude parity (PRD §4). Enforced at BUILD time
#: (here) as well as in the tool's JSON schema, so a direct caller — e.g. the
#: Phase-2.4 text-fallback parser (T12), which bypasses the model's schema —
#: cannot emit an over-long header.
MAX_HEADER_LEN = 12

#: Env var the default conversation resolver reads (set per-turn by the
#: runtime). Mirrors `ralph.py`'s ``OPENHANDS_PROJECT_ID`` convention.
CONVERSATION_ID_ENV = 'OPENHANDS_CONVERSATION_ID'


class AskUserQuestionError(RuntimeError):
    """Raised for unrecoverable tool failures: invalid question payload, no
    conversation context, or an unconfigured question channel."""


# --------------------------------------------------------------------------
# Conversation-id resolution (identity-bound; never a model argument)
# --------------------------------------------------------------------------

def _default_conversation_resolver() -> Optional[str]:
    value = os.environ.get(CONVERSATION_ID_ENV)
    return value.strip() if value and value.strip() else None


_conversation_resolver: Callable[[], Optional[str]] = _default_conversation_resolver


def configure_conversation_resolver(resolver: Callable[[], Optional[str]]) -> None:
    """Install the callable mapping the current turn → ``conversation_id``.

    The runtime wires this to its conversation context at startup; tests use it
    to pin a deterministic conversation id.
    """
    global _conversation_resolver
    _conversation_resolver = resolver


def get_current_conversation_id() -> str:
    """Resolve the owning conversation id, or raise if unknown.

    Never sourced from a tool argument — see the isolation note in the module
    docstring.
    """
    conversation_id = _conversation_resolver()
    if not conversation_id:
        logger.warning(
            'ask_user_question: no conversation context resolved '
            '(env %s unset and no resolver wired) — turn cannot ask',
            CONVERSATION_ID_ENV,
        )
        raise AskUserQuestionError(
            'no current conversation_id — the turn has no conversation context '
            f'(set {CONVERSATION_ID_ENV} or call configure_conversation_resolver)'
        )
    return conversation_id


# --------------------------------------------------------------------------
# Question channel abstraction (emit + await; injected by the runtime)
# --------------------------------------------------------------------------

class QuestionChannel(ABC):
    """Backend that surfaces a question round and waits for its answer.

    The live implementation is wired by the OpenHands runtime over the
    conversation event stream + pending-message store; tests inject a fake.
    """

    @abstractmethod
    async def emit_question(self, question_round: QuestionRound) -> None:
        """Surface ``question_round`` on the conversation event stream so the
        app renders it. Must not block on the answer."""

    @abstractmethod
    async def await_answer(
        self, round_id: str, timeout_sec: Optional[float]
    ) -> AnswerRound:
        """Block the turn until the answer round correlated by ``round_id``
        arrives (injected by the answer-round endpoint), or raise on timeout."""


class _UnconfiguredChannel(QuestionChannel):
    """Default channel — fails loudly until the runtime wires a real one."""

    async def emit_question(self, question_round: QuestionRound) -> None:
        raise AskUserQuestionError(
            'question channel not configured — call configure_question_channel() '
            'at runtime startup (or inject a fake in tests)'
        )

    async def await_answer(
        self, round_id: str, timeout_sec: Optional[float]
    ) -> AnswerRound:
        raise AskUserQuestionError(
            'question channel not configured — call configure_question_channel() '
            'at runtime startup (or inject a fake in tests)'
        )


_channel: QuestionChannel = _UnconfiguredChannel()


def configure_question_channel(channel: QuestionChannel) -> None:
    """Install the process-wide :class:`QuestionChannel` (runtime / tests)."""
    global _channel
    _channel = channel


def _get_channel() -> QuestionChannel:
    return _channel


# --------------------------------------------------------------------------
# Round construction + validation (PRD §4 + §2 caps)
# --------------------------------------------------------------------------

def generate_round_id() -> str:
    """Return a fresh ``qr_<uuid>`` round id (PRD §4)."""
    return f'qr_{uuid.uuid4().hex}'


def _build_option(raw: Any, q_index: int, o_index: int) -> QuestionOption:
    if not isinstance(raw, dict):
        raise AskUserQuestionError(
            f'question {q_index} option {o_index} must be an object with a "label"'
        )
    label = raw.get('label')
    if not isinstance(label, str) or not label.strip():
        raise AskUserQuestionError(
            f'question {q_index} option {o_index} is missing a non-empty "label"'
        )
    description = raw.get('description')
    if description is not None and not isinstance(description, str):
        raise AskUserQuestionError(
            f'question {q_index} option {o_index} "description" must be a string'
        )
    # IDs are ALWAYS auto-assigned (``o1``…) — the model writes label-only
    # options, so a caller-supplied id is intentionally ignored.
    return QuestionOption(
        id=f'o{o_index}',
        label=label,
        description=description,
    )


def _build_question(raw: Any, q_index: int) -> Question:
    if not isinstance(raw, dict):
        raise AskUserQuestionError(f'question {q_index} must be an object')
    header = raw.get('header')
    if not isinstance(header, str) or not header.strip():
        raise AskUserQuestionError(f'question {q_index} is missing a non-empty "header"')
    if len(header.strip()) > MAX_HEADER_LEN:
        raise AskUserQuestionError(
            f'question {q_index} "header" must be ≤{MAX_HEADER_LEN} chars '
            f'(got {len(header.strip())}: {header.strip()!r})'
        )
    prompt = raw.get('prompt')
    if not isinstance(prompt, str) or not prompt.strip():
        raise AskUserQuestionError(f'question {q_index} is missing a non-empty "prompt"')
    raw_options = raw.get('options')
    if not isinstance(raw_options, list):
        raise AskUserQuestionError(f'question {q_index} "options" must be an array')
    if not (MIN_OPTIONS_PER_QUESTION <= len(raw_options) <= MAX_OPTIONS_PER_QUESTION):
        raise AskUserQuestionError(
            f'question {q_index} must have between {MIN_OPTIONS_PER_QUESTION} and '
            f'{MAX_OPTIONS_PER_QUESTION} options (got {len(raw_options)})'
        )
    options = [
        _build_option(opt, q_index, o_index)
        for o_index, opt in enumerate(raw_options, 1)
    ]
    return Question(
        # IDs are ALWAYS auto-assigned (``q1``…); caller-supplied id ignored.
        id=f'q{q_index}',
        header=header.strip(),
        prompt=prompt,
        multiSelect=bool(raw.get('multiSelect', False)),
        options=options,
        # A free-text "Other" row is ALWAYS offered (PRD §2 "always provide an
        # Other escape hatch") — forced true regardless of caller input.
        allowOther=True,
    )


def build_question_round(
    questions: Any,
    conversation_id: str,
    origin: str = 'agent_clarify',
    ralph_project_id: Optional[str] = None,
    round_id: Optional[str] = None,
) -> QuestionRound:
    """Validate ``questions`` against the §2 caps and build a §4 round.

    ``questions`` is the raw list the model passed (label-only options; ids are
    auto-assigned). Raises :class:`AskUserQuestionError` on any cap/shape
    violation so the agent gets an actionable message instead of a 500.
    """
    if not isinstance(questions, list) or not questions:
        raise AskUserQuestionError('ask_user_question needs a non-empty "questions" array')
    if len(questions) > MAX_QUESTIONS_PER_ROUND:
        raise AskUserQuestionError(
            f'at most {MAX_QUESTIONS_PER_ROUND} questions per round '
            f'(got {len(questions)}); prefer one batched round of the most '
            'decision-changing questions'
        )
    built: List[Question] = [
        _build_question(q, q_index) for q_index, q in enumerate(questions, 1)
    ]
    return QuestionRound(
        round_id=round_id or generate_round_id(),
        origin=origin,
        conversation_id=conversation_id,
        ralph_project_id=ralph_project_id,
        questions=built,
    )


def _answer_round_to_result(round_id: str, answer: AnswerRound) -> dict:
    """Flatten an :class:`AnswerRound` into the dict the agent consumes."""
    return {
        'round_id': round_id,
        'answered': True,
        'answers': [
            {
                'question_id': a.question_id,
                'selected_option_ids': list(a.selected_option_ids),
                'other_text': a.other_text,
            }
            for a in answer.answers
        ],
    }


# --------------------------------------------------------------------------
# The tool
# --------------------------------------------------------------------------

async def ask_user_question(
    questions: Any,
    timeout_sec: Optional[float] = None,
) -> dict:
    """Ask the user 1–4 structured clarifying questions and wait for answers.

    Use ONLY when there are genuinely multiple valid approaches or missing info
    that materially changes the output — never for trivially-reversible or
    PRD-answered choices. Each question has a short ``header`` (≤12 chars), a
    ``prompt``, and 2–4 ``options`` (each ``{label, description}``); set
    ``multiSelect: true`` to allow several. A free-text "Other" row is always
    shown to the user automatically. Prefer ONE batched round over many.

    Returns ``{round_id, answered, answers:[{question_id, selected_option_ids,
    other_text}]}`` once the user responds. The turn pauses until then.
    """
    conversation_id = get_current_conversation_id()
    question_round = build_question_round(
        questions, conversation_id=conversation_id, origin='agent_clarify'
    )
    round_id = question_round.round_id
    channel = _get_channel()
    logger.info(
        'ask_user_question: emitting round %s (conversation=%s, %d question(s))',
        round_id, conversation_id, len(question_round.questions),
    )
    await channel.emit_question(question_round)
    logger.info('ask_user_question: round %s awaiting answer', round_id)
    answer = await channel.await_answer(round_id, timeout_sec)
    # Guard against a channel handing back a stale / mis-correlated answer for
    # a different round — never report it as THIS question's answer.
    if answer.round_id != round_id:
        logger.error(
            'ask_user_question: answer round_id %s does not match emitted %s',
            answer.round_id, round_id,
        )
        raise AskUserQuestionError(
            f'answer round_id {answer.round_id!r} does not match the emitted '
            f'question round {round_id!r}'
        )
    logger.info(
        'ask_user_question: round %s answered (%d answer(s))',
        round_id, len(answer.answers),
    )
    return _answer_round_to_result(round_id, answer)


# --------------------------------------------------------------------------
# Tool registry — spec + registration (mirrors ralph.py)
# --------------------------------------------------------------------------

#: Input schema for the model. ``conversation_id`` / ``origin`` /
#: ``ralph_project_id`` are intentionally absent — identity-bound, auto-resolved.
ASK_USER_QUESTION_SPEC: dict = {
    'name': 'ask_user_question',
    'description': ask_user_question.__doc__,
    'inputSchema': {
        'type': 'object',
        'additionalProperties': False,
        'required': ['questions'],
        'properties': {
            'questions': {
                'type': 'array',
                'minItems': 1,
                'maxItems': MAX_QUESTIONS_PER_ROUND,
                'description': '1–4 clarifying questions to ask as one batched round.',
                'items': {
                    'type': 'object',
                    'additionalProperties': False,
                    'required': ['header', 'prompt', 'options'],
                    'properties': {
                        'header': {
                            'type': 'string',
                            'maxLength': 12,
                            'description': 'Short chip label (≤12 chars).',
                        },
                        'prompt': {
                            'type': 'string',
                            'description': 'The question text.',
                        },
                        'multiSelect': {
                            'type': 'boolean',
                            'description': 'Allow selecting several options.',
                        },
                        'options': {
                            'type': 'array',
                            'minItems': MIN_OPTIONS_PER_QUESTION,
                            'maxItems': MAX_OPTIONS_PER_QUESTION,
                            'items': {
                                'type': 'object',
                                'additionalProperties': False,
                                'required': ['label'],
                                'properties': {
                                    'label': {'type': 'string'},
                                    'description': {
                                        'type': 'string',
                                        'description': 'Trade-off / implication of this option.',
                                    },
                                },
                            },
                        },
                    },
                },
            },
        },
    },
}

#: name → coroutine function, for direct dispatch.
ASK_USER_QUESTION_TOOLS: dict[str, Callable[..., Any]] = {
    'ask_user_question': ask_user_question,
}


def register_ask_user_question_tool(registry: Any) -> list[str]:
    """Register the ``ask_user_question`` tool into the OpenHands runtime tool
    registry.

    Tolerant of the registry's exact API — supports ``register_tool(spec, fn)``,
    ``register(name, fn, spec)``, or a ``MutableMapping`` (``registry[name] =
    fn``). Returns the registered tool names. Mirrors
    `ralph.register_ralph_tools`.
    """
    registered: list[str] = []
    name = ASK_USER_QUESTION_SPEC['name']
    fn = ASK_USER_QUESTION_TOOLS[name]
    if hasattr(registry, 'register_tool'):
        registry.register_tool(ASK_USER_QUESTION_SPEC, fn)
    elif hasattr(registry, 'register'):
        registry.register(name, fn, ASK_USER_QUESTION_SPEC)
    elif hasattr(registry, '__setitem__'):
        registry[name] = fn
    else:
        raise AskUserQuestionError(
            f'unsupported tool registry type: {type(registry)!r}'
        )
    registered.append(name)
    return registered


__all__ = [
    'MAX_QUESTIONS_PER_ROUND',
    'MIN_OPTIONS_PER_QUESTION',
    'MAX_OPTIONS_PER_QUESTION',
    'MAX_HEADER_LEN',
    'CONVERSATION_ID_ENV',
    'AskUserQuestionError',
    'QuestionChannel',
    'configure_conversation_resolver',
    'get_current_conversation_id',
    'configure_question_channel',
    'generate_round_id',
    'build_question_round',
    'ask_user_question',
    'ASK_USER_QUESTION_SPEC',
    'ASK_USER_QUESTION_TOOLS',
    'register_ask_user_question_tool',
]
