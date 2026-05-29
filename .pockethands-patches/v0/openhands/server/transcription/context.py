"""FULL context injection — the accuracy engine (PRD §2.1 ``context.py``).

Builds the ``prompt`` string passed to the Whisper backend. Whisper's ``prompt``
field biases the decoder toward supplied vocabulary, which is exactly how we get
Cursor-grade code-symbol accuracy (``handleUserAuthCallback`` transcribes
verbatim, not "handle user auth call back").

Three stacked sources, highest-value first so truncation keeps them:
  1. the caller's PERSONAL DICTIONARY (their own learned terms),
  2. CODE/REPO SYMBOLS near the cursor (extracted from ``cursor_context``),
  3. RECENT CONVERSATION turns from the user's JWT-isolated store.

The whole string is truncated to the Whisper prompt window (≈224 tokens). All
conversation resolution is keyed on ``user_id`` — NEVER cross users (rule 3).
"""
from __future__ import annotations

import logging
import re

logger = logging.getLogger(__name__)

#: Whisper's decoder prompt window is ~224 tokens. We approximate a token by a
#: whitespace-delimited word and keep the FRONT of the joined string (dictionary
#: + symbols are most valuable), dropping the tail if it overflows.
WHISPER_PROMPT_MAX_TOKENS = 224

#: Total distinct code symbols to inject. Mirrors Wispr's ~50 fn + ~50 class +
#: ~100 var budget collapsed to a single dedup'd, nearest-cursor-first cap.
MAX_SYMBOLS = 150

#: How many dictionary terms (already top-weighted) to inject before symbols.
MAX_TERMS_FROM_DICT = 50

#: Identifier-ish tokens: camelCase / snake_case names, dotted names
#: (``pubspec.yaml``), and shell-ish tokens (``git``). Punctuation is stripped.
_SYMBOL_RE = re.compile(r'[A-Za-z_][A-Za-z0-9_.\-]*')


def _looks_codey(token: str) -> bool:
    """Heuristic: prefer tokens that read like code over plain English words."""
    return (
        '_' in token
        or '.' in token
        or '-' in token
        or bool(re.search(r'[a-z][A-Z]', token))  # camelCase boundary
        or bool(re.search(r'[A-Za-z][0-9]', token))  # ident with digits
    )


def _extract_symbols(text: str, *, limit: int = MAX_SYMBOLS) -> str:
    """Extract dedup'd code-symbol tokens from ``text`` (nearest-cursor first).

    ``cursor_context`` is sent cursor-region-first by the client, so preserving
    first-seen order biases toward the symbols nearest the caret. Code-looking
    tokens are preferred; plain words backfill any remaining budget.
    """
    if not text:
        return ''
    seen: set[str] = set()
    codey: list[str] = []
    plain: list[str] = []
    for match in _SYMBOL_RE.finditer(text):
        tok = match.group(0).strip('.-')
        if not tok or tok in seen:
            continue
        seen.add(tok)
        (codey if _looks_codey(tok) else plain).append(tok)
    ordered = (codey + plain)[:limit]
    return ' '.join(ordered)


def _recent_convo_text(user_id, conversation_id, *, max_chars: int = 600) -> str:
    """Recent conversation text for ONLY ``(user_id, conversation_id)``.

    This is a per-user, JWT-isolated seam. The concrete store lives in upstream
    OpenHands (per-user volume); we resolve it lazily and fall back to ``''`` when
    the store is not reachable (e.g. unit-test isolation), so building a prompt
    NEVER fails on a missing/foreign conversation. Crucially it is keyed on
    ``user_id`` — there is no path by which one user's id reaches another user's
    conversation (rule 3).
    """
    if not user_id or not conversation_id:
        return ''
    try:
        # Resolved against the caller's own JWT-isolated conversation store at
        # runtime. Kept behind a guarded import so the overlay imports cleanly
        # without upstream present (unit tests), returning '' as the safe default.
        from .convo_store import recent_text_for_user  # type: ignore[import-not-found]
    except Exception:  # noqa: BLE001 — any resolution failure → no convo context
        return ''
    try:
        text = recent_text_for_user(user_id, conversation_id, max_chars=max_chars)
    except Exception:  # noqa: BLE001
        logger.debug('recent_convo_text unavailable for user/conv', exc_info=True)
        return ''
    return (text or '')[:max_chars]


def _truncate_to_whisper_window(
    text: str, *, max_tokens: int = WHISPER_PROMPT_MAX_TOKENS
) -> str:
    """Keep the first ``max_tokens`` whitespace tokens of ``text``."""
    tokens = text.split()
    if len(tokens) <= max_tokens:
        return ' '.join(tokens)
    return ' '.join(tokens[:max_tokens])


def build_context_prompt(
    *, user_id, conversation_id, cursor_context, dictionary
) -> str:
    """Assemble the Whisper biasing prompt (dictionary → symbols → convo).

    ``dictionary`` is the caller's OWN term list (already resolved per-user by
    :func:`dictionary.load_user_dictionary`). Order matters: highest-value
    sources go first so :func:`_truncate_to_whisper_window` keeps them.
    """
    parts: list[str] = []
    if dictionary:
        parts.append(' '.join(t for t in dictionary[:MAX_TERMS_FROM_DICT] if t))
    if cursor_context:
        parts.append(_extract_symbols(cursor_context))
    if conversation_id:
        parts.append(_recent_convo_text(user_id, conversation_id))
    joined = ' '.join(p for p in parts if p)
    return _truncate_to_whisper_window(joined)
