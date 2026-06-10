"""Per-user settings schema additions for Sentinel multi-tenant review.

POCKETHANDS_SENTINEL_MULTI_TENANT PRD §5.1. This overlay module adds two
new optional fields to the per-user ``UserSettings`` schema plus the
``SentinelSyncStatus`` model that backs the second of them:

  * ``default_sentinel_review_profile`` — the NAME of the ``LlmProfile`` the
    user wants Sentinel to use when reviewing their code. ``None`` (or blank)
    means "fall back to the operator default" (PRD §3.3).
  * ``sentinel_sync`` — the last PocketHands→Sentinel sync result, surfaced as
    a 🟢/🟠/🔴 chip in the Flutter UI (PRD §7.2). Written by
    ``sentinel_sync.service.SentinelSyncService`` after each sync attempt.

Downstream tasks (PRD §5.5) import :class:`SentinelSyncStatus` from here via
``from ..settings.schema import SentinelSyncStatus`` — keep the symbol name and
this module path stable.

Why pydantic here (vs. the dict-native ``app_server.ralph_runner_profile``
accessor used for the sibling "Default Ralph Wiggums Loop Model" field):
``sentinel_sync`` is a STRUCTURED nested record (ok / last_at / error /
provider_id), not a single string, so the PRD §5.1 specifies a pydantic model
and the sync service round-trips it through ``model_dump`` / ``model_validate``.
This mirrors the other pydantic-backed settings models in this overlay (e.g.
``app_server.agent_settings_part2``), which run in the OpenHands container where
pydantic is installed — not on a bare host.

``UserSettings`` here is the OVERLAY view of the per-user settings model: it
declares only the fields this PRD touches and sets ``extra="allow"`` so the
many real upstream fields (``model``, ``mcp_config``, ``global_system_prompt``,
…) round-trip untouched. Never clobber sibling keys (matches the
``ralph_runner_profile`` never-clobber invariant).
"""

from __future__ import annotations

from datetime import datetime
from typing import Optional

from pydantic import BaseModel, ConfigDict, Field, field_validator


class SentinelSyncStatus(BaseModel):
    """Last PocketHands→Sentinel sync result, surfaced as a chip in the UI."""

    ok: bool
    last_at: datetime
    error: Optional[str] = None
    # Optional Sentinel-side provider id, useful for operator debugging via
    # the admin diagnostics endpoint (PRD §5.7).
    sentinel_provider_id: Optional[str] = None


class UserSettings(BaseModel):
    """Per-user settings — overlay view declaring this PRD's fields.

    ``extra="allow"`` keeps every other upstream field (model, mcp_config,
    prompt, …) intact through serialize/deserialize so an overlay round-trip
    never drops sibling keys.
    """

    model_config = ConfigDict(extra="allow")

    # Sibling field from POCKETHANDS_RALPH_MULTI_MODEL_RUNNER (PRD §5.1 shows
    # the Sentinel fields sitting directly beside it). Declared here so the
    # schema mirrors the spec; the live read/write path for it remains the
    # dict-native ``app_server.ralph_runner_profile`` accessor.
    default_ralph_runner_profile: Optional[str] = None

    # NEW (POCKETHANDS_RALPH_ORACLE_WORKER PRD §4.1, T2) — the user's chosen
    # ORACLE LlmProfile name, surfaced to the TOP LEVEL of the GET ``/settings``
    # response exactly like the sibling worker field above. ``None`` (or blank)
    # means "fall back to the worker profile" (§4.2 — today's behaviour). Like
    # the worker field, the live read/write path is the dict-native
    # ``app_server.ralph_runner_profile`` accessor (``ORACLE_FIELD``); this
    # declaration just makes the field an explicit part of the response schema
    # rather than relying on ``extra="allow"``.
    default_ralph_oracle_profile: Optional[str] = None

    # NEW (POCKETHANDS_RALPH_ORACLE_PRIME PRD §4.5, T2) — the user's chosen
    # ORACLE PRIME LlmProfile name (the strongest tier that TAKES OVER on a
    # spiral, then hands back). Surfaced to the TOP LEVEL of the GET ``/settings``
    # response exactly like the sibling worker + oracle fields above. ``None`` (or
    # blank) means "fall back to the oracle profile" (which itself falls back to
    # the worker, §4.5) — so with nothing set all three tiers resolve to the
    # user's active profile. Like the worker/oracle fields, the live read/write
    # path is the dict-native ``app_server.ralph_runner_profile`` accessor
    # (``PRIME_FIELD``); this declaration just makes the field an explicit part of
    # the response schema rather than relying on ``extra="allow"``.
    default_ralph_oracle_prime_profile: Optional[str] = None

    # NEW (PER_ROLE_CASCADE Phase 2) — the ordered per-role FALLBACK profile
    # lists. The PRIMARY for each role stays in the three scalar fields above;
    # these arrays are the cascade *tail* the runner falls through to, in order,
    # when the primary errors / rate-limits / can't tool-call. Empty list (the
    # default) means "no extra fallbacks" — today's behaviour exactly. The live
    # read path is the dict-native ``app_server.ralph_runner_profile``
    # list-accessors (``read_user_*_fallback_profiles``); writes are owned by the
    # Flutter client (``updateField``). Declared here so the array is an explicit
    # part of the response schema rather than relying on ``extra="allow"``.
    default_ralph_runner_fallback_profiles: list[str] = Field(default_factory=list)
    default_ralph_oracle_fallback_profiles: list[str] = Field(default_factory=list)
    default_ralph_oracle_prime_fallback_profiles: list[str] = Field(
        default_factory=list
    )

    # NEW (this PRD) — the user's chosen Sentinel-review LlmProfile name.
    default_sentinel_review_profile: Optional[str] = None
    # NEW (this PRD) — last sync result for the chip.
    sentinel_sync: Optional[SentinelSyncStatus] = None

    # NEW (POCKETHANDS_RALPH_LEARNED_ORACLE PRD §0.1) — Learned Oracle knobs.
    # Min blended confidence for the Learned Oracle to auto-answer instead of
    # escalating the question to the human (matches the engine default in
    # ``server/oracle/engine.py``). Stored per-user in ``settings.json``.
    oracle_autoanswer_confidence_threshold: float = 0.85
    # Master switch for recording + using learned decisions. DEFAULT true so a
    # missing/legacy key reads as ON (the oracle learns unless explicitly off).
    oracle_learning_enabled: bool = True

    # NEW (POCKETHANDS_RALPH_LEARNED_ORACLE PRD §0.1, Phase 5) — where a
    # low-confidence in-loop oracle question is routed (PRD §3.4):
    #   * ``both``  (DEFAULT) — chat card if the conversation/app is open, else
    #                pause + push + dashboard.
    #   * ``chat``  — always a live chat card; answering resumes the loop.
    #   * ``async`` — always pause (``awaiting_human``) + push + dashboard.
    # Stored per-user in ``settings.json``. DEFAULT ``both`` so a missing/legacy
    # key reads as the safest never-drop behaviour.
    oracle_escalation_mode: str = "both"

    @field_validator("oracle_autoanswer_confidence_threshold")
    @classmethod
    def _clamp_threshold(cls, value: object) -> float:
        """Forgivingly coerce + clamp the threshold to the §0.1 ``float 0–1``
        range, mirroring the Flutter ``_parseConfidenceThreshold`` clamp so a
        value written outside the app (or a legacy/out-of-range doc) can never
        drift client vs. server. A non-numeric/NaN value falls back to 0.85
        rather than raising, matching the never-clobber/forgiving posture of the
        sibling ``normalize_memory_enabled`` rule."""
        try:
            parsed = float(value)  # type: ignore[arg-type]
        except (TypeError, ValueError):
            return 0.85
        if parsed != parsed:  # NaN
            return 0.85
        return max(0.0, min(1.0, parsed))

    @field_validator("oracle_escalation_mode")
    @classmethod
    def _normalize_escalation_mode(cls, value: object) -> str:
        """Forgivingly coerce ``oracle_escalation_mode`` to one of the §0.1
        enum members (``both``/``chat``/``async``), mirroring the Flutter
        ``_parseEscalationMode`` fallback so an out-of-range/legacy value can
        never drift client vs. server. Anything unrecognised (None, blank,
        typo, non-string) falls back to the never-drop default ``both`` rather
        than raising — same forgiving posture as the sibling rules above."""
        if isinstance(value, str):
            candidate = value.strip().lower()
            if candidate in {"both", "chat", "async"}:
                return candidate
        return "both"


__all__ = [
    "SentinelSyncStatus",
    "UserSettings",
]
