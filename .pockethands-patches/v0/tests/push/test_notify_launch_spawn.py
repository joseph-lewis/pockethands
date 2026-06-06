"""Launch endpoint spawn wiring — T3 of the Remote Autopilot Launch PRD.

PRD: `pockethands/.ralph/prd.md` (Remote Autopilot Launch) §3.2 steps 5-8 and
acceptance tracker T3 ("wire launch into `_spawn_loop`: synthesize path (reuse
`synthesize_prd_markdown` + deterministic fallback PRD, never 5xx) AND direct
`prd_markdown` path (decode + `_require_checkboxes`); generate a server-side
conversation id as `project_id`; resolve runner kind (default
`openhands-conversation`) + model; register project owner to the bound user;
return `202 {loop_id, project_id, conversation_id, prd_title, origin,
deep_link}`").

This module pins the T3 contract:

A. **synthesize→start** — a `message` launch runs the SAME synthesis turn the
   JWT `/synthesize` uses, then hands the synthesized PRD to the spawn with the
   minted token, the default runner kind, and a fresh server-side
   `project_id == conversation_id`. The 202 carries the §3.2-step-8 projection.
B. **prd→start** — a `prd_markdown` launch base64-decodes + checkbox-validates
   the supplied PRD (reusing `_decode_prd`/`_require_checkboxes`) and spawns it
   verbatim; a PRD with no `- [ ]` checkbox is a 422.
C. **fallback PRD on LLM failure** — when the synthesis seam returns nothing the
   launch falls back to the deterministic checkbox PRD (never a 5xx).
D. **owner registered** — driving the REAL spawn against a fake supervisor writes
   the supervisor-owned `owner.json` marker for the bound user (so a later
   `/api/v1/ralph/notify` push is authorized).

Mirrors `test_notify_launch_skeleton.py`: a swappable fake `get_user_auth`, a
real SQLite session factory. The mint is REAL (a signing secret + an allow-listed
bound id), and the supervisor/spawn is either a recording fake (A/B/C) or a fake
supervisor on the ralph route module (D) — no real bash/docker.
"""
from __future__ import annotations

import base64
from datetime import datetime, timezone
from pathlib import Path
from typing import Any, Optional

import pytest

pytest.importorskip('fastapi')
pytest.importorskip('sqlalchemy')

from fastapi import FastAPI  # noqa: E402
from fastapi.testclient import TestClient  # noqa: E402

from openhands.server.push import notify_routes  # noqa: E402
from openhands.server.push import routes as push_routes  # noqa: E402
from openhands.server.push.models import (  # noqa: E402
    AgentApiKey,
    hash_api_key,
    init_db,
    make_engine,
    make_session_factory,
)
from openhands.server.routes import ralph as ralph_routes  # noqa: E402
from openhands.server.routes import ralph_synthesis  # noqa: E402


# --------------------------------------------------------------------------
# Fixtures / helpers (mirrors test_notify_launch_skeleton.py)
# --------------------------------------------------------------------------


class _FakeUserAuth:
    def __init__(self, user_id: Optional[str]) -> None:
        self._uid = user_id

    async def get_user_id(self) -> Optional[str]:
        return self._uid


class _RecordingSpawn:
    """Capture the kwargs `_launch_loop` hands the spawn so a test can assert the
    resolved PRD / runner kind / minted token / project id — without a real
    supervisor. Returns a fixed loop status so the 202 projection is assertable."""

    def __init__(self) -> None:
        self.calls: list[dict[str, Any]] = []

    async def __call__(self, **kwargs: Any) -> dict[str, Any]:
        self.calls.append(kwargs)
        return {'loop_id': 'loop-rec', 'status': 'running'}


def _make_session_factory(tmp_path: Path):
    engine = make_engine(str(tmp_path / 'notify-launch-spawn.db'))
    init_db(engine)
    return make_session_factory(engine)


def _seed_key(session_factory, user_id: str, plaintext: str) -> None:
    now = datetime.now(timezone.utc)
    with session_factory() as session, session.begin():
        session.add(
            AgentApiKey(
                id=f'key-{user_id}',
                key_hash=hash_api_key(plaintext),
                user_id=user_id,
                label='MacBook',
                created_at=now,
                revoked_at=None,
            )
        )


def _make_client(monkeypatch, session_factory, current_user: dict) -> TestClient:
    notify_routes._reset_rate_limit_state()

    async def _fake_get_user_auth(request):  # noqa: ARG001
        return _FakeUserAuth(current_user['id'])

    monkeypatch.setattr(notify_routes, 'get_user_auth', _fake_get_user_auth)

    app = FastAPI()
    app.include_router(notify_routes.notify_router)
    app.dependency_overrides[push_routes.get_session_factory] = (
        lambda: session_factory
    )
    return TestClient(app)


def _launch(client: TestClient, secret: str, **body) -> Any:
    return client.post(
        '/api/v1/notify/launch',
        json=body,
        headers={'Authorization': f'Bearer {secret}'},
    )


def _allow_mint(monkeypatch, sanitized_login: str) -> None:
    """Make the REAL mint + `ralph:start` gate pass for an allow-listed bound
    id (a canonical numeric `github:<digits>` sanitises to `github-<digits>`)."""
    monkeypatch.setenv('OPENHANDS_JWT_SECRET', 'a' * 64)
    monkeypatch.setenv('RALPH_ALLOWED_GITHUB_LOGINS', sanitized_login)


# ==========================================================================
# A. synthesize→start (PRD §3.2 step 5 message path + steps 6-8)
# ==========================================================================


def test_synthesize_path_spawns_synthesized_prd(tmp_path, monkeypatch):
    """A `message` launch runs the synthesis seam, then spawns the resulting PRD
    with the minted token + default runner kind on a fresh server-side id."""
    _allow_mint(monkeypatch, 'github-42229769')
    llm_prd = (
        '# Dark mode toggle\n\n## TL;DR\n\nAdd it.\n\n'
        '## Tasks\n\n- [ ] T1 — add the toggle\n'
    )

    async def _fake_synth(user_id, message, *, conversation_id=None,
                          selected_repository=None):  # noqa: ARG001
        return llm_prd

    monkeypatch.setattr(ralph_synthesis, 'synthesize_prd_markdown', _fake_synth)
    spawn = _RecordingSpawn()
    monkeypatch.setattr(notify_routes, '_spawn_launch_loop', spawn)

    session_factory = _make_session_factory(tmp_path)
    _seed_key(session_factory, 'github:42229769', 'gck_launchaaaa')
    client = _make_client(monkeypatch, session_factory, {'id': 'github:42229769'})

    resp = _launch(client, 'gck_launchaaaa', message='add a dark mode toggle')

    assert resp.status_code == 202
    body = resp.json()
    assert body['loop_id'] == 'loop-rec'
    assert body['origin'] == 'ide-launch'
    assert body['prd_title'] == 'Dark mode toggle'
    assert body['project_id'] == body['conversation_id']
    assert body['project_id'].startswith('ide-launch-')
    assert body['deep_link'] == f"gocode://conversation/{body['project_id']}"

    assert len(spawn.calls) == 1
    call = spawn.calls[0]
    assert call['user_id'] == 'github:42229769'
    assert call['prd'] == llm_prd
    assert call['runner_kind'] == 'openhands-conversation'
    assert call['oh_jwt']  # the minted token, threaded into the spawn
    assert call['project_id'] == body['project_id']


def test_synthesize_path_honours_runner_kind_override(tmp_path, monkeypatch):
    """An explicit valid `runner_kind` override flows to the spawn (still the
    bound user's isolated loop — just a non-conversation runner, §3.4 inv 6)."""
    _allow_mint(monkeypatch, 'github-42229769')

    async def _fake_synth(user_id, message, *, conversation_id=None,
                          selected_repository=None):  # noqa: ARG001
        return '# T\n\n- [ ] T1 — do it\n'

    monkeypatch.setattr(ralph_synthesis, 'synthesize_prd_markdown', _fake_synth)
    spawn = _RecordingSpawn()
    monkeypatch.setattr(notify_routes, '_spawn_launch_loop', spawn)

    session_factory = _make_session_factory(tmp_path)
    _seed_key(session_factory, 'github:42229769', 'gck_launchaaaa')
    client = _make_client(monkeypatch, session_factory, {'id': 'github:42229769'})

    resp = _launch(
        client, 'gck_launchaaaa', message='go', runner_kind='python',
        model_override='My GPT-5 Profile',
    )

    assert resp.status_code == 202
    assert spawn.calls[0]['runner_kind'] == 'python'
    assert spawn.calls[0]['model_override'] == 'My GPT-5 Profile'


# ==========================================================================
# B. prd→start (PRD §3.2 step 5 prd_markdown path: decode + require checkboxes)
# ==========================================================================


def test_prd_markdown_path_spawns_decoded_prd(tmp_path, monkeypatch):
    """A `prd_markdown` launch base64-decodes the supplied PRD and spawns it
    verbatim (no synthesis turn)."""
    _allow_mint(monkeypatch, 'github-42229769')
    prd_text = '# Hand-written PRD\n\n## Tasks\n\n- [ ] T1 — step one\n'
    prd_b64 = base64.b64encode(prd_text.encode('utf-8')).decode('ascii')

    # The synthesis seam must NOT be consulted on the prd_markdown path.
    async def _exploding_synth(*a, **k):  # noqa: ANN002, ANN003
        raise AssertionError('synthesis must not run on the prd_markdown path')

    monkeypatch.setattr(ralph_synthesis, 'synthesize_prd_markdown', _exploding_synth)
    spawn = _RecordingSpawn()
    monkeypatch.setattr(notify_routes, '_spawn_launch_loop', spawn)

    session_factory = _make_session_factory(tmp_path)
    _seed_key(session_factory, 'github:42229769', 'gck_launchaaaa')
    client = _make_client(monkeypatch, session_factory, {'id': 'github:42229769'})

    resp = _launch(client, 'gck_launchaaaa', prd_markdown=prd_b64,
                   prd_filename='my-prd.md')

    assert resp.status_code == 202
    body = resp.json()
    assert body['prd_title'] == 'Hand-written PRD'
    assert spawn.calls[0]['prd'] == prd_text
    assert spawn.calls[0]['prd_filename'] == 'my-prd.md'


def test_prd_markdown_without_checkboxes_is_422(tmp_path, monkeypatch):
    """A supplied PRD with no `- [ ]` tracker checkbox is rejected (422) before
    any spawn — reusing the JWT path's `_require_checkboxes` contract."""
    _allow_mint(monkeypatch, 'github-42229769')
    prd_b64 = base64.b64encode(b'# Prose only\n\nNo tasks here.\n').decode('ascii')
    spawn = _RecordingSpawn()
    monkeypatch.setattr(notify_routes, '_spawn_launch_loop', spawn)

    session_factory = _make_session_factory(tmp_path)
    _seed_key(session_factory, 'github:42229769', 'gck_launchaaaa')
    client = _make_client(monkeypatch, session_factory, {'id': 'github:42229769'})

    resp = _launch(client, 'gck_launchaaaa', prd_markdown=prd_b64)

    assert resp.status_code == 422
    assert spawn.calls == []  # never reached the spawn


def test_prd_markdown_invalid_base64_is_422(tmp_path, monkeypatch):
    """Garbage base64 in `prd_markdown` is a 422 (reuses `_decode_prd`)."""
    _allow_mint(monkeypatch, 'github-42229769')
    spawn = _RecordingSpawn()
    monkeypatch.setattr(notify_routes, '_spawn_launch_loop', spawn)

    session_factory = _make_session_factory(tmp_path)
    _seed_key(session_factory, 'github:42229769', 'gck_launchaaaa')
    client = _make_client(monkeypatch, session_factory, {'id': 'github:42229769'})

    resp = _launch(client, 'gck_launchaaaa', prd_markdown='!!!not base64!!!')

    assert resp.status_code == 422
    assert spawn.calls == []


# ==========================================================================
# C. fallback PRD on LLM failure (PRD §3.2 step 5: never 5xx)
# ==========================================================================


def test_synthesize_falls_back_when_seam_unavailable(tmp_path, monkeypatch):
    """When the synthesis seam returns nothing the launch spawns the
    deterministic fallback checkbox PRD — a 202, never a 5xx."""
    _allow_mint(monkeypatch, 'github-42229769')

    async def _none_synth(user_id, message, *, conversation_id=None,
                          selected_repository=None):  # noqa: ARG001
        return None

    monkeypatch.setattr(ralph_synthesis, 'synthesize_prd_markdown', _none_synth)
    spawn = _RecordingSpawn()
    monkeypatch.setattr(notify_routes, '_spawn_launch_loop', spawn)

    session_factory = _make_session_factory(tmp_path)
    _seed_key(session_factory, 'github:42229769', 'gck_launchaaaa')
    client = _make_client(monkeypatch, session_factory, {'id': 'github:42229769'})

    resp = _launch(client, 'gck_launchaaaa', message='refactor the auth module')

    assert resp.status_code == 202
    spawned_prd = spawn.calls[0]['prd']
    # The deterministic fallback always carries the task message + a checkbox.
    assert spawned_prd == ralph_synthesis.build_fallback_prd('refactor the auth module')
    assert ralph_synthesis.has_checkboxes(spawned_prd)


# ==========================================================================
# D. owner registered (PRD §3.2 step 7 — drive the REAL spawn)
# ==========================================================================


class _FakeSupervisor:
    """A no-bash stand-in: captures `start_loop`, exposes a `projects_root` so the
    real `_register_project_owner` can write the supervisor-owned marker."""

    def __init__(self, projects_root: Path) -> None:
        self.projects_root = projects_root
        self.calls: list[dict[str, Any]] = []

    def start_loop(self, project_id: str, **kwargs: Any) -> dict[str, Any]:
        self.calls.append({'project_id': project_id, **kwargs})
        return {'loop_id': f'loop-{project_id}', 'status': 'running'}


def test_launch_registers_project_owner_to_bound_user(tmp_path, monkeypatch):
    """The REAL spawn path (mint → ralph `_spawn_loop` → `_register_project_owner`)
    writes the supervisor-owned `owner.json` for the KEY's bound user, so a later
    `/api/v1/ralph/notify` push can prove ownership (PRD §3.2 step 7)."""
    import json

    _allow_mint(monkeypatch, 'github-42229769')

    async def _fake_synth(user_id, message, *, conversation_id=None,
                          selected_repository=None):  # noqa: ARG001
        return '# Owned loop\n\n- [ ] T1 — build it\n'

    monkeypatch.setattr(ralph_synthesis, 'synthesize_prd_markdown', _fake_synth)
    # Install a fake supervisor on the ralph route module so the REAL
    # `_spawn_launch_loop` → `_spawn_loop` runs end-to-end without real bash.
    fake_sup = _FakeSupervisor(tmp_path / 'projects')
    monkeypatch.setattr(ralph_routes, '_supervisor', fake_sup)

    session_factory = _make_session_factory(tmp_path)
    _seed_key(session_factory, 'github:42229769', 'gck_launchaaaa')
    client = _make_client(monkeypatch, session_factory, {'id': 'github:42229769'})

    resp = _launch(client, 'gck_launchaaaa', message='build me a thing')

    assert resp.status_code == 202
    body = resp.json()
    project_id = body['project_id']
    assert body['loop_id'] == f'loop-{project_id}'

    # The supervisor-owned marker exists and names the KEY's bound user (NOT a
    # body-supplied id — there is none).
    marker = fake_sup.projects_root / project_id / 'owner.json'
    assert marker.is_file()
    assert json.loads(marker.read_text())['owner_user_id'] == 'github:42229769'

    # The loop spawned with the minted token + the default runner kind.
    assert len(fake_sup.calls) == 1
    assert fake_sup.calls[0]['runner_kind'] == 'openhands-conversation'
    assert fake_sup.calls[0]['oh_jwt']
