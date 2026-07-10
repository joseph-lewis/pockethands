"""Unit tests for the pure icon-resolution flow (T2, PRD §3 S2).

Exercises `resolve_apk_icon` / `resolve_web_icon` against an in-memory fake
`RepoTree` (binary-capable via `read_bytes`) covering the PRD's rules:
largest-PNG-by-IHDR, launcher-name preference, flavour override beating
`main`, and the favicon fallback chain for websites.
"""
from __future__ import annotations

import struct

from openhands.server.routes.install_icon_flow import (
    read_png_size,
    resolve_apk_icon,
    resolve_web_icon,
)
from openhands.server.routes.install_targets_flow import RepoTree

_PNG_SIG = b'\x89PNG\r\n\x1a\n'


def png_bytes(width: int, height: int, *, padding: bytes = b'') -> bytes:
    """A minimal (fake) PNG: real signature + IHDR header with given dims."""
    ihdr = struct.pack('>II', width, height) + b'\x08\x06\x00\x00\x00'
    return _PNG_SIG + b'\x00\x00\x00\x0dIHDR' + ihdr + b'crc!' + padding


class FakeRepoTree(RepoTree):
    """In-memory RepoTree with binary file support (mirrors T1's fake, plus
    `read_bytes`, since icon files are binary PNGs)."""

    def __init__(self, files: dict[str, bytes], dirs: set[str] | None = None) -> None:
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
        raw = self._files.get(rel)
        if raw is None:
            return None
        return raw.decode('utf-8', errors='replace')

    def read_bytes(self, rel: str, max_bytes=None):
        raw = self._files.get(rel)
        if raw is None:
            return None
        return raw[:max_bytes] if max_bytes is not None else raw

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


def test_read_png_size_extracts_ihdr_dimensions():
    assert read_png_size(png_bytes(192, 192)[:24]) == (192, 192)


def test_read_png_size_rejects_non_png():
    assert read_png_size(b'not a png' + b'\x00' * 20) is None


def test_resolve_apk_icon_largest_png_wins_mipmap_density():
    tree = FakeRepoTree({
        'android/app/src/main/res/mipmap-mdpi/ic_launcher.png': png_bytes(48, 48),
        'android/app/src/main/res/mipmap-xxxhdpi/ic_launcher.png': png_bytes(192, 192),
    })
    icon = resolve_apk_icon(tree, '', 'default')
    assert icon is not None
    assert icon.path == 'android/app/src/main/res/mipmap-xxxhdpi/ic_launcher.png'
    assert (icon.width, icon.height) == (192, 192)


def test_resolve_apk_icon_launcher_name_beats_larger_splash_art():
    tree = FakeRepoTree({
        # A splash image bigger than the launcher must NOT be picked.
        'android/app/src/main/res/mipmap-xxxhdpi/splash.png': png_bytes(5443, 3061),
        'android/app/src/main/res/mipmap-xxxhdpi/ic_launcher.png': png_bytes(192, 192),
    })
    icon = resolve_apk_icon(tree, '', 'default')
    assert icon is not None
    assert icon.path.endswith('ic_launcher.png')


def test_resolve_apk_icon_prefers_full_launcher_over_foreground_layer():
    tree = FakeRepoTree({
        'android/app/src/main/res/mipmap-xxxhdpi/ic_launcher_foreground.png': png_bytes(432, 432),
        'android/app/src/main/res/mipmap-xxxhdpi/ic_launcher.png': png_bytes(192, 192),
    })
    icon = resolve_apk_icon(tree, '', 'default')
    assert icon is not None
    assert icon.path.endswith('/ic_launcher.png')


def test_resolve_apk_icon_flavour_override_beats_main():
    tree = FakeRepoTree({
        'android/app/src/main/res/mipmap-xxxhdpi/ic_launcher.png': png_bytes(192, 192),
        'android/app/src/parent/res/mipmap-xxxhdpi/ic_launcher.png': png_bytes(192, 192),
    })
    icon = resolve_apk_icon(tree, '', 'parent')
    assert icon is not None
    assert icon.path == 'android/app/src/parent/res/mipmap-xxxhdpi/ic_launcher.png'


def test_resolve_apk_icon_flavourizr_assets_beats_android_flavour_mipmap():
    tree = FakeRepoTree({
        'assets/Parent/AppIcon.png': png_bytes(1024, 1024),
        'android/app/src/parent/res/mipmap-xxxhdpi/ic_launcher.png': png_bytes(192, 192),
    })
    icon = resolve_apk_icon(tree, '', 'parent')
    assert icon is not None
    assert icon.path == 'assets/Parent/AppIcon.png'


def test_resolve_apk_icon_module_dir_scoped_for_monorepo():
    tree = FakeRepoTree({
        'apps/mobile/android/app/src/main/res/mipmap-xxxhdpi/ic_launcher.png': png_bytes(192, 192),
        'apps/other/android/app/src/main/res/mipmap-xxxhdpi/ic_launcher.png': png_bytes(999, 999),
    })
    icon = resolve_apk_icon(tree, 'apps/mobile', 'default')
    assert icon is not None
    assert icon.path == 'apps/mobile/android/app/src/main/res/mipmap-xxxhdpi/ic_launcher.png'


def test_resolve_apk_icon_native_android_no_flutter():
    tree = FakeRepoTree({
        'app/src/main/res/mipmap-xxxhdpi/ic_launcher.png': png_bytes(192, 192),
    })
    icon = resolve_apk_icon(tree, '', 'default', is_flutter=False)
    assert icon is not None
    assert icon.path == 'app/src/main/res/mipmap-xxxhdpi/ic_launcher.png'


def test_resolve_apk_icon_missing_returns_none():
    tree = FakeRepoTree({'README.md': b'# hi'})
    icon = resolve_apk_icon(tree, '', 'default')
    assert icon is None


def test_resolve_web_icon_favicon_png():
    tree = FakeRepoTree({'favicon.png': png_bytes(32, 32)})
    icon = resolve_web_icon(tree, '')
    assert icon is not None
    assert icon.path == 'favicon.png'


def test_resolve_web_icon_public_favicon_fallback():
    tree = FakeRepoTree({'public/favicon.ico': b'\x00\x00\x01\x00fake-ico-bytes'})
    icon = resolve_web_icon(tree, '')
    assert icon is not None
    assert icon.path == 'public/favicon.ico'


def test_resolve_web_icon_link_tag_in_index_html():
    tree = FakeRepoTree({
        'index.html': b'<html><head><link rel="icon" href="/assets/logo.png"></head></html>',
        'assets/logo.png': png_bytes(64, 64),
    })
    icon = resolve_web_icon(tree, '')
    assert icon is not None
    assert icon.path == 'assets/logo.png'


def test_resolve_web_icon_404_path_returns_none():
    tree = FakeRepoTree({'index.html': b'<html><head></head></html>'})
    icon = resolve_web_icon(tree, '')
    assert icon is None
