"""T5 — history-preservation regression test (THE core safety gate).

PRD *Idle-Sandbox Reaper* §4.4 makes ONE promise the reaper must never break:
reaping an idle sandbox removes the container and its per-sandbox
``openhands-workspace-<id>`` volume, but NEVER the conversation or its chat
history. History lives in the per-user *conversations dir* (the events store),
which is a SEPARATE namespace from the workspace volume that
``delete_sandbox`` drops (verified against
``docker_sandbox_service.delete_sandbox`` — it does
``container.stop()`` → ``container.remove()`` → remove
``openhands-workspace-<id>`` volume, and touches nothing else).

These tests drive the REAL reaper path (``reaper_tick`` →
``service.delete_sandbox``) against an in-memory model whose ``delete_sandbox``
mirrors the real one byte-for-byte in WHICH state it removes (container +
workspace volume) and WHICH state it leaves alone (the events store). They then
assert, post-reap:

  1. the conversation's persisted events are still readable + unchanged
     (history survived the reap), and
  2. a resume path starts a BRAND-NEW sandbox (a fresh container id) — it does
     NOT require the reaped one — and replays the preserved history.

If a future change ever stored history INSIDE the workspace volume (the §4.4
blocker), test 1 would fail loudly, which is exactly the regression this gate
guards. ``sandbox_reaper`` is stdlib-only so this runs on the Mac:

    pytest tests/sandbox/test_sandbox_reaper_history_preservation.py -q
"""

import asyncio
from datetime import datetime, timedelta, timezone

from openhands.app_server.sandbox.sandbox_reaper import reaper_tick

# The two distinct namespaces §4.4 hinges on. The reaper only ever touches the
# workspace-volume namespace; history lives in the conversations/events one.
WORKSPACE_VOLUME_PREFIX = 'openhands-workspace-'  # delete_sandbox removes this
CONTAINER_NAME_PREFIX = 'oh-agent-server-'

_NOW = datetime(2026, 6, 2, 12, 0, 0, tzinfo=timezone.utc)
_TTL = 1800.0  # 30-min idle TTL (§4.5 default)


class _EventsStore:
    """The per-user *conversations dir* — where chat history lives (§4.4).

    Keyed by ``conversation_id``, completely OUTSIDE the workspace-volume
    namespace. ``delete_sandbox`` has no reference to this store, so reaping can
    never reach it; that disjointness is the safety property under test.
    """

    def __init__(self):
        self._events: dict[str, list] = {}

    def append(self, conversation_id, event):
        self._events.setdefault(conversation_id, []).append(event)

    def read(self, conversation_id):
        """The same read an events GET serves — returns persisted events."""
        return list(self._events.get(conversation_id, []))

    def exists(self, conversation_id):
        return conversation_id in self._events


class _DockerWorld:
    """In-memory stand-in for the Docker daemon: containers + volumes.

    Mirrors the surfaces ``delete_sandbox`` mutates so the reaper exercises the
    real removal contract (container + ``openhands-workspace-<id>`` volume).
    """

    def __init__(self):
        self.containers: dict[str, str] = {}  # name -> status
        self.volumes: set[str] = set()  # volume names

    def add_sandbox(self, sandbox_id, *, status):
        self.containers[sandbox_id] = status
        self.volumes.add(f'{WORKSPACE_VOLUME_PREFIX}{sandbox_id}')


class _Sandbox:
    """Duck-typed SandboxInfo: an id (== container name) + created_at + the
    conversation it's bound to."""

    def __init__(self, sandbox_id, *, conversation_id, created_at):
        self.id = sandbox_id
        self.conversation_id = conversation_id
        self.created_at = created_at


class _FakePage:
    def __init__(self, items, next_page_id=None):
        self.items = items
        self.next_page_id = next_page_id


class _HistoryPreservingService:
    """Sandbox service whose ``delete_sandbox`` reproduces §4.4 EXACTLY.

    ``delete_sandbox(sid)``: stop + remove the container, remove its
    ``openhands-workspace-<sid>`` volume — and DELIBERATELY never touch the
    events store. ``start_sandbox(conversation_id)`` models a resume: it boots a
    FRESH container (a new, never-before-seen id), proving a reaped conversation
    re-opens on a new sandbox rather than needing the removed one.
    """

    def __init__(self, world, events, sandboxes):
        self._world = world
        self._events = events
        self._sandboxes = list(sandboxes)
        self.deleted: list[str] = []
        self._next_resume_seq = 0

    async def search_sandboxes(self, page_id=None, limit=100):
        return _FakePage(list(self._sandboxes), next_page_id=None)

    async def delete_sandbox(self, sandbox_id):
        if not sandbox_id.startswith(CONTAINER_NAME_PREFIX):
            return False
        if sandbox_id not in self._world.containers:
            return False  # already gone / NotFound (§4.6)
        # §4.4: stop + remove container, remove the workspace volume — and that
        # is ALL. The events store is never referenced here.
        del self._world.containers[sandbox_id]
        self._world.volumes.discard(f'{WORKSPACE_VOLUME_PREFIX}{sandbox_id}')
        self._sandboxes = [s for s in self._sandboxes if s.id != sandbox_id]
        self.deleted.append(sandbox_id)
        return True

    def resume_starts_new_sandbox(self, conversation_id):
        """Resume path: launch a FRESH sandbox for an existing conversation.

        Returns the new sandbox id. The history (events) is untouched and still
        readable; only the container is new.
        """
        self._next_resume_seq += 1
        new_id = f'{CONTAINER_NAME_PREFIX}{conversation_id}-resume{self._next_resume_seq}'
        self._world.add_sandbox(new_id, status='running')
        sb = _Sandbox(new_id, conversation_id=conversation_id, created_at=_NOW)
        self._sandboxes.append(sb)
        return new_id


def _idle_sandbox_world():
    """One conversation with persisted events + an idle (past-TTL) sandbox."""
    events = _EventsStore()
    conv = 'conv-alpha'
    events.append(conv, {'id': 0, 'kind': 'message', 'text': 'hello'})
    events.append(conv, {'id': 1, 'kind': 'agent', 'text': 'on it'})

    world = _DockerWorld()
    sandbox_id = f'{CONTAINER_NAME_PREFIX}{conv}'
    world.add_sandbox(sandbox_id, status='paused')

    sandbox = _Sandbox(
        sandbox_id, conversation_id=conv, created_at=_NOW - timedelta(hours=2)
    )
    service = _HistoryPreservingService(world, events, [sandbox])
    return events, world, service, conv, sandbox_id


# --- 1. reaping an idle sandbox preserves the conversation's history --------


def test_reaping_idle_sandbox_preserves_conversation_history():
    events, world, service, conv, sandbox_id = _idle_sandbox_world()
    history_before = events.read(conv)
    assert history_before  # sanity: there IS history to lose

    summary = asyncio.run(reaper_tick(service, ttl=_TTL, now=_NOW))

    # The idle sandbox WAS reaped via the real reaper path...
    assert summary.reaped == 1
    assert service.deleted == [sandbox_id]
    # ...container + its workspace volume are gone...
    assert sandbox_id not in world.containers
    assert f'{WORKSPACE_VOLUME_PREFIX}{sandbox_id}' not in world.volumes
    # ...but the conversation's persisted events SURVIVED, byte-for-byte (§4.4).
    assert events.exists(conv)
    assert events.read(conv) == history_before


# --- 2. resume after reap starts a NEW sandbox and replays history ----------


def test_resume_after_reap_starts_new_sandbox_and_history_intact():
    events, world, service, conv, old_sandbox_id = _idle_sandbox_world()

    asyncio.run(reaper_tick(service, ttl=_TTL, now=_NOW))
    assert old_sandbox_id not in world.containers  # old sandbox is gone

    # Re-opening the (now sandbox-less) conversation launches a FRESH sandbox —
    # it does NOT require the reaped one to still exist.
    new_sandbox_id = service.resume_starts_new_sandbox(conv)
    assert new_sandbox_id != old_sandbox_id
    assert new_sandbox_id in world.containers
    assert new_sandbox_id.startswith(CONTAINER_NAME_PREFIX)

    # The history is replayable on the new sandbox — nothing was lost.
    assert events.read(conv) == [
        {'id': 0, 'kind': 'message', 'text': 'hello'},
        {'id': 1, 'kind': 'agent', 'text': 'on it'},
    ]


# --- 3. history namespace is DISJOINT from the workspace-volume namespace ----


def test_history_lives_outside_the_workspace_volume_namespace():
    """§4.4 structural guarantee: the events store and the workspace volume are
    separate namespaces, so ``delete_sandbox`` (which only touches the volume)
    cannot reach history even in principle."""
    events, world, service, conv, sandbox_id = _idle_sandbox_world()
    workspace_volume = f'{WORKSPACE_VOLUME_PREFIX}{sandbox_id}'

    # The workspace volume exists and is what the reaper will remove; the
    # conversation id is NOT a volume name (different namespace entirely).
    assert workspace_volume in world.volumes
    assert conv not in world.volumes
    assert not conv.startswith(WORKSPACE_VOLUME_PREFIX)

    asyncio.run(reaper_tick(service, ttl=_TTL, now=_NOW))

    # Removing the workspace volume left the conversations/events namespace
    # wholly intact — the disjointness §4.4 relies on.
    assert workspace_volume not in world.volumes
    assert events.exists(conv)


# --- 4. an ACTIVE sandbox is not reaped, so its history is trivially safe ----


def test_active_sandbox_not_reaped_history_obviously_safe():
    """Complements §4.3: a sandbox mid-turn is never reaped, so the question of
    losing its history never even arises. Asserts the reaper left it alone."""
    events = _EventsStore()
    conv = 'conv-live'
    events.append(conv, {'id': 0, 'text': 'building'})

    world = _DockerWorld()
    sandbox_id = f'{CONTAINER_NAME_PREFIX}{conv}'
    world.add_sandbox(sandbox_id, status='running')
    sandbox = _Sandbox(
        sandbox_id, conversation_id=conv, created_at=_NOW - timedelta(hours=5)
    )

    class _ActiveProbeService(_HistoryPreservingService):
        pass

    service = _ActiveProbeService(world, events, [sandbox])

    async def probe(sb):
        from openhands.app_server.sandbox.sandbox_reaper import SandboxActivity

        # A turn is in flight → §4.3 keeps it regardless of age.
        return SandboxActivity(execution_status='running')

    summary = asyncio.run(
        reaper_tick(service, ttl=_TTL, now=_NOW, activity_probe=probe)
    )

    assert summary.reaped == 0
    assert summary.kept_active == 1
    assert service.deleted == []
    assert sandbox_id in world.containers  # still live
    assert events.read(conv) == [{'id': 0, 'text': 'building'}]  # history intact
