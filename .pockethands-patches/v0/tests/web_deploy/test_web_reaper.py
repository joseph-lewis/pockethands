"""Unit tests for the 90-day TTL reaper + per-site teardown + disk guard
(`web_reaper.py` + the `web_build_flow` disk-guard helpers, T-W9).

These exercise the §2.4 reaper WITHOUT any FastAPI, real disk-at-scale, or Docker:

* ``should_reap_site`` — the pure expired-vs-not decision (incl. the fail-safe
  "no expiresAt → never reap").
* ``teardown_site`` — files + container + record dropped, owner-correct, and
  best-effort (a delete/stop failure still drops the record).
* ``web_reaper_tick`` — enumerate → decide → teardown over a temp registry, reaping
  ONLY the expired records, leaving live ones, and never aborting on one bad site.
* the config resolvers (enabled / interval) + their defaults.
* ``WebRegistry.all_records`` — the global enumeration the reaper depends on.
* the disk guard — ``web_max_disk_bytes`` / ``disk_guard_exceeded`` + a
  ``run_web_deploy_job`` integration proving an over-cap publish is refused with a
  classified-``None`` (operator-only, NOT sent to AI) ``disk_full`` error.
"""
from __future__ import annotations

from pathlib import Path

import pytest

from openhands.server.routes.apk_build_flow import BuildError, CommandResult
from openhands.server.routes import web_build_flow as flow
from openhands.server.routes import web_reaper as reaper
from openhands.server.routes.web_registry import WebRegistry, WebSiteRecord

NINETY_DAYS = 90 * 24 * 3600


# --------------------------------------------------------------------------
# Helpers
# --------------------------------------------------------------------------


def _registry(tmp_path):
    return WebRegistry(root=tmp_path / 'reg', rand=lambda: 'xyz')


def _record(reg, *, slug, user_id='github:1', created_at=1000.0, ttl=NINETY_DAYS,
            publish_dir=None, container_id=None):
    rec = WebSiteRecord(
        slug=slug, user_id=user_id, repo=f'owner/{slug}', git_provider='github',
        kind='static', created_at=created_at, expires_at=created_at + ttl,
        publish_dir=publish_dir, container_id=container_id,
        url=f'https://{slug}.jeltechsolutions.com',
    )
    reg.put(rec)
    return rec


# --------------------------------------------------------------------------
# should_reap_site — the pure decision (expired vs not)
# --------------------------------------------------------------------------


def test_should_reap_when_now_past_expiry():
    rec = WebSiteRecord(slug='s', user_id='u', repo='o/s', git_provider='github',
                        created_at=0.0, expires_at=100.0)
    assert reaper.should_reap_site(rec, now=100.0) is True   # exactly at expiry
    assert reaper.should_reap_site(rec, now=101.0) is True   # past expiry


def test_should_not_reap_before_expiry():
    rec = WebSiteRecord(slug='s', user_id='u', repo='o/s', git_provider='github',
                        created_at=0.0, expires_at=100.0)
    assert reaper.should_reap_site(rec, now=99.999) is False


def test_should_not_reap_when_no_expiry_failsafe():
    rec = WebSiteRecord(slug='s', user_id='u', repo='o/s', git_provider='github',
                        created_at=0.0, expires_at=None)
    # An unknowable expiry must KEEP the site — never silently delete it.
    assert reaper.should_reap_site(rec, now=10_000_000.0) is False


# --------------------------------------------------------------------------
# teardown_site — files + container + record, owner-correct, best-effort
# --------------------------------------------------------------------------


def test_teardown_drops_files_container_and_record(tmp_path):
    reg = _registry(tmp_path)
    site_dir = tmp_path / 'sites' / 'github_1' / 'gone'
    (site_dir).mkdir(parents=True)
    (site_dir / 'index.html').write_text('<html>')
    rec = _record(reg, slug='gone', publish_dir=str(site_dir), container_id='c123')

    import shutil

    deleted, stopped = [], []

    def _delete(p):
        deleted.append(p)
        if p:
            shutil.rmtree(p, ignore_errors=True)

    deps = reaper.WebTeardownDeps(delete_files=_delete, stop_container=stopped.append)
    dropped = reaper.teardown_site(rec, reg, deps=deps)

    assert dropped is True
    assert deleted == [str(site_dir)]
    assert stopped == ['c123']
    assert reg.get('github:1', 'gone') is None       # record gone
    assert not site_dir.exists()                      # files gone


def test_teardown_still_drops_record_when_delete_fails(tmp_path):
    reg = _registry(tmp_path)
    rec = _record(reg, slug='boom', publish_dir='/some/dir')

    def _explode(_p):
        raise OSError('disk gremlin')

    deps = reaper.WebTeardownDeps(delete_files=_explode, stop_container=lambda _c: None)
    # A delete failure is logged but MUST NOT block dropping the record.
    dropped = reaper.teardown_site(rec, reg, deps=deps)
    assert dropped is True
    assert reg.get('github:1', 'boom') is None


def test_teardown_is_owner_scoped(tmp_path):
    """teardown drops the record's OWN owner segment, never a different user's."""
    reg = _registry(tmp_path)
    _record(reg, slug='shared', user_id='github:A')
    _record(reg, slug='shared', user_id='github:B')  # same slug, different user dir

    rec_a = reg.get('github:A', 'shared')
    deps = reaper.WebTeardownDeps(delete_files=lambda _p: None,
                                  stop_container=lambda _c: None)
    reaper.teardown_site(rec_a, reg, deps=deps)

    assert reg.get('github:A', 'shared') is None      # A's record gone
    assert reg.get('github:B', 'shared') is not None  # B's record untouched


# --------------------------------------------------------------------------
# web_reaper_tick — reap only the expired, leave live ones, no-raise
# --------------------------------------------------------------------------


def _noop_deps():
    return reaper.WebTeardownDeps(delete_files=lambda _p: None,
                                  stop_container=lambda _c: None)


def test_tick_reaps_only_expired(tmp_path):
    reg = _registry(tmp_path)
    # created at t=0 → expires at +90d; live created later.
    _record(reg, slug='old', user_id='github:1', created_at=0.0)
    _record(reg, slug='fresh', user_id='github:2', created_at=NINETY_DAYS)

    now = NINETY_DAYS + 1.0  # past 'old' but not 'fresh'
    summary = reaper.web_reaper_tick(reg, now=now, deps=_noop_deps())

    assert summary.scanned == 2
    assert summary.expired == 1
    assert summary.reaped == 1
    assert summary.reaped_slugs == ['old']
    assert reg.get('github:1', 'old') is None
    assert reg.get('github:2', 'fresh') is not None


def test_tick_empty_registry(tmp_path):
    reg = _registry(tmp_path)
    summary = reaper.web_reaper_tick(reg, now=1e12, deps=_noop_deps())
    assert summary.scanned == 0 and summary.reaped == 0


def test_tick_no_raise_on_teardown_error(tmp_path):
    reg = _registry(tmp_path)
    # 'bad' carries a container so its (raising) stop is exercised; 'good' doesn't.
    _record(reg, slug='bad', user_id='github:1', created_at=0.0, container_id='cX')
    _record(reg, slug='good', user_id='github:1', created_at=0.0)

    def _stop(container_id):
        if container_id:
            raise RuntimeError('docker down')

    deps = reaper.WebTeardownDeps(delete_files=lambda _p: None, stop_container=_stop)
    summary = reaper.web_reaper_tick(reg, now=NINETY_DAYS + 1, deps=deps)
    # A stop failure is swallowed by teardown_site (best-effort) → both still reaped.
    assert summary.scanned == 2
    assert summary.reaped == 2
    assert reg.get('github:1', 'bad') is None
    assert reg.get('github:1', 'good') is None


def test_tick_format_is_greppable(tmp_path):
    reg = _registry(tmp_path)
    s = reaper.web_reaper_tick(reg, now=1.0, deps=_noop_deps())
    assert s.format().startswith('web_reaper_tick: scanned=')


# --------------------------------------------------------------------------
# all_records — the global enumeration the reaper depends on
# --------------------------------------------------------------------------


def test_all_records_spans_users(tmp_path):
    reg = _registry(tmp_path)
    _record(reg, slug='a', user_id='github:1')
    _record(reg, slug='b', user_id='github:2')
    _record(reg, slug='c', user_id='github:2')
    recs = reg.all_records()
    assert {(r.user_id, r.slug) for r in recs} == {
        ('github:1', 'a'), ('github:2', 'b'), ('github:2', 'c')
    }


def test_all_records_empty_when_no_root(tmp_path):
    reg = WebRegistry(root=tmp_path / 'nope')
    assert reg.all_records() == []


# --------------------------------------------------------------------------
# Config resolvers (§2.4 env)
# --------------------------------------------------------------------------


def test_reaper_enabled_default_on(monkeypatch):
    monkeypatch.delenv(reaper.ENABLED_ENV, raising=False)
    assert reaper.resolve_web_reaper_enabled() is True


@pytest.mark.parametrize('val,expected', [
    ('false', False), ('0', False), ('off', False),
    ('true', True), ('1', True), ('yes', True),
])
def test_reaper_enabled_parsing(monkeypatch, val, expected):
    monkeypatch.setenv(reaper.ENABLED_ENV, val)
    assert reaper.resolve_web_reaper_enabled() is expected


def test_reaper_interval_default(monkeypatch):
    monkeypatch.delenv(reaper.INTERVAL_ENV, raising=False)
    assert reaper.resolve_web_reaper_interval_sec() == reaper.DEFAULT_WEB_REAPER_INTERVAL_SEC


def test_reaper_interval_nonpositive_falls_back(monkeypatch):
    monkeypatch.setenv(reaper.INTERVAL_ENV, '0')
    assert reaper.resolve_web_reaper_interval_sec() == reaper.DEFAULT_WEB_REAPER_INTERVAL_SEC


def test_reaper_interval_invalid_falls_back(monkeypatch):
    monkeypatch.setenv(reaper.INTERVAL_ENV, 'soon')
    assert reaper.resolve_web_reaper_interval_sec() == reaper.DEFAULT_WEB_REAPER_INTERVAL_SEC


def test_reaper_interval_custom(monkeypatch):
    monkeypatch.setenv(reaper.INTERVAL_ENV, '120')
    assert reaper.resolve_web_reaper_interval_sec() == 120.0


# --------------------------------------------------------------------------
# Disk guard (§2.4) — helpers + run_web_deploy_job integration
# --------------------------------------------------------------------------


def test_web_max_disk_bytes_default(monkeypatch):
    monkeypatch.delenv('POCKETHANDS_WEB_MAX_DISK_GB', raising=False)
    assert flow.web_max_disk_bytes() == int(flow.DEFAULT_WEB_MAX_DISK_GB * (1 << 30))


def test_web_max_disk_bytes_env(monkeypatch):
    monkeypatch.setenv('POCKETHANDS_WEB_MAX_DISK_GB', '5')
    assert flow.web_max_disk_bytes() == 5 * (1 << 30)


def test_web_max_disk_bytes_zero_disables(monkeypatch):
    monkeypatch.setenv('POCKETHANDS_WEB_MAX_DISK_GB', '0')
    assert flow.web_max_disk_bytes() is None


def test_web_max_disk_bytes_invalid_falls_back(monkeypatch):
    monkeypatch.setenv('POCKETHANDS_WEB_MAX_DISK_GB', 'lots')
    assert flow.web_max_disk_bytes() == int(flow.DEFAULT_WEB_MAX_DISK_GB * (1 << 30))


@pytest.mark.parametrize('current,incoming,cap,expected', [
    (0, 100, None, False),       # cap disabled → never trips
    (-1, 100, 1000, False),      # unknowable usage → fail OPEN
    (900, 50, 1000, False),      # under cap
    (900, 100, 1000, False),     # exactly at cap → allowed
    (900, 101, 1000, True),      # over cap → trips
    (1001, 0, 1000, True),       # already over (even a zero-byte add)
])
def test_disk_guard_exceeded(current, incoming, cap, expected):
    assert flow.disk_guard_exceeded(current, incoming, cap) is expected


@pytest.fixture
def _roots(tmp_path, monkeypatch):
    monkeypatch.setenv('POCKETHANDS_WEB_TMP_ROOT', str(tmp_path / 'tmp'))
    monkeypatch.setenv('POCKETHANDS_WEB_SITES_ROOT', str(tmp_path / 'sites'))
    monkeypatch.setenv('POCKETHANDS_WEB_BASE_DOMAIN', 'jeltechsolutions.com')
    yield


def _static_clone_deps(*, disk_usage, cap_bytes):
    """Build deps for a no-build `static` site (index.html at root), with an
    injected disk-usage probe + cap so the guard is exercised deterministically."""
    def clone(repo, provider, ref, dest):
        dest.mkdir(parents=True, exist_ok=True)
        (dest / 'index.html').write_text('<html>hi</html>')
        return CommandResult(code=0)

    def build(kind, checkout, module_dir, build_cmd):
        return CommandResult(code=0)

    return flow.WebBuildDeps(
        run=lambda argv, cwd=None: CommandResult(0),
        clone=clone,
        build=build,
        wall_clock=lambda: 1_000_000.0,
        disk_usage=lambda: disk_usage,
        disk_cap_bytes=lambda: cap_bytes,
    )


def _job(slug='dsite'):
    return flow.WebDeployJob(
        deploy_id=flow.new_deploy_id(), user_id='github:9', repo='Owner/d-site',
        git_provider='github', slug=slug, ref='main',
    )


def test_deploy_refused_when_over_disk_cap(_roots):
    # Current footprint already at the cap → any new publish trips disk_full.
    deps = _static_clone_deps(disk_usage=1000, cap_bytes=1000)
    out = flow.run_web_deploy_job(_job(), deps)
    assert out.status == flow.WebDeployStatus.ERROR
    assert out.error_reason == 'disk_full'
    # Operator concern → NOT sent to AI: classified is None (no Send-to-AI button).
    assert out.classified is None


def test_deploy_succeeds_under_disk_cap(_roots):
    deps = _static_clone_deps(disk_usage=0, cap_bytes=10 * (1 << 30))
    out = flow.run_web_deploy_job(_job(slug='oksite'), deps)
    assert out.status == flow.WebDeployStatus.READY
    assert out.publish_dir and Path(out.publish_dir, 'index.html').is_file()


def test_deploy_succeeds_when_cap_disabled(_roots):
    # cap None → guard disabled even with a huge reported usage.
    deps = _static_clone_deps(disk_usage=10**15, cap_bytes=None)
    out = flow.run_web_deploy_job(_job(slug='nocapsite'), deps)
    assert out.status == flow.WebDeployStatus.READY
