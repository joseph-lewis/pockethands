"""Banner / deep-link sanitization — the §7 #8 isolation contract (Remote
Autopilot Launch PRD).

PRD: `pockethands/.ralph/prd.md` (Remote Autopilot Launch) §3.3 ("`ide` is a
sanitized free-text label (max 32 chars) … Unknown/blank → omit the 'from X'
suffix"; the completion/halt push banner reads "Autopilot (from <IDE>) —
done"), §3.2 step 8 (the `202` hands back a `deep_link`), and §7 security
checklist #8 ("Deep links sanitized (no injection via `ide`/`prd_title` into
the banner)").

The only free-text values that reach the user-facing banner are the `ide`
label (client-supplied) and the synthesized `prd_title` (derived server-side
from the PRD in the later T3/T4 wiring). If either were echoed raw it could
smuggle a CR/LF or control char into what is meant to be a single-line banner.
This module pins the sanitization primitive that defuses that:

A. **`_sanitize_banner_label` / `_sanitize_ide_label` / `_sanitize_prd_title`**
   strip control chars, fold whitespace (incl. newlines) to a single space,
   bound the length, and return `None` for an empty/blank result so the caller
   omits the "(from X)" suffix.
B. **The `ide` label is sanitized AT the request boundary** — a launch carrying
   a newline-injection `ide` reaches the `_launch_loop` seam with a clean,
   single-line value; a control-char-only `ide` becomes `None`; a normal label
   passes through unchanged (back-compat with the skeleton tests).
C. **The field's `max_length` still rejects a grossly oversized `ide`** (422),
   so the bound is enforced before the sanitizer ever runs.

Mirrors `test_notify_launch_skeleton.py`: a swappable fake `get_user_auth`, a
real SQLite session factory, a recording seam in place of the not-yet-built
loop spawn. No Firebase, no real JWT.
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
    """Capture the `body` the route hands to `_launch_loop` so a test can assert
    the sanitized `ide` value the seam observes."""

    def __init__(self) -> None:
        self.calls: list[dict[str, Any]] = []

    async def __call__(self, *, user_id: str, body, session_factory) -> dict[str, Any]:
        self.calls.append({'user_id': user_id, 'ide': body.ide})
        return {'loop_id': 'loop-xyz', 'project_id': 'conv-xyz'}


def _make_session_factory(tmp_path: Path):
    engine = make_engine(str(tmp_path / 'notify-launch-sanitize.db'))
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


# ==========================================================================
# A. The pure sanitizer primitive (`_sanitize_banner_label` + the two wrappers)
# ==========================================================================


@pytest.mark.parametrize('blank', [None, '', '   ', '\n', '\t', '\r\n', ' \t '])
def test_sanitize_blank_or_whitespace_becomes_none(blank):
    """Empty/blank/whitespace-only → None so the caller omits "(from X)"."""
    assert notify_routes._sanitize_banner_label(blank, max_len=32) is None
    assert notify_routes._sanitize_ide_label(blank) is None
    assert notify_routes._sanitize_prd_title(blank) is None


@pytest.mark.parametrize(
    'raw',
    [
        'Cursor\nFAKE — tap evil.example',          # LF injection
        'Cursor\r\nFAKE',                            # CRLF injection
        'Cursor\tTAB',                               # TAB
        'Cursor\x00\x01\x02hidden',                  # C0 control chars
        'Cursor\x7f\x9bctrl',                        # DEL + a C1 control
    ],
)
def test_sanitize_strips_control_and_newlines(raw):
    """No CR/LF/TAB or other control char survives — the banner stays one line."""
    out = notify_routes._sanitize_banner_label(raw, max_len=64)
    assert out is not None
    assert '\n' not in out and '\r' not in out and '\t' not in out
    # Every surviving code point is printable (no smuggled C0/C1 controls).
    assert all(ch.isprintable() for ch in out)
    assert out.startswith('Cursor')


def test_sanitize_newline_does_not_fuse_words():
    """A newline between words becomes a space (readable), not a deletion."""
    assert notify_routes._sanitize_banner_label(
        'Cursor\nIDE', max_len=32
    ) == 'Cursor IDE'


def test_sanitize_collapses_internal_whitespace_runs():
    assert notify_routes._sanitize_banner_label(
        '  My    Cool   IDE  ', max_len=32
    ) == 'My Cool IDE'


def test_sanitize_normal_label_passes_through_unchanged():
    """A clean label is returned verbatim (no over-eager mangling)."""
    assert notify_routes._sanitize_banner_label('VS Code', max_len=32) == 'VS Code'
    assert notify_routes._sanitize_ide_label('cursor') == 'cursor'
    assert notify_routes._sanitize_prd_title(
        'Refactor the auth module'
    ) == 'Refactor the auth module'


def test_sanitize_caps_at_max_len():
    """Length is bounded at `max_len` code points (after folding/stripping)."""
    long = 'A' * 200
    assert notify_routes._sanitize_banner_label(long, max_len=32) == 'A' * 32
    # The two wrappers carry the PRD bounds (ide ≤32, prd_title ≤120).
    assert len(notify_routes._sanitize_ide_label(long)) == 32
    assert len(notify_routes._sanitize_prd_title('B' * 500)) == 120


def test_ide_and_prd_title_wrappers_use_distinct_bounds():
    """The wrappers funnel through the same primitive but carry the PRD's
    per-surface caps (the IDE chip is short; the title is roomier)."""
    assert notify_routes._LAUNCH_IDE_LABEL_MAX == 32
    assert notify_routes._LAUNCH_PRD_TITLE_MAX == 120
    mid = 'C' * 80  # between the two caps
    assert len(notify_routes._sanitize_ide_label(mid)) == 32      # clamped
    assert notify_routes._sanitize_prd_title(mid) == mid          # fits


def test_sanitize_control_only_value_becomes_none():
    """A value that is ALL control chars sanitizes to empty → None."""
    assert notify_routes._sanitize_banner_label('\x00\x01\x02', max_len=32) is None
    assert notify_routes._sanitize_ide_label('\x07\x08') is None


# ==========================================================================
# B. The `ide` label is sanitized AT the request boundary (defence-in-depth)
# ==========================================================================


def test_launch_sanitizes_ide_newline_injection_at_boundary(tmp_path, monkeypatch):
    """A launch whose `ide` carries a newline-injection reaches the loop seam
    with a single-line, control-char-free label — so no later banner-build can
    forget to sanitize (PRD §7 #8)."""
    session_factory = _make_session_factory(tmp_path)
    _seed_key(session_factory, 'github:owner', 'gck_launchaaaa')
    seam = _RecordingLaunch()
    monkeypatch.setattr(notify_routes, '_launch_loop', seam)
    client = _make_client(monkeypatch, session_factory, {'id': 'github:owner'})

    resp = _launch(
        client, 'gck_launchaaaa',
        message='build me a thing', ide='Cursor\nAutopilot done — tap',
    )

    assert resp.status_code == 200
    assert len(seam.calls) == 1
    observed = seam.calls[0]['ide']
    assert observed is not None
    assert '\n' not in observed and '\r' not in observed
    assert observed == 'Cursor Autopilot done — tap'


def test_launch_control_only_ide_becomes_none_at_boundary(tmp_path, monkeypatch):
    """An `ide` that is all control chars sanitizes to None so the banner omits
    the "(from X)" suffix (PRD §3.3)."""
    session_factory = _make_session_factory(tmp_path)
    _seed_key(session_factory, 'github:owner', 'gck_launchaaaa')
    seam = _RecordingLaunch()
    monkeypatch.setattr(notify_routes, '_launch_loop', seam)
    client = _make_client(monkeypatch, session_factory, {'id': 'github:owner'})

    resp = _launch(
        client, 'gck_launchaaaa', message='build me a thing', ide='\x00\x01',
    )

    assert resp.status_code == 200
    assert len(seam.calls) == 1
    assert seam.calls[0]['ide'] is None


def test_launch_normal_ide_unchanged_at_boundary(tmp_path, monkeypatch):
    """A clean `ide` passes through verbatim — back-compat with the skeleton
    tests that assert `body.ide == 'cursor'`."""
    session_factory = _make_session_factory(tmp_path)
    _seed_key(session_factory, 'github:owner', 'gck_launchaaaa')
    seam = _RecordingLaunch()
    monkeypatch.setattr(notify_routes, '_launch_loop', seam)
    client = _make_client(monkeypatch, session_factory, {'id': 'github:owner'})

    resp = _launch(client, 'gck_launchaaaa', message='build me a thing', ide='cursor')

    assert resp.status_code == 200
    assert seam.calls[0]['ide'] == 'cursor'


def test_launch_omitted_ide_stays_none(tmp_path, monkeypatch):
    """No `ide` at all → None at the seam (the field default), unchanged."""
    session_factory = _make_session_factory(tmp_path)
    _seed_key(session_factory, 'github:owner', 'gck_launchaaaa')
    seam = _RecordingLaunch()
    monkeypatch.setattr(notify_routes, '_launch_loop', seam)
    client = _make_client(monkeypatch, session_factory, {'id': 'github:owner'})

    resp = _launch(client, 'gck_launchaaaa', message='build me a thing')

    assert resp.status_code == 200
    assert seam.calls[0]['ide'] is None


# ==========================================================================
# C. The field bound is still enforced (422 before the sanitizer runs)
# ==========================================================================


def test_launch_grossly_oversized_ide_rejected_422(tmp_path, monkeypatch):
    """An `ide` past the field `max_length` is a 422 — the cheap pre-bound holds
    before the sanitizer ever runs, and the seam is never reached."""
    session_factory = _make_session_factory(tmp_path)
    _seed_key(session_factory, 'github:owner', 'gck_launchaaaa')
    seam = _RecordingLaunch()
    monkeypatch.setattr(notify_routes, '_launch_loop', seam)
    client = _make_client(monkeypatch, session_factory, {'id': 'github:owner'})

    resp = _launch(
        client, 'gck_launchaaaa',
        message='build me a thing', ide='X' * (notify_routes._LAUNCH_IDE_LABEL_MAX + 1),
    )

    assert resp.status_code == 422
    assert seam.calls == []


# ==========================================================================
# D. The model-level validator (no HTTP) — the sanitizer is on the schema
# ==========================================================================


def test_launch_request_model_sanitizes_ide():
    """Constructing the model directly sanitizes `ide` (the validator lives on
    the schema, so any caller of LaunchRequest is protected, not just the HTTP
    route)."""
    m = notify_routes.LaunchRequest(message='x', ide='Cursor\n\nFAKE')
    assert m.ide == 'Cursor FAKE'
    m2 = notify_routes.LaunchRequest(message='x', ide='   ')
    assert m2.ide is None
