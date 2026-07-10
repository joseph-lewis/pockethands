"""Unit tests for the pure install-targets manifest flow (T1, PRD §3 S1).

Exercises `scan_install_targets` against an in-memory fake `RepoTree` covering
the fixture repos the PRD names: a multi-flavour Flutter app (shorebird.yaml +
lib/main_<f>.dart cross-check), a native-Android multi-flavour app (gradle
productFlavors only), a plain website, and a mixed monorepo (web + app).
"""
from __future__ import annotations

from openhands.server.routes.install_targets_flow import (
    RepoTree,
    detect_flutter_flavours,
    detect_native_android_flavours,
    parse_android_flavours,
    parse_shorebird_flavours,
    scan_install_targets,
)


class FakeRepoTree(RepoTree):
    """In-memory RepoTree — no real filesystem, just a dict of rel-path -> text.

    A directory "exists" if any file has it as a prefix (or via an explicit
    `dirs` set for directories with no files, e.g. empty `ios/`).
    """

    def __init__(self, files: dict[str, str], dirs: set[str] | None = None) -> None:
        # Deliberately do NOT call super().__init__ — we don't want a real Path.
        self._files = files
        self._dirs = set(dirs or set())
        for rel in files:
            parts = rel.split('/')
            for i in range(1, len(parts)):
                self._dirs.add('/'.join(parts[:i]))

    def exists(self, rel: str) -> bool:
        return rel in self._files or rel in self._dirs

    def is_dir(self, rel: str) -> bool:
        return rel in self._dirs or rel == ''

    def read_text(self, rel: str):
        return self._files.get(rel)

    def list_dir(self, rel: str) -> list[str]:
        prefix = f'{rel}/' if rel else ''
        seen: set[str] = set()
        out: list[str] = []
        for path in list(self._files) + list(self._dirs):
            if not path.startswith(prefix) or path == rel:
                continue
            rest = path[len(prefix):]
            name = rest.split('/', 1)[0]
            if name and name not in seen:
                seen.add(name)
                out.append(name)
        return sorted(out)


SHOREBIRD_YAML = """
app_id: abc123
flavors:
  parent: 60ddf2a1-1111-1111-1111-111111111111
  transit: 60ddf2a1-2222-2222-2222-222222222222
  grace: 60ddf2a1-3333-3333-3333-333333333333
"""

GRADLE_WITH_FLAVOURS = """
android {
    flavorDimensions "brand"
    productFlavors {
        parent {
            applicationId "com.example.parent"
            versionName "1.0.0"
        }
        transit {
            applicationId "com.example.transit"
        }
        grace {
            applicationId "com.example.grace"
        }
        junkCopy {
            applicationId "com.example.junk"
        }
    }
}
"""

GRADLE_NO_FLAVOURS = """
android {
    defaultConfig {
        applicationId "com.example.simple"
    }
}
"""


def test_parse_shorebird_flavours_extracts_keys():
    keys = parse_shorebird_flavours(SHOREBIRD_YAML)
    assert keys == ['parent', 'transit', 'grace']


def test_parse_android_flavours_captures_application_id_and_filters_nothing():
    flavours = parse_android_flavours(GRADLE_WITH_FLAVOURS)
    by_key = {f.key: f for f in flavours}
    assert by_key['parent'].application_id == 'com.example.parent'
    assert by_key['parent'].version_name == '1.0.0'
    assert by_key['transit'].application_id == 'com.example.transit'
    assert by_key['grace'].application_id == 'com.example.grace'
    # junkCopy is a real gradle flavour key syntactically; junk-name filtering
    # happens at the Flutter cross-check layer, not in the raw gradle parser.
    assert 'junkCopy' in by_key


def test_detect_flutter_flavours_cross_checks_shorebird_against_entrypoints():
    tree = FakeRepoTree({
        'pubspec.yaml': 'name: busminder\nflutter:\n  sdk: flutter\n',
        'shorebird.yaml': SHOREBIRD_YAML,
        'android/app/build.gradle': GRADLE_WITH_FLAVOURS,
        'lib/main.dart': 'void main() {}',
        'lib/main_parent.dart': 'void main() {}',
        'lib/main_transit.dart': 'void main() {}',
        'lib/main_grace.dart': 'void main() {}',
    }, dirs={'android'})
    flavours = detect_flutter_flavours(tree, '')
    keys = sorted(f.key for f in flavours)
    assert keys == ['grace', 'parent', 'transit']
    by_key = {f.key: f for f in flavours}
    assert by_key['parent'].application_id == 'com.example.parent'
    assert by_key['parent'].entrypoint == 'lib/main_parent.dart'
    assert by_key['parent'].label == 'Parent'


def test_detect_flutter_flavours_no_shorebird_falls_back_to_gradle_union():
    tree = FakeRepoTree({
        'pubspec.yaml': 'name: app\nflutter:\n  sdk: flutter\n',
        'android/app/build.gradle': GRADLE_WITH_FLAVOURS,
        'lib/main.dart': 'void main() {}',
        'lib/main_parent.dart': 'void main() {}',
        'lib/main_transit.dart': 'void main() {}',
    }, dirs={'android'})
    flavours = detect_flutter_flavours(tree, '')
    keys = sorted(f.key for f in flavours)
    # grace/junkCopy have no matching entrypoint -> excluded from the union.
    assert keys == ['parent', 'transit']


def test_detect_flutter_flavours_no_flavours_yields_default():
    tree = FakeRepoTree({
        'pubspec.yaml': 'name: app\nflutter:\n  sdk: flutter\n',
        'android/app/build.gradle': GRADLE_NO_FLAVOURS,
        'lib/main.dart': 'void main() {}',
    }, dirs={'android'})
    flavours = detect_flutter_flavours(tree, '')
    assert len(flavours) == 1
    assert flavours[0].is_default
    assert flavours[0].key == 'default'


def test_detect_native_android_flavours():
    tree = FakeRepoTree({
        'app/build.gradle': GRADLE_WITH_FLAVOURS,
        'settings.gradle': "include ':app'\n",
    }, dirs={'app'})
    flavours = detect_native_android_flavours(tree, '')
    keys = sorted(f.key for f in flavours)
    assert 'parent' in keys and 'transit' in keys and 'grace' in keys


def test_scan_install_targets_flutter_multi_flavour():
    tree = FakeRepoTree({
        'pubspec.yaml': 'name: busminder\nflutter:\n  sdk: flutter\n',
        'shorebird.yaml': SHOREBIRD_YAML,
        'android/app/build.gradle': GRADLE_WITH_FLAVOURS,
        'lib/main.dart': 'void main() {}',
        'lib/main_parent.dart': 'void main() {}',
        'lib/main_transit.dart': 'void main() {}',
        'lib/main_grace.dart': 'void main() {}',
    }, dirs={'android'})
    targets = scan_install_targets(tree, repo='org/busminder')
    assert len(targets) == 1
    t = targets[0]
    assert t['kind'] == 'apk'
    assert t['moduleDir'] == ''
    assert t['name'] == 'busminder'
    assert len(t['flavours']) == 3
    keys = sorted(f['key'] for f in t['flavours'])
    assert keys == ['grace', 'parent', 'transit']
    assert t['iconToken'] == 'apk:'


def test_scan_install_targets_plain_website():
    tree = FakeRepoTree({
        'package.json': '{"name": "my-site"}',
        'index.html': '<html></html>',
    })
    targets = scan_install_targets(tree, repo='org/my-site')
    assert len(targets) == 1
    t = targets[0]
    assert t['kind'] == 'web'
    assert t['name'] == 'my-site'
    assert t['flavours'] == [{'key': 'default', 'label': 'Default'}]


def test_scan_install_targets_mixed_monorepo():
    tree = FakeRepoTree({
        'apps/mobile/pubspec.yaml': 'name: mobileapp\nflutter:\n  sdk: flutter\n',
        'apps/mobile/lib/main.dart': 'void main() {}',
        'apps/mobile/android/app/build.gradle': GRADLE_NO_FLAVOURS,
        'apps/web/package.json': '{"name": "webapp"}',
        'apps/web/index.html': '<html></html>',
    }, dirs={'apps/mobile/android'})
    targets = scan_install_targets(tree, repo='org/mono')
    kinds = sorted((t['kind'], t['moduleDir']) for t in targets)
    assert ('apk', 'apps/mobile') in kinds
    assert ('web', 'apps/web') in kinds


def test_scan_install_targets_no_targets_returns_empty_list():
    tree = FakeRepoTree({'README.md': '# hello'})
    targets = scan_install_targets(tree, repo='org/empty')
    assert targets == []
