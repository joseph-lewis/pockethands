"""Launch endpoint `runner_kind` validation — §7 #5 / §3.4 invariant 6 (Remote
Autopilot Launch PRD).

PRD: `pockethands/.ralph/prd.md` (Remote Autopilot Launch) §3.2 (the
`runner_kind` body field), §3.4 invariant 6 ("`runner_kind` override is
validated against `_VALID_RUNNER_KINDS`; a non-conversation kind that needs no
OH JWT is allowed but still per-user isolated. Default stays
`openhands-conversation`"), and §7 security checklist #5 ("`runner_kind`
validated; default `openhands-conversation`; per-user sandbox").

This module pins the validation contract that lands this iteration:

A. **An unrecognized `runner_kind` is a 422** before the handler runs — the
   launch seam (mint/spawn) is NEVER reached for a bad kind.
B. **Each valid kind** (`openhands-conversation` / `python` / `claude-tmux`)
   passes validation and reaches the seam.
C. **Omitted / blank `runner_kind` is accepted** — it resolves to the default
   `openhands-conversation` (no override required).
D. **`effective_runner_kind` resolves the default** on the model itself (the
   single home the spawn wiring will consume), and is always a valid member.
E. **Per-user isolation is preserved under an override** — a valid
   non-conversation kind STILL resolves the owning user from the `gck_`
   key→user binding ONLY, never the JWT/body (§3.4 invariant 1 is not weakened).

Mirrors `test_notify_launch_skeleton.py`: a swappable fake `get_user_auth`, a
real SQLite session factory, and a recording seam in place of the (T3) spawn.
No Firebase, no real JWT.
"""
from __future__ import annotations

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


# --------------------------------------------------------------------------
# Fixtures / helpers (mirror test_notify_launch_skeleton.py)
# --------------------------------------------------------------------------


class _FakeUserAuth:
    def __init__(self, user_id: Optional[str]) -> None:
        self._uid = user_id

    async def get_user_id(self) -> Optional[str]:
        return self._uid


class _RecordingLaunch:
    """Stand-in for the (T3) loop spawn — captures the resolved `user_id` and the
    body's `runner_kind` / `effective_runner_kind` so a test can assert both the
    owner binding and the resolved kind without a real spawn."""

    def __init__(self) -> None:
        self.calls: list[dict[str, Any]] = []

    async def __call__(self, *, user_id: str, body, session_factory) -> dict[str, Any]:
        self.calls.append(
            {
                'user_id': user_id,
                'runner_kind': body.runner_kind,
                'effective_runner_kind': body.effective_runner_kind,
            }
        )
        return {'loop_id': 'loop-xyz', 'project_id': 'conv-xyz'}


def _make_session_factory(tmp_path: Path):
    engine = make_engine(str(tmp_path / 'notify-launch-runner-kind.db'))
    init_db(engine)
    return make_session_factory(engine)


def _seed_key(session_factory, user_id: str, plaintext: str,
              revoked: bool = False) -> None:
    now = datetime.now(timezone.utc)
    with session_factory() as session, session.begin():
        session.add(
            AgentApiKey(
                id=f'key-{user_id}',
                key_hash=hash_api_key(plaintext),
                user_id=user_id,
                label='MacBook',
                created_at=now,
                revoked_at=now if revoked else None,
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


# ==========================================================================
# A. Unrecognized runner_kind → 422, seam never reached (§3.4 inv 6 / §7 #5)
# ==========================================================================


@pytest.mark.parametrize(
    'bad_kind',
    ['bogus', 'openhands_conversation', 'OPENHANDS-CONVERSATION', 'tmux',
     'docker', 'python3'],
    ids=['unknown', 'underscore-typo', 'wrong-case', 'partial', 'unknown2',
         'near-miss'],
)
def test_invalid_runner_kind_rejected_422(tmp_path, monkeypatch, bad_kind):
    """An override that is not one of the three valid kinds is a 422 — the launch
    seam (mint/spawn) is never reached (PRD §3.4 invariant 6 / §7 #5)."""
    session_factory = _make_session_factory(tmp_path)
    _seed_key(session_factory, 'github:owner', 'gck_launchaaaa')
    seam = _RecordingLaunch()
    monkeypatch.setattr(notify_routes, '_launch_loop', seam)
    client = _make_client(monkeypatch, session_factory, {'id': 'github:owner'})

    resp = _launch(
        client, 'gck_launchaaaa',
        message='build me a thing', runner_kind=bad_kind,
    )

    assert resp.status_code == 422
    assert seam.calls == []  # validation gated it before mint/spawn


# ==========================================================================
# B. Each valid kind passes validation and reaches the seam
# ==========================================================================


@pytest.mark.parametrize(
    'kind', ['openhands-conversation', 'python', 'claude-tmux'],
)
def test_valid_runner_kind_reaches_seam(tmp_path, monkeypatch, kind):
    """Every member of `_LAUNCH_VALID_RUNNER_KINDS` is accepted — including the
    non-conversation kinds that need no OH JWT (allowed override, §3.4 inv 6)."""
    session_factory = _make_session_factory(tmp_path)
    _seed_key(session_factory, 'github:owner', 'gck_launchaaaa')
    seam = _RecordingLaunch()
    monkeypatch.setattr(notify_routes, '_launch_loop', seam)
    client = _make_client(monkeypatch, session_factory, {'id': 'github:owner'})

    resp = _launch(
        client, 'gck_launchaaaa', message='build me a thing', runner_kind=kind,
    )

    assert resp.status_code == 200
    assert len(seam.calls) == 1
    assert seam.calls[0]['runner_kind'] == kind
    assert seam.calls[0]['effective_runner_kind'] == kind


# ==========================================================================
# C. Omitted / blank runner_kind → accepted, resolves to the default
# ==========================================================================


def test_omitted_runner_kind_defaults_to_conversation(tmp_path, monkeypatch):
    """No `runner_kind` in the body ⇒ the loop uses the PRD default
    `openhands-conversation` (§3.4 invariant 6); the request is not a 422."""
    session_factory = _make_session_factory(tmp_path)
    _seed_key(session_factory, 'github:owner', 'gck_launchaaaa')
    seam = _RecordingLaunch()
    monkeypatch.setattr(notify_routes, '_launch_loop', seam)
    client = _make_client(monkeypatch, session_factory, {'id': 'github:owner'})

    resp = _launch(client, 'gck_launchaaaa', message='build me a thing')

    assert resp.status_code == 200
    assert seam.calls[0]['runner_kind'] is None
    assert seam.calls[0]['effective_runner_kind'] == 'openhands-conversation'


def test_blank_runner_kind_treated_as_default(tmp_path, monkeypatch):
    """A whitespace-only override trims to "" and is normalised to None → the
    default, NOT a 422 (a blank override is "no override", not an invalid one)."""
    session_factory = _make_session_factory(tmp_path)
    _seed_key(session_factory, 'github:owner', 'gck_launchaaaa')
    seam = _RecordingLaunch()
    monkeypatch.setattr(notify_routes, '_launch_loop', seam)
    client = _make_client(monkeypatch, session_factory, {'id': 'github:owner'})

    resp = _launch(
        client, 'gck_launchaaaa', message='build me a thing', runner_kind='   ',
    )

    assert resp.status_code == 200
    assert seam.calls[0]['runner_kind'] is None
    assert seam.calls[0]['effective_runner_kind'] == 'openhands-conversation'


# ==========================================================================
# D. `effective_runner_kind` resolves the default on the model directly
# ==========================================================================


def test_effective_runner_kind_default_is_conversation():
    """The model's `effective_runner_kind` is the single source of the default
    resolution the spawn wiring (T3) consumes."""
    body = notify_routes.LaunchRequest(message='do a thing')
    assert body.runner_kind is None
    assert body.effective_runner_kind == 'openhands-conversation'
    assert body.effective_runner_kind in notify_routes._LAUNCH_VALID_RUNNER_KINDS


def test_effective_runner_kind_honours_valid_override():
    body = notify_routes.LaunchRequest(message='do a thing', runner_kind='python')
    assert body.runner_kind == 'python'
    assert body.effective_runner_kind == 'python'
    assert body.effective_runner_kind in notify_routes._LAUNCH_VALID_RUNNER_KINDS


def test_invalid_runner_kind_raises_on_model_construction():
    """Direct model construction with a bad kind raises (the 422 at the route is
    this validation surfacing through FastAPI)."""
    with pytest.raises(ValueError):
        notify_routes.LaunchRequest(message='do a thing', runner_kind='bogus')


def test_default_runner_kind_is_a_valid_kind():
    """The declared default must itself be a member of the valid set — guards a
    future typo in either constant from silently shipping an unspawnable default."""
    assert (
        notify_routes._LAUNCH_DEFAULT_RUNNER_KIND
        in notify_routes._LAUNCH_VALID_RUNNER_KINDS
    )


# ==========================================================================
# E. Per-user isolation is preserved under a valid override (§3.4 inv 1)
# ==========================================================================


def test_override_does_not_weaken_user_binding(tmp_path, monkeypatch):
    """A valid non-conversation override (`python`, no OH JWT) STILL resolves the
    owner from the `gck_` key→user binding — never the JWT — so the override
    cannot be a cross-user escape hatch (§3.4 invariant 1 + invariant 6: "still
    per-user isolated")."""
    session_factory = _make_session_factory(tmp_path)
    _seed_key(session_factory, 'github:keyowner', 'gck_launchaaaa')
    seam = _RecordingLaunch()
    monkeypatch.setattr(notify_routes, '_launch_loop', seam)
    # JWT identity is a DIFFERENT user — the override must NOT let it win.
    client = _make_client(monkeypatch, session_factory, {'id': 'github:someone-else'})

    resp = _launch(
        client, 'gck_launchaaaa', message='build me a thing', runner_kind='python',
    )

    assert resp.status_code == 200
    assert len(seam.calls) == 1
    assert seam.calls[0]['user_id'] == 'github:keyowner'
    assert seam.calls[0]['effective_runner_kind'] == 'python'
