"""Pure build-job flow for the `/api/v1/apk/*` endpoints (PRD §2, §3.1, T-IA2).

This module holds ZERO web-framework imports so it is unit-testable on any host
(the Mac dev box has no FastAPI), mirroring how `git_ops_flow.py` holds the git
logic `routes/git_ops.py` exposes and `ralph_synthesis.py` holds the logic
`routes/ralph.py` exposes. The FastAPI surface lives in `routes/apk_build.py`,
which imports everything here.

What this module owns (the "server acts as a middle-man build farm" of PRD §2):

* The **per-user path layout** — temp checkout at ``<tmp_root>/<user>/<buildId>/``
  and the output APK at ``<out_root>/<user>/<buildId>.apk`` — derived ONLY from
  the JWT ``sub`` the router passes, never from a request body (PRD §5).
* The **build state machine** (:class:`BuildJob` + :data:`BuildStatus`) and the
  pure orchestration :func:`run_build_job`: clone → detect type → ensure the
  server-held installer keystore → build a RELEASE apk in the SDK builder
  container → locate + sign + sha256 the apk → stash it → and ALWAYS delete the
  temp checkout in a ``finally`` (PRD §2 steps 1-7, §3.3 "always-clean teardown").
* A minimal post-clone **type detector** (flutter | gradle) — the deep,
  provider-API, multi-module detection probe is a separate task (T-IA4); here we
  only need to pick the right builder for an already-cloned tree.
* **Failure classification** (:func:`classify_failure`) → ``{kind, hint}`` so the
  phone can show the §3.6 error dialog and seed the "Send to AI" self-heal.

All subprocess work (git clone, the builder container, keytool, apksigner) runs
through an INJECTED :data:`CommandRunner` seam so the orchestration is unit
-testable with a fake runner + a temp dir — zero real containers required. The
default runner shells out with a fixed argv list (never a shell), mirroring
`git_ops_flow.make_git_runner`.
"""
from __future__ import annotations

import hashlib
import logging
import os
import re
import secrets
import shutil
import subprocess  # noqa: S404 — tools invoked with fixed argv lists, never a shell
import time
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any, Callable, Optional, Sequence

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
            job_id=getattr(job, 'build_id', None) or getattr(job, 'deploy_id', ''),
            repo_id=getattr(job, 'repo_id', '') or '',
        )
    except Exception as exc:  # pragma: no cover - never block a job
        logger.warning('FCM notify failed (non-fatal) kind=%s: %s', kind, exc)


# --------------------------------------------------------------------------
# Command runner seam (injected with a fake in tests; defaults to subprocess).
# Mirrors `git_ops_flow.GitRunner` so the two surfaces agree on the result
# contract: the runner NEVER raises — a spawn failure maps to ``code=127`` — so
# the flow can treat "tool missing" as a structured error rather than blowing up.
# --------------------------------------------------------------------------


@dataclass(frozen=True)
class CommandResult:
    """Result of one command invocation. ``code`` is the process exit code (or
    ``127`` if the spawn itself failed)."""

    code: int
    stdout: str = ''
    stderr: str = ''


#: Runs ``argv`` in ``cwd`` (or the current dir) and captures output. Injected.
CommandRunner = Callable[[Sequence[str], Optional[str]], CommandResult]


def make_command_runner(*, timeout_sec: int = 1800) -> CommandRunner:
    """Default command runner: run ``argv`` (fixed list, no shell) and capture.

    NEVER raises — a spawn failure (tool not on PATH, cwd gone) resolves to
    ``code=127`` and a timeout to ``code=124`` so the flow degrades to a
    structured error instead of bubbling an exception into the request handler.
    """

    def _run(argv: Sequence[str], cwd: Optional[str] = None) -> CommandResult:
        # A bad/expired token or an interactive git prompt (username/password,
        # host-key confirmation) has no tty to answer on a server, so git would
        # otherwise BLOCK indefinitely even though we pass a `timeout_sec` to
        # subprocess.run — some prompts read from a pty-less stdin that never
        # raises TimeoutExpired cleanly on all platforms. Force git to fail fast
        # instead of prompting (`GIT_TERMINAL_PROMPT=0`), and explicitly close
        # stdin so nothing can wait on input. This is additive to every
        # subprocess this runner launches (docker build too — harmless there).
        env = dict(os.environ)
        env['GIT_TERMINAL_PROMPT'] = '0'
        try:
            proc = subprocess.run(  # noqa: S603 — fixed argv, no shell, trusted tools
                list(argv),
                cwd=cwd,
                capture_output=True,
                text=True,
                check=False,
                timeout=timeout_sec,
                env=env,
                stdin=subprocess.DEVNULL,
            )
        except subprocess.TimeoutExpired as exc:
            return CommandResult(code=124, stdout='', stderr=f'timeout: {exc}')
        except (OSError, ValueError) as exc:
            return CommandResult(code=127, stdout='', stderr=str(exc))
        return CommandResult(
            code=proc.returncode, stdout=proc.stdout, stderr=proc.stderr
        )

    return _run


# --------------------------------------------------------------------------
# Structured error (mirrors git_ops_flow.GitOpError)
# --------------------------------------------------------------------------


class BuildError(Exception):
    """A build-level failure carrying a ``{reason, detail}`` contract.

    ``status`` is the HTTP status the router emits. ``stage`` and ``classified``
    are carried so the router can surface the §3.6 error dialog payload. A
    ``classified`` of ``None`` means "infra error" (NOT shown to the user's AI —
    PRD §3.6 boundary); a dict means a repo/setup error the agent can plausibly
    fix.
    """

    def __init__(
        self,
        reason: str,
        detail: str,
        *,
        status: int = 422,
        stage: str = 'unknown',
        classified: Optional[dict[str, str]] = None,
    ) -> None:
        super().__init__(f'{reason}: {detail}')
        self.reason = reason
        self.detail = detail
        self.status = status
        self.stage = stage
        self.classified = classified


# --------------------------------------------------------------------------
# Build status + job model
# --------------------------------------------------------------------------


class BuildStatus:
    """The build-job lifecycle (PRD §2). String constants (not an enum) so they
    serialise straight into the SSE/result JSON the Flutter client reads."""

    QUEUED = 'queued'
    CLONING = 'cloning'
    DETECTING = 'detecting'
    BUILDING = 'building'
    SIGNING = 'signing'
    STASHING = 'stashing'
    OK = 'ok'
    ERROR = 'error'


#: The ordered stage names the build sheet renders (PRD §2 / T-IA6 timer).
BUILD_STAGES = (
    BuildStatus.CLONING,
    BuildStatus.DETECTING,
    BuildStatus.BUILDING,
    BuildStatus.SIGNING,
    BuildStatus.STASHING,
)

#: Terminal states.
_TERMINAL = frozenset({BuildStatus.OK, BuildStatus.ERROR})


@dataclass
class BuildJob:
    """One server-side APK build, owned by exactly one user (PRD §5 isolation).

    ``user_id`` is bound from the JWT ``sub`` at creation and is the ONLY thing
    that derives the per-user temp/out paths — never the request body. ``repo``,
    ``git_provider`` and ``ref`` are the validated request inputs.
    """

    build_id: str
    user_id: str
    repo: str
    git_provider: str
    ref: Optional[str] = None
    fcm_token: Optional[str] = None
    repo_id: Optional[str] = None
    #: Flavour/product-flavour key (e.g. "staging"), or None for a single-flavour
    #: repo (PRD S3). Drives `--flavor`/`assemble<Flavour>Release` + the apk
    #: locator's flavour-specific output path.
    flavour: Optional[str] = None
    #: Optional Dart entrypoint override (flutter `-t lib/main_<f>.dart`).
    entrypoint: Optional[str] = None
    status: str = BuildStatus.QUEUED
    # Result fields (populated on success).
    kind: Optional[str] = None
    module_dir: str = ''
    package_id: Optional[str] = None
    version_name: Optional[str] = None
    version_code: Optional[int] = None
    sha256: Optional[str] = None
    size: Optional[int] = None
    apk_ready: bool = False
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
            'buildId': self.build_id,
            'status': self.status,
            'repo': self.repo,
            'gitProvider': self.git_provider,
            'ref': self.ref,
            'flavour': self.flavour,
            'timingsMs': dict(self.timings_ms),
            'timings': dict(self.timings_ms),
        }
        if self.status == BuildStatus.OK:
            out.update(
                {
                    'kind': self.kind,
                    'moduleDir': self.module_dir,
                    'packageId': self.package_id,
                    'versionName': self.version_name,
                    'versionCode': self.version_code,
                    'sha256': self.sha256,
                    'size': self.size,
                    'apkUrl': f'/api/v1/apk/build/{self.build_id}/apk',
                }
            )
        elif self.status == BuildStatus.ERROR:
            out.update(
                {
                    'stage': self.error_stage,
                    'reason': self.error_reason,
                    'logTail': self.log_tail,
                    'classified': self.classified,
                }
            )
        return out


_BUILD_ID_RE = re.compile(r'^[0-9a-f]{24}$')


def new_build_id() -> str:
    """A 24-hex-char opaque build id (server-minted, never client-supplied)."""
    return secrets.token_hex(12)


def is_valid_build_id(build_id: str) -> bool:
    return bool(_BUILD_ID_RE.match(build_id or ''))


# --------------------------------------------------------------------------
# Request validation
# --------------------------------------------------------------------------

#: ``owner/name`` (GitHub) or ``group/sub/name`` (GitLab) — no traversal, no
#: scheme, no whitespace. Keeps a hostile ``repo`` out of the clone argv + paths.
_REPO_RE = re.compile(r'^[A-Za-z0-9._-]+(?:/[A-Za-z0-9._-]+)+$')
_VALID_PROVIDERS = frozenset({'github', 'gitlab'})


def validate_repo(repo: str) -> str:
    repo = (repo or '').strip()
    if not _REPO_RE.match(repo) or '..' in repo:
        raise BuildError(
            'invalid_request',
            'repo must look like "owner/name" (no scheme, no "..")',
            status=422,
            stage='request',
        )
    return repo


def validate_provider(provider: str) -> str:
    provider = (provider or '').strip().lower()
    if provider not in _VALID_PROVIDERS:
        raise BuildError(
            'invalid_request',
            f'gitProvider must be one of {sorted(_VALID_PROVIDERS)}',
            status=422,
            stage='request',
        )
    return provider


# --------------------------------------------------------------------------
# Per-user path layout (PRD §3.3) — derived ONLY from user_id + build_id.
# --------------------------------------------------------------------------


def tmp_root() -> Path:
    """Base for per-user temp checkouts (``POCKETHANDS_APK_TMP_ROOT``)."""
    return Path(os.getenv('POCKETHANDS_APK_TMP_ROOT', '/tmp/apk'))


def out_root() -> Path:
    """Base for stashed output APKs (``POCKETHANDS_APK_OUT_ROOT``)."""
    return Path(os.getenv('POCKETHANDS_APK_OUT_ROOT', '/var/apk-out'))


def _safe_user_segment(user_id: str) -> str:
    """A filesystem-safe directory name for ``github:<id>`` — the colon and any
    other separator collapse to ``_`` so the JWT sub can never escape its root."""
    seg = re.sub(r'[^A-Za-z0-9._-]', '_', (user_id or '').strip())
    if not seg or seg in {'.', '..'}:
        raise BuildError(
            'invalid_user', 'empty/invalid user identity', status=401, stage='auth'
        )
    return seg


def checkout_dir(user_id: str, build_id: str) -> Path:
    return tmp_root() / _safe_user_segment(user_id) / build_id


def output_apk_path(user_id: str, build_id: str) -> Path:
    return out_root() / _safe_user_segment(user_id) / f'{build_id}.apk'


# --------------------------------------------------------------------------
# Scale, cleanup & disk pressure (PRD §3.3, T-IA8) — all pure + unit-testable.
# The bounded build worker pool + per-user 1-in-flight cap live in the router
# (`apk_build.py`, on the asyncio loop); the TTL reaper and the df-style low
# -space guard live HERE so they stay FastAPI-free and testable with a temp dir.
# --------------------------------------------------------------------------


def output_ttl_sec() -> float:
    """TTL for a stashed output APK before the reaper sweeps it (default 24h)."""
    return float(os.getenv('POCKETHANDS_APK_OUT_TTL_SEC', str(24 * 3600)))


def min_free_bytes() -> int:
    """Low-space threshold below which new builds are refused (default 2 GB).

    Read as megabytes from ``POCKETHANDS_APK_MIN_FREE_MB`` so the deploy runbook
    can tune it per host without recomputing bytes."""
    return int(os.getenv('POCKETHANDS_APK_MIN_FREE_MB', '2048')) * (1 << 20)


def disk_free_bytes(path: Path) -> int:
    """Free bytes on the filesystem that holds ``path`` (the programmatic ``df``).

    Walks up to the nearest EXISTING parent so a not-yet-created out-root still
    reports its eventual filesystem's free space. Returns ``-1`` if the space
    cannot be determined (the guard then fails OPEN — a transient stat error must
    never block every build)."""
    probe = path
    while not probe.exists():
        if probe.parent == probe:  # reached the filesystem root
            break
        probe = probe.parent
    try:
        return shutil.disk_usage(str(probe)).free
    except OSError:  # pragma: no cover - exotic filesystem / race
        return -1


def check_disk_space(*, out_path: Path, min_free: Optional[int] = None) -> None:
    """Refuse a new build under low disk (PRD §3.3 ``df_h`` guard).

    Raises an INFRA :class:`BuildError` (HTTP 507, ``classified=None`` so it is an
    operator concern and is NOT sent to the user's AI — §3.6 boundary) when the
    free space on the output filesystem is below the threshold. Fails OPEN when
    free space is unknown (``disk_free_bytes`` returned ``-1``)."""
    threshold = min_free_bytes() if min_free is None else min_free
    free = disk_free_bytes(out_path)
    if free < 0:
        return  # couldn't stat — don't block builds on a transient error
    if free < threshold:
        raise BuildError(
            'low_disk',
            f'the build service is low on disk ({free // (1 << 20)}MB free, '
            f'needs {threshold // (1 << 20)}MB) — please try again later',
            status=507,
            stage='request',
            classified=None,
        )


def reap_output_apks(
    *,
    now: float,
    ttl_sec: Optional[float] = None,
    root: Optional[Path] = None,
) -> dict[str, int]:
    """Delete stashed output APKs older than the TTL (PRD §3.3 periodic sweep).

    Walks ``<out_root>/<user>/*.apk`` and unlinks any file whose mtime is older
    than ``now - ttl``; prunes a user dir that becomes empty. ``now`` is a
    wall-clock timestamp (``time.time()``) so it compares against ``st_mtime``.
    NEVER raises — a stat/unlink failure on one file is skipped so the sweep is
    always best-effort. Returns ``{reaped, freed_bytes}``."""
    base = out_root() if root is None else root
    ttl = output_ttl_sec() if ttl_sec is None else ttl_sec
    reaped = 0
    freed = 0
    if not base.exists():
        return {'reaped': 0, 'freed_bytes': 0}
    cutoff = now - ttl
    for user_dir in base.iterdir():
        if not user_dir.is_dir():
            continue
        for apk in user_dir.glob('*.apk'):
            try:
                st = apk.stat()
            except OSError:
                continue
            if st.st_mtime <= cutoff:
                try:
                    apk.unlink()
                except OSError:
                    continue
                reaped += 1
                freed += st.st_size
        # Prune a now-empty per-user dir so the out-root doesn't accrete dirs.
        try:
            if not any(user_dir.iterdir()):
                user_dir.rmdir()
        except OSError:  # pragma: no cover - race with a concurrent build
            pass
    return {'reaped': reaped, 'freed_bytes': freed}


# --------------------------------------------------------------------------
# Server-held installer keystore (PRD §3 step 3 / §5 "signing key")
# --------------------------------------------------------------------------


def installer_keystore_path() -> Path:
    """Server secret file path (``POCKETHANDS_APK_KEYSTORE``). NOT in git."""
    return Path(
        os.getenv(
            'POCKETHANDS_APK_KEYSTORE', '/var/apk-secrets/gocode-installer.keystore'
        )
    )


def _keystore_password() -> str:
    """Read the keystore password from the env (a server secret).

    NEVER hard-coded and NEVER logged (PRD §5 / guardrail "no secrets in git").
    Falls back to a deploy-time default ONLY when unset so a fresh box can still
    produce an installable sideload build; the deploy runbook sets a real one.
    """
    return os.getenv('POCKETHANDS_APK_KEYSTORE_PASSWORD', 'gocode-installer')


def ensure_installer_keystore(run: CommandRunner) -> Path:
    """Generate the GoCode installer release keystore once; reuse thereafter.

    Idempotent: if the file already exists it is returned unchanged. On first
    call it shells `keytool -genkeypair` (RSA 2048, long validity) into the
    secret path, then `chmod 600`. Raises a structured infra :class:`BuildError`
    (``classified=None`` → not a user-repo error) if keytool is unavailable.
    """
    path = installer_keystore_path()
    if path.exists():
        return path
    path.parent.mkdir(parents=True, exist_ok=True)
    pw = _keystore_password()
    res = run(
        [
            'keytool',
            '-genkeypair',
            '-keystore',
            str(path),
            '-storepass',
            pw,
            '-keypass',
            pw,
            '-alias',
            'gocode-installer',
            '-keyalg',
            'RSA',
            '-keysize',
            '2048',
            '-validity',
            '10000',
            '-dname',
            'CN=GoCode Installer, OU=GoCode, O=JelTech Solutions, C=US',
        ],
        None,
    )
    if res.code != 0 or not path.exists():
        raise BuildError(
            'keystore_error',
            'could not create the installer keystore',
            status=500,
            stage='signing',
            classified=None,  # infra, never sent to the user's AI (§3.6 boundary)
        )
    try:
        os.chmod(path, 0o600)
    except OSError:  # pragma: no cover - best effort on exotic filesystems
        pass
    return path


# --------------------------------------------------------------------------
# Minimal post-clone type detector (flutter | gradle).
# The deep provider-API multi-module probe is T-IA4; here we only classify an
# already-cloned tree so the orchestrator can pick a builder.
# --------------------------------------------------------------------------


def _read_text(path: Path, *, limit: int = 200_000) -> str:
    try:
        return path.read_text(encoding='utf-8', errors='replace')[:limit]
    except OSError:
        return ''


def detect_build_kind(checkout: Path, module_dir: str = '') -> dict[str, Any]:
    """Classify an already-cloned tree as ``flutter`` or ``gradle`` (PRD §2 step 2).

    File-truth only (no language API — that lives in T-IA4): a ``pubspec.yaml``
    carrying a ``flutter:`` SDK dep next to an ``android/`` dir is Flutter; a
    ``settings.gradle``/``.kts`` with an app module is native Gradle. Returns
    ``{kind, moduleDir}``; raises ``not_installable`` (a classified repo error)
    when neither signature is present at ``module_dir``.
    """
    base = (checkout / module_dir).resolve() if module_dir else checkout.resolve()
    # Guard against a module_dir escaping the checkout.
    if not str(base).startswith(str(checkout.resolve())):
        raise BuildError(
            'invalid_request', 'moduleDir escapes the checkout', status=422,
            stage='detecting',
        )

    pubspec = base / 'pubspec.yaml'
    if pubspec.is_file() and (base / 'android').is_dir():
        if re.search(r'(?m)^\s*flutter\s*:', _read_text(pubspec)):
            return {'kind': 'flutter', 'moduleDir': module_dir}

    for settings in ('settings.gradle', 'settings.gradle.kts'):
        if (base / settings).is_file():
            return {'kind': 'gradle', 'moduleDir': module_dir}
    # An app-module Gradle file at root counts too (no settings.gradle wrapper).
    for gradle in ('build.gradle', 'build.gradle.kts', 'app/build.gradle',
                   'app/build.gradle.kts'):
        if (base / gradle).is_file():
            text = _read_text(base / gradle)
            if 'com.android.application' in text:
                return {'kind': 'gradle', 'moduleDir': module_dir}

    raise BuildError(
        'not_installable',
        'no Flutter pubspec+android/ or native Android Gradle module found',
        status=422,
        stage='detecting',
        classified={
            'kind': 'not_installable',
            'hint': 'This repo does not appear to produce an Android APK.',
        },
    )


# --------------------------------------------------------------------------
# Failure classification (PRD §3.6) — repo/setup errors the agent can fix.
# --------------------------------------------------------------------------

#: Ordered (regex, kind, hint) — first match wins. Patterns are deliberately
#: conservative; an unmatched failure is ``unknown`` (still user-fixable, the
#: agent reads the log tail). Infra errors are raised with ``classified=None``
#: BEFORE this runs, so they never reach here.
_CLASSIFIERS: tuple[tuple[re.Pattern[str], str, str], ...] = (
    (re.compile(r'keystore|SigningConfig|jarsigner|apksigner', re.I),
     'missing_keystore_config',
     'The release build needs a signing config.'),
    (re.compile(r'Minimum supported Gradle version|Gradle version .* is required'
                r'|plugin .* requires Gradle', re.I),
     'gradle_version_mismatch',
     'The project pins a Gradle version the build image does not match.'),
    (re.compile(r'minSdk|uses-sdk:minSdkVersion|API level', re.I),
     'min_sdk',
     'A dependency needs a higher minSdkVersion.'),
    (re.compile(r'Could not (?:find|resolve)|Failed to resolve|Unresolved '
                r'reference: import|pub get failed|Because .* depends on', re.I),
     'missing_dep',
     'A dependency could not be resolved.'),
    (re.compile(r'Flutter SDK|requires Flutter|Dart SDK version', re.I),
     'flutter_version',
     'The project pins a Flutter/Dart SDK the build image does not match.'),
    (re.compile(r'AndroidManifest\.xml|manifest merger', re.I),
     'manifest_error',
     'The Android manifest failed to merge.'),
    (re.compile(r'error:|Compilation failed|e: .*\.kt|\.java:\d+: error', re.I),
     'compile_error',
     'The project failed to compile.'),
)


def classify_failure(stage: str, log_tail: str) -> dict[str, str]:
    """Map a build log tail to ``{kind, hint}`` for the §3.6 dialog/Send-to-AI."""
    text = log_tail or ''
    for pattern, kind, hint in _CLASSIFIERS:
        if pattern.search(text):
            return {'kind': kind, 'hint': hint}
    return {
        'kind': 'unknown',
        'hint': 'The build failed; see the log for details.',
    }


# --------------------------------------------------------------------------
# Secret scrubbing for surfaced build logs (PRD §3.6 / §5 "no secrets").
# The real per-line build tail is now carried back to the phone (so the user
# and the "Send to AI" self-heal see WHY the build failed — T-IA7 requires a
# "log tail"). Before it leaves the server we redact anything that looks like a
# credential so a clone token / keystore password embedded in a remote URL or an
# echoed argv can NEVER ride out in the log. Conservative + ordered: redact the
# known-exact secrets first (passed in), then structural patterns.
# --------------------------------------------------------------------------

_REDACTED = '«redacted»'

#: Structural secret patterns (ordered). First the URL-embedded basic-auth form
#: `https://TOKEN@host` / `https://oauth2:TOKEN@host` the clone step uses, then a
#: few common provider token shapes, then generic `password=`/`token=` k=v pairs.
_SECRET_PATTERNS: tuple[re.Pattern[str], ...] = (
    # userinfo in a URL: scheme://<userinfo>@host  → keep scheme + host.
    re.compile(r'(https?://)[^/\s:@]+(?::[^/\s@]+)?@'),
    # provider token shapes (GitHub PAT/OAuth, GitLab PAT, generic long hex).
    re.compile(r'\b(?:gh[posru]|github_pat)_[A-Za-z0-9_]{20,}\b'),
    re.compile(r'\bglpat-[A-Za-z0-9_-]{20,}\b'),
    # `Authorization: Bearer <tok>` — run BEFORE the generic k=v rule below so
    # the whole `Bearer <tok>` value is redacted (the k=v rule would otherwise
    # match `Authorization:` and only eat the word `Bearer`).
    re.compile(r'(?i)(Authorization:\s*Bearer\s+)\S+'),
    # key=value style secrets (password / token / secret / api-key).
    re.compile(
        r'(?i)\b(password|passwd|pwd|token|secret|api[_-]?key)\b'
        r'(\s*[:=]\s*)\S+'
    ),
)


def scrub_secrets(text: str, *, extra: Optional[Sequence[str]] = None) -> str:
    """Redact credentials from a build log before it is surfaced to the phone.

    ``extra`` is a list of known-exact secret strings (e.g. the clone token, the
    keystore password) that are replaced verbatim first; then the structural
    :data:`_SECRET_PATTERNS` catch the URL-embedded / k=v / provider-token forms.
    NEVER raises — scrubbing a log must not be able to break a build's error
    path. Returns the scrubbed text (best-effort: it is always safer to over
    -redact than to leak).
    """
    if not text:
        return ''
    out = text
    try:
        for sec in extra or ():
            if sec and len(sec) >= 4:  # don't redact trivially short strings
                out = out.replace(sec, _REDACTED)
        # URL userinfo: keep the scheme prefix, drop the credentials + '@'.
        out = _SECRET_PATTERNS[0].sub(lambda m: f'{m.group(1)}{_REDACTED}@', out)
        out = _SECRET_PATTERNS[1].sub(_REDACTED, out)
        out = _SECRET_PATTERNS[2].sub(_REDACTED, out)
        # Authorization: Bearer <tok> — keep the header label, redact the token.
        out = _SECRET_PATTERNS[3].sub(lambda m: f'{m.group(1)}{_REDACTED}', out)
        # key=value — keep the key + separator, redact the value.
        out = _SECRET_PATTERNS[4].sub(lambda m: f'{m.group(1)}{m.group(2)}{_REDACTED}', out)
    except Exception:  # pragma: no cover - scrubbing must never break the flow
        return _REDACTED
    return out


def _log_tail(text: str, *, lines: int = 60) -> str:
    parts = (text or '').splitlines()
    return '\n'.join(parts[-lines:])


# --------------------------------------------------------------------------
# Build orchestration (PRD §2 steps 1-7). PURE w.r.t. injected callables.
# --------------------------------------------------------------------------

#: Locate the produced release apk. Default greps the checkout; injected in tests.
ApkLocator = Callable[[Path, str, str, Optional[str]], Optional[Path]]

#: Probe an apk's badging (packageId / versionName / versionCode). Injected.
BadgingProbe = Callable[[Path], dict[str, Any]]


def default_apk_locator(
    checkout: Path, kind: str, module_dir: str, flavour: Optional[str] = None,
) -> Optional[Path]:
    """Find the release APK a build produced (the conventional output paths).

    Native Gradle repos whose ``release`` build type declares no
    ``signingConfig`` (the common open-source default — they sign in CI) emit
    ``app-release-unsigned.apk``, NOT ``app-release.apk``. ``assembleRelease``
    still exits 0, so the build "succeeds" but the old ``*-release.apk``-only
    locator found nothing → ``apk_not_found``. We therefore also accept the
    ``-unsigned`` variant; the downstream ``_sign`` step (apksigner) signs it in
    place with the GoCode installer keystore, yielding a valid installable APK.
    Signed paths are preferred over unsigned when both exist.
    (Found by the APK real-E2E native-path build of android/sunflower, T-E3.)

    When ``flavour`` is set (PRD S3), a flutter build emits
    ``app-<flavour>-release.apk`` under the same flutter-apk dir, and a Gradle
    productFlavor build emits under ``app/build/outputs/apk/<flavour>/release/``.
    Flavour-specific candidates are checked FIRST (a flavoured build's default
    unflavoured path may not exist at all, or may be stale from a prior build).
    """
    base = checkout / module_dir if module_dir else checkout
    candidates: list[Path] = []
    if flavour:
        candidates += [
            base / f'build/app/outputs/flutter-apk/app-{flavour}-release.apk',
            base / f'app/build/outputs/apk/{flavour}/release/app-{flavour}-release.apk',
            base / f'app/build/outputs/apk/{flavour}/release/app-{flavour}-release-unsigned.apk',
            base / f'build/outputs/apk/{flavour}/release/app-{flavour}-release.apk',
        ]
    candidates += [
        base / 'build/app/outputs/flutter-apk/app-release.apk',  # flutter
        base / 'app/build/outputs/apk/release/app-release.apk',  # gradle app/
        base / 'build/outputs/apk/release/app-release.apk',
        # Native Gradle with no release signingConfig (unsigned output):
        base / 'app/build/outputs/apk/release/app-release-unsigned.apk',
        base / 'build/outputs/apk/release/app-release-unsigned.apk',
    ]
    for cand in candidates:
        if cand.is_file():
            return cand
    # Fall back to the newest release apk anywhere under the module — signed
    # (``*-release.apk``) preferred over unsigned (``*-release-unsigned.apk``).
    for pattern in ('*-release.apk', '*-release-unsigned.apk'):
        found = sorted(
            base.rglob(pattern),
            key=lambda p: p.stat().st_mtime if p.exists() else 0,
            reverse=True,
        )
        if found:
            return found[0]
    return None


def sha256_of(path: Path, *, chunk: int = 1 << 20) -> str:
    h = hashlib.sha256()
    with path.open('rb') as fh:
        for block in iter(lambda: fh.read(chunk), b''):
            h.update(block)
    return h.hexdigest()


@dataclass
class BuildDeps:
    """The injected seams `run_build_job` drives. Tests pass fakes; production
    wires real subprocess-backed callables."""

    run: CommandRunner
    #: clone(repo, provider, ref, dest) → CommandResult. Carries the user's token.
    clone: Callable[[str, str, Optional[str], Path], CommandResult]
    #: build(kind, checkout, module_dir, flavour, entrypoint) → CommandResult
    #: (runs the builder container; flavour/entrypoint drive `--flavor`/`-t` or
    #: `assemble<Flavour>Release` per PRD S3, both None for single-flavour).
    build: Callable[[str, Path, str, Optional[str], Optional[str]], CommandResult]
    #: sign(apk, keystore) → CommandResult (apksigner; no-op if already signed).
    sign: Callable[[Path, Path], CommandResult]
    locate_apk: ApkLocator = default_apk_locator
    probe_badging: BadgingProbe = lambda _p: {}
    monotonic: Callable[[], float] = time.monotonic
    #: Known-exact secret strings (clone token, keystore password) the surfaced
    #: build log must be scrubbed of before it leaves the server (PRD §5). The
    #: router wires the per-build token here; tests pass `()`.
    secrets: Sequence[str] = ()


def run_build_job(
    job: BuildJob,
    deps: BuildDeps,
    *,
    emit: Callable[[dict[str, Any]], None] = lambda _e: None,
) -> BuildJob:
    """Drive one build to a terminal state (PRD §2). NEVER raises — every failure
    is captured into ``job`` (status=error, classified) so the caller can stream
    it. The temp checkout is ALWAYS deleted in the ``finally`` (§3.3).

    ``emit`` receives one dict per stage transition (``{stage, status, ...}``) so
    the router can fan it out over SSE. Timings are recorded per stage in ms.
    """
    checkout = checkout_dir(job.user_id, job.build_id)
    out_path = output_apk_path(job.user_id, job.build_id)

    def _stage(name: str, started: float) -> None:
        job.timings_ms[name] = int((deps.monotonic() - started) * 1000)

    def _enter(status: str) -> float:
        job.status = status
        emit({'stage': status, 'status': status})
        return deps.monotonic()

    try:
        # 1. clone --------------------------------------------------------
        t = _enter(BuildStatus.CLONING)
        checkout.parent.mkdir(parents=True, exist_ok=True)
        res = deps.clone(job.repo, job.git_provider, job.ref, checkout)
        if res.code != 0:
            # git's own error commonly echoes the (token-bearing) remote URL —
            # scrub it before it becomes job.log_tail (PRD §5).
            clone_tail = scrub_secrets(
                _log_tail(res.stderr or res.stdout), extra=deps.secrets
            )
            raise BuildError(
                'clone_failed', clone_tail or 'git clone failed',
                stage=BuildStatus.CLONING,
                classified={'kind': 'clone_failed',
                            'hint': 'Could not clone the repo at that ref.'},
            )
        _stage(BuildStatus.CLONING, t)

        # 2. detect type --------------------------------------------------
        t = _enter(BuildStatus.DETECTING)
        detected = detect_build_kind(checkout, job.module_dir)
        job.kind = detected['kind']
        job.module_dir = detected['moduleDir']
        _stage(BuildStatus.DETECTING, t)

        # 3. ensure keystore (cheap if it already exists) -----------------
        keystore = ensure_installer_keystore(deps.run)

        # 4. build RELEASE apk in the SDK builder container ---------------
        t = _enter(BuildStatus.BUILDING)
        res = deps.build(
            job.kind, checkout, job.module_dir, job.flavour, job.entrypoint,
        )
        if res.code != 0:
            # Capture the REAL build tail so the phone + the "Send to AI" self
            # -heal see WHY it failed (PRD §3.6/T-IA7 require a "log tail"). It is
            # secret-scrubbed (PRD §5) before it leaves the server, then fed to
            # the classifier AND carried as the BuildError detail (→ job.log_tail).
            # The classifier reads the scrubbed text too — credentials never
            # match a failure-class regex, so scrubbing can't change the kind.
            raw_tail = _log_tail(res.stdout + '\n' + res.stderr)
            tail = scrub_secrets(raw_tail, extra=deps.secrets)
            raise BuildError(
                'build_failed',
                tail or 'the release build failed',
                stage=BuildStatus.BUILDING,
                classified=classify_failure(BuildStatus.BUILDING, tail),
            )
        _stage(BuildStatus.BUILDING, t)

        # 5. locate + sign + sha256 --------------------------------------
        apk = deps.locate_apk(checkout, job.kind, job.module_dir, job.flavour)
        if apk is None or not apk.is_file():
            raise BuildError(
                'apk_not_found', 'build reported success but no .apk was produced',
                stage=BuildStatus.BUILDING,
                classified={'kind': 'unknown',
                            'hint': 'The build finished but produced no APK.'},
            )
        t = _enter(BuildStatus.SIGNING)
        sign_res = deps.sign(apk, keystore)
        if sign_res.code != 0:
            raise BuildError(
                'sign_failed', _log_tail(sign_res.stderr) or 'apksigner failed',
                status=500, stage=BuildStatus.SIGNING,
                classified=None,  # signing is server-side infra, not a repo error
            )
        badging = deps.probe_badging(apk)
        job.package_id = badging.get('packageId')
        job.version_name = badging.get('versionName')
        vc = badging.get('versionCode')
        job.version_code = int(vc) if vc is not None else None
        _stage(BuildStatus.SIGNING, t)

        # 6. stash the apk per-user (the temp checkout is wiped in finally)
        t = _enter(BuildStatus.STASHING)
        out_path.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(apk, out_path)
        job.sha256 = sha256_of(out_path)
        job.size = out_path.stat().st_size
        job.apk_ready = True
        _stage(BuildStatus.STASHING, t)

        job.status = BuildStatus.OK
        emit({'stage': BuildStatus.OK, 'status': BuildStatus.OK,
              **job.to_public()})
        _fcm_notify(job, 'build_done')
        return job

    except BuildError as exc:
        job.status = BuildStatus.ERROR
        job.error_stage = exc.stage
        job.error_reason = exc.reason
        job.log_tail = exc.detail
        job.classified = exc.classified
        emit({'stage': BuildStatus.ERROR, 'status': BuildStatus.ERROR,
              **job.to_public()})
        _fcm_notify(job, 'build_failed')
        return job
    except Exception as exc:  # pragma: no cover - defensive catch-all
        logger.exception('apk build %s crashed', job.build_id)
        job.status = BuildStatus.ERROR
        job.error_stage = job.status
        job.error_reason = 'internal_error'
        job.log_tail = str(exc)
        job.classified = None
        emit({'stage': BuildStatus.ERROR, 'status': BuildStatus.ERROR,
              **job.to_public()})
        _fcm_notify(job, 'build_failed')
        return job
    finally:
        # 7. ALWAYS delete the temp checkout (success OR failure) — §3.3.
        shutil.rmtree(checkout, ignore_errors=True)


__all__ = [
    'CommandResult',
    'CommandRunner',
    'make_command_runner',
    'BuildError',
    'BuildStatus',
    'BUILD_STAGES',
    'BuildJob',
    'BuildDeps',
    'new_build_id',
    'is_valid_build_id',
    'validate_repo',
    'validate_provider',
    'tmp_root',
    'out_root',
    'checkout_dir',
    'output_apk_path',
    'output_ttl_sec',
    'min_free_bytes',
    'disk_free_bytes',
    'check_disk_space',
    'reap_output_apks',
    'installer_keystore_path',
    'ensure_installer_keystore',
    'detect_build_kind',
    'classify_failure',
    'scrub_secrets',
    'default_apk_locator',
    'sha256_of',
    'run_build_job',
]
