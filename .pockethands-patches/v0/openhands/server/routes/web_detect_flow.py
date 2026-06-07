"""Pure web-project detection flow for `GET /api/v1/web/detect` (PRD §3.1, T-W1).

The gate behind the GoCode "Install → Web" target: decide whether a GitHub/GitLab
repo genuinely produces an installable **web** app — across static HTML, Vite,
Create-React-App, Next.js, generic Node, Blazor WebAssembly, and ASP.NET (server)
— WITHOUT a full clone. It is a server-side lightweight repo probe driven by the
git provider tree + languages + raw-file APIs.

This module holds ZERO web-framework imports so it is unit-testable on any host
(the Mac dev box has no FastAPI), mirroring how `apk_detect_flow.py` /
`apk_build_flow.py` hold the logic their `routes/*.py` siblings expose. The
FastAPI surface (the endpoint + the real provider HTTP client + the per-(repo,ref)
cache) lives in `routes/web_deploy.py`, which imports everything here.

The algorithm (PRD §3.1):

* **language cheap gate.** The provider language map is a fast pre-filter: if it
  contains NONE of the web-buildable languages we skip the deep tree probe. It is
  NEVER sufficient alone — a repo can be 90% TypeScript and still be a CLI with no
  web entrypoint, so file-truth is authoritative.
* **recursive multi-module file probe.** A flat recursive tree listing is walked;
  every web-project root (a dir holding `package.json`, a `*.csproj`, or a bare
  `index.html`) is classified into ``static|node|next|vite|cra|blazor_wasm|dotnet``
  and ALL matches collected into ``candidates[]`` (monorepos are first-class). The
  best candidate drives the top-level result; a slug suggestion is derived from
  the repo name (the "Vercel name" UX, §2.3).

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

# Reuse the build flow's request validators + structured error so the web detect
# and the apk surfaces agree on the {reason, detail} contract (the router maps
# both via the same `_error_response`).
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
    """The provider-API seams :func:`detect_web_installable` drives. Tests pass
    fakes; the router wires real HTTP clients (using the user's OAuth token)."""

    list_tree: TreeLister
    get_languages: LanguageFetcher = lambda _r, _p: {}
    get_file: FileFetcher = lambda _r, _p, _ref, _path: None


# --------------------------------------------------------------------------
# Language cheap gate
# --------------------------------------------------------------------------

#: Languages that can be part of a web-buildable project. If a repo's language
#: map contains NONE of these, the deep probe is skipped. An empty/unavailable
#: map never skips — we cannot prove a negative.
WEB_BUILDABLE_LANGS = frozenset(
    {
        'javascript',
        'typescript',
        'html',
        'css',
        'scss',
        'sass',
        'less',
        'vue',
        'svelte',
        'astro',
        'c#',
        'csharp',
        'razor',
    }
)


def language_gate_skips_probe(langs: dict[str, float]) -> bool:
    """Return ``True`` when the language map proves the repo is NOT web.

    Only fires when the map is NON-EMPTY and contains none of
    :data:`WEB_BUILDABLE_LANGS`. An empty/unavailable map never skips — we cannot
    prove a negative, so we fall through to the (authoritative) file probe.
    """
    if not langs:
        return False
    keys = {str(k).strip().lower() for k in langs}
    return keys.isdisjoint(WEB_BUILDABLE_LANGS)


# --------------------------------------------------------------------------
# Slug suggestion + reserved denylist (the "Vercel name" UX, §2.3)
# --------------------------------------------------------------------------

#: Slugs that may NEVER be allocated (hijack protection). The full allocation /
#: collision / per-user registry logic lives in T-W4; this is the static seed
#: denylist the detect surface uses to avoid SUGGESTING a reserved name. The
#: "existing Caddy hosts" leg is folded in by T-W4 at allocation time.
RESERVED_SLUGS = frozenset(
    {
        'oh',
        'ai',
        'ai2',
        'www',
        'api',
        'admin',
        'app',
        'bigsmslive',
        'sitekee-api',
        'zbigsms',
    }
)

#: Max slug length (operator: "not too long!").
SLUG_MAX_LEN = 30

_SLUG_STRIP_RE = re.compile(r'[^a-z0-9-]+')
_SLUG_COLLAPSE_RE = re.compile(r'-{2,}')


def slugify(name: str) -> str:
    """Lowercase, ``[a-z0-9-]``-only, repeat-collapsed, ``SLUG_MAX_LEN``-trimmed."""
    s = (name or '').strip().lower()
    s = _SLUG_STRIP_RE.sub('-', s)
    s = _SLUG_COLLAPSE_RE.sub('-', s)
    s = s.strip('-')[:SLUG_MAX_LEN].strip('-')
    return s


def suggest_slug(repo: str, module_dir: str = '') -> Optional[str]:
    """Derive a slug suggestion from the repo (or module) name (§2.3).

    Uses the last path segment of the repo (or the module dir, for a monorepo
    sub-app). Reserved suggestions get an ``-app`` suffix so the UI never
    pre-fills a name that can't be allocated. Full collision/auto-suffix handling
    is T-W4 — this only proposes a starting point.
    """
    base = (module_dir or '').rsplit('/', 1)[-1] if module_dir else ''
    if not base:
        base = (repo or '').rsplit('/', 1)[-1]
    slug = slugify(base)
    if not slug:
        return None
    if slug in RESERVED_SLUGS:
        slug = slugify(f'{slug}-app')
    return slug or None


# --------------------------------------------------------------------------
# Candidate model
# --------------------------------------------------------------------------

#: kinds the probe can classify (PRD §3.1).
WEB_KINDS = (
    'static',
    'node',
    'next',
    'vite',
    'cra',
    'blazor_wasm',
    'dotnet',
)

#: How a built kind is hosted (PRD §3.3): static bundle copy vs. a long-lived
#: per-app container. v1 ships static mode first; container kinds detect as
#: installable but the build returns a classified ``needs_container_mode`` error.
HOST_STATIC = 'static'
HOST_CONTAINER = 'container'

# Signature base scores (signature strength). Higher = stronger / more specific.
_SCORE = {
    'next': 100.0,
    'vite': 95.0,
    'cra': 90.0,
    'blazor_wasm': 88.0,
    'node': 80.0,
    'dotnet': 75.0,
    'static': 60.0,
}


@dataclass
class WebCandidate:
    """One installable web app module found in the repo tree (§3.1)."""

    kind: str
    module_dir: str  # '' = repo root
    build_cmd: Optional[str]
    output_dir: Optional[str]
    host_mode: str  # static | container
    signal_score: float
    package_manager: Optional[str] = None

    def as_dict(self) -> dict[str, Any]:
        return {
            'kind': self.kind,
            'moduleDir': self.module_dir,
            'buildCmd': self.build_cmd,
            'outputDir': self.output_dir,
            'hostMode': self.host_mode,
            'packageManager': self.package_manager,
            'signalScore': round(self.signal_score, 2),
        }


# --------------------------------------------------------------------------
# Path helpers (operate on a flat recursive file listing)
# --------------------------------------------------------------------------


def _parent(path: str) -> str:
    return path.rsplit('/', 1)[0] if '/' in path else ''


def _join(d: str, name: str) -> str:
    return f'{d}/{name}' if d else name


def _basename(path: str) -> str:
    return path.rsplit('/', 1)[-1]


# --------------------------------------------------------------------------
# package.json / package-manager helpers
# --------------------------------------------------------------------------

_CONFIG_EXTS = ('.js', '.ts', '.mjs', '.cjs')


def _parse_package_json(text: Optional[str]) -> Optional[dict[str, Any]]:
    if not text:
        return None
    try:
        data = json.loads(text)
    except (ValueError, TypeError):
        return None
    return data if isinstance(data, dict) else None


def _all_deps(pkg: dict[str, Any]) -> dict[str, Any]:
    deps: dict[str, Any] = {}
    for key in ('dependencies', 'devDependencies'):
        block = pkg.get(key)
        if isinstance(block, dict):
            deps.update(block)
    return deps


def _detect_pm(fileset: set[str], d: str) -> str:
    """pnpm-lock.yaml→pnpm, yarn.lock→yarn, else npm (§3.1)."""
    if _join(d, 'pnpm-lock.yaml') in fileset:
        return 'pnpm'
    if _join(d, 'yarn.lock') in fileset:
        return 'yarn'
    return 'npm'


def _pm_build_cmd(pm: str) -> str:
    if pm == 'pnpm':
        return 'pnpm install --frozen-lockfile && pnpm run build'
    if pm == 'yarn':
        return 'yarn install --frozen-lockfile && yarn run build'
    return 'npm ci && npm run build'


def _has_config(fileset: set[str], d: str, stem: str) -> bool:
    return any(_join(d, f'{stem}{ext}') in fileset for ext in _CONFIG_EXTS)


# --------------------------------------------------------------------------
# Per-kind classification of a single project dir
# --------------------------------------------------------------------------


def _classify_node_dir(
    fileset: set[str],
    pkg: dict[str, Any],
    d: str,
) -> Optional[WebCandidate]:
    """Classify a directory that holds a package.json into a node-ish kind."""
    deps = _all_deps(pkg)
    scripts = pkg.get('scripts') if isinstance(pkg.get('scripts'), dict) else {}
    build_script = str(scripts.get('build') or '')
    start_script = str(scripts.get('start') or '')
    pm = _detect_pm(fileset, d)
    build_cmd = _pm_build_cmd(pm)

    has_next = 'next' in deps or _has_config(fileset, d, 'next.config')
    has_vite = 'vite' in deps or _has_config(fileset, d, 'vite.config')
    has_cra = 'react-scripts' in deps

    if has_next:
        # Static export (`next export` / output:'export') publishes `out/`;
        # otherwise it is server-rendered → container mode (`.next`).
        is_export = 'export' in build_script
        return WebCandidate(
            kind='next',
            module_dir=d,
            build_cmd=build_cmd,
            output_dir='out' if is_export else '.next',
            host_mode=HOST_STATIC if is_export else HOST_CONTAINER,
            signal_score=_SCORE['next'],
            package_manager=pm,
        )
    if has_vite:
        return WebCandidate(
            kind='vite',
            module_dir=d,
            build_cmd=build_cmd,
            output_dir='dist',
            host_mode=HOST_STATIC,
            signal_score=_SCORE['vite'],
            package_manager=pm,
        )
    if has_cra:
        return WebCandidate(
            kind='cra',
            module_dir=d,
            build_cmd=build_cmd,
            output_dir='build',
            host_mode=HOST_STATIC,
            signal_score=_SCORE['cra'],
            package_manager=pm,
        )
    if build_script and start_script:
        # A generic Node web server (build + start) → container mode.
        return WebCandidate(
            kind='node',
            module_dir=d,
            build_cmd=build_cmd,
            output_dir=None,
            host_mode=HOST_CONTAINER,
            signal_score=_SCORE['node'],
            package_manager=pm,
        )
    return None


def _classify_csproj(text: Optional[str], d: str) -> Optional[WebCandidate]:
    """Classify a *.csproj into Blazor WASM (static) vs. ASP.NET server."""
    body = text or ''
    is_wasm = (
        'BlazorWebAssembly' in body
        or 'Components.WebAssembly' in body
        or 'Microsoft.NET.Sdk.BlazorWebAssembly' in body
    )
    is_web = (
        is_wasm
        or 'Microsoft.NET.Sdk.Web' in body
        or 'Microsoft.AspNetCore' in body
    )
    if not is_web:
        return None
    if is_wasm:
        return WebCandidate(
            kind='blazor_wasm',
            module_dir=d,
            build_cmd='dotnet publish -c Release',
            output_dir='bin/Release/**/wwwroot',
            host_mode=HOST_STATIC,
            signal_score=_SCORE['blazor_wasm'],
        )
    return WebCandidate(
        kind='dotnet',
        module_dir=d,
        build_cmd='dotnet publish -c Release',
        output_dir=None,
        host_mode=HOST_CONTAINER,
        signal_score=_SCORE['dotnet'],
    )


# --------------------------------------------------------------------------
# The probe: walk the tree, classify every web-project root.
# --------------------------------------------------------------------------


def probe_web_candidates(
    paths: Sequence[str],
    client: ProviderClient,
    repo: str,
    provider: str,
    ref: Optional[str],
) -> tuple[list[WebCandidate], list[str]]:
    """Classify every web-project root in the tree (§3.1).

    Returns ``(candidates, negatives)``. ``candidates`` are real installable web
    modules; ``negatives`` are human-readable "why not" hints used only when no
    candidate is found.
    """
    fileset = set(paths)
    candidates: list[WebCandidate] = []
    negatives: list[str] = []

    pkg_dirs = sorted({_parent(p) for p in fileset if _basename(p) == 'package.json'})
    csproj_paths = sorted(p for p in fileset if p.lower().endswith('.csproj'))
    # Dirs that hold an index.html directly (a static-site anchor).
    html_dirs = sorted({_parent(p) for p in fileset if _basename(p) == 'index.html'})

    # Dirs governed by a node project — their bare index.html is NOT a separate
    # static candidate (the build emits the real bundle elsewhere).
    node_dirs: set[str] = set()
    dotnet_dirs: set[str] = set()

    # --- Node / JS frameworks (package.json roots) ------------------------
    for d in pkg_dirs:
        pkg = _parse_package_json(
            client.get_file(repo, provider, ref, _join(d, 'package.json'))
        )
        if pkg is None:
            continue
        node_dirs.add(d)
        cand = _classify_node_dir(fileset, pkg, d)
        if cand is not None:
            candidates.append(cand)
        else:
            negatives.append(
                'Found a package.json with no recognised web build '
                f'(next/vite/cra/build+start) under "{d or "/"}".'
            )

    # --- .NET (Blazor WASM static / ASP.NET server) -----------------------
    for p in csproj_paths:
        d = _parent(p)
        cand = _classify_csproj(client.get_file(repo, provider, ref, p), d)
        if cand is not None:
            dotnet_dirs.add(d)
            candidates.append(cand)

    # --- Static HTML (index.html at a dir or its public/) -----------------
    def _governed(d: str) -> bool:
        for root in node_dirs | dotnet_dirs:
            if d == root or d.startswith(root + '/'):
                return True
        return False

    seen_static: set[str] = set()
    for hd in html_dirs:
        # `public/index.html` belongs to its parent project root.
        module_dir = _parent(hd) if _basename(hd) == 'public' else hd
        if module_dir in seen_static:
            continue
        if _governed(module_dir):
            continue
        output_dir = 'public' if _basename(hd) == 'public' else '.'
        seen_static.add(module_dir)
        candidates.append(
            WebCandidate(
                kind='static',
                module_dir=module_dir,
                build_cmd=None,
                output_dir=output_dir,
                host_mode=HOST_STATIC,
                signal_score=_SCORE['static'],
            )
        )

    # De-dupe by (kind, module_dir), keep highest score; sort strongest-first.
    best_by_key: dict[tuple[str, str], WebCandidate] = {}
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
# Top-level detection (§3.1)
# --------------------------------------------------------------------------

#: A deep tree deeper than this many path segments is ignored (depth cap).
_MAX_DEPTH = 8


def _depth_capped(paths: Sequence[str], max_depth: int) -> list[str]:
    return [p for p in paths if p.count('/') <= max_depth]


def detect_web_installable(
    repo: str,
    provider: str,
    ref: Optional[str],
    client: ProviderClient,
    *,
    max_depth: int = _MAX_DEPTH,
) -> dict[str, Any]:
    """Decide if ``repo`` produces an installable web app (PRD §3.1).

    Returns the contract the Flutter Install button reads::

        {installable, kind, moduleDir, buildCmd, outputDir, hostMode,
         packageManager, candidates[], slugSuggestion, reason,
         languageGateApplied, probed}

    ``installable`` is ``True`` iff at least one §3.1 signature is found
    (file-truth). On false, ``reason`` explains why. The language gate may
    short-circuit the deep probe for an obviously non-web repo
    (``languageGateApplied=True, probed=False``).
    """
    repo = validate_repo(repo)
    provider = validate_provider(provider)

    # cheap language gate.
    try:
        langs = client.get_languages(repo, provider) or {}
    except Exception as exc:  # pragma: no cover - defensive; languages is optional
        logger.warning('web detect: languages fetch failed for %s: %s', repo, exc)
        langs = {}
    if language_gate_skips_probe(langs):
        shown = ', '.join(sorted(str(k) for k in langs)) or 'unknown'
        return {
            'installable': False,
            'kind': None,
            'moduleDir': None,
            'buildCmd': None,
            'outputDir': None,
            'hostMode': None,
            'packageManager': None,
            'candidates': [],
            'slugSuggestion': None,
            'reason': (
                f'Repo languages ({shown}) include no web-buildable language — '
                'not an installable web app.'
            ),
            'languageGateApplied': True,
            'probed': False,
        }

    # file probe (authoritative).
    try:
        raw_paths = client.list_tree(repo, provider, ref) or []
    except Exception as exc:
        raise BuildError(
            'probe_failed',
            f'could not list the repository tree: {exc}',
            status=502,
            stage='detect',
            classified=None,  # infra, not a user-repo error
        )
    paths = _depth_capped([str(p) for p in raw_paths], max_depth)
    candidates, negatives = probe_web_candidates(paths, client, repo, provider, ref)

    if not candidates:
        reason = negatives[0] if negatives else (
            'No installable web app (static HTML, Vite, CRA, Next.js, generic '
            'Node, Blazor WebAssembly, or ASP.NET) was found in the repository.'
        )
        return {
            'installable': False,
            'kind': None,
            'moduleDir': None,
            'buildCmd': None,
            'outputDir': None,
            'hostMode': None,
            'packageManager': None,
            'candidates': [],
            'slugSuggestion': None,
            'reason': reason,
            'languageGateApplied': False,
            'probed': True,
        }

    best = candidates[0]
    return {
        'installable': True,
        'kind': best.kind,
        'moduleDir': best.module_dir,
        'buildCmd': best.build_cmd,
        'outputDir': best.output_dir,
        'hostMode': best.host_mode,
        'packageManager': best.package_manager,
        'candidates': [c.as_dict() for c in candidates],
        'slugSuggestion': suggest_slug(repo, best.module_dir),
        'reason': None,
        'languageGateApplied': False,
        'probed': True,
    }


# --------------------------------------------------------------------------
# Cache key (cached per (repo, ref) — mirrors apk detect)
# --------------------------------------------------------------------------


def web_detect_cache_key(repo: str, provider: str, ref: Optional[str]) -> str:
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
    'WEB_BUILDABLE_LANGS',
    'language_gate_skips_probe',
    'RESERVED_SLUGS',
    'SLUG_MAX_LEN',
    'slugify',
    'suggest_slug',
    'WEB_KINDS',
    'HOST_STATIC',
    'HOST_CONTAINER',
    'WebCandidate',
    'probe_web_candidates',
    'detect_web_installable',
    'web_detect_cache_key',
]
