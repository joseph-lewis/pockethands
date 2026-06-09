"""Adaptive pre-flight clarification sweep (Front-Loaded Clarification PRD §2.1).

Runs AFTER synthesis writes the finished PRD but BEFORE the first grinding
iteration.  One LLM pass reads the WHOLE PRD + original user message and
decides whether any material ambiguities exist that should be resolved upfront:

  * **Clear PRD** → returns ``PreflightResult(needs_clarification=False)``.
    No card, no push, no speed-bump.  The loop starts immediately.
  * **Ambiguous PRD** → returns ``PreflightResult(needs_clarification=True,
    question_round=<QuestionRound>)`` carrying ONE batched round of ≤4
    questions (``origin: ralph_preflight``).  The caller stops the loop,
    surfaces the card, and pre-seeds ``.ralph/questions/answered/`` before
    iter-1 so later iterations never re-ask.

Adaptive gating (§2.2)
-----------------------
The sweep decision is gated behind ``ralph_mode_ask_if_ambiguous`` (the SAME
flag that governs synthesis-time asking, §5.2 of the Shared-Spine PRD).  When
the flag is ``False`` (material-only threshold) the sweep prompt uses a
narrower bar; when it is ``True`` (eager default) it uses the eager bar.  This
keeps ask-vs-don't as a single coherent policy dial.

NO-REGRESSION guardrails (PRD §0.1)
------------------------------------
* Does NOT modify ``PUSH_WORTHY_KINDS`` or ``_is_push_worthy``.
* Does NOT touch ``_gate_and_dispatch``, the foreground-presence store, or the
  offline/quota-stall state machine.
* Uses the EXISTING ``ralph_synth_question`` kind for pushes (T5).
* Adds NO new push kinds.

Import safety
-------------
Every concrete upstream import (OpenHands LLM machinery, settings store) is
inside a ``try/except``, so this module imports cleanly outside the deployed
container (unit tests, Mac Ralph iters).  On ANY failure the sweep returns
``PreflightResult(needs_clarification=False)`` — a no-op fallback that keeps
the loop running rather than blocking it.
"""
from __future__ import annotations

import asyncio
import logging
import os
import re
import uuid
from dataclasses import dataclass, field
from typing import Optional

from openhands.server.questions.models import (
    QUESTION_ROUND_SCHEMA,
    Question,
    QuestionRound,
)

logger = logging.getLogger(__name__)

# ---------------------------------------------------------------------------
# Timeouts + env knobs
# ---------------------------------------------------------------------------

_PREFLIGHT_TIMEOUT_ENV = 'POCKETHANDS_RALPH_PREFLIGHT_TIMEOUT_SEC'
_DEFAULT_PREFLIGHT_TIMEOUT_SEC = 45.0

#: Questions are capped at 4 per round (§2.2 / §2.3 — same cap as synthesis).
_MAX_QUESTIONS = 4


def _preflight_timeout_sec() -> float:
    try:
        val = float(
            os.environ.get(_PREFLIGHT_TIMEOUT_ENV, _DEFAULT_PREFLIGHT_TIMEOUT_SEC)
        )
    except (TypeError, ValueError):
        return _DEFAULT_PREFLIGHT_TIMEOUT_SEC
    return val if val >= 1.0 else _DEFAULT_PREFLIGHT_TIMEOUT_SEC


# ---------------------------------------------------------------------------
# Prompt asset
# ---------------------------------------------------------------------------

#: Compact inline fallback prompt — used when the richer asset (below) is absent.
_FALLBACK_PREFLIGHT_PROMPT = """\
You are the pre-flight sweep for an autonomous coding loop (Ralph). Your task
is to read a finished PRD (a checkbox task list) plus the original user message
and decide whether any material, hard-to-reverse ambiguities exist that should
be clarified BEFORE the loop grinds.

THE BAR IS HIGH. Ask only when:
- The ambiguity is hard to reverse (database schema, public API shape, naming
  of an exported symbol, core architecture choice).
- The PRD genuinely contradicts itself.
- You would need to invent significant content (a whole feature not specified).

For anything minor, stylistic, or trivially reversible, do NOT ask.  Pick a
sensible default, note the assumption inline, and decide needs_clarification=false.

Cap: at most 4 questions per sweep, batched in ONE round — never a drip.

OUTPUT FORMAT (strict — no preamble, no prose outside this block):

If no clarification is needed, output ONLY:
  PREFLIGHT: clear

If clarification IS needed, output a fenced block:
```pockethands-preflight
{
  "questions": [
    {
      "id": "pf_1",
      "header": "≤12 chars",
      "prompt": "One concrete question (≤2 sentences).",
      "options": [
        {"id": "opt_a", "label": "Option A", "description": "..."},
        {"id": "opt_b", "label": "Option B", "description": "..."}
      ],
      "allowOther": true
    }
  ]
}
```
"""

_PREFLIGHT_MATERIAL_ONLY_OVERRIDE = (
    "\n\n## Ask-threshold override (material-only)\n\n"
    "The operator has set the ask threshold to MATERIAL-ONLY.  Ask ONLY when "
    "the ambiguity materially changes what gets built (multiple valid "
    "architectures, or missing information that changes the output). "
    "Never ask for minor, stylistic, or reversible choices."
)

_PREFLIGHT_PROMPT_ASSET = os.path.join(
    os.path.dirname(os.path.abspath(__file__)), 'ralph_preflight_prompt.md'
)

_LEADING_HTML_COMMENT_RE = re.compile(r'\A\s*<!--.*?-->\s*', re.DOTALL)


def _load_preflight_system_prompt() -> str:
    """Load the overlay prompt asset; degrade to the inline default on failure."""
    try:
        with open(_PREFLIGHT_PROMPT_ASSET, encoding='utf-8') as fh:
            raw = fh.read()
    except Exception:  # noqa: BLE001 — missing asset degrades gracefully
        return _FALLBACK_PREFLIGHT_PROMPT
    body = _LEADING_HTML_COMMENT_RE.sub('', raw).strip()
    return body or _FALLBACK_PREFLIGHT_PROMPT


PREFLIGHT_SYSTEM_PROMPT = _load_preflight_system_prompt()


# ---------------------------------------------------------------------------
# Message builder
# ---------------------------------------------------------------------------

def build_preflight_messages(
    prd_markdown: str,
    original_message: str,
    *,
    ask_if_ambiguous: bool = True,
) -> list[dict[str, str]]:
    """Build the chat messages for the pre-flight sweep turn (system + user).

    ``ask_if_ambiguous`` threads through the SAME policy flag used for
    synthesis (§5.2): eager by default; material-only when ``False``.
    """
    system = PREFLIGHT_SYSTEM_PROMPT
    if not ask_if_ambiguous:
        system = system + _PREFLIGHT_MATERIAL_ONLY_OVERRIDE

    user_content = (
        f"Original request:\n{(original_message or '').strip()}\n\n"
        f"Finished PRD:\n{(prd_markdown or '').strip()}\n\n"
        "Sweep the PRD now. Output ONLY the required format — "
        "PREFLIGHT: clear  OR  the ```pockethands-preflight block."
    )
    return [
        {'role': 'system', 'content': system},
        {'role': 'user', 'content': user_content},
    ]


# ---------------------------------------------------------------------------
# Response parser
# ---------------------------------------------------------------------------

#: Extracts the JSON body from ```pockethands-preflight ... ``` blocks.
_PREFLIGHT_BLOCK_RE = re.compile(
    r'```pockethands-preflight\s*(.*?)\s*```',
    re.DOTALL | re.IGNORECASE,
)

#: Matches the "clear" signal.
_PREFLIGHT_CLEAR_RE = re.compile(
    r'PREFLIGHT\s*:\s*clear', re.IGNORECASE
)


def _parse_preflight_response(
    text: str, conversation_id: str
) -> Optional[QuestionRound]:
    """Parse the sweep's LLM response into a QuestionRound or None (clear).

    Returns:
        ``None`` when the PRD is clear (no questions needed) or when the
        model output is malformed.  Either way the caller falls through to
        starting the loop immediately.
        A :class:`QuestionRound` (``origin: ralph_preflight``) when the model
        found ≥1 material ambiguity.
    """
    if not text:
        return None
    # Check for the "clear" signal first — fast path.
    if _PREFLIGHT_CLEAR_RE.search(text):
        return None

    block_match = _PREFLIGHT_BLOCK_RE.search(text)
    if not block_match:
        # No fenced block + no clear signal → treat as "clear" (conservative:
        # never block the loop on a malformed model reply).
        logger.debug(
            'preflight sweep: model reply carries neither PREFLIGHT:clear '
            'nor a ```pockethands-preflight block — treating as clear '
            '(conversation_id=%s)',
            conversation_id,
        )
        return None

    import json as _json  # local import keeps module importable without stdlib
    try:
        payload = _json.loads(block_match.group(1))
    except (_json.JSONDecodeError, ValueError):
        logger.warning(
            'preflight sweep: malformed JSON in ```pockethands-preflight block '
            '(conversation_id=%s); treating as clear',
            conversation_id,
            exc_info=True,
        )
        return None

    raw_questions = payload.get('questions', []) if isinstance(payload, dict) else []
    if not isinstance(raw_questions, list) or not raw_questions:
        return None

    questions: list[Question] = []
    for i, raw_q in enumerate(raw_questions[:_MAX_QUESTIONS]):
        if not isinstance(raw_q, dict):
            continue
        q_id = raw_q.get('id') or f'pf_{i + 1}'
        header = str(raw_q.get('header') or f'Q{i + 1}')[:12]
        prompt = str(raw_q.get('prompt') or '').strip()
        if not prompt:
            continue
        # Build options list (optional).
        raw_opts = raw_q.get('options', [])
        from openhands.server.questions.models import QuestionOption
        options = []
        if isinstance(raw_opts, list):
            for raw_opt in raw_opts:
                if not isinstance(raw_opt, dict):
                    continue
                opt_id = str(raw_opt.get('id') or '').strip()
                opt_label = str(raw_opt.get('label') or '').strip()
                if opt_id and opt_label:
                    options.append(
                        QuestionOption(
                            id=opt_id,
                            label=opt_label,
                            description=raw_opt.get('description') or None,
                        )
                    )
        allow_other = bool(raw_q.get('allowOther', True))
        questions.append(
            Question(
                id=q_id,
                header=header,
                prompt=prompt,
                multiSelect=False,
                options=options,
                allowOther=allow_other,
            )
        )

    if not questions:
        return None

    return QuestionRound(
        **{
            'schema': QUESTION_ROUND_SCHEMA,
            'round_id': f'pf_{uuid.uuid4().hex[:12]}',
            'origin': 'ralph_preflight',
            'conversation_id': conversation_id,
            'ralph_project_id': None,
            'questions': questions,
        }
    )


# ---------------------------------------------------------------------------
# Result dataclass
# ---------------------------------------------------------------------------

@dataclass
class PreflightResult:
    """Outcome of :func:`run_preflight_sweep`.

    ``needs_clarification`` is ``True`` when the sweep found ≥1 material
    ambiguity and the caller MUST NOT start the loop until the user answers.
    ``question_round`` carries the single batched round (``origin:
    ralph_preflight``, ≤4 questions); it is ``None`` when
    ``needs_clarification`` is ``False``.
    """

    needs_clarification: bool
    question_round: Optional[QuestionRound] = field(default=None)


# ---------------------------------------------------------------------------
# Public entry point
# ---------------------------------------------------------------------------

async def run_preflight_sweep(
    user_id: str,
    prd_markdown: str,
    original_message: str,
    *,
    conversation_id: str,
    ask_if_ambiguous: bool = True,
) -> PreflightResult:
    """Run the adaptive pre-flight clarification sweep (PRD §2.1 / §2.2).

    Reads the WHOLE finished PRD + original message with the user's active LLM
    profile and decides whether any material ambiguities should be resolved
    BEFORE the first grinding iteration.

    Returns:
        :class:`PreflightResult` with ``needs_clarification=False`` on the
        fast-path (clear PRD, model unavailable, timeout, or any error) so the
        sweep NEVER blocks the loop unless it found something real.
        ``needs_clarification=True`` + a populated ``question_round`` when the
        model flagged ≥1 material ambiguity.
    """
    _no_questions = PreflightResult(needs_clarification=False)

    try:  # noqa: SIM105 — concrete machinery only exists in the deployed image
        from openhands.app_server.settings.file_settings_store import (
            FileSettingsStore,
        )
        from openhands.llm.llm import LLM
    except Exception:  # noqa: BLE001 — seam absent → skip sweep, start loop
        logger.debug(
            'preflight sweep: LLM machinery unavailable; skipping sweep for '
            'conversation_id=%s',
            conversation_id,
            exc_info=True,
        )
        return _no_questions

    try:
        store = await FileSettingsStore.get_instance(user_id)
        settings = await store.load()
        if settings is None:
            return _no_questions
        llm_config = settings.agent_settings.llm
        llm = LLM(config=llm_config)
        messages = build_preflight_messages(
            prd_markdown, original_message, ask_if_ambiguous=ask_if_ambiguous
        )
        # ``LLM.completion`` is a synchronous litellm wrapper — run off the
        # event loop under a hard cap so a hung provider degrades to a no-op
        # instead of blocking the synthesize request.
        raw_response = await asyncio.wait_for(
            asyncio.to_thread(llm.completion, messages=messages),
            timeout=_preflight_timeout_sec(),
        )
    except asyncio.TimeoutError:
        logger.warning(
            'preflight sweep timed out after %.0fs for conversation_id=%s; '
            'skipping sweep — loop will start immediately',
            _preflight_timeout_sec(),
            conversation_id,
        )
        return _no_questions
    except Exception:  # noqa: BLE001 — any LLM/settings error → skip sweep
        logger.warning(
            'preflight sweep failed for conversation_id=%s; skipping — '
            'loop will start immediately',
            conversation_id,
            exc_info=True,
        )
        return _no_questions

    # Extract text from the LLM response.
    text: Optional[str] = None
    try:
        choices = getattr(raw_response, 'choices', None)
        if choices is None and isinstance(raw_response, dict):
            choices = raw_response.get('choices')
        first = choices[0]
        msg = getattr(first, 'message', None)
        if msg is None and isinstance(first, dict):
            msg = first.get('message')
        content = getattr(msg, 'content', None)
        if content is None and isinstance(msg, dict):
            content = msg.get('content')
        if isinstance(content, str) and content.strip():
            text = content.strip()
    except (AttributeError, IndexError, KeyError, TypeError):
        pass

    if not text:
        return _no_questions

    question_round = _parse_preflight_response(text, conversation_id)
    if question_round is None:
        logger.debug(
            'preflight sweep: PRD is clear — no questions needed '
            '(conversation_id=%s)',
            conversation_id,
        )
        return _no_questions

    logger.info(
        'preflight sweep: found %d material question(s) before loop start '
        '(conversation_id=%s)',
        len(question_round.questions),
        conversation_id,
    )
    return PreflightResult(needs_clarification=True, question_round=question_round)


__all__ = [
    'PREFLIGHT_SYSTEM_PROMPT',
    'PreflightResult',
    'build_preflight_messages',
    'run_preflight_sweep',
]
