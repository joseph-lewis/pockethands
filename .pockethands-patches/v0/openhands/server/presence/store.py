"""In-memory, TTL'd presence store for in-loop escalation routing (§3.4).

A single process-wide :class:`PresenceStore` records, per ``(user_id,
conversation)`` pair, the monotonic timestamp of the last heartbeat. A user is
"present" if a heartbeat for them arrived within :attr:`PresenceStore.ttl`
seconds; otherwise presence is **unknown** and the escalation routing falls back
to async (so a question is never dropped — PRD §3.4).

Design notes
------------
* **Per-user only.** Keys are ``(user_id, conversation_key)``; ``user_id`` is
  always the authenticated JWT ``sub`` (the route layer enforces this). Nothing
  here trusts a client-supplied identity.
* **Two granularities.** A heartbeat tagged with a ``conversation_id`` marks
  *that* conversation present. A heartbeat with no conversation marks the user
  generally present (the ``__global__`` bucket). :meth:`is_present` for a given
  conversation is true if EITHER that conversation's bucket OR the global bucket
  is fresh — so the client can be precise (send the open conversation) or coarse
  (omit it) and both work. A conversation-tagged beat does NOT touch the global
  bucket, so per-conversation precision is preserved when the client opts into
  it.
* **Ephemeral.** State lives in memory only; a container restart simply resets
  everyone to "unknown" (→ async), which is the safe default.
* **Monotonic clock.** Freshness is measured with :func:`time.monotonic` so it
  is immune to wall-clock jumps. The clock is injectable for deterministic
  tests.
"""

from __future__ import annotations

import os
import threading
import time
from typing import Callable, Optional

#: Bucket key for an untagged ("the user is in the app somewhere") heartbeat.
_GLOBAL = '__global__'

#: Default presence window. A heartbeat older than this decays to "unknown".
#: Kept comfortably larger than a sensible client heartbeat cadence (~20–30s)
#: so a single dropped beat does not flip a present user to async.
_DEFAULT_TTL_SECONDS = 60.0

#: Env override for the TTL (seconds). Invalid / non-positive values are ignored
#: and the default is used.
_TTL_ENV = 'POCKETHANDS_PRESENCE_TTL_SECONDS'


def _default_ttl() -> float:
    raw = os.environ.get(_TTL_ENV)
    if raw is None:
        return _DEFAULT_TTL_SECONDS
    try:
        val = float(raw)
    except (TypeError, ValueError):
        return _DEFAULT_TTL_SECONDS
    return val if val > 0 else _DEFAULT_TTL_SECONDS


class PresenceStore:
    """Thread-safe, TTL'd map of ``(user_id, conversation)`` → last-seen time."""

    def __init__(
        self,
        ttl: Optional[float] = None,
        clock: Callable[[], float] = time.monotonic,
    ) -> None:
        self.ttl: float = ttl if (ttl is not None and ttl > 0) else _default_ttl()
        self._clock = clock
        self._lock = threading.Lock()
        # (user_id, conversation_key) -> last-seen monotonic time
        self._seen: dict[tuple[str, str], float] = {}

    def heartbeat(
        self, user_id: str, conversation_id: Optional[str] = None
    ) -> float:
        """Record that *user_id* is present now (optionally for *conversation_id*).

        Returns the timestamp stored. A tagged heartbeat marks only that
        conversation present; an untagged one marks the user globally present.
        """
        now = self._clock()
        key = (user_id, conversation_id or _GLOBAL)
        with self._lock:
            self._seen[key] = now
        return now

    def is_present(
        self, user_id: str, conversation_id: Optional[str] = None
    ) -> bool:
        """True if *user_id* has a fresh heartbeat (for *conversation_id* or global).

        For a given conversation the user counts as present if either that
        conversation's bucket OR the global bucket is within the TTL. With no
        conversation only the global bucket is consulted.
        """
        now = self._clock()
        keys: list[tuple[str, str]] = []
        if conversation_id:
            keys.append((user_id, conversation_id))
        keys.append((user_id, _GLOBAL))
        with self._lock:
            for k in keys:
                last = self._seen.get(k)
                if last is not None and (now - last) <= self.ttl:
                    return True
        return False

    def prune(self) -> int:
        """Drop expired entries; returns the count removed. Best-effort hygiene."""
        now = self._clock()
        removed = 0
        with self._lock:
            for k in list(self._seen.keys()):
                if (now - self._seen[k]) > self.ttl:
                    del self._seen[k]
                    removed += 1
        return removed


#: Process-wide singleton (lazily created). Presence is intentionally global to
#: the server process so a heartbeat on one request is visible to the oracle
#: probe on another. Swapped wholesale in tests via :func:`set_presence_store`.
_STORE: Optional[PresenceStore] = None
_STORE_LOCK = threading.Lock()


def get_presence_store() -> PresenceStore:
    """Return the process-wide :class:`PresenceStore`, creating it on first use."""
    global _STORE
    if _STORE is None:
        with _STORE_LOCK:
            if _STORE is None:
                _STORE = PresenceStore()
    return _STORE


def set_presence_store(store: Optional[PresenceStore]) -> None:
    """Replace (or reset, with ``None``) the process-wide store. Test seam."""
    global _STORE
    with _STORE_LOCK:
        _STORE = store
