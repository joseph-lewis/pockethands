"""File-backed OAuth CSRF state store — PocketHands Fix D (T-OH-S4).

PRD POCKETHANDS_OAUTH_HARDENING §1.5. Replaces the former in-process
``github_oauth_user_auth._state_store`` dict so that in-flight GitHub
logins survive a container restart (the failure traced in PRD §0.1: a
``systemctl restart`` between ``/auth/github/login`` and the callback
dropped every pending state, dead-ending the user on a raw-JSON error).

Storage model
-------------
* One directory, ``OPENHANDS_OAUTH_STATE_DIR`` (default
  ``~/.openhands/oauth_state/``), mode ``0700``.
* One file per state token, ``<state_token>.json``, mode ``0600``::

      {"redirect": "oh://auth/callback",
       "expires_at": 1779999999.0,
       "created_at": 1779998199.0}

* Writes are atomic: a ``tempfile`` sibling is written + ``fsync``'d, then
  ``os.replace``'d into place. No file-locking — the high-entropy state
  token is the key, tokens collide ~never, and ``pop`` is the only mutating
  read (see below).
* A write-through LRU cache (size :data:`LRU_MAXSIZE`) sits on top to spare
  the same-process hot path (login → callback within seconds) a disk read.
  The file is always the source of truth; the LRU is invalidated on ``pop``.

Pop semantics (exactly-once, restart-safe)
------------------------------------------
``pop`` atomically ``os.rename``'s the state file to a unique sibling
``.consumed-<pid>-<uuid>`` BEFORE reading it. On POSIX ``rename(2)`` is
atomic, so under two concurrent callback hits with the same state exactly
one rename wins; the loser gets ``FileNotFoundError`` and is treated as
"invalid or expired state" (→ the Fix B friendly retry page). The rename
target is a sibling (same filesystem) so the rename can never fail with
``EXDEV``. The consumed file is unlinked after the read.

The store deliberately does NOT filter on expiry in ``pop`` — it returns the
stored ``(redirect, expires_at)`` verbatim and lets the caller
(``github_callback``) decide, preserving the existing "Expired state"
error path. ``gc`` is what physically reaps expired files, lazily on each
``/auth/github/login`` (the historical ``_gc_states`` cadence).
"""
from __future__ import annotations

import collections
import json
import logging
import os
import tempfile
import threading
import time
import uuid
from pathlib import Path

logger = logging.getLogger(__name__)

#: Env var an operator may set (systemd EnvironmentFile) to relocate the
#: state directory — primarily a test seam (the ``state_store_dir`` fixture
#: points it at a tmp dir). Read fresh on every call so a deploy can move it
#: without a rebuild.
ENV_STATE_DIR = 'OPENHANDS_OAUTH_STATE_DIR'

#: Default location, under the per-deploy ``~/.openhands`` tree. NOT
#: user-namespaced: the state token is the lookup key and isn't bound to a
#: user id until the callback resolves (PRD §2.2).
DEFAULT_STATE_DIR = '~/.openhands/oauth_state'

#: Directory / file permission invariants (PRD §1.5). Enforced explicitly via
#: ``chmod`` after creation so the process umask can't loosen them.
DIR_MODE = 0o700
FILE_MODE = 0o600

#: Write-through cache size. 256 in-flight logins per process is generous —
#: each is consumed within the state TTL and evicted LRU-style past the cap.
LRU_MAXSIZE = 256

#: state token → (redirect, expires_at). Module-global so it survives across
#: requests in one process; reset only by a process restart / module reload.
_lru: 'collections.OrderedDict[str, tuple[str, float]]' = collections.OrderedDict()
_lru_lock = threading.Lock()


def _state_dir() -> Path:
    """Return the state directory, creating it ``0700`` if absent.

    Reads :data:`ENV_STATE_DIR` fresh on every call. ``mkdir``'s mode is
    subject to the umask, so we ``chmod`` afterwards to pin ``0700`` even on
    an already-existing dir (e.g. one the test fixture pre-created with the
    default umask).
    """
    raw = os.environ.get(ENV_STATE_DIR) or DEFAULT_STATE_DIR
    path = Path(raw).expanduser()
    path.mkdir(parents=True, exist_ok=True)
    try:
        os.chmod(path, DIR_MODE)
    except OSError as e:  # pragma: no cover - perms set by another owner.
        logger.warning('could not chmod state dir %s to %o: %s', path, DIR_MODE, e)
    return path


def _file_for(state: str, base: Path) -> Path:
    """Resolve ``<base>/<state>.json``, rejecting path-traversal tokens.

    Real tokens are ``secrets.token_urlsafe(32)`` (``[A-Za-z0-9_-]`` only),
    so this guard never fires in production; it is defense-in-depth against a
    crafted ``state`` query param escaping the directory.
    """
    if (
        not state
        or os.sep in state
        or (os.altsep and os.altsep in state)
        or '\x00' in state
        or '..' in state
    ):
        raise ValueError(f'unsafe state token: {state!r}')
    path = base / f'{state}.json'
    if path.parent != base:
        raise ValueError(f'unsafe state token: {state!r}')
    return path


def put(state: str, redirect: str, expires_at: float) -> None:
    """Persist a CSRF state entry (write-through: file + LRU).

    Atomic on disk via a sibling ``tempfile`` + ``fsync`` + ``os.replace``.
    The file is written ``0600``; a failed write leaves no partial file and
    raises (the caller is mid-login, so surfacing the error is correct).
    """
    base = _state_dir()
    path = _file_for(state, base)
    payload = {
        'redirect': redirect,
        'expires_at': float(expires_at),
        'created_at': float(time.time()),
    }
    data = json.dumps(payload).encode('utf-8')

    fd, tmp_name = tempfile.mkstemp(dir=str(base), prefix='.put-', suffix='.tmp')
    try:
        with os.fdopen(fd, 'wb') as fh:
            fh.write(data)
            fh.flush()
            os.fsync(fh.fileno())
        os.chmod(tmp_name, FILE_MODE)
        os.replace(tmp_name, path)
    except BaseException:
        try:
            os.unlink(tmp_name)
        except OSError:
            pass
        raise

    with _lru_lock:
        _lru[state] = (redirect, float(expires_at))
        _lru.move_to_end(state)
        while len(_lru) > LRU_MAXSIZE:
            _lru.popitem(last=False)


def pop(state: str) -> tuple[str, float] | None:
    """Atomically consume a state entry. Returns ``(redirect, expires_at)``.

    Exactly-once even under concurrent callbacks with the same state: the
    file is ``os.rename``'d to a unique sibling before reading, so only one
    caller wins and the rest get ``None``. The LRU entry is invalidated up
    front so the file stays the source of truth. A missing or corrupt file
    yields ``None`` (treated upstream as invalid/expired state). Does NOT
    apply the expiry check — that's the caller's decision.
    """
    with _lru_lock:
        _lru.pop(state, None)

    try:
        base = _state_dir()
        path = _file_for(state, base)
    except (ValueError, OSError):
        return None

    consumed = base / f'.consumed-{os.getpid()}-{uuid.uuid4().hex}'
    try:
        os.rename(path, consumed)  # atomic gate: one winner under concurrency.
    except FileNotFoundError:
        return None
    except OSError as e:  # pragma: no cover - unexpected fs error.
        logger.warning('pop: could not consume state file %s: %s', path.name, e)
        return None

    try:
        raw = consumed.read_bytes()
    except OSError as e:  # pragma: no cover - we just renamed it into place.
        logger.warning('pop: could not read consumed state file: %s', e)
        return None
    finally:
        try:
            os.unlink(consumed)
        except OSError:
            pass

    try:
        obj = json.loads(raw)
        redirect = obj['redirect']
        expires_at = float(obj['expires_at'])
    except (ValueError, KeyError, TypeError) as e:
        logger.warning('pop: corrupt state file (treating as missing): %s', e)
        return None
    if not isinstance(redirect, str):
        logger.warning('pop: state file redirect not a string; treating as missing')
        return None
    return (redirect, expires_at)


def gc() -> int:
    """Reap expired state files. Returns the number removed.

    Lazy GC called on each ``/auth/github/login``. Iterates ``*.json`` in the
    state dir; any whose ``expires_at < now`` is unlinked. Unreadable / corrupt
    files are logged and skipped (never deleted, never fatal) so a single bad
    file can't break the login flow (PRD §1.5). Also drops expired LRU entries.
    """
    now = time.time()
    removed = 0
    try:
        base = _state_dir()
    except OSError as e:  # pragma: no cover - dir creation failed.
        logger.warning('gc: state dir unavailable: %s', e)
        return 0

    for child in base.glob('*.json'):
        try:
            obj = json.loads(child.read_bytes())
            expires_at = float(obj['expires_at'])
        except (ValueError, KeyError, TypeError, OSError) as e:
            logger.warning('gc: skipping unreadable/corrupt state file %s: %s', child.name, e)
            continue
        if expires_at < now:
            try:
                os.unlink(child)
                removed += 1
            except OSError as e:  # pragma: no cover - racing consumer.
                logger.warning('gc: could not unlink expired state file %s: %s', child.name, e)

    with _lru_lock:
        for key in [k for k, (_, exp) in _lru.items() if exp < now]:
            _lru.pop(key, None)

    return removed
