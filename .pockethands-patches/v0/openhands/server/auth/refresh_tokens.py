"""Per-user refresh-token store — PocketHands Fix C part 1 (T-OH-S6).

PRD POCKETHANDS_OAUTH_HARDENING §1.3 + §2.1. GitHub OAuth Apps don't issue
refresh tokens (only GitHub *Apps* do), so the "refresh token" here is a
PocketHands-MINTED bearer that lets the Flutter app silently renew its
30-day access JWT in the background — the user never sees a re-login screen
for the lifetime of the refresh token (90-day sliding window, 365-day hard
cap). Refresh tokens are stored server-side per-user so a logout can revoke
them (defense-in-depth; see ``revoke_all`` + the T-OH-S7 logout endpoint).

Storage model
-------------
One file per user, ``~/.openhands/users/<user_id>/refresh_tokens.json``,
mode ``0600`` inside a ``0700`` dir — the SAME per-user tree that
``provider_token_store`` owns ``provider_tokens.json`` in (T-OH-S1 recon
confirmed ``refresh_tokens.json`` is a new, non-colliding filename)::

    {
      "tokens": [
        {"jti": "<uuid4-hex>", "issued_at": 1779999999,
         "expires_at": 1787775999, "last_used_at": 1779999999,
         "user_agent": "<from POST header>", "ip": "<from POST header>"}
      ]
    }

Wire-token format (PRD §1.3, set in stone)
------------------------------------------
The wire value the client holds is ``<user_id_b64>.<jti>.<hmac>`` where::

    hmac = HMAC-SHA256(OPENHANDS_JWT_SECRET, jti).hexdigest()[:32]

* Only the ``jti`` lives on disk — never the HMAC. A leaked
  ``refresh_tokens.json`` therefore does NOT let an attacker forge tokens:
  they'd still need ``OPENHANDS_JWT_SECRET`` to recompute the HMAC.
* ``<user_id_b64>`` (urlsafe base64 of the canonical ``github:<id>``, no
  padding) is an OUT-OF-BAND lookup hint so ``verify`` knows which user
  file to open WITHOUT a DB. It is deliberately NOT covered by the HMAC
  (the spec hashes the ``jti`` only); per-user isolation instead comes from
  the membership check — a token only verifies if its ``jti`` is present in
  the file of the user named in the prefix. Swapping the prefix to another
  user just makes the ``jti`` lookup miss (test ``test_per_user_isolation``).

Atomicity (PRD §1.3 rotation invariant)
---------------------------------------
Every write goes through :func:`_atomic_write` — a sibling ``tempfile`` is
written + ``fsync``'d, then ``os.replace``'d into place. A failed write
therefore leaves the PREVIOUS document fully intact (no half-revocation):
if ``rotate`` cannot persist the new token, the OLD token still verifies
(test ``test_rotate_atomic_on_failure``). Mutating ops serialise on a
sidecar ``refresh_tokens.json.lock`` (``fcntl.LOCK_EX``) so concurrent
same-user writes don't lose updates; reads are lock-free because
``os.replace`` is atomic (a reader sees the whole old or whole new file).
"""
from __future__ import annotations

import base64
import fcntl
import hashlib
import hmac
import json
import logging
import os
import re
import tempfile
import time
import uuid
from contextlib import contextmanager
from pathlib import Path
from typing import Iterator

logger = logging.getLogger(__name__)

#: Per-user state directory's parent under ``$HOME`` — the SAME tree
#: ``provider_token_store`` uses (PRD §1.3 stores ``refresh_tokens.json``
#: next to ``provider_tokens.json``). Resolved via ``Path.home()`` so a
#: test can relocate it by monkeypatching ``$HOME``.
_OPENHANDS_USERS_SUBPATH = ('.openhands', 'users')

#: Env var an operator may set (systemd EnvironmentFile) to relocate the
#: per-user state tree off the ``$HOME``-derived default. The container's
#: ``HOME`` is ``/root`` — ephemeral, wiped on every ``--rm`` restart — but the
#: persisted bind mount is ``/.openhands``; without this override a real
#: login's refresh token lands in ``/root/.openhands/users`` and is LOST on
#: restart (FOLLOW-UP T-OH-S9). The deploy sets it to ``/.openhands/users`` so
#: Fix C's sliding window actually survives. Read fresh on every call (so a
#: deploy can move it without a code rebuild); left UNSET by the
#: ``$HOME``-monkeypatching test fixtures → they keep getting the default.
ENV_USERS_DIR = 'OPENHANDS_USERS_DIR'

#: File-name inside each per-user state directory. New, non-colliding name
#: (T-OH-S1 recon: ``grep refresh_tokens`` had zero hits in the overlay).
REFRESH_TOKENS_FILENAME = 'refresh_tokens.json'

#: Sidecar lock file (never renamed, so ``flock`` on it stays valid across
#: the ``os.replace`` swap of the data file).
_LOCK_FILENAME = REFRESH_TOKENS_FILENAME + '.lock'

#: Canonical user-id shape (mirrors ``provider_token_store._USER_ID_RE``).
#: ``\A``/``\Z`` (not ``^``/``$``) so a trailing newline can't satisfy the
#: anchor and smuggle ``github:1\n`` into a path component. AGENTS.md rule 3.
_USER_ID_RE = re.compile(r'\A[a-z]+:[0-9]+\Z')

#: Owner-only perms (PRD §1.3). Enforced on first create; the data file is
#: chmod'd before the atomic swap so the umask can't loosen it.
_USER_DIR_MODE = 0o700
_FILE_MODE = 0o600

#: Sliding-window TTL: a token is valid 90 days from its (first) issue; each
#: rotation slides the window forward up to a hard cap of 365 days from the
#: original issue (PRD §1.3). ``expires_in`` advertised to clients = 30 days
#: (the ACCESS-JWT lifetime), per §1.3's ``/refresh`` response shape.
DEFAULT_TTL_SECONDS = 90 * 24 * 60 * 60  # 90 days — refresh-token lifetime.
MAX_TTL_SECONDS = 365 * 24 * 60 * 60  # 365 days — sliding-window hard cap.
ACCESS_TOKEN_EXPIRES_IN = 30 * 24 * 60 * 60  # 30 days — matches the JWT TTL.


class InvalidUserId(ValueError):
    """``user_id`` failed the path-traversal-safe regex (AGENTS.md rule 3)."""


# ── path helpers ─────────────────────────────────────────────────────────────


def _validate_user_id(user_id: object) -> str:
    if not isinstance(user_id, str) or not _USER_ID_RE.match(user_id):
        raise InvalidUserId(
            f'user_id must match {_USER_ID_RE.pattern}; got {user_id!r}'
        )
    return user_id


def _users_root() -> Path:
    """Return the per-user state-tree root (the parent of every ``<user_id>``).

    Defaults to ``~/.openhands/users`` (``Path.home()``-derived, so the
    ``$HOME``-monkeypatching fixtures keep isolating tests). An operator may
    override it via :data:`ENV_USERS_DIR`; the container deploy points it at
    the persisted ``/.openhands/users`` volume since the default
    ``/root/.openhands`` is wiped on every ``--rm`` restart.
    """
    override = os.environ.get(ENV_USERS_DIR)
    if override:
        return Path(override).expanduser()
    return Path.home().joinpath(*_OPENHANDS_USERS_SUBPATH)


def _user_dir(user_id: str) -> Path:
    return _users_root() / user_id


def _token_path(user_id: str) -> Path:
    return _user_dir(user_id) / REFRESH_TOKENS_FILENAME


# ── HMAC + wire-token codec ──────────────────────────────────────────────────


def _secret() -> bytes:
    secret = os.environ.get('OPENHANDS_JWT_SECRET', '')
    if not secret:
        raise RuntimeError(
            'OPENHANDS_JWT_SECRET is empty — refusing to mint/verify a '
            'refresh token. Generate one with `openssl rand -hex 64`.'
        )
    return secret.encode('utf-8')


def _hmac(jti: str) -> str:
    """HMAC-SHA256(secret, jti) truncated to 32 hex chars (PRD §1.3)."""
    return hmac.new(_secret(), jti.encode('utf-8'), hashlib.sha256).hexdigest()[:32]


def _wire_token(user_id: str, jti: str) -> str:
    """Compose ``<user_id_b64>.<jti>.<hmac>`` (urlsafe b64, no padding)."""
    uid_b64 = (
        base64.urlsafe_b64encode(user_id.encode('utf-8'))
        .decode('ascii')
        .rstrip('=')
    )
    return f'{uid_b64}.{jti}.{_hmac(jti)}'


def _split_wire(wire_token: object) -> tuple[str, str, str] | None:
    """Decode a wire token to ``(user_id, jti, hmac)`` or ``None`` if malformed.

    ``jti`` (uuid4 hex) and the truncated HMAC are hex (no ``.``), and the
    urlsafe-b64 user-id segment has no ``.`` either, so a clean 3-way split
    on ``.`` is unambiguous. The decoded user-id is re-validated against the
    path-traversal-safe regex before it can name a file.
    """
    if not isinstance(wire_token, str):
        return None
    parts = wire_token.split('.')
    if len(parts) != 3:
        return None
    uid_b64, jti, mac = parts
    if not uid_b64 or not jti or not mac:
        return None
    try:
        pad = '=' * (-len(uid_b64) % 4)
        user_id = base64.urlsafe_b64decode(uid_b64 + pad).decode('utf-8')
    except (ValueError, UnicodeDecodeError):
        return None
    if not _USER_ID_RE.match(user_id):
        return None
    return user_id, jti, mac


# ── on-disk document I/O ─────────────────────────────────────────────────────


@contextmanager
def _user_write_lock(user_id: str) -> Iterator[None]:
    """Serialise mutating ops on a sidecar lock file (``LOCK_EX``).

    The lock file is never renamed, so the held ``flock`` stays valid across
    the ``os.replace`` that swaps the data file's inode — avoiding the classic
    flock-vs-rename race you'd get from locking the data file directly.
    """
    user_dir = _user_dir(user_id)
    user_dir.mkdir(parents=True, exist_ok=True, mode=_USER_DIR_MODE)
    lock_path = user_dir / _LOCK_FILENAME
    fd = os.open(str(lock_path), os.O_RDWR | os.O_CREAT, _FILE_MODE)
    try:
        fcntl.flock(fd, fcntl.LOCK_EX)
        yield
    finally:
        try:
            fcntl.flock(fd, fcntl.LOCK_UN)
        finally:
            os.close(fd)


def _read(user_id: str) -> dict:
    """Return the user's refresh-token document, or an empty one.

    Fail-closed: a missing, empty, or corrupt file yields ``{"tokens": []}``
    (so a tampered/garbage file means "no valid tokens", never a crash on an
    auth path). A malformed root or non-list ``tokens`` is logged + treated
    as empty.
    """
    path = _token_path(user_id)
    if not path.exists():
        return {'tokens': []}
    try:
        raw = path.read_bytes()
    except OSError as e:  # pragma: no cover - perms/IO error.
        logger.warning('refresh_tokens: could not read %s: %s', path, e)
        return {'tokens': []}
    if not raw.strip():
        return {'tokens': []}
    try:
        obj = json.loads(raw)
    except (ValueError, TypeError) as e:
        logger.warning('refresh_tokens: corrupt file %s (treating as empty): %s', path, e)
        return {'tokens': []}
    if not isinstance(obj, dict) or not isinstance(obj.get('tokens'), list):
        logger.warning('refresh_tokens: malformed document %s (treating as empty)', path)
        return {'tokens': []}
    return obj


def _atomic_write(user_id: str, doc: dict) -> None:
    """Persist ``doc`` crash-safely (tempfile + fsync + ``os.replace``).

    A failure anywhere before the ``os.replace`` leaves the previous file
    intact and no partial file behind — the rotation invariant in PRD §1.3.
    The temp file is chmod'd ``0600`` before the swap so the result is
    owner-only regardless of umask.
    """
    user_dir = _user_dir(user_id)
    user_dir.mkdir(parents=True, exist_ok=True, mode=_USER_DIR_MODE)
    path = user_dir / REFRESH_TOKENS_FILENAME
    data = json.dumps(doc, indent=2, sort_keys=True, ensure_ascii=False).encode('utf-8')

    fd, tmp_name = tempfile.mkstemp(dir=str(user_dir), prefix='.rt-', suffix='.tmp')
    try:
        with os.fdopen(fd, 'wb') as fh:
            fh.write(data)
            fh.flush()
            os.fsync(fh.fileno())
        os.chmod(tmp_name, _FILE_MODE)
        os.replace(tmp_name, path)
    except BaseException:
        try:
            os.unlink(tmp_name)
        except OSError:
            pass
        raise


# ── public API ───────────────────────────────────────────────────────────────


def mint(user_id: str, user_agent: str, ip: str) -> tuple[str, dict]:
    """Issue a new refresh token for ``user_id``.

    Generates a ``jti`` (uuid4), appends the stored entry to the user's
    file, and returns ``(wire_token, stored_entry)``. The wire token is the
    only place the HMAC ever appears; the file stores the ``jti`` alone.
    """
    _validate_user_id(user_id)
    now = int(time.time())
    jti = uuid.uuid4().hex
    entry = {
        'jti': jti,
        'issued_at': now,
        'expires_at': now + DEFAULT_TTL_SECONDS,
        'last_used_at': now,
        'user_agent': user_agent or '',
        'ip': ip or '',
    }
    with _user_write_lock(user_id):
        doc = _read(user_id)
        doc.setdefault('tokens', []).append(entry)
        _atomic_write(user_id, doc)
    return _wire_token(user_id, jti), entry


def verify(wire_token: str) -> tuple[str, dict] | None:
    """Return ``(user_id, entry)`` if ``wire_token`` is valid, else ``None``.

    Valid means: well-formed wire token, HMAC matches (constant-time), the
    ``jti`` is present in the named user's file, and the entry is not
    expired. Unknown ``jti`` (revoked / rotated away / forged prefix) and a
    malformed user-id both fail closed to ``None``.
    """
    parsed = _split_wire(wire_token)
    if parsed is None:
        return None
    user_id, jti, mac = parsed
    try:
        expected = _hmac(jti)
    except RuntimeError:  # secret missing — cannot verify, fail closed.
        return None
    if not hmac.compare_digest(mac, expected):
        return None
    doc = _read(user_id)
    now = int(time.time())
    for entry in doc.get('tokens', []):
        if not isinstance(entry, dict) or entry.get('jti') != jti:
            continue
        try:
            expires_at = int(entry.get('expires_at', 0))
        except (TypeError, ValueError):
            return None
        if now >= expires_at:
            return None
        return user_id, entry
    return None


def rotate(
    old_wire_token: str, user_agent: str, ip: str
) -> tuple[str, dict] | None:
    """Atomically swap a valid refresh token for a fresh one.

    Verifies ``old_wire_token``, removes its entry, mints a new ``jti``, and
    persists — all under one write lock. Returns ``(new_wire_token,
    new_entry)``, or ``None`` if the old token is invalid / unknown /
    expired. The new token keeps the ORIGINAL ``issued_at`` (the 365-day
    hard-cap anchor) while sliding ``expires_at`` forward to ``now + 90d``,
    capped at ``issued_at + 365d`` (PRD §1.3 sliding window).

    Crash-safety: ``_atomic_write`` is the last step; if it raises, the OLD
    entry is still on disk and still verifies (no half-revocation) — the
    exception propagates so the caller can return ``503``.
    """
    parsed = _split_wire(old_wire_token)
    if parsed is None:
        return None
    user_id, old_jti, mac = parsed
    try:
        if not hmac.compare_digest(mac, _hmac(old_jti)):
            return None
    except RuntimeError:
        return None

    with _user_write_lock(user_id):
        doc = _read(user_id)
        tokens = doc.get('tokens', [])
        idx = next(
            (
                i
                for i, e in enumerate(tokens)
                if isinstance(e, dict) and e.get('jti') == old_jti
            ),
            None,
        )
        if idx is None:
            return None  # unknown / already-rotated / revoked.
        old_entry = tokens[idx]
        now = int(time.time())
        try:
            if now >= int(old_entry.get('expires_at', 0)):
                return None  # expired — no rotation off a dead token.
        except (TypeError, ValueError):
            return None

        new_jti = uuid.uuid4().hex
        try:
            anchor = int(old_entry.get('issued_at', now))
        except (TypeError, ValueError):
            anchor = now
        hard_cap = anchor + MAX_TTL_SECONDS
        new_entry = {
            'jti': new_jti,
            'issued_at': anchor,
            'expires_at': min(now + DEFAULT_TTL_SECONDS, hard_cap),
            'last_used_at': now,
            'user_agent': user_agent if user_agent is not None else old_entry.get('user_agent', ''),
            'ip': ip if ip is not None else old_entry.get('ip', ''),
        }
        new_tokens = [e for i, e in enumerate(tokens) if i != idx]
        new_tokens.append(new_entry)
        doc['tokens'] = new_tokens
        _atomic_write(user_id, doc)  # may raise → old entry still on disk.
        return _wire_token(user_id, new_jti), new_entry


def revoke_all(user_id: str) -> int:
    """Empty the user's refresh-token file. Returns the number revoked.

    Used by the logout endpoint (T-OH-S7) so signing out on one device
    invalidates every other device's silent refresh. A missing file is a
    no-op returning ``0``.
    """
    _validate_user_id(user_id)
    with _user_write_lock(user_id):
        path = _token_path(user_id)
        if not path.exists():
            return 0
        doc = _read(user_id)
        count = len(doc.get('tokens', []))
        doc['tokens'] = []
        _atomic_write(user_id, doc)
        return count
