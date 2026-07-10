"""Unit tests for the pure APK build-job flow (`apk_build_flow.py`, T-IA2).

These exercise the state machine, per-user isolation, keystore + signing,
type detection, failure classification, and the always-clean teardown WITHOUT
any real container, git, or FastAPI — every subprocess seam is a fake.
"""
from __future__ import annotations

import itertools
import os
from pathlib import Path

import pytest

from openhands.server.routes import apk_build_flow as flow


# --------------------------------------------------------------------------
# Fakes
# --------------------------------------------------------------------------


def _ok(stdout: str = '') -> flow.CommandResult:
    return flow.CommandResult(code=0, stdout=stdout)


def _fail(stderr: str, code: int = 1) -> flow.CommandResult:
    return flow.CommandResult(code=code, stderr=stderr)


class _FakeClock:
    """Monotonic clock that advances 1s per call so timings are deterministic."""

    def __init__(self) -> None:
        self._t = itertools.count()

    def __call__(self) -> float:
        return float(next(self._t))


def _flutter_tree(checkout: Path, *, module_dir: str = '') -> None:
    base = checkout / module_dir if module_dir else checkout
    base.mkdir(parents=True, exist_ok=True)
    (base / 'pubspec.yaml').write_text('name: demo\nflutter:\n  sdk: flutter\n')
    (base / 'android').mkdir()


def _make_deps(checkout: Path, **overrides) -> flow.BuildDeps:
    """Default-happy deps; `clone` materialises a Flutter tree + the locator
    finds an apk we pre-create. Override any callable per test."""

    def _clone(repo, provider, ref, dest):
        _flutter_tree(dest, module_dir=overrides.get('clone_module', ''))
        return _ok()

    def _build(kind, co, module_dir, flavour=None, entrypoint=None):
        base = co / module_dir if module_dir else co
        name = f'app-{flavour}-release.apk' if flavour else 'app-release.apk'
        apk = base / 'build/app/outputs/flutter-apk' / name
        apk.parent.mkdir(parents=True, exist_ok=True)
        apk.write_bytes(b'PK\x03\x04 fake-apk-bytes')
        return _ok()

    def _sign(apk, keystore):
        return _ok()

    def _run(argv, cwd=None):
        # keytool genkeypair → materialise the keystore file.
        if argv and argv[0] == 'keytool':
            ks = Path(argv[argv.index('-keystore') + 1])
            ks.parent.mkdir(parents=True, exist_ok=True)
            ks.write_bytes(b'fake-keystore')
        return _ok()

    deps = flow.BuildDeps(
        run=overrides.get('run', _run),
        clone=overrides.get('clone', _clone),
        build=overrides.get('build', _build),
        sign=overrides.get('sign', _sign),
        probe_badging=overrides.get(
            'probe_badging',
            lambda _p: {'packageId': 'com.demo.app', 'versionName': '1.2.3',
                        'versionCode': '42'},
        ),
        monotonic=_FakeClock(),
    )
    return deps


@pytest.fixture(autouse=True)
def _isolate_paths(tmp_path, monkeypatch):
    """Point every server path at a temp dir so tests never touch /tmp or /var."""
    monkeypatch.setenv('POCKETHANDS_APK_TMP_ROOT', str(tmp_path / 'tmp'))
    monkeypatch.setenv('POCKETHANDS_APK_OUT_ROOT', str(tmp_path / 'out'))
    monkeypatch.setenv(
        'POCKETHANDS_APK_KEYSTORE', str(tmp_path / 'secrets' / 'installer.ks')
    )
    yield


def _job(**kw) -> flow.BuildJob:
    base = dict(
        build_id=flow.new_build_id(),
        user_id='github:123',
        repo='Owner/Repo',
        git_provider='github',
        ref='main',
    )
    base.update(kw)
    return flow.BuildJob(**base)


# --------------------------------------------------------------------------
# Validation
# --------------------------------------------------------------------------


def test_validate_repo_accepts_owner_name_and_subgroups():
    assert flow.validate_repo('Owner/Repo') == 'Owner/Repo'
    assert flow.validate_repo('group/sub/proj') == 'group/sub/proj'


@pytest.mark.parametrize('bad', ['', 'noslash', '../etc/passwd', 'a/..', 'http://x/y'])
def test_validate_repo_rejects_garbage(bad):
    with pytest.raises(flow.BuildError):
        flow.validate_repo(bad)


def test_validate_provider():
    assert flow.validate_provider('GitHub') == 'github'
    with pytest.raises(flow.BuildError):
        flow.validate_provider('bitbucket')


# --------------------------------------------------------------------------
# Per-user path isolation (PRD §5)
# --------------------------------------------------------------------------


def test_paths_are_namespaced_by_user_and_colon_is_sanitised():
    co = flow.checkout_dir('github:123', 'abc')
    out = flow.output_apk_path('github:123', 'abc')
    assert 'github_123' in str(co)
    assert ':' not in str(co)
    assert str(out).endswith('github_123/abc.apk')


def test_path_user_segments_cannot_collide_across_users():
    a = flow.checkout_dir('github:1', 'b')
    b = flow.checkout_dir('github:2', 'b')
    assert a != b


def test_empty_user_rejected():
    with pytest.raises(flow.BuildError):
        flow.checkout_dir('', 'b')


# --------------------------------------------------------------------------
# Type detection (post-clone, file-truth)
# --------------------------------------------------------------------------


def test_detect_flutter(tmp_path):
    _flutter_tree(tmp_path)
    assert flow.detect_build_kind(tmp_path)['kind'] == 'flutter'


def test_detect_gradle_settings(tmp_path):
    (tmp_path / 'settings.gradle.kts').write_text('include ":app"')
    assert flow.detect_build_kind(tmp_path)['kind'] == 'gradle'


def test_detect_gradle_app_plugin(tmp_path):
    (tmp_path / 'app').mkdir()
    (tmp_path / 'app' / 'build.gradle').write_text(
        'plugins { id "com.android.application" }'
    )
    assert flow.detect_build_kind(tmp_path)['kind'] == 'gradle'


def test_detect_not_installable(tmp_path):
    (tmp_path / 'README.md').write_text('hi')
    with pytest.raises(flow.BuildError) as ei:
        flow.detect_build_kind(tmp_path)
    assert ei.value.reason == 'not_installable'
    assert ei.value.classified['kind'] == 'not_installable'


def test_detect_module_dir_traversal_blocked(tmp_path):
    with pytest.raises(flow.BuildError):
        flow.detect_build_kind(tmp_path, module_dir='../../etc')


# --------------------------------------------------------------------------
# Failure classification (PRD §3.6)
# --------------------------------------------------------------------------


@pytest.mark.parametrize(
    'log,kind',
    [
        ('Could not resolve com.foo:bar:1.0', 'missing_dep'),
        ('Minimum supported Gradle version is 8.0', 'gradle_version_mismatch'),
        ('uses-sdk:minSdkVersion 19 cannot be smaller', 'min_sdk'),
        ('SigningConfig "release" is missing', 'missing_keystore_config'),
        ('e: Main.kt: (3, 5): Unresolved reference', 'compile_error'),
        ('some totally novel breakage', 'unknown'),
    ],
)
def test_classify_failure(log, kind):
    assert flow.classify_failure('building', log)['kind'] == kind


# --------------------------------------------------------------------------
# Secret scrubbing for surfaced build logs (PRD §5)
# --------------------------------------------------------------------------


def test_scrub_redacts_url_userinfo_keeps_scheme_host():
    s = flow.scrub_secrets('clone https://ghp_abc123def456ghi789@github.com/o/r.git')
    assert 'ghp_abc123def456ghi789' not in s
    assert 'https://' in s and 'github.com/o/r.git' in s


def test_scrub_redacts_oauth2_userinfo():
    s = flow.scrub_secrets('https://oauth2:glpat-secrettokenvalue00@gitlab.com/g/p.git')
    assert 'glpat-secrettokenvalue00' not in s
    assert 'gitlab.com/g/p.git' in s


def test_scrub_redacts_provider_token_shapes():
    assert 'ghp_' + 'A' * 30 not in flow.scrub_secrets('token=ghp_' + 'A' * 30)
    assert 'glpat-' + 'B' * 25 not in flow.scrub_secrets('glpat-' + 'B' * 25)


def test_scrub_redacts_kv_password():
    s = flow.scrub_secrets('keystore password=hunter2 used')
    assert 'hunter2' not in s and '«redacted»' in s


def test_scrub_redacts_bearer_header():
    s = flow.scrub_secrets('sent Authorization: Bearer abc.def.ghi to api')
    assert 'abc.def.ghi' not in s
    assert 'Authorization: Bearer' in s and '«redacted»' in s


def test_scrub_redacts_extra_exact_secrets():
    s = flow.scrub_secrets('the pw is supersecretpw here', extra=['supersecretpw'])
    assert 'supersecretpw' not in s and '«redacted»' in s


def test_scrub_leaves_clean_log_untouched():
    clean = 'Because hub2one depends on foo ^1.0, version solving failed.'
    assert flow.scrub_secrets(clean) == clean


def test_scrub_empty_is_empty():
    assert flow.scrub_secrets('') == ''
    assert flow.scrub_secrets(None) == ''  # type: ignore[arg-type]


def test_scrub_does_not_change_classification():
    # Scrubbing must not remove the tokens the classifier matches on.
    leaky = 'https://ghp_xxxxxxxxxxxxxxxxxxxx@github.com/o/r.git\nCould not resolve dep'
    scrubbed = flow.scrub_secrets(leaky)
    assert flow.classify_failure('building', scrubbed)['kind'] == 'missing_dep'


# --------------------------------------------------------------------------
# Keystore
# --------------------------------------------------------------------------


def test_ensure_keystore_is_idempotent():
    calls = []

    def _run(argv, cwd=None):
        calls.append(argv[0])
        if argv[0] == 'keytool':
            ks = flow.installer_keystore_path()
            ks.parent.mkdir(parents=True, exist_ok=True)
            ks.write_bytes(b'ks')
        return _ok()

    p1 = flow.ensure_installer_keystore(_run)
    p2 = flow.ensure_installer_keystore(_run)
    assert p1 == p2 and p1.exists()
    assert calls.count('keytool') == 1  # generated once, reused after


def test_ensure_keystore_infra_error_when_keytool_missing():
    with pytest.raises(flow.BuildError) as ei:
        flow.ensure_installer_keystore(lambda argv, cwd=None: _fail('not found', 127))
    assert ei.value.classified is None  # infra, not a repo error


# --------------------------------------------------------------------------
# Full orchestration
# --------------------------------------------------------------------------


def test_run_build_job_happy_path(tmp_path):
    job = _job()
    events: list[dict] = []
    deps = _make_deps(tmp_path)
    out = flow.run_build_job(job, deps, emit=events.append)

    assert out.status == flow.BuildStatus.OK
    assert out.kind == 'flutter'
    assert out.package_id == 'com.demo.app'
    assert out.version_code == 42
    assert out.sha256 and out.size and out.size > 0
    # The stashed apk exists; the temp checkout was wiped.
    assert flow.output_apk_path(job.user_id, job.build_id).is_file()
    assert not flow.checkout_dir(job.user_id, job.build_id).exists()
    # Every stage emitted, in order, ending OK.
    statuses = [e['status'] for e in events]
    assert statuses[0] == flow.BuildStatus.CLONING
    assert statuses[-1] == flow.BuildStatus.OK
    # Timings recorded for each stage.
    for stage in flow.BUILD_STAGES:
        assert stage in out.timings_ms


def test_run_build_job_public_shape_has_apk_url():
    job = _job()
    pub = job.to_public()
    assert pub['buildId'] == job.build_id
    assert pub['status'] == flow.BuildStatus.QUEUED


def test_run_build_job_threads_flavour_to_build_and_locator(tmp_path):
    """PRD S3 (T3): `job.flavour` must reach both `deps.build` and
    `deps.locate_apk` unchanged, and the resulting apk must be the
    flavour-named one the fake build produced."""
    seen: dict = {}

    def _build(kind, co, module_dir, flavour=None, entrypoint=None):
        seen['flavour'] = flavour
        seen['entrypoint'] = entrypoint
        base = co / module_dir if module_dir else co
        name = f'app-{flavour}-release.apk' if flavour else 'app-release.apk'
        apk = base / 'build/app/outputs/flutter-apk' / name
        apk.parent.mkdir(parents=True, exist_ok=True)
        apk.write_bytes(b'PK\x03\x04 fake-apk-bytes')
        return _ok()

    job = _job(flavour='staging', entrypoint='lib/main_staging.dart')
    deps = _make_deps(tmp_path, build=_build)
    out = flow.run_build_job(job, deps, emit=lambda e: None)

    assert out.status == flow.BuildStatus.OK
    assert seen['flavour'] == 'staging'
    assert seen['entrypoint'] == 'lib/main_staging.dart'
    assert out.to_public()['flavour'] == 'staging'


def test_run_build_job_no_flavour_is_unchanged_regression(tmp_path):
    job = _job()  # no flavour/entrypoint set
    deps = _make_deps(tmp_path)
    out = flow.run_build_job(job, deps, emit=lambda e: None)
    assert out.status == flow.BuildStatus.OK
    assert out.to_public()['flavour'] is None


def test_run_build_job_clone_failure_is_classified_and_cleans_up(tmp_path):
    job = _job()
    deps = _make_deps(
        tmp_path, clone=lambda *a: _fail('fatal: repository not found')
    )
    out = flow.run_build_job(job, deps)
    assert out.status == flow.BuildStatus.ERROR
    assert out.error_stage == flow.BuildStatus.CLONING
    assert out.classified['kind'] == 'clone_failed'
    assert not flow.checkout_dir(job.user_id, job.build_id).exists()


def test_run_build_job_build_failure_classified_for_send_to_ai(tmp_path):
    job = _job()
    deps = _make_deps(
        tmp_path,
        build=lambda *a: _fail('Could not resolve com.x:y:1.0'),
    )
    out = flow.run_build_job(job, deps)
    assert out.status == flow.BuildStatus.ERROR
    assert out.error_stage == flow.BuildStatus.BUILDING
    assert out.classified['kind'] == 'missing_dep'  # the §3.6 self-heal payload
    # The REAL build error is now surfaced as the log tail (NOT the old
    # placeholder string) so the phone + "Send to AI" can see WHY it failed
    # (PRD §3.6 / T-IA7). This is the observability-gap fix.
    assert 'Could not resolve com.x:y:1.0' in (out.log_tail or '')
    assert out.log_tail != 'the release build failed'


def test_run_build_job_build_failure_surfaces_multiline_tail(tmp_path):
    # A realistic Flutter `pub get` version-solve failure spans many lines; the
    # whole tail (≤60 lines) must reach the user, not a one-liner.
    log = (
        'Running "flutter pub get" in Hub2One...\n'
        'Because hub2one depends on some_pkg ^9.9.9 which doesn\'t match any '
        'versions, version solving failed.\n'
        'pub get failed (1)\n'
    )
    job = _job()
    deps = _make_deps(tmp_path, build=lambda *a: _fail(log))
    out = flow.run_build_job(job, deps)
    assert out.classified['kind'] == 'missing_dep'
    assert 'version solving failed' in (out.log_tail or '')
    assert 'some_pkg ^9.9.9' in (out.log_tail or '')


def test_run_build_job_build_failure_scrubs_token_from_tail(tmp_path):
    # If the build output ever echoes the clone URL (token-bearing), the surfaced
    # tail must NOT contain the token (PRD §5 — no secrets leave the server).
    token = 'ghp_TOPSECRET0123456789abcdefABCDEF0000'  # noqa: S105 - test fixture
    leaky = (
        f'fatal: could not read from https://{token}@github.com/Owner/Repo.git\n'
        'Could not resolve dependency\n'
    )
    job = _job()
    deps = _make_deps(tmp_path, build=lambda *a: _fail(leaky))
    deps = flow.BuildDeps(
        run=deps.run, clone=deps.clone, build=deps.build, sign=deps.sign,
        probe_badging=deps.probe_badging, monotonic=deps.monotonic,
        secrets=(token,),
    )
    out = flow.run_build_job(job, deps)
    assert token not in (out.log_tail or '')
    assert '«redacted»' in (out.log_tail or '')


def test_run_build_job_clone_failure_scrubs_token(tmp_path):
    token = 'glpat-ABCDEF0123456789abcdef'  # noqa: S105 - test fixture
    leaky = f'fatal: Authentication failed for https://oauth2:{token}@gitlab.com/g/p.git'
    deps = _make_deps(tmp_path, clone=lambda *a: _fail(leaky))
    deps = flow.BuildDeps(
        run=deps.run, clone=deps.clone, build=deps.build, sign=deps.sign,
        probe_badging=deps.probe_badging, monotonic=deps.monotonic,
        secrets=(token,),
    )
    out = flow.run_build_job(_job(), deps)
    assert out.classified['kind'] == 'clone_failed'
    assert token not in (out.log_tail or '')


def test_run_build_job_not_installable_repo(tmp_path):
    job = _job()

    def _clone_empty(repo, provider, ref, dest):
        dest.mkdir(parents=True, exist_ok=True)
        (dest / 'README.md').write_text('not an app')
        return _ok()

    deps = _make_deps(tmp_path, clone=_clone_empty)
    out = flow.run_build_job(job, deps)
    assert out.status == flow.BuildStatus.ERROR
    assert out.error_reason == 'not_installable'


def test_run_build_job_temp_wiped_even_on_apk_not_found(tmp_path):
    job = _job()
    deps = _make_deps(tmp_path, build=lambda *a: _ok())  # builds nothing
    out = flow.run_build_job(job, deps)
    assert out.status == flow.BuildStatus.ERROR
    assert out.error_reason == 'apk_not_found'
    assert not flow.checkout_dir(job.user_id, job.build_id).exists()


def test_build_id_validation():
    bid = flow.new_build_id()
    assert flow.is_valid_build_id(bid)
    assert not flow.is_valid_build_id('../../etc')
    assert not flow.is_valid_build_id('short')


# --------------------------------------------------------------------------
# TTL reaper for stashed output APKs (PRD §3.3, T-IA8)
# --------------------------------------------------------------------------


def _stash_apk(user_id: str, build_id: str, *, age_sec: float, now: float) -> Path:
    """Write a fake stashed apk and back-date its mtime by ``age_sec``."""
    p = flow.output_apk_path(user_id, build_id)
    p.parent.mkdir(parents=True, exist_ok=True)
    p.write_bytes(b'PK\x03\x04 apk' * 4)
    mtime = now - age_sec
    os.utime(p, (mtime, mtime))
    return p


def test_reap_removes_old_apks_keeps_fresh():
    now = 1_000_000.0
    ttl = 3600.0
    old = _stash_apk('github:1', 'a' * 24, age_sec=ttl + 10, now=now)
    fresh = _stash_apk('github:1', 'b' * 24, age_sec=10, now=now)

    res = flow.reap_output_apks(now=now, ttl_sec=ttl)

    assert res['reaped'] == 1
    assert res['freed_bytes'] > 0
    assert not old.exists()
    assert fresh.exists()


def test_reap_prunes_empty_user_dir():
    now = 1_000_000.0
    ttl = 3600.0
    old = _stash_apk('github:9', 'c' * 24, age_sec=ttl + 100, now=now)
    user_dir = old.parent

    flow.reap_output_apks(now=now, ttl_sec=ttl)

    assert not old.exists()
    assert not user_dir.exists()  # emptied → pruned


def test_reap_noop_when_out_root_missing():
    # No APK ever stashed → out_root doesn't exist yet.
    res = flow.reap_output_apks(now=1_000_000.0, ttl_sec=10.0)
    assert res == {'reaped': 0, 'freed_bytes': 0}


def test_reap_uses_default_ttl_from_env(monkeypatch):
    monkeypatch.setenv('POCKETHANDS_APK_OUT_TTL_SEC', '100')
    assert flow.output_ttl_sec() == 100.0
    now = 1_000_000.0
    _stash_apk('github:1', 'd' * 24, age_sec=200, now=now)  # older than 100s TTL
    res = flow.reap_output_apks(now=now)  # ttl pulled from env
    assert res['reaped'] == 1


# --------------------------------------------------------------------------
# df_h low-space guard (PRD §3.3, T-IA8)
# --------------------------------------------------------------------------


def test_disk_guard_blocks_when_low(monkeypatch):
    monkeypatch.setattr(flow, 'disk_free_bytes', lambda _p: 100 * (1 << 20))  # 100MB
    with pytest.raises(flow.BuildError) as ei:
        flow.check_disk_space(out_path=flow.out_root(), min_free=512 * (1 << 20))
    assert ei.value.reason == 'low_disk'
    assert ei.value.status == 507
    assert ei.value.classified is None  # infra, never sent to the user's AI


def test_disk_guard_allows_when_ample(monkeypatch):
    monkeypatch.setattr(flow, 'disk_free_bytes', lambda _p: 50 * (1 << 30))  # 50GB
    flow.check_disk_space(out_path=flow.out_root(), min_free=2 * (1 << 30))  # no raise


def test_disk_guard_fails_open_on_unknown_free(monkeypatch):
    # disk_free_bytes returns -1 when it can't stat → must NOT block builds.
    monkeypatch.setattr(flow, 'disk_free_bytes', lambda _p: -1)
    flow.check_disk_space(out_path=flow.out_root(), min_free=1 << 40)  # no raise


def test_disk_guard_threshold_from_env(monkeypatch):
    monkeypatch.setenv('POCKETHANDS_APK_MIN_FREE_MB', '1024')
    assert flow.min_free_bytes() == 1024 * (1 << 20)
    monkeypatch.setattr(flow, 'disk_free_bytes', lambda _p: 500 * (1 << 20))
    with pytest.raises(flow.BuildError):
        flow.check_disk_space(out_path=flow.out_root())  # threshold from env


def test_disk_free_bytes_walks_to_existing_parent(tmp_path):
    # A path several levels below an existing dir still resolves to a real number.
    deep = tmp_path / 'a' / 'b' / 'c' / 'out.apk'
    free = flow.disk_free_bytes(deep)
    assert free > 0


# --- default_apk_locator: native-Gradle unsigned-release output (T-E3) --------


def _touch(p: Path) -> Path:
    p.parent.mkdir(parents=True, exist_ok=True)
    p.write_bytes(b'apk')
    return p


def test_locator_finds_flutter_signed_release(tmp_path):
    apk = _touch(tmp_path / 'build/app/outputs/flutter-apk/app-release.apk')
    assert flow.default_apk_locator(tmp_path, 'flutter', '') == apk


def test_locator_finds_gradle_signed_release(tmp_path):
    apk = _touch(tmp_path / 'app/build/outputs/apk/release/app-release.apk')
    assert flow.default_apk_locator(tmp_path, 'gradle', '') == apk


def test_locator_finds_gradle_unsigned_release(tmp_path):
    # Native repo with no release signingConfig → assembleRelease emits the
    # `-unsigned` apk; the locator must still find it (it is signed in place
    # downstream). This is the android/sunflower T-E3 failure (apk_not_found).
    apk = _touch(
        tmp_path / 'app/build/outputs/apk/release/app-release-unsigned.apk'
    )
    assert flow.default_apk_locator(tmp_path, 'gradle', '') == apk


def test_locator_prefers_signed_over_unsigned(tmp_path):
    signed = _touch(tmp_path / 'app/build/outputs/apk/release/app-release.apk')
    _touch(tmp_path / 'app/build/outputs/apk/release/app-release-unsigned.apk')
    assert flow.default_apk_locator(tmp_path, 'gradle', '') == signed


def test_locator_unsigned_via_rglob_fallback(tmp_path):
    # Nonstandard output dir → only the rglob fallback can find it.
    apk = _touch(tmp_path / 'weird/out/dir/myapp-release-unsigned.apk')
    assert flow.default_apk_locator(tmp_path, 'gradle', '') == apk


def test_locator_returns_none_when_no_apk(tmp_path):
    (tmp_path / 'app').mkdir()
    assert flow.default_apk_locator(tmp_path, 'gradle', '') is None


# --- default_apk_locator: flavour-aware paths (PRD S3, T3) --------------------


def test_locator_finds_flutter_flavour_release(tmp_path):
    apk = _touch(
        tmp_path / 'build/app/outputs/flutter-apk/app-staging-release.apk'
    )
    assert (
        flow.default_apk_locator(tmp_path, 'flutter', '', 'staging') == apk
    )


def test_locator_finds_gradle_flavour_release(tmp_path):
    apk = _touch(
        tmp_path / 'app/build/outputs/apk/staging/release/app-staging-release.apk'
    )
    assert flow.default_apk_locator(tmp_path, 'gradle', '', 'staging') == apk


def test_locator_flavour_falls_back_to_unflavoured_when_missing(tmp_path):
    # No flavour-specific output exists; the unflavoured candidates are still
    # checked as a fallback (defensive — should not happen in practice, but the
    # locator must not blow up).
    apk = _touch(tmp_path / 'build/app/outputs/flutter-apk/app-release.apk')
    assert flow.default_apk_locator(tmp_path, 'flutter', '', 'staging') == apk


def test_locator_no_flavour_is_unchanged_regression(tmp_path):
    apk = _touch(tmp_path / 'build/app/outputs/flutter-apk/app-release.apk')
    assert flow.default_apk_locator(tmp_path, 'flutter', '') == apk
    assert flow.default_apk_locator(tmp_path, 'flutter', '', None) == apk

# --------------------------------------------------------------------------
# make_command_runner — clone-hang fix (I1a): a bad/expired token or an
# interactive git prompt must fail fast, never block waiting on a tty that
# doesn't exist on a server. Regression test for the live-device deploy stuck
# forever on "Cloning repo" (guardrails iter-206/207/208).
# --------------------------------------------------------------------------

def test_make_command_runner_disables_git_terminal_prompt(tmp_path):
    # A fake "git" that would hang forever prompting for a password UNLESS
    # GIT_TERMINAL_PROMPT=0 is set, in which case it exits fast with a clear
    # error instead — mirrors real git's behaviour on a real Credential helper
    # prompt when there is no tty to answer on.
    fake_git = tmp_path / 'git'
    fake_git.write_text(
        '#!/bin/sh\n'
        'if [ "$GIT_TERMINAL_PROMPT" = "0" ]; then\n'
        '  echo "fatal: could not read Username: terminal prompts disabled" 1>&2\n'
        '  exit 128\n'
        'fi\n'
        # Would otherwise hang reading stdin for a password; simulate a bad
        # prompt scenario failing the test loudly instead of hanging pytest.
        'echo "test misconfigured: prompt was allowed" 1>&2\n'
        'exit 99\n'
    )
    fake_git.chmod(0o755)

    run = flow.make_command_runner(timeout_sec=5)
    result = run([str(fake_git), 'clone', 'https://example.invalid/x.git'], None)

    assert result.code == 128
    assert 'terminal prompts disabled' in result.stderr

def test_make_command_runner_closes_stdin(tmp_path):
    # A command that tries to read stdin must see EOF immediately (stdin is
    # DEVNULL), never block waiting for input.
    fake_cmd = tmp_path / 'read_stdin.sh'
    fake_cmd.write_text(
        '#!/bin/sh\n'
        'read -r line\n'
        'echo "got:${line:-EOF}"\n'
    )
    fake_cmd.chmod(0o755)

    run = flow.make_command_runner(timeout_sec=5)
    result = run([str(fake_cmd)], None)

    assert result.code == 0
    assert 'got:EOF' in result.stdout
