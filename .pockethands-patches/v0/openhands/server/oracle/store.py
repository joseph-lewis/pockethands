"""Per-user oracle decision store (append-only ``decisions.jsonl``).

PRD §5.1 — the Learned Oracle's durable memory. Every resolved Ralph
clarifying question (oracle-auto-answered OR human-answered) is appended
as one JSON record per line to::

    <users_root>/<user_id>/oracle/decisions.jsonl

``<user_id>`` is the authenticated JWT ``sub`` returned by
``get_user_id()`` in ``server/auth/github_oauth_user_auth.py`` — NEVER a
value taken from a request body or query string. This module re-validates
``user_id`` against ``^[a-z]+:[0-9]+$`` before any path concatenation, so
a malformed / traversal id (``../``, absolute path, trailing newline)
fails fast with :class:`InvalidUserId` and can never escape the per-user
tree. Per-user isolation (PRD §5, §1.1, AGENTS.md rule 3) is the
highest-priority invariant here: two users NEVER share a store.

Storage layout (README.md)::

    oracle/
      decisions.jsonl   # this module — append-only, one record per line
      index/            # features/engine tasks own this
      calibration.json  # calibration task owns this

A decision **record** is the PRD §5.1 schema (``id``, ``ts``,
``project_id``, ``question_text``, ``category``, ``options_presented``,
``features{...}``, ``answer{...}``, ``answered_by``, ``oracle_predicted``,
``oracle_confidence``, ``human_overrode``, ``embedding_ref``). This module
is a thin persistence layer: it stores whatever JSON-serialisable dict the
caller hands it and does NOT enforce the field set — the feature/engine
tasks (PRD §5.2) build records and pydantic models validate shape upstream.

Concurrency / durability model (mirrors ``provider_token_store``):

* :func:`append_decision` opens the file ``O_APPEND`` and holds
  ``fcntl.LOCK_EX`` for the whole write, then ``fsync``s. Append + the
  exclusive lock means concurrent writers serialise cleanly and each
  record lands as a complete newline-terminated line at end-of-file —
  the log survives container restarts (the persisted ``/.openhands``
  bind mount holds it) and a crash leaves whole prior records intact.
* :func:`read_decisions` holds ``LOCK_EX`` while reading the whole file
  and returns the records in append order. A blank or torn line (e.g. a
  write interrupted mid-syscall before a future ``fsync``) is skipped
  rather than raised, so one bad line can never nuke a user's entire
  recall history — resilience matters more than strictness for an
  append-only learning log.
"""
from __future__ import annotations

import fcntl
import json
import os
import re
from contextlib import contextmanager
from pathlib import Path
from typing import Iterator

#: Per-user state directory's parent under ``$HOME``. MUST stay identical
#: to ``provider_token_store._OPENHANDS_USERS_SUBPATH`` / ``refresh_tokens``
#: so every per-user file lands in the SAME ``<user_id>/`` dir.
_OPENHANDS_USERS_SUBPATH = ('.openhands', 'users')

#: Env var an operator may set to relocate the per-user state tree off the
#: ``$HOME``-derived default. Shared contract with ``provider_token_store``
#: (same var, same default) — the deploy points it at the persisted
#: ``/.openhands/users`` volume (FOLLOW-UP T-OH-S9) so the oracle log
#: survives ``--rm`` container restarts. Read fresh per call.
ENV_USERS_DIR = 'OPENHANDS_USERS_DIR'

#: Sub-directory under each ``<user_id>/`` that holds the oracle store.
ORACLE_SUBDIR = 'oracle'

#: File-name of the append-only decision log inside ``oracle/``.
DECISIONS_FILENAME = 'decisions.jsonl'

#: Allowed shape of the JWT ``sub``-derived user_id (PRD §2.3 / §5.1):
#: ``<provider>:<numeric>`` e.g. ``github:111``. ``\A``/``\Z`` (not
#: ``^``/``$``) so a trailing newline cannot satisfy the anchor and let
#: ``"github:111\n"`` concatenate into the path.
_USER_ID_RE = re.compile(r'\A[a-z]+:[0-9]+\Z')

#: Owner-only perms on first-time creation.
_USER_DIR_MODE = 0o700
_FILE_MODE = 0o600


class InvalidUserId(ValueError):
    """``user_id`` failed the path-traversal-safe regex.

    Raised by every public function BEFORE any filesystem interaction so a
    malformed user_id can never construct a :class:`Path` outside the
    per-user tree. PRD §5.1 / §2.3 / AGENTS.md rule 3.
    """


def _validate_user_id(user_id: object) -> str:
    if not isinstance(user_id, str) or not _USER_ID_RE.match(user_id):
        raise InvalidUserId(
            f'user_id must match {_USER_ID_RE.pattern}; got {user_id!r}'
        )
    return user_id


def _users_root() -> Path:
    """Return the per-user state-tree root (parent of every ``<user_id>``).

    Defaults to ``~/.openhands/users`` (``Path.home()``-derived, so the
    ``$HOME``-monkeypatching test fixtures isolate cleanly). Overridable via
    :data:`ENV_USERS_DIR` so the container deploy points it at the persisted
    ``/.openhands/users`` volume. Mirrors ``provider_token_store._users_root``
    so the two stores always agree on where ``<user_id>/`` lives.
    """
    override = os.environ.get(ENV_USERS_DIR)
    if override:
        return Path(override).expanduser()
    return Path.home().joinpath(*_OPENHANDS_USERS_SUBPATH)


def _oracle_dir(user_id: str) -> Path:
    return _users_root() / user_id / ORACLE_SUBDIR


def decisions_path(user_id: str) -> Path:
    """Absolute path to this user's ``decisions.jsonl`` (validated)."""
    _validate_user_id(user_id)
    return _oracle_dir(user_id) / DECISIONS_FILENAME


@contextmanager
def _locked_fd(path: Path, flags: int) -> Iterator[int]:
    """Open ``path`` with ``flags`` and hold ``LOCK_EX`` for the with-block."""
    fd = os.open(str(path), flags, _FILE_MODE)
    try:
        fcntl.flock(fd, fcntl.LOCK_EX)
        try:
            yield fd
        finally:
            fcntl.flock(fd, fcntl.LOCK_UN)
    finally:
        os.close(fd)


def read_decisions(user_id: str) -> list[dict]:
    """Return this user's decision records in append order.

    A missing file is NOT an error — a user with no recorded decisions
    yet collapses to ``[]`` (the engine's cold-start path, PRD §5.2).
    Blank lines and any line that fails to parse as a JSON object are
    skipped so a single torn line never breaks all future recall.

    Raises :class:`InvalidUserId` for a malformed ``user_id``.
    """
    _validate_user_id(user_id)
    path = _oracle_dir(user_id) / DECISIONS_FILENAME
    if not path.exists():
        return []
    records: list[dict] = []
    with _locked_fd(path, os.O_RDONLY) as fd:
        os.lseek(fd, 0, os.SEEK_SET)
        chunks: list[bytes] = []
        while True:
            buf = os.read(fd, 65536)
            if not buf:
                break
            chunks.append(buf)
    raw = b''.join(chunks).decode('utf-8', errors='replace')
    for line in raw.splitlines():
        line = line.strip()
        if not line:
            continue
        try:
            parsed = json.loads(line)
        except json.JSONDecodeError:
            continue  # torn/corrupt line — skip, never lose the rest
        if isinstance(parsed, dict):
            records.append(parsed)
    return records


def append_decision(user_id: str, record: dict) -> None:
    """Append one decision ``record`` to this user's ``decisions.jsonl``.

    Creates the per-user ``oracle/`` directory and the log file with
    owner-only permissions (0o700 / 0o600) on first write. The record is
    serialised to a single newline-terminated JSON line and written under
    ``LOCK_EX`` to a file opened ``O_APPEND``; the write is ``fsync``'d
    before the lock is released, so the line is durable across container
    restarts and concurrent appends never interleave.

    Raises :class:`InvalidUserId` for a malformed ``user_id`` and
    :class:`TypeError` if ``record`` is not a JSON-serialisable dict.
    """
    _validate_user_id(user_id)
    if not isinstance(record, dict):
        raise TypeError(
            f'record must be a dict; got {type(record).__name__}'
        )
    try:
        line = json.dumps(record, ensure_ascii=False, sort_keys=True)
    except (TypeError, ValueError) as exc:
        raise TypeError(f'record is not JSON-serialisable: {exc}') from exc
    payload = (line + '\n').encode('utf-8')

    oracle_dir = _oracle_dir(user_id)
    oracle_dir.mkdir(parents=True, exist_ok=True, mode=_USER_DIR_MODE)
    path = oracle_dir / DECISIONS_FILENAME
    with _locked_fd(path, os.O_WRONLY | os.O_CREAT | os.O_APPEND) as fd:
        written = 0
        while written < len(payload):
            written += os.write(fd, payload[written:])
        os.fsync(fd)
