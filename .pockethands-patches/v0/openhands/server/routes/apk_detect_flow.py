"""Pure detection flow for `GET /api/v1/apk/detect` (PRD §3.2, T-IA4).

The SOLID gate behind the GoCode "Install" button: decide whether a GitHub/GitLab
repo genuinely produces an installable Android APK — across Flutter, native
Android (Java AND Kotlin / Groovy AND `.kts` Gradle DSL), React Native, and
Capacitor/Cordova — WITHOUT a full clone. It is a server-side lightweight repo
probe driven by the git provider tree + languages APIs.

This module holds ZERO web-framework imports so it is unit-testable on any host
(the Mac dev box has no FastAPI), mirroring how `apk_build_flow.py` /
`git_ops_flow.py` hold the logic their `routes/*.py` siblings expose. The FastAPI
surface (the endpoint + the real provider HTTP client + the per-(repo,ref) cache)
lives in `routes/apk_build.py`, which imports everything here.

The algorithm (PRD §3.2):

* **§3.2.1 language-data cheap gate + prioritisation.** The provider language map
  (`GET /repos/.../languages` or `GET /projects/:id/languages`) is a fast
  pre-filter: if it contains NONE of the Android-buildable languages (Dart,
  Kotlin, Java, Groovy, JavaScript, TypeScript) we skip the deep tree probe
  entirely (saves tree API calls on the projects list). It is NEVER sufficient
  alone — a repo can be 90% Dart and still be a pure package with no `android/`.
* **§3.2.2 recursive multi-module file probe.** A flat recursive tree listing is
  walked; every directory is tested against the four §3.2 signatures and ALL
  matches collected into `candidates[]`, each `{kind, moduleDir, packageId?,
  signalScore}`. File presence is authoritative (flips `installable:true`); the
  language map only ranks candidates. Subdir/monorepo apps are first-class.

Every provider call goes through an INJECTED :class:`ProviderClient` seam so the
probe is unit-testable with fakes — zero real network required. The default
HTTP-backed client lives in the router.
"""
from __future__ import annotations

import json
import logging
import re
from dataclasses import dataclass
from typing import Any, Callable, Optional, Sequence

# Reuse the build flow's request validators + structured error so the detect and
# build surfaces agree on the {reason, detail} contract (the router maps both via
# the same `_error_response`).
from openhands.server.routes.apk_build_flow import (
    BuildError,
    validate_provider,
    validate_repo,
)

logger = logging.getLogger(__name__)


# --------------------------------------------------------------------------
# Provider-client seam (injected with fakes in tests; HTTP-backed in prod).
# --------------------------------------------------------------------------

#: list_tree(repo, provider, ref) -> recursive flat list of file paths (POSIX,
#: repo-relative). MAY raise to signal an API failure (the flow maps it to a
#: structured infra :class:`BuildError`, never a bare 5xx).
TreeLister = Callable[[str, str, Optional[str]], Sequence[str]]

#: get_languages(repo, provider) -> {language: weight} (GitHub bytes / GitLab %).
#: Returns ``{}`` when unavailable — the flow then declines to skip on the gate.
LanguageFetcher = Callable[[str, str], dict[str, float]]

#: get_file(repo, provider, ref, path) -> file text, or None if absent/unreadable.
FileFetcher = Callable[[str, str, Optional[str], str], Optional[str]]


@dataclass
class ProviderClient:
    """The provider-API seams :func:`detect_installable` drives. Tests pass
    fakes; the router wires real HTTP clients (using the user's OAuth token)."""

    list_tree: TreeLister
    get_languages: LanguageFetcher = lambda _r, _p: {}
    get_file: FileFetcher = lambda _r, _p, _ref, _path: None


# --------------------------------------------------------------------------
# Language cheap gate (§3.2.1)
# --------------------------------------------------------------------------

#: Languages that can be part of an Android-buildable project. If a repo's
#: language map contains NONE of these, the deep probe is skipped (§3.2.1 gate).
ANDROID_BUILDABLE_LANGS = frozenset(
    {'dart', 'kotlin', 'java', 'groovy', 'javascript', 'typescript'}
)

#: Source-file extensions used to approximate a subtree's language weight for
#: candidate prioritisation (§3.2.2 signalScore) — file-truth, no per-dir API.
_LANG_EXTS = ('.dart', '.kt', '.kts', '.java', '.js', '.jsx', '.ts', '.tsx')


def language_gate_skips_probe(langs: dict[str, float]) -> bool:
    """Return ``True`` when the language map proves the repo is NOT Android.

    Only fires when the map is NON-EMPTY and contains none of
    :data:`ANDROID_BUILDABLE_LANGS`. An empty/unavailable map never skips — we
    cannot prove a negative, so we fall through to the (authoritative) file probe.
    """
    if not langs:
        return False
    keys = {str(k).strip().lower() for k in langs}
    return keys.isdisjoint(ANDROID_BUILDABLE_LANGS)


# --------------------------------------------------------------------------
# Candidate model
# --------------------------------------------------------------------------


@dataclass
class Candidate:
    """One installable Android app module found in the repo tree (§3.2.2)."""

    kind: str  # flutter | gradle | react-native | capacitor
    module_dir: str  # '' = repo root
    signal_score: float
    package_id: Optional[str] = None

    def as_dict(self) -> dict[str, Any]:
        return {
            'kind': self.kind,
            'moduleDir': self.module_dir,
            'packageId': self.package_id,
            'signalScore': round(self.signal_score, 2),
        }


# Signature base scores (signature strength, §3.2.2). Higher = stronger signal.
_SCORE_FLUTTER = 100.0
_SCORE_GRADLE_APP = 95.0  # build.gradle* carries com.android.application
_SCORE_RN = 90.0
_SCORE_GRADLE_MANIFEST = 80.0  # gradle + AndroidManifest, plugin not confirmed
_SCORE_CAPACITOR = 70.0


# --------------------------------------------------------------------------
# Path helpers (operate on a flat recursive file listing)
# --------------------------------------------------------------------------


def _parent(path: str) -> str:
    return path.rsplit('/', 1)[0] if '/' in path else ''


def _join(d: str, name: str) -> str:
    return f'{d}/{name}' if d else name


def _build_dirset(paths: Sequence[str]) -> set[str]:
    """All directory prefixes implied by a flat file listing (so a recursive
    tree of files lets us answer "does dir X exist?" in O(1))."""
    dirs: set[str] = set()
    for p in paths:
        parts = p.split('/')
        for i in range(1, len(parts)):
            dirs.add('/'.join(parts[:i]))
    return dirs


_APPLICATION_ID_RE = re.compile(r'applicationId\s*=?\s*["\']([A-Za-z0-9_.]+)["\']')
_NAMESPACE_RE = re.compile(r'namespace\s*=?\s*["\']([A-Za-z0-9_.]+)["\']')


def _extract_application_id(text: Optional[str]) -> Optional[str]:
    """Pull the Android applicationId (or namespace fallback) from a Gradle file."""
    if not text:
        return None
    m = _APPLICATION_ID_RE.search(text)
    if m:
        return m.group(1)
    m = _NAMESPACE_RE.search(text)
    return m.group(1) if m else None


def _gradle_app_id(
    client: ProviderClient, repo: str, provider: str, ref: Optional[str], base: str
) -> Optional[str]:
    """Best-effort applicationId for a native/RN/Flutter android module under base."""
    for rel in (
        'app/build.gradle',
        'app/build.gradle.kts',
        'android/app/build.gradle',
        'android/app/build.gradle.kts',
        'build.gradle',
        'build.gradle.kts',
    ):
        app_id = _extract_application_id(
            client.get_file(repo, provider, ref, _join(base, rel))
        )
        if app_id:
            return app_id
    return None


def _subtree_lang_bonus(paths: Sequence[str], base: str) -> float:
    """A small score bonus from counting source files under ``base`` (§3.2.2 — the
    language weight for that subtree, approximated file-truth-first)."""
    prefix = f'{base}/' if base else ''
    count = sum(
        1 for p in paths if p.startswith(prefix) and p.lower().endswith(_LANG_EXTS)
    )
    return min(count, 20) * 0.5  # cap the bonus so it never outranks a signature


# --------------------------------------------------------------------------
# The probe (§3.2.2): walk the tree, test every dir against the 4 signatures.
# --------------------------------------------------------------------------


def _has_dir(dirset: set[str], path: str) -> bool:
    return path in dirset


def _is_under_any(d: str, roots: set[str]) -> bool:
    return any(d == r or d.startswith(r + '/') for r in roots)


def probe_candidates(
    paths: Sequence[str],
    client: ProviderClient,
    repo: str,
    provider: str,
    ref: Optional[str],
) -> tuple[list[Candidate], list[str]]:
    """Test every directory in the tree against the four §3.2 signatures.

    Returns ``(candidates, negative_reasons)``. ``candidates`` are real installable
    modules (Flutter / native Gradle / RN / Capacitor); ``negative_reasons`` are
    human-readable "why not" hints (a pure-Dart package, an Expo-managed app) used
    only when no candidate is found.
    """
    fileset = set(paths)
    dirset = _build_dirset(paths)
    candidates: list[Candidate] = []
    negatives: list[str] = []
    # `android/` subtrees claimed by a Flutter/RN/Capacitor parent — so the
    # parent's bundled Gradle project is NOT also counted as a separate native app.
    claimed_android: set[str] = set()

    # Anchor files whose PARENT dir is a candidate module dir.
    pubspecs = sorted({_parent(p) for p in fileset if p.endswith('pubspec.yaml')})
    pkg_jsons = sorted({_parent(p) for p in fileset if p.endswith('package.json')})
    cap_configs = sorted(
        {
            _parent(p)
            for p in fileset
            if re.search(r'(?:^|/)capacitor\.config\.(?:json|ts|js)$', p)
        }
    )

    # --- Flutter (pubspec.yaml + sibling android/) -------------------------
    for d in pubspecs:
        if _has_dir(dirset, _join(d, 'android')):
            base = d
            score = _SCORE_FLUTTER + _subtree_lang_bonus(paths, base)
            candidates.append(
                Candidate(
                    kind='flutter',
                    module_dir=base,
                    signal_score=score,
                    package_id=_gradle_app_id(client, repo, provider, ref, base),
                )
            )
            claimed_android.add(_join(base, 'android'))
        else:
            negatives.append(
                'Found a Dart package (pubspec.yaml) but no android/ folder — '
                'not an installable Android app.'
            )

    # --- React Native / Expo (package.json with react-native + android/) ---
    for d in pkg_jsons:
        text = client.get_file(repo, provider, ref, _join(d, 'package.json'))
        deps_text = text or ''
        is_rn = 'react-native' in deps_text
        is_expo = '"expo"' in deps_text or "'expo'" in deps_text
        has_android = _has_dir(dirset, _join(d, 'android'))
        if is_rn and has_android:
            base = d
            score = _SCORE_RN + _subtree_lang_bonus(paths, base)
            candidates.append(
                Candidate(
                    kind='react-native',
                    module_dir=base,
                    signal_score=score,
                    package_id=_gradle_app_id(client, repo, provider, ref, base),
                )
            )
            claimed_android.add(_join(base, 'android'))
        elif (is_rn or is_expo) and not has_android:
            negatives.append(
                'React Native / Expo project without an android/ folder '
                '(Expo managed) — not installable in v1.'
            )

    # --- Capacitor / Cordova (capacitor.config.* + android/) ---------------
    for d in cap_configs:
        if _has_dir(dirset, _join(d, 'android')):
            base = d
            score = _SCORE_CAPACITOR + _subtree_lang_bonus(paths, base)
            candidates.append(
                Candidate(
                    kind='capacitor',
                    module_dir=base,
                    signal_score=score,
                    package_id=_gradle_app_id(client, repo, provider, ref, base),
                )
            )
            claimed_android.add(_join(base, 'android'))

    # --- Native Android Gradle (Groovy AND .kts — Java AND Kotlin) ---------
    # A native candidate is a Gradle PROJECT ROOT (the dir holding settings.gradle*
    # — where `./gradlew assembleRelease` runs), NOT every build.gradle (an
    # `app/build.gradle` is a submodule of its root, not a separate app).
    gradle_roots: list[str] = []

    def _app_plugin_confirmed(d: str) -> bool:
        for rel in (
            'build.gradle',
            'build.gradle.kts',
            'app/build.gradle',
            'app/build.gradle.kts',
        ):
            gtext = client.get_file(repo, provider, ref, _join(d, rel))
            if gtext and 'com.android.application' in gtext:
                return True
        return False

    def _has_manifest_under(d: str) -> bool:
        prefix = f'{d}/' if d else ''
        return any(
            p.endswith('AndroidManifest.xml') and p.startswith(prefix)
            for p in fileset
        )

    settings_dirs = sorted(
        {
            _parent(p)
            for p in fileset
            if re.search(r'(?:^|/)settings\.gradle(?:\.kts)?$', p)
        }
    )
    for d in settings_dirs:
        # Skip a Gradle project bundled inside a Flutter/RN/Capacitor android/ —
        # it is not a separate installable app.
        if _is_under_any(d, claimed_android):
            continue
        plugin_confirmed = _app_plugin_confirmed(d)
        has_manifest = _has_manifest_under(d)
        # Confirm it is an ANDROID app (not a generic Gradle/Java lib or backend).
        if not (plugin_confirmed or has_manifest):
            continue
        gradle_roots.append(d)
        score = (
            _SCORE_GRADLE_APP if plugin_confirmed else _SCORE_GRADLE_MANIFEST
        ) + _subtree_lang_bonus(paths, d)
        candidates.append(
            Candidate(
                kind='gradle',
                module_dir=d,
                signal_score=score,
                package_id=_gradle_app_id(client, repo, provider, ref, d),
            )
        )

    # Single-module fallback: a build.gradle* carrying com.android.application
    # whose project root has NO settings file (a minimal native project). The
    # root is the build dir's parent when it is an `app/` submodule, else itself.
    for p in fileset:
        if not re.search(r'(?:^|/)build\.gradle(?:\.kts)?$', p):
            continue
        bdir = _parent(p)
        root = _parent(bdir) if bdir.rsplit('/', 1)[-1] == 'app' else bdir
        if _is_under_any(root, claimed_android):
            continue
        if any(root == r or root.startswith(r + '/') for r in gradle_roots):
            continue  # already covered by a settings-based root
        gtext = client.get_file(repo, provider, ref, p)
        if not (gtext and 'com.android.application' in gtext):
            continue
        gradle_roots.append(root)
        candidates.append(
            Candidate(
                kind='gradle',
                module_dir=root,
                signal_score=_SCORE_GRADLE_APP + _subtree_lang_bonus(paths, root),
                package_id=_gradle_app_id(client, repo, provider, ref, root),
            )
        )

    # De-dupe by (kind, module_dir), keeping the highest score.
    best_by_key: dict[tuple[str, str], Candidate] = {}
    for c in candidates:
        key = (c.kind, c.module_dir)
        if key not in best_by_key or c.signal_score > best_by_key[key].signal_score:
            best_by_key[key] = c
    deduped = sorted(
        best_by_key.values(),
        key=lambda c: (-c.signal_score, c.module_dir),
    )
    return deduped, negatives


# --------------------------------------------------------------------------
# Top-level detection (§3.2)
# --------------------------------------------------------------------------

#: A deep tree deeper than this many path segments is ignored (depth cap §3.2.2).
_MAX_DEPTH = 8


def _depth_capped(paths: Sequence[str], max_depth: int) -> list[str]:
    return [p for p in paths if p.count('/') <= max_depth]


def detect_installable(
    repo: str,
    provider: str,
    ref: Optional[str],
    client: ProviderClient,
    *,
    max_depth: int = _MAX_DEPTH,
) -> dict[str, Any]:
    """Decide if ``repo`` produces an installable Android APK (PRD §3.2).

    Returns the contract the Flutter Install button reads::

        {installable, kind, moduleDir, candidates[], packageId?, reason,
         languageGateApplied, probed}

    ``installable`` is ``True`` iff at least one §3.2 signature is found
    (file-truth). On false, ``reason`` explains why (the "Why not?" tap). The
    language gate may short-circuit the deep probe for an obviously non-Android
    repo (``languageGateApplied=True, probed=False``).
    """
    repo = validate_repo(repo)
    provider = validate_provider(provider)

    # §3.2.1 cheap gate.
    try:
        langs = client.get_languages(repo, provider) or {}
    except Exception as exc:  # pragma: no cover - defensive; languages is optional
        logger.warning('apk detect: languages fetch failed for %s: %s', repo, exc)
        langs = {}
    if language_gate_skips_probe(langs):
        shown = ', '.join(sorted(str(k) for k in langs)) or 'unknown'
        return {
            'installable': False,
            'kind': None,
            'moduleDir': None,
            'packageId': None,
            'candidates': [],
            'reason': (
                f'Repo languages ({shown}) include no Android-buildable language — '
                'not an installable Android app.'
            ),
            'languageGateApplied': True,
            'probed': False,
        }

    # §3.2.2 file probe (authoritative).
    try:
        raw_paths = client.list_tree(repo, provider, ref) or []
    except Exception as exc:
        raise BuildError(
            'probe_failed',
            f'could not list the repository tree: {exc}',
            status=502,
            stage='detect',
            classified=None,  # infra, not a user-repo error (§3.6 boundary)
        )
    paths = _depth_capped([str(p) for p in raw_paths], max_depth)
    candidates, negatives = probe_candidates(paths, client, repo, provider, ref)

    if not candidates:
        reason = negatives[0] if negatives else (
            'No installable Android app module (Flutter, native Android, '
            'React Native, or Capacitor) was found in the repository.'
        )
        return {
            'installable': False,
            'kind': None,
            'moduleDir': None,
            'packageId': None,
            'candidates': [],
            'reason': reason,
            'languageGateApplied': False,
            'probed': True,
        }

    best = candidates[0]
    return {
        'installable': True,
        'kind': best.kind,
        'moduleDir': best.module_dir,
        'packageId': best.package_id,
        'candidates': [c.as_dict() for c in candidates],
        'reason': None,
        'languageGateApplied': False,
        'probed': True,
    }


# --------------------------------------------------------------------------
# Cache key (PRD §3.2 "cached per (repo, ref)")
# --------------------------------------------------------------------------


def detect_cache_key(repo: str, provider: str, ref: Optional[str]) -> str:
    """Stable per-(repo, provider, ref) cache key for the detection result."""
    return json.dumps(
        [provider.strip().lower(), repo.strip(), (ref or '').strip()],
        separators=(',', ':'),
    )


__all__ = [
    'ProviderClient',
    'TreeLister',
    'LanguageFetcher',
    'FileFetcher',
    'ANDROID_BUILDABLE_LANGS',
    'language_gate_skips_probe',
    'Candidate',
    'probe_candidates',
    'detect_installable',
    'detect_cache_key',
]
