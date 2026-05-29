"""Secrets-hygiene + env-swappability guard (PRD §7 AC-5, AGENTS.md rule 2).

AC-5: "``GROQ_API_KEY`` is NOT in git; backend is swappable via env with zero
code change." Two halves:

1. **No secret in the source.** No API-key *literal* (``gsk_...`` / ``sk-...``)
   and no literal assignment to ``GROQ_API_KEY`` / ``OPENAI_API_KEY`` may appear
   anywhere in the committed transcription overlay (the only code this PRD owns).
   Keys are read at runtime from ``os.environ`` only — see ``backends.py``.
2. **Zero-code-change backend swap.** Flipping
   ``POCKETHANDS_TRANSCRIPTION_BACKEND`` between two ``get_backend()`` calls (no
   reimport, no edit) must return a different backend class.

Pure-Python, hermetic — scans the overlay source on disk (what gets committed)
rather than shelling out to git, so it runs unconditionally in the Ralph shell.
"""
from __future__ import annotations

import re
from pathlib import Path

import pytest

from openhands.server.transcription import backends

# Overlay roots that this PRD produces and is responsible for.
_V0_ROOT = Path(__file__).resolve().parents[2]
_SOURCE_DIRS = (
    _V0_ROOT / 'openhands' / 'server' / 'transcription',
    _V0_ROOT / 'tests' / 'transcription',
)

# A committed Groq/OpenAI secret looks like ``gsk_<40+ chars>`` / ``sk-<20+ chars>``.
_SECRET_LITERAL = re.compile(r'\bgsk_[A-Za-z0-9]{20,}|\bsk-[A-Za-z0-9]{20,}')
# A literal assignment of a key var to a non-empty string (e.g. binding the env
# var name directly to a quoted value instead of reading it from os.environ).
_LITERAL_ASSIGN = re.compile(
    r'''(GROQ|OPENAI)_API_KEY['"]?\s*[:=]\s*['"][^'"]+['"]'''
)


def _source_files() -> list[Path]:
    files: list[Path] = []
    for root in _SOURCE_DIRS:
        files.extend(p for p in root.rglob('*.py') if '__pycache__' not in p.parts)
    return files


def test_overlay_source_dirs_exist() -> None:
    # Guard the guard: if the tree moves, fail loudly rather than silently pass.
    for root in _SOURCE_DIRS:
        assert root.is_dir(), f'expected overlay source dir missing: {root}'
    assert _source_files(), 'no overlay .py files found to scan'


def test_no_api_key_literal_committed() -> None:
    offenders: list[str] = []
    for path in _source_files():
        text = path.read_text(encoding='utf-8')
        for lineno, line in enumerate(text.splitlines(), start=1):
            if _SECRET_LITERAL.search(line):
                offenders.append(f'{path}:{lineno}')
    assert not offenders, f'API-key literal(s) committed in overlay: {offenders}'


def test_no_literal_key_assignment() -> None:
    offenders: list[str] = []
    for path in _source_files():
        text = path.read_text(encoding='utf-8')
        for lineno, line in enumerate(text.splitlines(), start=1):
            if _LITERAL_ASSIGN.search(line):
                offenders.append(f'{path}:{lineno} -> {line.strip()}')
    assert not offenders, (
        'GROQ_API_KEY / OPENAI_API_KEY must be read from os.environ, never '
        f'assigned a literal: {offenders}'
    )


def test_keys_are_read_from_environ_only() -> None:
    # The backend module must reach the keys via os.environ, not a hardcoded value.
    src = (
        _V0_ROOT / 'openhands' / 'server' / 'transcription' / 'backends.py'
    ).read_text(encoding='utf-8')
    assert "os.environ.get('GROQ_API_KEY')" in src
    assert "os.environ.get('OPENAI_API_KEY')" in src


def test_backend_swappable_at_runtime_zero_code_change(
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    # Same process, no reimport, no edit — only the env var changes.
    monkeypatch.setenv(backends.BACKEND_ENV, 'groq')
    first = backends.get_backend()
    monkeypatch.setenv(backends.BACKEND_ENV, 'openai')
    second = backends.get_backend()
    monkeypatch.setenv(backends.BACKEND_ENV, 'local')
    third = backends.get_backend()
    assert isinstance(first, backends.GroqWhisperBackend)
    assert isinstance(second, backends.OpenAIWhisperBackend)
    assert isinstance(third, backends.LocalFasterWhisperBackend)
    # Distinct classes prove the swap is real, not a cached singleton.
    assert len({type(first), type(second), type(third)}) == 3
