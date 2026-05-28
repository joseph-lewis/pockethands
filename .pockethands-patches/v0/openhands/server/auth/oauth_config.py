"""OAuth runtime configuration — env-var readers shared by both providers.

T-OH-S3 / PRD POCKETHANDS_OAUTH_HARDENING §1.1 (Fix A: configurable
state TTL). Today the GitHub OAuth ``state`` lifetime and the GitLab
state-cookie lifetime were both hard-coded to 10 minutes, which is too
short for a realistic 2FA-email round-trip (see PRD §0.1). This module
exposes a single env-var-overridable accessor so an operator can widen
the window without a code change.

    OPENHANDS_OAUTH_STATE_TTL_SECONDS   — int seconds. Default 1800 (30
                                          min). Clamped to [60, 7200]
                                          (1 min .. 2 hours).

The value is read fresh from ``os.environ`` on every accessor call (NOT
cached at import) so a deploy can change it via the systemd env file and
``systemctl restart`` without rebuilding — matching the
``gitlab_oauth_config`` convention in this package. Callers therefore
delegate lazily at the point of use:

    * ``github_oauth_user_auth.github_login()`` computes the state expiry
      as ``time.time() + oauth_config.state_ttl_seconds()``.
    * ``state_cookie.mint()`` defaults ``ttl_seconds`` to
      ``oauth_config.state_ttl_seconds()`` when the caller passes none.

Validation semantics (pinned by the T-OH-S3 acceptance tests):

    * Unset / empty            → default (1800).
    * Valid int in range       → that int.
    * Valid int below the floor → clamped UP to ``MIN_TTL_SECONDS`` (60).
    * Valid int above the cap   → clamped DOWN to ``MAX_TTL_SECONDS`` (7200).
    * Non-integer ("banana")   → default (1800) + a WARNING log.

Note: PRD §1.1 prose says out-of-range values "fall back to default",
but the §3 acceptance tests (``test_clamp_low`` → 60,
``test_clamp_high`` → 7200) require *clamping* a numeric out-of-range
value to the nearest bound rather than discarding it. The tests are the
contract, so numeric-but-out-of-range clamps; only a parse failure falls
back to the default.
"""
from __future__ import annotations

import logging
import os

logger = logging.getLogger(__name__)

#: Env var an operator sets (systemd EnvironmentFile) to override the
#: OAuth state lifetime. Kept as a module constant so tests monkeypatch
#: it by name without string-literal drift.
ENV_STATE_TTL_SECONDS = 'OPENHANDS_OAUTH_STATE_TTL_SECONDS'

#: 30 minutes. The deliberate UX bump from the historical 10 min — covers
#: a typical 2FA email (<5 min) plus human attention-switching (~10 min)
#: with 2× headroom (PRD §0.1 / §1.1).
DEFAULT_STATE_TTL_SECONDS = 1800

#: Lower clamp — a 1-minute window is the shortest that could ever make
#: sense (anything less is a misconfiguration that would break every
#: login). PRD §1.1 range.
MIN_STATE_TTL_SECONDS = 60

#: Upper clamp — 2 hours. Beyond this the CSRF-state replay window grows
#: without a corresponding UX benefit. PRD §1.1 range.
MAX_STATE_TTL_SECONDS = 7200


def state_ttl_seconds() -> int:
    """Return the configured OAuth state TTL in seconds.

    Reads :data:`ENV_STATE_TTL_SECONDS` fresh on every call. See the
    module docstring for the full validation/clamp/fallback table.
    """
    raw = os.environ.get(ENV_STATE_TTL_SECONDS)
    if raw is None or not raw.strip():
        return DEFAULT_STATE_TTL_SECONDS

    try:
        value = int(raw.strip())
    except (TypeError, ValueError):
        logger.warning(
            '%s=%r is not an integer; falling back to default %d seconds',
            ENV_STATE_TTL_SECONDS,
            raw,
            DEFAULT_STATE_TTL_SECONDS,
        )
        return DEFAULT_STATE_TTL_SECONDS

    if value < MIN_STATE_TTL_SECONDS:
        logger.warning(
            '%s=%d below floor; clamping up to %d seconds',
            ENV_STATE_TTL_SECONDS,
            value,
            MIN_STATE_TTL_SECONDS,
        )
        return MIN_STATE_TTL_SECONDS
    if value > MAX_STATE_TTL_SECONDS:
        logger.warning(
            '%s=%d above cap; clamping down to %d seconds',
            ENV_STATE_TTL_SECONDS,
            value,
            MAX_STATE_TTL_SECONDS,
        )
        return MAX_STATE_TTL_SECONDS
    return value
