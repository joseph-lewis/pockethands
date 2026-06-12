"""Pure build+publish flow for the GoCode "Install → Web" pipeline (PRD §3.2/§3.3, T-W3).

This is the web sibling of `apk_build_flow.py`: the FastAPI-free state machine that
clones a user's repo, detects the web project, builds it in the `web-builder`
sandbox container, and PUBLISHES the static bundle into the per-user web-sites
dir. It holds ZERO web-framework imports so it unit-tests on any host (the Mac dev
box has no FastAPI), mirroring how `apk_build_flow.py` backs `routes/apk_build.py`.

What this module owns (PRD §3.2/§3.3, static mode):

* The **per-user path layout** — temp checkout at ``<tmp_root>/<user>/<deployId>/``
  and the published bundle at ``<sites_root>/<user>/<slug>/`` — derived ONLY from
  the JWT ``sub`` the router passes + the validated slug, never from a raw body.
* The **deploy state machine** (:class:`WebDeployJob` + :data:`WebDeployStatus`)
  and the pure orchestration :func:`run_web_deploy_job`:
  clone → detect → build → publish → ready (or ``error`` with a classified hint),
  ALWAYS deleting the temp checkout in a ``finally`` (mirrors apk §3.3).
* A post-clone **web detector** that reuses the well-tested
  :func:`web_detect_flow.probe_web_candidates` against a local-filesystem-backed
  provider client (so the same classification logic drives detect AND build).
* **Static-mode publishing**: copy the build ``outputDir`` (or, for the no-build
  ``static`` kind, the source dir) into the per-user/slug publish dir; container
  -mode kinds (next-SSR / generic node / dotnet-server) detect installable but the
  build returns a classified ``needs_container_mode`` error (PRD §3.3 — static
  mode ships first; container mode is a kind-gated follow-up).
* **Failure classification** (:func:`classify_web_failure`) → ``{kind, hint}`` so
  the phone can show the §3.6 error dialog and seed the "Send to AI" self-heal.

All subprocess work (git clone, the web-builder container) runs through an INJECTED
:class:`WebBuildDeps` seam so the orchestration is unit-testable with a fake runner
+ a temp dir — zero real containers required. The default deps (clone + the
container build) are wired in `routes/web_deploy.py`.
"""
from __future__ import annotations

import logging
import os
import re
import secrets
import shutil
import time
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any, Callable, Optional

# Reuse the apk flow's command-runner + structured error + request validators so
# the web and apk surfaces agree on the result/error contracts.
from openhands.server.routes.apk_build_flow import (
    BuildError,
    CommandResult,
    CommandRunner,
    make_command_runner,
    validate_provider,
    validate_repo,
)
from openhands.server.routes.web_detect_flow import (
    HOST_CONTAINER,
    HOST_STATIC,
    RESERVED_SLUGS,
    ProviderClient,
    WebCandidate,
    probe_web_candidates,
    slugify,
    suggest_slug,
)

logger = logging.getLogger(__name__)


def _fcm_notify(job, kind: str) -> None:
    """Best-effort terminal-state FCM. Never raises; no-op without a token.

    Imports the sender LAZILY so this module still imports clean on hosts
    without ``firebase_admin`` (unit tests). A failing POST can never block a job.
    """
    token = getattr(job, 'fcm_token', None)
    if not token:
        return
    try:
        from openhands.server.routes.deploy import _send_fcm_notification
        _send_fcm_notification(
            fcm_token=token,
            kind=kind,
            job_id=getattr(job, 'deploy_id', None) or getattr(job, 'build_id', ''),
            repo_id=getattr(job, 'repo_id', '') or '',
        )
    except Exception as exc:  # pragma: no cover - never block a job
        logger.warning('FCM notify failed (non-fatal) kind=%s: %s', kind, exc)


# --------------------------------------------------------------------------
# Deploy status + job model (PRD §3.3: clone → detect → build → publish → ready)
# --------------------------------------------------------------------------


class WebDeployStatus:
    """The deploy-job lifecycle. String constants (not an enum) so they serialise
    straight into the SSE/result JSON the Flutter client reads."""

    QUEUED = 'queued'
    CLONING = 'cloning'
    DETECTING = 'detecting'
    BUILDING = 'building'
    PUBLISHING = 'publishing'
    READY = 'ready'
    ERROR = 'error'


#: The ordered stage names the web build sheet renders (PRD §3.3 / T-W7 SSE).
WEB_DEPLOY_STAGES = (
    WebDeployStatus.CLONING,
    WebDeployStatus.DETECTING,
    WebDeployStatus.BUILDING,
    WebDeployStatus.PUBLISHING,
)

#: Terminal states.
_TERMINAL = frozenset({WebDeployStatus.READY, WebDeployStatus.ERROR})

#: 90-day TTL (operator: "only host 90 days"). The actual reaper is T-W9; here we
#: only stamp ``expiresAt`` on the result so the client/registry can show it.
WEB_SITE_TTL_SEC = float(os.getenv('POCKETHANDS_WEB_TTL_SEC', str(90 * 24 * 3600)))


def web_base_domain() -> str:
    """The wildcard base domain published sites live under (``*.<domain>``)."""
    return os.getenv('POCKETHANDS_WEB_BASE_DOMAIN', 'jeltechsolutions.com')


#: Default total web-sites disk cap in GB (operator: "only host 90 days" + a
#: bounded footprint — PRD §2.4). Tune per host via ``POCKETHANDS_WEB_MAX_DISK_GB``.
DEFAULT_WEB_MAX_DISK_GB = 20.0


def web_max_disk_bytes() -> Optional[int]:
    """The total web-sites disk cap in bytes (``POCKETHANDS_WEB_MAX_DISK_GB``).

    PRD §2.4 disk guard: a publish that would push the total published footprint
    over this cap is refused with a classified ``disk_full`` error. A non-positive
    or non-numeric value DISABLES the guard (returns ``None``) — an operator who
    sets ``0`` opts out rather than refusing every build. The default is
    :data:`DEFAULT_WEB_MAX_DISK_GB`.
    """
    raw = os.getenv('POCKETHANDS_WEB_MAX_DISK_GB')
    if raw is None or not raw.strip():
        gb = DEFAULT_WEB_MAX_DISK_GB
    else:
        try:
            gb = float(raw)
        except (TypeError, ValueError):
            logger.warning(
                'web disk guard: invalid POCKETHANDS_WEB_MAX_DISK_GB=%r; '
                'using default %s', raw, DEFAULT_WEB_MAX_DISK_GB
            )
            gb = DEFAULT_WEB_MAX_DISK_GB
    if gb <= 0:
        return None
    return int(gb * (1 << 30))


def disk_guard_exceeded(
    current_bytes: int, incoming_bytes: int, cap_bytes: Optional[int]
) -> bool:
    """True iff publishing ``incoming_bytes`` more would exceed ``cap_bytes``.

    PRD §2.4: the guard trips only when the cap is set (``cap_bytes`` not ``None``)
    AND the existing footprint plus the new bundle would exceed it. ``None`` cap
    (guard disabled) → never trips; a negative ``current_bytes`` (an unknowable
    usage probe) fails OPEN (never blocks) so a transient stat error can't refuse
    every deploy.
    """
    if cap_bytes is None:
        return False
    if current_bytes < 0:
        return False
    return (current_bytes + max(0, incoming_bytes)) > cap_bytes


def web_sites_disk_usage_bytes(root: Optional[Path] = None) -> int:
    """Total bytes used by every published bundle under ``web_sites_root``.

    Best-effort: a stat error on one file is skipped. Returns ``0`` when the root
    does not exist yet (no sites published). Used by the §2.4 disk guard as the
    default "current footprint" probe (injected as a fake in tests).
    """
    base = web_sites_root() if root is None else root
    if not base.exists():
        return 0
    total = 0
    for dirpath, _dirnames, filenames in os.walk(base):
        for name in filenames:
            try:
                total += (Path(dirpath) / name).stat().st_size
            except OSError:
                continue
    return total


@dataclass
class WebDeployJob:
    """One server-side web build+publish, owned by exactly one user (PRD §5).

    ``user_id`` is bound from the JWT ``sub`` at creation and, with ``slug``, is
    the ONLY thing that derives the per-user temp/publish paths — never a raw body.
    """

    deploy_id: str
    user_id: str
    repo: str
    git_provider: str
    slug: str
    ref: Optional[str] = None
    module_dir: str = ''
    # Provenance of this deploy (T-G3): what kicked it off and who. ``trigger``
    # is ``manual`` (POST /web/deploy) or ``git_push`` (the auto-deploy webhook,
    # T-G4); ``actor`` is the user/pusher identity. Defaults preserve the manual
    # path exactly and are NOT surfaced in ``to_public()`` — purely internal
    # metadata the webhook + connection status (T-G7) read.
    trigger: str = 'manual'
    actor: Optional[str] = None
    status: str = WebDeployStatus.QUEUED
    # Result fields (populated as the job progresses / on success).
    kind: Optional[str] = None
    host_mode: Optional[str] = None
    build_cmd: Optional[str] = None
    output_dir: Optional[str] = None
    package_manager: Optional[str] = None
    publish_dir: Optional[str] = None
    url: Optional[str] = None
    file_count: Optional[int] = None
    size: Optional[int] = None
    created_at: Optional[float] = None
    expires_at: Optional[float] = None
    site_ready: bool = False
    # Failure fields (populated on error).
    error_stage: Optional[str] = None
    error_reason: Optional[str] = None
    log_tail: Optional[str] = None
    classified: Optional[dict[str, str]] = None
    # Timing, in milliseconds, per stage (operator's explicit "time it" ask).
    timings_ms: dict[str, int] = field(default_factory=dict)

    def to_public(self) -> dict[str, Any]:
        """The JSON shape the `/result` + final SSE event expose to the phone."""
        out: dict[str, Any] = {
            'deployId': self.deploy_id,
            'status': self.status,
            'repo': self.repo,
            'gitProvider': self.git_provider,
            'ref': self.ref,
            'slug': self.slug,
            'moduleDir': self.module_dir,
            'timingsMs': dict(self.timings_ms),
            'timings': dict(self.timings_ms),
        }
        if self.status == WebDeployStatus.READY:
            out.update(
                {
                    'kind': self.kind,
                    'hostMode': self.host_mode,
                    'buildCmd': self.build_cmd,
                    'outputDir': self.output_dir,
                    'packageManager': self.package_manager,
                    'url': self.url,
                    'publishDir': self.publish_dir,
                    'fileCount': self.file_count,
                    'size': self.size,
                    'createdAt': self.created_at,
                    'expiresAt': self.expires_at,
                }
            )
        elif self.status == WebDeployStatus.ERROR:
            out.update(
                {
                    'kind': self.kind,
                    'stage': self.error_stage,
                    'reason': self.error_reason,
                    'logTail': self.log_tail,
                    'classified': self.classified,
                }
            )
        return out


_DEPLOY_ID_RE = re.compile(r'^[0-9a-f]{24}$')


def new_deploy_id() -> str:
    """A 24-hex-char opaque deploy id (server-minted, never client-supplied)."""
    return secrets.token_hex(12)


def is_valid_deploy_id(deploy_id: str) -> bool:
    return bool(_DEPLOY_ID_RE.match(deploy_id or ''))


# --------------------------------------------------------------------------
# Slug validation (the FULL allocation/collision/registry logic is T-W4; here we
# only normalise + reject a reserved name so a deploy can never publish under
# `api`/`oh`/etc. while the registry leg is still pending).
# --------------------------------------------------------------------------


def normalize_slug(slug: Optional[str], *, repo: str = '', module_dir: str = '') -> str:
    """Normalise a requested slug, or derive one from the repo (PRD §2.3).

    Slugifies the request (``[a-z0-9-]``, ≤30 chars); when absent/blank, derives a
    suggestion from the repo/module name. Raises ``invalid_slug`` for an empty
    result or a reserved name (the seed denylist — T-W4 folds in the live Caddy
    hosts + collision auto-suffix).
    """
    candidate = slugify(slug) if slug else ''
    if not candidate:
        candidate = suggest_slug(repo, module_dir) or ''
    if not candidate:
        raise BuildError(
            'invalid_slug',
            'could not derive a valid slug from the request',
            status=422,
            stage='request',
        )
    if candidate in RESERVED_SLUGS:
        raise BuildError(
            'invalid_slug',
            f'"{candidate}" is a reserved name; choose another',
            status=409,
            stage='request',
        )
    return candidate


# --------------------------------------------------------------------------
# Per-user path layout (PRD §3.3) — derived ONLY from user_id + slug/deploy_id.
# --------------------------------------------------------------------------


def web_tmp_root() -> Path:
    """Base for per-user temp checkouts (``POCKETHANDS_WEB_TMP_ROOT``)."""
    return Path(os.getenv('POCKETHANDS_WEB_TMP_ROOT', '/tmp/web'))


def web_sites_root() -> Path:
    """Base for published static bundles (``POCKETHANDS_WEB_SITES_ROOT``)."""
    return Path(os.getenv('POCKETHANDS_WEB_SITES_ROOT', '/home/claude/web-sites'))


def _safe_segment(value: str, *, what: str) -> str:
    """A filesystem-safe directory name — any separator collapses to ``_`` so a
    hostile user id / slug can never escape its root."""
    seg = re.sub(r'[^A-Za-z0-9._-]', '_', (value or '').strip())
    if not seg or seg in {'.', '..'}:
        raise BuildError(
            'invalid_request', f'empty/invalid {what}', status=422, stage='request'
        )
    return seg


def checkout_dir(user_id: str, deploy_id: str) -> Path:
    return web_tmp_root() / _safe_segment(user_id, what='user identity') / deploy_id


def publish_dir(user_id: str, slug: str) -> Path:
    return (
        web_sites_root()
        / _safe_segment(user_id, what='user identity')
        / _safe_segment(slug, what='slug')
    )


def site_url(slug: str) -> str:
    return f'https://{slug}.{web_base_domain()}'


# --------------------------------------------------------------------------
# Post-clone web detection (reuse the T-W1 probe against the local checkout).
# --------------------------------------------------------------------------

#: Dirs never walked when listing the checkout tree (vendored / VCS noise).
_WALK_SKIP_DIRS = frozenset({'.git', 'node_modules', '.next', 'dist', 'build', 'bin', 'obj'})
#: A deep tree deeper than this many path segments is ignored (depth cap).
_MAX_DEPTH = 8


def _list_checkout_paths(checkout: Path) -> list[str]:
    """Walk ``checkout`` → repo-relative POSIX blob paths (vendored dirs skipped)."""
    out: list[str] = []
    root = checkout.resolve()
    for dirpath, dirnames, filenames in os.walk(root):
        dirnames[:] = [d for d in dirnames if d not in _WALK_SKIP_DIRS]
        rel_dir = os.path.relpath(dirpath, root)
        for name in filenames:
            rel = name if rel_dir == '.' else f'{rel_dir}/{name}'
            rel = rel.replace(os.sep, '/')
            if rel.count('/') <= _MAX_DEPTH:
                out.append(rel)
    return out


def _local_provider_client(checkout: Path) -> ProviderClient:
    """A :class:`ProviderClient` backed by the local checkout so the T-W1 probe
    classifies an already-cloned tree (no network)."""
    root = checkout.resolve()

    def _list_tree(_repo, _provider, _ref):
        return _list_checkout_paths(checkout)

    def _get_file(_repo, _provider, _ref, path):
        target = (root / path).resolve()
        if not str(target).startswith(str(root)):  # traversal guard
            return None
        try:
            return target.read_text(encoding='utf-8', errors='replace')[:200_000]
        except OSError:
            return None

    return ProviderClient(
        list_tree=_list_tree, get_languages=lambda _r, _p: {}, get_file=_get_file
    )


def detect_web_in_checkout(checkout: Path, module_dir: str = '') -> WebCandidate:
    """Classify the cloned tree, returning the chosen :class:`WebCandidate`.

    When ``module_dir`` is given, the candidate rooted there is selected (a
    monorepo sub-app the user picked); otherwise the strongest candidate wins.
    Raises ``not_installable`` (a classified repo error) when no web project is
    found at the requested location.
    """
    client = _local_provider_client(checkout)
    candidates, negatives = probe_web_candidates(
        _list_checkout_paths(checkout), client, 'local/checkout', 'github', None
    )
    if not candidates:
        reason = negatives[0] if negatives else (
            'No installable web app (static HTML, Vite, CRA, Next.js, generic '
            'Node, Blazor WebAssembly, or ASP.NET) was found in the repository.'
        )
        raise BuildError(
            'not_installable', reason, status=422, stage='detecting',
            classified={'kind': 'not_installable',
                        'hint': 'This repo does not appear to produce a web app.'},
        )
    want = (module_dir or '').strip('/')
    if want:
        for c in candidates:
            if c.module_dir.strip('/') == want:
                return c
        raise BuildError(
            'not_installable',
            f'no installable web app at module "{want}"',
            status=422, stage='detecting',
            classified={'kind': 'not_installable',
                        'hint': f'No web project found under "{want}".'},
        )
    return candidates[0]


# --------------------------------------------------------------------------
# Build-output locator (resolve the produced bundle dir on disk).
# --------------------------------------------------------------------------

#: Locate the published output dir on disk. Default resolves the candidate's
#: outputDir under the module; injected in tests.
OutputLocator = Callable[[Path, str, Optional[str]], Optional[Path]]


def default_output_locator(
    checkout: Path, module_dir: str, output_dir: Optional[str]
) -> Optional[Path]:
    """Resolve the build output dir on disk for a static-mode publish.

    ``output_dir`` is the candidate's relative output (``dist`` / ``build`` /
    ``out`` / ``public`` / ``.`` / a Blazor ``bin/Release/**/wwwroot`` glob),
    resolved under ``<checkout>/<module_dir>``. Returns the first existing match,
    or ``None`` (the flow then raises ``output_not_found``). Always stays inside
    the checkout (traversal guard).
    """
    base = (checkout / module_dir) if module_dir else checkout
    base = base.resolve()
    checkout_root = checkout.resolve()
    if not str(base).startswith(str(checkout_root)):
        return None
    rel = (output_dir or '.').strip('/') or '.'
    if '*' in rel:  # glob (Blazor wwwroot lives under a TFM-named dir)
        matches = sorted(
            (p for p in base.glob(rel) if p.is_dir()),
            key=lambda p: p.stat().st_mtime if p.exists() else 0,
            reverse=True,
        )
        return matches[0] if matches else None
    candidate = (base / rel).resolve()
    if not str(candidate).startswith(str(checkout_root)):
        return None
    return candidate if candidate.is_dir() else None


def _count_tree(path: Path) -> tuple[int, int]:
    """Return ``(file_count, total_bytes)`` for the published tree."""
    files = 0
    size = 0
    for dirpath, _dirnames, filenames in os.walk(path):
        for name in filenames:
            fp = Path(dirpath) / name
            try:
                size += fp.stat().st_size
                files += 1
            except OSError:
                continue
    return files, size


def _has_index_html(path: Path) -> bool:
    return (path / 'index.html').is_file()


#: VCS/noise dirs never copied into a published bundle (the `static` kind copies
#: the repo root, so `.git/` would otherwise leak into the public site).
_PUBLISH_EXCLUDE = ('.git', '.gitignore', '.gitattributes', '.hg', '.svn')


# --------------------------------------------------------------------------
# Failure classification (PRD §3.6) — repo/setup errors the agent can fix.
# --------------------------------------------------------------------------

#: Ordered (regex, kind, hint) — first match wins. Conservative; an unmatched
#: failure is ``unknown`` (still user-fixable — the agent reads the log tail).
_CLASSIFIERS: tuple[tuple[re.Pattern[str], str, str], ...] = (
    (re.compile(r'Missing script: ["\']?build|npm ERR! missing script', re.I),
     'no_build_script',
     'The project has no "build" script to run.'),
    (re.compile(r'ERESOLVE|peer dep|Conflicting peer dependency', re.I),
     'peer_dep_conflict',
     'npm could not resolve conflicting peer dependencies.'),
    (re.compile(r'npm ERR! 404|Not Found - GET .*registry|404 Not Found.*npm', re.I),
     'missing_dep',
     'A dependency could not be found in the registry.'),
    (re.compile(r'Cannot find module|Module not found|Could not resolve', re.I),
     'missing_dep',
     'A required module could not be resolved.'),
    (re.compile(r'frozen-lockfile|lockfile .* (?:out of date|outdated)|'
                r'ERR_PNPM_OUTDATED_LOCKFILE|lockfileVersion', re.I),
     'lockfile_mismatch',
     'The lockfile is out of date with package.json.'),
    (re.compile(r'JavaScript heap out of memory|FATAL ERROR:.*heap', re.I),
     'out_of_memory',
     'The build ran out of memory.'),
    (re.compile(r'Unsupported engine|engine "node"|required: \{ node|'
                r'EBADENGINE', re.I),
     'node_version',
     'The project pins a Node version the build image does not match.'),
    (re.compile(r'error NETSDK|A compatible \.NET SDK|requires .NET|'
                r'framework .* was not found', re.I),
     'dotnet_version',
     'The project pins a .NET SDK the build image does not match.'),
    (re.compile(r'error CS\d+|error TS\d+|Type error:|Compilation failed', re.I),
     'compile_error',
     'The project failed to compile.'),
)


def classify_web_failure(stage: str, log_tail: str) -> dict[str, str]:
    """Map a build log tail to ``{kind, hint}`` for the §3.6 dialog/Send-to-AI."""
    text = log_tail or ''
    for pattern, kind, hint in _CLASSIFIERS:
        if pattern.search(text):
            return {'kind': kind, 'hint': hint}
    return {
        'kind': 'unknown',
        'hint': 'The build failed; see the log for details.',
    }


def _log_tail(text: str, *, lines: int = 80) -> str:
    parts = (text or '').splitlines()
    return '\n'.join(parts[-lines:])


# --------------------------------------------------------------------------
# Build+publish orchestration (PRD §3.2/§3.3). PURE w.r.t. injected callables.
# --------------------------------------------------------------------------


@dataclass
class WebBuildDeps:
    """The injected seams `run_web_deploy_job` drives. Tests pass fakes;
    production wires real subprocess-backed callables (`routes/web_deploy.py`)."""

    run: CommandRunner
    #: clone(repo, provider, ref, dest) → CommandResult. Carries the user's token.
    clone: Callable[[str, str, Optional[str], Path], CommandResult]
    #: build(kind, checkout, module_dir, build_cmd) → CommandResult (web-builder).
    build: Callable[[str, Path, str, str], CommandResult]
    locate_output: OutputLocator = default_output_locator
    monotonic: Callable[[], float] = time.monotonic
    wall_clock: Callable[[], float] = time.time
    #: Current total bytes used by published bundles (PRD §2.4 disk guard); the
    #: default walks ``web_sites_root``. Tests inject a fake to exercise the cap.
    disk_usage: Callable[[], int] = web_sites_disk_usage_bytes
    #: The total disk cap in bytes, or ``None`` to disable the guard. Default reads
    #: ``POCKETHANDS_WEB_MAX_DISK_GB`` lazily (so the env can be set per-test).
    disk_cap_bytes: Optional[Callable[[], Optional[int]]] = web_max_disk_bytes


def run_web_deploy_job(
    job: WebDeployJob,
    deps: WebBuildDeps,
    *,
    emit: Callable[[dict[str, Any]], None] = lambda _e: None,
) -> WebDeployJob:
    """Drive one web deploy to a terminal state (PRD §3.2/§3.3). NEVER raises —
    every failure is captured into ``job`` (status=error, classified) so the caller
    can stream it. The temp checkout is ALWAYS deleted in the ``finally``.

    ``emit`` receives one dict per stage transition (``{stage, status, ...}``) so
    the router can fan it out over SSE. Timings are recorded per stage in ms.
    """
    checkout = checkout_dir(job.user_id, job.deploy_id)
    dest = publish_dir(job.user_id, job.slug)

    def _stage(name: str, started: float) -> None:
        job.timings_ms[name] = int((deps.monotonic() - started) * 1000)

    def _enter(status: str) -> float:
        job.status = status
        emit({'stage': status, 'status': status})
        return deps.monotonic()

    try:
        # 1. clone --------------------------------------------------------
        t = _enter(WebDeployStatus.CLONING)
        checkout.parent.mkdir(parents=True, exist_ok=True)
        res = deps.clone(job.repo, job.git_provider, job.ref, checkout)
        if res.code != 0:
            raise BuildError(
                'clone_failed',
                _log_tail(res.stderr or res.stdout) or 'git clone failed',
                stage=WebDeployStatus.CLONING,
                classified={'kind': 'clone_failed',
                            'hint': 'Could not clone the repo at that ref.'},
            )
        _stage(WebDeployStatus.CLONING, t)

        # 2. detect web project ------------------------------------------
        t = _enter(WebDeployStatus.DETECTING)
        cand = detect_web_in_checkout(checkout, job.module_dir)
        job.kind = cand.kind
        job.module_dir = cand.module_dir
        job.host_mode = cand.host_mode
        job.build_cmd = cand.build_cmd
        job.output_dir = cand.output_dir
        job.package_manager = cand.package_manager
        _stage(WebDeployStatus.DETECTING, t)

        # Static mode only for v1: container-mode kinds (next-SSR / generic node
        # / dotnet-server) detect installable but cannot publish yet (PRD §3.3).
        if cand.host_mode != HOST_STATIC:
            raise BuildError(
                'needs_container_mode',
                f'the "{cand.kind}" kind is server-rendered and needs container '
                'mode, which is not enabled yet (static mode ships first)',
                status=422,
                stage=WebDeployStatus.DETECTING,
                classified={
                    'kind': 'needs_container_mode',
                    'hint': 'This project is server-rendered; container hosting '
                            'is a follow-up. A static export would deploy today.',
                },
            )

        # 3. build (skipped for the no-build `static` kind) ---------------
        if job.build_cmd:
            t = _enter(WebDeployStatus.BUILDING)
            res = deps.build(job.kind, checkout, job.module_dir, job.build_cmd)
            if res.code != 0:
                tail = _log_tail((res.stdout or '') + '\n' + (res.stderr or ''))
                raise BuildError(
                    'build_failed', 'the web build failed',
                    stage=WebDeployStatus.BUILDING,
                    classified=classify_web_failure(WebDeployStatus.BUILDING, tail),
                )
            _stage(WebDeployStatus.BUILDING, t)

        # 4. locate the built bundle -------------------------------------
        output = deps.locate_output(checkout, job.module_dir, job.output_dir)
        if output is None or not output.is_dir():
            raise BuildError(
                'output_not_found',
                'the build finished but produced no output directory '
                f'({job.output_dir!r})',
                stage=WebDeployStatus.BUILDING,
                classified={'kind': 'output_not_found',
                            'hint': 'The build produced no publishable bundle.'},
            )
        if not _has_index_html(output):
            raise BuildError(
                'no_index_html',
                f'the published bundle has no index.html at {job.output_dir!r}',
                stage=WebDeployStatus.PUBLISHING,
                classified={'kind': 'no_index_html',
                            'hint': 'A web bundle must contain an index.html.'},
            )

        # 4b. disk guard (PRD §2.4) — refuse a publish that would push the total
        # published footprint over POCKETHANDS_WEB_MAX_DISK_GB. This is an
        # OPERATOR concern, NOT a repo/setup error, so it raises with
        # ``classified=None`` (status 507) — the §3.6 Send-to-AI gate keys off a
        # non-empty classified kind, so a disk_full error shows the dialog WITHOUT
        # the "Send to AI" button (mirrors the apk low_disk boundary). A re-deploy
        # of an existing slug overwrites in place, but the cap is checked against
        # the whole footprint conservatively (the old bundle is removed only at
        # copy time) — refusing slightly early is the safe direction for a cap.
        cap = deps.disk_cap_bytes() if deps.disk_cap_bytes is not None else None
        if cap is not None:
            _, incoming_bytes = _count_tree(output)
            try:
                current = deps.disk_usage()
            except Exception:  # noqa: BLE001 — an unknowable usage probe fails OPEN
                current = -1
            if disk_guard_exceeded(current, incoming_bytes, cap):
                raise BuildError(
                    'disk_full',
                    'the web hosting service is out of space '
                    f'({current // (1 << 20)}MB used + '
                    f'{incoming_bytes // (1 << 20)}MB new exceeds the '
                    f'{cap // (1 << 20)}MB cap) — please try again later',
                    status=507,
                    stage=WebDeployStatus.PUBLISHING,
                    classified=None,
                )

        # 5. publish — copy the bundle into the per-user/slug site dir ----
        # Exclude VCS metadata: the no-build `static` kind publishes the repo root
        # (outputDir='.'), so a naive copy would leak `.git/` into the publicly
        # served bundle (found by the T-W3 live deploy of octocat/Spoon-Knife). The
        # built kinds (dist/build/out) never contain these, so the ignore is a
        # harmless no-op there.
        t = _enter(WebDeployStatus.PUBLISHING)
        if dest.exists():
            shutil.rmtree(dest, ignore_errors=True)
        dest.parent.mkdir(parents=True, exist_ok=True)
        shutil.copytree(output, dest, ignore=shutil.ignore_patterns(*_PUBLISH_EXCLUDE))
        job.file_count, job.size = _count_tree(dest)
        job.publish_dir = str(dest)
        job.created_at = deps.wall_clock()
        job.expires_at = job.created_at + WEB_SITE_TTL_SEC
        job.url = site_url(job.slug)
        job.site_ready = True
        _stage(WebDeployStatus.PUBLISHING, t)

        job.status = WebDeployStatus.READY
        emit({'stage': WebDeployStatus.READY, 'status': WebDeployStatus.READY,
              **job.to_public()})
        _fcm_notify(job, 'deploy_done')
        return job

    except BuildError as exc:
        job.status = WebDeployStatus.ERROR
        job.error_stage = exc.stage
        job.error_reason = exc.reason
        job.log_tail = exc.detail
        job.classified = exc.classified
        emit({'stage': WebDeployStatus.ERROR, 'status': WebDeployStatus.ERROR,
              **job.to_public()})
        _fcm_notify(job, 'deploy_failed')
        return job
    except Exception as exc:  # pragma: no cover - defensive catch-all
        logger.exception('web deploy %s crashed', job.deploy_id)
        job.status = WebDeployStatus.ERROR
        job.error_stage = job.status
        job.error_reason = 'internal_error'
        job.log_tail = str(exc)
        job.classified = None
        emit({'stage': WebDeployStatus.ERROR, 'status': WebDeployStatus.ERROR,
              **job.to_public()})
        _fcm_notify(job, 'deploy_failed')
        return job
    finally:
        # ALWAYS delete the temp checkout (success OR failure) — PRD §3.3.
        shutil.rmtree(checkout, ignore_errors=True)


__all__ = [
    'WebDeployStatus',
    'WEB_DEPLOY_STAGES',
    'WEB_SITE_TTL_SEC',
    'web_base_domain',
    'web_max_disk_bytes',
    'disk_guard_exceeded',
    'web_sites_disk_usage_bytes',
    'DEFAULT_WEB_MAX_DISK_GB',
    'WebDeployJob',
    'WebBuildDeps',
    'new_deploy_id',
    'is_valid_deploy_id',
    'normalize_slug',
    'web_tmp_root',
    'web_sites_root',
    'checkout_dir',
    'publish_dir',
    'site_url',
    'detect_web_in_checkout',
    'default_output_locator',
    'classify_web_failure',
    'run_web_deploy_job',
    'make_command_runner',
]
