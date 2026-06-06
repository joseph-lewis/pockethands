"""Unit tests for the pure crash persist/load flow (`apk_crash_flow.py`, T-RC5).

These exercise id minting, the per-user path layout, persist/load with owner-scoped
isolation (PRD §5 — a crashId minted by user A is unreadable to user B), the
log-tail + frame caps, input validation, and the best-effort symbolication seam —
all WITHOUT FastAPI (the route adapter is a thin layer over this).
"""
from __future__ import annotations

import json

import pytest

from openhands.server.routes import apk_crash_flow as flow


@pytest.fixture(autouse=True)
def _isolate_crash_root(tmp_path, monkeypatch):
    """Point the crash store at a temp dir so tests never touch /var."""
    monkeypatch.setenv('POCKETHANDS_APK_CRASH_ROOT', str(tmp_path / 'apk-crash'))
    yield


def _body(**kw) -> dict:
    base = dict(
        packageId='com.demo.app',
        availability='detected',
        repo='Owner/Repo',
        gitProvider='github',
        ref='main',
        crashKind='flutter',
        exceptionClass='StateError',
        topFrames=['#0 main (package:demo/main.dart:7:3)', '#1 _runMain'],
        fileLine='lib/main.dart:7',
        logTail='FATAL EXCEPTION: main\nStateError: boom',
        pid=4242,
        capturedAt='2026-06-06T21:00:00Z',
    )
    base.update(kw)
    return base


# --------------------------------------------------------------------------
# Crash id
# --------------------------------------------------------------------------


def test_crash_id_validation():
    cid = flow.new_crash_id()
    assert flow.is_valid_crash_id(cid)
    assert not flow.is_valid_crash_id('../../etc')
    assert not flow.is_valid_crash_id('short')
    assert not flow.is_valid_crash_id('')


# --------------------------------------------------------------------------
# Per-user path isolation (PRD §5)
# --------------------------------------------------------------------------


def test_paths_are_namespaced_by_user_and_colon_is_sanitised():
    cid = flow.new_crash_id()
    p = flow.crash_path('github:123', cid)
    assert 'github_123' in str(p)
    assert ':' not in str(p)
    assert str(p).endswith(f'{cid}.json')


def test_path_user_segments_cannot_collide_across_users():
    cid = flow.new_crash_id()
    a = flow.crash_path('github:1', cid)
    b = flow.crash_path('github:2', cid)
    assert a != b


def test_empty_user_rejected():
    with pytest.raises(flow.CrashError) as ei:
        flow.crash_path('', flow.new_crash_id())
    assert ei.value.status == 401


def test_malformed_crash_id_rejected():
    with pytest.raises(flow.CrashError) as ei:
        flow.crash_path('github:1', '../escape')
    assert ei.value.status == 404


# --------------------------------------------------------------------------
# Input validation
# --------------------------------------------------------------------------


def test_validate_requires_package_id():
    with pytest.raises(flow.CrashError) as ei:
        flow.validate_crash_input({'exceptionClass': 'X'})
    assert ei.value.reason == 'invalid_request'


def test_validate_rejects_bad_repo():
    with pytest.raises(flow.CrashError):
        flow.validate_crash_input(_body(repo='../etc/passwd'))


def test_validate_rejects_bad_provider():
    with pytest.raises(flow.CrashError):
        flow.validate_crash_input(_body(gitProvider='bitbucket'))


def test_validate_caps_log_tail_and_frames(monkeypatch):
    monkeypatch.setattr(flow, 'CRASH_LOG_TAIL_MAX', 10)
    monkeypatch.setattr(flow, 'CRASH_TOP_FRAMES_MAX', 2)
    report = flow.validate_crash_input(
        _body(logTail='X' * 100, topFrames=[f'#{i}' for i in range(20)])
    )
    assert len(report.log_tail) == 10
    assert report.log_tail == 'X' * 10  # kept the TAIL
    assert len(report.top_frames) == 2


def test_validate_normalises_provider_case_and_optional_fields():
    report = flow.validate_crash_input(
        {'packageId': 'com.x.y', 'gitProvider': 'GitHub'}
    )
    assert report.git_provider == 'github'
    assert report.availability == 'detected'  # default when omitted
    assert report.repo is None
    assert report.pid is None


# --------------------------------------------------------------------------
# Symbolication seam (best-effort; no-op in v1)
# --------------------------------------------------------------------------


def test_symbolicate_is_noop_without_mapping():
    frames = ['libdemo.so+0x1234', '#1 main']
    out, did = flow.symbolicate_frames(frames)
    assert out == frames
    assert did is False


def test_symbolicate_substitutes_with_mapping():
    frames = ['libdemo.so+0x1234', '#1 main']
    out, did = flow.symbolicate_frames(
        frames, mapping={'libdemo.so+0x1234': 'demo::crash() demo.cpp:12'}
    )
    assert out[0] == 'demo::crash() demo.cpp:12'
    assert out[1] == '#1 main'
    assert did is True


# --------------------------------------------------------------------------
# Persist / load round-trip + owner-scoped isolation (PRD §5)
# --------------------------------------------------------------------------


def test_persist_mints_id_and_round_trips():
    report = flow.validate_crash_input(_body())
    saved = flow.persist_crash(report, user_id='github:123')
    assert flow.is_valid_crash_id(saved.crash_id)
    assert saved.user_id == 'github:123'
    assert saved.symbolicated is False  # no mapping in v1

    loaded = flow.load_crash('github:123', saved.crash_id)
    assert loaded is not None
    assert loaded['crashId'] == saved.crash_id
    assert loaded['userId'] == 'github:123'
    assert loaded['packageId'] == 'com.demo.app'
    assert loaded['exceptionClass'] == 'StateError'
    assert loaded['fileLine'] == 'lib/main.dart:7'
    assert 'FATAL EXCEPTION' in loaded['logTail']


def test_persist_writes_under_sanitised_user_dir(tmp_path):
    report = flow.validate_crash_input(_body())
    saved = flow.persist_crash(report, user_id='github:123')
    on_disk = flow.crash_root() / 'github_123' / f'{saved.crash_id}.json'
    assert on_disk.is_file()
    data = json.loads(on_disk.read_text())
    assert data['crashId'] == saved.crash_id


def test_cross_user_load_returns_none():
    report = flow.validate_crash_input(_body())
    saved = flow.persist_crash(report, user_id='github:1')
    # A DIFFERENT user must NOT be able to read user 1's crash → None → 404.
    assert flow.load_crash('github:2', saved.crash_id) is None
    # The owner still can.
    assert flow.load_crash('github:1', saved.crash_id) is not None


def test_load_unknown_id_returns_none():
    assert flow.load_crash('github:1', flow.new_crash_id()) is None


def test_load_malformed_id_returns_none():
    assert flow.load_crash('github:1', '../../etc/passwd') is None


def test_persist_overrides_body_user_id():
    # The model's user_id starts empty; persist binds the JWT sub authoritatively.
    report = flow.validate_crash_input(_body())
    assert report.user_id == ''
    saved = flow.persist_crash(report, user_id='github:777')
    assert saved.user_id == 'github:777'
    assert flow.load_crash('github:777', saved.crash_id) is not None
