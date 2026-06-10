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
import hmac
import json
import logging
import os
import secrets
import string
import threading
import time
import uuid
from datetime import datetime, timedelta, timezone
from typing import Any, Literal, NamedTuple, Optional

from fastapi import APIRouter, Depends, HTTPException, Path, Query, Request, status
from fastapi.responses import JSONResponse
from pydantic import BaseModel, ConfigDict, Field, field_validator, model_validator
from sqlalchemy import select
from sqlalchemy.orm import Session, sessionmaker

from openhands.app_server.user_auth.user_auth import UserAuth, get_user_auth
from openhands.server.auth.permissions import require_ralph_permission

from .dispatcher import CONFLICT_KIND_COPY, LOOP_KIND_COPY, LOOP_KINDS, PushDispatcher
from .loop_oh_jwt import LoopJwtMintUnavailable, mint_loop_oh_jwt
from .models import (
    AgentApiKey,
    InboundWebhook,
    NotifyProjectSettings,
    NotifySettings,
    PairingCode,
    hash_api_key,
)
from .notify_settings_schema import (
    SETTINGS_VERSION,
    NotifySettingsError,
    default_settings,
    deep_merge,
    merge_settings,
    validate_settings,
)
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

# /notify/launch anti-abuse (Remote Autopilot Launch PRD §3.4 invariant 4 / §7
# #3): max 10 server-loop launches per ``gck_`` key per 10-min window. A leaked
# key cannot spin up unbounded server loops. Keyed by the KEY HASH (not the
# user) so the budget binds to the specific credential — mirrors /pair/claim's
# per-IP brute-force defense.
LAUNCH_RATE_WINDOW_S = 600.0
LAUNCH_RATE_MAX = 10

# /notify/send dedupe: coalesce duplicate sends within 30s (PRD §3.2).
DEDUPE_WINDOW_S = 30.0

# Scoped push-only API key format: ``gck_`` + 43 base62 chars (≈256 bits ≈ the
# "32 bytes base62" the PRD calls for; direct char selection avoids the
# leading-zero entropy loss of int-encoding a random byte string).
_API_KEY_PREFIX = "gck_"
_BASE62 = string.digits + string.ascii_lowercase + string.ascii_uppercase
_API_KEY_BODY_LEN = 43

# Inbound webhooks (Notify Inbound-Webhook PRD §2/§3). Each webhook has an
# unguessable uuid4-hex ``webhook_id`` (URL segment) + a one-time signing
# ``secret`` (``whsec_`` + 43 base62 ≈ 256 bits, same entropy as the gck key).
# Cap active (non-revoked) webhooks per user (PRD §D4 — mirrors
# MAX_ACTIVE_CODES_PER_USER) so a user cannot row-spam the store.
_WEBHOOK_SECRET_PREFIX = "whsec_"
MAX_ACTIVE_WEBHOOKS_PER_USER = 25
# Inbound-trigger anti-flood (PRD §3.2): max 60 authenticated fires per webhook
# per 60s window. Applied AFTER the secret check so an attacker who only knows
# the (logged-everywhere) URL cannot exhaust a victim webhook's budget.
WEBHOOK_FIRE_RATE_WINDOW_S = 60.0
WEBHOOK_FIRE_RATE_MAX = 60
# The kinds an inbound builder may signal (PRD §3.2). Anything else (including
# the CLI-only loop/conflict kinds) normalizes to ``finished`` copy so an
# unexpected ``kind`` never 500s the fan-out.
_INBOUND_KINDS: frozenset[str] = frozenset({"finished", "error", "awaiting_input"})
# Public base for the fully-qualified inbound URL handed back on create/rotate
# (PRD §3.1). Overridable so non-prod deployments hand out their own host.
_WEBHOOK_PUBLIC_BASE = os.environ.get(
    "POCKETHANDS_PUBLIC_BASE_URL", "https://oh.jeltechsolutions.com"
).rstrip("/")
# Max length of a sanitized free-text source label (PRD §2/§D2).
_SOURCE_LABEL_MAX = 32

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
    **{kind: title for kind, (title, _body) in CONFLICT_KIND_COPY.items()},
}

# Per-kind default BODY copy used when the caller omits ``body``. The funnel
# CLI (gocode-notify) usually omits a body, so without this the tray entry was
# title-only. The client builds the *displayed* title/source-prefix from the
# ``data.source`` field (see ``firebase_push_notification_service.dart``); the
# server's job is just to ship a sensible detailed body + the raw
# ``source``/``project``/``autopilot`` fields so the client can present them.
_DEFAULT_BODIES: dict[str, str] = {
    "finished": "Your coding run finished — tap to review.",
    "error": "Your coding run hit an error — tap to see what happened.",
    "awaiting_input": "Your coding run is waiting on you — tap to respond.",
    **{kind: body for kind, (_title, body) in LOOP_KIND_COPY.items()},
    **{kind: body for kind, (_title, body) in CONFLICT_KIND_COPY.items()},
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
    # Stable ``external_chat_id`` of a synced IDE transcript (gocode-sync). When
    # present it is forwarded as ``data.ide_chat_id`` so tapping the push
    # deep-links straight to the read-only synced-chat viewer (the Flutter side
    # decodes + routes it). 32-hex sha256 prefix; validated loosely (hex, bounded
    # length) so a malformed value is rejected rather than poisoning the payload.
    ide_chat_id: Optional[str] = Field(
        default=None, min_length=8, max_length=64, pattern=r"^[0-9a-f]+$"
    )
    # Free-text chat/PRD title folded into the notification BODY (``<project> ›
    # <chat> · <body>``) so the push names WHICH chat finished. Forwarded as
    # ``data.chat`` (the client's ``decorateNotificationBody`` consumes it).
    # Optional — absent for legacy/loop sends that don't name a chat.
    chat: Optional[str] = Field(default=None, max_length=255)
    # Whether this run was an Autopilot (Ralph/Homer autonomous loop) rather
    # than a hand-driven chat. Forwarded to the client in ``data.autopilot`` so
    # the notification title can flag it ("Autopilot finished" vs plain
    # "finished"). Defaults False so existing CLI callers (which never send it)
    # are unchanged. Funnel ``--source ralph|homer`` callers may also imply
    # autopilot, but the explicit flag is authoritative.
    autopilot: bool = False


class NotifySendResponse(BaseModel):
    model_config = ConfigDict(extra="forbid")

    ok: bool
    sent: int
    fcm_enabled: bool


# Max length of the free-text IDE label on a launch (PRD §3.3 — sanitized to
# <= 32 chars). Mirrors ``_SOURCE_LABEL_MAX``. The banner-injection
# sanitization itself lives in :func:`_sanitize_ide_label` (§7 #8) and is
# applied at the request boundary by ``LaunchRequest._sanitize_ide``.
_LAUNCH_IDE_LABEL_MAX = 32

# Max length of the synthesized/decoded PRD title that reaches the
# completion/halt push banner (PRD §3.3 banner "Autopilot (from <IDE>) —
# done"; §7 #8). The launch handler does not yet derive the title (that is the
# T3 ``_spawn_loop`` wiring), but the sanitizer that T3/T4 MUST funnel the
# title through lives here next to the IDE-label sanitizer so there is ONE
# banner-safety primitive. A title is longer-form than the IDE chip, so it gets
# a roomier (but still bounded) cap.
_LAUNCH_PRD_TITLE_MAX = 120

# Remote Autopilot Launch PRD §3.4 invariant 6 / §7 #5: a ``runner_kind``
# override on a launch is VALIDATED against the SAME set of per-iter runner
# kinds the JWT ``/start`` path allows (mirrors ``ralph._VALID_RUNNER_KINDS`` and
# ``.ralph/config.json`` ``runner._kind_options``). Defined LOCALLY here rather
# than imported from ``openhands.server.routes.ralph`` so the ``push`` package
# stays importable in the overlay unit-test venv — the SAME discipline
# ``loop_oh_jwt`` follows (importing the ralph route module would pull the heavy
# supervisor/app-server dependency tree). The default stays
# ``openhands-conversation``; a non-conversation kind (``python`` /
# ``claude-tmux``) is a VALID override but is STILL per-user isolated — it spawns
# under the bound key→user identity exactly like the default, just with a runner
# that needs no OH JWT. An unrecognized kind is a 422 (request-validation error)
# before the handler runs, so it never reaches the (expensive) mint/spawn.
_LAUNCH_VALID_RUNNER_KINDS = frozenset(
    {'claude-tmux', 'python', 'openhands-conversation'}
)
_LAUNCH_DEFAULT_RUNNER_KIND = 'openhands-conversation'

# Remote Autopilot Launch PRD §3.2/§3.3: every loop started through this bridge
# is server-forced to this origin (the client CANNOT set it — ``extra="forbid"``
# rejects a body ``origin``). It is stamped into the 202 response (and, in T4,
# the loop state/owner metadata + the completion push) so the app + notifications
# can badge "Autopilot (from <IDE>)".
_LAUNCH_ORIGIN = 'ide-launch'

# Prefix for the server-side-generated conversation id that doubles as the loop's
# ``project_id`` (Remote Autopilot Launch PRD §3.2 step 6: an IDE launch has no
# originating app conversation, so the server mints a fresh id that satisfies the
# app's ``projectId == conversation id`` invariant). A uuid keeps it collision-free
# and unguessable.
_LAUNCH_PROJECT_ID_PREFIX = 'ide-launch'

# The app deep-link template the 202 hands back (Remote Autopilot Launch PRD §3.2
# step 8): opens the conversation/Autopilot view for the freshly-started loop. The
# id is a server-minted uuid (no untrusted free text), so no sanitization is
# needed here — the banner-injection surface is the ``ide``/``prd_title`` labels,
# defused at the request boundary + by :func:`_sanitize_prd_title`.
_LAUNCH_DEEP_LINK_TEMPLATE = 'gocode://conversation/{project_id}'


def _sanitize_banner_label(raw: Optional[str], *, max_len: int) -> Optional[str]:
    """Make a free-text label safe to splice into a user-facing notification
    banner / deep link (Remote Autopilot Launch PRD §3.3 / §7 #8).

    The only free-text values that reach the completion/halt push banner
    ("Autopilot (from <IDE>) — done") are the ``ide`` label and the synthesized
    ``prd_title``. If either were echoed raw it could smuggle a CR/LF or other
    control char into what is meant to be a single-line banner (or break the
    ``gocode://conversation/<id>`` deep-link template a client builds around it).
    This is the one place that defuses that, by:

    * mapping ANY whitespace (incl. ``\\r`` / ``\\n`` / ``\\t``) to a plain
      space, so a smuggled line break can never split the banner into a second
      forged line (and adjacent words stay readable rather than fusing);
    * dropping every remaining non-printable code point (the C0/C1 control
      range that is not whitespace);
    * collapsing internal whitespace runs to a single space (no multi-space /
      tab spoofing of banner structure) and stripping;
    * capping at ``max_len`` code points (the PRD bound).

    Returns ``None`` when the input is empty/blank or sanitizes to empty, so the
    caller OMITS the "(from X)" suffix entirely rather than rendering "(from )"
    (PRD §3.3 "Unknown/blank → omit the 'from X' suffix"). Pure + side-effect
    free so both the request-boundary validator and the T3/T4 banner-build path
    can share it.
    """
    candidate = raw or ""
    # Whitespace (incl. CR/LF/TAB) → a single space; other non-printable control
    # chars are dropped. Result is guaranteed to contain no line breaks.
    candidate = "".join(
        " " if ch.isspace() else ch
        for ch in candidate
        if ch.isspace() or ch.isprintable()
    )
    # Collapse whitespace runs to one space + strip leading/trailing.
    candidate = " ".join(candidate.split())
    candidate = candidate[:max_len].strip()
    return candidate or None


def _sanitize_ide_label(raw: Optional[str]) -> Optional[str]:
    """Banner-safe ``ide`` label (≤ :data:`_LAUNCH_IDE_LABEL_MAX` chars) or
    ``None`` to omit the "(from X)" banner suffix (PRD §3.3 / §7 #8)."""
    return _sanitize_banner_label(raw, max_len=_LAUNCH_IDE_LABEL_MAX)


def _sanitize_prd_title(raw: Optional[str]) -> Optional[str]:
    """Banner-safe PRD title (≤ :data:`_LAUNCH_PRD_TITLE_MAX` chars) or ``None``
    (PRD §3.3 / §7 #8). The T3 spawn wiring derives the title from the
    synthesized/decoded PRD; it MUST funnel it through here before stamping it
    into loop state or the push payload so a crafted ``prd_markdown`` heading
    cannot inject a line break / control char into the banner."""
    return _sanitize_banner_label(raw, max_len=_LAUNCH_PRD_TITLE_MAX)


class LaunchRequest(BaseModel):
    """Body for ``POST /notify/launch`` — start a server-side Autopilot loop
    from a headless desktop authed by a ``gck_`` key (Remote Autopilot Launch
    PRD §3.2).

    ``extra="forbid"`` is the §7 #1 / §3.4-invariant-1 isolation contract: the
    caller can NOT smuggle a ``user_id`` (nor the server-forced ``origin``) — the
    owning user is resolved ONLY from the ``gck_`` key→user binding
    (:func:`_require_api_key_user`), never the body. Exactly one of ``message``
    / ``prd_markdown`` is required (422 on neither/both).
    """

    model_config = ConfigDict(extra="forbid", str_strip_whitespace=True)

    # Exactly one of these two is required (validated below). ``message`` → the
    # synthesize→loop path; ``prd_markdown`` → a pre-written checkbox PRD.
    message: Optional[str] = Field(default=None, max_length=20000)
    prd_markdown: Optional[str] = Field(default=None, max_length=1_000_000)
    prd_filename: Optional[str] = Field(default=None, max_length=255)
    selected_repository: Optional[str] = Field(default=None, max_length=255)
    branch_suffix: Optional[str] = Field(default=None, max_length=255)
    # Optional per-iter runner override (PRD §3.4 invariant 6 / §7 #5). ``None`` ⇒
    # the default ``openhands-conversation`` (resolved via ``effective_runner_kind``
    # downstream); an explicit value MUST be one of ``_LAUNCH_VALID_RUNNER_KINDS``
    # or the request is a 422 (see ``_validate_runner_kind``). ``max_length`` is a
    # cheap pre-bound; the membership check is the real gate.
    runner_kind: Optional[str] = Field(default=None, max_length=64)
    model_override: Optional[str] = Field(default=None, max_length=255)
    ide: Optional[str] = Field(default=None, max_length=_LAUNCH_IDE_LABEL_MAX)

    @field_validator("runner_kind")
    @classmethod
    def _validate_runner_kind(cls, value: Optional[str]) -> Optional[str]:
        """Reject an unrecognized ``runner_kind`` override (PRD §3.4 invariant 6
        / §7 #5). ``str_strip_whitespace`` already trimmed, so a blank override
        is ``""`` → normalised to ``None`` (falls back to the default). Any
        non-empty value outside :data:`_LAUNCH_VALID_RUNNER_KINDS` raises → 422
        before the handler runs, so a bad kind never reaches the mint/spawn."""
        if not value:
            return None
        if value not in _LAUNCH_VALID_RUNNER_KINDS:
            raise ValueError(
                "runner_kind must be one of "
                f"{sorted(_LAUNCH_VALID_RUNNER_KINDS)}"
            )
        return value

    @field_validator("ide")
    @classmethod
    def _sanitize_ide(cls, value: Optional[str]) -> Optional[str]:
        """Defuse banner injection via the free-text ``ide`` label AT the request
        boundary (PRD §3.3 / §7 #8). Sanitizing here — not in some later
        banner-build call — means EVERY downstream reader (loop state/owner
        metadata, the ``send_ralph_event`` push payload, the app banner, the
        deep link) receives an already control-char-free, single-line, ≤32-char
        value (or ``None`` so the "(from X)" suffix is omitted). Defence at the
        boundary means no later task can forget to sanitize. The field's
        ``max_length`` still rejects a grossly oversized label with a 422 before
        this runs; this strips control chars / collapses whitespace on what
        remains."""
        return _sanitize_ide_label(value)

    @model_validator(mode="after")
    def _exactly_one_source(self) -> "LaunchRequest":
        # ``str_strip_whitespace`` already trimmed, so a blank string is "".
        has_message = bool(self.message)
        has_prd = bool(self.prd_markdown)
        if has_message == has_prd:
            raise ValueError(
                "exactly one of 'message' or 'prd_markdown' is required"
            )
        return self

    @property
    def effective_runner_kind(self) -> str:
        """The runner kind the loop will actually use: the validated override, or
        the PRD default ``openhands-conversation`` when unset (§3.4 invariant 6).
        Single source of the default-resolution the spawn wiring (T3) consumes —
        guaranteed to be a member of :data:`_LAUNCH_VALID_RUNNER_KINDS`."""
        return self.runner_kind or _LAUNCH_DEFAULT_RUNNER_KIND


class KeyInfo(BaseModel):
    model_config = ConfigDict(extra="forbid")

    id: str
    label: str
    created_at: datetime
    last_used_at: Optional[datetime] = None


class GlobalSettingsPutRequest(BaseModel):
    """Body for ``PUT /notify/settings`` — a partial settings diff (PRD §3.3).

    ``settings`` is the (possibly partial) §3.4 blob; it is validated +
    deep-merged over the stored global blob, the same semantics as
    ``agent_settings_diff``. ``updated_by`` is an optional friendly editor label
    (e.g. ``"cli:MacBook"``); when omitted the server stamps the auth source.
    ``extra="forbid"`` blocks a smuggled ``user_id`` at the top level (422); the
    inner blob's own unknown keys are rejected by the §3.4 validator (also 422).
    """

    model_config = ConfigDict(extra="forbid")

    settings: dict[str, Any] = Field(default_factory=dict)
    updated_by: Optional[str] = Field(default=None, max_length=32)


class ProjectSettingsPutRequest(BaseModel):
    """Body for ``PUT /notify/settings/projects/{repo_key}`` (PRD §3.3).

    ``overrides`` is the per-repo override diff (validated + deep-merged over any
    existing override). ``repo_label`` is the friendly ``owner/repo`` shown in
    the app's per-project list. Same ``extra="forbid"`` isolation contract.
    """

    model_config = ConfigDict(extra="forbid")

    overrides: dict[str, Any] = Field(default_factory=dict)
    repo_label: Optional[str] = Field(default=None, max_length=255)
    updated_by: Optional[str] = Field(default=None, max_length=32)


class KeyRenameRequest(BaseModel):
    """Body for ``PATCH /notify/keys/{id}`` — rename a connected machine."""

    model_config = ConfigDict(extra="forbid", str_strip_whitespace=True)

    label: str = Field(min_length=1, max_length=255)


class NotifySettingsResponse(BaseModel):
    model_config = ConfigDict(extra="forbid")

    settings: dict[str, Any]
    updated_at: Optional[datetime] = None
    updated_by: str = ""


class ProjectOverrideInfo(BaseModel):
    model_config = ConfigDict(extra="forbid")

    repo_key: str
    repo_label: str
    overrides: dict[str, Any]
    updated_at: Optional[datetime] = None
    updated_by: str = ""


# --------------------------------------------------------------------------
# Inbound-webhook management schemas (Notify Inbound-Webhook PRD §3.1) —
# JWT-authed CRUD for the app's "Webhooks" screen. ``extra="forbid"`` blocks a
# smuggled ``user_id`` (422). The plaintext ``secret`` appears ONLY in the
# create/rotate responses, NEVER in a list (PRD §0.4 invariant 2 / §2).
# --------------------------------------------------------------------------


class WebhookCreateRequest(BaseModel):
    """Body for ``POST /notify/webhooks`` — create one inbound webhook."""

    model_config = ConfigDict(extra="forbid", str_strip_whitespace=True)

    label: str = Field(min_length=1, max_length=255)
    source_label: Optional[str] = Field(default=None, max_length=_SOURCE_LABEL_MAX)


class WebhookInfo(BaseModel):
    """A webhook as returned by ``GET /notify/webhooks`` — NO secret."""

    model_config = ConfigDict(extra="forbid")

    webhook_id: str
    url: str
    label: str
    source_label: str
    created_at: datetime
    last_fired_at: Optional[datetime] = None
    fire_count: int = 0


class WebhookCreateResponse(BaseModel):
    """Response for create/rotate — carries the plaintext ``secret`` ONCE."""

    model_config = ConfigDict(extra="forbid")

    webhook_id: str
    url: str
    secret: str
    label: str
    source_label: str


class WebhookFireRequest(BaseModel):
    """Body for the inbound trigger ``POST /hook/{webhook_id}`` (PRD §3.2).

    Every field is OPTIONAL; a bare ``{}`` (or no body) fires a default
    ``finished`` push. ``extra="forbid"`` blocks a smuggled ``user_id`` or
    ``source`` — both are resolved from the webhook ROW, never the body
    (PRD §0.4 isolation). ``kind`` is free text (not a strict enum) because an
    unknown ``kind`` must degrade to ``finished`` copy rather than 422 (PRD §3.2
    "unknown kind → finished copy").
    """

    model_config = ConfigDict(extra="forbid", str_strip_whitespace=True)

    kind: str = Field(default="finished", max_length=32)
    title: Optional[str] = Field(default=None, max_length=255)
    body: Optional[str] = Field(default=None, max_length=2000)
    project: Optional[str] = Field(default=None, max_length=255)
    # Optional deep-link the notification opens; forwarded verbatim in the FCM
    # ``data`` payload (non-reserved key) for the client to honour.
    url: Optional[str] = Field(default=None, max_length=2000)


class WebhookFireResponse(BaseModel):
    """Response for a successful inbound fire — ``202 {status, devices}`` (§3.2)."""

    model_config = ConfigDict(extra="forbid")

    status: str
    devices: int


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


class _NotifyIdentity(NamedTuple):
    """The auth-resolved caller of a Notify-settings endpoint.

    ``user_id`` is the only identity any handler trusts (PRD §0.4). ``source``
    records WHICH door the caller came through — ``"cli"`` (a ``gck_`` push key)
    or ``"app"`` (a JWT) — so writes can stamp ``updated_by`` for the app's
    "changed from your MacBook 2m ago" surfacing (PRD §3.6) without a second
    query. It is a display hint, never an isolation input.
    """

    user_id: str
    source: str


async def _require_notify_identity(
    request: Request,
    session_factory: sessionmaker[Session] = Depends(get_session_factory),
) -> _NotifyIdentity:
    """Resolve the caller's ``user_id`` + auth source from EITHER path (PRD §3.3).

    The Notify-settings endpoints are editable by both the headless CLI (which
    holds a scoped ``gck_…`` push key, no JWT) and the phone app (which holds a
    JWT, no push key). This dual-auth dependency tries the ``gck_`` key FIRST,
    then falls back to the OpenHands ``UserAuth`` JWT, and resolves to exactly
    the bound ``user_id`` either way — never a body-supplied id (every request
    schema stays ``extra="forbid"``, so a smuggled ``user_id`` is a 422 before
    the handler runs, and is never read here regardless).

    Resolution:
    - A ``Bearer gck_…`` header is unambiguously the CLI path: resolve it via
      :func:`_resolve_api_key`. A valid key → its bound ``user_id`` (source
      ``"cli"``); an unknown or revoked ``gck_`` key → 401 (we do NOT silently
      fall through to the JWT path — a presented-but-bad key is a failed auth
      attempt, not "try the other door"). The same generic message hides which
      condition failed.
    - Otherwise fall back to the JWT: :func:`get_user_auth` → ``get_user_id()``
      (source ``"app"``). A present identity wins; a missing one → 401.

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
        return _NotifyIdentity(user_id=user_id, source="cli")

    user_auth: UserAuth = await get_user_auth(request)
    user_id = await user_auth.get_user_id()
    if not user_id:
        raise HTTPException(status.HTTP_401_UNAUTHORIZED, "Invalid credentials")
    return _NotifyIdentity(user_id=user_id, source="app")


async def _require_notify_user(
    identity: _NotifyIdentity = Depends(_require_notify_identity),
) -> str:
    """Resolve the caller's ``user_id`` from EITHER auth path (PRD §3.3).

    Thin wrapper over :func:`_require_notify_identity` for handlers that only
    need the ``user_id`` (the source hint is irrelevant to them). Kept as a
    distinct dependency so existing call sites + tests are unchanged.
    """
    return identity.user_id


# --------------------------------------------------------------------------
# In-memory rate-limit + dedupe state (per-process; cheap and good enough for
# the brute-force/double-fire defenses the PRD calls for — §3.2).
# --------------------------------------------------------------------------

_state_lock = threading.Lock()
# IP → list[monotonic timestamps] of recent /pair/claim attempts.
_claim_attempts: dict[str, list[float]] = {}
# (user_id, dedupe_key) → monotonic expiry time of the dedupe window.
_dedupe_cache: dict[tuple[str, str], float] = {}
# webhook_id → list[monotonic timestamps] of recent authenticated inbound fires
# (PRD §3.2 rate limit). Keyed by webhook so one builder's flood cannot starve
# another's budget.
_webhook_fire_attempts: dict[str, list[float]] = {}
# key_hash → list[monotonic timestamps] of recent /notify/launch attempts
# (Remote Autopilot Launch PRD §3.4 invariant 4). Keyed by the ``gck_`` key hash
# so a leaked key has its own bounded launch budget (never the plaintext key).
_launch_attempts: dict[str, list[float]] = {}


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


def _check_webhook_fire_rate(webhook_id: str) -> bool:
    """Record an inbound fire for ``webhook_id``; True if within budget (§3.2).

    Prunes timestamps older than :data:`WEBHOOK_FIRE_RATE_WINDOW_S`, appends the
    current fire, and returns False once the window count exceeds
    :data:`WEBHOOK_FIRE_RATE_MAX` (route → 429). Called ONLY after the secret
    check so unauthenticated probes never consume a victim's budget.
    """
    now = _now_monotonic()
    cutoff = now - WEBHOOK_FIRE_RATE_WINDOW_S
    with _state_lock:
        bucket = [t for t in _webhook_fire_attempts.get(webhook_id, ()) if t >= cutoff]
        bucket.append(now)
        _webhook_fire_attempts[webhook_id] = bucket
        return len(bucket) <= WEBHOOK_FIRE_RATE_MAX


def _check_launch_rate(key_hash: str) -> bool:
    """Record a launch attempt for ``key_hash``; True if within budget (§3.4 #4).

    Prunes timestamps older than :data:`LAUNCH_RATE_WINDOW_S`, appends the
    current attempt (counted whether or not the launch ultimately succeeds — a
    leaked key's budget is consumed by every authenticated call), and returns
    False once the window count exceeds :data:`LAUNCH_RATE_MAX` (route → 429).
    Keyed by the ``gck_`` key hash so the cap binds to the specific credential,
    not the user — mirrors :func:`_check_claim_rate`.
    """
    now = _now_monotonic()
    cutoff = now - LAUNCH_RATE_WINDOW_S
    with _state_lock:
        bucket = [t for t in _launch_attempts.get(key_hash, ()) if t >= cutoff]
        bucket.append(now)
        _launch_attempts[key_hash] = bucket
        return len(bucket) <= LAUNCH_RATE_MAX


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
        _webhook_fire_attempts.clear()
        _launch_attempts.clear()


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


def _mint_webhook_secret() -> str:
    """Return a fresh ``whsec_…`` inbound-webhook signing secret (once)."""
    body = "".join(secrets.choice(_BASE62) for _ in range(_API_KEY_BODY_LEN))
    return f"{_WEBHOOK_SECRET_PREFIX}{body}"


def _sanitize_source_label(raw: Optional[str], *, fallback: str) -> str:
    """Normalize a free-text source label (PRD §2/§D2).

    Strips control chars + surrounding whitespace and caps the result at
    :data:`_SOURCE_LABEL_MAX`. An empty/None value (or one that sanitizes to
    empty) falls back to ``fallback`` (the webhook label) so the tray entry
    reads "Lovable" rather than a blank source. The dispatcher applies the
    final title-casing at consume time (PRD §4) — here we only persist a clean,
    bounded value.
    """
    candidate = (raw or "").strip()
    if not candidate:
        candidate = (fallback or "").strip()
    # Drop ASCII/Unicode control chars so a smuggled newline can't corrupt a
    # log line or tray label.
    candidate = "".join(ch for ch in candidate if ch.isprintable())
    candidate = candidate.strip()[:_SOURCE_LABEL_MAX]
    return candidate or "webhook"


def _webhook_url(webhook_id: str) -> str:
    """Build the fully-qualified inbound URL for a webhook (PRD §3.1)."""
    return f"{_WEBHOOK_PUBLIC_BASE}/api/v1/notify/hook/{webhook_id}"


def _webhook_candidate_digest(request: Request) -> Optional[str]:
    """Extract the inbound secret from any accepted header → its SHA-256 digest.

    Accepts the three transports a builder might use (PRD §3.2), in priority
    order:

    1. ``Authorization: Bearer <secret>`` — the plaintext secret; server hashes
       it (:func:`hash_api_key`) to get the digest.
    2. ``X-PocketHands-Secret: <secret>`` — same, for builders that reserve the
       ``Authorization`` header.
    3. ``X-PocketHands-Signature: sha256=<hex>`` — the client already sent
       ``SHA-256(secret)``, so the hex IS the digest (compared as-is; per D1 we
       never store the plaintext needed to key a true body-HMAC).

    Returns the lowercase-hex SHA-256 to constant-time-compare against the row's
    ``secret_hash``, or ``None`` when no secret header is present (route → 401).
    """
    auth = request.headers.get("authorization")
    if auth:
        parts = auth.split(None, 1)
        if len(parts) == 2 and parts[0].lower() == "bearer" and parts[1].strip():
            return hash_api_key(parts[1].strip())
    secret_hdr = request.headers.get("x-pockethands-secret")
    if secret_hdr and secret_hdr.strip():
        return hash_api_key(secret_hdr.strip())
    sig = request.headers.get("x-pockethands-signature")
    if sig:
        sig = sig.strip()
        prefix = "sha256="
        if sig.lower().startswith(prefix) and sig[len(prefix):].strip():
            return sig[len(prefix):].strip().lower()
    return None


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


# Presence request/response schemas (T-S2 / PRD §5.1)


class PresenceRequest(BaseModel):
    """Body for ``POST /notify/presence`` — set/clear foreground presence."""

    model_config = ConfigDict(extra="forbid", str_strip_whitespace=True)

    conversation_id: Optional[str] = Field(
        default=None, max_length=255, description="The chat id, or null to clear"
    )


class PresenceResponse(BaseModel):
    """Response for ``POST /notify/presence`` — TTL confirmation."""

    model_config = ConfigDict(extra="forbid")

    ok: bool
    ttl_s: float


@notify_router.post("/presence", response_model=PresenceResponse)
async def set_presence(
    body: PresenceRequest,
    user_id: str = Depends(_require_user_id),
    dispatcher: PushDispatcher = Depends(get_dispatcher),
) -> PresenceResponse:
    """Set/clear the caller's foreground presence (T-S2 / PRD §5.1).

    JWT-authed. ``conversation_id`` is the chat the user is actively viewing,
    or ``None`` if the app is backgrounded / on the list screen. Presence has
    a TTL (default 45s) so a missed heartbeat doesn't wedge suppression forever.
    Best-effort, always returns 200 — the presence map is in-memory only.
    """
    dispatcher.set_presence(user_id=user_id, conversation_id=body.conversation_id)
    return PresenceResponse(
        ok=True,
        ttl_s=dispatcher._presence_ttl_s,
    )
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
    # The funnel CLI usually omits a body — fall back to the per-kind default so
    # the tray entry is never title-only (PRD: "detailed body of what finished").
    msg_body = body.body or _DEFAULT_BODIES.get(body.kind)
    # Synthetic conversation id: the send has no real chat behind it. The topic
    # leg targets a unique topic nobody is subscribed to (harmless) and the
    # direct leg fans out to the user's registered device tokens.
    conversation_id = f"gocode-notify-{uuid.uuid4()}"
    # Forward source / project / autopilot to the FCM ``data`` payload (string
    # only — FCM rejects non-strings) so the client can (a) prefix the title
    # with the IDE/source ("Cursor" / "Claude" / "GoCode") + an Autopilot flag,
    # and (b) deep-link a funnel/IDE notification to the named project instead of
    # the phantom ``gocode-notify-<uuid>`` chat (which 500s — no such
    # conversation). These are NON-reserved keys so ``build_payload`` carries
    # them verbatim. ``finished``/``error``/``awaiting_input`` funnel sends are
    # external IDE events here (the in-app chat path lives in ``hooks.py``), so
    # they get the source/project too.
    data_extra: dict[str, str] = {"source": body.source}
    if body.project:
        data_extra["project"] = body.project
    # Deep-link target: when the caller (gocode-notify on-stop) computed the
    # synced chat's id, forward it so the client opens THAT chat on tap instead
    # of falling back to Home. Non-reserved key → carried verbatim by
    # ``build_payload``. Absent for non-synced sends (legacy pushes unchanged).
    if body.ide_chat_id:
        data_extra["ide_chat_id"] = body.ide_chat_id
    # Chat/PRD title → body context ("<project> › <chat> · <copy>") so the push
    # names which chat finished. Non-reserved key; carried verbatim.
    if body.chat:
        data_extra["chat"] = body.chat
    # Autopilot badge resolution (accuracy-first, no false positives):
    #   * ``loop_completed`` / ``loop_halted`` are emitted EXCLUSIVELY by
    #     autonomous loop runners (Ralph / Homer / any third-party autopilot
    #     script that funnels through ``/notify/send``). A hand-driven chat turn
    #     sends ``finished`` / ``error`` / ``awaiting_input`` — NEVER a loop
    #     kind — so keying the badge off the kind cannot mislabel a normal chat.
    #   * This makes the distinction DYNAMIC: any external loop runner that sends
    #     a loop kind automatically gets the "Autopilot" tray prefix without
    #     having to opt in via the ``autopilot`` flag.
    #   * The explicit ``body.autopilot`` flag still forces the badge on (e.g.
    #     for a runner that wants an Autopilot-labelled ``finished``), so it is
    #     OR-ed in rather than overriding the kind-based inference.
    if body.autopilot or body.kind in LOOP_KINDS:
        data_extra["autopilot"] = "true"
    sent = await dispatcher.send_for_event(
        user_id=user_id,
        conversation_id=conversation_id,
        kind=body.kind,
        title=title,
        body=msg_body,
        data_extra=data_extra,
    )
    return NotifySendResponse(
        ok=True, sent=sent, fcm_enabled=dispatcher.fcm_enabled
    )


async def _resolve_launch_prd(user_id: str, body: LaunchRequest) -> str:
    """Resolve the checkbox PRD the launched loop will run (Remote Autopilot
    Launch PRD §3.2 step 2 + step 5).

    Two paths, mirroring the JWT ``/start`` + ``/synthesize`` endpoints EXACTLY
    (reusing the SAME ``openhands.server.routes.ralph`` helpers, so an IDE-launched
    loop and an app-launched one are byte-identical):

    * ``prd_markdown`` given → base64-decode it (422 on garbage) and require at
      least one ``- [ ]`` tracker checkbox (422 ``no_tracker_checkboxes``).
    * ``message`` given → run the SAME synthesis turn ``/synthesize`` uses; on ANY
      LLM failure (machinery absent / empty / no checkboxes) fall back to the
      deterministic checkbox PRD so the result ALWAYS passes
      ``_require_checkboxes`` — NEVER a 5xx (PRD §3.2 step 5 "never 5xx").

    The ralph route helpers are imported LAZILY (not at module top-level) so the
    ``push`` package stays importable in the overlay unit-test venv without the
    heavy supervisor/app-server dependency tree — the SAME discipline
    ``loop_oh_jwt`` and ``_LAUNCH_VALID_RUNNER_KINDS`` follow.
    """
    from openhands.server.routes.ralph import (
        _count_checkboxes,
        _decode_prd,
        _require_checkboxes,
    )
    from openhands.server.routes.ralph_synthesis import (
        build_fallback_prd,
        synthesize_prd_markdown,
    )

    if body.prd_markdown is not None:
        prd = _decode_prd(body.prd_markdown)
        _require_checkboxes(prd)
        return prd

    message = (body.message or '').strip()
    prd = await synthesize_prd_markdown(
        user_id,
        message,
        selected_repository=body.selected_repository,
    )
    if not prd or _count_checkboxes(prd) == 0:
        # Deterministic fallback so the downstream spawn never 422s with
        # ``no_tracker_checkboxes`` (PRD §3.2 step 5). Logged as an aggregate
        # signal (no message body, no secret) so a broken user LLM profile is
        # observable — mirrors the ``/synthesize`` fallback audit line.
        reason = 'llm_unavailable_or_empty' if not prd else 'llm_no_checkboxes'
        prd = build_fallback_prd(message)
        logger.info(
            'notify launch used deterministic fallback PRD (reason=%s, has_repo=%s)',
            reason,
            body.selected_repository is not None,
        )
    _require_checkboxes(prd)
    return prd


async def _spawn_launch_loop(
    *,
    user_id: str,
    project_id: str,
    prd: str,
    oh_jwt: str,
    runner_kind: str,
    model_override: Optional[str],
    prd_filename: Optional[str],
    branch_suffix: Optional[str],
    origin: Optional[str] = None,
    ide: Optional[str] = None,
) -> dict[str, Any]:
    """Spawn the loop through the SHARED ralph ``_spawn_loop`` (Remote Autopilot
    Launch PRD §3.2 step 7).

    Reuses the JWT path's spawn internals verbatim — model resolution (override →
    "Default Ralph Wiggums Loop Model" → active profile), supervisor
    ``start_loop``, and owner registration (``_register_project_owner``, so a
    later ``/api/v1/ralph/notify`` push is authorized) — passing the server-MINTED
    OH JWT via ``oh_jwt_override`` instead of an inbound header (the headless
    desktop never held one). Lazily imported (overlay import-discipline). Returns
    the supervisor's loop status dict (carries ``loop_id``).

    ``origin``/``ide`` are the §3.3 origin-labelling fields stamped into the loop's
    owner metadata at spawn (``origin="ide-launch"`` + the sanitized IDE label) so
    the app + the completion/halt push can badge "Autopilot (from <IDE>)". They
    flow straight into ``_spawn_loop`` → ``_register_project_owner`` (additive — a
    JWT-launched loop passes neither).

    A dedicated seam so tests can either monkeypatch it (route-shape assertions)
    or drive it against a fake supervisor (owner-registration assertion).
    """
    from openhands.server.routes.ralph import _spawn_loop, get_supervisor

    supervisor = get_supervisor()
    return await _spawn_loop(
        None,
        supervisor,
        user_id,
        project_id=project_id,
        prd=prd,
        runner_kind=runner_kind,
        model_override=model_override,
        prd_filename=prd_filename or 'ralph-prd.md',
        branch_suffix=branch_suffix,
        oh_jwt_override=oh_jwt,
        origin=origin,
        ide=ide,
    )


async def _launch_loop(
    *,
    user_id: str,
    body: LaunchRequest,
    session_factory: sessionmaker[Session],
) -> JSONResponse:
    """Start the per-user server-side Autopilot loop for an IDE launch and return
    the ``202`` projection (Remote Autopilot Launch PRD §3.1/§3.2/§3.3).

    Order is the security contract: permission gate (cheap) → mint (expensive) →
    PRD resolve → spawn. ``user_id`` is the ``gck_`` key→user binding ONLY (§7 #1)
    — the body cannot supply identity (``extra="forbid"``). Tests monkeypatch this
    to assert the resolved owner, or monkeypatch :func:`_spawn_launch_loop` to
    assert the wired spawn without a real supervisor.
    """
    # §3.4 invariant 5 / §7 #4: respect the SAME ``ralph:start`` permission gate
    # the JWT ``/start`` path enforces (``require_ralph_permission``) — but for the
    # identity resolved from the ``gck_`` key→user binding ONLY (never the body).
    # A 403 here means the bound GitHub identity is not on the Ralph allow-list.
    # Checked BEFORE the (expensive) mint so a forbidden caller never reaches the
    # credential machinery; a leaked key for a non-allow-listed user launches
    # nothing.
    require_ralph_permission(user_id, 'ralph:start')

    # T2 (PRD §3.1 Option A / D1): mint the loop's OH credential from the trusted
    # key→user binding BEFORE any spawn. The desktop only ever held a ``gck_``
    # key; the server alone can mint the OH JWT the ``openhands-conversation``
    # runner needs. Minted for the BOUND ``user_id`` ONLY, short-TTL (≤24h), and
    # held in-process — it is NEVER returned to the caller, logged, or persisted
    # (matching the existing ``RALPH_OH_JWT`` discipline). If the signing
    # machinery is absent → ``503 mint_unavailable`` (D1: never degrade silently),
    # NOT a 5xx stacktrace.
    try:
        oh_jwt = mint_loop_oh_jwt(user_id)
    except LoopJwtMintUnavailable:
        # Deliberately log NOTHING about the token / secret here (D1: never
        # logged) — the bare 503 detail is the only thing that leaves the server.
        raise HTTPException(
            status.HTTP_503_SERVICE_UNAVAILABLE, "mint_unavailable"
        )

    # T3 (PRD §3.2 steps 5-8): resolve the PRD (synthesize→fallback OR decode the
    # supplied one), generate a fresh server-side conversation id that doubles as
    # the loop's ``project_id`` (step 6: the app's ``projectId == conversation id``
    # invariant holds), and spawn through the SHARED ralph ``_spawn_loop`` with the
    # minted token + the validated runner kind / optional model override.
    prd = await _resolve_launch_prd(user_id, body)
    project_id = f'{_LAUNCH_PROJECT_ID_PREFIX}-{uuid.uuid4()}'
    # T4 (PRD §3.3): stamp the server-forced ``origin`` + the (already
    # boundary-sanitized) ``ide`` label into the loop's owner metadata at spawn so
    # the app's Active-Runs tile + the completion/halt push can badge "Autopilot
    # (from <IDE>)". ``body.ide`` was control-char-stripped + ≤32-char-capped by
    # ``LaunchRequest._sanitize_ide`` (None when blank/unknown → the banner omits
    # the "(from X)" suffix). The origin is NEVER client-settable (``extra="forbid"``
    # rejects a body ``origin``).
    loop_status = await _spawn_launch_loop(
        user_id=user_id,
        project_id=project_id,
        prd=prd,
        oh_jwt=oh_jwt,
        runner_kind=body.effective_runner_kind,
        model_override=body.model_override,
        prd_filename=body.prd_filename,
        branch_suffix=body.branch_suffix,
        origin=_LAUNCH_ORIGIN,
        ide=body.ide,
    )
    # The minted credential's job is done — it lives ONLY in the spawned loop's
    # ephemeral env now. Drop the reference so it is never returned/logged/persisted
    # past this point (D1 / §7 #2).
    del oh_jwt

    # The PRD title is banner-bound (T4 stamps it into the completion push
    # "Autopilot (from <IDE>) — done"), so funnel it through the SAME
    # banner-safety primitive the ``ide`` label uses — a crafted ``prd_markdown``
    # heading cannot inject a CR/LF/control char into the banner (§7 #8).
    from openhands.server.routes.ralph import _first_h1

    prd_title = _sanitize_prd_title(_first_h1(prd))
    loop_id = loop_status.get('loop_id') if isinstance(loop_status, dict) else None
    deep_link = _LAUNCH_DEEP_LINK_TEMPLATE.format(project_id=project_id)
    return JSONResponse(
        status_code=status.HTTP_202_ACCEPTED,
        content={
            'loop_id': loop_id,
            'project_id': project_id,
            # PRD §3.1: a Ralph project IS its conversation — same id, two names.
            'conversation_id': project_id,
            'prd_title': prd_title,
            'origin': _LAUNCH_ORIGIN,
            'deep_link': deep_link,
        },
    )


@notify_router.post("/launch")
async def notify_launch(
    body: LaunchRequest,
    request: Request,
    user_id: str = Depends(_require_api_key_user),
    session_factory: sessionmaker[Session] = Depends(get_session_factory),
) -> Any:
    """Start a server-side Autopilot loop for the ``gck_`` key's bound user
    (Remote Autopilot Launch PRD §3.2).

    ``gck_``-authed via the SAME :func:`_require_api_key_user` path as
    ``/notify/send`` — the owning ``user_id`` is the key→user binding ONLY
    (§7 #1 / §3.4 invariant 1). ``extra="forbid"`` makes a smuggled ``user_id``
    a 422 before this handler runs, and the body is never read for identity
    here regardless. Exactly one of ``message`` / ``prd_markdown`` is required
    (422 on neither/both). The mint bridge + loop spawn are wired by later
    tasks; this skeleton delegates to :func:`_launch_loop`.

    Rate-limited per ``gck_`` key (PRD §3.4 invariant 4 / §7 #3): max
    :data:`LAUNCH_RATE_MAX` launches per :data:`LAUNCH_RATE_WINDOW_S` window →
    429, so a leaked key cannot spin up unbounded server loops. Checked AFTER
    auth (a valid key is required, so a bad key is a 401 that never consumes
    budget) but BEFORE the expensive mint/spawn. Keyed by the key HASH — the
    auth dependency already proved the header carries a valid ``gck_`` key, so
    re-hashing it here yields the same binding without holding the plaintext.
    """
    # ``_require_api_key_user`` already validated the Bearer ``gck_`` token, so
    # this header read is guaranteed present + well-formed; hashing it gives the
    # stable per-credential bucket key (never the plaintext key in memory).
    _scheme, _, token = (request.headers.get("authorization") or "").partition(" ")
    if not _check_launch_rate(hash_api_key(token.strip())):
        raise HTTPException(
            status.HTTP_429_TOO_MANY_REQUESTS, "too many launches"
        )
    return await _launch_loop(
        user_id=user_id, body=body, session_factory=session_factory,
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


@notify_router.patch("/keys/{key_id}", response_model=KeyInfo)
async def rename_key(
    body: KeyRenameRequest,
    key_id: str = Path(..., max_length=64),
    user_id: str = Depends(_require_user_id),
    session_factory: sessionmaker[Session] = Depends(get_session_factory),
) -> KeyInfo:
    """Rename one of the caller's connected machines (PRD §3.3).

    JWT-authed (the app's "manage machines inline" setting). Scoped to the JWT
    ``user_id`` + the (non-revoked) key ``id`` — a key owned by another user is
    invisible to the ``WHERE user_id = :sub`` filter, so a cross-user rename
    gets the same 404 as a non-existent key (no leak, PRD §0.4 isolation).
    """
    row = await asyncio.to_thread(
        _rename_key_for_user, session_factory, user_id, key_id, body.label
    )
    if row is None:
        raise HTTPException(status.HTTP_404_NOT_FOUND, "key not found")
    r_id, r_label, r_created, r_last_used = row
    return KeyInfo(
        id=r_id, label=r_label, created_at=r_created, last_used_at=r_last_used
    )


# --------------------------------------------------------------------------
# Inbound-webhook management endpoints (Notify Inbound-Webhook PRD §3.1) —
# JWT-authed CRUD for the app's "Webhooks" screen. A user may hold MANY
# webhooks (one per cloud builder); each create simply inserts another row.
# All list/delete/rotate calls filter by the JWT-resolved ``user_id`` so a
# cross-user access is a clean 404 (never leaks existence — PRD §0.4).
# --------------------------------------------------------------------------


@notify_router.post("/webhooks", response_model=WebhookCreateResponse)
async def create_webhook(
    body: WebhookCreateRequest,
    user_id: str = Depends(_require_user_id),
    session_factory: sessionmaker[Session] = Depends(get_session_factory),
) -> WebhookCreateResponse:
    """Create one inbound webhook for the caller (PRD §3.1).

    JWT-authed. Mints an unguessable ``webhook_id`` + a one-time ``secret``,
    persists ONLY ``SHA-256(secret)`` (plaintext never stored — PRD §0.4), and
    returns the URL + plaintext secret EXACTLY ONCE. Inserting a second webhook
    is just another row, so a user can hold many (Lovable + Base44 + Bolt …)
    each independently revocable. Refuses with 409 once the caller already holds
    :data:`MAX_ACTIVE_WEBHOOKS_PER_USER` active webhooks (PRD §D4).
    """
    webhook_id = uuid.uuid4().hex
    secret = _mint_webhook_secret()
    source_label = _sanitize_source_label(body.source_label, fallback=body.label)
    row = await asyncio.to_thread(
        _create_webhook,
        session_factory,
        user_id,
        webhook_id,
        body.label,
        source_label,
        hash_api_key(secret),
    )
    if row is None:
        raise HTTPException(
            status.HTTP_409_CONFLICT,
            f"too many active webhooks (max {MAX_ACTIVE_WEBHOOKS_PER_USER}); "
            "revoke one first",
        )
    return WebhookCreateResponse(
        webhook_id=webhook_id,
        url=_webhook_url(webhook_id),
        secret=secret,
        label=body.label,
        source_label=source_label,
    )


@notify_router.get("/webhooks", response_model=list[WebhookInfo])
async def list_webhooks(
    user_id: str = Depends(_require_user_id),
    session_factory: sessionmaker[Session] = Depends(get_session_factory),
) -> list[WebhookInfo]:
    """List the caller's active (non-revoked) webhooks — NO secrets (PRD §3.1)."""
    rows = await asyncio.to_thread(_list_webhooks_for_user, session_factory, user_id)
    return [
        WebhookInfo(
            webhook_id=w_id,
            url=_webhook_url(w_id),
            label=w_label,
            source_label=w_source,
            created_at=w_created,
            last_fired_at=w_last_fired,
            fire_count=w_fires,
        )
        for (w_id, w_label, w_source, w_created, w_last_fired, w_fires) in rows
    ]


@notify_router.delete("/webhooks/{webhook_id}")
async def revoke_webhook(
    webhook_id: str = Path(..., max_length=32),
    user_id: str = Depends(_require_user_id),
    session_factory: sessionmaker[Session] = Depends(get_session_factory),
) -> dict:
    """Revoke (soft-delete) one of the caller's webhooks (PRD §3.1/§D3).

    Sets ``revoked_at`` so a leaked URL stops working immediately while
    preserving ``fire_count`` history. Scoped to the JWT ``user_id`` — another
    user's webhook is invisible to the filter, so a cross-user revoke gets the
    same 404 as a non-existent webhook (no leak). Revoking one webhook never
    touches the caller's other webhooks (PRD acceptance §8.1).
    """
    revoked = await asyncio.to_thread(
        _revoke_webhook_for_user, session_factory, user_id, webhook_id
    )
    if not revoked:
        raise HTTPException(status.HTTP_404_NOT_FOUND, "webhook not found")
    return {"ok": True}


@notify_router.post(
    "/webhooks/{webhook_id}/rotate", response_model=WebhookCreateResponse
)
async def rotate_webhook(
    webhook_id: str = Path(..., max_length=32),
    user_id: str = Depends(_require_user_id),
    session_factory: sessionmaker[Session] = Depends(get_session_factory),
) -> WebhookCreateResponse:
    """Rotate one webhook's signing secret; return the new plaintext ONCE.

    JWT-authed + scoped to ``(user_id, webhook_id)`` (non-revoked). A webhook
    owned by another user (or revoked / non-existent) is invisible to the
    filter → generic 404 (no leak — PRD §0.4). The old secret stops working the
    instant the new hash is written; the ``webhook_id`` (and thus the URL) is
    unchanged so the builder only needs to update the secret.
    """
    secret = _mint_webhook_secret()
    row = await asyncio.to_thread(
        _rotate_webhook_secret_for_user,
        session_factory,
        user_id,
        webhook_id,
        hash_api_key(secret),
    )
    if row is None:
        raise HTTPException(status.HTTP_404_NOT_FOUND, "webhook not found")
    w_label, w_source = row
    return WebhookCreateResponse(
        webhook_id=webhook_id,
        url=_webhook_url(webhook_id),
        secret=secret,
        label=w_label,
        source_label=w_source,
    )


@notify_router.post(
    "/hook/{webhook_id}",
    response_model=WebhookFireResponse,
    status_code=status.HTTP_202_ACCEPTED,
)
async def fire_webhook(
    body: WebhookFireRequest,
    request: Request,
    webhook_id: str = Path(..., max_length=32),
    session_factory: sessionmaker[Session] = Depends(get_session_factory),
    dispatcher: PushDispatcher = Depends(get_dispatcher),
) -> WebhookFireResponse:
    """Inbound trigger — a builder POSTs here to fire one phone push (PRD §3.2).

    Secret-authed (NOT JWT): the bound ``user_id`` and tray ``source`` come ONLY
    from the webhook ROW, never the body, so a leaked URL on its own cannot push
    and a secret minted for user A can never reach user B (PRD §0.4). The secret
    arrives via ``Authorization: Bearer`` / ``X-PocketHands-Secret`` /
    ``X-PocketHands-Signature`` (see :func:`_webhook_candidate_digest`) and is
    constant-time-compared against the stored ``SHA-256`` hash.

    Status map: unknown ``webhook_id`` → 404; revoked → 401; missing/wrong
    secret → 401; >``WEBHOOK_FIRE_RATE_MAX`` fires/window → 429; success → 202
    with the count of FCM sends. Reuses :meth:`PushDispatcher.send_for_event`
    (no parallel fan-out path — PRD §4).
    """
    row = await asyncio.to_thread(_resolve_webhook_row, session_factory, webhook_id)
    if row is None:
        raise HTTPException(status.HTTP_404_NOT_FOUND, "webhook not found")
    user_id, source_label, secret_hash, revoked = row
    if revoked:
        raise HTTPException(status.HTTP_401_UNAUTHORIZED, "webhook revoked")

    candidate = _webhook_candidate_digest(request)
    if candidate is None or not hmac.compare_digest(candidate, secret_hash):
        raise HTTPException(status.HTTP_401_UNAUTHORIZED, "invalid webhook secret")

    if not _check_webhook_fire_rate(webhook_id):
        raise HTTPException(
            status.HTTP_429_TOO_MANY_REQUESTS, "too many webhook fires"
        )

    # Unknown kind degrades to ``finished`` copy (PRD §3.2) and stays inside the
    # dispatcher's ACCEPTED_KINDS so the fan-out never raises.
    kind = body.kind if body.kind in _INBOUND_KINDS else "finished"
    title = body.title or _DEFAULT_TITLES[kind]
    msg_body = body.body or _DEFAULT_BODIES.get(kind)
    # No real chat sits behind a webhook fire — synthesize a unique id so the
    # topic leg targets a harmless unsubscribed topic and the direct leg fans out
    # to the user's registered device tokens (same shape as ``/notify/send``).
    conversation_id = f"webhook-{uuid.uuid4()}"
    # ``source`` is the row's sanitized label (NEVER the body — no spoofing); the
    # dispatcher title-cases an open-ended label at consume time (PRD §4).
    data_extra: dict[str, str] = {"source": source_label}
    if body.project:
        data_extra["project"] = body.project
    if body.url:
        data_extra["url"] = body.url

    await asyncio.to_thread(_record_webhook_fire, session_factory, webhook_id)
    sent = await dispatcher.send_for_event(
        user_id=user_id,
        conversation_id=conversation_id,
        kind=kind,
        title=title,
        body=msg_body,
        data_extra=data_extra,
    )
    return WebhookFireResponse(status="sent", devices=sent)


# --------------------------------------------------------------------------
# Notify-settings endpoints (PRD §3.3) — dual-authed (gck OR JWT), per-user
# isolated, ``extra="forbid"`` bodies. The settings blob is validated +
# deep-merged via :mod:`notify_settings_schema` (the §3.4 source of truth).
# --------------------------------------------------------------------------


@notify_router.get("/settings", response_model=NotifySettingsResponse)
async def get_settings(
    repo_key: Optional[str] = Query(default=None, max_length=64),
    repo_label: Optional[str] = Query(default=None, max_length=255),
    identity: _NotifyIdentity = Depends(_require_notify_identity),
    session_factory: sessionmaker[Session] = Depends(get_session_factory),
) -> NotifySettingsResponse:
    """Return the caller's MERGED settings (global ← repo override) (PRD §3.3).

    When ``repo_key`` is supplied, the matching per-repo override is deep-merged
    over the global blob; an unknown ``repo_key`` is upserted (with its
    ``repo_label``) so the app can list repos the CLI has touched. The returned
    blob is canonical (every §3.4 field filled from defaults).
    """
    merged, updated_at, updated_by = await asyncio.to_thread(
        _read_merged_settings,
        session_factory,
        identity.user_id,
        repo_key,
        repo_label,
        identity.source,
    )
    return NotifySettingsResponse(
        settings=merged, updated_at=updated_at, updated_by=updated_by
    )


@notify_router.put("/settings", response_model=NotifySettingsResponse)
async def put_settings(
    body: GlobalSettingsPutRequest,
    identity: _NotifyIdentity = Depends(_require_notify_identity),
    session_factory: sessionmaker[Session] = Depends(get_session_factory),
) -> NotifySettingsResponse:
    """Patch the caller's GLOBAL settings blob (partial deep-merge) (PRD §3.3).

    The supplied diff is validated against the §3.4 schema (unknown key / bad
    enum / malformed value → 422) then deep-merged over the stored blob. Returns
    the canonical merged result so the editor always gets canonical state back.
    """
    try:
        validated = validate_settings(body.settings)
    except NotifySettingsError as exc:
        raise HTTPException(status.HTTP_422_UNPROCESSABLE_ENTITY, str(exc))
    updated_by = body.updated_by or identity.source
    merged, updated_at = await asyncio.to_thread(
        _write_global_settings,
        session_factory,
        identity.user_id,
        validated,
        updated_by,
    )
    return NotifySettingsResponse(
        settings=merged, updated_at=updated_at, updated_by=updated_by
    )


@notify_router.get(
    "/settings/projects", response_model=list[ProjectOverrideInfo]
)
async def list_project_settings(
    identity: _NotifyIdentity = Depends(_require_notify_identity),
    session_factory: sessionmaker[Session] = Depends(get_session_factory),
) -> list[ProjectOverrideInfo]:
    """List the caller's per-repo override blobs (PRD §3.3 — app per-project UI)."""
    rows = await asyncio.to_thread(
        _list_project_overrides, session_factory, identity.user_id
    )
    return [
        ProjectOverrideInfo(
            repo_key=r_key,
            repo_label=r_label,
            overrides=r_overrides,
            updated_at=r_updated_at,
            updated_by=r_updated_by,
        )
        for (r_key, r_label, r_overrides, r_updated_at, r_updated_by) in rows
    ]


@notify_router.put(
    "/settings/projects/{repo_key}", response_model=ProjectOverrideInfo
)
async def put_project_settings(
    body: ProjectSettingsPutRequest,
    repo_key: str = Path(..., max_length=64),
    identity: _NotifyIdentity = Depends(_require_notify_identity),
    session_factory: sessionmaker[Session] = Depends(get_session_factory),
) -> ProjectOverrideInfo:
    """Upsert a per-repo override blob for ``repo_key`` (PRD §3.3).

    The override diff is validated against the §3.4 schema (422 on violation)
    then deep-merged over any existing override for this ``(user_id, repo_key)``.
    """
    try:
        validated = validate_settings(body.overrides)
    except NotifySettingsError as exc:
        raise HTTPException(status.HTTP_422_UNPROCESSABLE_ENTITY, str(exc))
    updated_by = body.updated_by or identity.source
    r_key, r_label, r_overrides, r_updated_at = await asyncio.to_thread(
        _upsert_project_override,
        session_factory,
        identity.user_id,
        repo_key,
        body.repo_label,
        validated,
        updated_by,
    )
    return ProjectOverrideInfo(
        repo_key=r_key,
        repo_label=r_label,
        overrides=r_overrides,
        updated_at=r_updated_at,
        updated_by=updated_by,
    )


@notify_router.delete("/settings/projects/{repo_key}")
async def delete_project_settings(
    repo_key: str = Path(..., max_length=64),
    identity: _NotifyIdentity = Depends(_require_notify_identity),
    session_factory: sessionmaker[Session] = Depends(get_session_factory),
) -> dict:
    """Remove the caller's per-repo override (revert to global) (PRD §3.3).

    Scoped to ``(user_id, repo_key)`` — another user's override is invisible, so
    a cross-user delete gets the same 404 as a non-existent override (no leak).
    """
    deleted = await asyncio.to_thread(
        _delete_project_override, session_factory, identity.user_id, repo_key
    )
    if not deleted:
        raise HTTPException(status.HTTP_404_NOT_FOUND, "override not found")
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


def _rename_key_for_user(
    session_factory: sessionmaker[Session],
    user_id: str,
    key_id: str,
    label: str,
) -> Optional[tuple[str, str, datetime, Optional[datetime]]]:
    """Rename the ``(user_id, id)`` non-revoked key; return its info or None.

    A key owned by another user (or already revoked, or non-existent) is
    invisible to the ``user_id`` filter, so the route maps a miss to a generic
    404 (no leak of whether the key exists for someone else — PRD §0.4).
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
                return None
            row.label = label
            return (row.id, row.label, row.created_at, row.last_used_at)


# --------------------------------------------------------------------------
# Inbound-webhook DB helpers (Notify Inbound-Webhook PRD §3.1) — every query
# filters by the auth-resolved ``user_id``; a client can never address another
# user's webhook (cross-user access is a clean miss → 404, never a leak).
# --------------------------------------------------------------------------


def _create_webhook(
    session_factory: sessionmaker[Session],
    user_id: str,
    webhook_id: str,
    label: str,
    source_label: str,
    secret_hash: str,
) -> Optional[InboundWebhook]:
    """Insert a webhook for ``user_id`` or return None if at the active cap.

    Counts the caller's currently-active (non-revoked) webhooks and refuses once
    :data:`MAX_ACTIVE_WEBHOOKS_PER_USER` is reached (PRD §D4 → route maps None
    to 409). Returns a detached snapshot on success.
    """
    now = _utcnow()
    with session_factory() as session:
        with session.begin():
            active = session.scalars(
                select(InboundWebhook).where(
                    InboundWebhook.user_id == user_id,
                    InboundWebhook.revoked_at.is_(None),
                )
            ).all()
            if len(active) >= MAX_ACTIVE_WEBHOOKS_PER_USER:
                return None
            session.add(
                InboundWebhook(
                    webhook_id=webhook_id,
                    user_id=user_id,
                    label=label,
                    secret_hash=secret_hash,
                    source_label=source_label,
                    created_at=now,
                )
            )
    return InboundWebhook(
        webhook_id=webhook_id,
        user_id=user_id,
        label=label,
        secret_hash=secret_hash,
        source_label=source_label,
        created_at=now,
    )


def _list_webhooks_for_user(
    session_factory: sessionmaker[Session], user_id: str
) -> list[tuple[str, str, str, datetime, Optional[datetime], int]]:
    """Return ``(webhook_id, label, source_label, created_at, last_fired_at,
    fire_count)`` for the user's active (non-revoked) webhooks. No secret."""
    with session_factory() as session:
        rows = session.execute(
            select(
                InboundWebhook.webhook_id,
                InboundWebhook.label,
                InboundWebhook.source_label,
                InboundWebhook.created_at,
                InboundWebhook.last_fired_at,
                InboundWebhook.fire_count,
            ).where(
                InboundWebhook.user_id == user_id,
                InboundWebhook.revoked_at.is_(None),
            )
        ).all()
    return [tuple(r) for r in rows]  # type: ignore[misc]


def _revoke_webhook_for_user(
    session_factory: sessionmaker[Session], user_id: str, webhook_id: str
) -> bool:
    """Soft-delete the ``(user_id, webhook_id)`` webhook; True on hit (PRD §D3).

    A webhook owned by another user is invisible to the ``user_id`` filter, so a
    cross-user revoke gets the same miss as a non-existent one. An already-revoked
    webhook returns False (404) — idempotent without resurrecting state.
    Revoking one row never touches the caller's other webhooks (PRD §8.1).
    """
    with session_factory() as session:
        with session.begin():
            row = session.scalars(
                select(InboundWebhook).where(
                    InboundWebhook.user_id == user_id,
                    InboundWebhook.webhook_id == webhook_id,
                    InboundWebhook.revoked_at.is_(None),
                )
            ).first()
            if row is None:
                return False
            row.revoked_at = _utcnow()
            return True


def _rotate_webhook_secret_for_user(
    session_factory: sessionmaker[Session],
    user_id: str,
    webhook_id: str,
    new_secret_hash: str,
) -> Optional[tuple[str, str]]:
    """Replace the ``(user_id, webhook_id)`` webhook's secret hash; return
    ``(label, source_label)`` or None on miss.

    Scoped to a non-revoked webhook owned by the caller — another user's webhook
    (or a revoked / non-existent one) is invisible to the filter, so the route
    maps a miss to a generic 404 (no leak — PRD §0.4). The old secret stops
    authenticating the moment the new hash lands.
    """
    with session_factory() as session:
        with session.begin():
            row = session.scalars(
                select(InboundWebhook).where(
                    InboundWebhook.user_id == user_id,
                    InboundWebhook.webhook_id == webhook_id,
                    InboundWebhook.revoked_at.is_(None),
                )
            ).first()
            if row is None:
                return None
            row.secret_hash = new_secret_hash
            return (row.label, row.source_label)


def _resolve_webhook_row(
    session_factory: sessionmaker[Session], webhook_id: str
) -> Optional[tuple[str, str, str, bool]]:
    """Resolve an inbound webhook by its public id (PRD §3.2 inbound path).

    Looked up by PK ONLY — the inbound POST is unauthenticated until the secret
    check, so there is no ``user_id`` to scope by yet. Returns
    ``(user_id, source_label, secret_hash, revoked)`` or ``None`` for an unknown
    id (route → 404). The bound ``user_id`` returned here is the SOLE source of
    push identity (never the request body — PRD §0.4 isolation).
    """
    with session_factory() as session:
        row = session.get(InboundWebhook, webhook_id)
        if row is None:
            return None
        return (
            row.user_id,
            row.source_label,
            row.secret_hash,
            row.revoked_at is not None,
        )


def _record_webhook_fire(
    session_factory: sessionmaker[Session], webhook_id: str
) -> None:
    """Bump ``last_fired_at`` + ``fire_count`` for a successful fire (PRD §3.2).

    Best-effort post-auth bookkeeping: re-reads the row in its own transaction
    and no-ops if it vanished or was revoked between auth and write (a benign
    race). Never raises into the request path — a counter miss must not fail an
    already-authorized push.
    """
    now = _utcnow()
    with session_factory() as session:
        with session.begin():
            row = session.get(InboundWebhook, webhook_id)
            if row is None or row.revoked_at is not None:
                return
            row.last_fired_at = now
            row.fire_count = (row.fire_count or 0) + 1


# --------------------------------------------------------------------------
# Notify-settings DB helpers (PRD §3.3) — every query filters by the
# auth-resolved ``user_id``; a client can never address another user's row.
# --------------------------------------------------------------------------


def _loads_blob(raw: Optional[str]) -> dict[str, Any]:
    """Parse a stored JSON blob into a dict; tolerate empty/corrupt rows as {}.

    Stored blobs are always written by this module (already-validated dicts), so
    corruption should never happen — but a defensive empty-dict keeps a read
    from 500-ing on a hand-edited DB.
    """
    if not raw:
        return {}
    try:
        data = json.loads(raw)
    except (TypeError, ValueError):
        return {}
    return data if isinstance(data, dict) else {}


def _read_merged_settings(
    session_factory: sessionmaker[Session],
    user_id: str,
    repo_key: Optional[str],
    repo_label: Optional[str],
    source: str,
) -> tuple[dict[str, Any], Optional[datetime], str]:
    """Return ``(merged_canonical_blob, global_updated_at, global_updated_by)``.

    Fills missing fields from the §3.4 defaults, then deep-merges the per-repo
    override (if ``repo_key`` is given and a row exists). An unknown ``repo_key``
    is upserted with its ``repo_label`` (empty overrides) so the app can list
    repos the CLI has touched (PRD §3.3); an existing row's label is refreshed
    when a new ``repo_label`` is supplied.
    """
    now = _utcnow()
    with session_factory() as session:
        with session.begin():
            g = session.get(NotifySettings, user_id)
            stored_global = _loads_blob(g.settings_json) if g else {}
            g_updated_at = _as_aware(g.updated_at) if g else None
            g_updated_by = g.updated_by if g else ""
            override: dict[str, Any] = {}
            if repo_key:
                row = session.get(NotifyProjectSettings, (user_id, repo_key))
                if row is None:
                    session.add(
                        NotifyProjectSettings(
                            user_id=user_id,
                            repo_key=repo_key,
                            repo_label=repo_label or repo_key,
                            overrides_json="{}",
                            updated_at=now,
                            updated_by=source,
                        )
                    )
                else:
                    override = _loads_blob(row.overrides_json)
                    if repo_label and row.repo_label != repo_label:
                        row.repo_label = repo_label
                        row.updated_at = now
                        row.updated_by = source
    effective_global = deep_merge(default_settings(), stored_global)
    merged = merge_settings(effective_global, override)
    merged["version"] = SETTINGS_VERSION
    return merged, g_updated_at, g_updated_by


def _write_global_settings(
    session_factory: sessionmaker[Session],
    user_id: str,
    validated_diff: dict[str, Any],
    updated_by: str,
) -> tuple[dict[str, Any], datetime]:
    """Deep-merge ``validated_diff`` into the stored global blob; upsert the row.

    Returns ``(merged_canonical_blob, updated_at)``. Only the user-set keys are
    persisted (the diff merged over what was stored, NOT over the defaults) so
    the §3.4 defaults can evolve without rewriting every stored row.
    """
    now = _utcnow()
    with session_factory() as session:
        with session.begin():
            row = session.get(NotifySettings, user_id)
            stored = _loads_blob(row.settings_json) if row else {}
            new_stored = deep_merge(stored, validated_diff)
            blob_json = json.dumps(new_stored)
            if row is None:
                session.add(
                    NotifySettings(
                        user_id=user_id,
                        settings_json=blob_json,
                        updated_at=now,
                        updated_by=updated_by,
                    )
                )
            else:
                row.settings_json = blob_json
                row.updated_at = now
                row.updated_by = updated_by
    merged = deep_merge(default_settings(), new_stored)
    merged["version"] = SETTINGS_VERSION
    return merged, now


def _list_project_overrides(
    session_factory: sessionmaker[Session], user_id: str
) -> list[tuple[str, str, dict[str, Any], Optional[datetime], str]]:
    """Return ``(repo_key, repo_label, overrides, updated_at, updated_by)`` rows."""
    with session_factory() as session:
        rows = session.scalars(
            select(NotifyProjectSettings).where(
                NotifyProjectSettings.user_id == user_id
            )
        ).all()
        return [
            (
                r.repo_key,
                r.repo_label,
                _loads_blob(r.overrides_json),
                _as_aware(r.updated_at),
                r.updated_by,
            )
            for r in rows
        ]


def _upsert_project_override(
    session_factory: sessionmaker[Session],
    user_id: str,
    repo_key: str,
    repo_label: Optional[str],
    validated_diff: dict[str, Any],
    updated_by: str,
) -> tuple[str, str, dict[str, Any], datetime]:
    """Deep-merge ``validated_diff`` into the ``(user_id, repo_key)`` override.

    Creates the row if absent (label defaults to ``repo_key``); otherwise merges
    the diff over the existing override and refreshes the label when supplied.
    Returns ``(repo_key, repo_label, merged_overrides, updated_at)``.
    """
    now = _utcnow()
    with session_factory() as session:
        with session.begin():
            row = session.get(NotifyProjectSettings, (user_id, repo_key))
            if row is None:
                merged = deep_merge({}, validated_diff)
                label = repo_label or repo_key
                session.add(
                    NotifyProjectSettings(
                        user_id=user_id,
                        repo_key=repo_key,
                        repo_label=label,
                        overrides_json=json.dumps(merged),
                        updated_at=now,
                        updated_by=updated_by,
                    )
                )
            else:
                merged = deep_merge(
                    _loads_blob(row.overrides_json), validated_diff
                )
                row.overrides_json = json.dumps(merged)
                if repo_label:
                    row.repo_label = repo_label
                label = row.repo_label
                row.updated_at = now
                row.updated_by = updated_by
    return repo_key, label, merged, now


def _delete_project_override(
    session_factory: sessionmaker[Session], user_id: str, repo_key: str
) -> bool:
    """Delete the ``(user_id, repo_key)`` override; True on hit, False on miss.

    Another user's override is invisible to the ``user_id`` filter, so a
    cross-user delete is a clean miss (404) — never touches their row.
    """
    with session_factory() as session:
        with session.begin():
            row = session.get(NotifyProjectSettings, (user_id, repo_key))
            if row is None:
                return False
            session.delete(row)
            return True


__all__ = [
    "notify_router",
    "_require_notify_user",
    "_require_notify_identity",
    "PairStartResponse",
    "PairClaimRequest",
    "PairClaimResponse",
    "NotifySendRequest",
    "NotifySendResponse",
    "KeyInfo",
    "GlobalSettingsPutRequest",
    "ProjectSettingsPutRequest",
    "KeyRenameRequest",
    "NotifySettingsResponse",
    "ProjectOverrideInfo",
    "WebhookCreateRequest",
    "WebhookInfo",
    "WebhookCreateResponse",
    "pair_start",
    "pair_claim",
    "notify_send",
    "list_keys",
    "revoke_key",
    "rename_key",
    "create_webhook",
    "list_webhooks",
    "revoke_webhook",
    "rotate_webhook",
    "get_settings",
    "put_settings",
    "list_project_settings",
    "put_project_settings",
    "delete_project_settings",
]
