"""FastAPI router for the gocode-notify pairing + push-send endpoints.

PRD: ``.ralph/prd.md`` §3.2 (the four endpoint groups under
``/api/v1/notify``), §1.1 (the device-pairing → scoped-API-key flow), §0.4
(per-user isolation is non-negotiable — every send resolves to the
``user_id`` bound to the API key, NEVER a body-supplied id), §3.3 (the
isolation tests this router must satisfy: forged user_id rejected, revoked
key → 401, expired/claimed code → 400, ``extra`` field → 422).

This is the headless-machine auth path: runtime hooks run with no JWT, so
``/notify/send`` is authenticated by a scoped ``gck_…`` Bearer key (resolved
to its bound user) rather than the OpenHands ``UserAuth`` JWT. The two
``/pair/*`` endpoints bridge the app (JWT-authed ``/pair/start``) and the CLI
(no-JWT ``/pair/claim``); the two ``/notify/keys`` endpoints are JWT-authed
management for the app's "Connected agents" screen.

Wiring (gap #1 — close in the ``app_server/app.py`` mount task): this router
shares the SAME process-wide session factory + :class:`PushDispatcher` as
:mod:`openhands.server.push.routes` via :func:`configure_push_router`, so the
app factory configures once and ``include_router``s both. Tests bypass that
and inject mocks via ``app.dependency_overrides[get_session_factory]`` /
``app.dependency_overrides[get_dispatcher]`` (the same dependency objects this
module imports from ``routes``), and monkeypatch ``get_user_auth`` on THIS
module for the JWT-authed endpoints.

Isolation is enforced exactly as in ``routes.py``: ``extra="forbid"`` on every
request schema blocks a smuggled ``user_id``; the JWT endpoints take their
identity only from the token; ``/notify/send`` takes it only from the
``key_hash`` → ``user_id`` binding. A client never supplies a user id.
"""

from __future__ import annotations

import asyncio
import logging
import secrets
import string
import threading
import time
import uuid
from datetime import datetime, timedelta, timezone
from typing import Literal, Optional

from fastapi import APIRouter, Depends, HTTPException, Request, status
from pydantic import BaseModel, ConfigDict, Field
from sqlalchemy import select
from sqlalchemy.orm import Session, sessionmaker

from openhands.app_server.user_auth.user_auth import UserAuth, get_user_auth

from .dispatcher import LOOP_KIND_COPY, PushDispatcher
from .models import AgentApiKey, PairingCode, hash_api_key
from .routes import get_dispatcher, get_session_factory


logger = logging.getLogger(__name__)

notify_router = APIRouter(prefix="/api/v1/notify", tags=["notify"])


# --------------------------------------------------------------------------
# Constants / policy knobs (PRD §3.1–§3.2)
# --------------------------------------------------------------------------

# Pairing codes: 6-digit, 10-min TTL, max 5 active (unexpired+unclaimed) per user.
CODE_TTL = timedelta(minutes=10)
MAX_ACTIVE_CODES_PER_USER = 5
_CODE_GEN_ATTEMPTS = 20  # PK-collision retries; 1M space ⇒ effectively never hit.

# /pair/claim brute-force defense: max 10 attempts per IP per 10-min window.
CLAIM_RATE_WINDOW_S = 600.0
CLAIM_RATE_MAX = 10

# /notify/send dedupe: coalesce duplicate sends within 30s (PRD §3.2).
DEDUPE_WINDOW_S = 30.0

# Scoped push-only API key format: ``gck_`` + 43 base62 chars (≈256 bits ≈ the
# "32 bytes base62" the PRD calls for; direct char selection avoids the
# leading-zero entropy loss of int-encoding a random byte string).
_API_KEY_PREFIX = "gck_"
_BASE62 = string.digits + string.ascii_lowercase + string.ascii_uppercase
_API_KEY_BODY_LEN = 43

# The five push kinds the CLI may send (PRD §3.2). ``loop_completed`` /
# ``loop_halted`` are accepted by the dispatcher via ``LOOP_KINDS`` (a sibling
# task); this router passes ``kind`` straight through so there is a single
# source of truth for the wire contract (no second alias map to drift).
NotifyKind = Literal[
    "finished", "error", "awaiting_input", "loop_completed", "loop_halted"
]
NotifySource = Literal[
    "cursor", "claude_code", "opencode", "ralph", "homer", "manual"
]

# Per-kind default notification copy used when the caller omits ``title`` (PRD
# §3.2: "server provides a default per-kind"). The chat-state titles are local;
# the loop-kind titles are sourced from the dispatcher's ``LOOP_KIND_COPY`` so
# the loop notification copy has ONE source of truth (no drift between the
# dispatcher's copy table and this router).
_DEFAULT_TITLES: dict[str, str] = {
    "finished": "Agent finished",
    "error": "Agent hit an error",
    "awaiting_input": "Agent needs you",
    **{kind: title for kind, (title, _body) in LOOP_KIND_COPY.items()},
}


# --------------------------------------------------------------------------
# Request / response schemas (extra="forbid" everywhere — PRD §3.2/§3.3)
# --------------------------------------------------------------------------


class PairStartResponse(BaseModel):
    model_config = ConfigDict(extra="forbid")

    code: str
    expires_at: datetime
    cli_hint: str


class PairClaimRequest(BaseModel):
    """Body for ``POST /pair/claim`` — the CLI exchanges a code for a key."""

    model_config = ConfigDict(extra="forbid", str_strip_whitespace=True)

    code: str = Field(min_length=6, max_length=6, pattern=r"^\d{6}$")
    label: str = Field(default="", max_length=255)


class PairClaimResponse(BaseModel):
    model_config = ConfigDict(extra="forbid")

    api_key: str
    user_id: str
    label: str


class NotifySendRequest(BaseModel):
    """Body for ``POST /notify/send`` — the hot path all three triggers hit."""

    model_config = ConfigDict(extra="forbid", str_strip_whitespace=True)

    kind: NotifyKind
    title: Optional[str] = Field(default=None, max_length=255)
    body: Optional[str] = Field(default=None, max_length=2000)
    source: NotifySource = "manual"
    project: Optional[str] = Field(default=None, max_length=255)
    dedupe_key: Optional[str] = Field(default=None, max_length=255)


class NotifySendResponse(BaseModel):
    model_config = ConfigDict(extra="forbid")

    ok: bool
    sent: int
    fcm_enabled: bool


class KeyInfo(BaseModel):
    model_config = ConfigDict(extra="forbid")

    id: str
    label: str
    created_at: datetime
    last_used_at: Optional[datetime] = None


# --------------------------------------------------------------------------
# Auth helpers
# --------------------------------------------------------------------------


async def _require_user_id(request: Request) -> str:
    """Resolve the caller's identity from the JWT → 401 on missing/invalid.

    Mirrors ``routes._require_user_id`` (same OpenHands ``UserAuth`` contract).
    Tests monkeypatch ``get_user_auth`` on THIS module, so the dependency is
    re-declared here rather than imported from ``routes`` to keep the test
    seam per-module. Used by ``/pair/start`` and ``/notify/keys`` only — never
    by ``/pair/claim`` (no-JWT) or ``/notify/send`` (API-key auth).
    """
    user_auth: UserAuth = await get_user_auth(request)
    user_id = await user_auth.get_user_id()
    if not user_id:
        raise HTTPException(status.HTTP_401_UNAUTHORIZED, "Missing user identity")
    return user_id


async def _require_api_key_user(
    request: Request,
    session_factory: sessionmaker[Session] = Depends(get_session_factory),
) -> str:
    """Resolve a ``gck_…`` Bearer key → its bound ``user_id`` (PRD §0.4/§3.2).

    Rejects with 401 on a missing/malformed header, an unknown key, or a
    revoked key — all with the SAME generic message so a caller cannot probe
    which condition failed. On success the key's ``last_used_at`` is bumped.
    The returned ``user_id`` is the ONLY identity the send path trusts; a
    body-supplied ``user_id`` is impossible (``extra="forbid"``) and would be
    ignored anyway because it is never read here.
    """
    header = request.headers.get("authorization") or ""
    scheme, _, token = header.partition(" ")
    if scheme.lower() != "bearer" or not token.strip():
        raise HTTPException(status.HTTP_401_UNAUTHORIZED, "Invalid API key")
    user_id = await asyncio.to_thread(
        _resolve_api_key, session_factory, token.strip()
    )
    if user_id is None:
        raise HTTPException(status.HTTP_401_UNAUTHORIZED, "Invalid API key")
    return user_id


async def _require_notify_user(
    request: Request,
    session_factory: sessionmaker[Session] = Depends(get_session_factory),
) -> str:
    """Resolve the caller's ``user_id`` from EITHER auth path (PRD §3.3).

    The Notify-settings endpoints are editable by both the headless CLI (which
    holds a scoped ``gck_…`` push key, no JWT) and the phone app (which holds a
    JWT, no push key). This dual-auth dependency tries the ``gck_`` key FIRST,
    then falls back to the OpenHands ``UserAuth`` JWT, and resolves to exactly
    the bound ``user_id`` either way — never a body-supplied id (every request
    schema stays ``extra="forbid"``, so a smuggled ``user_id`` is a 422 before
    the handler runs, and is never read here regardless).

    Resolution:
    - A ``Bearer gck_…`` header is unambiguously the CLI path: resolve it via
      :func:`_resolve_api_key`. A valid key → its bound ``user_id``; an unknown
      or revoked ``gck_`` key → 401 (we do NOT silently fall through to the JWT
      path — a presented-but-bad key is a failed auth attempt, not "try the
      other door"). The same generic message hides which condition failed.
    - Otherwise fall back to the JWT: :func:`get_user_auth` → ``get_user_id()``.
      A present identity wins; a missing one → 401.

    Tests monkeypatch ``get_user_auth`` on THIS module (same seam as
    :func:`_require_user_id`), so the JWT leg is fully controllable.
    """
    header = request.headers.get("authorization") or ""
    scheme, _, token = header.partition(" ")
    token = token.strip()
    if scheme.lower() == "bearer" and token.startswith(_API_KEY_PREFIX):
        user_id = await asyncio.to_thread(_resolve_api_key, session_factory, token)
        if user_id is None:
            raise HTTPException(
                status.HTTP_401_UNAUTHORIZED, "Invalid credentials"
            )
        return user_id

    user_auth: UserAuth = await get_user_auth(request)
    user_id = await user_auth.get_user_id()
    if not user_id:
        raise HTTPException(status.HTTP_401_UNAUTHORIZED, "Invalid credentials")
    return user_id


# --------------------------------------------------------------------------
# In-memory rate-limit + dedupe state (per-process; cheap and good enough for
# the brute-force/double-fire defenses the PRD calls for — §3.2).
# --------------------------------------------------------------------------

_state_lock = threading.Lock()
# IP → list[monotonic timestamps] of recent /pair/claim attempts.
_claim_attempts: dict[str, list[float]] = {}
# (user_id, dedupe_key) → monotonic expiry time of the dedupe window.
_dedupe_cache: dict[tuple[str, str], float] = {}


def _now_monotonic() -> float:
    return time.monotonic()


def _check_claim_rate(ip: str) -> bool:
    """Record a claim attempt for ``ip``; return True if it is within budget.

    Prunes timestamps older than the window, appends the current attempt
    (counted whether or not the claim ultimately succeeds — brute-force
    defense), and returns False once the window count exceeds the cap.
    """
    now = _now_monotonic()
    cutoff = now - CLAIM_RATE_WINDOW_S
    with _state_lock:
        bucket = [t for t in _claim_attempts.get(ip, ()) if t >= cutoff]
        bucket.append(now)
        _claim_attempts[ip] = bucket
        return len(bucket) <= CLAIM_RATE_MAX


def _dedupe_should_send(user_id: str, dedupe_key: str) -> bool:
    """Return True if this ``(user_id, dedupe_key)`` is OUTSIDE the dedupe window.

    A fresh key (or one whose 30s window has elapsed) returns True and (re)arms
    the window. A repeat within the window returns False so the caller skips
    the dispatch. Expired entries are pruned opportunistically.
    """
    now = _now_monotonic()
    key = (user_id, dedupe_key)
    with _state_lock:
        # Opportunistic prune so the cache cannot grow unbounded.
        expired = [k for k, exp in _dedupe_cache.items() if exp <= now]
        for k in expired:
            del _dedupe_cache[k]
        if _dedupe_cache.get(key, 0.0) > now:
            return False
        _dedupe_cache[key] = now + DEDUPE_WINDOW_S
        return True


def _reset_rate_limit_state() -> None:
    """Test seam — clear the per-process rate-limit + dedupe caches."""
    with _state_lock:
        _claim_attempts.clear()
        _dedupe_cache.clear()


# --------------------------------------------------------------------------
# Misc helpers
# --------------------------------------------------------------------------


def _utcnow() -> datetime:
    return datetime.now(timezone.utc)


def _as_aware(dt: Optional[datetime]) -> Optional[datetime]:
    """Normalize a (possibly SQLite-naive) datetime to tz-aware UTC.

    SQLite drops tzinfo on round-trip, so an ``expires_at`` read back is naive
    even though it was stored tz-aware. Treat a naive value as UTC so expiry
    comparisons against :func:`_utcnow` never raise on mixed awareness.
    """
    if dt is None:
        return None
    if dt.tzinfo is None:
        return dt.replace(tzinfo=timezone.utc)
    return dt


def _mint_api_key() -> str:
    """Return a fresh ``gck_…`` scoped push-only API key (plaintext, once)."""
    body = "".join(secrets.choice(_BASE62) for _ in range(_API_KEY_BODY_LEN))
    return f"{_API_KEY_PREFIX}{body}"


def _gen_code() -> str:
    return f"{secrets.randbelow(1_000_000):06d}"


# --------------------------------------------------------------------------
# Endpoints
# --------------------------------------------------------------------------


@notify_router.post("/pair/start", response_model=PairStartResponse)
async def pair_start(
    user_id: str = Depends(_require_user_id),
    session_factory: sessionmaker[Session] = Depends(get_session_factory),
) -> PairStartResponse:
    """Mint a short-lived 6-digit pairing code for the caller (PRD §3.2).

    JWT-authed. Bound to the JWT ``user_id``, TTL 10 min. Refuses with 429 once
    the caller already holds :data:`MAX_ACTIVE_CODES_PER_USER` active
    (unexpired, unclaimed) codes — anti-flood per §3.2.
    """
    code = await asyncio.to_thread(_create_pairing_code, session_factory, user_id)
    if code is None:
        raise HTTPException(
            status.HTTP_429_TOO_MANY_REQUESTS,
            "too many active pairing codes; wait for one to expire",
        )
    expires_at = code.expires_at
    return PairStartResponse(
        code=code.code,
        expires_at=expires_at,
        cli_hint=f"gocode-notify login --code {code.code}",
    )


@notify_router.post("/pair/claim", response_model=PairClaimResponse)
async def pair_claim(
    body: PairClaimRequest,
    request: Request,
    session_factory: sessionmaker[Session] = Depends(get_session_factory),
) -> PairClaimResponse:
    """Exchange a valid pairing code for a scoped API key (PRD §3.2).

    NO JWT (the CLI has none yet). IP-rate-limited
    (:data:`CLAIM_RATE_MAX`/:data:`CLAIM_RATE_WINDOW_S`). On success: marks the
    code claimed (single-use), mints a ``gck_…`` key, stores ONLY its hash
    bound to the code's ``user_id``, and returns the plaintext key exactly
    once. Any bad/expired/claimed code → a generic 400 (does not leak which
    condition failed).
    """
    client = request.client
    ip = client.host if client else "unknown"
    if not _check_claim_rate(ip):
        raise HTTPException(
            status.HTTP_429_TOO_MANY_REQUESTS, "too many claim attempts"
        )

    plaintext = _mint_api_key()
    result = await asyncio.to_thread(
        _claim_pairing_code, session_factory, body.code, body.label, plaintext
    )
    if result is None:
        # Generic — never disclose bad-vs-expired-vs-claimed (PRD §3.2).
        raise HTTPException(status.HTTP_400_BAD_REQUEST, "invalid pairing code")
    bound_user_id, label = result
    return PairClaimResponse(
        api_key=plaintext, user_id=bound_user_id, label=label
    )


@notify_router.post("/send", response_model=NotifySendResponse)
async def notify_send(
    body: NotifySendRequest,
    user_id: str = Depends(_require_api_key_user),
    dispatcher: PushDispatcher = Depends(get_dispatcher),
) -> NotifySendResponse:
    """Send one push to the API key's bound user's devices (PRD §3.2).

    API-key-authed. The ``user_id`` comes ONLY from the key→user binding
    (:func:`_require_api_key_user`); the body cannot supply one. ``kind`` is
    passed straight to :meth:`PushDispatcher.send_for_event` (default per-kind
    title applied when omitted). Duplicate sends sharing a ``dedupe_key`` (or
    the derived ``(kind, project, minute-bucket)`` key) within 30s are
    coalesced to a single dispatch.
    """
    dedupe_key = body.dedupe_key
    if not dedupe_key:
        minute_bucket = int(_now_monotonic() // 60)
        dedupe_key = f"{body.kind}|{body.project or ''}|{minute_bucket}"

    if not _dedupe_should_send(user_id, dedupe_key):
        logger.info(
            "notify_send deduped kind=%s user=%s key=%s", body.kind, user_id, dedupe_key
        )
        return NotifySendResponse(
            ok=True, sent=0, fcm_enabled=dispatcher.fcm_enabled
        )

    title = body.title or _DEFAULT_TITLES[body.kind]
    # Synthetic conversation id: the send has no real chat behind it. The topic
    # leg targets a unique topic nobody is subscribed to (harmless) and the
    # direct leg fans out to the user's registered device tokens.
    conversation_id = f"gocode-notify-{uuid.uuid4()}"
    sent = await dispatcher.send_for_event(
        user_id=user_id,
        conversation_id=conversation_id,
        kind=body.kind,
        title=title,
        body=body.body,
    )
    return NotifySendResponse(
        ok=True, sent=sent, fcm_enabled=dispatcher.fcm_enabled
    )


@notify_router.get("/keys", response_model=list[KeyInfo])
async def list_keys(
    user_id: str = Depends(_require_user_id),
    session_factory: sessionmaker[Session] = Depends(get_session_factory),
) -> list[KeyInfo]:
    """List the caller's active (non-revoked) connected agents (PRD §3.2)."""
    rows = await asyncio.to_thread(_list_keys_for_user, session_factory, user_id)
    return [
        KeyInfo(
            id=r_id,
            label=r_label,
            created_at=r_created,
            last_used_at=r_last_used,
        )
        for (r_id, r_label, r_created, r_last_used) in rows
    ]


@notify_router.delete("/keys/{key_id}")
async def revoke_key(
    key_id: str,
    user_id: str = Depends(_require_user_id),
    session_factory: sessionmaker[Session] = Depends(get_session_factory),
) -> dict:
    """Revoke one of the caller's keys (PRD §3.2).

    Scoped to the JWT ``user_id`` — a key owned by another user is invisible
    here (the ``WHERE user_id = :sub`` filter sees nothing), so a cross-user
    revoke attempt gets the same 404 as a non-existent key (no leak).
    """
    revoked = await asyncio.to_thread(
        _revoke_key_for_user, session_factory, user_id, key_id
    )
    if not revoked:
        raise HTTPException(status.HTTP_404_NOT_FOUND, "key not found")
    return {"ok": True}


# --------------------------------------------------------------------------
# Sync DB helpers (run via asyncio.to_thread — same pattern as routes.py so the
# event loop never blocks on SQLite disk I/O).
# --------------------------------------------------------------------------


def _create_pairing_code(
    session_factory: sessionmaker[Session], user_id: str
) -> Optional[PairingCode]:
    """Insert a fresh pairing code for ``user_id`` or return None if at cap.

    Counts the caller's currently-active (unclaimed, unexpired) codes in Python
    so the check is portable across SQLite's naive-datetime round-trip. Returns
    the inserted (detached) row on success, ``None`` if the per-user active cap
    is reached.
    """
    now = _utcnow()
    with session_factory() as session:
        with session.begin():
            open_codes = session.scalars(
                select(PairingCode).where(
                    PairingCode.user_id == user_id,
                    PairingCode.claimed_at.is_(None),
                )
            ).all()
            active = [
                c
                for c in open_codes
                if (exp := _as_aware(c.expires_at)) is not None and exp > now
            ]
            if len(active) >= MAX_ACTIVE_CODES_PER_USER:
                return None

            code_value = _unique_code(session)
            if code_value is None:
                return None
            row = PairingCode(
                code=code_value,
                user_id=user_id,
                created_at=now,
                expires_at=now + CODE_TTL,
            )
            session.add(row)
        # Return a plain detached snapshot (session is closed) — the route only
        # needs the two scalar fields.
        return PairingCode(
            code=code_value,
            user_id=user_id,
            created_at=now,
            expires_at=now + CODE_TTL,
        )


def _unique_code(session: Session) -> Optional[str]:
    """Generate a 6-digit code whose PK is not already taken (bounded retries)."""
    for _ in range(_CODE_GEN_ATTEMPTS):
        candidate = _gen_code()
        if session.get(PairingCode, candidate) is None:
            return candidate
    return None


def _claim_pairing_code(
    session_factory: sessionmaker[Session],
    code: str,
    label: str,
    plaintext_key: str,
) -> Optional[tuple[str, str]]:
    """Validate + claim a code and mint the bound API key in one transaction.

    Returns ``(user_id, label)`` on success or ``None`` for ANY failure
    (unknown / expired / already-claimed code) so the route can answer with a
    single generic 400. Single-use is enforced by setting ``claimed_at``; the
    ``key_hash`` is stored, never the plaintext.
    """
    now = _utcnow()
    with session_factory() as session:
        with session.begin():
            row = session.get(PairingCode, code)
            if row is None:
                return None
            if row.claimed_at is not None:
                return None
            expires_at = _as_aware(row.expires_at)
            if expires_at is None or expires_at <= now:
                return None

            row.claimed_at = now
            bound_user_id = row.user_id
            session.add(
                AgentApiKey(
                    id=str(uuid.uuid4()),
                    key_hash=hash_api_key(plaintext_key),
                    user_id=bound_user_id,
                    label=label,
                    created_at=now,
                )
            )
        return bound_user_id, label


def _resolve_api_key(
    session_factory: sessionmaker[Session], plaintext: str
) -> Optional[str]:
    """Resolve a plaintext key → its bound ``user_id``; bump ``last_used_at``.

    Returns ``None`` if the key is unknown OR revoked (the route maps both to a
    generic 401). Only an active key yields its bound ``user_id`` — the single
    source of identity for ``/notify/send`` (PRD §0.4 isolation).
    """
    digest = hash_api_key(plaintext)
    with session_factory() as session:
        with session.begin():
            row = session.scalars(
                select(AgentApiKey).where(AgentApiKey.key_hash == digest)
            ).first()
            if row is None or row.revoked_at is not None:
                return None
            row.last_used_at = _utcnow()
            return row.user_id


def _list_keys_for_user(
    session_factory: sessionmaker[Session], user_id: str
) -> list[tuple[str, str, datetime, Optional[datetime]]]:
    """Return ``(id, label, created_at, last_used_at)`` for the user's live keys."""
    with session_factory() as session:
        rows = session.execute(
            select(
                AgentApiKey.id,
                AgentApiKey.label,
                AgentApiKey.created_at,
                AgentApiKey.last_used_at,
            ).where(
                AgentApiKey.user_id == user_id,
                AgentApiKey.revoked_at.is_(None),
            )
        ).all()
    return [tuple(r) for r in rows]  # type: ignore[misc]


def _revoke_key_for_user(
    session_factory: sessionmaker[Session], user_id: str, key_id: str
) -> bool:
    """Set ``revoked_at`` on the ``(user_id, id)`` key if present; True on hit.

    A key owned by another user is invisible (the ``user_id`` filter sees
    nothing), so a cross-user revoke gets the same miss as a non-existent key.
    An already-revoked key returns False (404) — idempotent from the client's
    POV without resurrecting state.
    """
    with session_factory() as session:
        with session.begin():
            row = session.scalars(
                select(AgentApiKey).where(
                    AgentApiKey.user_id == user_id,
                    AgentApiKey.id == key_id,
                    AgentApiKey.revoked_at.is_(None),
                )
            ).first()
            if row is None:
                return False
            row.revoked_at = _utcnow()
            return True


__all__ = [
    "notify_router",
    "_require_notify_user",
    "PairStartResponse",
    "PairClaimRequest",
    "PairClaimResponse",
    "NotifySendRequest",
    "NotifySendResponse",
    "KeyInfo",
    "pair_start",
    "pair_claim",
    "notify_send",
    "list_keys",
    "revoke_key",
]
