"""T6 — per-user isolation regression test for the TTL/idle sandbox reaper.

PocketHands ``AGENTS.md`` **rule 3** ("Per-user isolation is non-negotiable —
two users on the same OpenHands server must NEVER see each other's chats /
settings / secrets / MCP config") is the invariant under test here, applied to
the reaper. PRD *Idle-Sandbox Reaper* §3.5 / §4.6 spell out the reaper's half of
that contract:

  * §3.5: "Per-user scoped: the reaper only ever acts on the calling/owning
    user's sandboxes; it never crosses users (AGENTS.md rule 3)."
  * §4.6: "enumeration + deletion go through the existing per-user-scoped sandbox
    service, so the reaper acts only within the user scope the service exposes
    (multi-user-safe by construction — assert in a test that user A's reaper tick
    never touches user B's sandbox)."

The reaper is multi-user-safe *by construction*: it never takes a user id, never
filters by owner itself, and never reaches across services — it simply drives
whatever per-user-scoped sandbox service it is handed. The scope lives entirely
in the service: a user-A-scoped service enumerates ONLY user A's sandboxes and
its ``delete_sandbox`` only acts within user A. This test models that scoping and
proves a user-A reaper tick can never reap user B's sandbox — even when user B's
sandbox is just as idle-past-TTL as user A's.

``sandbox_reaper`` is stdlib-only so this runs on the Mac:

    pytest tests/sandbox/test_sandbox_reaper_per_user_isolation.py -q
"""

import asyncio
from datetime import datetime, timedelta, timezone

from openhands.app_server.sandbox.sandbox_reaper import reaper_tick

_NOW = datetime(2026, 6, 2, 12, 0, 0, tzinfo=timezone.utc)
_TTL = 1800.0  # 30-min idle TTL (§4.5 default)

# Both users' sandboxes are deliberately idle WELL past the TTL, so the ONLY
# thing that can keep user B's sandbox alive during user A's tick is per-user
# scoping — not age, not the §4.3 active guard.
_IDLE_AGE = timedelta(hours=3)


class _Sandbox:
    """Duck-typed SandboxInfo: an id (== container name) + owning user + age."""

    def __init__(self, sandbox_id, *, user_id, created_at):
        self.id = sandbox_id
        self.user_id = user_id
        self.created_at = created_at


class _FakePage:
    def __init__(self, items, next_page_id=None):
        self.items = items
        self.next_page_id = next_page_id


class _MultiUserSandboxStore:
    """The full set of sandboxes across ALL users (the unscoped Docker world).

    A real deployment never exposes this directly to the reaper — every request
    goes through a per-user-scoped service view (``scoped_for``). The store
    records every successful delete so the test can prove which user's sandboxes
    were actually removed.
    """

    def __init__(self):
        self._by_id: dict[str, _Sandbox] = {}
        self.deleted: list[str] = []

    def add(self, sandbox):
        self._by_id[sandbox.id] = sandbox

    def exists(self, sandbox_id):
        return sandbox_id in self._by_id

    def owner_of(self, sandbox_id):
        sb = self._by_id.get(sandbox_id)
        return sb.user_id if sb is not None else None

    def _remove(self, sandbox_id):
        del self._by_id[sandbox_id]
        self.deleted.append(sandbox_id)

    def for_user(self, user_id):
        return [sb for sb in self._by_id.values() if sb.user_id == user_id]

    def scoped_for(self, user_id):
        return _UserScopedSandboxService(self, user_id)


class _UserScopedSandboxService:
    """A per-user-scoped sandbox service view (mirrors how the real app injects
    a user-scoped service per request — the reaper sees ONLY this user).

    * ``search_sandboxes`` enumerates ONLY this user's sandboxes — exactly the
      ground truth the §4.1 page-iterator walks. The reaper therefore never even
      *observes* another user's sandbox.
    * ``delete_sandbox`` is the belt-and-suspenders half of the contract: it
      refuses (returns ``False`` — "NotFound to this user", §4.6) any id this
      user does not own, so even a hypothetical cross-user id leaking into the
      tick can never delete another user's sandbox. ``False`` is benign — the
      tick treats it as already-gone, not an error.
    """

    def __init__(self, store, user_id):
        self._store = store
        self._user_id = user_id
        self.delete_attempts: list[str] = []

    async def search_sandboxes(self, page_id=None, limit=100):
        # Single page of THIS user's sandboxes only — cross-user rows are never
        # visible to the reaper through this scoped view.
        return _FakePage(self._store.for_user(self._user_id), next_page_id=None)

    async def delete_sandbox(self, sandbox_id):
        self.delete_attempts.append(sandbox_id)
        if self._store.owner_of(sandbox_id) != self._user_id:
            # Not this user's sandbox (or already gone) → NotFound for this scope
            # (§4.6). Never crosses the user boundary (AGENTS.md rule 3).
            return False
        self._store._remove(sandbox_id)
        return True


def _two_user_world():
    """Two users, each owning one idle-past-TTL sandbox."""
    store = _MultiUserSandboxStore()
    a = _Sandbox('oh-agent-server-userA-conv1', user_id='github:1001',
                 created_at=_NOW - _IDLE_AGE)
    b = _Sandbox('oh-agent-server-userB-conv1', user_id='github:2002',
                 created_at=_NOW - _IDLE_AGE)
    store.add(a)
    store.add(b)
    return store, a, b


# --- user A's reaper tick reaps A's idle sandbox, NEVER B's -----------------


def test_reaper_tick_scoped_to_user_a_never_touches_user_b():
    store, a, b = _two_user_world()
    service_a = store.scoped_for('github:1001')

    summary = asyncio.run(reaper_tick(service_a, ttl=_TTL, now=_NOW))

    # User A's idle sandbox was reaped...
    assert summary.reaped == 1
    assert summary.scanned == 1  # A's tick only ever SAW A's one sandbox
    assert store.deleted == [a.id]
    # ...and user B's sandbox is wholly untouched (AGENTS.md rule 3 / §4.6).
    assert store.exists(b.id)
    assert b.id not in store.deleted
    # A's scoped service never even attempted a delete against B's id.
    assert b.id not in service_a.delete_attempts


# --- the scoped enumeration never exposes another user's sandbox ------------


def test_user_scoped_search_only_lists_that_users_sandboxes():
    store, a, b = _two_user_world()

    async def collect(service):
        page = await service.search_sandboxes()
        return [sb.id for sb in page.items]

    a_ids = asyncio.run(collect(store.scoped_for('github:1001')))
    b_ids = asyncio.run(collect(store.scoped_for('github:2002')))

    assert a_ids == [a.id]
    assert b_ids == [b.id]
    # No overlap: the two scopes are disjoint (rule 3).
    assert set(a_ids).isdisjoint(b_ids)


# --- belt-and-suspenders: a cross-user delete is refused (NotFound) ---------


def test_cross_user_delete_is_refused_defense_in_depth():
    """Even if a cross-user id leaked into a user-A tick, A's scoped
    ``delete_sandbox`` refuses it (returns False, §4.6) and B survives — the
    second line of defense behind scoped enumeration (AGENTS.md rule 3)."""
    store, a, b = _two_user_world()
    service_a = store.scoped_for('github:1001')

    refused = asyncio.run(service_a.delete_sandbox(b.id))

    assert refused is False  # NotFound to user A's scope
    assert store.exists(b.id)  # B's sandbox is intact
    assert b.id not in store.deleted


# --- each user's reaper independently reaps ONLY their own sandbox ----------


def test_each_user_reaps_only_their_own_sandboxes():
    store, a, b = _two_user_world()

    summary_a = asyncio.run(reaper_tick(store.scoped_for('github:1001'),
                                        ttl=_TTL, now=_NOW))
    # After A's tick, B is still present (was never in A's scope).
    assert store.exists(b.id)
    assert store.deleted == [a.id]

    summary_b = asyncio.run(reaper_tick(store.scoped_for('github:2002'),
                                        ttl=_TTL, now=_NOW))

    assert summary_a.reaped == 1
    assert summary_b.reaped == 1
    # Both got reaped, each by their OWN user's tick — never the other's.
    assert store.deleted == [a.id, b.id]
    assert not store.exists(a.id)
    assert not store.exists(b.id)


# --- a user with no idle sandboxes reaps nothing across the boundary --------


def test_user_with_only_fresh_sandbox_does_not_reach_into_idle_other_user():
    """User A's sandbox is FRESH (under TTL); user B's is idle past TTL. A's
    tick must reap nothing — it cannot reach B's idle sandbox to "help" clean it
    up (rule 3: no cross-user action, even a beneficial-looking one)."""
    store = _MultiUserSandboxStore()
    fresh_a = _Sandbox('oh-agent-server-userA-fresh', user_id='github:1001',
                       created_at=_NOW - timedelta(minutes=5))
    idle_b = _Sandbox('oh-agent-server-userB-idle', user_id='github:2002',
                      created_at=_NOW - _IDLE_AGE)
    store.add(fresh_a)
    store.add(idle_b)

    summary = asyncio.run(reaper_tick(store.scoped_for('github:1001'),
                                      ttl=_TTL, now=_NOW))

    assert summary.scanned == 1  # only A's fresh sandbox was visible
    assert summary.reaped == 0  # fresh → not reaped
    assert store.deleted == []
    assert store.exists(idle_b.id)  # B's idle sandbox untouched
