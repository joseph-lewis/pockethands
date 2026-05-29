"""Context-injection prompt builder tests (PRD §2.1 ``context.py``, §2.5).

Pure-Python — runs in the local Ralph shell (no FastAPI / no network).
"""
from __future__ import annotations

from openhands.server.transcription import context


def test_extract_symbols_keeps_code_identifiers() -> None:
    text = 'please run git diff on pubspec.yaml then call handleUserAuthCallback'
    symbols = context._extract_symbols(text)
    assert 'handleUserAuthCallback' in symbols
    assert 'pubspec.yaml' in symbols


def test_extract_symbols_dedupes_and_prefers_codey() -> None:
    text = 'foo foo handleUserAuthCallback handleUserAuthCallback plain words here'
    symbols = context._extract_symbols(text).split()
    # No duplicates.
    assert len(symbols) == len(set(symbols))
    # Code-looking token ranks ahead of plain English backfill.
    assert symbols[0] == 'handleUserAuthCallback'


def test_truncate_to_whisper_window() -> None:
    long_text = ' '.join(f'tok{i}' for i in range(500))
    out = context._truncate_to_whisper_window(long_text, max_tokens=224)
    assert len(out.split()) == 224
    assert out.split()[0] == 'tok0'  # keeps the high-value front


def test_build_prompt_orders_dictionary_first() -> None:
    prompt = context.build_context_prompt(
        user_id='github:1',
        conversation_id=None,
        cursor_context='call handleUserAuthCallback here',
        dictionary=['myCustomTerm'],
    )
    assert prompt.split()[0] == 'myCustomTerm'
    assert 'handleUserAuthCallback' in prompt


def test_build_prompt_empty_when_no_sources() -> None:
    assert context.build_context_prompt(
        user_id='github:1', conversation_id=None, cursor_context=None, dictionary=[]
    ) == ''


def test_recent_convo_text_safe_default_without_store() -> None:
    # No upstream convo store in unit isolation → '' (never raises, never crosses).
    assert context._recent_convo_text('github:1', 'conv-123') == ''
    assert context._recent_convo_text(None, None) == ''
