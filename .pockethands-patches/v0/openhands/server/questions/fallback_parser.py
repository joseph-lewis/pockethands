"""Server-side text-fallback parser for structured clarifying questions
(PRD §2 Phase 2.4, §4 contract).

Not every model reliably emits tool calls. The `clarifying_questions`
microagent therefore instructs such models to emit the SAME
``pockethands.question.v1`` round as a fenced code block whose opening fence
is exactly **three backticks** immediately followed by the sentinel tag
``pockethands-question`` (see
`pockethands/.openhands/microagents/clarifying_questions.md`).

This module scans assistant event text for that fenced block, validates the
embedded JSON against the §4 schema + the §2 design caps, and builds a
:class:`~openhands.server.questions.models.QuestionRound`. A caller (the
conversation event pipeline / a server hook) then re-emits that round on the
conversation event stream so the Flutter app (Phase 2 widget, T14) renders an
IDENTICAL card regardless of whether the round arrived via the tool path
(`runtime/tools/ask_user_question.py`) or this text-fallback path.

Why a separate, hardened parser (not just reuse the tool builder)
-----------------------------------------------------------------
This is the boundary where UNTRUSTED model *text* enters the system, so it
re-validates everything from scratch rather than trusting the model's tool
schema (which the text path bypasses entirely):

* The fence is matched STRICTLY — exactly three backticks; a four-backtick
  fence is intentionally NOT recognised (matching the microagent contract).
* ``multiSelect`` is parsed with strict typing — a JSON string ``"false"``
  becomes ``False``, not a truthy non-empty string (the hardening the
  `ask_user_question` tool's ``bool(...)`` coercion deferred to this parser).
* Question / option ids are ALWAYS auto-assigned (``q1``/``o1`` …) so a model
  cannot smuggle duplicate or hostile ids; only labels/prompts are honoured.
* A free-text "Other" row is ALWAYS offered (``allowOther`` forced true).

Isolation (PRD §2.3 / §4)
-------------------------
``round_id``, ``conversation_id`` and ``ralph_project_id`` are NEVER taken from
the model text — they are supplied by the caller from the authenticated request
/ turn context (the conversation the assistant text belongs to). Any such keys
present in the parsed JSON are ignored. This mirrors the tool path, where the
model never supplies the owning conversation id.
"""

from __future__ import annotations

import json
import logging
import re
import uuid
from typing import Any, Callable, List, Optional

from openhands.server.questions.models import (
    Question,
    QuestionOption,
    QuestionOrigin,
    QuestionRound,
)

logger = logging.getLogger(__name__)

# ── The fenced-block sentinel (PRD §4 / clarifying_questions microagent) ──
#: The tag that follows the opening fence. Doubles as the scan sentinel.
FENCE_TAG = 'pockethands-question'

# ── Design caps (PRD §2 "Design rules we adopt") ──────────────────────────
# Mirror the canonical caps enforced by the tool path
# (`runtime/tools/ask_user_question.py`). Re-declared (not imported) on purpose:
# this parser is a trust boundary in the `server` package and must not depend
# on `runtime.tools`, and it enforces the caps independently of the model's
# tool schema, which the text path bypasses. ``header`` ≤ 12 chars and the id
# ``min_length`` are additionally enforced by the pydantic models.
MAX_QUESTIONS_PER_ROUND = 4
MIN_OPTIONS_PER_QUESTION = 2
MAX_OPTIONS_PER_QUESTION = 4
MAX_HEADER_LEN = 12

_ALLOWED_ORIGINS = ('agent_clarify', 'ralph_synthesis', 'ralph_inloop')
_DEFAULT_ORIGIN: QuestionOrigin = 'agent_clarify'

#: Match a fenced ``pockethands-question`` block. The opening/closing fences
#: are anchored to the start of a line (allowing ≤3 spaces of markdown indent)
#: and require EXACTLY three backticks: a four-backtick fence puts a literal
#: backtick between the fence and the tag, which ``[ \t]*FENCE_TAG`` rejects —
#: so ```` ```` ```` blocks are deliberately not recognised (microagent rule).
#: The body is captured non-greedily up to the next fence-only line.
_BLOCK_RE = re.compile(
    r'^[ \t]{0,3}```[ \t]*' + re.escape(FENCE_TAG) + r'[ \t]*\r?\n'
    r'(?P<body>.*?)'
    r'^[ \t]{0,3}```[ \t]*$',
    re.DOTALL | re.MULTILINE,
)


class FallbackQuestionParseError(ValueError):
    """Raised when a fenced ``pockethands-question`` block is present but its
    JSON is malformed or violates the §4 schema / §2 caps. Absence of a block
    is NOT an error (the scan helpers return ``None`` / ``[]``)."""


def generate_round_id() -> str:
    """Return a fresh ``qr_<uuid>`` round id (PRD §4) — same form as the tool."""
    return f'qr_{uuid.uuid4().hex}'


# --------------------------------------------------------------------------
# Block extraction (no JSON parsing — pure text scan)
# --------------------------------------------------------------------------

def find_question_blocks(text: str) -> List[str]:
    """Return the raw JSON bodies of every well-formed fenced
    ``pockethands-question`` block in ``text`` (in document order).

    Only triple-backtick fences are matched; malformed/4-backtick fences are
    silently skipped here (they simply do not match) — validation of the JSON
    body happens in :func:`parse_question_block`.
    """
    if not text:
        return []
    return [m.group('body').strip() for m in _BLOCK_RE.finditer(text)]


# --------------------------------------------------------------------------
# Typed field parsing (strict — untrusted model text)
# --------------------------------------------------------------------------

def _coerce_multi_select(raw: Any, q_index: int) -> bool:
    """Strictly resolve ``multiSelect`` to a real bool.

    Hardens the gap the tool builder's ``bool(...)`` left open: a JSON string
    ``"false"`` (non-empty → truthy under ``bool``) must resolve to ``False``.
    """
    if raw is None:
        return False
    if isinstance(raw, bool):
        return raw
    if isinstance(raw, str):
        token = raw.strip().lower()
        if token in ('true', '1', 'yes'):
            return True
        if token in ('false', '0', 'no', ''):
            return False
        raise FallbackQuestionParseError(
            f'question {q_index} "multiSelect" must be a boolean (got {raw!r})'
        )
    if isinstance(raw, (int, float)):
        return bool(raw)
    raise FallbackQuestionParseError(
        f'question {q_index} "multiSelect" must be a boolean (got {type(raw).__name__})'
    )


def _build_option(raw: Any, q_index: int, o_index: int) -> QuestionOption:
    if not isinstance(raw, dict):
        raise FallbackQuestionParseError(
            f'question {q_index} option {o_index} must be an object with a "label"'
        )
    label = raw.get('label')
    if not isinstance(label, str) or not label.strip():
        raise FallbackQuestionParseError(
            f'question {q_index} option {o_index} is missing a non-empty "label"'
        )
    description = raw.get('description')
    if description is not None and not isinstance(description, str):
        raise FallbackQuestionParseError(
            f'question {q_index} option {o_index} "description" must be a string'
        )
    # IDs are ALWAYS auto-assigned (``o1``…) — caller-supplied id is ignored so
    # untrusted text cannot smuggle duplicate/hostile option ids.
    return QuestionOption(id=f'o{o_index}', label=label.strip(), description=description)


def _build_question(raw: Any, q_index: int) -> Question:
    if not isinstance(raw, dict):
        raise FallbackQuestionParseError(f'question {q_index} must be an object')
    header = raw.get('header')
    if not isinstance(header, str) or not header.strip():
        raise FallbackQuestionParseError(
            f'question {q_index} is missing a non-empty "header"'
        )
    if len(header.strip()) > MAX_HEADER_LEN:
        raise FallbackQuestionParseError(
            f'question {q_index} "header" must be ≤{MAX_HEADER_LEN} chars '
            f'(got {len(header.strip())}: {header.strip()!r})'
        )
    prompt = raw.get('prompt')
    if not isinstance(prompt, str) or not prompt.strip():
        raise FallbackQuestionParseError(
            f'question {q_index} is missing a non-empty "prompt"'
        )
    raw_options = raw.get('options')
    if not isinstance(raw_options, list):
        raise FallbackQuestionParseError(
            f'question {q_index} "options" must be an array'
        )
    if not (MIN_OPTIONS_PER_QUESTION <= len(raw_options) <= MAX_OPTIONS_PER_QUESTION):
        raise FallbackQuestionParseError(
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
        multiSelect=_coerce_multi_select(raw.get('multiSelect'), q_index),
        options=options,
        # A free-text "Other" row is ALWAYS offered (PRD §2) — forced true.
        allowOther=True,
    )


def _resolve_origin(raw: Any) -> QuestionOrigin:
    if raw is None:
        return _DEFAULT_ORIGIN
    if isinstance(raw, str) and raw in _ALLOWED_ORIGINS:
        return raw  # type: ignore[return-value]
    raise FallbackQuestionParseError(
        f'"origin" must be one of {_ALLOWED_ORIGINS} (got {raw!r})'
    )


# --------------------------------------------------------------------------
# JSON body → validated QuestionRound
# --------------------------------------------------------------------------

def parse_question_block(
    block_json: str,
    conversation_id: str,
    *,
    ralph_project_id: Optional[str] = None,
    round_id: Optional[str] = None,
) -> QuestionRound:
    """Validate a single fenced-block JSON ``body`` and build a §4 round.

    ``conversation_id`` (and ``ralph_project_id`` / ``round_id``) come from the
    authenticated request/turn context — NEVER from the model text. The
    ``schema`` discriminator is verified; ``origin`` defaults to
    ``agent_clarify`` if the model omitted it. Raises
    :class:`FallbackQuestionParseError` on any malformed/invalid input.
    """
    if not conversation_id or not str(conversation_id).strip():
        # A programming error (caller must supply the owning conversation), not
        # a model-text error — but surface it via the same typed exception.
        raise FallbackQuestionParseError(
            'conversation_id is required (resolved from request context, not the model text)'
        )
    try:
        payload = json.loads(block_json)
    except (json.JSONDecodeError, ValueError) as exc:
        raise FallbackQuestionParseError(
            f'pockethands-question block is not valid JSON: {exc}'
        ) from exc
    if not isinstance(payload, dict):
        raise FallbackQuestionParseError(
            'pockethands-question block must be a JSON object'
        )

    schema = payload.get('schema')
    if schema != QuestionRound.model_fields['schema_'].default:
        raise FallbackQuestionParseError(
            f'"schema" must be {QuestionRound.model_fields["schema_"].default!r} '
            f'(got {schema!r})'
        )

    raw_questions = payload.get('questions')
    if not isinstance(raw_questions, list) or not raw_questions:
        raise FallbackQuestionParseError(
            'pockethands-question block needs a non-empty "questions" array'
        )
    if len(raw_questions) > MAX_QUESTIONS_PER_ROUND:
        raise FallbackQuestionParseError(
            f'at most {MAX_QUESTIONS_PER_ROUND} questions per round '
            f'(got {len(raw_questions)})'
        )

    questions = [
        _build_question(q, q_index) for q_index, q in enumerate(raw_questions, 1)
    ]
    origin = _resolve_origin(payload.get('origin'))

    return QuestionRound(
        round_id=round_id or generate_round_id(),
        origin=origin,
        conversation_id=str(conversation_id),
        ralph_project_id=ralph_project_id,
        questions=questions,
    )


# --------------------------------------------------------------------------
# Scan helpers (the public entry points)
# --------------------------------------------------------------------------

def parse_fallback_question(
    text: str,
    conversation_id: str,
    *,
    ralph_project_id: Optional[str] = None,
    round_id: Optional[str] = None,
) -> Optional[QuestionRound]:
    """Scan assistant ``text`` for the FIRST fenced ``pockethands-question``
    block and return the validated round, or ``None`` if no block is present.

    The microagent instructs models to emit exactly ONE block, so the first
    match is the round to surface. Raises :class:`FallbackQuestionParseError`
    if a block is present but malformed (so callers can log/skip a bad block
    rather than silently dropping a question).
    """
    blocks = find_question_blocks(text)
    if not blocks:
        return None
    if len(blocks) > 1:
        logger.warning(
            'fallback parser: %d pockethands-question blocks found in one '
            'assistant message; using the first and ignoring the rest',
            len(blocks),
        )
    return parse_question_block(
        blocks[0],
        conversation_id,
        ralph_project_id=ralph_project_id,
        round_id=round_id,
    )


def reemit_question_from_text(
    text: str,
    conversation_id: str,
    emit: Callable[[QuestionRound], Any],
    *,
    ralph_project_id: Optional[str] = None,
    round_id: Optional[str] = None,
) -> Optional[QuestionRound]:
    """Parse a fallback question from ``text`` and, if found, re-emit it via
    ``emit`` (the conversation event-stream sink) so the app renders an
    identical card to the tool path.

    Returns the emitted round, or ``None`` if ``text`` carried no block. A
    malformed block is logged and swallowed (returns ``None``) — an invalid
    fenced block must never break the assistant's turn; the agent simply
    proceeds as if it had not asked.
    """
    try:
        question_round = parse_fallback_question(
            text,
            conversation_id,
            ralph_project_id=ralph_project_id,
            round_id=round_id,
        )
    except FallbackQuestionParseError:
        logger.warning(
            'fallback parser: assistant text contained a malformed '
            'pockethands-question block — skipping (turn continues)',
            exc_info=True,
        )
        return None
    if question_round is None:
        return None
    emit(question_round)
    logger.info(
        'fallback parser: re-emitted text-fallback question round %s '
        '(%d question(s)) for conversation %s',
        question_round.round_id,
        len(question_round.questions),
        conversation_id,
    )
    return question_round


__all__ = [
    'FENCE_TAG',
    'MAX_QUESTIONS_PER_ROUND',
    'MIN_OPTIONS_PER_QUESTION',
    'MAX_OPTIONS_PER_QUESTION',
    'MAX_HEADER_LEN',
    'FallbackQuestionParseError',
    'generate_round_id',
    'find_question_blocks',
    'parse_question_block',
    'parse_fallback_question',
    'reemit_question_from_text',
]
