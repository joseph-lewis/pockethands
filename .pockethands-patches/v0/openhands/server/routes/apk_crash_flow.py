"""Pure flow for the OPTIONAL server-side crash persist/symbolicate (PRD §3.6, T-RC5).

The Post-Install Runtime-Crash Self-Heal PRD is **client-only for v1** — the phone
inlines the crash signature straight into the Send-to-AI seed and needs no server.
This module backs the OPTIONAL stretch endpoint ``POST /api/v1/apk/crash`` that lets
the seeded chat reference a STABLE ``crashId`` instead of inlining the whole log
tail, and (best-effort) symbolicates native frames if the build farm retained a
mapping.

Mirrors how ``apk_build_flow.py`` backs ``routes/apk_build.py``: ALL the logic that
must be unit-testable — id minting, the per-user path layout, persist/load with
owner-scoped isolation (PRD §5), the log-tail cap, and the symbolication seam —
lives HERE and imports ZERO web framework, so it runs on the Mac dev box with no
FastAPI installed (same as the apk-build flow tests). ``routes/apk_crash.py`` is
the thin FastAPI adapter on top.

Per-user isolation (PRD §5, non-negotiable): a crash is persisted UNDER the JWT
``sub`` (``github:<id>``) only — never a body field (``extra="forbid"`` upstream).
``load_crash`` reads ONLY the caller's own user segment, so a ``crashId`` minted by
user A is unreadable to user B: the load returns ``None`` and the router maps that
to a 404 (never a cross-user leak, never "exists but forbidden" which would confirm
the id).
"""
from __future__ import annotations

import json
import os
import re
import secrets
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any, Optional

# --------------------------------------------------------------------------
# Structured error (mirrors apk_build_flow.BuildError — a {reason, detail}
# contract the thin router renders into a JSON response).
# --------------------------------------------------------------------------


class CrashError(Exception):
    """A crash-persist failure carrying a ``{reason, detail}`` + HTTP ``status``."""

    def __init__(
        self,
        reason: str,
        detail: str,
        *,
        status: int = 422,
    ) -> None:
        super().__init__(f'{reason}: {detail}')
        self.reason = reason
        self.detail = detail
        self.status = status


# --------------------------------------------------------------------------
# Crash id (server-minted, never client-supplied — mirrors new_build_id).
# --------------------------------------------------------------------------

_CRASH_ID_RE = re.compile(r'^[0-9a-f]{24}$')


def new_crash_id() -> str:
    """A 24-hex-char opaque crash id (server-minted, never client-supplied)."""
    return secrets.token_hex(12)


def is_valid_crash_id(crash_id: str) -> bool:
    return bool(_CRASH_ID_RE.match(crash_id or ''))


# --------------------------------------------------------------------------
# Per-user path layout (PRD §5) — derived ONLY from user_id + crash_id.
# Mirrors apk_build_flow's tmp_root/out_root + _safe_user_segment so the JWT
# sub can never escape its own root (the colon in ``github:<id>`` collapses).
# --------------------------------------------------------------------------


def crash_root() -> Path:
    """Base dir for persisted crash reports (``POCKETHANDS_APK_CRASH_ROOT``)."""
    return Path(os.getenv('POCKETHANDS_APK_CRASH_ROOT', '/var/apk-crash'))


def _safe_user_segment(user_id: str) -> str:
    """A filesystem-safe dir name for ``github:<id>`` — the colon and any other
    separator collapse to ``_`` so the JWT sub can never traverse out of its root."""
    seg = re.sub(r'[^A-Za-z0-9._-]', '_', (user_id or '').strip())
    if not seg or seg in {'.', '..'}:
        raise CrashError(
            'invalid_user', 'empty/invalid user identity', status=401
        )
    return seg


def crash_path(user_id: str, crash_id: str) -> Path:
    """The on-disk JSON path for one crash, namespaced by user then id."""
    if not is_valid_crash_id(crash_id):
        raise CrashError('invalid_crash_id', 'malformed crashId', status=404)
    return crash_root() / _safe_user_segment(user_id) / f'{crash_id}.json'


# --------------------------------------------------------------------------
# Crash report model — mirrors the Dart ApkCrashReport wire shape (camelCase)
# so the phone can POST its report JSON verbatim. The server adds crashId +
# userId + storedAt; everything else is the client's captured signature.
# --------------------------------------------------------------------------

#: Cap on the persisted log tail (mirrors kApkErrorSeedMaxLogChars intent — keep
#: the stored blob bounded; the attributable fatal block + a short tail is enough).
CRASH_LOG_TAIL_MAX = int(os.getenv('POCKETHANDS_APK_CRASH_LOG_MAX', '16000'))

#: Cap on the number of top frames retained (privacy + bloat — PRD §5).
CRASH_TOP_FRAMES_MAX = int(os.getenv('POCKETHANDS_APK_CRASH_FRAMES_MAX', '40'))

_VALID_PROVIDERS = frozenset({'github', 'gitlab'})
_REPO_RE = re.compile(r'^[A-Za-z0-9._-]+(?:/[A-Za-z0-9._-]+)+$')


@dataclass
class CrashReport:
    """One persisted runtime-crash report, owned by exactly one user (PRD §5).

    ``user_id`` is bound from the JWT ``sub`` at persist time and is the ONLY thing
    that derives the per-user storage path — never the request body. The remaining
    fields mirror the Dart ``ApkCrashReport`` so the seed/dialog and the server
    agree on one shape.
    """

    user_id: str
    package_id: str
    availability: str = 'detected'
    repo: Optional[str] = None
    git_provider: Optional[str] = None
    ref: Optional[str] = None
    module_dir: str = ''
    crash_kind: Optional[str] = None
    exception_class: Optional[str] = None
    top_frames: list[str] = field(default_factory=list)
    file_line: Optional[str] = None
    log_tail: str = ''
    pid: Optional[int] = None
    captured_at: Optional[str] = None
    # Server-populated.
    crash_id: Optional[str] = None
    symbolicated: bool = False

    def to_stored(self) -> dict[str, Any]:
        """The JSON shape written to disk + returned by ``GET /crash/{id}``."""
        return {
            'crashId': self.crash_id,
            'userId': self.user_id,
            'packageId': self.package_id,
            'availability': self.availability,
            'repo': self.repo,
            'gitProvider': self.git_provider,
            'ref': self.ref,
            'moduleDir': self.module_dir,
            'crashKind': self.crash_kind,
            'exceptionClass': self.exception_class,
            'topFrames': list(self.top_frames),
            'fileLine': self.file_line,
            'logTail': self.log_tail,
            'pid': self.pid,
            'capturedAt': self.captured_at,
            'symbolicated': self.symbolicated,
        }


def _opt_str(value: Any) -> Optional[str]:
    if value is None:
        return None
    s = str(value).strip()
    return s or None


def validate_crash_input(body: dict[str, Any]) -> CrashReport:
    """Validate + normalise a phone-supplied crash body into a :class:`CrashReport`.

    ``user_id`` is NOT taken from here (the router binds it from the JWT). A
    ``packageId`` is required; ``repo``/``gitProvider`` are validated when present
    (so a malformed repo can't sneak into the seed); ``topFrames`` and ``logTail``
    are capped (privacy + bloat, PRD §5)."""
    package_id = _opt_str(body.get('packageId'))
    if not package_id:
        raise CrashError('invalid_request', 'packageId is required', status=422)

    repo = _opt_str(body.get('repo'))
    if repo is not None and (not _REPO_RE.match(repo) or '..' in repo):
        raise CrashError(
            'invalid_request',
            'repo must look like "owner/name" (no scheme, no "..")',
            status=422,
        )

    provider = _opt_str(body.get('gitProvider'))
    if provider is not None:
        provider = provider.lower()
        if provider not in _VALID_PROVIDERS:
            raise CrashError(
                'invalid_request',
                f'gitProvider must be one of {sorted(_VALID_PROVIDERS)}',
                status=422,
            )

    frames_in = body.get('topFrames') or []
    if not isinstance(frames_in, list):
        raise CrashError('invalid_request', 'topFrames must be a list', status=422)
    top_frames = [str(f) for f in frames_in[:CRASH_TOP_FRAMES_MAX]]

    log_tail = str(body.get('logTail') or '')
    if len(log_tail) > CRASH_LOG_TAIL_MAX:
        log_tail = log_tail[-CRASH_LOG_TAIL_MAX:]

    pid_raw = body.get('pid')
    pid: Optional[int]
    try:
        pid = int(pid_raw) if pid_raw is not None else None
    except (TypeError, ValueError):
        pid = None

    return CrashReport(
        user_id='',  # bound by the router from the JWT sub
        package_id=package_id,
        availability=_opt_str(body.get('availability')) or 'detected',
        repo=repo,
        git_provider=provider,
        ref=_opt_str(body.get('ref')),
        module_dir=_opt_str(body.get('moduleDir')) or '',
        crash_kind=_opt_str(body.get('crashKind')),
        exception_class=_opt_str(body.get('exceptionClass')),
        top_frames=top_frames,
        file_line=_opt_str(body.get('fileLine')),
        log_tail=log_tail,
        pid=pid,
        captured_at=_opt_str(body.get('capturedAt')),
    )


# --------------------------------------------------------------------------
# Best-effort native-frame symbolication (PRD §3.6 / §8 "no symbolication
# requirement for v1"). A no-op when no mapping is retained — raw frames +
# file:line are enough to seed a useful fix. The seam exists so a future build
# that DID retain a mapping can resolve `lib...so+0xADDR` frames.
# --------------------------------------------------------------------------


def symbolicate_frames(
    frames: list[str], *, mapping: Optional[dict[str, str]] = None
) -> tuple[list[str], bool]:
    """Best-effort symbolication. Returns ``(frames, did_symbolicate)``.

    With no ``mapping`` (the v1 default — the build farm retains nothing yet),
    this is an honest no-op that returns the frames unchanged and ``False``. When
    a mapping is provided it substitutes any exact-match raw frame for its
    symbolicated form; unknown frames pass through untouched."""
    if not mapping:
        return list(frames), False
    out = [mapping.get(f, f) for f in frames]
    return out, out != list(frames)


# --------------------------------------------------------------------------
# Persist / load — owner-scoped, isolation-enforcing (PRD §5).
# --------------------------------------------------------------------------


def persist_crash(
    report: CrashReport,
    *,
    user_id: str,
    mapping: Optional[dict[str, str]] = None,
) -> CrashReport:
    """Mint a ``crashId``, (best-effort) symbolicate, and write the report JSON
    under the caller's own user segment. Returns the report with ``crash_id`` +
    ``symbolicated`` populated. ``user_id`` (the JWT sub) is authoritative — it
    overwrites whatever the (empty) model field held."""
    seg = _safe_user_segment(user_id)  # validates identity up-front (401 on empty)
    report.user_id = user_id
    report.crash_id = new_crash_id()
    report.top_frames, report.symbolicated = symbolicate_frames(
        report.top_frames, mapping=mapping
    )
    path = crash_root() / seg / f'{report.crash_id}.json'
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(report.to_stored(), ensure_ascii=False, indent=2))
    return report


def load_crash(user_id: str, crash_id: str) -> Optional[dict[str, Any]]:
    """Load a crash the caller OWNS, or ``None`` (the router maps that to 404).

    Reads ONLY from the caller's own user segment, so a ``crashId`` minted by
    another user is unreadable here — it resolves to a path that does not exist →
    ``None`` → 404. Never reads across user segments; never confirms a foreign id."""
    try:
        path = crash_path(user_id, crash_id)
    except CrashError:
        return None
    if not path.is_file():
        return None
    try:
        return json.loads(path.read_text())
    except (OSError, ValueError):  # pragma: no cover - corrupt/racing file
        return None


__all__ = [
    'CrashError',
    'CrashReport',
    'new_crash_id',
    'is_valid_crash_id',
    'crash_root',
    'crash_path',
    'validate_crash_input',
    'symbolicate_frames',
    'persist_crash',
    'load_crash',
    'CRASH_LOG_TAIL_MAX',
    'CRASH_TOP_FRAMES_MAX',
]
