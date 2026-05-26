"""Per-user provider-token store (file-locked read/write of ``provider_tokens.json``).

T-GL-S5 / PRD §2.3 + §2.4 + §3.

Owns the per-user ``provider_tokens.json`` file at
``~/.openhands/users/<user_id>/provider_tokens.json``. Three callers
mutate this file: the existing GitHub OAuth callback (writes the
``github`` key), this PRD's new ``/auth/gitlab/link/callback`` (writes
the ``gitlab`` key), and ``DELETE /api/v1/auth/linked-providers/gitlab``
(removes the ``gitlab`` key). The file is the single source of truth
for upstream ``GitLabService`` / ``GitHubService`` token reads, so the
never-clobber-other-keys invariant is mandatory: writing ``gitlab`` MUST
NOT clear ``github``, and deleting ``gitlab`` MUST preserve ``github``.

Concurrency model:

* Every read / write / delete acquires ``fcntl.LOCK_EX`` on the file
  for its entire critical section (PRD §2.3 mandate, T-GL-S5). That's
  stricter than read-vs-write separation (``LOCK_SH`` for reads) but
  the file is tiny and writes are rare, so the simpler invariant wins.
  Two concurrent writers serialise cleanly (last-write-wins); a
  concurrent reader sees either the pre-write or post-write document,
  never a half-written tail.
* The lock is acquired on a single open-file description (from
  ``os.open`` → unique fd), so the kernel's advisory ``flock`` queue
  works across threads in the same process AND across processes /
  containers that share the volume.

Security model:

* The ``<user_id>`` path component is the authenticated ``sub`` claim
  from the JWT (PRD §2.3 — never from client-controlled input). Even
  so, this module re-validates ``user_id`` against ``^[a-z]+:[0-9]+$``
  before any path concatenation — path traversal (``../``), absolute
  paths, or any non-canonical shape fails fast with
  :class:`InvalidUserId`. AGENTS.md rule 3 (per-user isolation) treats
  this as the highest-priority invariant.
* The provider key is similarly validated against ``^[a-z_]+$`` — the
  canonical ``ProviderType.value`` style (README §A.2). Rejecting
  unknown shapes here keeps the JSON document's top-level keys
  constrained to the known upstream provider set.

Wire format (matches upstream ``Secrets.provider_tokens_serializer``
output for the three Pydantic-known keys, with PocketHands extras
preserved verbatim — README §A.3 + §A.4)::

    {
      "github": {"token": "...", "user_id": "...", "host": "github.com"},
      "gitlab": {
        "token": "...", "user_id": "...", "host": "gitlab.com",
        "refresh_token": "...", "username": "...", "linked_at": "..."
      }
    }
"""
from __future__ import annotations

import fcntl
import json
import os
import re
from contextlib import contextmanager
from pathlib import Path
from typing import Iterator

#: Per-user state directory's parent under ``$HOME`` (PRD §0.2 —
#: confirmed against the live WSL host on 2026-05-25). NOT
#: ``~/.openhands-state/``.
_OPENHANDS_USERS_SUBPATH = ('.openhands', 'users')

#: Env var an operator may set to relocate the per-user state tree off the
#: ``$HOME``-derived default. Shared contract with ``refresh_tokens`` (both
#: own files in the SAME ``<user_id>`` dir, so they MUST resolve it
#: identically). The container's ``HOME`` is ``/root`` (ephemeral on ``--rm``
#: restart); the persisted bind mount is ``/.openhands``, so the deploy sets
#: ``OPENHANDS_USERS_DIR=/.openhands/users`` (FOLLOW-UP T-OH-S9). Read fresh
#: per call; left UNSET by the ``$HOME``-monkeypatching tests → default.
ENV_USERS_DIR = 'OPENHANDS_USERS_DIR'

#: File-name inside each per-user state directory.
PROVIDER_TOKENS_FILENAME = 'provider_tokens.json'

#: Allowed shape of the JWT ``sub``-derived user_id. PRD §2.3 mandates
#: ``^[a-z]+:[0-9]+$``; for v1 deployments this means
#: ``github:<numeric>``. Path traversal (``../``), absolute paths, and
#: any other shape are rejected upfront (AGENTS.md rule 3
#: path-traversal guard). Uses ``\A`` / ``\Z`` rather than ``^`` /
#: ``$`` so a trailing newline cannot satisfy the anchor — Python's
#: ``$`` matches before a final ``\n``, which would let
#: ``"github:111\n"`` slip through and concatenate into the path.
_USER_ID_RE = re.compile(r'\A[a-z]+:[0-9]+\Z')

#: Allowed shape of a provider key. Matches the lowercase
#: ``ProviderType.value`` style upstream uses (README §A.2 — values
#: like ``github``, ``gitlab``, ``bitbucket_data_center``,
#: ``azure_devops``). Same ``\A``/``\Z`` anchoring as ``_USER_ID_RE``.
_PROVIDER_RE = re.compile(r'\A[a-z_]+\Z')

#: Directory permissions on first-time creation (owner-only). Existing
#: dirs are NOT chmod'd — the live deploy creates the user dir via the
#: GitHub OAuth callback, which already enforces 0o700.
_USER_DIR_MODE = 0o700

#: File permissions on first-time creation (owner-only).
_TOKEN_FILE_MODE = 0o600


class InvalidUserId(ValueError):
    """The ``user_id`` argument failed the path-traversal-safe regex.

    Raised by every public function BEFORE any filesystem interaction
    so that a malformed user_id can never construct a :class:`Path`
    outside ``~/.openhands/users/``. PRD §2.3 / AGENTS.md rule 3.
    """


class InvalidProvider(ValueError):
    """The ``provider`` argument failed the ``^[a-z_]+$`` regex."""


class ProviderTokenStoreCorrupted(RuntimeError):
    """``provider_tokens.json`` exists but is not a valid JSON object.

    Operator-triage error: the on-disk file has been edited by hand
    incorrectly, or a partial write was interrupted. Callers should
    surface HTTP 500 — recovering automatically (e.g. by clobbering)
    would lose tokens. Manual repair via the runbook (T-GL-D1).
    """


def _validate_user_id(user_id: object) -> str:
    if not isinstance(user_id, str) or not _USER_ID_RE.match(user_id):
        raise InvalidUserId(
            f'user_id must match {_USER_ID_RE.pattern}; got {user_id!r}'
        )
    return user_id


def _validate_provider(provider: object) -> str:
    if not isinstance(provider, str) or not _PROVIDER_RE.match(provider):
        raise InvalidProvider(
            f'provider must match {_PROVIDER_RE.pattern}; got {provider!r}'
        )
    return provider


def _users_root() -> Path:
    """Return the per-user state-tree root (the parent of every ``<user_id>``).

    Defaults to ``~/.openhands/users`` (``Path.home()``-derived, so the
    ``$HOME``-monkeypatching fixtures keep isolating tests). Overridable via
    :data:`ENV_USERS_DIR` so the container deploy can point it at the
    persisted ``/.openhands/users`` volume instead of the ephemeral
    ``/root/.openhands``. Mirrors ``refresh_tokens._users_root`` so the two
    stores always agree on where ``<user_id>/`` lives.
    """
    override = os.environ.get(ENV_USERS_DIR)
    if override:
        return Path(override).expanduser()
    return Path.home().joinpath(*_OPENHANDS_USERS_SUBPATH)


def _user_dir(user_id: str) -> Path:
    return _users_root() / user_id


def _token_path(user_id: str) -> Path:
    return _user_dir(user_id) / PROVIDER_TOKENS_FILENAME


@contextmanager
def _locked_fd(path: Path, create: bool) -> Iterator[int]:
    """Open ``path`` and hold ``LOCK_EX`` for the duration of the with-block.

    ``create=True`` adds ``O_CREAT`` so first-time writers don't have
    to pre-touch the file. ``create=False`` lets the call fail with
    :class:`FileNotFoundError` if the file is missing — read/delete
    callers guard with ``path.exists()`` before entering this context
    so the error is structurally unreachable on those paths.
    """
    flags = os.O_RDWR
    if create:
        flags |= os.O_CREAT
    fd = os.open(str(path), flags, _TOKEN_FILE_MODE)
    try:
        fcntl.flock(fd, fcntl.LOCK_EX)
        try:
            yield fd
        finally:
            fcntl.flock(fd, fcntl.LOCK_UN)
    finally:
        os.close(fd)


def _read_fd(fd: int) -> dict:
    """Decode the JSON document at the start of ``fd``.

    Returns ``{}`` for an empty file. Raises
    :class:`ProviderTokenStoreCorrupted` for any non-object root or
    syntactically invalid JSON.
    """
    os.lseek(fd, 0, os.SEEK_SET)
    chunks: list[bytes] = []
    while True:
        buf = os.read(fd, 65536)
        if not buf:
            break
        chunks.append(buf)
    raw = b''.join(chunks)
    if not raw.strip():
        return {}
    try:
        parsed = json.loads(raw)
    except json.JSONDecodeError as exc:
        raise ProviderTokenStoreCorrupted(
            f'provider_tokens.json is not valid JSON: {exc}'
        ) from exc
    if not isinstance(parsed, dict):
        raise ProviderTokenStoreCorrupted(
            'provider_tokens.json root must be a JSON object'
        )
    return parsed


def _write_fd(fd: int, data: dict) -> None:
    """Serialise ``data`` and overwrite the file behind ``fd``.

    ``seek(0)+truncate+write+fsync`` keeps the file size correct when
    the new document is shorter than the old one (delete path) and
    forces the inode flush to disk before the lock is released — so a
    crash mid-iteration leaves a complete prior-or-current document on
    disk, never a half-written tail.
    """
    serialised = json.dumps(
        data, indent=2, sort_keys=True, ensure_ascii=False
    ).encode('utf-8')
    os.lseek(fd, 0, os.SEEK_SET)
    os.ftruncate(fd, 0)
    written = 0
    while written < len(serialised):
        written += os.write(fd, serialised[written:])
    os.fsync(fd)


def read(user_id: str) -> dict:
    """Return the user's full provider-tokens dict, or ``{}`` if absent.

    Reading a non-existent file is NOT an error — callers like the
    linked-providers GET handler (T-GL-S7) need to distinguish "no
    gitlab key" from "no file at all", and both collapse to "no gitlab
    linked" for the response shape.

    Raises :class:`InvalidUserId` for a malformed ``user_id``, or
    :class:`ProviderTokenStoreCorrupted` if the file exists but is
    unparseable.
    """
    _validate_user_id(user_id)
    path = _token_path(user_id)
    if not path.exists():
        return {}
    with _locked_fd(path, create=False) as fd:
        return _read_fd(fd)


def set_provider_token(
    user_id: str, provider: str, payload: dict
) -> None:
    """Atomically merge ``payload`` into the user's ``provider`` entry.

    The never-clobber invariant is preserved by reading the existing
    document under the same lock, replacing ONLY the targeted key, and
    writing the whole document back. A concurrent writer for a
    DIFFERENT provider serialises behind the lock, so its mutation
    composes with this one rather than racing it (test T-GL-S11
    asserts last-write-wins with no corruption).

    Creates the per-user directory and the file with owner-only
    permissions (0o700 / 0o600) on first write.
    """
    _validate_user_id(user_id)
    _validate_provider(provider)
    if not isinstance(payload, dict):
        raise TypeError(
            f'payload must be a dict; got {type(payload).__name__}'
        )
    user_dir = _user_dir(user_id)
    user_dir.mkdir(parents=True, exist_ok=True, mode=_USER_DIR_MODE)
    path = user_dir / PROVIDER_TOKENS_FILENAME
    with _locked_fd(path, create=True) as fd:
        existing = _read_fd(fd)
        existing[provider] = payload
        _write_fd(fd, existing)


def delete_provider_token(user_id: str, provider: str) -> bool:
    """Remove ``provider`` from the user's document if present.

    Returns ``True`` if a key was removed, ``False`` otherwise (missing
    file OR missing key — both collapse to the idempotent 204 outcome
    in the DELETE endpoint per PRD §1.2). The OTHER providers in the
    document are NEVER touched.
    """
    _validate_user_id(user_id)
    _validate_provider(provider)
    path = _token_path(user_id)
    if not path.exists():
        return False
    with _locked_fd(path, create=False) as fd:
        existing = _read_fd(fd)
        if provider not in existing:
            return False
        del existing[provider]
        _write_fd(fd, existing)
        return True
