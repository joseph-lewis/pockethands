"""Pure icon-resolution flow for `GET /api/v1/install/icon` (PRD §3 S2).

Resolves the best launcher/favicon PNG for a single install-target row on the
GoCode **Install Hub** (PRD §3 S2, §3 "Icon extraction"). Ports the Fastlane
icon strategy (`Fastlane/backend/src/icon.ts`) onto the shared `RepoTree` seam
introduced by `install_targets_flow.py` (T1) so this module stays pure Python
with ZERO web-framework imports — unit-testable on any host, same pattern as
`install_targets_flow.py`.

Resolution order (PRD §3 "Icon extraction"):

* **Apps, per-flavour override first**: `assets/<TitleCaseFlavour>/AppIcon*.png`
  (flutter_flavorizr convention) — checked BEFORE the generic launcher so a
  branded flavour icon always wins over the shared placeholder.
* Then `android/app/src/<flavour>/res/mipmap-*` (flavour source set overrides
  `main`).
* Then `ios/Runner/Assets.xcassets/<flavour>AppIcon.appiconset`.
* Then the main launcher: `android/app/src/main/res/mipmap-*` (or the
  no-flavour `android/app/**/res/mipmap-*` for a native-Android target),
  name-aware (`ic_launcher` > `ic_launcher_round` > `ic_launcher_foreground`)
  so splash art / arrows / other bucket contents never masquerade as the icon.
* **Websites**: `favicon.ico|png`, `public/favicon.*`, `web/favicon.png`, then
  an `<link rel="icon">` parse of `index.html`. No match -> `None` (client
  falls back to a monogram avatar).

"Largest" is always decided by pixel area read from the PNG's IHDR header
ONLY (guardrail: never decode pixel data) with an on-disk byte-size tiebreak
for any PNG whose header can't be read.
"""
from __future__ import annotations

import re
import struct
from dataclasses import dataclass
from typing import Optional

from openhands.server.routes.install_targets_flow import RepoTree, flavour_label

_PNG_SIGNATURE = b'\x89PNG\r\n\x1a\n'

#: Launcher-icon basenames (no extension), in PREFERENCE order (best first).
#: `ic_launcher_foreground` is only the adaptive-icon foreground layer (renders
#: cropped when shown alone) so it is the last resort among launcher names.
_LAUNCHER_BASENAMES = ('ic_launcher', 'ic_launcher_round', 'ic_launcher_foreground')

_FAVICON_CANDIDATES = (
    'favicon.ico', 'favicon.png',
    'public/favicon.ico', 'public/favicon.png',
    'web/favicon.png', 'web/favicon.ico',
)


def _join(d: str, name: str) -> str:
    return f'{d}/{name}' if d else name


@dataclass
class IconInfo:
    """A resolved icon: the repo-relative path plus its pixel dimensions.

    ``width``/``height`` are ``None`` when they could not be read from the PNG
    header (e.g. a `.ico` favicon, or a corrupt PNG) — the byte-size tiebreak
    still lets such a file be chosen when nothing better is found.
    """
    path: str
    width: Optional[int] = None
    height: Optional[int] = None


def read_png_size(header: bytes) -> Optional[tuple[int, int]]:
    """Read (width, height) from a PNG's IHDR chunk, given its leading bytes.

    The IHDR chunk data starts at byte 16: a big-endian uint32 width then
    height. Returns ``None`` for anything that isn't a PNG or is truncated
    before the dimensions — we NEVER decode pixel data, only this header.
    """
    if len(header) < 24 or header[:8] != _PNG_SIGNATURE:
        return None
    width, height = struct.unpack('>II', header[16:24])
    if width == 0 or height == 0:
        return None
    return width, height


def _is_launcher_named(rel: str) -> int:
    """Rank of a launcher-named file (lower = better), or -1 if not one."""
    base = rel.rsplit('/', 1)[-1]
    base = re.sub(r'\.(png|PNG)$', '', base)
    try:
        return _LAUNCHER_BASENAMES.index(base)
    except ValueError:
        return -1


def _read_dims_and_size(tree: RepoTree, rel: str) -> Optional[tuple[Optional[int], Optional[int], int]]:
    """(width, height, byte-size) for a file, reading only the leading bytes
    needed for the PNG IHDR check plus a full read for the byte-size tiebreak.
    Returns ``None`` when the file doesn't exist."""
    raw = tree.read_bytes(rel)
    if raw is None:
        return None
    dims = read_png_size(raw[:24]) if raw[:8] == _PNG_SIGNATURE else None
    return (dims[0] if dims else None, dims[1] if dims else None, len(raw))


def _pick_largest(tree: RepoTree, candidates: list[str]) -> Optional[IconInfo]:
    """Pick the largest PNG (by IHDR pixel area, byte-size tiebreak)."""
    best: Optional[IconInfo] = None
    best_area = -1
    best_size = -1
    for rel in candidates:
        info = _read_dims_and_size(tree, rel)
        if info is None:
            continue
        width, height, size = info
        area = (width * height) if width and height else 0
        if area > best_area or (area == best_area and size > best_size):
            best_area = area
            best_size = size
            best = IconInfo(path=rel, width=width, height=height)
    return best


def _pngs_in(tree: RepoTree, rel_dir: str) -> list[str]:
    return [
        _join(rel_dir, n) for n in tree.list_dir(rel_dir)
        if n.lower().endswith('.png')
    ]


def _best_launcher_in_res_dir(tree: RepoTree, res_dir: str) -> Optional[IconInfo]:
    """Best launcher-named PNG among all `mipmap-*` buckets under ``res_dir``."""
    pngs: list[str] = []
    for bucket in tree.list_dir(res_dir):
        if not bucket.startswith('mipmap-'):
            continue
        pngs.extend(_pngs_in(tree, _join(res_dir, bucket)))
    launcher_pngs = [p for p in pngs if _is_launcher_named(p) != -1]
    if launcher_pngs:
        best_rank = min(_is_launcher_named(p) for p in launcher_pngs)
        preferred = [p for p in launcher_pngs if _is_launcher_named(p) == best_rank]
        return _pick_largest(tree, preferred)
    # No launcher-named PNG -> fall back to the largest PNG present.
    return _pick_largest(tree, pngs) if pngs else None


def _flavour_asset_icon(tree: RepoTree, module_dir: str, flavour_key: str) -> Optional[IconInfo]:
    """`assets/<TitleCaseFlavour>/AppIcon*.png` (flutter_flavorizr convention)."""
    assets_dir = _join(module_dir, 'assets')
    tc = flavour_label(flavour_key).replace(' ', '')
    for name in tree.list_dir(assets_dir):
        if name.lower() != tc.lower():
            continue
        pngs = [
            p for p in _pngs_in(tree, _join(assets_dir, name))
            if p.rsplit('/', 1)[-1].lower().startswith('appicon')
        ]
        if pngs:
            return _pick_largest(tree, pngs)
    return None


def _flavour_android_icon(tree: RepoTree, module_dir: str, flavour_key: str) -> Optional[IconInfo]:
    """`android/app/src/<flavour>/res/mipmap-*` — flavour source set OVERRIDES main."""
    res_dir = _join(module_dir, f'android/app/src/{flavour_key}/res')
    return _best_launcher_in_res_dir(tree, res_dir)


def _flavour_ios_icon(tree: RepoTree, module_dir: str, flavour_key: str) -> Optional[IconInfo]:
    """`ios/Runner/Assets.xcassets/<flavour>AppIcon.appiconset`."""
    iconset = _join(module_dir, f'ios/Runner/Assets.xcassets/{flavour_key}AppIcon.appiconset')
    pngs = _pngs_in(tree, iconset)
    return _pick_largest(tree, pngs) if pngs else None


def _main_android_icon(tree: RepoTree, module_dir: str) -> Optional[IconInfo]:
    """Flutter's main launcher: `android/app/src/main/res/mipmap-*`."""
    res_dir = _join(module_dir, 'android/app/src/main/res')
    return _best_launcher_in_res_dir(tree, res_dir)


def _native_android_icon(tree: RepoTree, module_dir: str) -> Optional[IconInfo]:
    """Native-Android launcher: `<module>/app/src/main/res/mipmap-*` (or, when
    there is no `app/` split, `<module>/src/main/res/mipmap-*`)."""
    for res_dir in (
        _join(module_dir, 'app/src/main/res'),
        _join(module_dir, 'src/main/res'),
    ):
        icon = _best_launcher_in_res_dir(tree, res_dir)
        if icon is not None:
            return icon
    return None


def resolve_apk_icon(
    tree: RepoTree, module_dir: str, flavour_key: str, *, is_flutter: bool = True,
) -> Optional[IconInfo]:
    """Resolve the icon PNG for an APK-kind target's given flavour.

    Order (PRD §3 "Icon extraction"): per-flavour `assets/` override first,
    then per-flavour Android mipmaps, then per-flavour iOS appiconset, then the
    main launcher icon. Native-Android targets (``is_flutter=False``) skip the
    Flutter-specific `assets/`/iOS steps and go straight to the flavour's (or
    `main`'s) Android mipmap source set.
    """
    if is_flutter:
        for resolver in (
            lambda: _flavour_asset_icon(tree, module_dir, flavour_key),
            lambda: _flavour_android_icon(tree, module_dir, flavour_key),
            lambda: _flavour_ios_icon(tree, module_dir, flavour_key),
        ):
            icon = resolver()
            if icon is not None:
                return icon
        return _main_android_icon(tree, module_dir)

    # Native Android: a flavour source set overrides `main` when present.
    flavour_icon = _best_launcher_in_res_dir(
        tree, _join(module_dir, f'app/src/{flavour_key}/res'),
    )
    if flavour_icon is not None:
        return flavour_icon
    return _native_android_icon(tree, module_dir)


_ICON_LINK_RE = re.compile(
    r'<link[^>]+rel=["\']([^"\']*icon[^"\']*)["\'][^>]*href=["\']([^"\']+)["\']',
    re.IGNORECASE,
)
_ICON_LINK_RE_SWAPPED = re.compile(
    r'<link[^>]+href=["\']([^"\']+)["\'][^>]*rel=["\']([^"\']*icon[^"\']*)["\']',
    re.IGNORECASE,
)


def resolve_web_icon(tree: RepoTree, module_dir: str) -> Optional[IconInfo]:
    """Resolve the favicon for a web-kind target.

    Tries the conventional favicon paths first, then parses `index.html`'s
    `<link rel="icon">` (or `rel="shortcut icon"`) tag. Returns ``None`` when
    nothing is found (client falls back to a monogram avatar per PRD §3.1).
    """
    for name in _FAVICON_CANDIDATES:
        rel = _join(module_dir, name)
        if tree.exists(rel):
            info = _read_dims_and_size(tree, rel)
            if info is None:
                continue
            width, height, _size = info
            return IconInfo(path=rel, width=width, height=height)

    index_html = tree.read_text(_join(module_dir, 'index.html'))
    if index_html:
        m = _ICON_LINK_RE.search(index_html) or None
        href = m.group(2) if m else None
        if href is None:
            m2 = _ICON_LINK_RE_SWAPPED.search(index_html)
            href = m2.group(1) if m2 else None
        if href:
            href = href.lstrip('/')
            rel = _join(module_dir, href)
            if tree.exists(rel):
                return IconInfo(path=rel)
    return None


__all__ = [
    'IconInfo',
    'read_png_size',
    'resolve_apk_icon',
    'resolve_web_icon',
]
