"""SQLAlchemy models + engine glue for the FCM device-token store.

PRD: `.ralph/prd.md` §2.1 / §2.3. One small SQLite table keyed by `user_id`
(from JWT `sub`), holding the FCM `(token, platform, last_seen)` tuples we
need for direct device-token fan-out in `dispatcher.py`.

PRD §3.1 (gocode-notify) adds two more tables to the SAME push DB so the
device-pairing → scoped-API-key flow has somewhere to live:
- `pairing_codes` — short-lived 6-digit codes the app mints (JWT-authed) and
  the CLI claims (no-JWT). Single-use, 10-min TTL.
- `agent_api_keys` — the push-only scoped keys minted on claim. We store ONLY
  a SHA-256 hash of the key (`key_hash`); the plaintext (`gck_…`) is returned
  to the CLI exactly once and NEVER persisted server-side.

There is no alembic in this overlay yet — the schema is created with
`Base.metadata.create_all(engine)` at startup via `init_db()`. If/when the
upstream OpenHands DB stack grows alembic, switch the migration glue to an
alembic revision and drop the `create_all` call.
"""

from __future__ import annotations

import hashlib
import os
from datetime import datetime, timezone
from pathlib import Path
from typing import Optional

from sqlalchemy import (
    Boolean,
    Column,
    DateTime,
    Index,
    Integer,
    String,
    Text,
    UniqueConstraint,
    create_engine,
)
from sqlalchemy.engine import Engine
from sqlalchemy.orm import DeclarativeBase, Session, sessionmaker


DEFAULT_DB_PATH = "~/.openhands/push.db"


class Base(DeclarativeBase):
    """Declarative base for the push subsystem.

    Kept private to this package — do NOT share with other OpenHands
    SQLAlchemy modules so create_all() never touches unrelated tables.
    """


class DeviceToken(Base):
    __tablename__ = "device_tokens"

    id = Column(Integer, primary_key=True, autoincrement=True)
    user_id = Column(String(255), nullable=False, index=True)
    fcm_token = Column(String(4096), nullable=False)
    platform = Column(String(16), nullable=False)
    created_at = Column(
        DateTime(timezone=True),
        nullable=False,
        default=lambda: datetime.now(timezone.utc),
    )
    last_seen_at = Column(
        DateTime(timezone=True),
        nullable=False,
        default=lambda: datetime.now(timezone.utc),
    )

    __table_args__ = (
        UniqueConstraint("fcm_token", name="uq_device_tokens_fcm_token"),
        Index("ix_device_tokens_user_id_platform", "user_id", "platform"),
    )

    def __repr__(self) -> str:
        return (
            f"<DeviceToken id={self.id} user_id={self.user_id!r} "
            f"platform={self.platform!r} token=...{str(self.fcm_token)[-8:]}>"
        )


class PairingCode(Base):
    """A short-lived 6-digit code bridging the app (JWT) and the CLI (no-JWT).

    PRD §3.1 / §1.1: the app mints a code bound to its `user_id` (TTL 10 min);
    the CLI claims it once to receive a scoped API key. `code` is the primary
    key so it is globally unique; the route layer only ever generates codes
    that are not currently active, satisfying "unique among unexpired".
    `claimed_at` enforces single-use — a non-NULL value means the code is spent.
    """

    __tablename__ = "pairing_codes"

    code = Column(String(6), primary_key=True)
    user_id = Column(String(255), nullable=False, index=True)
    created_at = Column(
        DateTime(timezone=True),
        nullable=False,
        default=lambda: datetime.now(timezone.utc),
    )
    expires_at = Column(DateTime(timezone=True), nullable=False)
    claimed_at = Column(DateTime(timezone=True), nullable=True)

    # NOTE: `user_id` already declares `index=True` above, which auto-creates
    # `ix_pairing_codes_user_id`. Do NOT also add an explicit same-named
    # `Index(...)` here — two CREATE INDEX stmts collide ("index already
    # exists") under SQLAlchemy 2.0.x's create_all. See guardrails 2026-06-01.

    def __repr__(self) -> str:
        state = "claimed" if self.claimed_at is not None else "open"
        return (
            f"<PairingCode code={self.code!r} user_id={self.user_id!r} "
            f"{state} expires_at={self.expires_at!r}>"
        )


class AgentApiKey(Base):
    """A push-only scoped API key bound to a single `user_id`.

    PRD §3.1 / §0.4: per-user isolation is non-negotiable — every send resolves
    to this `user_id` from the `key_hash` lookup; the client never supplies a
    user id. We store ONLY the SHA-256 hash of the plaintext key (`key_hash`),
    never the plaintext itself — the `gck_…` value is shown to the CLI exactly
    once on claim. A non-NULL `revoked_at` means the key must reject with 401.
    """

    __tablename__ = "agent_api_keys"

    id = Column(String(36), primary_key=True)
    key_hash = Column(String(64), nullable=False)
    user_id = Column(String(255), nullable=False, index=True)
    label = Column(String(255), nullable=False, default="")
    created_at = Column(
        DateTime(timezone=True),
        nullable=False,
        default=lambda: datetime.now(timezone.utc),
    )
    last_used_at = Column(DateTime(timezone=True), nullable=True)
    revoked_at = Column(DateTime(timezone=True), nullable=True)

    # NOTE: `user_id` already declares `index=True` above (auto-name
    # `ix_agent_api_keys_user_id`); do NOT also add an explicit same-named
    # Index here or create_all collides under SQLAlchemy 2.0.x. `key_hash`
    # is NOT index=True, so its explicit index below is the sole declaration.
    __table_args__ = (
        UniqueConstraint("key_hash", name="uq_agent_api_keys_key_hash"),
        Index("ix_agent_api_keys_key_hash", "key_hash"),
    )

    def __repr__(self) -> str:
        state = "revoked" if self.revoked_at is not None else "active"
        return (
            f"<AgentApiKey id={self.id!r} user_id={self.user_id!r} "
            f"label={self.label!r} {state}>"
        )


class NotifySettings(Base):
    """Per-user GLOBAL Notify settings blob (gocode-notify PRD §3.2).

    One row per user — `user_id` is the PK so the global settings are a simple
    upsert keyed by the auth-resolved user. `settings_json` is the opaque JSON
    blob defined by the canonical schema (PRD §3.4); the model deliberately
    does NOT decompose it into columns so the schema can evolve without a
    migration (there is no alembic in this overlay — see module docstring).
    Validation + merge live in the route/validator layer (T-S3), not here.

    `updated_by` records the editing surface ('app' | 'cli:<label>') so the
    app can surface "Auto-push enabled — changed from your MacBook 2m ago"
    (PRD §3.6). Per-user isolation (PRD §0.4): every query filters by the
    auth-resolved `user_id`; a client never supplies it.
    """

    __tablename__ = "notify_settings"

    user_id = Column(String(255), primary_key=True)
    settings_json = Column(Text, nullable=False, default="{}")
    updated_at = Column(
        DateTime(timezone=True),
        nullable=False,
        default=lambda: datetime.now(timezone.utc),
        onupdate=lambda: datetime.now(timezone.utc),
    )
    updated_by = Column(String(32), nullable=False, default="")

    def __repr__(self) -> str:
        return (
            f"<NotifySettings user_id={self.user_id!r} "
            f"updated_by={self.updated_by!r} updated_at={self.updated_at!r}>"
        )


class NotifyProjectSettings(Base):
    """Per-repo OVERRIDE blob layered over a user's global Notify settings.

    PRD §3.2 / §2.5: keyed by `(user_id, repo_key)` so a user can hold one
    override row per repo. `overrides_json` stores ONLY the keys that differ
    from the global blob (most commonly `auto_push.enabled` + `auto_push.branch`);
    the effective settings are a deep-merge of this over the global blob (T-S3).
    `repo_label` is the friendly `owner/repo` (or `local:<basename>`) used by the
    app's per-project list. Per-user isolation: the composite PK + the explicit
    `user_id` index guarantee every lookup is scoped to the bound user.
    """

    __tablename__ = "notify_project_settings"

    # Composite PK (user_id, repo_key). `user_id` is NOT declared index=True
    # here — the explicit Index below is its sole declaration, so create_all
    # never emits two CREATE INDEX stmts for the same name (guardrails
    # 2026-06-01: duplicate index → "index already exists" under SQLAlchemy 2.0).
    user_id = Column(String(255), primary_key=True)
    repo_key = Column(String(64), primary_key=True)
    repo_label = Column(String(255), nullable=False, default="")
    overrides_json = Column(Text, nullable=False, default="{}")
    updated_at = Column(
        DateTime(timezone=True),
        nullable=False,
        default=lambda: datetime.now(timezone.utc),
        onupdate=lambda: datetime.now(timezone.utc),
    )
    updated_by = Column(String(32), nullable=False, default="")

    __table_args__ = (
        Index("ix_notify_project_settings_user_id", "user_id"),
    )

    def __repr__(self) -> str:
        return (
            f"<NotifyProjectSettings user_id={self.user_id!r} "
            f"repo_key={self.repo_key!r} repo_label={self.repo_label!r}>"
        )


class ProjectSettings(Base):
    """Per-user GLOBAL project-settings blob (GoCode Project Settings PRD §4.1).

    The general (non-Notify) sibling of :class:`NotifySettings`: one row per
    user (``user_id`` PK) holding the canonical §3 blob (``llm`` /
    ``git_publish`` / ``push``; ``notify`` is owned by the Notify store and is
    NOT duplicated here). ``settings_json`` stays an opaque JSON blob so the §3
    schema can evolve without a migration (there is no alembic in this overlay).
    Validation + merge live in ``project_settings_schema`` + the store/route
    layer, never in the model. Per-user isolation (PRD §A7): every query filters
    by the auth-resolved ``user_id``; a client never supplies it.
    """

    __tablename__ = "project_settings"

    user_id = Column(String(255), primary_key=True)
    settings_json = Column(Text, nullable=False, default="{}")
    updated_at = Column(
        DateTime(timezone=True),
        nullable=False,
        default=lambda: datetime.now(timezone.utc),
        onupdate=lambda: datetime.now(timezone.utc),
    )
    updated_by = Column(String(32), nullable=False, default="")

    def __repr__(self) -> str:
        return (
            f"<ProjectSettings user_id={self.user_id!r} "
            f"updated_by={self.updated_by!r} updated_at={self.updated_at!r}>"
        )


class ProjectSettingsOverride(Base):
    """Per-repo OVERRIDE blob layered over a user's global project settings.

    PRD §4.1: keyed by ``(user_id, repo_key)`` (the §3 schema mirror of
    :class:`NotifyProjectSettings`). ``overrides_json`` holds ONLY the keys that
    differ from the global blob; the effective settings are a deep-merge of this
    over the global blob (``effective_project_settings``). ``repo_key`` is the
    same stable 16-hex identity the Notify store uses — the ssh/https clone forms
    of one repo derive an IDENTICAL key, so they address the SAME override row.
    Per-user isolation: the composite PK + explicit ``user_id`` index scope every
    lookup to the bound user.
    """

    __tablename__ = "project_settings_overrides"

    # Composite PK (user_id, repo_key). `user_id` is NOT declared index=True
    # here — the explicit Index below is its sole declaration, so create_all
    # never emits two CREATE INDEX stmts for the same name (guardrails
    # 2026-06-01: duplicate index → "index already exists" under SQLAlchemy 2.0).
    user_id = Column(String(255), primary_key=True)
    repo_key = Column(String(64), primary_key=True)
    repo_label = Column(String(255), nullable=False, default="")
    overrides_json = Column(Text, nullable=False, default="{}")
    updated_at = Column(
        DateTime(timezone=True),
        nullable=False,
        default=lambda: datetime.now(timezone.utc),
        onupdate=lambda: datetime.now(timezone.utc),
    )
    updated_by = Column(String(32), nullable=False, default="")

    __table_args__ = (
        Index("ix_project_settings_overrides_user_id", "user_id"),
    )

    def __repr__(self) -> str:
        return (
            f"<ProjectSettingsOverride user_id={self.user_id!r} "
            f"repo_key={self.repo_key!r} repo_label={self.repo_label!r}>"
        )


# The conversation-conflict lifecycle states (gocode-notify Pull-Before-Push +
# AI-Solve PRD §4). ``open`` = a real rebase conflict was aborted and a deep-link
# notification was sent; ``resolving`` = AI-Solve is working it; ``resolved`` =
# the AI pushed a confident merge; ``acknowledged`` = the user dismissed the
# banner to resolve manually. The route layer validates transitions; the GET
# surface treats ``open``/``resolving``/``resolved`` as live and ``acknowledged``
# as cleared (banner gone).
CONFLICT_STATUS_OPEN = "open"
CONFLICT_STATUS_RESOLVING = "resolving"
CONFLICT_STATUS_RESOLVED = "resolved"
CONFLICT_STATUS_ACKNOWLEDGED = "acknowledged"
CONFLICT_STATUSES = (
    CONFLICT_STATUS_OPEN,
    CONFLICT_STATUS_RESOLVING,
    CONFLICT_STATUS_RESOLVED,
    CONFLICT_STATUS_ACKNOWLEDGED,
)


class ConversationConflict(Base):
    """A persisted push-blocking git conflict for one conversation (PRD §4).

    When the sandbox auto-push aborts on a real rebase conflict (PRD §3 step 3b),
    we persist exactly the fields the §4 deep-link notification + the in-chat
    conflict banner need so the banner survives an app restart and the cold
    deep-link works:
    ``{conversation_id, branch, remote, conflicting_files[], created_at, status}``
    plus the resolved ``user_id`` (per-user isolation — every query filters by it,
    a client never supplies it) and the stable ``repo_key`` the app/CLI agreed on.

    ``conversation_id`` is the PK so there is at most ONE conflict record per
    conversation — re-aborting the same conversation's push UPSERTS this row
    (deduped on the record, PRD §R5) rather than piling up duplicates.
    ``conflicting_files_json`` stores the file list as a JSON array (no alembic in
    this overlay — see module docstring; a JSON column keeps the shape free to
    evolve). ``status`` walks :data:`CONFLICT_STATUSES`.
    """

    __tablename__ = "conversation_conflicts"

    conversation_id = Column(String(255), primary_key=True)
    user_id = Column(String(255), nullable=False, index=True)
    repo_key = Column(String(64), nullable=True)
    branch = Column(String(255), nullable=True)
    remote = Column(String(255), nullable=True)
    conflicting_files_json = Column(Text, nullable=False, default="[]")
    status = Column(String(16), nullable=False, default=CONFLICT_STATUS_OPEN)
    created_at = Column(
        DateTime(timezone=True),
        nullable=False,
        default=lambda: datetime.now(timezone.utc),
    )
    updated_at = Column(
        DateTime(timezone=True),
        nullable=False,
        default=lambda: datetime.now(timezone.utc),
        onupdate=lambda: datetime.now(timezone.utc),
    )

    def __repr__(self) -> str:
        return (
            f"<ConversationConflict conversation_id={self.conversation_id!r} "
            f"user_id={self.user_id!r} status={self.status!r} "
            f"branch={self.branch!r}>"
        )


class IdeChatSyncSettings(Base):
    """Per-user opt-in flag for IDE chat sync (FUTURE_PRD_IDE_CHAT_LINK).

    One row per user (``user_id`` PK). ``enabled`` is the universal,
    cross-device opt-in the Flutter app toggles and the ``@trygocode/sync``
    companion's upload gate reads. Default is OFF — the companion fails CLOSED
    (uploads nothing) unless this is explicitly ``True``. Per-user isolation
    (PRD §0.4): every query filters by the auth-resolved ``user_id``; a client
    never supplies it.
    """

    __tablename__ = "ide_chat_sync_settings"

    user_id = Column(String(255), primary_key=True)
    enabled = Column(Integer, nullable=False, default=0)  # 0/1 — SQLite-friendly bool
    updated_at = Column(
        DateTime(timezone=True),
        nullable=False,
        default=lambda: datetime.now(timezone.utc),
        onupdate=lambda: datetime.now(timezone.utc),
    )

    def __repr__(self) -> str:
        return (
            f"<IdeChatSyncSettings user_id={self.user_id!r} "
            f"enabled={bool(self.enabled)!r}>"
        )


class ExternalTranscript(Base):
    """A read-only IDE chat transcript synced from a user's computer (FUTURE_PRD).

    Keyed on ``(user_id, external_chat_id)`` where ``external_chat_id`` is the
    deterministic hash the ``@trygocode/sync`` companion derives from
    ``(source, workspace_path, ide_session_id)`` — so re-uploading the SAME IDE
    session UPSERTS this row (update-in-place, no duplicates) rather than
    creating a new chat every turn. ``messages_json`` stores the verbatim
    markdown message list (already redacted + size-capped client-side). Per-user
    isolation: the composite PK + explicit ``user_id`` index scope every lookup
    to the bound user; a cross-user read is invisible (404), never leaked.
    """

    __tablename__ = "external_transcripts"

    user_id = Column(String(255), primary_key=True)
    external_chat_id = Column(String(64), primary_key=True)
    source = Column(String(32), nullable=False, default="")
    ide_session_id = Column(String(255), nullable=False, default="")
    workspace_path = Column(String(1024), nullable=False, default="")
    project = Column(String(255), nullable=True)
    title = Column(String(512), nullable=True)
    status = Column(String(32), nullable=False, default="finished")
    messages_json = Column(Text, nullable=False, default="[]")
    autopilot = Column(Boolean, nullable=False, default=False)
    repo_key = Column(String(64), nullable=True)
    repo_label = Column(String(512), nullable=True)
    git_provider = Column(String(32), nullable=True)
    branch = Column(String(255), nullable=True)
    synced = Column(Boolean, nullable=True)
    created_at = Column(
        DateTime(timezone=True),
        nullable=False,
        default=lambda: datetime.now(timezone.utc),
    )
    updated_at = Column(
        DateTime(timezone=True),
        nullable=False,
        default=lambda: datetime.now(timezone.utc),
        onupdate=lambda: datetime.now(timezone.utc),
    )

    __table_args__ = (
        Index("ix_external_transcripts_user_id", "user_id"),
    )

    def __repr__(self) -> str:
        return (
            f"<ExternalTranscript user_id={self.user_id!r} "
            f"external_chat_id={self.external_chat_id!r} source={self.source!r} "
            f"status={self.status!r}>"
        )


class InboundWebhook(Base):
    """A user-created inbound webhook endpoint that triggers a phone push.

    Notify Inbound-Webhook PRD §2. One row per webhook; a user may hold MANY
    (one per cloud builder — Lovable, Base44, Bolt, …). Each has its own opaque
    ``webhook_id`` (the URL path segment) and its own signing ``secret_hash``.
    The direct sibling of :class:`AgentApiKey` (which already proves "N secrets
    per user" works), but for INBOUND triggers rather than the CLI's outbound
    ``gck_`` keys.

    Per-user isolation (PRD §0.4): the push fans out ONLY to the bound
    ``user_id``'s devices; the inbound request never carries a user id. Like
    :class:`AgentApiKey` we persist ONLY the SHA-256 hash of the secret
    (``secret_hash``); the plaintext is returned once at creation/rotate and
    never stored. ``webhook_id`` is public+unguessable (uuid4 hex) so it can
    appear in a URL without leaking the secret; the ``secret`` is what
    authenticates the POST. A non-NULL ``revoked_at`` means the hook must reject
    inbound fires with 401 (soft-delete preserves ``fire_count`` history, §D3).
    """

    __tablename__ = "inbound_webhooks"

    # `webhook_id` is the public, unguessable URL segment (uuid4 hex, 32 chars).
    # It is NOT a secret on its own — the `secret` (HMAC) is what authenticates.
    webhook_id = Column(String(32), primary_key=True)
    # `user_id` declares index=True (auto-name `ix_inbound_webhooks_user_id`);
    # do NOT also add an explicit same-named Index in __table_args__ or
    # create_all collides under SQLAlchemy 2.0.x ("index already exists" —
    # guardrails 2026-06-01). `index=True` here is the SOLE declaration.
    user_id = Column(String(255), nullable=False, index=True)
    label = Column(String(255), nullable=False, default="")  # "Lovable", …
    secret_hash = Column(String(64), nullable=False)  # SHA-256(plaintext secret)
    # Optional default source label so the tray entry reads "Lovable" etc. Free
    # text, max 32 chars, sanitized at the route layer. Distinct from the strict
    # NotifySource enum used by the CLI path — inbound builders are open-ended,
    # so this is a label not an enum (PRD §D2; consumed by the dispatcher §4).
    source_label = Column(String(32), nullable=False, default="webhook")
    created_at = Column(
        DateTime(timezone=True),
        nullable=False,
        default=lambda: datetime.now(timezone.utc),
    )
    last_fired_at = Column(DateTime(timezone=True), nullable=True)
    fire_count = Column(Integer, nullable=False, default=0)
    revoked_at = Column(DateTime(timezone=True), nullable=True)

    def __repr__(self) -> str:
        state = "revoked" if self.revoked_at is not None else "active"
        return (
            f"<InboundWebhook webhook_id={self.webhook_id!r} "
            f"user_id={self.user_id!r} label={self.label!r} {state}>"
        )

class RalphTokenUsage(Base):
    """Per-loop LLM token + call usage aggregated by model and role (PRD §7).

    One row per (user_id, project_id, model, role) tuple — a deduped record
    of calls, tokens (nullable for subscription/PTY models), and walltime in
    seconds. Model may be NULL for worker rounds (where no model name is tracked).
    Tokens may be NULL when the model doesn't expose token metrics (e.g. a Claude
    PTY subscription returns calls+walltime only). Walltime is the call duration
    in seconds; a call with NULL tokens is counted (calls > 0 is the "was any work
    done" signal). Per-user isolation: every query filters by the auth-resolved
    ``user_id``; a client never supplies it. The composite ``(user_id, project_id,
    model, role)`` is the natural key (unique together); reads are last-write-wins
    (re-parsing the same iter logs is idempotent).
    """

    __tablename__ = "ralph_token_usage"

    id = Column(Integer, primary_key=True, autoincrement=True)
    user_id = Column(String(255), nullable=False)
    project_id = Column(String(255), nullable=False)
    model = Column(String(255), nullable=True)  # NULL for worker (unknown model)
    role = Column(String(32), nullable=False)  # 'worker' | 'oracle' | 'oracle_prime'
    calls = Column(Integer, nullable=False, default=0)
    tokens = Column(Integer, nullable=True)  # NULL when tokens unavailable
    walltime_seconds = Column(Integer, nullable=False, default=0)
    created_at = Column(
        DateTime(timezone=True),
        nullable=False,
        default=lambda: datetime.now(timezone.utc),
    )
    updated_at = Column(
        DateTime(timezone=True),
        nullable=False,
        default=lambda: datetime.now(timezone.utc),
        onupdate=lambda: datetime.now(timezone.utc),
    )

    __table_args__ = (
        UniqueConstraint(
            "user_id",
            "project_id",
            "model",
            "role",
            name="uq_ralph_token_usage_key",
        ),
        Index("ix_ralph_token_usage_user_project", "user_id", "project_id"),
    )

    def __repr__(self) -> str:
        return (
            f"<RalphTokenUsage user_id={self.user_id!r} "
            f"project_id={self.project_id!r} model={self.model!r} "
            f"role={self.role!r} calls={self.calls} tokens={self.tokens}>"
        )


def hash_api_key(plaintext: str) -> str:
    """Return the lowercase hex SHA-256 of a plaintext `gck_…` API key.

    This is the ONLY representation persisted server-side (`AgentApiKey.key_hash`).
    Keeping the hashing here means the model and every caller agree on the exact
    digest used for storage and `/notify/send` lookups.
    """
    return hashlib.sha256(plaintext.encode("utf-8")).hexdigest()


def _resolve_db_path(db_path: Optional[str] = None) -> Path:
    raw = db_path or os.environ.get("POCKETHANDS_FCM_DB_PATH") or DEFAULT_DB_PATH
    return Path(raw).expanduser().resolve()


def make_engine(db_path: Optional[str] = None, *, echo: bool = False) -> Engine:
    """Build a SQLite engine for the device-token store.

    Parent directory is created if missing (sqlite refuses to create it).
    `check_same_thread=False` because FastAPI hands sessions across threads
    in some deployment topologies; SQLAlchemy's session-per-request usage
    keeps that safe.
    """
    path = _resolve_db_path(db_path)
    path.parent.mkdir(parents=True, exist_ok=True)
    url = f"sqlite:///{path}"
    return create_engine(url, echo=echo, future=True, connect_args={"check_same_thread": False})


def init_db(engine: Engine) -> None:
    """Create the push tables if they don't exist (idempotent).

    Covers `device_tokens` (FCM fan-out) plus the gocode-notify pairing tables
    `pairing_codes` and `agent_api_keys` (PRD §3.1) and the Notify settings
    store `notify_settings` + `notify_project_settings` (PRD §3.2), and the
    general project-settings store `project_settings` + `project_settings_overrides`
    (GoCode Project Settings PRD §4.1). Also covers `ralph_token_usage` for
    per-loop token tracking (PRD §7). Listing the tables explicitly keeps
    `create_all` scoped to this package's `Base`.
    """
    Base.metadata.create_all(
        engine,
        tables=[
            DeviceToken.__table__,
            PairingCode.__table__,
            AgentApiKey.__table__,
            NotifySettings.__table__,
            NotifyProjectSettings.__table__,
            ProjectSettings.__table__,
            ProjectSettingsOverride.__table__,
            ConversationConflict.__table__,
            IdeChatSyncSettings.__table__,
            ExternalTranscript.__table__,
            InboundWebhook.__table__,
            RalphTokenUsage.__table__,
        ],
    )


def make_session_factory(engine: Engine) -> sessionmaker[Session]:
    return sessionmaker(bind=engine, autoflush=False, autocommit=False, future=True)


__all__ = [
    "Base",
    "DeviceToken",
    "PairingCode",
    "AgentApiKey",
    "NotifySettings",
    "NotifyProjectSettings",
    "ProjectSettings",
    "ProjectSettingsOverride",
    "ConversationConflict",
    "IdeChatSyncSettings",
    "ExternalTranscript",
    "InboundWebhook",
    "RalphTokenUsage",
    "CONFLICT_STATUSES",
    "CONFLICT_STATUS_OPEN",
    "CONFLICT_STATUS_RESOLVING",
    "CONFLICT_STATUS_RESOLVED",
    "CONFLICT_STATUS_ACKNOWLEDGED",
    "hash_api_key",
    "DEFAULT_DB_PATH",
    "make_engine",
    "init_db",
    "make_session_factory",
]
