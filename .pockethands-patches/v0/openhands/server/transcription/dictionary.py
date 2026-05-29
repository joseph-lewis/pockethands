"""The learned personal dictionary (context-injection layer 4) — PER-USER ISOLATED.

> **User-confirmed requirement (PRD §2.1, rule 3):** the learned dictionary is
> isolated per-user. No user ever learns or reuses words learned from another
> user. Isolation is by **per-user filesystem namespacing keyed on the JWT
> ``sub``** — NOT a global / shared store.

Storage layout
--------------
``<state_root>/users/<user_safe_id>/transcription_dictionary.json``

- ``<state_root>``    defaults to ``~/.openhands`` and is overridable via
  ``POCKETHANDS_TRANSCRIPTION_STATE_DIR`` (tests + deploy tuning).
- ``<user_safe_id>``  is the sanitised JWT ``sub`` (e.g. ``github:42229769`` →
  ``github-42229769``). The sanitiser mirrors the house ``_sanitize_user_safe_id``
  used across the catalog / opt-ins routers (T-AP-E5 path-traversal guard): a
  ``sub`` that does not reduce to a safe id reads/writes NOTHING (returns empty /
  no-ops) rather than escaping the state root.

Isolation guarantee (the whole point)
--------------------------------------
Every function here takes ``user_id`` and touches ONLY that user's path. There is
no code path that lists ``<state_root>/users/``, merges across users, or seeds one
user from another. ``load_user_dictionary(A)`` and ``load_user_dictionary(B)``
resolve to physically separate files; B can never observe a term A added.
"""
from __future__ import annotations

import json
import logging
import os
import re
import tempfile
from pathlib import Path

logger = logging.getLogger(__name__)

#: Leading char alphanumeric so the value can never collide with a CLI option;
#: max 32 chars; no path separators. Mirrors the house pattern (T-AP-E5 lesson).
_USER_SAFE_ID_RE = re.compile(r'^[A-Za-z0-9][A-Za-z0-9-]{0,31}$')

#: Env override for the per-user state root (default ``~/.openhands``).
STATE_DIR_ENV = 'POCKETHANDS_TRANSCRIPTION_STATE_DIR'

#: Dictionary filename inside each user's directory.
_DICT_FILENAME = 'transcription_dictionary.json'

#: Cap on how many top-weighted terms ``load_user_dictionary`` returns. The
#: context builder caps again to the Whisper prompt window; this is a sane upper
#: bound so a runaway dictionary can't blow the prompt.
MAX_TERMS_RETURNED = 50

_FILE_MODE = 0o600
_DIR_MODE = 0o700


def _sanitize_user_safe_id(user_id: object) -> str | None:
    """Sanitise a raw identity (e.g. ``github:12345``) to a ``user_safe_id``.

    ``[^A-Za-z0-9-]`` → ``-``, truncated to 32 chars. Returns ``None`` if the
    result does not match :data:`_USER_SAFE_ID_RE` (empty, leading non-alnum,
    etc.) — callers turn that into "no dictionary" rather than touching disk.
    """
    if not isinstance(user_id, str) or not user_id:
        return None
    safe = re.sub(r'[^A-Za-z0-9-]', '-', user_id)[:32]
    return safe if _USER_SAFE_ID_RE.fullmatch(safe) else None


def _state_root() -> Path:
    raw = os.environ.get(STATE_DIR_ENV)
    return Path(raw) if raw else Path.home() / '.openhands'


def _dictionary_path(user_id: object) -> Path | None:
    """Resolve the caller's OWN dictionary path, or ``None`` for an unsafe id.

    The path is a pure function of the sanitised ``user_id``; there is no
    argument by which a caller can reach another user's file.
    """
    safe = _sanitize_user_safe_id(user_id)
    if safe is None:
        return None
    return _state_root() / 'users' / safe / _DICT_FILENAME


def _read_weights(path: Path) -> dict[str, int]:
    try:
        raw = json.loads(path.read_text(encoding='utf-8'))
    except (OSError, ValueError):
        return {}
    terms = raw.get('terms') if isinstance(raw, dict) else None
    if not isinstance(terms, dict):
        return {}
    out: dict[str, int] = {}
    for term, weight in terms.items():
        if isinstance(term, str) and term and isinstance(weight, int):
            out[term] = weight
    return out


def _write_weights(path: Path, weights: dict[str, int]) -> None:
    """Atomically persist ``weights`` to ``path`` with 0600 perms (own dir only)."""
    path.parent.mkdir(parents=True, exist_ok=True, mode=_DIR_MODE)
    payload = json.dumps({'version': 1, 'terms': weights}, ensure_ascii=False)
    fd, tmp = tempfile.mkstemp(dir=str(path.parent), prefix='.dict-', suffix='.tmp')
    try:
        with os.fdopen(fd, 'w', encoding='utf-8') as fh:
            fh.write(payload)
        os.chmod(tmp, _FILE_MODE)
        os.replace(tmp, path)
    finally:
        if os.path.exists(tmp):
            os.unlink(tmp)


def load_user_dictionary(user_id: object) -> list[str]:
    """Return the top-weighted terms for ONLY ``user_id`` (highest weight first).

    Empty list when the id is unsafe or the user has no dictionary yet. Reads
    exactly one path — the caller's own — so it can never surface another user's
    terms (rule 3).
    """
    path = _dictionary_path(user_id)
    if path is None or not path.exists():
        return []
    weights = _read_weights(path)
    ranked = sorted(weights.items(), key=lambda kv: (-kv[1], kv[0]))
    return [term for term, _ in ranked[:MAX_TERMS_RETURNED]]


def add_term(user_id: object, term: object) -> bool:
    """Increment the weight of ``term`` in the caller's OWN dictionary.

    Writes go ONLY to ``user_id``'s ``<sub>`` path. Returns ``True`` on a
    successful write, ``False`` for an unsafe id / blank term.
    """
    path = _dictionary_path(user_id)
    if path is None or not isinstance(term, str):
        return False
    cleaned = term.strip()
    if not cleaned:
        return False
    weights = _read_weights(path) if path.exists() else {}
    weights[cleaned] = weights.get(cleaned, 0) + 1
    _write_weights(path, weights)
    return True


def record_correction(user_id: object, wrong_text: object, correct_text: object) -> bool:
    """Learn from a ``wrong_text`` → ``correct_text`` correction pair.

    The corrected term is what we want Whisper biased toward next time, so it is
    the value that gains weight. Per-user only — never merged across users.
    """
    if not isinstance(correct_text, str):
        return False
    return add_term(user_id, correct_text)
