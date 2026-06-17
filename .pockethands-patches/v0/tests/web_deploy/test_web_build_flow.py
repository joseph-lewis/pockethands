"""Unit tests for the pure web build+publish flow (`web_build_flow.py`, T-W3).

These exercise the §3.2/§3.3 build+publish state machine — slug normalisation, the
per-user path layout, post-clone detection, static publish (no-build + built kinds),
the container-mode gate, the failure classifier, and the always-clean-checkout
teardown — WITHOUT any real network or container: clone/build are fakes that just
touch files in a temp dir.
"""
from __future__ import annotations

import os
from pathlib import Path

import pytest

from openhands.server.routes.apk_build_flow import BuildError, CommandResult
from openhands.server.routes import web_build_flow as flow


# --------------------------------------------------------------------------
# Roots → tmp (every test gets isolated checkout/publish trees)
# --------------------------------------------------------------------------


@pytest.fixture(autouse=True)
def _roots(tmp_path, monkeypatch):
    monkeypatch.setenv('POCKETHANDS_WEB_TMP_ROOT', str(tmp_path / 'tmp'))
    monkeypatch.setenv('POCKETHANDS_WEB_SITES_ROOT', str(tmp_path / 'sites'))
    monkeypatch.setenv('POCKETHANDS_WEB_BASE_DOMAIN', 'jeltechsolutions.com')
    yield


# --------------------------------------------------------------------------
# Fake deps
# --------------------------------------------------------------------------


def _deps(
    *,
    clone_files=None,
    build_files=None,
    clone_code=0,
    build_code=0,
    build_log='',
    wall=1_000_000.0,
):
    def clone(repo, provider, ref, dest):
        if clone_code != 0:
            return CommandResult(code=clone_code, stderr='fatal: could not clone')
        dest.mkdir(parents=True, exist_ok=True)
        for rel, content in (clone_files or {}).items():
            p = dest / rel
            p.parent.mkdir(parents=True, exist_ok=True)
            p.write_text(content)
        return CommandResult(code=0)

    def build(kind, checkout, module_dir, build_cmd):
        if build_code != 0:
            return CommandResult(code=build_code, stdout=build_log, stderr=build_log)
        for rel, content in (build_files or {}).items():
            p = checkout / rel
            p.parent.mkdir(parents=True, exist_ok=True)
            p.write_text(content)
        return CommandResult(code=0)

    return flow.WebBuildDeps(
        run=lambda argv, cwd=None: CommandResult(0),
        clone=clone,
        build=build,
        wall_clock=lambda: wall,
    )


def _job(slug='mysite', module_dir='', repo='Owner/my-site', provider='github'):
    return flow.WebDeployJob(
        deploy_id=flow.new_deploy_id(),
        user_id='github:42229769',
        repo=repo,
        git_provider=provider,
        slug=slug,
        ref='main',
        module_dir=module_dir,
    )


# --------------------------------------------------------------------------
# slug normalisation
# --------------------------------------------------------------------------


def test_normalize_slug_uses_request():
    assert flow.normalize_slug('My App!!') == 'my-app'


def test_normalize_slug_derives_from_repo_when_blank():
    assert flow.normalize_slug(None, repo='mvr/mvrassist-flutter') == 'mvrassist-flutter'


def test_normalize_slug_rejects_reserved():
    with pytest.raises(BuildError) as ei:
        flow.normalize_slug('api')
    assert ei.value.reason == 'invalid_slug'
    assert ei.value.status == 409


def test_normalize_slug_rejects_empty():
    with pytest.raises(BuildError):
        flow.normalize_slug('!!!', repo='')


# --------------------------------------------------------------------------
# path layout — derived only from user_id + slug/deploy_id; traversal-safe
# --------------------------------------------------------------------------


def test_paths_are_under_roots_and_sanitised():
    co = flow.checkout_dir('github:42229769', 'a' * 24)
    assert co.parts[-2] == 'github_42229769'  # colon collapsed
    pub = flow.publish_dir('github:42229769', 'mysite')
    assert pub.parts[-1] == 'mysite'
    assert pub.parts[-2] == 'github_42229769'


def test_publish_dir_neutralises_traversal_slug():
    # A `/`-bearing slug is collapsed to a single safe segment (can't escape root).
    pub = flow.publish_dir('u', '../escape')
    assert '..' not in pub.parts
    assert pub.parent == flow.web_sites_root() / 'u'


def test_site_url():
    assert flow.site_url('mysite') == 'https://mysite.jeltechsolutions.com'


# --------------------------------------------------------------------------
# post-clone detection
# --------------------------------------------------------------------------


def test_detect_static_index_html(tmp_path):
    checkout = tmp_path / 'co'
    checkout.mkdir()
    (checkout / 'index.html').write_text('<html></html>')
    cand = flow.detect_web_in_checkout(checkout)
    assert cand.kind == 'static'
    assert cand.host_mode == flow.HOST_STATIC


def test_detect_vite(tmp_path):
    checkout = tmp_path / 'co'
    checkout.mkdir()
    (checkout / 'package.json').write_text('{"devDependencies":{"vite":"^5"}}')
    (checkout / 'vite.config.js').write_text('export default {}')
    cand = flow.detect_web_in_checkout(checkout)
    assert cand.kind == 'vite'
    assert cand.output_dir == 'dist'


def test_detect_selects_module_dir(tmp_path):
    checkout = tmp_path / 'co'
    (checkout / 'apps' / 'web').mkdir(parents=True)
    (checkout / 'apps' / 'web' / 'package.json').write_text(
        '{"dependencies":{"vite":"^5"}}'
    )
    (checkout / 'apps' / 'web' / 'vite.config.ts').write_text('export default {}')
    cand = flow.detect_web_in_checkout(checkout, module_dir='apps/web')
    assert cand.module_dir == 'apps/web'


def test_detect_not_installable(tmp_path):
    checkout = tmp_path / 'co'
    checkout.mkdir()
    (checkout / 'main.go').write_text('package main')
    with pytest.raises(BuildError) as ei:
        flow.detect_web_in_checkout(checkout)
    assert ei.value.reason == 'not_installable'
    assert ei.value.classified['kind'] == 'not_installable'


# --------------------------------------------------------------------------
# default_output_locator
# --------------------------------------------------------------------------


def test_output_locator_dist(tmp_path):
    co = tmp_path / 'co'
    (co / 'dist').mkdir(parents=True)
    assert flow.default_output_locator(co, '', 'dist') == (co / 'dist').resolve()


def test_output_locator_glob(tmp_path):
    co = tmp_path / 'co'
    (co / 'bin' / 'Release' / 'net8.0' / 'wwwroot').mkdir(parents=True)
    found = flow.default_output_locator(co, '', 'bin/Release/**/wwwroot')
    assert found is not None and found.name == 'wwwroot'


def test_output_locator_missing(tmp_path):
    co = tmp_path / 'co'
    co.mkdir()
    assert flow.default_output_locator(co, '', 'dist') is None


def test_output_locator_blocks_traversal(tmp_path):
    co = tmp_path / 'co'
    co.mkdir()
    assert flow.default_output_locator(co, '', '../../etc') is None


# --------------------------------------------------------------------------
# run_web_deploy_job — happy paths
# --------------------------------------------------------------------------


def test_deploy_static_no_build(tmp_path):
    job = _job(slug='staticsite')
    deps = _deps(clone_files={'index.html': '<h1>hi</h1>', 'style.css': 'body{}'})
    events = []
    out = flow.run_web_deploy_job(job, deps, emit=events.append)

    assert out.status == flow.WebDeployStatus.READY
    assert out.kind == 'static'
    assert out.url == 'https://staticsite.jeltechsolutions.com'
    pub = Path(out.publish_dir)
    assert (pub / 'index.html').is_file()
    assert (pub / 'style.css').is_file()
    assert out.file_count == 2
    assert out.expires_at == out.created_at + flow.WEB_SITE_TTL_SEC
    # SSE stages observed in order, ending READY (no BUILDING for static).
    statuses = [e['status'] for e in events]
    assert statuses[0] == flow.WebDeployStatus.CLONING
    assert flow.WebDeployStatus.BUILDING not in statuses
    assert statuses[-1] == flow.WebDeployStatus.READY


def test_deploy_vite_with_build(tmp_path):
    job = _job(slug='viteapp')
    deps = _deps(
        clone_files={
            'package.json': '{"dependencies":{"vite":"^5"}}',
            'vite.config.js': 'export default {}',
        },
        build_files={'dist/index.html': '<div id=app></div>',
                     'dist/assets/app.abc123.js': 'console.log(1)'},
    )
    events = []
    out = flow.run_web_deploy_job(job, deps, emit=events.append)

    assert out.status == flow.WebDeployStatus.READY
    assert out.kind == 'vite'
    pub = Path(out.publish_dir)
    assert (pub / 'index.html').is_file()
    assert (pub / 'assets' / 'app.abc123.js').is_file()
    assert flow.WebDeployStatus.BUILDING in [e['status'] for e in events]
    assert 'building' in out.timings_ms


def test_deploy_static_excludes_vcs_dirs(tmp_path):
    # The `static` kind publishes the repo root; `.git/` must NOT leak into the
    # served bundle (regression guard for the T-W3 live Spoon-Knife finding).
    job = _job(slug='nogit')
    deps = _deps(clone_files={
        'index.html': '<h1>hi</h1>',
        '.git/config': '[core]',
        '.git/HEAD': 'ref: refs/heads/main',
        '.gitignore': 'node_modules',
    })
    out = flow.run_web_deploy_job(job, deps)
    assert out.status == flow.WebDeployStatus.READY
    pub = Path(out.publish_dir)
    assert (pub / 'index.html').is_file()
    assert not (pub / '.git').exists()
    assert not (pub / '.gitignore').exists()


def test_deploy_republish_overwrites(tmp_path):
    # First deploy, then a second to the same slug replaces the bundle cleanly.
    deps1 = _deps(clone_files={'index.html': 'v1', 'old.txt': 'x'})
    flow.run_web_deploy_job(_job(slug='dup'), deps1)
    deps2 = _deps(clone_files={'index.html': 'v2'})
    out = flow.run_web_deploy_job(_job(slug='dup'), deps2)
    pub = Path(out.publish_dir)
    assert (pub / 'index.html').read_text() == 'v2'
    assert not (pub / 'old.txt').exists()  # stale file gone


# --------------------------------------------------------------------------
# run_web_deploy_job — failure paths (always captured into the job, never raised)
# --------------------------------------------------------------------------


def test_deploy_clone_failure(tmp_path):
    out = flow.run_web_deploy_job(_job(), _deps(clone_code=128))
    assert out.status == flow.WebDeployStatus.ERROR
    assert out.error_reason == 'clone_failed'
    assert out.classified['kind'] == 'clone_failed'


def test_deploy_build_failure_classified(tmp_path):
    deps = _deps(
        clone_files={'package.json': '{"dependencies":{"vite":"^5"}}',
                     'vite.config.js': 'export default {}'},
        build_code=1,
        build_log='npm ERR! code ERESOLVE\nCannot resolve peer dependency',
    )
    out = flow.run_web_deploy_job(_job(), deps)
    assert out.status == flow.WebDeployStatus.ERROR
    assert out.error_reason == 'build_failed'
    assert out.classified['kind'] == 'peer_dep_conflict'


def test_deploy_container_mode_gated(tmp_path):
    # A generic node server (build+start) is host_mode=container → not yet hostable.
    deps = _deps(clone_files={
        'package.json': '{"scripts":{"build":"tsc","start":"node ."},'
                        '"dependencies":{"express":"^4"}}',
    })
    out = flow.run_web_deploy_job(_job(), deps)
    assert out.status == flow.WebDeployStatus.ERROR
    assert out.error_reason == 'needs_container_mode'
    assert out.classified['kind'] == 'needs_container_mode'


def test_deploy_output_not_found(tmp_path):
    deps = _deps(
        clone_files={'package.json': '{"dependencies":{"vite":"^5"}}',
                     'vite.config.js': 'export default {}'},
        build_files={'README.md': 'no dist produced'},
    )
    out = flow.run_web_deploy_job(_job(), deps)
    assert out.status == flow.WebDeployStatus.ERROR
    assert out.error_reason == 'output_not_found'


def test_deploy_no_index_html(tmp_path):
    deps = _deps(
        clone_files={'package.json': '{"dependencies":{"vite":"^5"}}',
                     'vite.config.js': 'export default {}'},
        build_files={'dist/main.js': 'x'},  # dist exists but no index.html
    )
    out = flow.run_web_deploy_job(_job(), deps)
    assert out.status == flow.WebDeployStatus.ERROR
    assert out.error_reason == 'no_index_html'


# --------------------------------------------------------------------------
# teardown — the temp checkout is ALWAYS deleted (success + failure)
# --------------------------------------------------------------------------


def test_checkout_cleaned_on_success(tmp_path):
    job = _job(slug='clean')
    flow.run_web_deploy_job(job, _deps(clone_files={'index.html': 'x'}))
    assert not flow.checkout_dir(job.user_id, job.deploy_id).exists()


def test_checkout_cleaned_on_failure(tmp_path):
    job = _job()
    flow.run_web_deploy_job(job, _deps(clone_files={'main.go': 'x'}))  # not_installable
    assert not flow.checkout_dir(job.user_id, job.deploy_id).exists()


# --------------------------------------------------------------------------
# isolation — different users with the same slug publish to distinct dirs
# --------------------------------------------------------------------------


def test_per_user_publish_isolation(tmp_path):
    a = flow.publish_dir('github:1', 'shared')
    b = flow.publish_dir('github:2', 'shared')
    assert a != b


# --------------------------------------------------------------------------
# classifier
# --------------------------------------------------------------------------


@pytest.mark.parametrize(
    'log,expected',
    [
        ('npm ERR! missing script: build', 'no_build_script'),
        ('npm ERR! code ERESOLVE peer dep', 'peer_dep_conflict'),
        ('npm ERR! 404 Not Found - GET https://registry.npmjs.org/nope', 'missing_dep'),
        ('Error: Cannot find module "react"', 'missing_dep'),
        ('ERR_PNPM_OUTDATED_LOCKFILE the lockfile is out of date', 'lockfile_mismatch'),
        ('FATAL ERROR: JavaScript heap out of memory', 'out_of_memory'),
        ('npm warn EBADENGINE Unsupported engine', 'node_version'),
        ('error NETSDK1045 The current .NET SDK does not support', 'dotnet_version'),
        ('src/app.ts:3:1 - error TS2304: Cannot find name', 'compile_error'),
        ('some totally unrecognised failure', 'unknown'),
    ],
)
def test_classify_web_failure(log, expected):
    assert flow.classify_web_failure('building', log)['kind'] == expected


# --------------------------------------------------------------------------
# deploy-id validation
# --------------------------------------------------------------------------


def test_deploy_id_roundtrip():
    did = flow.new_deploy_id()
    assert flow.is_valid_deploy_id(did)
    assert not flow.is_valid_deploy_id('nope')
    assert not flow.is_valid_deploy_id('')


# --------------------------------------------------------------------------
# T-G3 regression — the new trigger/actor provenance fields default to the
# manual path and DO NOT leak into the phone-facing /result JSON (so the manual
# deploy's API surface is byte-unchanged for clients who never connect git).
# --------------------------------------------------------------------------


def test_deploy_job_trigger_actor_default_to_manual():
    job = _job()
    assert job.trigger == 'manual'
    assert job.actor is None


def test_deploy_job_to_public_omits_trigger_and_actor():
    # Across QUEUED / READY / ERROR shapes, the public JSON must never carry the
    # internal provenance fields — that is the T-G3 "no behaviour change to
    # manual deploy" guarantee for the existing /result contract.
    for status in (flow.WebDeployStatus.QUEUED,
                   flow.WebDeployStatus.READY,
                   flow.WebDeployStatus.ERROR):
        job = _job()
        job.status = status
        job.trigger = 'git_push'
        job.actor = 'github:999'
        public = job.to_public()
        assert 'trigger' not in public
        assert 'actor' not in public


def test_deploy_job_to_public_keys_unchanged_for_git_push():
    # Setting trigger/actor must not add or drop any key vs a default manual job.
    manual = _job().to_public()
    pushed = _job()
    pushed.trigger = 'git_push'
    pushed.actor = 'github:999'
    assert set(pushed.to_public().keys()) == set(manual.keys())


def test_deploy_result_has_timings_key_with_non_negative_stages():
    """E1-b: to_public() exposes snake_case `timings` key; all stage values non-negative."""
    job = flow.WebDeployJob(
        deploy_id='aabbccdd00112233aabbccdd',
        status=flow.WebDeployStatus.READY,
        repo='owner/repo',
        git_provider='github',
        ref='main',
        slug='owner-repo',
        module_dir='',
    )
    job.timings_ms = {'clone': 1100, 'detect': 40, 'install': 3200, 'build': 25000, 'publish': 600}
    pub = job.to_public()
    assert 'timings' in pub
    timings = pub['timings']
    assert isinstance(timings, dict)
    for stage in ('clone', 'detect', 'install', 'build', 'publish'):
        assert stage in timings, f'missing stage: {stage}'
        assert timings[stage] >= 0, f'stage {stage} is negative: {timings[stage]}'
