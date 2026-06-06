"""Message→PRD synthesis seam for `POST /api/v1/ralph/synthesize` (PRD §6 Phase 3).

The synthesize endpoint (`server/routes/ralph.py`) turns a plain, possibly-vague
user message into a **checkbox PRD** (one that passes `_require_checkboxes()`)
with an inferred title, a TL;DR, and a tracker. The actual model call — a
**synthesis agent turn using the user's active LLM profile** — lives behind the
guarded seam in this module, mirroring the transcription overlay's
`postprocess.clean_transcript` precedent:

  * The overlay imports cleanly WITHOUT upstream OpenHands (the LLM / settings
    machinery is only present in the deployed container), so every concrete
    import here is inside a `try/except` and ANY failure degrades to `None`.
  * When the seam returns `None` (no upstream, no settings, model error, …) the
    endpoint falls back to `build_fallback_prd(message)`, a pure deterministic
    PRD that ALWAYS contains `- [ ]` tasks — so `/synthesize` never returns a
    PRD the existing `/start` would 422 on with `no_tracker_checkboxes`.

This task ships the endpoint + the synthesis seam ONLY. The richer synthesis
prompt asset (`pockethands/.openhands/microagents/ralph_synthesis.md` + the
overlay prompt) and the ambiguity-question / auto-start-`/start` behaviour are
the NEXT Phase-3 tracker tasks — they layer on top of this seam.
"""
from __future__ import annotations

import asyncio
import logging
import os
import re
from typing import Any, Optional

logger = logging.getLogger(__name__)

#: Hard wall-clock cap on the synthesis LLM call. A stalled provider / network
#: hang must degrade to the deterministic fallback rather than keep the
#: `/synthesize` request open until an outer proxy timeout. Overridable via env
#: for slow self-hosted models; clamped to a sane floor.
_SYNTH_TIMEOUT_ENV = 'POCKETHANDS_RALPH_SYNTH_TIMEOUT_SEC'
_DEFAULT_SYNTH_TIMEOUT_SEC = 90.0


def _synth_timeout_sec() -> float:
    try:
        val = float(os.environ.get(_SYNTH_TIMEOUT_ENV, _DEFAULT_SYNTH_TIMEOUT_SEC))
    except (TypeError, ValueError):
        return _DEFAULT_SYNTH_TIMEOUT_SEC
    return val if val >= 1.0 else _DEFAULT_SYNTH_TIMEOUT_SEC

#: Hard wall-clock cap on the classification LLM call (§3.1 Stage 2 / §4.2). The
#: classifier runs on the send path, so it must degrade to the Stage-1 heuristic
#: quickly rather than hold the request open. Default 12.0s, env-overridable,
#: clamped to a 1.0s floor (mirrors `_synth_timeout_sec`).
_CLASSIFY_TIMEOUT_ENV = 'POCKETHANDS_RALPH_CLASSIFY_TIMEOUT_SEC'
_DEFAULT_CLASSIFY_TIMEOUT_SEC = 12.0


def _classify_timeout_sec() -> float:
    try:
        val = float(
            os.environ.get(_CLASSIFY_TIMEOUT_ENV, _DEFAULT_CLASSIFY_TIMEOUT_SEC)
        )
    except (TypeError, ValueError):
        return _DEFAULT_CLASSIFY_TIMEOUT_SEC
    return val if val >= 1.0 else _DEFAULT_CLASSIFY_TIMEOUT_SEC

#: Matches an unchecked tracker checkbox — kept local (rather than importing
#: from `ralph.py`) so this module has no inbound dependency on the router and
#: stays import-light for unit tests.
_CHECKBOX_RE = re.compile(r'(?m)^[ \t]*[-*][ \t]+\[ \]')

#: Compact inline fallback synthesis instruction. Used ONLY when the richer
#: overlay prompt asset (`ralph_synthesis_prompt.md`, loaded below) cannot be
#: read — so the seam stays import-light and the unit tests pass without the
#: deployed image. The full instruction (incl. the clarifying-question
#: contract) lives in the markdown asset + the companion microagent
#: `pockethands/.openhands/microagents/ralph_synthesis.md`.
_FALLBACK_SYSTEM_PROMPT = (
    'You convert a developer\'s plain, possibly-vague request into a complete '
    'Ralph-runnable PRD in GitHub-flavoured Markdown. Output ONLY the Markdown '
    'PRD — no preamble, no code fence around the whole document.\n\n'
    'The PRD MUST contain, in order:\n'
    '1. A single H1 title (`# <concise title>`) inferred from the request.\n'
    '2. A `## TL;DR` section: 1-3 sentences restating the goal and scope.\n'
    '3. A `## Tasks` section: a tracker of `- [ ]` checkbox items, each an '
    'independently-verifiable, narrowly-scoped step (implement → test → '
    'verify). There MUST be at least one `- [ ]` checkbox or the loop rejects '
    'the PRD.\n\n'
    'Keep tasks concrete and ordered. Prefer 3-8 tasks. Do not invent features '
    'the request does not imply; default sensibly for unstated details.'
)

#: The overlay prompt asset that is the single source of truth for the
#: synthesis system prompt. Co-located with this module so the deployed image
#: ships it alongside the route.
_SYNTH_PROMPT_ASSET = os.path.join(
    os.path.dirname(os.path.abspath(__file__)), 'ralph_synthesis_prompt.md'
)

#: Strips a single leading HTML comment block (the asset's maintainer header,
#: which is documentation, not part of the model-facing system prompt).
_LEADING_HTML_COMMENT_RE = re.compile(r'\A\s*<!--.*?-->\s*', re.DOTALL)


def _load_synthesis_system_prompt() -> str:
    """Read the overlay prompt asset; fall back to the inline default.

    Pure-ish (reads one bundled file at import time). Any read error degrades
    to ``_FALLBACK_SYSTEM_PROMPT`` so the seam never fails to import.
    """
    try:
        with open(_SYNTH_PROMPT_ASSET, encoding='utf-8') as fh:
            raw = fh.read()
    except Exception:  # noqa: BLE001 — OSError (missing/perm) OR UnicodeDecodeError
        # WARNING (not debug): a missing/corrupt asset silently degrades to the
        # compact fallback, which lacks the ask-if-ambiguous question contract —
        # a packaging/deploy slip must be visible in logs, not swallowed.
        logger.warning(
            'synthesis prompt asset unreadable (%s); using inline fallback '
            '(ambiguity-question contract reduced) — check packaging',
            _SYNTH_PROMPT_ASSET,
            exc_info=True,
        )
        return _FALLBACK_SYSTEM_PROMPT
    body = _LEADING_HTML_COMMENT_RE.sub('', raw).strip()
    return body or _FALLBACK_SYSTEM_PROMPT


#: Resolved synthesis instruction (asset if present, else inline fallback).
SYNTHESIS_SYSTEM_PROMPT = _load_synthesis_system_prompt()


#: Compact inline fallback classification instruction. Used ONLY when the richer
#: overlay prompt asset (`ralph_classify_prompt.md`, loaded below) cannot be
#: read — so the seam stays import-light and the unit tests pass without the
#: deployed image. The full instruction (definitions + few-shot examples, incl.
#: the marionette/playwright nuance) lives in the markdown asset.
_FALLBACK_CLASSIFY_PROMPT = (
    'You are a fast router for a coding assistant. Read ONE developer chat '
    'message and decide whether it should run as a single normal agent turn '
    '("agent", a small task) or as an autonomous, multi-step build loop '
    '("autopilot", a big job). Output ONLY a single JSON object on one line — '
    'no preamble, no commentary, no code fence — with exactly these keys: '
    '{"route": "agent" | "autopilot", "confidence": 0.0-1.0, '
    '"reason": "<= 12 words"}. `confidence` is your confidence in [0,1] that '
    'the message is an AUTOPILOT big job; a small task is route "agent" with a '
    'LOW confidence. BIG jobs: building/migrating a whole feature or codebase, '
    'refactoring/testing across many files, explicit "overnight"/"keep going '
    'until it passes"/"loop" intent, or a full e2e/QA sweep (marionette/'
    'playwright across the app). SMALL tasks: questions, single-file or '
    'single-symbol edits, one short concrete change, or running ONE existing '
    'test once. A FULL QA sweep is autopilot; running ONE existing test once '
    'is agent.'
)

#: The overlay prompt asset that is the single source of truth for the
#: classification system prompt. Co-located with this module so the deployed
#: image ships it alongside the route.
_CLASSIFY_PROMPT_ASSET = os.path.join(
    os.path.dirname(os.path.abspath(__file__)), 'ralph_classify_prompt.md'
)


def _load_classify_system_prompt() -> str:
    """Read the overlay classify prompt asset; fall back to the inline default.

    Pure-ish (reads one bundled file at import time). Any read error degrades to
    ``_FALLBACK_CLASSIFY_PROMPT`` so the seam never fails to import.
    """
    try:
        with open(_CLASSIFY_PROMPT_ASSET, encoding='utf-8') as fh:
            raw = fh.read()
    except Exception:  # noqa: BLE001 — OSError (missing/perm) OR UnicodeDecodeError
        # WARNING (not debug): a missing/corrupt asset silently degrades to the
        # compact fallback, which lacks the few-shot examples — a packaging slip
        # must be visible in logs, not swallowed.
        logger.warning(
            'classify prompt asset unreadable (%s); using inline fallback '
            '(few-shot examples reduced) — check packaging',
            _CLASSIFY_PROMPT_ASSET,
            exc_info=True,
        )
        return _FALLBACK_CLASSIFY_PROMPT
    body = _LEADING_HTML_COMMENT_RE.sub('', raw).strip()
    return body or _FALLBACK_CLASSIFY_PROMPT


#: Resolved classification instruction (asset if present, else inline fallback).
CLASSIFY_SYSTEM_PROMPT = _load_classify_system_prompt()


def _derive_title(message: str) -> str:
    """Infer a concise H1 title from the request's first line/sentence.

    Pure + deterministic (unit-testable). Falls back to a stable default when
    the message is blank so the fallback PRD always has a real H1.
    """
    text = (message or '').strip()
    if not text:
        return 'Ralph synthesized task'
    # First line, then first sentence within it.
    first_line = text.splitlines()[0].strip()
    sentence = re.split(r'(?<=[.!?])\s', first_line, maxsplit=1)[0].strip()
    title = sentence or first_line
    title = re.sub(r'\s+', ' ', title)
    if len(title) > 60:
        title = title[:57].rstrip() + '…'
    return title[0].upper() + title[1:] if title else 'Ralph synthesized task'


#: Runtime override appended to the synthesis system prompt when the host dials
#: the ask threshold back to material-only (`ralph_mode_ask_if_ambiguous` is
#: false, §5.2). The asset asks EAGERLY by default; this paragraph narrows that
#: to "ask only when it materially changes what gets built" WITHOUT a code or
#: asset change — the operator's dial-back knob.
_MATERIAL_ONLY_ASK_OVERRIDE = (
    '\n\n## Ask-threshold override (host: ralph_mode_ask_if_ambiguous = false)\n\n'
    'The host has dialled the ask threshold back to MATERIAL-ONLY, overriding '
    'the eager default above. Ask a clarifying question ONLY when the request '
    'is genuinely ambiguous in a way that MATERIALLY changes what gets built '
    '(multiple valid approaches, or missing information that changes the '
    'output). For anything minor, stylistic, or trivially reversible, do NOT '
    'ask — pick a sensible default, note the assumption, and synthesize the '
    'PRD directly.'
)


def build_synthesis_messages(
    message: str,
    selected_repository: Optional[str] = None,
    *,
    ask_if_ambiguous: bool = True,
) -> list[dict[str, str]]:
    """Build the chat messages for the synthesis turn (system + user).

    ``ask_if_ambiguous`` (§5.2) sets the synthesis ask threshold. The resolved
    system prompt asks EAGERLY by default (``True`` — ask whenever genuinely
    unsure). When the host dials the flag back to ``False`` a material-only
    override is appended so the model asks ONLY when the ambiguity materially
    changes what gets built — switching modes needs no code or asset change. The
    default (``True``) returns the system prompt verbatim.
    """
    system = SYNTHESIS_SYSTEM_PROMPT
    if not ask_if_ambiguous:
        system = system + _MATERIAL_ONLY_ASK_OVERRIDE
    user_parts = [f'Request:\n{(message or "").strip()}']
    if selected_repository:
        user_parts.append(f'\nTarget repository: {selected_repository}')
    user_parts.append(
        '\nWrite the checkbox PRD now (Markdown only, with `- [ ]` tasks).'
    )
    return [
        {'role': 'system', 'content': system},
        {'role': 'user', 'content': ''.join(user_parts)},
    ]


def build_fallback_prd(message: str) -> str:
    """Deterministic checkbox PRD used when the LLM seam is unavailable.

    ALWAYS contains `- [ ]` tasks so the synthesized PRD passes
    `_require_checkboxes()` regardless of model availability. Pure + testable.
    """
    summary = (message or '').strip() or 'Build the requested change.'
    title = _derive_title(message)
    return (
        f'# {title}\n\n'
        '## TL;DR\n\n'
        f'{summary}\n\n'
        '## Tasks\n\n'
        f'- [ ] Implement: {summary}\n'
        '- [ ] Add tests covering the new behaviour.\n'
        '- [ ] Verify the change end-to-end and update docs if needed.\n'
    )


def has_checkboxes(markdown: Optional[str]) -> bool:
    """True iff `markdown` has at least one `- [ ]` tracker checkbox."""
    return bool(markdown) and _CHECKBOX_RE.search(markdown) is not None


def _extract_content(response: Any) -> Optional[str]:
    """Pull the assistant text out of a litellm/OpenHands completion response.

    Tolerant of both attribute-style (`ModelResponse`) and dict-style shapes so
    the seam survives minor upstream API drift; returns `None` if it can't find
    a non-empty string.
    """
    try:
        choices = getattr(response, 'choices', None)
        if choices is None and isinstance(response, dict):
            choices = response.get('choices')
        first = choices[0]
        msg = getattr(first, 'message', None)
        if msg is None and isinstance(first, dict):
            msg = first.get('message')
        content = getattr(msg, 'content', None)
        if content is None and isinstance(msg, dict):
            content = msg.get('content')
        if isinstance(content, str) and content.strip():
            return content.strip()
    except (AttributeError, IndexError, KeyError, TypeError):
        return None
    return None


async def synthesize_prd_markdown(
    user_id: str,
    message: str,
    *,
    conversation_id: Optional[str] = None,
    selected_repository: Optional[str] = None,
    ask_if_ambiguous: bool = True,
) -> Optional[str]:
    """Run the synthesis turn with the user's active LLM profile → PRD markdown.

    Returns the model's PRD markdown on success, or `None` on ANY failure (no
    upstream OpenHands in this process, no settings file, model/credential
    error, empty output) — the caller then uses `build_fallback_prd`. Every
    concrete import is guarded so the overlay imports cleanly without upstream
    (transcription `postprocess` precedent).
    """
    try:  # noqa: SIM105 — concrete machinery only exists in the deployed image
        from openhands.app_server.settings.file_settings_store import (
            FileSettingsStore,
        )
        from openhands.llm.llm import LLM
    except Exception:  # noqa: BLE001 — seam absent → deterministic fallback
        logger.debug(
            'PRD synthesis LLM machinery unavailable; deterministic fallback',
            exc_info=True,
        )
        return None

    try:
        store = await FileSettingsStore.get_instance(user_id)
        settings = await store.load()
        if settings is None:
            return None
        llm_config = settings.agent_settings.llm
        llm = LLM(config=llm_config)
        messages = build_synthesis_messages(
            message, selected_repository, ask_if_ambiguous=ask_if_ambiguous
        )
        # `LLM.completion` is a synchronous litellm wrapper — run off the loop,
        # under a hard timeout so a hung provider degrades to the fallback
        # instead of holding the request open until an outer proxy timeout.
        response = await asyncio.wait_for(
            asyncio.to_thread(llm.completion, messages=messages),
            timeout=_synth_timeout_sec(),
        )
        return _extract_content(response)
    except asyncio.TimeoutError:
        logger.warning(
            'PRD synthesis turn timed out after %.0fs; deterministic fallback',
            _synth_timeout_sec(),
        )
        return None
    except Exception:  # noqa: BLE001 — any model/settings error → fallback
        logger.warning(
            'PRD synthesis turn failed for user; using deterministic fallback',
            exc_info=True,
        )
        return None


def build_classification_messages(
    message: str, selected_repository: Optional[str] = None
) -> list[dict[str, str]]:
    """Build the chat messages for the classification turn (system + user)."""
    user_parts = [f'Message:\n{(message or "").strip()}']
    if selected_repository:
        user_parts.append(f'\nTarget repository: {selected_repository}')
    user_parts.append('\nClassify it now (JSON object only).')
    return [
        {'role': 'system', 'content': CLASSIFY_SYSTEM_PROMPT},
        {'role': 'user', 'content': ''.join(user_parts)},
    ]


async def classify_task_route(
    user_id: str,
    message: str,
    *,
    conversation_id: Optional[str] = None,
    selected_repository: Optional[str] = None,
) -> Optional[str]:
    """Run the classification turn with the user's active LLM profile.

    Returns the model's raw response text (expected to be a strict JSON object
    `{route, confidence, reason}`) on success, or `None` on ANY failure (no
    upstream OpenHands in this process, no settings file, model/credential
    error, empty output, timeout). The caller (`ralph.py`) parses the JSON
    defensively and degrades to the `agent`/`fallback` route on `None` or an
    unparseable body — classification NEVER blocks the send.

    Mirrors `synthesize_prd_markdown()`: every concrete import is guarded so the
    overlay imports cleanly without upstream, and the model call runs off the
    event loop under a hard wall-clock cap.
    """
    try:  # noqa: SIM105 — concrete machinery only exists in the deployed image
        from openhands.app_server.settings.file_settings_store import (
            FileSettingsStore,
        )
        from openhands.llm.llm import LLM
    except Exception:  # noqa: BLE001 — seam absent → caller falls back to agent
        logger.debug(
            'task classify LLM machinery unavailable; caller falls back to agent',
            exc_info=True,
        )
        return None

    try:
        store = await FileSettingsStore.get_instance(user_id)
        settings = await store.load()
        if settings is None:
            return None
        llm_config = settings.agent_settings.llm
        llm = LLM(config=llm_config)
        messages = build_classification_messages(message, selected_repository)
        # `LLM.completion` is a synchronous litellm wrapper — run off the loop,
        # under a hard timeout so a hung provider degrades to the heuristic
        # fallback instead of holding the send open until an outer proxy timeout.
        response = await asyncio.wait_for(
            asyncio.to_thread(llm.completion, messages=messages),
            timeout=_classify_timeout_sec(),
        )
        return _extract_content(response)
    except asyncio.TimeoutError:
        logger.warning(
            'task classify turn timed out after %.0fs; caller falls back to agent',
            _classify_timeout_sec(),
        )
        return None
    except Exception:  # noqa: BLE001 — any model/settings error → fallback
        logger.warning(
            'task classify turn failed for user; caller falls back to agent',
            exc_info=True,
        )
        return None


__all__ = [
    'SYNTHESIS_SYSTEM_PROMPT',
    'CLASSIFY_SYSTEM_PROMPT',
    'build_synthesis_messages',
    'build_classification_messages',
    'build_fallback_prd',
    'has_checkboxes',
    'synthesize_prd_markdown',
    'classify_task_route',
]
