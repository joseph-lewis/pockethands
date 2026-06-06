"""Unit tests for the pure APK detection flow (`apk_detect_flow.py`, T-IA4).

These exercise the §3.2 SOLID install gate — the §3.2.1 language-data cheap gate,
the §3.2.2 recursive multi-module file probe (Flutter / native Java / native
Kotlin / React Native / Capacitor / subdir app / monorepo), and the negative
cases (non-Android, pure-Dart package, Expo-managed) — WITHOUT any real network:
the provider tree / languages / file APIs are all fakes.
"""
from __future__ import annotations

import pytest

from openhands.server.routes import apk_detect_flow as detect


# --------------------------------------------------------------------------
# Fake provider client
# --------------------------------------------------------------------------


def _client(paths, *, langs=None, files=None) -> detect.ProviderClient:
    files = files or {}

    def _list_tree(repo, provider, ref):
        return list(paths)

    def _get_languages(repo, provider):
        return dict(langs or {})

    def _get_file(repo, provider, ref, path):
        return files.get(path)

    return detect.ProviderClient(
        list_tree=_list_tree, get_languages=_get_languages, get_file=_get_file
    )


def _run(client, repo='Owner/Repo', provider='github', ref='main'):
    return detect.detect_installable(repo, provider, ref, client)


# --------------------------------------------------------------------------
# §3.2.1 language cheap gate
# --------------------------------------------------------------------------


def test_language_gate_skips_obvious_non_android():
    assert detect.language_gate_skips_probe({'Python': 100.0, 'HTML': 5.0}) is True


def test_language_gate_does_not_skip_when_android_lang_present():
    assert detect.language_gate_skips_probe({'Kotlin': 12345, 'XML': 10}) is False
    assert detect.language_gate_skips_probe({'Dart': 9999}) is False


def test_language_gate_never_skips_on_empty_map():
    # An empty/unavailable map can't prove a negative — fall through to the probe.
    assert detect.language_gate_skips_probe({}) is False


def test_detect_skips_probe_for_non_android_language(monkeypatch):
    # The tree fetch must NOT be called when the language gate skips (cost check).
    called = {'tree': 0}

    def _boom(repo, provider, ref):
        called['tree'] += 1
        return []

    client = detect.ProviderClient(
        list_tree=_boom, get_languages=lambda r, p: {'Python': 100.0}
    )
    out = _run(client)
    assert out['installable'] is False
    assert out['languageGateApplied'] is True
    assert out['probed'] is False
    assert called['tree'] == 0  # deep probe was skipped
    assert 'Android-buildable' in out['reason']


# --------------------------------------------------------------------------
# §3.2.2 positive detection — each supported kind
# --------------------------------------------------------------------------


def test_detect_flutter_at_root():
    client = _client(
        ['pubspec.yaml', 'lib/main.dart', 'android/app/build.gradle'],
        langs={'Dart': 9999},
        files={'android/app/build.gradle': 'applicationId "com.demo.app"'},
    )
    out = _run(client)
    assert out['installable'] is True
    assert out['kind'] == 'flutter'
    assert out['moduleDir'] == ''
    assert out['packageId'] == 'com.demo.app'


def test_detect_flutter_in_subdir_mvrassist_shape():
    # MVRAssist/mvrassist — the app lives in a subdirectory.
    client = _client(
        [
            'README.md',
            'MVRAssist/mvrassist/pubspec.yaml',
            'MVRAssist/mvrassist/lib/main.dart',
            'MVRAssist/mvrassist/android/app/build.gradle.kts',
        ],
        langs={'Dart': 9000, 'Kotlin': 100},
        files={
            'MVRAssist/mvrassist/android/app/build.gradle.kts':
                'applicationId = "com.mvr.assist"'
        },
    )
    out = _run(client)
    assert out['installable'] is True
    assert out['kind'] == 'flutter'
    assert out['moduleDir'] == 'MVRAssist/mvrassist'
    assert out['packageId'] == 'com.mvr.assist'


def test_detect_native_kotlin_kts_dsl():
    client = _client(
        [
            'settings.gradle.kts',
            'build.gradle.kts',
            'app/build.gradle.kts',
            'app/src/main/AndroidManifest.xml',
            'app/src/main/java/com/x/MainActivity.kt',
        ],
        langs={'Kotlin': 54.0, 'Java': 1.0},
        files={
            'app/build.gradle.kts':
                'plugins { id("com.android.application") }\n'
                'android { defaultConfig { applicationId = "com.kt.app" } }'
        },
    )
    out = _run(client)
    assert out['installable'] is True
    assert out['kind'] == 'gradle'
    assert out['moduleDir'] == ''
    assert out['packageId'] == 'com.kt.app'


def test_detect_native_java_groovy_dsl():
    client = _client(
        [
            'settings.gradle',
            'app/build.gradle',
            'app/src/main/AndroidManifest.xml',
            'app/src/main/java/com/x/MainActivity.java',
        ],
        langs={'Java': 80.0},
        files={
            'app/build.gradle':
                'apply plugin: "com.android.application"\n'
                'android { defaultConfig { applicationId "com.java.app" } }'
        },
    )
    out = _run(client)
    assert out['installable'] is True
    assert out['kind'] == 'gradle'
    assert out['packageId'] == 'com.java.app'


def test_detect_react_native():
    client = _client(
        [
            'package.json',
            'index.js',
            'android/settings.gradle',
            'android/app/build.gradle',
        ],
        langs={'JavaScript': 70.0, 'Java': 20.0},
        files={
            'package.json': '{"dependencies": {"react-native": "0.73.0"}}',
            'android/app/build.gradle': 'applicationId "com.rn.app"',
        },
    )
    out = _run(client)
    assert out['installable'] is True
    assert out['kind'] == 'react-native'
    assert out['moduleDir'] == ''
    # The RN app's bundled android/ must NOT also appear as a separate native app.
    assert [c['kind'] for c in out['candidates']] == ['react-native']


def test_detect_capacitor():
    client = _client(
        [
            'capacitor.config.json',
            'package.json',
            'android/settings.gradle',
            'android/app/build.gradle',
        ],
        langs={'TypeScript': 60.0},
        files={'package.json': '{"dependencies": {"@capacitor/core": "5.0.0"}}'},
    )
    out = _run(client)
    assert out['installable'] is True
    assert out['kind'] == 'capacitor'


# --------------------------------------------------------------------------
# Monorepo — multiple candidates, picker shape
# --------------------------------------------------------------------------


def test_detect_monorepo_returns_multiple_candidates_best_first():
    client = _client(
        [
            'apps/flutterapp/pubspec.yaml',
            'apps/flutterapp/android/app/build.gradle',
            'apps/nativeapp/settings.gradle.kts',
            'apps/nativeapp/app/build.gradle.kts',
            'apps/nativeapp/app/src/main/AndroidManifest.xml',
        ],
        langs={'Dart': 5000, 'Kotlin': 4000},
        files={
            'apps/nativeapp/app/build.gradle.kts':
                'plugins { id("com.android.application") }',
        },
    )
    out = _run(client)
    assert out['installable'] is True
    kinds = sorted(c['kind'] for c in out['candidates'])
    assert kinds == ['flutter', 'gradle']
    # Flutter scores highest → it is the chosen module.
    assert out['kind'] == 'flutter'
    assert out['moduleDir'] == 'apps/flutterapp'
    assert len(out['candidates']) == 2


# --------------------------------------------------------------------------
# Negative cases (must be SOLID — err toward hiding the button)
# --------------------------------------------------------------------------


def test_detect_non_android_repo_is_false_with_reason():
    client = _client(
        ['README.md', 'main.py', 'requirements.txt'],
        langs={'Python': 100.0},
    )
    # Python-only repo is caught by the language gate.
    out = _run(client)
    assert out['installable'] is False
    assert out['reason']


def test_detect_pure_dart_package_no_android_is_false():
    client = _client(
        ['pubspec.yaml', 'lib/my_package.dart'],
        langs={'Dart': 9999},
    )
    out = _run(client)
    assert out['installable'] is False
    assert out['probed'] is True
    assert 'android/' in out['reason']


def test_detect_expo_managed_no_android_is_false():
    client = _client(
        ['package.json', 'App.js', 'app.json'],
        langs={'JavaScript': 90.0},
        files={
            'package.json':
                '{"dependencies": {"expo": "50.0.0", "react-native": "0.73.0"}}'
        },
    )
    out = _run(client)
    assert out['installable'] is False
    assert 'Expo' in out['reason']


def test_detect_generic_gradle_lib_without_android_is_false():
    # A pure Java/Gradle library (no Android application plugin, no manifest).
    client = _client(
        ['settings.gradle', 'build.gradle', 'src/main/java/com/x/Lib.java'],
        langs={'Java': 100.0},
        files={'build.gradle': 'plugins { id "java-library" }'},
    )
    out = _run(client)
    assert out['installable'] is False


# --------------------------------------------------------------------------
# Probe robustness
# --------------------------------------------------------------------------


def test_probe_tree_failure_raises_infra_error():
    def _boom(repo, provider, ref):
        raise RuntimeError('provider 502')

    client = detect.ProviderClient(list_tree=_boom, get_languages=lambda r, p: {})
    with pytest.raises(detect.BuildError) as ei:
        _run(client)
    assert ei.value.reason == 'probe_failed'
    assert ei.value.classified is None  # infra, not a user-repo error


def test_invalid_repo_rejected():
    client = _client([])
    with pytest.raises(detect.BuildError):
        detect.detect_installable('noslash', 'github', 'main', client)


def test_invalid_provider_rejected():
    client = _client([])
    with pytest.raises(detect.BuildError):
        detect.detect_installable('Owner/Repo', 'bitbucket', 'main', client)


def test_cache_key_is_stable_and_distinct():
    k1 = detect.detect_cache_key('Owner/Repo', 'github', 'main')
    k2 = detect.detect_cache_key('Owner/Repo', 'GitHub', 'main')  # provider lower
    k3 = detect.detect_cache_key('Owner/Repo', 'github', 'dev')
    assert k1 == k2
    assert k1 != k3


def test_depth_cap_drops_deep_paths():
    # A flutter signature buried beyond the depth cap is not detected.
    deep = '/'.join(['d'] * 10)
    client = _client(
        [f'{deep}/pubspec.yaml', f'{deep}/android/app/build.gradle'],
        langs={'Dart': 100},
    )
    out = detect.detect_installable('Owner/Repo', 'github', 'main', client, max_depth=3)
    assert out['installable'] is False
