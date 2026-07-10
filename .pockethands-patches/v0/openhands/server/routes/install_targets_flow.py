"""Pure install-target manifest flow for `GET /api/v1/install/targets` (PRD §3 S1).

The engine behind the GoCode **Install Hub** (the TestFlight-style install list):
scan an already-cloned (or shallow-cloned) repo checkout and return the list of
installable targets — **websites AND apps**, and for apps **every flavour/variant
as its own entry** — so the Flutter Hub can render one row per flavour.

This module holds ZERO web-framework imports so it is unit-testable on any host
(the Mac dev box has no FastAPI), mirroring how `apk_detect_flow.py` /
`web_detect_flow.py` / `apk_build_flow.py` hold the logic their `routes/*.py`
siblings expose. The FastAPI surface (the endpoint, the shallow-clone, the
per-(repo,ref) cache) lives in the router that imports everything here.

The manifest contract the Install Hub reads (PRD §3 S1)::

    [
      {
        "kind": "web" | "apk",
        "moduleDir": "<posix dir, '' for repo root>",
        "name": "<display name>",
        "description": "<optional one-liner / module dir>",
        "flavours": [
          {"key": "parent", "label": "Parent",
           "applicationId": "com.example.parent",   # apk only, optional
           "entrypoint": "lib/main_parent.dart"}     # flutter only, optional
        ],
        "iconToken": "<opaque token the icon endpoint (S2) resolves>"
      },
      ...
    ]

Flavour detection ports the Fastlane strategy (`Fastlane/backend/src/flavours.ts`,
PRD §3.5), decided with the user:

* **Flutter**: source of truth is `shorebird.yaml`'s ``flavors:`` map (exactly what
  the project's ``ReleaseUpdate.sh`` parses), CROSS-CHECKED against
  ``lib/main_<flavour>.dart`` existence so junk schemes are filtered out. With no
  ``shorebird.yaml`` we fall back to the union of Android ``productFlavors`` and
  ``lib/main_<f>.dart`` files. A Flutter app with no flavours yields a single
  implicit "default" variant.
* **Native Android**: ``productFlavors`` brace-walked out of
  ``android/app/build.gradle`` (or an app ``build.gradle`` at root for a native
  project), each flavour's ``applicationId`` captured when present.

Websites are detected from a local checkout too: a directory holding a
``package.json``, a ``*.csproj``, or a bare ``index.html`` is a web target.
"""
from __future__ import annotations

import json
import logging
import re
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any, Optional

logger = logging.getLogger(__name__)


# --------------------------------------------------------------------------
# Filesystem seam
# --------------------------------------------------------------------------
#
# The scan reads the checkout via a tiny filesystem abstraction so tests can use
# an in-memory tree (no real files). The default implementation is a thin wrapper
# over a real `pathlib.Path` root, used by the router against the clone.


class RepoTree:
    """Read-only view of an already-cloned repo checkout.

    Only the handful of operations the scan needs are exposed; a fake with the
    same shape backs the unit tests so no real files are required.
    """

    def __init__(self, root: Path) -> None:
        self._root = Path(root).resolve()

    def _resolve(self, rel: str) -> Path:
        p = (self._root / rel).resolve() if rel else self._root
        # Guard against a path escaping the checkout (defensive; inputs are
        # derived internally, but never trust a relative path blindly).
        if not str(p).startswith(str(self._root)):
            raise ValueError(f'path escapes the checkout: {rel!r}')
        return p

    def exists(self, rel: str) -> bool:
        try:
            return self._resolve(rel).exists()
        except ValueError:
            return False

    def is_dir(self, rel: str) -> bool:
        try:
            return self._resolve(rel).is_dir()
        except ValueError:
            return False

    def read_text(self, rel: str) -> Optional[str]:
        try:
            p = self._resolve(rel)
        except ValueError:
            return None
        if not p.is_file():
            return None
        try:
            return p.read_text(encoding='utf-8', errors='replace')[:200_000]
        except OSError:
            return None

    def list_dir(self, rel: str) -> list[str]:
        try:
            p = self._resolve(rel)
        except ValueError:
            return []
        if not p.is_dir():
            return []
        try:
            return sorted(child.name for child in p.iterdir())
        except OSError:
            return []

    def read_bytes(self, rel: str, max_bytes: Optional[int] = None) -> Optional[bytes]:
        """Raw bytes of a file, or ``None`` if it doesn't exist / isn't a file.

        Used by `install_icon_flow.py` (S2) for binary asset reads (PNG icon
        headers) where `read_text`'s UTF-8-with-replacement decoding would
        corrupt the bytes. ``max_bytes`` caps how much is read (e.g. just the
        24-byte PNG IHDR header); ``None`` reads the whole file.
        """
        try:
            p = self._resolve(rel)
        except ValueError:
            return None
        if not p.is_file():
            return None
        try:
            with p.open('rb') as f:
                return f.read(max_bytes) if max_bytes is not None else f.read()
        except OSError:
            return None


# --------------------------------------------------------------------------
# Small shared helpers (ported from Fastlane/backend/src/flavours.ts).
# --------------------------------------------------------------------------


def flavour_label(key: str) -> str:
    """Title-case a flavour key for display (`transit` -> `Transit`)."""
    parts = [p for p in re.split(r'[\s_-]+', key) if p]
    return ' '.join(p[:1].upper() + p[1:] for p in parts)


def _is_junk_name(name: str) -> bool:
    n = name.strip().lower()
    if not n:
        return True
    if ' copy' in n or n.endswith('copy'):
        return True
    if n == 'runner':
        return True
    return False


def parse_shorebird_flavours(yaml_text: str) -> list[str]:
    """Parse a `shorebird.yaml` body's `flavors:` block into flavour keys.

    The block looks like::

        flavors:
          transit: 60ddf2a1-...
          parent: 8af4693d-...

    We only need the keys. Returns ``[]`` when there is no ``flavors:`` block.
    """
    lines = re.split(r'\r?\n', yaml_text)
    out: list[str] = []
    in_flavors = False
    flavors_indent = 0
    for line in lines:
        if not line.strip() or line.lstrip().startswith('#'):
            continue
        indent = len(line) - len(line.lstrip())
        if not in_flavors:
            if re.match(r'^\s*flavors\s*:', line):
                in_flavors = True
                flavors_indent = indent
            continue
        if indent <= flavors_indent:
            in_flavors = False
            continue
        m = re.match(r'^\s*([A-Za-z0-9_.-]+)\s*:', line)
        if m:
            out.append(m.group(1))
    return out


@dataclass
class AndroidFlavour:
    key: str
    application_id: Optional[str] = None
    version_name: Optional[str] = None
    version_code: Optional[str] = None


def _walk_braces(text: str, open_at: int) -> int:
    """Return the index just past the `}` matching the `{` at ``open_at``."""
    depth = 1
    i = open_at + 1
    while i < len(text) and depth > 0:
        ch = text[i]
        if ch == '{':
            depth += 1
        elif ch == '}':
            depth -= 1
        i += 1
    return i


def parse_android_flavours(gradle_text: str) -> list[AndroidFlavour]:
    """Parse Android `productFlavors` from a `build.gradle` body.

    Captures each flavour's name plus its ``applicationId`` / ``versionName`` /
    ``versionCode`` when present. Best-effort regex/brace-walk (we are not
    running Gradle) — tolerant of Groovy and minor `.kts` formatting.
    """
    out: list[AndroidFlavour] = []
    for bm in re.finditer(r'productFlavors\s*\{', gradle_text):
        open_at = bm.end() - 1
        end = _walk_braces(gradle_text, open_at)
        body = gradle_text[bm.end():end - 1]
        for fm in re.finditer(r'([A-Za-z0-9_]+)\s*\{', body):
            key = fm.group(1)
            if key == 'productFlavors':
                continue
            f_open = fm.end() - 1
            f_end = _walk_braces(body, f_open)
            fbody = body[fm.end():f_end - 1]
            app_id_m = re.search(r'applicationId\s+["\']([^"\']+)["\']', fbody)
            v_name_m = re.search(r'versionName\s+["\']([^"\']+)["\']', fbody)
            v_code_m = re.search(r'versionCode\s+(\d+)', fbody)
            out.append(AndroidFlavour(
                key=key,
                application_id=app_id_m.group(1) if app_id_m else None,
                version_name=v_name_m.group(1) if v_name_m else None,
                version_code=v_code_m.group(1) if v_code_m else None,
            ))
    # De-dupe by key (a project may declare flavours under two dimensions).
    seen: set[str] = set()
    deduped = []
    for f in out:
        if f.key in seen:
            continue
        seen.add(f.key)
        deduped.append(f)
    return deduped


@dataclass
class Flavour:
    key: str
    label: str
    entrypoint: Optional[str] = None
    application_id: Optional[str] = None
    is_default: bool = False

    def to_public(self) -> dict[str, Any]:
        out: dict[str, Any] = {'key': self.key, 'label': self.label}
        if self.entrypoint:
            out['entrypoint'] = self.entrypoint
        if self.application_id:
            out['applicationId'] = self.application_id
        return out


def _default_variant() -> list[Flavour]:
    return [Flavour(key='default', label='Default', is_default=True)]


def _gradle_text(tree: RepoTree, module_dir: str) -> str:
    for name in ('android/app/build.gradle', 'android/app/build.gradle.kts'):
        rel = _join(module_dir, name)
        text = tree.read_text(rel)
        if text is not None:
            return text
    return ''


def _join(d: str, name: str) -> str:
    return f'{d}/{name}' if d else name


def detect_flutter_flavours(tree: RepoTree, module_dir: str = '') -> list[Flavour]:
    """Detect the flavours/variants of a Flutter app rooted at ``module_dir``.

    Source of truth = ``shorebird.yaml`` ``flavors:`` cross-checked against
    ``lib/main_<key>.dart``. Falls back to Android ``productFlavors`` when there
    is no shorebird.yaml (or it has no flavours). No detectable flavours -> a
    single "default" variant.
    """
    lib_names = tree.list_dir(_join(module_dir, 'lib'))
    entrypoints: dict[str, str] = {}
    for f in lib_names:
        m = re.match(r'^main_([A-Za-z0-9_]+)\.dart$', f)
        if m:
            entrypoints[m.group(1).lower()] = _join(module_dir, f'lib/{f}')

    shorebird = tree.read_text(_join(module_dir, 'shorebird.yaml'))
    keys: list[str] = []
    if shorebird:
        keys = [
            k for k in parse_shorebird_flavours(shorebird)
            if not _is_junk_name(k) and k.lower() in entrypoints
        ]

    if not keys:
        gradle = _gradle_text(tree, module_dir)
        android_keys = [f.key for f in parse_android_flavours(gradle)]
        union = {k.lower() for k in android_keys}
        keys = [k for k in union if k in entrypoints]

    if not keys:
        return _default_variant()

    gradle = _gradle_text(tree, module_dir)
    android_by_key = {f.key.lower(): f for f in parse_android_flavours(gradle)}

    result: list[Flavour] = []
    for key in sorted(keys):
        k = key.lower()
        android = android_by_key.get(k)
        result.append(Flavour(
            key=k,
            label=flavour_label(k),
            entrypoint=entrypoints.get(k, f'lib/main_{k}.dart'),
            application_id=android.application_id if android else None,
        ))
    return result


def detect_native_android_flavours(tree: RepoTree, module_dir: str = '') -> list[Flavour]:
    """Detect flavours for a native-Android (non-Flutter) app rooted at ``module_dir``.

    Unlike Flutter (whose gradle file always lives under `android/app/`), a
    native-Android checkout's app module gradle file sits directly at
    `<module_dir>/build.gradle[.kts]` or `<module_dir>/app/build.gradle[.kts]`.
    """
    gradle = ''
    for name in (
        'app/build.gradle', 'app/build.gradle.kts',
        'build.gradle', 'build.gradle.kts',
    ):
        text = tree.read_text(_join(module_dir, name))
        if text is not None:
            gradle = text
            break
    android = parse_android_flavours(gradle)
    if not android:
        return _default_variant()
    return [
        Flavour(
            key=f.key.lower(),
            label=flavour_label(f.key),
            application_id=f.application_id,
        )
        for f in android
    ]


# --------------------------------------------------------------------------
# Web-target detection (PRD §3.1-lite — reuse the web_detect_flow shape but
# operate on an already-cloned local checkout, no provider tree API needed).
# --------------------------------------------------------------------------


def _classify_web_dir(tree: RepoTree, d: str) -> Optional[str]:
    """Return a display name for a web-project root at ``d``, or ``None``."""
    names = set(tree.list_dir(d))
    if 'package.json' in names:
        pkg_text = tree.read_text(_join(d, 'package.json'))
        try:
            pkg = json.loads(pkg_text) if pkg_text else {}
        except (ValueError, TypeError):
            pkg = {}
        name = pkg.get('name') if isinstance(pkg, dict) else None
        return name or (d.rsplit('/', 1)[-1] if d else 'web')
    if any(n.endswith('.csproj') for n in names):
        return d.rsplit('/', 1)[-1] if d else 'web'
    if 'index.html' in names:
        return d.rsplit('/', 1)[-1] if d else 'web'
    return None


def _walk_dirs(tree: RepoTree, base: str, *, max_depth: int = 6) -> list[str]:
    """BFS the checkout (via ``list_dir``) up to ``max_depth``, skipping junk dirs."""
    skip = {
        '.git', 'node_modules', 'build', '.dart_tool', '.gradle', 'ios',
        '.idea', '.vscode', 'Pods', 'DerivedData',
        # `android/` is always a SUB-part of a Flutter (or bare-native) app
        # root, never a module in its own right — walking into it would double
        # -count the same app as a second "native Android" target.
        'android',
    }
    out = [base]
    frontier = [(base, 0)]
    while frontier:
        d, depth = frontier.pop(0)
        if depth >= max_depth:
            continue
        for name in tree.list_dir(d):
            if name in skip or name.startswith('.'):
                continue
            child = _join(d, name)
            if tree.is_dir(child):
                out.append(child)
                frontier.append((child, depth + 1))
    return out


# --------------------------------------------------------------------------
# Top-level manifest scan (PRD §3 S1 contract).
# --------------------------------------------------------------------------


def scan_install_targets(tree: RepoTree, repo: str = '') -> list[dict[str, Any]]:
    """Scan an already-cloned checkout and return the install-target manifest.

    Returns a list of::

        {kind: 'web'|'apk', moduleDir, name, description?, flavours: [...],
         iconToken}

    Apps contribute ONE entry (its ``flavours`` list carries every variant —
    per PRD §1, "one flavour -> no question asked", multiple flavours are rows
    within the same target's flavour tabs, not separate manifest entries).
    """
    targets: list[dict[str, Any]] = []
    all_dirs = _walk_dirs(tree, '')

    for d in all_dirs:
        pubspec = tree.read_text(_join(d, 'pubspec.yaml'))
        is_flutter_android = bool(
            pubspec
            and re.search(r'(?m)^\s*flutter\s*:', pubspec)
            and tree.is_dir(_join(d, 'android'))
        )
        if is_flutter_android:
            flavours = detect_flutter_flavours(tree, d)
            name_m = re.search(r'(?m)^\s*name\s*:\s*(\S+)', pubspec or '')
            name = name_m.group(1).strip('"\'') if name_m else (d or repo or 'app')
            targets.append({
                'kind': 'apk',
                'moduleDir': d,
                'name': name,
                'description': d or None,
                'flavours': [f.to_public() for f in flavours],
                'iconToken': f'apk:{d}',
            })
            continue

        has_settings_gradle = any(
            tree.exists(_join(d, n))
            for n in ('settings.gradle', 'settings.gradle.kts')
        )
        has_app_gradle = any(
            tree.exists(_join(d, n))
            for n in ('build.gradle', 'build.gradle.kts',
                      'app/build.gradle', 'app/build.gradle.kts')
        )
        if has_settings_gradle or has_app_gradle:
            flavours = detect_native_android_flavours(tree, d)
            name = d.rsplit('/', 1)[-1] if d else (repo or 'app')
            targets.append({
                'kind': 'apk',
                'moduleDir': d,
                'name': name,
                'description': d or None,
                'flavours': [f.to_public() for f in flavours],
                'iconToken': f'apk:{d}',
            })
            continue

        web_name = _classify_web_dir(tree, d)
        if web_name:
            targets.append({
                'kind': 'web',
                'moduleDir': d,
                'name': web_name,
                'description': d or None,
                'flavours': [f.to_public() for f in _default_variant()],
                'iconToken': f'web:{d}',
            })

    # De-dupe by (kind, moduleDir), stable order.
    seen: set[tuple[str, str]] = set()
    deduped: list[dict[str, Any]] = []
    for t in targets:
        key = (t['kind'], t['moduleDir'])
        if key in seen:
            continue
        seen.add(key)
        deduped.append(t)
    return deduped


__all__ = [
    'RepoTree',
    'Flavour',
    'AndroidFlavour',
    'flavour_label',
    'parse_shorebird_flavours',
    'parse_android_flavours',
    'detect_flutter_flavours',
    'detect_native_android_flavours',
    'scan_install_targets',
]
