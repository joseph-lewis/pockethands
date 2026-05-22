"""Integration test for T-AP2-TEST5 — restore within the 7-day window (PRD §6.5).

Tracker line:
    T-AP2-TEST5 — Restore-within-7-days unit test (no [VERIFY] — can run
    locally with accelerated clock). Opt out → advance fake clock 3 days →
    restore → assert resources reinstated. Exit: integration test GREEN.

Unlike `test_restore_router.py` (which unit-tests the `POST .../restore`
handler in isolation, seeding history rows directly), this test drives the
WHOLE opt-out → wait → restore path end to end and integrates the category-A
reconciler so the on-disk per-user resource lifecycle is exercised for real:

  1. A user is opted into Obsidian with a real on-disk vault directory that
     holds a note (`field-notes.md`) — their pre-opt-out data.
  2. The real `DELETE /api/users/me/mcp_opt_ins/obsidian` handler opts them
     out (T-AP2-API2) — settings mutated, `JOB_ARCHIVE` enqueued.
  3. The real category-A reconciler (`apply_category_a_actions`, T-AP2-RC3a)
     runs and archives the vault dir to `...Default.archived-YYYY-MM-DD/`.
  4. The fake clock advances 3 days. There is no wall clock to fast-forward,
     so "3 days pass" is simulated two consistent ways for the one timeline:
     the recorded `opted_out_at` is rewound 3 days (the restore router anchors
     its 7-day window on that stamp), and the reconciler's archive pass is run
     with its injected clock pinned 3 days in the past (so the archive dir is
     dated 3 days ago and the reaper sees a 3-day-old archive).
  5. The real `POST .../restore` handler (T-AP2-API5) restores the opt-in.
     3 days < 7, so it succeeds and enqueues `JOB_PROVISION`.
  6. The reconciler runs again with the user back in desired state and
     re-provisions the live vault directory; the 3-day-old archive is inside
     the window so the reaper leaves it intact and the pre-opt-out note is
     still recoverable.

`test_optout_advance_3_days_restore_reinstates_resources` is the headline
gate. `test_optout_advance_8_days_restore_is_410_and_archive_reaped` is the
negative control proving the 7-day boundary: past the window the restore is
refused 410 and the reaper has hard-deleted the archive.

On-disk locations are redirected into `tmp_path` via env-var overrides; no
test touches `/data/openhands`. Fixtures are local to this file (mirroring
`test_restore_router.py`) so the test modules stay independent.
"""
from __future__ import annotations

import json
from datetime import datetime, timedelta, timezone
from pathlib import Path
from types import SimpleNamespace

import pytest
from fastapi import FastAPI
from fastapi.testclient import TestClient

from openhands.app_server.agent_settings_part2 import opt_ins_as_strings
from openhands.server.mcp_catalog.opt_in_queue import (
    JOB_ARCHIVE,
    JOB_PROVISION,
    read_queue,
)
from openhands.server.mcp_catalog.per_user_category_a_actions import (
    ActionKind,
    CategoryARuntime,
    apply_category_a_actions,
    inspect_existing_state,
)
from openhands.server.mcp_catalog.per_user_desired_state import (
    PerUserResourceEntry,
)
from openhands.server.mcp_opt_ins import router as router_module

# obsidian — category A, archive-then-delete cleanup (matches the real YAML).
_OBSIDIAN_YML = """\
name: obsidian
image: built-locally
port: 3030
isolation:
  category: A
  cleanup_on_optout:
    strategy: archive_then_delete
    archive_days: 7
"""

# The agent-facing server entry `_server_entry` rebuilds for obsidian — a
# category-A MCP always gets the per-user `X-User-Id` routing header so the
# shared container can dispatch to the caller's vault (PRD §4.1 / §6.3 step 3).
_OBSIDIAN_SERVER_ENTRY = {
    'url': 'http://oh-mcp-obsidian:3030',
    'headers': {'X-User-Id': 'joseph-lewis'},
}

_USER = 'joseph-lewis'
_ARCHIVE_DAYS = 7


class _FakeUserAuth:
    def __init__(self, user_id: str | None) -> None:
        self._uid = user_id

    async def get_user_id(self) -> str | None:
        return self._uid


def _patch_user_auth(monkeypatch: pytest.MonkeyPatch, user_id: str | None) -> None:
    async def _fake_get_user_auth(request):  # type: ignore[no-untyped-def]
        return _FakeUserAuth(user_id)
    monkeypatch.setattr(router_module, 'get_user_auth', _fake_get_user_auth)


def _make_app() -> FastAPI:
    app = FastAPI()
    app.include_router(router_module.opt_ins_router)
    return app


@pytest.fixture
def env(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> SimpleNamespace:
    """Redirect every on-disk location into tmp_path; seed a tiny catalog."""
    settings_dir = tmp_path / 'settings'
    locks_dir = tmp_path / 'locks'
    catalog_dir = tmp_path / 'catalog'
    queue_path = tmp_path / 'reconciler-queue.json'
    vault_root = tmp_path / 'vaults'
    palace_root = tmp_path / 'palaces'
    template = tmp_path / 'obsidian-template'
    for d in (settings_dir, catalog_dir, vault_root, palace_root, template):
        d.mkdir()

    monkeypatch.setenv('OH_USER_SETTINGS_DIR', str(settings_dir))
    monkeypatch.setenv('OH_USER_LOCKS_DIR', str(locks_dir))
    monkeypatch.setenv('OH_MCP_CATALOG_REPO_PATH', str(catalog_dir))
    monkeypatch.setenv('OH_RECONCILER_QUEUE_PATH', str(queue_path))

    (catalog_dir / 'obsidian.yml').write_text(_OBSIDIAN_YML)
    # Empty-vault starter template the reconciler clones into a fresh vault.
    (template / 'welcome.md').write_text('# Welcome to your vault\n')

    def seed_opted_in() -> Path:
        """Seed `joseph-lewis` opted into obsidian with an open history row."""
        path = settings_dir / f'{_USER}.json'
        agent = {
            'model': 'claude-opus-4-7',
            'mcp_config': {'servers': {'obsidian': dict(_OBSIDIAN_SERVER_ENTRY)}},
            'mcp_opt_ins': [{'name': 'obsidian', 'status': 'active'}],
            'mcp_opt_in_history': [{
                'name': 'obsidian',
                'opted_in_at': '2026-05-01T00:00:00Z',
                'opted_out_at': None,
            }],
        }
        payload = {'user_id': _USER, 'agent_settings': agent}
        path.write_text(json.dumps(payload))
        return path

    def seed_vault(*files: str) -> Path:
        """Create the live `${user}Default/` vault dir holding `files`."""
        vault = vault_root / f'{_USER}Default'
        vault.mkdir()
        for name in files:
            (vault / name).write_text(f'content of {name}\n')
        return vault

    return SimpleNamespace(
        settings_dir=settings_dir,
        catalog_dir=catalog_dir,
        queue_path=queue_path,
        vault_root=vault_root,
        palace_root=palace_root,
        template=template,
        settings_path=settings_dir / f'{_USER}.json',
        seed_opted_in=seed_opted_in,
        seed_vault=seed_vault,
    )


@pytest.fixture
def client(monkeypatch: pytest.MonkeyPatch) -> TestClient:
    _patch_user_auth(monkeypatch, _USER)
    return TestClient(_make_app())


# --------------------------------------------------------------------------- #
# Helpers                                                                     #
# --------------------------------------------------------------------------- #


def _agent(settings_path: Path) -> dict:
    return json.loads(settings_path.read_text())['agent_settings']


def _rewind_optout(settings_path: Path, name: str, days: int) -> None:
    """Advance the fake clock by `days`: rewind the recorded `opted_out_at`.

    The restore router anchors its 7-day window on the newest closed history
    row's `opted_out_at`. Rewinding that stamp `days` into the past is exactly
    equivalent to `days` of wall-clock time elapsing since the opt-out.
    """
    data = json.loads(settings_path.read_text())
    history = data['agent_settings']['mcp_opt_in_history']
    stamp = (datetime.now(timezone.utc) - timedelta(days=days)).strftime(
        '%Y-%m-%dT%H:%M:%SZ'
    )
    for entry in reversed(history):
        if entry.get('name') == name and entry.get('opted_out_at') is not None:
            entry['opted_out_at'] = stamp
            break
    else:  # pragma: no cover - guards a malformed fixture
        raise AssertionError(f'no closed history row for {name!r} to rewind')
    settings_path.write_text(json.dumps(data))


def _reconcile_category_a(
    env: SimpleNamespace,
    *,
    desired: list[PerUserResourceEntry],
    clock_at: datetime,
) -> list:
    """Run one real category-A reconciler pass against the tmp filesystem."""
    state = inspect_existing_state(env.vault_root, env.palace_root)
    runtime = CategoryARuntime(
        vault_root=env.vault_root,
        palace_root=env.palace_root,
        vault_template=env.template,
        clock=lambda: clock_at,
        archive_days=_ARCHIVE_DAYS,
    )
    return apply_category_a_actions(desired, state, runtime)


def _obsidian_desired() -> list[PerUserResourceEntry]:
    return [PerUserResourceEntry('obsidian', _USER, 'vault_dir')]


def _archived_vault_dirs(env: SimpleNamespace) -> list[Path]:
    return sorted(
        p for p in env.vault_root.iterdir()
        if p.is_dir() and '.archived-' in p.name
    )


# --------------------------------------------------------------------------- #
# Headline gate — opt out, advance 3 days, restore                            #
# --------------------------------------------------------------------------- #


def test_optout_advance_3_days_restore_reinstates_resources(
    env: SimpleNamespace, client: TestClient
) -> None:
    """Opt out → +3 days → restore → opt-in + on-disk resource reinstated."""
    now = datetime.now(timezone.utc)
    settings_path = env.seed_opted_in()
    live_vault = env.seed_vault('field-notes.md')
    assert live_vault.is_dir()

    # ── 1. Opt OUT via the real DELETE handler (T-AP2-API2). ────────────────
    resp = client.delete(f'/api/users/me/mcp_opt_ins/obsidian')
    assert resp.status_code == 200, resp.text
    assert opt_ins_as_strings(_agent(settings_path)['mcp_opt_ins']) == []
    archive_jobs = [j for j in read_queue(env.queue_path) if j['job'] == JOB_ARCHIVE]
    assert len(archive_jobs) == 1

    # ── 2. Reconciler archives the vault dir (clock pinned 3 days ago). ─────
    archive_clock = now - timedelta(days=3)
    actions = _reconcile_category_a(env, desired=[], clock_at=archive_clock)
    assert [a.kind for a in actions] == [ActionKind.ARCHIVE_VAULT_DIR]
    assert not live_vault.exists(), 'live vault dir should have been renamed away'
    archived = _archived_vault_dirs(env)
    assert len(archived) == 1
    # The pre-opt-out note travels into the archive untouched.
    assert (archived[0] / 'field-notes.md').read_text() == 'content of field-notes.md\n'

    # ── 3. Advance the fake clock 3 days (rewind the opt-out stamp). ────────
    _rewind_optout(settings_path, 'obsidian', days=3)

    # ── 4. Restore via the real POST .../restore handler (T-AP2-API5). ─────
    resp = client.post(f'/api/users/me/mcp_opt_ins/obsidian/restore')
    assert resp.status_code == 200, resp.text
    body = resp.json()
    assert body['restored'] is True
    assert body['already_restored'] is False
    assert body['status'] == 'provisioning'
    assert body['opt_ins'] == ['obsidian']
    assert body['job_id']

    agent = _agent(settings_path)
    # Opt-in membership reinstated.
    assert opt_ins_as_strings(agent['mcp_opt_ins']) == ['obsidian']
    # Agent-facing server entry reinstated identically to pre-opt-out.
    assert agent['mcp_config']['servers'] == {'obsidian': _OBSIDIAN_SERVER_ENTRY}
    # The closed history row is re-opened (no new row appended).
    history = agent['mcp_opt_in_history']
    assert len(history) == 1
    assert history[0]['opted_out_at'] is None
    # A provision job is enqueued so the reconciler re-provisions the resource.
    provision_jobs = [
        j for j in read_queue(env.queue_path) if j['job'] == JOB_PROVISION
    ]
    assert len(provision_jobs) == 1
    assert provision_jobs[0]['user_safe_id'] == _USER
    assert provision_jobs[0]['mcp_name'] == 'obsidian'
    assert provision_jobs[0]['id'] == body['job_id']

    # ── 5. Reconciler re-provisions the live resource; archive survives. ───
    actions = _reconcile_category_a(env, desired=_obsidian_desired(), clock_at=now)
    kinds = [a.kind for a in actions]
    assert ActionKind.CREATE_VAULT_DIR in kinds
    # 3-day-old archive is inside the 7-day window → reaper leaves it alone.
    assert ActionKind.HARD_DELETE_ARCHIVE not in kinds

    # The per-user vault resource is reinstated (a working vault dir again).
    assert live_vault.is_dir()
    assert (live_vault / 'welcome.md').exists()  # cloned from the template
    # The pre-opt-out data is still recoverable from the in-window archive.
    archived = _archived_vault_dirs(env)
    assert len(archived) == 1
    assert (archived[0] / 'field-notes.md').exists()


# --------------------------------------------------------------------------- #
# Negative control — past the window the restore is refused + archive reaped   #
# --------------------------------------------------------------------------- #


def test_optout_advance_8_days_restore_is_410_and_archive_reaped(
    env: SimpleNamespace, client: TestClient
) -> None:
    """Opt out → +8 days → restore is 410; the reaper has deleted the archive."""
    now = datetime.now(timezone.utc)
    settings_path = env.seed_opted_in()
    env.seed_vault('field-notes.md')

    # Opt out, then archive with the reconciler clock pinned 8 days ago.
    assert client.delete('/api/users/me/mcp_opt_ins/obsidian').status_code == 200
    actions = _reconcile_category_a(
        env, desired=[], clock_at=now - timedelta(days=8)
    )
    assert [a.kind for a in actions] == [ActionKind.ARCHIVE_VAULT_DIR]
    assert len(_archived_vault_dirs(env)) == 1

    # Advance the fake clock 8 days — past the 7-day restore window.
    _rewind_optout(settings_path, 'obsidian', days=8)

    # Restore is refused: the window has expired (PRD §6.5 step 5).
    resp = client.post('/api/users/me/mcp_opt_ins/obsidian/restore')
    assert resp.status_code == 410, resp.text
    # No mutation, no provision job — the expired restore is fully rejected.
    # (The opt-out's own `JOB_ARCHIVE` is still on the queue; only a new
    # `JOB_PROVISION` would signal a restore that wrongly went through.)
    assert opt_ins_as_strings(_agent(settings_path)['mcp_opt_ins']) == []
    assert [j for j in read_queue(env.queue_path) if j['job'] == JOB_PROVISION] == []

    # The reaper hard-deletes the now-8-day-old archive on its next pass.
    actions = _reconcile_category_a(env, desired=[], clock_at=now)
    assert [a.kind for a in actions] == [ActionKind.HARD_DELETE_ARCHIVE]
    assert _archived_vault_dirs(env) == []


# --------------------------------------------------------------------------- #
# Idempotency — a double-tapped Restore button is a no-op                      #
# --------------------------------------------------------------------------- #


def test_restore_is_idempotent_when_already_restored(
    env: SimpleNamespace, client: TestClient
) -> None:
    """A second restore (already opted back in) is an idempotent no-op."""
    now = datetime.now(timezone.utc)
    settings_path = env.seed_opted_in()
    env.seed_vault('field-notes.md')

    assert client.delete('/api/users/me/mcp_opt_ins/obsidian').status_code == 200
    _reconcile_category_a(env, desired=[], clock_at=now - timedelta(days=3))
    _rewind_optout(settings_path, 'obsidian', days=3)

    first = client.post('/api/users/me/mcp_opt_ins/obsidian/restore')
    assert first.status_code == 200 and first.json()['restored'] is True

    second = client.post('/api/users/me/mcp_opt_ins/obsidian/restore')
    assert second.status_code == 200, second.text
    body = second.json()
    assert body['already_restored'] is True
    assert body['restored'] is False
    assert body['job_id'] is None
    assert body['opt_ins'] == ['obsidian']

    # Exactly one provision job — the no-op second call enqueued nothing.
    provision_jobs = [
        j for j in read_queue(env.queue_path) if j['job'] == JOB_PROVISION
    ]
    assert len(provision_jobs) == 1
