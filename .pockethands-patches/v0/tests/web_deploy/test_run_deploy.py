"""T-G3 regression tests for the shared ``run_deploy(...)`` entrypoint.

`run_deploy` lives in `routes/web_deploy.py` (the FastAPI module) because it
needs the in-process deploy registry + the per-user clone-token resolver wired
there. The PRD §3.4 / T-G3 mandate is "one build implementation, shared by the
manual `POST /web/deploy` route and the git-push webhook (T-G4)". These tests
prove:

  * the manual path's job carries ``trigger='manual'`` and reaches READY +
    persists the `WebSiteRecord` (no behaviour change vs the old inline body), and
  * the SAME callable, invoked with ``trigger='git_push'`` against an existing
    slug, drives the identical pipeline — so the webhook can reuse it verbatim.

FastAPI is not installed on the Mac dev box, so the whole module skips locally
(mirrors the other route-level tests); it runs in CI where FastAPI is present.
"""
from __future__ import annotations

import asyncio

import pytest

pytest.importorskip('fastapi')

from openhands.server.routes import web_build_flow as flow  # noqa: E402
from openhands.server.routes import web_deploy as wd  # noqa: E402
from openhands.server.routes.apk_build_flow import CommandResult  # noqa: E402
from openhands.server.routes.web_registry import WebRegistry  # noqa: E402


@pytest.fixture(autouse=True)
def _isolated(tmp_path, monkeypatch):
    """Fresh roots + registries + fake build deps for every case."""
    monkeypatch.setenv('POCKETHANDS_WEB_TMP_ROOT', str(tmp_path / 'tmp'))
    monkeypatch.setenv('POCKETHANDS_WEB_SITES_ROOT', str(tmp_path / 'sites'))
    monkeypatch.setenv('POCKETHANDS_WEB_BASE_DOMAIN', 'jeltechsolutions.com')

    def _build_deps(token):
        def clone(repo, provider, ref, dest):
            dest.mkdir(parents=True, exist_ok=True)
            (dest / 'index.html').write_text('<h1>hi</h1>')
            return CommandResult(code=0)

        def build(kind, checkout, module_dir, build_cmd):  # static → never called
            return CommandResult(code=0)

        return flow.WebBuildDeps(
            run=lambda argv, cwd=None: CommandResult(0),
            clone=clone,
            build=build,
            wall_clock=lambda: 1_000_000.0,
        )

    wd.configure_web_deploy(
        token_resolver=lambda user_id, provider: 'tok-for-' + user_id,
        build_deps_factory=_build_deps,
    )
    wd._reset_deploy_registry_for_tests()
    registry = WebRegistry(root=tmp_path / 'registry')
    wd._reset_site_registry_for_tests(registry)
    yield registry


async def _run_to_completion(**kwargs):
    job = wd.run_deploy(**kwargs)
    state = wd._deploy_registry.get(job.deploy_id)
    assert state is not None
    await asyncio.wait_for(state.done.wait(), timeout=10)
    return job


def test_run_deploy_manual_reaches_ready_and_persists(_isolated):
    registry = _isolated

    async def _go():
        return await _run_to_completion(
            user_id='github:42229769',
            repo='Owner/my-site',
            provider='github',
            site_slug='mysite',
            ref='main',
        )

    job = asyncio.run(_go())
    # Default trigger is manual; the manual route passes actor=user_id.
    assert job.trigger == 'manual'
    assert job.status == flow.WebDeployStatus.READY
    # The READY deploy persisted its owner-scoped site record (the existing
    # manual-path side effect, unchanged).
    record = registry.get('github:42229769', 'mysite')
    assert record is not None
    assert record.user_id == 'github:42229769'
    assert record.slug == 'mysite'
    # In-flight set cleared after the job finished.
    assert not wd._deploy_registry.user_has_inflight('github:42229769')


def test_run_deploy_git_push_trigger_reuses_slug(_isolated):
    registry = _isolated

    async def _go():
        # First a manual deploy creates the site, then a "push" redeploys the
        # SAME slug with the pushed commit as ref — the webhook's exact shape.
        await _run_to_completion(
            user_id='github:7',
            repo='Owner/site',
            provider='github',
            site_slug='reuse',
            ref='main',
        )
        return await _run_to_completion(
            user_id='github:7',
            repo='Owner/site',
            provider='github',
            site_slug='reuse',
            ref='deadbeefcafe',
            trigger='git_push',
            actor='github:7',
        )

    job = asyncio.run(_go())
    assert job.trigger == 'git_push'
    assert job.actor == 'github:7'
    assert job.ref == 'deadbeefcafe'
    assert job.status == flow.WebDeployStatus.READY
    # Same slug/URL reused — one record, not two.
    records = registry.list_for_user('github:7')
    assert [r.slug for r in records] == ['reuse']


# --------------------------------------------------------------------------
# T-G7 coalesce-to-latest: the deploy registry's coalesce queue + drain-on-finish.
# --------------------------------------------------------------------------


def test_coalesce_queue_latest_wins_and_pops_per_user(_isolated):
    """The coalesce queue keeps only the latest commit per slug, owner-scoped."""
    reg = wd._deploy_registry
    reg.coalesce('siteA', {'user_id': 'u1', 'site_slug': 'siteA', 'ref': 'old'})
    reg.coalesce('siteA', {'user_id': 'u1', 'site_slug': 'siteA', 'ref': 'new'})
    reg.coalesce('siteB', {'user_id': 'u2', 'site_slug': 'siteB', 'ref': 'zzz'})

    assert reg.has_coalesced('siteA')
    assert reg.has_coalesced('siteB')

    popped = reg.pop_coalesced_for_user('u1')
    assert len(popped) == 1
    assert popped[0]['ref'] == 'new'  # latest-wins overwrote 'old'
    assert not reg.has_coalesced('siteA')  # consumed
    assert reg.has_coalesced('siteB')  # other owner's entry untouched
    assert reg.pop_coalesced_for_user('u1') == []  # nothing left for u1


def test_finishing_deploy_refires_latest_coalesced_commit(_isolated):
    """A coalesced push is re-fired with the LATEST commit once the deploy ends."""

    async def _go():
        # A deploy is in flight; before it finishes (the build is scheduled but
        # hasn't run yet — we're still on this synchronous turn) a burst of two
        # pushes lands and coalesces to the latest commit for the same slug.
        job1 = wd.run_deploy(
            user_id='github:9', repo='Owner/site', provider='github',
            site_slug='reuse', ref='main', trigger='git_push', actor='github:9',
        )
        wd._deploy_registry.coalesce('reuse', {
            'user_id': 'github:9', 'repo': 'Owner/site', 'provider': 'github',
            'site_slug': 'reuse', 'ref': 'aaa111', 'module_dir': '',
            'trigger': 'git_push', 'actor': 'pusher'})
        wd._deploy_registry.coalesce('reuse', {  # newer push overwrites 'aaa111'
            'user_id': 'github:9', 'repo': 'Owner/site', 'provider': 'github',
            'site_slug': 'reuse', 'ref': 'bbb222', 'module_dir': '',
            'trigger': 'git_push', 'actor': 'pusher'})

        state1 = wd._deploy_registry.get(job1.deploy_id)
        assert state1 is not None
        await asyncio.wait_for(state1.done.wait(), timeout=10)
        # The finishing deploy drained the queue and re-fired the latest commit;
        # await any deploys still running (the re-fired one).
        for _ in range(5):
            pending = [
                s for s in wd._deploy_registry._jobs.values()
                if not s.done.is_set()
            ]
            if not pending:
                break
            await asyncio.gather(
                *[asyncio.wait_for(s.done.wait(), timeout=10) for s in pending]
            )

    asyncio.run(_go())

    refs = {s.job.ref for s in wd._deploy_registry._jobs.values()}
    assert 'bbb222' in refs  # the LATEST coalesced commit was built
    assert 'aaa111' not in refs  # the superseded commit was never built
    assert not wd._deploy_registry.has_coalesced('reuse')  # queue drained
